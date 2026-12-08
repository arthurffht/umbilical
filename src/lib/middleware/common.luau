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
	-- Shared by the nodes of one binary model file, where every instance of a class has the same properties:
	-- serve uses it to probe properties per class instead of per instance (tree.luau).
	modelSource: ModelSource?,
}

export type ModelSource = {
	-- className -> property name -> whether instances of that class in this file can be read for it.
	readable: { [string]: { [string]: boolean } },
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
	sourcemapOnly: boolean?,
	origins: any?,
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
function common.applyMeta(
	context: Context,
	target: Snapshot,
	metaPath: string,
	isDirectory: boolean,
	listing: vfsLib.Listing?,
	lowerMetaName: string?
)
	if context.sourcemapOnly and not isDirectory then
		table.insert(target.relevantPaths, metaPath)
		return
	end
	local exists = if listing and lowerMetaName
		then vfsLib.isFileInListing(context.vfs, listing, lowerMetaName, metaPath)
		else vfsLib.isFile(context.vfs, metaPath)
	if exists then
		local origin = pathLib.display(metaPath)
		local raw = jsonc.readFile(metaPath)
		if type(raw) ~= "table" then
			fail(`{origin}: a meta file must be a JSON object`)
		end
		if isDirectory and type(raw.className) == "string" then
			if target.className ~= "Folder" then
				fail(
					`{origin}: className in init.meta.json can only be specified if the affected directory would turn into a Folder instance`
				)
			end
			target.className = raw.className
		end
		if not context.sourcemapOnly then
			if raw.ignoreUnknownInstances ~= nil then
				target.ignoreUnknownInstances = raw.ignoreUnknownInstances == true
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
					fail(
						`{origin}: cannot specify an ID using {origin} (instance has an ID from somewhere else)`
					)
				end
				target.refId = raw.id
			end
		end
	end
	table.insert(target.relevantPaths, metaPath)
end

-- `<name>.meta.json(c)` next to `filePath`.
function common.applyAdjacentMeta(
	context: Context,
	target: Snapshot,
	filePath: string,
	name: string,
	folder: string?,
	listing: vfsLib.Listing?
)
	local dir = folder or pathLib.parent(filePath)
	local dirListing = listing or vfsLib.list(context.vfs, dir)
	local jsonName = name .. ".meta.json"
	local jsoncName = name .. ".meta.jsonc"
	local lowerBase = string.lower(name)
	local lowerJson = lowerBase .. ".meta.json"
	local lowerJsonc = lowerBase .. ".meta.jsonc"
	if context.sourcemapOnly then
		local jsonPath = pathLib.joinChild(dir, jsonName)
		local jsoncPath = pathLib.joinChild(dir, jsoncName)
		if dirListing then
			if not dirListing.lower[lowerJson] then
				vfsLib.markNone(context.vfs, jsonPath)
			end
			if not dirListing.lower[lowerJsonc] then
				vfsLib.markNone(context.vfs, jsoncPath)
			end
		end
		table.insert(target.relevantPaths, jsonPath)
		table.insert(target.relevantPaths, jsoncPath)
		return
	end
	common.applyMeta(context, target, pathLib.joinChild(dir, jsonName), false, dirListing, lowerJson)
	common.applyMeta(context, target, pathLib.joinChild(dir, jsoncName), false, dirListing, lowerJsonc)
end

function common.applyDirectoryMeta(
	context: Context,
	target: Snapshot,
	folder: string,
	listing: vfsLib.Listing?
)
	local dirListing = listing or vfsLib.list(context.vfs, folder)
	common.applyMeta(
		context,
		target,
		pathLib.joinChild(folder, "init.meta.json"),
		true,
		dirListing,
		"init.meta.json"
	)
	common.applyMeta(
		context,
		target,
		pathLib.joinChild(folder, "init.meta.jsonc"),
		true,
		dirListing,
		"init.meta.jsonc"
	)
end

-- A text file that must be UTF-8, with CRLF line ends turned into LF (as Rojo does for scripts).
function common.readSource(filePath: string): string
	local contents = fs.readFile(filePath)
	if not utf8.len(contents) then
		fail(`{pathLib.display(filePath)}: not valid UTF-8`)
	end
	if string.find(contents, "\r\n", 1, true) then
		return (string.gsub(contents, "\r\n", "\n"))
	end
	return contents
end

return common
