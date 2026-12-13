--!strict
-- The README's illustrations, in a dark and a light version:
--
--   assets/readme/flow-{dark,light}.svg   how files, the server, Studio, the terminal and AI agents connect
--   assets/readme/hero-{dark,light}.png   the banner: the panel beside a terminal
--   assets/readme/plugin-{dark,light}.png the panel at four sizes
--   assets/readme/social-preview.png    the dark GitHub social preview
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

type Theme = {
	name: string,
	canvas: string,
	card: string,
	text: string,
	muted: string,
	accent: string,
	action: string,
	ok: string,
	warn: string,
	fail: string,
	shadow: number,
}

type Palette = Theme & { faint: string, stroke: string, pill: string, ai: string, actionSoft: string }

local function mix(base: string, tint: string, amount: number): string
	local channels = {}
	for channel = 2, 6, 2 do
		local from = assert(tonumber(string.sub(base, channel, channel + 1), 16))
		local to = assert(tonumber(string.sub(tint, channel, channel + 1), 16))
		table.insert(channels, string.format("%02x", math.round(from + (to - from) * amount)))
	end
	return "#" .. table.concat(channels)
end

local function derivePalette(theme: Theme): Palette
	local p = table.clone(theme) :: Palette
	p.faint = mix(p.muted, p.canvas, 0.12)
	p.stroke = mix(p.card, p.text, 0.16)
	p.pill = mix(p.card, p.text, 0.06)
	p.ai = p.muted
	p.actionSoft = mix(p.card, p.action, 0.12)
	return p
end

local DARK = derivePalette({
	name = "dark",
	canvas = "#10151D",
	card = "#19212D",
	text = "#F4F7FB",
	muted = "#B5C1D1",
	accent = "#FF9048",
	action = "#215BCC",
	ok = "#53D9AE",
	warn = "#FFCB70",
	fail = "#FF929F",
	shadow = 0.35,
})

local LIGHT = derivePalette({
	name = "light",
	canvas = "#F5F7FA",
	card = "#FFFFFF",
	text = "#152233",
	muted = "#46576D",
	accent = "#AF4700",
	action = "#174DB8",
	ok = "#086449",
	warn = "#805200",
	fail = "#AB2039",
	shadow = 0.08,
})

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
	for name, color in { muted = p.muted, action = p.action, ai = p.ai } do
		add(
			`<marker id="{name}" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M1,1 L9,5 L1,9 z" fill="{color}"/></marker>`
		)
	end
	add(
		`<filter id="shadow" x="-10%" y="-10%" width="120%" height="140%"><feDropShadow dx="0" dy="6" stdDeviation="9" flood-color="#000" flood-opacity="{p.shadow}"/></filter>`
	)
	add("</defs>")
	add(`<rect x="0.5" y="0.5" width="999" height="469" rx="18" fill="{p.canvas}" stroke="{p.stroke}"/>`)

	-- Your project
	card(36, 48, 268, 210)
	label(56, 82, "Your project", 16, p.text, `font-weight="600"`)
	label(56, 102, "any editor, any git branch", 12, p.muted)
	local files = {
		{ "default.project.json", p.warn },
		{ "src/shared/Score.luau", p.ok },
		{ "src/shared/Score.spec.luau", p.ai },
		{ "src/server/init.server.luau", p.faint },
	}
	for i, file in files do
		local y = 134 + (i - 1) * 24
		add(`<rect x="56" y="{y - 10}" width="10" height="13" rx="2.5" fill="{file[2]}" opacity="0.9"/>`)
		mono(74, y + 1, file[1], 12.5, p.text)
	end

	-- umbilical serve
	card(366, 48, 268, 210, p.action, 1.5)
	mono(386, 82, "umbilical serve", 15, p.text, `font-weight="700"`)
	label(386, 102, "local sync server", 12, p.muted)
	local features = { "native file watcher", "snapshot + tree diff", "sourcemap.json for luau-lsp" }
	for i, feature in features do
		local y = 136 + (i - 1) * 25
		add(`<circle cx="391" cy="{y - 4}" r="3.5" fill="{p.muted}"/>`)
		label(404, y, feature, 13, p.text)
	end
	chip(386, 216, 134, "127.0.0.1:34873", p.action, "#FFFFFF")

	-- Roblox Studio
	card(696, 48, 268, 210)
	label(716, 82, "Roblox Studio", 16, p.text, `font-weight="600"`)
	label(716, 102, "the Umbilical plugin", 12, p.muted)
	local studio = { "applies file changes", "streams Studio Output", "runs tests in the open place" }
	for i, feature in studio do
		local y = 136 + (i - 1) * 25
		add(`<circle cx="721" cy="{y - 4}" r="3.5" fill="{p.ok}"/>`)
		label(734, y, feature, 13, p.text)
	end

	-- Top arrows
	arrow("M 306 150 L 362 150", p.muted, "muted")
	label(334, 140, "save", 11, p.muted, `text-anchor="middle"`)
	arrow("M 636 128 L 692 128", p.action, "action")
	label(664, 119, "patch", 11, p.muted, `text-anchor="middle"`)
	arrow("M 692 172 L 638 172", p.muted, "muted")
	label(664, 190, "ack · logs", 11, p.muted, `text-anchor="middle"`)

	-- AI agents
	card(36, 300, 268, 134)
	label(56, 333, "AI agents", 16, p.text, `font-weight="600"`)
	label(56, 353, "Claude Code · Codex · Cursor · VS Code", 12, p.muted)
	chip(56, 368, 124, "umbilical mcp", p.actionSoft, p.ai)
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

local PROMISE = "Sync files, find Roblox errors and rerun playtests from your editor."

local function cable(p: Palette): string
	local svg = fs.readFile("assets/icon-dark.svg")
	svg = string.gsub(svg, "#E8EAF0", p.text)
	return (string.gsub(svg, "#F97316", p.accent))
end

local HERO = [==[<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>
* { box-sizing: border-box; margin: 0; }
html, body { width: 1280px; height: 640px; overflow: hidden; }
body {
	font-family: 'Segoe UI', system-ui, sans-serif;
	background: {{canvas}};
	color: {{text}};
	padding: 34px 56px 38px;
}
.brand { display: flex; align-items: center; gap: 16px; }
.brand svg { width: 68px; height: 68px; }
h1 { font-size: 66px; line-height: 1.06; letter-spacing: -2.7px; }
.promise { margin-top: 12px; font-size: 33px; line-height: 1.25; font-weight: 600; }
.demo { display: grid; grid-template-columns: 1fr 376px; align-items: start; gap: 24px; margin-top: 30px; }
h2 { font-size: 20px; line-height: 1.3; font-weight: 600; margin: 0 0 10px; }
h2 code { color: {{muted}}; font: 18px {{mono}}; }
.term, .panel {
	border-radius: 12px;
	border: 1px solid {{stroke}};
	overflow: hidden;
	box-shadow: 0 10px 24px rgba(0,0,0,{{shadow}});
}
.term { background: {{card}}; }
.command, .result { font: 24px/1.32 {{mono}}; }
.command { font-weight: 700; }
.command span { color: {{muted}}; margin-right: 14px; font-weight: 400; }
.server { padding: 18px 24px; border-bottom: 1px solid {{stroke}}; }
.test { padding: 15px 24px; }
.result { margin: 2px 0 0 28px; }
.failed { color: {{fail}}; }
.passed { color: {{ok}}; }
.edit {
	display: flex; align-items: baseline; justify-content: space-between; gap: 12px;
	padding: 12px 24px;
	background: {{actionSoft}}; border-top: 1px solid {{stroke}}; border-bottom: 1px solid {{stroke}};
	font-size: 20px; font-weight: 600;
}
.edit code { font: 19px {{mono}}; }
.edit .fix { color: {{muted}}; }
.panel img { display: block; width: 100%; height: auto; }
</style></head><body>
	<div class="brand">{{icon}}<h1>Umbilical</h1></div>
	<p class="promise">{{promise}}</p>
	<div class="demo">
		<section>
			<h2>Terminal · <code>examples/first-fix</code></h2>
			<div class="term">
				<div class="server command"><span>$</span>umbilical serve</div>
				<div class="test">
					<div class="command"><span>$</span>umbilical test --hidden</div>
					<div class="result failed">{{failed}}</div>
				</div>
				<div class="edit">
					<span>Save <code>src/shared/Score.luau</code></span>
					<code class="fix">return streak // 3</code>
				</div>
				<div class="test">
					<div class="command"><span>$</span>umbilical test --hidden</div>
					<div class="result passed">{{passed}}</div>
				</div>
			</div>
		</section>
		<section>
			<h2>Roblox Studio · After saving</h2>
			<div class="panel"><img src="{{panel}}"></div>
		</section>
	</div>
</body></html>
]==]

local function hero(p: Palette, panel: string): string
	-- Output excerpts from running the shipped sample in hidden Studio before and after fixing Score.luau.
	local before = fs.readFile("assets/screens/first-fix-failed.log")
	local after = fs.readFile("assets/screens/first-fix-passed.log")
	local failed =
		assert(string.match(before, "\n[ \t]+(streakBonus[^\r\n]+)"), "missing failed FirstFix result")
	local passed = assert(string.match(after, "\n(TEST OK [^\r\n]+)"), "missing passing FirstFix result")
	return fill(HERO, {
		canvas = p.canvas,
		card = p.card,
		text = p.text,
		muted = p.muted,
		stroke = p.stroke,
		shadow = tostring(p.shadow),
		actionSoft = p.actionSoft,
		ok = p.ok,
		fail = p.fail,
		icon = cable(p),
		mono = MONO,
		promise = PROMISE,
		failed = escape(failed),
		passed = escape(passed),
		panel = panel,
	})
end

local SOCIAL = [==[<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>
* { box-sizing: border-box; margin: 0; }
html, body { width: 1280px; height: 640px; overflow: hidden; }
body {
	font-family: 'Segoe UI', system-ui, sans-serif;
	background: {{canvas}};
	color: {{text}};
	padding: 0 84px;
	display: flex; flex-direction: column; justify-content: center;
}
.brand { display: flex; align-items: center; gap: 21px; }
.brand svg { width: 100px; height: 100px; }
h1 { font-size: 96px; line-height: 1.04; letter-spacing: -4px; }
.promise { margin-top: 45px; width: 1080px; font-size: 62px; line-height: 1.14; letter-spacing: -1.6px; font-weight: 600; }
.proofs {
	display: flex; gap: 12px;
	border-top: 1px solid {{stroke}}; padding: 30px 0 0; margin-top: 42px;
}
.proofs li {
	list-style: none; border: 1px solid {{stroke}}; border-radius: 10px; background: {{card}};
	font-size: 23px; font-weight: 600; padding: 12px 18px; line-height: 1.25;
}
</style></head><body>
	<div class="brand">{{icon}}<h1>Umbilical</h1></div>
	<p class="promise">{{promise}}</p>
	<ul class="proofs">
		<li>Same bytes as Rojo 7.7.1</li>
		<li>Tests in real Roblox Studio</li>
		<li>MCP for AI agents</li>
	</ul>
</body></html>
]==]

local function social(p: Palette): string
	return fill(SOCIAL, {
		canvas = p.canvas,
		card = p.card,
		text = p.text,
		stroke = p.stroke,
		icon = cable(p),
		promise = PROMISE,
	})
end

local PLUGIN = [==[<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>
* { box-sizing: border-box; margin: 0; }
html, body { width: 980px; height: 900px; overflow: hidden; }
body {
	font-family: 'Segoe UI', system-ui, sans-serif;
	background: {{canvas}};
	color: {{text}};
	padding: 24px 15px;
}
.row { display: flex; gap: 16px; align-items: flex-start; justify-content: center; }
.row + .row { margin-top: 32px; }
figure { display: flex; flex-direction: column; align-items: center; gap: 10px; }
.shot { border-radius: 8px; overflow: hidden; display: block;
	box-shadow: 0 10px 24px rgba(0,0,0,{{shadow}}), 0 0 0 1px {{stroke}}; }
.shot img { display: block; }
figcaption { font-size: 19px; color: {{muted}}; }
figcaption b { color: {{text}}; font-weight: 600; }
</style></head><body>
<div class="row">
	<figure><span class="shot"><img src="{{narrow}}"></span><figcaption><b>Sidebar</b> · an apply error</figcaption></figure>
	<figure><span class="shot"><img src="{{panel}}"></span><figcaption><b>Floating</b> · live activity</figcaption></figure>
	<figure><span class="shot"><img src="{{paused}}"></span><figcaption><b>Strip</b> · paused, edits waiting</figcaption></figure>
</div>
<div class="row">
	<figure><span class="shot"><img src="{{wide}}"></span><figcaption><b>Docked under the viewport</b> · history of each revision</figcaption></figure>
</div>
</body></html>
]==]

local function gallery(p: Palette, shots: { [string]: string }): string
	return fill(PLUGIN, {
		canvas = p.canvas,
		text = p.text,
		muted = p.muted,
		shadow = tostring(p.shadow),
		stroke = p.stroke,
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

-- Keep the README images at twice their CSS size and the social preview at GitHub's exact size.
local function render(name: string, html: string, width: number, height: number, scale: number)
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
		`--force-device-scale-factor={scale}`,
		`--window-size={width},{height}`,
		`--screenshot={out}`,
		fileUrl(page),
	})
	print(if fs.isFile(out) then `wrote {OUT}/{name}.png` else `{name}.png failed: {result.stderr}`)
end

render("social-preview", social(DARK), 1280, 640, 1)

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
	render(`plugin-{theme}`, gallery(palette, shots), 980, 900, 2)
	local fix = `assets/screens/fix-{theme}.png`
	if fs.isFile(fix) then
		render(`hero-{theme}`, hero(palette, fileUrl(fix)), 1280, 640, 2)
	else
		print(`missing {fix} (lune run scripts/screenshots.luau): {theme} hero skipped`)
	end
end
