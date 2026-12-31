# Run with PowerShell 7 on a Windows interactive desktop. Only the disposable test process receives clicks.
param([string]$Exe = "$PSScriptRoot\..\dist\JustNow.exe", [switch]$Screenshot, [switch]$Image, [switch]$Metrics, [switch]$Confirm)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Fixture {
 [StructLayout(LayoutKind.Sequential)]
 public struct Rect {public int Left,Top,Right,Bottom;}
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c,string t);
 [StructLayout(LayoutKind.Sequential)] public struct Pt {public int X,Y;}
 [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Pt pt);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent,IntPtr after,string cls,string name);
 [DllImport("user32.dll",EntryPoint="SendMessageW",CharSet=CharSet.Unicode)] public static extern IntPtr WriteText(IntPtr hwnd,uint msg,IntPtr w,string value);
 [DllImport("user32.dll",EntryPoint="SendMessageW",CharSet=CharSet.Unicode)] public static extern IntPtr ReadText(IntPtr hwnd,uint msg,IntPtr w,System.Text.StringBuilder value);
 [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr h, int id);
 [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h,out Rect r);
 [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
 [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr h);
 [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr h);
 [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h,IntPtr z,int x,int y,int w,int hgt,uint flags);
}
'@
$hostCode = @'
Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.Application]::EnableVisualStyles()
$c = switch ($env:TEST_KIND) {
    'save' { [System.Windows.Forms.SaveFileDialog]::new() }
    'folder' { [System.Windows.Forms.FolderBrowserDialog]::new() }
    default { [System.Windows.Forms.OpenFileDialog]::new() }
}
if($env:TEST_KIND -eq 'folder'){
    $c.Description=$env:TEST_CAPTION
    $c.UseDescriptionForTitle=$true
    $c.InitialDirectory=$env:TEST_DIR
}else{
    $c.Title=$env:TEST_CAPTION
    $c.AutoUpgradeEnabled=$true
    $c.AddToRecent=$false
    $c.InitialDirectory=$env:TEST_DIR
    $c.ClientGuid=[guid]::NewGuid()
}
if ($c.ShowDialog() -eq 'OK') {
    [IO.File]::WriteAllText($env:TEST_OUTPUT,$c.FileName)
}
$c.Dispose()
'@
$null=[Fixture]::SetThreadDpiAwarenessContext(-4)
function Wait-Until([scriptblock]$condition,[string]$why) {
    $watch=[Diagnostics.Stopwatch]::StartNew()
    while(-not (& $condition)){
        if ($watch.ElapsedMilliseconds -gt 5200){throw $why}
        Start-Sleep -Milliseconds 40
    }
}
function Get-Box([IntPtr]$h){
    $r=[Fixture+Rect]::new()
    if(![Fixture]::GetWindowRect($h,[ref]$r)){ throw "Missing window" }
    return $r
}
function Assert-Owner([IntPtr]$h,$proc){
    $owner=[uint32]0
    $null=[Fixture]::GetWindowThreadProcessId($h,[ref]$owner)
    if($proc.HasExited -or $owner -ne $proc.Id){throw "Unexpected window owner"}
}
function Test-Click([int]$x,[int]$y){
    Assert-Owner $panel $app
    $scale=[Fixture]::GetDpiForWindow($panel)/96.0
    $point=([int]($y*$scale) -shl 16) + [int]($x*$scale)
    $null=[Fixture]::PostMessage($panel,0x201,1,$point)
    $null=[Fixture]::PostMessage($panel,0x202,0,$point)
}
function Test-Folded {
    if (![Fixture]::IsWindowVisible($panel)){return $false}
    $p=Get-Box $panel
    return ($p.Right-$p.Left -le 160 * [Fixture]::GetDpiForWindow($panel)/96.0)
}
function Test-Docked {
    if (!(Test-Folded)){return $false}
    $button=Get-Box $panel
    $open=Get-Box ([Fixture]::GetDlgItem($dialog,1))
    $frame=Get-Box $dialog
    return ($button.Left -gt $frame.Left -and $button.Right -lt $open.Left -and
        [Math]::Abs($button.Top+$button.Bottom-$open.Top-$open.Bottom) -le 2)
}
function Test-Expanded {
    if (![Fixture]::IsWindowVisible($panel)){return $false}
    $p=Get-Box $panel
    return ($p.Right-$p.Left -gt 250 * [Fixture]::GetDpiForWindow($panel)/96.0)
}
function Test-Reopen {
    $r=Get-Box $panel
    $x=[int](($r.Right-$r.Left)/2)
    $y=[int](($r.Bottom-$r.Top)/2)
    $point=[Fixture+Pt]::new()
    $point.X=$r.Left+$x
    $point.Y=$r.Top+$y
    if([Fixture]::WindowFromPoint($point) -ne $panel){throw 'Reopen button is covered'}
    $scale=[Fixture]::GetDpiForWindow($panel)/96.0
    Test-Click ([int]($x/$scale)) ([int]($y/$scale))
    Wait-Until {Test-Expanded} 'Did not reopen the same panel'
    if([Fixture]::GetForegroundWindow() -ne $dialog){throw 'Reopening took focus'}
}
function Test-FoldCycle {
    Assert-Owner $dialog $child
    $combo=[Fixture]::GetDlgItem($dialog,1148)
    Assert-Owner $combo $child
    $combo=[Fixture]::FindWindowEx($combo,0,'ComboBox',$null)
    if($combo -eq 0){throw 'Missing filename combo'}
    Assert-Owner $combo $child
    $edit=[Fixture]::FindWindowEx($combo,0,'Edit',$null)
    Assert-Owner $edit $child
    $sentinel='临时输入 123'
    $null=[Fixture]::WriteText($edit,0x0C,0,$sentinel)
    Test-Click 306 25
    Wait-Until {Test-Docked} 'Reopen button not aligned left of Open'
    if([Fixture]::GetForegroundWindow() -ne $dialog){throw 'Folding took focus'}
    $original=Get-Box $dialog
    $null=[Fixture]::SetWindowPos($dialog,0,70,85,($original.Right-$original.Left-60),($original.Bottom-$original.Top-20),0x14)
    Wait-Until {Test-Docked} 'Reopen button did not track moved/resized dialog'
    Start-Sleep -Milliseconds 170
    if($Screenshot){
        $r=Get-Box $panel
        $cancel=Get-Box ([Fixture]::GetDlgItem($dialog,2))
        $scale=[Fixture]::GetDpiForWindow($panel)/96.0
        $x=$r.Left-[int](30*$scale)
        $y=$r.Top-[int](43*$scale)
        $bmp=[Drawing.Bitmap]::new(($cancel.Right-$x+[int](14*$scale)),($r.Bottom-$y+[int](10*$scale)))
        $g=[Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($x,$y,0,0,$bmp.Size)
        $null=New-Item -ItemType Directory -Force -Path (Join-Path $PSScriptRoot '..\target')
        $bmp.Save((Join-Path $PSScriptRoot '..\target\reopen.png'),[Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose();$bmp.Dispose()
    }
    $other=[Windows.Forms.Form]::new()
    $other.Text='JustNow · Focus test'
    $other.ShowInTaskbar=$false
    try {
        $other.Show()
        $null=[Fixture]::SetForegroundWindow($other.Handle)
        Wait-Until {![Fixture]::IsWindowVisible($panel)} 'Button still visible over another window'
    } finally {
        $other.Close()
        $other.Dispose()
    }
    $null=[Fixture]::SetForegroundWindow($dialog)
    Wait-Until {Test-Docked} 'Dialog lost its folded state on focus change'
    Test-Reopen
    Test-Click 306 25
    Wait-Until {Test-Docked} 'Second fold failed'
    Test-Reopen
    $text=[Text.StringBuilder]::new(128)
    $null=[Fixture]::ReadText($edit,0x0D,$text.Capacity,$text)
    if ($text.ToString() -cne $sentinel){throw 'Filename lost on collapse/reopen'}
    Write-Output 'PASS collapse, move/resize, focus change, repeated reopen and preserved filename'
}
if ([Fixture]::FindWindow('JustNow.Sidecar.v1','JustNow') -ne 0){throw 'Exit JustNow before running tests.'}
$root=[IO.Directory]::CreateTempSubdirectory('justnow-fixture-')
$source=$root.CreateSubdirectory('下载')
$initial=$root.CreateSubdirectory('空目录')
$result=Join-Path $root.FullName 'result.txt'
$panel=[IntPtr]::Zero
$app=$null
$child=$null
try{
    $i=0
    foreach($name in @('项目报价单 12 月.pdf','季度预算.xlsx','产品预览.png','演示文稿.pptx','release-build.zip','会议纪要.docx','会议安排.txt','导出数据.csv','设计草图.jpg','更新日志.md')){
        $f=Join-Path $source.FullName $name
        if(!$i){$first=$f}
        [IO.File]::WriteAllText($f,'JustNow test')
        [IO.File]::SetLastWriteTime($f,[DateTime]::Now.AddMinutes(-1*$i*$i*4))
        $i++
    }
    $arguments=@('--folder',('"' + $source.FullName + '"'))
    if($Confirm){$arguments += '--confirm'}
    $app=Start-Process -FilePath (Resolve-Path $Exe) -ArgumentList $arguments -PassThru
    function Read-Metrics($name){
        if($Metrics){
            $app.Refresh()
            "$name WorkingSet=$([Math]::Round($app.WorkingSet64/1MB,2)) MiB Private=$([Math]::Round($app.PrivateMemorySize64/1MB,2)) MiB CPU=$($app.TotalProcessorTime.TotalMilliseconds) ms"
        }
    }
    Wait-Until { [Fixture]::FindWindow('JustNow.Sidecar.v1','JustNow') -ne 0 } 'JustNow did not start'
    $panel=[Fixture]::FindWindow('JustNow.Sidecar.v1','JustNow')
    Assert-Owner $panel $app
    Read-Metrics "Idle"
    # Launch the executable again, exactly as from Explorer. The existing
    # process must supply both the native trial and its regular side panel.
    $again=Start-Process -FilePath (Resolve-Path $Exe) -PassThru
    try{
        if(!$again.WaitForExit(5000) -or $again.ExitCode -ne 0){throw 'Second launch did not hand off'}
    }finally{
        $again.Dispose()
    }
    $demoTitle='JustNow · 体验选取（仅本地测试）'
    Wait-Until { [Fixture]::FindWindow('#32770',$demoTitle) -ne 0 } 'No trial chooser on second launch'
    $dialog=[Fixture]::FindWindow('#32770',$demoTitle)
    Assert-Owner $dialog $app
    Wait-Until { [Fixture]::GetForegroundWindow() -eq $dialog -and (Test-Expanded) } 'Trial panel missing'
    Wait-Until {
        $area=[Windows.Forms.Screen]::FromHandle($dialog).WorkingArea
        $d=Get-Box $dialog
        $p=Get-Box $panel
        $scale=[Fixture]::GetDpiForWindow($dialog)/96.0
        $wide=($area.Width -ge 930*$scale)
        $minWidth=[Math]::Min(900*$scale, $area.Width-370*$scale)
        $minHeight=[Math]::Min(600*$scale, $area.Height-30*$scale)
        ($d.Right-$d.Left -ge $minWidth) -and ($d.Bottom-$d.Top -ge $minHeight) -and
            (!$wide -or ($p.Left -ge $d.Right -and $p.Right -le $area.Right))
    } 'First trial too small or sidecar not on the right'
    Test-Click 306 25
    Wait-Until {Test-Folded} 'Trial panel did not fold'
    Test-Reopen
    Start-Sleep -Milliseconds 220
    Test-Click 100 162
    if($Confirm){
        Start-Sleep -Milliseconds 500
        $openButton=[Fixture]::GetDlgItem($dialog,1)
        Assert-Owner $openButton $app
        $null=[Fixture]::PostMessage($openButton,0xf5,0,0)
    }
    Wait-Until { [Fixture]::FindWindow('#32770','JustNow') -ne 0 } 'Trial did not return a result'
    $message=[Fixture]::FindWindow('#32770','JustNow')
    Assert-Owner $message $app
    $label=[IntPtr]::Zero
    $text=[Text.StringBuilder]::new(4096)
    do {
        $label=[Fixture]::FindWindowEx($message,$label,'Static',$null)
        if($label -eq 0){throw 'Trial did not show the selected local path'}
        $null=[Fixture]::ReadText($label,0x0D,$text.Capacity,$text)
    } until ($text.ToString().EndsWith($first))
    $null=[Fixture]::PostMessage($message,0x10,0,0)
    Wait-Until { ![Fixture]::IsWindowVisible($message) -and ![Fixture]::IsWindowVisible($panel) } 'Trial left a window open'
    Write-Output 'PASS second launch, trial panel, fold, reopen and local path'
    $kinds=@('fold','open','save','folder')
    if($Image){$kinds+='image'}
    foreach($kind in $kinds){
        $caption="JustNow Test $kind " + [guid]::NewGuid().ToString('N')
        $psi=[Diagnostics.ProcessStartInfo]::new((Get-Command pwsh.exe).Source)
        $psi.Arguments='-NoProfile -STA -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($hostCode))
        $psi.UseShellExecute=$false
        $psi.CreateNoWindow=$true
        $psi.Environment['TEST_KIND']=$kind
        $psi.Environment['TEST_DIR']=$initial.FullName
        $psi.Environment['TEST_OUTPUT']=$result
        $psi.Environment['TEST_CAPTION']=$caption
        $child=[Diagnostics.Process]::Start($psi)
        Wait-Until { [Fixture]::FindWindow('#32770',$caption) -ne 0 } "No $kind dialog"
        $dialog=[Fixture]::FindWindow('#32770',$caption)
        Assert-Owner $dialog $child
        $null=[Fixture]::SetForegroundWindow($dialog)
        Wait-Until { [Fixture]::GetForegroundWindow() -eq $dialog } 'Dialog did not get focus'
        if($kind -eq 'fold'){
            Wait-Until {Test-Expanded} 'Missing initial panel'
            Start-Sleep -Milliseconds 200
            Test-Click 306 25
            Wait-Until {Test-Folded} 'Missing reopen button'
            $null=[Fixture]::PostMessage($dialog,0x10,0,0)
            Wait-Until { $child.HasExited -and ![Fixture]::IsWindowVisible($panel) } 'Orphaned reopen button'
            Write-Output 'PASS native close while folded'
        }elseif($kind -in 'open','image'){
            Wait-Until {Test-Expanded} 'New dialog did not start expanded'
            Start-Sleep -Milliseconds 350
            Read-Metrics "Visible"
            $pos=Get-Box $panel
            $null=[Fixture]::SetWindowPos($dialog,0,40,60,0,0,0x15)
            Start-Sleep -Milliseconds 200
            $new=Get-Box $panel
            if($new.Top -eq $pos.Top -and $new.Left -eq $pos.Left){
                $null=[Fixture]::SetWindowPos($dialog,0,140,5,0,0,0x15)
                Start-Sleep -Milliseconds 300
                $new=Get-Box $panel
                if($new.Top -eq $pos.Top -and $new.Left -eq $pos.Left){throw "Panel did not follow"}
            }
            if($Screenshot -and $kind -eq 'open'){
                $bmp=[Drawing.Bitmap]::new(($new.Right-$new.Left),($new.Bottom-$new.Top))
                $g=[Drawing.Graphics]::FromImage($bmp)
                $g.CopyFromScreen($new.Left,$new.Top,0,0,$bmp.Size)
                # Mask clipboard thumbnail before writing a local preview.
                $scale=[Fixture]::GetDpiForWindow($panel)/96.0
                if ([Windows.Forms.Clipboard]::ContainsImage()){
                    $g.FillRectangle([Drawing.Brushes]::WhiteSmoke,[int](20*$scale),[int](60*$scale),[int](58*$scale),[int](42*$scale))
                }
                $null=New-Item -Type Directory -Force -Path (Join-Path $PSScriptRoot '..\target')
                $bmp.Save((Join-Path $PSScriptRoot '..\target\panel.png'),[Drawing.Imaging.ImageFormat]::Png)
                $g.Dispose();$bmp.Dispose()
            }
            if([Fixture]::GetForegroundWindow() -ne $dialog){throw 'Panel took focus'}
            if ($kind -eq 'image'){Test-Click 100 81}else{
                Test-FoldCycle
                Start-Sleep -Milliseconds 220
                Test-Click 100 162
            }
            if($Confirm){
                Start-Sleep -Milliseconds 500
                Assert-Owner $dialog $child
                $openButton=[Fixture]::GetDlgItem($dialog,1)
                Assert-Owner $openButton $child
                $null=[Fixture]::PostMessage($openButton,0xf5,0,0)
            }
            Wait-Until { $child.HasExited } "Did not select $kind"
            $path=[IO.File]::ReadAllText($result)
            if($kind -eq 'image'){
                if($path -notmatch 'JustNow-\d+\.png$' -or [IO.Path]::GetDirectoryName($path) -ne (Join-Path ([IO.Path]::GetTempPath()) 'JustNow\images')){throw 'Unexpected PNG path'}
                $test=[Drawing.Image]::FromFile($path)
                if($test.Width -lt 1 -or $test.Height -lt 1){throw 'Invalid PNG'}
                $test.Dispose()
                [IO.File]::Delete($path)
            }elseif($path -cne $first){throw 'Wrong file selected'}
            Wait-Until { ![Fixture]::IsWindowVisible($panel) } 'Panel did not hide'
            Read-Metrics "Closed"
            Write-Output "PASS $kind selection, position tracking, focus and dismissal"
        }else{
            Start-Sleep -Milliseconds 940
            if([Fixture]::IsWindowVisible($panel)){throw "False positive $kind"}
            $null=[Fixture]::PostMessage($dialog,0x10,0,0)
            Wait-Until { $child.HasExited } "Could not close $kind"
            Write-Output "PASS ignored $kind"
        }
        $child.Dispose()
        $child=$null
    }
    Read-Metrics "After tests"
}finally{
    if($child -and !$child.HasExited){$child.Kill();$child.WaitForExit()}
    if($app -and !$app.HasExited -and $panel -ne 0){
        Assert-Owner $panel $app
        $null=[Fixture]::PostMessage($panel,0x10,0,0)
        if(!$app.WaitForExit(2000)){$app.Kill()}
    }
    if ($root.Parent.FullName.TrimEnd('\') -eq ([IO.Path]::GetTempPath()).TrimEnd('\') -and $root.Name.StartsWith('justnow-fixture-')){
        Remove-Item -LiteralPath $root.FullName -Force -Recurse
    }
}
