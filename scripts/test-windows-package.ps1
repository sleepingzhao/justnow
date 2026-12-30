# Run in a disposable Windows desktop session. Never drive a user's actual dialog.
param([switch]$DisposableDesktop)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -and !$DisposableDesktop) {
  throw 'Use a disposable Windows VM and pass -DisposableDesktop.'
}
$root = (Resolve-Path "$PSScriptRoot\..").Path
$zips = @(Get-ChildItem "$root\dist\JustNow-Windows-x64-*.zip")
if ($zips.Count -ne 1) { throw 'Expected exactly one release ZIP in dist' }
$zip = $zips[0]
$checksum = Get-Content -LiteralPath ($zip.FullName + '.sha256') -Raw
if (!($checksum.Trim() -match '^([0-9A-Fa-f]{64})  ([A-Za-z0-9.\-]+)$')) { throw 'Invalid expected SHA-256' }
$expectedHash = $Matches[1]
if ($Matches[2] -ne $zip.Name -or (Get-FileHash -LiteralPath $zip.FullName -Algorithm SHA256).Hash -ne $expectedHash) {
  throw 'Windows ZIP SHA-256 mismatch'
}
$temp = [IO.Directory]::CreateTempSubdirectory('justnow-pkg-')
$proc = $null
try {
  Expand-Archive -LiteralPath $zip.FullName -DestinationPath $temp.FullName
  $pkg = Join-Path $temp.FullName $zip.BaseName
  $exe = Get-Item (Join-Path $pkg 'JustNow.exe')
  $version = $zip.BaseName -replace '^JustNow-Windows-x64-',''
  if ($exe.VersionInfo.ProductVersion -ne $version) { throw 'ZIP version != executable resource version' }
  foreach ($required in @('LICENSE','THIRD-PARTY-NOTICES.txt','licenses/rust-standard-library.html','licenses/source-notices/core-dependencies.txt','README-Windows.txt')) {
    if (!(Test-Path -LiteralPath (Join-Path $pkg $required))) { throw "Missing release file: $required" }
  }
  $b = [IO.File]::ReadAllBytes($exe.FullName)
  $pe = [BitConverter]::ToInt32($b,0x3c)
  if ([BitConverter]::ToUInt32($b,$pe) -ne 0x4550 -or [BitConverter]::ToUInt16($b,($pe+4)) -ne 0x8664) { throw 'Not an x86-64 PE' }

  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class JustNowPackageFixture {
  [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls,string title);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window,out uint pid);
  [DllImport("user32.dll", EntryPoint="PostMessageW")] public static extern bool PostMessage(IntPtr window,uint msg,IntPtr wp,IntPtr lp);
}
'@
  if ([JustNowPackageFixture]::FindWindow('JustNow.Sidecar.v1','JustNow') -ne [IntPtr]::Zero) { throw 'Another JustNow instance is already active; refusing to interact with it' }
  $dir = $temp.CreateSubdirectory('synthetic-files')
  [IO.File]::WriteAllText((Join-Path $dir.FullName '测试 sample.txt'), 'synthetic')
  $s = [Diagnostics.ProcessStartInfo]::new($exe.FullName)
  $s.UseShellExecute = $false
  $s.WorkingDirectory = $pkg
  $s.Environment['TEMP'] = $temp.FullName
  $s.Environment['TMP'] = $temp.FullName
  $s.ArgumentList.Add('--folder')
  $s.ArgumentList.Add($dir.FullName)
  $s.ArgumentList.Add('--confirm')
  $proc = [Diagnostics.Process]::Start($s)
  $watch = [Diagnostics.Stopwatch]::StartNew()
  do {
    Start-Sleep -Milliseconds 100
    if ($proc.HasExited) { throw "Packaged app exited early: $($proc.ExitCode)" }
    $window = [JustNowPackageFixture]::FindWindow('JustNow.Sidecar.v1','JustNow')
    $owner = [uint32]0
    if ($window -ne [IntPtr]::Zero) { $null = [JustNowPackageFixture]::GetWindowThreadProcessId($window,[ref]$owner) }
  } until ($owner -eq $proc.Id -or $watch.Elapsed.TotalSeconds -gt 10)
  if ($owner -ne $proc.Id) { throw 'Packaged GUI entry point did not create its own sidecar window' }
  Start-Sleep -Milliseconds 400
  $null = [JustNowPackageFixture]::GetWindowThreadProcessId($window,[ref]$owner)
  if ($proc.HasExited -or $owner -ne $proc.Id) { throw 'Lost ownership of test window' }
  if (![JustNowPackageFixture]::PostMessage($window,0x10,0,0)) { throw 'Failed to close fixture window' }
  if (!$proc.WaitForExit(6000) -or $proc.ExitCode -ne 0) { throw 'Packaged app failed to exit normally' }
  Write-Output "PASS: x64 PE, resource version, licenses, actual GUI launch, owned window and clean shutdown ($version)."
} finally {
  if ($null -ne $proc) {
    if (!$proc.HasExited) { $proc.Kill(); $proc.WaitForExit(3000) | Out-Null }
    $proc.Dispose()
  }
  $temp.Delete($true)
}
