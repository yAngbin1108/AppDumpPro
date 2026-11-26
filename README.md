<div align="center">
  <img src="AppDump.jpeg" width="150" alt="AppDump Logo">

# AppDump

**iOS 免越狱砸壳 · FairPlay 解密 · 自签提取 · IPA 管理**

[![Build](https://github.com/yAngbin1108/AppDumpPro/actions/workflows/build.yml/badge.svg)](https://github.com/yAngbin1108/AppDumpPro/actions/workflows/build.yml)
![Platform](https://img.shields.io/badge/iOS-16.0%20~%2018.7.1%20·%2026.0%20~%2026.0.1-blue)
![Chip](https://img.shields.io/badge/A12–A18%20·%20M1–M4-green)
![UI](https://img.shields.io/badge/界面-全中文-brightgreen)
![License](https://img.shields.io/badge/license-AGPL--3.0-lightgrey)
</div>

---

> 本 README 按 [test](https://github.com/yAngbin1108/test) 仓库当前源码（2026-11-26，main @ `5d7919d`）描述；仓库里的 `AppDump-source.zip` 是 2026-11-17 的源码快照，功能说明以 test 源码为准。

不需要越狱、不需要电脑，在手机上直接完成 FairPlay 砸壳与自签应用提取。产物是标准 IPA，可直接交给 ESign / AltStore / Sideloadly 等工具重签安装。

砸壳提供**两条互不依赖的路线**，可在「App 解密」页顶部随时切换：

| 引擎 | 做法 | 前提 |
| - | - | - |
| **A · 内核砸壳** | 用运行时内核漏洞读写内核，从目标进程的映射里把已解密页读出来 | 需要漏洞利用 + 初始化系统 |
| **B · FairPlay** | 调用 `mremap_encrypted`（cryptid 2），由 fairplayd 按 `SC_Info` 里的授权解密 | 不需要漏洞链，只需要 Apple ID 授权（或原始加密 IPA）；读取已安装应用列表仍需初始化系统 |

## 界面一览

底部默认四个图标标签，日志页与文件页都能在设置里开关：

| 标签 | 内容 |
| - | - |
| 内核 | 漏洞利用、内核缓存、初始化系统（VFS / 沙盒逃逸）、实时日志 |
| App 解密 | 应用解密（A/B 引擎）、IPA 管理、砸壳 / 提取产物导出 |
| 工具 | 进程管理、修复写权限、应用降级、阻止更新、去除设备限制、IDFA、Keychain |
| 文件 | 带路径标签的递归文件浏览器，可直达任意 App 容器（设置里可隐藏） |
| 日志 | 「日志显示方式」设为「标签页」时出现；另有「工具栏」与「内核页内嵌」两种 |

## 功能一览

| 功能 | 入口 | 能力来源 |
| - | - | - |
| **内核砸壳（A 引擎）** | 「App 解密」→ 引擎 A → 砸壳 | [lara](https://github.com/rooootdev/lara) 的 DarkSword 内核读写 + 解密模块 |
| **FairPlay 砸壳（B 引擎）** | 「App 解密」→ 引擎 B | 基于 [mengangs/ipadn](https://github.com/mengangs/ipadn) 的 FairPlayCore（GPL-2.0-or-later）+ 本仓库解密流水线 |
| **自签应用提取** | 「App 解密」→ 提取 | 本仓库实现（`cryptid = 0` 免砸壳直拷） |
| **IPA 管理器** | 「App 解密」→ IPA | 本仓库实现 |
| **应用目录直达** | 点应用行 → 操作面板 | 参考 [blade](https://github.com/nssxhtq4qs-blip/blade) 的应用浏览设计 |
| **文件管理器（路径标签）** | 「文件」或应用行 → 目录 | lara 的 VFS namecache + 本仓库多标签实现 |
| **进程管理 / 修改内存** | 「工具」→ 系统 → 进程管理 | [blade](https://github.com/nssxhtq4qs-blip/blade) 的 `proclist` / `killproc` / 内存编辑器 |
| **修复写权限** | 「工具」→ 系统 → 修复写权限 | [blade](https://github.com/nssxhtq4qs-blip/blade) 的探针重放 + `apfs_own` 方案 |
| **应用降级** | 「工具」→ 系统 → 应用降级 | 本仓库实现（SpringBoard 内驱动 StoreKitUI） |
| **阻止更新** | 「工具」→ 系统 → 阻止更新 | 本仓库实现（installd placeholder 标记） |
| **去除设备限制** | 「工具」→ 去除设备限制 | 本仓库实现（打包时改写 `MinimumOSVersion`） |

## 各功能说明

### 内核页：漏洞利用 / 内核缓存 / 初始化系统

1. **运行漏洞利用** —— DarkSword（CVE-2024-44133）拿内核读写。偏移量不完整时不会带病执行，会先提示重新获取内核缓存。
2. **获取内核缓存** —— 本地已有 `Documents/kernelcache` 时直接解析，不碰 preboot、不下载；没有缓存时先经 VFS 重定向从 `/private/preboot` 拷出系统缓存，再交给 `dlkcache()`：优先用自带的 `otarange` 发 Range 请求，从 ipsw.me 查到的 IPSW 里只读尾部 zip64 索引和 `kernelcache.release.*` 那一个条目（约 17 MB，流式解压），失败才回退 `libgrabkernel2`。文件头必须是 Mach-O / `IM4P` / DER / LZFSE（`bvx*`）之一，否则删除并在下次重新下载；解析不出完整偏移量时不会带病跑漏洞利用。
3. **初始化系统** —— 两条通道：VFS（内核 namecache 直接读目录）与沙盒逃逸（SBX）。默认「混合」模式：读走 SBX、写回退 VFS；也可在设置里切换为只用其中一条。
4. **设置** —— 手动修改偏移量、导入 / 删除 kernelcache、保活（后台继续运行）、禁用日志分隔线、日志显示方式（工具栏 / 标签页 / 内核页内嵌）、文件管理器显示模式（UUID / Bundle ID / 应用名）、递归搜索，以及「在标签页中显示文件管理器」开关。

### A · 内核砸壳

针对 App Store 下载的加密应用。自动拉起目标 App → 从运行进程的内存页读取已解密内容 → 重写 `cryptid` → 打包 IPA。

同时递归扫描 bundle 内的**全部加密**附属 Mach-O：`Frameworks/*.framework`、`PlugIns/*.appex`、散落的 `.dylib`。App 扩展运行在自己的进程里，宿主 PID 并不是装载它的进程：`decrypt_binary_search` 先试宿主 PID，再按镜像名在进程表里找到真正装载它的进程；没在运行的扩展会明确跳过并提示「可先启动该扩展」。这也是能完整砸掉大型应用（例如 MCBE）的关键。

全程显示一条实时进度条（拷贝 0→30%、逐页解密 30→88%、打包 88→100%，按时间节流且只增不减，每份附属 Mach-O 占自己的一小格），整段任务持有一个后台断言，锁屏 / 切走不会停在半路；打包走流式 ZIP，单文件或偏移超过 4 GB 时自动写 ZIP64 字段。出包前按回读页与磁盘密文的差异统计，捕获到的解密字节不足 98% 就拒绝出包，而不是产出一个装上必闪退的 IPA。

产物：`Documents/Decrypted/<App>.ipa`

### B · FairPlay 砸壳

不碰内核，把「解密」这件事交还给系统：优先用 `PROT_READ` + `cryptid = 2` 映射调用 `mremap_encrypted`，由 `FairPlayIOKit` / `fairplayd` 按 `SC_Info` 里的授权解开；必要时再试 `READ|EXEC` / `cryptid = 1`，并叠加「补签名」「屏蔽 CPU subtype 高 8 位」，共 6 种模式组合。失败只返回 errno，不会重启设备。已安装应用列表需要先在「内核」页初始化系统才能读到；导入 IPA 则完全不需要漏洞链。

两种输入：

- **已安装的包** —— 直接把手机上安装目录里的 `.app` 拷到暂存区解密。磁盘上是密文，但安装目录里本来就有 `SC_Info` 授权，所以既不需要 IPA，也不需要应用先跑起来；映射时优先指向**原始安装路径**的那一份（fairplayd 按路径认授权），失败才回退暂存副本。
- **导入加密 IPA** —— 从别处下载的加密包，导入后解密。

要点：

- **面板**：搜索已安装应用与来源 IPA、一键「检查运行环境」（App Group / App 包内暂存 / Documents 的可写性与签名授权）、实时进度条（阶段 + 百分比 + 明细）、取消 / 强制结束任务、清除结果、完成后直接分享。
- **任务**：跑在独立的后台 job 里，**离开本页不会中断**，回来还能看到进度和结果；期间申请后台执行时间 + 静音保活，进度与日志合批（每 0.15 秒）推给界面，日志只留最近 300 行。看门狗每 15 秒检查一次，超过 2 分钟没有任何进度就标成卡死并提供「强制结束任务」。
- **判据与残段**：以纯熵 + 字节变化判断是否真解开（密文熵 > 7.9 → 明文 < 7.5、下降 ≥ 0.5）；`cryptid != 0` 但 `cryptsize = 0` 的切片只清标志。遇到「假加密壳」（重签剥壳，正文与声明区间都是明文）直接清 `cryptid` 出包；遇到 **iOS 17 新商店布局**（正文以明文分发、只剩 0x1000 左右一小段真密文，且 `cryptoff` 只按 4 KB 对齐），改用对齐到整页的残段解密，**只把声明区间内的字节写回**，页内其它明文不动——否则清了标志却留下密文，装上执行到那一页必崩。残段也解不开时会明确警告「这份包装上大概率闪退，重下原包或改用 A · 内核砸壳」。
- **应用包体检**：解密前先在日志里摊开这份包的来历——`embedded.mobileprovision`、`iTunesMetadata.plist`（iOS 17 起可能落在容器目录，暂存副本与原始安装目录都查）、容器元数据、`CodeResources`、主程序签名结构（能识别「签名段被清零」）与文件时间线，用来区分商店原装包和被重签 / 改壳过的落地副本。
- **产物处理**：结果汇总解密 / 明文 / 失败数、Mach-O 数、耗时与逐条目校验；仍有加密切片的产物标记 `PARTIAL`。可选「剔除解不开的扩展」（默认关闭）：把整包解不开的 `.appex` 从产物里整包移除，主程序与框架不受影响。打包走流式 ZIP（含 ZIP64），解包前会校验路径安全、体积上限与剩余空间。
- **失败诊断**：按 errno 与失败路径分类，区分「账号没有授权」「SINF / 版本对不上导致 ENOMEM」「`cryptoff` 非 16 KB 页对齐」「内核已解开但本地熵判据判否」，不会一律把用户赶去 App Store 登录。
- **暂存位置**：优先用签名授权的 App Group 容器，没有时可在界面里允许退到 App 包内（运行结束自动删除）；两者都不可用才落到 Documents，fairplayd 通常会拒绝。
- 用哪个 Apple 账号下载的，就要让那个账号在系统「App Store」里登录过一次，否则 fairplayd 没有解密授权。

产物写入 `Documents/Decrypted`，文件名带 `-fairplay`（不完整时 `-fairplay-PARTIAL`），可在「IPA」页导出。

### 自签应用提取

AltStore / ESign / Feather / Sideloadly 安装的应用，Mach-O 里 `cryptid = 0`，本来就没有加密，无需砸壳。列表中以绿色「未加密」标识，点击即可原样拷出 bundle 并打包。

不进内核、不拉起目标应用、无需其正在运行，秒级完成。

产物：`Documents/Extracted/<App>.ipa`

### IPA 管理器

集中管理所有砸壳与提取产物，不必再去系统「文件」里手动翻找清理：

- 按修改时间倒序展示，标注来源（已砸壳 / 已提取）、大小、日期
- 管理模式支持多选、全选、删除所选、一键清空全部（二次确认）
- 非编辑模式点击任意条目直接呼起分享面板；超过 1.5 GB 的产物请在该页手动导出
- 应用列表中已存在产物的应用会显示蓝色「已生成」徽章，避免重复劳动
- 两条砸壳路线写出产物后都会立即通知本页刷新

### 应用目录直达

在应用列表点击任意一行，弹出操作面板：

| 选项 | 作用 |
| - | - |
| 主程序目录 (.app) | 打开文件管理器并定位到该应用 bundle |
| Group 目录 | 反查 App Group 容器并进入 |
| 数据目录 | 反查数据容器并进入 |
| 砸壳 / 提取 | 按加密状态执行对应操作 |

容器路径通过 `MCMMetadataIdentifier` 反查，VFS 与沙盒逃逸两条通道自动回退。

### 文件管理器（路径标签）

按 blade 的交互重做的文件浏览器：

- **路径标签**：底部一排 chip，每个标签记住自己的路径与已下钻的子目录，切回来原地恢复；长按 chip 可复制路径 / 重命名 / 关闭，导航栏「＋」菜单里可「用当前路径新建标签」。
- **底部状态栏**：当前剪贴板内容（文件名）与当前目录条目数（`N 项`），进子目录时依然可见。
- **导航栏**：左「上一级」、中间完整路径、右侧「＋」菜单 —— 上传文件、新建文件夹 / 文件、跳转到 `/var`、App 沙盒 (Documents)、App 容器根目录、回到根目录、用当前路径新建标签、路径标签面板、粘贴（普通 / 替换）、A-Z / Z-A 排序、显示 / 隐藏隐藏文件、文件管理器信息、刷新。
- **行副标题**：目录显示「N 项 · 修改时间」，文件显示「大小 · 时间」。
- **条目菜单**：拷贝、显示简介、分享、重命名、用剪贴板替换、修改权限、修改所有者、删除。
- **写权限自愈**：新建 / 重命名 / 粘贴 / 删除等落盘操作需要沙盒逃逸（SBX）就绪；遇到 `EACCES` / `EPERM` 时先在内核里把父目录改成 `501:501`（第二轮改为整棵容器树），再立刻探一次并按需重放沙盒策略，最多重试 3 轮；仍失败会明确提示去「工具 → 修复写权限」，不再静默失败。列目录被拒时也会先恢复策略再重试一次。

> 说明：文件管理器的目录列表按「设置 → 漏洞利用」选的通道走——混合 / 沙盒模式直接 `FileManager` 枚举（被拒会先恢复权限再重试一次），纯 VFS 模式走内核 namecache（未进缓存的目录可能显示为空，点刷新即可）。VFS 优先、失败回退 `FileManager` 的双通道是**应用列表**用的，不是文件管理器。

### 进程管理 / 修改内存

遍历内核 `allproc` / `kernproc` 链表列出全部进程（名称 / PID / UID / 内核地址 `kaddr`），支持按名称或 PID 过滤。每行的省略号菜单：

- **修改内存** —— 打开内存编辑器：按数值搜索 / 二次筛选、锁定数值，或「转到地址」（支持 `0x… + 偏移`）查看十六进制并改写
- **结束进程** —— 确认后杀掉目标（遍历 threads 并校验归属后再写，不是盲写）
- **复制 PID / 复制 UID**

枚举与杀进程全程持内核锁，和砸壳、远程调用互斥，避免内核原语并发。枚举在后台线程执行，不阻塞界面。

> 结束系统关键进程可能导致注销或内核不稳定，请谨慎操作。

### 修复写权限

沙盒逃逸只解除 MAC（sandbox）限制；容器内文件仍要过普通 UNIX 属主检查，`.app` 里的文件通常不属于本进程 uid，所以 `open(O_WRONLY)` 依然 `EACCES`。本功能分两层：

1. **沙盒策略守护** —— 在 `/private/var/mobile/Library/Preferences/` 与 `/private/var/mobile/Library/` 两条特权路径上做真实探针（先 `unlink` 再 create / write / unlink），每 7 秒检查一次；每次真实落盘后立刻补探一次，回前台也立即补一次，不用等下一个 tick。策略被内核冲掉时只**重放那一次策略写**（不重跑漏洞利用），连续失败 5 次则自动关掉自动修复，并在「最近事件」里提示手动点「修复写权限」。守护在逃逸成功后无条件启动（内核原语尚未就绪时定时器照装，tick 内部自己重试）。
2. **容器属主改写** —— 沿 `vnode → v_data → apfs_fsnode` 在内核里把属主改写为 `501:501`（mobile）。单路径修复时还会补上属主读写位（`apfs_mod` 保留文件类型位 `S_IFMT`）；递归整树只改 uid/gid，不动权限位。只允许 `/var`、`/private/var` 下的路径（字面路径与 `realpath` 都要通过白名单），递归时跳过 `_CodeSignature` 与 `SC_Info`。写 uid/gid 前先核对 `apfs_fsnode` 里的 `uid` / `gid` 与 `stat()` 是否一致（**gid 也验**），单独改权限位时再核对 `mode`；不一致就放弃，避免在错误结构上乱写。递归遍历持全局递归锁，文件管理器里被权限拒绝的写操作走的也是同一套（见上节）。

界面顶部显示探针状态（正常 / 不可写 + errno）、修复成功次数、连续失败次数和最近事件，可关闭「自动修复」或立即探测一次；下方可以指定路径 / UID / GID 单独改属主，或对一个目录做递归 chown。

> 限制：这只让**文件可写**。修改 `.app` 内的 Mach-O 会破坏签名，AMFI 会拒绝加载——改数据文件、资源、plist 是安全的，别指望改过的可执行文件还能启动。

### 应用降级

把已安装的 App Store 应用回退到任意历史版本。

**流程**：进入页面自动列出本机已安装应用 → 点击某个应用在该行下方展开版本列表 → 选择目标版本 → 确认后提交。

**版本信息来自哪里**：通过 iTunes lookup 逐个国家/地区试查获得 trackId（一个应用可能只在部分区域上架），再拉取该应用的完整版本历史，包含版本号、内部版本 ID、发布日期与包大小。版本来源可在「版本来源」页自行增删、恢复默认：填 https 模板（用 `{id}` / `{appId}` 代表 App Store 数字 ID）与容器键（留空表示根数组），字段名按固定别名兼容 `external_identifier` / `bundle_version` / `build` / `created_at` / `size`；多个来源并发请求后合并去重，单个来源失败只是少几条记录。某次刷新全部来源失败且本地有过期缓存时，会保留旧列表并标注「离线缓存」，不会把列表清空。

**降级如何生效**：只保留注入 SpringBoard 这一条路（本进程模式已移除）：在系统 SpringBoard 进程内驱动 StoreKitUI 的购买流程，用目标版本的 `appExtVrsId` 构造购买参数，并优先注入该应用真实的 iTunes lookup 条目（含 trackId / bundleId 等字段）；只有拿不到或解析失败时才回退到 `{_itemOffer: trackId}` 兜底字典，此时购买请求可能因为缺少应用 id 被静默丢弃。最终让 App Store 下发该版本而非最新版。失败会分类显示「为什么失败」：无法附着 SpringBoard 时把 RemoteCall 的真实原因（`kcd_last_attach_error()`）写出来，StoreKitUI 加载 / 构造请求失败、注入代码异常、超时、版本来源全挂各有对应建议，不再只丢一个错误码。

前提：

- 当前 Apple ID 此前下载过该应用
- 目标版本仍需在 App Store 侧可下载（过老的版本可能已被回收）
- 苹果随时可能调整这一机制

列表中标「App Store」的应用可降级；标「签名」的是侧载应用，没有 App Store 下载记录，无法降级。

### 阻止更新

让指定的应用不再出现在 App Store 的更新列表中，适合想长期停留在某个版本、又不想手动忽略更新的场景。

**原理**：向安装服务 `installd` 注入，在 `.app` 的父目录（容器目录）里建立一个 `com.apple.mobileinstallation.placeholder` 占位目录并 `chmod 0000`。安装服务会认为该应用「正在安装中」，从而跳过它的更新请求。支持批量勾选，也可随时解除（`chmod 0755` 再 `rmdir`）。

**首次使用会提示等待**：`installd` 平时处于休眠，需要去 App Store 点任意应用「获取」来唤醒它；代码每 2 秒重试一次附着，最多约 61 次（约 2 分钟）。按提示操作后回到本页面重试即可。

### 其他工具

- **去除设备限制**：打包 IPA 时改写 `Info.plist` 的 `MinimumOSVersion`（10.0 / 12.0 / 13.0 / 14.0 / 15.0 / 16.0 / 17.0 / 18.0 八档可选，没有 11.0）并去掉设备能力要求，老系统也能装。
- **显示当前广告标识 (IDFA)**：只读显示；全 0 说明「允许 App 请求跟踪」关闭或 ATT 尚未授权；SDK 缺少 AdSupport 时会明确提示读不到。
- **刷新并清理本 App 的 Keychain**：`SecItemDelete` 遍历五类条目，让系统重新生成。

> 精细化权限管理、强制允许粘贴、ATT 重置、系统 Keychain 备份等功能依赖 `tccd` / `securityd` 专属保护的数据库，在自签 + 沙盒逃逸环境下读不到，已从界面移除。

## 使用流程

```text
1. 「内核」→ 运行漏洞利用（进度 100%，状态变 ✓）
2. 首次使用时 → 获取内核缓存（或「设置」→ 导入内核缓存）
3. 「内核」→ 初始化系统（VFS + SBX 均变 ✓）
4. 「App 解密」→ 选择引擎：
     A · 内核砸壳 → 橙色「已加密」的应用 → 砸壳
     B · FairPlay  → 已安装的包，或导入加密 IPA → 解密
     • 绿色「未加密」→ 提取
5. 「App 解密」→ IPA → 分享或清理产物
6. 「工具」→ 应用降级 → 选应用 → 选版本 → 降级
7. 「工具」→ 阻止更新 → 勾选应用 → 阻止（首次需去 App Store 唤醒 installd）
```

## 支持范围

- **系统版本**：iOS 16.0 ~ 18.7.1、iOS 26.0 ~ 26.0.1
- **芯片**：A12 及以上，含 M1 ~ M4 系列 iPad
- **不支持**：带 MIE 的 A19 机型（`iPhone18,x`，代码里以机型串判定）直接拒绝运行；M5 及更新芯片尚未适配
- **越狱要求**：无。A 路线权限由运行时内核漏洞（CVE-2024-44133，DarkSword）挣取；B 路线不需要漏洞

### 关于 M 系列与大包

- **内核地址窗口**按芯片取：iPhone 与 M 系列 iPad 的 `VM_MIN_KERNEL_ADDRESS` 不同，写死任何一个都会把内核映射当用户映射解析（砸壳遍历 `vm_map` 时最危险）。偏移量解析时会打印实际取值。
- **芯片家族常量**用真实的 `CPUFAMILY_*` 值（A17 Pro `0x2876f5b5`、M3 `0xfa33415e`、M4 `0x6f5129ac`、A18 `0x72015832` 等），不再是占位的 `0x81 / 0x82`——那种占位值永远不匹配，所有家族分支会被静默跳过。
- **线程 / task 结构布局**不靠猜：拿本进程的 task 当样本做运行期自校准（遍历 `task->threads` × thread 链表 × `upcb`，只留下 pc/sp 落在本进程 `vm_map` 里的那组），写之前再用目标 `vm_map` 复核。
- **fat / universal 二进制**：A 引擎在 FAT 头里取第一个 `CPU_TYPE_ARM64` slice，并把 `cryptoff` / `__TEXT` 文件偏移折算回整文件（加上 fat offset）；B 引擎则遍历 FAT 里全部 64 位 slice，逐个解密、逐个清 `cryptid`。`CPU_TYPE_ARM64` 同时涵盖 arm64 与 arm64e，不会因一个 slice 的 `cryptid = 0` 让整个文件保持加密。
- **大包缺页**：没执行到的页在内核里仍是密文，出包前按回读页与磁盘密文的差异统计，捕获到的解密字节不足 98% 就拒绝出包，而不是产出一个装上必闪退的 IPA。
- **内核写与沙盒扩展校验**：所有内核写都按 32 字节块对齐做「读整块 → 改目标字节 → 写回整块」，避免越过 kalloc 对象尾部触发 `zone bound checks` panic；沙盒逃逸写扩展前会校验指针、清理僵尸槽，并在失败时换候选重试。

## 编译构建

仓库根目录以源码压缩包 + 补丁目录的形式保存：`AppDump-source.zip`（源码快照，最后更新于 2026-11-17）与 `patches/`（历史修复补丁，仅供参考）。本 README 按 [test](https://github.com/yAngbin1108/test) 仓库当前源码编写，因此文中的新增功能与修复（应用包体检、iOS 17 残段解密、实时进度条、写权限自愈等）不一定已包含在这个压缩包里；以 test 源码为准。

自带 GitHub Actions（macOS runner），push 到 `main` 或手动 `workflow_dispatch` 即自动产出未签名 IPA，产物名 `AppDump-ipa`。本地构建需 macOS + Xcode 16+：

```bash
unzip AppDump-source.zip -d src
cd src && ./build.sh          # Release -> build/AppDump.ipa
./build.sh --debug            # Debug（额外显示调试区块）
```

产物未签名，请用 ESign / Sideloadly / AltStore 等工具自签后安装。

## 项目结构

```text
src/AppDump/
├── AppDump.swift            入口、标签页、文件选择器修正
├── classes/                 全局状态机（AppDumpmgr）、日志（合批 + 有界）、流式 ZIP（含 ZIP64）
├── views/
│   ├── app/                 内核页、App 解密（A/B 引擎 + IPA 管理）、FairPlay 面板、日志、设置 / 偏移量 / 致谢
│   ├── fm/                  文件管理器（路径标签、目录视图、文件信息、操作辅助）
│   └── tools/               进程管理、内存编辑、写权限、降级、版本来源、阻止更新
├── tools/                   vfsfs、writeperm、fairplayjob / fairplaydecrypt / fpbundlediag、
│                            decryptprogress、downgrademgr、blockupdates、keychainmgr、
│                            installrestrict、azindex、MemoryEditor、AppDumpKernelLock
├── fairplay/                FairPlayCore（Mach-O / 切片扫描、SINF、mremap_encrypted、
│                            假加密壳与 iOS 17 残段解密、纯熵判据）
├── funcs/                   内核缓存获取与解析、保活、越狱检测、设备判定
├── kexploit/                darksword、offsets、decrypt、otarange（IPSW Range 下载）、
│                            kcdowngrade / kcblock、persistence
│   ├── TaskRop/             PAC / 线程 / VM / 异常端口原语
│   └── pe/                  vnode、apfs、sbx / vfs 沙盒策略内核原语
├── PartyUI/                 界面组件与主题
└── lib/choma/               内核缓存（Mach-O / IM4P）解析
```

> 上面只画 `src/AppDump/` 子树；源码根目录另有 `build.sh` / `ipabuild.sh` / `scripts/` / `.github/workflows/build.yml` / `source.json` 等（AppDumpPro 仓库里对应 `AppDump-source.zip` 与 `patches/`）。

## 注意事项

- 砸壳需要目标应用能被正常拉起，启动失败的应用无法用 A 路线解密；B 路线不依赖应用运行状态
- FairPlay 路线的暂存路径很关键：优先 App Group 容器，其次 App 包内（需手动允许），落到 Documents 时 fairplayd 通常直接拒绝
- 若砸出的 IPA 安装后闪退，先删除重装该应用再试；B 路线日志若出现「残段也解不开」或「被重签 / 改壳过的落地副本」提示，请从 App Store 重下原包再砸，或改用 A 引擎
- 「获取内核缓存」优先使用本地已有缓存；缓存文件无效时会先删除，下一次运行才重新下载
- 降级依赖 App Store 的版本下发机制，并非所有应用都可用；侧载应用没有 App Store 记录，无法降级
- 阻止更新首次需唤醒 installd，按界面提示去 App Store 点一次「获取」即可
- 文件管理器的新建 / 重命名 / 粘贴 / 删除等写操作需要沙盒逃逸（SBX）就绪，纯 VFS 模式下这些按钮会明确提示不可用
- 结束系统关键进程、改写内核结构都可能导致注销或内核不稳定，请确认目标再操作

## 致谢与能力来源

本项目并非从零实现，核心能力来自以下开源项目，特此注明出处：

| 项目 | 提供的能力 |
| - | - |
| **[rooootdev/lara](https://github.com/rooootdev/lara)** | 整体框架、DarkSword 内核读写、VFS / 沙盒逃逸、内核砸壳主体、SwiftUI 界面骨架 |
| **[mengangs/ipadn](https://github.com/mengangs/ipadn)** | `FairPlayCore`：`mremap_encrypted`（cryptid 2 / 1 模式）、Mach-O 切片扫描、SINF 复制；GPL-2.0-or-later，与 AGPL 兼容。本仓库补了假加密壳识别、iOS 17 残段解密与纯熵判据 |
| **[wh1te4ever/darksword-kexploit-fun](https://github.com/wh1te4ever/darksword-kexploit-fun)** | CVE-2024-44133 内核漏洞利用实现 |
| **[nssxhtq4qs-blip/blade](https://github.com/nssxhtq4qs-blip/blade)** | 进程管理（`proclist` / `killproc`）、修复写权限（探针重放 + `apfs_own` 改写 fsnode 属主）、应用目录浏览交互、内核缓存网络直连与重定向下载 |
| **[arandomdev/ChOma](https://github.com/arandomdev/ChOma)** | 内核缓存解析 |

> 应用内「设置 → 致谢」页按个人列出 11 位贡献者，与上表按项目归类的口径不同。

本仓库在其之上完成的工作：自签应用免砸壳提取、FairPlay 解密流水线与独立后台任务（实时进度 / 看门狗 / 运行环境自检）、应用包体检与时间线、iOS 17 商店布局残段解密、可选剔除解不开的扩展、流式 ZIP64 打包、IPA 管理器（多选 / 全选 / 清理 / 去重提示）、应用操作面板、带路径标签的文件管理器（写权限自愈）、进程内存编辑、写权限双层守护、内核写 32 字节对齐、**应用降级**（含可配置版本来源与失败原因分类）、**阻止更新**、去除设备限制、全中文化、Apple 风格界面重构、M 系列与大包适配。

## License

遵循上游 lara 的 **AGPL-3.0** 协议（[许可证全文](https://github.com/rooootdev/lara/blob/main/LICENSE)）；`FairPlayCore` 来自 iPadn，按 **GPL-2.0-or-later** 授权，与 AGPL 兼容。

## 相关链接

- [lara 官方仓库](https://github.com/rooootdev/lara)
- [darksword-kexploit-fun](https://github.com/wh1te4ever/darksword-kexploit-fun)
- [blade](https://github.com/nssxhtq4qs-blip/blade)
- [iPadn / FairPlayCore](https://github.com/mengangs/ipadn)
- [test 源码仓库（本 README 的描述基准）](https://github.com/yAngbin1108/test)

---

<div align="center">

© AppDump · 2026 · [@yAngbin1108](https://github.com/yAngbin1108)

</div>
