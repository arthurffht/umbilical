--!strict
-- OS-specific paths, suffixes, and Roblox Studio locations.
-- This is the single module in Umbilical that inspects `process.os` and OS environment variables.

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local pathLib = require("./path")

local platform = {}

export type StudioInstall = {
	name: string,
	root: string,
	executable: string,
	contentDir: string,
	clientSettingsPath: string,
}

function platform.isWindows(): boolean
	return process.os == "windows"
end

function platform.isMacOS(): boolean
	return process.os == "macos"
end

function platform.isLinux(): boolean
	return process.os == "linux"
end

local wslCache: boolean? = nil

-- Linux inside the Windows Subsystem for Linux: Studio runs on the Windows side, reachable under /mnt.
function platform.isWsl(): boolean
	if wslCache ~= nil then
		return wslCache
	end
	local result = false
	if process.os == "linux" then
		if process.env.WSL_DISTRO_NAME and process.env.WSL_DISTRO_NAME ~= "" then
			result = true
		else
			local ok, release = pcall(fs.readFile, "/proc/sys/kernel/osrelease")
			result = ok and string.find(string.lower(release), "microsoft", 1, true) ~= nil
		end
	end
	wslCache = result
	return result
end

function platform.exeSuffix(): string
	return if process.os == "windows" then ".exe" else ""
end

-- The release target of this machine: `<os>-<arch>`, the names Rojo, Lune and Rokit use (`windows-x86_64`,
-- `windows-aarch64`, `macos-aarch64`, `macos-x86_64`, `linux-x86_64`, `linux-aarch64`).
-- `UMBILICAL_TARGET` names it for a build that runs emulated: on GitHub's windows-11-arm runner Lune runs as x64
-- (`process.arch` says x86_64), and the release built there still targets windows-aarch64.
function platform.target(): string
	local os = process.os
	local arch = process.arch
	if os ~= "windows" and os ~= "macos" and os ~= "linux" then
		error(`unsupported OS: {os}`, 0)
	end
	local forced = process.env.UMBILICAL_TARGET
	if forced and forced ~= "" then
		if forced ~= `{os}-x86_64` and forced ~= `{os}-aarch64` then
			error(`UMBILICAL_TARGET {forced} is not a target of this OS ({os})`, 0)
		end
		return forced
	end
	if arch ~= "x86_64" and arch ~= "aarch64" then
		error(`unsupported architecture: {arch}`, 0)
	end
	return `{os}-{arch}`
end

-- Formats a normalized forward-slash path for OS native tools/APIs.
function platform.nativePath(p: string): string
	if process.os == "windows" then
		return (string.gsub(p, "/", "\\"))
	end
	return p
end

function platform.pathsEqual(a: string, b: string): boolean
	local normA = pathLib.normalize(a)
	local normB = pathLib.normalize(b)
	if process.os == "windows" then
		return string.lower(normA) == string.lower(normB)
	end
	return normA == normB
end

function platform.homeDir(): string
	if process.os == "windows" then
		return process.env.USERPROFILE or process.env.HOME or ""
	end
	return process.env.HOME or ""
end

function platform.tempDir(): string
	if process.os == "windows" then
		return process.env.TEMP or process.env.TMP or process.env.LOCALAPPDATA or "build"
	end
	return process.env.TMPDIR or "/tmp"
end

function platform.cacheDir(): string
	if process.os == "windows" then
		local base = process.env.LOCALAPPDATA or process.env.TEMP or "."
		return pathLib.join(base, "Umbilical")
	end
	if process.os == "linux" then
		local xdg = process.env.XDG_CACHE_HOME
		if xdg and xdg ~= "" then
			return pathLib.join(xdg, "umbilical")
		end
		return pathLib.join(process.env.HOME or process.env.TMPDIR or ".", ".cache/umbilical")
	end
	local home = process.env.HOME or process.env.TMPDIR or "."
	return pathLib.join(home, "Library/Caches/Umbilical")
end

function platform.toolsDir(): string
	if process.os == "windows" then
		local localAppData = process.env.LOCALAPPDATA
		if localAppData and localAppData ~= "" then
			return pathLib.join(localAppData, "Umbilical/tools")
		end
		return "build/tools"
	end
	return pathLib.join(platform.cacheDir(), "tools")
end

local function listDirs(folder: string): { string }
	local found: { string } = {}
	local ok, names = pcall(fs.readDir, folder)
	if ok then
		table.sort(names)
		for _, name in names do
			local full = pathLib.join(folder, name)
			if fs.isDir(full) then
				table.insert(found, full)
			end
		end
	end
	return found
end

local function dataHome(): string
	local xdg = process.env.XDG_DATA_HOME
	if xdg and xdg ~= "" then
		return xdg
	end
	return pathLib.join(platform.homeDir(), ".local/share")
end

-- Vinegar's data folders: its own installs of Studio (`versions/`) and the Wine prefix Studio runs in.
local function vinegarDataDirs(): { string }
	local home = platform.homeDir()
	return {
		pathLib.join(dataHome(), "vinegar"),
		pathLib.join(home, ".var/app/org.vinegarhq.Vinegar/data/vinegar"),
	}
end

-- The Windows `%LOCALAPPDATA%` folders Studio may use on Linux: the Windows user's own from WSL, or a Wine prefix's
-- user folders (Vinegar's Studio prefix, `$WINEPREFIX`, `~/.wine`). Only folders that exist, best first.
function platform.windowsLocalAppDataDirs(): { string }
	local dirs: { string } = {}
	local seen: { [string]: boolean } = {}
	local function add(dir: string)
		local normalized = pathLib.normalize(dir)
		if not seen[normalized] and fs.isDir(normalized) then
			seen[normalized] = true
			table.insert(dirs, normalized)
		end
	end
	if process.os ~= "linux" then
		return dirs
	end
	if platform.isWsl() then
		local ok, result = pcall(
			process.exec,
			"cmd.exe",
			{ "/d", "/c", "echo %LOCALAPPDATA%" },
			{ cwd = "/mnt/c" }
		)
		if ok and result.ok then
			local windowsPath = string.match(result.stdout, "^%s*(.-)%s*$") or ""
			local drive, rest = string.match(windowsPath, "^(%a):[\\/](.*)$")
			if drive and rest then
				add(`/mnt/{string.lower(drive)}/{string.gsub(rest, "\\", "/")}`)
			end
		end
		for _, user in listDirs("/mnt/c/Users") do
			if fs.isDir(pathLib.join(user, "AppData/Local/Roblox")) then
				add(pathLib.join(user, "AppData/Local"))
			end
		end
	end
	local prefixes: { string } = {}
	for _, data in vinegarDataDirs() do
		table.insert(prefixes, pathLib.join(data, "prefixes/studio"))
	end
	if process.env.WINEPREFIX and process.env.WINEPREFIX ~= "" then
		table.insert(prefixes, process.env.WINEPREFIX)
	end
	table.insert(prefixes, pathLib.join(platform.homeDir(), ".wine"))
	-- A prefix's own user first (`$USER`), then any other user that has a Roblox folder.
	local user = process.env.USER or ""
	for _, prefix in prefixes do
		if user ~= "" then
			add(pathLib.join(prefix, `drive_c/users/{user}/AppData/Local`))
		end
		for _, userDir in listDirs(pathLib.join(prefix, "drive_c/users")) do
			if fs.isDir(pathLib.join(userDir, "AppData/Local/Roblox")) then
				add(pathLib.join(userDir, "AppData/Local"))
			end
		end
	end
	return dirs
end

-- Resolves Studio's local Plugins folder: `UMBILICAL_STUDIO_PLUGINS` if set, then Lune's
-- `roblox.studioPluginPath()`, then the standard folder of the OS (on Linux, the one of Studio under WSL or Wine).
function platform.studioPluginsFolder(): string?
	local override = process.env.UMBILICAL_STUDIO_PLUGINS
	if override and override ~= "" then
		return pathLib.normalize(override)
	end
	if process.os == "linux" then
		for _, localAppData in platform.windowsLocalAppDataDirs() do
			if fs.isDir(pathLib.join(localAppData, "Roblox")) then
				return pathLib.join(localAppData, "Roblox/Plugins")
			end
		end
		return nil
	end
	local okPluginDir, pluginDir = pcall(roblox.studioPluginPath)
	if okPluginDir and type(pluginDir) == "string" and pluginDir ~= "" then
		return pathLib.normalize(pluginDir)
	end
	if process.os == "windows" then
		local localAppData = process.env.LOCALAPPDATA
		if localAppData and localAppData ~= "" then
			return pathLib.join(localAppData, "Roblox/Plugins")
		end
	elseif process.os == "macos" then
		local home = platform.homeDir()
		if home ~= "" then
			return pathLib.join(home, "Documents/Roblox/Plugins")
		end
	end
	return nil
end

local function macAppBundleInstall(appDir: string): StudioInstall?
	local executable = pathLib.join(appDir, "Contents/MacOS/RobloxStudio")
	if not fs.isFile(executable) then
		return nil
	end
	return {
		name = pathLib.fileName(appDir),
		root = appDir,
		executable = executable,
		contentDir = pathLib.join(appDir, "Contents/Resources/content"),
		clientSettingsPath = pathLib.join(appDir, "Contents/MacOS/ClientSettings/ClientAppSettings.json"),
	}
end

local function windowsVersionInstalls(versionsDir: string, installs: { StudioInstall })
	if not fs.isDir(versionsDir) then
		return
	end
	for _, name in fs.readDir(versionsDir) do
		local dirPath = pathLib.join(versionsDir, name)
		local exePath = pathLib.join(dirPath, "RobloxStudioBeta.exe")
		if fs.isFile(exePath) then
			table.insert(installs, {
				name = name,
				root = dirPath,
				executable = exePath,
				contentDir = pathLib.join(dirPath, "content"),
				clientSettingsPath = pathLib.join(dirPath, "ClientSettings/ClientAppSettings.json"),
			})
		end
	end
end

-- Lists installed Roblox Studio versions/bundles on the current machine (or inside `baseOverride` in tests). On
-- Linux: the Windows Studio reachable from WSL, and Studio installed by Vinegar or in a Wine prefix.
function platform.studioInstalls(baseOverride: string?): { StudioInstall }
	local installs: { StudioInstall } = {}
	if process.os == "linux" then
		if baseOverride and baseOverride ~= "" then
			windowsVersionInstalls(pathLib.join(baseOverride, "Roblox/Versions"), installs)
			return installs
		end
		for _, data in vinegarDataDirs() do
			windowsVersionInstalls(pathLib.join(data, "versions"), installs)
		end
		for _, localAppData in platform.windowsLocalAppDataDirs() do
			windowsVersionInstalls(pathLib.join(localAppData, "Roblox/Versions"), installs)
		end
		return installs
	end
	if process.os == "windows" then
		local localAppData = baseOverride or process.env.LOCALAPPDATA
		if not localAppData or localAppData == "" then
			return installs
		end
		windowsVersionInstalls(pathLib.join(localAppData, "Roblox/Versions"), installs)
	elseif process.os == "macos" then
		local candidates: { string } = {}
		if baseOverride and baseOverride ~= "" then
			table.insert(candidates, pathLib.join(baseOverride, "RobloxStudio.app"))
			table.insert(candidates, pathLib.join(baseOverride, "Applications/RobloxStudio.app"))
		else
			table.insert(candidates, "/Applications/RobloxStudio.app")
			local home = platform.homeDir()
			if home ~= "" then
				table.insert(candidates, pathLib.join(home, "Applications/RobloxStudio.app"))
			end
		end
		for _, appDir in candidates do
			local install = macAppBundleInstall(appDir)
			if install then
				table.insert(installs, install)
			end
		end
	end
	return installs
end

function platform.studioMissingDetail(): string
	if process.os == "windows" then
		return "not found under %LOCALAPPDATA%\\Roblox\\Versions"
	elseif process.os == "macos" then
		return "not found at /Applications/RobloxStudio.app or ~/Applications/RobloxStudio.app"
	elseif process.os == "linux" then
		return if platform.isWsl()
			then "not found under the Windows user's %LOCALAPPDATA%\\Roblox\\Versions (WSL)"
			else "not found in Vinegar's folders or a Wine prefix (~/.local/share/vinegar, $WINEPREFIX, ~/.wine)"
	end
	return `not supported on {process.os}`
end

-- Whether this machine can launch a hidden Studio (`umbilical test --hidden`): Windows and macOS. On Linux Studio
-- runs under Wine or on the Windows side of WSL, which Umbilical does not launch.
function platform.canLaunchStudio(): boolean
	return process.os == "windows" or process.os == "macos"
end

-- Returns the preferred Studio executable: newest by mtime on Windows, `/Applications` then `~/Applications` on macOS;
-- nil where Umbilical cannot launch Studio (Linux).
function platform.findStudioExecutable(baseOverride: string?): string?
	if not platform.canLaunchStudio() then
		return nil
	end
	local installs = platform.studioInstalls(baseOverride)
	if #installs == 0 then
		return nil
	end
	if process.os == "windows" then
		local bestExe: string? = nil
		local bestMtime = -1
		for _, install in installs do
			local meta = fs.metadata(install.executable)
			local mtime = if meta.exists and meta.modifiedAt then meta.modifiedAt.unixTimestamp else 0
			if mtime >= bestMtime then
				bestMtime = mtime
				bestExe = install.executable
			end
		end
		return bestExe
	end
	return installs[1].executable
end

return platform
