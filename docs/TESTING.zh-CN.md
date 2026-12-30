# 在本地试用 JustNow

准备一个单独的文件夹，在里面放两个没有敏感内容的文件。可用中文、空格或不同文件夹中的同名文件核对路径。

## 使用下载包

- **macOS**　打开 JustNow.app，在「设置与权限」里添加刚准备的文件夹，点击「试选文件…」。单击列表中的文件，核对高亮项后确认打开。试选只显示系统返回的路径。按 Esc 可取消。
- **Windows**　运行 JustNow.exe，双击托盘图标打开本地体验框。也可使用 `JustNow.exe --demo --confirm`，先核对路径再确认。
- 在真实应用中添加附件前，确认允许它接收所选文件。若要试浏览器文件框，可用项目内的 [离线页面](../macos/Tests/upload.html)。

## 开发者检查 macOS 原生文件框

在仓库根目录执行 `bash macos/build.sh --fixture`，可单独构建测试工具 JustNowTest.app。下载包内只有主程序。

1. 在 JustNow 设置中添加测试目录。需要自动跟随时，在「管理权限…」中允许跟随 JustNowTest。
2. 运行 `dist/JustNowTest.app`，分别试用「打开文件 · 附加窗口」和「打开文件 · 独立窗口」。核对返回的文件路径。
3. 尝试取消、切换窗口、另存为及选择文件夹。JustNow 不应在这些情况下提交文件。

## 自动检查能证明什么

- `dist/JustNow.app/Contents/MacOS/JustNow --self-test`：实际包内可执行入口，在离屏控件和临时合成目录上检查 UI、图标、书签和 Rust 扫描；不会读取个人剪贴板或索取权限。
- `dist/JustNow.app/Contents/MacOS/JustNow --check-accessibility`：只打印该程序此刻是否已经获得辅助功能授权。不能证明外部文件框已经选取成功。
- `bash scripts/package-macos-app.sh`：生成 Apple Silicon ZIP，重新解压后检查代码签名并再次运行包内自检。
- Windows 的原生 CI 先运行 Rust 测试，再用 MSVC 构建、解压并启动打包后的可执行文件，核对 x64、版本和托盘窗口后退出。托盘烟测不代替真人点击。需要完整交互回归时，在一次性 Windows 桌面运行 `scripts/smoke.ps1`，可另跑浏览器的本地测试页。不要把网页、工作文件或日常剪贴板当作测试夹具。
