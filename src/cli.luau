--!strict
-- Everyday CLI utilities that talk to a running `umbilical serve` or diagnose the local setup:
--   umbilical status [--port N] [--wait] [--json]
--   umbilical logs   [--port N] [--level L] [--contains S] [--limit N] [--follow|-f] [--clear] [--json]
--   umbilical eval   <CODE> [--port N] [--timeout S] [--json]
--   umbilical stop   [--port N]
--   umbilical doctor [PROJECT] [--port N] [--json]

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local task = require("@lune/task")

local native = require("./lib/native")
local pathLib = require("./lib/path")
local platform = require("./lib/platform")
local projectLib = require("./lib/project")

local cli = {}

local DEFAULT_PORT = 34873

function cli.studioPluginsFolder(): string?
	return platform.studioPluginsFolder()
end

function cli.resolvePort(explicit: number?, projectPath: string?): number
	if explicit then
		return explicit
	end
	if projectPath ~= nil then
		local located = projectLib.locate(projectPath)
		local proj = projectLib.load(located, nil)
		local envPort = tonumber(process.env.UMBILICAL_PORT)
		if envPort then
			return envPort
		end
		return proj.servePort or DEFAULT_PORT
	end
	local envPort = tonumber(process.env.UMBILICAL_PORT)
	if envPort then
		return envPort
	end
	local okLoc, located = pcall(projectLib.locate, nil)
	if okLoc and located then
		local okLoad, proj = pcall(projectLib.load, located, nil)
		if okLoad and proj and proj.servePort then
			return proj.servePort
		end
	end
	return DEFAULT_PORT
end
local resolvePort = cli.resolvePort

local function httpGet(url: string, query: { [string]: string }?): (boolean, number, any)
	local params: net.FetchParams = {
		url = url,
		method = "GET",
		query = query :: any,
	}
	local ok, res = pcall(net.request, params)
	if not ok then
		return false, 0, tostring(res)
	end
	local okDec, data = pcall(serde.decode, "json" :: "json", res.body)
	return res.ok, res.statusCode, if okDec then data else res.body
end

local function httpPost(url: string, body: { [string]: any }): (boolean, number, any)
	local params: net.FetchParams = {
		url = url,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = serde.encode("json", body),
	}
	local ok, res = pcall(net.request, params)
	if not ok then
		return false, 0, tostring(res)
	end
	local okDec, data = pcall(serde.decode, "json" :: "json", res.body)
	return res.ok, res.statusCode, if okDec then data else res.body
end

local function formatLogLine(entry: any): string
	local t = tonumber(entry.time)
	local stamp = if t then os.date("%H:%M:%S", t) :: string else "--:--:--"
	local lvl = string.lower(tostring(entry.level or "output"))
	local tag = if lvl == "error"
		then "ERR "
		elseif lvl == "warning" then "WARN"
		elseif lvl == "info" then "INFO"
		else "OUT "
	return `{stamp} [{tag}] {tostring(entry.message or "")}`
end

function cli.status(options: {
	port: number?,
	projectPath: string?,
	wait: boolean?,
	timeout: number?,
	json: boolean?,
})
	local port = resolvePort(options.port, options.projectPath)
	local base = `http://127.0.0.1:{port}`

	if options.wait then
		local ok, code, data = httpPost(base .. "/sync/wait", { timeout = options.timeout or 15 })
		if code == 0 then
			if options.json then
				print(serde.encode("json", { running = false, port = port }, true))
			else
				stdio.ewrite(`umbilical serve is not running on 127.0.0.1:{port}\n`)
			end
			process.exit(1)
		end
		if options.json then
			print(serde.encode("json", data, true))
		elseif ok and type(data) == "table" and data.ok then
			local st = data.status
			print(
				`{st.project}: in sync at r{st.revision} ({st.instances} instances, {#st.clients} client(s))`
			)
		else
			stdio.ewrite(
				`error: {if type(data) == "table" and data.error then data.error else tostring(data)}\n`
			)
		end
		process.exit(if ok and type(data) == "table" and data.ok then 0 else 1)
	end

	local ok, code, data = httpGet(base .. "/status", nil)
	if code == 0 then
		if options.json then
			print(serde.encode("json", { running = false, port = port }, true))
		else
			print(`stopped (nothing listening on 127.0.0.1:{port})`)
		end
		process.exit(1)
	end
	if not ok or type(data) ~= "table" then
		stdio.ewrite(`error: status failed ({code}): {tostring(data)}\n`)
		process.exit(1)
	end
	if options.json then
		print(serde.encode("json", data, true))
		return
	end

	print(`{data.project} ({data.server}) on 127.0.0.1:{data.port}`)
	print(`  revision:  r{data.revision} ({data.instances} instances)`)
	print(`  logs:      {data.logsCount or 0} buffered (seq {data.lastLogSeq or 0})`)
	if data.lastError then
		print(`  error:     {data.lastError}`)
	end
	for _, w in data.warnings or {} do
		print(`  warning:   {w}`)
	end
	if type(data.rebuildNeeded) == "table" and #data.rebuildNeeded > 0 then
		print(`  rebuild:   {table.concat(data.rebuildNeeded, ", ")}`)
	end
	local clients = data.clients or {}
	if #clients == 0 then
		print("  clients:   none connected")
	else
		for _, c in clients do
			local syncText = if c.inSync then "in sync" else `behind (r{c.ackedRevision or 0})`
			local errText = if type(c.errors) == "table" and #c.errors > 0
				then `, {#c.errors} apply error(s)`
				else ""
			print(`  client #{c.id}: {c.client or "?"} — {syncText}{errText}`)
		end
	end
end

function cli.logs(options: {
	port: number?,
	projectPath: string?,
	since: number?,
	level: string?,
	contains: string?,
	limit: number?,
	follow: boolean?,
	clear: boolean?,
	json: boolean?,
})
	local port = resolvePort(options.port, options.projectPath)
	local base = `http://127.0.0.1:{port}`

	local function fetch(since: number): (boolean, number, any)
		local query: { [string]: string } = {}
		if since > 0 then
			query.since = tostring(since)
		end
		if options.level and options.level ~= "" then
			query.level = options.level
		end
		if options.contains and options.contains ~= "" then
			query.contains = options.contains
		end
		if options.limit then
			query.limit = tostring(options.limit)
		end
		return httpGet(base .. "/logs", query)
	end

	local ok, code, data = fetch(options.since or 0)
	if code == 0 then
		stdio.ewrite(`error: umbilical serve is not running on 127.0.0.1:{port}\n`)
		process.exit(1)
	end
	if not ok or type(data) ~= "table" then
		stdio.ewrite(`error: logs failed ({code}): {tostring(data)}\n`)
		process.exit(1)
	end

	if options.clear then
		httpPost(base .. "/logs/clear", {})
		if not options.follow and #(data.entries or {}) == 0 then
			if options.json then
				print(serde.encode("json", { cleared = true, seq = data.seq }, true))
			else
				print("cleared Studio log buffer")
			end
			return
		end
	end

	if options.json and not options.follow then
		print(serde.encode("json", data, true))
		return
	end

	local lastSeq = tonumber(data.seq) or 0
	for _, entry in data.entries or {} do
		if options.json then
			print(serde.encode("json", entry))
		else
			print(formatLogLine(entry))
		end
		local s = tonumber(entry.seq)
		if s and s > lastSeq then
			lastSeq = s
		end
	end

	if not options.follow then
		return
	end

	while true do
		task.wait(0.2)
		local fOk, fCode, fData = fetch(lastSeq)
		if fCode == 0 then
			stdio.ewrite("server disconnected\n")
			process.exit(1)
		end
		if fOk and type(fData) == "table" then
			for _, entry in fData.entries or {} do
				if options.json then
					print(serde.encode("json", entry))
				else
					print(formatLogLine(entry))
				end
				local s = tonumber(entry.seq)
				if s and s > lastSeq then
					lastSeq = s
				end
			end
			local seqVal = tonumber(fData.seq)
			if seqVal and seqVal > lastSeq then
				lastSeq = seqVal
			end
		end
	end
end

function cli.eval(options: {
	code: string,
	port: number?,
	projectPath: string?,
	timeout: number?,
	json: boolean?,
})
	local port = resolvePort(options.port, options.projectPath)
	local ok, code, data = httpPost(`http://127.0.0.1:{port}/eval`, {
		code = options.code,
		timeout = options.timeout or 30,
	})
	if code == 0 then
		stdio.ewrite(`error: umbilical serve is not running on 127.0.0.1:{port}\n`)
		process.exit(1)
	end
	if options.json then
		print(serde.encode("json", data, true))
		process.exit(if ok and type(data) == "table" and data.ok then 0 else 1)
	end
	if not ok or type(data) ~= "table" or data.ok ~= true then
		stdio.ewrite(`error: {if type(data) == "table" and data.error then data.error else tostring(data)}\n`)
		process.exit(1)
	end
	local res = data.result or {}
	for _, line in res.output or {} do
		local prefix = if line.level == "warning" then "[WARN] " else ""
		print(`{prefix}{line.message}`)
	end
	if res.value ~= nil then
		if type(res.value) == "table" then
			print(serde.encode("json", res.value, true))
		else
			print(tostring(res.value))
		end
	end
end

function cli.stop(options: { port: number?, projectPath: string? })
	local port = resolvePort(options.port, options.projectPath)
	local ok, code, data = httpPost(`http://127.0.0.1:{port}/stop`, {})
	if code == 0 then
		print(`no umbilical serve running on 127.0.0.1:{port}`)
		return
	end
	if not ok then
		stdio.ewrite(`error: stop failed ({code}): {tostring(data)}\n`)
		process.exit(1)
	end
	print(`stopped umbilical serve on 127.0.0.1:{port}`)
end

type DoctorCheck = {
	name: string,
	ok: boolean,
	detail: string,
	fix: string?,
}

function cli.doctor(options: {
	projectPath: string?,
	port: number?,
	version: string,
	expectedPluginBytes: string,
	json: boolean?,
})
	local checks: { DoctorCheck } = {}
	local function add(name: string, ok: boolean, detail: string, fix: string?)
		table.insert(checks, { name = name, ok = ok, detail = detail, fix = fix })
	end

	-- 1. Roblox Studio install(s) + icons + focus-loss throttle flags
	local installs = platform.studioInstalls()
	add(
		"Roblox Studio",
		#installs > 0,
		if #installs > 0
			then `{#installs} install(s) found ({installs[#installs].name})`
			else platform.studioMissingDetail(),
		if #installs == 0 then "Install Roblox Studio from create.roblox.com" else nil
	)

	-- 2. Installed plugin up-to-date?
	local resolvedPluginDir = cli.studioPluginsFolder()
	if resolvedPluginDir then
		local pluginTarget = pathLib.join(resolvedPluginDir, "Umbilical.rbxm")
		if fs.isFile(pluginTarget) then
			local currentBytes = fs.readFile(pluginTarget)
			local matches = currentBytes == options.expectedPluginBytes
			add(
				"Studio plugin",
				matches,
				if matches
					then `up to date ({options.version}, {#currentBytes} bytes)`
					else `outdated ({#currentBytes} bytes vs {#options.expectedPluginBytes} bytes in umbilical {options.version})`,
				if not matches then "Run `umbilical plugin install` and restart Studio" else nil
			)
		else
			add(
				"Studio plugin",
				false,
				`not installed ({pluginTarget})`,
				"Run `umbilical plugin install` and restart Studio"
			)
		end
	else
		add(
			"Studio plugin",
			false,
			"Roblox Studio plugins folder not found",
			"Install Roblox Studio, then run `umbilical plugin install`"
		)
	end

	-- 3. Dark/Light Bayonet icons in Studio installs
	if #installs > 0 then
		local missingIcons = 0
		for _, install in installs do
			if
				not fs.isFile(pathLib.join(install.contentDir, "textures/Umbilical/icon-dark.png"))
				or not fs.isFile(pathLib.join(install.contentDir, "textures/Umbilical/icon-light.png"))
			then
				missingIcons += 1
			end
		end
		add(
			"Plugin icons",
			missingIcons == 0,
			if missingIcons == 0
				then "Dark and Light icons installed"
				else `missing in {missingIcons} Studio install(s)`,
			if missingIcons > 0 then "Run `umbilical plugin install`" else nil
		)

		-- 4. Focus-loss throttle flags (needed for reliable hidden playtests)
		local missingFlags = 0
		for _, install in installs do
			local settingsPath = install.clientSettingsPath
			local hasFlag = false
			if fs.isFile(settingsPath) then
				local okDec, decoded = pcall(serde.decode, "json" :: "json", fs.readFile(settingsPath))
				if
					okDec
					and type(decoded) == "table"
					and decoded.FFlagStudioDelayRenderThrottleOnFocusLoss == "True"
				then
					hasFlag = true
				end
			end
			if not hasFlag then
				missingFlags += 1
			end
		end
		add(
			"Hidden test flags",
			missingFlags == 0,
			if missingFlags == 0
				then "StudioDelayRenderThrottleOnFocusLoss configured"
				else `not set yet in {missingFlags} Studio install(s) (auto-configured on first \`umbilical test --hidden\`)`,
			nil
		)
	end

	-- 5. Native helper (`umbilical-native`) for file watching, hidden Studio, and editor open
	local okNative, nativeExeOrErr = pcall(native.executable)
	local nativeExists = okNative and type(nativeExeOrErr) == "string" and fs.isFile(nativeExeOrErr)
	add(
		"Native helper",
		nativeExists,
		if nativeExists
			then `{native.target()} ({pathLib.display(nativeExeOrErr)})`
			else tostring(nativeExeOrErr),
		if not nativeExists then "Run `lune run scripts/native.luau` when running from source" else nil
	)

	-- 5b. File watching on Linux: inotify needs a watch per folder, and misses changes made from the other side of
	-- WSL's /mnt drives, network drives and FUSE mounts (the helper polls those).
	if platform.isLinux() then
		local mode = process.env.UMBILICAL_WATCH or ""
		local limitOk, limitText = pcall(fs.readFile, "/proc/sys/fs/inotify/max_user_watches")
		local limit = if limitOk then tonumber((string.gsub(limitText, "%s+", ""))) else nil
		local cwd = pathLib.absolute(".")
		local onWindowsDrive = platform.isWsl() and string.match(cwd, "^/mnt/%a/") ~= nil
		local detail: string
		local fix: string? = nil
		local ok = true
		if mode == "poll" then
			detail = "polling (UMBILICAL_WATCH=poll)"
		elseif onWindowsDrive then
			detail = "polling: this folder is on a Windows drive seen from WSL, where inotify misses changes"
			fix = "Keep the project in WSL's own file system (e.g. ~/projects) for instant changes"
		else
			detail = `inotify ({if limit then `limit {limit} folders` else "limit unknown"}); polling on network drives, `
				.. "WSL's /mnt and FUSE mounts"
			if limit and limit < 8192 then
				ok = false
				fix =
					"Raise the limit: sudo sysctl fs.inotify.max_user_watches=524288 (polling is used past it)"
			end
		end
		add("File watching", ok, detail, fix)
	end

	-- 6. Project file in current folder (or positional arg)
	local okLoc, located = pcall(projectLib.locate, options.projectPath)
	local okLoad = false
	if okLoc and located then
		local projOrErr
		okLoad, projOrErr = pcall(projectLib.load, located, nil)
		if okLoad and type(projOrErr) == "table" then
			add("Project file", true, `{projOrErr.name} ({pathLib.display(located)})`)
		else
			add(
				"Project file",
				false,
				tostring(projOrErr),
				"Fix the syntax or schema error in the project file"
			)
		end
	elseif options.projectPath ~= nil then
		add("Project file", false, tostring(located), "Pass a valid *.project.json file or folder")
	else
		add("Project file", true, "none in current directory (pass [PROJECT] explicitly)")
	end

	-- 7. Live server check (informational)
	local port = resolvePort(options.port, if okLoc and okLoad then located else nil)
	local okServe, _, st = httpGet(`http://127.0.0.1:{port}/status`, nil)
	if okServe and type(st) == "table" then
		local count = if type(st.clients) == "table" then #st.clients else 0
		add(
			"Live server",
			true,
			`running on 127.0.0.1:{port} ({st.project}, r{st.revision}, {count} Studio client(s))`
		)
	else
		add("Live server", true, `not running on 127.0.0.1:{port} (start with \`umbilical serve\`)`)
	end

	local allOk = true
	for _, c in checks do
		if not c.ok and c.name ~= "Hidden test flags" then
			allOk = false
		end
	end

	if options.json then
		print(serde.encode("json", { ok = allOk, version = options.version, checks = checks }, true))
	else
		print(`umbilical doctor (v{options.version})`)
		for _, c in checks do
			local mark = if c.ok then "ok  " elseif c.fix then "FAIL" else "warn"
			print(`  {mark} {c.name}: {c.detail}`)
			if c.fix then
				print(`       fix: {c.fix}`)
			end
		end
	end
	process.exit(if allOk then 0 else 1)
end

return cli
