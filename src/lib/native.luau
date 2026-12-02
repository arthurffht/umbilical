--!strict
-- Locates the `umbilical-native` helper binary.
-- On Windows when running from source (`lune run`), uses `build/native/<target>/umbilical-native.exe` if present.
-- In the compiled `umbilical` binary (and on macOS, so the helper runs inside its `.app` bundle), extracts the
-- embedded helper once into the user cache folder (`%LOCALAPPDATA%\Umbilical` on Windows,
-- `~/Library/Caches/Umbilical` on macOS), named by its content hash.

local fs = require("@lune/fs")
local process = require("@lune/process")

local embedded = require("../generated/native")
local pathLib = require("./path")
local platform = require("./platform")

local native = {}

local cachedPath: string? = nil

function native.target(): string
	return platform.target()
end

function native.cacheFolder(): string
	return platform.cacheDir()
end

local function decodeHex(hex: string): string
	return (
		string.gsub(hex, "%x%x", function(byte: string): string
			return string.char(tonumber(byte, 16) :: number)
		end)
	)
end

local function xmlEscape(text: string): string
	local escaped = string.gsub(text, "&", "&amp;")
	escaped = string.gsub(escaped, "<", "&lt;")
	escaped = string.gsub(escaped, ">", "&gt;")
	return escaped
end

local function infoPlist(version: string): string
	local v = xmlEscape(version)
	return table.concat({
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
		'<plist version="1.0">',
		"<dict>",
		"\t<key>CFBundleDevelopmentRegion</key>",
		"\t<string>en</string>",
		"\t<key>CFBundleDisplayName</key>",
		"\t<string>Umbilical</string>",
		"\t<key>CFBundleExecutable</key>",
		"\t<string>umbilical-native</string>",
		"\t<key>CFBundleIconFile</key>",
		"\t<string>Umbilical</string>",
		"\t<key>CFBundleIdentifier</key>",
		"\t<string>dev.umbilical.helper</string>",
		"\t<key>CFBundleInfoDictionaryVersion</key>",
		"\t<string>6.0</string>",
		"\t<key>CFBundleName</key>",
		"\t<string>Umbilical</string>",
		"\t<key>CFBundlePackageType</key>",
		"\t<string>APPL</string>",
		"\t<key>CFBundleShortVersionString</key>",
		`\t<string>{v}</string>`,
		"\t<key>CFBundleVersion</key>",
		`\t<string>{v}</string>`,
		"\t<key>LSUIElement</key>",
		"\t<true/>",
		"\t<key>NSHighResolutionCapable</key>",
		"\t<true/>",
		"</dict>",
		"</plist>",
		"",
	}, "\n")
end

local function isRunningFromSource(): boolean
	local source = debug.info(1, "s")
	if type(source) ~= "string" then
		return false
	end
	local normalized = string.gsub(source, "\\", "/")
	return string.find(normalized, "src/lib/native", 1, true) ~= nil
end

function native.devExecutablePath(): string
	local target = platform.target()
	return pathLib.absolute(`build/native/{target}/umbilical-native{platform.exeSuffix()}`)
end

local function extractMacBundle(folder: string, hash: string): string
	local bundleDir = pathLib.join(folder, `Umbilical-{hash}.app`)
	local exe = pathLib.join(bundleDir, "Contents/MacOS/umbilical-native")
	local plistPath = pathLib.join(bundleDir, "Contents/Info.plist")
	local icnsPath = pathLib.join(bundleDir, "Contents/Resources/Umbilical.icns")
	if fs.isFile(exe) and fs.isFile(plistPath) and fs.isFile(icnsPath) then
		return exe
	end
	if not fs.isDir(folder) then
		fs.writeDir(folder)
	end

	local unique = `{os.time()}-{math.floor((os.clock() % 1000) * 1000)}`
	local tmpBundle = pathLib.join(folder, `Umbilical-{hash}-{unique}.tmp.app`)
	local ok, err = pcall(function()
		local macOSDir = pathLib.join(tmpBundle, "Contents/MacOS")
		local resDir = pathLib.join(tmpBundle, "Contents/Resources")
		fs.writeDir(macOSDir)
		fs.writeDir(resDir)

		local tmpExe = pathLib.join(macOSDir, "umbilical-native")
		fs.writeFile(tmpExe, decodeHex(embedded.hex))
		local chmodRes = process.exec("chmod", { "+x", tmpExe })
		if not chmodRes.ok then
			error(`chmod failed on {tmpExe}: {chmodRes.stderr}`, 0)
		end

		fs.writeFile(pathLib.join(tmpBundle, "Contents/Info.plist"), infoPlist(embedded.version))
		fs.writeFile(pathLib.join(resDir, "Umbilical.icns"), decodeHex(embedded.icnsHex))

		local signRes = process.exec("codesign", { "--force", "--sign", "-", tmpBundle })
		if not signRes.ok then
			error(`codesign failed on {tmpBundle}: {signRes.stdout}{signRes.stderr}`, 0)
		end

		if fs.isDir(bundleDir) and not (fs.isFile(exe) and fs.isFile(plistPath) and fs.isFile(icnsPath)) then
			pcall(fs.removeDir, bundleDir)
		end
		if not fs.isDir(bundleDir) then
			pcall(fs.move, tmpBundle, bundleDir, false)
		end
		if fs.isDir(tmpBundle) then
			pcall(fs.removeDir, tmpBundle)
		end
	end)
	if not ok then
		pcall(fs.removeDir, tmpBundle)
		error(tostring(err), 0)
	end
	if not fs.isFile(exe) then
		error(`extracted macOS helper missing at {exe}`, 0)
	end
	return exe
end

function native.extractCached(): string
	local target = platform.target()
	if embedded.target ~= target then
		error(`embedded umbilical-native is for {embedded.target}, cannot run on {target}`, 0)
	end
	local hash = string.sub(embedded.sha256, 1, 12)
	local folder = platform.cacheDir()
	if platform.isMacOS() then
		return extractMacBundle(folder, hash)
	end
	local exe = pathLib.join(folder, `umbilical-native-{hash}{platform.exeSuffix()}`)
	if fs.isFile(exe) then
		return exe
	end
	if not fs.isDir(folder) then
		fs.writeDir(folder)
	end
	local tmp = pathLib.join(
		folder,
		`umbilical-native-{hash}-{os.time()}-{math.floor((os.clock() % 1000) * 1000)}.tmp`
	)
	fs.writeFile(tmp, decodeHex(embedded.hex))
	fs.move(tmp, exe, true)
	return exe
end

function native.executable(): string
	if cachedPath and fs.isFile(cachedPath) then
		return cachedPath
	end
	if not platform.isMacOS() and isRunningFromSource() then
		local dev = native.devExecutablePath()
		if fs.isFile(dev) then
			cachedPath = dev
			return dev
		end
	end
	local exe = native.extractCached()
	cachedPath = exe
	return exe
end

return native
