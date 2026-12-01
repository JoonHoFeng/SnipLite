# SnipLite

SnipLite 是 Windows 和 macOS 的桌面截图工具。

| | Windows | macOS 14 或更新版本 |
| --- | --- | --- |
| 启动 | 运行 `SnipLite.exe`，在系统托盘找到 SnipLite | 打开 `SnipLite.app`，在菜单栏找到 SnipLite |
| 开始截图 | Ctrl + Shift + A | Control + Shift + A |
| 复制 | Enter 或 Ctrl + C | Return 或 Command + C |
| 保存为 PNG | Ctrl + S | Command + S |
| 撤销标注 | Ctrl + Z | Command + Z |
| 取消截图 | Esc 或右键 | Esc 或右键 |

拖动框选区域，或在窗口高亮时点击。窗口模式按窗口边界截取屏幕可见内容。在「选区」工具下可拖动选区，或通过边缘控制点调整大小。选区尺寸以像素显示。工具栏提供矩形、椭圆、箭头、画笔、文字和连续序号。文字输入按 Enter 确认、Esc 取消。

点击图钉把结果固定在桌面。贴图支持拖动、滚轮缩放、双击关闭，右键可复制、保存或切换置顶。托盘和菜单栏可设置截图快捷键、默认保存位置和登录时启动。

macOS 首次截图需要为 SnipLite 开启屏幕录制权限。进入「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许后，重新打开 SnipLite。

## 构建

- **Windows**：退出托盘中的旧版本，在 PowerShell 运行 `./build.ps1`，使用 Windows 自带的 .NET Framework 编译器生成 `SnipLite.exe`。
- **macOS**：安装 Xcode 命令行工具后运行 `./build-macos.sh`，在 `dist/` 生成同时支持 Apple Silicon 和 Intel 的 `SnipLite.app`。

## 滚动截图

框选可滚动内容，点击工具栏的「滚动截图」。在目标应用中向下滚动，每次保留至少四分之一的画面重叠，再点击「采集下一屏」。完成后可滚动预览、裁剪底部、复制、保存或贴图。建议避开固定导航栏和动态内容。识别不到重叠时，可以向上滚回一些并重试。长图贴图可用滚轮查看。按住 Windows 的 Ctrl 或 macOS 的 Option 滚动可缩放。
