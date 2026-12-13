--!strict
-- End-to-end test of `umbilical mcp` (JSON-RPC 2.0 over stdio) against a live `umbilical serve` and a mock
-- Studio client. Exercises initialize, ping, tools/list, and every MCP tool (status, tree, logs, eval,
-- playtest, test in open mode) plus clean EOF exit.
--
--   lune run tests/mcp.luau [--exe <umbilical.exe>]

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local pathLib = require("../src/lib/path")

local exeIndex = table.find(process.args, "--exe")
local EXE = if exeIndex then process.args[exeIndex + 1] else nil
local PORT = 34992
local UNUSED_PORT = 34999
local WORK = pathLib.absolute("build/mcp-test")
local ROOT = WORK .. "/full"
local PROJECT = ROOT .. "/default.project.json"

local failures = 0
local function check(name: string, ok: boolean, detail: string?)
	print(`{if ok then "ok  " else "FAIL"} {name}{if detail and not ok then ": " .. detail else ""}`)
	if not ok then
		failures += 1
	end
end

if fs.isDir(WORK) then
	fs.removeDir(WORK)
end
fs.writeDir(WORK)
fs.copy("tests/fixtures/full", ROOT)

-- Exercise the CLI before serve starts. Decoding JSON alone loses the distinction between [] and {}.
local function offline(args: { string }): string
	local command = { "locate", PROJECT, "--json", table.unpack(args) }
	local result = if EXE
		then process.exec(EXE, command)
		else process.exec("lune", { "run", "src/main.luau", table.unpack(command) })
	assert(result.ok, result.stderr)
	return result.stdout
end
local missing = offline({ "--file", "src/shared/Hidden.ignored.luau" })
check(
	"offline lookup returns an empty array for misses",
	string.find(missing, '"matches":[]', 1, true) ~= nil
)
local inline = offline({ "--instance", "Workspace.Rotated" })
check("inline instances have an empty file array", string.find(inline, '"filePaths":[]', 1, true) ~= nil)

local serverArgs = { "serve", PROJECT, "--port", tostring(PORT) }
-- No status icon while testing.
local NO_TRAY = { env = { UMBILICAL_NO_TRAY = "1", UMBILICAL_DATA_DIR = WORK .. "/data" } }
local server = if EXE
	then process.create(EXE, serverArgs, NO_TRAY)
	else process.create("lune", { "run", "src/main.luau", table.unpack(serverArgs) }, NO_TRAY)

local function stopServer()
	local req: net.FetchParams = {
		url = `http://127.0.0.1:{PORT}/stop`,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = "{}",
	}
	pcall(net.request, req)
	local started = os.clock()
	while os.clock() - started < 3 do
		local ok = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
		if not ok then
			break
		end
		task.wait(0.05)
	end
	server:kill()
end

-- Wait for serve to start.
local startedWait = os.clock()
while true do
	local ok, res = pcall(net.request, `http://127.0.0.1:{PORT}/status`)
	if ok and res.ok then
		break
	end
	if os.clock() - startedWait > 20 then
		stopServer()
		print("FAIL server did not start for MCP test")
		process.exit(1)
	end
	task.wait(0.05)
end

-- Mock Studio client speaking protocol v1 + Phase 3 logs and RPCs.
local socket = net.socket(`ws://127.0.0.1:{PORT}`)
socket:send(serde.encode("json", {
	type = "hello",
	protocol = 1,
	client = "tests/mcp.luau",
	placeId = 0,
	placeName = "McpTestPlace",
	capabilities = { "logs", "rpc" },
}))

local clientSynced = false
task.spawn(function()
	while true do
		local raw = socket:next()
		if raw == nil then
			break
		end
		local msg = serde.decode("json", raw)
		if msg.type == "sync" or msg.type == "patch" then
			socket:send(serde.encode("json", { type = "ack", revision = msg.revision, errors = {} }))
			clientSynced = true
		elseif msg.type == "request" then
			local id = msg.id
			local action = msg.action
			local params = msg.params or {}
			if action == "tree" then
				socket:send(serde.encode("json", {
					type = "response",
					id = id,
					ok = true,
					result = {
						root = {
							name = "DataModel",
							className = "DataModel",
							path = params.path or "game",
							childCount = 2,
						},
						nodeCount = 1,
						truncated = false,
					},
				}))
			elseif action == "eval" then
				local code = tostring(params.code or "")
				if string.find(code, "FAIL_EVAL", 1, true) then
					socket:send(serde.encode("json", {
						type = "response",
						id = id,
						ok = false,
						error = "boom from mock eval",
					}))
				elseif string.find(code, "RETURN_FAIL_REPORT", 1, true) then
					socket:send(serde.encode("json", {
						type = "response",
						id = id,
						ok = true,
						result = {
							value = { ok = false, passed = 1, failed = 1, error = "one assertion failed" },
							output = {},
							seconds = 0.01,
						},
					}))
				else
					socket:send(serde.encode("json", {
						type = "response",
						id = id,
						ok = true,
						result = {
							value = 42,
							output = { { level = "output", message = "evaluated: " .. code } },
							seconds = 0.005,
						},
					}))
				end
			elseif action == "playtest" then
				socket:send(serde.encode("json", {
					type = "logs",
					entries = {
						{ time = os.time(), level = "output", message = "playtest started" },
						{ time = os.time(), level = "warning", message = "tire temp high" },
					},
				}))
				task.wait(0.05)
				local bench = if type(params.args) == "table" then params.args.bench else nil
				socket:send(serde.encode("json", {
					type = "response",
					id = id,
					ok = true,
					result = {
						value = { status = "ok", bench = bench or "default" },
						seconds = 0.05,
					},
				}))
			end
		end
	end
end)

local syncWait = os.clock()
while not clientSynced and os.clock() - syncWait < 5 do
	task.wait(0.02)
end
check("mock Studio client synced", clientSynced)

-- Seed initial logs from mock client.
socket:send(serde.encode("json", {
	type = "logs",
	entries = {
		{ time = os.time(), level = "info", message = "Boot sequence ready" },
		{ time = os.time(), level = "warning", message = "Low fuel telemetry" },
		{ time = os.time(), level = "error", message = "Sensor fault 404" },
	},
}))
task.wait(0.1)

-- Spawn `umbilical mcp`.
local mcpArgs = { "mcp", PROJECT, "--port", tostring(PORT) }
local mcpProc = if EXE
	then process.create(EXE, mcpArgs)
	else process.create("lune", { "run", "src/main.luau", table.unpack(mcpArgs) })

local readBuf = ""
local lines: { string } = {}
task.spawn(function()
	while true do
		local chunk = mcpProc.stdout:read()
		if chunk == nil or chunk == "" then
			break
		end
		readBuf ..= chunk
		while true do
			local nl = string.find(readBuf, "\n", 1, true)
			if not nl then
				break
			end
			local line = string.gsub(string.sub(readBuf, 1, nl - 1), "\r$", "")
			readBuf = string.sub(readBuf, nl + 1)
			if line ~= "" then
				table.insert(lines, line)
			end
		end
	end
end)

local function rpc(req: { [string]: any }): any
	mcpProc.stdin:write(serde.encode("json", req) .. "\n")
	if req.id == nil then
		return nil
	end
	local started = os.clock()
	while os.clock() - started < 10 do
		if #lines > 0 then
			local raw = table.remove(lines, 1) :: string
			return serde.decode("json", raw)
		end
		task.wait(0.01)
	end
	return nil
end

local function toolPayload(response: any): (boolean, any)
	if not response or not response.result or not response.result.content then
		return false, nil
	end
	local text = response.result.content[1] and response.result.content[1].text or ""
	local ok, decoded = pcall(serde.decode, "json" :: "json", text)
	return response.result.isError == true, if ok then decoded else text
end

-- 1. initialize + notification + ping
local initRes = rpc({
	jsonrpc = "2.0",
	id = 1,
	method = "initialize",
	params = {
		protocolVersion = "2025-06-18",
		capabilities = {},
		clientInfo = { name = "test", version = "1" },
	},
})
check(
	"initialize returns serverInfo and tools capability",
	initRes ~= nil
		and initRes.result ~= nil
		and initRes.result.serverInfo.name == "umbilical"
		and initRes.result.capabilities.tools ~= nil
)
rpc({ jsonrpc = "2.0", method = "notifications/initialized" })
local pingRes = rpc({ jsonrpc = "2.0", id = 2, method = "ping" })
check("ping returns empty object", pingRes ~= nil and type(pingRes.result) == "table")

-- 2. tools/list
local listRes = rpc({ jsonrpc = "2.0", id = 3, method = "tools/list" })
local toolNames: { [string]: boolean } = {}
if listRes and listRes.result and listRes.result.tools then
	for _, t in listRes.result.tools do
		toolNames[t.name] = true
	end
end
check(
	"tools/list exposes all 7 Umbilical tools",
	toolNames.umbilical_status
		and toolNames.umbilical_locate
		and toolNames.umbilical_tree
		and toolNames.umbilical_logs
		and toolNames.umbilical_eval
		and toolNames.umbilical_playtest
		and toolNames.umbilical_test
)

local function lookup(id: number, arguments: { [string]: any })
	return toolPayload(rpc({
		jsonrpc = "2.0",
		id = id,
		method = "tools/call",
		params = { name = "umbilical_locate", arguments = arguments },
	}))
end

local lookupError, found = lookup(101, { instance = "ServerScriptService.Server" })
check(
	"locate resolves an init script",
	not lookupError
		and found
		and found.count == 1
		and table.find(found.matches[1].filePaths, "src/server/init.server.luau") ~= nil
)
local fileError, mapped = lookup(102, { file = "src/shared/Config.lua" })
check(
	"locate maps a file to its instance",
	not fileError
		and mapped
		and mapped.count == 1
		and mapped.matches[1].instance == "ReplicatedStorage.Shared.Config"
)
local ignoredError, ignored = lookup(103, { file = "src/shared/Hidden.ignored.luau" })
check("locate respects ignore rules", not ignoredError and ignored and ignored.count == 0)
local invalid = lookup(104, { instance = "Workspace", file = "src/data.txt" })
check("locate rejects conflicting selectors", invalid)

-- 3. umbilical_status (running, waitForSync, and unreachable port)
local stErr, stData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 4,
	method = "tools/call",
	params = { name = "umbilical_status", arguments = { waitForSync = true } },
}))
check(
	"umbilical_status waitForSync succeeds",
	not stErr and stData and stData.ok == true and #stData.status.clients == 1
)

local liveErr, liveData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 105,
	method = "tools/call",
	params = { name = "umbilical_status", arguments = {} },
}))
local liveId = if liveData then liveData.projectId else nil
check(
	"umbilical_status forwards the projectId in both modes",
	not liveErr
		and liveData ~= nil
		and liveData.running == true
		and type(liveId) == "string"
		and #liveId == 32
		and liveId:match("^[0-9a-f]+$") ~= nil
		and stData ~= nil
		and stData.status ~= nil
		and stData.status.projectId == liveId
)

local offErr, offData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 5,
	method = "tools/call",
	params = { name = "umbilical_status", arguments = { port = UNUSED_PORT } },
}))
check(
	"umbilical_status on unused port reports running=false",
	not offErr and offData and offData.running == false
)

-- 4. umbilical_tree
local treeErr, treeData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 6,
	method = "tools/call",
	params = { name = "umbilical_tree", arguments = { path = "ReplicatedStorage" } },
}))
check(
	"umbilical_tree returns tree payload",
	not treeErr and treeData and treeData.root.path == "ReplicatedStorage"
)

-- 5. umbilical_logs (filtered + incremental + clear)
local logErr, logData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 7,
	method = "tools/call",
	params = { name = "umbilical_logs", arguments = { level = "warning,error", contains = "sensor" } },
}))
check(
	"umbilical_logs filters by level and substring",
	not logErr and logData and #logData.entries == 1 and logData.entries[1].message == "Sensor fault 404"
)

-- 6. umbilical_eval (ok + error)
local evErr, evData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 8,
	method = "tools/call",
	params = { name = "umbilical_eval", arguments = { code = "return 42" } },
}))
check(
	"umbilical_eval returns value and output",
	not evErr and evData and evData.value == 42 and #evData.output == 1
)

local evFailErr, evFailData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 9,
	method = "tools/call",
	params = { name = "umbilical_eval", arguments = { code = "FAIL_EVAL" } },
}))
check(
	"umbilical_eval propagates errors with isError=true",
	evFailErr and evFailData and string.find(tostring(evFailData.error), "boom", 1, true) ~= nil
)

-- 7. umbilical_playtest
local ptErr, ptData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 10,
	method = "tools/call",
	params = { name = "umbilical_playtest", arguments = { args = { bench = "DriveBench" } } },
}))
check(
	"umbilical_playtest returns result and captured logs",
	not ptErr
		and ptData
		and ptData.result.value.status == "ok"
		and ptData.result.value.bench == "DriveBench"
		and #ptData.logs >= 2
)

-- 8. umbilical_test (open mode pass and fail)
local testPassErr, testPassData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 11,
	method = "tools/call",
	params = {
		name = "umbilical_test",
		arguments = { mode = "open", code = "return 42", playtests = { { bench = "LapBench" } } },
	},
}))
check(
	"umbilical_test passes in open mode (script + playtest)",
	not testPassErr and testPassData and testPassData.ok == true and #testPassData.steps == 2
)

local testFailErr, testFailData = toolPayload(rpc({
	jsonrpc = "2.0",
	id = 12,
	method = "tools/call",
	params = {
		name = "umbilical_test",
		arguments = { mode = "open", code = "RETURN_FAIL_REPORT" },
	},
}))
check(
	"umbilical_test marks failing report as isError=true",
	testFailErr and testFailData and testFailData.ok == false and testFailData.steps[1].ok == false
)

-- 9. Clean exit on stdin EOF
mcpProc.stdin:close()
local exitWait = os.clock()
local statusRes = mcpProc:status()
check("umbilical mcp exits cleanly on stdin EOF", statusRes.ok and (os.clock() - exitWait) < 5)

socket:close()
stopServer()

if failures > 0 then
	print(`MCP FAILED: {failures} check(s)`)
	process.exit(1)
end
print("MCP OK")
process.exit(0)
