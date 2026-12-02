--!strict
-- Glob matching with the semantics of the `globset` crate Rojo uses for `globIgnorePaths`: `*` also matches
-- `/`, `**/` matches zero or more folders, `?` one character, `[a-z]`/`[!a]` classes, `{a,b}` alternatives,
-- `\` escapes. Paths are matched with forward slashes.

local glob = {}

export type Glob = {
	pattern: string,
	negated: boolean,
}

local function matchClass(pattern: string, gi: number, char: string): (boolean, number)
	local i = gi + 1
	local negate = false
	local c = string.sub(pattern, i, i)
	if c == "!" or c == "^" then
		negate = true
		i += 1
	end
	local found = false
	local first = true
	while i <= #pattern do
		c = string.sub(pattern, i, i)
		if c == "]" and not first then
			break
		end
		first = false
		if string.sub(pattern, i + 1, i + 1) == "-" and string.sub(pattern, i + 2, i + 2) ~= "]" then
			local high = string.sub(pattern, i + 2, i + 2)
			if char >= c and char <= high then
				found = true
			end
			i += 3
		else
			if char == c then
				found = true
			end
			i += 1
		end
	end
	if i > #pattern then
		error(`invalid glob '{pattern}': unclosed '['`, 0)
	end
	return found ~= negate, i + 1
end

local function closingBrace(pattern: string, gi: number): number
	local depth = 0
	for i = gi, #pattern do
		local c = string.sub(pattern, i, i)
		if c == "{" then
			depth += 1
		elseif c == "}" then
			depth -= 1
			if depth == 0 then
				return i
			end
		end
	end
	error(`invalid glob '{pattern}': unclosed '{"{"}'`, 0)
end

local function matchAt(pattern: string, gi: number, text: string, si: number): boolean
	while gi <= #pattern do
		local c = string.sub(pattern, gi, gi)
		if
			c == "*"
			and string.sub(pattern, gi, gi + 2) == "**/"
			and (gi == 1 or string.sub(pattern, gi - 1, gi - 1) == "/")
		then
			-- Zero folders, or any prefix that ends with a slash.
			if matchAt(pattern, gi + 3, text, si) then
				return true
			end
			for k = si, #text do
				if string.sub(text, k, k) == "/" and matchAt(pattern, gi + 3, text, k + 1) then
					return true
				end
			end
			return false
		elseif c == "*" then
			while string.sub(pattern, gi, gi) == "*" do
				gi += 1
			end
			for k = si, #text + 1 do
				if matchAt(pattern, gi, text, k) then
					return true
				end
			end
			return false
		elseif c == "?" then
			if si > #text then
				return false
			end
			gi += 1
			si += 1
		elseif c == "[" then
			if si > #text then
				return false
			end
			local ok, nextGi = matchClass(pattern, gi, string.sub(text, si, si))
			if not ok then
				return false
			end
			gi = nextGi
			si += 1
		elseif c == "{" then
			local close = closingBrace(pattern, gi)
			local rest = string.sub(pattern, close + 1)
			local body = string.sub(pattern, gi + 1, close - 1)
			for alternative in string.gmatch(body .. ",", "([^,]*),") do
				if matchAt(alternative .. rest, 1, text, si) then
					return true
				end
			end
			return false
		else
			if c == "\\" then
				gi += 1
				c = string.sub(pattern, gi, gi)
			end
			if string.sub(text, si, si) ~= c then
				return false
			end
			gi += 1
			si += 1
		end
	end
	return si > #text
end

-- `!pattern` negates (gitignore style); `\!` matches a literal `!`.
function glob.new(pattern: string): Glob
	if string.sub(pattern, 1, 1) == "!" then
		return { pattern = string.sub(pattern, 2), negated = true }
	elseif string.sub(pattern, 1, 2) == "\\!" then
		return { pattern = string.sub(pattern, 2), negated = false }
	end
	return { pattern = pattern, negated = false }
end

function glob.matches(compiled: Glob, text: string): boolean
	return matchAt(compiled.pattern, 1, text, 1)
end

return glob
