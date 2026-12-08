--!strict
-- Snapshot middleware for .toml files (Rojo 7.7.1, src/snapshot_middleware/toml.rs).
-- Produces a ModuleScript whose Source returns the parsed TOML table as a Luau literal.

local serde = require("@lune/serde")

local pathLib = require("../path")
local vfsLib = require("../vfs")
local common = require("./common")
local luaLiteral = require("./lua_literal")

local tomlMiddleware = {}

type TomlTable = {
	kind: "table",
	entries: { [string]: TomlNode },
	isExplicit: boolean,
	isInline: boolean,
}

type TomlNode =
	| { kind: "bool", value: boolean }
	| { kind: "number", value: number }
	| { kind: "string", value: string }
	| { kind: "array", items: { TomlNode }, isArrayOfTables: boolean }
	| TomlTable

local function makeTable(isExplicit: boolean, isInline: boolean): TomlTable
	return {
		kind = "table",
		entries = {},
		isExplicit = isExplicit,
		isInline = isInline,
	}
end

local function isDelim(b: number?): boolean
	return b == nil
		or b == 32 -- ' '
		or b == 9 -- '\t'
		or b == 10 -- '\n'
		or b == 13 -- '\r'
		or b == 35 -- '#'
		or b == 44 -- ','
		or b == 93 -- ']'
		or b == 125 -- '}'
end

local function parseToml(text: string, label: string): TomlNode
	if not utf8.len(text) then
		common.fail(`{label}: file is not valid UTF-8`)
	end
	if string.sub(text, 1, 3) == "\239\187\191" then
		text = string.sub(text, 4)
	end

	local len = #text
	local pos = 1

	local function fail(message: string): never
		return error(`{label}: invalid TOML: {message}`, 0)
	end

	local function skipSpaces()
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 32 or b == 9 then
				pos += 1
			else
				break
			end
		end
	end

	local function skipComment()
		if string.byte(text, pos) == 35 then -- '#'
			local nl = string.find(text, "\n", pos + 1, true)
			pos = if nl then nl else len + 1
		end
	end

	local function skipTrivia()
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 32 or b == 9 or b == 10 or b == 13 then
				pos += 1
			elseif b == 35 then
				local nl = string.find(text, "\n", pos + 1, true)
				pos = if nl then nl + 1 else len + 1
			else
				break
			end
		end
	end

	local function expectLineEnd()
		skipSpaces()
		skipComment()
		if pos > len then
			return
		end
		local b = string.byte(text, pos)
		if b == 13 and string.byte(text, pos + 1) == 10 then
			pos += 2
		elseif b == 10 then
			pos += 1
		else
			fail(`expected newline, got '{string.sub(text, pos, pos + 10)}'`)
		end
	end

	local function parseHex(count: number): number
		if pos + count - 1 > len then
			fail("incomplete unicode escape")
		end
		local hex = string.sub(text, pos, pos + count - 1)
		if not string.match(hex, `^{string.rep("%x", count)}$`) then
			fail(`invalid unicode escape {hex}`)
		end
		pos += count
		return tonumber(hex, 16) :: number
	end

	local function parseBasicEscape(parts: { string }, multiline: boolean)
		if pos > len then
			fail("unterminated escape sequence")
		end
		local esc = string.sub(text, pos, pos)
		pos += 1
		if esc == '"' or esc == "\\" then
			table.insert(parts, esc)
		elseif esc == "b" then
			table.insert(parts, "\b")
		elseif esc == "f" then
			table.insert(parts, "\f")
		elseif esc == "n" then
			table.insert(parts, "\n")
		elseif esc == "r" then
			table.insert(parts, "\r")
		elseif esc == "t" then
			table.insert(parts, "\t")
		elseif esc == "u" then
			table.insert(parts, utf8.char(parseHex(4)))
		elseif esc == "U" then
			table.insert(parts, utf8.char(parseHex(8)))
		elseif multiline and (esc == " " or esc == "\t" or esc == "\r" or esc == "\n") then
			-- Line-ending backslash trims all whitespace and newlines until next non-ws char.
			local sawNewline = esc == "\n" or (esc == "\r" and string.byte(text, pos) == 10)
			if esc == "\r" and string.byte(text, pos) == 10 then
				pos += 1
			end
			while pos <= len do
				local b = string.byte(text, pos)
				if b == 32 or b == 9 then
					pos += 1
				elseif b == 10 then
					sawNewline = true
					pos += 1
				elseif b == 13 and string.byte(text, pos + 1) == 10 then
					sawNewline = true
					pos += 2
				else
					break
				end
			end
			if not sawNewline then
				fail("invalid line-ending backslash escape")
			end
		else
			fail(`invalid escape \\{esc}`)
		end
	end

	local function parseBasicString(multiline: boolean): string
		if multiline then
			pos += 3
			if string.byte(text, pos) == 13 and string.byte(text, pos + 1) == 10 then
				pos += 2
			elseif string.byte(text, pos) == 10 then
				pos += 1
			end
		else
			pos += 1
		end
		local parts: { string } = {}
		local sliceStart = pos
		while pos <= len do
			local b = string.byte(text, pos)
			if multiline and string.sub(text, pos, pos + 2) == '"""' then
				if sliceStart < pos then
					table.insert(parts, string.sub(text, sliceStart, pos - 1))
				end
				pos += 3
				-- Allow up to 2 extra quotes at the end of a multiline basic string.
				local extra = 0
				while extra < 2 and string.byte(text, pos) == 34 do
					table.insert(parts, '"')
					pos += 1
					extra += 1
				end
				return table.concat(parts)
			elseif not multiline and b == 34 then
				if sliceStart < pos then
					table.insert(parts, string.sub(text, sliceStart, pos - 1))
				end
				pos += 1
				return table.concat(parts)
			elseif not multiline and (b == 10 or b == 13) then
				fail("newline in single-line basic string")
			elseif b == 92 then -- '\'
				if sliceStart < pos then
					table.insert(parts, string.sub(text, sliceStart, pos - 1))
				end
				pos += 1
				parseBasicEscape(parts, multiline)
				sliceStart = pos
			else
				pos += 1
			end
		end
		return fail("unterminated basic string")
	end

	local function parseLiteralString(multiline: boolean): string
		if multiline then
			pos += 3
			if string.byte(text, pos) == 13 and string.byte(text, pos + 1) == 10 then
				pos += 2
			elseif string.byte(text, pos) == 10 then
				pos += 1
			end
		else
			pos += 1
		end
		local start = pos
		while pos <= len do
			local b = string.byte(text, pos)
			if multiline and string.sub(text, pos, pos + 2) == "'''" then
				local out = string.sub(text, start, pos - 1)
				pos += 3
				local extra = 0
				while extra < 2 and string.byte(text, pos) == 39 do
					out ..= "'"
					pos += 1
					extra += 1
				end
				return out
			elseif not multiline and b == 39 then
				local out = string.sub(text, start, pos - 1)
				pos += 1
				return out
			elseif not multiline and (b == 10 or b == 13) then
				fail("newline in single-line literal string")
			else
				pos += 1
			end
		end
		return fail("unterminated literal string")
	end

	local function parseKeyPart(): string
		skipSpaces()
		local b = string.byte(text, pos)
		if b == 34 then
			return parseBasicString(false)
		elseif b == 39 then
			return parseLiteralString(false)
		end
		local bare = string.match(text, "^[A-Za-z0-9_%-]+", pos)
		if not bare then
			return fail(`expected key near '{string.sub(text, pos, pos + 10)}'`)
		end
		pos += #bare
		return bare
	end

	local function parseDottedKey(): { string }
		local parts = { parseKeyPart() }
		while true do
			skipSpaces()
			if string.byte(text, pos) ~= 46 then -- '.'
				break
			end
			pos += 1
			table.insert(parts, parseKeyPart())
		end
		return parts
	end

	local parseValue: () -> TomlNode

	local function setDottedKey(tbl: TomlTable, parts: { string }, value: TomlNode)
		local current: TomlTable = tbl
		for i = 1, #parts - 1 do
			local key = parts[i]
			local existing = current.entries[key]
			if existing == nil then
				local sub = makeTable(false, false)
				current.entries[key] = sub
				current = sub
			elseif existing.kind == "table" and not existing.isInline then
				current = existing
			else
				fail(`cannot extend key '{key}'`)
			end
		end
		local leaf = parts[#parts]
		if current.entries[leaf] ~= nil then
			fail(`duplicate key '{leaf}'`)
		end
		current.entries[leaf] = value
	end

	local function parseArray(): TomlNode
		pos += 1 -- '['
		local items: { TomlNode } = {}
		skipTrivia()
		if string.byte(text, pos) == 93 then -- ']'
			pos += 1
			return { kind = "array", items = items, isArrayOfTables = false }
		end
		while true do
			skipTrivia()
			if string.byte(text, pos) == 93 then
				pos += 1
				break
			end
			table.insert(items, parseValue())
			skipTrivia()
			local b = string.byte(text, pos)
			if b == 44 then -- ','
				pos += 1
			elseif b == 93 then
				pos += 1
				break
			else
				fail("expected ',' or ']' in array")
			end
		end
		return { kind = "array", items = items, isArrayOfTables = false }
	end

	local function parseInlineTable(): TomlNode
		pos += 1 -- '{'
		local tbl = makeTable(true, true)
		skipSpaces()
		if string.byte(text, pos) == 125 then -- '}'
			pos += 1
			return tbl
		end
		while true do
			local parts = parseDottedKey()
			skipSpaces()
			if string.byte(text, pos) ~= 61 then -- '='
				fail("expected '=' in inline table")
			end
			pos += 1
			skipSpaces()
			local value = parseValue()
			setDottedKey(tbl, parts, value)
			skipSpaces()
			local b = string.byte(text, pos)
			if b == 44 then -- ','
				pos += 1
				skipSpaces()
				if string.byte(text, pos) == 125 then
					pos += 1
					break
				end
			elseif b == 125 then
				pos += 1
				break
			else
				fail("expected ',' or '}' in inline table")
			end
		end
		return tbl
	end

	local function parseScalar(): TomlNode
		-- Check datetimes first (may contain a space between date and time).
		local dtFull, dPart, tPart =
			string.match(text, "^((%d%d%d%d%-%d%d%-%d%d)[Tt ](%d%d:%d%d:%d%d%.?%d*))", pos)
		if dtFull then
			local afterDt = pos + #dtFull
			local offPart = string.match(text, "^([Zz])", afterDt)
				or string.match(text, "^([+-]%d%d:%d%d)", afterDt)
				or ""
			local totalLen = #dtFull + #offPart
			if isDelim(string.byte(text, pos + totalLen)) then
				pos += totalLen
				local offset = if offPart == "z" or offPart == "Z" then "Z" else offPart
				return { kind = "string", value = `{dPart}T{tPart}{offset}` }
			end
		end

		local dateOnly = string.match(text, "^(%d%d%d%d%-%d%d%-%d%d)", pos)
		if dateOnly and isDelim(string.byte(text, pos + #dateOnly)) then
			pos += #dateOnly
			return { kind = "string", value = dateOnly }
		end

		local timeOnly = string.match(text, "^(%d%d:%d%d:%d%d%.?%d*)", pos)
		if timeOnly and isDelim(string.byte(text, pos + #timeOnly)) then
			pos += #timeOnly
			return { kind = "string", value = timeOnly }
		end

		local start = pos
		while pos <= len and not isDelim(string.byte(text, pos)) do
			pos += 1
		end
		local token = string.sub(text, start, pos - 1)
		if #token == 0 then
			fail("expected value")
		end

		if token == "true" then
			return { kind = "bool", value = true }
		elseif token == "false" then
			return { kind = "bool", value = false }
		elseif token == "inf" or token == "+inf" then
			return { kind = "number", value = math.huge }
		elseif token == "-inf" then
			return { kind = "number", value = -math.huge }
		elseif token == "nan" or token == "+nan" or token == "-nan" then
			return { kind = "number", value = 0 / 0 }
		end

		local clean = (string.gsub(token, "_", ""))
		if string.sub(clean, 1, 2) == "0x" then
			local num = tonumber(string.sub(clean, 3), 16)
			if num then
				return { kind = "number", value = num }
			end
		elseif string.sub(clean, 1, 2) == "0o" then
			local num = tonumber(string.sub(clean, 3), 8)
			if num then
				return { kind = "number", value = num }
			end
		elseif string.sub(clean, 1, 2) == "0b" then
			local num = tonumber(string.sub(clean, 3), 2)
			if num then
				return { kind = "number", value = num }
			end
		end

		if string.sub(clean, 1, 1) == "+" then
			clean = string.sub(clean, 2)
		end
		if string.find(clean, "[%.eE]") then
			local ok, num = pcall(serde.decode, "json" :: any, clean)
			if ok and type(num) == "number" then
				return { kind = "number", value = num }
			end
		elseif string.match(clean, "^-?%d+$") then
			local num = tonumber(clean)
			if num then
				-- toml::Value::Integer(0) casts to 0.0 (positive zero) in toml.rs.
				if num == 0 then
					num = 0
				end
				return { kind = "number", value = num }
			end
		end

		return fail(`invalid scalar '{token}'`)
	end

	parseValue = function(): TomlNode
		skipSpaces()
		if pos > len then
			fail("unexpected end of input")
		end
		if string.sub(text, pos, pos + 2) == '"""' then
			return { kind = "string", value = parseBasicString(true) }
		elseif string.sub(text, pos, pos + 2) == "'''" then
			return { kind = "string", value = parseLiteralString(true) }
		end
		local b = string.byte(text, pos)
		if b == 34 then
			return { kind = "string", value = parseBasicString(false) }
		elseif b == 39 then
			return { kind = "string", value = parseLiteralString(false) }
		elseif b == 91 then -- '['
			return parseArray()
		elseif b == 123 then -- '{'
			return parseInlineTable()
		end
		return parseScalar()
	end

	local root: TomlTable = makeTable(true, false)
	local currentTable: TomlTable = root

	local function navigateHeader(parts: { string }, isArrayTable: boolean): TomlTable
		local cur: TomlTable = root
		for i = 1, #parts - 1 do
			local key = parts[i]
			local existing = cur.entries[key]
			if existing == nil then
				local sub = makeTable(false, false)
				cur.entries[key] = sub
				cur = sub
			elseif existing.kind == "table" then
				cur = existing
			elseif existing.kind == "array" and existing.isArrayOfTables then
				local last = existing.items[#existing.items]
				if not last or last.kind ~= "table" then
					return fail(`invalid array of tables '{key}'`)
				end
				cur = last
			else
				return fail(`cannot redefine key '{key}' as table`)
			end
		end

		local leaf = parts[#parts]
		local existing = cur.entries[leaf]
		if isArrayTable then
			local arr: TomlNode
			if existing == nil then
				arr = { kind = "array", items = {}, isArrayOfTables = true }
				cur.entries[leaf] = arr
			elseif existing.kind == "array" and existing.isArrayOfTables then
				arr = existing
			else
				return fail(`cannot redefine key '{leaf}' as array of tables`)
			end
			local elem = makeTable(true, false)
			assert(arr.kind == "array")
			table.insert(arr.items, elem)
			return elem
		end

		if existing == nil then
			local tbl = makeTable(true, false)
			cur.entries[leaf] = tbl
			return tbl
		elseif existing.kind == "table" and not existing.isExplicit and not existing.isInline then
			existing.isExplicit = true
			return existing
		end
		return fail(`duplicate table '{leaf}'`)
	end

	while true do
		skipTrivia()
		if pos > len then
			break
		end
		if string.sub(text, pos, pos + 1) == "[[" then
			pos += 2
			local parts = parseDottedKey()
			skipSpaces()
			if string.sub(text, pos, pos + 1) ~= "]]" then
				fail("expected ']]' closing array-of-tables header")
			end
			pos += 2
			expectLineEnd()
			currentTable = navigateHeader(parts, true)
		elseif string.byte(text, pos) == 91 then -- '['
			pos += 1
			local parts = parseDottedKey()
			skipSpaces()
			if string.byte(text, pos) ~= 93 then
				fail("expected ']' closing table header")
			end
			pos += 1
			expectLineEnd()
			currentTable = navigateHeader(parts, false)
		else
			local parts = parseDottedKey()
			skipSpaces()
			if string.byte(text, pos) ~= 61 then -- '='
				fail("expected '=' after key")
			end
			pos += 1
			skipSpaces()
			local value = parseValue()
			expectLineEnd()
			setDottedKey(currentTable, parts, value)
		end
	end

	return root
end

local function toLuaLiteral(node: TomlNode): luaLiteral.Value
	if node.kind == "bool" then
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
	for key, value in node.entries do
		table.insert(entries, {
			key = luaLiteral.string(key),
			value = toLuaLiteral(value),
		})
	end
	luaLiteral.sortEntries(entries)
	return luaLiteral.table(entries)
end

function tomlMiddleware.snapshot(context: common.Context, filePath: string, name: string): common.Snapshot?
	local result = common.new(name, "ModuleScript", { filePath })
	if not context.sourcemapOnly then
		local contents = vfsLib.readFile(filePath)
		local label = pathLib.display(filePath)
		local parsed = parseToml(contents, label)
		result.properties.Source = luaLiteral.formatReturn(toLuaLiteral(parsed))
	end
	common.applyAdjacentMeta(context, result, filePath, name)
	return result
end

return tomlMiddleware
