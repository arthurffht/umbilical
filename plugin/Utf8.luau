--!strict
-- Replaces invalid UTF-8 byte sequences with U+FFFD so HttpService:JSONEncode never throws or stalls queues.

local Utf8 = {}

local REPLACEMENT = "\239\191\189"

function Utf8.sanitize(text: string): string
	if utf8.len(text) ~= nil then
		return text
	end
	local out: { string } = {}
	local i = 1
	local len = #text
	while i <= len do
		local okLen, badPos = utf8.len(text, i)
		if okLen ~= nil then
			table.insert(out, string.sub(text, i))
			break
		end
		local pos = badPos :: number
		if pos > i then
			table.insert(out, string.sub(text, i, pos - 1))
		end
		table.insert(out, REPLACEMENT)
		i = pos + 1
	end
	return table.concat(out)
end

return Utf8
