--!strict
-- Rasterizes the icon artwork in assets/ with a pinned `resvg` (cached in `platform.toolsDir()`) and writes the
-- committed outputs in assets/generated/, so normal builds need no extra tool:
--
--   umbilical.ico            Windows executables: app-icon-small.svg up to 24 px, app-icon.svg cropped above
--   umbilical.icns           the macOS helper bundle: app-icon-small.svg up to 32 px, app-icon.svg above
--   tray-<size>-light.png    status icon for a light taskbar (dark glyph), from tray.svg
--   tray-<size>-dark.png     status icon for a dark taskbar (light glyph)
--   tray-<size>-<theme>-<mark>.png
--                            the same with a state mark (syncing, waiting, error) in its bottom right corner (on
--                            macOS the helper draws the marks over the template image itself)
--   tray-template[@2x].png   macOS menu bar template image (black; the system recolours it)
--
--   lune run scripts/icons.luau            -- write assets/generated/ and the preview
--   lune run scripts/icons.luau --check    -- regenerate and fail if the committed files differ
--
-- The preview (build/icons-preview.html and build/icons-preview.png) shows every image for review.

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")

local pathLib = require("../src/lib/path")
local platform = require("../src/lib/platform")

local RESVG_VERSION = "0.50.0"
local RESVG_ARCHIVES: { [string]: { name: string, sha256: string } } = {
	["windows-x86_64"] = {
		name = "resvg-win-x86_64.zip",
		sha256 = "e4817e40ac63d3eb5c9e5762526cf6cc91f0cc108de38cd09dd60be765184efd",
	},
	["windows-aarch64"] = {
		name = "resvg-win-aarch64.zip",
		sha256 = "f3a6e7b8f07c9e6253fb18d45034e144baccbe203a5f3ab294d6f730807f22ed",
	},
	["macos-aarch64"] = {
		name = "resvg-macos-aarch64.zip",
		sha256 = "8155b569f2b93723ba3645b53536eead3b591c8faf62bdaafd3033ba37838837",
	},
	["macos-x86_64"] = {
		name = "resvg-macos-x86_64.zip",
		sha256 = "f47150b41b41842c629ea9c397ce0f3373451549f47ea1c44f950866a992363f",
	},
	["linux-x86_64"] = {
		name = "resvg-linux-x86_64.tar.gz",
		sha256 = "5d1c9ffd43c82fb802d92cef8100055c612cd3e248d5a787c20079293a456e21",
	},
	["linux-aarch64"] = {
		name = "resvg-linux-aarch64.tar.gz",
		sha256 = "b197bf704c9da5d572ae565c799727da3067dffacaf32a2476c8143af90e2f9c",
	},
}

local OUT = "assets/generated"
local ICO_SIZES = { 16, 20, 24, 32, 40, 48, 64, 256 }
-- Up to this size the .ico uses the small artwork.
local ICO_SMALL_MAX = 24
-- Windows icons fill their canvas more than macOS ones: crop most of the macOS grid margin of app-icon.svg.
local APP_VIEW_BOX = 'viewBox="0 0 1024 1024"'
local ICO_VIEW_BOX = 'viewBox="70 70 884 884"'
-- The small artwork fills its canvas; in the .icns it gets a margin, like its larger siblings.
local SMALL_VIEW_BOX = 'viewBox="0 0 48 48"'
local ICNS_SMALL_VIEW_BOX = 'viewBox="-3 -3 54 54"'
-- ICNS entry types holding PNG data: `size` is in pixels, `points` the nominal size they are drawn at.
local ICNS_ENTRIES = {
	{ code = "icp4", size = 16, points = "16", small = true },
	{ code = "icp5", size = 32, points = "32", small = true },
	{ code = "icp6", size = 64, points = "64", small = false },
	{ code = "ic07", size = 128, points = "128", small = false },
	{ code = "ic08", size = 256, points = "256", small = false },
	{ code = "ic09", size = 512, points = "512", small = false },
	{ code = "ic10", size = 1024, points = "512@2x", small = false },
	{ code = "ic11", size = 32, points = "16@2x", small = true },
	{ code = "ic12", size = 64, points = "32@2x", small = false },
	{ code = "ic13", size = 256, points = "128@2x", small = false },
	{ code = "ic14", size = 512, points = "256@2x", small = false },
}
local TRAY_SIZES = { 16, 20, 24, 32 }
local TRAY_THEMES = {
	{ name = "light", color = "#2B2E36" },
	{ name = "dark", color = "#F2F3F7" },
}
-- The state marks of the Windows status icon: a dot in a gap cut out of the glyph (native/windows/tray.zig).
local TRAY_MARKS = {
	{ name = "syncing", light = "#2563EB", dark = "#60A5FA" },
	{ name = "waiting", light = "#D97706", dark = "#FBBF24" },
	{ name = "error", light = "#DC2626", dark = "#F04848" },
}
-- In the 48 unit view box of tray.svg: the centre of the dot, its radius and the radius of the gap around it.
local MARK_CENTER = 37.5
local MARK_RADIUS = 9.5
local MARK_GAP = 12
local TEMPLATE_SIZE = 18

local CHECK = table.find(process.args, "--check") ~= nil

local function fail(message: string): never
	print(`icons: FAIL: {message}`)
	return process.exit(1)
end

local function run(program: string, args: { string })
	local result = process.exec(program, args)
	if not result.ok then
		fail(`{program} {table.concat(args, " ")} failed:\n{result.stdout}{result.stderr}`)
	end
end

local function ensureResvg(): string
	local target = platform.target()
	local archive = RESVG_ARCHIVES[target] or fail(`no pinned resvg for {target}`)
	local toolsDir = platform.toolsDir()
	local installDir = pathLib.join(toolsDir, `resvg-{RESVG_VERSION}-{target}`)
	local exeName = "resvg" .. platform.exeSuffix()
	local exe = pathLib.join(installDir, exeName)
	if fs.isFile(exe) then
		return exe
	end

	-- Unique names: two checkouts may install at the same time; the first to finish wins.
	local staging = pathLib.join(toolsDir, `resvg-staging-{os.time()}-{math.random(1, 1e9)}`)
	fs.writeDir(staging)
	local zipPath = pathLib.join(staging, archive.name)
	local url = `https://github.com/linebender/resvg/releases/download/v{RESVG_VERSION}/{archive.name}`
	print(`icons: downloading resvg {RESVG_VERSION} from {url}...`)
	local response = net.request(url)
	if not response.ok then
		fail(`could not download {url}: HTTP {response.statusCode}`)
	end
	local actual = serde.hash("sha256", response.body)
	if actual ~= archive.sha256 then
		fail(`sha256 mismatch for {archive.name}: expected {archive.sha256}, got {actual}`)
	end
	fs.writeFile(zipPath, response.body)

	if platform.isWindows() then
		run("powershell", {
			"-NoProfile",
			"-Command",
			`Expand-Archive -LiteralPath '{platform.nativePath(zipPath)}' -DestinationPath '{platform.nativePath(
				staging
			)}' -Force`,
		})
	elseif string.sub(archive.name, -7) == ".tar.gz" then
		run("tar", { "-xzf", zipPath, "-C", staging })
	else
		run("unzip", { "-q", "-o", zipPath, "-d", staging })
	end
	local unpacked = pathLib.join(staging, exeName)
	if not fs.isFile(unpacked) then
		fail(`{exeName} not found in {archive.name}`)
	end
	if not platform.isWindows() then
		run("chmod", { "+x", unpacked })
	end
	if not fs.isDir(installDir) then
		fs.writeDir(installDir)
	end
	pcall(fs.move, unpacked, exe, false)
	fs.removeDir(staging)
	if not fs.isFile(exe) then
		fail(`could not install resvg into {installDir}`)
	end
	return exe
end

local function encodeIco(entries: { { size: number, png: string } }): string
	local parts = { string.pack("<I2I2I2", 0, 1, #entries) }
	local offset = 6 + 16 * #entries
	for _, entry in entries do
		-- Width and height are one byte each; 0 means 256.
		local side = entry.size % 256
		table.insert(parts, string.pack("<BBBBI2I2I4I4", side, side, 0, 0, 1, 32, #entry.png, offset))
		offset += #entry.png
	end
	for _, entry in entries do
		table.insert(parts, entry.png)
	end
	return table.concat(parts)
end

type IcnsImage = { code: string, size: number, points: string, png: string }

local function encodeIcns(entries: { IcnsImage }): string
	local chunks: { string } = {}
	for _, entry in entries do
		table.insert(chunks, entry.code .. string.pack(">I4", 8 + #entry.png) .. entry.png)
	end
	local body = table.concat(chunks)
	return "icns" .. string.pack(">I4", 8 + #body) .. body
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function dataUri(png: string): string
	local out: { string } = {}
	for i = 1, #png, 3 do
		local b1, b2, b3 = string.byte(png, i, i + 2)
		local n = (b1 :: number) * 65536 + (b2 or 0) * 256 + (b3 or 0)
		local function char(index: number): string
			return string.sub(B64, index + 1, index + 1)
		end
		table.insert(
			out,
			char(n // 262144)
				.. char(n // 4096 % 64)
				.. (if b2 then char(n // 64 % 64) else "=")
				.. (if b3 then char(n % 64) else "=")
		)
	end
	return "data:image/png;base64," .. table.concat(out)
end

-- Preview ---------------------------------------------------------------------------------------------------------

type Picture = { label: string, size: number, png: string, zoom: number? }
type Surface = { name: string, background: string, text: string, pictures: { Picture } }
type Section = { title: string, surfaces: { Surface } }

local LIGHT = { name = "light", background = "#F3F3F3", text = "#3A3D45" }
local DARK = { name = "dark", background = "#202020", text = "#C9CDD6" }

local function onBothSurfaces(title: string, pictures: { Picture }): Section
	return {
		title = title,
		surfaces = {
			{ name = LIGHT.name, background = LIGHT.background, text = LIGHT.text, pictures = pictures },
			{ name = DARK.name, background = DARK.background, text = DARK.text, pictures = pictures },
		},
	}
end

local function previewHtml(sections: { Section }): string
	local out = {
		"<!doctype html>",
		'<html lang="en"><head><meta charset="utf-8"><title>Umbilical icons</title><style>',
		"body{font:13px system-ui,sans-serif;background:#808591;color:#fff;margin:24px}",
		"h2{font-size:15px;margin:24px 0 8px}",
		".surface{display:flex;flex-wrap:wrap;gap:28px;align-items:flex-end;padding:20px;border-radius:8px;margin-bottom:8px}",
		"figure{margin:0;text-align:center}img{display:block;margin:0 auto 8px}.zoom{image-rendering:pixelated}",
		"</style></head><body><h1>Umbilical icons</h1>",
	}
	for _, section in sections do
		table.insert(out, `<h2>{section.title}</h2>`)
		for _, surface in section.surfaces do
			table.insert(
				out,
				`<div class="surface" style="background:{surface.background};color:{surface.text}">`
			)
			for _, picture in surface.pictures do
				local zoom = picture.zoom or 1
				local class = if zoom > 1 then ' class="zoom"' else ""
				table.insert(
					out,
					`<figure><img{class} src="{dataUri(picture.png)}" width="{picture.size * zoom}" height="{picture.size * zoom}" alt="{picture.label}"><figcaption>{picture.label}</figcaption></figure>`
				)
			end
			table.insert(out, "</div>")
		end
	end
	table.insert(out, "</body></html>\n")
	return table.concat(out, "\n")
end

-- The same sections as the HTML, laid out as one SVG: the light and dark surfaces of a section side by side when
-- they fit, else one under the other.
local function previewSvg(sections: { Section }): string
	local MARGIN, GAP, PAD = 24, 36, 24
	local function measure(surface: Surface): (number, number)
		local width, height = PAD * 2 - GAP, 0
		for _, picture in surface.pictures do
			local side = picture.size * (picture.zoom or 1)
			width += math.max(side, 56) + GAP
			height = math.max(height, side)
		end
		return width, height + PAD * 2 + 20
	end

	local canvasWidth = 0
	for _, section in sections do
		for _, surface in section.surfaces do
			canvasWidth = math.max(canvasWidth, (measure(surface)))
		end
	end

	local out: { string } = {}
	local y = MARGIN
	for _, section in sections do
		table.insert(
			out,
			`<text x="{MARGIN}" y="{y + 16}" font-size="18" font-weight="bold" fill="#FFFFFF">{section.title}</text>`
		)
		y += 28
		local total = -MARGIN
		for _, surface in section.surfaces do
			total += (measure(surface)) + MARGIN
		end
		local sideBySide = total <= canvasWidth
		local x, rowHeight = MARGIN, 0
		for _, surface in section.surfaces do
			local width, height = measure(surface)
			table.insert(
				out,
				`<rect x="{x}" y="{y}" width="{width}" height="{height}" rx="10" fill="{surface.background}"/>`
			)
			local px = x + PAD
			for _, picture in surface.pictures do
				local side = picture.size * (picture.zoom or 1)
				local column = math.max(side, 56)
				local bottom = y + height - PAD - 20
				local rendering = if picture.zoom then ' image-rendering="optimizeSpeed"' else ""
				table.insert(
					out,
					`<image x="{px + (column - side) // 2}" y="{bottom - side}" width="{side}" height="{side}"{rendering} xlink:href="{dataUri(
						picture.png
					)}"/>`
				)
				table.insert(
					out,
					`<text x="{px + column // 2}" y="{bottom + 20}" font-size="12" text-anchor="middle" fill="{surface.text}">{picture.label}</text>`
				)
				px += column + GAP
			end
			rowHeight = math.max(rowHeight, height)
			if sideBySide then
				x += width + MARGIN
			else
				y += height + 8
			end
		end
		y += (if sideBySide then rowHeight else 0) + MARGIN
	end

	local width = canvasWidth + MARGIN * 2
	return table.concat({
		`<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="{width}" height="{y}" font-family="Segoe UI, Helvetica, Arial, sans-serif">`,
		`<rect width="{width}" height="{y}" fill="#808591"/>`,
		table.concat(out, "\n"),
		"</svg>",
		"",
	}, "\n")
end

-- Rasterize -------------------------------------------------------------------------------------------------------

local resvg = ensureResvg()
local scratch = `build/icons-tmp-{os.time()}-{math.random(1, 1e9)}`
fs.writeDir(scratch)

local function render(svg: string, size: number): string
	local svgPath = `{scratch}/in.svg`
	local pngPath = `{scratch}/out.png`
	fs.writeFile(svgPath, svg)
	run(resvg, { "-w", tostring(size), "-h", tostring(size), svgPath, pngPath })
	return fs.readFile(pngPath)
end

local function replaceOnce(text: string, old: string, new: string): string
	local first, last = string.find(text, old, 1, true)
	if not first or not last then
		return fail(`expected {old} in the artwork`)
	end
	return string.sub(text, 1, first - 1) .. new .. string.sub(text, last + 1)
end

local appSvg = fs.readFile("assets/app-icon.svg")
local smallSvg = fs.readFile("assets/app-icon-small.svg")
local traySvg = fs.readFile("assets/tray.svg")

local outputs: { [string]: string } = {}

local croppedSvg = replaceOnce(appSvg, APP_VIEW_BOX, ICO_VIEW_BOX)
local icoEntries: { { size: number, png: string } } = {}
for _, size in ICO_SIZES do
	local svg = if size <= ICO_SMALL_MAX then smallSvg else croppedSvg
	table.insert(icoEntries, { size = size, png = render(svg, size) })
end
outputs[`{OUT}/umbilical.ico`] = encodeIco(icoEntries)

local paddedSmallSvg = replaceOnce(smallSvg, SMALL_VIEW_BOX, ICNS_SMALL_VIEW_BOX)
local icnsEntries: { IcnsImage } = {}
for _, entry in ICNS_ENTRIES do
	local svg = if entry.small then paddedSmallSvg else appSvg
	table.insert(
		icnsEntries,
		{ code = entry.code, size = entry.size, points = entry.points, png = render(svg, entry.size) }
	)
end
outputs[`{OUT}/umbilical.icns`] = encodeIcns(icnsEntries)

-- The glyph of `svg` with a gap cut out of it and a dot of `color` in the gap.
local function withMark(svg: string, color: string): string
	local _, openEnd = string.find(svg, "<svg[^>]*>")
	local closeStart = string.find(svg, "</svg>", 1, true)
	if not openEnd or not closeStart then
		return fail("expected an <svg> element in assets/tray.svg")
	end
	return table.concat({
		string.sub(svg, 1, openEnd),
		'<mask id="gap" maskUnits="userSpaceOnUse" x="0" y="0" width="48" height="48">',
		'<rect width="48" height="48" fill="#FFFFFF"/>',
		`<circle cx="{MARK_CENTER}" cy="{MARK_CENTER}" r="{MARK_GAP}" fill="#000000"/></mask>`,
		'<g mask="url(#gap)">',
		string.sub(svg, openEnd + 1, closeStart - 1),
		`</g><circle cx="{MARK_CENTER}" cy="{MARK_CENTER}" r="{MARK_RADIUS}" fill="{color}"/></svg>`,
		"",
	}, "\n")
end

for _, theme in TRAY_THEMES do
	local svg = (string.gsub(traySvg, "#000000", theme.color))
	for _, size in TRAY_SIZES do
		outputs[`{OUT}/tray-{size}-{theme.name}.png`] = render(svg, size)
		for _, mark in TRAY_MARKS do
			local color = if theme.name == "light" then mark.light else mark.dark
			outputs[`{OUT}/tray-{size}-{theme.name}-{mark.name}.png`] = render(withMark(svg, color), size)
		end
	end
end
outputs[`{OUT}/tray-template.png`] = render(traySvg, TEMPLATE_SIZE)
outputs[`{OUT}/tray-template@2x.png`] = render(traySvg, TEMPLATE_SIZE * 2)

local paths: { string } = {}
for path in outputs do
	table.insert(paths, path)
end
table.sort(paths)

if CHECK then
	local stale: { string } = {}
	for _, path in paths do
		if not fs.isFile(path) then
			table.insert(stale, `{path} (missing)`)
		elseif fs.readFile(path) ~= outputs[path] then
			table.insert(
				stale,
				`{path} (committed {#fs.readFile(path)} bytes, generated {#outputs[path]} bytes)`
			)
		end
	end
	for _, name in fs.readDir(OUT) do
		if not outputs[`{OUT}/{name}`] then
			table.insert(stale, `{OUT}/{name} (not generated by this script)`)
		end
	end
	fs.removeDir(scratch)
	if #stale > 0 then
		fail(
			"committed icons are out of date (run `lune run scripts/icons.luau`):\n  "
				.. table.concat(stale, "\n  ")
		)
	end
	print(`icons: CHECK OK ({#paths} files match)`)
	process.exit(0)
end

if not fs.isDir(OUT) then
	fs.writeDir(OUT)
end
for _, path in paths do
	fs.writeFile(path, outputs[path])
	print(string.format("icons: wrote %s (%d bytes)", path, #outputs[path]))
end

-- The preview shows the images exactly as written above.
local icoPictures: { Picture } = {}
local zoomPictures: { Picture } = {}
for _, entry in icoEntries do
	table.insert(icoPictures, { label = `{entry.size}`, size = entry.size, png = entry.png })
	if entry.size <= 48 then
		table.insert(
			zoomPictures,
			{ label = `{entry.size} x6`, size = entry.size, png = entry.png, zoom = 6 }
		)
	end
end
local icnsSmall: { Picture } = {}
local icnsLarge: { Picture } = {}
for _, entry in icnsEntries do
	local list = if entry.size <= 256 then icnsSmall else icnsLarge
	table.insert(list, { label = `{entry.code} {entry.points}`, size = entry.size, png = entry.png })
end
for _, list in { icnsSmall, icnsLarge } do
	table.sort(list, function(a: Picture, b: Picture): boolean
		return if a.size == b.size then a.label < b.label else a.size < b.size
	end)
end

local function trayPictures(theme: string): { Picture }
	local pictures: { Picture } = {}
	for _, size in TRAY_SIZES do
		local png = outputs[`{OUT}/tray-{size}-{theme}.png`]
		table.insert(pictures, { label = `{size}`, size = size, png = png })
		table.insert(pictures, { label = `{size} x6`, size = size, png = png, zoom = 6 })
	end
	return pictures
end

local function markPictures(theme: string): { Picture }
	local pictures: { Picture } = {}
	for _, mark in TRAY_MARKS do
		for _, size in { 16, 32 } do
			local png = outputs[`{OUT}/tray-{size}-{theme}-{mark.name}.png`]
			table.insert(pictures, { label = `{mark.name} {size}`, size = size, png = png })
			if size == 16 then
				table.insert(pictures, { label = `{size} x6`, size = size, png = png, zoom = 6 })
			end
		end
	end
	return pictures
end

local template: { Picture } = {
	{ label = "template", size = TEMPLATE_SIZE, png = outputs[`{OUT}/tray-template.png`] },
	{ label = "template x6", size = TEMPLATE_SIZE, png = outputs[`{OUT}/tray-template.png`], zoom = 6 },
	{ label = "@2x", size = TEMPLATE_SIZE * 2, png = outputs[`{OUT}/tray-template@2x.png`] },
	{ label = "@2x x3", size = TEMPLATE_SIZE * 2, png = outputs[`{OUT}/tray-template@2x.png`], zoom = 3 },
}

local sections: { Section } = {
	onBothSurfaces("Windows umbilical.ico, actual size", icoPictures),
	onBothSurfaces("Windows umbilical.ico, small sizes enlarged", zoomPictures),
	{
		title = "Status icon: light taskbar, dark taskbar, macOS template",
		surfaces = {
			{
				name = "light",
				background = LIGHT.background,
				text = LIGHT.text,
				pictures = trayPictures("light"),
			},
			{
				name = "dark",
				background = DARK.background,
				text = DARK.text,
				pictures = trayPictures("dark"),
			},
			{ name = "template", background = "#E7E7E9", text = LIGHT.text, pictures = template },
		},
	},
	{
		title = "Status icon with its state marks: light taskbar, dark taskbar",
		surfaces = {
			{
				name = "light",
				background = LIGHT.background,
				text = LIGHT.text,
				pictures = markPictures("light"),
			},
			{
				name = "dark",
				background = DARK.background,
				text = DARK.text,
				pictures = markPictures("dark"),
			},
		},
	},
	onBothSurfaces("macOS Umbilical.icns up to 256 px (entry type and size in points)", icnsSmall),
	onBothSurfaces("macOS Umbilical.icns 512 and 1024 px", icnsLarge),
}

fs.writeFile("build/icons-preview.html", previewHtml(sections))
local previewPath = `{scratch}/preview.svg`
fs.writeFile(previewPath, previewSvg(sections))
run(resvg, { previewPath, "build/icons-preview.png" })
fs.removeDir(scratch)
print("icons: preview written to build/icons-preview.html and build/icons-preview.png")
