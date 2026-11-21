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

不需要越狱、不需要电脑，在手机上直接完成 FairPlay 砸壳与自签应用提取。产物是标准 IPA，可直接交给 ESign / AltStore / Sideloadly 等工具重签安装。

砸壳提供**两条互不依赖的路线**，可在「App 解密」页顶部随时切换：

| 引擎 | 做法 | 前提 |
| - | - | - |
| **A · 内核砸壳** | 用运行时内核漏洞读写内核，从目标进程的映射里把已解密页读出来 | 需要漏洞利用 + 初始化系统 |
| **B · FairPlay** | 调用 `mremap_encrypted`（cryptid 2），由 fairplayd 按 `SC_Info` 里的授权解密 | 不需要漏洞链，只需要 Apple ID 授权（或原始加密 IPA） |

## 界面一览

底部五个标签（日志页可选）：

| 标签 | 内容 |
| - | - |
| 内核 | 漏洞利用、内核缓存、初始化系统（VFS / 沙盒逃逸）、实时日志 |
| 砸壳 | 应用解密（A/B 引擎）、IPA 管理、砸壳 / 提取产物导出 |
| 工具 | 进程管理、修复写权限、应用降级、阻止更新、去除设备限制、IDFA、Keychain |
| 文件 | 带路径标签的递归文件浏览器，可直达任意 App 容器 |
| 日志 | 在设置里把「日志显示方式」改成标签页时出现 |

## 功能一览

| 功能 | 入口 | 能力来源 |
| - | - | - |
| **FairPlay 砸壳（内核版）** | 「砸壳」→ 引擎 A → 砸壳 | [lara](https://github.com/rooootdev/lara) 的 DarkSword 内核读写 + 解密模块 |
| **FairPlay 砸壳（系统版）** | 「砸壳」→ 引擎 B | 本仓库实现（`mremap_encrypted` + fairplayd 授权） |
| **自签应用提取** | 「砸壳」→ 提取 | 本仓库实现（`cryptid = 0` 免砸壳直拷） |
| **IPA 管理器** | 「砸壳」→ IPA | 本仓库实现 |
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
2. **获取内核缓存** —— 按顺序尝试：本地已有缓存（直接用，不碰 preboot、不下载）→ `/private/preboot` 系统缓存 → `grab_kernelcache` 网络下载（ipsw.me + Range）→ 整包分段下载后流式解 zip。
   下载到的文件必须通过结构自校验（Mach-O 魔数，或 IM4P/DER 长度与文件长度一致且尾部非全 0），否则不采信；解析失败的旧缓存会被改名为 `.stale` 而不是直接删除，避免误删可用缓存。
3. **初始化系统** —— 两条通道：VFS（内核 namecache 直接读目录）与沙盒逃逸（SBX）。默认「混合」模式：读走 SBX、写回退 VFS；也可在设置里切换为只用其中一条。
4. **设置** —— 手动修改偏移量、导入 kernelcache、保活（后台继续运行）、日志显示方式（工具栏 / 标签页）、文件管理器显示模式与递归搜索。

### A · 内核砸壳

针对 App Store 下载的加密应用。自动拉起目标 App → 从运行进程的内存页读取已解密内容 → 重写 `cryptid` → 打包 IPA。

同时递归处理 bundle 内的**全部**附属 Mach-O：`Frameworks/*.framework`、`PlugIns/*.appex`、散落的 `.dylib`。App 扩展运行在自己的进程里，宿主 PID 匹配不上它的 `LC_UUID`，因此采用跨进程搜索定位——这也是能完整砸掉大型应用（例如 MCBE）的关键。

产物：`Documents/Decrypted/<App>.ipa`

### B · FairPlay 砸壳

不碰内核，把「解密」这件事交还给系统：对 cryptid 2 的映射调用 `mremap_encrypted`，由 `FairPlayIOKit` / `fairplayd` 按 `SC_Info` 里的授权解开。失败只返回 errno，不会重启设备。

两种输入：

- **已安装的包** —— 直接把手机上安装目录里的 `.app` 拷到暂存区解密。磁盘上是密文，但安装目录里本来就有 `SC_Info` 授权，所以既不需要 IPA，也不需要应用先跑起来。
- **导入加密 IPA** —— 从别处下载的加密包，导入后解密。

要点：

- 解密任务跑在独立的后台 job 里，**离开本页不会中断**，回来还能看到进度和结果；任务期间申请后台执行时间 + 静音保活。
- `cryptoff` 不是 16 KB 页对齐的二进制会先从页首映射（`slack` 补偿），这是有些 appex 一页都解不开的原因；日志里会标 `+slack0x…`。
- 优先用签名授权的 App Group 容器做暂存，没有时可在界面里允许退到 App 包内（结束后自动删除）；两者都不可用才落到 Documents，fairplayd 通常会拒绝。
- 有卡死看门狗：内核调用卡住时可强制结束任务。
- 用哪个 Apple 账号下载的，就要让那个账号在系统「App Store」里登录过一次，否则 fairplayd 没有解密授权。

产物同样写入 `Documents/Decrypted`，可在「IPA」页导出。

### 自签应用提取

AltStore / ESign / Feather / Sideloadly 安装的应用，Mach-O 里 `cryptid = 0`，本来就没有加密，无需砸壳。列表中以绿色 `Unencrypted` 标识，点击即可原样拷出 bundle 并打包。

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
| 修复写权限 | 递归修复该 bundle 的属主 |
| 砸壳 / 提取 | 按加密状态执行对应操作 |

容器路径通过 `MCMMetadataIdentifier` 反查，VFS 与沙盒逃逸两条通道自动回退。

### 文件管理器（路径标签）

按 blade 的交互重做的文件浏览器：

- **路径标签**：底部一排 chip，每个标签记住自己的路径与已下钻的子目录，切回来原地恢复；长按 chip 可复制路径 / 重命名 / 关闭，导航栏「＋」菜单里可「用当前路径新建标签」。
- **底部状态栏**：当前剪贴板内容（文件名）与当前目录条目数（`N 项`），进子目录时依然可见。
- **导航栏**：左「上一级」、中间完整路径、右侧「＋」菜单 —— 上传文件、新建文件夹 / 文件、跳转到 `/var`、App 沙盒 (Documents)、App 容器根目录、回到根目录、管理标签、粘贴（普通 / 替换）、排序、刷新。
- **行副标题**：目录显示「N 项 · 修改时间」，文件显示「大小 · 时间」。
- **条目菜单**：拷贝、显示简介、分享、重命名、用剪贴板替换、修改权限、修改所有者、删除。

> 说明：目录枚举优先走 VFS namecache，未缓存时会回退真实 `FileManager` 枚举；因此极少数未缓存的目录可能显示为空，点刷新即可。

### 进程管理 / 修改内存

遍历内核 `allproc` / `kernproc` 链表列出全部进程（名称 / PID / UID / 内核地址 `kaddr`），支持按名称或 PID 过滤。每行的省略号菜单：

- **修改内存** —— 打开十六进制编辑器，按地址查看 / 改写目标进程内存
- **结束进程** —— 确认后杀掉目标（遍历 threads 并校验归属后再写，不是盲写）
- **复制 PID / 复制 UID**

枚举与杀进程全程持内核锁，和砸壳、远程调用互斥，避免内核原语并发。枚举在后台线程执行，不阻塞界面。

> 结束系统关键进程可能导致注销或重启，请谨慎操作。

### 修复写权限

沙盒逃逸只解除 MAC（sandbox）限制；容器内文件仍要过普通 UNIX 属主检查，`.app` 里的文件通常不属于本进程 uid，所以 `open(O_WRONLY)` 依然 `EACCES`。本功能分两层：

1. **沙盒策略守护** —— 在 `/private/var/mobile/Library/Preferences/` 里做真实探针（create / write / unlink），每 7 秒检查一次。策略被内核冲掉时只**重放那一次策略写**（不重跑漏洞利用），连续失败 5 次则停止自动修复、改为提示手动点「修复写权限」。进后台时暂停守护，回前台恢复。
2. **容器属主改写** —— 沿 `vnode → v_data → apfs_fsnode` 在内核里把属主改写为 `501:501`（mobile），并补上属主写权限位。只允许 `/var`、`/private/var` 下的路径（字面路径与 `realpath` 都要通过白名单），递归时跳过 `_CodeSignature` 与 `SC_Info`。写之前会先核对 `apfs_fsnode` 与 `vnode` 的 layout，不一致就放弃，避免在错误结构上乱写；已经是 `501` 且可写则直接跳过。

界面顶部显示探针状态（正常 / 不可写 + errno）、修复成功次数、连续失败次数和最近事件；下方可以单独对一个目录做递归 chown。

> 限制：这只让**文件可写**。修改 `.app` 内的 Mach-O 会破坏签名，AMFI 会拒绝加载——改数据文件、资源、plist 是安全的，别指望改过的可执行文件还能启动。

### 应用降级

把已安装的 App Store 应用回退到任意历史版本。

**流程**：进入页面自动列出本机已安装应用 → 点击某个应用在该行下方展开版本列表 → 选择目标版本 → 确认后提交。

**版本信息来自哪里**：通过 App Store 查询接口逐个国家/地区试查获得 trackId（一个应用可能只在部分区域上架），再拉取该应用的完整版本历史，包含版本号、内部版本 ID、发布日期与包大小。版本来源可在「版本来源」页自行增删：填 https 模板（用 `{id}` / `{appId}` 代表 App Store 数字 ID）、容器键与字段映射，多个来源并发请求后合并去重，单个来源失败只是少几条记录。某次刷新全部来源失败且本地有过期缓存时，会保留旧列表并标注「离线缓存」，不会把列表清空。

**降级如何生效**：在系统 SpringBoard 进程内驱动 StoreKitUI 的购买流程，用目标版本的 `appExtVrsId` 构造购买参数，并注入该应用真实的 iTunes lookup 条目（不是伪造的 `_itemOffer` 字典，否则购买请求会因为没有应用 id 而被静默丢弃），让 App Store 下发该版本而非最新版。

前提：

- 当前 Apple ID 此前下载过该应用
- 目标版本仍需在 App Store 侧可下载（过老的版本可能已被回收）
- 苹果随时可能调整这一机制

列表中标「App Store」的应用可降级；标「签名」的是侧载应用，没有 App Store 下载记录，无法降级。

### 阻止更新

让指定的应用不再出现在 App Store 的更新列表中，适合想长期停留在某个版本、又不想手动忽略更新的场景。

**原理**：向安装服务 `installd` 注入，在应用目录下建立一个 `com.apple.mobileinstallation.placeholder` 占位目录并设为不可访问。安装服务会认为该应用「正在安装中」，从而跳过它的更新请求。支持批量勾选，也可随时解除（恢复权限并删除占位目录）。

**首次使用会提示等待**：`installd` 平时处于休眠，需要去 App Store 点任意应用「获取」来唤醒它。按提示操作后回到本页面重试即可。

### 其他工具

- **去除设备限制**：打包 IPA 时改写 `Info.plist` 的 `MinimumOSVersion`（10.0 ~ 18.0 可选）并去掉设备能力要求，老系统也能装。
- **显示当前广告标识 (IDFA)**：只读显示；全 0 表示「允许 App 请求跟踪」未开启。
- **刷新并清理本 App 的 Keychain**：`SecItemDelete` 遍历五类条目，让系统重新生成。

> 精细化权限管理、强制允许粘贴、ATT 重置、系统 Keychain 备份等功能依赖 `tccd` / `securityd` 专属保护的数据库，在自签 + 沙盒逃逸环境下读不到，已从界面移除。

## 使用流程

```text
1. 「内核」→ 运行漏洞利用（进度 100%，状态变 ✓）
2. 首次使用时 → 获取内核缓存（或「设置」→ 导入内核缓存）
3. 「内核」→ 初始化系统（VFS + SBX 均变 ✓）
4. 「砸壳」→ 选择引擎：
     A · 内核砸壳 → 橙色 Encrypted 的应用 → 砸壳
     B · FairPlay  → 已安装的包，或导入加密 IPA → 解密
     • 绿色 Unencrypted → 提取
5. 「砸壳」→ IPA → 分享或清理产物
6. 「工具」→ 应用降级 → 选应用 → 选版本 → 降级
7. 「工具」→ 阻止更新 → 勾选应用 → 阻止（首次需去 App Store 唤醒 installd）
```

## 支持范围

- **系统版本**：iOS 16.0 ~ 18.7.1、iOS 26.0 ~ 26.0.1
- **芯片**：A12 及以上，含 M1 ~ M4 系列 iPad
- **不支持**：A19 / M5 及以上（MIE 加密机型，`iPhone18,x` 直接判定不支持）
- **越狱要求**：无。A 路线权限由运行时内核漏洞（CVE-2024-44133，DarkSword）挣取；B 路线不需要漏洞

### 关于 M 系列与大包

- **内核地址窗口**按芯片取：iPhone 与 M 系列 iPad 的 `VM_MIN_KERNEL_ADDRESS` 不同，写死任何一个都会把内核映射当用户映射解析（砸壳遍历 `vm_map` 时最危险）。偏移量解析时会打印实际取值。
- **芯片家族常量**用真实的 `CPUFAMILY_*` 值（A17 Pro `0x2876f5b5`、M3 `0xfa33415e`、M4 `0x6f5129ac`、A18 `0x72015832` 等），不再是占位的 `0x81 / 0x82`——那种占位值永远不匹配，所有家族分支会被静默跳过。
- **线程 / task 结构布局**不靠猜：拿本进程的 task 当样本做运行期自校准（遍历 `task->threads` × thread 链表 × `upcb`，只留下 pc/sp 落在本进程 `vm_map` 里的那组），写之前再用目标 `vm_map` 复核。
- **universal 二进制**的每个 slice 拥有独立 `LC_UUID`，而 `CPU_TYPE_ARM64` 同时涵盖 arm64 与 arm64e。逐个候选 slice 校验、保留目标地址空间真正装载的那一个，避免「应用明明在前台运行却提示找不到已加载镜像」；大包的 `cryptoff` / `cryptsize` 也按 slice 内相对偏移计算。
- **大包缺页**：没执行到的页在内核里仍是密文，出包前逐页与磁盘密文比对，未解开的页超过 2% 就拒绝出包，而不是产出一个装上必闪退的 IPA。

## 编译构建

仓库根目录以源码压缩包 + 补丁目录的形式保存：`AppDump-source.zip`（完整源码）与 `patches/`（历史修复补丁，仅供参考）。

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
├── classes/                 全局状态机（AppDumpmgr）、日志（合批 + 有界）、zip
├── views/
│   ├── app/                 内核页、应用解密与 IPA 管理、日志、设置 / 偏移量 / 致谢
│   ├── fm/                  文件管理器（路径标签、目录视图、文件信息、操作辅助）
│   └── tools/               进程管理、内存编辑、写权限、降级、阻止更新、版本来源
├── tools/                   Swift 侧能力：vfsfs、writeperm、fairplayjob、downgrademgr…
├── fairplay/                FairPlayCore（Mach-O / IPA 解析、mremap_encrypted 调用）
├── funcs/                   内核缓存获取与解析、保活、越狱检测、设备判定
├── kexploit/                darksword 漏洞利用、offsets、decrypt、sbx / vfs / apfs
│   ├── TaskRop/             PAC / 线程 / VM / 异常端口原语
│   └── pe/                  vnode、apfs、沙盒策略内核原语
├── PartyUI/                 界面组件与主题
└── lib/choma/               内核缓存（Mach-O / IM4P）解析
```

## 注意事项

- 砸壳需要目标应用能被正常拉起，启动失败的应用无法用 A 路线解密；B 路线不依赖应用运行状态
- FairPlay 路线的暂存路径很关键：优先 App Group 容器，其次 App 包内（需手动允许），落到 Documents 时 fairplayd 通常直接拒绝
- 若砸出的 IPA 安装后闪退，先删除重装该应用再试
- 「获取内核缓存」优先使用本地已有缓存；网络下载只在缓存缺失或无效时发生
- 降级依赖 App Store 的版本下发机制，并非所有应用都可用；侧载应用没有 App Store 记录，无法降级
- 阻止更新首次需唤醒 installd，按界面提示去 App Store 点一次「获取」即可
- 结束系统进程、改写内核结构都可能导致注销或重启，请确认目标再操作

## 致谢与能力来源

本项目并非从零实现，核心能力来自以下开源项目，特此注明出处：

| 项目 | 提供的能力 |
| - | - |
| **[rooootdev/lara](https://github.com/rooootdev/lara)** | 整体框架、DarkSword 内核读写、VFS / 沙盒逃逸、FairPlay 砸壳主体、SwiftUI 界面骨架 |
| **[wh1te4ever/darksword-kexploit-fun](https://github.com/wh1te4ever/darksword-kexploit-fun)** | CVE-2024-44133 内核漏洞利用实现 |
| **[nssxhtq4qs-blip/blade](https://github.com/nssxhtq4qs-blip/blade)** | 进程管理（`proclist` / `killproc`）、修复写权限（探针重放 + `apfs_own` 改写 fsnode 属主）、应用目录浏览交互、universal binary 按 `LC_UUID` 选择实际加载 slice 的修复、内核缓存网络直连与重定向下载 |
| **[arandomdev/ChOma](https://github.com/arandomdev/ChOma)** | 内核缓存解析 |

本仓库在其之上完成的工作：自签应用免砸壳提取、FairPlay（`mremap_encrypted`）砸壳引擎与任务独立化、IPA 管理器（多选 / 全选 / 清理 / 去重提示）、应用操作面板、带路径标签的文件管理器、进程内存编辑、写权限双层守护、**应用降级**（含可配置版本来源）、**阻止更新**、去除设备限制、全中文化、Apple 风格界面重构、M 系列与大包适配。

## License

遵循上游 lara 的 **AGPL-3.0** 协议，详见 [LICENSE](LICENSE)。

## 相关链接

- [lara 官方仓库](https://github.com/rooootdev/lara)
- [darksword-kexploit-fun](https://github.com/wh1te4ever/darksword-kexploit-fun)
- [blade](https://github.com/nssxhtq4qs-blip/blade)

---

<div align="center">

© AppDump · 2026 · [@yAngbin1108](https://github.com/yAngbin1108)

</div>