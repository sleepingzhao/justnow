# JustNow

**纯离线运行，保护你的隐私。** JustNow 无需联网、登录或安装浏览器扩展，不主动发起网络请求，也不上传文件或剪贴板内容。

打开文件框时，在旁边的列表中点选最近文件或截图。想找回刚复制的文字、链接或图片，按 **Ctrl + Alt + V**（Windows）或 **⌃⌥V**（Mac），选一条就能粘贴回原应用。

剪贴板历史默认关闭。开启后，历史和收藏只保存在本机内存中，退出或关闭功能即清空。[查看隐私说明](#文件和隐私)

## 下载

| 系统 | 下载 | 快速体验 |
| --- | --- | --- |
| Windows 10/11 x64 | [Windows 0.4.1 ZIP](https://github.com/sleepingzhao/justnow/releases/download/v0.4.1/JustNow-Windows-x64-0.4.1.zip) | 解压运行 JustNow.exe，双击托盘图标 |
| macOS 13+ · Apple Silicon / Intel | [Mac 0.4.2 ZIP](https://github.com/sleepingzhao/justnow/releases/download/v0.4.2/JustNow-macOS-universal-0.4.2.zip) | 解压后将 JustNow.app 放入「应用程序」，从菜单栏选择「试选文件…」 |

[全部版本与校验值](https://github.com/sleepingzhao/justnow/releases) · [Mac 设置与源码构建](macos/README.md) · [本地试用指南](docs/TESTING.zh-CN.md)

Mac 包使用临时签名，未经 Apple 公证。Windows 包未使用商业代码签名。

## 文件选取与剪贴板历史

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/mac-files-dark.png">
    <img src="assets/mac-files.png" width="40%" alt="Mac 文件选取面板，列出两张历史图片和三个最近文件">
  </picture>
  &nbsp;&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/mac-history-dark.png">
    <img src="assets/mac-history.png" width="47%" alt="Mac 剪贴板历史，可搜索文字、链接、截图和文件，单击粘贴">
  </picture>
</p>
<p align="center"><sub>macOS 0.4.0 · 文件选取面板与剪贴板历史，使用示例数据</sub></p>

Mac 首次使用时请先添加来源文件夹。要跟随其他应用的原生打开框，在「设置与权限 → 文件选取 → 管理权限」中选择需要的应用。看到「单击选中 · 回车打开」时，请核对系统高亮的文件，再按回车确认。

Mac 上用 ⌃⇧⌘4 截图到剪贴板，打开文件框后按面板提示点「剪贴板图片」的图标或整行。连续点同一张图会复用临时 PNG。

### 开启剪贴板历史

剪贴板历史默认关闭，开启后从下一次复制开始记录，无需先打开文件框。

| 系统 | 开启方式 | 默认快捷键 |
| --- | --- | --- |
| Windows | 右键托盘图标 → 启用剪贴板历史 | Ctrl + Alt + V |
| Mac | 菜单栏 → 设置与权限 → 剪贴板历史 → 记录新复制的文本、图片和文件 | Control + Option + V |

- 快捷键冲突时可更换最后一个字母，也可从托盘或菜单栏打开历史。
- 在目标应用中打开历史，搜索文本、链接、截图和文件。单击或用方向键选中后按回车，内容会复制到系统剪贴板并粘贴到原应用。Esc 关闭。缺少控制权限或无法确认原窗口时，只复制。若剪贴板已变化，会取消粘贴。
- Windows 上，点记录右侧的星标可收藏或取消收藏，面板会保持打开。右键可删除单条记录，右上角的「…」可暂停记录或清空历史。粘贴截图时同时提供 PNG 和位图，无需生成临时文件。
- Mac 会优先核对原控件。如果应用只提供窗口信息，面板会显示「单击粘贴到原窗口」。此时由原应用决定粘贴位置，请先把光标放在正确的输入框内。
- 「最近文件」使用现有来源目录。历史中的文件只保存单个文件的路径。原文件移动或删除后，可能无法再复制。
- 文件框会列出最多五张历史图片。点选时生成 PNG，无需先改变系统剪贴板。目标程序可能立即处理所选文件。
- 历史和收藏共用 50 条、96 MiB 内容上限。相同内容去重，优先淘汰最早的未收藏项。清空、关闭功能或退出会清除 JustNow 内存中的历史与收藏，保留设置。系统剪贴板、系统历史和已交给其他程序的文件不受影响。
- 开启期间会读取新复制的内容。支持暂停和排除应用，跳过可识别的保密标记和部分密码管理器。无法保证识别所有来源和敏感内容。处理密码或验证码前请暂停。快速连续复制、剪贴板正被占用、系统拒绝访问或内容过大时可能漏记。
- JustNow 不上传记录。系统或其他剪贴板工具可能单独保存或同步你主动复制的内容。

## Windows 快速体验

1. 在 Windows x64 压缩包中解压并运行 `JustNow.exe`（自行构建时使用构建输出）。托盘里会出现绿色箭头，图标可能在「显示隐藏的图标」内。
2. 双击托盘图标打开本地体验框。也可以再次运行 EXE，或执行 `.\dist\JustNow.exe --demo`。体验框会显示和日常选文件时相同的面板，选取后只显示本地路径。
3. 在浏览器中点击「选择文件」，或在应用里按 Ctrl+O。标准文件框出现后，点击面板中的文件或剪贴板图片。默认会同时触发原生「打开」，网站或应用可能随即上传所选文件。
4. 想先核对文件时，在托盘右键菜单勾选「只填入路径，手动确认」。同一菜单可暂停和退出。手动确认和暂停仅在本次运行中生效。

最近文件优先显示 Windows 关联的文件类型图标。系统没有提供专用图标时，面板会显示带颜色的类型标记，例如 DOC、XLS、PDF。查询图标只使用扩展名。

## Windows 收起与重新展开

点击面板右上角的 **×**，文件框仍然打开。点击「打开」左边的 **JustNow**，即可在同一个窗口里再次展开最近文件。输入框里的文字和当前目录都会保留。

![Windows 操作示意图，点面板右上角的 × 收起，点打开按钮旁的 JustNow 重新展开](assets/windows-reopen.svg)

- 按钮随原生窗口移动或缩放。JustNow 在空白处绘制独立按钮，避开其他控件。如果底部空间不足，会尝试贴在窗口边缘。
- 切换到其他应用时按钮隐藏，回到原来的文件框后仍保持收起。关闭原生窗口后按钮也会消失。新文件框默认展开。
- 收起时暂停文件列表扫描，再次展开时刷新。已开启的剪贴板历史会继续记录。展开后也可以点击右上角的刷新按钮。鼠标移到文件名上时，底部会显示路径。
- 屏幕放不下 10 项时可以滚动或点底部的上下箭头。面板优先贴在文件框右侧，空间不足时会尝试左侧或贴屏幕边缘，可能覆盖文件框的一部分。

## Windows 开机自启

右键单击 Windows 托盘中的 JustNow 图标，选择 **开机自启**。再打开一次菜单即可查看勾选状态。再次点击即可取消。首次使用默认关闭。

勾选后，当前 Windows 用户下次登录时 JustNow 将以默认参数在托盘里运行。退出本次程序不会取消开机自启。移动或删除 EXE 前，建议先取消勾选，移到新位置后再按需要开启。若已有其他位置的同名启动项，替换前会询问。

程序仅管理当前用户注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` 下的 `JustNow` 值，无需管理员权限。菜单勾选表示已登记本程序的启动命令。若 Windows 系统策略或任务管理器禁用了该启动应用，请在 Windows「设置 → 应用 → 启动」中检查。

## 文件和隐私

- **本地处理**　JustNow 在本机整理最近文件和剪贴板历史。系统剪贴板同步、云盘和网络文件夹由系统或相应服务管理。接收文件的应用或网页可能在打开文件后立即上传。
- **临时图片**　从文件框选取图片时会在本机生成 PNG，方便其他应用读取。清空历史不会删除已经交给其他应用的文件。临时图片有独立的清理周期，详见下方 Windows 说明和 [Mac 使用说明](macos/README.md)。

### Windows 文件与设置

- 默认使用 Windows 已知文件夹中的下载、桌面、文档、图片及屏幕截图目录。只扫描每个目录的第一层，按文件修改时间合并取前 10 项。会跳过隐藏文件、系统文件、快捷方式和常见的下载中间文件。面板打开时定期在后台刷新。
- 历史关闭时，只有在文件框面板展开时才监听当前剪贴板图片。开启历史后会单独监听新内容。点选图片后生成不透明 PNG，单张上限为 4000 万像素。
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
