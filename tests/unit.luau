--!strict
-- Unit tests for the helpers and for the errors a user sees. `lune run tests/unit.luau`

local fs = require("@lune/fs")
local process = require("@lune/process")

local attributes = require("../src/lib/attributes")
local dom = require("../src/lib/dom")
local glob = require("../src/lib/glob")
local jsonc = require("../src/lib/jsonc")
local luaLiteral = require("../src/lib/middleware/lua_literal")
local pathLib = require("../src/lib/path")
local snapshot = require("../src/lib/snapshot")
local values = require("../src/lib/values")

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
equal("glob nested braces", matches("*.{lua,{luau,txt}}", "a.txt"), true)
equal("glob nested braces miss", matches("*.{lua,{luau,txt}}", "a.md"), false)
equal("glob escaped comma in braces", matches("{a\\,b,c}.txt", "a,b.txt"), true)
equal("glob class inside braces", matches("{[a,b],c}.txt", ",.txt"), true)
equal("glob empty alternative", matches("src/{,sub/}a.lua", "src/a.lua"), true)
equal("glob empty alternative nested", matches("src/{,sub/}a.lua", "src/sub/a.lua"), true)
equal("glob **/ boundary in braces", matches("x{**/b,c}", "xb"), false)
equal("glob **/ after slash in braces", matches("x/{**/b,c}", "x/y/b"), true)
equal("glob escaped bracket in class", matches("[\\]]", "]"), true)
equal("glob plain keeps leading !", glob.plain("!a.lua").negated, false)
equal("glob plain matches literal !", glob.matches(glob.plain("!a.lua"), "!a.lua"), true)
equal("glob plain does not strip !", glob.matches(glob.plain("!a.lua"), "a.lua"), false)
check("glob invalid unclosed [", not pcall(glob.plain, "[abc"))
check("glob invalid unclosed {", not pcall(glob.plain, "{a,b"))
check("glob invalid unopened }", not pcall(glob.plain, "a}b"))
check("glob invalid trailing \\", not pcall(glob.plain, "a\\"))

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
-- lua_literal
equal("lua_literal nil", luaLiteral.formatReturn(luaLiteral.nilValue()), "return nil")
equal("lua_literal bool", luaLiteral.formatReturn(luaLiteral.bool(true)), "return true")
equal("lua_literal int", luaLiteral.formatReturn(luaLiteral.number(1.0)), "return 1")
equal("lua_literal neg zero", luaLiteral.formatReturn(luaLiteral.number(-0.0)), "return -0")
equal("lua_literal 1e10", luaLiteral.formatReturn(luaLiteral.number(1e10)), "return 10000000000")
equal("lua_literal 1e-10", luaLiteral.formatReturn(luaLiteral.number(1e-10)), "return 0.0000000001")
equal(
	"lua_literal 1e25",
	luaLiteral.formatReturn(luaLiteral.number(1e25)),
	"return 10000000000000000000000000"
)
equal("lua_literal inf", luaLiteral.formatReturn(luaLiteral.number(math.huge)), "return math.huge")
equal("lua_literal -inf", luaLiteral.formatReturn(luaLiteral.number(-math.huge)), "return -math.huge")
equal("lua_literal nan", luaLiteral.formatReturn(luaLiteral.number(0 / 0)), "return 0/0")
equal(
	"lua_literal string escapes",
	luaLiteral.formatReturn(luaLiteral.string('"\r\n\t\\café')),
	'return "\\"\\r\\n\\t\\\\café"'
)
equal("lua_literal empty array", luaLiteral.formatReturn(luaLiteral.array({})), "return {}")
equal("lua_literal empty table", luaLiteral.formatReturn(luaLiteral.table({})), "return {\n}")
equal(
	"lua_literal array",
	luaLiteral.formatReturn(luaLiteral.array({
		luaLiteral.number(1),
		luaLiteral.nilValue(),
		luaLiteral.string("x"),
	})),
	'return {1, nil, "x"}'
)
equal(
	"lua_literal nested table and keys",
	luaLiteral.formatReturn(luaLiteral.table({
		{ key = luaLiteral.string("ok_1"), value = luaLiteral.number(1) },
		{ key = luaLiteral.string("1bad"), value = luaLiteral.bool(false) },
		{ key = luaLiteral.string("true"), value = luaLiteral.nilValue() },
		{ key = luaLiteral.number(42), value = luaLiteral.string("numkey") },
		{
			key = luaLiteral.string("nested"),
			value = luaLiteral.array({
				luaLiteral.table({ { key = luaLiteral.string("a"), value = luaLiteral.number(2) } }),
				luaLiteral.table({}),
			}),
		},
	})),
	'return {\n\tok_1 = 1,\n\t["1bad"] = false,\n\t["true"] = nil,\n\t[42] = "numkey",\n\tnested = {{\n\t\ta = 2,\n\t}, {\n\t}},\n}'
)
local okNilKey, errNilKey = pcall(
	luaLiteral.formatReturn,
	luaLiteral.table({ { key = luaLiteral.nilValue(), value = luaLiteral.number(1) } })
)
check(
	"lua_literal nil key errors",
	not okNilKey and string.find(tostring(errNilKey), "nil cannot be a table key", 1, true) ~= nil
)

-- attributes binary encoding (rbx_types layout)
equal("attributes empty", attributes.encode({}), "")
local resolvedAttrs = values.resolve("Instance", values.ATTRIBUTES, {
	A_Int32 = { Int32 = -7 },
	B_Float32 = { Float32 = 1.5 },
	C_Float64 = { Float64 = 1.5 },
	D_Implicit = 2.5,
})
local expectedAttrBytes = table.concat({
	string.pack("<I4", 4),
	string.pack("<I4", 7) .. "A_Int32" .. "\4" .. string.pack("<i4", -7),
	string.pack("<I4", 9) .. "B_Float32" .. "\5" .. string.pack("<f", 1.5),
	string.pack("<I4", 9) .. "C_Float64" .. "\6" .. string.pack("<d", 1.5),
	string.pack("<I4", 10) .. "D_Implicit" .. "\6" .. string.pack("<d", 2.5),
})
equal("attributes numeric types", attributes.encode(resolvedAttrs), expectedAttrBytes)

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
	"unsupported-model-json",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/data.model.json"] = "{}" },
	"data.model.json: .model.json files are not supported"
)
failsWith(
	"bad-json-data",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/data.json"] = '{ "a": }' },
	"data.json: invalid JSON"
)
failsWith(
	"yaml-multiple-docs",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "---\na: 1\n---\nb: 2\n" },
	"multiple documents"
)
failsWith(
	"yaml-large-int",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "v: 9007199254740993\n" },
	"cannot be losslessly converted into a Luau number"
)
failsWith(
	"yaml-alias",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "a: *ref\n" },
	"aliases"
)
failsWith(
	"csv-ragged",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.csv"] = "Key,Source\na,b,c\n" },
	"CSV error"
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
failsWith("syncRules-not-array", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": { "pattern": "*.lua", "use": "text" } }',
}, "syncRules must be an array of objects")
failsWith("syncRules-entry-not-object", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": ["*.lua"] }',
}, "syncRules[1] must be an object")
failsWith("syncRules-unknown-field", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "patterns": "*.lua", "use": "text" }] }',
}, "syncRules[1]: unknown field patterns")
failsWith("syncRules-missing-pattern", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "use": "text" }] }',
}, "syncRules[1] is missing field pattern")
failsWith("syncRules-bad-pattern-type", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "pattern": 123, "use": "text" }] }',
}, "syncRules[1].pattern must be a string")
failsWith("syncRules-invalid-pattern", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "pattern": "[bad", "use": "text" }] }',
}, "syncRules[1].pattern: invalid glob")
failsWith("syncRules-bad-exclude-type", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "pattern": "*.lua", "exclude": 5, "use": "text" }] }',
}, "syncRules[1].exclude must be a string")
failsWith("syncRules-invalid-exclude", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "pattern": "*.lua", "exclude": "{bad", "use": "text" }] }',
}, "syncRules[1].exclude: invalid glob")
failsWith("syncRules-missing-use", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "pattern": "*.lua" }] }',
}, "syncRules[1] is missing field use")
failsWith("syncRules-bad-use-type", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "pattern": "*.lua", "use": true }] }',
}, "syncRules[1].use must be a string")
failsWith("syncRules-unknown-middleware", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "pattern": "*.lua", "use": "moduleScriptDir" }] }',
}, 'syncRules[1].use: unknown middleware "moduleScriptDir"')
failsWith("syncRules-bad-suffix-type", {
	["default.project.json"] = '{ "name": "T", "tree": { "$className": "Folder" }, "syncRules": [{ "pattern": "*.lua", "use": "text", "suffix": 42 }] }',
}, "syncRules[1].suffix must be a string")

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
