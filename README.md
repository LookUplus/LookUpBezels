# LookUp Bezels

用 macOS 后台监测 Apple 官方 Product Bezels 目录变化，按设备下载 Photoshop PSD 边框。[Apple Developer 资源页](https://developer.apple.com/design/resources/#product-bezels)

## 安装

适用于 macOS 14.0 及以上，支持 Apple 芯片和 Intel Mac。下载 macOS 通用 ZIP，解压后将 `LookUp Bezels.app` 拖入「应用程序」并打开。[下载最新版本](https://github.com/LookUplus/LookUpBezels/releases/latest)

发行包使用 ad hoc 签名，未经过 Apple 公证。

## 使用

- 首次成功检查会建立目录基准。按 ⌘F 打开目录搜索，可用多个关键词查找设备，例如 `Pro iPhone`。点「获取 PSD」后可继续选择其他产品，App 会依次下载。
- 默认每 6 小时自动检查。关闭窗口后仍可检查，可在「设置」切换为每 1、3、6 或 24 小时，也可开启「登录时启动」。登录助手遇到临时启动错误时会额外尝试两次。
- 目录检查和资源版本查询分别显示状态。遇到网络故障时，开启自动检查的 App 会在 10 分钟后单独复查失败的资源，持续失败时逐步延长间隔。Apple 未提供版本信息的资源仍会跟踪链接变动。
- 新增或更新的资源会排队下载。产品首次从目录消失时，可从「监控概览」的「下架待确认」查看，连续两次检查均缺失才会确认下架。在「设置」打开 macOS 通知后，可收到下载完成或下架提醒。
- PSD 经文件结构检查后保存到 `~/Downloads/Apple Product Bezels/`。遇到含许可条款的 DMG，可在活动记录中查看并确认。待确认的映像最多缓存 48 小时，总量上限为 2 GiB。确认时会重新核对条款，缓存有效即可继续解包。

## 本地构建

在 macOS 上安装带 Swift 6 和 macOS SDK 的 Xcode 或 Xcode Command Line Tools。在仓库根目录执行以下命令。

```bash
./build.sh
```

在仓库根目录运行 `./Tests/run.sh` 可执行离线回归测试，覆盖目录变更、资源版本复查、下载队列、PSD 文件结构、解包和许可确认。

生成的通用应用位于 `outputs/LookUp Bezels.app`，包含 `arm64` 和 `x86_64`。

## 数据与资源

目录和下载请求使用 Apple 官方 HTTPS 地址。目录状态和活动记录保存在 `~/Library/Application Support/LookUp Bezels/state.json`。PSD 模板由 Apple 提供，使用时请遵循资源所附条款。
