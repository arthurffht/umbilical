param(
    [Parameter(Mandatory)] [string]$Place,
    [Parameter(Mandatory)] [string]$Script,
    [Parameter(Mandatory)] [string]$Out,
    [int]$TimeoutSec = 600,
    [switch]$Show
)
# Copied from Subframe (.lune/lib/studio-hidden.ps1, same author).
# Runs Roblox Studio through its official command-line interface (RunScript task) without getting in the user's
# way: every Studio window is hidden as soon as it appears, and whenever the hidden Studio takes the keyboard focus
# (it activates itself at start and around each playtest) the focus goes straight back to the window the user was
# using. Only the Studio process started here is touched; an open dev Studio is left alone. After the timeout the
# process is killed.
# Prints one line: STUDIO exit=<code|timeout|missing> seconds=<n> peakMB=<n> hidden=<windows> focusReturned=<n>
$ErrorActionPreference = 'Stop'
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class SubframeStudio {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();

    public static int HideAll(uint pid) {
        int n = 0;
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p == pid && IsWindowVisible(h)) { ShowWindow(h, 0); n++; }
            return true;
        }, IntPtr.Zero);
        return n;
    }
    public static IntPtr Foreground() { return GetForegroundWindow(); }
    public static uint OwnerOf(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return p; }
    // Give the focus back to `target`. Attaching to the input of the (Studio) thread that owns the foreground
    // lets this process change the foreground window without synthetic key presses.
    public static bool Restore(IntPtr target) {
        if (target == IntPtr.Zero || !IsWindow(target)) return false;
        IntPtr fg = GetForegroundWindow();
        uint dummy;
        uint fgThread = GetWindowThreadProcessId(fg, out dummy);
        uint me = GetCurrentThreadId();
        bool attached = fgThread != 0 && fgThread != me && AttachThreadInput(me, fgThread, true);
        bool ok = SetForegroundWindow(target);
        if (attached) AttachThreadInput(me, fgThread, false);
        return ok;
    }
}
"@
$exe = Get-ChildItem "$env:LOCALAPPDATA\Roblox\Versions\*\RobloxStudioBeta.exe" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime | Select-Object -Last 1
if (-not $exe) { "STUDIO exit=missing seconds=0 peakMB=0 hidden=0 focusReturned=0"; exit 2 }
if (Test-Path $Out) { Remove-Item $Out -Force }
$studioArgs = @('--task', 'RunScript', '--localPlaceFile', "`"$Place`"", '--runScriptFile', "`"$Script`"",
    '--outputFile', "`"$Out`"", '--quitAfterExecution')
$userWindow = [SubframeStudio]::Foreground()
$start = Get-Date
$proc = Start-Process -FilePath $exe.FullName -ArgumentList $studioArgs -WindowStyle ($(if ($Show) { 'Normal' } else { 'Hidden' })) -PassThru
$studioPid = [uint32]$proc.Id
$peakMB = 0; $hidden = 0; $returned = 0
while (-not $proc.HasExited) {
    $elapsed = ((Get-Date) - $start).TotalSeconds
    if ($elapsed -ge $TimeoutSec) { break }
    if (-not $Show) {
        $hidden += [SubframeStudio]::HideAll($studioPid)
        $fg = [SubframeStudio]::Foreground()
        if ($fg -ne [IntPtr]::Zero) {
            if ([SubframeStudio]::OwnerOf($fg) -eq $studioPid) {
                if ([SubframeStudio]::Restore($userWindow)) { $returned++ }
            } else {
                $userWindow = $fg  # follow the user to whatever window they use now
            }
        }
    }
    try { $proc.Refresh(); $mb = [int]($proc.WorkingSet64 / 1MB); if ($mb -gt $peakMB) { $peakMB = $mb } } catch {}
    # Studio shows its first window ~1-2 s after start: poll fast early, then often enough to return focus at once.
    if ($elapsed -lt 20) { Start-Sleep -Milliseconds 10 } else { Start-Sleep -Milliseconds 50 }
}
$seconds = [int]((Get-Date) - $start).TotalSeconds
if (-not $proc.HasExited) {
    & taskkill.exe /PID $proc.Id /T /F | Out-Null
    "STUDIO exit=timeout seconds=$seconds peakMB=$peakMB hidden=$hidden focusReturned=$returned"
    exit 1
}
"STUDIO exit=$($proc.ExitCode) seconds=$seconds peakMB=$peakMB hidden=$hidden focusReturned=$returned"
