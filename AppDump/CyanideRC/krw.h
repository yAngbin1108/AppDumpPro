//
//  krw.h  (shim)
//  AppDump
//
//  Cyanide 的 TaskRop 通过 krw.h 读写内核。本仓库对应的是 darksword.h 的
//  ds_* 系列，这里做一层薄映射，保留 Cyanide 原有的调用形式。
//

#ifndef krw_m
#define krw_m

#ifndef CY_KRW_H
#define CY_KRW_H

#import <stdint.h>
#import <stdbool.h>
#import "offsets.h"
#import "darksword.h"

#define BIT(b)           (1ULL << (b))
#define ONES(x)          (BIT((x))-1)
#define PTR_MASK         ONES(64-t1sz_boot)
#define PAC_MASK         (~PTR_MASK)
#define SIGN(p)          ((p) & BIT(55))
#define UNSIGN_PTR(p)    (SIGN(p) ? ((p) | PAC_MASK) : ((p) & ~PAC_MASK))

static inline bool is_kaddr_valid(uint64_t addr) {
    return (addr & 0xffff000000000000ULL) == 0xffff000000000000ULL;
}

static inline void kreadbuf(uint64_t addr, void *buf, uint64_t len) { ds_kread(addr, buf, len); }
static inline void kwritebuf(uint64_t addr, const void *buf, uint64_t len) { ds_kwrite(addr, (void *)buf, len); }
static inline uint16_t kread16(uint64_t kaddr) { return ds_kread16(kaddr); }
static inline uint32_t kread32(uint64_t kaddr) { return ds_kread32(kaddr); }
static inline uint64_t kread64(uint64_t kaddr) { return ds_kread64(kaddr); }
static inline void kwrite8(uint64_t kaddr, uint8_t val) { ds_kwrite8(kaddr, val); }
static inline void kwrite16(uint64_t kaddr, uint16_t val) { ds_kwrite16(kaddr, val); }
static inline void kwrite32(uint64_t kaddr, uint32_t val) { ds_kwrite32(kaddr, val); }
static inline void kwrite64(uint64_t kaddr, uint64_t val) { ds_kwrite64(kaddr, val); }
static inline uint64_t kread_ptr(uint64_t va) { return ds_kreadptr(va); }
static inline uint64_t kread_smrptr(uint64_t va) { return ds_kreadsmrptr(va); }
static inline void kwrite_zone_element(uint64_t dst, const void *src, uint64_t len) { ds_kwritezoneelement(dst, src, len); }

static inline void khexdump(uint64_t addr, size_t size) {
    uint8_t buf[16];
    for (size_t off = 0; off < size; off += 16) {
        ds_kread(addr + off, buf, 16);
        printf("%016llx: ", (unsigned long long)(addr + off));
        for (int i = 0; i < 16; i++) printf("%02x ", buf[i]);
        printf("\n");
    }
}

#endif /* krw_m */


#endif /* CY_KRW_H */