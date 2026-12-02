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

function path.join(base: string, relative: string): string
	if path.isAbsolute(relative) then
		return path.normalize(relative)
	end
	return path.normalize(base .. "/" .. relative)
end

function path.absolute(value: string): string
	return path.join(process.cwd, value)
end

function path.fileName(value: string): string
	return string.match(value, "([^/]*)$") or value
end

function path.parent(value: string): string
	local parent = string.match(value, "^(.*)/[^/]*$")
	if parent == nil then
		return "."
	elseif parent == "" then
		return "/"
	elseif string.match(parent, "^%a:$") then
		return parent .. "/"
	elseif string.sub(parent, 1, 2) == "//" then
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
	if target == base then
		return ""
	end
	local prefix = if string.sub(base, -1) == "/" then base else base .. "/"
	if string.sub(target, 1, #prefix) == prefix then
		return string.sub(target, #prefix + 1)
	end
	return nil
end

-- How a path is shown in messages: relative to the current directory when inside it.
function path.display(value: string): string
	local inside = path.stripPrefix(value, path.normalize(process.cwd))
	return if inside and inside ~= "" then inside else value
end

return path
