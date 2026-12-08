# LookUp Bezels

用 macOS 后台监测 Apple 官方 Product Bezels 目录变化，按设备下载 Photoshop PSD 边框。[Apple Developer 资源页](https://developer.apple.com/design/resources/#product-bezels)

## 安装

适用于 macOS 14.0 及以上，支持 Apple 芯片和 Intel Mac。下载 macOS 通用 ZIP，解压后将 `LookUp Bezels.app` 拖入「应用程序」并打开。[下载最新版本](https://github.com/LookUplus/LookUpBezels/releases/latest)

发行包使用 ad hoc 签名，未经过 Apple 公证。

## 使用

- 启动后可点「立即检查」。首次成功检查会建立目录基准，已有资源可在「在线目录」里搜索产品并点击「获取 PSD」。
- 默认每 6 小时自动检查。关闭窗口后仍可检查，可在「设置」切换为每 1、3、6 或 24 小时，也可开启「登录时启动」。
- 新增或更新的资源会排队下载。在「设置」打开 macOS 通知后，下载完成或确认某个产品下架时会收到提醒。
- PSD 保存到 `~/Downloads/Apple Product Bezels/`。遇到含许可条款的磁盘映像时，确认条款后才会解包。

## 本地构建

在 macOS 上安装带 Swift 6 和 macOS SDK 的 Xcode 或 Xcode Command Line Tools。在仓库根目录执行以下命令。

```bash
./build.sh
```

生成的通用应用位于 `outputs/LookUp Bezels.app`，包含 `arm64` 和 `x86_64`。

## 数据与资源

目录和下载请求使用 Apple 官方 HTTPS 地址。目录状态和活动记录保存在 `~/Library/Application Support/LookUp Bezels/state.json`。PSD 模板由 Apple 提供，使用时请遵循资源所附条款。
