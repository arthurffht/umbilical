--!strict
-- Snapshot to the sourcemap luau-lsp reads, byte for byte what `rojo sourcemap` writes (src/cli/sourcemap.rs).

local serde = require("@lune/serde")

local pathLib = require("./path")
local snapshotLib = require("./snapshot")
local vfsLib = require("./vfs")

type Snapshot = snapshotLib.Snapshot

local sourcemap = {}

export type Options = {
	-- Keep instances that are not scripts and have no scripts below them (`--include-non-scripts`).
	includeNonScripts: boolean,
	-- Absolute file paths instead of paths relative to the project folder (`--absolute`).
	absolute: boolean,
}

local SCRIPT_CLASSES = { Script = true, LocalScript = true, ModuleScript = true }
local classQuotedCache: { [string]: string } = {}

local function quote(text: string): string
	if not string.find(text, '["\\%c]') then
		return '"' .. text .. '"'
	end
	return serde.encode("json", text)
end

local function quoteClass(className: string): string
	local cached = classQuotedCache[className]
	if cached then
		return cached
	end
	local encoded = quote(className)
	classQuotedCache[className] = encoded
	return encoded
end

export type NodeCache = { [Snapshot]: string | false }

local function encodeNode(
	node: Snapshot,
	projectFolder: string,
	options: Options,
	files: vfsLib.Vfs,
	cache: NodeCache?
): string?
	if cache then
		local cached = cache[node]
		if cached ~= nil then
			return if type(cached) == "string" then cached else nil
		end
	end
	local children: { string } = {}
	for _, child in node.children do
		local encoded = encodeNode(child, projectFolder, options, files, cache)
		if encoded then
			table.insert(children, encoded)
		end
	end
	if #children == 0 and not options.includeNonScripts and not SCRIPT_CLASSES[node.className] then
		if cache then
			cache[node] = false
		end
		return nil
	end

	local parts = { `\{"name":{quote(node.name)},"className":{quoteClass(node.className)}` }
	local filePaths: { string } = {}
	for _, filePath in node.relevantPaths do
		if vfsLib.isFile(files, filePath) then
			local shown = if options.absolute then filePath else pathLib.relative(filePath, projectFolder)
			table.insert(filePaths, quote(shown))
		end
	end
	if #filePaths > 0 then
		table.insert(parts, `,"filePaths":[{table.concat(filePaths, ",")}]`)
	end
	if #children > 0 then
		table.insert(parts, `,"children":[{table.concat(children, ",")}]`)
	end
	table.insert(parts, "}")
	local result = table.concat(parts)
	if cache then
		cache[node] = result
	end
	return result
end

-- `files` should be the vfs the snapshot was made with (its folder listings are reused).
function sourcemap.encode(root: Snapshot, projectFolder: string, options: Options, files: vfsLib.Vfs): string
	-- A project with no scripts at all: Rojo writes `null`.
	return encodeNode(root, projectFolder, options, files, nil) or "null"
end

function sourcemap.newCache(): NodeCache
	return setmetatable({}, { __mode = "k" }) :: any
end

function sourcemap.encodeIncremental(
	root: Snapshot,
	projectFolder: string,
	options: Options,
	files: vfsLib.Vfs,
	cache: NodeCache
): string
	return encodeNode(root, projectFolder, options, files, cache) or "null"
end

return sourcemap
