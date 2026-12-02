--!strict
-- Loads tests/corpus.json and ensures each entry is checked out at build/corpus/<name> on its pinned commit.

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")

local platform = require("../../src/lib/platform")

export type Entry = {
	name: string,
	repo: string,
	commit: string,
	project: string,
	output: string,
	setup: { string },
	sparse: boolean?,
	paths: { string }?,
	covers: { string }?,
}

local CORPUS_FILE = "tests/corpus.json"
local CORPUS_ROOT = "build/corpus"

local corpus = {}

function corpus.load(path: string?): { Entry }
	local raw = fs.readFile(path or CORPUS_FILE)
	return serde.decode("json", raw) :: { Entry }
end

local function trim(text: string): string
	return string.match(text, "^%s*(.-)%s*$") or ""
end

local function removeDirForce(dir: string)
	local ok = pcall(fs.removeDir, dir)
	if ok or not fs.isDir(dir) then
		return
	end
	if platform.isWindows() then
		process.exec("cmd", { "/c", "rmdir", "/s", "/q", platform.nativePath(dir) })
	else
		process.exec("rm", { "-rf", dir })
	end
end

local function git(dir: string, args: { string }): string
	local result = process.exec("git", args, { cwd = dir })
	if not result.ok then
		error(`git {table.concat(args, " ")} failed in {dir}: {result.stdout}{result.stderr}`)
	end
	return result.stdout
end

local function atCommit(dir: string, commit: string): boolean
	if not fs.isDir(dir) then
		return false
	end
	local result = process.exec("git", { "rev-parse", "HEAD" }, { cwd = dir })
	return result.ok and trim(result.stdout) == commit
end

local function sparsePatterns(entry: Entry): { string }?
	if entry.sparse == false then
		return nil
	end
	local raw: { string }? = nil
	if entry.paths and #entry.paths > 0 then
		raw = entry.paths
	else
		local folder = string.match(entry.project, "^(.+)/[^/]+$")
		if folder then
			raw = { folder }
		end
	end
	if not raw then
		return nil
	end
	local patterns: { string } = {}
	for _, item in raw do
		table.insert(patterns, if string.sub(item, 1, 1) == "/" then item else "/" .. item)
	end
	return patterns
end

function corpus.ensure(entry: Entry): string
	local dir = `{CORPUS_ROOT}/{entry.name}`
	local projectPath = `{dir}/{entry.project}`
	if atCommit(dir, entry.commit) then
		print(`corpus: {entry.name} (cached)`)
		return projectPath
	end

	if fs.isDir(dir) then
		removeDirForce(dir)
	end
	if not fs.isDir(CORPUS_ROOT) then
		fs.writeDir(CORPUS_ROOT)
	end
	fs.writeDir(dir)

	local short = string.sub(entry.commit, 1, 7)
	print(`corpus: fetching {entry.name} ({entry.repo}@{short})...`)

	git(dir, { "init", "--quiet" })
	git(dir, { "remote", "add", "origin", `https://github.com/{entry.repo}` })

	local patterns = sparsePatterns(entry)
	local fetchArgs = { "fetch", "--quiet", "--depth", "1" }
	if patterns then
		table.insert(fetchArgs, "--filter=blob:none")
	end
	table.insert(fetchArgs, "origin")
	table.insert(fetchArgs, entry.commit)
	git(dir, fetchArgs)

	if patterns then
		local sparseArgs = { "sparse-checkout", "set", "--no-cone" }
		table.move(patterns, 1, #patterns, #sparseArgs + 1, sparseArgs)
		git(dir, sparseArgs)
	end

	git(dir, { "checkout", "--quiet", "FETCH_HEAD" })

	for _, command in entry.setup do
		local result = process.exec(command, {}, { cwd = dir, shell = true })
		if not result.ok then
			error(`corpus setup failed for {entry.name} ({command}): {result.stdout}{result.stderr}`)
		end
	end

	return projectPath
end

return corpus
