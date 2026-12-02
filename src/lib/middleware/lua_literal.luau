--!strict
-- Formats a Luau literal AST the exact way Rojo 7.7.1 does (src/lua_ast.rs).

local luaLiteral = {}

export type TableEntry = { key: Value, value: Value }

export type Value =
	| { kind: "nil" }
	| { kind: "bool", value: boolean }
	| { kind: "number", value: number }
	| { kind: "string", value: string }
	| { kind: "array", items: { Value } }
	| { kind: "table", entries: { TableEntry } }

local KEYWORDS: { [string]: boolean } = {
	["and"] = true,
	["break"] = true,
	["do"] = true,
	["else"] = true,
	["elseif"] = true,
	["end"] = true,
	["false"] = true,
	["for"] = true,
	["function"] = true,
	["if"] = true,
	["in"] = true,
	["local"] = true,
	["nil"] = true,
	["not"] = true,
	["or"] = true,
	["repeat"] = true,
	["return"] = true,
	["then"] = true,
	["true"] = true,
	["until"] = true,
	["while"] = true,
}

local STRING_ESCAPES: { [string]: string } = {
	['"'] = '\\"',
	["\r"] = "\\r",
	["\n"] = "\\n",
	["\t"] = "\\t",
	["\\"] = "\\\\",
}

function luaLiteral.nilValue(): Value
	return { kind = "nil" }
end

function luaLiteral.bool(value: boolean): Value
	return { kind = "bool", value = value }
end

function luaLiteral.number(value: number): Value
	return { kind = "number", value = value }
end

function luaLiteral.string(value: string): Value
	return { kind = "string", value = value }
end

function luaLiteral.array(items: { Value }): Value
	return { kind = "array", items = items }
end

function luaLiteral.table(entries: { TableEntry }): Value
	return { kind = "table", entries = entries }
end

function luaLiteral.sortEntries(entries: { TableEntry })
	table.sort(entries, function(a, b)
		local ka = (a.key :: any).value :: string
		local kb = (b.key :: any).value :: string
		return ka < kb
	end)
end

function luaLiteral.isValidIdent(value: string): boolean
	if KEYWORDS[value] then
		return false
	end
	return string.match(value, "^[A-Za-z_][A-Za-z0-9_]*$") ~= nil
end

function luaLiteral.escapeString(value: string): string
	return (string.gsub(value, '["\\\r\n\t]', STRING_ESCAPES))
end

-- Matches Rust's f64::Display formatting in lua_ast.rs (fixed-point decimal, never scientific notation).
function luaLiteral.formatNumber(value: number): string
	if value ~= value then
		return "0/0"
	elseif value == math.huge then
		return "math.huge"
	elseif value == -math.huge then
		return "-math.huge"
	end

	local raw = tostring(value)
	local sign, intPart, fracPart, expStr = string.match(raw, "^(-?)(%d+)%.?(%d*)[eE]([+-]?%d+)$")
	if not sign then
		return raw
	end
	local exp = tonumber(expStr) :: number
	local digits = intPart :: string .. (fracPart :: string)
	local decPos = #(intPart :: string) + exp
	if decPos <= 0 then
		return `{sign}0.{string.rep("0", -decPos)}{digits}`
	elseif decPos >= #digits then
		return `{sign}{digits}{string.rep("0", decPos - #digits)}`
	end
	return `{sign}{string.sub(digits, 1, decPos)}.{string.sub(digits, decPos + 1)}`
end

type Stream = {
	indentLevel: number,
	isStartOfLine: boolean,
	chunks: { string },
}

local function writeStr(stream: Stream, value: string)
	local start = 1
	while true do
		local nl = string.find(value, "\n", start, true)
		local segment = if nl then string.sub(value, start, nl - 1) else string.sub(value, start)
		if #segment > 0 then
			if stream.isStartOfLine then
				stream.isStartOfLine = false
				if stream.indentLevel > 0 then
					table.insert(stream.chunks, string.rep("\t", stream.indentLevel))
				end
			end
			table.insert(stream.chunks, segment)
		end
		if not nl then
			break
		end
		stream.isStartOfLine = true
		table.insert(stream.chunks, "\n")
		start = nl + 1
	end
end

local formatExpr: (stream: Stream, value: Value) -> ()

local function formatTableKey(stream: Stream, key: Value)
	if key.kind == "nil" then
		error("nil cannot be a table key", 0)
	elseif key.kind == "string" then
		if luaLiteral.isValidIdent(key.value) then
			writeStr(stream, key.value)
		else
			writeStr(stream, `["{luaLiteral.escapeString(key.value)}"]`)
		end
	else
		writeStr(stream, "[")
		formatExpr(stream, key)
		writeStr(stream, "]")
	end
end

formatExpr = function(stream: Stream, value: Value)
	if value.kind == "nil" then
		writeStr(stream, "nil")
	elseif value.kind == "bool" then
		writeStr(stream, if value.value then "true" else "false")
	elseif value.kind == "number" then
		writeStr(stream, luaLiteral.formatNumber(value.value))
	elseif value.kind == "string" then
		writeStr(stream, `"{luaLiteral.escapeString(value.value)}"`)
	elseif value.kind == "array" then
		writeStr(stream, "{")
		local count = #value.items
		for index, item in value.items do
			formatExpr(stream, item)
			if index < count then
				writeStr(stream, ", ")
			end
		end
		writeStr(stream, "}")
	elseif value.kind == "table" then
		writeStr(stream, "{\n")
		stream.indentLevel += 1
		for _, entry in value.entries do
			formatTableKey(stream, entry.key)
			writeStr(stream, " = ")
			formatExpr(stream, entry.value)
			writeStr(stream, ",\n")
		end
		stream.indentLevel -= 1
		writeStr(stream, "}")
	end
end

function luaLiteral.formatExpression(value: Value): string
	local stream: Stream = {
		indentLevel = 0,
		isStartOfLine = true,
		chunks = {},
	}
	formatExpr(stream, value)
	return table.concat(stream.chunks)
end

function luaLiteral.formatReturn(value: Value): string
	local stream: Stream = {
		indentLevel = 0,
		isStartOfLine = true,
		chunks = {},
	}
	writeStr(stream, "return ")
	formatExpr(stream, value)
	return table.concat(stream.chunks)
end

return luaLiteral
