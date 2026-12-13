--!strict
-- Takes the README screenshots of the Studio plugin (assets/screens/*.png) from a real Roblox Studio (Windows only).
--
--   lune run scripts/screenshots.luau
--
-- Builds and installs the plugin, serves a copy of FirstFix, opens it in a Studio whose windows are parked off
-- screen (scripts/capture-window.ps1: your own Studio windows are never touched), plays scenes on the panel through
-- tests/studio/screens.luau (theme, tabs, errors, pause) and captures the panel's floating window at several sizes.
-- The scene script restores your Studio theme before it quits.

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local dom = require("../src/lib/dom")
local pathLib = require("../src/lib/path")
local snapshotLib = require("../src/lib/snapshot")
local studioRunner = require("../src/lib/studio_runner")

if process.os ~= "windows" then
	print("screenshots: Windows only")
	process.exit(1)
end
local studioExe = studioRunner.findStudioExecutable()
if not studioExe then
	print("screenshots: Roblox Studio is not installed")
	process.exit(1)
end

local SERVER_PORT = 35600 + (os.time() % 300)
local HARNESS_PORT = SERVER_PORT + 1
local WORK = pathLib.absolute("build/screens")
local ROOT = WORK .. "/first-fix"
local OUT = pathLib.absolute("assets/screens")

local function step(text: string)
	print("screenshots: " .. text)
end

local function powershell(args: { string }): process.ExecResult
	local full = { "-NoProfile", "-ExecutionPolicy", "Bypass" }
	table.move(args, 1, #args, #full + 1, full)
	return process.exec("powershell", full)
end

-- 1. A copy of the sample ----------------------------------------------------------------------------------------

if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
fs.writeDir(WORK)

local function write(file: string, contents: string)
	local full = ROOT .. "/" .. file
	local parent = pathLib.parent(full)
	if not fs.isDir(parent) then
		fs.writeDir(parent)
	end
	fs.writeFile(full, contents)
end

local SAMPLE = "examples/first-fix"
local SCORE = "src/shared/Score.luau"
local project = serde.decode("json", fs.readFile(SAMPLE .. "/default.project.json"))
project.servePort = SERVER_PORT
write("default.project.json", serde.encode("json", project, true))
for _, file in { SCORE, "src/shared/Score.spec.luau", "src/server/init.server.luau" } do
	write(file, fs.readFile(SAMPLE .. "/" .. file))
end

-- 2. Server, place, harness --------------------------------------------------------------------------------------

local built = process.exec("lune", { "run", "scripts/plugin.luau" })
assert(built.ok, built.stdout .. built.stderr)
local installed = process.exec("lune", { "run", "src/main.luau", "plugin", "install" })
assert(installed.ok, installed.stdout .. installed.stderr)
step("plugin installed")

local server = process.create("lune", {
	"run",
	pathLib.absolute("src/main.luau"),
	"serve",
}, { cwd = ROOT, env = { UMBILICAL_NO_TRAY = "1" } })
-- Its output, for the terminal in the README's banner (scripts/readme-art.luau).
local serveLog: { string } = {}
task.spawn(function()
	while true do
		local chunk = server.stdout:read()
		if chunk == nil or chunk == "" then
			break
		end
		table.insert(serveLog, chunk)
	end
end)

local function postJson(url: string, body: { [string]: any }): any
	local request: net.FetchParams = {
		url = url,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = serde.encode("json", body),
	}
	local ok, response = pcall(net.request, request)
	if not ok then
		return nil
	end
	local decoded, value = pcall(serde.decode, "json" :: "json", response.body)
	return if decoded then value else nil
end

local function status(): any
	local ok, response = pcall(net.request, `http://127.0.0.1:{SERVER_PORT}/status`)
	if ok and response.ok then
		return serde.decode("json", response.body)
	end
	return nil
end

local waited = os.clock()
while not status() and os.clock() - waited < 20 do
	task.wait(0.1)
end
step(`serving the demo project on port {SERVER_PORT}`)

-- The place pins the demo server's port first, so your own Studio never connects to it.
local placeRoot = snapshotLib.fromProject(ROOT .. "/default.project.json")
local game = roblox.deserializePlace(dom.serialize(placeRoot, "rbxl"))
local workspaceService = (game :: any):GetService("Workspace")
workspaceService:SetAttribute("UmbilicalPort", SERVER_PORT)
workspaceService:SetAttribute("UmbilicalOpenWidget", true)
local PLACE = WORK .. "/FirstFix.rbxl"
fs.writeFile(PLACE, roblox.serializePlace(game))

type Scene = { id: number, actions: { any }, settle: number? }
local current: Scene = { id = 0, actions = {} }
local acks: { [number]: any } = {}
local done = false
local harness = net.serve(HARNESS_PORT, {
	address = "http://127.0.0.1",
	handleRequest = function(request)
		if request.path == "/scene" then
			if done then
				return { status = 200, body = '{"done":true}' }
			end
			return { status = 200, body = serde.encode("json", current) }
		elseif request.path == "/ack" and request.method == "POST" then
			local ack = serde.decode("json", request.body)
			acks[ack.id] = ack
			return { status = 200, body = "{}" }
		end
		return { status = 404, body = "" }
	end,
})

local parker: process.ChildProcess? = nil

-- Stops the server, the harness and the window parker; Studio quits by itself once the scene script sees `done`.
local function finish(code: number, message: string): never
	step(message)
	done = true
	task.wait(1)
	if parker then
		parker:kill()
	end
	postJson(`http://127.0.0.1:{SERVER_PORT}/stop`, {})
	harness:stop()
	return process.exit(code)
end

local function scene(actions: { any }, settle: number?): any
	current = { id = current.id + 1, actions = actions, settle = settle }
	local started = os.clock()
	while acks[current.id] == nil and os.clock() - started < 60 do
		task.wait(0.1)
	end
	if acks[current.id] == nil then
		finish(1, `Studio stopped answering (scene {current.id}); see its log in %LOCALAPPDATA%\Roblox\logs`)
	end
	return acks[current.id]
end

-- 3. Studio, parked off screen -----------------------------------------------------------------------------------

local existing = powershell({
	"-Command",
	"(Get-Process RobloxStudioBeta -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }) -join ','",
})
local EXCLUDE = string.gsub(existing.stdout, "%s", "")
parker = process.create("powershell", {
	"-NoProfile",
	"-ExecutionPolicy",
	"Bypass",
	"-File",
	"scripts/capture-window.ps1",
	"-Park",
	"-Exclude",
	if EXCLUDE == "" then "0" else EXCLUDE,
	"-Seconds",
	"900",
})
local sceneScript =
	string.gsub(fs.readFile("tests/studio/screens.luau"), "__HARNESS_PORT__", tostring(HARNESS_PORT))
fs.writeFile(WORK .. "/screens.luau", sceneScript)
local studio = process.create(studioExe :: string, {
	"--task",
	"RunScript",
	"--localPlaceFile",
	PLACE,
	"--runScriptFile",
	WORK .. "/screens.luau",
	"--outputFile",
	WORK .. "/studio-output.log",
	"--quitAfterExecution",
})
scene({ { kind = "open" } }, 1)
step("Studio is up")

-- The panel floats in a window without a title: it is the one that appears when the widget is shown again.
local function windows(): { [string]: number }
	local result = powershell({
		"-File",
		"scripts/capture-window.ps1",
		"-List",
		"-Exclude",
		if EXCLUDE == "" then "0" else EXCLUDE,
	})
	local found: { [string]: number } = {}
	for handle, width, height in string.gmatch(result.stdout, "(%d+) (%d+) (%d+)") do
		found[handle] = (tonumber(width) :: number) * (tonumber(height) :: number)
	end
	return found
end
scene({ { kind = "hide" } }, 1)
local hidden = windows()
scene({ { kind = "open" } }, 1)
local PANEL: string? = nil
local largest = 0
for handle, area in windows() do
	if hidden[handle] == nil and area > largest then
		PANEL, largest = handle, area
	end
end
if not PANEL then
	finish(1, "the Umbilical panel is docked in Studio's main window: make it float, then run this again")
end
step(`panel window {PANEL}`)

local function acked(revision: number): boolean
	local s = status()
	for _, client in (if s then s.clients else {}) do
		if (client.ackedRevision or 0) >= revision then
			return true
		end
	end
	return false
end

local function settle()
	postJson(`http://127.0.0.1:{SERVER_PORT}/sync/wait`, { timeout = 15 })
	task.wait(0.4)
end

if not fs.isDir(OUT) then
	fs.writeDir(OUT)
end
-- Resizes the panel's window, asks the panel for its size and captures the panel alone, without Studio's window
-- frame (whose colours follow Studio's own theme, not the panel's TestTheme).
local function capture(name: string, width: number, height: number)
	local window = { "-File", "scripts/capture-window.ps1", "-Handle", PANEL :: string, "-Exclude" }
	table.insert(window, if EXCLUDE == "" then "0" else EXCLUDE)
	local resize = table.clone(window)
	table.move({ "-Width", tostring(width), "-Height", tostring(height) }, 1, 4, #resize + 1, resize)
	local resized = powershell(resize)
	if not resized.ok then
		finish(1, `resize for {name} failed: {resized.stderr}`)
	end
	local size = scene({ { kind = "size" } }, 0.5).results[1]
	local shot = table.clone(window)
	local crop = {
		"-Out",
		`{OUT}/{name}.png`,
		"-ContentWidth",
		tostring(size[1]),
		"-ContentHeight",
		tostring(size[2]),
		"-Expect",
		if string.find(name, "dark", 1, true) then "dark" else "light",
	}
	table.move(crop, 1, #crop, #shot + 1, shot)
	local result = powershell(shot)
	if not result.ok then
		finish(1, `capture {name} failed: {result.stderr}`)
	end
	local message = string.gsub(result.stdout, "%s+$", "")
	step(message)
end

-- 4. Scenes ------------------------------------------------------------------------------------------------------

-- Show the sample's actual one-line fix in Studio's Activity tab.
scene({ { kind = "port", port = SERVER_PORT } }, 1)
local connectWait = os.clock()
while not acked(1) and os.clock() - connectWait < 60 do
	task.wait(0.2)
end
settle()
if not acked(1) then
	finish(1, "Studio did not sync the initial FirstFix project")
end
scene({ { kind = "click", target = "Clear" } })
local fixed, edits = string.gsub(fs.readFile(ROOT .. "/" .. SCORE), "%(streak %- 1%) // 3", "streak // 3")
assert(edits == 1, "FirstFix must have one streak bonus edit")
write(SCORE, fixed)
settle()
if not acked(2) then
	finish(1, "Studio did not acknowledge the Score.luau edit")
end

local inSync =
	process.exec("lune", { "run", "src/main.luau", "status", "--wait", "--port", tostring(SERVER_PORT) })
fs.writeFile(`{OUT}/status.txt`, inSync.stdout)

scene({ { kind = "theme", name = "Dark" }, { kind = "click", target = "TabActivity" } }, 1.2)
capture("panel-dark", 340, 470)
scene({ { kind = "theme", name = "Light" } }, 1.2)
capture("panel-light", 340, 470)
scene({ { kind = "click", target = "TabHistory" }, { kind = "expandHistory" } }, 0.8)
capture("fix-light", 340, 342)
capture("wide-light", 820, 300)
scene({ { kind = "theme", name = "Dark" } }, 1.2)
capture("fix-dark", 340, 342)
capture("wide-dark", 820, 300)

-- An apply error: Studio refuses a script Source of 200,000 characters.
write("src/shared/Generated.luau", string.rep("--x\n", 50000))
settle()
scene({ { kind = "click", target = "TabErrors" } }, 0.8)
capture("narrow-dark", 250, 500)
scene({ { kind = "theme", name = "Light" } }, 1.2)
capture("narrow-light", 250, 500)
fs.removeFile(ROOT .. "/src/shared/Generated.luau")
settle()

-- Paused, with changes waiting.
scene({ { kind = "click", target = "TabActivity" }, { kind = "click", target = "PauseBtn" } }, 0.6)
write(SCORE, fixed .. "\n-- Scoring rules for Lantern Run.\n")
task.wait(1)
write("src/shared/Coins.luau", "return { gold = 5, silver = 2 }\n")
task.wait(1.2)
scene({}, 0.4)
capture("paused-light", 340, 260)
scene({ { kind = "theme", name = "Dark" } }, 1.2)
capture("paused-dark", 340, 260)
scene({ { kind = "click", target = "PauseBtn" } }, 1)

-- 5. Close --------------------------------------------------------------------------------------------------------

done = true
local closing = os.clock()
while os.clock() - closing < 60 do
	local alive = powershell({
		"-Command",
		"(Get-Process RobloxStudioBeta -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }) -join ','",
	})
	if string.gsub(alive.stdout, "%s", "") == EXCLUDE then
		break
	end
	task.wait(0.5)
end
local _ = studio
fs.writeFile(`{OUT}/serve.log`, table.concat(serveLog))
finish(0, `done: {OUT}`)
