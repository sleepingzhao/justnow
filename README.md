# JustNow

打开文件、添加附件或上传图片时，JustNow 会在系统文件框旁列出最近修改的文件。可以直接点选文件，也可以把剪贴板里的图片转成 PNG 使用。两端均在本机运行，无需登录或安装浏览器扩展。

## 下载

| 系统 | 下载 | 快速体验 |
| --- | --- | --- |
| Windows 10/11 x64 | [Windows 0.3.0 ZIP](https://github.com/sleepingzhao/justnow/releases/download/v0.3.0/JustNow-Windows-x64-0.3.0.zip) | 解压运行 JustNow.exe，双击托盘图标 |
| macOS 13+ · Apple Silicon | [Mac 0.3.1 ZIP](https://github.com/sleepingzhao/justnow/releases/download/v0.3.1/JustNow-macOS-arm64-0.3.1.zip) | 解压后将 JustNow.app 放入「应用程序」，从菜单栏选择「试选文件…」 |

[全部版本与校验值](https://github.com/sleepingzhao/justnow/releases) · [Mac 设置与源码构建](macos/README.md) · [本地试用指南](docs/TESTING.zh-CN.md)

Mac 首次使用时请先添加来源文件夹。要跟随其他应用的原生打开框，在「设置与权限 → 管理权限」中选择需要的应用。看到「单击选中 · 回车打开」时，请核对系统高亮的文件，再按回车确认。

Mac 上用 ⌃⇧⌘4 截图到剪贴板，打开文件框后单击「剪贴板图片」这一行即可尝试选中截图。连续点同一张图会复用临时 PNG。

JustNow 不发起上传。接收文件的应用可能在打开后立即上传，建议先用本地试选熟悉操作。Mac 包使用临时签名，未经 Apple 公证。Windows 包未使用商业代码签名。

![JustNow 在测试目录中展示最近文件](assets/panel.png)

## Windows 快速体验

1. 在 Windows x64 压缩包中解压并运行 `JustNow.exe`（自行构建时使用构建输出）。托盘里会出现绿色箭头，图标可能在「显示隐藏的图标」内。
2. 双击托盘图标打开本地体验框。也可以再次运行 EXE，或执行 `.\dist\JustNow.exe --demo`。体验框只显示返回的路径。
3. 在浏览器中点击「选择文件」，或在应用里按 Ctrl+O。标准文件框出现后，点击面板中的文件或剪贴板图片。默认会同时触发原生「打开」，网站或应用可能随即上传所选文件。
4. 想先核对文件时，在托盘右键菜单勾选「只填入路径，手动确认」。同一菜单可暂停和退出。手动确认和暂停仅在本次运行中生效。

## Windows 收起与重新展开

点击面板右上角的 **×**，文件框仍然打开。点击「打开」左边的 **JustNow**，即可在同一个窗口里再次展开最近文件。输入框里的文字和当前目录都会保留。

![原生文件框中与打开按钮对齐的 JustNow 按钮](assets/reopen.png)

- 按钮随原生窗口移动或缩放。JustNow 在空白处绘制独立按钮，避开其他控件。如果底部空间不足，会尝试贴在窗口边缘。
- 切换到其他应用时按钮隐藏，回到原来的文件框后仍保持收起。关闭原生窗口后按钮也会消失。新文件框默认展开。
- 收起时暂停定时扫描和剪贴板监听，再次展开时刷新。展开后也可以点击右上角的刷新按钮。鼠标移到文件名上时，底部会显示路径。
- 屏幕放不下 10 项时可以滚动或点底部的上下箭头。面板优先贴在文件框右侧，空间不足时会尝试左侧或贴屏幕边缘，可能覆盖文件框的一部分。

## Windows 开机自启

右键单击 Windows 托盘中的 JustNow 图标，选择 **开机自启**。再打开一次菜单即可查看勾选状态。再次点击即可取消。首次使用默认关闭。

勾选后，当前 Windows 用户下次登录时 JustNow 将以默认参数在托盘里运行。退出本次程序不会取消开机自启。移动或删除 EXE 前，建议先取消勾选，移到新位置后再按需要开启。若已有其他位置的同名启动项，替换前会询问。

程序仅管理当前用户注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` 下的 `JustNow` 值，无需管理员权限。菜单勾选表示已登记本程序的启动命令。若 Windows 系统策略或任务管理器禁用了该启动应用，请在 Windows「设置 → 应用 → 启动」中检查。

## 文件和隐私

- 默认使用 Windows 已知文件夹中的下载、桌面、文档、图片及屏幕截图目录。只扫描每个目录的第一层，按文件修改时间合并取前 10 项。会跳过隐藏文件、系统文件、快捷方式和常见的下载中间文件。面板打开时定期在后台刷新。
- 只有识别到文件框并显示面板时才监听剪贴板图片。程序不写剪贴板，不保存剪贴板历史，也不发起上传。点选图片后生成不透明 PNG，单张上限为 4000 万像素。
- 图片写入 `%TEMP%\JustNow\images`，以便调用方在文件框关闭后继续读取。每次启动清理这里超过 48 小时的 JustNow 临时 PNG。手动取消选择后，已生成的 PNG 也可能保留至下一次清理。
- 只有主动勾选「开机自启」才登记启动项。运行时只需要 EXE。

## Windows 参数

| 参数 | 用法 |
| --- | --- |
| `--demo` | 启动时弹出本地体验框 |
| `--confirm` | 只填入路径，由用户确认打开 |
| `--autostart` | 登录时静默启动。当有实例运行时直接退出，不会触发体验框。该参数本身不修改启动项 |
| `--folder "D:\Temp"` | 仅显示指定目录的最近文件，替换默认目录列表 |

同时只能运行一个实例。第二次运行程序会请求已有实例打开体验框。更改启动参数前先从托盘退出。

## Windows 适用范围

适配带有标准文件名输入框和「打开」按钮的 Win32 文件对话框。按标题、按钮文字、窗口类型和子控件进行识别。选择前检查文件、目标窗口、进程与控件，自动确认前再读回路径。普通的另存为和选择文件夹对话框会被忽略。

当前版本仅支持单文件，暂不按网页的文件类型限制过滤。请留意目标应用支持的格式。自绘窗口、某些语言的自定义按钮、提权运行的程序和较慢的远程目录可能无法正常工作。原生窗口可继续照常操作。

## 在 WSL 构建

可在 Ubuntu 中用 Rust 工具链交叉编译 Windows x64。源码可保留在 Windows 盘，编译缓存默认在 Linux 的 `~/.cache/justnow-target`。以下是在全新 Ubuntu 环境中已有 rustup 时的准备步骤。

```bash
rustup target add x86_64-pc-windows-gnu
rustup component add rustfmt clippy
sudo apt-get install --no-install-recommends gcc-mingw-w64-x86-64-posix
```

从项目根目录运行。构建前退出正在使用同一 EXE 的程序。

```powershell
wsl.exe -d Ubuntu -- bash scripts/check.sh
wsl.exe -d Ubuntu -- bash scripts/build.sh
.\dist\JustNow.exe --demo
```

`check.sh` 依次执行格式检查、Clippy 和 Windows 单元测试，需要 WSL 与 Windows 的互操作功能。资源编译由 MinGW 的 windres 完成。若改用原生 MSVC，需要 Visual Studio 的 C++ 工具和 Windows SDK，在开发者终端中执行 `cargo build --release --locked`。

## Windows 集成测试

测试前从托盘退出 JustNow。请在可交互的桌面执行，测试期间避免切换窗口。以下测试使用临时文件，不提交到任何网站。

```powershell
pwsh.exe -NoProfile -File scripts\smoke.ps1 -Metrics
pwsh.exe -NoProfile -File scripts\smoke.ps1 -Confirm
python scripts\browser_test.py
```

- 自启读写测试使用独立的临时注册表项，测试结束后删除，不修改真实登录启动项。
- `smoke.ps1` 使用 PowerShell 7 和 WinForms 测试文件选取、收起后关闭原生窗口、重复展开、窗口移动和缩放、焦点切换、文件名保留和误识别。可加 `-Screenshot` 在 target 下生成面板和按钮截图。
- 另可在剪贴板已有测试截图时加 `-Image`。它会点选图片，读取并删除本次生成的 PNG。默认测试不要求剪贴板里有图片。
- `browser_test.py` 依赖 Python Playwright、本机安装的 Chrome 和 Edge。测试使用临时浏览器上下文和离线 HTML 文件输入框，在收起和重新展开后核对网页收到的文件名。

## 如何核对发布包

Mac 可运行 `shasum -a 256 <ZIP文件名>`，Windows 可运行 `Get-FileHash <ZIP文件名> -Algorithm SHA256`，与同一 Release 的校验值对照。当前 macOS 发布包使用临时签名，不等于 Apple 已公证；Windows 未使用商业代码签名。

不想拿真实文件或真实网站测试？见[本地文件框验收步骤](docs/TESTING.zh-CN.md)。

## 开源与第三方许可

项目自身采用 [MIT](LICENSE)，第三方库各自保留原许可证，见 [licenses](licenses/README.md)。
