--!strict
-- Snapshot middleware for .json and .jsonc files (Rojo 7.7.1, src/snapshot_middleware/json.rs).
-- Produces a ModuleScript whose Source returns the parsed JSON as a Luau literal.

local jsonc = require("../jsonc")
local pathLib = require("../path")
local vfsLib = require("../vfs")
local common = require("./common")
local luaLiteral = require("./lua_literal")

local jsonMiddleware = {}

local function toLuaLiteral(node: jsonc.JsonValue): luaLiteral.Value
	if node.kind == "null" then
		return luaLiteral.nilValue()
	elseif node.kind == "bool" then
		return luaLiteral.bool(node.value)
	elseif node.kind == "number" then
		return luaLiteral.number(node.value)
	elseif node.kind == "string" then
		return luaLiteral.string(node.value)
	elseif node.kind == "array" then
		local items: { luaLiteral.Value } = {}
		for _, item in node.items do
			table.insert(items, toLuaLiteral(item))
		end
		return luaLiteral.array(items)
	end
	local entries: { luaLiteral.TableEntry } = {}
	for _, entry in node.entries do
		table.insert(entries, {
			key = luaLiteral.string(entry.key),
			value = toLuaLiteral(entry.value),
		})
	end
	luaLiteral.sortEntries(entries)
	return luaLiteral.table(entries)
end

function jsonMiddleware.snapshot(context: common.Context, filePath: string, name: string): common.Snapshot?
	local result = common.new(name, "ModuleScript", { filePath })
	if not context.sourcemapOnly then
		local contents = vfsLib.readFile(filePath)
		local parsed = jsonc.parseAst(contents, pathLib.display(filePath))
		result.properties.Source = luaLiteral.formatReturn(toLuaLiteral(parsed))
	end
	common.applyAdjacentMeta(context, result, filePath, name)
	return result
end

return jsonMiddleware
