# 内核缓存获取（panic 重启）修复说明

目标：**只修「获取偏移量 / 运行内核缓存」这一步导致内核 panic 的问题**，不碰
砸壳、降级、进程管理等其他模块。仅改两个文件：`AppDump/kexploit/offsets.m`、
`AppDump/kexploit/utils.m`。

---

## 1. 为什么会 panic

1. **获取过程本身写内核**
   旧获取路径里有 vnode 重定向（`vn_fileredirect` → `ds_kwrite64(vnode +
   v_data)`）。目标路径 / 结构体假设任一不成立，下一次访问就是野指针 →
   panic → 重启。

2. **拿到不匹配的 kernelcache**
   校验只看前两个字节 `30 84`。其它设备 / 其它 build 的 kernelcache，
   或者**被截断**的下载（IM4P 外层长度大于文件实际长度），都会通过校验，
   `xpf` 照样能解析，但解析出的 `kernproc` / `rootvnode` / `t1sz_boot`
   全是错的。后续任何 `kread/kwrite` 落在内核区间外：

   ```
   panic: copy_validate(0x16b1e1f5c, 0xfffffbfdd50323df, 4) - kaddr not in kernel
   ```

3. **没有缓存也照样跑**
   `init_offsets()` 在 kernelcache 不存在时只 print 一行，仍然
   `xpf_start_with_kernel_path(<空/不存在>)`，于是偏移全 0 被当成"已解析"。

## 2. 修法（全部为只读文件 / 只发 HTTP）

`dlkcache()` 重写为固定顺序，**每一步都不写内核对象**：

| 顺序 | 来源 | 条件 |
| - | - | - |
| 1 | `Documents/kernelcache` | 内容校验 + `kernelcache.meta` 身份（`hw.machine\|kern.osversion`）匹配，且能成功 `resolvekernoffsets()` |
| 2 | `/private/preboot/<hash>/.../kernelcaches/kernelcache` | 只读复制；先目录枚举，拿不到再用 `kern.bootmanifest-thash`，读不到直接跳过 |
| 3 | `grab_kernelcache()` | libgrabkernel2 |
| 4 | `ipsw.me` 解析 URL → `download_kernelcache()` / `SKKernelcacheFetchForProduct()` | 直接按 build 取 |
| 5 | 整包顺序下载（NSInputStream，256KB chunk，不依赖 Range）→ 流式解 zip | 前面全失败时的兜底，下到 `NSTemporaryDirectory()`，解完即删 |

新增的校验 `kc_file_ok()`：
- 大小 ≥ 1 MB，头部 32KB 内出现 Mach-O 魔数，**或**是结构自洽的 IM4P
  （外层 SEQUENCE 的 DER 长度必须等于/不超过真实文件长度 —— 截断包直接拒）；
- 尾部不能全是 0（顺序下载中断的典型症状）。

`dlkcache()` 最后一道：**解析不出偏移同样当坏文件删掉**，不把半成品留给
下一次启动。

`init_offsets()`：没有 kernelcache 就直接返回，不再启动 xpf。

## 3. 编译

需要在 macOS / Xcode 上。CI 会在 push 后自动跑（`.github/workflows/build.yml`）。

`zlib` 系统自带，`-lz` 已由 Foundation 链带进来；`offsets.m` 新增了
`#import <sys/stat.h>` 与 `#include <zlib.h>`。若工程链接报
`_inflateInit2_` 未定义，在 Other Linker Flags 加 `-lz` 即可。
