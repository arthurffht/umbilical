--!strict
-- Builds `build/umbilical[.exe]`: darklua bundles src/ into one file (`lune build` does not follow `require`), then
-- `lune build` compiles it into a standalone executable.
--
--   lune run scripts/exe.luau [--out <file>]

local fs = require("@lune/fs")
local process = require("@lune/process")
local task = require("@lune/task")

local pathLib = require("../src/lib/path")
local platform = require("../src/lib/platform")

local outIndex = table.find(process.args, "--out")
local OUT = if outIndex then process.args[outIndex + 1] else "build/umbilical" .. platform.exeSuffix()
local BUNDLE = "build/bundle/umbilical.luau"

local function fail(message: string): never
	print(`exe: FAIL: {message}`)
	return process.exit(1)
end

local function run(program: string, args: { string })
	local result = process.exec(program, args)
	if not result.ok then
		print(`{program} failed:\n{result.stdout}{result.stderr}`)
		process.exit(1)
	end
end

local function peImageEnd(bytes: string): number
	if #bytes < 0x40 or string.sub(bytes, 1, 2) ~= "MZ" then
		fail(`{OUT} is not a PE executable`)
	end
	local peOff = string.unpack("<I4", bytes, 0x3C + 1)
	if peOff + 24 > #bytes or string.sub(bytes, peOff + 1, peOff + 4) ~= "PE\0\0" then
		fail(`{OUT} has invalid PE header`)
	end
	local numSec = string.unpack("<I2", bytes, peOff + 6 + 1)
	local optSize = string.unpack("<I2", bytes, peOff + 20 + 1)
	local secStart = peOff + 24 + optSize
	if secStart + numSec * 40 > #bytes then
		fail(`{OUT} section table out of bounds`)
	end
	local maxEnd = 0
	for i = 0, numSec - 1 do
		local off = secStart + i * 40
		local rawSize = string.unpack("<I4", bytes, off + 16 + 1)
		local rawPtr = string.unpack("<I4", bytes, off + 20 + 1)
		local sectionEnd = rawPtr + rawSize
		if sectionEnd > maxEnd then
			maxEnd = sectionEnd
		end
	end
	return maxEnd
end

-- Gives a `lune build` executable the Umbilical icon and VERSIONINFO. Lune appends its payload after the PE image
-- and finds it from the end of the file, and updating resources drops whatever follows the image: set them on the
-- bare image, then append the payload again, unchanged.
local function applyWindowsResources(exePath: string, version: string)
	-- Built by scripts/native.luau just before (src/lib/native.luau cannot be required until it has run).
	local helper = pathLib.absolute(`build/native/{platform.target()}/umbilical-native.exe`)
	local bytes = fs.readFile(exePath)
	local imageEnd = peImageEnd(bytes)
	local payload = string.sub(bytes, imageEnd + 1)
	if #payload < 16 or string.sub(payload, -8) ~= "cr3sc3nt" then
		fail(`no Lune payload after the image of {exePath} ({#payload} bytes there)`)
	end
	local high, low = string.unpack(">I4I4", payload, #payload - 15)
	local declared = high * 2 ^ 32 + low
	if declared ~= #payload - 16 then
		fail(`Lune payload length mismatch in {exePath}: its footer says {declared}, found {#payload - 16}`)
	end

	local barePath = `{exePath}.bare.tmp`
	local output = ""
	-- A virus scanner may hold the freshly written file for a moment.
	for attempt = 1, 5 do
		fs.writeFile(barePath, string.sub(bytes, 1, imageEnd))
		local result = process.exec(helper, {
			"resources",
			platform.nativePath(pathLib.absolute(barePath)),
			platform.nativePath(pathLib.absolute("assets/generated/umbilical.ico")),
			version,
		})
		if result.ok then
			fs.writeFile(exePath, fs.readFile(barePath) .. payload)
			fs.removeFile(barePath)
			return
		end
		output = result.stdout .. result.stderr
		task.wait(attempt * 0.2)
	end
	fs.removeFile(barePath)
	fail(`could not set the resources of {exePath}:\n{output}`)
end

if not fs.isDir("build/bundle") then
	fs.writeDir("build/bundle")
end
-- The Studio plugin and native helper are embedded in src/generated/ before bundling.
run("lune", { "run", "scripts/plugin.luau" })
run("lune", { "run", "scripts/native.luau" })
local version: string = string.match(fs.readFile("src/main.luau"), 'local VERSION = "([^"]+)"')
	or fail("no VERSION in src/main.luau")
local start = os.clock()
run("darklua", { "process", "src/main.luau", BUNDLE, "--config", ".darklua.json" })
local bundled = os.clock()
-- Lune's own target unless UMBILICAL_TARGET names another (an emulated x64 Lune on Windows on Arm).
local buildArgs = { "build", BUNDLE, "-o", OUT }
if platform.target() ~= `{process.os}-{process.arch}` then
	table.insert(buildArgs, "--target")
	table.insert(buildArgs, platform.target())
end
run("lune", buildArgs)
if platform.isWindows() then
	applyWindowsResources(OUT, version)
end
-- `lune build` appends bytecode + `cr3sc3nt` magic after Mach-O `__LINKEDIT`, so `codesign` rejects strict
-- validation (and rewriting the tail would break `cr3sc3nt`). Apple Silicon executes the linker-signed base
-- binary directly; verify immediately that the produced binary launches cleanly.
run(OUT, { "version" })
print(
	string.format(
		"built %s: %d bytes (bundle %d bytes, darklua %.0f ms, lune build %.0f ms)",
		OUT,
		#fs.readFile(OUT),
		#fs.readFile(BUNDLE),
		(bundled - start) * 1000,
		(os.clock() - bundled) * 1000
	)
)
