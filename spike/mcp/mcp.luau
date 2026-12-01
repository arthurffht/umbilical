--!strict
-- Spike F: a minimal MCP server over stdio (newline-delimited JSON-RPC 2.0) in Lune.
-- Answers initialize, tools/list and tools/call for one tool ("status").

local serde = require("@lune/serde")
local stdio = require("@lune/stdio")

local function send(message: { [string]: any })
	stdio.write(serde.encode("json", message) .. "\n")
end

local TOOLS = {
	{
		name = "status",
		description = "Umbilical spike: report that the server is alive.",
		inputSchema = { type = "object", properties = {} },
	},
}

while true do
	local line = stdio.readLine()
	if line == nil or line == "" then -- readLine returns "" at end of input
		break
	end
	if line == "" then
		continue
	end
	local ok, request = pcall(serde.decode, "json", line)
	if not ok or type(request) ~= "table" then
		send({ jsonrpc = "2.0", id = nil, error = { code = -32700, message = "parse error" } })
		continue
	end
	local id = request.id
	if request.method == "initialize" then
		send({
			jsonrpc = "2.0",
			id = id,
			result = {
				protocolVersion = "2025-06-18",
				capabilities = { tools = {} },
				serverInfo = { name = "umbilical-spike", version = "0.0.0" },
			},
		})
	elseif request.method == "tools/list" then
		send({ jsonrpc = "2.0", id = id, result = { tools = TOOLS } })
	elseif request.method == "tools/call" then
		send({
			jsonrpc = "2.0",
			id = id,
			result = { content = { { type = "text", text = "umbilical spike alive" } } },
		})
	elseif id ~= nil then
		send({ jsonrpc = "2.0", id = id, error = { code = -32601, message = "method not found" } })
	end
end
