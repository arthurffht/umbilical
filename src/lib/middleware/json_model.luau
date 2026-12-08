--!strict
-- `.model.json` and `.model.jsonc` files to snapshots (Rojo 7.7, src/snapshot_middleware/json_model.rs).

local jsonc = require("../jsonc")
local pathLib = require("../path")
local vfsLib = require("../vfs")
local common = require("./common")

type Context = common.Context
type Snapshot = common.Snapshot

local fail = common.fail

local function isArray(value: any): boolean
	if type(value) ~= "table" then
		return false
	end
	local count = 0
	for _ in value do
		count += 1
	end
	return count == #value
end

local function stringField(raw: { [string]: any }, key: string, alias: string?, origin: string): string?
	local value = raw[key]
	if value == nil and alias then
		value = raw[alias]
	end
	if value ~= nil and type(value) ~= "string" then
		fail(`{origin}: {key} must be a string`)
	end
	return value
end

local function tableField(
	raw: { [string]: any },
	key: string,
	alias: string?,
	origin: string
): { [string]: any }?
	local value = raw[key]
	if value == nil and alias then
		value = raw[alias]
	end
	if value ~= nil and (type(value) ~= "table" or (next(value) ~= nil and isArray(value))) then
		fail(`{origin}: {key} must be an object`)
	end
	return value
end

local function buildSnapshot(
	raw: any,
	overrideName: string?,
	relevantPaths: { string },
	origin: string,
	sourcemapOnly: boolean?
): Snapshot
	if type(raw) ~= "table" or (next(raw) ~= nil and isArray(raw)) then
		fail(`{origin}: file is not a valid JSON model`)
	end

	local schema = raw["$schema"]
	if schema ~= nil and type(schema) ~= "string" then
		fail(`{origin}: $schema must be a string`)
	end

	local className = stringField(raw, "className", "ClassName", origin)
	if not className then
		return fail(`{origin}: missing field className`)
	end

	local id = stringField(raw, "id", nil, origin)
	local rawName = stringField(raw, "name", "Name", origin)
	local name: string = overrideName or rawName or className :: string

	local result = common.new(name, className :: string, relevantPaths)
	-- Rojo's json_model.rs only reads `id` on the top-level model node (`snapshot_json_model`), not in `into_snapshot`.
	if id ~= nil and overrideName ~= nil then
		result.refId = id
	end

	local rawChildren = raw.children
	if rawChildren == nil then
		rawChildren = raw.Children
	end
	if rawChildren ~= nil then
		if not isArray(rawChildren) then
			fail(`{origin}: children must be an array`)
		end
		for _, child in rawChildren do
			table.insert(result.children, buildSnapshot(child, nil, {}, origin, sourcemapOnly))
		end
	end

	if not sourcemapOnly then
		local rawProperties = tableField(raw, "properties", "Properties", origin)
		if rawProperties then
			local propNames: { string } = {}
			for propName in rawProperties do
				table.insert(propNames, propName)
			end
			table.sort(propNames)
			for _, propName in propNames do
				common.setProperty(result, propName, rawProperties[propName], origin)
			end
		end

		local rawAttributes = tableField(raw, "attributes", nil, origin)
		if rawAttributes and next(rawAttributes) ~= nil then
			common.setAttributes(result, rawAttributes, origin)
		end
	end

	return result
end

local function snapshotJsonModel(context: Context, filePath: string, name: string): Snapshot?
	local origin = pathLib.display(filePath)
	local contents = vfsLib.readFile(filePath)
	if not utf8.len(contents) then
		fail(`{origin}: not valid UTF-8`)
	end
	if string.match(contents, "^%s*$") then
		return nil
	end
	local raw = jsonc.decode(contents, origin)
	-- Top-level name/Name is ignored (legacy Rojo < 6.0 field); filename without suffix wins.
	return buildSnapshot(raw, name, { filePath }, origin, context.sourcemapOnly)
end

return snapshotJsonModel
