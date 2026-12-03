--!strict
-- Builds the native helper (`build/native/<platform>/umbilical-native[.exe]`) and embeds it into
-- `src/generated/native.luau` (not committed).
--
--   lune run scripts/native.luau

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")

local platform = require("../src/lib/platform")

local ZIG_VERSION = "0.17.1"
local ZIG_URL = `https://ziglang.org/download/{ZIG_VERSION}/zig-x86_64-windows-{ZIG_VERSION}.zip`
local ZIG_SHA256 = "b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e"
-- The toolchain (about 400 MB) is shared by every checkout of this machine, so a new worktree does not download it.
local TOOLS = platform.toolsDir()
local ZIG_DIR = `{TOOLS}/zig-{ZIG_VERSION}`
local ZIG_EXE = `{ZIG_DIR}/zig.exe`

local function fail(message: string): never
	print(`native: FAIL: {message}`)
	return process.exit(1)
end

local function toHex(bytes: string): string
	return (
		string.gsub(bytes, ".", function(c: string): string
			return string.format("%02x", string.byte(c))
		end)
	)
end

local function run(program: string, args: { string })
	local result = process.exec(program, args)
	if not result.ok then
		fail(`{program} {table.concat(args, " ")} failed:\n{result.stdout}{result.stderr}`)
	end
end

local function ensureZig(): string
	if fs.isFile(ZIG_EXE) then
		return ZIG_EXE
	end
	if not fs.isDir(TOOLS) then
		fs.writeDir(TOOLS)
	end
	-- Unique names: two checkouts may install at the same time; the first to finish wins.
	local unique = `{os.time()}-{math.random(1, 1e9)}`
	local zipPath = `{TOOLS}/zig-{ZIG_VERSION}-{unique}.zip`
	local zipBytes: string? = if fs.isFile(zipPath) then fs.readFile(zipPath) else nil
	if not zipBytes or serde.hash("sha256", zipBytes) ~= ZIG_SHA256 then
		print(`native: downloading Zig {ZIG_VERSION} from {ZIG_URL}...`)
		local curlRes = process.exec("curl.exe", { "-fsSL", "-o", zipPath, ZIG_URL })
		if not curlRes.ok then
			local ok, res = pcall(net.request, ZIG_URL)
			if not ok or not res.ok then
				fail(`could not download {ZIG_URL}: {curlRes.stderr} {tostring(res)}`)
			end
			fs.writeFile(zipPath, res.body)
		end
		local actual = serde.hash("sha256", fs.readFile(zipPath))
		if actual ~= ZIG_SHA256 then
			pcall(fs.removeFile, zipPath)
			fail(`sha256 mismatch for Zig {ZIG_VERSION}: expected {ZIG_SHA256}, got {actual}`)
		end
	end
	local staging = `{TOOLS}/staging-{unique}`
	fs.writeDir(staging)
	local tarRes = process.exec("tar", { "-xf", zipPath, "-C", staging })
	if not tarRes.ok then
		run("powershell", {
			"-NoProfile",
			"-Command",
			`Expand-Archive -Path '{zipPath}' -DestinationPath '{staging}' -Force`,
		})
	end
	pcall(fs.removeFile, zipPath)
	local extracted = `{staging}/zig-x86_64-windows-{ZIG_VERSION}`
	if not fs.isDir(extracted) then
		fail(`expected extracted folder {extracted}`)
	end
	if not fs.isFile(ZIG_EXE) then
		local moved = pcall(fs.move, extracted, ZIG_DIR)
		if not moved and not fs.isFile(ZIG_EXE) then
			fail(`could not install Zig into {ZIG_DIR}`)
		end
	end
	pcall(fs.removeDir, staging)
	if not fs.isFile(ZIG_EXE) then
		fail(`{ZIG_EXE} missing after extraction`)
	end
	return ZIG_EXE
end

local target = platform.target()
local outDir = `build/native/{target}`
local outBin = `{outDir}/umbilical-native{platform.exeSuffix()}`
local version: string = string.match(fs.readFile("src/main.luau"), 'local VERSION = "([^"]+)"')
	or fail("no VERSION in src/main.luau")

local function versionQuad(ver: string): string
	local numeric = string.match(ver, "^([0-9%.]+)") or "0.0.0"
	local parts: { number } = {}
	for part in string.gmatch(numeric, "([0-9]+)") do
		table.insert(parts, math.min(tonumber(part) or 0, 65535))
		if #parts == 4 then
			break
		end
	end
	while #parts < 4 do
		table.insert(parts, 0)
	end
	return `{parts[1]},{parts[2]},{parts[3]},{parts[4]}`
end

-- The Info.plist of the helper's app bundle on macOS (src/lib/native.luau writes the bundle).
local function infoPlist(): string
	local entries = {
		{ "CFBundleDevelopmentRegion", "<string>en</string>" },
		{ "CFBundleDisplayName", "<string>Umbilical</string>" },
		{ "CFBundleExecutable", "<string>umbilical-native</string>" },
		{ "CFBundleIconFile", "<string>Umbilical</string>" },
		{ "CFBundleIdentifier", "<string>dev.umbilical.helper</string>" },
		{ "CFBundleInfoDictionaryVersion", "<string>6.0</string>" },
		{ "CFBundleName", "<string>Umbilical</string>" },
		{ "CFBundlePackageType", "<string>APPL</string>" },
		{ "CFBundleShortVersionString", `<string>{version}</string>` },
		{ "CFBundleVersion", `<string>{version}</string>` },
		{ "LSMinimumSystemVersion", "<string>13.0</string>" },
		{ "LSUIElement", "<true/>" },
		{ "NSHighResolutionCapable", "<true/>" },
	}
	local lines = {
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
		'<plist version="1.0">',
		"<dict>",
	}
	for _, entry in entries do
		table.insert(lines, `\t<key>{entry[1]}</key>`)
		table.insert(lines, `\t{entry[2]}`)
	end
	table.insert(lines, "</dict>")
	table.insert(lines, "</plist>")
	table.insert(lines, "")
	return table.concat(lines, "\n")
end

local started = os.clock()
if platform.isWindows() then
	if not fs.isDir(outDir) then
		fs.writeDir(outDir)
	end
	if not fs.isFile("assets/generated/umbilical.ico") then
		fail("assets/generated/umbilical.ico missing (run `lune run scripts/icons.luau`)")
	end
	fs.writeFile(
		`{outDir}/version.h`,
		table.concat({
			`#define UMBILICAL_VER_COMMA {versionQuad(version)}`,
			`#define UMBILICAL_VER_STR "{version}\\0"`,
			"",
		}, "\n")
	)
	local zig = ensureZig()
	run(zig, {
		"build-exe",
		"native/windows/main.zig",
		"-rcincludes=gnu",
		"-rcflags",
		"-i",
		outDir,
		"-i",
		"assets/generated",
		"--",
		"native/windows/umbilical.rc",
		"-O",
		"ReleaseSmall",
		"-target",
		"x86_64-windows",
		"-femit-bin=" .. outBin,
		"-lkernel32",
		"-luser32",
		"-lshell32",
		"-ladvapi32",
	})
	-- Remove intermediate pdb/obj/res if zig emits any alongside outBin.
	for _, extra in { "umbilical-native.pdb", "umbilical-native.exe.obj", "umbilical.res" } do
		local p = `{outDir}/{extra}`
		if fs.isFile(p) then
			pcall(fs.removeFile, p)
		end
	end
elseif platform.isMacOS() then
	if not fs.isDir(outDir) then
		fs.writeDir(outDir)
	end
	if not fs.isFile("assets/generated/umbilical.icns") then
		fail("assets/generated/umbilical.icns missing (run `lune run scripts/icons.luau`)")
	end
	run("swiftc", {
		"-O",
		"-target",
		"arm64-apple-macos13",
		"-framework",
		"CoreServices",
		"-framework",
		"AppKit",
		"-framework",
		"Foundation",
		"-framework",
		"UserNotifications",
		"native/macos/main.swift",
		"native/macos/tray.swift",
		"-o",
		outBin,
	})
	run("codesign", { "--force", "--sign", "-", outBin })
else
	fail(`unsupported target: {target}`)
end

local binBytes = fs.readFile(outBin)
-- On macOS the helper runs from an app bundle, extracted by the hash of everything that goes into it.
local plist = if platform.isMacOS() then infoPlist() else ""
local icns = if platform.isMacOS() then fs.readFile("assets/generated/umbilical.icns") else ""
-- The menu bar template image of the status item (native/macos/tray.swift), also in the bundle.
local resources: { string } = {}
local resourceBytes = ""
if platform.isMacOS() then
	for _, name in { "tray-template.png", "tray-template@2x.png" } do
		local bytes = fs.readFile(`assets/generated/{name}`)
		resourceBytes ..= bytes
		table.insert(resources, `\t\t\{ name = "{name}", hex = [[{toHex(bytes)}]] },`)
	end
end
local binHash = serde.hash("sha256", binBytes .. plist .. icns .. resourceBytes)
if not fs.isDir("src/generated") then
	fs.writeDir("src/generated")
end
fs.writeFile(
	"src/generated/native.luau",
	table.concat({
		"--!strict",
		"-- Generated by scripts/native.luau from native/. Do not edit.",
		"return {",
		`\ttarget = "{target}",`,
		`\tsha256 = "{binHash}",`,
		`\thex = [[{toHex(binBytes)}]],`,
		"\t-- The rest of the macOS app bundle; empty on Windows.",
		`\tinfoPlist = [==[{plist}]==],`,
		`\ticnsHex = [[{toHex(icns)}]],`,
		"\tresources = {",
		table.concat(resources, "\n"),
		"\t} :: { { name: string, hex: string } },",
		"}",
		"",
	}, "\n")
)

print(
	string.format(
		"native: %s (%d bytes, sha256 %s, %.0f ms) embedded in src/generated/native.luau",
		outBin,
		#binBytes,
		string.sub(binHash, 1, 12),
		(os.clock() - started) * 1000
	)
)
