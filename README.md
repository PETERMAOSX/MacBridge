<p align="center">
  <img src="docs/icon.png" width="100" alt="MacBridge">
</p>

<h1 align="center">MacBridge</h1>

<p align="center">
  两台 Mac，共用键盘、鼠标和触控板。<br>
  Share keyboards, mice and trackpads between two Macs.
</p>

<p align="center">
  <a href="https://github.com/PETERMAOSX/MacBridge/releases/download/v0.8.0/MacBridge-0.8.0-arm64.dmg"><strong>下载 MacBridge 0.8.0 · Apple Silicon</strong></a>
  &nbsp;·&nbsp; <a href="docs/USAGE.md">中文使用说明</a>
  &nbsp;·&nbsp; <a href="https://github.com/PETERMAOSX/MacBridge/releases">所有版本</a>
  &nbsp;·&nbsp; <a href="LICENSE">MIT</a>
</p>

用 Mac mini 的鼠标点进文稿，然后直接在 MacBook Air 上打字。**不用碰 Air 的触控板，也不用再点一次。** 在「智能跟随」模式下，键盘跟着最近一次点击走，移动和滚动不会抢走输入焦点。

## 两个常用操作

### 按桌面摆放调整跨屏方向

按住示意图里另一台 Mac 的名称或图标，拖到本机的上、下、左、右任一侧。也可以右键选择位置。只需改一台，另一台会自动同步。图中把 Air 从下方移到了右侧，之后从 mini 的右边缘就能进入 Air。

<p align="center">
  <img src="docs/placement.gif" width="520" alt="把 MacBook Air 从 Mac mini 下方拖到右侧，两台设备改为左右排列">
</p>

### 分开切换键盘和指针

**蓝色图标表示本机键盘或指针当前控制的设备。** 图中先点 Air 的键盘图标，鼠标仍留在 mini。再点 Air 的指针图标，键鼠就都交给 Air。想恢复点击跟随，在「控制 → 控制模式」选择「智能跟随」。

<p align="center">
  <img src="docs/controls.gif" width="520" alt="先把键盘切到 Air，保留 mini 的鼠标控制，再把指针也切到 Air">
  <br><sub>两段动图使用 v0.6.5 界面和示例连接数据。</sub>
</p>

## 快速开始

**建议两台 Mac 都升级到 0.8.0。** 本版沿用 0.6.7 的通信协议 7，键鼠共享兼容 0.6.7 至 0.6.10，无法与 0.6.6 及更早版本互连。原配对可保留，系统可能要求重新授权。

适用于两台 **Apple Silicon Mac**，构建目标为 **macOS 14 及以上**。已用 Mac mini 和 M4 MacBook Air 联测。两台各自保留桌面，无需传输屏幕画面。

1. 两台都下载同一份 [DMG](https://github.com/PETERMAOSX/MacBridge/releases/download/v0.8.0/MacBridge-0.8.0-arm64.dmg)，将 MacBridge 拖入「应用程序」，再打开。
2. 首次打开时在设置页为两台 Mac 授权**辅助功能**和**输入监控**。使用自动模式时，允许本地网络和蓝牙访问。
3. 在 mini 上选择「Mac mini」并生成配对码，在 Air 上选择「MacBook Air」并输入同一配对码。先在 mini、再在 Air 点击「开始共享」。
4. 默认 Air 在左、mini 在右。若实际位置不同，在主界面示意图里拖动另一台 Mac，两边会自动同步。向相邻边缘推就能跨屏。

> [!IMPORTANT]
> 此版本采用本地自签名，未经 Apple 公证。安装前请确认来源并[校验下载文件](docs/USAGE.md#校验下载文件)。配对码可用于控制设备，请勿公开。要立即停止共享，按 **Control + Option + Esc**。

## 共享剪贴板

两台 Mac 都升级到 0.8.0 后，在「通用」中打开「共享剪贴板」（默认关闭），等待两端显示「已连接」。

- **文字、富文本、图片和小文件**会自动同步。等另一台显示「已接收，可以粘贴」后按 ⌘V。
- **文件和文件夹合计超过 16 MiB** 时，只先发送清单。看到「按 ⌘V 接收」后，在目标 Mac 的访达打开目标文件夹，按 ⌘V 开始下载。若下载结束时无法确认仍在原目录，请再次按 ⌘V。
- **大文件按块传输**，不设固定总字节上限，支持短暂断网后续传。请留足磁盘空间，传完前两端都不要复制新内容。

仅蓝牙模式不支持剪贴板同步。未标记的敏感信息也可能同步。[查看传输限制和缓存说明](docs/USAGE.md#共享剪贴板)

## 日常操作

| 你想做什么 | 操作 |
| --- | --- |
| 用另一台 Mac 的键盘输入 | 在目标 Mac 上单击输入位置，保持「智能跟随」 |
| 单独切换键盘或指针 | 点击设备卡片上的键盘或指针图标。需要快捷键时在「控制」页设置，默认不启用 |
| 唤醒息屏的另一台 Mac | 把指针推到相邻边缘即可点亮息屏的 Mac。若已睡眠，可在菜单栏尝试「唤醒」，[查看条件](docs/USAGE.md#唤醒息屏或睡眠的-mac) |
| 调音量、亮度、播放 | 直接按功能键，作用于键盘当前控制的那台 Mac |
| 切换桌面、调度中心、启动台、缩放图片 | 将触控板指针移到对端，按本机系统设置使用三指或四指轻扫、捏合、张开 |
| 用 Air 键盘搭配 mini 鼠标操作 Figma | 用 mini 鼠标点击画布，再按住 Air 的 ⇧ 滚动滚轮横移，或按住 ⌘ 滚动滚轮缩放 |
| 在对端访达多选文件 | 按住 ⌘ 逐个点击文件，或在列表视图按住 ⇧ 点击末项选择连续文件 |
| 调整对端菜单栏图标的位置 | 按住 ⌘，拖动允许移动的图标 |
| 在另一台 Mac 上找指针 | 快速左右来回晃动几次，指针会短暂放大 |
| 找到菜单栏面板 | 点击菜单栏的双机图标，选择「打开 MacBridge…」。关闭窗口后仍可共享 |

在支持连续手势的系统上，三指或四指轻扫切换桌面、打开调度中心或应用窗口时，画面会跟随手指移动。滑到一半反向滑回即可取消。

在「通用」中可设置「登录时打开」和「自动连接已配对的 Mac」。两项默认开启。手动暂停后，打开右上角的共享开关即可继续。点两台设备之间的通道标签可查看延迟和断线记录。

穿屏时，屏幕边缘会短暂亮起并显示「从哪台到哪台」的方向标签。指针离开的那台 Mac 默认尝试原地隐藏光标，指针回来时光标从交接处出现。也可改为半透明的非激活样式，在「控制 › 穿屏」中设置。

自动模式默认开启**始终保持 Wi-Fi 直连**。两台 Mac 都要打开 Wi-Fi。局域网和 Wi-Fi 直连（AWDL）都畅通时，MacBridge 会通过两条通道并行发送输入，接收端按序去重。蓝牙可补发延迟的输入，也可在网络中断时接管。

如果开启直连后指针反而更卡，可在设为「MacBook Air」的连接端进入「通用」，关闭「始终保持 Wi-Fi 直连」。这样只在局域网不可用时尝试直连。[查看连接质量](docs/USAGE.md#查看连接质量)

连接使用 TLS 验证和加密。升级后，配对码会从钥匙串迁移到本机的明文文件（权限 600）。以同一用户身份运行且能访问该目录的程序也可能读到它。请勿分享该文件，详见[隐私、更新和卸载](docs/USAGE.md#隐私更新和卸载)。

**当前限制**　智能缩放（双指轻点两下）暂不支持。高级手势依赖非公开系统接口，兼容性随 macOS 和目标应用而异。暂不支持跨机拖放文件或屏幕镜像。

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
