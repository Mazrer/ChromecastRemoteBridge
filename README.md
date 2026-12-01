# ChromecastRemoteBridge

让 **Google Chromecast with Google TV 蓝牙遥控器** 在 macOS 上直接变身你的桌面无线遥控器、空中飞鼠与随身语音输入器。

这是一个原生、轻量的 macOS 菜单栏工具（Swift + SwiftUI + AppKit），无需额外驱动或后台服务，打通了 Chromecast 遥控器在 macOS 上原本无法直接使用的全部 15 个按键、飞鼠指针模式，以及遥控器内置的蓝牙麦克风语音通道。

---

## 核心特性

- **全 15 键完整映射**：支持上/下/左/右方向键、确认（OK）、返回、主页、音量加减、静音、YouTube、Netflix、信号源（Input）、电源以及蓝牙语音控制键。
- **飞鼠鼠标模式**：按下 **信号源（Input）** 键一键切换「飞鼠模式 / 按键模式」：
  - 方向键平滑加速移动鼠标指针（60fps）
  - OK 键模拟鼠标左键单击，返回键模拟鼠标右键单击
- **自定义快捷键录制**：
  - 可在设置界面为任意按键录制自定义组合键（`⌃ / ⌥ / ⇧ / ⌘ + 任意键`）
  - 支持直接绑定 **双击修饰键**（如 `双击 ⌥ Option`、`双击 ⌘ Command`、`双击 ⌃ Control`、`双击 ⇧ Shift`、`双击 fn`），完美适配微信输入法、搜狗等语音快捷键
- **遥控器自带麦克风语音输入（ATVV over BLE）**：
  - 通过 CoreBluetooth 直连遥控器私有语音服务（`AB5E0001`），下发采样指令并实时解码 `16kHz` IMA-ADPCM 音频流
  - 调用 macOS 本地 `Speech` 框架实时转写为文字并自动粘贴到当前光标处
  - 支持 **按住说话、松开上屏** 以及 **短按开始、再按结束**，配套底部居中毛玻璃声波悬浮弹窗
- **原生菜单栏体验**：
  - 实时连接状态指示、飞鼠/按键模式切换、一键开启开机自启
  - 所有配置文件、运行日志收纳在「高级」子菜单中，界面简洁不打扰

---

## 系统要求与硬件说明

- macOS 14.0 (Sonoma) 或更高版本（Apple Silicon）
- 已通过系统「蓝牙」配对连接的 **Chromecast Remote**（`VID: 0x18D1`, `PID: 0x9450`）
- **实测适配的芯片方案**：
  - 主控芯片厂商：**珠海杰理科技（`zhuhai_jieli`）BLE SoC 方案**（第三方/兼容款 Chromecast 语音遥控器，固件版本 `0.0.1`）
  - 语音协议：标准 Android TV Voice over BLE（ATVV，`AB5E0001` GATT 服务 + `16kHz` IMA-ADPCM 音频流）
  - > **注**：Google 原厂 Chromecast Voice Remote（如 G9N9N 等）采用不同的蓝牙主控芯片与固件，部分按键 Usage 码或 ATVV 语音帧格式可能存在差异，如遇按键未识别可通过「高级 → 查看运行日志」核对码值后调整。

![Chromecast 遥控器按键与语音键布局](assets/remote-layout.jpg)
- 首次使用时需授予以下系统权限：
  - **辅助功能（Accessibility）**：用于发送系统快捷键、媒体键与鼠标事件
  - **蓝牙（Bluetooth）**：用于监听语音控制键及遥控器麦克风音频流
  - **语音识别（Speech Recognition）**：仅在启用「遥控器麦克风语音输入」时需要

---

## 直接下载安装（免编译）

如果你不想自己配置 Xcode / Swift 环境，可以直接下载打包好的无签名安装包（Apple Silicon / macOS 14.0+）：

- 👉 **[下载 ChromecastRemoteBridge-macOS-arm64.dmg](https://github.com/Mazrer/ChromecastRemoteBridge/raw/main/dist/ChromecastRemoteBridge-macOS-arm64.dmg)**（仅 504 KB，双击打开后拖入 `Applications` 即可）

> **首次打开提示**：由于开源分发包未经过 Apple 开发者公证，首次双击打开时如果 macOS 拦截提示“无法验证开发者”，请在「系统设置 → 隐私与安全性」点击 **仍要打开**，或在终端执行一次：
> ```bash
> xattr -cr /Applications/ChromecastRemoteBridge.app
> ```

---

## 快速构建与安装（从源码）

1. 克隆仓库：

```bash
git clone https://github.com/Mazrer/ChromecastRemoteBridge.git
cd ChromecastRemoteBridge
```

2. 运行一键编译、签名与安装脚本：

```bash
chmod +x scripts/build_and_install.sh
./scripts/build_and_install.sh
```

脚本会自动编译 `arm64` 二进制、打包为 `/Applications/ChromecastRemoteBridge.app`、签名（自动检测本机 `Apple Development` 证书，未找到时使用 ad-hoc 签名，也可通过 `SIGN_IDENTITY="..." ./scripts/build_and_install.sh` 指定）并启动应用。

> 也可以直接用 Xcode 打开目录中的 `Package.swift` 进行调试与二次开发。

---

## 按键与功能一览

| 遥控器按键 | 硬件键码 / 通道 | 默认映射动作 |
| :--- | :--- | :--- |
| 上 / 下 / 左 / 右方向键 | `0x0042` ~ `0x0045` | 飞鼠模式下移动光标；普通模式下发送方向键 |
| 确认键 (OK) | `0x0041` | 飞鼠模式下鼠标左键；普通模式下 `Return` |
| 返回键 (Back) | `0x0224` | 飞鼠模式下鼠标右键；普通模式下 `Esc` |
| 主页键 (Home) | `0x0223` | `Space`（播放/暂停或空格） |
| 音量加 / 减 / 静音 | `0x00E9` / `0x00EA` / `0x00E2` | 系统音量调节与静音 |
| YouTube / Netflix 键 | `0x0077` / `0x0078` | 播放/暂停、下一曲（可自由改绑） |
| 信号源键 (Input) | `0x0189` | 切换「飞鼠模式 / 按键模式」 |
| 电源键 (Power) | `0x019E` | 锁定屏幕 (`⌃ ⌘ Q`) |
| 语音控制键 | BLE GATT `AB5E0004` | 默认聚焦搜索，可改绑为「遥控器麦克风语音输入」或「双击 ⌥ Option」 |

---

## 目录结构与运行数据

- `Sources/ChromecastRemoteBridge/main.swift`：主程序源码（BTLEServer 按键监听、CoreBluetooth ATVV 麦控与 IMA-ADPCM 解码、飞鼠引擎、语音悬浮弹窗及 SwiftUI 设置界面）
- `Resources/Info.plist`：应用 Bundle 配置与系统权限说明
- `Package.swift`：SwiftPM 工程描述文件
- `scripts/build_and_install.sh`：一键编译、签名、安装与启动脚本
- `assets/remote-layout.jpg`：适配遥控器外观与语音键示意图

运行态数据保存在用户目录 `~/.local/share/chromecast-remote-mac/`：
- `keymap.json`：按键映射配置文件
- `bridge.log`：运行日志

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
