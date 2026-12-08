--!strict
-- JSON with comments and trailing commas, as Rojo accepts in project and meta files. Comments and trailing
-- commas are blanked out (newlines kept, so decode errors still point at the right line), then decoded as JSON.

local serde = require("@lune/serde")

local pathLib = require("./path")
local vfsLib = require("./vfs")

local jsonc = {}

local UTF8_BOM = "\239\187\191"

local function stripBom(text: string): string
	if string.sub(text, 1, 3) == UTF8_BOM then
		return string.sub(text, 4)
	end
	return text
end

local function strip(text: string): string
	local out: { string } = {}
	local i = 1
	local n = #text
	-- Index in `out` of the last comma seen outside strings, cleared by any other significant character.
	local pendingComma: number? = nil
	while i <= n do
		local c = string.sub(text, i, i)
		if c == '"' then
			local j = i + 1
			while j <= n do
				local d = string.sub(text, j, j)
				if d == "\\" then
					j += 2
				elseif d == '"' then
					break
				else
					j += 1
				end
			end
			table.insert(out, string.sub(text, i, j))
			pendingComma = nil
			i = j + 1
		elseif c == "/" and string.sub(text, i + 1, i + 1) == "/" then
			local j = string.find(text, "\n", i, true) or n + 1
			table.insert(out, string.rep(" ", j - i))
			i = j
		elseif c == "/" and string.sub(text, i + 1, i + 1) == "*" then
			local _, finish = string.find(text, "*/", i + 2, true)
			local j = finish or n
			table.insert(out, (string.gsub(string.sub(text, i, j), "[^\n]", " ")))
			i = j + 1
		elseif c == "," then
			table.insert(out, c)
			pendingComma = #out
			i += 1
		elseif c == "}" or c == "]" then
			if pendingComma then
				out[pendingComma] = " "
				pendingComma = nil
			end
			table.insert(out, c)
			i += 1
		else
			if not string.find(c, "^%s$") then
				pendingComma = nil
			end
			table.insert(out, c)
			i += 1
		end
	end
	return table.concat(out)
end

export type JsonEntry = { key: string, value: JsonValue }

export type JsonValue =
	| { kind: "null" }
	| { kind: "bool", value: boolean }
	| { kind: "number", value: number }
	| { kind: "string", value: string }
	| { kind: "array", items: { JsonValue } }
	| { kind: "object", entries: { JsonEntry } }

-- Parses JSONC into an explicit AST preserving nulls and empty objects vs empty arrays.
function jsonc.parseAst(text: string, label: string): JsonValue
	if not utf8.len(text) then
		error(`{label}: file is not valid UTF-8`, 0)
	end
	text = stripBom(text)

	local len = #text
	local pos = 1

	local function fail(message: string): never
		error(`{label}: invalid JSON: {message}`, 0)
	end

	local function skipTrivia()
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 32 or b == 9 or b == 10 or b == 13 then
				pos += 1
			elseif b == 47 then -- '/'
				local nextByte = string.byte(text, pos + 1)
				if nextByte == 47 then -- '//'
					local nl = string.find(text, "\n", pos + 2, true)
					pos = if nl then nl + 1 else len + 1
				elseif nextByte == 42 then -- '/*'
					local _, finish = string.find(text, "*/", pos + 2, true)
					if not finish then
						fail("unterminated block comment")
						return
					end
					pos = finish + 1
				else
					break
				end
			else
				break
			end
		end
	end

	local function parseHex4(): number
		if pos + 3 > len then
			fail("incomplete unicode escape")
		end
		local hex = string.sub(text, pos, pos + 3)
		if not string.match(hex, "^%x%x%x%x$") then
			fail(`invalid unicode escape \\u{hex}`)
		end
		pos += 4
		return tonumber(hex, 16) :: number
	end

	local function parseString(): string
		pos += 1 -- consume '"'
		local parts: { string } = {}
		local sliceStart = pos
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 34 then -- '"'
				if sliceStart < pos then
					table.insert(parts, string.sub(text, sliceStart, pos - 1))
				end
				pos += 1
				return table.concat(parts)
			elseif b == 92 then -- '\'
				if sliceStart < pos then
					table.insert(parts, string.sub(text, sliceStart, pos - 1))
				end
				pos += 1
				if pos > len then
					fail("unterminated escape sequence")
				end
				local esc = string.sub(text, pos, pos)
				pos += 1
				if esc == '"' or esc == "\\" or esc == "/" then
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
					local cp = parseHex4()
					if cp >= 0xD800 and cp <= 0xDBFF then
						if string.sub(text, pos, pos + 1) ~= "\\u" then
							fail("unpaired high surrogate in string")
						end
						pos += 2
						local lo = parseHex4()
						if lo < 0xDC00 or lo > 0xDFFF then
							fail("invalid low surrogate in string")
						end
						cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
					elseif cp >= 0xDC00 and cp <= 0xDFFF then
						fail("unpaired low surrogate in string")
					end
					table.insert(parts, utf8.char(cp))
				else
					fail(`invalid escape \\{esc}`)
				end
				sliceStart = pos
			elseif b < 0x20 then
				fail("unescaped control character in string")
			else
				pos += 1
			end
		end
		return fail("unterminated string")
	end

	local function parseNumber(): number
		local start = pos
		if string.byte(text, pos) == 45 then -- '-'
			pos += 1
		end
		local first = string.byte(text, pos)
		if first == 48 then -- '0'
			pos += 1
		elseif first and first >= 49 and first <= 57 then
			pos += 1
			while pos <= len do
				local b = string.byte(text, pos)
				if b >= 48 and b <= 57 then
					pos += 1
				else
					break
				end
			end
		else
			fail("invalid number")
		end
		if string.byte(text, pos) == 46 then -- '.'
			pos += 1
			local fracStart = pos
			while pos <= len do
				local b = string.byte(text, pos)
				if b >= 48 and b <= 57 then
					pos += 1
				else
					break
				end
			end
			if pos == fracStart then
				fail("expected digits after decimal point")
			end
		end
		local expByte = string.byte(text, pos)
		if expByte == 101 or expByte == 69 then -- 'e' or 'E'
			pos += 1
			local signByte = string.byte(text, pos)
			if signByte == 43 or signByte == 45 then
				pos += 1
			end
			local expStart = pos
			while pos <= len do
				local b = string.byte(text, pos)
				if b >= 48 and b <= 57 then
					pos += 1
				else
					break
				end
			end
			if pos == expStart then
				fail("expected digits in exponent")
			end
		end
		local slice = string.sub(text, start, pos - 1)
		local ok, num = pcall(serde.decode, "json" :: any, slice)
		if not ok or type(num) ~= "number" then
			fail(`number out of range or invalid: {slice}`)
		end
		return num
	end

	local parseValue: () -> JsonValue

	local function parseArray(): JsonValue
		pos += 1 -- consume '['
		local items: { JsonValue } = {}
		skipTrivia()
		if string.byte(text, pos) == 93 then -- ']'
			pos += 1
			return { kind = "array", items = items }
		end
		while true do
			table.insert(items, parseValue())
			skipTrivia()
			local b = string.byte(text, pos)
			if b == 44 then -- ','
				pos += 1
				skipTrivia()
				if string.byte(text, pos) == 93 then -- trailing comma
					pos += 1
					break
				end
			elseif b == 93 then
				pos += 1
				break
			else
				fail("expected ',' or ']' in array")
			end
		end
		return { kind = "array", items = items }
	end

	local function parseObject(): JsonValue
		pos += 1 -- consume '{'
		local entries: { JsonEntry } = {}
		local indexByKey: { [string]: number } = {}
		skipTrivia()
		if string.byte(text, pos) == 125 then -- '}'
			pos += 1
			return { kind = "object", entries = entries }
		end
		while true do
			skipTrivia()
			if string.byte(text, pos) ~= 34 then
				fail("expected string key in object")
			end
			local key = parseString()
			skipTrivia()
			if string.byte(text, pos) ~= 58 then -- ':'
				fail("expected ':' after object key")
			end
			pos += 1
			local value = parseValue()
			local existing = indexByKey[key]
			if existing then
				entries[existing].value = value
			else
				table.insert(entries, { key = key, value = value })
				indexByKey[key] = #entries
			end
			skipTrivia()
			local b = string.byte(text, pos)
			if b == 44 then -- ','
				pos += 1
				skipTrivia()
				if string.byte(text, pos) == 125 then -- trailing comma
					pos += 1
					break
				end
			elseif b == 125 then
				pos += 1
				break
			else
				fail("expected ',' or '}' in object")
			end
		end
		return { kind = "object", entries = entries }
	end

	parseValue = function(): JsonValue
		skipTrivia()
		if pos > len then
			fail("unexpected end of input")
		end
		local b = string.byte(text, pos)
		if b == 123 then -- '{'
			return parseObject()
		elseif b == 91 then -- '['
			return parseArray()
		elseif b == 34 then -- '"'
			return { kind = "string", value = parseString() }
		elseif b == 45 or (b >= 48 and b <= 57) then
			return { kind = "number", value = parseNumber() }
		elseif string.sub(text, pos, pos + 3) == "true" then
			pos += 4
			return { kind = "bool", value = true }
		elseif string.sub(text, pos, pos + 4) == "false" then
			pos += 5
			return { kind = "bool", value = false }
		elseif string.sub(text, pos, pos + 3) == "null" then
			pos += 4
			return { kind = "null" }
		end
		return fail(`unexpected token near '{string.sub(text, pos, pos + 10)}'`)
	end

	skipTrivia()
	if pos > len then
		fail("file contains no JSON value")
	end
	local root = parseValue()
	skipTrivia()
	if pos <= len then
		fail("trailing characters after JSON value")
	end
	return root
end

function jsonc.decode(text: string, label: string): any
	if not utf8.len(text) then
		error(`{label}: file is not valid UTF-8`, 0)
	end
	text = stripBom(text)
	local okDirect, direct = pcall(serde.decode, "json" :: "json", text)
	if okDirect then
		return direct
	end
	local stripped = strip(text)
	local ok, result = pcall(serde.decode, "json" :: "json", stripped)
	if not ok then
		-- The first line only: Lune appends a stack traceback.
		local firstLine = string.match(tostring(result), "^[^\n]*") or ""
		error(`{label}: invalid JSON: {firstLine}`, 0)
	end
	return result
end

function jsonc.readFile(filePath: string): any
	return jsonc.decode(vfsLib.readFile(filePath), pathLib.display(filePath))
end

return jsonc
