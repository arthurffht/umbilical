--!strict
-- What every file middleware shares: the snapshot type, the context of one snapshot run, and meta files.
-- A middleware turns one file into a snapshot (Rojo 7.7, src/snapshot_middleware/*.rs); `snapshot.luau` picks the
-- middleware from the file name and the sync rules.

local fs = require("@lune/fs")

local glob = require("../glob")
local jsonc = require("../jsonc")
local pathLib = require("../path")
local values = require("../values")
local vfsLib = require("../vfs")

local common = {}

export type Snapshot = {
	name: string,
	className: string,
	-- Resolved values. "Attributes" holds a map of attribute values and "Tags" an array of tags.
	properties: { [string]: any },
	children: { Snapshot },
	-- Absolute paths that define this instance, in Rojo's order; some may not exist (sourcemap keeps the files
	-- that do).
	relevantPaths: { string },
	ignoreUnknownInstances: boolean,
	-- User-specified Rojo referent id ($id in project, id in .model.json or .meta.json).
	refId: string?,
	-- Optional Lune instance read from a .rbxm or .rbxmx model file; dom.luau clones it to preserve exact properties.
	instance: any?,
}

export type IgnoreRule = { glob: glob.Glob, base: string }

export type SyncRule = {
	include: glob.Glob,
	exclude: glob.Glob?,
	use: string,
	suffix: string?,
	base: string?,
}

export type Context = {
	ignoreRules: { IgnoreRule },
	syncRules: { SyncRule },
	emitLegacyScripts: boolean,
	vfs: vfsLib.Vfs,
}

-- A middleware: the snapshot of one file named `name` (the file name without the rule's suffix), or nil when the
-- file makes no instance.
export type Middleware = (context: Context, filePath: string, name: string) -> Snapshot?

function common.fail(message: string): never
	error(message, 0)
end
local fail = common.fail

function common.new(name: string, className: string, relevantPaths: { string }): Snapshot
	return {
		name = name,
		className = className,
		properties = {},
		children = {},
		relevantPaths = relevantPaths,
		ignoreUnknownInstances = false,
	}
end

-- Resolves `raw` for `target.className.propName` (values.resolve) and sets it; errors name `origin`.
function common.setProperty(target: Snapshot, propName: string, raw: any, origin: string)
	local ok, value = pcall(values.resolve, target.className, propName, raw)
	if not ok then
		fail(`{origin}: {value}`)
	end
	target.properties[propName] = value
end

function common.setAttributes(target: Snapshot, raw: any, origin: string)
	local ok, value = pcall(values.resolve, "Instance", values.ATTRIBUTES, raw)
	if not ok then
		fail(`{origin}: {value}`)
	end
	target.properties[values.ATTRIBUTES] = value
end

-- `<name>.meta.json` next to a file, or `init.meta.json` in a folder (meta_file.rs).
function common.applyMeta(context: Context, target: Snapshot, metaPath: string, isDirectory: boolean)
	if vfsLib.isFile(context.vfs, metaPath) then
		local origin = pathLib.display(metaPath)
		local raw = jsonc.readFile(metaPath)
		if type(raw) ~= "table" then
			fail(`{origin}: a meta file must be a JSON object`)
		end
		if raw.ignoreUnknownInstances ~= nil then
			target.ignoreUnknownInstances = raw.ignoreUnknownInstances == true
		end
		if isDirectory and type(raw.className) == "string" then
			if target.className ~= "Folder" then
				fail(
					`{origin}: className in init.meta.json can only be specified if the affected directory would turn into a Folder instance`
				)
			end
			target.className = raw.className
		end
		if type(raw.properties) == "table" then
			for propName, value in raw.properties do
				common.setProperty(target, propName, value, origin)
			end
		end
		if type(raw.attributes) == "table" and next(raw.attributes) ~= nil then
			common.setAttributes(target, raw.attributes, origin)
		end
		if raw.id ~= nil then
			if type(raw.id) ~= "string" then
				fail(`{origin}: id must be a string`)
			end
			if target.refId ~= nil then
				fail(`{origin}: cannot specify an ID using {origin} (instance has an ID from somewhere else)`)
			end
			target.refId = raw.id
		end
	end
	table.insert(target.relevantPaths, metaPath)
end

-- `<name>.meta.json(c)` next to `filePath`.
function common.applyAdjacentMeta(context: Context, target: Snapshot, filePath: string, name: string)
	local folder = pathLib.parent(filePath)
	common.applyMeta(context, target, pathLib.join(folder, name .. ".meta.json"), false)
	common.applyMeta(context, target, pathLib.join(folder, name .. ".meta.jsonc"), false)
end

function common.applyDirectoryMeta(context: Context, target: Snapshot, folder: string)
	common.applyMeta(context, target, pathLib.join(folder, "init.meta.json"), true)
	common.applyMeta(context, target, pathLib.join(folder, "init.meta.jsonc"), true)
end

-- A text file that must be UTF-8, with CRLF line ends turned into LF (as Rojo does for scripts).
function common.readSource(filePath: string): string
	local contents = fs.readFile(filePath)
	if not utf8.len(contents) then
		fail(`{pathLib.display(filePath)}: not valid UTF-8`)
	end
	return (string.gsub(contents, "\r\n", "\n"))
end

return common
