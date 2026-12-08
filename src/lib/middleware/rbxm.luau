--!strict
-- Binary (.rbxm) and XML (.rbxmx) model file middlewares (Rojo 7.7, src/snapshot_middleware/rbxm.rs and rbxmx.rs).
-- Each file must hold one top-level instance, whose snapshot name comes from the file name. The Lune instances
-- are kept on each snapshot node so `build` preserves every property and internal Ref, while `sourcemap` and
-- `serve` see the full child hierarchy.

local roblox = require("@lune/roblox")

local pathLib = require("../path")
local vfsLib = require("../vfs")
local common = require("./common")

type Context = common.Context
type Snapshot = common.Snapshot

local rbxm = {}

local function fromInstance(
	instance: roblox.Instance,
	name: string,
	relevantPaths: { string },
	source: common.ModelSource?
): Snapshot
	local node = common.new(name, instance.ClassName, relevantPaths)
	node.instance = instance
	node.modelSource = source
	for _, child in instance:GetChildren() do
		table.insert(node.children, fromInstance(child, child.Name, {}, source))
	end
	return node
end

local ENTITY_MAP: { [string]: string } = {
	amp = "&",
	lt = "<",
	gt = ">",
	quot = '"',
	apos = "'",
}

local function decodeXmlEntities(text: string): string
	if not string.find(text, "&", 1, true) then
		return text
	end
	return (
		string.gsub(text, "&(#?x?[%w]+);", function(code: string): string
			local named = ENTITY_MAP[code]
			if named then
				return named
			end
			if string.sub(code, 1, 2) == "#x" then
				local cp = tonumber(string.sub(code, 3), 16)
				if cp then
					return utf8.char(cp)
				end
			elseif string.sub(code, 1, 1) == "#" then
				local cp = tonumber(string.sub(code, 2), 10)
				if cp then
					return utf8.char(cp)
				end
			end
			return `&{code};`
		end)
	)
end

-- Fast hierarchy-only XML scanner for .rbxmx in `sourcemapOnly` mode: avoids constructing full roblox.Instance
-- trees or parsing 4 MB script sources / CFrames / BinaryStrings. Falls back to `roblox.deserializeModel` on
-- any unexpected construct or missing Name.
local function parseRbxmxSourcemap(contents: string, filePath: string, rootName: string): Snapshot?
	local len = #contents
	local pos = 1
	local roots: { Snapshot } = {}
	local stack: { { node: Snapshot, hasName: boolean } } = {}
	local inProperties = false

	while pos <= len do
		local lt = string.find(contents, "<", pos, true)
		if not lt then
			break
		end
		pos = lt
		if string.sub(contents, pos, pos + 8) == "<![CDATA[" then
			local cdataEnd = string.find(contents, "]]>", pos + 9, true)
			if not cdataEnd then
				return nil
			end
			pos = cdataEnd + 3
		elseif string.sub(contents, pos, pos + 3) == "<!--" then
			local commentEnd = string.find(contents, "-->", pos + 4, true)
			if not commentEnd then
				return nil
			end
			pos = commentEnd + 3
		elseif string.sub(contents, pos, pos + 1) == "<?" then
			local piEnd = string.find(contents, "?>", pos + 2, true)
			if not piEnd then
				return nil
			end
			pos = piEnd + 2
		elseif inProperties then
			if string.sub(contents, pos, pos + 12) == "</Properties>" then
				inProperties = false
				pos += 13
			elseif string.sub(contents, pos, pos + 6) == "<string" then
				local nextByte = string.byte(contents, pos + 7)
				if nextByte == 32 or nextByte == 9 or nextByte == 10 or nextByte == 13 or nextByte == 62 then
					local gt = string.find(contents, ">", pos + 7, true)
					if not gt then
						return nil
					end
					local attrs = string.sub(contents, pos + 7, gt - 1)
					local propName = string.match(attrs, 'name%s*=%s*"([^"]*)"')
						or string.match(attrs, "name%s*=%s*'([^']*)'")
					local selfClose = string.byte(contents, gt - 1) == 47
					if propName == "Name" and #stack > 0 then
						local top = stack[#stack]
						if selfClose then
							if #stack > 1 then
								top.node.name = ""
							end
							top.hasName = true
							pos = gt + 1
						else
							local closeTag = string.find(contents, "</string>", gt + 1, true)
							if not closeTag then
								return nil
							end
							local rawVal = string.sub(contents, gt + 1, closeTag - 1)
							if string.find(rawVal, "<![CDATA[", 1, true) then
								return nil
							end
							if #stack > 1 then
								top.node.name = decodeXmlEntities(rawVal)
							end
							top.hasName = true
							pos = closeTag + 9
						end
					else
						pos = gt + 1
					end
				else
					pos += 7
				end
			else
				pos += 1
			end
		elseif string.sub(contents, pos, pos + 4) == "<Item" then
			local nextByte = string.byte(contents, pos + 5)
			if nextByte == 32 or nextByte == 9 or nextByte == 10 or nextByte == 13 or nextByte == 62 then
				local gt = string.find(contents, ">", pos + 5, true)
				if not gt then
					return nil
				end
				local attrs = string.sub(contents, pos + 5, gt - 1)
				local className = string.match(attrs, 'class%s*=%s*"([^"]*)"')
					or string.match(attrs, "class%s*=%s*'([^']*)'")
				if not className then
					return nil
				end
				local selfClose = string.byte(contents, gt - 1) == 47
				local isRoot = #stack == 0
				local node = common.new(
					if isRoot then rootName else className,
					className,
					if isRoot then { filePath } else {}
				)
				if isRoot then
					table.insert(roots, node)
				else
					table.insert(stack[#stack].node.children, node)
				end
				if not selfClose then
					table.insert(stack, { node = node, hasName = false })
				end
				pos = gt + 1
			else
				pos += 5
			end
		elseif string.sub(contents, pos, pos + 6) == "</Item>" then
			local popped = table.remove(stack)
			if not popped or not popped.hasName then
				return nil
			end
			pos += 7
		elseif string.sub(contents, pos, pos + 11) == "<Properties>" then
			inProperties = true
			pos += 12
		elseif string.sub(contents, pos, pos + 14) == "<SharedStrings>" then
			local ssEnd = string.find(contents, "</SharedStrings>", pos + 15, true)
			if not ssEnd then
				return nil
			end
			pos = ssEnd + 16
		else
			pos += 1
		end
	end

	if #stack ~= 0 or inProperties or #roots ~= 1 then
		return nil
	end
	return roots[1]
end

-- Lune recognises an XML model only when it starts with `<roblox`. Rojo's XML reader also accepts a UTF-8 BOM,
-- whitespace, an `<?xml ...?>` declaration and comments before it (files saved by other tools have them), so
-- drop that prolog. Binary models and anything unexpected are returned unchanged.
local function stripXmlProlog(contents: string): string
	if string.sub(contents, 1, 7) == "<roblox" then
		return contents
	end
	local pos = 1
	if string.sub(contents, 1, 3) == "\239\187\191" then
		pos = 4
	end
	while true do
		pos = string.find(contents, "[^ \t\r\n]", pos) or #contents + 1
		if string.sub(contents, pos, pos + 1) == "<?" then
			local close = string.find(contents, "?>", pos + 2, true)
			if not close then
				return contents
			end
			pos = close + 2
		elseif string.sub(contents, pos, pos + 3) == "<!--" then
			local close = string.find(contents, "-->", pos + 4, true)
			if not close then
				return contents
			end
			pos = close + 3
		elseif string.sub(contents, pos, pos + 6) == "<roblox" then
			return string.sub(contents, pos)
		else
			return contents
		end
	end
end

-- First line of a Lune error, without its stack traceback.
local function errorMessage(err: any): string
	local text = tostring(err)
	local cut = string.find(text, "\nstack traceback:", 1, true)
	if cut then
		text = string.sub(text, 1, cut - 1)
	end
	return (string.gsub(text, "%s+$", ""))
end

local function snapshotModel(
	filePath: string,
	name: string,
	kind: "rbxm" | "rbxmx",
	sourcemapOnly: boolean?
): Snapshot?
	local contents = stripXmlProlog(vfsLib.readFile(filePath))
	if sourcemapOnly and kind == "rbxmx" then
		local fast = parseRbxmxSourcemap(contents, filePath, name)
		if fast then
			return fast
		end
	end
	local ok, roots = pcall(roblox.deserializeModel, contents)
	if not ok then
		common.fail(`Malformed {kind} file: {pathLib.display(filePath)}: {errorMessage(roots)}`)
	end
	if #roots ~= 1 then
		common.fail(
			`Rojo currently only supports model files with one top-level instance.\n\nCheck the model file at path {pathLib.display(
				filePath
			)}`
		)
	end
	-- A binary file stores each property of a class for all of its instances at once.
	local source: common.ModelSource? = if string.sub(contents, 1, 8) == "<roblox!"
		then { readable = {} }
		else nil
	return fromInstance(roots[1], name, { filePath }, source)
end

function rbxm.rbxm(context: Context, filePath: string, name: string): Snapshot?
	return snapshotModel(filePath, name, "rbxm", context.sourcemapOnly)
end

function rbxm.rbxmx(context: Context, filePath: string, name: string): Snapshot?
	return snapshotModel(filePath, name, "rbxmx", context.sourcemapOnly)
end

return rbxm
