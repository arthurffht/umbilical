--!strict
-- Takes the README screenshots of the Studio plugin (assets/screens/*.png) from a real Roblox Studio (Windows only).
--
--   lune run scripts/screenshots.luau
--
-- Builds and installs the plugin, serves a small demo project, opens it in a Studio whose windows are parked off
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
local ROOT = WORK .. "/skyline"
local OUT = pathLib.absolute("assets/screens")

local function step(text: string)
	print("screenshots: " .. text)
end

local function powershell(args: { string }): process.ExecResult
	local full = { "-NoProfile", "-ExecutionPolicy", "Bypass" }
	table.move(args, 1, #args, #full + 1, full)
	return process.exec("powershell", full)
end

-- 1. A small demo project ----------------------------------------------------------------------------------------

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

write(
	"default.project.json",
	serde.encode("json", {
		name = "Skyline",
		tree = {
			["$className"] = "DataModel",
			ReplicatedStorage = { Shared = { ["$path"] = "src/shared" } },
			ServerScriptService = { Server = { ["$path"] = "src/server" } },
			StarterPlayer = { StarterPlayerScripts = { Client = { ["$path"] = "src/client" } } },
		},
	}, true)
)
local MODULES = {
	"src/shared/Config.luau",
	"src/shared/Signal.luau",
	"src/shared/Promise.luau",
	"src/shared/Util/Math.luau",
	"src/shared/Util/Table.luau",
	"src/shared/Util/Strings.luau",
	"src/shared/Net/Remotes.luau",
	"src/shared/Net/Middleware.luau",
	"src/shared/Track/Checkpoints.luau",
	"src/shared/Track/Layout.luau",
	"src/server/Services/RaceService.luau",
	"src/server/Services/DataService.luau",
	"src/server/Services/LeaderboardService.luau",
	"src/server/Services/MatchmakingService.luau",
	"src/client/Controllers/CameraController.luau",
	"src/client/Controllers/InputController.luau",
	"src/client/Controllers/HudController.luau",
	"src/client/UI/Speedometer.luau",
	"src/client/UI/Minimap.luau",
	"src/client/UI/Results.luau",
}
for _, file in MODULES do
	write(file, `-- {pathLib.fileName(file)}\nreturn \{\}\n`)
end
write("src/server/Main.server.luau", "print('Skyline server')\n")
write("src/client/Main.client.luau", "print('Skyline client')\n")

-- 2. Server, place, harness --------------------------------------------------------------------------------------

process.exec("lune", { "run", "scripts/plugin.luau" })
local installed = process.exec("lune", { "run", "src/main.luau", "plugin", "install" })
step(if installed.ok then "plugin installed" else "plugin install failed: " .. installed.stderr)

local server = process.create("lune", {
	"run",
	"src/main.luau",
	"serve",
	ROOT .. "/default.project.json",
	"--port",
	tostring(SERVER_PORT),
	"--no-sourcemap",
}, { env = { UMBILICAL_NO_TRAY = "1" } })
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
local PLACE = WORK .. "/Skyline.rbxl"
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
	powershell(resize)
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
	step(
		if result.ok then string.gsub(result.stdout, "%s+$", "") else `capture {name} failed: {result.stderr}`
	)
end

-- 4. Scenes ------------------------------------------------------------------------------------------------------

-- Connected through the port field (not pinned), with a clean activity list and some history.
scene({ { kind = "port", port = SERVER_PORT } }, 1)
local connectWait = os.clock()
while not acked(1) and os.clock() - connectWait < 60 do
	task.wait(0.2)
end
settle()
scene({ { kind = "click", target = "Clear" } })
write("src/shared/Config.luau", "return { laps = 3, boost = 1.25 }\n")
settle()
write("src/shared/Track/Boosts.luau", "return {}\n")
write("src/shared/Track/Hazards.luau", "return {}\n")
settle()
write("src/server/Services/RaceService.luau", "-- RaceService\nreturn { maxRacers = 8 }\n")
settle()
fs.removeFile(ROOT .. "/src/client/UI/Results.luau")
settle()
write("src/client/Controllers/HudController.luau", "-- HudController\nreturn { compact = true }\n")
settle()

local inSync =
	process.exec("lune", { "run", "src/main.luau", "status", "--wait", "--port", tostring(SERVER_PORT) })
fs.writeFile(`{OUT}/status.txt`, inSync.stdout)

scene({ { kind = "theme", name = "Dark" }, { kind = "click", target = "TabActivity" } }, 1.2)
capture("panel-dark", 340, 470)
scene({ { kind = "theme", name = "Light" } }, 1.2)
capture("panel-light", 340, 470)
scene({ { kind = "click", target = "TabHistory" }, { kind = "expandHistory" } }, 0.8)
capture("wide-light", 820, 300)
scene({ { kind = "theme", name = "Dark" } }, 1.2)
capture("wide-dark", 820, 300)

-- An apply error: Studio refuses a script Source of 200,000 characters.
write("src/shared/Track/Generated.luau", string.rep("--x\n", 50000))
settle()
scene({ { kind = "click", target = "TabErrors" } }, 0.8)
capture("narrow-dark", 250, 500)
scene({ { kind = "theme", name = "Light" } }, 1.2)
capture("narrow-light", 250, 500)
fs.removeFile(ROOT .. "/src/shared/Track/Generated.luau")
settle()

-- Paused, with changes waiting.
scene({ { kind = "click", target = "TabActivity" }, { kind = "click", target = "PauseBtn" } }, 0.6)
write("src/shared/Config.luau", "return { laps = 5, boost = 1.3 }\n")
task.wait(1)
write("src/client/UI/Minimap.luau", "-- Minimap\nreturn { zoom = 2 }\n")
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
