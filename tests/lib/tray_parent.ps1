# Starts `umbilical-native tray <name>` as its own child and waits (tests/native.luau kills this process to see that
# the helper removes its icon when its parent dies). Prints `<first line of the helper> <helper pid>`.
param([string]$Helper, [string]$Name)

$ErrorActionPreference = "Stop"
$info = New-Object System.Diagnostics.ProcessStartInfo
$info.FileName = $Helper
$info.Arguments = "tray $Name"
$info.UseShellExecute = $false
$info.RedirectStandardInput = $true
$info.RedirectStandardOutput = $true
$child = [System.Diagnostics.Process]::Start($info)
$first = $child.StandardOutput.ReadLine()
[Console]::Out.WriteLine("$first $($child.Id)")
[Console]::Out.Flush()
Start-Sleep -Seconds 120
