--!strict
-- End-to-end test of `umbilical serve` without Studio. A Lune client speaks the protocol, keeps a mirror of the
-- tree by applying the sync and every patch (what the Studio plugin does), and after each change on disk the mirror
-- must equal a fresh snapshot of the files.
--
--   lune run tests/serve.luau [--exe <umbilical.exe>]

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local pathLib = require("../src/lib/path")
local snapshotLib = require("../src/lib/snapshot")
local values = require("../src/lib/values")
local wire = require("../src/lib/wire")

type Snapshot = snapshotLib.Snapshot

local exeIndex = table.find(process.args, "--exe")
local EXE = if exeIndex then process.args[exeIndex + 1] else nil
local WORK = pathLib.absolute("build/serve-test")
local ROOT = WORK .. "/full"
local PROJECT = ROOT .. "/default.project.json"

-- Pick a free port seeded from time and checkout path so parallel runs in separate worktrees never collide.
local function pickFreePort(): number
	local seed = os.time() * 997 + math.floor((os.clock() % 1000) * 1000)
	for i = 1, #WORK do
		seed = (seed * 31 + string.byte(WORK, i)) % 1000003
	end
	local base = 36000 + (seed % 10000)
	for offset = 0, 200 do
		local port = base + offset
		local ok, handle = pcall(net.serve, port, {
			address = "http://127.0.0.1",
			handleRequest = function()
				return "probe"
			end,
		})
		if ok then
			handle:stop()
			return port
		end
	end
	error("could not find a free port for tests/serve.luau")
end

local PORT = pickFreePort()

local failures = 0
local function check(name: string, ok: boolean, detail: string?)
	print(`{if ok then "ok  " else "FAIL"} {name}{if detail and not ok then ": " .. detail else ""}`)
	if not ok then
		failures += 1
	end
end

-- Fresh copy of the fixture to mutate.
if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
fs.writeDir(WORK)
fs.copy("tests/fixtures/full", ROOT)

local serverArgs = { "serve", PROJECT, "--port", tostring(PORT) }
local server = if EXE
	then process.create(EXE, serverArgs)
	else process.create("lune", { "run", "src/main.luau", table.unpack(serverArgs) })
local serverLog: { string } = {}
task.spawn(function()
	while true do
		local chunk = server.stdout:read()
		if chunk == nil or chunk == "" then
			break
		end
		for line in string.gmatch(chunk, "[^\n]+") do
			table.insert(serverLog, line)
		end
	end
end)

-- POST /stop, then wait for the port to close. Killing `server` alone would only stop a Rokit shim.
local function stopServer(): boolean
	local request: net.FetchParams = { url = `http://127.0.0.1:{PORT}/stop`, method = "POST" }
	pcall(net.request, request)
	local started = os.clock()
	while os.clock() - started < 3 do
		local ok = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
		if not ok then
			server:kill()
			return true
		end
		task.wait(0.05)
	end
	server:kill()
	return false
end

local function finish(code: number): never
	stopServer()
	print("--- server log")
	for _, line in serverLog do
		print("  " .. line)
	end
	return process.exit(code)
end

local function status(): any?
	local ok, response = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
	if ok and response.ok then
		return serde.decode("json", response.body)
	end
	return nil
end

local function waitForStatus(predicate: (any) -> boolean, timeout: number): any?
	local started = os.clock()
	local last: any? = nil
	while true do
		last = status()
		if last and predicate(last) then
			return last
		end
		if os.clock() - started >= timeout then
			return last
		end
		task.wait(0.02)
	end
end

local expectedProjectLower = string.lower(PROJECT)
local startedServer = os.clock()
while true do
	local st = status()
	if st and type(st.projectFile) == "string" and string.lower(st.projectFile) == expectedProjectLower then
		break
	end
	if os.clock() - startedServer > 20 then
		print("FAIL server did not start")
		finish(1)
	end
	task.wait(0.05)
end
check(string.format("server answers /status after %.0f ms", (os.clock() - startedServer) * 1000), true)

-- The mirror: what Studio would hold.
type Mirror = {
	id: string,
	name: string,
	className: string,
	properties: { [string]: any },
	children: { Mirror },
	parent: Mirror?,
}

type Client = {
	socket: net.WebSocket,
	queue: { any },
	byId: { [string]: Mirror },
	root: Mirror?,
	revision: number,
}

local function decodeNode(client: Client, encoded: any, parent: Mirror?): Mirror
	local node: Mirror = {
		id = encoded.id,
		name = encoded.name,
		className = encoded.className,
		properties = {},
		children = {},
		parent = parent,
	}
	for name, value in encoded.properties do
		node.properties[name] = wire.decode(value)
	end
	client.byId[node.id] = node
	for _, child in encoded.children do
		table.insert(node.children, decodeNode(client, child, node))
	end
	return node
end

local function forget(client: Client, node: Mirror)
	client.byId[node.id] = nil
	for _, child in node.children do
		forget(client, child)
	end
end

local function apply(client: Client, message: any)
	if message.type == "sync" then
		client.byId = {}
		client.root = decodeNode(client, message.root, nil)
	elseif message.type == "patch" then
		for _, id in message.removed do
			local node = assert(client.byId[id], "removed an unknown id " .. id)
			local parent = assert(node.parent)
			table.remove(parent.children, assert(table.find(parent.children, node)))
			forget(client, node)
		end
		for _, addition in message.added do
			local parent = assert(client.byId[addition.parentId], "added under an unknown id")
			table.insert(parent.children, decodeNode(client, addition.node, parent))
		end
		for _, update in message.updated do
			local node = assert(client.byId[update.id], "updated an unknown id " .. update.id)
			for name, value in update.changed do
				node.properties[name] = wire.decode(value)
			end
			for _, name in update.reset do
				node.properties[name] = nil
			end
		end
	end
	if message.revision then
		client.revision = message.revision
		client.socket:send(serde.encode("json", { type = "ack", revision = message.revision, errors = {} }))
	end
end

local function connect(): Client
	local socket = net.socket(`ws://127.0.0.1:{PORT}`)
	local client: Client = { socket = socket, queue = {}, byId = {}, root = nil, revision = 0 }
	socket:send(serde.encode("json", {
		type = "hello",
		protocol = 1,
		client = "tests/serve.luau",
		placeId = 0,
		placeName = "test",
		capabilities = { "logs", "rpc" },
	}))
	task.spawn(function()
		while true do
			local raw = socket:next()
			if raw == nil then
				break
			end
			local message = serde.decode("json", raw)
			apply(client, message)
			table.insert(client.queue, { message = message, at = os.clock() })
		end
	end)
	return client
end

-- Waits for a message of `kind`; returns it and when it arrived.
local function waitFor(client: Client, kind: string, timeout: number): (any?, number)
	local started = os.clock()
	while true do
		for i, entry in client.queue do
			if entry.message.type == kind then
				table.remove(client.queue, i)
				return entry.message, entry.at
			end
		end
		if os.clock() - started >= timeout then
			return nil, 0
		end
		task.wait(0.005)
	end
end

local function sortedChildren(children: { any }): { any }
	local list = table.clone(children)
	table.sort(list, function(a, b)
		return a.name .. "\0" .. a.className < b.name .. "\0" .. b.className
	end)
	return list
end

-- Differences between the mirror and a snapshot of the files.
local function compare(mirror: Mirror, node: Snapshot, where: string, out: { string })
	if mirror.className ~= node.className then
		table.insert(out, `{where}: class {mirror.className} ~= {node.className}`)
		return
	end
	for name, value in node.properties do
		-- Not sent: a plugin cannot set it (the place file carries it).
		if not values.isScriptable(node.className, name) then
			continue
		end
		if not wire.equal(mirror.properties[name], value) then
			table.insert(out, `{where}.{name} differs`)
		end
	end
	for name in mirror.properties do
		if node.properties[name] == nil then
			table.insert(out, `{where}.{name} should not be set`)
		end
	end
	local a = sortedChildren(mirror.children)
	local b = sortedChildren(node.children)
	if #a ~= #b then
		table.insert(out, `{where}: {#a} children ~= {#b}`)
		return
	end
	for i = 1, #a do
		if a[i].name ~= b[i].name then
			table.insert(out, `{where}: child {a[i].name} ~= {b[i].name}`)
		else
			compare(a[i], b[i], `{where}.{a[i].name}`, out)
		end
	end
end

local function inSync(client: Client): (boolean, string?)
	local disk = snapshotLib.fromProject(PROJECT)
	local diffs: { string } = {}
	compare(assert(client.root), disk, "game", diffs)
	return #diffs == 0, table.concat(diffs, "; ", 1, math.min(#diffs, 5))
end

local client = connect()
local welcome = waitFor(client, "welcome", 5)
check("welcome", welcome ~= nil and welcome.protocol == 1)
local sync = waitFor(client, "sync", 5)
check("full sync on connect", sync ~= nil)
local okSync, syncDiff = inSync(client)
check(
	`mirror equals the files after the sync ({snapshotLib.count((snapshotLib.fromProject(PROJECT)))} instances)`,
	okSync,
	syncDiff
)

local latencies: { number } = {}

-- Applies `mutate`, waits for the patch and checks the mirror. `expect` is a predicate on the patch.
local function scenario(name: string, mutate: () -> (), expect: ((any) -> boolean)?)
	local before = os.clock()
	mutate()
	local patch, at = waitFor(client, "patch", 5)
	if not patch then
		check(name, false, "no patch within 5 s")
		return
	end
	-- Later events of the same change may come as a second patch: give them a moment.
	task.wait(0.4)
	while waitFor(client, "patch", 0) do
	end
	local latency = (at - before) * 1000
	table.insert(latencies, latency)
	local ok, diff = inSync(client)
	local expected = expect == nil or expect(patch)
	check(
		string.format("%s (patch after %.0f ms)", name, latency),
		ok and expected,
		if not ok then diff else "unexpected patch: " .. serde.encode("json", patch)
	)
end

local function noPatch(name: string, mutate: () -> ())
	mutate()
	local patch = waitFor(client, "patch", 0.6)
	check(name, patch == nil, if patch then "got " .. serde.encode("json", patch) else nil)
end

local function write(file: string, contents: string)
	local full = ROOT .. "/" .. file
	local parent = pathLib.parent(full)
	if not fs.isDir(parent) then
		fs.writeDir(parent)
	end
	fs.writeFile(full, contents)
end

scenario("edit a script", function()
	write("src/shared/Util.luau", 'return { name = "Util", edited = true }\n')
end, function(patch)
	return #patch.updated == 1 and #patch.added == 0 and #patch.removed == 0
end)

scenario("add a script", function()
	write("src/shared/New.luau", "return 1\n")
end, function(patch)
	return #patch.added == 1
end)

scenario("add a folder with scripts", function()
	write("src/shared/Pack/A.luau", "return 'a'\n")
	write("src/shared/Pack/B.server.luau", "print('b')\n")
end)

scenario("delete a folder", function()
	fs.removeDir(ROOT .. "/src/shared/Pack")
end, function(patch)
	return #patch.removed >= 1
end)

scenario("rename a script", function()
	fs.move(ROOT .. "/src/shared/New.luau", ROOT .. "/src/shared/Renamed.luau")
end)

scenario("edit a meta file (attributes)", function()
	write("src/shared/Mod.meta.json", '{ "attributes": { "Version": 3, "Stable": false, "Added": "yes" } }\n')
end)

scenario("remove an init script (ModuleScript becomes a Folder)", function()
	fs.removeFile(ROOT .. "/src/shared/Lib/init.luau")
end)

scenario("edit the project file (a property)", function()
	local text = fs.readFile(PROJECT)
	fs.writeFile(PROJECT, (string.gsub(text, '"Gravity": 100', '"Gravity": 50')))
end)

-- A broken project file: an error, the tree stays, and the fix is an ordinary patch.
local good = fs.readFile(PROJECT)
fs.writeFile(PROJECT, "{ broken")
local err = waitFor(client, "error", 5)
check(
	"broken project file reports an error",
	err ~= nil and string.find(err.message, "invalid JSON", 1, true) ~= nil
)
scenario("fixed project file", function()
	fs.writeFile(PROJECT, (string.gsub(good, '"Gravity": 50', '"Gravity": 75')))
end)

scenario("branch switch: many files replaced at once", function()
	fs.removeDir(ROOT .. "/src/shared")
	for i = 1, 40 do
		write(`src/shared/Gen{i}/Module{i}.luau`, `return {i}\n`)
	end
	write("src/shared/Util.luau", "return 'back'\n")
end)

noPatch("glob-ignored file sends nothing", function()
	write("src/shared/Skip.ignored.luau", "return 0\n")
end)
noPatch("file outside the tree sends nothing", function()
	write("notes.md", "not part of the project\n")
end)
noPatch("a NotScriptable property change sends nothing", function()
	local text = fs.readFile(PROJECT)
	fs.writeFile(
		PROJECT,
		(string.gsub(text, '"UseFixedSimulation": "Enabled"', '"UseFixedSimulation": "Disabled"'))
	)
end)
do
	local state = status()
	local listed = state and table.find(state.rebuildNeeded, "game.Workspace.UseFixedSimulation") ~= nil
	check("/status says the place needs a rebuild for it", listed == true, serde.encode("json", state))
end

local second = connect()
check("second client gets the hello reply", waitFor(second, "welcome", 5) ~= nil)
check("second client gets a full sync", waitFor(second, "sync", 5) ~= nil)
local okSecond, secondDiff = inSync(second)
check("second client mirror equals the files", okSecond, secondDiff)

local function countInSync(st: any?): number
	local count = 0
	for _, entry in (if st and type(st.clients) == "table" then st.clients else {}) do
		if entry.inSync then
			count += 1
		end
	end
	return count
end

local state = waitForStatus(function(st)
	return type(st.clients) == "table" and #st.clients == 2 and countInSync(st) == 2
end, 5)
local clientsInSync = countInSync(state)
check(
	"status lists both clients in sync",
	state ~= nil and #state.clients == 2 and clientsInSync == 2,
	serde.encode("json", state)
)

-- Phase 3: log streaming, /logs filtering, /sync/wait, and bidirectional RPC + disconnect handling.
client.socket:send(serde.encode("json", {
	type = "logs",
	entries = {
		{ time = 1000, level = "output", message = "Hello Studio" },
		{ time = 1001, level = "warning", message = "Brake temperature high" },
		{ time = 1002, level = "error", message = "Missing wheel attachment" },
	},
}))
waitForStatus(function(st)
	return (st.lastLogSeq or 0) >= 3
end, 5)
do
	local res = net.request(`http://127.0.0.1:{PORT}/logs`)
	local data = serde.decode("json", res.body)
	check(
		"/logs returns streamed entries with monotonic seq",
		res.ok and #data.entries == 3 and data.seq == 3
	)

	local filtered = net.request(`http://127.0.0.1:{PORT}/logs?level=warning,error&contains=brake`)
	local fData = serde.decode("json", filtered.body)
	check(
		"/logs filters by level and case-insensitive substring",
		filtered.ok and #fData.entries == 1 and fData.entries[1].message == "Brake temperature high"
	)

	local since = net.request(`http://127.0.0.1:{PORT}/logs?since=2`)
	local sData = serde.decode("json", since.body)
	check(
		"/logs?since=2 returns only newer entries",
		since.ok and #sData.entries == 1 and sData.entries[1].seq == 3
	)

	local clrReq: net.FetchParams = { url = `http://127.0.0.1:{PORT}/logs/clear`, method = "POST" }
	local clr = net.request(clrReq)
	local after = serde.decode("json", net.request(`http://127.0.0.1:{PORT}/logs`).body)
	check(
		"/logs/clear empties buffer and keeps seq monotonic",
		clr.ok and #after.entries == 0 and after.seq == 3
	)
end

do
	local waitReq: net.FetchParams = {
		url = `http://127.0.0.1:{PORT}/sync/wait`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = '{"timeout":5}',
	}
	local wRes = net.request(waitReq)
	local wData = serde.decode("json", wRes.body)
	check("/sync/wait confirms in-sync status", wRes.ok and wData.ok == true)
end

-- RPC round-trip on `second` (most recently connected client).
task.spawn(function()
	local req = waitFor(second, "request", 5)
	if req then
		second.socket:send(serde.encode("json", {
			type = "response",
			id = req.id,
			ok = true,
			result = { value = "pong:" .. tostring(req.params.code), output = {}, seconds = 0.001 },
		}))
	end
end)
do
	local evalReq: net.FetchParams = {
		url = `http://127.0.0.1:{PORT}/eval`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = serde.encode("json", { code = "return 1+1" }),
	}
	local eRes = net.request(evalReq)
	local eData = serde.decode("json", eRes.body)
	check(
		"/eval forwards RPC to client and returns response",
		eRes.ok and eData.ok == true and eData.result.value == "pong:return 1+1"
	)
end

-- Disconnect while an RPC is in flight fails immediately instead of waiting for timeout.
task.spawn(function()
	local req = waitFor(second, "request", 5)
	if req then
		second.socket:close()
	end
end)
do
	local startedDisc = os.clock()
	local evalReq: net.FetchParams = {
		url = `http://127.0.0.1:{PORT}/eval`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = serde.encode("json", { code = "hang", timeout = 20 }),
	}
	local dRes = net.request(evalReq)
	local dData = serde.decode("json", dRes.body)
	check(
		"RPC fails immediately when client disconnects",
		not dRes.ok
			and (os.clock() - startedDisc) < 3
			and string.find(tostring(dData.error), "disconnected", 1, true) ~= nil
	)
	local afterDisc = waitForStatus(function(st)
		return type(st.clients) == "table" and #st.clients == 1
	end, 5)
	check(
		"status drops disconnected client",
		afterDisc ~= nil and #afterDisc.clients == 1,
		serde.encode("json", afterDisc)
	)
end

-- CLI subcommands against the live server: status, logs, eval, doctor, stop.
local function runCli(args: { string }): process.ExecResult
	if EXE then
		return process.exec(EXE, args)
	end
	local full = { "run", "src/main.luau" }
	table.move(args, 1, #args, 3, full)
	return process.exec("lune", full)
end

do
	local stCli = runCli({ "status", "--port", tostring(PORT), "--wait", "--json" })
	local okSt, stJson = pcall(serde.decode, "json" :: "json", stCli.stdout)
	check(
		"CLI `umbilical status --wait --json` succeeds",
		stCli.ok and okSt and stJson.ok == true,
		stCli.stdout .. stCli.stderr
	)

	client.socket:send(serde.encode("json", {
		type = "logs",
		entries = {
			{ time = os.time(), level = "warning", message = "CLI_LOG_CHECK_42" },
		},
	}))
	waitForStatus(function(st)
		return (st.lastLogSeq or 0) >= 4
	end, 5)
	local logCli =
		runCli({ "logs", "--port", tostring(PORT), "--level", "warning", "--contains", "cli_log_check" })
	check(
		"CLI `umbilical logs --level warning --contains` prints matching log",
		logCli.ok and string.find(logCli.stdout, "CLI_LOG_CHECK_42", 1, true) ~= nil,
		logCli.stdout .. logCli.stderr
	)

	local evalResponder = task.spawn(function()
		local req = waitFor(client, "request", 25)
		if req then
			client.socket:send(serde.encode("json", {
				type = "response",
				id = req.id,
				ok = true,
				result = { value = "cli-eval-ok", output = {}, seconds = 0.001 },
			}))
		end
	end)
	local evCli = runCli({ "eval", "return 'cli-eval-ok'", "--port", tostring(PORT) })
	pcall(task.cancel, evalResponder)
	check(
		"CLI `umbilical eval` returns evaluated value",
		evCli.ok and string.find(evCli.stdout, "cli-eval-ok", 1, true) ~= nil,
		evCli.stdout .. evCli.stderr
	)

	local docCli = runCli({ "doctor", PROJECT, "--port", tostring(PORT), "--json" })
	local okDoc, docJson = pcall(serde.decode, "json" :: "json", docCli.stdout)
	check(
		"CLI `umbilical doctor --json` reports checks",
		okDoc and type(docJson.checks) == "table" and #docJson.checks >= 3,
		docCli.stdout .. docCli.stderr
	)
end

table.sort(latencies)
if #latencies > 0 then
	print(
		string.format(
			"patch latency over %d changes: median %.0f ms, max %.0f ms (includes the 30 ms quiet wait)",
			#latencies,
			latencies[(#latencies + 1) // 2],
			latencies[#latencies]
		)
	)
end

pcall(client.socket.close, client.socket)
pcall(second.socket.close, second.socket)
if failures > 0 then
	print(`SERVE FAILED: {failures} check(s)`)
	finish(1)
end
do
	local stopCli = runCli({ "stop", "--port", tostring(PORT) })
	local stopped = stopCli.ok
	local waitStop = os.clock()
	while stopped and os.clock() - waitStop < 5 do
		local stillUp = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
		if not stillUp then
			break
		end
		task.wait(0.05)
	end
	server:kill()
	local stillListening = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
	check(
		"CLI `umbilical stop` stops the server",
		stopped and not stillListening,
		`stopCli.ok={stopped}, stillListening={stillListening}: {stopCli.stdout}{stopCli.stderr}`
	)
end
if failures > 0 then
	finish(1)
end
print("SERVE OK")
process.exit(0)
