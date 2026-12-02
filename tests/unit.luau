--!strict
-- Unit tests for the helpers and for the errors a user sees. `lune run tests/unit.luau`

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local dom = require("../src/lib/dom")
local glob = require("../src/lib/glob")
local jsonc = require("../src/lib/jsonc")
local pathLib = require("../src/lib/path")
local snapshot = require("../src/lib/snapshot")

local passed = 0
local failed = 0

local function check(name: string, ok: boolean, detail: string?)
	if ok then
		passed += 1
	else
		failed += 1
		print(`FAIL {name}{if detail then ": " .. detail else ""}`)
	end
end

local function equal(name: string, actual: any, expected: any)
	check(name, actual == expected, `got {tostring(actual)}, expected {tostring(expected)}`)
end

-- glob (globset semantics, as Rojo's globIgnorePaths)
local function matches(pattern: string, text: string): boolean
	return glob.matches(glob.new(pattern), text)
end
equal("glob **/ zero folders", matches("**/*.spec.luau", "a.spec.luau"), true)
equal("glob **/ nested", matches("**/*.spec.luau", "src/x/a.spec.luau"), true)
equal("glob * crosses /", matches("src/*.luau", "src/x/a.luau"), true)
equal("glob trailing **", matches("src/skip/**", "src/skip/a/b.luau"), true)
equal("glob trailing ** not sibling", matches("src/skip/**", "src/skipped/a.luau"), false)
equal("glob alternatives", matches("*.{lua,luau}", "a.lua"), true)
equal("glob class", matches("[a-c]?.txt", "bx.txt"), true)
equal("glob negated class", matches("[!a]x", "ax"), false)
equal("glob literal", matches("a.luau", "b.luau"), false)
equal("glob negation flag", glob.new("!keep.luau").negated, true)
equal("glob escaped !", glob.new("\\!x").pattern, "!x")

-- path
equal("normalize", pathLib.normalize("c:\\a\\.\\b\\..\\c\\"), "C:/a/c")
equal("normalize root", pathLib.normalize("C:/"), "C:/")
equal("relative inside", pathLib.relative("C:/p/src/a.luau", "C:/p"), "src/a.luau")
equal("relative outside", pathLib.relative("C:/tmp/x/a.luau", "C:/p/q"), "../../tmp/x/a.luau")
equal("parent of drive child", pathLib.parent("C:/a"), "C:/")
equal("join absolute", pathLib.join("C:/p", "D:\\x"), "D:/x")
equal("strip prefix", pathLib.stripPrefix("C:/p/src", "C:/p"), "src")
equal("strip prefix sibling", pathLib.stripPrefix("C:/pq", "C:/p"), nil)

-- jsonc
local decoded = jsonc.decode('{ // c\n "a": "http://x", /* b */ "b": [1, 2,], }', "test")
equal("jsonc keeps // in strings", decoded.a, "http://x")
equal("jsonc trailing commas", #decoded.b, 2)
local okJson, errJson = pcall(jsonc.decode, '{ "a": }', "bad.json")
check("jsonc error names the file", not okJson and string.find(tostring(errJson), "bad.json", 1, true) ~= nil)

-- errors a user sees, from small projects written under build/unit
local ROOT = pathLib.absolute("build/unit")
if fs.isDir(ROOT) then
	fs.removeDir(ROOT)
end

local function project(name: string, files: { [string]: string }): string
	local folder = `{ROOT}/{name}`
	for file, contents in files do
		local full = `{folder}/{file}`
		local parent = pathLib.parent(full)
		if not fs.isDir(parent) then
			fs.writeDir(parent)
		end
		fs.writeFile(full, contents)
	end
	return `{folder}/default.project.json`
end

local function failsWith(name: string, files: { [string]: string }, expected: string)
	local projectPath = project(name, files)
	local ok, err = pcall(function()
		snapshot.fromProject(projectPath)
	end)
	check(
		`error: {name}`,
		not ok and string.find(tostring(err), expected, 1, true) ~= nil,
		if ok then "no error" else tostring(err)
	)
end

local function tree(body: string): string
	return `\{ "name": "T", "tree": {body} }`
end

failsWith(
	"unsupported-json",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/data.json"] = "{}" },
	"data.json: .json files are not supported"
)
failsWith(
	"no-class",
	{ ["default.project.json"] = tree('{ "$className": "Folder", "Thing": {} }') },
	'"Thing" needs $className, $path'
)
failsWith(
	"unknown-property",
	{ ["default.project.json"] = tree('{ "$className": "Folder", "$properties": { "Speed": 1 } }') },
	"unknown property Folder.Speed"
)
failsWith(
	"bad-enum",
	{ ["default.project.json"] = tree('{ "$className": "Part", "$properties": { "Material": "Cheese" } }') },
	"got Cheese but expected a member of the Material enum"
)
failsWith(
	"wrong-type",
	{ ["default.project.json"] = tree('{ "$className": "Part", "$properties": { "Size": [1, 2] } }') },
	"expected Vector3, got an array of 2 numbers"
)
failsWith("class-conflict", {
	["default.project.json"] = tree('{ "$className": "Folder", "$path": "a.luau" }'),
	["a.luau"] = "return 1",
}, "with both, $path must be a folder")
failsWith(
	"missing-path",
	{ ["default.project.json"] = tree('{ "$path": "nope" }') },
	'$path of "T" does not exist'
)
failsWith(
	"unknown-key",
	{ ["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "servPort": 1 }' },
	"unknown field servPort"
)
failsWith(
	"attribute-without-type",
	{ ["default.project.json"] = tree('{ "$className": "Folder", "$attributes": { "V": [1, 2, 3] } }') },
	"attribute V: cannot resolve an array of 3 numbers without a type"
)
failsWith("meta-class-on-script", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/init.luau"] = "return 1",
	["src/init.meta.json"] = '{ "className": "Configuration" }',
}, "className in init.meta.json can only be specified")
failsWith("malformed-rbxm", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/bad.rbxm"] = "not a valid rbxm",
}, "Malformed rbxm file:")
failsWith("malformed-rbxmx", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/bad.rbxmx"] = "<roblox><broken",
}, "Malformed rbxmx file:")
failsWith("rbxmx-two-roots", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/two.rbxmx"] = '<roblox version="4"><Item class="Folder" referent="0"><Properties><string name="Name">A</string></Properties></Item><Item class="Folder" referent="1"><Properties><string name="Name">B</string></Properties></Item></roblox>',
}, "only supports model files with one top-level instance")
failsWith("rbxmx-zero-roots", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/empty.rbxmx"] = '<roblox version="4"></roblox>',
}, "only supports model files with one top-level instance")

do
	local modelProject = project("model-ref-unit", {
		["default.project.json"] = tree('{ "$path": "model.rbxmx" }'),
		["model.rbxmx"] = '<roblox version="4"><Item class="Model" referent="0"><Properties><string name="Name">WrongName</string><Ref name="PrimaryPart">1</Ref></Properties><Item class="Part" referent="1"><Properties><string name="Name">Main</string><bool name="Anchored">true</bool></Properties></Item></Item></roblox>',
	})
	local rootSnap = snapshot.fromProject(modelProject)
	equal("rbxmx root takes project/file name", rootSnap.name, "T")
	equal("rbxmx root className", rootSnap.className, "Model")
	local built = dom.instantiate(rootSnap) :: any
	equal("dom built root name", built.Name, "T")
	local main = built:FindFirstChild("Main")
	check("dom built child exists", main ~= nil and main.Anchored == true)
	check("dom built PrimaryPart remapped to new child", built.PrimaryPart == main)
	check(
		"dom built PrimaryPart is not original snapshot instance",
		built.PrimaryPart ~= (rootSnap.children[1].instance :: roblox.Instance)
	)
end

local okFolder = pcall(
	snapshot.fromProject,
	project("ok-folder", {
		["default.project.json"] = tree('{ "$className": "Folder" }'),
	})
)
check("folder project snapshots", okFolder)
local folderRoot = snapshot.fromProject(`{ROOT}/ok-folder/default.project.json`)
local okPlace, errPlace = pcall(dom.serialize, folderRoot, "rbxl" :: dom.OutputKind)
check(
	"place needs a DataModel",
	not okPlace
		and string.find(tostring(errPlace), "needs a project whose tree is a DataModel", 1, true) ~= nil
)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	process.exit(1)
end
