--!strict
-- Rasterizes `assets/app-icon.svg` and `assets/tray.svg` with a pinned `resvg` binary (cached in
-- `platform.toolsDir()`) and writes the committed icon outputs under `assets/generated/`.
--
--   lune run scripts/icons.luau            -- generate assets/generated/* and build/icons-preview.{html,png}
--   lune run scripts/icons.luau --check    -- regenerate in memory and fail if committed files differ
--   lune run scripts/icons.luau --preview  -- also regenerate build/icons-preview.{html,png}

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")

local pathLib = require("../src/lib/path")
local platform = require("../src/lib/platform")

local RESVG_VERSION = "0.50.0"
local RESVG_TARGETS: { [string]: { url: string, sha256: string, exe: string } } = {
	["windows-x86_64"] = {
		url = `https://github.com/linebender/resvg/releases/download/v{RESVG_VERSION}/resvg-win-x86_64.zip`,
		sha256 = "e4817e40ac63d3eb5c9e5762526cf6cc91f0cc108de38cd09dd60be765184efd",
		exe = "resvg.exe",
	},
	["macos-aarch64"] = {
		url = `https://github.com/linebender/resvg/releases/download/v{RESVG_VERSION}/resvg-macos-aarch64.zip`,
		sha256 = "8155b569f2b93723ba3645b53536eead3b591c8faf62bdaafd3033ba37838837",
		exe = "resvg",
	},
}

local ICO_SIZES = { 16, 20, 24, 32, 40, 48, 64, 256 }
local ICNS_ENTRIES = {
	{ code = "icp4", size = 16 },
	{ code = "icp5", size = 32 },
	{ code = "icp6", size = 64 },
	{ code = "ic07", size = 128 },
	{ code = "ic08", size = 256 },
	{ code = "ic09", size = 512 },
	{ code = "ic10", size = 1024 },
	{ code = "ic11", size = 32 },
	{ code = "ic12", size = 64 },
	{ code = "ic13", size = 256 },
	{ code = "ic14", size = 512 },
}
local TRAY_SIZES = { 16, 20, 24, 32 }
local TRAY_COLORS: { [string]: string } = {
	light = "#2B2E36",
	dark = "#E8EAF0",
}
local TEMPLATE_SIZE = 18

local CHECK_ONLY = table.find(process.args, "--check") ~= nil
local PREVIEW_ONLY = table.find(process.args, "--preview") ~= nil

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

local function findFileRecursive(dir: string, filename: string): string?
	for _, entry in fs.readDir(dir) do
		local full = pathLib.join(dir, entry)
		if fs.isFile(full) and entry == filename then
			return full
		elseif fs.isDir(full) then
			local nested = findFileRecursive(full, filename)
			if nested then
				return nested
			end
		end
	end
	return nil
end

local function ensureResvg(): string
	local target = platform.target()
	local spec = RESVG_TARGETS[target]
	if not spec then
		fail(`unsupported target for resvg: {target}`)
	end
	local toolsDir = platform.toolsDir()
	local resvgDir = pathLib.join(toolsDir, `resvg-{RESVG_VERSION}-{target}`)
	local resvgExe = pathLib.join(resvgDir, spec.exe)
	if fs.isFile(resvgExe) then
		return resvgExe
	end

	if not fs.isDir(toolsDir) then
		fs.writeDir(toolsDir)
	end

	local unique = `{os.time()}-{math.random(1, 1e9)}`
	local zipPath = pathLib.join(toolsDir, `resvg-{RESVG_VERSION}-{target}-{unique}.zip`)
	print(`icons: downloading resvg {RESVG_VERSION} from {spec.url}...`)
	local curlBin = if platform.isWindows() then "curl.exe" else "curl"
	local curlRes = process.exec(curlBin, { "-fsSL", "-o", zipPath, spec.url })
	if not curlRes.ok then
		local ok, res = pcall(net.request, spec.url)
		if not ok or not res.ok then
			fail(`could not download {spec.url}: {curlRes.stderr} {tostring(res)}`)
		end
		fs.writeFile(zipPath, res.body)
	end

	local actual = serde.hash("sha256", fs.readFile(zipPath))
	if actual ~= spec.sha256 then
		pcall(fs.removeFile, zipPath)
		fail(`sha256 mismatch for resvg {RESVG_VERSION}: expected {spec.sha256}, got {actual}`)
	end

	local staging = pathLib.join(toolsDir, `resvg-staging-{unique}`)
	fs.writeDir(staging)
	if platform.isWindows() then
		local tarRes = process.exec("tar", { "-xf", zipPath, "-C", staging })
		if not tarRes.ok then
			run("powershell", {
				"-NoProfile",
				"-Command",
				`Expand-Archive -Path '{platform.nativePath(zipPath)}' -DestinationPath '{platform.nativePath(
					staging
				)}' -Force`,
			})
		end
	else
		run("unzip", { "-q", "-o", zipPath, "-d", staging })
	end
	pcall(fs.removeFile, zipPath)

	local found = findFileRecursive(staging, spec.exe)
	if not found then
		pcall(fs.removeDir, staging)
		return fail(`{spec.exe} not found inside downloaded archive`)
	end

	if not fs.isFile(resvgExe) then
		if not fs.isDir(resvgDir) then
			fs.writeDir(resvgDir)
		end
		local tmpExe = pathLib.join(resvgDir, `{spec.exe}.{unique}.tmp`)
		fs.copy(found :: string, tmpExe, true)
		if not platform.isWindows() then
			run("chmod", { "+x", tmpExe })
		end
		pcall(fs.move, tmpExe, resvgExe, false)
		pcall(fs.removeFile, tmpExe)
	end
	pcall(fs.removeDir, staging)

	if not fs.isFile(resvgExe) then
		fail(`{resvgExe} missing after installation`)
	end
	return resvgExe
end

local function rasterize(
	resvg: string,
	svgPath: string,
	outPng: string,
	width: number,
	height: number
): string
	run(resvg, {
		"-w",
		tostring(width),
		"-h",
		tostring(height),
		platform.nativePath(svgPath),
		platform.nativePath(outPng),
	})
	return fs.readFile(outPng)
end

local function encodeIco(entries: { { size: number, png: string } }): string
	local header = string.pack("<I2I2I2", 0, 1, #entries)
	local dirParts: { string } = {}
	local dataOffset = 6 + 16 * #entries
	for _, entry in entries do
		local dim = if entry.size >= 256 then 0 else entry.size
		table.insert(dirParts, string.pack("<BBBBI2I2I4I4", dim, dim, 0, 0, 1, 32, #entry.png, dataOffset))
		dataOffset += #entry.png
	end
	local pngParts: { string } = {}
	for _, entry in entries do
		table.insert(pngParts, entry.png)
	end
	return header .. table.concat(dirParts) .. table.concat(pngParts)
end

local function encodeIcns(entries: { { code: string, png: string } }): string
	local chunks: { string } = {}
	local totalLen = 8
	for _, entry in entries do
		assert(#entry.code == 4, `invalid ICNS chunk type: {entry.code}`)
		local chunkLen = 8 + #entry.png
		table.insert(chunks, entry.code .. string.pack(">I4", chunkLen) .. entry.png)
		totalLen += chunkLen
	end
	return "icns" .. string.pack(">I4", totalLen) .. table.concat(chunks)
end

local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function base64Encode(data: string): string
	local out: { string } = {}
	local len = #data
	for i = 1, len, 3 do
		local b1 = string.byte(data, i)
		local b2 = if i + 1 <= len then string.byte(data, i + 1) else 0
		local b3 = if i + 2 <= len then string.byte(data, i + 2) else 0
		local n = bit32.bor(bit32.lshift(b1, 16), bit32.lshift(b2, 8), b3)
		local c1 = bit32.rshift(n, 18) + 1
		local c2 = bit32.band(bit32.rshift(n, 12), 0x3F) + 1
		local c3 = bit32.band(bit32.rshift(n, 6), 0x3F) + 1
		local c4 = bit32.band(n, 0x3F) + 1
		table.insert(out, string.sub(B64_CHARS, c1, c1))
		table.insert(out, string.sub(B64_CHARS, c2, c2))
		table.insert(out, if i + 1 <= len then string.sub(B64_CHARS, c3, c3) else "=")
		table.insert(out, if i + 2 <= len then string.sub(B64_CHARS, c4, c4) else "=")
	end
	return table.concat(out)
end

local function base64DataUri(pngBytes: string): string
	return "data:image/png;base64," .. base64Encode(pngBytes)
end

local function writePreview(resvg: string, appPngs: { [number]: string }, outputs: { [string]: string })
	if not fs.isDir("build") then
		fs.writeDir("build")
	end

	-- HTML preview with light and dark cards for every app-icon size and every tray PNG.
	local appSizes = { 16, 20, 24, 32, 40, 48, 64, 128, 256, 512 }
	local htmlAppCards: { string } = {}
	for _, size in appSizes do
		local displaySize = math.min(size, 128)
		local uri = base64DataUri(appPngs[size])
		table.insert(
			htmlAppCards,
			`<div class="card"><div class="pair"><div class="swatch light"><img src="{uri}" width="{displaySize}" height="{displaySize}" alt="{size}px"/></div><div class="swatch dark"><img src="{uri}" width="{displaySize}" height="{displaySize}" alt="{size}px"/></div></div><div class="label">{size} px</div></div>`
		)
	end

	local htmlTrayCards: { string } = {}
	for _, size in TRAY_SIZES do
		local lightUri = base64DataUri(outputs[`assets/generated/tray-{size}-light.png`])
		local darkUri = base64DataUri(outputs[`assets/generated/tray-{size}-dark.png`])
		table.insert(
			htmlTrayCards,
			`<div class="card"><div class="pair"><div class="swatch light"><img src="{lightUri}" width="{size}" height="{size}" alt="tray-{size}-light"/></div><div class="swatch dark"><img src="{darkUri}" width="{size}" height="{size}" alt="tray-{size}-dark"/></div></div><div class="label">tray {size} px</div></div>`
		)
	end
	local tmpl1xUri = base64DataUri(outputs["assets/generated/tray-template.png"])
	local tmpl2xUri = base64DataUri(outputs["assets/generated/tray-template@2x.png"])
	table.insert(
		htmlTrayCards,
		`<div class="card"><div class="pair"><div class="swatch light"><img src="{tmpl1xUri}" width="{TEMPLATE_SIZE}" height="{TEMPLATE_SIZE}" alt="tray-template"/></div><div class="swatch light"><img src="{tmpl2xUri}" width="{TEMPLATE_SIZE * 2}" height="{TEMPLATE_SIZE * 2}" alt="tray-template@2x"/></div></div><div class="label">template 1x / 2x</div></div>`
	)

	local html = table.concat({
		"<!doctype html>",
		'<html lang="en"><head><meta charset="utf-8"/><title>Umbilical Icons Preview</title>',
		"<style>",
		"body{font-family:system-ui,-apple-system,sans-serif;background:#111318;color:#e8eaf0;margin:24px;}",
		"h1{font-size:20px;margin:0 0 16px;}h2{font-size:15px;color:#9aa3b2;margin:24px 0 12px;}",
		".grid{display:flex;flex-wrap:wrap;gap:14px;align-items:flex-end;}",
		".card{background:#181b22;border:1px solid #282d38;border-radius:10px;padding:12px;}",
		".pair{display:flex;gap:10px;align-items:center;}",
		".swatch{display:flex;align-items:center;justify-content:center;padding:12px;border-radius:8px;min-width:40px;min-height:40px;}",
		".light{background:#f3f4f6;}.dark{background:#12141a;}",
		".label{margin-top:8px;font-size:12px;color:#9aa3b2;text-align:center;}",
		"img{image-rendering:auto;display:block;}",
		"</style></head><body>",
		"<h1>Umbilical Icons Preview</h1>",
		"<h2>App Icon (light and dark surfaces)</h2>",
		'<div class="grid">',
		table.concat(htmlAppCards, "\n"),
		"</div>",
		"<h2>Tray Icons (light taskbar / dark taskbar / macOS template)</h2>",
		'<div class="grid">',
		table.concat(htmlTrayCards, "\n"),
		"</div>",
		"</body></html>",
		"",
	}, "\n")
	fs.writeFile("build/icons-preview.html", html)

	-- Composite PNG rendered cleanly by resvg from an inline SVG placing every PNG side by side.
	local svgParts: { string } = {
		'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 1120 820" width="1120" height="820">',
		'<rect width="1120" height="820" fill="#111318"/>',
		-- Row 1: App icon on light (#F3F4F6) and dark (#16181D) bands
		'<rect x="24" y="24" width="1072" height="292" rx="12" fill="#F3F4F6"/>',
		'<rect x="24" y="332" width="1072" height="292" rx="12" fill="#16181D" stroke="#2B303B" stroke-width="1"/>',
		-- Row 2: Tray icons on light and dark strips
		'<rect x="24" y="640" width="580" height="156" rx="12" fill="#F3F4F6"/>',
		'<rect x="624" y="640" width="472" height="156" rx="12" fill="#16181D" stroke="#2B303B" stroke-width="1"/>',
	}

	local previewAppSizes = { 16, 20, 24, 32, 40, 48, 64, 128, 256 }
	local x = 52
	for _, size in previewAppSizes do
		local uri = base64DataUri(appPngs[size])
		local yLight = 24 + math.floor((292 - size) / 2)
		local yDark = 332 + math.floor((292 - size) / 2)
		table.insert(
			svgParts,
			`<image x="{x}" y="{yLight}" width="{size}" height="{size}" xlink:href="{uri}"/>`
		)
		table.insert(
			svgParts,
			`<image x="{x}" y="{yDark}" width="{size}" height="{size}" xlink:href="{uri}"/>`
		)
		x += size + 44
	end

	-- Tray light & macOS templates on light panel
	local txLight = 52
	for _, size in TRAY_SIZES do
		local uri = base64DataUri(outputs[`assets/generated/tray-{size}-light.png`])
		local y = 640 + math.floor((156 - size) / 2)
		table.insert(
			svgParts,
			`<image x="{txLight}" y="{y}" width="{size}" height="{size}" xlink:href="{uri}"/>`
		)
		txLight += size + 20
		local zoom = size * 2
		local yZoom = 640 + math.floor((156 - zoom) / 2)
		table.insert(
			svgParts,
			`<image x="{txLight}" y="{yZoom}" width="{zoom}" height="{zoom}" style="image-rendering:pixelated" xlink:href="{uri}"/>`
		)
		txLight += zoom + 22
	end
	do
		local y1 = 640 + math.floor((156 - TEMPLATE_SIZE) / 2)
		local y2 = 640 + math.floor((156 - TEMPLATE_SIZE * 2) / 2)
		table.insert(
			svgParts,
			`<image x="{txLight}" y="{y1}" width="{TEMPLATE_SIZE}" height="{TEMPLATE_SIZE}" xlink:href="{tmpl1xUri}"/>`
		)
		txLight += TEMPLATE_SIZE + 18
		table.insert(
			svgParts,
			`<image x="{txLight}" y="{y2}" width="{TEMPLATE_SIZE * 2}" height="{TEMPLATE_SIZE * 2}" xlink:href="{tmpl2xUri}"/>`
		)
	end

	local txDark = 656
	for _, size in TRAY_SIZES do
		local uri = base64DataUri(outputs[`assets/generated/tray-{size}-dark.png`])
		local y = 640 + math.floor((156 - size) / 2)
		table.insert(
			svgParts,
			`<image x="{txDark}" y="{y}" width="{size}" height="{size}" xlink:href="{uri}"/>`
		)
		txDark += size + 18
		local zoom = size * 2
		local yZoom = 640 + math.floor((156 - zoom) / 2)
		table.insert(
			svgParts,
			`<image x="{txDark}" y="{yZoom}" width="{zoom}" height="{zoom}" style="image-rendering:pixelated" xlink:href="{uri}"/>`
		)
		txDark += zoom + 22
	end

	table.insert(svgParts, "</svg>")
	local tmpSvg = `build/icons-preview-tmp-{os.time()}.svg`
	fs.writeFile(tmpSvg, table.concat(svgParts, "\n"))
	local ok, err = pcall(function()
		run(resvg, { tmpSvg, "build/icons-preview.png" })
	end)
	pcall(fs.removeFile, tmpSvg)
	if not ok then
		fail(`failed to render build/icons-preview.png: {tostring(err)}`)
	end
end

local resvg = ensureResvg()
local stamp = string.format("%d-%d", os.time(), math.floor((os.clock() % 1000) * 1000))
local scratchDir = `build/icons-tmp-{stamp}`
fs.writeDir(scratchDir)

local appPngs: { [number]: string } = {}
local outputs: { [string]: string } = {}

local okGen, genErr = pcall(function()
	local appSizesNeeded: { [number]: boolean } = {}
	for _, size in ICO_SIZES do
		appSizesNeeded[size] = true
	end
	for _, entry in ICNS_ENTRIES do
		appSizesNeeded[entry.size] = true
	end

	local sortedAppSizes: { number } = {}
	for size in appSizesNeeded do
		table.insert(sortedAppSizes, size)
	end
	table.sort(sortedAppSizes)

	for _, size in sortedAppSizes do
		appPngs[size] = rasterize(resvg, "assets/app-icon.svg", `{scratchDir}/app-{size}.png`, size, size)
	end

	local icoEntries: { { size: number, png: string } } = {}
	for _, size in ICO_SIZES do
		table.insert(icoEntries, { size = size, png = appPngs[size] })
	end
	outputs["assets/generated/umbilical.ico"] = encodeIco(icoEntries)

	local icnsEntries: { { code: string, png: string } } = {}
	for _, entry in ICNS_ENTRIES do
		table.insert(icnsEntries, { code = entry.code, png = appPngs[entry.size] })
	end
	outputs["assets/generated/umbilical.icns"] = encodeIcns(icnsEntries)

	local traySvg = fs.readFile("assets/tray.svg")
	for theme, hexColor in TRAY_COLORS do
		local coloredSvg = (string.gsub(traySvg, "#000000", hexColor))
		local coloredPath = `{scratchDir}/tray-{theme}.svg`
		fs.writeFile(coloredPath, coloredSvg)
		for _, size in TRAY_SIZES do
			outputs[`assets/generated/tray-{size}-{theme}.png`] =
				rasterize(resvg, coloredPath, `{scratchDir}/tray-{size}-{theme}.png`, size, size)
		end
	end

	outputs["assets/generated/tray-template.png"] =
		rasterize(resvg, "assets/tray.svg", `{scratchDir}/tray-template.png`, TEMPLATE_SIZE, TEMPLATE_SIZE)
	outputs["assets/generated/tray-template@2x.png"] = rasterize(
		resvg,
		"assets/tray.svg",
		`{scratchDir}/tray-template@2x.png`,
		TEMPLATE_SIZE * 2,
		TEMPLATE_SIZE * 2
	)

	if not CHECK_ONLY then
		writePreview(resvg, appPngs, outputs)
	end
end)

pcall(fs.removeDir, scratchDir)
if not okGen then
	fail(tostring(genErr))
end

local sortedPaths: { string } = {}
for relPath in outputs do
	table.insert(sortedPaths, relPath)
end
table.sort(sortedPaths)

if CHECK_ONLY then
	local mismatches: { string } = {}
	for _, relPath in sortedPaths do
		local expected = outputs[relPath]
		if not fs.isFile(relPath) then
			table.insert(mismatches, `{relPath} (missing)`)
		else
			local actual = fs.readFile(relPath)
			if actual ~= expected then
				table.insert(
					mismatches,
					`{relPath} (differs: committed {#actual}B vs generated {#expected}B)`
				)
			end
		end
	end
	if #mismatches > 0 then
		fail("committed icon files are out of date:\n  " .. table.concat(mismatches, "\n  "))
	end
	print(`icons: CHECK OK ({#sortedPaths} files match)`)
elseif PREVIEW_ONLY then
	print("icons: preview written to build/icons-preview.html and build/icons-preview.png")
else
	if not fs.isDir("assets/generated") then
		fs.writeDir("assets/generated")
	end
	for _, relPath in sortedPaths do
		fs.writeFile(relPath, outputs[relPath])
		print(string.format("icons: wrote %s (%d bytes)", relPath, #outputs[relPath]))
	end
	print("icons: preview written to build/icons-preview.html and build/icons-preview.png")
end
