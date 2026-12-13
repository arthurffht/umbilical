--!strict
-- `umbilical mcp`: Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0).
-- Bridges AI agents to `umbilical serve` and Roblox Studio: sync status, live DataModel tree,
-- filtered Studio logs, Edit-mode Luau eval, Play Solo tests, and unified test runs.

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")

local locate = require("./lib/locate")
local pathLib = require("./lib/path")
local projectLib = require("./lib/project")
local testLib = require("./test")

local mcp = {}

local DEFAULT_PORT = 34873
local PROTOCOL_VERSION = "2025-06-18"

export type Options = {
	port: number?,
	projectPath: string?,
	version: string,
}

local TOOLS: { { [string]: any } } = {
	{
		name = "umbilical_locate",
		description = "Find all matching instances and source files on disk without Studio or serve. Supply exactly one of instance (e.g. ReplicatedStorage.Shared.Config, omit the root) or file (project-relative path).",
		inputSchema = {
			type = "object",
			properties = { instance = { type = "string" }, file = { type = "string" } },
			additionalProperties = false,
		},
	},
	{
		name = "umbilical_status",
		description = "Get live sync status from `umbilical serve`: project, revision, instance count, connected Studio clients, inSync state, apply errors, warnings, rebuildNeeded properties, and log buffer stats. Set waitForSync=true to wait until Studio acknowledges the latest files on disk.",
		inputSchema = {
			type = "object",
			properties = {
				port = {
					type = "integer",
					description = "Override umbilical serve port (default: server port or 34873).",
				},
				waitForSync = {
					type = "boolean",
					description = "Wait until Studio finishes syncing the latest revision before returning.",
				},
				timeoutSeconds = { type = "number", description = "Wait timeout in seconds (default 15)." },
			},
		},
	},
	{
		name = "umbilical_tree",
		description = "Inspect the live Roblox Studio DataModel hierarchy via the connected Umbilical plugin.",
		inputSchema = {
			type = "object",
			properties = {
				path = {
					type = "string",
					description = "Instance path to inspect, e.g. 'game', 'Workspace', 'ReplicatedStorage.Shared' (default: 'game').",
				},
				depth = {
					type = "integer",
					description = "Max recursion depth, 0 to 10 (default: 3). Use 0 to inspect one instance in detail.",
				},
				maxNodes = {
					type = "integer",
					description = "Max nodes to return, 1 to 1000 (default: 200).",
				},
				includeProperties = {
					type = "boolean",
					description = "Include attributes, tags, common properties, and script source previews.",
				},
				clientId = { type = "integer", description = "Target a specific connected Studio client id." },
				port = { type = "integer", description = "Override umbilical serve port." },
			},
		},
	},
	{
		name = "umbilical_logs",
		description = "Read filtered Output logs streamed live from Roblox Studio (`LogService.MessageOut`). Supports incremental polling via `since` (sequence number).",
		inputSchema = {
			type = "object",
			properties = {
				since = {
					type = "integer",
					description = "Only return log entries with seq greater than this value.",
				},
				level = {
					type = "string",
					description = "Comma-separated levels to keep: output, info, warning, error (e.g. 'warning,error').",
				},
				contains = {
					type = "string",
					description = "Case-insensitive substring filter on the log message.",
				},
				limit = {
					type = "integer",
					description = "Maximum entries to return (default: 200, max: 2000).",
				},
				clear = { type = "boolean", description = "Clear the server log buffer after reading." },
				clientId = { type = "integer", description = "Filter logs from a specific Studio client id." },
				port = { type = "integer", description = "Override umbilical serve port." },
			},
		},
	},
	{
		name = "umbilical_eval",
		description = "Execute Luau code inside the connected Roblox Studio in Edit mode (full plugin/command-bar DataModel access). Captures print/warn output and returns the serialized return value.",
		inputSchema = {
			type = "object",
			properties = {
				code = { type = "string", description = "Luau source code to execute in Edit mode." },
				timeoutSeconds = {
					type = "number",
					description = "Execution timeout in seconds (default: 30, max: 600).",
				},
				clientId = { type = "integer", description = "Target a specific connected Studio client id." },
				port = { type = "integer", description = "Override umbilical serve port." },
			},
			required = { "code" },
		},
	},
	{
		name = "umbilical_playtest",
		description = "Run a Play Solo test in the connected Roblox Studio via `StudioTestService:ExecutePlayModeAsync(args)`. Returns whatever the playtest passes to `StudioTestService:EndTest(result)` plus logs emitted during the run.",
		inputSchema = {
			type = "object",
			properties = {
				args = {
					description = "JSON value passed to StudioTestService:ExecutePlayModeAsync(args) (readable via GetTestArgs()).",
				},
				timeoutSeconds = {
					type = "number",
					description = "Playtest timeout in seconds (default: 180, max: 600).",
				},
				retries = {
					type = "integer",
					description = "Retries if Studio returns nil immediately while settling (default: 3).",
				},
				clientId = { type = "integer", description = "Target a specific connected Studio client id." },
				port = { type = "integer", description = "Override umbilical serve port." },
			},
		},
	},
	{
		name = "umbilical_test",
		description = "Run Edit-mode test scripts and/or StudioTestService playtests in either the open Studio connected to `umbilical serve` ('open') or a fresh hidden Studio ('hidden'). Default mode 'auto' uses the open Studio when connected, otherwise launches hidden Studio.",
		inputSchema = {
			type = "object",
			properties = {
				project = {
					type = "string",
					description = "Path to *.project.json or project folder (optional).",
				},
				mode = {
					type = "string",
					enum = { "auto", "open", "hidden" },
					description = "Where to run: 'open' (connected Studio), 'hidden' (fresh hidden Studio), or 'auto' (default).",
				},
				scriptPath = {
					type = "string",
					description = "Path to a Luau test script file to execute in Edit mode.",
				},
				code = { type = "string", description = "Inline Luau test code to execute in Edit mode." },
				playtests = {
					type = "array",
					description = "List of playtest argument objects passed sequentially to StudioTestService:ExecutePlayModeAsync.",
					items = {},
				},
				timeoutSeconds = {
					type = "number",
					description = "Timeout per step in seconds (default: 150).",
				},
				port = { type = "integer", description = "Override umbilical serve port." },
			},
		},
	},
}

local function send(message: { [string]: any })
	stdio.write(serde.encode("json", message) .. "\n")
end

local function toolText(text: string): { [string]: any }
	return {
		content = {
			{
				type = "text",
				text = text,
			},
		},
		isError = false,
	}
end

local function toolOk(payload: any): { [string]: any }
	return toolText(serde.encode("json", payload, true))
end

local function toolError(message: string, extra: { [string]: any }?): { [string]: any }
	local payload: { [string]: any } = { ok = false, error = message }
	if extra then
		for k, v in extra do
			payload[k] = v
		end
	end
	return {
		content = {
			{
				type = "text",
				text = serde.encode("json", payload, true),
			},
		},
		isError = true,
	}
end

local function httpGet(url: string, query: { [string]: string }?): (boolean, number, any)
	local params: net.FetchParams = {
		url = url,
		method = "GET",
		query = query :: any,
	}
	local ok, response = pcall(net.request, params)
	if not ok then
		return false, 0, tostring(response)
	end
	local decodedOk, data = pcall(serde.decode, "json" :: "json", response.body)
	return response.ok, response.statusCode, if decodedOk then data else response.body
end

local function httpPost(url: string, body: { [string]: any }): (boolean, number, any)
	local params: net.FetchParams = {
		url = url,
		method = "POST",
		headers = { ["content-type"] = "application/json" } :: net.HttpHeaderMap,
		body = serde.encode("json", body),
	}
	local ok, response = pcall(net.request, params)
	if not ok then
		return false, 0, tostring(response)
	end
	local decodedOk, data = pcall(serde.decode, "json" :: "json", response.body)
	return response.ok, response.statusCode, if decodedOk then data else response.body
end

local function defaultPort(options: Options): number
	if options.port then
		return options.port
	end
	local envPort = tonumber(process.env.UMBILICAL_PORT)
	if envPort then
		return envPort
	end
	local okLocate, located = pcall(projectLib.locate, options.projectPath)
	if okLocate and located then
		local okLoad, proj = pcall(projectLib.load, located, nil)
		if okLoad and proj and proj.servePort then
			return proj.servePort
		end
	end
	return DEFAULT_PORT
end

local function callTool(
	name: string,
	args: { [string]: any },
	options: Options,
	basePort: number
): { [string]: any }
	local port = tonumber(args.port) or basePort
	local baseUrl = `http://127.0.0.1:{port}`

	if name == "umbilical_locate" then
		local ok, result = pcall(locate.query, options.projectPath, args.instance, args.file)
		return if ok then toolText(locate.encode(result)) else toolError(tostring(result))
	elseif name == "umbilical_status" then
		if args.waitForSync == true then
			local ok, statusCode, data = httpPost(baseUrl .. "/sync/wait", {
				timeout = tonumber(args.timeoutSeconds) or 15,
			})
			if statusCode == 0 then
				return toolOk({
					running = false,
					port = port,
					error = `umbilical serve is not running on 127.0.0.1:{port}`,
				})
			end
			if not ok then
				return toolError(
					if type(data) == "table" and data.error
						then tostring(data.error)
						else "sync wait timed out",
					if type(data) == "table" then data else nil
				)
			end
			return toolOk(data)
		end
		local ok, statusCode, data = httpGet(baseUrl .. "/status", nil)
		if statusCode == 0 then
			return toolOk({
				running = false,
				port = port,
				hint = `No umbilical serve listening on 127.0.0.1:{port}. Start it with \`umbilical serve\`.`,
			})
		end
		if not ok then
			return toolError(`status request failed ({statusCode}): {tostring(data)}`)
		end
		if type(data) == "table" then
			data.running = true
		end
		return toolOk(data)
	elseif name == "umbilical_tree" then
		local ok, statusCode, data = httpPost(baseUrl .. "/tree", {
			path = args.path,
			depth = args.depth,
			maxNodes = args.maxNodes,
			includeProperties = args.includeProperties,
			clientId = args.clientId,
		})
		if statusCode == 0 then
			return toolError(`umbilical serve is not running on 127.0.0.1:{port}`)
		end
		if not ok or type(data) ~= "table" or data.ok ~= true then
			return toolError(
				if type(data) == "table" and data.error then tostring(data.error) else tostring(data)
			)
		end
		return toolOk(data.tree)
	elseif name == "umbilical_logs" then
		local query: { [string]: string } = {}
		if args.since ~= nil then
			query.since = tostring(args.since)
		end
		if type(args.level) == "string" and args.level ~= "" then
			query.level = args.level
		end
		if type(args.contains) == "string" and args.contains ~= "" then
			query.contains = args.contains
		end
		if args.limit ~= nil then
			query.limit = tostring(args.limit)
		end
		if args.clientId ~= nil then
			query.clientId = tostring(args.clientId)
		end
		local ok, statusCode, data = httpGet(baseUrl .. "/logs", query)
		if statusCode == 0 then
			return toolError(`umbilical serve is not running on 127.0.0.1:{port}`)
		end
		if not ok then
			return toolError(`logs request failed ({statusCode}): {tostring(data)}`)
		end
		if args.clear == true then
			httpPost(baseUrl .. "/logs/clear", {})
		end
		return toolOk(data)
	elseif name == "umbilical_eval" then
		if type(args.code) ~= "string" then
			return toolError("umbilical_eval requires a string 'code' argument")
		end
		local ok, statusCode, data = httpPost(baseUrl .. "/eval", {
			code = args.code,
			timeout = tonumber(args.timeoutSeconds) or 30,
			clientId = args.clientId,
		})
		if statusCode == 0 then
			return toolError(`umbilical serve is not running on 127.0.0.1:{port}`)
		end
		if not ok or type(data) ~= "table" or data.ok ~= true then
			return toolError(
				if type(data) == "table" and data.error then tostring(data.error) else tostring(data)
			)
		end
		return toolOk(data.result)
	elseif name == "umbilical_playtest" then
		local ok, statusCode, data = httpPost(baseUrl .. "/playtest", {
			args = args.args,
			timeout = tonumber(args.timeoutSeconds) or 180,
			retries = tonumber(args.retries) or 3,
			clientId = args.clientId,
		})
		if statusCode == 0 then
			return toolError(`umbilical serve is not running on 127.0.0.1:{port}`)
		end
		if not ok or type(data) ~= "table" or data.ok ~= true then
			return toolError(
				if type(data) == "table" and data.error then tostring(data.error) else tostring(data),
				if type(data) == "table" and data.logs then { logs = data.logs } else nil
			)
		end
		return toolOk({
			result = data.result,
			logs = data.logs,
		})
	elseif name == "umbilical_test" then
		local scripts: { testLib.ScriptItem } = {}
		if type(args.scriptPath) == "string" and args.scriptPath ~= "" then
			local resolved = pathLib.absolute(args.scriptPath)
			if not fs.isFile(resolved) then
				return toolError(`script file not found: {args.scriptPath}`)
			end
			table.insert(scripts, {
				name = pathLib.fileName(resolved),
				code = fs.readFile(resolved),
			})
		end
		if type(args.code) == "string" and args.code ~= "" then
			table.insert(scripts, {
				name = "eval",
				code = args.code,
			})
		end
		local playtests: { testLib.PlaytestItem } = {}
		if type(args.playtests) == "table" then
			for i, item in args.playtests do
				local label = if type(item) == "table" and type(item.name) == "string"
					then item.name
					elseif type(item) == "table" and type(item.bench) == "string" then item.bench
					else `playtest #{i}`
				table.insert(playtests, { name = label, args = item })
			end
		end
		local projectPath: string? = options.projectPath
		if type(args.project) == "string" and args.project ~= "" then
			local okLoc, loc = pcall(projectLib.locate, args.project)
			if not okLoc then
				return toolError(tostring(loc))
			end
			projectPath = loc
		end
		local modeRaw = if type(args.mode) == "string" then args.mode else "auto"
		local mode: testLib.Mode = if modeRaw == "open" or modeRaw == "hidden" then modeRaw else "auto"
		local report = testLib.execute({
			projectPath = projectPath,
			mode = mode,
			port = port,
			timeout = tonumber(args.timeoutSeconds) or 150,
			scripts = scripts,
			playtests = playtests,
		})
		return {
			content = {
				{
					type = "text",
					text = serde.encode("json", report, true),
				},
			},
			isError = not report.ok,
		}
	end

	return toolError(`unknown tool '{name}'`)
end

function mcp.run(options: Options)
	local basePort = defaultPort(options)

	while true do
		local rawLine = stdio.readLine()
		if rawLine == nil or rawLine == "" then
			-- Lune returns "" at EOF.
			break
		end
		local line = string.gsub(rawLine, "[\r\n]+$", "")
		if line == "" then
			continue
		end

		local okDecode, request = pcall(serde.decode, "json" :: "json", line)
		if not okDecode or type(request) ~= "table" then
			send({
				jsonrpc = "2.0",
				id = nil,
				error = { code = -32700, message = "Parse error" },
			})
			continue
		end

		local id = request.id
		local method = request.method
		if method == "initialize" then
			local clientProto = if type(request.params) == "table"
					and type(request.params.protocolVersion) == "string"
				then request.params.protocolVersion
				else PROTOCOL_VERSION
			send({
				jsonrpc = "2.0",
				id = id,
				result = {
					protocolVersion = clientProto,
					capabilities = { tools = {} },
					serverInfo = { name = "umbilical", version = options.version },
				},
			})
		elseif method == "notifications/initialized" or method == "notifications/cancelled" then
			-- JSON-RPC notifications receive no response.
			continue
		elseif method == "ping" then
			send({ jsonrpc = "2.0", id = id, result = {} })
		elseif method == "tools/list" then
			send({
				jsonrpc = "2.0",
				id = id,
				result = { tools = TOOLS },
			})
		elseif method == "tools/call" then
			local params = if type(request.params) == "table" then request.params else {}
			local toolName = params.name
			local toolArgs = if type(params.arguments) == "table" then params.arguments else {}
			if type(toolName) ~= "string" then
				send({
					jsonrpc = "2.0",
					id = id,
					error = { code = -32602, message = "Invalid params: missing tool name" },
				})
				continue
			end
			local okCall, result = pcall(callTool, toolName, toolArgs, options, basePort)
			if okCall then
				send({ jsonrpc = "2.0", id = id, result = result })
			else
				send({
					jsonrpc = "2.0",
					id = id,
					result = toolError(`internal error: {tostring(result)}`),
				})
			end
		elseif id ~= nil then
			send({
				jsonrpc = "2.0",
				id = id,
				error = { code = -32601, message = `Method not found: {tostring(method)}` },
			})
		end
	end
end

return mcp
