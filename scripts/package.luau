--!strict
-- Release files. The layout (asset names, zip contents, notes) is in scripts/lib/release.luau.
--
--   lune run scripts/package.luau [--tag vX.Y.Z]
--       This platform's assets in dist/: umbilical-<v>-<target>.zip (`umbilical[.exe]`, which Rokit installs, with
--       LICENSE and README.txt; the native helper and Studio plugin are embedded), umbilical-studio-plugin-<v>.rbxm
--       (for a manual install) and SHA256SUMS.txt.
--   lune run scripts/package.luau --verify [--tag vX.Y.Z]
--       Only the guards on the version and CHANGELOG.md (the release workflow runs them before building).
--   lune run scripts/package.luau --notes <v> [--out <file>] [--tag vX.Y.Z]
--       The release notes of <v> from docs/release-notes.md and CHANGELOG.md, in dist/release-notes.md.
--   lune run scripts/package.luau --assemble <dist>... [--out <dir>] [--tag vX.Y.Z]
--       Every platform's dist/ folder into <dir> (default build/release): assets/ (what gets published, with one
--       SHA256SUMS.txt) and notes.md; without a tag, also notes-preview-<v>.md for a newer CHANGELOG.md section.
--
-- With --tag (the release workflow passes the pushed tag), the tag must match VERSION in src/main.luau and the
-- CHANGELOG.md section of that version must carry its release date.

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")

local platform = require("../src/lib/platform")
local release = require("./lib/release")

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

-- The value of `--name`, the `count` arguments after it.
local function option(name: string, count: number): { string }?
	local index = table.find(process.args, name)
	if not index then
		return nil
	end
	local values: { string } = {}
	for i = 1, count do
		local value = process.args[index + i]
		if value == nil or string.sub(value, 1, 2) == "--" then
			fail(`{name} needs {count} value(s)`)
		end
		table.insert(values, value)
	end
	return values
end

local function value(name: string): string?
	local values = option(name, 1)
	return if values then values[1] else nil
end

local version: string = string.match(fs.readFile("src/main.luau"), 'local VERSION = "([^"]+)"')
	or fail("no VERSION in src/main.luau")
local tag = value("--tag")
if tag and tag ~= "v" .. version then
	fail(`tag {tag} does not match the version {version} in src/main.luau (bump it, commit, then tag)`)
end

local function readChangelog(): string
	if not fs.isFile("CHANGELOG.md") then
		fail("no CHANGELOG.md")
	end
	return fs.readFile("CHANGELOG.md")
end

local function section(of: string): release.Section
	local found, problem = release.section(readChangelog(), of, tag ~= nil)
	return found or fail(problem or "CHANGELOG.md")
end

local function renderNotes(of: string): string
	local notes, problem = release.render(fs.readFile("docs/release-notes.md"), section(of))
	return notes or fail(problem or "docs/release-notes.md")
end

local function writeFile(path: string, contents: string)
	local folder = string.match(path, "^(.*)[/\\][^/\\]*$")
	if folder and folder ~= "" and not fs.isDir(folder) then
		fs.writeDir(folder)
	end
	fs.writeFile(path, contents)
end

local function emptyDir(path: string)
	if fs.isDir(path) then
		fs.removeDir(path)
	end
	fs.writeDir(path)
end

local function checksums(folder: string, names: { string })
	local sums: { string } = {}
	for _, name in names do
		table.insert(sums, `{serde.hash("sha256", fs.readFile(`{folder}/{name}`))}  {name}`)
	end
	fs.writeFile(`{folder}/{release.SUMS}`, table.concat(sums, "\n") .. "\n")
end

local function list(folder: string, names: { string })
	for _, name in names do
		print(string.format("%s/%s  %d bytes", folder, name, #fs.readFile(`{folder}/{name}`)))
	end
end

local function requireAsset(path: string): string
	if not fs.isFile(path) then
		fail(`missing asset {path}`)
	end
	local contents = fs.readFile(path)
	if #contents == 0 then
		fail(`empty asset {path}`)
	end
	return contents
end

local function requireZip(path: string, target: release.Target)
	local problem = release.zipProblem(requireAsset(path), target)
	if problem then
		fail(`{path} {problem}`)
	end
end

local function build()
	section(version)
	emptyDir("dist")
	local target = platform.target() :: release.Target
	local binName = release.executableName(target)
	local stage = "dist/stage"
	fs.writeDir(stage)
	local binPath = `{stage}/{binName}`
	run("lune", { "run", "scripts/exe.luau", "--out", binPath })

	-- Smoke test of the binary that ships.
	local reported = run(binPath, { "version" })
	if not string.find(reported, version, 1, true) then
		fail(`{binPath} reports "{reported}", expected {version}`)
	end

	fs.copy("LICENSE", `{stage}/LICENSE`)
	fs.writeFile(`{stage}/README.txt`, release.zipReadme(version, target))

	local zip = release.zipName(version, target)
	if platform.isWindows() then
		run("powershell", {
			"-NoProfile",
			"-Command",
			`$ErrorActionPreference = 'Stop'; Compress-Archive -Path dist\\stage\\* -DestinationPath dist\\{zip} -Force`,
		})
	else
		-- -j keeps the files at the top of the zip, with their permissions.
		local args = { "-j", `dist/{zip}` }
		for _, name in release.zipEntries(target) do
			table.insert(args, `{stage}/{name}`)
		end
		run("zip", args)
	end
	requireZip(`dist/{zip}`, target)
	fs.removeDir(stage)

	local plugin = release.pluginName(version)
	fs.copy("build/Umbilical.rbxm", `dist/{plugin}`)
	checksums("dist", { zip, plugin })
	list("dist", { zip, plugin, release.SUMS })
end

local function notes(of: string)
	local out = value("--out") or "dist/release-notes.md"
	local text = renderNotes(of)
	writeFile(out, text)
	print(text)
	print(`{out}  {#text} bytes`)
end

local function assemble(folders: { string })
	local out = value("--out") or "build/release"
	local plugin = release.pluginName(version)
	-- Each target's zip, from the one build folder that has it.
	local sources: { [release.Target]: string } = {}
	for _, target in release.TARGETS do
		local zip = release.zipName(version, target)
		for _, folder in folders do
			if fs.isFile(`{folder}/{zip}`) then
				if sources[target] then
					fail(`{zip} is in both {sources[target]} and {folder}`)
				end
				sources[target] = folder
			end
		end
		local folder = sources[target] or fail(`no build folder has {zip}`)
		requireZip(`{folder}/{zip}`, target)
	end
	local firstPlugin = requireAsset(`{folders[1]}/{plugin}`)
	for _, folder in folders do
		if requireAsset(`{folder}/{plugin}`) ~= firstPlugin then
			fail(`{plugin} differs between {folders[1]} and {folder}`)
		end
	end
	-- Render before writing anything: a bad changelog or template stops here.
	local text = renderNotes(version)
	local latest = release.latestVersion(readChangelog())

	emptyDir(out)
	local assets = `{out}/assets`
	fs.writeDir(assets)
	for _, target in release.TARGETS do
		local zip = release.zipName(version, target)
		fs.copy(`{sources[target]}/{zip}`, `{assets}/{zip}`)
	end
	fs.copy(`{folders[1]}/{plugin}`, `{assets}/{plugin}`)
	checksums(assets, release.assets(version))

	local published = release.assets(version)
	table.insert(published, release.SUMS)
	for _, name in published do
		requireAsset(`{assets}/{name}`)
	end
	list(assets, published)

	fs.writeFile(`{out}/notes.md`, text)
	print(`{out}/notes.md  {#text} bytes`)
	-- A dry run also previews the notes of the release being prepared.
	if not tag and latest and latest ~= version then
		local preview = renderNotes(latest)
		fs.writeFile(`{out}/notes-preview-{latest}.md`, preview)
		print(`{out}/notes-preview-{latest}.md  {#preview} bytes`)
	end
end

if table.find(process.args, "--notes") then
	notes(value("--notes") :: string)
elseif table.find(process.args, "--assemble") then
	-- Every argument after --assemble up to the next option is a build folder.
	local index = table.find(process.args, "--assemble") :: number
	local folders: { string } = {}
	for i = index + 1, #process.args do
		local arg = process.args[i]
		if string.sub(arg, 1, 2) == "--" then
			break
		end
		table.insert(folders, arg)
	end
	if #folders == 0 then
		fail("--assemble needs at least one build folder")
	end
	assemble(folders)
elseif table.find(process.args, "--verify") then
	section(version)
	print(`version {version}{if tag then `, tag {tag}` else ""}: CHANGELOG.md has its section`)
else
	build()
end
