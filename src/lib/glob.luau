--!strict
-- Glob matching with the semantics of the `globset` crate Rojo uses for `globIgnorePaths` and `syncRules`: `*` also
-- matches `/`, `**/` matches zero or more folders, `?` one character, `[a-z]`/`[!a]` classes, `{a,b}` alternatives,
-- `\` escapes. Paths are matched with forward slashes.

local glob = {}

export type Glob = {
	pattern: string,
	negated: boolean,
	fastKind: string?,
	fastLit: string?,
	tailLit: string?,
}

local function scanClassEnd(pattern: string, gi: number): number
	local i = gi + 1
	local firstChar = string.sub(pattern, i, i)
	if firstChar == "!" or firstChar == "^" then
		i += 1
	end
	local first = true
	while i <= #pattern do
		local c = string.sub(pattern, i, i)
		if c == "]" and not first then
			return i
		end
		first = false
		if c == "\\" then
			i += 2
		else
			i += 1
		end
	end
	error(`invalid glob '{pattern}': unclosed '['`, 0)
end

local function validate(pattern: string)
	local braceDepth = 0
	local i = 1
	while i <= #pattern do
		local c = string.sub(pattern, i, i)
		if c == "\\" then
			if i == #pattern then
				error(`invalid glob '{pattern}': trailing '\\'`, 0)
			end
			i += 2
		elseif c == "[" then
			i = scanClassEnd(pattern, i) + 1
		elseif c == "{" then
			braceDepth += 1
			i += 1
		elseif c == "}" then
			if braceDepth == 0 then
				error(`invalid glob '{pattern}': unopened '{"}"}'`, 0)
			end
			braceDepth -= 1
			i += 1
		else
			i += 1
		end
	end
	if braceDepth > 0 then
		error(`invalid glob '{pattern}': unclosed '{"{"}'`, 0)
	end
end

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
		local low = c
		local nextIdx = i + 1
		if c == "\\" then
			nextIdx = i + 2
			low = string.sub(pattern, i + 1, i + 1)
		end
		if
			string.sub(pattern, nextIdx, nextIdx) == "-"
			and string.sub(pattern, nextIdx + 1, nextIdx + 1) ~= "]"
		then
			local high = string.sub(pattern, nextIdx + 1, nextIdx + 1)
			local afterRange = nextIdx + 2
			if high == "\\" then
				high = string.sub(pattern, nextIdx + 2, nextIdx + 2)
				afterRange = nextIdx + 3
			end
			if char >= low and char <= high then
				found = true
			end
			i = afterRange
		else
			if char == low then
				found = true
			end
			i = nextIdx
		end
	end
	if i > #pattern then
		error(`invalid glob '{pattern}': unclosed '['`, 0)
	end
	return found ~= negate, i + 1
end

local function closingBrace(pattern: string, gi: number): number
	local depth = 0
	local i = gi
	while i <= #pattern do
		local c = string.sub(pattern, i, i)
		if c == "\\" then
			i += 2
			continue
		elseif c == "[" then
			i = scanClassEnd(pattern, i) + 1
			continue
		elseif c == "{" then
			depth += 1
		elseif c == "}" then
			depth -= 1
			if depth == 0 then
				return i
			end
		end
		i += 1
	end
	error(`invalid glob '{pattern}': unclosed '{"{"}'`, 0)
end

local function splitAlternatives(body: string): { string }
	local out: { string } = {}
	local depth = 0
	local start = 1
	local i = 1
	while i <= #body do
		local c = string.sub(body, i, i)
		if c == "\\" then
			i += 2
			continue
		elseif c == "[" then
			i = scanClassEnd(body, i) + 1
			continue
		elseif c == "{" then
			depth += 1
		elseif c == "}" then
			depth -= 1
		elseif c == "," and depth == 0 then
			table.insert(out, string.sub(body, start, i - 1))
			start = i + 1
		end
		i += 1
	end
	table.insert(out, string.sub(body, start))
	return out
end

local function matchAt(pattern: string, gi: number, text: string, si: number, atBoundary: boolean): boolean
	local patLen = #pattern
	local textLen = #text
	while gi <= patLen do
		local c = string.byte(pattern, gi)
		if c == 42 then -- '*'
			if atBoundary and string.sub(pattern, gi, gi + 2) == "**/" then
				-- Zero folders, or any prefix that ends with a slash.
				if matchAt(pattern, gi + 3, text, si, true) then
					return true
				end
				for k = si, textLen do
					if string.byte(text, k) == 47 and matchAt(pattern, gi + 3, text, k + 1, true) then
						return true
					end
				end
				return false
			end
			while gi <= patLen and string.byte(pattern, gi) == 42 do
				gi += 1
			end
			if gi > patLen then
				return true
			end
			for k = si, textLen + 1 do
				if matchAt(pattern, gi, text, k, false) then
					return true
				end
			end
			return false
		elseif c == 63 then -- '?'
			if si > textLen then
				return false
			end
			gi += 1
			si += 1
			atBoundary = false
		elseif c == 91 then -- '['
			if si > textLen then
				return false
			end
			local ok, nextGi = matchClass(pattern, gi, string.sub(text, si, si))
			if not ok then
				return false
			end
			gi = nextGi
			si += 1
			atBoundary = false
		elseif c == 123 then -- '{'
			local close = closingBrace(pattern, gi)
			local rest = string.sub(pattern, close + 1)
			local body = string.sub(pattern, gi + 1, close - 1)
			for _, alternative in splitAlternatives(body) do
				if matchAt(alternative .. rest, 1, text, si, atBoundary) then
					return true
				end
			end
			return false
		else
			if c == 92 then -- '\'
				gi += 1
				c = string.byte(pattern, gi)
			end
			if si > textLen or string.byte(text, si) ~= c then
				return false
			end
			atBoundary = c == 47
			gi += 1
			si += 1
		end
	end
	return si > textLen
end

local function endsWith(text: string, suffix: string): boolean
	local n = #suffix
	return n == 0 or (#text >= n and string.sub(text, -n) == suffix)
end

local function compileGlob(pattern: string, negated: boolean): Glob
	local g: Glob = { pattern = pattern, negated = negated }
	if not string.find(pattern, "[*?%[{\\]") then
		if not string.find(pattern, "*", 1, true) then
			g.fastKind = "exact"
			g.fastLit = pattern
			return g
		elseif string.sub(pattern, 1, 4) == "**/*" then
			local rest = string.sub(pattern, 5)
			while string.sub(rest, 1, 1) == "*" do
				rest = string.sub(rest, 2)
			end
			if not string.find(rest, "*", 1, true) then
				g.fastKind = "endsWith"
				g.fastLit = rest
				return g
			end
		elseif string.sub(pattern, 1, 3) == "**/" then
			local rest = string.sub(pattern, 4)
			if not string.find(rest, "*", 1, true) then
				g.fastKind = "segmentOrRoot"
				g.fastLit = rest
				return g
			end
		elseif string.sub(pattern, 1, 1) == "*" then
			local rest = string.sub(pattern, 2)
			while string.sub(rest, 1, 1) == "*" do
				rest = string.sub(rest, 2)
			end
			if not string.find(rest, "*", 1, true) then
				g.fastKind = "endsWith"
				g.fastLit = rest
				return g
			end
		elseif string.sub(pattern, -3) == "/**" or string.sub(pattern, -2) == "/*" then
			local head = string.gsub(pattern, "/%*+$", "/")
			if not string.find(head, "*", 1, true) then
				g.fastKind = "startsWith"
				g.fastLit = head
				return g
			end
		end
	end
	local tail = string.match(pattern, "([^%*%?%[%]{}\\]+)$")
	if tail and #tail > 0 then
		g.tailLit = tail
	end
	return g
end

-- Plain glob without `!` negation (used by `syncRules`).
function glob.plain(pattern: string): Glob
	validate(pattern)
	return compileGlob(pattern, false)
end

-- `!pattern` negates (gitignore style); `\!` matches a literal `!` (used by `globIgnorePaths`).
function glob.new(pattern: string): Glob
	if string.sub(pattern, 1, 1) == "!" then
		local inner = string.sub(pattern, 2)
		validate(inner)
		return compileGlob(inner, true)
	elseif string.sub(pattern, 1, 2) == "\\!" then
		local inner = string.sub(pattern, 2)
		validate(inner)
		return compileGlob(inner, false)
	end
	validate(pattern)
	return compileGlob(pattern, false)
end

function glob.matches(compiled: Glob, text: string): boolean
	local fk = compiled.fastKind
	if fk == "exact" then
		return text == (compiled.fastLit :: string)
	elseif fk == "endsWith" then
		return endsWith(text, compiled.fastLit :: string)
	elseif fk == "segmentOrRoot" then
		local lit = compiled.fastLit :: string
		return text == lit or (#text > #lit and string.byte(text, -#lit - 1) == 47 and endsWith(text, lit))
	elseif fk == "startsWith" then
		local lit = compiled.fastLit :: string
		return #text >= #lit and string.sub(text, 1, #lit) == lit
	end
	if compiled.tailLit and not endsWith(text, compiled.tailLit) then
		return false
	end
	return matchAt(compiled.pattern, 1, text, 1, true)
end

return glob
