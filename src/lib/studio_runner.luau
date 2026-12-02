--!strict
-- Runs Roblox Studio through its official CLI (RunScript task) with hidden windows and focus restoration,
-- without touching any Studio window the user already has open. The PowerShell helper is embedded here and
-- written once under %LOCALAPPDATA%\Umbilical\, keeping umbilical.exe a single standalone executable.

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")

local pathLib = require("./path")

local studioRunner = {}

export type RunOptions = {
	place: string,
	script: string,
	out: string,
	timeout: number?,
	show: boolean?,
}

export type RunResult = {
	ok: boolean,
	exit: string,
	seconds: number,
	peakMB: number,
	summary: string,
	output: string,
}

local HELPER_SOURCE = [=[
param(
    [Parameter(Mandatory)] [string]$Place,
    [Parameter(Mandatory)] [string]$Script,
    [Parameter(Mandatory)] [string]$Out,
    [int]$TimeoutSec = 600,
    [switch]$Show
)
$ErrorActionPreference = 'Stop'
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class UmbilicalStudioWin {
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
$userWindow = [UmbilicalStudioWin]::Foreground()
$start = Get-Date
$proc = Start-Process -FilePath $exe.FullName -ArgumentList $studioArgs -WindowStyle ($(if ($Show) { 'Normal' } else { 'Hidden' })) -PassThru
$studioPid = [uint32]$proc.Id
$peakMB = 0; $hidden = 0; $returned = 0
while (-not $proc.HasExited) {
    $elapsed = ((Get-Date) - $start).TotalSeconds
    if ($elapsed -ge $TimeoutSec) { break }
    if (-not $Show) {
        $hidden += [UmbilicalStudioWin]::HideAll($studioPid)
        $fg = [UmbilicalStudioWin]::Foreground()
        if ($fg -ne [IntPtr]::Zero) {
            if ([UmbilicalStudioWin]::OwnerOf($fg) -eq $studioPid) {
                if ([UmbilicalStudioWin]::Restore($userWindow)) { $returned++ }
            } else {
                $userWindow = $fg
            }
        }
    }
    try { $proc.Refresh(); $mb = [int]($proc.WorkingSet64 / 1MB); if ($mb -gt $peakMB) { $peakMB = $mb } } catch {}
    if ($elapsed -lt 20) { Start-Sleep -Milliseconds 10 } else { Start-Sleep -Milliseconds 50 }
}
$seconds = [int]((Get-Date) - $start).TotalSeconds
if (-not $proc.HasExited) {
    & taskkill.exe /PID $proc.Id /T /F | Out-Null
    "STUDIO exit=timeout seconds=$seconds peakMB=$peakMB hidden=$hidden focusReturned=$returned"
    exit 1
}
"STUDIO exit=$($proc.ExitCode) seconds=$seconds peakMB=$peakMB hidden=$hidden focusReturned=$returned"
]=]

local THROTTLE_FLAGS: { [string]: string } = {
	FFlagStudioDelayRenderThrottleOnFocusLoss = "True",
	DFFlagStudioDelayRenderThrottleOnFocusLoss = "True",
	FIntStudioRenderThrottleFocusLossDelaySeconds = "86400",
	DFIntStudioRenderThrottleFocusLossDelaySeconds = "86400",
}

local function windowsPath(p: string): string
	return (string.gsub(p, "/", "\\"))
end

-- Ensures Studio does not throttle playtests immediately when hidden/unfocused.
function studioRunner.ensureThrottleFlags(localAppDataOverride: string?, onWarning: ((string) -> ())?)
	local localAppData = localAppDataOverride or process.env.LOCALAPPDATA
	if not localAppData or localAppData == "" then
		return
	end
	local warnOut = onWarning or function(message: string)
		stdio.ewrite(message .. "\n")
	end
	local versions = pathLib.join(localAppData, "Roblox/Versions")
	if not fs.isDir(versions) then
		return
	end
	for _, name in fs.readDir(versions) do
		local dirPath = pathLib.join(versions, name)
		if fs.isFile(pathLib.join(dirPath, "RobloxStudioBeta.exe")) then
			local settingsDir = pathLib.join(dirPath, "ClientSettings")
			local settingsPath = pathLib.join(settingsDir, "ClientAppSettings.json")
			local current: { [string]: any } = {}
			if fs.isFile(settingsPath) then
				local ok, decoded = pcall(function(): any
					return serde.decode("json" :: "json", fs.readFile(settingsPath))
				end)
				if ok and type(decoded) == "table" and decoded[1] == nil then
					current = decoded
				else
					warnOut(
						`warning: {pathLib.display(settingsPath)} could not be parsed as JSON; leaving it untouched`
					)
					continue
				end
			end
			local changed = false
			for key, value in THROTTLE_FLAGS do
				if current[key] ~= value then
					current[key] = value
					changed = true
				end
			end
			if changed then
				if not fs.isDir(settingsDir) then
					fs.writeDir(settingsDir)
				end
				fs.writeFile(settingsPath, serde.encode("json", current, true))
			end
		end
	end
end

local function ensureHelper(): string
	local base = process.env.LOCALAPPDATA or process.env.TEMP or "."
	local cacheDir = pathLib.join(base, "Umbilical")
	if not fs.isDir(cacheDir) then
		fs.writeDir(cacheDir)
	end
	local hash = string.sub(serde.hash("sha256", HELPER_SOURCE), 1, 12)
	local helperPath = pathLib.join(cacheDir, `studio-hidden-{hash}.ps1`)
	if not fs.isFile(helperPath) then
		fs.writeFile(helperPath, HELPER_SOURCE)
	end
	return helperPath
end

function studioRunner.run(options: RunOptions): RunResult
	studioRunner.ensureThrottleFlags()
	local helperPath = ensureHelper()
	local params = {
		"-NoProfile",
		"-ExecutionPolicy",
		"Bypass",
		"-File",
		windowsPath(helperPath),
		"-Place",
		windowsPath(options.place),
		"-Script",
		windowsPath(options.script),
		"-Out",
		windowsPath(options.out),
		"-TimeoutSec",
		tostring(math.floor(options.timeout or 300)),
	}
	if options.show then
		table.insert(params, "-Show")
	end
	local result = process.exec("powershell", params)
	local combined = result.stdout .. result.stderr
	local summary = string.match(combined, "STUDIO [^\r\n]*") or ("STUDIO " .. combined)
	local exitVal = string.match(summary, "exit=([^%s]+)") or (if result.ok then "0" else "error")
	local seconds = tonumber(string.match(summary, "seconds=(%d+)")) or 0
	local peakMB = tonumber(string.match(summary, "peakMB=(%d+)")) or 0
	local output = if fs.isFile(options.out) then fs.readFile(options.out) else ""
	return {
		ok = result.ok and exitVal == "0",
		exit = exitVal,
		seconds = seconds,
		peakMB = peakMB,
		summary = summary,
		output = output,
	}
end

return studioRunner
