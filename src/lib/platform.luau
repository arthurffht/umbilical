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

function platform.exeSuffix(): string
	return if process.os == "windows" then ".exe" else ""
end

function platform.target(): string
	if process.os == "windows" then
		return "windows-x86_64"
	elseif process.os == "macos" then
		return "macos-aarch64"
	end
	error(`unsupported OS: {process.os}`, 0)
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

-- Resolves Studio's local Plugins folder (Lune's `roblox.studioPluginPath()` first, then standard OS fallback).
function platform.studioPluginsFolder(): string?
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

-- Lists installed Roblox Studio versions/bundles on the current machine (or inside `baseOverride` in tests).
function platform.studioInstalls(baseOverride: string?): { StudioInstall }
	local installs: { StudioInstall } = {}
	if process.os == "windows" then
		local localAppData = baseOverride or process.env.LOCALAPPDATA
		if not localAppData or localAppData == "" then
			return installs
		end
		local versionsDir = pathLib.join(localAppData, "Roblox/Versions")
		if not fs.isDir(versionsDir) then
			return installs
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
	end
	return `not supported on {process.os}`
end

-- Returns the preferred Studio executable: newest by mtime on Windows, `/Applications` then `~/Applications` on macOS.
function platform.findStudioExecutable(baseOverride: string?): string?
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
