--!strict
-- The release layout: asset names, the CHANGELOG.md reader, the notes renderer and the zip check. Pure functions, so
-- tests/unit.luau covers every guard; scripts/package.luau does the file work.

local release = {}

release.REPOSITORY = "https://github.com/arthurffht/umbilical"

-- "windows-x86_64" or "macos-aarch64" (platform.target()).
export type Target = string

export type Section = {
	version: string,
	-- What follows "## [version] - ": a date (YYYY-MM-DD) or "Unreleased".
	date: string,
	-- The paragraph before the first "###", on one line.
	summary: string,
	-- Everything after the summary, unwrapped.
	body: string,
	-- The version of the next section down the file; nil for the first release.
	previous: string?,
}

release.TARGETS = { "windows-x86_64", "macos-aarch64" } :: { Target }

function release.zipName(version: string, target: Target): string
	return `umbilical-{version}-{target}.zip`
end

function release.pluginName(version: string): string
	return `umbilical-studio-plugin-{version}.rbxm`
end

release.SUMS = "SHA256SUMS.txt"

-- Every release asset that SHA256SUMS.txt covers, in the order of the downloads table.
function release.assets(version: string): { string }
	return {
		release.zipName(version, "windows-x86_64"),
		release.zipName(version, "macos-aarch64"),
		release.pluginName(version),
	}
end

function release.executableName(target: Target): string
	return if target == "windows-x86_64" then "umbilical.exe" else "umbilical"
end

-- The files at the top of a release zip. Rokit picks the executable by its name (lib/sources/extraction.rs).
function release.zipEntries(target: Target): { string }
	return { release.executableName(target), "LICENSE", "README.txt" }
end

function release.zipReadme(version: string, target: Target): string
	local lines: { string } = {}
	local function add(...: string)
		for _, line in { ... } do
			table.insert(lines, line)
		end
	end
	add(
		`Umbilical {version} ({target})`,
		"",
		"Umbilical is a sync, build, test and MCP bridge between files, AI agents and Roblox Studio. It reads Rojo",
		"projects.",
		"",
		`Put {release.executableName(target)} on your PATH, install the Roblox Studio plugin, then restart Studio:`,
		"",
		"    umbilical plugin install",
		""
	)
	if target == "macos-aarch64" then
		add(
			"macOS support is EXPERIMENTAL (Apple Silicon only). It is built and tested on GitHub's macOS runners",
			"without Roblox Studio, and has never run on a real Mac with Studio. Please report problems:",
			`{release.REPOSITORY}/issues`,
			"",
			"The executable is not notarized. If macOS blocks a copy downloaded with a browser:",
			"",
			"    xattr -d com.apple.quarantine umbilical",
			""
		)
	end
	add(
		"Documentation, source and issues:",
		release.REPOSITORY,
		"",
		"License: Mozilla Public License 2.0 (see LICENSE).",
		""
	)
	return table.concat(lines, "\n")
end

local function trim(text: string): string
	return (string.gsub(string.gsub(text, "^%s+", ""), "%s+$", ""))
end

-- Joins the hard-wrapped lines of Markdown paragraphs and list items: GitHub renders a release body's newlines as
-- line breaks. Headings, tables, quotes and fenced code keep their lines.
function release.unwrap(text: string): string
	local out: { string } = {}
	local fenced = false
	local open = false -- the last line of `out` is a paragraph or list item that may continue
	for _, line in string.split(text, "\n") do
		local bare = trim(line)
		if string.sub(bare, 1, 3) == "```" then
			fenced = not fenced
			open = false
			table.insert(out, line)
		elseif fenced then
			table.insert(out, line)
		elseif bare == "" or string.match(bare, "^[#|>]") then
			open = false
			table.insert(out, line)
		elseif string.match(bare, "^[-*+] ") or string.match(bare, "^%d+%. ") then
			open = true
			table.insert(out, line)
		elseif open then
			out[#out] ..= " " .. bare
		else
			open = true
			table.insert(out, line)
		end
	end
	return table.concat(out, "\n")
end

type Header = { version: string, date: string, line: number }

local function headers(lines: { string }): { Header }
	local found: { Header } = {}
	for i, line in lines do
		local version, rest = string.match(line, "^## %[([^%]]+)%](.*)$")
		if version then
			local date = string.match(rest :: string, "^%s*%-%s*(.-)%s*$") or ""
			table.insert(found, { version = version, date = date, line = i })
		end
	end
	return found
end

local function lf(text: string): string
	return (string.gsub(text, "\r\n", "\n"))
end

-- The version of the topmost section of a changelog ("Unreleased" alone is not a version).
function release.latestVersion(changelog: string): string?
	for _, header in headers(string.split(lf(changelog), "\n")) do
		if string.match(header.version, "^%d") then
			return header.version
		end
	end
	return nil
end

-- The section of `version`, or a message saying what is wrong with it. With `tagged` (a release is about to be
-- published), the section must carry a date instead of "Unreleased".
function release.section(changelog: string, version: string, tagged: boolean): (Section?, string?)
	local lines = string.split(lf(changelog), "\n")
	local all = headers(lines)
	local index: number? = nil
	for i, header in all do
		if header.version == version then
			if index then
				return nil, `CHANGELOG.md has two sections for {version}`
			end
			index = i
		end
	end
	if not index then
		return nil, `CHANGELOG.md has no section "## [{version}]"`
	end
	local header = all[index]
	local dated = string.match(header.date, "^%d%d%d%d%-%d%d%-%d%d$") ~= nil
	if tagged and not dated then
		return nil,
			`CHANGELOG.md: the section of {version} says "{header.date}"; a tag needs its release date (YYYY-MM-DD)`
	end
	if not dated and header.date ~= "Unreleased" then
		return nil,
			`CHANGELOG.md: the section of {version} needs "- YYYY-MM-DD" or "- Unreleased", got "{header.date}"`
	end

	local next = all[index + 1]
	local last = if next then next.line - 1 else #lines
	local summary: { string } = {}
	local body: { string } = {}
	local inBody = false
	for i = header.line + 1, last do
		local line = lines[i]
		-- Link reference definitions close the file; they belong to no section.
		if string.match(line, "^%[[^%]]+%]:%s") then
			continue
		end
		if not inBody and (string.match(line, "^###") or (#summary > 0 and trim(line) == "")) then
			inBody = true
		end
		if inBody then
			table.insert(body, line)
		elseif trim(line) ~= "" then
			table.insert(summary, trim(line))
		end
	end
	if #summary == 0 then
		return nil,
			`CHANGELOG.md: the section of {version} needs a one-line summary before its first "###" heading`
	end
	local text = trim(table.concat(body, "\n"))
	if text == "" then
		return nil, `CHANGELOG.md: the section of {version} lists no changes`
	end
	return {
		version = version,
		date = header.date :: string,
		summary = table.concat(summary, " "),
		body = release.unwrap(text),
		previous = if next then next.version else nil,
	},
		nil
end

function release.compareLink(version: string, previous: string?): string
	if previous then
		return `[v{previous}...v{version}]({release.REPOSITORY}/compare/v{previous}...v{version})`
	end
	return `[commits up to v{version}]({release.REPOSITORY}/commits/v{version})`
end

-- Fills docs/release-notes.md: `{{name}}` placeholders; HTML comments (notes for the template's editors) are dropped.
function release.render(template: string, section: Section): (string?, string?)
	local values: { [string]: string } = {
		version = section.version,
		summary = section.summary,
		changes = section.body,
		compare = release.compareLink(section.version, section.previous),
		windowsZip = release.zipName(section.version, "windows-x86_64"),
		macosZip = release.zipName(section.version, "macos-aarch64"),
		plugin = release.pluginName(section.version),
		sums = release.SUMS,
	}
	local stripped = trim((string.gsub(lf(template), "<!%-%-.-%-%->", "")))
	local unknown: string? = nil
	local notes = string.gsub(release.unwrap(stripped), "{{(%w+)}}", function(name: string): string
		local value = values[name]
		if value == nil then
			unknown = name
			return ""
		end
		return value
	end)
	if unknown then
		return nil, `docs/release-notes.md: unknown placeholder \{\{{unknown}}}`
	end
	return notes .. "\n", nil
end

local function u16(data: string, at: number): number
	local low, high = string.byte(data, at, at + 1)
	return low + high * 256
end

local function u32(data: string, at: number): number
	return u16(data, at) + u16(data, at + 2) * 65536
end

-- The entry names of a zip archive (read from its central directory), or nil when it is not a zip.
function release.zipList(data: string): { string }?
	local eocd: number? = nil
	for at = #data - 21, math.max(1, #data - 21 - 65535), -1 do
		if string.sub(data, at, at + 3) == "PK\5\6" then
			eocd = at
			break
		end
	end
	if not eocd then
		return nil
	end
	local count = u16(data, eocd + 10)
	local at = u32(data, eocd + 16) + 1
	local names: { string } = {}
	for _ = 1, count do
		if string.sub(data, at, at + 3) ~= "PK\1\2" then
			return nil
		end
		local nameLength = u16(data, at + 28)
		table.insert(names, string.sub(data, at + 46, at + 45 + nameLength))
		at += 46 + nameLength + u16(data, at + 30) + u16(data, at + 32)
	end
	return names
end

-- Nil when the zip holds exactly the release's files, all at the top level.
function release.zipProblem(data: string, target: Target): string?
	local names = release.zipList(data)
	if not names then
		return "not a zip archive"
	end
	local expected = release.zipEntries(target)
	table.sort(names)
	table.sort(expected)
	local got, want = table.concat(names, ", "), table.concat(expected, ", ")
	if got ~= want then
		return `holds {got}; expected {want}`
	end
	return nil
end

return release
