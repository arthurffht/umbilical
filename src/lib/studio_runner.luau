--!strict
-- Runs Roblox Studio through its official CLI (RunScript task) with hidden windows and focus restoration,
-- without touching any Studio window the user already has open, via `umbilical-native studio`.

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local task = require("@lune/task")

local native = require("./native")
local pathLib = require("./path")

local studioRunner = {}

export type RunOptions = {
	place: string,
	script: string,
	out: string,
	timeout: number?,
	show: boolean?,
}

export type RunResult = {
	ok: boolean,
	exit: string,
	seconds: number,
	peakMB: number,
	summary: string,
	output: string,
}

local THROTTLE_FLAGS: { [string]: string } = {
	FFlagStudioDelayRenderThrottleOnFocusLoss = "True",
	DFFlagStudioDelayRenderThrottleOnFocusLoss = "True",
	FIntStudioRenderThrottleFocusLossDelaySeconds = "86400",
	DFIntStudioRenderThrottleFocusLossDelaySeconds = "86400",
}

local function windowsPath(p: string): string
	return (string.gsub(p, "/", "\\"))
end

function studioRunner.findStudioExecutable(): string?
	local localAppData = process.env.LOCALAPPDATA
	if not localAppData or localAppData == "" then
		return nil
	end
	local versions = pathLib.join(localAppData, "Roblox/Versions")
	if not fs.isDir(versions) then
		return nil
	end
	local bestExe: string? = nil
	local bestMtime = -1
	for _, name in fs.readDir(versions) do
		local exePath = pathLib.join(versions, name .. "/RobloxStudioBeta.exe")
		if fs.isFile(exePath) then
			local meta = fs.metadata(exePath)
			local mtime = if meta.exists and meta.modifiedAt then meta.modifiedAt.unixTimestamp else 0
			if mtime >= bestMtime then
				bestMtime = mtime
				bestExe = exePath
			end
		end
	end
	return bestExe
end

-- Ensures Studio does not throttle playtests immediately when hidden/unfocused.
function studioRunner.ensureThrottleFlags(localAppDataOverride: string?, onWarning: ((string) -> ())?)
	local localAppData = localAppDataOverride or process.env.LOCALAPPDATA
	if not localAppData or localAppData == "" then
		return
	end
	local warnOut = onWarning or function(message: string)
		stdio.ewrite(message .. "\n")
	end
	local versions = pathLib.join(localAppData, "Roblox/Versions")
	if not fs.isDir(versions) then
		return
	end
	for _, name in fs.readDir(versions) do
		local dirPath = pathLib.join(versions, name)
		if fs.isFile(pathLib.join(dirPath, "RobloxStudioBeta.exe")) then
			local settingsDir = pathLib.join(dirPath, "ClientSettings")
			local settingsPath = pathLib.join(settingsDir, "ClientAppSettings.json")
			local current: { [string]: any } = {}
			if fs.isFile(settingsPath) then
				local ok, decoded = pcall(function(): any
					return serde.decode("json" :: "json", fs.readFile(settingsPath))
				end)
				if ok and type(decoded) == "table" and decoded[1] == nil then
					current = decoded
				else
					warnOut(
						`warning: {pathLib.display(settingsPath)} could not be parsed as JSON; leaving it untouched`
					)
					continue
				end
			end
			local changed = false
			for key, value in THROTTLE_FLAGS do
				if current[key] ~= value then
					current[key] = value
					changed = true
				end
			end
			if changed then
				if not fs.isDir(settingsDir) then
					fs.writeDir(settingsDir)
				end
				fs.writeFile(settingsPath, serde.encode("json", current, true))
			end
		end
	end
end

function studioRunner.run(options: RunOptions): RunResult
	studioRunner.ensureThrottleFlags()
	local studioExe = studioRunner.findStudioExecutable()
	if not studioExe then
		return {
			ok = false,
			exit = "missing",
			seconds = 0,
			peakMB = 0,
			summary = "STUDIO exit=missing seconds=0 peakMB=0 hidden=0 focusReturned=0",
			output = "",
		}
	end

	if fs.isFile(options.out) then
		fs.removeFile(options.out)
	end

	local studioArgs = {
		"--task",
		"RunScript",
		"--localPlaceFile",
		windowsPath(options.place),
		"--runScriptFile",
		windowsPath(options.script),
		"--outputFile",
		windowsPath(options.out),
		"--quitAfterExecution",
	}

	local started = os.clock()
	local child: process.ChildProcess
	if options.show then
		child = process.create(windowsPath(studioExe), studioArgs)
	else
		local helperArgs = { "studio", windowsPath(studioExe) }
		table.move(studioArgs, 1, #studioArgs, 3, helperArgs)
		child = process.create(native.executable(), helperArgs)
	end

	local studioPid: number? = nil
	local summaryLine: string? = nil
	local stdoutBuf = ""
	local stderrBuf = ""
	local done = false
	local exitOk = false
	local exitCode = 1

	task.spawn(function()
		local pending = ""
		while true do
			local chunk = child.stdout:read()
			if chunk == nil or chunk == "" then
				break
			end
			stdoutBuf ..= chunk
			pending ..= chunk
			while true do
				local nl = string.find(pending, "\n", 1, true)
				if not nl then
					break
				end
				local line = string.gsub(string.sub(pending, 1, nl - 1), "\r$", "")
				pending = string.sub(pending, nl + 1)
				if not studioPid then
					local parsedPid = tonumber(string.match(line, "^(%d+)$"))
					if parsedPid then
						studioPid = parsedPid
					end
				end
				if string.sub(line, 1, 7) == "STUDIO " then
					summaryLine = line
				end
			end
		end
	end)

	task.spawn(function()
		stderrBuf = child.stderr:readToEnd()
	end)

	task.spawn(function()
		local status = child:status()
		exitOk = status.ok
		exitCode = status.code
		done = true
	end)

	local timeout = options.timeout or 300
	local timedOut = false
	while not done do
		if os.clock() - started >= timeout then
			timedOut = true
			break
		end
		task.wait(0.05)
	end

	if timedOut then
		if studioPid and process.os == "windows" then
			pcall(process.exec, "taskkill.exe", { "/PID", tostring(studioPid), "/T", "/F" })
		end
		child:kill()
		local seconds = math.floor(os.clock() - started)
		local output = if fs.isFile(options.out) then fs.readFile(options.out) else ""
		return {
			ok = false,
			exit = "timeout",
			seconds = seconds,
			peakMB = 0,
			summary = `STUDIO exit=timeout seconds={seconds} peakMB=0 hidden=0 focusReturned=0`,
			output = output,
		}
	end

	-- Allow stdout reader fiber a brief moment to drain the final summary line.
	local drainStart = os.clock()
	while not summaryLine and not options.show and os.clock() - drainStart < 0.2 do
		task.wait(0.01)
	end

	local elapsed = math.floor(os.clock() - started)
	local summary = summaryLine
		or (
			if options.show
				then `STUDIO exit={exitCode} seconds={elapsed} peakMB=0 hidden=0 focusReturned=0`
				else "STUDIO " .. stdoutBuf .. stderrBuf
		)
	local exitVal = string.match(summary, "exit=([^%s]+)") or (if exitOk then "0" else tostring(exitCode))
	local seconds = tonumber(string.match(summary, "seconds=(%d+)")) or elapsed
	local peakMB = tonumber(string.match(summary, "peakMB=(%d+)")) or 0
	local output = if fs.isFile(options.out) then fs.readFile(options.out) else ""
	return {
		ok = exitOk and exitVal == "0",
		exit = exitVal,
		seconds = seconds,
		peakMB = peakMB,
		summary = summary,
		output = output,
	}
end

return studioRunner
