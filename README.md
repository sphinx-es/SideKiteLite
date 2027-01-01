# SignKit

SignKit 是一款面向 iOS 设备（支持个人免费 Apple ID）的本地免 VPN 签名、7 天极速续签与 JIT 加速工具。底层基于 SwiftUI 与 Rust（`isideload` + `idevice`），在连接 Wi-Fi 或开启个人热点时即可直连本机系统服务，无需搭配 LocalDevVPN。

## 核心功能

### 1. 应用（导入、签名与 7 天续签）
- **自身与已安装应用续签**：通过本机 `misagent` 直推最新 7 天描述文件，支持单应用续签、自身续签与左上角「全部续签」（不退出自身即可完成刷新）。
- **已导入应用分类管理**：清晰区分「本应用」「已安装应用」与「已导入应用」，点击「签名」即可弹出配置页（支持自定义显示名称、Bundle ID、文件共享开关，开始按钮固定于底部防止误触）。
- **快捷指令支持**：内置 App Intents 续签扩展，可通过 iOS 快捷指令自动触发续签。

### 2. 账号（Apple ID 与 P12 证书）
- **Apple ID 登录**：原生支持 Apple GSA SRP 认证与 6 位双重认证码（2FA）。
- **一键拉取 P12 证书**：直接从当前 Apple ID 拉取并导出个人开发证书（`.p12`），可导入 **LiveContainer** 开启免 JIT 签名运行模式。

### 3. 配对（免 VPN 直连）
- 支持导入电脑端工具（如 `iloader`）导出的配对文件（`.plist` 或 `.mobiledevicepairing`）。
- 手机连接任意 Wi-Fi 或开启个人热点后，即可免 VPN 直连本机服务完成签名安装、续签与 JIT 调试。

### 4. 加速（内置 DDI 与 JIT 激活）
- **自动扫描应用**：进入「加速」页自动发现已安装且具备 `get-task-allow` 权限的应用。
- **内置通用 DDI**：内置通用 Personalized Developer Disk Image，开启 JIT 时如设备尚未挂载将自动完成挂载。
- **高版本 JIT 支持**：基于 `CoreDeviceProxy` + `ProcessControl` + `DebugProxy`（适配 iOS 26 / iOS 27 TXM 调试循环）实现一键开启 JIT。
- **LiveContainer 联动**：注册 `stikjit://` 协议回调，在 LiveContainer 设置中将「JIT 启用工具」设为 `StikDebug`（勿同时安装原版 StikDebug），启动容器内需 JIT 的应用即可自动跳转 SignKit 激活并返回。

---

## 附带工具

### WinAppIdCheck（Windows 端 App ID 名额查询工具）
位于 [WinAppIdCheck/](WinAppIdCheck/)，基于 `isideload` 的只读接口 `listAppIds`，用于在 Windows 电脑上直接查询免费 Apple ID 滚动 7 天内已占用的 10 个 App ID 列表及最早释放名额的精确倒计时。

---

## 工程结构

```text
.
├── Sources/SignKit/           # iOS 主应用 SwiftUI 源码与业务服务
├── RustAuthBridge/            # Rust 静态库桥接层（Apple ID 认证、misagent 续签、idevice JIT 与 DDI）
├── Extensions/                # ShareImport（分享导入）与 RenewalControl（快捷指令续签）扩展
├── Config/                    # Info.plist 与 Entitlements 配置
├── Resources/                 # 应用图标与内置通用 DDI 资源
├── WinAppIdCheck/             # Windows 端 Apple ID 名额倒计时查询工具
├── project.yml                # XcodeGen 工程描述文件
└── .github/workflows/         # GitHub Actions 云端自动构建配置（iOS IPA / Windows EXE）
```

## 构建方式

本项目通过 GitHub Actions 自动构建：
- **iOS 未签名 IPA**：推送代码至 `main` 分支后，自动触发 `.github/workflows/build_ipa.yml` 编译 `libsignkit_auth_bridge.a` 并打包导出未签名 `SignKit.ipa`。
- **Windows 名额查询工具**：修改 `WinAppIdCheck/` 或手动触发 `.github/workflows/build_win_appids.yml`，自动编译导出单文件 Windows 可执行程序。
