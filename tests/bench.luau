--!strict
-- Benchmarks Rojo 7.7.1 vs Umbilical (build, sourcemap, and serve first-sync / change-to-patch latency).
--
--   lune run tests/bench.luau [--exe [umbilical.exe]] [--subframe <folder>] [--runs <N>] [--edits <N>]
--                             [--only <text>] [--no-serve] [--serve-only] [--no-write]

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local pathLib = require("../src/lib/path")
local corpus = require("./lib/corpus")

local function hasFlag(name: string): boolean
	return table.find(process.args, name) ~= nil
end

local function option(name: string): string?
	local index = table.find(process.args, name)
	if not index then
		return nil
	end
	local nextArg = process.args[index + 1]
	if nextArg and string.sub(nextArg, 1, 2) ~= "--" then
		return nextArg
	end
	return nil
end

local useExe = hasFlag("--exe")
local exePath = option("--exe") or (if useExe then "build/umbilical.exe" else nil)
local subframeDir = option("--subframe") or "../subframe"
local runs = tonumber(option("--runs") or "3") or 3
local editsCount = tonumber(option("--edits") or "50") or 50
local only = option("--only")
local noServe = hasFlag("--no-serve")
local serveOnly = hasFlag("--serve-only")
local noWrite = hasFlag("--no-write")

local OUT = "build/bench"
local SYNTH_DIR = `{OUT}/synth-5000`
local SYNTH_PROJECT = `{SYNTH_DIR}/default.project.json`
local DOC_PATH = "docs/bench.md"

local function pickFreePort(seedKey: string): number
	local seed = os.time() * 997 + math.floor((os.clock() % 1000) * 1000)
	for i = 1, #seedKey do
		seed = (seed * 31 + string.byte(seedKey, i)) % 1000003
	end
	local base = 38000 + (seed % 10000)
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
	error("could not find a free port for tests/bench.luau")
end

local function runCmd(program: string, args: { string }): (boolean, string, number)
	local started = os.clock()
	local result = process.exec(program, args)
	local elapsedMs = (os.clock() - started) * 1000
	return result.ok, result.stdout .. result.stderr, elapsedMs
end

local function runUmbilical(args: { string }): (boolean, string, number)
	if exePath then
		return runCmd(exePath, args)
	end
	local full = { "run", "src/main.luau" }
	table.move(args, 1, #args, #full + 1, full)
	return runCmd("lune", full)
end

local function bestOf(n: number, fn: () -> (boolean, string, number)): number
	local best = math.huge
	for i = 1, n do
		local ok, out, ms = fn()
		if not ok then
			error(`command failed on run {i}: {out}`)
		end
		if ms < best then
			best = ms
		end
	end
	return best
end

type SynthInfo = {
	project: string,
	editableScripts: { string },
	editableMetas: { string },
	totalFiles: number,
}

local function buildSampleRbxmx(): string
	local R = roblox :: any
	local model = roblox.Instance.new("Model") :: any
	model.Name = "BenchModel"
	for i = 1, 4 do
		local part = roblox.Instance.new("Part") :: any
		part.Name = `Part{i}`
		part.Anchored = true
		part.Size = R.Vector3.new(2, 1, 2)
		part.CFrame = R.CFrame.new(i * 3, 0.5, 0)
		part:SetAttribute("Index", i)
		part.Parent = model
		if i == 1 then
			model.PrimaryPart = part
		end
	end
	return roblox.serializeModel({ model }, true)
end

local function generateSynthProject(): SynthInfo
	if fs.isDir(SYNTH_DIR) then
		fs.removeDir(SYNTH_DIR)
	end
	fs.writeDir(SYNTH_DIR)

	local totalFiles = 0
	local editableScripts: { string } = {}
	local editableMetas: { string } = {}

	local function writeSynth(relPath: string, content: string)
		local full = `{SYNTH_DIR}/{relPath}`
		local parent = pathLib.parent(full)
		if not fs.isDir(parent) then
			fs.writeDir(parent)
		end
		fs.writeFile(full, content)
		totalFiles += 1
	end

	writeSynth(
		"default.project.json",
		serde.encode("json", {
			name = "Synth5000",
			tree = {
				["$className"] = "DataModel",
				ReplicatedStorage = {
					["$className"] = "ReplicatedStorage",
					Packages = { ["$path"] = "src/ReplicatedStorage" },
				},
				ServerScriptService = {
					["$className"] = "ServerScriptService",
					Services = { ["$path"] = "src/ServerScriptService" },
				},
				StarterPlayer = {
					["$className"] = "StarterPlayer",
					StarterPlayerScripts = {
						["$className"] = "StarterPlayerScripts",
						Controllers = { ["$path"] = "src/StarterPlayerScripts" },
					},
				},
				Workspace = {
					["$className"] = "Workspace",
					["$properties"] = {
						FilteringEnabled = true,
					},
					Assets = { ["$path"] = "src/Workspace" },
				},
			},
		}, true)
	)

	local sampleRbxmx = buildSampleRbxmx()
	for i = 1, 6 do
		writeSynth(`src/Workspace/Props/Group{i}/Asset{i}.rbxmx`, sampleRbxmx)
	end
	for i = 1, 10 do
		writeSynth(
			`src/Workspace/Props/Models/UI{i}.model.json`,
			serde.encode("json", {
				className = "ScreenGui",
				properties = { ResetOnSpawn = false },
				children = {
					{
						name = "Frame",
						className = "Frame",
						properties = {
							Size = { UDim2 = { { 0.5, 0 }, { 0.5, 0 } } },
							BackgroundColor3 = { Color3 = { 0.1, 0.2, 0.3 } },
						},
					},
				},
			}, true)
		)
	end
	for i = 1, 10 do
		writeSynth(
			`src/ReplicatedStorage/Config/Data{i}.json`,
			serde.encode("json", { id = i, name = `Item{i}`, enabled = true, weights = { 1, 2, 3 } }, true)
		)
	end

	local services = {
		{ root = "src/ReplicatedStorage", ext = ".luau", count = 20 },
		{ root = "src/ServerScriptService", ext = ".server.luau", count = 10 },
		{ root = "src/StarterPlayerScripts", ext = ".client.luau", count = 10 },
	}

	-- Create deep folders with init.luau, init.meta.json, scripts, and adjacent .meta.json files until totalFiles == 5000.
	local moduleIdx = 0
	for _, svc in services do
		for domain = 1, svc.count do
			if totalFiles >= 5000 then
				break
			end
			local domainDir = `{svc.root}/Domain{domain}`
			if totalFiles + 2 <= 5000 then
				writeSynth(`{domainDir}/init.luau`, `return \{ domain = {domain} \}\n`)
				writeSynth(`{domainDir}/init.meta.json`, '{ "ignoreUnknownInstances": true }\n')
			end
			for sub = 1, 4 do
				if totalFiles >= 5000 then
					break
				end
				local subDir = `{domainDir}/Sub{sub}/Feature`
				if totalFiles < 5000 then
					writeSynth(`{subDir}/init.meta.json`, '{ "properties": { "Archivable": true } }\n')
				end
				for k = 1, 30 do
					if totalFiles >= 5000 then
						break
					end
					moduleIdx += 1
					local relScript = `{subDir}/Mod{moduleIdx}{svc.ext}`
					writeSynth(
						relScript,
						`local M = \{\}\nM.id = {moduleIdx}\nfunction M.run(x: number): number\n\treturn x + {moduleIdx}\nend\nreturn M\n`
					)
					if #editableScripts < 100 then
						table.insert(editableScripts, relScript)
					end
					if totalFiles < 5000 and moduleIdx % 8 == 0 then
						local relMeta = `{subDir}/Mod{moduleIdx}.meta.json`
						writeSynth(
							relMeta,
							`\{ "attributes": \{ "Order": {moduleIdx}, "Active": true \} \}\n`
						)
						if #editableMetas < 20 then
							table.insert(editableMetas, relMeta)
						end
					end
				end
			end
		end
	end

	-- Top up to exactly 5,000 files if needed.
	local extraIdx = 0
	while totalFiles < 5000 do
		extraIdx += 1
		local rel = `src/ReplicatedStorage/Extra/Bucket{extraIdx // 100}/File{extraIdx}.luau`
		writeSynth(rel, `return {extraIdx}\n`)
		if #editableScripts < 100 then
			table.insert(editableScripts, rel)
		end
	end

	return {
		project = SYNTH_PROJECT,
		editableScripts = editableScripts,
		editableMetas = editableMetas,
		totalFiles = totalFiles,
	}
end

type Case = {
	name: string,
	project: string,
	output: string,
}

type BenchRow = {
	name: string,
	rojoBuildMs: number,
	umbBuildMs: number,
	rojoSourcemapMs: number,
	umbSourcemapMs: number,
}

type ServeBenchResult = {
	files: number,
	firstSyncMs: number,
	serverReadyMs: number?,
	edits: number,
	minMs: number,
	p50Ms: number,
	p95Ms: number,
	maxMs: number,
}

local function percentile(sorted: { number }, p: number): number
	if #sorted == 0 then
		return 0
	end
	local idx = math.ceil((p / 100) * #sorted)
	idx = math.clamp(idx, 1, #sorted)
	return sorted[idx]
end

local function benchServe(synth: SynthInfo): ServeBenchResult
	local port = pickFreePort(SYNTH_DIR)
	local serverArgs = { "serve", synth.project, "--port", tostring(port) }
	local spawnAt = os.clock()
	-- No status icon while benchmarking.
	local noTray = { env = { UMBILICAL_NO_TRAY = "1" } }
	local server = if exePath
		then process.create(exePath, serverArgs, noTray)
		else process.create("lune", { "run", "src/main.luau", table.unpack(serverArgs) }, noTray)

	local serverReadyMs: number? = nil
	local serverLog: { string } = {}
	local function drain(stream: typeof(server.stdout))
		task.spawn(function()
			while true do
				local chunk = stream:read()
				if chunk == nil or chunk == "" then
					break
				end
				for line in string.gmatch(chunk, "[^\n]+") do
					table.insert(serverLog, line)
					local readyStr = string.match(line, "ready in (%d+) ms")
					if readyStr then
						serverReadyMs = tonumber(readyStr)
					end
				end
			end
		end)
	end
	drain(server.stdout)
	drain(server.stderr)

	local function stopServer()
		local req: net.FetchParams = {
			url = `http://127.0.0.1:{port}/stop`,
			method = "POST",
			headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
			body = "{}",
		}
		pcall(net.request, req)
		local s = os.clock()
		while os.clock() - s < 3 do
			if not pcall(net.request, `http://127.0.0.1:{port}/status`) then
				break
			end
			task.wait(0.05)
		end
		server:kill()
	end

	local okServe, resultOrErr = pcall(function(): ServeBenchResult
		while os.clock() - spawnAt < 60 do
			local ok, res = pcall(net.request, `http://127.0.0.1:{port}/status`)
			if ok and res.ok then
				break
			end
			task.wait(0.01)
		end

		local socket = net.socket(`ws://127.0.0.1:{port}`)
		local queue: { { type: string, at: number, message: any } } = {}
		socket:send(serde.encode("json", {
			type = "hello",
			protocol = 1,
			client = "tests/bench.luau",
			placeId = 0,
			placeName = "bench",
			capabilities = { "logs", "rpc" },
		}))

		task.spawn(function()
			while true do
				local raw = socket:next()
				if raw == nil then
					break
				end
				local at = os.clock()
				local msg = serde.decode("json", raw)
				if msg.revision then
					socket:send(serde.encode("json", { type = "ack", revision = msg.revision, errors = {} }))
				end
				table.insert(queue, { type = msg.type, at = at, message = msg })
			end
		end)

		local function waitFor(kind: string, timeout: number): (any?, number)
			local start = os.clock()
			while true do
				for i, item in queue do
					if item.type == kind then
						table.remove(queue, i)
						return item.message, item.at
					end
				end
				if os.clock() - start >= timeout then
					return nil, 0
				end
				task.wait(0.002)
			end
		end

		local welcome = waitFor("welcome", 10)
		assert(welcome ~= nil, "serve bench: missing welcome")
		local syncMsg, syncAt = waitFor("sync", 30)
		assert(syncMsg ~= nil, "serve bench: missing initial sync")
		local firstSyncMs = (syncAt - spawnAt) * 1000

		-- Ensure server finished initial sourcemap/watch settle.
		local waitReq: net.FetchParams = {
			url = `http://127.0.0.1:{port}/sync/wait`,
			method = "POST",
			headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
			body = '{"timeout":15}',
		}
		net.request(waitReq)
		task.wait(0.05)
		while waitFor("patch", 0) do
		end

		local latencies: { number } = {}
		local createdFiles: { string } = {}
		for i = 1, editsCount do
			local before = os.clock()
			if i % 10 == 5 and #createdFiles > 0 then
				local target = table.remove(createdFiles, 1) :: string
				fs.removeFile(`{SYNTH_DIR}/{target}`)
			elseif i % 10 == 3 then
				local rel = `src/ReplicatedStorage/Domain1/Sub1/Feature/BenchCreated{i}.luau`
				fs.writeFile(`{SYNTH_DIR}/{rel}`, `return {i}\n`)
				table.insert(createdFiles, rel)
			elseif i % 10 == 7 and #synth.editableMetas > 0 then
				local rel = synth.editableMetas[((i - 1) % #synth.editableMetas) + 1]
				fs.writeFile(`{SYNTH_DIR}/{rel}`, `\{ "attributes": \{ "Order": {i}, "Active": true \} \}\n`)
			else
				local rel = synth.editableScripts[((i - 1) % #synth.editableScripts) + 1]
				fs.writeFile(`{SYNTH_DIR}/{rel}`, `return \{ edit = {i} \}\n`)
			end

			local patch, patchAt = waitFor("patch", 30)
			assert(patch ~= nil, `serve bench: no patch for edit #{i}`)
			table.insert(latencies, (patchAt - before) * 1000)

			-- Let watcher/server settle before next edit so edits do not coalesce.
			net.request(waitReq)
			task.wait(0.06)
			while waitFor("patch", 0) do
			end
		end

		pcall(socket.close, socket)
		table.sort(latencies)
		return {
			files = synth.totalFiles,
			firstSyncMs = firstSyncMs,
			serverReadyMs = serverReadyMs,
			edits = #latencies,
			minMs = latencies[1],
			p50Ms = percentile(latencies, 50),
			p95Ms = percentile(latencies, 95),
			maxMs = latencies[#latencies],
		}
	end)

	stopServer()
	if not okServe then
		for _, line in serverLog do
			print("  [serve] " .. line)
		end
		error(resultOrErr)
	end
	return resultOrErr
end

if not fs.isDir(OUT) then
	fs.writeDir(OUT)
end

local synth = generateSynthProject()
print(`bench: generated {synth.totalFiles}-file project in {SYNTH_DIR}`)

local rows: { BenchRow } = {}
if not serveOnly then
	local cases: { Case } = {}
	if fs.isFile(`{subframeDir}/default.project.json`) then
		table.insert(cases, {
			name = "subframe",
			project = `{subframeDir}/default.project.json`,
			output = "rbxl",
		})
	else
		print(`skipped Subframe: {subframeDir}/default.project.json not found`)
	end
	for _, entry in corpus.load() do
		if only and not string.find(entry.name, only, 1, true) then
			continue
		end
		local proj = corpus.ensure(entry)
		table.insert(cases, {
			name = entry.name,
			project = proj,
			output = entry.output,
		})
	end
	table.insert(cases, {
		name = "synth-5000",
		project = synth.project,
		output = "rbxl",
	})

	if only then
		local filtered: { Case } = {}
		for _, case in cases do
			if string.find(case.name, only, 1, true) then
				table.insert(filtered, case)
			end
		end
		cases = filtered
	end

	for _, case in cases do
		local rojoOut = `{OUT}/{case.name}.rojo.{case.output}`
		local umbOut = `{OUT}/{case.name}.umb.{case.output}`
		local rojoSm = `{OUT}/{case.name}.rojo.sourcemap.json`
		local umbSm = `{OUT}/{case.name}.umb.sourcemap.json`

		local rojoBuild = bestOf(runs, function()
			return runCmd("rojo", { "build", case.project, "-o", rojoOut })
		end)
		local umbBuild = bestOf(runs, function()
			return runUmbilical({ "build", case.project, "-o", umbOut })
		end)
		local rojoSmMs = bestOf(runs, function()
			return runCmd("rojo", { "sourcemap", case.project, "-o", rojoSm })
		end)
		local umbSmMs = bestOf(runs, function()
			return runUmbilical({ "sourcemap", case.project, "-o", umbSm })
		end)

		print(
			string.format(
				"%-22s build: rojo %6.0f ms | umb %6.0f ms | sourcemap: rojo %6.0f ms | umb %6.0f ms",
				case.name,
				rojoBuild,
				umbBuild,
				rojoSmMs,
				umbSmMs
			)
		)
		table.insert(rows, {
			name = case.name,
			rojoBuildMs = rojoBuild,
			umbBuildMs = umbBuild,
			rojoSourcemapMs = rojoSmMs,
			umbSourcemapMs = umbSmMs,
		})
	end
end

local serveResult: ServeBenchResult? = nil
if not noServe then
	serveResult = benchServe(synth)
	local sr = serveResult :: ServeBenchResult
	print(
		string.format(
			"serve (%d files): first sync %.0f ms (server ready %s ms), patch latency over %d edits: min %.0f ms, p50 %.0f ms, p95 %.0f ms, max %.0f ms",
			sr.files,
			sr.firstSyncMs,
			if sr.serverReadyMs then string.format("%.0f", sr.serverReadyMs) else "?",
			sr.edits,
			sr.minMs,
			sr.p50Ms,
			sr.p95Ms,
			sr.maxMs
		)
	)
end

local function formatRatio(umb: number, rojo: number): string
	return string.format("%.2fx", umb / math.max(rojo, 1))
end

local lines: { string } = {
	"# Umbilical Benchmarks",
	"",
	`Mode: {if exePath then exePath else "lune run src/main.luau"} | Best of {runs} runs`,
	"",
	"## Build & Sourcemap (ms, Rojo 7.7.1 vs Umbilical)",
	"",
	"| Project | Rojo Build | Umbilical Build | Ratio | Rojo Sourcemap | Umbilical Sourcemap | Ratio |",
	"|---|---:|---:|---:|---:|---:|---:|",
}

for _, row in rows do
	table.insert(
		lines,
		string.format(
			"| %s | %.0f | %.0f | %s | %.0f | %.0f | %s |",
			row.name,
			row.rojoBuildMs,
			row.umbBuildMs,
			formatRatio(row.umbBuildMs, row.rojoBuildMs),
			row.rojoSourcemapMs,
			row.umbSourcemapMs,
			formatRatio(row.umbSourcemapMs, row.rojoSourcemapMs)
		)
	)
end

if serveResult then
	local sr = serveResult
	table.insert(lines, "")
	table.insert(lines, `## Serve ({sr.files}-file synthetic project)`)
	table.insert(lines, "")
	table.insert(lines, "| Metric | Value |")
	table.insert(lines, "|---|---:|")
	table.insert(lines, string.format("| First sync (spawn to WebSocket `sync`) | %.0f ms |", sr.firstSyncMs))
	if sr.serverReadyMs then
		table.insert(lines, string.format("| Server initial snapshot ready | %.0f ms |", sr.serverReadyMs))
	end
	table.insert(lines, string.format("| Patch latency min (%d edits) | %.0f ms |", sr.edits, sr.minMs))
	table.insert(lines, string.format("| Patch latency p50 (%d edits) | %.0f ms |", sr.edits, sr.p50Ms))
	table.insert(lines, string.format("| Patch latency p95 (%d edits) | %.0f ms |", sr.edits, sr.p95Ms))
	table.insert(lines, string.format("| Patch latency max (%d edits) | %.0f ms |", sr.edits, sr.maxMs))
end

-- Preserve existing Baseline and/or Profile breakdown sections if present in docs/bench.md.
local preservedTail = ""
if fs.isFile(DOC_PATH) then
	local existing = fs.readFile(DOC_PATH)
	local idx = string.find(existing, "\n## Baseline", 1, true)
		or string.find(existing, "\n## Profile breakdown", 1, true)
	if idx then
		preservedTail = "\n" .. string.sub(existing, idx + 1)
	end
end

local markdown = table.concat(lines, "\n") .. "\n" .. preservedTail

if not noWrite and not only and not serveOnly then
	if not fs.isDir("docs") then
		fs.writeDir("docs")
	end
	fs.writeFile(DOC_PATH, markdown)
	print(`wrote {DOC_PATH}`)
end

print("")
print(markdown)
