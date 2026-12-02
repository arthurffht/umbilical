--!strict
-- Path helpers. Every path inside Umbilical is absolute and uses forward slashes ("C:/a/b"); `\` only
-- appears in what the user typed.

local process = require("@lune/process")

local path = {}

function path.isAbsolute(value: string): boolean
	return string.find(value, "^%a:[/\\]") ~= nil or string.find(value, "^[/\\]") ~= nil
end

local function uncPrefix(slashed: string): (string, string)
	local uncTag, uncServer, uncShare, uncTail =
		string.match(slashed, "^//%?/([Uu][Nn][Cc])/([^/]+)/([^/]+)(.*)$")
	if uncTag and uncServer and uncShare and uncTail then
		return `//?/{uncTag}/{uncServer}/{uncShare}/`, uncTail
	end
	local server, share, tail = string.match(slashed, "^//([^/]+)/([^/]+)(.*)$")
	if server and share and tail then
		return `//{server}/{share}/`, tail
	end
	local host, hostTail = string.match(slashed, "^//([^/]+)(.*)$")
	if host and hostTail then
		return `//{host}/`, hostTail
	end
	return "/", string.sub(slashed, 2)
end

-- Slashes forward, `.` and `..` resolved, no trailing slash (except a drive/UNC root, "C:/" or "//server/share/").
function path.normalize(value: string): string
	local slashed = string.gsub(value, "\\", "/")
	local prefix = ""
	local rest = slashed
	local drive = string.match(slashed, "^(%a:)/")
	if drive then
		prefix = string.upper(string.sub(drive, 1, 1)) .. ":/"
		rest = string.sub(slashed, 4)
	elseif string.sub(slashed, 1, 1) == "/" then
		if string.sub(slashed, 2, 2) == "/" and string.sub(slashed, 3, 3) ~= "/" then
			prefix, rest = uncPrefix(slashed)
		else
			prefix = "/"
			rest = string.sub(slashed, 2)
		end
	end
	local parts: { string } = {}
	for part in string.gmatch(rest, "[^/]+") do
		if part == "." then
			continue
		elseif part == ".." and #parts > 0 and parts[#parts] ~= ".." then
			table.remove(parts)
		elseif part == ".." and prefix ~= "" then
			continue -- above the root: stays at the root
		else
			table.insert(parts, part)
		end
	end
	local joined = prefix .. table.concat(parts, "/")
	return if joined == "" then "." else joined
end

local function isNormalizedClean(value: string): boolean
	local len = #value
	if len == 0 then
		return false
	end
	if string.byte(value, 2) == 58 then -- ':'
		local d = string.byte(value, 1)
		if d < 65 or d > 90 then -- must be uppercase A-Z
			return false
		end
		if len == 3 then
			return string.byte(value, 3) == 47
		end
	end
	if len > 1 and string.byte(value, len) == 47 then
		return false
	end
	if
		string.find(value, "\\", 1, true)
		or string.find(value, "//", 1, true)
		or string.find(value, "/.", 1, true)
	then
		return false
	end
	return true
end

function path.joinChild(normalizedBase: string, childName: string): string
	if string.byte(normalizedBase, #normalizedBase) == 47 then
		return normalizedBase .. childName
	end
	return normalizedBase .. "/" .. childName
end

function path.join(base: string, relative: string): string
	if path.isAbsolute(relative) then
		return path.normalize(relative)
	end
	if
		relative ~= ""
		and relative ~= "."
		and relative ~= ".."
		and string.byte(relative, 1) ~= 47
		and string.byte(relative, #relative) ~= 47
		and not string.find(relative, "\\", 1, true)
		and not string.find(relative, "//", 1, true)
		and not string.find(relative, "./", 1, true)
		and not string.find(relative, "/.", 1, true)
		and not string.find(relative, ":", 1, true)
		and isNormalizedClean(base)
	then
		if string.byte(base, #base) == 47 then
			return base .. relative
		end
		return base .. "/" .. relative
	end
	return path.normalize(base .. "/" .. relative)
end

function path.absolute(value: string): string
	return path.join(process.cwd, value)
end

function path.fileName(value: string): string
	for i = #value, 1, -1 do
		if string.byte(value, i) == 47 then
			return string.sub(value, i + 1)
		end
	end
	return value
end

function path.parent(value: string): string
	local slash: number? = nil
	for i = #value, 1, -1 do
		if string.byte(value, i) == 47 then
			slash = i
			break
		end
	end
	if not slash then
		return "."
	elseif slash == 1 then
		return "/"
	elseif slash == 3 and string.byte(value, 2) == 58 then
		local d = string.byte(value, 1)
		if (d >= 65 and d <= 90) or (d >= 97 and d <= 122) then
			return string.sub(value, 1, 3)
		end
	end
	local parent = string.sub(value, 1, slash - 1)
	if string.byte(value, 2) == 47 and string.byte(value, 1) == 47 then
		-- A UNC path never goes above its root ("//server/share/").
		local root = uncPrefix(value)
		if #parent < #root then
			return root
		end
	end
	return parent
end

local function segments(value: string): { string }
	local out: { string } = {}
	for part in string.gmatch(value, "[^/]+") do
		table.insert(out, part)
	end
	return out
end

-- `target` relative to `base` (both absolute and normalized), like Rust's `pathdiff::diff_paths`.
function path.relative(target: string, base: string): string
	local inside = path.stripPrefix(target, base)
	if inside ~= nil then
		return if inside == "" then "." else inside
	end
	local targetParts = segments(target)
	local baseParts = segments(base)
	local common = 0
	while
		common < #targetParts
		and common < #baseParts
		and targetParts[common + 1] == baseParts[common + 1]
	do
		common += 1
	end
	if common == 0 then
		return target -- different drives
	end
	local out: { string } = {}
	for _ = common + 1, #baseParts do
		table.insert(out, "..")
	end
	for i = common + 1, #targetParts do
		table.insert(out, targetParts[i])
	end
	return if #out == 0 then "." else table.concat(out, "/")
end

-- `target` relative to `base` when it is inside it, otherwise nil.
function path.stripPrefix(target: string, base: string): string?
	local baseLen = #base
	local targetLen = #target
	if targetLen < baseLen then
		return nil
	elseif targetLen == baseLen then
		return if target == base then "" else nil
	end
	if string.byte(base, baseLen) == 47 then
		if string.sub(target, 1, baseLen) == base then
			return string.sub(target, baseLen + 1)
		end
		return nil
	end
	if string.byte(target, baseLen + 1) == 47 and string.sub(target, 1, baseLen) == base then
		return string.sub(target, baseLen + 2)
	end
	return nil
end

local cachedRawCwd: string? = nil
local cachedNormCwd = ""

-- How a path is shown in messages: relative to the current directory when inside it.
function path.display(value: string): string
	if cachedRawCwd ~= process.cwd then
		cachedRawCwd = process.cwd
		cachedNormCwd = path.normalize(process.cwd)
	end
	local inside = path.stripPrefix(value, cachedNormCwd)
	return if inside and inside ~= "" then inside else value
end

return path
