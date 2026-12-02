--!strict
-- Builds `build/umbilical[.exe]`: darklua bundles src/ into one file (`lune build` does not follow `require`), then
-- `lune build` compiles it into a standalone executable.
--
--   lune run scripts/exe.luau [--out <file>]

local fs = require("@lune/fs")
local process = require("@lune/process")

local native = require("../src/lib/native")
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

local function applyWindowsResources(exePath: string, version: string)
	local icoPath = "assets/generated/umbilical.ico"
	if not fs.isFile(icoPath) then
		fail(`{icoPath} missing (run \`lune run scripts/icons.luau\`)`)
	end
	local fullBytes = fs.readFile(exePath)
	local imageEnd = peImageEnd(fullBytes)
	local payload = string.sub(fullBytes, imageEnd + 1)
	if #payload < 16 or string.sub(payload, -8) ~= "cr3sc3nt" then
		fail(`unexpected Lune payload footer in {exePath} (tail={#payload} bytes)`)
	end
	local hi, lo = string.unpack(">I4I4", payload, #payload - 15)
	local payloadLen = hi * 4294967296 + lo
	if payloadLen ~= #payload - 16 then
		fail(`Lune payload length mismatch in {exePath}: footer says {payloadLen}, tail has {#payload - 16}`)
	end

	local barePath = `{exePath}.bare.tmp`
	fs.writeFile(barePath, string.sub(fullBytes, 1, imageEnd))
	local ok, err = pcall(function()
		run(native.executable(), {
			"resources",
			platform.nativePath(barePath),
			platform.nativePath(icoPath),
			version,
		})
		local updatedPe = fs.readFile(barePath)
		fs.writeFile(exePath, updatedPe .. payload)
	end)
	pcall(fs.removeFile, barePath)
	if not ok then
		fail(tostring(err))
	end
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
run("lune", { "build", BUNDLE, "-o", OUT })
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
