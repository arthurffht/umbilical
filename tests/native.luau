--!strict
-- Tests the `umbilical-native` helper: file watching (create, modify, delete, rename file & folder,
-- nested folders, non-ASCII names, 2,000-file burst, stdin EOF exit, latency, idle CPU, RAM) and
-- `studio` exit-code forwarding, `open`, and `tray` (test mode on every OS; the real icon where there is a desktop,
-- checked from outside on Windows with tests/lib/tray_probe.ps1).
--
--   lune run tests/native.luau [--exe <umbilical.exe>]

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local native = require("../src/lib/native")
local identity = require("./lib/identity")
local pathLib = require("../src/lib/path")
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

	if platform.isWindows() then
		identity.windows(check, "umbilical.exe", EXE :: string, "umbilical.exe")
		identity.windows(check, "extracted umbilical-native.exe", helperPath, "umbilical-native.exe")
	elseif platform.isMacOS() then
		identity.macBundle(check, helperPath)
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
		-- 13 MB is what the old C# watcher used on Windows x64; on Arm64 the same helper measures about 14 MB. Lune
		-- may run emulated as x64 on Windows on Arm (process.arch says x86_64 there), so ask Windows for the CPU too.
		local armCpu = process.arch == "aarch64"
			or string.find(string.upper(process.env.PROCESSOR_IDENTIFIER or ""), "ARM", 1, true) ~= nil
		local ramLimit = if armCpu then 18 else 13
		check(string.format("watch RAM %.2f MB (< %d MB)", ramMB, ramLimit), ramMB < ramLimit)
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

-- The Linux helper's polling mode (WSL's /mnt drives, network and FUSE file systems, the inotify limit): it sees
-- creations, changes and deletions, and a rename as a deletion plus a creation.
if process.os == "linux" then
	local pollDir = pathLib.join(WORK, "polled")
	fs.writeDir(pollDir)
	fs.writeFile(pathLib.join(pollDir, "existing.luau"), "return 0\n")
	local poller = process.create(
		helperPath,
		{ "watch", platform.nativePath(pollDir) },
		{ env = { UMBILICAL_WATCH = "poll", UMBILICAL_POLL_MS = "50" } }
	)
	local pollReady = false
	local pollEvents: { WatchEvent } = {}
	task.spawn(function()
		local pending = ""
		while true do
			local chunk = poller.stdout:read()
			if chunk == nil or chunk == "" then
				break
			end
			pending ..= chunk
			while true do
				local nl = string.find(pending, "\n", 1, true)
				if not nl then
					break
				end
				local line = string.sub(pending, 1, nl - 1)
				pending = string.sub(pending, nl + 1)
				local kind, full = string.match(line, "^(%a+)|(.*)$")
				if line == "ready" or kind == "ready" then
					pollReady = true
				elseif kind and full then
					table.insert(pollEvents, { kind = kind, path = pathLib.normalize(full), at = os.clock() })
				end
			end
		end
	end)
	local function waitPoll(kind: string, target: string): boolean
		local deadline = os.clock() + 5
		while os.clock() < deadline do
			for _, ev in pollEvents do
				if ev.kind == kind and pathEq(ev.path, target) then
					return true
				end
			end
			task.wait(0.01)
		end
		return false
	end
	local readyWait = os.clock()
	while not pollReady and os.clock() - readyWait < 10 do
		task.wait(0.01)
	end
	local fileA = pathLib.join(pollDir, "polled.luau")
	local deep = pathLib.join(pollDir, "a/b/Deep.luau")
	local moved = pathLib.join(pollDir, "moved.luau")
	fs.writeFile(fileA, "return 1\n")
	local created = waitPoll("Created", fileA)
	task.wait(0.1)
	fs.writeFile(fileA, "return 2\n") -- same size: only the modification time tells
	local changed = waitPoll("Changed", fileA)
	fs.writeDir(pathLib.join(pollDir, "a/b"))
	fs.writeFile(deep, "return 'deep'\n")
	local nested = waitPoll("Created", deep)
	fs.move(fileA, moved)
	local renamed = waitPoll("Deleted", fileA) and waitPoll("Created", moved)
	fs.removeFile(moved)
	local deleted = waitPoll("Deleted", moved)
	check(
		"watch polling mode sees create, change, nested create, rename and delete",
		pollReady and created and changed and nested and renamed and deleted,
		`ready={pollReady}, created={created}, changed={changed}, nested={nested}, renamed={renamed}, deleted={deleted}`
	)
	poller.stdin:close()
	local pollExit = os.clock()
	local exited = false
	task.spawn(function()
		poller:status()
		exited = true
	end)
	while not exited and os.clock() - pollExit < 5 do
		task.wait(0.01)
	end
	if not exited then
		poller:kill()
	end
	check("watch polling mode exits when stdin closes", exited)
end

-- Links (Rojo #278, #392): `realpath` resolves them (serve maps events from a link's target back to the project's
-- path), and a link to an ancestor does not make the watch endless (the Linux helper walks into linked folders).
do
	local linkDir = pathLib.join(WORK, "links")
	fs.writeDir(pathLib.join(linkDir, "target/inner"))
	fs.writeFile(pathLib.join(linkDir, "target/inner/File.luau"), "return 1\n")
	local function makeLink(link: string, target: string): boolean
		local result = if process.os == "windows"
			then process.exec(
				"cmd.exe",
				{ "/d", "/c", "mklink", "/J", platform.nativePath(link), platform.nativePath(target) }
			)
			else process.exec("ln", { "-s", target, link })
		return result.ok
	end
	local linked = makeLink(pathLib.join(linkDir, "via"), pathLib.join(linkDir, "target"))
		and makeLink(pathLib.join(linkDir, "target/inner/up"), linkDir)
		and makeLink(pathLib.join(linkDir, "target/inner/up2"), linkDir)
	if not linked then
		print("note: skipped the link tests: cannot create links here")
	else
		local resolver = process.create(helperPath, { "realpath" })
		resolver.stdin:write(table.concat({
			platform.nativePath(pathLib.join(linkDir, "via/inner")),
			platform.nativePath(pathLib.join(linkDir, "target")),
			platform.nativePath(pathLib.join(linkDir, "missing")),
		}, "\n") .. "\n")
		resolver.stdin:close()
		local answers = string.split((string.gsub(resolver.stdout:readToEnd(), "\r", "")), "\n")
		resolver:status()
		local shown = table.concat(answers, " | ")
		check(
			"realpath resolves a path through a link",
			#answers == 4
				and answers[1] ~= ""
				and answers[2] ~= ""
				and pathEq(
					pathLib.normalize(answers[1]),
					pathLib.join(pathLib.normalize(answers[2]), "inner")
				),
			shown
		)
		check(
			"realpath answers an empty line for a missing path",
			answers[3] == "" and answers[4] == "",
			shown
		)

		-- Both the native watch and, on Linux, the polling mode.
		local modes: { { name: string, env: { [string]: string }? } } = { { name = "watch", env = nil } }
		if process.os == "linux" then
			table.insert(
				modes,
				{ name = "watch polling mode", env = { UMBILICAL_WATCH = "poll", UMBILICAL_POLL_MS = "50" } }
			)
		end
		for index, mode in modes do
			local watching = process.create(
				helperPath,
				{ "watch", platform.nativePath(linkDir) },
				if mode.env then { env = mode.env } else nil
			)
			local linkReady = false
			local seen: { string } = {}
			task.spawn(function()
				local pending = ""
				while true do
					local chunk = watching.stdout:read()
					if chunk == nil or chunk == "" then
						break
					end
					pending ..= chunk
					for line in string.gmatch(pending, "([^\n]*)\n") do
						line = string.gsub(line, "\r$", "")
						if line == "ready" or string.sub(line, 1, 6) == "ready|" then
							linkReady = true
						else
							table.insert(seen, line)
						end
					end
					pending = string.match(pending, "[^\n]*$") or ""
				end
			end)
			local readyWait = os.clock()
			while not linkReady and os.clock() - readyWait < 10 do
				task.wait(0.01)
			end
			local name = `New{index}.luau`
			fs.writeFile(pathLib.join(linkDir, `target/inner/{name}`), "return 2\n")
			local reported = false
			local eventWait = os.clock()
			while not reported and os.clock() - eventWait < 5 do
				for _, line in seen do
					if string.find(line, name, 1, true) then
						reported = true
					end
				end
				task.wait(0.01)
			end
			check(
				`{mode.name} starts over a link to an ancestor and reports changes`,
				linkReady and reported,
				`ready={linkReady}, events: {table.concat(seen, " ; ")}`
			)
			watching.stdin:close()
			local exitWait = os.clock()
			local exited = false
			task.spawn(function()
				watching:status()
				exited = true
			end)
			while not exited and os.clock() - exitWait < 5 do
				task.wait(0.01)
			end
			if not exited then
				watching:kill()
			end
		end
	end
end

-- 3. `tray` subcommand: the status icon.
type Helper = {
	child: process.ChildProcess,
	send: (line: string) -> (),
	-- The next line of the helper, or nil.
	read: (timeout: number?) -> string?,
	-- Waits for the helper to exit and returns its exit code, or nil if it does not exit.
	wait: () -> number?,
}

local function spawnHelper(args: { string }, env: { [string]: string }?): Helper
	local proc = process.create(helperPath, args, if env then { env = env } else nil)
	local lines: { string } = {}
	local cursor = 0
	task.spawn(function()
		local pending = ""
		while true do
			local chunk = proc.stdout:read()
			if chunk == nil or chunk == "" then
				break
			end
			pending ..= chunk
			while true do
				local nl = string.find(pending, "\n", 1, true)
				if not nl then
					break
				end
				table.insert(lines, (string.gsub(string.sub(pending, 1, nl - 1), "\r$", "")))
				pending = string.sub(pending, nl + 1)
			end
		end
	end)
	task.spawn(function()
		while true do
			local chunk = proc.stderr:read()
			if chunk == nil or chunk == "" then
				break
			end
		end
	end)
	return {
		child = proc,
		send = function(line: string)
			proc.stdin:write(line .. "\n")
		end,
		read = function(timeout: number?): string?
			local started = os.clock()
			while cursor >= #lines do
				if os.clock() - started > (timeout or 5) then
					return nil
				end
				task.wait(0.005)
			end
			cursor += 1
			return lines[cursor]
		end,
		wait = function(): number?
			local code: number? = nil
			task.spawn(function()
				code = proc:status().code
			end)
			local started = os.clock()
			while code == nil and os.clock() - started < 5 do
				task.wait(0.01)
			end
			if code == nil then
				proc:kill()
			end
			return code
		end,
	}
end

local function utf16Length(text: string): number
	local units = 0
	for _, codepoint in utf8.codes(text) do
		units += if codepoint >= 0x10000 then 2 else 1
	end
	return units
end

-- There is no status icon on Linux yet: the helper says so, and `serve` goes on without one.
if platform.isLinux() then
	local helper = spawnHelper({ "tray", "Näme" })
	local first = helper.read(10)
	check(
		"tray says it is unavailable on linux",
		first == "unavailable|no status icon on Linux",
		tostring(first)
	)
	check("an unavailable tray exits cleanly on linux", helper.wait() == 0)
end

-- Test mode: no UI, every applied state is echoed and menu clicks are simulated.
do
	local helper = spawnHelper({ "tray", "Näme", "--test" })
	local first = helper.read(10)
	check("tray --test is ready", first == "ready", tostring(first))

	local function applied(label: string, line: string, expected: { string })
		helper.send(line)
		for _, want in expected do
			local got = helper.read()
			check(`tray --test {label}`, got == want, `got {tostring(got)}`)
		end
	end
	local function state(fields: { [string]: any }): string
		return serde.encode("json", fields)
	end

	applied(
		"waiting",
		'{"state":"waiting","project":"Subframe","port":34873,"clients":0,"revision":1,"error":null}',
		{ "applied|waiting|Umbilical: Subframe, port 34873, waiting for Studio (r1)" }
	)
	applied(
		"synced",
		'{"state":"synced","project":"Subframe","port":34873,"clients":1,"revision":42,"error":null}',
		{ "applied|synced|Umbilical: Subframe, port 34873, 1 Studio connected, in sync (r42)" }
	)
	applied(
		"syncing",
		state({ state = "syncing", project = "Subframe", port = 34873, clients = 2, revision = 43 }),
		{ "applied|syncing|Umbilical: Subframe, port 34873, 2 Studios connected, syncing (r43)" }
	)
	applied(
		"error shows the first line of the message",
		state({
			state = "error",
			project = "Subframe",
			port = 34873,
			clients = 1,
			revision = 43,
			error = "default.project.json:\tinvalid JSON\r\nsecond line",
		}),
		{
			"applied|error|Umbilical: Subframe, port 34873, 1 Studio connected, error (r43): default.project.json: invalid JSON",
		}
	)
	applied(
		"building",
		state({ state = "building", project = "Fixture", command = "build --watch" }),
		{ "applied|building|Umbilical: Fixture, build --watch, building" }
	)
	applied(
		"ok",
		state({ state = "ok", project = "Fixture", command = "sourcemap --watch" }),
		{ "applied|ok|Umbilical: Fixture, sourcemap --watch, up to date" }
	)
	applied(
		"names the tray when the state names no project",
		state({ state = "waiting", port = 1 }),
		{ "applied|waiting|Umbilical: Näme, port 1, waiting for Studio" }
	)
	applied(
		"notifies a break",
		state({
			state = "error",
			project = "Fixture",
			command = "build --watch",
			error = "boom",
			notify = "broken",
		}),
		{
			"applied|error|Umbilical: Fixture, build --watch, error: boom",
			"notify|Umbilical: Fixture|The project has an error: boom",
		}
	)
	applied(
		"notifies a recovery",
		state({ state = "ok", project = "Fixture", command = "build --watch", notify = "fixed" }),
		{
			"applied|ok|Umbilical: Fixture, build --watch, up to date",
			"notify|Umbilical: Fixture|The project builds again.",
		}
	)

	helper.send(
		state({ state = "error", project = "Fixture", port = 5, error = string.rep("日本語🚀 ", 60) })
	)
	local long = helper.read() or ""
	local tooltip = string.match(long, "^applied|error|(.*)$") or ""
	check(
		"tray --test cuts a long tooltip to what Windows holds",
		utf8.len(tooltip) ~= nil
			and utf16Length(tooltip) <= 127
			and utf16Length(tooltip) >= 126
			and string.sub(tooltip, -3) == "…",
		long
	)

	helper.send("not json")
	helper.send('{"state":"nonsense"}')
	helper.send("[1, 2]")
	applied(
		"ignores lines that are not states",
		state({ state = "synced", project = "P", port = 7, clients = 1, revision = 2 }),
		{ "applied|synced|Umbilical: P, port 7, 1 Studio connected, in sync (r2)" }
	)
	for _, choice in { "stop", "open-folder", "open-editor", "copy-port" } do
		applied(`click {choice}`, `click|{choice}`, { choice })
	end
	helper.send("click|format-disk")
	helper.send(state({ state = "ok", project = "P", command = "build --watch" }))
	check(
		"tray --test ignores unknown clicks",
		helper.read() == "applied|ok|Umbilical: P, build --watch, up to date"
	)
	helper.send("click|copy-port")
	applied("offers no port to copy without a port", "click|stop", { "stop" })

	helper.child.stdin:close()
	local code = helper.wait()
	check("tray --test exits cleanly when stdin closes", code == 0, tostring(code))
end

-- Over SSH there is no desktop to show the icon on.
if not platform.isLinux() then
	local helper = spawnHelper({ "tray", "ssh" }, { SSH_CONNECTION = "10.0.0.2 50000 10.0.0.1 22" })
	local line = helper.read(10)
	local code = helper.wait()
	check("tray is unavailable over SSH", line == "unavailable|SSH session" and code == 0, `{line} {code}`)
end

-- The real icon. On CI there may be no desktop session; on this Windows machine there must be one.
local onCi = (process.env.CI or "") ~= ""
local trayName = `umbilical-test-{STAMP}`

-- Returns the window, whether the shell finds the icon, whether `-Delete` still found one to delete, and the output.
local function probe(args: { string }): (string, boolean, boolean, string)
	local full = {
		"-NoProfile",
		"-ExecutionPolicy",
		"Bypass",
		"-File",
		platform.nativePath(pathLib.absolute("tests/lib/tray_probe.ps1")),
	}
	table.move(args, 1, #args, #full + 1, full)
	local result = process.exec("powershell", full)
	local window, present, deleted = string.match(result.stdout, "window=(%d+) present=(%a+) deleted=(%S+)")
	return window or "0", present == "True", deleted == "True", result.stdout .. result.stderr
end

-- Nothing of the icon of `window` is left in the shell (and if something is, this removes it).
local function iconGone(window: string): (boolean, string)
	local _, present, deleted, output = probe({ "-Window", window, "-Delete" })
	return window ~= "0" and string.find(output, "present=", 1, true) ~= nil and not present and not deleted,
		output
end

do
	local helper = spawnHelper({ "tray", trayName })
	local first = helper.read(20) or ""
	local unavailable = string.sub(first, 1, 12) == "unavailable|"
	if platform.isWindows() and not onCi then
		check("tray shows its icon", first == "ready", first)
	else
		check("tray shows its icon or says why not", first == "ready" or unavailable, first)
	end
	print(`note: the tray's real mode printed {first}`)
	if first == "ready" then
		for _, kind in { "waiting", "syncing", "synced", "error", "building", "ok" } do
			helper.send(
				serde.encode("json", { state = kind, project = "Fixture", port = 34873, error = "boom" })
			)
		end
		task.wait(0.5)
		local window = "0"
		if platform.isWindows() then
			local found, present, _, output = probe({ "-Name", trayName })
			window = found
			check("tray icon is known to the shell", present, output)
			print((string.gsub(output, "%s+$", "")))
		end
		helper.child.stdin:close()
		local code = helper.wait()
		check("tray exits cleanly when stdin closes", code == 0, tostring(code))
		if platform.isWindows() then
			check("tray removed its icon", iconGone(window))
		end
	elseif unavailable then
		local code = helper.wait()
		check("an unavailable tray exits cleanly", code == 0, tostring(code))
	end

	if first == "ready" and platform.isWindows() then
		-- The control: a helper ended without a chance to clean up leaves a ghost, which the probe must see.
		local killed = spawnHelper({ "tray", trayName .. "-ghost" })
		local shown = killed.read(20) == "ready"
		local window, present = probe({ "-Name", trayName .. "-ghost" })
		killed.child:kill()
		killed.wait()
		local _, found, _, foundOutput = probe({ "-Window", window })
		local _, left, deleted, deleteOutput = probe({ "-Window", window, "-Delete" })
		print((string.gsub(foundOutput .. deleteOutput, "%s+$", "")))
		-- Windows 10 keeps such a ghost. A newer one may drop the icon of a dead process by itself (Windows Server
		-- 2025 on CI does), and then the removal checks here cannot tell whether the helper did it.
		local ver = process.exec("cmd", { "/c", "ver" }).stdout
		local build = tonumber(string.match(ver, "%d+%.%d+%.(%d+)")) or 0
		if found or deleted or build < 22000 then
			check(
				"the probe sees an icon that was not removed",
				shown and present and (found or deleted),
				deleteOutput
			)
		else
			print(
				`note: Windows build {build} drops the icon of a killed process by itself; no ghost to detect`
			)
		end
		check("... and the test cleans it up", not left and iconGone(window), deleteOutput)

		-- A parent that dies without closing anything.
		local parent = process.create("powershell", {
			"-NoProfile",
			"-ExecutionPolicy",
			"Bypass",
			"-File",
			platform.nativePath(pathLib.absolute("tests/lib/tray_parent.ps1")),
			platform.nativePath(helperPath),
			trayName .. "-orphan",
		})
		local output = ""
		task.spawn(function()
			while true do
				local chunk = parent.stdout:read()
				if chunk == nil or chunk == "" then
					break
				end
				output ..= chunk
			end
		end)
		local started = os.clock()
		while not string.find(output, "\n", 1, true) and os.clock() - started < 20 do
			task.wait(0.05)
		end
		local pid = string.match(output, "^ready (%d+)")
		local orphanWindow, orphanPresent = probe({ "-Name", trayName .. "-orphan" })
		parent:kill()
		local function running(): boolean
			local list = process.exec("tasklist", { "/FI", `PID eq {pid}`, "/NH" })
			return string.find(list.stdout, "umbilical-native", 1, true) ~= nil
		end
		local killedAt = os.clock()
		while pid and running() and os.clock() - killedAt < 10 do
			task.wait(0.1)
		end
		local gone, goneOutput = iconGone(orphanWindow)
		check(
			"tray exits and removes its icon when its parent is killed",
			pid ~= nil and orphanPresent and not running() and gone,
			`{output} {goneOutput}`
		)
	end
end

pcall(fs.removeDir, WORK)

if failures > 0 then
	print(`NATIVE FAILED: {failures} check(s)`)
	process.exit(1)
end
print("NATIVE OK")
process.exit(0)
