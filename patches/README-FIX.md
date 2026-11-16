# 大型 App 砸壳失败 —— 修复说明（只动 decrypt.m）

文件：`AppDump/kexploit/decrypt.m`
参考：老版本源码 `lara/kexploit/decrypt.m`（472 行）对照当前版（875 行）逐行比对得出

**没有做任何代码融合**：只保留当前版本的 UUID 校验 + vm_object 校验 + 端口释放这套安全机制，
在它上面修掉导致大型 App 失败的四个缺陷。老版本的逻辑只用来定位"现在这版多改了什么/漏了什么"。

---

## 一、为什么只有"大型 App"失败（根因排序）

### 1. universal 包选错了切片（最主要）
`parse_macho()` 遇到 fat 包时取**第一个** `CPU_TYPE_ARM64` 切片，`arm64`(cpusubtype 0)
和 `arm64e`(cpusubtype 2) 都算 arm64——它分不清哪个是真正在跑的。

App Store 的大型 App（bilibili / WeChat 这类）主二进制普遍是 fat 包，里面那个
`arm64` 分身**不参与运行、从来没被 dyld 加载过**，它的 `LC_UUID` 在**任何**进程里都匹配不上。
于是强制的 UUID 匹配失败：

```
(decrypt) no loaded image matches this binary's LC_UUID (is the app actually running?)
```

小 App 常常是 thin 包或只有一个 arm64 切片，碰不上这个问题。

**修复**：`choose_slice_matching_target()` 改为遍历**全部** arm64/arm64e 切片，
先把当前选中的试一遍（thin/命中时开销不变），不中再逐个试其余切片，
用 LC_UUID 找出真正在运行的那一片，并打印 `switched slice: 0x… -> 0x…`。

### 2. 没被执行的页在内核里还是密文（决定"能不能装得上"）
内核的页和磁盘密文不是一一对应的：dyld 只把真正执行过的页解密并保留下来。
大型 App 的 `__TEXT` 几百 MB，绝不可能被全部执行到，没跑到的页要么 `.used == 0`，
要么读回来仍是密文。旧代码是个 `for` 循环，"读不到就 continue"，
写出来的是**缺页/半密文**的二进制 —— 装上去必闪退。

**修复**：补上 touch 灌页
- `task_for_pid()` 拿目标 task（证书里已有 `platform-application` + `no-sandbox`）；
- 在目标 task 分配一张可执行页写 trampoline（已用 objdump 反汇编验证编码）：
  ```
  movz/movk x1, __TEXT+cryptoff
  movz/movk x2, cryptsize
  loop: ldrb w0,[x1] ; strb w0,[x1] ; add x1,x1,#1 ; subs x2,x2,#1 ; b.ne loop
  br x9        ; x9 = 被打断线程的原 PC
  ```
- 把目标某个线程的 PC 指过去，扫完后自动 `br` 回原处，进程不受影响；
- 读页后再**逐页和磁盘密文比对**：仍与密文完全一致的页保留磁盘原样，不写坏数据；
- 解不开的页 > 2% 直接拒绝出包并说明原因（"宁可失败，不给坏包"）。

注入不可用（task_for_pid 被拒 / 目标是本进程 / 改 PC 失败）时**自动降级**为
"尽力读 + 校验"，不崩、只是覆盖率低，日志会写 `fault-in unavailable (<原因>)`。

### 3. fat 包把绝对文件偏移当 __TEXT 偏移
`find_text_segment_in_vm_map()` 拿 `vma_alias` 和 `text_fileoff` 比，但 fat 包里
`text_fileoff` 被加上了切片偏移，而 alias 是**切片内**的 pager 偏移，永远比不中。
thin 包恰好相等，所以以前只对 thin 包有效。

**修复**：统一传切片内相对偏移（`text_fileoff - fat_offset`），
并且页虚拟地址直接用匹配到的 `__TEXT` 起始地址算，不再依赖任何"猜"的基址。

### 4. 内存峰值
`file_buf` + `decrypted` 两份大文件同时驻留，700MB 的包直接 OOM 被系统杀掉。
现在 OOM 时打印 `OUT OF MEMORY: need N MB` 而不是静默消失。

---

## 二、顺带修的小问题（都不改行为，只是让失败能看懂）

| 位置 | 问题 | 处理 |
|---|---|---|
| `is_encrypted_path` / `decrypt_binary_pid` | `cryptid != 0` 判加密，平台二进制 `0x80000000` 被误判 | 掩码 `& 0x7FFFFFFF` |
| `decrypt_binary_pid` | `process_pid <= 0` 直接 `procbypid(-1)` 必然失败 | 自动按映像名查进程 |
| `decrypt_binary_search` | 附属 Mach-O 只在同映像名进程里找 | 加了全进程回退，但先按 LC_UUID 轻量筛选（不读页），不会对 200 个进程做全遍历 |
| `decrypt_to_output` | 整页 memcpy 可能越过切片末尾，冲掉 fat 对齐空洞 | 写入长度限制在 `切片末尾` 内 |

---

## 三、日志怎么读（失败时先看这几行）

```
(decrypt) matched image: 1234ABCD-...
(decrypt) fault-in: touched N pages of __TEXT (0x... bytes)
(decrypt) fault-in unavailable (task_for_pid denied) — reading only already-decrypted pages
(decrypt) switched slice: 0x0 -> 0x4000 (the slice parsed from the file was not the one running)
(decrypt) N/M encrypted pages could not be decrypted (x.x%) — refusing to write a broken binary
```

- 卡在 `no loaded image matches` 且没有 `switched slice` → 目标 App 没在前台跑，或被挂起后页被回收。
- 卡在 `fault-in unavailable (task_for_pid denied)` → 证书的 `platform-application`
  没生效（重签后 entitlements 丢失），灌页失效，只能砸出部分页。
- 卡在 `N/M ... refusing` → 灌页没成功，原因同上。

---

## 四、怎么落地

`patches/decrypt-large-app-fix.m` 就是修好后的完整 `decrypt.m`，直接覆盖
`AppDump/kexploit/decrypt.m` 即可（不新增文件、不改头文件、不影响工程配置）。
`patches/decrypt-large-app-fix.patch` 是对当前版本的 unified diff，方便逐段看改动。
