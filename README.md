# 烘豆 ERoast

E-Meter / ERoast 烘豆机的原生 iOS 客户端（SwiftUI + CoreBluetooth）。界面风格参照 [brew-guide](https://github.com/Somno-25/brew-guide)，工程与出包方式沿用 [BeanCard](https://github.com/Somno-25/beancard-native)。

## 当前版本（0.1）：只读

- 搜索并连接名字以 `E-Meter` 开头的烘豆机
- 实时显示豆温、计时、升温率、目标温度、火力、风力、PID 开关
- 实时曲线（豆温实线；机器在跟随时叠加目标温度虚线）
- 设备页可以查看 R0–R29 的原始寄存器值，用来对照机器面板

**不会向烘豆机发送任何控制指令。** 启动、停止、投豆、排豆请在机器面板上操作。蓝牙断开后机器可能仍在加热。

## 安装

到 [Releases](../../releases) 下载 `ERoast-<版本>-unsigned.ipa`，用 Sideloadly 配合 Apple ID 自签安装（iOS 17 及以上）。

## 开发

工程由 XcodeGen 生成：

```sh
brew install xcodegen
xcodegen generate
open ERoast.xcodeproj
```

推送到 `main` 会触发 GitHub Actions：在 macOS 上编译、跑单元测试、出未签名的 IPA 并发布到 Releases。

## 文档

- [协议说明](docs/eroast-protocol.md)：蓝牙、Modbus 帧、寄存器表、控制指令
- [方案](docs/eroast-ios-plan.md)：选型、视觉规范、页面规划、分期计划
