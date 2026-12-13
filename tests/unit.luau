--!strict
-- Unit tests for the helpers and for the errors a user sees. `lune run tests/unit.luau`

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local attributes = require("../src/lib/attributes")
local cli = require("../src/cli")
local dom = require("../src/lib/dom")
local glob = require("../src/lib/glob")
local identity = require("./lib/identity")
local incremental = require("../src/lib/incremental")
local jsonc = require("../src/lib/jsonc")
local luaLiteral = require("../src/lib/middleware/lua_literal")
local pathLib = require("../src/lib/path")
local platform = require("../src/lib/platform")
local projectIdentity = require("../src/lib/identity")
local release = require("../scripts/lib/release")
local native = require("../src/lib/native")
local outputLib = require("../src/lib/output")
local snapshot = require("../src/lib/snapshot")
local studioRunner = require("../src/lib/studio_runner")
local testLib = require("../src/test")
local Trust = require("../plugin/Trust")
local sourcemap = require("../src/lib/sourcemap")
local trayLib = require("../src/lib/tray")
local treeLib = require("../src/lib/tree")
local values = require("../src/lib/values")
local vfsLib = require("../src/lib/vfs")
local watcher = require("../src/lib/watcher")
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
equal(
	"normalize unc",
	pathLib.normalize("\\\\server\\share\\proj\\default.project.json"),
	"//server/share/proj/default.project.json"
)
equal("normalize unc forward", pathLib.normalize("//server/share/proj/../other/"), "//server/share/other")
equal("normalize unc root clamp", pathLib.normalize("\\\\server\\share\\..\\.."), "//server/share/")
equal(
	"normalize unc wsl",
	pathLib.normalize("\\\\wsl.localhost\\Ubuntu\\home\\a\\..\\b"),
	"//wsl.localhost/Ubuntu/home/b"
)
equal("normalize unc long prefix", pathLib.normalize("\\\\?\\C:\\a\\b\\..\\c"), "//?/C:/a/c")
equal(
	"normalize unc long unc",
	pathLib.normalize("\\\\?\\UNC\\server\\share\\a\\..\\.."),
	"//?/UNC/server/share/"
)
equal(
	"join unc relative",
	pathLib.join("\\\\server\\share\\proj", "src\\a.luau"),
	"//server/share/proj/src/a.luau"
)
equal("join onto unc", pathLib.join("C:/p", "\\\\server\\share\\proj"), "//server/share/proj")
equal("parent unc child", pathLib.parent("//server/share/proj"), "//server/share/")
equal("parent unc root", pathLib.parent("//server/share/"), "//server/share/")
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

-- output files are written whole: a reader never sees half of one (tests/watch.luau read a half-written place)
do
	local file = ROOT .. "/output/nested/Out.rbxl"
	outputLib.write(file, "first")
	equal("output creates parent folders and writes", fs.readFile(file), "first")
	outputLib.write(file, "second")
	equal("output replaces the file", fs.readFile(file), "second")
	check("output leaves no temporary file", not fs.isFile(outputLib.tempPath(file)))
	local ignored = outputLib.paths(ROOT .. "/Output/Dev.rbxl")
	check(
		"output ignore set has the file and its temporary file, lower case",
		ignored[string.lower(ROOT .. "/output/dev.rbxl")] == true
			and ignored[string.lower(ROOT .. "/output/dev.rbxl.tmp")] == true
	)

	local a, b = string.rep("a", 2_000_000), string.rep("b", 2_000_000)
	outputLib.write(file, a)
	local done, reads, partial = false, 0, 0
	local reader = task.spawn(function()
		while not done do
			local ok, text = pcall(fs.readFile, file)
			reads += 1
			if not ok or (text ~= a and text ~= b) then
				partial += 1
			end
		end
	end)
	for i = 1, 60 do
		outputLib.write(file, if i % 2 == 0 then a else b)
	end
	done = true
	task.cancel(reader)
	check(
		`output is never read half-written ({reads} reads)`,
		reads > 0 and partial == 0,
		`{partial} bad reads`
	)
end

do
	local previous = process.env.UMBILICAL_DATA_DIR
	process.env.UMBILICAL_DATA_DIR = ROOT .. "/identity-data"
	local folder = ROOT .. "/identity-data/Umbilical"
	local file = folder .. "/projects.json"
	local projectPath = ROOT .. "/identity-project/default.project.json"
	local keyRoot = if platform.isWindows() then ROOT:lower() else ROOT
	local key = keyRoot .. "/identity-project/default.project.json"
	local id = projectIdentity.projectId(projectPath)
	check("project identity is 32 lowercase hex characters", #id == 32 and id:match("^[0-9a-f]+$") ~= nil)
	equal(
		"project identity is stored under an absolute path",
		serde.decode("json", fs.readFile(file))[key],
		id
	)
	equal(
		"project identity normalizes relative paths, slashes and dot segments",
		projectIdentity.projectId("build\\unit/./unused/../identity-project/default.project.json"),
		id
	)
	if platform.isWindows() then
		equal(
			"project identity ignores Windows path casing",
			projectIdentity.projectId(projectPath:upper()),
			id
		)
	else
		check("project identity preserves path casing", projectIdentity.projectId(projectPath:upper()) ~= id)
	end

	fs.writeFile(file, "{ broken")
	local recovered = projectIdentity.projectId(projectPath)
	check("project identity replaces a corrupt registry", recovered ~= id)
	equal("project identity persists after recovery", serde.decode("json", fs.readFile(file))[key], recovered)

	local concurrent: { string } = {}
	for index, name in { "first", "second", "first" } do
		task.spawn(function()
			concurrent[index] = projectIdentity.projectId(`{ROOT}/{name}.project.json`)
		end)
	end
	local deadline = os.clock() + 5
	while not (concurrent[1] and concurrent[2] and concurrent[3]) and os.clock() < deadline do
		task.wait(0.01)
	end
	check(
		"concurrent starts agree on a checkout's identity",
		concurrent[1] ~= nil and concurrent[1] == concurrent[3]
	)
	check(
		"concurrent starts give different checkouts distinct identities",
		concurrent[2] ~= nil and concurrent[1] ~= concurrent[2]
	)
	local stored = serde.decode("json", fs.readFile(file))
	equal(
		"concurrent writes preserve the first identity",
		stored[keyRoot .. "/first.project.json"],
		concurrent[1]
	)
	equal(
		"concurrent writes preserve the second identity",
		stored[keyRoot .. "/second.project.json"],
		concurrent[2]
	)
	equal(
		"atomic project identity writes leave only projects.json",
		table.concat(fs.readDir(folder), ","),
		"projects.json"
	)

	-- A lock left by a killed process must not stop identities from being stored for good.
	fs.writeDir(folder .. "/projects.json.lock")
	fs.writeFile(folder .. "/projects.json.lock/owner", "killed")
	local savedStale = projectIdentity.staleLockSeconds
	projectIdentity.staleLockSeconds = 0
	local afterStale = projectIdentity.projectId(`{ROOT}/stale.project.json`)
	projectIdentity.staleLockSeconds = savedStale
	equal(
		"a stale lock is removed and the identity stored",
		serde.decode("json", fs.readFile(file))[keyRoot .. "/stale.project.json"],
		afterStale
	)
	equal("a stale lock leaves only projects.json", table.concat(fs.readDir(folder), ","), "projects.json")
	process.env.UMBILICAL_DATA_DIR = previous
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

-- A file that vanished between a folder's listing and its reading: the error names it, without Lune's stack trace.
do
	local missing = `{ROOT}/vanished/Gone.luau`
	local ok, err = pcall(vfsLib.readFile, missing)
	local message = tostring(err)
	check(
		"reading a vanished file names it",
		not ok
			and string.find(message, pathLib.display(missing), 1, true) == 1
			and not string.find(message, "\n", 1, true),
		message
	)
end

-- `Init.luau` with a capital I makes the folder a script where names ignore case (Windows, macOS; the file is also
-- a child, since Rojo's init exclusion is case-sensitive) and is only a module named Init on Linux, as Rojo does on
-- each. On Linux the folder was taken for a script whose file (`init.luau`) did not exist, and serve stopped with a
-- stack trace (the soak test's first project).
do
	local projectPath = project("capital-init", {
		["default.project.json"] = tree('{ "$className": "Folder", "Lib": { "$path": "lib" } }'),
		["lib/Init.luau"] = "return 'init'",
		["lib/Other.luau"] = "return 1",
	})
	local ok, result = pcall(function(): snapshot.Snapshot
		return (snapshot.fromProject(projectPath))
	end)
	local shape = "error: " .. tostring(result)
	if ok then
		local lib: snapshot.Snapshot? = nil
		for _, child in result.children do
			if child.name == "Lib" then
				lib = child
			end
		end
		if lib then
			local names = {}
			for _, child in lib.children do
				table.insert(names, `{child.name}:{child.className}`)
			end
			table.sort(names)
			shape = `{lib.className}[{table.concat(names, ",")}]`
		else
			shape = "no Lib"
		end
	end
	local expected = if process.os == "linux"
		then "Folder[Init:ModuleScript,Other:ModuleScript]"
		else "ModuleScript[Init:ModuleScript,Other:ModuleScript]"
	check("Init.luau with a capital I", shape == expected, shape)
end

-- A nested project whose tree resolves to nothing makes no instance (NevermoreEngine's node_modules projects);
-- only an empty top-level project is an error.
local emptyNested = snapshot.fromProject(project("empty-nested", {
	["default.project.json"] = tree('{ "$className": "Folder", "Mods": { "$path": "mods" } }'),
	["mods/Keep.luau"] = "return 1",
	["mods/gone/default.project.json"] = tree('{ "$path": { "optional": "missing" } }'),
}))
equal("empty nested project makes no instance", #emptyNested.children[1].children, 1)
failsWith(
	"empty-top-project",
	{ ["default.project.json"] = tree('{ "$path": { "optional": "missing" } }') },
	"the project tree is empty"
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
	"yaml-bad-tag-int",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "a: !!int hello\n" },
	"invalid !!int"
)
failsWith(
	"yaml-bad-tag-bool",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "a: !!bool yes\n" },
	"invalid !!bool"
)
failsWith(
	"yaml-bad-tag-float",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "a: !!float abc\n" },
	"invalid !!float"
)
failsWith(
	"yaml-bad-tag-null",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "a: !!null foo\n" },
	"invalid !!null"
)
failsWith(
	"yaml-bad-tag-null-empty",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "a: !!null\n" },
	"invalid !!null"
)
failsWith(
	"yaml-mapping-inline-seq",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "a: - 1\n" },
	"block sequence entries are not allowed"
)
failsWith(
	"yaml-multiline-colon-space",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "key: first\n  foo: bar\n" },
	"mapping values are not allowed"
)
failsWith(
	"yaml-explicit-key",
	{ ["default.project.json"] = tree('{ "$path": "src" }'), ["src/a.yaml"] = "? a\n: b\n" },
	"explicit YAML mapping keys ('?') are not supported"
)
failsWith("yaml-unsupported-directive", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/a.yaml"] = "%TAG !e! tag:example.com,2000:\n---\na: 1\n",
}, "YAML directive '%TAG' is not supported")
do
	local badIndentProj = project("yaml-bad-indent-msg", {
		["default.project.json"] = tree('{ "$path": "src" }'),
		["src/a.yaml"] = "key: first\n  # comment\n  second\n",
	})
	local okBad, errBad = pcall(function(): any
		return (snapshot.fromProject(badIndentProj))
	end)
	check(
		"yaml-bad-indent-not-multiple-docs",
		not okBad and string.find(tostring(errBad), "multiple documents", 1, true) == nil,
		tostring(errBad)
	)
end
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
equal("json_model keeps id as refId", jmRoot.children[1].refId, "my-ref")

failsWith("json_model missing className", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/bad.model.json"] = '{ "name": "NoClass" }',
}, "missing field className")
failsWith("json_model unknown property", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/badprop.model.json"] = '{ "className": "Folder", "properties": { "Speed": 1 } }',
}, "unknown property Folder.Speed")

-- Rojo references: $id, id, Rojo_Id, Rojo_Target_*, duplicates, unknown ids, conflicts, Ref property error
failsWith("direct string for Ref property", {
	["default.project.json"] = tree('{ "$className": "Model", "$properties": { "PrimaryPart": "p" } }'),
}, "Rojo_Target_PrimaryPart")
failsWith("duplicate id in meta.json and meta.jsonc", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/Mod.luau"] = "return 1",
	["src/Mod.meta.json"] = '{ "id": "a" }',
	["src/Mod.meta.jsonc"] = '{ "id": "b" }',
}, "cannot specify an ID")
failsWith("non-string id in meta.json", {
	["default.project.json"] = tree('{ "$path": "src" }'),
	["src/Mod.luau"] = "return 1",
	["src/Mod.meta.json"] = '{ "id": 123 }',
}, "id must be a string")

do
	local refProj = project("refs-unit", {
		["default.project.json"] = tree([[{
			"$className": "Model",
			"$attributes": { "Rojo_Target_PrimaryPart": "override-id" },
			"Target": {
				"$className": "Part",
				"$id": "orig-id",
				"$attributes": { "Rojo_Id": "override-id" }
			},
			"OldPtr": {
				"$className": "ObjectValue",
				"$attributes": { "Rojo_Target_Value": "orig-id" }
			},
			"Dup1": { "$className": "Folder", "$id": "dup" },
			"Dup2": { "$className": "Folder", "$attributes": { "Rojo_Id": "dup" } },
			"DupPtr": {
				"$className": "ObjectValue",
				"$attributes": { "Rojo_Target_Value": "dup" }
			},
			"UnknownPtr": {
				"$className": "ObjectValue",
				"$attributes": { "Rojo_Target_Value": "nope" }
			}
		}]]),
	})
	local refSnap = snapshot.fromProject(refProj)
	local built = roblox.deserializeModel(dom.serialize(refSnap, "rbxm"))[1] :: any
	local target = built:FindFirstChild("Target")
	check("Rojo_Id overrides $id and resolves PrimaryPart", built.PrimaryPart == target)
	check(
		"Rojo_Target_PrimaryPart attribute is kept in built instance",
		built:GetAttribute("Rojo_Target_PrimaryPart") == "override-id"
	)
	check("Rojo_Id attribute is kept in built instance", target:GetAttribute("Rojo_Id") == "override-id")
	check("overridden $id is no longer bound", built:FindFirstChild("OldPtr").Value == nil)
	check("duplicate id resolves to nil", built:FindFirstChild("DupPtr").Value == nil)
	check("unknown id resolves to nil", built:FindFirstChild("UnknownPtr").Value == nil)
end

-- wire Ref + tree Ref patch resolution
do
	local r = wire.ref("42")
	check("wire.canEncode Ref", wire.canEncode(r, "PrimaryPart"))
	check("wire Ref roundtrip", wire.equal(wire.decode(wire.encode(r, "PrimaryPart")), r))
	check("wire null Ref decode", wire.decode({}) == nil)

	local p1 = project("tree-ref-1", {
		["default.project.json"] = tree([[{
			"$className": "Model",
			"Ptr": { "$className": "Model", "$attributes": { "Rojo_Target_PrimaryPart": "p" } }
		}]]),
	})
	local p2 = project("tree-ref-2", {
		["default.project.json"] = tree([[{
			"$className": "Model",
			"Ptr": { "$className": "Model", "$attributes": { "Rojo_Target_PrimaryPart": "p" } },
			"Target": { "$className": "Part", "$id": "p" }
		}]]),
	})
	local p3 = project("tree-ref-3", {
		["default.project.json"] = tree([[{
			"$className": "Model",
			"Ptr": { "$className": "Model", "$attributes": { "Rojo_Target_PrimaryPart": "p" } }
		}]]),
	})
	local t = treeLib.new((snapshot.fromProject(p1)))
	local initialEncoded = treeLib.encodeNode(t, t.root)
	check(
		"initial tree has no PrimaryPart for unknown id",
		initialEncoded.children[1].properties.PrimaryPart == nil
	)

	local addPatch = assert(treeLib.update(t, (snapshot.fromProject(p2))))
	equal("add target produces 1 added and 1 updated", #addPatch.added, 1)
	equal("add target updates Ptr", #addPatch.updated, 1)
	local addedTargetId = addPatch.added[1].node.id
	check(
		"updated Ptr points to added target tree id",
		wire.equal(addPatch.updated[1].changed.PrimaryPart, { Ref = addedTargetId })
	)

	local remPatch = assert(treeLib.update(t, (snapshot.fromProject(p3))))
	equal("remove target produces 1 removed and 1 updated", #remPatch.removed, 1)
	check("removing target resets PrimaryPart", table.find(remPatch.updated[1].reset, "PrimaryPart") ~= nil)
end

local pluginsFolder = cli.studioPluginsFolder()
check(
	"studioPluginsFolder returns Plugins path",
	pluginsFolder == nil or pathLib.fileName(pluginsFolder) == "Plugins",
	tostring(pluginsFolder)
)

-- #22: project warnings go to stderr, leaving sourcemap / mcp stdout pure JSON
do
	local warnProj = project("warn-stderr", {
		["default.project.json"] = tree(
			'{ "$className": "Folder", "$properties": { "Name": "Ignored" }, "Mod": { "$path": "Mod.luau" } }'
		),
		["Mod.luau"] = "return 1\n",
	})
	local smRes = process.exec("lune", { "run", "src/main.luau", "sourcemap", warnProj })
	local okJson, smDecoded = pcall(serde.decode, "json" :: "json", smRes.stdout)
	check(
		"sourcemap stdout is pure JSON when project emits warnings",
		smRes.ok and okJson and type(smDecoded) == "table",
		`stdout={smRes.stdout}`
	)
	check(
		"sourcemap sends project warning to stderr",
		string.find(smRes.stderr, "warning:", 1, true) ~= nil,
		`stderr={smRes.stderr}`
	)

	local mcpChild = process.create("lune", { "run", "src/main.luau", "mcp", warnProj })
	mcpChild.stdin:write(serde.encode("json", {
		jsonrpc = "2.0",
		id = 1,
		method = "tools/call",
		params = {
			name = "umbilical_test",
			arguments = { project = warnProj, mode = "hidden" },
		},
	}) .. "\n")
	mcpChild.stdin:close()
	local mcpOut = mcpChild.stdout:readToEnd()
	local mcpErr = mcpChild.stderr:readToEnd()
	local mcpStatus = mcpChild:status()
	local line = string.gsub(mcpOut, "[\r\n]+$", "")
	local okRpc, rpcRes = pcall(serde.decode, "json" :: "json", line)
	check(
		"mcp stdout is pure JSON-RPC when project emits warnings",
		mcpStatus.ok and okRpc and type(rpcRes) == "table" and rpcRes.id == 1,
		`stdout={mcpOut}`
	)
	check(
		"mcp sends project warning to stderr",
		string.find(mcpErr, "warning:", 1, true) ~= nil,
		`stderr={mcpErr}`
	)
end

local function envWithPort(portValue: string?): { [string]: string }
	local env: { [string]: string } = {}
	for k, v in process.env do
		if type(v) == "string" and string.upper(k) ~= "UMBILICAL_PORT" then
			env[k] = v
		end
	end
	if portValue ~= nil then
		env.UMBILICAL_PORT = portValue
	end
	return env
end

local function startMockServer(
	onRequest: (req: net.ServeRequest) -> (number, { [string]: any })
): (number, net.ServeHandle)
	local seed = os.time() * 997 + math.floor((os.clock() % 1000) * 1000)
	local base = 36000 + (seed % 10000)
	for offset = 0, 200 do
		local port = base + offset
		local ok, handle = pcall(net.serve, port, {
			address = "http://127.0.0.1",
			handleRequest = function(req)
				local status, body = onRequest(req)
				return {
					status = status,
					headers = { ["content-type"] = "application/json" },
					body = serde.encode("json", body),
				}
			end,
		})
		if ok then
			return port, handle
		end
	end
	error("could not bind mock server port")
end

-- #23: explicit missing/broken PROJECT must fail instead of falling back to default port
do
	local stopCalled = false
	local mockPort, mockHandle = startMockServer(function(req)
		if req.path == "/stop" then
			stopCalled = true
		end
		return 200, { ok = true }
	end)
	local mainScript = pathLib.absolute("src/main.luau")
	local typoRes = process.exec(
		"lune",
		{ "run", mainScript, "stop", `{ROOT}/typo.project.json` },
		{ env = envWithPort(tostring(mockPort)) }
	)
	check(
		"stop with missing PROJECT fails instead of falling back",
		not typoRes.ok and not stopCalled,
		`ok={typoRes.ok}, stopCalled={stopCalled}, stderr={typoRes.stderr}`
	)

	local brokenProj = project("cli-broken-proj", {
		["default.project.json"] = "{ invalid json",
	})
	local statusBroken = process.exec(
		"lune",
		{ "run", mainScript, "status", brokenProj },
		{ env = envWithPort(tostring(mockPort)) }
	)
	check(
		"status with broken PROJECT fails instead of falling back",
		not statusBroken.ok,
		`stdout={statusBroken.stdout}, stderr={statusBroken.stderr}`
	)
	mockHandle:stop()
end

-- #13 & #14: test --open port resolution without PROJECT and auto-mode projectFile check
do
	local mainScript = pathLib.absolute("src/main.luau")
	local servedProjectFile = ""
	local evalCalls = 0
	local mockPort, mockHandle = startMockServer(function(req)
		if req.path == "/status" then
			return 200,
				{
					project = "Mock",
					projectFile = servedProjectFile,
					port = 0,
					clients = { { id = 1, client = "mock", inSync = true } },
				}
		elseif req.path == "/sync/wait" then
			return 200, { ok = true, status = { revision = 1, instances = 1, clients = { { id = 1 } } } }
		elseif req.path == "/eval" then
			evalCalls += 1
			return 200, { ok = true, result = { value = true, output = {}, seconds = 0.01 } }
		end
		return 404, { ok = false }
	end)

	local openProj = project("test-open-port", {
		["default.project.json"] = `\{ "name": "OpenProj", "servePort": {mockPort}, "tree": \{ "$className": "Folder" \} \}`,
	})
	local openDir = pathLib.parent(openProj)
	servedProjectFile = openProj

	-- #13: `umbilical test --open` without PROJECT uses cwd project's servePort
	local openRes = process.exec(
		"lune",
		{ "run", mainScript, "test", "--open", "--eval", "return true", "--json" },
		{ cwd = openDir, env = envWithPort(nil) }
	)
	local okOpenJson, openReport = pcall(serde.decode, "json" :: "json", openRes.stdout)
	check(
		"test --open without PROJECT resolves project servePort",
		openRes.ok and okOpenJson and openReport.mode == "open" and openReport.port == mockPort,
		`ok={openRes.ok}, stdout={openRes.stdout}, stderr={openRes.stderr}`
	)

	-- #13: `umbilical test --open` honors UMBILICAL_PORT when cwd has no project
	local emptyDir = pathLib.join(ROOT, "empty-cwd")
	fs.writeDir(emptyDir)
	local envOpenRes = process.exec(
		"lune",
		{ "run", mainScript, "test", "--open", "--eval", "return true", "--json" },
		{ cwd = emptyDir, env = envWithPort(tostring(mockPort)) }
	)
	local okEnvJson, envReport = pcall(serde.decode, "json" :: "json", envOpenRes.stdout)
	check(
		"test --open without PROJECT honors UMBILICAL_PORT",
		envOpenRes.ok and okEnvJson and envReport.mode == "open" and envReport.port == mockPort,
		`ok={envOpenRes.ok}, stdout={envOpenRes.stdout}, stderr={envOpenRes.stderr}`
	)

	-- #14: auto mode matches same project (even with backslash casing difference) -> uses open
	evalCalls = 0
	servedProjectFile = string.gsub(openProj, "/", "\\")
	local matchRes = process.exec(
		"lune",
		{ "run", mainScript, "test", openProj, "--eval", "return true", "--json" },
		{ env = envWithPort(nil) }
	)
	local okMatchJson, matchReport = pcall(serde.decode, "json" :: "json", matchRes.stdout)
	check(
		"test auto uses open Studio when served projectFile matches",
		matchRes.ok and okMatchJson and matchReport.mode == "open" and evalCalls == 1,
		`ok={matchRes.ok}, evalCalls={evalCalls}, stdout={matchRes.stdout}`
	)

	-- #14: auto mode detects different projectFile -> falls back to hidden (and says why on stderr)
	evalCalls = 0
	servedProjectFile = pathLib.join(ROOT, "other-project/default.project.json")
	local mismatchRes = process.exec(
		"lune",
		{ "run", mainScript, "test", openProj, "--eval", "return true", "--json" },
		{ env = envWithPort(nil) }
	)
	local okMismatchJson, mismatchReport = pcall(serde.decode, "json" :: "json", mismatchRes.stdout)
	check(
		"test auto does not use open Studio serving a different project",
		okMismatchJson
			and mismatchReport.mode == "hidden"
			and evalCalls == 0
			and string.find(mismatchRes.stderr, "serving", 1, true) ~= nil,
		`evalCalls={evalCalls}, stdout={mismatchRes.stdout}, stderr={mismatchRes.stderr}`
	)

	mockHandle:stop()
end

-- #24: unreadable/corrupt ClientAppSettings.json is left untouched with a warning
do
	local fakeBase = pathLib.join(ROOT, "fake-studio-root")
	local badSettingsPath: string
	local goodSettingsPath: string
	if platform.isWindows() or platform.isLinux() then
		local versionDir = pathLib.join(fakeBase, "Roblox/Versions/version-test")
		badSettingsPath = pathLib.join(versionDir, "ClientSettings/ClientAppSettings.json")
		fs.writeDir(pathLib.parent(badSettingsPath))
		fs.writeFile(pathLib.join(versionDir, "RobloxStudioBeta.exe"), "")

		local versionDir2 = pathLib.join(fakeBase, "Roblox/Versions/version-test2")
		goodSettingsPath = pathLib.join(versionDir2, "ClientSettings/ClientAppSettings.json")
		fs.writeDir(pathLib.parent(goodSettingsPath))
		fs.writeFile(pathLib.join(versionDir2, "RobloxStudioBeta.exe"), "")
	else
		local appDir = pathLib.join(fakeBase, "RobloxStudio.app")
		badSettingsPath = pathLib.join(appDir, "Contents/MacOS/ClientSettings/ClientAppSettings.json")
		fs.writeDir(pathLib.parent(badSettingsPath))
		fs.writeFile(pathLib.join(appDir, "Contents/MacOS/RobloxStudio"), "")

		local appDir2 = pathLib.join(fakeBase, "Applications/RobloxStudio.app")
		goodSettingsPath = pathLib.join(appDir2, "Contents/MacOS/ClientSettings/ClientAppSettings.json")
		fs.writeDir(pathLib.parent(goodSettingsPath))
		fs.writeFile(pathLib.join(appDir2, "Contents/MacOS/RobloxStudio"), "")
	end
	local originalBad = "{ not valid json // user comment\n"
	fs.writeFile(badSettingsPath, originalBad)

	local badWarnings: { string } = {}
	studioRunner.ensureThrottleFlags(fakeBase, function(msg)
		table.insert(badWarnings, msg)
	end)
	equal("corrupt ClientAppSettings.json is left untouched", fs.readFile(badSettingsPath), originalBad)
	check(
		"corrupt ClientAppSettings.json prints warning",
		#badWarnings == 1 and string.find(badWarnings[1], "leaving it untouched", 1, true) ~= nil,
		table.concat(badWarnings, "; ")
	)

	fs.writeFile(goodSettingsPath, '{"UserFlag":"KeepMe"}')
	studioRunner.ensureThrottleFlags(fakeBase, function(msg)
		table.insert(badWarnings, msg)
	end)
	local merged = serde.decode("json", fs.readFile(goodSettingsPath))
	equal("valid ClientAppSettings keeps user flag", merged.UserFlag, "KeepMe")
	equal(
		"valid ClientAppSettings adds throttle flag",
		merged.FFlagStudioDelayRenderThrottleOnFocusLoss,
		"True"
	)
end

-- sourcemapOnly mode produces identical sourcemap bytes to full snapshot (including .rbxmx fast scanner).
do
	for _, projPath in
		{
			"tests/fixtures/full/default.project.json",
			"tests/fixtures/models/default.project.json",
			"tests/fixtures/data/default.project.json",
		}
	do
		local fFull = vfsLib.new()
		local rFull, pFull = snapshot.fromProject(projPath, fFull)
		local smFull =
			sourcemap.encode(rFull, pFull.folder, { includeNonScripts = true, absolute = false }, fFull)

		local fFast = vfsLib.new()
		local rFast, pFast = snapshot.fromProject(projPath, fFast, { sourcemapOnly = true })
		local smFast =
			sourcemap.encode(rFast, pFast.folder, { includeNonScripts = true, absolute = false }, fFast)

		equal(`sourcemapOnly matches full snapshot ({projPath})`, smFast, smFull)
	end
end

-- dom.instantiate XML batching preserves exact Vector3/CFrame floats across multiple instances.
do
	local batchProj = project("dom-batch-xml", {
		["default.project.json"] = tree([[{
			"$className": "Folder",
			"A": { "$className": "Part", "$properties": { "Size": [0.123456789, 2, 3] } },
			"B": { "$className": "Part", "$properties": { "Size": [4, 0.987654321, 6] } }
		}]]),
	})
	local snap = snapshot.fromProject(batchProj)
	local inst = dom.instantiate(snap)
	local a = inst:FindFirstChild("A") :: any
	local b = inst:FindFirstChild("B") :: any
	check("dom batch XML preserves exact float on A", a ~= nil and math.abs(a.Size.X - 0.123456789) < 1e-6)
	check("dom batch XML preserves exact float on B", b ~= nil and math.abs(b.Size.Y - 0.987654321) < 1e-6)
end

-- incremental.applyEvents matches full snapshot across script, meta, init, and project changes.
do
	local incDir = ROOT .. "/inc-unit"
	if fs.isDir(incDir) then
		fs.removeDir(incDir)
	end
	fs.copy("tests/fixtures/full", incDir)
	local incProj = incDir .. "/default.project.json"
	local state = incremental.init(incProj)
	local t = treeLib.new(state.root)

	local function checkIncMatchesFull(label: string, events: { { kind: string, path: string } })
		local changed, newRoot = incremental.applyEvents(state, events)
		check(`incremental {label} changed`, changed)
		local patch = treeLib.update(t, newRoot)
		check(`incremental {label} produced patch`, patch ~= nil)
		local fullRoot = snapshot.fromProject(incProj)
		local fullTree = treeLib.new(fullRoot)
		local encInc = treeLib.encodeNode(t, t.root)
		local encFull = treeLib.encodeNode(fullTree, fullTree.root)
		local function buildIdPaths(node: any, path: string, out: { [string]: string })
			out[node.id] = path
			for _, ch in node.children do
				buildIdPaths(ch, `{path}.{ch.name}`, out)
			end
		end
		local incIdPaths: { [string]: string } = {}
		local fullIdPaths: { [string]: string } = {}
		buildIdPaths(encInc, encInc.name, incIdPaths)
		buildIdPaths(encFull, encFull.name, fullIdPaths)

		local function normalizeNode(node: any, idPaths: { [string]: string }): any
			node.id = nil
			for _, v in node.properties do
				if type(v) == "table" and type(v.Ref) == "string" then
					v.Ref = idPaths[v.Ref] or v.Ref
				end
			end
			for _, ch in node.children do
				normalizeNode(ch, idPaths)
			end
			return node
		end
		local function deepEq(a: any, b: any): boolean
			if type(a) ~= type(b) then
				return false
			elseif type(a) ~= "table" then
				return a == b
			end
			for k, v in a do
				if not deepEq(v, b[k]) then
					return false
				end
			end
			for k in b do
				if a[k] == nil then
					return false
				end
			end
			return true
		end
		check(
			`incremental {label} encoded tree matches full`,
			deepEq(normalizeNode(encInc, incIdPaths), normalizeNode(encFull, fullIdPaths))
		)
	end

	local utilPath = incDir .. "/src/shared/Util.luau"
	fs.writeFile(utilPath, "return 'inc-1'\n")
	checkIncMatchesFull("script edit", { { kind = "Changed", path = utilPath } })

	local newPath = incDir .. "/src/shared/NewInc.luau"
	fs.writeFile(newPath, "return 99\n")
	checkIncMatchesFull("script create", { { kind = "Created", path = newPath } })

	local metaPath = incDir .. "/src/shared/NewInc.meta.json"
	fs.writeFile(metaPath, '{ "attributes": { "Tag": "x" } }\n')
	checkIncMatchesFull("meta create", { { kind = "Created", path = metaPath } })

	fs.removeFile(newPath)
	checkIncMatchesFull("script delete", { { kind = "Deleted", path = newPath } })
end

-- A case-only rename on a case-sensitive file system (Linux; on Windows, a folder with case sensitivity turned
-- on): the watcher reports the old and the new name, which share one lower-case key (rojo#640).
do
	local caseDir = ROOT .. "/inc-case"
	if fs.isDir(caseDir) then
		fs.removeDir(caseDir)
	end
	fs.writeDir(caseDir)
	local caseSensitive = process.os == "linux"
	if process.os == "windows" then
		local nativeDir = string.gsub(caseDir, "/", "\\")
		caseSensitive = process.exec("fsutil.exe", { "file", "setCaseSensitiveInfo", nativeDir, "enable" }).ok
	end
	if not caseSensitive then
		print("note: no case-sensitive folder on this machine; the case-only rename test did not run")
	else
		local caseProj = caseDir .. "/default.project.json"
		fs.writeFile(
			caseProj,
			'{"name":"Case","tree":{"$className":"DataModel","ReplicatedStorage":{"$className":"ReplicatedStorage","Src":{"$path":"src"}}}}'
		)
		fs.writeDir(caseDir .. "/src")
		fs.writeDir(caseDir .. "/src/shared")
		fs.writeFile(caseDir .. "/src/shared/Util.luau", "return 1\n")
		local state = incremental.init(caseProj)
		fs.move(caseDir .. "/src/shared", caseDir .. "/src/Shared")
		local changed, newRoot = incremental.applyEvents(state, {
			{ kind = "Renamed", path = caseDir .. "/src/shared" },
			{ kind = "Renamed", path = caseDir .. "/src/Shared" },
		})
		local names: { string } = {}
		local src = newRoot.children[1] and newRoot.children[1].children[1]
		local srcChildren: { any } = if src then src.children else {}
		for _, child in srcChildren do
			table.insert(names, `{child.name}({#child.children})`)
		end
		check(
			"incremental case-only rename on a case-sensitive file system",
			changed and table.concat(names, ",") == "Shared(1)",
			`children of Src: {table.concat(names, ",")}`
		)
	end
end

-- #3: Non-finite numbers round-trip through JSON via sentinel strings across wire types.
do
	local Rw = roblox :: any
	local cases: { { name: string, val: any } } = {
		{ name = "Number inf", val = math.huge },
		{ name = "Number -inf", val = -math.huge },
		{ name = "Number nan", val = 0 / 0 },
		{ name = "Vector2 non-finite", val = Rw.Vector2.new(math.huge, -math.huge) },
		{ name = "Vector3 non-finite", val = Rw.Vector3.new(math.huge, -math.huge, 0 / 0) },
		{ name = "Color3 non-finite", val = Rw.Color3.new(math.huge, 0, -math.huge) },
		{ name = "CFrame non-finite", val = Rw.CFrame.new(math.huge, 0, -math.huge) },
		{ name = "UDim non-finite", val = Rw.UDim.new(math.huge, -math.huge) },
		{ name = "UDim2 non-finite", val = Rw.UDim2.new(math.huge, 1, -math.huge, 2) },
		{ name = "NumberRange non-finite", val = Rw.NumberRange.new(-math.huge, math.huge) },
		{ name = "Rect non-finite", val = Rw.Rect.new(-math.huge, 0, math.huge, 1) },
		{
			name = "NumberSequence non-finite",
			val = Rw.NumberSequence.new({
				Rw.NumberSequenceKeypoint.new(0, math.huge, 0),
				Rw.NumberSequenceKeypoint.new(1, -math.huge, 0),
			}),
		},
		{
			name = "ColorSequence non-finite",
			val = Rw.ColorSequence.new({
				Rw.ColorSequenceKeypoint.new(0, Rw.Color3.new(math.huge, 0, 0)),
				Rw.ColorSequenceKeypoint.new(1, Rw.Color3.new(0, -math.huge, 1)),
			}),
		},
		{
			name = "PhysicalProperties non-finite",
			val = Rw.PhysicalProperties.new(math.huge, 0.5, 0.5, 1, 1),
		},
		{
			name = "Ray non-finite",
			val = Rw.Ray.new(Rw.Vector3.new(math.huge, 0, 0), Rw.Vector3.new(0, -math.huge, 0)),
		},
	}
	check("wire.canEncode nan", wire.canEncode(0 / 0, "Value"))
	for _, c in cases do
		local encoded = wire.encode(c.val)
		local jsonText = serde.encode("json", encoded)
		check(`{c.name} JSON has no null`, string.find(jsonText, "null", 1, true) == nil, jsonText)
		local wireVal = wire.decode(serde.decode("json", jsonText))
		check(`{c.name} JSON round-trip`, wire.equal(wireVal, c.val), jsonText)
	end
	local attrMap =
		{ Inf = math.huge, NegInf = -math.huge, Nan = 0 / 0, Vec = Rw.Vector3.new(math.huge, 1, 2) }
	local attrJson = serde.encode("json", wire.encode(attrMap, "Attributes"))
	local attrDec = wire.decode(serde.decode("json", attrJson))
	check("Attributes non-finite round-trip", wire.equal(attrDec, attrMap), attrJson)
end

-- #4: Non-UTF-8 files fail with a clear UTF-8 error (no traceback) across text middlewares and build.
do
	local mainScript = pathLib.absolute("src/main.luau")
	local badBytes = "\255\254bad"
	for _, ext in { "txt", "luau", "json", "model.json", "csv", "toml", "yaml" } do
		local dir = pathLib.join(ROOT, `bad-utf8-{ext}`)
		if fs.isDir(dir) then
			fs.removeDir(dir)
		end
		fs.writeDir(dir .. "/src")
		local projPath = dir .. "/default.project.json"
		fs.writeFile(projPath, '{ "name": "BadUtf8", "tree": { "$path": "src" } }\n')
		fs.writeFile(`{dir}/src/Bad.{ext}`, badBytes)

		local okSnap, snapErr = pcall(function(): any
			return (snapshot.fromProject(projPath))
		end)
		check(
			`snapshot invalid UTF-8 .{ext} fails cleanly`,
			not okSnap and string.find(tostring(snapErr), "UTF-8", 1, true) ~= nil,
			tostring(snapErr)
		)

		local buildRes =
			process.exec("lune", { "run", mainScript, "build", projPath, "-o", `{dir}/out.rbxm` })
		check(
			`build invalid UTF-8 .{ext} reports clear error without traceback`,
			not buildRes.ok
				and string.find(buildRes.stderr, "UTF-8", 1, true) ~= nil
				and string.find(buildRes.stderr, "stack traceback", 1, true) == nil,
			buildRes.stderr
		)
	end
end

-- #9: watcher.watchRoots falls back to nearest existing ancestor for missing external parents and sorts deterministically.
do
	local projDir = pathLib.join(ROOT, "watch-roots-proj")
	fs.writeDir(projDir)
	local missingLeaf = pathLib.join(ROOT, "missing-ext-root/nested/Opt.luau")
	local extA = pathLib.join(ROOT, "ext-a")
	local extB = pathLib.join(ROOT, "ext-b")
	fs.writeDir(extA)
	fs.writeDir(extB)
	local roots = watcher.watchRoots({
		missingLeaf,
		pathLib.join(extB, "B.luau"),
		pathLib.join(extA, "A.luau"),
	}, projDir)
	local expectedAncestor = string.lower(ROOT)
	check(
		"watchRoots resolves missing external parent to nearest existing ancestor without failing",
		#roots == 1 and string.lower(roots[1]) == expectedAncestor,
		table.concat(roots, ", ")
	)

	-- With only existing external folders, watchRoots returns projectDir followed by sorted external folders.
	local roots2 = watcher.watchRoots({ pathLib.join(extB, "B.luau"), pathLib.join(extA, "A.luau") }, projDir)
	check(
		"watchRoots returns deterministic sorted external roots",
		#roots2 == 3
			and string.lower(roots2[1]) == string.lower(projDir)
			and string.lower(roots2[2]) == string.lower(extA)
			and string.lower(roots2[3]) == string.lower(extB),
		table.concat(roots2, ", ")
	)

	-- An external folder keeps its spelling: in lower case, Linux would find no such folder and watch an ancestor.
	local extUpper = pathLib.join(ROOT, "Ext-Upper")
	fs.writeDir(extUpper)
	local roots3 = watcher.watchRoots({ pathLib.join(extUpper, "Lib.luau") }, projDir)
	check(
		"watchRoots keeps the spelling of an external folder",
		#roots3 == 2 and roots3[2] == extUpper,
		table.concat(roots3, ", ")
	)
end

-- Platform layer basics
do
	if platform.isWindows() then
		equal("platform.exeSuffix windows", platform.exeSuffix(), ".exe")
		local forced = process.env.UMBILICAL_TARGET
		equal(
			"platform.target windows",
			platform.target(),
			if forced and forced ~= "" then forced else `windows-{process.arch}`
		)
		equal("platform.nativePath windows", platform.nativePath("C:/a/b"), "C:\\a\\b")
		check("platform.pathsEqual windows case", platform.pathsEqual("C:/A/B", "c:\\a\\b"))
	elseif platform.isMacOS() then
		equal("platform.exeSuffix macos", platform.exeSuffix(), "")
		equal("platform.target macos", platform.target(), `macos-{process.arch}`)
		equal("platform.nativePath macos", platform.nativePath("/a/b"), "/a/b")
		check(
			"platform.cacheDir macos",
			string.find(platform.cacheDir(), "Library/Caches/Umbilical", 1, true) ~= nil
		)
		check("platform.pathsEqual macos exact", platform.pathsEqual("/a/b", "/a/b"))
		check("platform.pathsEqual macos case", not platform.pathsEqual("/a/B", "/a/b"))
	elseif platform.isLinux() then
		equal("platform.exeSuffix linux", platform.exeSuffix(), "")
		equal("platform.target linux", platform.target(), `linux-{process.arch}`)
		check("platform.cacheDir linux", string.find(platform.cacheDir(), "umbilical", 1, true) ~= nil)
		check("platform.pathsEqual linux case", not platform.pathsEqual("/a/B", "/a/b"))
		check("platform cannot launch Studio on linux", not platform.canLaunchStudio())
		equal("platform finds no Studio to launch on linux", platform.findStudioExecutable(), nil)
	end
	check("platform.target is a release target", table.find(release.TARGETS, platform.target()) ~= nil)
	-- Studio under Wine (Vinegar): installs and the plugins folder come from a prefix's Windows user.
	do
		local fake = pathLib.absolute(`build/unit-wine-{os.time()}`)
		local version = pathLib.join(fake, "Roblox/Versions/version-abc")
		fs.writeDir(version)
		fs.writeFile(pathLib.join(version, "RobloxStudioBeta.exe"), "")
		if platform.isLinux() then
			local installs = platform.studioInstalls(fake)
			check(
				"platform finds a Wine install of Studio",
				#installs == 1 and installs[1].name == "version-abc",
				tostring(#installs)
			)
		end
		fs.removeDir(fake)
	end
	-- UMBILICAL_STUDIO_PLUGINS chooses the plugins folder on every OS.
	do
		local before = process.env.UMBILICAL_STUDIO_PLUGINS
		process.env.UMBILICAL_STUDIO_PLUGINS = "/somewhere/Plugins"
		equal("UMBILICAL_STUDIO_PLUGINS wins", platform.studioPluginsFolder(), "/somewhere/Plugins")
		process.env.UMBILICAL_STUDIO_PLUGINS = before
	end
	check("platform.cacheDir non-empty", platform.cacheDir() ~= "")
	check("platform.homeDir non-empty", platform.homeDir() ~= "")
	check("platform.tempDir non-empty", platform.tempDir() ~= "")
end

-- Release layout (scripts/lib/release.luau): changelog guards, notes and the zip check
do
	local changelog = table.concat({
		"# Changelog",
		"",
		"## [0.4.0] - Unreleased",
		"",
		"Next things.",
		"",
		"### Added",
		"- A thing that is long enough to be",
		"  wrapped.",
		"",
		"## [0.3.0] - 2026-12-02",
		"",
		"Old",
		"things.",
		"",
		"### Fixed",
		"- A bug.",
		"",
		"## [0.2.0] - 2026-12-01",
		"",
		"### Fixed",
		"- No summary.",
		"",
		"## [0.1.0] - 2026-12-01",
		"",
		"First.",
		"",
		"### Added",
		"- All.",
		"",
		"[0.1.0]: https://example.com",
	}, "\r\n")
	local function problem(version: string, tagged: boolean): string
		local _, message = release.section(changelog, version, tagged)
		return message or "ok"
	end
	local function refused(name: string, version: string, tagged: boolean, expected: string)
		local message = problem(version, tagged)
		check(name, string.find(message, expected, 1, true) ~= nil, message)
	end
	equal("release latest version", release.latestVersion(changelog), "0.4.0")
	refused("release unreleased on a tag", "0.4.0", true, "needs its release date")
	equal("release unreleased dry run", problem("0.4.0", false), "ok")
	equal("release dated on a tag", problem("0.3.0", true), "ok")
	refused("release missing section", "0.5.0", false, 'no section "## [0.5.0]"')
	refused("release no summary", "0.2.0", false, "needs a one-line summary")
	refused("release no prefix match", "0.3", false, "no section")

	local old = release.section(changelog, "0.3.0", true) :: release.Section
	equal("release summary", old.summary, "Old things.")
	equal("release body", old.body, "### Fixed\n- A bug.")
	equal("release previous", old.previous, "0.2.0")
	local first = release.section(changelog, "0.1.0", true) :: release.Section
	equal("release first has no previous", first.previous, nil)
	equal("release body without link definitions", first.body, "### Added\n- All.")
	check(
		"release first compare link",
		string.find(release.compareLink("0.1.0", nil), "/commits/v0.1.0", 1, true) ~= nil
	)
	local new = release.section(changelog, "0.4.0", false) :: release.Section
	equal("release body unwrapped", new.body, "### Added\n- A thing that is long enough to be wrapped.")

	local notes = release.render("<!-- note -->\n{{summary}}\n\n```\na\nb\n```\n\n{{compare}}\n", new)
	equal(
		"release render",
		notes,
		"Next things.\n\n```\na\nb\n```\n\n[v0.3.0...v0.4.0](https://github.com/arthurffht/umbilical/compare/v0.3.0...v0.4.0)\n"
	)
	local unknown, why = release.render("{{nope}}", new)
	check("release unknown placeholder", unknown == nil and string.find(why or "", "nope") ~= nil, why)

	-- The committed changelog and template render for the version being built and for the next one.
	local committed = fs.readFile("CHANGELOG.md")
	local template = fs.readFile("docs/release-notes.md")
	local version = string.match(fs.readFile("src/main.luau"), 'local VERSION = "([^"]+)"') :: string
	for _, of in { version, release.latestVersion(committed) :: string } do
		local found, message = release.section(committed, of, false)
		check(`release committed section {of}`, found ~= nil, message)
		if found then
			local text, renderProblem = release.render(template, found)
			check(`release committed notes {of}`, text ~= nil, renderProblem)
			check(
				`release committed notes {of} name every asset`,
				text ~= nil
					and string.find(text, release.pluginName(of), 1, true) ~= nil
					and string.find(text, release.SUMS, 1, true) ~= nil
			)
			for _, target in release.TARGETS do
				check(
					`release committed notes {of} name {target}`,
					text ~= nil and string.find(text, release.zipName(of, target), 1, true) ~= nil
				)
			end
		end
	end

	-- A hand-written zip with stored, empty entries
	local function zipOf(names: { string }): string
		local locals, central = "", ""
		for _, name in names do
			local offset = #locals
			locals ..= "PK\3\4" .. string.pack("<I2I2I2I4I4I4I4I2I2", 20, 0, 0, 0, 0, 0, 0, #name, 0) .. name
			central ..= "PK\1\2" .. string.pack(
				"<I2I2I2I2I4I4I4I4I2I2I2I2I2I4I4",
				20,
				20,
				0,
				0,
				0,
				0,
				0,
				0,
				#name,
				0,
				0,
				0,
				0,
				0,
				offset
			) .. name
		end
		return locals
			.. central
			.. "PK\5\6"
			.. string.pack("<I2I2I2I2I4I4I2", 0, 0, #names, #names, #central, #locals, 0)
	end
	equal(
		"release zip complete",
		release.zipProblem(zipOf({ "README.txt", "umbilical.exe", "LICENSE" }), "windows-x86_64"),
		nil
	)
	check(
		"release zip missing a file",
		release.zipProblem(zipOf({ "umbilical", "LICENSE" }), "macos-aarch64") ~= nil
	)
	check(
		"release zip nested executable",
		release.zipProblem(zipOf({ "stage/umbilical", "LICENSE", "README.txt" }), "macos-aarch64") ~= nil
	)
	check("release not a zip", release.zipList("hello") == nil)
	equal(
		"release zip of windows on arm",
		release.zipProblem(zipOf({ "README.txt", "umbilical.exe", "LICENSE" }), "windows-aarch64"),
		nil
	)
	equal(
		"release zip of linux",
		release.zipProblem(zipOf({ "README.txt", "umbilical", "LICENSE" }), "linux-x86_64"),
		nil
	)
	equal("release ships six platforms", #release.TARGETS, 6)
	equal("release assets: six zips and the plugin", #release.assets("1.0.0"), 7)
	for _, target in release.TARGETS do
		check(`release describes {target}`, release.TARGET_INFO[target] ~= nil)
		check(
			`release readme of {target} names the system`,
			string.find(release.zipReadme("1.0.0", target), release.TARGET_INFO[target].system, 1, true)
					~= nil
				or release.TARGET_INFO[target].status == "Tested"
		)
	end
end

-- The status icon (src/lib/tray.luau); tests/native.luau, serve.luau and watch.luau drive it.
equal("tray on by default", trayLib.mode(false, {}), "on")
equal("tray off with --no-tray", trayLib.mode(true, {}), "off")
equal("tray off with UMBILICAL_NO_TRAY", trayLib.mode(false, { UMBILICAL_NO_TRAY = "1" }), "off")
equal("tray on with UMBILICAL_NO_TRAY=0", trayLib.mode(false, { UMBILICAL_NO_TRAY = "0" }), "on")
equal("tray off on CI", trayLib.mode(false, { CI = "true" }), "off")
equal("tray on with an empty CI", trayLib.mode(false, { CI = "" }), "on")
equal("tray test mode even on CI", trayLib.mode(false, { CI = "true", UMBILICAL_TRAY_TEST = "x" }), "test")
equal("tray test mode yields to --no-tray", trayLib.mode(true, { UMBILICAL_TRAY_TEST = "x" }), "off")
do
	-- An error message cut inside a multi-byte character, or not UTF-8 at all, still encodes.
	local long = string.rep("a", 999) .. "é and more"
	local line = trayLib.encode({ state = "error", project = "P", error = long }, "broken")
	local state: any = serde.decode("json", line)
	equal("tray cuts a long message at a character", state.error, string.rep("a", 999))
	equal("tray asks for a notification", state.notify, "broken")
	local bad: any = serde.decode(
		"json",
		trayLib.encode({ state = "error", project = "P", error = "\xFF\xFE\xFD\xFC\xFB" })
	)
	equal("tray replaces a message that is not UTF-8", bad.error, "the message is not valid UTF-8")
end

-- Remembered sync (plugin/Trust.luau): when a published place may sync without a click
do
	local binding = {
		projectId = "aaaa",
		project = "Game",
		savedAt = 1,
		roots = { "ReplicatedStorage" },
		openDigest = "00000001",
		lastDigest = "00000002",
	}
	local start, why = Trust.decide(nil, "aaaa", "00000001")
	check("trust: nothing remembered asks, with no reason", not start and why == nil)
	start = Trust.decide(binding, "aaaa", "00000001")
	check("trust: same project, place as it opened last time starts", start)
	start = Trust.decide(binding, "aaaa", "00000002")
	check("trust: same project, place as the last sync left it starts", start)
	start, why = Trust.decide(binding, "bbbb", "00000001")
	check(
		"trust: another checkout asks",
		not start and why ~= nil and string.find(why, "checkout", 1, true) ~= nil
	)
	start, why = Trust.decide(binding, nil, "00000001")
	check("trust: an old server without projectId asks", not start and why ~= nil)
	start, why = Trust.decide(binding, "aaaa", "00000003")
	check(
		"trust: a changed place asks",
		not start and why ~= nil and string.find(why, "changed", 1, true) ~= nil
	)
	start, why =
		Trust.decide({ projectId = "aaaa", project = "Game", savedAt = 1, roots = {} }, "aaaa", "00000001")
	check("trust: no digests asks", not start and why ~= nil and string.find(why, "record", 1, true) ~= nil)

	local stored = Trust.with(nil, "1:2", binding)
	local back = Trust.binding(stored, "1:2")
	check(
		"trust: a binding round-trips",
		back ~= nil and back.projectId == "aaaa" and back.lastDigest == "00000002"
	)
	check("trust: other places have no binding", Trust.binding(stored, "1:3") == nil)
	check(
		"trust: a malformed binding is ignored",
		Trust.binding({ ["1:2"] = { projectId = 5 } }, "1:2") == nil
	)
	check(
		"trust: forgetting removes the binding",
		Trust.binding(Trust.with(stored, "1:2", nil), "1:2") == nil
	)

	check("trust: hash is stable", Trust.hash("print('hi')") == Trust.hash("print('hi')"))
	check("trust: hash sees a one-byte change", Trust.hash("print('hi')") ~= Trust.hash("print('hj')"))
	check("trust: hash sees the tail bytes", Trust.hash("abcdE") ~= Trust.hash("abcdF"))
	check("trust: hash stays a 32-bit value", Trust.hash(string.rep("\255", 4097)) < 4294967296)

	local function place(order: { string }, source: string): any
		local service = roblox.Instance.new("Folder")
		service.Name = "ReplicatedStorage"
		for _, name in order do
			local module = roblox.Instance.new("ModuleScript")
			module.Name = name
			module.Source = if name == "Score" then source else "return {}"
			module.Parent = service
		end
		return service
	end
	local a = Trust.digest({ place({ "Score", "Util" }, "return 1") })
	check("trust: digest ignores child order", a == Trust.digest({ place({ "Util", "Score" }, "return 1") }))
	check(
		"trust: digest sees an edited script",
		a ~= Trust.digest({ place({ "Score", "Util" }, "return 2") })
	)
	check(
		"trust: digest sees a renamed instance",
		a ~= Trust.digest({ place({ "Score", "Tools" }, "return 1") })
	)
	check("trust: digest is 8 hex characters", string.match(a, "^%x%x%x%x%x%x%x%x$") ~= nil)
end

-- A failing test result names the checks that failed, not only that it failed
do
	local passedOk, none = testLib.valuePassed({ ok = true, passed = 3, failed = 0, failures = {} })
	check("test result: all passed", passedOk and none == nil)
	local ok, reason = testLib.valuePassed({
		ok = false,
		passed = 4,
		failed = 2,
		failures = { "streakBonus(3): expected 1, got 0", "streakBonus(6): expected 2, got 1" },
	})
	equal(
		"test result: lists each failure",
		reason,
		"2 test(s) failed\nstreakBonus(3): expected 1, got 0\nstreakBonus(6): expected 2, got 1"
	)
	check("test result: failing is not ok", not ok)
	local many = {}
	for i = 1, 12 do
		table.insert(many, `check {i}`)
	end
	local _, long = testLib.valuePassed({ failed = 12, failures = many })
	local lines = string.split(long :: string, "\n")
	equal("test result: at most 10 failures, then a count", #lines, 12)
	equal("test result: the rest is counted", lines[12], "... and 2 more")
	local _, note = testLib.valuePassed({ ok = false, note = "no *.spec ModuleScripts found" })
	equal("test result: a note without failures is kept", note, "no *.spec ModuleScripts found")
end

-- The name and icon of the native helper (umbilical.exe is checked right after it is built, by
-- `tests/native.luau --exe`)
if platform.isWindows() then
	identity.windows(check, "umbilical-native.exe", native.devExecutablePath(), "umbilical-native.exe")
elseif platform.isMacOS() then
	identity.macBundle(check, native.extractCached())
end

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	process.exit(1)
end
