--!strict
-- Locates the `umbilical-native` helper binary.
-- On Windows and Linux, running from source (`lune run`) uses `build/native/<target>/umbilical-native[.exe]` if
-- present. Otherwise the embedded helper is extracted once into the user cache folder, named by its content hash:
-- `%LOCALAPPDATA%\Umbilical\umbilical-native-<hash>.exe`, `~/.cache/umbilical/umbilical-native-<hash>` on Linux, or
-- `~/Library/Caches/Umbilical/Umbilical-<hash>.app` on macOS (also when running from source, so the helper always runs
-- inside its bundle).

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

-- macOS shows a helper's name and icon (menu bar, notifications, Activity Monitor) only when it runs from an app
-- bundle: writes `<folder>/Umbilical-<hash>.app` once, ad hoc signed, and returns the executable inside it.
local function extractMacBundle(folder: string, hash: string): string
	local bundle = pathLib.join(folder, `Umbilical-{hash}.app`)
	local exe = pathLib.join(bundle, "Contents/MacOS/umbilical-native")
	if fs.isFile(exe) then
		return exe
	end
	-- Written and signed aside, then renamed into place: a bundle at the final path is always complete.
	local staging = pathLib.join(folder, `Umbilical-{hash}-{os.time()}-{math.random(1, 1e9)}.tmp.app`)
	local stagedExe = pathLib.join(staging, "Contents/MacOS/umbilical-native")
	fs.writeDir(pathLib.join(staging, "Contents/MacOS"))
	fs.writeDir(pathLib.join(staging, "Contents/Resources"))
	fs.writeFile(stagedExe, decodeHex(embedded.hex))
	fs.writeFile(pathLib.join(staging, "Contents/Info.plist"), embedded.infoPlist)
	fs.writeFile(pathLib.join(staging, "Contents/Resources/Umbilical.icns"), decodeHex(embedded.icnsHex))
	for _, resource in embedded.resources do
		fs.writeFile(pathLib.join(staging, `Contents/Resources/{resource.name}`), decodeHex(resource.hex))
	end
	for _, command in { { "chmod", "+x", stagedExe }, { "codesign", "--force", "--sign", "-", staging } } do
		local result = process.exec(command[1], { table.unpack(command, 2) })
		if not result.ok then
			fs.removeDir(staging)
			error(`{command[1]} failed on {staging}: {result.stdout}{result.stderr}`, 0)
		end
	end
	-- Another process may have installed the same bundle meanwhile.
	if not pcall(fs.move, staging, bundle, false) then
		pcall(fs.removeDir, staging)
	end
	if not fs.isFile(exe) then
		error(`could not install the Umbilical helper at {bundle}`, 0)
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
	if not platform.isWindows() then
		local chmod = process.exec("chmod", { "755", tmp })
		if not chmod.ok then
			pcall(fs.removeFile, tmp)
			error(`chmod failed on {tmp}: {chmod.stdout}{chmod.stderr}`, 0)
		end
	end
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
