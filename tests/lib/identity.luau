--!strict
-- Checks that an Umbilical executable carries its own name and icon: the resources of a Windows .exe, or the app
-- bundle around the macOS helper.

local fs = require("@lune/fs")
local process = require("@lune/process")

local pathLib = require("../../src/lib/path")
local peResources = require("./pe_resources")

local identity = {}

export type Check = (name: string, ok: boolean, detail: string?) -> ()

function identity.version(): string
	local version: string? = string.match(fs.readFile("src/main.luau"), 'local VERSION = "([^"]+)"')
	return version or error("no VERSION in src/main.luau", 0)
end

-- The images of the committed .ico, by size.
local function icoImages(): { [number]: string }
	local bytes = fs.readFile("assets/generated/umbilical.ico")
	local images: { [number]: string } = {}
	local count = string.unpack("<I2", bytes, 5)
	for index = 0, count - 1 do
		local side, _, _, _, _, _, length, offset = string.unpack("<BBBBI2I2I4I4", bytes, 7 + index * 16)
		images[if side == 0 then 256 else side] = string.sub(bytes, offset + 1, offset + length)
	end
	return images
end

-- A Windows executable: the icon group holds exactly the images of umbilical.ico, and the version resource names
-- Umbilical and the current version.
function identity.windows(check: Check, label: string, path: string, originalFilename: string)
	local ok, result = pcall(peResources.read, path)
	check(`{label}: readable resources`, ok, tostring(result))
	if not ok then
		return
	end
	local resources = result :: peResources.ParsedResources

	local expected = icoImages()
	local found: { [number]: string } = {}
	local group: { peResources.IconEntry } = resources.iconGroups[1] or {}
	for _, entry in group do
		found[entry.width] = entry.data
	end
	check(`{label}: icon group with a 256 px image`, found[256] ~= nil)
	local differing: { string } = {}
	for size, image in expected do
		if found[size] ~= image then
			table.insert(differing, tostring(size))
		end
	end
	check(
		`{label}: icon is assets/generated/umbilical.ico`,
		expected[256] ~= nil and #differing == 0,
		`sizes missing or different: {table.concat(differing, ", ")}`
	)

	local version = identity.version()
	local strings: { [string]: string } = {
		ProductName = "Umbilical",
		FileDescription = "Umbilical",
		FileVersion = version,
		ProductVersion = version,
		OriginalFilename = originalFilename,
	}
	for key, value in strings do
		local actual = resources.versionStrings[key]
		check(`{label}: {key} is {value}`, actual == value, `got {tostring(actual)}`)
	end
	local numeric = `{version}.0`
	check(
		`{label}: numeric file and product version {numeric}`,
		resources.fileVersion == numeric and resources.productVersion == numeric,
		`got {tostring(resources.fileVersion)} and {tostring(resources.productVersion)}`
	)
end

-- The macOS helper: `executable` sits in a signed app bundle with Umbilical's Info.plist and icon.
function identity.macBundle(check: Check, executable: string)
	check(
		"helper runs from Umbilical-<hash>.app",
		string.find(executable, "/Umbilical%-%x+%.app/Contents/MacOS/umbilical%-native$") ~= nil,
		executable
	)
	local bundle = pathLib.parent(pathLib.parent(pathLib.parent(executable)))
	local plist = pathLib.join(bundle, "Contents/Info.plist")
	local icns = pathLib.join(bundle, "Contents/Resources/Umbilical.icns")

	local expected: { [string]: string } = {
		CFBundleName = "Umbilical",
		CFBundleDisplayName = "Umbilical",
		CFBundleIdentifier = "dev.umbilical.helper",
		CFBundleIconFile = "Umbilical",
		CFBundleExecutable = "umbilical-native",
		CFBundleShortVersionString = identity.version(),
		CFBundleVersion = identity.version(),
		LSUIElement = "true",
	}
	for key, value in expected do
		-- plutil parses the plist as macOS does.
		local result = process.exec("plutil", { "-extract", key, "raw", "-o", "-", plist })
		local actual = string.gsub(result.stdout, "%s+$", "")
		check(`Info.plist {key} is {value}`, result.ok and actual == value, `got {actual}{result.stderr}`)
	end

	check(
		"bundle icon is assets/generated/umbilical.icns",
		fs.isFile(icns) and fs.readFile(icns) == fs.readFile("assets/generated/umbilical.icns"),
		icns
	)
	for _, name in { "tray-template.png", "tray-template@2x.png" } do
		local image = pathLib.join(bundle, `Contents/Resources/{name}`)
		check(
			`bundle holds assets/generated/{name}`,
			fs.isFile(image) and fs.readFile(image) == fs.readFile(`assets/generated/{name}`),
			image
		)
	end
	local verify = process.exec("codesign", { "--verify", "--deep", "--strict", "--verbose=2", bundle })
	check("bundle passes codesign --verify", verify.ok, verify.stdout .. verify.stderr)
end

return identity
