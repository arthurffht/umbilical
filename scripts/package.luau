--!strict
-- Release files in dist/: umbilical-<version>-windows-x86_64.zip (umbilical.exe, which Rokit installs; the C#
-- watcher and the Studio plugin are embedded), Umbilical.rbxm (the plugin, for a manual install) and SHA256SUMS.
--
--   lune run scripts/package.luau [--tag vX.Y.Z]
--
-- With --tag, the tag must match the version in src/main.luau (the release workflow passes the pushed tag).

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")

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

local version = string.match(fs.readFile("src/main.luau"), 'local VERSION = "([^"]+)"')
if not version then
	fail("no VERSION in src/main.luau")
end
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
run("lune", { "run", "scripts/exe.luau", "--out", "dist/umbilical.exe" })
fs.copy("build/Umbilical.rbxm", "dist/Umbilical.rbxm")

-- Smoke test of the binary that ships.
local reported = run("dist/umbilical.exe", { "version" })
if not string.find(reported, version, 1, true) then
	fail(`dist/umbilical.exe reports "{reported}", expected {version}`)
end

local zip = `umbilical-{version}-windows-x86_64.zip`
run("powershell", {
	"-NoProfile",
	"-Command",
	`Compress-Archive -Path dist\\umbilical.exe -DestinationPath dist\\{zip} -Force`,
})
fs.removeFile("dist/umbilical.exe")

local sums: { string } = {}
for _, name in { zip, "Umbilical.rbxm" } do
	table.insert(sums, `{serde.hash("sha256", fs.readFile("dist/" .. name))}  {name}`)
end
fs.writeFile("dist/SHA256SUMS", table.concat(sums, "\n") .. "\n")
for _, name in { zip, "Umbilical.rbxm", "SHA256SUMS" } do
	print(string.format("dist/%s  %d bytes", name, #fs.readFile("dist/" .. name)))
end
