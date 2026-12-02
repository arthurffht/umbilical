--!strict
-- Snapshot middleware for .yml and .yaml files (Rojo 7.7.1, src/snapshot_middleware/yaml.rs).
-- Produces a ModuleScript whose Source returns the parsed YAML document as a Luau literal,
-- preserving mapping insertion order, explicit nulls, and empty mappings vs empty sequences.

local fs = require("@lune/fs")
local serde = require("@lune/serde")

local pathLib = require("../path")
local common = require("./common")
local luaLiteral = require("./lua_literal")

local yamlMiddleware = {}

local MAX_FLOAT_INT = 9007199254740992 -- 2^53

local function isSameValue(a: luaLiteral.Value, b: luaLiteral.Value): boolean
	if a.kind ~= b.kind then
		return false
	end
	if a.kind == "nil" then
		return true
	elseif a.kind == "bool" or a.kind == "number" or a.kind == "string" then
		return (a :: any).value == (b :: any).value
	end
	return false
end

local function isDocStart(text: string, pos: number): boolean
	if pos ~= 1 and string.byte(text, pos - 1) ~= 10 then
		return false
	end
	if string.sub(text, pos, pos + 2) ~= "---" then
		return false
	end
	local after = string.byte(text, pos + 3)
	return after == nil or after == 32 or after == 9 or after == 10
end

local function isDocEnd(text: string, pos: number): boolean
	if pos ~= 1 and string.byte(text, pos - 1) ~= 10 then
		return false
	end
	if string.sub(text, pos, pos + 2) ~= "..." then
		return false
	end
	local after = string.byte(text, pos + 3)
	return after == nil or after == 32 or after == 9 or after == 10
end

local function resolvePlainScalar(raw: string, fail: (string) -> never): luaLiteral.Value
	if raw == "" or raw == "null" or raw == "Null" or raw == "NULL" or raw == "~" then
		return luaLiteral.nilValue()
	elseif raw == "true" or raw == "True" or raw == "TRUE" then
		return luaLiteral.bool(true)
	elseif raw == "false" or raw == "False" or raw == "FALSE" then
		return luaLiteral.bool(false)
	elseif raw == ".nan" or raw == ".NaN" or raw == ".NAN" then
		return luaLiteral.number(0 / 0)
	elseif
		raw == ".inf"
		or raw == ".Inf"
		or raw == ".INF"
		or raw == "+.inf"
		or raw == "+.Inf"
		or raw == "+.INF"
	then
		return luaLiteral.number(math.huge)
	elseif raw == "-.inf" or raw == "-.Inf" or raw == "-.INF" then
		return luaLiteral.number(-math.huge)
	end

	-- Hexadecimal integer (unsigned in YAML 1.2)
	local hex = string.match(raw, "^0x([0-9a-fA-F]+)$")
	if hex then
		local stripped = string.match(hex, "^0*(.+)$") or "0"
		if #stripped > 14 then
			fail(`the integer '{raw}' cannot be losslessly converted into a Luau number`)
		end
		local num = tonumber(stripped, 16) :: number
		if num > MAX_FLOAT_INT then
			fail(`the integer '{raw}' cannot be losslessly converted into a Luau number`)
		end
		return luaLiteral.number(num)
	end

	-- Octal integer
	local oct = string.match(raw, "^0o([0-7]+)$")
	if oct then
		local num = tonumber(oct, 8)
		if not num or num > MAX_FLOAT_INT then
			return fail(`the integer '{raw}' cannot be losslessly converted into a Luau number`)
		end
		return luaLiteral.number(num)
	end

	-- Decimal integer
	local intSign, intDigits = string.match(raw, "^([+-]?)(%d+)$")
	if intDigits then
		if intSign ~= "-" then
			local trimmed = string.match(intDigits, "^0*(.+)$") or "0"
			if #trimmed > 16 or (#trimmed == 16 and trimmed > "9007199254740992") then
				fail(`the integer '{raw}' cannot be losslessly converted into a Luau number`)
			end
		end
		local num = tonumber(raw)
		if num then
			if num == 0 then
				num = 0
			end
			return luaLiteral.number(num)
		end
	end

	-- Floating-point number
	if
		string.match(raw, "^[+-]?%d+%.%d*[eE][+-]?%d+$")
		or string.match(raw, "^[+-]?%d*%.%d+[eE][+-]?%d+$")
		or string.match(raw, "^[+-]?%d+[eE][+-]?%d+$")
		or string.match(raw, "^[+-]?%d+%.%d*$")
		or string.match(raw, "^[+-]?%.%d+$")
	then
		local norm = raw
		if string.sub(norm, 1, 1) == "+" then
			norm = string.sub(norm, 2)
		end
		if string.sub(norm, 1, 1) == "." then
			norm = "0" .. norm
		elseif string.sub(norm, 1, 2) == "-." then
			norm = "-0." .. string.sub(norm, 3)
		end
		norm = (string.gsub(norm, "%.([eE])", ".0%1"))
		if string.sub(norm, -1) == "." then
			norm ..= "0"
		end
		local ok, num = pcall(serde.decode, "json" :: any, norm)
		if ok and type(num) == "number" then
			return luaLiteral.number(num)
		end
	end

	return luaLiteral.string(raw)
end

local function parseYaml(contents: string, label: string): luaLiteral.Value
	if not utf8.len(contents) then
		common.fail(`{label}: file is not valid UTF-8`)
	end

	local text = (string.gsub(contents, "\r\n", "\n"))
	local len = #text
	local pos = 1

	local function fail(message: string): never
		return error(`{label}: {message}`, 0)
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

	local function skipRestOfLine()
		local nl = string.find(text, "\n", pos, true)
		pos = if nl then nl + 1 else len + 1
	end

	local function skipBlankAndComments()
		while pos <= len do
			local lineStart = pos
			local p = pos
			while p <= len do
				local b = string.byte(text, p)
				if b == 32 or b == 9 then
					p += 1
				else
					break
				end
			end
			if p > len then
				pos = len + 1
				break
			end
			local b = string.byte(text, p)
			if b == 10 then
				pos = p + 1
			elseif b == 35 then -- '#'
				pos = p
				skipRestOfLine()
			else
				pos = lineStart
				break
			end
		end
	end

	local function lineCol(p: number): number
		local col = 0
		local scan = p - 1
		while scan >= 1 and string.byte(text, scan) ~= 10 do
			if string.byte(text, scan) == 9 then
				fail("tabs cannot be used for YAML indentation")
			end
			col += 1
			scan -= 1
		end
		return col
	end

	-- Peeks next non-blank/non-comment line without advancing `pos`.
	-- Returns (firstNonSpacePos, indentCols) or (len + 1, -1) on EOF or doc marker.
	local function peekNextLine(fromPos: number): (number, number)
		local p = fromPos
		while p <= len do
			local b = string.byte(text, p)
			if b == 10 then
				p += 1
			else
				local indent = 0
				local cur = p
				while cur <= len do
					local cb = string.byte(text, cur)
					if cb == 32 then
						indent += 1
						cur += 1
					elseif cb == 9 then
						-- Tabs are allowed only on blank/comment lines before content, or fail if content follows.
						cur += 1
					else
						break
					end
				end
				if cur > len then
					return len + 1, -1
				end
				local cb = string.byte(text, cur)
				if cb == 10 then
					p = cur + 1
				elseif cb == 35 then
					local nl = string.find(text, "\n", cur, true)
					p = if nl then nl + 1 else len + 1
				elseif indent == 0 and (isDocStart(text, cur) or isDocEnd(text, cur)) then
					return cur, -1
				else
					if string.find(string.sub(text, p, cur - 1), "\t", 1, true) then
						fail("tabs cannot be used for YAML indentation")
					end
					return cur, indent
				end
			end
		end
		return len + 1, -1
	end

	local function parseHex(count: number): number
		if pos + count - 1 > len then
			fail("incomplete unicode escape in YAML string")
		end
		local hex = string.sub(text, pos, pos + count - 1)
		if not string.match(hex, `^{string.rep("%x", count)}$`) then
			fail(`invalid unicode escape {hex}`)
		end
		pos += count
		return tonumber(hex, 16) :: number
	end

	local function parseDoubleQuoted(): string
		pos += 1 -- '"'
		local parts: { string } = {}
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 34 then -- '"'
				pos += 1
				return table.concat(parts)
			elseif b == 92 then -- '\'
				pos += 1
				if pos > len then
					fail("unterminated escape in double-quoted string")
				end
				local esc = string.sub(text, pos, pos)
				pos += 1
				if esc == '"' or esc == "\\" or esc == "/" then
					table.insert(parts, esc)
				elseif esc == "0" then
					table.insert(parts, "\0")
				elseif esc == "a" then
					table.insert(parts, "\a")
				elseif esc == "b" then
					table.insert(parts, "\b")
				elseif esc == "t" then
					table.insert(parts, "\t")
				elseif esc == "n" then
					table.insert(parts, "\n")
				elseif esc == "v" then
					table.insert(parts, "\v")
				elseif esc == "f" then
					table.insert(parts, "\f")
				elseif esc == "r" then
					table.insert(parts, "\r")
				elseif esc == "e" then
					table.insert(parts, "\27")
				elseif esc == " " then
					table.insert(parts, " ")
				elseif esc == "N" then
					table.insert(parts, utf8.char(0x85))
				elseif esc == "_" then
					table.insert(parts, utf8.char(0xA0))
				elseif esc == "L" then
					table.insert(parts, utf8.char(0x2028))
				elseif esc == "P" then
					table.insert(parts, utf8.char(0x2029))
				elseif esc == "x" then
					table.insert(parts, utf8.char(parseHex(2)))
				elseif esc == "u" then
					table.insert(parts, utf8.char(parseHex(4)))
				elseif esc == "U" then
					table.insert(parts, utf8.char(parseHex(8)))
				elseif esc == "\n" then
					while pos <= len and (string.byte(text, pos) == 32 or string.byte(text, pos) == 9) do
						pos += 1
					end
				else
					fail(`invalid escape \\{esc} in YAML string`)
				end
			elseif b == 10 then
				-- Fold multiline quoted newlines: trim trailing spaces before newline and leading spaces after.
				while #parts > 0 and (parts[#parts] == " " or parts[#parts] == "\t") do
					table.remove(parts)
				end
				local newlines = 0
				while pos <= len do
					local c = string.byte(text, pos)
					if c == 10 then
						newlines += 1
						pos += 1
					elseif c == 32 or c == 9 then
						pos += 1
					else
						break
					end
				end
				if newlines == 1 then
					table.insert(parts, " ")
				else
					table.insert(parts, string.rep("\n", newlines - 1))
				end
			else
				table.insert(parts, string.sub(text, pos, pos))
				pos += 1
			end
		end
		return fail("unterminated double-quoted string")
	end

	local function parseSingleQuoted(): string
		pos += 1 -- "'"
		local parts: { string } = {}
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 39 then -- "'"
				if string.byte(text, pos + 1) == 39 then
					table.insert(parts, "'")
					pos += 2
				else
					pos += 1
					return table.concat(parts)
				end
			elseif b == 10 then
				while #parts > 0 and (parts[#parts] == " " or parts[#parts] == "\t") do
					table.remove(parts)
				end
				local newlines = 0
				while pos <= len do
					local c = string.byte(text, pos)
					if c == 10 then
						newlines += 1
						pos += 1
					elseif c == 32 or c == 9 then
						pos += 1
					else
						break
					end
				end
				if newlines == 1 then
					table.insert(parts, " ")
				else
					table.insert(parts, string.rep("\n", newlines - 1))
				end
			else
				table.insert(parts, string.sub(text, pos, pos))
				pos += 1
			end
		end
		return fail("unterminated single-quoted string")
	end

	local function parseBlockScalar(minIndent: number): string
		local style = string.sub(text, pos, pos) -- '|' or '>'
		pos += 1
		local chomp = "clip"
		local explicitIndent: number? = nil
		while pos <= len do
			local ch = string.sub(text, pos, pos)
			if ch == "-" then
				chomp = "strip"
				pos += 1
			elseif ch == "+" then
				chomp = "keep"
				pos += 1
			elseif string.match(ch, "^[1-9]$") then
				explicitIndent = tonumber(ch)
				pos += 1
			else
				break
			end
		end
		skipSpaces()
		local b = string.byte(text, pos)
		if b == 35 then
			skipRestOfLine()
		elseif b == 10 then
			pos += 1
		elseif pos <= len then
			fail("unexpected character in block scalar header")
		end

		local rawLines: { { indent: number, text: string } } = {}
		local contentIndent: number? = if explicitIndent then minIndent + explicitIndent else nil

		while pos <= len do
			if isDocStart(text, pos) or isDocEnd(text, pos) then
				break
			end
			local lineStart = pos
			local indent = 0
			while pos <= len and string.byte(text, pos) == 32 do
				indent += 1
				pos += 1
			end
			local nl = string.find(text, "\n", pos, true)
			local lineEnd = if nl then nl - 1 else len
			local lineContent = string.sub(text, pos, lineEnd)
			local isBlank = lineContent == "" or string.match(lineContent, "^[ \t]+$") ~= nil

			if not isBlank then
				if contentIndent == nil then
					if indent <= minIndent then
						pos = lineStart
						break
					end
					contentIndent = indent
				elseif indent < contentIndent then
					pos = lineStart
					break
				end
			end

			if isBlank then
				table.insert(rawLines, { indent = indent, text = "" })
			else
				local ci = contentIndent :: number
				local fullLine = string.sub(text, lineStart + ci, lineEnd)
				table.insert(rawLines, { indent = indent, text = fullLine })
			end
			pos = if nl then nl + 1 else len + 1
		end

		-- Trim trailing blank lines unless chomp == "keep", counting them for keep.
		local trailingBlanks = 0
		while #rawLines > 0 and rawLines[#rawLines].text == "" do
			table.remove(rawLines)
			trailingBlanks += 1
		end

		if #rawLines == 0 then
			if chomp == "keep" and trailingBlanks > 0 then
				return string.rep("\n", trailingBlanks)
			end
			return ""
		end

		local out: { string } = {}
		local ci = contentIndent :: number
		if style == "|" then
			for i, line in rawLines do
				if i > 1 then
					table.insert(out, "\n")
				end
				table.insert(out, line.text)
			end
		else
			-- Folded ('>'): fold single newlines between non-blank lines at base contentIndent.
			local prevFoldable = false
			local pendingBlanks = 0
			for i, line in rawLines do
				if line.text == "" then
					pendingBlanks += 1
				else
					local isIndented = line.indent > ci
					if i > 1 then
						if pendingBlanks > 0 then
							table.insert(
								out,
								string.rep(
									"\n",
									pendingBlanks + (if prevFoldable and not isIndented then 0 else 1)
								)
							)
						elseif prevFoldable and not isIndented then
							table.insert(out, " ")
						else
							table.insert(out, "\n")
						end
					elseif pendingBlanks > 0 then
						table.insert(out, string.rep("\n", pendingBlanks))
					end
					table.insert(out, line.text)
					pendingBlanks = 0
					prevFoldable = not isIndented
				end
			end
		end

		local result = table.concat(out)
		if chomp == "strip" then
			return result
		elseif chomp == "keep" then
			return result .. string.rep("\n", trailingBlanks + 1)
		end
		return result .. "\n"
	end

	local function skipFlowTrivia()
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 32 or b == 9 or b == 10 then
				pos += 1
			elseif b == 35 then
				skipRestOfLine()
			else
				break
			end
		end
	end

	local parseFlowValue: () -> luaLiteral.Value

	local function parseFlowPlain(stopOnColon: boolean): string
		local start = pos
		local lastNonSpace = pos - 1
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 44 or b == 93 or b == 125 or b == 91 or b == 123 or b == 10 then -- , ] } [ { \n
				break
			elseif b == 35 then -- '#' starts comment if preceded by whitespace or at start
				if pos == start or string.byte(text, pos - 1) == 32 or string.byte(text, pos - 1) == 9 then
					break
				end
				pos += 1
				lastNonSpace = pos - 1
			elseif stopOnColon and b == 58 then -- ':'
				local nextB = string.byte(text, pos + 1)
				if
					nextB == nil
					or nextB == 32
					or nextB == 9
					or nextB == 10
					or nextB == 44
					or nextB == 125
					or nextB == 93
				then
					break
				end
				pos += 1
				lastNonSpace = pos - 1
			elseif b == 32 or b == 9 then
				pos += 1
			else
				pos += 1
				lastNonSpace = pos - 1
			end
		end
		return string.sub(text, start, lastNonSpace)
	end

	local function parseFlowArray(): luaLiteral.Value
		pos += 1 -- '['
		local items: { luaLiteral.Value } = {}
		skipFlowTrivia()
		if string.byte(text, pos) == 93 then -- ']'
			pos += 1
			return luaLiteral.array(items)
		end
		while true do
			skipFlowTrivia()
			if string.byte(text, pos) == 93 then
				pos += 1
				break
			end
			table.insert(items, parseFlowValue())
			skipFlowTrivia()
			local b = string.byte(text, pos)
			if b == 44 then -- ','
				pos += 1
			elseif b == 93 then
				pos += 1
				break
			else
				fail("expected ',' or ']' in flow sequence")
			end
		end
		return luaLiteral.array(items)
	end

	local function parseFlowMap(): luaLiteral.Value
		pos += 1 -- '{'
		local entries: { luaLiteral.TableEntry } = {}
		skipFlowTrivia()
		if string.byte(text, pos) == 125 then -- '}'
			pos += 1
			return luaLiteral.table(entries)
		end
		while true do
			skipFlowTrivia()
			if string.byte(text, pos) == 125 then
				pos += 1
				break
			end
			local key: luaLiteral.Value
			local b = string.byte(text, pos)
			if b == 34 then
				key = luaLiteral.string(parseDoubleQuoted())
			elseif b == 39 then
				key = luaLiteral.string(parseSingleQuoted())
			else
				key = resolvePlainScalar(parseFlowPlain(true), fail)
			end
			skipFlowTrivia()
			local val: luaLiteral.Value
			if string.byte(text, pos) == 58 then -- ':'
				pos += 1
				skipFlowTrivia()
				local nb = string.byte(text, pos)
				if nb == 44 or nb == 125 then
					val = luaLiteral.nilValue()
				else
					val = parseFlowValue()
				end
			else
				val = luaLiteral.nilValue()
			end
			local replaced = false
			for _, existing in entries do
				if isSameValue(existing.key, key) then
					existing.value = val
					replaced = true
					break
				end
			end
			if not replaced then
				table.insert(entries, { key = key, value = val })
			end
			skipFlowTrivia()
			local sep = string.byte(text, pos)
			if sep == 44 then
				pos += 1
			elseif sep == 125 then
				pos += 1
				break
			else
				fail("expected ',' or '}' in flow mapping")
			end
		end
		return luaLiteral.table(entries)
	end

	parseFlowValue = function(): luaLiteral.Value
		skipFlowTrivia()
		if pos > len then
			fail("unexpected end of YAML flow value")
		end
		local b = string.byte(text, pos)
		if b == 42 then -- '*'
			fail("Rojo cannot convert YAML aliases to Luau")
		elseif b == 38 then -- '&' anchor
			pos += 1
			while pos <= len do
				local ab = string.byte(text, pos)
				if ab == 32 or ab == 9 or ab == 10 or ab == 44 or ab == 93 or ab == 125 then
					break
				end
				pos += 1
			end
			return parseFlowValue()
		elseif b == 91 then
			return parseFlowArray()
		elseif b == 123 then
			return parseFlowMap()
		elseif b == 34 then
			return luaLiteral.string(parseDoubleQuoted())
		elseif b == 39 then
			return luaLiteral.string(parseSingleQuoted())
		end
		return resolvePlainScalar(parseFlowPlain(false), fail)
	end

	-- Finds unquoted ': ' or ':<EOL>' on the current line starting at `pos`, outside quotes/flow.
	-- Returns the byte index of ':', or nil if this line is not a mapping entry.
	local function findMappingColonOnLine(startPos: number): number?
		local p = startPos
		local b = string.byte(text, p)
		if b == 34 or b == 39 then
			local saved = pos
			pos = startPos
			if b == 34 then
				parseDoubleQuoted()
			else
				parseSingleQuoted()
			end
			p = pos
			pos = saved
			while p <= len and (string.byte(text, p) == 32 or string.byte(text, p) == 9) do
				p += 1
			end
			if string.byte(text, p) == 58 then
				local nb = string.byte(text, p + 1)
				if nb == nil or nb == 32 or nb == 9 or nb == 10 then
					return p
				end
			end
			return nil
		end
		if b == 91 or b == 123 or b == 45 then -- '[', '{', '-'
			if b == 45 then
				local nb = string.byte(text, p + 1)
				if nb == nil or nb == 32 or nb == 9 or nb == 10 then
					return nil
				end
			else
				return nil
			end
		end
		while p <= len do
			local c = string.byte(text, p)
			if c == 10 then
				return nil
			elseif
				c == 35 and (p == startPos or string.byte(text, p - 1) == 32 or string.byte(text, p - 1) == 9)
			then
				return nil
			elseif c == 58 then
				local nb = string.byte(text, p + 1)
				if nb == nil or nb == 32 or nb == 9 or nb == 10 then
					return p
				end
			end
			p += 1
		end
		return nil
	end

	local function parseBlockPlainOnLine(): string
		local start = pos
		local lastNonSpace = pos - 1
		while pos <= len do
			local b = string.byte(text, pos)
			if b == 10 then
				break
			elseif
				b == 35
				and (pos == start or string.byte(text, pos - 1) == 32 or string.byte(text, pos - 1) == 9)
			then
				break
			elseif b == 32 or b == 9 then
				pos += 1
			else
				pos += 1
				lastNonSpace = pos - 1
			end
		end
		local raw = string.sub(text, start, lastNonSpace)
		skipRestOfLine()
		return raw
	end

	local parseBlockNode: (indent: number, allowInlineMap: boolean) -> luaLiteral.Value

	local function parseBlockValueAfterIndicator(
		parentIndent: number,
		isMappingValue: boolean
	): luaLiteral.Value
		skipSpaces()
		local b = string.byte(text, pos)
		if pos > len or b == 10 or b == 35 then
			if b == 35 or b == 10 then
				skipRestOfLine()
			end
			local nextPos, nextIndent = peekNextLine(pos)
			if nextIndent < 0 then
				return luaLiteral.nilValue()
			end
			local isSeq = string.byte(text, nextPos) == 45
				and (
					string.byte(text, nextPos + 1) == 32
					or string.byte(text, nextPos + 1) == 9
					or string.byte(text, nextPos + 1) == 10
					or nextPos + 1 > len
				)
			-- Block sequence under a mapping key may share the key's indent; mappings must be strictly deeper.
			if nextIndent > parentIndent or (isMappingValue and isSeq and nextIndent == parentIndent) then
				pos = nextPos
				return parseBlockNode(nextIndent, false)
			end
			return luaLiteral.nilValue()
		end

		if b == 42 then -- '*'
			fail("Rojo cannot convert YAML aliases to Luau")
		elseif b == 38 then -- '&' anchor
			pos += 1
			while pos <= len do
				local ab = string.byte(text, pos)
				if ab == 32 or ab == 9 or ab == 10 then
					break
				end
				pos += 1
			end
			return parseBlockValueAfterIndicator(parentIndent, isMappingValue)
		elseif b == 124 or b == 62 then -- '|' or '>'
			return luaLiteral.string(parseBlockScalar(parentIndent))
		elseif b == 91 then
			local arr = parseFlowArray()
			skipRestOfLine()
			return arr
		elseif b == 123 then
			local tbl = parseFlowMap()
			skipRestOfLine()
			return tbl
		elseif b == 34 then
			local s = parseDoubleQuoted()
			skipRestOfLine()
			return luaLiteral.string(s)
		elseif b == 39 then
			local s = parseSingleQuoted()
			skipRestOfLine()
			return luaLiteral.string(s)
		end

		if not isMappingValue and findMappingColonOnLine(pos) ~= nil then
			local itemCol = lineCol(pos)
			return parseBlockNode(itemCol, true)
		end

		return resolvePlainScalar(parseBlockPlainOnLine(), fail)
	end

	local function parseBlockSequence(seqIndent: number): luaLiteral.Value
		local items: { luaLiteral.Value } = {}
		while true do
			pos += 1 -- consume '-'
			table.insert(items, parseBlockValueAfterIndicator(seqIndent, false))
			local nextPos, nextIndent = peekNextLine(pos)
			if nextIndent ~= seqIndent then
				break
			end
			local isDash = string.byte(text, nextPos) == 45
				and (
					string.byte(text, nextPos + 1) == 32
					or string.byte(text, nextPos + 1) == 9
					or string.byte(text, nextPos + 1) == 10
					or nextPos + 1 > len
				)
			if not isDash then
				break
			end
			pos = nextPos
		end
		return luaLiteral.array(items)
	end

	local function parseBlockMapping(mapIndent: number): luaLiteral.Value
		local entries: { luaLiteral.TableEntry } = {}
		while true do
			local key: luaLiteral.Value
			local b = string.byte(text, pos)
			if b == 34 then
				key = luaLiteral.string(parseDoubleQuoted())
				skipSpaces()
				if string.byte(text, pos) ~= 58 then
					fail("expected ':' after quoted mapping key")
				end
				pos += 1
			elseif b == 39 then
				key = luaLiteral.string(parseSingleQuoted())
				skipSpaces()
				if string.byte(text, pos) ~= 58 then
					fail("expected ':' after quoted mapping key")
				end
				pos += 1
			else
				local colon = findMappingColonOnLine(pos)
				if not colon then
					return fail("expected ':' in YAML mapping")
				end
				local rawKey = string.match(string.sub(text, pos, colon - 1), "^(.-)[ \t]*$") or ""
				key = resolvePlainScalar(rawKey, fail)
				pos = colon + 1
			end

			local val = parseBlockValueAfterIndicator(mapIndent, true)
			local replaced = false
			for _, existing in entries do
				if isSameValue(existing.key, key) then
					existing.value = val
					replaced = true
					break
				end
			end
			if not replaced then
				table.insert(entries, { key = key, value = val })
			end

			local nextPos, nextIndent = peekNextLine(pos)
			if nextIndent ~= mapIndent or findMappingColonOnLine(nextPos) == nil then
				break
			end
			pos = nextPos
		end
		return luaLiteral.table(entries)
	end

	parseBlockNode = function(indent: number, allowInlineMap: boolean): luaLiteral.Value
		local b = string.byte(text, pos)
		if b == 45 then
			local nb = string.byte(text, pos + 1)
			if nb == nil or nb == 32 or nb == 9 or nb == 10 then
				return parseBlockSequence(indent)
			end
		end
		if findMappingColonOnLine(pos) ~= nil then
			return parseBlockMapping(indent)
		end
		if allowInlineMap then
			-- Already checked above; fall through to scalar.
		end
		if b == 91 then
			local arr = parseFlowArray()
			skipRestOfLine()
			return arr
		elseif b == 123 then
			local tbl = parseFlowMap()
			skipRestOfLine()
			return tbl
		elseif b == 34 then
			local s = parseDoubleQuoted()
			skipRestOfLine()
			return luaLiteral.string(s)
		elseif b == 39 then
			local s = parseSingleQuoted()
			skipRestOfLine()
			return luaLiteral.string(s)
		elseif b == 124 or b == 62 then
			return luaLiteral.string(parseBlockScalar(indent))
		elseif b == 42 then
			fail("Rojo cannot convert YAML aliases to Luau")
		end
		return resolvePlainScalar(parseBlockPlainOnLine(), fail)
	end

	skipBlankAndComments()
	if pos > len then
		fail("all YAML documents must contain a document")
	end

	if isDocStart(text, pos) then
		pos += 3
		skipRestOfLine()
		skipBlankAndComments()
	end

	local rootValue: luaLiteral.Value
	if pos > len or isDocEnd(text, pos) then
		rootValue = luaLiteral.nilValue()
	elseif isDocStart(text, pos) then
		fail("Rojo does not currently support multiple documents in a YAML file")
	else
		local nextPos, nextIndent = peekNextLine(pos)
		if nextIndent < 0 then
			rootValue = luaLiteral.nilValue()
		else
			pos = nextPos
			rootValue = parseBlockNode(nextIndent, false)
		end
	end

	skipBlankAndComments()
	if pos <= len and isDocEnd(text, pos) then
		pos += 3
		skipRestOfLine()
		skipBlankAndComments()
	end
	if pos <= len then
		if isDocStart(text, pos) then
			fail("Rojo does not currently support multiple documents in a YAML file")
		end
		fail("Rojo does not currently support multiple documents in a YAML file")
	end

	return rootValue
end

function yamlMiddleware.snapshot(context: common.Context, filePath: string, name: string): common.Snapshot?
	local result = common.new(name, "ModuleScript", { filePath })
	if not context.sourcemapOnly then
		local contents = fs.readFile(filePath)
		local label = pathLib.display(filePath)
		local parsed = parseYaml(contents, label)
		result.properties.Source = luaLiteral.formatReturn(parsed)
	end
	common.applyAdjacentMeta(context, result, filePath, name)
	return result
end

return yamlMiddleware
