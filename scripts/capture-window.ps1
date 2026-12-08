# Window helpers for scripts/screenshots.luau (Windows): park the windows of a Roblox Studio started for screenshots
# off screen, and capture one of its windows to a PNG.
#
#   powershell -File scripts/capture-window.ps1 -Park -Exclude 123,456 -Seconds 600
#   powershell -File scripts/capture-window.ps1 -List -Exclude 123,456
#   powershell -File scripts/capture-window.ps1 -Handle 789 -Exclude 123,456 -Width 340 -Height 420
#   powershell -File scripts/capture-window.ps1 -Handle 789 -Exclude 123,456 -Out shot.png [-ContentWidth 340 -ContentHeight 400]
#
# -List prints the visible Studio windows ("handle width height title"). Floating plugin widgets have no window title, so
# the caller finds the panel's window by hiding and showing the widget; -Title still selects a titled window.
# -Exclude lists the Studio processes that were already running (yours): their windows are never touched. Parked
# windows stay composed by the desktop window manager, so PrintWindow (PW_RENDERFULLCONTENT) still reads them.
# -Width/-Height resize the window (in logical pixels; without -Out, that is all). -ContentWidth/-ContentHeight crop the
# capture to the window's content (the plugin widget's AbsoluteSize), bottom-aligned, without the title bar.
param(
	[switch]$Park,
	[switch]$List,
	[long]$Handle = 0,
	[string]$Title = "",
	[string]$Out = "",
	[string]$Exclude = "",
	[int]$Seconds = 600,
	[int]$Width = 0,
	[int]$Height = 0,
	[double]$ContentWidth = 0,
	[double]$ContentHeight = 0,
	[string]$Expect = "",
	[int]$Settle = 700
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class UmbilicalWindows {
	public delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);
	[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
	[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc proc, IntPtr lParam);
	[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int max);
	[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
	[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
	[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
	[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
	[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
	[DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr hwnd, IntPtr rect, IntPtr region, uint flags);
	[DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
	[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
	[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
	[DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
	[DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out RECT rect, int size);

	public static uint ProcessOf(IntPtr hwnd) {
		uint pid;
		GetWindowThreadProcessId(hwnd, out pid);
		return pid;
	}

	public static string TitleOf(IntPtr hwnd) {
		var text = new StringBuilder(256);
		GetWindowText(hwnd, text, 256);
		return text.ToString();
	}

	public static List<IntPtr> Visible(uint[] pids) {
		var found = new List<IntPtr>();
		EnumWindows((hwnd, l) => {
			if (IsWindowVisible(hwnd) && Array.IndexOf(pids, ProcessOf(hwnd)) >= 0) found.Add(hwnd);
			return true;
		}, IntPtr.Zero);
		return found;
	}
}
"@

# Physical pixels everywhere (per-monitor DPI aware v2).
[void][UmbilicalWindows]::SetProcessDpiAwarenessContext([IntPtr](-4))

$excluded = @($Exclude -split "," | Where-Object { $_ -match "^\d+$" } | ForEach-Object { [uint32]$_ })
function Get-StudioPids {
	return [uint32[]]@(Get-Process -Name "RobloxStudioBeta" -ErrorAction SilentlyContinue |
		ForEach-Object { [uint32]$_.Id } | Where-Object { $excluded -notcontains $_ })
}

if ($Park) {
	$parked = @{}
	$left = [System.Windows.Forms.SystemInformation]::VirtualScreen.Right + 60
	$userWindow = [UmbilicalWindows]::GetForegroundWindow()
	$deadline = (Get-Date).AddSeconds($Seconds)
	$seen = $false
	while ((Get-Date) -lt $deadline) {
		$pids = Get-StudioPids
		if ($pids.Count -eq 0) {
			if ($seen) { break }
			Start-Sleep -Milliseconds 100
			continue
		}
		$seen = $true
		foreach ($hwnd in [UmbilicalWindows]::Visible($pids)) {
			$key = $hwnd.ToInt64()
			$rect = New-Object UmbilicalWindows+RECT
			[void][UmbilicalWindows]::GetWindowRect($hwnd, [ref]$rect)
			if ($rect.Left -lt $left - 20) {
				# Keep its size; SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
				[void][UmbilicalWindows]::SetWindowPos($hwnd, [IntPtr]::Zero, $left, 40, 0, 0, 0x0015)
				$parked[$key] = $true
			}
		}
		$foreground = [UmbilicalWindows]::GetForegroundWindow()
		if ($userWindow -ne [IntPtr]::Zero -and $pids -contains [UmbilicalWindows]::ProcessOf($foreground)) {
			[void][UmbilicalWindows]::SetForegroundWindow($userWindow)
		}
		Start-Sleep -Milliseconds 100
	}
	Write-Output "parked $($parked.Count) window(s)"
	exit 0
}

$pids = Get-StudioPids
if (-not $pids) {
	if ($List) { exit 0 }
	throw "no Roblox Studio started for screenshots is running"
}
if ($List) {
	foreach ($candidate in [UmbilicalWindows]::Visible($pids)) {
		$rect = New-Object UmbilicalWindows+RECT
		[void][UmbilicalWindows]::GetWindowRect($candidate, [ref]$rect)
		Write-Output "$($candidate.ToInt64()) $($rect.Right - $rect.Left) $($rect.Bottom - $rect.Top) $([UmbilicalWindows]::TitleOf($candidate))"
	}
	exit 0
}
$hwnd = [IntPtr]::Zero
foreach ($candidate in [UmbilicalWindows]::Visible($pids)) {
	if (($Handle -ne 0 -and $candidate.ToInt64() -eq $Handle) -or ($Handle -eq 0 -and $Title -ne "" -and [UmbilicalWindows]::TitleOf($candidate) -eq $Title)) {
		$hwnd = $candidate
		break
	}
}
if ($hwnd -eq [IntPtr]::Zero) {
	$titles = @([UmbilicalWindows]::Visible($pids) | ForEach-Object { "$($_.ToInt64()) '" + [UmbilicalWindows]::TitleOf($_) + "'" }) -join ", "
	throw "no visible Studio window $(if ($Handle -ne 0) { $Handle } else { "titled '$Title'" }) (Studio processes: $($pids -join ","); windows: $titles)"
}

$scale = [UmbilicalWindows]::GetDpiForWindow($hwnd) / 96.0
if ($Width -gt 0 -and $Height -gt 0) {
	$rect = New-Object UmbilicalWindows+RECT
	[void][UmbilicalWindows]::GetWindowRect($hwnd, [ref]$rect)
	# SWP_NOZORDER | SWP_NOACTIVATE. Through another size first: an unfocused Studio may not repaint a panel whose
	# window keeps its size, and the capture would show the panel before the last scene.
	[void][UmbilicalWindows]::SetWindowPos($hwnd, [IntPtr]::Zero, $rect.Left, $rect.Top, [int]($Width * $scale) - 8, [int]($Height * $scale) - 8, 0x0014)
	Start-Sleep -Milliseconds 200
	[void][UmbilicalWindows]::SetWindowPos($hwnd, [IntPtr]::Zero, $rect.Left, $rect.Top, [int]($Width * $scale), [int]($Height * $scale), 0x0014)
	Start-Sleep -Milliseconds $Settle
}
if ($Out -eq "") {
	Write-Output "resized $($hwnd.ToInt64()) to $($Width)x$($Height) (scale $scale)"
	exit 0
}

function Get-Panel {
	$window = New-Object UmbilicalWindows+RECT
	[void][UmbilicalWindows]::GetWindowRect($hwnd, [ref]$window)
	# The visible frame, without the invisible resize borders (DWMWA_EXTENDED_FRAME_BOUNDS).
	$frame = New-Object UmbilicalWindows+RECT
	[void][UmbilicalWindows]::DwmGetWindowAttribute($hwnd, 9, [ref]$frame, 16)
	$w = $window.Right - $window.Left
	$h = $window.Bottom - $window.Top
	$bitmap = New-Object System.Drawing.Bitmap $w, $h
	$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
	$hdc = $graphics.GetHdc()
	# PW_RENDERFULLCONTENT
	$ok = [UmbilicalWindows]::PrintWindow($hwnd, $hdc, 2)
	$graphics.ReleaseHdc($hdc)
	$graphics.Dispose()
	if (-not $ok) { throw "PrintWindow failed" }
	$crop = New-Object System.Drawing.Rectangle ($frame.Left - $window.Left), ($frame.Top - $window.Top), ($frame.Right - $frame.Left), ($frame.Bottom - $frame.Top)
	if ($ContentWidth -gt 0 -and $ContentHeight -gt 0) {
		# The content sits at the bottom of the frame, with the same border on the left, right and bottom.
		$cw = [int][Math]::Round($ContentWidth * $scale)
		$ch = [int][Math]::Round($ContentHeight * $scale)
		$border = [Math]::Max(0, [int][Math]::Floor(($crop.Width - $cw) / 2))
		$crop = New-Object System.Drawing.Rectangle ($crop.X + $border), ($crop.Bottom - $border - $ch), $cw, $ch
	}
	# The frame's bottom border can be a pixel thinner than its sides: then the top row is the title bar's last one.
	if ($ContentWidth -gt 0 -and $crop.Height -gt 2) {
		$titleRow = $true
		foreach ($x in @(($crop.X + 8), ($crop.X + [int]($crop.Width / 2)), ($crop.Right - 9))) {
			if ($bitmap.GetPixel($x, $crop.Y) -eq $bitmap.GetPixel($x, $crop.Y + 1)) { $titleRow = $false }
		}
		if ($titleRow) { $crop = New-Object System.Drawing.Rectangle $crop.X, ($crop.Y + 1), $crop.Width, ($crop.Height - 1) }
	}
	$clipped = $bitmap.Clone($crop, $bitmap.PixelFormat)
	$bitmap.Dispose()
	return $clipped
}

# An unfocused Studio sometimes shows the panel as it was before the last scene, or half repainted after a resize.
# So: ask for a repaint, take two captures half a second apart, and keep them only when they are the same and (with
# -Expect dark|light) the four corners have the theme's background; otherwise resize back and forth and retry.
function Test-Same($one, $two) {
	$area = New-Object System.Drawing.Rectangle 0, 0, $one.Width, $one.Height
	$format = [System.Drawing.Imaging.PixelFormat]::Format32bppArgb
	$md5 = [System.Security.Cryptography.MD5]::Create()
	$hashes = foreach ($image in @($one, $two)) {
		$data = $image.LockBits($area, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, $format)
		$buffer = New-Object byte[] ($data.Stride * $data.Height)
		[System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $buffer, 0, $buffer.Length)
		$image.UnlockBits($data)
		[Convert]::ToBase64String($md5.ComputeHash($buffer))
	}
	return $hashes[0] -eq $hashes[1]
}
function Test-Theme($image) {
	if ($Expect -eq "") { return $true }
	$right = $image.Width - 5
	$bottom = $image.Height - 5
	foreach ($point in @(@(4, 4), @($right, 4), @(4, $bottom), @($right, $bottom))) {
		$pixel = $image.GetPixel($point[0], $point[1])
		$isDark = ($pixel.R * 0.299 + $pixel.G * 0.587 + $pixel.B * 0.114) -lt 128
		if ($isDark -ne ($Expect -eq "dark")) { return $false }
	}
	return $true
}

$attempts = 0
while ($true) {
	$attempts++
	# RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN | RDW_UPDATENOW
	[void][UmbilicalWindows]::RedrawWindow($hwnd, [IntPtr]::Zero, [IntPtr]::Zero, 0x0185)
	Start-Sleep -Milliseconds 300
	$first = Get-Panel
	Start-Sleep -Milliseconds 500
	$clipped = Get-Panel
	$good = (Test-Same $first $clipped) -and (Test-Theme $clipped)
	$first.Dispose()
	if ($good) { break }
	$clipped.Dispose()
	if ($attempts -ge 10) { throw "the panel did not settle$(if ($Expect -ne '') { " as $Expect" }) after $attempts tries" }
	$rect = New-Object UmbilicalWindows+RECT
	[void][UmbilicalWindows]::GetWindowRect($hwnd, [ref]$rect)
	$rw = $rect.Right - $rect.Left
	$rh = $rect.Bottom - $rect.Top
	[void][UmbilicalWindows]::SetWindowPos($hwnd, [IntPtr]::Zero, $rect.Left, $rect.Top, $rw - 8, $rh - 8, 0x0014)
	Start-Sleep -Milliseconds 300
	[void][UmbilicalWindows]::SetWindowPos($hwnd, [IntPtr]::Zero, $rect.Left, $rect.Top, $rw, $rh, 0x0014)
	Start-Sleep -Milliseconds 700
}
$clipped.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
Write-Output "captured $Out $($clipped.Width)x$($clipped.Height) scale=$scale$(if ($attempts -gt 1) { " after $attempts tries" })"
$clipped.Dispose()
