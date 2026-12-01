# 映译 Inktray

<img src="design/app-icon/brand/png/inktray-128.png" width="72" alt="映译图标">

映译是 macOS 菜单栏里的截图和翻译工具。它支持截图标注、录屏、文字识别和本地模型翻译。应用免登录，截图和文字默认在本机处理。

## 下载与安装

新版安装包适用于运行 macOS 15 或更新版本的 Apple 芯片 Mac。打开「 → 关于本机」可查看芯片型号。下载文件名以 `-arm64.dmg` 结尾的安装包。 [下载最新版](https://github.com/yauyy/inktray/releases/latest)

打开 DMG，把「映译」拖到「应用程序」，再从「应用程序」里打开映译。

### 首次打开时出现「Apple 无法验证」

当前安装包使用开发签名，尚未经过 Apple 公证。请确认 DMG 来自本仓库的发布页，并将文件的 SHA-256 与发布说明中的校验值核对。确认来源可信、校验一致，并决定继续使用后，可以在 macOS 中为映译单独授权。 [Apple 官方说明](https://support.apple.com/zh-cn/102445)

核对时，在「终端」输入 `shasum -a 256` 后加一个空格，把下载的 DMG 拖进窗口，再按回车。输出开头的一串字符就是校验值。

1. 从「应用程序」里尝试打开映译，在提示里点「完成」。
2. 打开「系统设置 → 隐私与安全性」，向下找到「安全性」里的映译提示，点「仍要打开」。
3. 根据 macOS 接下来的提示确认。

## 使用映译

点击菜单栏图标，就可以发起截图、长截图、取字、翻译和录屏。首次截图或录屏时，按 macOS 提示授予屏幕录制权限。使用麦克风录音时，再授予麦克风权限。

在「设置 → 通用」开启「登录时启动」，登录 Mac 后映译会自动驻留菜单栏。

- **截图与贴图** · 支持框选、显示器和横纵向长截图。选区旁可标注、裁剪、复制、保存或贴图，截图工具栏支持拖拽排序和恢复默认。
- **识别与翻译** · 可用 macOS 系统识别离线取字，也可以选择本地模型。翻译支持截图和独立文字窗口。
- **录屏与快捷键** · 支持暂停、继续和预览，可选择系统声音和麦克风，导出 MP4 或 GIF。全局快捷键可自定义。

使用本地模型时，请先在 LM Studio 等工具中启动本机服务，再到「设置 → 翻译引擎」或「设置 → 文字识别」配置服务地址并选择模型。

## 检查更新

从菜单栏选择「检查更新」，或在「设置 → 关于」检查。发现新版后点击「更新并重启」，即可查看下载进度，也可以中途取消。映译会校验安装包和签名，等旧版本退出后原位安装。重新打开后，「关于」会显示已安装的版本号。

想在菜单里收到新版提醒，可以在「设置 → 关于」开启「自动检查更新」。开启后每天向 GitHub 查询一次版本，点击更新后才下载安装包。

更新前请保存正在编辑的图片，并结束截图或录屏。如果旧版点击更新后仍显示原版本，可从发布页下载 arm64 DMG，退出映译后替换「应用程序」中的旧版一次。 [版本记录](https://github.com/yauyy/inktray/releases)

## 开发与发布

使用 macOS 26 SDK 和 Swift 6 工具链构建，例如 Xcode 26.3。构建产物的最低运行版本是 macOS 15。新机器首次构建前初始化固定的本地签名。

```sh
python3 scripts/local_signing.py setup
```

日常构建和检查使用以下命令。

```sh
zsh scripts/build.sh
zsh scripts/check.sh
```

应用输出到 `build/Inktray.app`。本地构建会复用固定签名身份，使截图权限可以跨构建继续使用。

版本号和构建号由 `Resources/Info.plist` 提供。推送与版本号一致的 `vX.Y.Z` 标签后，GitHub Actions 会用独立的固定开发签名构建 Apple 芯片 DMG，验证架构和签名后将它上传到该标签的 GitHub Release。手动运行 **macOS DMG** 可以从运行记录的 Artifacts 下载包做验证。 [发布工作流](.github/workflows/release.yml)

自动打包从仓库的 Actions Secrets 读取 `INKTRAY_CI_SIGNING_P12` 和 `INKTRAY_CI_SIGNING_PASSWORD`。

## 设计与资源

映译使用 SwiftUI 和 AppKit 构建。项目包含协作规范、品牌图标预览及发音词典的来源和许可。 [协作规范](AGENTS.md) · [品牌图标](design/app-icon/brand/index.html) · [CMUdict 资源](Resources/Pronunciation/SOURCE.md)
