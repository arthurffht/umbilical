--!strict
-- Tests the `umbilical-native` helper: file watching (create, modify, delete, rename file & folder,
-- nested folders, non-ASCII names, 2,000-file burst, stdin EOF exit, latency, idle CPU, RAM) and
-- `studio` exit-code forwarding.
--
--   lune run tests/native.luau [--exe <umbilical.exe>]

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local native = require("../src/lib/native")
local pathLib = require("../src/lib/path")
local peResources = require("./lib/pe_resources")
local platform = require("../src/lib/platform")

local exeIndex = table.find(process.args, "--exe")
local EXE = if exeIndex then process.args[exeIndex + 1] else nil
local STAMP = string.format("%d-%d", os.time(), math.floor((os.clock() % 1000) * 1000))
local WORK = pathLib.absolute(`build/native-test-{STAMP}`)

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

local helperPath: string
if EXE then
	local doc = process.exec(EXE, { "doctor", "--json" })
	local decodedOk, docData = pcall(serde.decode, "json" :: "json", doc.stdout)
	local doctorNativePath: string? = nil
	if decodedOk and type(docData) == "table" and type(docData.checks) == "table" then
		for _, c in docData.checks do
			if c.name == "Native helper" and c.ok and type(c.detail) == "string" then
				doctorNativePath = string.match(c.detail, "%((.+)%)$")
			end
		end
	end
	check(
		"umbilical.exe doctor reports Native helper",
		doctorNativePath ~= nil and fs.isFile(doctorNativePath :: string),
		doc.stdout .. doc.stderr
	)
	helperPath = doctorNativePath or native.extractCached()

	local expectedVersion = string.match(fs.readFile("src/main.luau"), 'local VERSION = "([^"]+)"') or ""
	if platform.isWindows() then
		for _, spec in
			{
				{ label = "umbilical.exe", path = EXE :: string, orig = "umbilical.exe" },
				{
					label = "extracted umbilical-native.exe",
					path = helperPath,
					orig = "umbilical-native.exe",
				},
			}
		do
			local okRead, resOrErr = pcall(peResources.read, spec.path)
			check(`{spec.label} PE resources readable`, okRead, tostring(resOrErr))
			if okRead then
				local res = resOrErr :: peResources.ParsedResources
				local group = res.iconGroups[1]
				local has256 = false
				if group then
					for _, entry in group do
						if
							entry.width == 256
							and entry.height == 256
							and string.sub(entry.data, 1, 4) == "\137PNG"
						then
							has256 = true
						end
					end
				end
				check(`{spec.label} has icon group with 256px PNG`, group ~= nil and has256)
				check(
					`{spec.label} version strings match`,
					res.versionStrings.ProductName == "Umbilical"
						and res.versionStrings.FileDescription == "Umbilical"
						and res.versionStrings.FileVersion == expectedVersion
						and res.versionStrings.ProductVersion == expectedVersion
						and res.versionStrings.OriginalFilename == spec.orig,
					`ProductName={tostring(res.versionStrings.ProductName)} FileVersion={tostring(
						res.versionStrings.FileVersion
					)} OriginalFilename={tostring(res.versionStrings.OriginalFilename)}`
				)
			end
		end
	elseif platform.isMacOS() then
		local bundleDir = pathLib.parent(pathLib.parent(pathLib.parent(helperPath)))
		local plistPath = pathLib.join(bundleDir, "Contents/Info.plist")
		local icnsPath = pathLib.join(bundleDir, "Contents/Resources/Umbilical.icns")
		local lint = process.exec("plutil", { "-lint", plistPath })
		local verify = process.exec("codesign", { "--verify", "--deep", "--strict", bundleDir })
		check(
			"extracted macOS helper bundle valid and signed",
			fs.isFile(plistPath)
				and fs.isFile(icnsPath)
				and string.sub(fs.readFile(icnsPath), 1, 4) == "icns"
				and lint.ok
				and verify.ok,
			`lint={lint.stdout}{lint.stderr} codesign={verify.stdout}{verify.stderr}`
		)
	end
else
	helperPath = native.executable()
end

local helperSize = #fs.readFile(helperPath)
print(
	string.format(
		"helper: %s (%d bytes / %.1f KB)",
		pathLib.display(helperPath),
		helperSize,
		helperSize / 1024
	)
)

-- 1. `studio` subcommand forwards PID, summary, and exit code
do
	local studioRes = if platform.isWindows()
		then process.exec(helperPath, { "studio", "cmd.exe", "/c", "exit", "7" })
		else process.exec(helperPath, { "studio", "/bin/sh", "-c", "exit 7" })
	local firstLine = string.match(studioRes.stdout, "^([^\r\n]+)")
	local pid = tonumber(firstLine or "")
	local hasSummary = string.find(studioRes.stdout, "STUDIO exit=7", 1, true) ~= nil
	check(
		"studio subcommand prints PID, summary, and forwards exit code",
		studioRes.code == 7 and pid ~= nil and pid > 0 and hasSummary,
		`code={studioRes.code} stdout={studioRes.stdout} stderr={studioRes.stderr}`
	)

	-- `open` subcommand respects UMBILICAL_EDITOR and passes -g file:line for VS Code-like editors
	local binDir = pathLib.join(WORK, "bin")
	fs.writeDir(binDir)
	local marker = pathLib.join(WORK, "opened.txt")
	local codeShim: string
	if platform.isWindows() then
		codeShim = pathLib.join(binDir, "code.cmd")
		fs.writeFile(codeShim, `@echo off\r\necho %* > "{platform.nativePath(marker)}"\r\n`)
	else
		codeShim = pathLib.join(binDir, "code")
		fs.writeFile(codeShim, `#!/bin/sh\nprintf '%s\n' "$*" > "{marker}"\n`)
		process.exec("chmod", { "+x", codeShim })
	end
	local env: { [string]: string } = {}
	for k, v in process.env do
		if type(v) == "string" then
			env[k] = v
		end
	end
	env.UMBILICAL_EDITOR = platform.nativePath(codeShim)
	local targetFile = pathLib.join(WORK, "sample.luau")
	fs.writeFile(targetFile, "return 1\n")
	local openRes = process.exec(helperPath, { "open", platform.nativePath(targetFile), "42" }, { env = env })
	local waitOpen = os.clock()
	while not fs.isFile(marker) and os.clock() - waitOpen < 3 do
		task.wait(0.02)
	end
	local openedText = if fs.isFile(marker) then fs.readFile(marker) else ""
	check(
		"open subcommand uses UMBILICAL_EDITOR with -g file:line",
		openRes.ok
			and string.find(openedText, "-g", 1, true) ~= nil
			and string.find(openedText, "sample.luau:42", 1, true) ~= nil,
		`ok={openRes.ok} text={openedText} stderr={openRes.stderr}`
	)
end

-- 2. `watch` subcommand tests
type WatchEvent = {
	kind: string,
	path: string,
	at: number,
}

local watchDir = pathLib.join(WORK, "watched")
fs.writeDir(watchDir)

local watchArg = platform.nativePath(watchDir)
local child = process.create(helperPath, { "watch", watchArg })

local ready = false
local events: { WatchEvent } = {}
local readerDone = false

task.spawn(function()
	local pending = ""
	while true do
		local chunk = child.stdout:read()
		if chunk == nil or chunk == "" then
			break
		end
		pending ..= chunk
		while true do
			local nl = string.find(pending, "\n", 1, true)
			if not nl then
				break
			end
			local line = string.gsub(string.sub(pending, 1, nl - 1), "\r$", "")
			pending = string.sub(pending, nl + 1)
			if line == "ready" then
				ready = true
			else
				local kind, full = string.match(line, "^(%a+)|(.*)$")
				if kind == "ready" then
					ready = true
				elseif kind and full then
					table.insert(events, { kind = kind, path = pathLib.normalize(full), at = os.clock() })
				end
			end
		end
	end
	readerDone = true
end)

local startWait = os.clock()
while not ready and os.clock() - startWait < 10 do
	task.wait(0.01)
end
check("watch emits ready within 10 s", ready)

local function waitForEvent(
	fromIndex: number,
	timeoutSec: number,
	predicate: (WatchEvent) -> boolean
): WatchEvent?
	local deadline = os.clock() + timeoutSec
	local cursor = fromIndex
	while os.clock() < deadline do
		while cursor <= #events do
			local ev = events[cursor]
			cursor += 1
			if predicate(ev) then
				return ev
			end
		end
		task.wait(0.002)
	end
	return nil
end

local function drainQuiet(quietSec: number): number
	local lastCount = #events
	local lastTime = os.clock()
	while os.clock() - lastTime < quietSec do
		if #events ~= lastCount then
			lastCount = #events
			lastTime = os.clock()
		end
		task.wait(0.01)
	end
	return #events + 1
end

local function pathEq(a: string, b: string): boolean
	return platform.pathsEqual(a, b)
end

-- Create, modify, delete
do
	local fileA = pathLib.join(watchDir, "alpha.luau")
	local idx = #events + 1
	local t0 = os.clock()
	fs.writeFile(fileA, "return 1\n")
	local created = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Created" and pathEq(ev.path, fileA)
	end)
	check("watch detects file create", created ~= nil)

	idx = drainQuiet(0.05)
	fs.writeFile(fileA, "return 2 -- modified\n")
	local modified = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Changed" and pathEq(ev.path, fileA)
	end)
	check("watch detects file modify", modified ~= nil)

	idx = drainQuiet(0.05)
	fs.removeFile(fileA)
	local deleted = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Deleted" and pathEq(ev.path, fileA)
	end)
	check("watch detects file delete", deleted ~= nil)
	local _ = t0
end

-- Rename file and folder
do
	local oldFile = pathLib.join(watchDir, "before.luau")
	local newFile = pathLib.join(watchDir, "after.luau")
	fs.writeFile(oldFile, "return 'rename'\n")
	local idx = drainQuiet(0.1)

	fs.move(oldFile, newFile)
	local sawOld = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Renamed" and pathEq(ev.path, oldFile)
	end)
	local sawNew = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Renamed" and pathEq(ev.path, newFile)
	end)
	check("watch detects file rename (old and new)", sawOld ~= nil and sawNew ~= nil)

	local oldDir = pathLib.join(watchDir, "DirOld")
	local newDir = pathLib.join(watchDir, "DirNew")
	fs.writeDir(oldDir)
	fs.writeFile(pathLib.join(oldDir, "inner.luau"), "return true\n")
	idx = drainQuiet(0.1)

	fs.move(oldDir, newDir)
	local sawDirOld = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Renamed" and pathEq(ev.path, oldDir)
	end)
	local sawDirNew = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Renamed" and pathEq(ev.path, newDir)
	end)
	check("watch detects folder rename (old and new)", sawDirOld ~= nil and sawDirNew ~= nil)
end

-- Nested folders
do
	local deepDir = pathLib.join(watchDir, "nested/one/two/three")
	local deepFile = pathLib.join(deepDir, "Leaf.luau")
	local idx = drainQuiet(0.05)
	fs.writeDir(deepDir)
	fs.writeFile(deepFile, "return 'deep'\n")
	local sawLeaf = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Created" and pathEq(ev.path, deepFile)
	end)
	check("watch detects nested folder file create", sawLeaf ~= nil)
end

-- Non-ASCII file names
do
	local nonAscii = pathLib.join(watchDir, "café_não_日本語.luau")
	local idx = drainQuiet(0.05)
	fs.writeFile(nonAscii, "return 'utf8'\n")
	local sawCreate = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Created" and pathEq(ev.path, nonAscii)
	end)
	idx = drainQuiet(0.05)
	fs.writeFile(nonAscii, "return 'utf8-edit'\n")
	local sawEdit = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Changed" and pathEq(ev.path, nonAscii)
	end)
	idx = drainQuiet(0.05)
	fs.removeFile(nonAscii)
	local sawDel = waitForEvent(idx, 5, function(ev)
		return ev.kind == "Deleted" and pathEq(ev.path, nonAscii)
	end)
	check("watch handles non-ASCII UTF-8 file names", sawCreate ~= nil and sawEdit ~= nil and sawDel ~= nil)
end

-- Latency benchmark (10 single-file creates)
local latenciesMs: { number } = {}
for i = 1, 10 do
	local f = pathLib.join(watchDir, `lat_{i}.luau`)
	local idx = drainQuiet(0.02)
	local t0 = os.clock()
	fs.writeFile(f, `return {i}\n`)
	local ev = waitForEvent(idx, 5, function(e)
		return e.kind == "Created" and pathEq(e.path, f)
	end)
	if ev then
		table.insert(latenciesMs, (ev.at - t0) * 1000)
	end
end
table.sort(latenciesMs)
local medianLatency = if #latenciesMs > 0 then latenciesMs[math.ceil(#latenciesMs / 2)] else -1
check(
	string.format("watch event latency (median %.2f ms over %d samples)", medianLatency, #latenciesMs),
	#latenciesMs == 10 and medianLatency < 50
)

-- Burst of 2,000 files (no event lost, or an Overflow line)
do
	local burstDir = pathLib.join(watchDir, "burst")
	fs.writeDir(burstDir)
	local idx = drainQuiet(0.1)
	local expected: { [string]: boolean } = {}
	for i = 1, 2000 do
		local name = string.format("f_%04d.txt", i)
		local p = pathLib.join(burstDir, name)
		expected[string.lower(p)] = true
		fs.writeFile(p, "x")
	end

	local seenCreated: { [string]: boolean } = {}
	local createdCount = 0
	local sawOverflow = false
	local cursor = idx
	local deadline = os.clock() + 15
	while os.clock() < deadline do
		while cursor <= #events do
			local ev = events[cursor]
			cursor += 1
			if ev.kind == "Overflow" then
				sawOverflow = true
			elseif ev.kind == "Created" then
				local key = string.lower(ev.path)
				if expected[key] and not seenCreated[key] then
					seenCreated[key] = true
					createdCount += 1
				end
			end
		end
		if createdCount == 2000 or sawOverflow then
			break
		end
		task.wait(0.01)
	end
	check(
		`watch handles 2,000-file burst ({createdCount}/2000 Created, overflow={sawOverflow})`,
		createdCount == 2000 or sawOverflow
	)
end

-- Idle CPU and RAM measurement over 5 seconds (Windows)
if platform.isWindows() then
	drainQuiet(0.3)
	local function sampleProc(): (number?, number?)
		local psCmd = "$p = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*native-test-"
			.. STAMP
			.. '*\' } | Select-Object -First 1; if ($p) { $gp = Get-Process -Id $p.ProcessId; "$($gp.TotalProcessorTime.TotalMilliseconds)|$($gp.WorkingSet64)" }'
		local ps = process.exec("powershell", {
			"-NoProfile",
			"-Command",
			psCmd,
		})
		if not ps.ok then
			return nil, nil
		end
		local cpuStr, wsStr = string.match(ps.stdout, "([%d%.]+)|(%d+)")
		return tonumber(cpuStr or ""), tonumber(wsStr or "")
	end

	local cpu1, _ws1 = sampleProc()
	task.wait(5)
	local cpu2, ws2 = sampleProc()
	if cpu1 and cpu2 and ws2 then
		local deltaCpuMs = cpu2 - cpu1
		local ramMB = ws2 / (1024 * 1024)
		print(
			string.format(
				"metrics: latency_median=%.2f ms, idle_cpu_5s=%.2f ms, ram=%.2f MB (C# watcher was 13 MB), size=%.1f KB",
				medianLatency,
				deltaCpuMs,
				ramMB,
				helperSize / 1024
			)
		)
		check(
			string.format("watch idle CPU unchanged over 5 s (delta %.2f ms)", deltaCpuMs),
			deltaCpuMs <= 15
		)
		check(string.format("watch RAM %.2f MB (< 13 MB C# watcher)", ramMB), ramMB < 13)
	else
		check("measured watch process CPU and RAM", false, "could not query process metrics")
	end
end

-- Stdin EOF exits cleanly
do
	child.stdin:close()
	local exited = false
	local exitOk = false
	task.spawn(function()
		local st = child:status()
		exitOk = st.ok
		exited = true
	end)
	local waitClose = os.clock()
	while not (exited and readerDone) and os.clock() - waitClose < 5 do
		task.wait(0.01)
	end
	if not exited then
		child:kill()
	end
	check("watch exits cleanly when stdin closes", exited and exitOk)
end

pcall(fs.removeDir, WORK)

if failures > 0 then
	print(`NATIVE FAILED: {failures} check(s)`)
	process.exit(1)
end
print("NATIVE OK")
process.exit(0)
