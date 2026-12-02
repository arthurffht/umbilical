--!strict
-- JSON with comments and trailing commas, as Rojo accepts in project and meta files. Comments and trailing
-- commas are blanked out (newlines kept, so decode errors still point at the right line), then decoded as JSON.

local fs = require("@lune/fs")
local serde = require("@lune/serde")

local pathLib = require("./path")

local jsonc = {}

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

function jsonc.decode(text: string, label: string): any
	local stripped = strip(text)
	local ok, result = pcall(function()
		return serde.decode("json", stripped)
	end)
	if not ok then
		-- The first line only: Lune appends a stack traceback.
		local firstLine = string.match(tostring(result), "^[^\n]*") or ""
		error(`{label}: invalid JSON: {firstLine}`, 0)
	end
	return result
end

function jsonc.readFile(filePath: string): any
	return jsonc.decode(fs.readFile(filePath), pathLib.display(filePath))
end

return jsonc
