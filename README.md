<p align="center">
  <img src="docs/icon.png" width="100" alt="MacBridge">
</p>

<h1 align="center">MacBridge</h1>

<p align="center">
  两台 Mac，共用键盘、鼠标和触控板。<br>
  Share keyboards, mice and trackpads between two Macs.
</p>

<p align="center">
  <a href="https://github.com/PETERMAOSX/MacBridge/releases/download/v0.6.1/MacBridge-0.6.1-arm64.dmg"><strong>下载 MacBridge 0.6.1 · Apple Silicon</strong></a>
  &nbsp;·&nbsp; <a href="docs/USAGE.md">中文使用说明</a>
  &nbsp;·&nbsp; <a href="https://github.com/PETERMAOSX/MacBridge/releases">所有版本</a>
  &nbsp;·&nbsp; <a href="LICENSE">MIT</a>
</p>

用 Mac mini 的鼠标点进文稿，然后直接在 MacBook Air 上打字。**不用碰 Air 的触控板，也不用再点一次。** 在「智能跟随」模式下，键盘跟着最近一次点击走，移动和滚动不会抢走输入焦点。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/control-dark.png">
    <img src="docs/control-light.png" width="480" alt="MacBridge 控制面板示例。Air 的键盘控制 mini，触控板留在 Air，Wi-Fi 直连和局域网并行发送，蓝牙备用。">
  </picture>
  <br><sub>界面示例 · 蓝色图标指示本机输入设备的目标，图中延迟为示例数据。</sub>
</p>

## 快速开始

**建议两台 Mac 一起升级到 0.6.1。** 这样两端打开密码框时都能保持连接。0.6.x 与 0.5.0 的通信协议不兼容。原配对码可以继续使用，系统可能要求重新授权。

适用于两台 **Apple Silicon Mac**，构建目标为 **macOS 14 及以上**。已用 Mac mini 和 M4 MacBook Air 联测。两台各自保留桌面，应用只转发输入。

1. 两台都下载同一份 [DMG](https://github.com/PETERMAOSX/MacBridge/releases/download/v0.6.1/MacBridge-0.6.1-arm64.dmg)，将 MacBridge 拖入「应用程序」，再打开。
2. 在两台 Mac 的「设备连接」页授权**辅助功能**和**输入监控**。使用自动模式时，允许本地网络和蓝牙访问。
3. 在 mini 上选择「Mac mini」并生成配对码，在 Air 上选择「MacBook Air」并输入同一配对码。先在 mini、再在 Air 点击「开始共享」。
4. 默认 Air 在左、mini 在右。若实际位置相反，在两边的「键盘与指针」页调整方向。向相邻边缘推就能跨屏。

> [!IMPORTANT]
> 此版本采用本地自签名，未经 Apple 公证。安装前请确认来源并[校验下载文件](docs/USAGE.md#校验下载文件)。配对码可用于控制设备，请勿公开。要立即停止共享，按 **Control + Option + Esc**。

## 日常操作

| 你想做什么 | 操作 |
| --- | --- |
| 用另一台 Mac 的键盘输入 | 在目标 Mac 上单击输入位置，保持「智能跟随」 |
| 单独切换键盘或指针 | 点击设备下的键盘或指针图标。需要快捷键时在「快捷键」页设置，默认不启用 |
| 调音量、亮度、播放 | 直接按功能键，作用于键盘当前控制的那台 Mac |
| 切换桌面、调度中心、启动台、缩放图片 | 将触控板指针移到对端，按本机系统设置使用三指或四指轻扫、捏合、张开 |
| 找到菜单栏面板 | 点击菜单栏的键盘图标。关闭窗口后仍可共享 |

穿屏时，屏幕边缘会短暂亮起并显示「从哪台到哪台」的方向标签。指针离开的那台 Mac 会原地隐藏光标，指针回来时光标从交接处出现。也可改为半透明的非激活样式，在「键盘与指针 › 穿屏体验」中设置。

MacBridge 在自动模式下尝试 **Wi-Fi 直连（AWDL）、局域网和蓝牙**。两条 Wi-Fi 路径可并行发送同一输入，接收端按序去重。蓝牙可在网络拥塞或断开时接管。每条连接都使用配对凭据进行 TLS 验证，配对码保存在系统钥匙串中。

**当前限制**　智能缩放（双指轻点两下）暂不支持。高级手势依赖非公开系统接口，兼容性随 macOS 和目标应用而异。暂不支持跨机拖放文件、屏幕镜像或剪贴板同步。

## 从源码构建

在 Apple Silicon Mac 上安装 Xcode 命令行工具后运行以下命令。项目直接调用 Swift 编译器，无需下载第三方 Swift 依赖。

```sh
git clone https://github.com/PETERMAOSX/MacBridge.git
cd MacBridge
./test.sh
./build.sh
```

构建产物位于 `dist/`。本机测试使用模拟事件和独立端口，不接管桌面键鼠。双机联测步骤与已知限制见[测试说明](Tests/TwoMac/README.md)。

遇到问题可先查看[故障排查](docs/USAGE.md#故障排查)，或[提交 Issue](https://github.com/PETERMAOSX/MacBridge/issues)。请附上 macOS 版本、设备型号、连接模式和复现步骤，移除配对码、地址及私人输入内容。

本项目采用 [MIT 许可证](LICENSE)。
