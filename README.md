# 映译 Inktray

映译是 macOS 菜单栏里的截图、标注、录屏、文字识别和翻译工具。应用免登录，截图和文字默认在本机处理。

## 功能

- 支持框选截图、显示器截图和横纵向长截图。选区旁可直接标注、裁剪、复制、保存或贴图。
- 底部工具栏和右侧操作栏可拖拽排序、隐藏单项和恢复默认。
- 贴图悬浮在桌面上，支持拖动、右键操作和按 Esc 关闭。
- 截图可直接取字或翻译。也可以打开独立翻译窗口，输入或粘贴文字。
- 文字识别可使用 macOS 系统识别或本地模型。翻译使用 LM Studio 等本地模型服务，服务地址和模型可在设置中配置。
- 录屏支持暂停、继续和预览，可分别选择系统声音与麦克风，并导出 MP4 或 GIF。
- 全局快捷键可自定义，设置时会检测与系统的冲突。

## 检查更新

右键点击菜单栏图标并选择「检查更新」，或在「设置 → 关于」点击同名按钮。应用查询 GitHub 的正式发布记录并在本机比较版本号。发现新版本后，可打开发布页查看说明和下载。 [GitHub Releases](https://github.com/yauyy/inktray/releases)

正式发布使用 `v0.0.1` 这样的三段式版本标签。首次正式上线前，版本和构建号保持 **0.0.1** 和 **1**，统一读取 `Resources/Info.plist`。

## 构建与检查

需要 macOS 15 或更高版本和 Swift 6 工具链。新机器首次构建前创建固定的本地签名身份。

```sh
python3 scripts/local_signing.py setup
```

日常构建和检查使用以下命令。

```sh
zsh scripts/build.sh
zsh scripts/check.sh
```

应用输出到 `build/Inktray.app`。构建复用项目外钥匙串中的签名身份，使本机截图权限可跨构建继续使用。公开分发需另行签名和公证。

## 自动打包与发布

推送与 `Resources/Info.plist` 版本一致的标签（例如 `v0.0.1`），GitHub Actions 会分别构建 Apple 芯片和 Intel 版 DMG。两包验证通过后，工作流会把它们上传到同一个 GitHub Release。

也可以在 Actions 里手动运行 **macOS DMG** 验证打包，从运行结束后的 Artifacts 下载两包。手动运行只生成供验证的产物。

工作流通过仓库的 `INKTRAY_CI_SIGNING_P12` 和 `INKTRAY_CI_SIGNING_PASSWORD` Actions 密钥使用独立的固定开发签名。DMG 内的应用尚未经过 Apple 公证，下载后可能被 macOS 拦截。

## 设计与资源

- 本地界面采用 SwiftUI 和 AppKit。协作规范见 [AGENTS.md](AGENTS.md)。
- 应用图标与菜单栏图标共用 `Resources/BrandIcon.json`。 [品牌图标预览](design/app-icon/brand/index.html)
- 可用 `python3 scripts/generate_brand_assets.py` 重新生成品牌图标，再运行 `python3 scripts/generate_interface_icons.py` 和 `python3 scripts/sync-interface-icon-previews.py` 同步原生图标及预览。
- 发音词典的来源和许可随 [CMUdict 资源](Resources/Pronunciation/SOURCE.md) 一并提供。
