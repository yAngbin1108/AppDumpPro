<div align="center">
  <img src="AppDump.jpeg" width="150" alt="AppDump Logo">

# AppDump

**iOS 免越狱砸壳 · 自签提取 · IPA 管理**

[![Build](https://github.com/yAngbin1108/AppDump-Decrypt-FairPlay-/actions/workflows/build.yml/badge.svg)](https://github.com/yAngbin1108/AppDump-Decrypt-FairPlay-/actions/workflows/build.yml)
![Platform](https://img.shields.io/badge/iOS-17.0%20~%2026.0.1-blue)
![Chip](https://img.shields.io/badge/A12–A18%20·%20M系列-green)
![UI](https://img.shields.io/badge/界面-全中文-brightgreen)
![License](https://img.shields.io/badge/license-AGPL--3.0-lightgrey)
</div>

---

不需要越狱、不需要电脑，在手机上直接完成 FairPlay 砸壳与自签应用提取。全程由运行时内核漏洞自行挣取权限，产物是标准 IPA，可直接交给 ESign / AltStore 等工具重签安装。

## 功能一览

| 功能 | 入口 | 能力来源 |
| - | - | - |
| **FairPlay 砸壳** | 「App 解密」→ 砸壳 | [lara](https://github.com/rooootdev/lara) 的 DarkSword 内核读写 + 解密模块 |
| **自签应用提取** | 「App 解密」→ 提取 | 本仓库实现（`cryptid = 0` 免砸壳直拷） |
| **IPA 管理器** | 「App 解密」→ IPA 分段 | 本仓库实现 |
| **应用目录直达** | 点应用行 → 操作面板 | 参考 [blade](https://github.com/nssxhtq4qs-blip/blade) 的应用浏览设计 |
| **进程管理** | 「工具」→ 系统 → 进程管理 | [blade](https://github.com/nssxhtq4qs-blip/blade) 的 `proclist` / `killproc` |
| **修复写权限** | 「工具」→ 系统 → 修复写权限 | [blade](https://github.com/nssxhtq4qs-blip/blade) 的 `apfs_own` 方案 |
| **应用降级** 🆕 | 「工具」→ 系统 → 应用降级 | 本仓库实现（SpringBoard 内驱动 StoreKitUI） |
| **阻止更新** 🆕 | 「工具」→ 系统 → 阻止更新 | 本仓库实现（installd placeholder 标记） |
| **内置文件管理器** | 「文件」 | lara 的 VFS namecache 浏览 |
| **去除设备限制** | 「工具」 | 本仓库实现（改写 `MinimumOSVersion`） |

> 🆕 标记为本次新增功能。

## 各功能说明

### FairPlay 砸壳

针对 App Store 下载的加密应用。自动拉起目标 App → 从运行进程的内存页读取已解密内容 → 重写 `cryptid` → 打包 IPA。

同时递归处理 bundle 内的**全部**附属 Mach-O：`Frameworks/*.framework`、`PlugIns/*.appex`、散落的 `.dylib`。App 扩展运行在自己的进程里，宿主 PID 匹配不上它的 `LC_UUID`，因此采用跨进程搜索定位——这也是能完整砸掉大型应用（例如 MCBE）的关键。

产物：`Documents/Decrypted/<App>.ipa`

### 自签应用提取

AltStore / ESign / Feather / Sideloadly 安装的应用，Mach-O 里 `cryptid = 0`，本来就没有加密，无需砸壳。列表中以绿色 `Unencrypted` 标识，点击即可原样拷出 bundle 并打包。

不进内核、不拉起目标应用、无需其正在运行，秒级完成。

产物：`Documents/Extracted/<App>.ipa`

### IPA 管理器

集中管理所有砸壳与提取产物，不必再去系统「文件」里手动翻找清理：

- 按修改时间倒序展示，标注来源（已砸壳 / 已提取）、大小、日期
- 管理模式支持多选、全选、删除所选、一键清空全部（二次确认）
- 非编辑模式点击任意条目直接呼起分享面板
- 应用列表中已存在产物的应用会显示蓝色「已生成」徽章，避免重复劳动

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

### 进程管理

遍历内核 `allproc` / `kernproc` 链表列出全部进程（PID / UID / 名称），支持按名称或 PID 过滤，可确认后结束指定进程。枚举在后台线程执行，不阻塞界面。

> 结束系统关键进程可能导致注销或重启，请谨慎操作。

### 修复写权限

沙盒逃逸只解除 MAC（sandbox）限制；容器内文件仍要过普通 UNIX 属主检查，`.app` 里的文件通常不属于本进程 uid，所以 `open(O_WRONLY)` 依然 `EACCES`。

本功能沿 `vnode → v_data → apfs_fsnode` 在内核里把属主改写为 `501:501`（mobile）。`apfs_fsnode` 位于普通可写 zone，内核写原语可达。自动跳过 `_CodeSignature` 与 `SC_Info`。

> 限制：这只让**文件可写**。修改 `.app` 内的 Mach-O 会破坏签名，AMFI 会拒绝加载——改数据文件、资源、plist 是安全的，别指望改过的可执行文件还能启动。

### 应用降级 🆕

把已安装的 App Store 应用回退到任意历史版本。

**流程**：进入页面自动列出本机已安装应用 → 点击某个应用在该行下方展开版本列表 → 选择目标版本 → 确认后提交。

**版本信息来自哪里**：通过 App Store 查询接口逐个国家/地区试查获得 trackId（一个应用可能只在部分区域上架），再拉取该应用的完整版本历史，包含版本号、内部版本 ID、发布日期与包大小。

**降级如何生效**：在系统 SpringBoard 进程内驱动 StoreKitUI 的购买流程，用目标版本的 `appExtVrsId` 构造购买参数，让 App Store 下发该版本而非最新版。

前提：

- 当前 Apple ID 此前下载过该应用
- 目标版本仍需在 App Store 侧可下载（过老的版本可能已被回收）
- 苹果随时可能调整这一机制

列表中标「App Store」的应用可降级；标「签名」的是侧载应用，没有 App Store 下载记录，无法降级。

### 阻止更新 🆕

让指定的应用不再出现在 App Store 的更新列表中，适合想长期停留在某个版本、又不想手动忽略更新的场景。

**原理**：在应用目录下建立一个 `com.apple.mobileinstallation.placeholder` 占位目录并设为不可访问。安装服务会认为该应用「正在安装中」，从而跳过它的更新请求。支持批量勾选，也可随时解除。

**首次使用会提示等待**：系统的安装服务 `installd` 平时处于休眠，需要去 App Store 点任意应用「获取」来唤醒它。按提示操作后回到本页面重试即可。



```text
1. 「内核」→ 运行漏洞利用（进度 100%，状态变 ✓）
2. 首次使用时 → 获取内核缓存（或「设置」→ 导入内核缓存）
3. 「内核」→ 初始化系统（VFS + SBX 均变 ✓）
4. 「App 解密」→ 刷新列表 → 选择应用：
     • 橙色 Encrypted   → 砸壳
     • 绿色 Unencrypted → 提取
5. 「App 解密」→ IPA 分段 → 分享或清理产物
6. 「工具」→ 应用降级 → 选应用 → 选版本 → 降级
7. 「工具」→ 阻止更新 → 勾选应用 → 阻止（首次需去 App Store 唤醒 installd）
```

## 支持范围

- **系统版本**：iOS 17.0 ~ 26.0.1
- **芯片**：A12 及以上，含 M 系列 iPad
- **不支持**：A19 / M5 及以上（MIE 加密机型）
- **越狱要求**：无。权限由运行时内核漏洞（CVE-2024-44133，DarkSword）挣取

关于 M 系列设备的兼容说明：universal 二进制的每个 slice 拥有独立 `LC_UUID`，而 `CPU_TYPE_ARM64` 同时涵盖 arm64 与 arm64e，两者不可互换。早期实现按 cputype 取第一个候选 slice，在加载 arm64e 的设备上 UUID 永远对不上，表现为「应用明明在前台运行却提示找不到已加载镜像」。现在改为逐个候选 slice 校验，保留目标地址空间真正装载的那一个。

## 编译构建

仓库自带 GitHub Actions（macOS runner），push 到 `main` 即自动产出未签名 IPA。本地构建需 macOS + Xcode 16+：

```bash
unzip AppDump-source.zip -d src
cd src && ./build.sh          # Release -> build/AppDump.ipa
./build.sh --debug            # Debug（额外显示调试区块）
```

产物未签名，请用 ESign / Sideloadly / AltStore 等工具自签后安装。

## 注意事项

- 砸壳需要目标应用能被正常拉起，启动失败的应用无法解密
- 若砸出的 IPA 安装后闪退，先删除重装该应用再试
- 首次使用建议先跑一次提取流程，确认沙盒逃逸可用后再砸壳
- 「获取内核缓存」在 iOS 17.x 上走纯网络下载（ipsw.me + HTTP Range），不会触碰 vnode 重定向路径
- 降级依赖 App Store 的版本下发机制，并非所有应用都可用；侧载应用没有 App Store 记录，无法降级
- 阻止更新首次需唤醒 installd，按界面提示去 App Store 点一次「获取」即可

## 致谢与能力来源

本项目并非从零实现，核心能力来自以下开源项目，特此注明出处：

| 项目 | 提供的能力 |
| - | - |
| **[rooootdev/lara](https://github.com/rooootdev/lara)** | 整体框架、DarkSword 内核读写、VFS / 沙盒逃逸、FairPlay 砸壳主体、SwiftUI 界面骨架 |
| **[wh1te4ever/darksword-kexploit-fun](https://github.com/wh1te4ever/darksword-kexploit-fun)** | CVE-2024-44133 内核漏洞利用实现 |
| **[nssxhtq4qs-blip/blade](https://github.com/nssxhtq4qs-blip/blade)** | 进程管理（`proclist` / `killproc`）、修复写权限（`apfs_own` 改写 fsnode 属主）、应用目录浏览交互、universal binary 按 `LC_UUID` 选择实际加载 slice 的修复、内核缓存网络直连与重定向下载 |

本仓库在其之上完成的工作：自签应用免砸壳提取、IPA 管理器（多选 / 全选 / 清理 / 去重提示）、应用操作面板、**应用降级**、**阻止更新**、去除设备限制、全中文化、Apple 风格界面重构、iOS 17.x 内核缓存获取的版本分流。

## License

遵循上游 lara 的 **AGPL-3.0** 协议，详见 [LICENSE](LICENSE)。

## 相关链接

- [lara 官方仓库](https://github.com/rooootdev/lara)
- [darksword-kexploit-fun](https://github.com/wh1te4ever/darksword-kexploit-fun)
- [blade](https://github.com/nssxhtq4qs-blip/blade)
- [ChOma](https://github.com/anthopay/ChOma)（内核缓存解析）

---

<div align="center">

© AppDump · 2026 · [@yAngbin1108](https://github.com/yAngbin1108)

</div>
