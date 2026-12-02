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
local values = require("../src/lib/values")
local wire = require("../src/lib/wire")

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

-- values.resolve for new and unsupported types
local R = roblox :: any

local function resolveFails(name: string, className: string, propName: string, raw: any, expected: string)
	local ok, err = pcall(values.resolve, className, propName, raw)
	check(
		`resolve error: {name}`,
		not ok and string.find(tostring(err), expected, 1, true) ~= nil,
		if ok then "no error" else tostring(err)
	)
end

local axesVal = values.resolve("ArcHandles", "Axes", { Axes = { "X", "Z" } })
check("resolve Axes", axesVal == R.Axes.new(R.Enum.Axis.X, R.Enum.Axis.Z))
check("resolve empty Axes", values.resolve("ArcHandles", "Axes", { Axes = {} }) == R.Axes.new())
resolveFails("Axes non-array", "ArcHandles", "Axes", { Axes = "X" }, 'expected an array of "X", "Y", "Z"')
resolveFails("Axes bad item", "ArcHandles", "Axes", { Axes = { "W" } }, "invalid axis W")

local facesVal = values.resolve("Handles", "Faces", { Faces = { "Top", "Front" } })
check("resolve Faces", facesVal == R.Faces.new(R.Enum.NormalId.Top, R.Enum.NormalId.Front))
check("resolve empty Faces", values.resolve("Handles", "Faces", { Faces = {} }) == R.Faces.new())
resolveFails("Faces non-array", "Handles", "Faces", { Faces = "Top" }, "expected an array")
resolveFails("Faces bad item", "Handles", "Faces", { Faces = { "Up" } }, "invalid face Up")

local rayVal =
	values.resolve("RayValue", "Value", { Ray = { origin = { 1, 2, 3 }, direction = { 4, 5, 6 } } })
check("resolve Ray", rayVal == R.Ray.new(R.Vector3.new(1, 2, 3), R.Vector3.new(4, 5, 6)))
resolveFails(
	"Ray bad origin",
	"RayValue",
	"Value",
	{ Ray = { origin = { 1, 2 }, direction = { 4, 5, 6 } } },
	"origin"
)
resolveFails("Ray non-table", "RayValue", "Value", { Ray = "bad" }, "expected { origin")

local optCfVal = values.resolve("Model", "WorldPivotData", {
	OptionalCFrame = {
		position = { 1, 2, 3 },
		orientation = { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } },
	},
})
check("resolve OptionalCFrame", optCfVal == R.CFrame.new(1, 2, 3))
resolveFails(
	"OptionalCFrame bad position",
	"Model",
	"WorldPivotData",
	{ OptionalCFrame = { position = { 1 } } },
	"position"
)

local enumItemVal = values.resolve("Part", "Material", { EnumItem = { type = "Material", value = 512 } })
check("resolve EnumItem", enumItemVal == R.Enum.Material.Wood)
resolveFails(
	"EnumItem bad value",
	"Part",
	"Material",
	{ EnumItem = { type = "Material", value = 999999 } },
	"is not a value"
)
resolveFails(
	"EnumItem unknown enum",
	"Part",
	"Material",
	{ EnumItem = { type = "NoSuchEnum", value = 1 } },
	"unknown enum NoSuchEnum"
)
resolveFails(
	"EnumItem bad shape",
	"Part",
	"Material",
	{ EnumItem = { type = "Material", value = "Plastic" } },
	"expected { type:"
)

equal("resolve BinaryString empty", values.resolve("AnimationRigData", "Generic", { BinaryString = "" }), "")
equal(
	"resolve BinaryString pad2",
	values.resolve("AnimationRigData", "Generic", { BinaryString = "Zg==" }),
	"f"
)
equal(
	"resolve BinaryString pad1",
	values.resolve("AnimationRigData", "Generic", { BinaryString = "Zm8=" }),
	"fo"
)
equal(
	"resolve BinaryString hello",
	values.resolve("AnimationRigData", "Generic", { BinaryString = "aGVsbG8=" }),
	"hello"
)
equal(
	"resolve BinaryString bytes",
	values.resolve("AnimationRigData", "Generic", { BinaryString = "AP+AAQ==" }),
	"\0\255\128\1"
)
resolveFails(
	"BinaryString non-string",
	"AnimationRigData",
	"Generic",
	{ BinaryString = 123 },
	"expected a base64 string"
)
resolveFails(
	"BinaryString bad len",
	"AnimationRigData",
	"Generic",
	{ BinaryString = "abc" },
	"invalid base64 length"
)
resolveFails(
	"BinaryString bad char",
	"AnimationRigData",
	"Generic",
	{ BinaryString = "a!==" },
	"invalid base64 character"
)

equal("resolve SharedString", values.resolve("BaseWrap", "HSRData", { SharedString = "d29ybGQ=" }), "world")
resolveFails(
	"SharedString non-string",
	"BaseWrap",
	"HSRData",
	{ SharedString = false },
	"expected a base64 string"
)
resolveFails(
	"SharedString bad char",
	"BaseWrap",
	"HSRData",
	{ SharedString = "a*==" },
	"invalid base64 character"
)

check(
	"resolve Content None",
	values.resolve("MeshPart", "MeshContent", { Content = "None" }) == R.Content.none
)
check(
	"resolve Content Uri",
	values.resolve("MeshPart", "MeshContent", { Content = { Uri = "rbxassetid://123" } })
		== R.Content.fromUri("rbxassetid://123")
)
check(
	"resolve ambiguous Content",
	values.resolve("MeshPart", "MeshContent", "rbxassetid://123") == R.Content.fromUri("rbxassetid://123")
)
resolveFails("Content Object", "MeshPart", "MeshContent", { Content = { Object = "id1" } }, "Ref")
resolveFails(
	"Content bare string",
	"MeshPart",
	"MeshContent",
	{ Content = "rbxassetid://123" },
	'expected "None"'
)

for _, unsupported in
	{ "MaterialColors", "NetAssetRef", "Ref", "Region3", "Region3int16", "SecurityCapabilities", "UniqueId" }
do
	resolveFails(
		`unsupported {unsupported}`,
		"Folder",
		"Prop",
		{ [unsupported] = {} },
		`{unsupported} values are not supported`
	)
end

-- wire roundtrip for newly supported types
check("wire Axes roundtrip", wire.equal(wire.decode(wire.encode(axesVal)), axesVal))
check("wire Faces roundtrip", wire.equal(wire.decode(wire.encode(facesVal)), facesVal))
check("wire Ray roundtrip", wire.equal(wire.decode(wire.encode(rayVal)), rayVal))

-- json_model details: id -> refId, empty file skipped, errors
local jmRoot = snapshot.fromProject(project("jm-id-empty", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/thing.model.json"] = '{ "id": "my-ref", "className": "Folder" }',
	["src/empty.model.json"] = "   \n\t",
}))
equal("json_model skips empty file", #jmRoot.children, 1)
equal("json_model keeps id as refId", (jmRoot.children[1] :: any).refId, "my-ref")

failsWith("json_model missing className", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/bad.model.json"] = '{ "name": "NoClass" }',
}, "missing field className")
failsWith("json_model unknown property", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/badprop.model.json"] = '{ "className": "Folder", "properties": { "Speed": 1 } }',
}, "unknown property Folder.Speed")

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	process.exit(1)
end
