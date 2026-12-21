# 双机测试

## 本机回归

在项目根目录执行 `./test.sh`。先测试键盘焦点、指针跨屏、拖动、手势、加密传输和断线恢复，再测试备用通道补发。测试使用独立端口 49285 和临时配对码，蓝牙适配层在本机使用内存数据流。

## 两台 Mac 联测

用同一份源码在两台 Apple Silicon Mac 上构建测试程序。下面命令在项目根目录执行。测试包使用独立标识，关闭了输入监听与事件发布。

```sh
mkdir -p .build
app=.build/MacBridgeCheck.app
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.MacBridge.LinkCheck "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string joint "$app/Contents/Info.plist"
plutil -replace CFBundleName -string MacBridgeCheck "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string 'MacBridge 联测' "$app/Contents/Info.plist"
swiftc -O -DTESTING Sources/{Link,Routing,Input,Cursor,Gestures,Bluetooth,Wake}.swift Tests/TwoMac/main.swift -o "$app/Contents/MacOS/joint"
codesign --force --sign - --options runtime "$app"
```

先用 `openssl rand -hex 16` 生成一份随机的 32 位十六进制测试码，安全传给另一台。两端使用同一码，不要使用正式应用的配对码。先在 mini 再在 Air 执行以下命令，Air 端把 role 改为 air。运行后粘贴临时测试码并回车，等待测试输出。必要时允许测试应用使用本地网络及蓝牙。

```sh
role=mini
mode=tricross
.build/MacBridgeCheck.app/Contents/MacOS/joint "$role" "$mode"
```

| 模式 | 检查内容 |
| --- | --- |
| lan / ble | 单条连接的有序事件和手势 |
| cross / tricross | 仅局域网或三通道的双向跨屏、点击位置与返回高度 |
| steady / tristeady | 双通道或三通道连续发送，不人为中断连接 |
| dual / tri | 模拟局域网停发和中断，tri 还会停止测试直连监听 |
| cycle / load / stress | 反复重连、连续位移、通道切换压力测试 |

以 tri 开头的模式会强制建立 Wi-Fi 直连，以便同时测试三条通道。正式版仅在局域网不可用时尝试建立直连。两端模式要一致。同一时间只运行一组联测，测试局域网端口为 49284。网络故障只注入测试程序，不修改系统网络。联测可能改变无线网络负载。

要单独测量传输层，编译时将 Tests/TwoMac/main.swift 换为 Tests/Latency/main.swift。使用 lan、peer 或 peerqos 模式，测试端口为 49286。输出包含本地接口及地址，公开前应脱敏。

Tests/Pad 和 Tests/NativePinch 是单独的交互式调试工具，不在上述测试流程中。后者会向自测窗口发送模拟手势，使用前请停止共享。

## 0.5.0 测试摘要

设备为一台 Mac mini 和一台 M4 MacBook Air。以下结果仅代表这组设备和当时的网络环境。

- 本机回归通过 224 项断言与 20 次备用通道补发检查。
- 三通道跨屏测试中，两台各发起 12 次往返，24 次均通过。测试核对相对高度、移动、按下和释放位置，事件在内存中处理。
- 故障测试中，mini 将测试局域网单向停发 800 毫秒，关闭局域网监听 3 秒，随后关闭直连监听 2 秒。两台各收齐 800 条有序消息，均只建立一次共享会话。
- 每秒 40 条模拟输入，双向各持续 20 秒。开启直连后，Air 到 mini 的接收批次间隔 P95 为 34.67 毫秒，mini 到 Air 为 79.45 毫秒。关闭直连后分别为 123.64 和 121.18 毫秒。开启直连时仍出现过约 304 毫秒的间隔。

接收间隔包含发送周期和系统调度时间。两轮测试分时执行，不能排除无线环境变化，也无法据此推断每次操作到屏幕显示所需的时间。
