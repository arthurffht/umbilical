# Asks the Windows shell, from outside the helper, whether it knows the status icon of `umbilical-native tray`
# (tests/native.luau). The helper registers one icon (id 1) on its hidden window of class UmbilicalTrayWindow, titled
# with the tray's name.
#
#   tray_probe.ps1 -Name <tray name>       finds the window, then asks about its icon
#   tray_probe.ps1 -Window <handle>        asks about the icon of a window that may be gone: an icon its owner did
#                                          not delete (a "ghost") is still known to the shell
#   tray_probe.ps1 -Window <handle> -Delete   first tries to delete the icon itself (NIM_DELETE)
#
# Prints `window=<handle> present=<True|False> deleted=<True|False|-> hresult=<hex> rect=<left>,<top>,<right>,<bottom>`.
# `present` is Shell_NotifyIconGetRect succeeding: S_OK (0), or S_FALSE (1) for an icon without its own place on the
# taskbar (in the hidden overflow), and failure (E_FAIL) once the icon is deleted. Some versions of Windows also fail
# it for an icon whose process was killed, so `deleted` is the second opinion: NIM_DELETE succeeds only while the
# shell still holds the icon, which after the helper removed it itself it does not.
param([string]$Name = "", [long]$Window = 0, [switch]$Delete)

$ErrorActionPreference = "Stop"
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class TrayProbe {
    [StructLayout(LayoutKind.Sequential)]
    public struct Identifier {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public Guid guidItem;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int left, top, right, bottom; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct Data {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public IntPtr hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szTip;
        public uint dwState;
        public uint dwStateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string szInfo;
        public uint uVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string szInfoTitle;
        public uint dwInfoFlags;
        public Guid guidItem;
        public IntPtr hBalloonIcon;
    }

    [DllImport("shell32.dll")]
    public static extern int Shell_NotifyIconGetRect(ref Identifier identifier, out Rect iconLocation);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    public static extern bool Shell_NotifyIconW(uint message, ref Data data);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindowW(string className, string windowName);
}
"@

$handle = [IntPtr]$Window
if ($Name -ne "") {
    $handle = [TrayProbe]::FindWindowW("UmbilicalTrayWindow", $Name)
}
$deleted = "-"
if ($Delete) {
    $data = New-Object TrayProbe+Data
    $data.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($data)
    $data.hWnd = $handle
    $data.uID = 1
    $deleted = [TrayProbe]::Shell_NotifyIconW(2, [ref]$data)
}
$present = $false
$hresult = -1
$rect = New-Object TrayProbe+Rect
if ($handle -ne [IntPtr]::Zero) {
    $identifier = New-Object TrayProbe+Identifier
    $identifier.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($identifier)
    $identifier.hWnd = $handle
    $identifier.uID = 1
    $hresult = [TrayProbe]::Shell_NotifyIconGetRect([ref]$identifier, [ref]$rect)
    $present = $hresult -ge 0
}
Write-Output ("window={0} present={1} deleted={2} hresult=0x{3:X8} rect={4},{5},{6},{7}" -f $handle.ToInt64(), $present, $deleted, $hresult, $rect.left, $rect.top, $rect.right, $rect.bottom)
