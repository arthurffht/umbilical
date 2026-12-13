--!strict
-- `umbilical test`: runs Luau Edit-mode test scripts/evals and StudioTestService playtests either in the open
-- Roblox Studio connected to `umbilical serve` (`--open`) or in a fresh hidden Studio via Studio's official CLI
-- (`--hidden`). Used by both the CLI and the `umbilical_test` MCP tool.

local fs = require("@lune/fs")
local net = require("@lune/net")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")

local cliLib = require("./cli")
local dom = require("./lib/dom")
local pathLib = require("./lib/path")
local platform = require("./lib/platform")
local projectLib = require("./lib/project")
local snapshotLib = require("./lib/snapshot")
local studioRunner = require("./lib/studio_runner")

local test = {}

local MARK = "[UMBILICAL-TEST]"

export type Mode = "auto" | "open" | "hidden"

export type ScriptItem = {
	name: string,
	code: string,
}

export type PlaytestItem = {
	name: string,
	args: any,
}

export type Options = {
	projectPath: string?,
	mode: Mode?,
	port: number?,
	show: boolean?,
	timeout: number?,
	scripts: { ScriptItem }?,
	playtests: { PlaytestItem }?,
}

export type StepReport = {
	kind: "script" | "playtest",
	name: string,
	ok: boolean,
	seconds: number,
	value: any?,
	error: string?,
	output: { { level: string, message: string } }?,
	logs: { any }?,
}

export type Report = {
	ok: boolean,
	mode: "open" | "hidden",
	port: number?,
	studioSummary: string?,
	steps: { StepReport },
	seconds: number,
	error: string?,
}

-- Evaluates whether a returned value indicates a test failure (erroring already fails earlier).
-- The first failures a result lists (`failures = { "name: expected 1, got 0", ... }`), one per line, after `head`.
local MAX_FAILURE_LINES = 10
local function withFailures(head: string, value: { [any]: any }): string
	local failures = value.failures
	if type(failures) ~= "table" or #failures == 0 then
		return head
	end
	local lines = { head }
	for i, line in failures do
		if i > MAX_FAILURE_LINES then
			table.insert(lines, `... and {#failures - MAX_FAILURE_LINES} more`)
			break
		end
		table.insert(lines, tostring(line))
	end
	return table.concat(lines, "\n")
end

local function valuePassed(value: any): (boolean, string?)
	if value == false then
		return false, "returned false"
	end
	if type(value) == "table" then
		local failedCount = if type(value.failed) == "number" then value.failed else 0
		if value.ok == false then
			local head = if value.error ~= nil or value.note ~= nil
				then tostring(value.error or value.note)
				elseif failedCount > 0 then `{failedCount} test(s) failed`
				else "returned ok = false"
			return false, withFailures(head, value)
		end
		if failedCount > 0 then
			return false, withFailures(`{failedCount} test(s) failed`, value)
		end
		if type(value.status) == "string" then
			local s = string.lower(value.status)
			if s ~= "ok" and s ~= "pass" and s ~= "passed" then
				return false, `status = {value.status}`
			end
		end
		if type(value.steps) == "table" then
			for _, step in value.steps do
				if type(step) == "table" and step.ok == false then
					return false, `step '{tostring(step.name or "?")}' failed`
				end
			end
		end
	elseif type(value) == "string" then
		if string.sub(value, 1, 4) == "FAIL" or string.find(value, "TESTS FAILED", 1, true) ~= nil then
			return false, string.split(value, "\n")[1]
		end
	end
	return true, nil
end

local DEFAULT_DISCOVERY_CODE = [[
local roots = {
	game:GetService("ReplicatedStorage"),
	game:GetService("ServerStorage"),
	game:GetService("ServerScriptService"),
}
local passed, failed, files = 0, 0, 0
local failures = {}
local function visit(inst)
	for _, child in inst:GetChildren() do
		if child:IsA("ModuleScript") and string.sub(child.Name, -5) == ".spec" then
			files += 1
			local clone = child:Clone()
			local ok, res = pcall(function()
				local loaded = require(clone)
				if type(loaded) == "function" then
					return loaded()
				end
				return loaded
			end)
			clone:Destroy()
			if not ok then
				failed += 1
				table.insert(failures, child:GetFullName() .. ": " .. tostring(res))
			elseif type(res) == "table" and type(res.failed) == "number" then
				passed += tonumber(res.passed) or 0
				failed += res.failed
				if type(res.failures) == "table" then
					for _, line in res.failures do
						table.insert(failures, tostring(line))
					end
				end
			elseif res == false then
				failed += 1
				table.insert(failures, child:GetFullName() .. ": returned false")
			else
				passed += 1
			end
		end
		visit(child)
	end
end
for _, root in roots do
	visit(root)
end
return {
	ok = failed == 0 and files > 0,
	files = files,
	passed = passed,
	failed = failed,
	failures = failures,
	note = if files == 0 then "no *.spec ModuleScripts found" else nil,
}
]]

local function getServerStatus(port: number): any?
	local ok, response = pcall(net.request, `http://127.0.0.1:{port}/status`)
	if ok and response.ok then
		local decodedOk, data = pcall(serde.decode, "json" :: "json", response.body)
		if decodedOk and type(data) == "table" then
			return data
		end
	end
	return nil
end

local function postJson(url: string, body: { [string]: any }): (boolean, number, any)
	local params: net.FetchParams = {
		url = url,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = serde.encode("json", body),
	}
	local ok, response = pcall(net.request, params)
	if not ok then
		return false, 0, { ok = false, error = tostring(response) }
	end
	local decodedOk, data = pcall(serde.decode, "json" :: "json", response.body)
	return response.ok, response.statusCode, if decodedOk then data else { ok = false, error = response.body }
end

local function sameProjectPath(a: string, b: string): boolean
	return platform.pathsEqual(a, b)
end

local function runOpen(
	port: number,
	scripts: { ScriptItem },
	playtests: { PlaytestItem },
	timeout: number,
	started: number
): Report
	local base = `http://127.0.0.1:{port}`
	local steps: { StepReport } = {}
	local allOk = true

	-- Wait for the open Studio to have the latest files on disk before running tests.
	local syncOk, _, syncData = postJson(base .. "/sync/wait", { timeout = math.min(timeout, 20) })
	if not syncOk or type(syncData) ~= "table" or syncData.ok ~= true then
		return {
			ok = false,
			mode = "open",
			port = port,
			steps = steps,
			seconds = os.clock() - started,
			error = if type(syncData) == "table" and syncData.error
				then tostring(syncData.error)
				else `Studio on port {port} is not connected or not in sync`,
		}
	end

	for _, item in scripts do
		local t0 = os.clock()
		local okHttp, _, data = postJson(base .. "/eval", {
			code = item.code,
			timeout = timeout,
		})
		if not okHttp or type(data) ~= "table" or data.ok ~= true then
			allOk = false
			table.insert(steps, {
				kind = "script",
				name = item.name,
				ok = false,
				seconds = os.clock() - t0,
				error = if type(data) == "table" and data.error then tostring(data.error) else "eval failed",
			})
		else
			local res = data.result or {}
			local passed, failReason = valuePassed(res.value)
			if not passed then
				allOk = false
			end
			table.insert(steps, {
				kind = "script",
				name = item.name,
				ok = passed,
				seconds = tonumber(res.seconds) or (os.clock() - t0),
				value = res.value,
				error = failReason,
				output = res.output,
			})
		end
	end

	for _, item in playtests do
		local t0 = os.clock()
		local okHttp, _, data = postJson(base .. "/playtest", {
			args = item.args,
			timeout = timeout,
			retries = 3,
		})
		if not okHttp or type(data) ~= "table" or data.ok ~= true then
			allOk = false
			table.insert(steps, {
				kind = "playtest",
				name = item.name,
				ok = false,
				seconds = os.clock() - t0,
				error = if type(data) == "table" and data.error
					then tostring(data.error)
					else "playtest failed",
				logs = if type(data) == "table" then data.logs else nil,
			})
		else
			local res = data.result or {}
			local passed, failReason = valuePassed(res.value)
			if not passed then
				allOk = false
			end
			table.insert(steps, {
				kind = "playtest",
				name = item.name,
				ok = passed,
				seconds = tonumber(res.seconds) or (os.clock() - t0),
				value = res.value,
				error = failReason,
				logs = data.logs,
			})
		end
	end

	return {
		ok = allOk,
		mode = "open",
		port = port,
		steps = steps,
		seconds = os.clock() - started,
	}
end

local function buildHiddenRunner(scripts: { ScriptItem }, playtests: { PlaytestItem }): string
	local jobsJson = serde.encode("json", {
		scripts = scripts,
		playtests = playtests,
	})
	-- Embed JSON safely as a Lua long string (choose enough '=' so it never collides).
	local eq = "="
	while string.find(jobsJson, "]" .. eq .. "]", 1, true) do
		eq ..= "="
	end
	local literal = "[" .. eq .. "[" .. jobsJson .. "]" .. eq .. "]"

	return string.gsub(
		[[
local HttpService = game:GetService("HttpService")
local StudioTestService = game:GetService("StudioTestService")
local MARK = "__MARK__"

local function serialize(value, depth, seen)
	local d = depth or 0
	local kind = typeof(value)
	if kind == "nil" or kind == "boolean" or kind == "string" then
		return value
	elseif kind == "number" then
		if value ~= value then return "NaN"
		elseif value == math.huge then return "Inf"
		elseif value == -math.huge then return "-Inf" end
		return value
	elseif kind == "Instance" then
		return value:GetFullName()
	elseif kind == "EnumItem" then
		return tostring(value)
	elseif kind == "table" then
		if d >= 6 then return "[max depth]" end
		seen = seen or {}
		if seen[value] then return "[cycle]" end
		seen[value] = true
		local count, isArray = 0, true
		for k in value do
			count += 1
			if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then isArray = false end
		end
		if isArray and count ~= #value then isArray = false end
		local out = {}
		if isArray then
			for i = 1, math.min(#value, 200) do
				out[i] = serialize(value[i], d + 1, seen)
			end
		else
			local n = 0
			for k, v in value do
				n += 1
				if n > 200 then break end
				out[tostring(k)] = serialize(v, d + 1, seen)
			end
		end
		seen[value] = nil
		return out
	end
	return tostring(value)
end

local function emit(record)
	local ok, text = pcall(HttpService.JSONEncode, HttpService, record)
	if not ok then
		text = HttpService:JSONEncode({ kind = record.kind, name = record.name, ok = false, error = tostring(text) })
	end
	print(MARK .. " " .. text)
end

local function formatArgs(...)
	local n = select("#", ...)
	local parts = table.create(n)
	for i = 1, n do parts[i] = tostring(select(i, ...)) end
	return table.concat(parts, "\t")
end

local jobs = HttpService:JSONDecode(__JOBS__)

for _, item in jobs.scripts do
	local started = os.clock()
	local output = {}
	local function capPrint(...)
		table.insert(output, { level = "output", message = formatArgs(...) })
		print(...)
	end
	local function capWarn(...)
		table.insert(output, { level = "warning", message = formatArgs(...) })
		warn(...)
	end
	local mod = Instance.new("ModuleScript")
	mod.Name = "UmbilicalTestEval"
	mod.Archivable = false
	mod.Source = "return function(print, warn)\n" .. item.code .. "\nend\n"
	local okCompile, fn = pcall(require, mod)
	mod:Destroy()
	if not okCompile then
		emit({
			kind = "script",
			name = item.name,
			ok = false,
			seconds = os.clock() - started,
			error = "compile error: " .. tostring(fn),
			output = output,
		})
	else
		local okRun, res = pcall(fn, capPrint, capWarn)
		emit({
			kind = "script",
			name = item.name,
			ok = okRun,
			seconds = os.clock() - started,
			value = if okRun then serialize(res, 0) else nil,
			error = if okRun then nil else tostring(res),
			output = output,
		})
	end
end

if #jobs.playtests > 0 then
	task.wait(5)
	for _, item in jobs.playtests do
		local startedTotal = os.clock()
		local okBench, result = false, nil
		for attempt = 1, 3 do
			local startedAttempt = os.clock()
			okBench, result = pcall(function()
				return StudioTestService:ExecutePlayModeAsync(item.args)
			end)
			if not (okBench and result == nil and os.clock() - startedAttempt < 5) then
				break
			end
			task.wait(5)
		end
		emit({
			kind = "playtest",
			name = item.name,
			ok = okBench,
			seconds = os.clock() - startedTotal,
			value = if okBench then serialize(result, 0) else nil,
			error = if okBench then nil else tostring(result),
		})
	end
end

emit({ kind = "done" })
]],
		"__([%u_]+)__",
		{
			MARK = MARK,
			JOBS = literal,
		}
	)
end

local function runHidden(
	projectPath: string,
	scripts: { ScriptItem },
	playtests: { PlaytestItem },
	timeout: number,
	show: boolean,
	started: number
): Report
	local base = platform.tempDir()
	local stamp = string.format("%d-%d", os.time(), math.floor((os.clock() % 1000) * 1000))
	local workDir = pathLib.join(base, `umbilical-test-{stamp}`)
	fs.writeDir(workDir)

	local function cleanup()
		pcall(fs.removeDir, workDir)
	end

	local okSnap, rootOrErr = pcall(function()
		return (snapshotLib.fromProject(projectPath))
	end)
	if not okSnap then
		cleanup()
		return {
			ok = false,
			mode = "hidden",
			steps = {},
			seconds = os.clock() - started,
			error = tostring(rootOrErr),
		}
	end
	local root = rootOrErr :: snapshotLib.Snapshot
	if root.className ~= "DataModel" then
		cleanup()
		return {
			ok = false,
			mode = "hidden",
			steps = {},
			seconds = os.clock() - started,
			error = `test needs a DataModel project (this one is {root.className})`,
		}
	end
	-- After the project is read, so its warnings and errors still show.
	if not platform.canLaunchStudio() then
		cleanup()
		return {
			ok = false,
			mode = "hidden",
			steps = {},
			seconds = os.clock() - started,
			error = "a hidden Studio cannot be launched on Linux (Studio runs under WSL's Windows or Wine there): "
				.. "open the place in that Studio with `umbilical serve` running and use `umbilical test --open`",
		}
	end

	local placePath = pathLib.join(workDir, "Test.rbxl")
	local placeBytes = dom.serialize(root, "rbxl")
	local dm = roblox.deserializePlace(placeBytes)
	-- Prevent an installed Umbilical plugin from syncing a running `serve` into this isolated test place.
	local ws = (dm :: any):GetService("Workspace")
	ws:SetAttribute("UmbilicalDisableSync", true)
	fs.writeFile(placePath, roblox.serializePlace(dm))

	local runScriptPath = pathLib.join(workDir, "run.luau")
	fs.writeFile(runScriptPath, buildHiddenRunner(scripts, playtests))

	local outPath = pathLib.join(workDir, "studio-output.log")
	local totalTimeout = 120 + (#scripts + #playtests) * (timeout + 30)
	local runRes = studioRunner.run({
		place = placePath,
		script = runScriptPath,
		out = outPath,
		timeout = totalTimeout,
		show = show,
	})

	local steps: { StepReport } = {}
	local sawDone = false
	local allOk = true
	for line in string.gmatch(runRes.output, "[^\r\n]+") do
		local payload = string.match(line, "^%[UMBILICAL%-TEST%] (.+)$")
		if payload then
			local okDec, rec = pcall(serde.decode, "json" :: "json", payload)
			if okDec and type(rec) == "table" then
				if rec.kind == "done" then
					sawDone = true
				elseif rec.kind == "script" or rec.kind == "playtest" then
					local stepOk = rec.ok == true
					local stepErr: string? = if type(rec.error) == "string" then rec.error else nil
					if stepOk then
						local passed, reason = valuePassed(rec.value)
						if not passed then
							stepOk = false
							stepErr = reason
						end
					end
					if not stepOk then
						allOk = false
					end
					table.insert(steps, {
						kind = rec.kind,
						name = tostring(rec.name or rec.kind),
						ok = stepOk,
						seconds = tonumber(rec.seconds) or 0,
						value = rec.value,
						error = stepErr,
						output = rec.output,
					})
				end
			end
		end
	end

	cleanup()
	local expectedCount = #scripts + #playtests
	local fatalError: string? = nil
	if not sawDone or #steps < expectedCount then
		allOk = false
		fatalError =
			`Studio did not finish all test steps ({#steps}/{expectedCount} reported; {runRes.summary})`
	end

	return {
		ok = allOk and fatalError == nil,
		mode = "hidden",
		studioSummary = runRes.summary,
		steps = steps,
		seconds = os.clock() - started,
		error = fatalError,
	}
end

function test.execute(options: Options): Report
	local started = os.clock()
	local scripts: { ScriptItem } = if options.scripts then table.clone(options.scripts) else {}
	local playtests: { PlaytestItem } = if options.playtests then table.clone(options.playtests) else {}
	if #scripts == 0 and #playtests == 0 then
		table.insert(scripts, { name = "specs (*.spec)", code = DEFAULT_DISCOVERY_CODE })
	end

	local mode: Mode = options.mode or "auto"
	local port = cliLib.resolvePort(options.port, options.projectPath)
	local timeout = options.timeout or 150
	local show = options.show == true

	local requestedProject: string? = nil
	if options.projectPath ~= nil then
		requestedProject = projectLib.locate(options.projectPath)
	else
		local okLoc, located = pcall(projectLib.locate, nil)
		if okLoc then
			requestedProject = located
		end
	end

	local useOpen = false
	if mode == "open" then
		useOpen = true
	elseif mode == "auto" and not show then
		local st = getServerStatus(port)
		if st and type(st.clients) == "table" and #st.clients > 0 then
			local servedFile = if type(st.projectFile) == "string" then st.projectFile else nil
			if requestedProject and servedFile and not sameProjectPath(servedFile, requestedProject) then
				stdio.ewrite(
					`note: server on 127.0.0.1:{port} is serving {pathLib.display(
						pathLib.normalize(servedFile)
					)} instead of {pathLib.display(requestedProject)}; running in hidden Studio\n`
				)
			else
				useOpen = true
			end
		end
	end

	if useOpen then
		return runOpen(port, scripts, playtests, timeout, started)
	end

	local projectPath = requestedProject or projectLib.locate(nil)
	return runHidden(projectPath, scripts, playtests, timeout, show, started)
end

-- Whether a script's or playtest's return value means it passed, and why not (for the unit tests).
test.valuePassed = valuePassed

return test
