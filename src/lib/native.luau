--!strict
-- Locates the `umbilical-native` helper binary.
-- When running from source (`lune run`), uses `build/native/<target>/umbilical-native[.exe]` if present.
-- In the compiled `umbilical` binary (or when the dev build is absent), extracts the embedded binary once
-- into the user cache folder (`%LOCALAPPDATA%\Umbilical` on Windows, `~/Library/Caches/Umbilical` on macOS),
-- named by its content hash.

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

function native.extractCached(): string
	local target = platform.target()
	if embedded.target ~= target then
		error(`embedded umbilical-native is for {embedded.target}, cannot run on {target}`, 0)
	end
	local hash = string.sub(embedded.sha256, 1, 12)
	local folder = platform.cacheDir()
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
	if not platform.isWindows() then
		process.exec("chmod", { "+x", tmp })
	end
	fs.move(tmp, exe, true)
	return exe
end

function native.executable(): string
	if cachedPath and fs.isFile(cachedPath) then
		return cachedPath
	end
	if isRunningFromSource() then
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
