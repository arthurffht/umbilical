--!strict
-- The README's illustrations, in a dark and a light version:
--
--   assets/readme/flow-{dark,light}.svg   how files, the server, Studio, the terminal and AI agents connect
--   assets/readme/hero-{dark,light}.png   the banner: the panel beside a terminal
--   assets/readme/plugin-{dark,light}.png the panel at four sizes
--
-- The PNGs are HTML pages rendered by a headless Chrome or Edge, around the panel captures in assets/screens (taken
-- by scripts/screenshots.luau).
--
--   lune run scripts/readme-art.luau

local fs = require("@lune/fs")
local process = require("@lune/process")

local pathLib = require("../src/lib/path")

local OUT = "assets/readme"
if not fs.isDir(OUT) then
	fs.writeDir(OUT)
end

type Palette = {
	name: string,
	bg1: string,
	bg2: string,
	card: string,
	stroke: string,
	text: string,
	muted: string,
	faint: string,
	accent: string,
	accentSoft: string,
	ok: string,
	info: string,
	ai: string,
	aiSoft: string,
	warn: string,
	pill: string,
	shadow: number,
}

local DARK: Palette = {
	name = "dark",
	bg1 = "#111722",
	bg2 = "#0b0f16",
	card = "#151c27",
	stroke = "#283244",
	text = "#e8ebf1",
	muted = "#9099aa",
	faint = "#5f6979",
	accent = "#f97316",
	accentSoft = "#f9731624",
	ok = "#34d399",
	info = "#60a5fa",
	ai = "#a78bfa",
	aiSoft = "#a78bfa24",
	warn = "#fbbf24",
	pill = "#1b2330",
	shadow = 0.35,
}

local LIGHT: Palette = {
	name = "light",
	bg1 = "#ffffff",
	bg2 = "#f3f5f9",
	card = "#ffffff",
	stroke = "#dce2eb",
	text = "#111827",
	muted = "#5b6474",
	faint = "#98a1b0",
	accent = "#ea580c",
	accentSoft = "#ea580c1a",
	ok = "#059669",
	info = "#2563eb",
	ai = "#7c3aed",
	aiSoft = "#7c3aed1a",
	warn = "#c26e0a",
	pill = "#f2f5f9",
	shadow = 0.08,
}

local SANS = "'Segoe UI', -apple-system, BlinkMacSystemFont, 'Helvetica Neue', Arial, sans-serif"
local MONO = "ui-monospace, SFMono-Regular, 'Cascadia Code', Consolas, Menlo, monospace"

local function escape(text: string): string
	return (string.gsub(string.gsub(string.gsub(text, "&", "&amp;"), "<", "&lt;"), ">", "&gt;"))
end

-- Flow diagram -------------------------------------------------------------------------------------------------------

local function flow(p: Palette): string
	local parts: { string } = {}
	local function add(text: string)
		table.insert(parts, text)
	end
	local function label(x: number, y: number, text: string, size: number, color: string, extra: string?)
		add(
			`<text x="{x}" y="{y}" font-size="{size}" fill="{color}"{if extra then " " .. extra else ""}>{escape(
				text
			)}</text>`
		)
	end
	local function mono(x: number, y: number, text: string, size: number, color: string, extra: string?)
		label(x, y, text, size, color, `font-family="{MONO}"{if extra then " " .. extra else ""}`)
	end
	local function card(x: number, y: number, w: number, h: number, stroke: string?, width: number?)
		add(
			`<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="14" fill="{p.card}" stroke="{stroke or p.stroke}" stroke-width="{width or 1}" filter="url(#shadow)"/>`
		)
	end
	local function chip(x: number, y: number, w: number, text: string, fill: string, color: string)
		add(`<rect x="{x}" y="{y}" width="{w}" height="24" rx="12" fill="{fill}"/>`)
		mono(x + w / 2, y + 16, text, 12, color, `text-anchor="middle"`)
	end
	local function arrow(d: string, color: string, marker: string, dashed: boolean?)
		add(
			`<path d="{d}" fill="none" stroke="{color}" stroke-width="1.6" stroke-linecap="round"{if dashed
				then ' stroke-dasharray="5 5"'
				else ""} marker-end="url(#{marker})"/>`
		)
	end

	add(
		`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1000 470" width="1000" height="470" font-family="{SANS}">`
	)
	add("<defs>")
	add(
		`<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{p.bg1}"/><stop offset="1" stop-color="{p.bg2}"/></linearGradient>`
	)
	for name, color in { muted = p.muted, accent = p.accent, ai = p.ai } do
		add(
			`<marker id="{name}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M1,1 L9,5 L1,9 z" fill="{color}"/></marker>`
		)
	end
	add(
		`<filter id="shadow" x="-10%" y="-10%" width="120%" height="140%"><feDropShadow dx="0" dy="6" stdDeviation="9" flood-color="#000" flood-opacity="{p.shadow}"/></filter>`
	)
	add("</defs>")
	add(`<rect x="0.5" y="0.5" width="999" height="469" rx="18" fill="url(#bg)" stroke="{p.stroke}"/>`)

	-- Your project
	card(36, 48, 268, 210)
	label(56, 82, "Your project", 16, p.text, `font-weight="600"`)
	label(56, 102, "any editor, any git branch", 12, p.muted)
	local files = {
		{ "default.project.json", p.warn },
		{ "src/shared/Config.luau", p.info },
		{ "src/server/Race.server.luau", p.ok },
		{ "src/client/Hud.client.luau", p.ai },
		{ "assets/Kart.rbxm", p.faint },
	}
	for i, file in files do
		local y = 134 + (i - 1) * 24
		add(`<rect x="56" y="{y - 10}" width="10" height="13" rx="2.5" fill="{file[2]}" opacity="0.9"/>`)
		mono(74, y + 1, file[1], 12.5, p.text)
	end

	-- umbilical serve
	card(366, 48, 268, 210, p.accent, 1.5)
	mono(386, 82, "umbilical serve", 15, p.text, `font-weight="700"`)
	label(386, 102, "one process, no CPU when idle", 12, p.muted)
	local features = { "native file watcher", "snapshot + tree diff", "sourcemap.json for luau-lsp" }
	for i, feature in features do
		local y = 136 + (i - 1) * 25
		add(`<circle cx="391" cy="{y - 4}" r="3.5" fill="{p.accent}"/>`)
		label(404, y, feature, 13, p.text)
	end
	chip(386, 216, 134, "127.0.0.1:34873", p.accentSoft, p.accent)

	-- Roblox Studio
	card(696, 48, 268, 210)
	label(716, 82, "Roblox Studio", 16, p.text, `font-weight="600"`)
	label(716, 102, "the Umbilical plugin", 12, p.muted)
	add(`<rect x="716" y="116" width="228" height="124" rx="9" fill="{p.pill}" stroke="{p.stroke}"/>`)
	add(`<circle cx="733" cy="137" r="4.5" fill="{p.ok}"/>`)
	add(`<circle cx="733" cy="137" r="8" fill="{p.ok}" opacity="0.22"/>`)
	label(748, 135, "Skyline", 13, p.text, `font-weight="600"`)
	label(748, 151, "In sync · r42", 11, p.muted)
	add(`<line x1="716" y1="162" x2="944" y2="162" stroke="{p.stroke}"/>`)
	local rows = {
		{ "Server", "127.0.0.1:34873" },
		{ "Tree", "1,204 instances" },
		{ "Last sync", "16:02:11 · 4 ms" },
	}
	for i, row in rows do
		local y = 183 + (i - 1) * 20
		label(730, y, row[1], 11, p.muted)
		mono(800, y, row[2], 11, p.text)
	end

	-- Top arrows
	arrow("M 306 150 L 362 150", p.muted, "muted")
	label(334, 140, "save", 11, p.muted, `text-anchor="middle"`)
	arrow("M 636 128 L 692 128", p.accent, "accent")
	label(664, 119, "patch", 11, p.accent, `text-anchor="middle"`)
	arrow("M 692 172 L 638 172", p.muted, "muted")
	label(664, 190, "ack · logs", 11, p.muted, `text-anchor="middle"`)

	-- AI agents
	card(36, 300, 268, 134)
	label(56, 333, "AI agents", 16, p.text, `font-weight="600"`)
	label(56, 353, "Claude Code · Codex · Cursor · VS Code", 12, p.muted)
	chip(56, 368, 124, "umbilical mcp", p.aiSoft, p.ai)
	label(56, 418, "wait for sync · read the tree and logs · run tests", 11, p.muted)

	-- Terminal
	card(366, 300, 268, 134)
	label(386, 333, "Terminal", 16, p.text, `font-weight="600"`)
	local commands = {
		"umbilical status --wait",
		"umbilical logs -f",
		'umbilical eval "return 1"',
		"umbilical test --open",
	}
	for i, command in commands do
		local y = 357 + (i - 1) * 19
		mono(386, y, "$", 12, p.faint)
		mono(400, y, command, 12, p.text)
	end

	-- Hidden Studio
	card(696, 300, 268, 134)
	label(716, 333, "Hidden Studio", 16, p.text, `font-weight="600"`)
	label(716, 353, "Play Solo tests that never", 12, p.muted)
	label(716, 369, "take your window focus", 12, p.muted)
	chip(716, 386, 150, "StudioTestService", p.pill, p.text)

	-- Bottom arrows
	arrow("M 500 298 L 500 262", p.muted, "muted")
	label(510, 284, "HTTP", 11, p.muted)
	arrow("M 200 298 C 200 276, 420 286, 452 262", p.ai, "ai")
	label(300, 279, "MCP", 11, p.ai)
	arrow("M 636 367 L 692 367", p.muted, "muted", true)
	label(664, 358, "--hidden", 11, p.muted, `text-anchor="middle" font-family="{MONO}"`)

	add("</svg>")
	return table.concat(parts, "\n") .. "\n"
end

for _, palette in { DARK, LIGHT } do
	fs.writeFile(`{OUT}/flow-{palette.name}.svg`, flow(palette))
end
print(`wrote {OUT}/flow-dark.svg, {OUT}/flow-light.svg`)

-- Hero banner --------------------------------------------------------------------------------------------------------

local function findBrowser(): string?
	local candidates = {
		"C:/Program Files/Google/Chrome/Application/chrome.exe",
		"C:/Program Files (x86)/Google/Chrome/Application/chrome.exe",
		"C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
		"C:/Program Files/Microsoft/Edge/Application/msedge.exe",
		"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
		"/usr/bin/google-chrome",
		"/usr/bin/chromium",
	}
	for _, candidate in candidates do
		if fs.isFile(candidate) then
			return candidate
		end
	end
	return nil
end

-- The banner's terminal: what `umbilical serve` and `umbilical status --wait` printed while
-- scripts/screenshots.luau took the panel's pictures.
local function terminal(): { { string } }
	local serveLog = fs.readFile("assets/screens/serve.log")
	local port = string.match(serveLog, "ws://127%.0%.0%.1:(%d+)") or "34873"
	local lines: { { string } } = { { "prompt", `~/skyline $ umbilical serve --port {port}` } }
	local connected, revisions = false, 0
	for line in string.gmatch(serveLog, "[^\r\n]+") do
		if string.find(line, "^serving ") then
			table.insert(lines, { "out", line })
		elseif not connected and string.find(line, "^client %d+ connected") then
			connected = true
			table.insert(lines, { "ok", line })
		elseif connected and revisions < 3 and string.find(line, "^revision %d+:") then
			revisions += 1
			table.insert(lines, { "out", line })
		end
	end
	table.insert(lines, { "prompt", "~/skyline $ umbilical status --wait" })
	table.insert(lines, { "ok", (string.gsub(fs.readFile("assets/screens/status.txt"), "%s+$", "")) })
	return lines
end

-- Fills {{name}} slots in an HTML template (a long string: Luau's interpolated strings cannot span lines).
local function fill(template: string, values: { [string]: string }): string
	return (
		string.gsub(template, "{{(%w+)}}", function(key: string): string
			local value = values[key]
			assert(value, `no value for {key}`)
			return value
		end)
	)
end

local HERO = [==[<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>
* { box-sizing: border-box; margin: 0; }
html, body { width: 1280px; height: 640px; overflow: hidden; }
body {
	font-family: 'Segoe UI Variable Display', 'Segoe UI', system-ui, sans-serif;
	background: radial-gradient(circle at 12% 18%, {{glow1}}, transparent 42%),
		radial-gradient(circle at 88% 85%, {{glow2}}, transparent 48%), {{bg}};
	color: {{text}};
	position: relative;
}
.copy { position: absolute; left: 72px; top: 56px; width: 760px; }
.brand { display: flex; align-items: center; gap: 18px; }
.brand svg { width: 72px; height: 72px; }
h1 { font-size: 64px; font-weight: 700; letter-spacing: -1.5px; }
.tag { margin-top: 26px; font-size: 28px; line-height: 1.3; font-weight: 600; }
.sub { margin-top: 12px; font-size: 19px; line-height: 1.45; color: {{muted}}; }
.chips { margin-top: 30px; display: flex; flex-wrap: wrap; gap: 10px; }
.chip { font-size: 14px; font-weight: 600; padding: 7px 13px; border-radius: 999px;
	background: {{chip}}; border: 1px solid {{stroke}}; color: {{text}}; }
.chip b { color: {{accent}}; }
.term { position: absolute; left: 72px; top: 352px; width: 750px; border-radius: 12px; overflow: hidden;
	background: #0d1117; border: 1px solid {{termStroke}}; box-shadow: 0 24px 60px rgba(0,0,0,{{termShadow}}); }
.bar { height: 32px; display: flex; align-items: center; gap: 8px; padding: 0 14px; background: #161b24; }
.dot { width: 11px; height: 11px; border-radius: 50%; }
.code { padding: 14px 18px 18px; font: 12.5px/1.75 'Cascadia Code', Consolas, monospace; white-space: nowrap;
	overflow: hidden; text-overflow: ellipsis; }
.code div { overflow: hidden; text-overflow: ellipsis; }
.panel { position: absolute; left: 878px; top: 98px; border-radius: 10px; overflow: hidden;
	box-shadow: 0 30px 70px rgba(0,0,0,{{panelShadow}}), 0 0 0 1px {{panelRing}}; }
.panel img { display: block; width: 340px; }
</style></head><body>
<div class="copy">
	<div class="brand">{{icon}}<h1>Umbilical</h1></div>
	<div class="tag">Your files, live in Roblox Studio.</div>
	<div class="sub">Sync, Studio Output, tests and AI agents over one local cable. Reads Rojo projects as they are.</div>
	<div class="chips">
		<span class="chip"><b>57 ms</b> save → Studio</span>
		<span class="chip">same bytes as <b>Rojo 7.7.1</b></span>
		<span class="chip"><b>MCP</b> for AI agents</span>
	</div>
</div>
<div class="term"><div class="bar"><span class="dot" style="background:#ff5f57"></span><span class="dot" style="background:#febc2e"></span><span class="dot" style="background:#28c840"></span></div>
<div class="code">{{lines}}</div></div>
<div class="panel"><img src="{{panel}}"></div>
</body></html>
]==]

local function hero(p: Palette, panel: string): string
	local dark = p.name == "dark"
	local lines: { string } = {}
	for _, line in terminal() do
		local color = if line[1] == "prompt"
			then "#e8ebf1"
			elseif line[1] == "ok" then "#34d399"
			elseif line[1] == "warn" then "#fbbf24"
			else "#9aa3b2"
		table.insert(lines, `<div style="color:{color}">{escape(line[2])}</div>`)
	end
	return fill(HERO, {
		glow1 = if dark then "rgba(249,115,22,0.22)" else "rgba(234,88,12,0.13)",
		glow2 = if dark then "rgba(96,165,250,0.16)" else "rgba(37,99,235,0.09)",
		bg = if dark then "#0b0f16" else "#fbfbfd",
		text = p.text,
		muted = p.muted,
		chip = if dark then "rgba(255,255,255,0.06)" else "rgba(15,23,42,0.05)",
		stroke = p.stroke,
		accent = p.accent,
		termStroke = if dark then "#2a3343" else "#1f2633",
		termShadow = if dark then "0.55" else "0.22",
		panelShadow = if dark then "0.6" else "0.28",
		panelRing = if dark then "rgba(255,255,255,0.08)" else "rgba(15,23,42,0.10)",
		icon = fs.readFile(if dark then "assets/icon-dark.svg" else "assets/icon-light.svg"),
		lines = table.concat(lines, ""),
		panel = panel,
	})
end

local PLUGIN = [==[<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>
* { box-sizing: border-box; margin: 0; }
html, body { width: 980px; height: 900px; overflow: hidden; }
body {
	font-family: 'Segoe UI', system-ui, sans-serif;
	background: radial-gradient(circle at 15% 10%, {{glow1}}, transparent 45%),
		radial-gradient(circle at 85% 95%, {{glow2}}, transparent 50%), {{bg}};
	color: {{text}};
	padding: 22px 20px;
}
.row { display: flex; gap: 16px; align-items: flex-start; justify-content: center; }
.row + .row { margin-top: 26px; }
.col { display: flex; flex-direction: column; gap: 22px; }
figure { display: flex; flex-direction: column; align-items: center; gap: 10px; }
.shot { border-radius: 8px; overflow: hidden; display: block;
	box-shadow: 0 18px 44px rgba(0,0,0,{{shadow}}), 0 0 0 1px {{ring}}; }
.shot img { display: block; }
figcaption { font-size: 13px; color: {{muted}}; }
figcaption b { color: {{text}}; font-weight: 600; }
.note { width: 336px; font-size: 13px; line-height: 1.55; color: {{muted}}; padding: 4px 6px; }
.note b { color: {{accent}}; font-weight: 600; }
</style></head><body>
<div class="row">
	<figure><span class="shot"><img src="{{narrow}}"></span><figcaption><b>Sidebar</b> · an apply error</figcaption></figure>
	<figure><span class="shot"><img src="{{panel}}"></span><figcaption><b>Floating</b> · live activity</figcaption></figure>
	<div class="col">
		<figure><span class="shot"><img src="{{paused}}"></span><figcaption><b>Strip</b> · paused, edits waiting</figcaption></figure>
		<div class="note">One panel, three layouts: <b>StyleQuery</b> rules pick them from the panel's size, and the
			colours follow Studio's Dark or Light theme.</div>
	</div>
</div>
<div class="row">
	<figure><span class="shot"><img src="{{wide}}"></span><figcaption><b>Docked under the viewport</b> · history of each revision</figcaption></figure>
</div>
</body></html>
]==]

local function gallery(p: Palette, shots: { [string]: string }): string
	local dark = p.name == "dark"
	return fill(PLUGIN, {
		glow1 = if dark then "rgba(249,115,22,0.14)" else "rgba(234,88,12,0.08)",
		glow2 = if dark then "rgba(96,165,250,0.12)" else "rgba(37,99,235,0.07)",
		bg = if dark then "#0b0f16" else "#f6f7fa",
		text = p.text,
		muted = p.muted,
		accent = p.accent,
		shadow = if dark then "0.55" else "0.16",
		ring = if dark then "rgba(255,255,255,0.08)" else "rgba(15,23,42,0.10)",
		narrow = shots.narrow,
		panel = shots.panel,
		paused = shots.paused,
		wide = shots.wide,
	})
end

local function fileUrl(path: string): string
	return "file:///" .. string.gsub(pathLib.absolute(path), "\\", "/")
end

local browser = findBrowser()
local work = "build/readme-art"
if not fs.isDir(work) then
	fs.writeDir(work)
end

-- Renders an HTML page to a PNG at twice its CSS size.
local function render(name: string, html: string, width: number, height: number)
	if not browser then
		print(`no Chrome or Edge found: {name}.png skipped`)
		return
	end
	local page = `{work}/{name}.html`
	fs.writeFile(page, html)
	local out = pathLib.absolute(`{OUT}/{name}.png`)
	if fs.isFile(out) then
		fs.removeFile(out)
	end
	local result = process.exec(browser, {
		"--headless=new",
		"--disable-gpu",
		"--hide-scrollbars",
		"--allow-file-access-from-files",
		"--force-device-scale-factor=2",
		`--window-size={width},{height}`,
		`--screenshot={out}`,
		fileUrl(page),
	})
	print(if fs.isFile(out) then `wrote {OUT}/{name}.png` else `{name}.png failed: {result.stderr}`)
end

for _, palette in { DARK, LIGHT } do
	local theme = palette.name
	local shots: { [string]: string } = {}
	local missing = {}
	for _, shot in { "panel", "narrow", "paused", "wide" } do
		local path = `assets/screens/{shot}-{theme}.png`
		if fs.isFile(path) then
			shots[shot] = fileUrl(path)
		else
			table.insert(missing, path)
		end
	end
	if #missing > 0 then
		print(
			`missing {table.concat(missing, ", ")} (lune run scripts/screenshots.luau): {theme} banners skipped`
		)
		continue
	end
	render(`hero-{theme}`, hero(palette, shots.panel), 1280, 640)
	render(`plugin-{theme}`, gallery(palette, shots), 980, 900)
end
