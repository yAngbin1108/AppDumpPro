<div align="center">
  <img src="AppDump.jpeg" width="150" alt="AppDump Logo">

# AppDump

**iOS 免越狱砸壳 + 自签 App 提取工具**

基于 [lara](https://github.com/rooootdev/lara)（DarkSword 内核漏洞工具箱）裁剪重构，去掉全部与核心无关的功能，只专注三件事：**砸壳、提取、管理**。

[![Build](https://github.com/yAngbin1108/Decrypt-FairPlay/actions/workflows/build.yml/badge.svg)](https://github.com/yAngbin1108/Decrypt-FairPlay/actions/workflows/build.yml)
![Platform](https://img.shields.io/badge/platform-iOS%2016.0%2B-blue)
![Swift](https://img.shields.io/badge/Swift-5.0-orange)
![UI](https://img.shields.io/badge/UI-SwiftUI%20·%20全中文-green)
![License](https://img.shields.io/badge/license-AGPL--3.0-lightgrey)
</div>

---

## ✨ 为什么是 AppDump

原版 lara 是个大杂烩（SpringBoard 定制、图标主题、字体覆盖、OTA、ScreenTime、RemoteCall 自定义……），日常真正用得上的只有砸壳。AppDump 把其余部分全部剔除，并把砸壳 / 提取体验打磨到可用：

| 功能 | 位置 | 原理 |
| - | - | - |
| **FairPlay 砸壳** | 「App 解密」Tab | DarkSword 内核读写 + 沙盒逃逸，从运行中的目标进程直接读出解密页 |
| **自签 App 一键提取** | 「App 解密」Tab 绿色按钮 | `cryptid = 0` 无需砸壳，拷 bundle → 打 IPA，不碰内核 |
| **IPA 管理器** | 「App 解密」→ IPA 分段 | 浏览 / 多选 / 全选 / 删除 / 一键清空，不用再跑「文件」App |
| **重复操作防护** | 应用列表蓝色徽章 | 已生成过 IPA 的 App 显示「已生成」，避免重复砸壳 |
| **去除设备限制** | 「工具」Tab | 打包时改写 `MinimumOSVersion`、去掉设备能力要求，老系统也能装 |
| **内置文件管理器** | 「文件」Tab | VFS namecache 驱动，沙盒逃逸失败也可读系统目录 |

## 📱 界面

4 个 Tab：**内核 · 解密 · 工具 · 文件**（日志可在设置里切为第 5 个 Tab 或工具栏弹出）。

- 全中文界面（含弹窗、文件管理器、设置项）
- Apple 风格深色渐变 + 毛玻璃卡片设计
- A–Z 字母索引条拖动跳转，搜索框常驻顶部不遮挡输入
- 状态卡实时指引下一步操作（未跑漏洞利用 / 初始化中 / 失败重试）

## 🚀 使用流程

```text
1. 「内核」页 → 运行漏洞利用（等待进度 100%，状态变 ✓）
2. 首次使用时 → 获取内核缓存（或「设置 → 导入内核缓存」）
3. 「内核」页 → 初始化系统（VFS + SBX 双双变 ✓）
4. 「App 解密」页 → 刷新列表 → 选择目标 App：
     • 橙色 Encrypted → 点「砸壳」（自动拉起目标 App 再回前台解密）
     • 绿色 Unencrypted → 点「提取」（自签 App 秒出 IPA）
5. 产物在「App 解密 → IPA」分段统一管理，可直接分享或清理
```

### 砸壳 vs 提取

| | 砸壳（Decrypt） | 提取（Extract） |
| - | - | - |
| 适用对象 | App Store 下载的 FairPlay 加密 App | AltStore / ESign / Feather / Sideloadly 自签 App |
| 原理 | 内核读取运行进程的解密内存页 | 直接拷贝原始 bundle |
| 前置条件 | 漏洞利用 + 初始化系统 + 目标 App 可启动 | 仅需初始化系统（SBX ✓） |
| 耗时 | 与 App 体积相关 | 秒级 |
| 输出 | `Documents/Decrypted/X.ipa` | `Documents/Extracted/X.ipa` |

> 提取拿到的是带原签名（`_CodeSignature` / `embedded.mobileprovision`）的 IPA，重新签名时会被签名工具自动覆盖，无需手工处理。

## 🗂 IPA 管理器

「App 解密 → IPA」分段集中管理所有砸壳 / 提取产物：

- 按修改时间倒序展示，显示来源（已砸壳 / 已提取）、大小、日期
- **管理模式**：单选 / 全选 / 删除所选 / 清空全部（二次确认）
- 非编辑模式点击任意行直接呼起系统分享面板
- 应用列表中已存在产物的 App 会打上蓝色「已生成」徽章，防止重复劳动

## ⚙️ 编译构建

仓库自带 GitHub Actions（macOS runner），push 即自动出未签名 IPA；本地构建需要 macOS + Xcode 16+：

```bash
unzip AppDump-source.zip -d src
cd src && ./build.sh          # Release → build/AppDump.ipa
./build.sh --debug            # Debug 版（多显示调试区块）
```

产物为未签名 IPA，用 ESign / Sideloadly / AltStore 等工具自签后安装。

## 📌 支持范围

- **系统**：iOS 16.0+（实测覆盖 17.0～18.7.1、26.0～26.0.1）（DarkSword 覆盖区间；A12–A17 系列实测可用，MIE 加密机型不支持）
- **权限**：运行时通过内核漏洞自行挣取，**不需要已越狱设备**
- **注意**：若某次砸壳后目标 App 闪退，先删掉重装该 App 再试

## 🧹 相对原版删减

- SpringBoard 主题 / 图标替换 / Passcode Themes / RootHideManager
- OTA 管理 / ScreenTime / RemoteCall 定制器
- TCC 权限编辑、强制粘贴、IDFA 重置（依赖 tccd/securityd 专属保护，当前内核原语不可达，仅保留 IDFA 只读查看与本 App Keychain 清理）
- 未使用的内核扩展与非核心 dylib

## 🤝 贡献

欢迎 Issue 与 PR。提交前建议先用「设置 → 删除内核缓存 → 重新获取」排除缓存问题。

## 🙏 致谢

- [rooootdev/lara](https://github.com/rooootdev/lara) — 上游项目与全部核心作者
- [wh1te4ever](https://github.com/wh1te4ever) — DarkSword 内核漏洞利用
- [neonmodder123](https://github.com/neonmodder123) — App 解密模块
- [lunginspector](https://github.com/lunginspector) — PartyUI 前端框架

## 📄 License

本项目基于 lara 源码修改，遵循上游 **AGPL-3.0** 协议，详见 [LICENSE](LICENSE)。

## 🔗 相关链接

- [lara 官方仓库](https://github.com/rooootdev/lara)
- [darksword-kexploit-fun](https://github.com/wh1te4ever/darksword-kexploit-fun)
- [ChOma](https://github.com/anthopay/ChOma)（内核缓存解析）

---

<div align="center">

© AppDump · 2026 · [@yAngbin1108](https://github.com/yAngbin1108)

</div>
