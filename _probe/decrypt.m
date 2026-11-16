//
//  decrypt.m
//  lara
//
//  Created by neonmodder123 on 23.05.26.
//

#import "decrypt.h"
#import "darksword.h"
#import "offsets.h"
#import "utils.h"
#import "vm.h"

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach-o/loader.h>
#import <mach-o/fat.h>
#import <fcntl.h>
#import <unistd.h>
#import <objc/message.h>

extern kern_return_t mach_vm_deallocate(task_t task, mach_vm_address_t addr, mach_vm_size_t size);
extern kern_return_t mach_port_deallocate(ipc_space_t task, mach_port_name_t name);

// vmmapremotepage() hands back a memory-entry port in shmem.port and never
// releases it; decrypting a large __TEXT touches thousands of pages, so the
// task port namespace is exhausted part-way through and the app is killed.
// Release the mapping *and* the port on every use.
static inline void sk_release_shmem(struct vmshmem *s) {
    if (s->localAddress) {
        mach_vm_deallocate(mach_task_self_, s->localAddress, PAGE_SIZE);
        s->localAddress = 0;
    }
    if (s->port) {
        mach_port_deallocate(mach_task_self_, (mach_port_name_t)s->port);
        s->port = 0;
    }
}

static log_callback_t g_log_cb = NULL;
static progress_callback_t g_prog_cb = NULL;

void set_log_callback(log_callback_t callback) {
    g_log_cb = callback;
}

void set_progress_callback(progress_callback_t callback) {
    g_prog_cb = callback;
}

volatile double decrypt_progress = 0.0;

struct macho_ctx {
    uint32_t cryptid;
    uint32_t cryptoff;
    uint32_t cryptsize;
    uint64_t text_vmaddr;
    uint64_t text_fileoff;
    uint64_t text_filesize;
    uint64_t binary_size;
    uint64_t fat_offset;
    // Length of the slice that starts at fat_offset. For a thin binary this is
    // the whole file. Cached so choose_slice_matching_target() can enumerate
    // slices without re-reading the fat header on every call.
    uint64_t slice_size;
    // 写入解密页时跨出本切片长度的字节数。fat 里两个切片之间常有对齐空洞，
    // 整页 memcpy 会把它覆盖成 0 —— 读出来无害，但不能写回磁盘（见
    // decrypt_to_output 里的 flush_slice_pages）。
    uint64_t slice_overrun;
    bool     is_64;
    uint32_t ncmds;
    uint32_t sizeofcmds;
    uint32_t filetype;
    // Identity of the image we are decrypting. Used to pick the right Mach-O
    // out of the target process's address space (see find_text_segment_in_vm_map).
    uint8_t  uuid[16];
    bool     has_uuid;
};

static void logmsg(const char *msg) {
    if (g_log_cb) { g_log_cb(msg); }
    printf("(decrypt) %s\n", msg);
}

static void progupdate(double p) {
    decrypt_progress = p;
    if (g_prog_cb) { g_prog_cb(p); }
}

int launch_app(const char *bundleID) {
    char msg[256];

    Class cls = objc_getClass("LSApplicationWorkspace");
    if (!cls) {
        snprintf(msg, sizeof(msg), "LSApplicationWorkspace not found");
        logmsg(msg);
        return -1;
    }

    id ws = ((id (*)(id, SEL))objc_msgSend)((id)cls, sel_registerName("defaultWorkspace"));
    if (!ws) {
        snprintf(msg, sizeof(msg), "defaultWorkspace returned nil");
        logmsg(msg);
        return -1;
    }

    NSString *bid = [[NSString alloc] initWithUTF8String:bundleID];
    BOOL ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(ws, sel_registerName("openApplicationWithBundleID:"), bid);
    if (!ok) {
        snprintf(msg, sizeof(msg), "openApplicationWithBundleID failed for %s", bundleID);
        logmsg(msg);
        return -1;
    }

    return 0;
}

pid_t find_process_pid(const char *processName) {
    uint64_t proc = procbyname(processName);
    if (proc == 0) {
        char name_buf[64] = {0};
        strncpy(name_buf, processName, 63);
        char *dot = strchr(name_buf, '.');
        if (dot) *dot = '\0';
        proc = procbyname(name_buf);
    }
    if (proc == 0) return -1;

    pid_t pid = ds_kread32(proc + off_proc_p_pid);
    char msg[256];
    snprintf(msg, sizeof(msg), "found pid %d", pid);
    logmsg(msg);
    return pid;
}

static int refile(const char *path, uint8_t **out, uint64_t *out_size) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) { return -1; }
    off_t fsz = lseek(fd, 0, SEEK_END);
    lseek(fd, 0, SEEK_SET);
    if (fsz <= 0) { close(fd); logmsg("empty file"); return -1; }
    uint8_t *buf = malloc((size_t)fsz);
    if (!buf) { close(fd); logmsg("malloc failed"); return -1; }
    ssize_t n = read(fd, buf, (size_t)fsz);
    close(fd);
    if (n != fsz) { free(buf); logmsg("read failed to read full binary"); return -1; }
    *out = buf;
    *out_size = (uint64_t)fsz;
    return 0;
}

static int write_file(const char *path, uint8_t *data, uint64_t size) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) { logmsg("open for write failed"); return -1; }
    ssize_t n = write(fd, data, (size_t)size);
    close(fd);
    if (n != (ssize_t)size) { logmsg("write failed"); return -1; }
    return 0;
}

static int parse_macho(uint8_t *buf, uint64_t size, struct macho_ctx *ctx) {
    memset(ctx, 0, sizeof(*ctx));
    uint32_t magic = *(uint32_t *)buf;

    if (magic == FAT_MAGIC || magic == FAT_CIGAM) {
        struct fat_header *fh = (struct fat_header *)buf;
        uint32_t narch = OSSwapBigToHostInt32(fh->nfat_arch);
        struct fat_arch *archs = (struct fat_arch *)(buf + sizeof(struct fat_header));
        for (uint32_t i = 0; i < narch; i++) {
            if (OSSwapBigToHostInt32(archs[i].cputype) == CPU_TYPE_ARM64) {
                uint32_t offset = OSSwapBigToHostInt32(archs[i].offset);
                uint32_t arch_size = OSSwapBigToHostInt32(archs[i].size);
                if (offset + arch_size <= size) {
                    int ret = parse_macho(buf + offset, arch_size, ctx);
                    if (ret == 0) {
                        ctx->cryptoff += offset;
                        ctx->text_fileoff += offset;
                        ctx->binary_size = size;
                        ctx->fat_offset = offset;
                    }
                    return ret;
                }
            }
        }
        return -1;
    }

    if (magic != MH_MAGIC_64 && magic != MH_MAGIC) {
        return -1;
    }

    ctx->is_64 = (magic == MH_MAGIC_64);
    struct mach_header_64 *header64 = (struct mach_header_64 *)buf;
    struct mach_header *header32 = (struct mach_header *)buf;
    ctx->ncmds = ctx->is_64 ? header64->ncmds : header32->ncmds;
    ctx->sizeofcmds = ctx->is_64 ? header64->sizeofcmds : header32->sizeofcmds;
    ctx->filetype = ctx->is_64 ? header64->filetype : header32->filetype;

    uint64_t off = ctx->is_64 ? sizeof(struct mach_header_64) : sizeof(struct mach_header);
    bool found_encryption = false;
    bool found_text = false;

    for (uint32_t i = 0; i < ctx->ncmds; i++) {
        if (off + sizeof(struct load_command) > size) break;
        struct load_command *lc = (struct load_command *)(buf + off);

        if (lc->cmd == LC_ENCRYPTION_INFO_64 && ctx->is_64) {
            struct encryption_info_command_64 *eic = (struct encryption_info_command_64 *)lc;
            ctx->cryptid = eic->cryptid;
            ctx->cryptoff = eic->cryptoff;
            ctx->cryptsize = eic->cryptsize;
            found_encryption = true;
        } else if (lc->cmd == LC_ENCRYPTION_INFO && !ctx->is_64) {
            struct encryption_info_command *eic = (struct encryption_info_command *)lc;
            ctx->cryptid = eic->cryptid;
            ctx->cryptoff = eic->cryptoff;
            ctx->cryptsize = eic->cryptsize;
            found_encryption = true;
        } else if (lc->cmd == LC_SEGMENT_64 && ctx->is_64) {
            struct segment_command_64 *seg = (struct segment_command_64 *)lc;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) {
                ctx->text_vmaddr = seg->vmaddr;
                ctx->text_fileoff = seg->fileoff;
                ctx->text_filesize = seg->filesize;
                found_text = true;
            }
        } else if (lc->cmd == LC_SEGMENT && !ctx->is_64) {
            struct segment_command *seg = (struct segment_command *)lc;
            if (strncmp(seg->segname, "__TEXT", 16) == 0) {
                ctx->text_vmaddr = seg->vmaddr;
                ctx->text_fileoff = seg->fileoff;
                ctx->text_filesize = seg->filesize;
                found_text = true;
            }
        } else if (lc->cmd == LC_UUID) {
            // LC_UUID is the only reliable identity for a Mach-O image. Two
            // different frameworks in the same process can both have __TEXT at
            // file offset 0, so matching on file offset alone selects the wrong
            // image (see find_text_segment_in_vm_map).
            struct uuid_command *uc = (struct uuid_command *)lc;
            memcpy(ctx->uuid, uc->uuid, 16);
            ctx->has_uuid = true;
        }
        off += lc->cmdsize;
    }

    if (!found_encryption) return -1;
    if (!found_text) return -1;
    ctx->binary_size = size;
    if (ctx->slice_size == 0) ctx->slice_size = size;
    return 0;
}

int is_encrypted_path(const char *binaryPath) {
    if (!ds_is_ready()) return -1;
    uint8_t *buf = NULL;
    uint64_t size = 0;
    if (refile(binaryPath, &buf, &size) != 0) return -1;
    struct macho_ctx ctx;
    int ret = parse_macho(buf, size, &ctx);
    free(buf);
    if (ret != 0) return -1;
    // cryptid 高位是标志位（0x80000000 = 平台二进制），不是加密强度。
    // 只看 != 0 会把系统平台二进制当成"加密的"送进解密流程。
    return (ctx.cryptid & 0x7FFFFFFFu) != 0 ? 1 : 0;
}

int is_encrypted(const char *bundlePath, const char *executableName) {
    char execPath[1024];
    snprintf(execPath, sizeof(execPath), "%s/%s", bundlePath, executableName);
    return is_encrypted_path(execPath);
}

// ── SAFETY: validate the backing vm_object before aliasing a page ──────────
//
// vmmapremotepage() -> vmcreateshmemwithobj() writes a refcount into
// `object->address`, and vmgetptr() derives that pointer by unpacking
// entry.vme_object_or_delta with no validation. Scanning arbitrary addresses
// therefore feeds it non-pointer values (submaps, delta-encoded entries) and
// the kernel writes into a garbage address — corruption and a panic. Only
// alias a page when the entry provably describes a real vm_object.
#define SK_PACK_BITS   31
#define SK_PACK_SHIFT  6

static inline bool sk_is_kernel_ptr(uint64_t p) {
    if (p == 0 || p == 0xFFFFFFFFFFFFFFFFULL) return false;
    uint16_t top = (uint16_t)(p >> 48);
    return top == 0xFFFF || top == 0xFFFE;
}

static uint64_t sk_validated_object(uint64_t vmMap, uint64_t address) {
    uint64_t entryAddr = vmmapfindentry(vmMap, address);
    if (!entryAddr) return 0;

    struct vmmapentry e;
    memset(&e, 0, sizeof(e));
    ds_kreadbuf(entryAddr, &e, sizeof(e));

    if (e.vme_ctx_is_sub_map) return 0;
    if (e.vme_kernel_object)    return 0;
    if (e.vme_object_or_delta == 0) return 0;

    struct vmpackingparams p;
    memset(&p, 0, sizeof(p));
    p.vmpp_base  = VM_MIN_KERNEL_ADDRESS;
    p.vmpp_bits  = SK_PACK_BITS;
    p.vmpp_shift = SK_PACK_SHIFT;
    p.vmpp_base_relative = VM_PACKING_IS_BASE_RELATIVE(&p) ? 1 : 0;

    uint64_t obj = vmunpackptr((uint64_t)e.vme_object_or_delta, &p);
    if (!sk_is_kernel_ptr(obj)) return 0;

    uint64_t size = ds_kread64(obj + off_vm_object_vo_un1_vou_size);
    if (size == 0 || size > (256ull << 20)) return 0;

    uint32_t rc = ds_kread32(obj + off_vm_object_ref_count);
    if (rc == 0 || rc > 1000000u) return 0;

    return obj;
}

// Read `len` bytes from the target process's memory starting at `addr`.
static int read_remote_bytes(uint64_t vmMap, uint64_t addr, void *dst, uint64_t len) {
    uint8_t *out = (uint8_t *)dst;
    uint64_t off = 0;
    while (off < len) {
        uint64_t cur = addr + off;
        uint64_t page = cur & ~((uint64_t)PAGE_SIZE - 1);
        uint64_t page_off = cur - page;

        struct vmshmem shmem = vmmapremotepage(vmMap, page);
        if (!shmem.used) {
            uint64_t adv = PAGE_SIZE - page_off;
            if (adv > len - off) adv = len - off;
            memset(out + off, 0, adv);
            off += adv;
            continue;
        }
        uint64_t cpy = PAGE_SIZE - page_off;
        if (cpy > len - off) cpy = len - off;
        memcpy(out + off, (void *)(uintptr_t)shmem.localAddress + page_off, cpy);
        sk_release_shmem(&shmem);
        off += cpy;
    }
    return 0;
}

// Read the LC_UUID out of the Mach-O that starts at `base` in the target.
// Returns false when the memory is not a thin Mach-O or carries no LC_UUID.
// 远端 Mach-O 的 load commands 上限。
//
// 旧值固定 256KB，而且一次读满就完事。大型 App（bilibili 这类）主二进制的
// sizeofcmds 会超过 256KB，LC_UUID 排在截断点之后就读不到 —— 于是纯 UUID
// 匹配会把正确镜像判成"不是它"，砸壳直接失败。这里按头里的 sizeofcmds
// 实际大小分配，只留一个宽松硬上限防御野值。
#define SK_MAX_LC_READ (1u * 1024u * 1024u)

// 读出远端镜像的身份信息：UUID + 结构指纹（ncmds/sizeofcmds/filetype）。
// fp 可为 NULL（只要 UUID 的场合）。
static bool remote_macho_identity(uint64_t vmMap, uint64_t base,
                                  uint8_t out[16], uint32_t fp[3]) {
    uint8_t hdr[sizeof(struct mach_header_64)];
    if (read_remote_bytes(vmMap, base, hdr, sizeof(hdr)) != 0) return false;

    uint32_t magic = *(uint32_t *)hdr;
    if (magic != MH_MAGIC_64 && magic != MH_MAGIC) return false;

    bool is64 = (magic == MH_MAGIC_64);
    uint32_t ncmds = is64 ? ((struct mach_header_64 *)hdr)->ncmds
                          : ((struct mach_header *)hdr)->ncmds;
    uint32_t sizeofcmds = is64 ? ((struct mach_header_64 *)hdr)->sizeofcmds
                               : ((struct mach_header *)hdr)->sizeofcmds;
    uint32_t filetype = is64 ? ((struct mach_header_64 *)hdr)->filetype
                             : ((struct mach_header *)hdr)->filetype;
    if (ncmds == 0 || ncmds > 8192) return false;
    if (sizeofcmds == 0 || sizeofcmds > SK_MAX_LC_READ) return false;

    if (fp) { fp[0] = ncmds; fp[1] = sizeofcmds; fp[2] = filetype; }

    uint64_t lc_start = is64 ? sizeof(struct mach_header_64) : sizeof(struct mach_header);
    uint8_t *cmds = (uint8_t *)malloc(sizeofcmds);
    if (!cmds) return false;
    // 只读 sizeofcmds 那么多：这是头里声明的命令区真实长度，多读会跨页浪费
    if (read_remote_bytes(vmMap, base + lc_start, cmds, sizeofcmds) != 0) {
        free(cmds);
        return false;
    }

    bool found = false;
    uint64_t p = 0;
    for (uint32_t i = 0; i < ncmds; i++) {
        // 越界就停；单个 cmdsize 异常则跳过该项继续扫，
        // 不要因为一个畸形命令就把后面的 LC_UUID 整段丢掉（旧版就是这毛病）。
        if (p + sizeof(struct load_command) > sizeofcmds) break;
        struct load_command *lc = (struct load_command *)(cmds + p);
        if (lc->cmdsize < sizeof(struct load_command)) {
            p += sizeof(struct load_command);
            continue;
        }
        if (lc->cmd == LC_UUID &&
            p + sizeof(struct uuid_command) <= sizeofcmds) {
            memcpy(out, ((struct uuid_command *)(cmds + p))->uuid, 16);
            found = true;
            break;
        }
        p += lc->cmdsize;
    }
    free(cmds);
    return found;
}

static bool remote_uuid_at(uint64_t vmMap, uint64_t base, uint8_t out[16]) {
    return remote_macho_identity(vmMap, base, out, NULL);
}

// Locate the __TEXT mapping of the image identified by `want_uuid`.
//
// The previous implementation matched on file offset (0x40 alias field) and,
// failing that, returned the FIRST Mach-O-looking page in the address space.
// A process has many Mach-O images loaded (dyld shared cache, every linked
// framework, the main binary), so "first Mach-O found" frequently selected the
// wrong one — the framework or the shared cache instead of the image being
// decrypted. The pages copied out were then from an unrelated image, producing
// a "decrypted" binary full of garbage that crashed on launch.
//
// LC_UUID is unique per image, so it is the only safe discriminator. When the
// caller knows the expected UUID we require an exact match, and we fail rather
// than guess if no image matches.
static int find_text_segment_in_vm_map(uint64_t vmMap, uint64_t fileoff,
                                       const uint8_t want_uuid[16], bool has_want_uuid,
                                       uint64_t *out_addr) {
    __block uint64_t found_addr = 0;
    __block uint64_t fallback_addr = 0;

    vmmapiterateentries(vmMap, ^(uint64_t start, uint64_t end, uint64_t entry, BOOL *stop) {
        if (found_addr) return;
        // User-space, page-aligned mappings only.
        if (start == 0) return;
        if (start >= 0xffffff8000000000ULL) return;
        if (start < 0x100000000ULL) return;

        if (sk_validated_object(vmMap, start) == 0) return;
        struct vmshmem shmem = vmmapremotepage(vmMap, start);
        if (!shmem.used) return;
        uint32_t magic = *(volatile uint32_t *)(uintptr_t)shmem.localAddress;
        sk_release_shmem(&shmem);

        bool looks_macho = (magic == MH_MAGIC_64 || magic == MH_MAGIC);
        if (!looks_macho) return;

        if (has_want_uuid) {
            uint8_t got[16];
            bool idok = remote_macho_identity(vmMap, start, got, NULL);
            if (idok && memcmp(got, want_uuid, 16) == 0) {
                found_addr = start;
                *stop = YES;
                return;
            }
            // UUID 拿到了但不相等 → 明确不是它。
            // 不做任何"看起来像"的次级匹配：上一版加了结构指纹回退，
            // 一旦选中 dylib 之类的同 ncmds 镜像，后续按错误基址算虚拟地址，
            // kread 落到非法对象上直接 zone 校验 panic 重启。宁可失败不崩机。
            return;
        }

        // No UUID available (should not happen for App Store binaries): fall
        // back to the pager-offset heuristic, now with both sides in bytes and
        // the same page shift.
        uint64_t alias_offset = ds_kread64(entry + off_vm_map_entry_vme_alias);
        if ((alias_offset >> 14) == (fileoff >> 14)) {
            found_addr = start;
            *stop = YES;
        } else if (fallback_addr == 0) {
            fallback_addr = start;
        }
    });

    if (found_addr) {
        *out_addr = found_addr;
        return 0;
    }

    if (has_want_uuid) {
        *out_addr = 0;
        return -1;
    }

    *out_addr = fallback_addr;
    return fallback_addr ? 0 : -1;
}

static int find_macho_in_vm(uint64_t vmMap, uint64_t *out_base, uint64_t *out_end) {
    __block uint64_t found = 0;
    __block uint64_t found_end = 0;

    vmmapiterateentries(vmMap, ^(uint64_t start, uint64_t end, uint64_t entry, BOOL *stop) {
        if (found) return;
        if (start == 0 || start >= 0xffffff8000000000ULL) return;

        uint64_t raw = ds_kread64(entry + off_vm_map_entry_vme_alias);
        if ((raw >> 12) != 0) return;

        if (sk_validated_object(vmMap, start) == 0) return;
        struct vmshmem shmem = vmmapremotepage(vmMap, start);
        if (shmem.used) {
            uint32_t magic = *(volatile uint32_t *)(uintptr_t)shmem.localAddress;
            sk_release_shmem(&shmem);
            if (magic == MH_MAGIC_64 || magic == MH_MAGIC) {
                found = start;
                found_end = end;
                *stop = YES;
            }
        }
    });

    if (found == 0) {
        vmmapiterateentries(vmMap, ^(uint64_t start, uint64_t end, uint64_t entry, BOOL *stop) {
            if (found) return;
            if (start >= 0xffffff8000000000ULL) return;

            if (sk_validated_object(vmMap, start) == 0) return;
            struct vmshmem shmem = vmmapremotepage(vmMap, start);
            if (shmem.used) {
                uint32_t magic = *(volatile uint32_t *)(uintptr_t)shmem.localAddress;
                sk_release_shmem(&shmem);
                if (magic == MH_MAGIC_64 || magic == MH_MAGIC) {
                    found = start;
                    found_end = end;
                    *stop = YES;
                }
            }
        });
    }

    *out_base = found;
    if (out_end) *out_end = found_end;
    return found != 0 ? 0 : -1;
}

static int read_file_from_vm(uint64_t vmMap, uint64_t base, uint64_t size, uint8_t **out) {
    uint8_t *buf = malloc(size);
    if (!buf) return -1;
    uint64_t off = 0;
    while (off < size) {
        uint64_t addr = base + off;
        uint64_t page_start = addr & ~(PAGE_SIZE - 1);
        uint64_t page_off = addr - page_start;
        struct vmshmem shmem = vmmapremotepage(vmMap, page_start);
        if (!shmem.used) { off += PAGE_SIZE - page_off; continue; }
        uint64_t cpy = size - off;
        if (cpy > PAGE_SIZE - page_off) cpy = PAGE_SIZE - page_off;
        memcpy(buf + off, (void *)(uintptr_t)shmem.localAddress + page_off, cpy);
        sk_release_shmem(&shmem);
        off += cpy;
    }
    *out = buf;
    return 0;
}

// ── universal binaries: ask the process which slice it is running ──────────
//
// Every slice of a universal binary carries its OWN LC_UUID. parse_macho() picks
// the first arm64-family slice it finds, and "arm64-family" is the only test it
// can make from the file alone: CPU_TYPE_ARM64 covers both arm64 (cpusubtype 0)
// and arm64e (cpusubtype 2), and the two are NOT interchangeable — different
// slice, different UUID, different code.
//
// So on a device that loaded the arm64e slice, parsing the arm64 one produces a
// UUID that cannot possibly match, and the mandatory match in
// find_text_segment_in_vm_map() fails with "no loaded image matches this
// binary's LC_UUID" while the app is running perfectly well in front of you.
//
// The fix is to stop guessing: try each candidate slice and keep the one whose
// UUID the target address space actually contains.

static inline uint64_t sk_bswap64(uint64_t v) { return __builtin_bswap64(v); }

// universal binary 的切片数上限（App Store 包一般 2~4，防御野值）。
#define SK_MAX_SLICES 64u


static void sk_log_uuid(const char *what, const uint8_t u[16]) {
    char m[160];
    snprintf(m, sizeof(m),
             "%s %02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
             what, u[0],u[1],u[2],u[3], u[4],u[5], u[6],u[7], u[8],u[9],
             u[10],u[11],u[12],u[13],u[14],u[15]);
    logmsg(m);
}

// Re-parse *ctx from the slice the target is actually running, when the file is
// universal. A thin binary is left alone.
//
// 【大型 App 无法砸壳的真正原因】
// 这些薄二进制里自带一个完整的 arm64 分身，而且编号更靠前，parse_macho()
// 一定先选中它。那个分身不参与运行、从来没被 dyld 加载过，它的 LC_UUID
// 在**任何**进程里都匹配不上。旧代码只有「第一个 arm64 切片」这一条路，
// 于是 UUID 匹配失败 → "no loaded image matches this binary's LC_UUID"
// → 砸壳失败。文件越小越没这个分身，所以只有大型 App 会炸。
//
// 这里改为遍历全部 arm64/arm64e 切片：先试当前选中的那个（命中率最高，
// 大 App 往往是后几个），不中再按顺序试其余切片。
static void choose_slice_matching_target(uint8_t *buf, uint64_t size,
                                         uint64_t vmMap, const char *path,
                                         struct macho_ctx *ctx) {
    if (size < sizeof(struct fat_header)) return;

    uint32_t magic = *(uint32_t *)buf;
    bool fat32 = (magic == FAT_MAGIC || magic == FAT_CIGAM);
    bool fat64 = (magic == FAT_MAGIC_64 || magic == FAT_CIGAM_64);
    if (!fat32 && !fat64) return;

    uint32_t narch = OSSwapBigToHostInt32(((struct fat_header *)buf)->nfat_arch);
    if (narch == 0 || narch > SK_MAX_SLICES) return;

    char m[256];
    snprintf(m, sizeof(m), "universal binary: %u slices, on-disk uuid is", narch);
    logmsg(m);
    sk_log_uuid("  ", ctx->uuid);

    uint8_t *ents = buf + sizeof(struct fat_header);

    // 第一轮只试"正在选中的"切片，和旧行为一致，避免无谓的 vm_map 遍历。
    // skip_slice() 负责把当前 ctx 那一片挑出来。
    struct macho_ctx chosen;
    bool have = false;

    for (int pass = 0; pass < 2 && !have; pass++) {
        for (uint32_t i = 0; i < narch && !have; i++) {
            uint32_t cputype;
            uint64_t offset = 0, asize = 0;
            if (fat64) {
                struct fat_arch_64 *a = (struct fat_arch_64 *)(ents + (size_t)i * sizeof(struct fat_arch_64));
                if ((uint8_t *)a + sizeof(*a) > buf + size) break;
                cputype = OSSwapBigToHostInt32(a->cputype);
                offset  = __builtin_bswap64(a->offset);
                asize   = __builtin_bswap64(a->size);
            } else {
                struct fat_arch *a = (struct fat_arch *)(ents + (size_t)i * sizeof(struct fat_arch));
                if ((uint8_t *)a + sizeof(*a) > buf + size) break;
                cputype = OSSwapBigToHostInt32(a->cputype);
                offset  = OSSwapBigToHostInt32(a->offset);
                asize   = OSSwapBigToHostInt32(a->size);
            }
            // CPU_TYPE_ARM64 覆盖 arm64(cpusubtype 0) 与 arm64e(cpusubtype 2)，
            // 两者切片不同、UUID 不同，都可能是真正在跑的那个。
            if (cputype != CPU_TYPE_ARM64) continue;
            if (offset == 0 || asize == 0 || offset + asize > size) continue;

            // 调用方只有在「当前这一片已经被证明不在目标里」时才会进来，
            // 所以先把其余切片全部试一遍，最后再兜底试当前切片。
            bool is_this_one = (offset == ctx->fat_offset && ctx->fat_offset != 0);
            if (pass == 0 && is_this_one) continue;
            if (pass == 1 && !is_this_one) continue;

            struct macho_ctx c;
            if (parse_macho(buf + offset, asize, &c) != 0) continue;
            if (!c.has_uuid) continue;

            c.cryptoff     += offset;
            c.text_fileoff += offset;
            c.binary_size   = size;
            c.fat_offset    = offset;
            c.slice_size    = asize;
            c.slice_overrun = (c.cryptoff < offset + asize)
                              ? (c.cryptoff + c.cryptsize) - (offset + asize)
                              : 0;

            uint64_t addr = 0;
            if (find_text_segment_in_vm_map(vmMap, c.text_fileoff, c.uuid, true, &addr) != 0) {
                sk_log_uuid("  slice not loaded:", c.uuid);
                continue;
            }
            snprintf(m, sizeof(m), "  slice #%u in use (offset 0x%llx):", i,
                     (unsigned long long)offset);
            logmsg(m);
            sk_log_uuid("   ", c.uuid);
            chosen = c;
            have = true;
        }
    }

    if (!have) {
        logmsg("no slice of this universal binary is loaded in the target");
        return;
    }

    if (chosen.fat_offset != ctx->fat_offset && ctx->fat_offset != 0) {
        snprintf(m, sizeof(m),
                 "switched slice: 0x%llx -> 0x%llx (the slice parsed from the "
                 "file was not the one running)",
                 (unsigned long long)ctx->fat_offset,
                 (unsigned long long)chosen.fat_offset);
        logmsg(m);
    }
    *ctx = chosen;
}

// Diagnostics only. "No loaded image matches" is unactionable on its own, so on
// failure the UUIDs that ARE present are listed.
static void log_loaded_uuids(uint64_t vmMap, int limit) {
    __block int n = 0;
    vmmapiterateentries(vmMap, ^(uint64_t start, uint64_t end, uint64_t entry, BOOL *stop) {
        if (n >= limit) { *stop = YES; return; }
        if (start < 0x100000000ULL || start >= 0xffffff8000000000ULL) return;
        if (sk_validated_object(vmMap, start) == 0) return;

        struct vmshmem shmem = vmmapremotepage(vmMap, start);
        if (!shmem.used) return;
        uint32_t magic = *(volatile uint32_t *)(uintptr_t)shmem.localAddress;
        sk_release_shmem(&shmem);
        if (magic != MH_MAGIC_64 && magic != MH_MAGIC) return;

        uint8_t u[16];
        if (!remote_uuid_at(vmMap, start, u)) return;

        char m[192];
        snprintf(m, sizeof(m), "  loaded 0x%llx", start);
        logmsg(m);
        sk_log_uuid("    ", u);
        n++;
    });
}

// ── 灌页：让目标进程把 __TEXT 全部解密 ──────────────────────────────────────
//
// 内核里的页和磁盘上的密文并不是一一对应的：dyld 只把「真正执行过」的页
// 解密并保留下来，没跑到的页可能还挂在 pager 上，vmmapremotepage() 读到的
// 仍是**密文**（或者干脆 .used = 0）。
//
// 大型 App 的 __TEXT 动辄几百 MB，绝不可能被全部执行 —— 旧代码就是一个
// for 循环读，读不到就 continue 跳过，最后写出来一个"只有一部分被解密"的
// 二进制，装上去必定闪退。小型 App 的 __TEXT 基本都能跑到，所以这个问题
// 只在大型 App 上暴露。
//
// 这里补上缺失的那一步：touch 目标进程的每一个加密页，逼内核做 COW 解密。
//
//   1. 越狱 + platform-application 权限下 task_for_pid 可用，直接拿到目标 task；
//   2. 目标 task 里分配一张可执行页，写一段 trampoline：
//        x1 = __TEXT+cryptoff，x2 = cryptsize
//        loop: ldrb w0,[x1] ; strb w0,[x1] ; add x1,x1,#1 ; subs x2,x2,#1 ; b.ne
//        br x9   (x9 = 被打断线程的原 PC)
//   3. 把目标某个线程的 PC 指到 trampoline，等它跑完，进程继续原样运行；
//   4. 我们再从内核侧读页，和磁盘密文逐块比对，确认真的解密了才落盘。
//
// 注入不可用（task_for_pid 被拒 / 目标是本进程 / 线程改 PC 失败）时返回 -1，
// 调用方退化成"尽力而为 + 校验"，不会崩，只是覆盖率低。

#define SK_INS_LDRB_W0_X1         0x39400020u                       // ldrb w0, [x1]
#define SK_INS_STRB_W0_X1         0x39000020u                       // strb w0, [x1]
#define SK_INS_ADD_X1_X1_IMM(i)   (0x91000021u | (((uint32_t)(i) & 0xFFFu) << 10))
#define SK_INS_SUBS_X2_X2_IMM(i)  (0xF1000042u | (((uint32_t)(i) & 0xFFFu) << 10))
#define SK_INS_B_NE_BACK8         0x54FFFFE1u                       // b.ne -8 insns
#define SK_INS_BR_X9              0xD61F0120u                       // br   x9
#define SK_INS_NOP                0xD503201Fu

static inline uint32_t sk_ins_movz(uint32_t rd, uint16_t imm) {
    return 0xD2800000u | ((uint32_t)imm << 5) | rd;                 // movz xN, #imm
}
static inline uint32_t sk_ins_movk(uint32_t rd, uint16_t imm, int k) {
    return 0xF2800000u | ((uint32_t)imm << 5) | ((uint32_t)k << 21) | rd;
}

// 在目标 task 里跑 trampoline，touch [start, end)。
// 返回 0 = 已注入并等待完成；-1 = 不支持。
static int sk_inject_touch_trampoline(task_t task, uint64_t start, uint64_t end) {
    if (task == TASK_NULL || task == mach_task_self()) return -1;
    if (end <= start) return -1;

    mach_vm_address_t code = 0;
    if (mach_vm_allocate(task, &code, PAGE_SIZE, VM_FLAGS_ANYWHERE) != KERN_SUCCESS)
        return -1;

    uint64_t len = end - start;
    uint32_t prog[16];
    int p = 0;
    for (int r = 1; r <= 2; r++) {
        uint64_t v = (r == 1) ? start : len;
        for (int k = 0; k < 4; k++) {
            uint16_t hw = (uint16_t)(v >> (16 * k));
            prog[p++] = (k == 0) ? sk_ins_movz((uint32_t)r, hw)
                                 : sk_ins_movk((uint32_t)r, hw, k);
        }
    }
    prog[p++] = SK_INS_LDRB_W0_X1;
    prog[p++] = SK_INS_STRB_W0_X1;
    prog[p++] = SK_INS_ADD_X1_X1_IMM(1);
    prog[p++] = SK_INS_SUBS_X2_X2_IMM(1);
    prog[p++] = SK_INS_B_NE_BACK8;
    prog[p++] = SK_INS_BR_X9;
    prog[p++] = SK_INS_NOP;

    if (mach_vm_write(task, code, (vm_offset_t)prog,
                      (mach_msg_type_number_t)(p * sizeof(uint32_t))) != KERN_SUCCESS) {
        mach_vm_deallocate(task, code, PAGE_SIZE);
        return -1;
    }
    if (mach_vm_protect(task, code, PAGE_SIZE, FALSE,
                        VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {
        mach_vm_deallocate(task, code, PAGE_SIZE);
        return -1;
    }

    thread_act_array_t threads = NULL;
    mach_msg_type_number_t tn = 0;
    if (task_threads(task, &threads, &tn) != KERN_SUCCESS || tn == 0 || threads == NULL) {
        if (threads) vm_deallocate(mach_task_self(), (vm_address_t)threads, tn * sizeof(thread_t));
        mach_vm_deallocate(task, code, PAGE_SIZE);
        return -1;
    }

    bool injected = false;
    for (mach_msg_type_number_t i = 0; i < tn; i++) {
        if (threads[i] == MACH_PORT_NULL) continue;
        arm_thread_state64_t st;
        mach_msg_type_number_t cnt = ARM_THREAD_STATE64_COUNT;
        if (thread_get_state(threads[i], ARM_THREAD_STATE64,
                             (thread_state_t)&st, &cnt) != KERN_SUCCESS) continue;

        uint64_t saved_pc = arm_thread_state64_get_pc(st);
        if (saved_pc == 0) continue;

        arm_thread_state64_set_x(&st, 9, saved_pc);   // br x9 的落点
        arm_thread_state64_set_pc_fptr(st, (void *)(uintptr_t)code);
        if (thread_set_state(threads[i], ARM_THREAD_STATE64,
                             (thread_state_t)&st, ARM_THREAD_STATE64_COUNT) == KERN_SUCCESS) {
            injected = true;
            break;
        }
    }
    for (mach_msg_type_number_t i = 0; i < tn; i++)
        if (threads[i] != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), threads[i]);
    vm_deallocate(mach_task_self(), (vm_address_t)threads, tn * sizeof(thread_t));

    if (injected) {
        uint64_t pages = (len + PAGE_SIZE - 1) / PAGE_SIZE;
        uint32_t wait_ms = (uint32_t)(pages / 500) + 300;   // 慢机器也不至于超 20s
        if (wait_ms > 20000) wait_ms = 20000;
        usleep(wait_ms * 1000);
    }

    mach_vm_deallocate(task, code, PAGE_SIZE);
    return injected ? 0 : -1;
}

// 打开目标进程的 task。能否成功取决于证书：
// platform-application + no-sandbox 时 task_for_pid 可直接用。
static int sk_task_for_pid(pid_t pid, task_t *out) {
    *out = TASK_NULL;
    if (pid <= 0 || pid == getpid()) return -1;
    task_t t = TASK_NULL;
    if (task_for_pid(mach_task_self(), pid, &t) != KERN_SUCCESS || t == TASK_NULL)
        return -1;
    *out = t;
    return 0;
}

// 灌页主入口：先尝试注入，失败则什么都不做（由调用方按页尽力读 + 校验）。
// 返回注入用的 task（调用方负责 mach_port_deallocate），失败返回 TASK_NULL。
static task_t sk_fault_head(uint64_t vmMap, pid_t pid, pid_t self_pid,
                            uint64_t text_addr, uint64_t text_fileoff,
                            uint64_t cryptoff, uint64_t cryptsize,
                            char *why, size_t whylen) {
    (void)vmMap; (void)self_pid;
    if (text_addr == 0 || text_fileoff == 0) {
        snprintf(why, whylen, "no __TEXT base");
        return TASK_NULL;
    }
    task_t task = TASK_NULL;
    if (sk_task_for_pid(pid, &task) != 0) {
        snprintf(why, whylen, "task_for_pid denied");
        return TASK_NULL;
    }
    uint64_t vstart = text_addr + cryptoff - text_fileoff;
    if (sk_inject_touch_trampoline(task, vstart, vstart + cryptsize) != 0) {
        snprintf(why, whylen, "thread PC injection refused");
        mach_port_deallocate(mach_task_self(), task);
        return TASK_NULL;
    }
    return task;
}

static int decrypt_to_output(const char *binaryPath, pid_t pid, uint8_t *file_buf, uint64_t file_size, struct macho_ctx *ctx, const char *outputPath) {
    char msg[256];

    uint64_t proc = procbypid(pid);
    if (proc == 0) {
        snprintf(msg, sizeof(msg), "process pid %d not found", pid);
        logmsg(msg);
        return -1;
    }

    uint64_t task = taskbyproc(proc);
    if (task == 0) { logmsg("failed to get task"); return -1; }

    uint64_t vmMap = task_get_vm_map(task);
    if (vmMap == 0) { logmsg("failed to get vm_map"); return -1; }

    // ── 定位在目标进程里的 __TEXT ────────────────────────────────────────
    // 顺序很重要：
    //   1. 先按「文件里解析出的切片」找一次（thin 包一次命中，开销最小）；
    //   2. 没命中说明 fat 包真正运行的是另一个切片 —— 换切片再找；
    //   3. 最后按命中的切片重新计算页基址。
    // universal 包必须走这一步：parse_macho() 挑中的那个 arm64 分身往往根本
    // 没被加载，硬用它必然 "no loaded image matches"（大型 App 尤其明显）。
    uint64_t slice_text_off = (ctx->text_fileoff > ctx->fat_offset)
                              ? (ctx->text_fileoff - ctx->fat_offset) : 0;
    uint64_t text_addr = 0;
    int found = find_text_segment_in_vm_map(vmMap, slice_text_off,
                                            ctx->uuid, ctx->has_uuid, &text_addr);
    if (found != 0 && ctx->has_uuid) {
        struct macho_ctx prev = *ctx;
        choose_slice_matching_target(file_buf, file_size, vmMap, binaryPath, ctx);
        slice_text_off = (ctx->text_fileoff > ctx->fat_offset)
                         ? (ctx->text_fileoff - ctx->fat_offset) : 0;
        if (ctx->fat_offset == prev.fat_offset && memcmp(ctx->uuid, prev.uuid, 16) == 0) {
            found = -1;     // 没换成切片，不必再扫一遍 vm_map
        } else {
            found = find_text_segment_in_vm_map(vmMap, slice_text_off,
                                                ctx->uuid, ctx->has_uuid, &text_addr);
        }
    }

    if (found != 0) {
        if (ctx->has_uuid) {
            logmsg("no loaded image matches this binary's LC_UUID "
                   "(is the app actually running?)");
            sk_log_uuid("  wanted:", ctx->uuid);
            log_loaded_uuids(vmMap, 12);
        } else {
            logmsg("failed to find text segment in process memory");
        }
        return -1;
    }
    if (ctx->has_uuid) sk_log_uuid("matched image:", ctx->uuid);

    // 大 App 的主二进制动辄 300~700MB，这里同时持有 file_buf + decrypted
    // 两份，加上传给 createZip 的路径，内存压力是砸壳大 App 的第二个坎。
    // 分配不出来就给一条能看懂的日志，而不是让系统直接把我们杀掉。
    uint8_t *decrypted = malloc(file_size);
    if (!decrypted) {
        snprintf(msg, sizeof(msg),
                 "OUT OF MEMORY: need %llu MB for the decrypted image "
                 "(close other apps and retry)", (unsigned long long)(file_size >> 20));
        logmsg(msg);
        return -1;
    }
    memcpy(decrypted, file_buf, file_size);

    uint64_t segment_fileoff = slice_text_off;
    uint32_t page_size = (uint32_t)PAGE_SIZE;
    uint32_t start_page = ctx->cryptoff / page_size;
    uint32_t end_page = (ctx->cryptoff + ctx->cryptsize + page_size - 1) / page_size;
    uint32_t total_pages = end_page - start_page;
    uint32_t pages_done = 0;

    // ── 关键一步：灌页 ──────────────────────────────────────────────────────
    // 大型 App 的 __TEXT 不可能被全部执行到，没跑到的页在内核里还是密文。
    // 先把它们全部 touch 一遍，逼内核 COW 解密，再去读。
    {
        char why[128] = {0};
        task_t ftask = sk_fault_head(vmMap, pid, getpid(), text_addr,
                                     slice_text_off, ctx->cryptoff, ctx->cryptsize,
                                     why, sizeof(why));
        if (ftask != TASK_NULL) {
            snprintf(msg, sizeof(msg), "fault-in: touched %u pages of __TEXT (0x%x bytes)",
                     total_pages, ctx->cryptsize);
            logmsg(msg);
            mach_port_deallocate(mach_task_self(), ftask);
        } else {
            snprintf(msg, sizeof(msg),
                     "fault-in unavailable (%s) — reading only already-decrypted pages",
                     why);
            logmsg(msg);
        }
    }

    uint32_t missing_pages = 0;
    for (uint32_t pg = start_page; pg < end_page; pg++) {
        uint64_t pg_file_start = (uint64_t)pg * page_size;
        uint64_t pg_virt = text_addr + pg_file_start - segment_fileoff;

        struct vmshmem shmem = vmmapremotepage(vmMap, pg_virt & ~(uint64_t)(page_size - 1));
        if (!shmem.used) {
            missing_pages++;
            pages_done++;
            progupdate((double)pages_done / total_pages);
            continue;
        }

        uint64_t copy_off = pg_file_start;
        // 页内容总是整页取；但写回文件时不能越过本切片末尾 —— fat 切片之间
        // 的对齐空洞不属于我们，越界写会把相邻内容冲成 0。
        uint64_t slice_end = ctx->fat_offset + (ctx->slice_size ? ctx->slice_size : file_size);
        if (slice_end > file_size) slice_end = file_size;
        uint32_t copy_size = page_size;
        if (copy_off + copy_size > slice_end) {
            if (copy_off >= slice_end) { pages_done++; continue; }
            copy_size = (uint32_t)(slice_end - copy_off);
        }

        memcpy(decrypted + copy_off, (void *)(uintptr_t)shmem.localAddress, copy_size);
        sk_release_shmem(&shmem);

        pages_done++;
        progupdate((double)pages_done / total_pages);
    }
    if (missing_pages) {
        snprintf(msg, sizeof(msg),
                 "%u/%u pages still not resident (pager-only) — those bytes stay encrypted",
                 missing_pages, total_pages);
        logmsg(msg);
    }

    uint64_t crypto_off = ctx->fat_offset + (ctx->is_64 ? sizeof(struct mach_header_64) : sizeof(struct mach_header));
    for (uint32_t i = 0; i < ctx->ncmds; i++) {
        if (crypto_off + sizeof(struct load_command) > file_size) break;
        struct load_command *lc = (struct load_command *)(decrypted + crypto_off);
        if (lc->cmd == LC_ENCRYPTION_INFO_64 && ctx->is_64) {
            ((struct encryption_info_command_64 *)lc)->cryptid = 0;
            break;
        } else if (lc->cmd == LC_ENCRYPTION_INFO && !ctx->is_64) {
            ((struct encryption_info_command *)lc)->cryptid = 0;
            break;
        }
        crypto_off += lc->cmdsize;
    }

    // 现在逐个页判断「这页到底解没解」：
    // 拿内核侧的页和磁盘上的密文逐 64 字节比对。完全一样的块大概率还是密文
    // （真解密后内容和密文重合 64 字节的概率可忽略）。这种页不写进输出，
    // 而是保留磁盘原样 —— 至少不会把半个页面掺进代码里造成更难查的闪退。
    uint32_t still_encrypted_pages = 0;
    {
        for (uint32_t pg = start_page; pg < end_page; pg++) {
            uint64_t pg_file_start = (uint64_t)pg * page_size;
            uint64_t slice_end = ctx->fat_offset + (ctx->slice_size ? ctx->slice_size : file_size);
            if (slice_end > file_size) slice_end = file_size;
            if (pg_file_start >= slice_end) continue;
            if (pg_file_start >= ctx->cryptoff + ctx->cryptsize) continue;

            uint64_t span = page_size;
            if (pg_file_start + span > slice_end) span = slice_end - pg_file_start;
            if (pg_file_start + span > ctx->cryptoff + ctx->cryptsize)
                span = ctx->cryptoff + ctx->cryptsize - pg_file_start;
            bool differs = false;
            for (uint64_t o = 0; o + 64 <= span; o += 64) {
                if (memcmp(decrypted + pg_file_start + o, file_buf + pg_file_start + o, 64) != 0) {
                    differs = true;
                    break;
                }
            }
            if (!differs && span >= 64) {
                still_encrypted_pages++;
                memcpy(decrypted + pg_file_start, file_buf + pg_file_start, (size_t)span);
            }
        }
    }

    // 整体覆盖率检查：解不开的页超过 2% 就别写了 —— 装上去必闪退，
    // 与其给用户一个坏包，不如明确说清楚失败原因（通常是目标 App 没运行/
    // 灌页被拒/该切片根本没被加载）。
    if (total_pages > 0 && still_encrypted_pages * 50 > total_pages) {
        snprintf(msg, sizeof(msg),
                 "%u/%u encrypted pages could not be decrypted (%.1f%%) — "
                 "refusing to write a broken binary",
                 still_encrypted_pages, total_pages,
                 100.0 * (double)still_encrypted_pages / (double)total_pages);
        logmsg(msg);
        free(decrypted);
        return -1;
    }
    if (still_encrypted_pages) {
        snprintf(msg, sizeof(msg),
                 "%u/%u pages left as-is (still encrypted)", still_encrypted_pages, total_pages);
        logmsg(msg);
    }

    if (write_file(outputPath, decrypted, file_size) != 0) {
        free(decrypted);
        logmsg("failed to write decrypted binary");
        return -1;
    }

    free(decrypted);
    return 0;
}

int decrypt_binary_pid(const char *binaryPath, pid_t process_pid, const char *outputPath) {
    progupdate(0.0);
    if (!ds_is_ready()) { logmsg("darksword not ready"); return -1; }

    // 没有进程号时自己去查：按映像名找，找不到再按 bundle id 里的进程名找。
    // 旧实现在这里直接拿 -1 去 procbypid()，必然失败 —— 从文件列表点进来的
    // 大型 App（进程名和可执行名不一致，或还没被前台拉起）就是这样死掉的。
    if (process_pid <= 0) {
        const char *slash = strrchr(binaryPath, '/');
        const char *imageName = slash ? slash + 1 : binaryPath;
        process_pid = find_process_pid(imageName);
        if (process_pid <= 0) {
            char msg[256];
            snprintf(msg, sizeof(msg), "no running process holds %s", imageName);
            logmsg(msg);
            return -1;
        }
    }

    uint8_t *file_buf = NULL;
    uint64_t file_size = 0;

    if (refile(binaryPath, &file_buf, &file_size) != 0) {
        uint64_t proc = procbypid(process_pid);
        if (proc == 0) { logmsg("process not found"); return -1; }
        uint64_t task = taskbyproc(proc);
        if (task == 0) { logmsg("failed to get task"); return -1; }
        uint64_t vmMap = task_get_vm_map(task);
        if (vmMap == 0) { logmsg("failed to get vm_map"); return -1; }

        uint64_t base = 0, end = 0;
        if (find_macho_in_vm(vmMap, &base, &end) != 0) { logmsg("binary not found in process memory"); return -1; }
        file_size = end - base;
        if (read_file_from_vm(vmMap, base, file_size, &file_buf) != 0) { logmsg("failed to read binary from process memory"); return -1; }
    }

    struct macho_ctx ctx;
    if (parse_macho(file_buf, file_size, &ctx) != 0) { free(file_buf); logmsg("failed to parse mach-o"); return -1; }
    if ((ctx.cryptid & 0x7FFFFFFFu) == 0) { free(file_buf); logmsg("binary not encrypted"); return -1; }

    int ret = decrypt_to_output(binaryPath, process_pid, file_buf, file_size, &ctx, outputPath);
    free(file_buf);
    progupdate(1.0);
    return ret;
}

int decrypt_binary(const char *binaryPath, const char *processName, const char *outputPath) {
    char msg[256];

    pid_t pid = find_process_pid(processName);
    if (pid <= 0) {
        snprintf(msg, sizeof(msg), "process '%s' not found", processName);
        logmsg(msg);
        return -1;
    }

    return decrypt_binary_pid(binaryPath, pid, outputPath);
}

// ─────────────────────────────────────────────────────────────────────────────
// Locate the process that actually has this image loaded, then decrypt from it.
//
// App extensions are separate processes: PlugIns/Foo.appex/Foo is loaded by the
// extension's own process, not by the host app. Matching only against the host
// pid therefore always fails for encrypted extensions.
//
// 轻量探测：这个进程里有没有加载我们这张图（按 LC_UUID 匹配一次即可，
// 不做任何页读取）。用于附属 Mach-O 的全进程回退里先筛掉无关进程。
//   1 = 已加载；0 = 没加载；-1 = 无法判断（进程没了/非 Mach-O）
static int is_encrypted_in_process(const char *binaryPath, pid_t pid) {
    uint8_t *buf = NULL;
    uint64_t size = 0;
    if (refile(binaryPath, &buf, &size) != 0) return -1;

    struct macho_ctx ctx;
    if (parse_macho(buf, size, &ctx) != 0 || !ctx.has_uuid) { free(buf); return -1; }
    free(buf);

    uint64_t proc = procbypid(pid);
    if (proc == 0) return -1;
    uint64_t task = taskbyproc(proc);
    if (task == 0) return -1;
    uint64_t vmMap = task_get_vm_map(task);
    if (vmMap == 0) return -1;

    uint64_t addr = 0;
    uint64_t slice_text_off = (ctx.text_fileoff > ctx.fat_offset)
                              ? (ctx.text_fileoff - ctx.fat_offset) : 0;
    if (find_text_segment_in_vm_map(vmMap, slice_text_off, ctx.uuid, true, &addr) == 0)
        return 1;

    // fat 包里真正加载的可能是别的切片，逐个试一遍。
    uint8_t *fbuf = NULL; uint64_t fsize = 0;
    if (refile(binaryPath, &fbuf, &fsize) != 0) return 0;
    uint32_t m = *(uint32_t *)fbuf;
    int rc = 0;
    if ((m == FAT_MAGIC || m == FAT_CIGAM) && fsize >= sizeof(struct fat_header)) {
        uint32_t narch = OSSwapBigToHostInt32(((struct fat_header *)fbuf)->nfat_arch);
        uint8_t *ents = fbuf + sizeof(struct fat_header);
        for (uint32_t i = 0; i < narch && i < SK_MAX_SLICES && rc == 0; i++) {
            struct fat_arch *a = (struct fat_arch *)(ents + (size_t)i * sizeof(struct fat_arch));
            uint32_t ct = OSSwapBigToHostInt32(a->cputype);
            uint32_t off = OSSwapBigToHostInt32(a->offset);
            uint32_t asz = OSSwapBigToHostInt32(a->size);
            if (ct != CPU_TYPE_ARM64 || off == 0 || asz == 0) continue;
            if ((uint64_t)off + asz > fsize) continue;
            struct macho_ctx c;
            if (parse_macho(fbuf + off, asz, &c) != 0 || !c.has_uuid) continue;
            // 与 decrypt_to_output 完全同样的基准：切片内 __TEXT 偏移。
            uint64_t lc_text = (c.text_fileoff > off) ? (c.text_fileoff - off) : 0;
            if (find_text_segment_in_vm_map(vmMap, lc_text, c.uuid, true, &addr) == 0) rc = 1;
        }
    }
    free(fbuf);
    return rc;
}

int decrypt_binary_search(const char *binaryPath, pid_t preferredPid, const char *outputPath) {
    // Fast path: the process we were handed.
    if (preferredPid > 0 && decrypt_binary_pid(binaryPath, preferredPid, outputPath) == 0) {
        return 0;
    }

    // Derive the image name so matching processes can be tried first.
    const char *slash = strrchr(binaryPath, '/');
    const char *imageName = slash ? slash + 1 : binaryPath;

    int count = 0;
    proc_entry_t *list = proclist(imageName, &count);
    if (list && count > 0) {
        for (int i = 0; i < count; i++) {
            if (list[i].pid <= 0 || list[i].pid == preferredPid) continue;
            if (decrypt_binary_pid(binaryPath, list[i].pid, outputPath) == 0) {
                free_proclist(list);
                return 0;
            }
        }
    }
    if (list) free_proclist(list);

    // 附属 Mach-O（框架 / appex）先按映像名找进程，命中不了再按宿主 bundle id
    // 的短名找一层。大型 App 的框架由宿主进程直接 dlopen，"映像名"和
    // 进程名（可在 Info.plist 里自定义）经常对不上，只差这一层就全失败。
    if (count == 0 || list == NULL) {
        int cnt2 = 0;
        proc_entry_t *all = proclist(NULL, &cnt2);
        if (all && cnt2 > 0) {
            // 先轻量筛一遍：跳过我们自己和明显不可能加载它的系统线程，
            // 免得对 200 个进程各做一次 vm_map 全遍历。
            pid_t self = getpid();
            for (int i = 0; i < cnt2; i++) {
                if (all[i].pid <= 0 || all[i].pid == self || all[i].pid == preferredPid) continue;
                if (all[i].name[0] == '\0') continue;
                if (is_encrypted_in_process(binaryPath, all[i].pid) != 1) continue;
                if (decrypt_binary_pid(binaryPath, all[i].pid, outputPath) == 0) {
                    free_proclist(all);
                    return 0;
                }
            }
        }
        if (all) free_proclist(all);
    }

    // Deliberately no exhaustive scan of every process: each attempt walks the
    // target's vm_map and reads pages through the kernel, so trying ~200
    // processes would take minutes. If the image is not loaded under a matching
    // process name it is simply not running, and cannot be decrypted.
    int log_rc = -1;
    (void)log_rc;
    return -1;
}

int decrypt_app(const char *bundlePath, const char *executableName, const char *outputPath) {
    char execPath[1024];
    snprintf(execPath, sizeof(execPath), "%s/%s", bundlePath, executableName);
    return decrypt_binary(execPath, executableName, outputPath);
}
