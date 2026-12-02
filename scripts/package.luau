--!strict
-- Release files in dist/: umbilical-<version>-<target>.zip (containing `umbilical[.exe]`, which Rokit installs;
-- the native helper and Studio plugin are embedded), Umbilical.rbxm (the plugin, for a manual install), and SHA256SUMS.
--
--   lune run scripts/package.luau [--tag vX.Y.Z]
--
-- With --tag, the tag must match the version in src/main.luau (the release workflow passes the pushed tag).

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")

local platform = require("../src/lib/platform")

local function fail(message: string): never
	print("PACKAGE FAILED: " .. message)
	return process.exit(1)
end

local function run(program: string, args: { string }): string
	local result = process.exec(program, args)
	if not result.ok then
		fail(`{program} {table.concat(args, " ")}:\n{result.stdout}{result.stderr}`)
	end
	return result.stdout
end

local version: string = string.match(fs.readFile("src/main.luau"), 'local VERSION = "([^"]+)"')
	or fail("no VERSION in src/main.luau")
local tagIndex = table.find(process.args, "--tag")
if tagIndex then
	local tag = process.args[tagIndex + 1]
	if tag ~= "v" .. version then
		fail(`tag {tag} does not match the version {version} in src/main.luau (bump it, commit, then tag)`)
	end
end

if fs.isDir("dist") then
	fs.removeDir("dist")
end
fs.writeDir("dist")

local target = platform.target()
local binName = "umbilical" .. platform.exeSuffix()
local binPath = "dist/" .. binName
run("lune", { "run", "scripts/exe.luau", "--out", binPath })
fs.copy("build/Umbilical.rbxm", "dist/Umbilical.rbxm")

-- Smoke test of the binary that ships.
local reported = run(binPath, { "version" })
if not string.find(reported, version, 1, true) then
	fail(`{binPath} reports "{reported}", expected {version}`)
end

local zip = `umbilical-{version}-{target}.zip`
if platform.isWindows() then
	run("powershell", {
		"-NoProfile",
		"-Command",
		`Compress-Archive -Path dist\\{binName} -DestinationPath dist\\{zip} -Force`,
	})
else
	run("zip", { "-j", `dist/{zip}`, binPath })
end
fs.removeFile(binPath)

local sums: { string } = {}
for _, name in { zip, "Umbilical.rbxm" } do
	table.insert(sums, `{serde.hash("sha256", fs.readFile("dist/" .. name))}  {name}`)
end
fs.writeFile("dist/SHA256SUMS", table.concat(sums, "\n") .. "\n")
for _, name in { zip, "Umbilical.rbxm", "SHA256SUMS" } do
	print(string.format("dist/%s  %d bytes", name, #fs.readFile("dist/" .. name)))
end
