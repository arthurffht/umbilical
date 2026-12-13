--!strict
-- The Umbilical panel in Studio (toolbar: Umbilical): sync status, server port, tree, and a feed of activity, sync
-- history and errors.
--
-- Roblox's UI styling does all the drawing. One StyleSheet holds the theme as tokens (attributes, rewritten when the
-- Studio theme changes) and the rules: hover and press states with transitions, and corners, strokes, paddings and
-- layouts as pseudo-instances. StyleQuery rules on Root adapt the layout to the panel's size: Tiny (a narrow sidebar),
-- Short (a strip: status and details only) and Wide (a bottom dock: details and feed side by side).
--
-- Lua builds the instances, sets texts, and switches state tags (`u-text-ok`, `u-selected`...). It never sets a styled
-- property: a property set on an instance wins over every style. Styled values read back unchanged through the
-- property; `GuiObject:GetStyled(name)` returns the value in use.

local TextService = game:GetService("TextService")

local UI = {}

export type State = "disabled" | "connecting" | "connected" | "busy" | "refused" | "paused"

export type HistoryEntry = {
	revision: number,
	kind: string,
	time: string,
	added: number,
	updated: number,
	removed: number,
	latencyMs: number,
	errors: number,
	paths: { string },
}

export type ErrorItem = {
	kind: "apply" | "rebuild" | "server",
	path: string?,
	message: string,
}

export type ViewModel = {
	version: string,
	state: State,
	detail: string,
	project: string,
	revision: number,
	instances: number,
	logsCount: number,
	lastSyncTime: string?,
	lastSyncLatencyMs: number?,
	port: number,
	portPinned: boolean,
	placeId: number,
	paused: boolean,
	pendingRevisions: number,
	serverError: string?,
	lastErrors: { string },
	errorItems: { ErrorItem },
	history: { HistoryEntry },
	activity: { { time: string, level: string, text: string } },
	-- A published place waiting for Sync once / Always (docs/engineering/pairing.md).
	awaiting: { project: string, reason: string?, canRemember: boolean }?,
	-- This place syncs without asking on this device.
	remembered: boolean,
}

export type Callbacks = {
	onPortChanged: (port: number) -> (),
	onUnpinPort: () -> (),
	onInvalidPort: (raw: string) -> (),
	onReconnect: () -> (),
	onTogglePause: () -> (),
	onSetSyncDisabled: (disabled: boolean) -> (),
	onSyncOnce: () -> (),
	onSyncAlways: () -> (),
	onForgetPlace: () -> (),
	onSelectInstance: (path: string) -> (),
	onClearActivity: () -> (),
}

export type Handle = {
	render: (vm: ViewModel) -> (),
	setOpen: (open: boolean) -> (),
	destroy: () -> (),
}

local ICON_DARK = "rbxasset://textures/Umbilical/icon-dark.png"
local ICON_LIGHT = "rbxasset://textures/Umbilical/icon-light.png"

local SANS = "rbxasset://fonts/families/BuilderSans.json"
local MONO = "rbxasset://fonts/families/BuilderMono.json"
-- Studio's own icon font (Foundation): glyphs are ligatures of kebab-case names. The asset is the same font from the
-- Creator Store, for a Studio whose packages moved; without either, the icons fall back to text.
local ICON_FONTS = {
	"rbxasset://LuaPackages/Packages/_Index/BuilderIcons/BuilderIcons/BuilderIcons.json",
	"rbxassetid://72005736572569",
}
local ICON_FALLBACK: { [string]: string } = {
	["pause-large"] = "❚❚",
	["play-large"] = "▶",
	["arrow-rotate-right"] = "↻",
	["trash-can"] = "✕",
	["pin"] = "•",
	["circle-check"] = "✓",
	["circle-x"] = "✕",
	["circle-i"] = "i",
	["triangle-exclamation"] = "!",
	["chain-link-slash"] = "○",
	["clock"] = "◷",
	["list-bulleted"] = "≡",
	["chevron-small-right"] = "▸",
	["chevron-small-down"] = "▾",
	["middle-dot"] = "·",
}

type Tone = "ok" | "info" | "warn" | "err" | "off" | "muted"

local STATE_TONE: { [State]: Tone } = {
	connected = "ok",
	busy = "info",
	paused = "warn",
	connecting = "warn",
	refused = "err",
	disabled = "off",
}

local STATUS_DARK = {
	ok = Color3.fromRGB(52, 211, 153),
	info = Color3.fromRGB(96, 165, 250),
	warn = Color3.fromRGB(251, 191, 36),
	err = Color3.fromRGB(248, 113, 113),
	off = Color3.fromRGB(148, 163, 184),
	accent = Color3.fromRGB(77, 148, 255),
}

local STATUS_LIGHT = {
	ok = Color3.fromRGB(16, 138, 86),
	info = Color3.fromRGB(37, 99, 235),
	warn = Color3.fromRGB(194, 110, 10),
	err = Color3.fromRGB(210, 48, 48),
	off = Color3.fromRGB(100, 116, 139),
	accent = Color3.fromRGB(0, 102, 221),
}

-- Design tokens from a Studio theme (the live one, or the one a test asks for with the widget's TestTheme attribute:
-- setting settings().Studio.Theme from a RunScript script crashes Studio, and would change your preference).
local function themeTokens(override: string?): ({ [string]: Color3 }, boolean)
	local studio = settings().Studio :: any
	local theme = studio.Theme
	if override then
		for _, candidate in studio:GetAvailableThemes() do
			if candidate.Name == override then
				theme = candidate
			end
		end
	end
	local bg: Color3 = theme:GetColor(Enum.StudioStyleGuideColor.MainBackground)
	local text: Color3 = theme:GetColor(Enum.StudioStyleGuideColor.MainText)
	local input: Color3 = theme:GetColor(Enum.StudioStyleGuideColor.InputFieldBackground)
	local dark = (bg.R * 0.299 + bg.G * 0.587 + bg.B * 0.114) < 0.5
	local s = if dark then STATUS_DARK else STATUS_LIGHT
	local white = Color3.new(1, 1, 1)
	local function soft(c: Color3, amount: number): Color3
		return c:Lerp(bg, if dark then amount else amount + 0.04)
	end
	return {
		Bg = bg,
		Surface = bg:Lerp(text, if dark then 0.035 else 0.03),
		Raised = bg:Lerp(text, if dark then 0.075 else 0.055),
		Hover = bg:Lerp(text, if dark then 0.12 else 0.09),
		Press = bg:Lerp(text, if dark then 0.17 else 0.13),
		Border = bg:Lerp(text, if dark then 0.14 else 0.15),
		Text = text,
		Muted = text:Lerp(bg, if dark then 0.36 else 0.4),
		Faint = text:Lerp(bg, if dark then 0.55 else 0.56),
		Input = input,
		Accent = s.accent,
		AccentHover = s.accent:Lerp(white, 0.14),
		AccentPress = s.accent:Lerp(Color3.new(0, 0, 0), 0.12),
		OnAccent = white,
		Ok = s.ok,
		Info = s.info,
		Warn = s.warn,
		Err = s.err,
		Off = s.off,
		ErrHover = s.err:Lerp(white, 0.12),
		OkSoft = soft(s.ok, 0.86),
		InfoSoft = soft(s.info, 0.86),
		WarnSoft = soft(s.warn, 0.86),
		ErrSoft = soft(s.err, 0.86),
		OffSoft = soft(s.off, 0.86),
		WarnSoftHover = soft(s.warn, 0.78),
		ErrSoftHover = soft(s.err, 0.78),
		Tooltip = text,
		TooltipText = bg,
	},
		dark
end

-- The style sheet ---------------------------------------------------------------------------------------------------

type Spec = {
	sel: string,
	props: { [string]: any },
	priority: number?,
	transitions: { [string]: TweenInfo }?,
	children: { Spec }?,
}

local FAST = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FADE = { BackgroundColor3 = FAST, BackgroundTransparency = FAST, TextColor3 = FAST }
local BG = { BackgroundColor3 = FAST }

local function px(n: number): UDim
	return UDim.new(0, n)
end

local function pad(top: number, right: number, bottom: number, left: number): { [string]: any }
	return {
		PaddingTop = px(top),
		PaddingRight = px(right),
		PaddingBottom = px(bottom),
		PaddingLeft = px(left),
	}
end

local function list(direction: Enum.FillDirection, gap: number, extra: { [string]: any }?): { [string]: any }
	local props: { [string]: any } = {
		FillDirection = direction,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = px(gap),
	}
	if direction == Enum.FillDirection.Horizontal then
		props.VerticalAlignment = Enum.VerticalAlignment.Center
	end
	if extra then
		for key, value in extra do
			props[key] = value
		end
	end
	return props
end

local H = Enum.FillDirection.Horizontal
local V = Enum.FillDirection.Vertical
local FILL = { FlexMode = Enum.UIFlexMode.Fill }
local ROUND = { CornerRadius = UDim.new(1, 0) }

-- Rule priorities: classes 0, the icon font 1, components 2, and `level` above them (variants 1, states 2, a variant's
-- state 3...); size queries 10 and up. Rules of equal priority must not set the same property of one instance.
local function r(
	sel: string,
	props: { [string]: any }?,
	level: number?,
	transitions: { [string]: TweenInfo }?
): Spec
	return { sel = sel, props = props or {}, priority = 2 + (level or 0), transitions = transitions }
end

local function base(
	sel: string,
	priority: number,
	props: { [string]: any },
	transitions: { [string]: TweenInfo }?
): Spec
	return { sel = sel, props = props, priority = priority, transitions = transitions }
end

local function query(name: string, priority: number, children: { Spec }): Spec
	for _, child in children do
		child.priority = priority
	end
	return { sel = "@" .. name, props = {}, priority = priority, children = children }
end

local function toneRules(): { Spec }
	local out: { Spec } = {}
	for _, tone in { "ok", "info", "warn", "err", "off" } do
		local token = "$" .. string.upper(string.sub(tone, 1, 1)) .. string.sub(tone, 2)
		table.insert(out, r(`.u-text-{tone}`, { TextColor3 = token }, 1))
		table.insert(out, r(`.u-fill-{tone}`, { BackgroundColor3 = token }, 1))
		table.insert(out, r(`.u-fill-{tone}::UIStroke`, { Color = token }, 1))
		table.insert(out, r(`#Diagnostics.u-callout-{tone}`, { BackgroundColor3 = token .. "Soft" }, 1))
		table.insert(out, r(`#Diagnostics.u-callout-{tone} >> #CalloutIcon`, { TextColor3 = token }, 1))
	end
	table.insert(out, r(".u-text-muted", { TextColor3 = "$Muted" }, 1))
	return out
end

local function sheetSpecs(): { Spec }
	local specs: { Spec } = {
		-- Classes
		base("Frame", 0, { BackgroundTransparency = 1, BorderSizePixel = 0 }),
		base("ScrollingFrame", 0, {
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			ScrollBarThickness = 4,
			ScrollBarImageColor3 = "$Faint",
			ScrollBarImageTransparency = 0.25,
			VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar,
		}),
		base("TextLabel", 0, {
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			FontFace = "$Sans",
			TextSize = 12,
			TextColor3 = "$Text",
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
		}),
		base("TextButton", 0, {
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			FontFace = "$Medium",
			TextSize = 12,
			TextColor3 = "$Text",
		}, FADE),
		base("TextBox", 0, {
			BorderSizePixel = 0,
			BackgroundColor3 = "$Input",
			FontFace = "$Mono",
			TextSize = 12,
			TextColor3 = "$Text",
			PlaceholderColor3 = "$Faint",
		}),
		base(".u-icon", 1, {
			FontFace = "$Icon",
			TextSize = 16,
			Size = UDim2.fromOffset(16, 16),
			TextXAlignment = Enum.TextXAlignment.Center,
			TextTruncate = Enum.TextTruncate.None,
		}),

		-- Frame of the panel
		r("#Root", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 0, BackgroundColor3 = "$Bg" }),
		r("#Main", { Size = UDim2.fromScale(1, 1) }),
		r("#Main::UIListLayout", list(V, 0)),
		r(
			".u-divider",
			{ Size = UDim2.new(1, 0, 0, 1), BackgroundTransparency = 0, BackgroundColor3 = "$Border" }
		),

		-- Header: status dot, project and status, icon buttons
		r(
			"#Header",
			{ Size = UDim2.new(1, 0, 0, 48), BackgroundTransparency = 0, BackgroundColor3 = "$Surface" }
		),
		r("#Header::UIListLayout", list(H, 10)),
		r("#Header::UIPadding", pad(0, 8, 0, 14)),
		r("#StatusDot", { Size = UDim2.fromOffset(9, 9), BackgroundTransparency = 0 }, nil, BG),
		r("#StatusDot::UICorner", ROUND),
		r("#StatusDot::UIStroke", { Thickness = 3, Transparency = 0.72 }),
		r("#Titles", { Size = UDim2.new(0, 0, 1, 0) }),
		r("#Titles::UIFlexItem", FILL),
		r("#Titles::UIListLayout", list(V, 1, { VerticalAlignment = Enum.VerticalAlignment.Center })),
		r("#ProjectTitle", { Size = UDim2.new(1, 0, 0, 18), FontFace = "$Bold", TextSize = 14 }),
		r("#StatusValue", { Size = UDim2.new(1, 0, 0, 15), TextColor3 = "$Muted" }, nil, FADE),
		r("#HeaderActions", { AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.new(0, 0, 1, 0) }),
		r("#HeaderActions::UIListLayout", list(H, 2)),
		r(".u-icon-btn", {
			Size = UDim2.fromOffset(28, 28),
			FontFace = "$Icon",
			TextSize = 16,
			TextColor3 = "$Muted",
			BackgroundColor3 = "$Hover",
		}, nil, FADE),
		r(".u-icon-btn::UICorner", { CornerRadius = px(6) }),
		r(".u-icon-btn.u-small", { Size = UDim2.fromOffset(24, 24), TextSize = 14 }, 1),
		r(".u-icon-btn:Hover", { BackgroundTransparency = 0, TextColor3 = "$Text" }, 2),
		r(
			".u-icon-btn:Press",
			{ BackgroundTransparency = 0, BackgroundColor3 = "$Press", TextColor3 = "$Text" },
			3
		),

		-- Callout: what needs attention, with its action
		r("#Diagnostics", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 0,
		}, nil, BG),
		-- No UIListLayout here: a wrapped label with AutomaticSize Y in a horizontal list whose width is a scale stays
		-- one line high (measured in Studio), so the parts are placed by hand and the message wraps under itself.
		-- fitCallout() sets #Message's width: what the icon and the action leave.
		r("#Diagnostics::UIPadding", pad(10, 10, 6, 14)),
		r("#CalloutIcon", { Position = UDim2.fromOffset(0, -1) }),
		r("#CalloutAction", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, -4) }),
		r("#Message", {
			Position = UDim2.fromOffset(24, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			TextWrapped = true,
			TextTruncate = Enum.TextTruncate.None,
			LineHeight = 1,
		}),

		-- Buttons
		r(".u-btn", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 24),
			BackgroundTransparency = 0,
			BackgroundColor3 = "$Raised",
		}, nil, FADE),
		r(".u-btn::UICorner", { CornerRadius = px(5) }),
		r(".u-btn::UIStroke", { Color = "$Border", ApplyStrokeMode = Enum.ApplyStrokeMode.Border }),
		r(".u-btn::UIPadding", pad(0, 10, 0, 10)),
		r(".u-btn.u-small", { Size = UDim2.fromOffset(0, 22), TextSize = 11 }, 1),
		r(".u-btn.u-primary", { BackgroundColor3 = "$Accent", TextColor3 = "$OnAccent" }, 1),
		r(".u-btn.u-primary::UIStroke", { Color = "$Accent" }, 1),
		r(".u-btn.u-danger", { BackgroundColor3 = "$Err", TextColor3 = "$OnAccent" }, 1),
		r(".u-btn.u-danger::UIStroke", { Color = "$Err" }, 1),
		r(".u-btn:Hover", { BackgroundColor3 = "$Hover" }, 2),
		r(".u-btn:Press", { BackgroundColor3 = "$Press" }, 3),
		r(".u-btn.u-primary:Hover", { BackgroundColor3 = "$AccentHover" }, 4),
		r(".u-btn.u-primary:Press", { BackgroundColor3 = "$AccentPress" }, 5),
		r(".u-btn.u-danger:Hover", { BackgroundColor3 = "$ErrHover" }, 4),
		r(".u-link", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.new(0, 0, 1, 0),
			TextColor3 = "$Muted",
			TextSize = 11,
		}),
		r(".u-link:Hover", { TextColor3 = "$Text" }, 2),

		-- Body: details beside or above the feed
		r("#Body", { Size = UDim2.new(1, 0, 0, 0) }),
		r("#Body::UIFlexItem", FILL),
		r("#Body::UIListLayout", list(V, 0, { VerticalAlignment = Enum.VerticalAlignment.Top })),
		r("#Side", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }),
		r("#Side::UIFlexItem", { FlexMode = Enum.UIFlexMode.Shrink }),
		r("#Side::UIListLayout", list(V, 0)),
		r("#Side::UIPadding", pad(6, 0, 6, 0)),
		r("#Details", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }),
		r("#Details::UIListLayout", list(V, 0)),
		r(".u-row", { Size = UDim2.new(1, 0, 0, 28) }),
		r(".u-row::UIListLayout", list(H, 8)),
		r(".u-row::UIPadding", pad(0, 10, 0, 14)),
		r(".u-key", { Size = UDim2.new(0, 64, 1, 0), TextColor3 = "$Muted" }),
		r(".u-value", { Size = UDim2.new(0, 0, 1, 0) }),
		r(".u-value::UIFlexItem", FILL),
		r("#PortValue::UIListLayout", list(H, 4)),
		r("#HostPrefix", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.new(0, 0, 1, 0),
			FontFace = "$Mono",
			TextColor3 = "$Faint",
			TextTruncate = Enum.TextTruncate.None,
		}),
		r("#PortInput", { Size = UDim2.fromOffset(60, 22), TextXAlignment = Enum.TextXAlignment.Left }),
		r("#PortInput::UICorner", { CornerRadius = px(4) }),
		r(
			"#PortInput::UIStroke",
			{ Color = "$Border", ApplyStrokeMode = Enum.ApplyStrokeMode.Border },
			nil,
			{
				Color = FAST,
			}
		),
		r("#PortInput::UIPadding", pad(0, 6, 0, 6)),
		r("#PortInput.u-focused::UIStroke", { Color = "$Accent" }, 1),
		r("#PortInput.u-invalid::UIStroke", { Color = "$Err" }, 1),
		r("#PortInput.u-locked", { BackgroundTransparency = 1, TextColor3 = "$Muted" }, 1),
		r("#PortInput.u-locked::UIStroke", { Transparency = 1 }, 1),
		r("#PortInput.u-locked::UIPadding", pad(0, 0, 0, 0), 1),
		r("#Pinned", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 20),
			BackgroundTransparency = 0,
			BackgroundColor3 = "$Raised",
		}),
		r("#Pinned::UICorner", ROUND),
		r("#Pinned::UIPadding", pad(0, 7, 0, 5)),
		r("#Pinned::UIListLayout", list(H, 3)),
		r("#PinIcon", { Size = UDim2.fromOffset(12, 12), TextSize = 12, TextColor3 = "$Muted" }),
		r("#PinText", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.new(0, 0, 1, 0),
			FontFace = "$Medium",
			TextSize = 11,
			TextColor3 = "$Muted",
			TextTruncate = Enum.TextTruncate.None,
		}),
		r(".u-hint-row", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }),
		r(".u-hint-row::UIPadding", pad(0, 10, 4, 86)),
		r(".u-hint", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			TextWrapped = true,
			TextTruncate = Enum.TextTruncate.None,
			TextSize = 11,
			TextColor3 = "$Muted",
		}),
		r(
			"#PaneDivider",
			{ Size = UDim2.new(1, 0, 0, 1), BackgroundTransparency = 0, BackgroundColor3 = "$Border" }
		),

		-- Feed: segmented tabs over one scrolling list
		r("#Feed", { Size = UDim2.new(1, 0, 0, 0), ClipsDescendants = true }),
		r("#Feed::UIFlexItem", FILL),
		r("#Feed::UIListLayout", list(V, 0)),
		r("#FeedHeader", { Size = UDim2.new(1, 0, 0, 38) }),
		r("#FeedHeader::UIListLayout", list(H, 6)),
		r("#FeedHeader::UIPadding", pad(0, 8, 0, 10)),
		r("#Segment", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 26),
			BackgroundTransparency = 0,
			BackgroundColor3 = "$Surface",
		}),
		r("#Segment::UICorner", { CornerRadius = px(7) }),
		r("#Segment::UIStroke", { Color = "$Border", Transparency = 0.3 }),
		r("#Segment::UIPadding", pad(2, 2, 2, 2)),
		r("#Segment::UIListLayout", list(H, 2)),
		r(".u-tab", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.new(0, 0, 1, 0),
			BackgroundColor3 = "$Raised",
		}, nil, FADE),
		r(".u-tab::UICorner", { CornerRadius = px(5) }),
		r(".u-tab::UIPadding", pad(0, 8, 0, 8)),
		r(".u-tab::UIListLayout", list(H, 5)),
		r(".u-tab.u-selected", { BackgroundTransparency = 0 }, 1),
		r(".u-tab.u-selected::UIShadow", {
			BlurRadius = px(3),
			Offset = UDim2.fromOffset(0, 1),
			Color = Color3.new(0, 0, 0),
			Transparency = 0.82,
		}, 1),
		r(".u-tab-label", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.new(0, 0, 1, 0),
			FontFace = "$Medium",
			TextColor3 = "$Muted",
			TextTruncate = Enum.TextTruncate.None,
		}, nil, FADE),
		r(
			".u-tab-icon",
			{ Size = UDim2.fromOffset(14, 14), TextSize = 14, TextColor3 = "$Muted", Visible = false }
		),
		r(".u-tab:Hover >> .u-tab-label", { TextColor3 = "$Text" }, 2),
		r(".u-tab:Hover >> .u-tab-icon", { TextColor3 = "$Text" }, 2),
		r(".u-tab.u-selected >> .u-tab-label", { TextColor3 = "$Text" }, 1),
		r(".u-tab.u-selected >> .u-tab-icon", { TextColor3 = "$Text" }, 1),
		r(".u-count", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 16),
			BackgroundTransparency = 0,
			BackgroundColor3 = "$Hover",
			FontFace = "$Medium",
			TextSize = 10,
			TextColor3 = "$Muted",
			TextXAlignment = Enum.TextXAlignment.Center,
			TextTruncate = Enum.TextTruncate.None,
		}),
		r(".u-count::UICorner", ROUND),
		r(".u-count::UIPadding", pad(0, 5, 0, 5)),
		r(".u-count.u-count-err", { BackgroundColor3 = "$Err", TextColor3 = "$OnAccent" }, 1),
		r("#FeedSpacer", { Size = UDim2.new(0, 0, 1, 0) }),
		r("#FeedSpacer::UIFlexItem", FILL),
		r("#ActivityScroll", { Size = UDim2.new(1, 0, 0, 0) }),
		r("#ActivityScroll::UIFlexItem", FILL),
		-- A ScrollingFrame's UIPadding moves its children but does not narrow them (a list at scale 1 overflowed by
		-- the padding and the scroll bar, measured in Studio): the lists pad themselves, 4 px more on the right for
		-- the scroll bar.
		r(".u-list", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }),
		r(".u-list::UIPadding", pad(0, 12, 8, 10)),
		r(".u-list::UIListLayout", list(V, 2)),
		r("#ErrorsList::UIListLayout", list(V, 6), 1),

		-- Activity rows
		r(".u-act-row", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }),
		-- Placed by hand, not by a horizontal UIListLayout, so long messages wrap (see #Diagnostics).
		r(".u-act-row::UIPadding", pad(2, 0, 2, 4)),
		r(".u-time", {
			Size = UDim2.fromOffset(50, 16),
			FontFace = "$Mono",
			TextSize = 11,
			TextColor3 = "$Faint",
			TextTruncate = Enum.TextTruncate.None,
		}),
		r(".u-act-icon", {
			Position = UDim2.fromOffset(56, 0),
			Size = UDim2.fromOffset(14, 16),
			TextSize = 14,
			TextColor3 = "$Faint",
		}),
		r(".u-act-msg", {
			Position = UDim2.fromOffset(76, 1),
			Size = UDim2.new(1, -76, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			TextWrapped = true,
			TextTruncate = Enum.TextTruncate.None,
			LineHeight = 1,
		}),

		-- History rows
		r(".u-hist-row", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }),
		r(".u-hist-row::UIListLayout", list(V, 0)),
		r(".u-hist-header", { Size = UDim2.new(1, 0, 0, 24), BackgroundColor3 = "$Hover" }),
		r(".u-hist-header::UICorner", { CornerRadius = px(5) }),
		r(".u-hist-header::UIListLayout", list(H, 6)),
		r(".u-hist-header::UIPadding", pad(0, 6, 0, 2)),
		r(".u-hist-header:Hover", { BackgroundTransparency = 0.4 }, 2),
		r(".u-chevron", { Size = UDim2.fromOffset(14, 14), TextSize = 14, TextColor3 = "$Faint" }),
		r(".u-rev", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.new(0, 0, 1, 0),
			FontFace = "$Mono",
			TextSize = 11,
			TextTruncate = Enum.TextTruncate.None,
		}),
		r(".u-changes", { Size = UDim2.new(0, 0, 1, 0), FontFace = "$Mono", TextSize = 11 }),
		r(".u-changes::UIFlexItem", FILL),
		r(".u-meta", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.new(0, 0, 1, 0),
			FontFace = "$Mono",
			TextSize = 11,
			TextColor3 = "$Faint",
			TextTruncate = Enum.TextTruncate.None,
		}),
		r(".u-paths", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			FontFace = "$Mono",
			TextSize = 11,
			TextColor3 = "$Muted",
			TextWrapped = true,
			TextTruncate = Enum.TextTruncate.None,
			TextYAlignment = Enum.TextYAlignment.Top,
			LineHeight = 1,
		}),
		r(".u-paths::UIPadding", pad(2, 4, 8, 22)),

		-- Error rows: click to select the instance
		r(".u-err-row", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 0,
			BackgroundColor3 = "$ErrSoft",
		}, nil, FADE),
		r(".u-err-row::UICorner", { CornerRadius = px(6) }),
		r(".u-err-row::UIPadding", pad(8, 10, 8, 10)),
		r(".u-err-row::UIListLayout", list(V, 3)),
		r(".u-err-row.u-warnish", { BackgroundColor3 = "$WarnSoft" }, 1),
		r(".u-err-row:Hover", { BackgroundColor3 = "$ErrSoftHover" }, 2),
		r(".u-err-row.u-warnish:Hover", { BackgroundColor3 = "$WarnSoftHover" }, 3),
		r(".u-err-msg", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			TextWrapped = true,
			TextTruncate = Enum.TextTruncate.None,
			LineHeight = 1,
		}),
		r(".u-err-hint", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			TextWrapped = true,
			TextTruncate = Enum.TextTruncate.None,
			FontFace = "$Mono",
			TextSize = 10,
			TextColor3 = "$Err",
		}),
		r(".u-err-row.u-warnish >> .u-err-hint", { TextColor3 = "$Warn" }, 1),

		-- Empty states
		r(".u-empty", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }),
		r(".u-empty::UIListLayout", list(V, 6, { HorizontalAlignment = Enum.HorizontalAlignment.Center })),
		r(".u-empty::UIPadding", pad(18, 12, 18, 12)),
		r(".u-empty-icon", { Size = UDim2.fromOffset(22, 22), TextSize = 22, TextColor3 = "$Faint" }),
		r(".u-empty-text", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			TextWrapped = true,
			TextTruncate = Enum.TextTruncate.None,
			TextXAlignment = Enum.TextXAlignment.Center,
			TextColor3 = "$Muted",
		}),

		-- Footer: version, and the quiet switch that turns sync off for this place
		r("#Footer", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }),
		r("#Footer::UIListLayout", list(V, 0)),
		r("#FooterMain", { Size = UDim2.new(1, 0, 0, 28) }),
		r("#FooterMain::UIListLayout", list(H, 6)),
		r("#FooterMain::UIPadding", pad(0, 10, 0, 14)),
		r("#Version", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.new(0, 0, 1, 0),
			FontFace = "$Mono",
			TextSize = 11,
			TextColor3 = "$Faint",
			TextTruncate = Enum.TextTruncate.None,
		}),
		r("#FooterSpacer", { Size = UDim2.new(0, 0, 1, 0) }),
		r("#FooterSpacer::UIFlexItem", FILL),
		r("#DisableConfirmRow", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 0,
			BackgroundColor3 = "$ErrSoft",
		}),
		r("#DisableConfirmRow::UIListLayout", list(H, 6, { Wraps = true })),
		r("#DisableConfirmRow::UIPadding", pad(6, 10, 6, 14)),
		r("#ConfirmLabel", {
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 22),
			TextTruncate = Enum.TextTruncate.None,
		}),

		-- Tooltip for icon buttons
		r("#Tooltip", {
			AutomaticSize = Enum.AutomaticSize.XY,
			BackgroundTransparency = 0,
			BackgroundColor3 = "$Tooltip",
			TextColor3 = "$TooltipText",
			FontFace = "$Medium",
			TextSize = 11,
			TextTruncate = Enum.TextTruncate.None,
			ZIndex = 20,
		}),
		r("#Tooltip::UICorner", { CornerRadius = px(4) }),
		r("#Tooltip::UIPadding", pad(4, 7, 4, 7)),
		r("#Tooltip::UIShadow", {
			BlurRadius = px(6),
			Offset = UDim2.fromOffset(0, 2),
			Color = Color3.new(0, 0, 0),
			Transparency = 0.7,
		}),

		-- Sizes. Tiny: a narrow sidebar. Short: a strip, status and details only. Wide: details beside the feed.
		query("Tiny", 10, {
			r(">> #Version", { Visible = false }),
			r(">> #HostPrefix", { Visible = false }),
			r(">> #PinText", { Visible = false }),
			r(">> .u-key", { Size = UDim2.new(0, 46, 1, 0), TextSize = 11 }),
			r(">> .u-hint-row::UIPadding", pad(0, 10, 4, 68)),
			r(">> .u-tab-label", { Visible = false }),
			r(">> .u-tab-icon", { Visible = true }),
			r(">> .u-tab::UIPadding", pad(0, 6, 0, 6)),
			r(">> .u-time", { Visible = false }),
			r(">> .u-act-icon", { Position = UDim2.fromOffset(0, 0) }),
			r(">> .u-act-msg", { Position = UDim2.fromOffset(20, 1), Size = UDim2.new(1, -20, 0, 0) }),
			r(">> .u-meta", { Visible = false }),
			r(">> #Header::UIPadding", pad(0, 6, 0, 12)),
		}),
		query("Short", 11, {
			r(">> #PaneDivider", { Visible = false }),
			r(">> #Feed", { Visible = false }),
			r(">> #Side::UIFlexItem", FILL),
			r(">> #Side", { AutomaticSize = Enum.AutomaticSize.None }),
		}),
		query("Wide", 12, {
			r(">> #Body::UIListLayout", list(H, 0, { VerticalAlignment = Enum.VerticalAlignment.Top })),
			r(">> #Side", { Size = UDim2.new(0, 280, 1, 0), AutomaticSize = Enum.AutomaticSize.None }),
			r(">> #Side::UIFlexItem", { FlexMode = Enum.UIFlexMode.None }),
			r(">> #PaneDivider", { Size = UDim2.new(0, 1, 1, 0) }),
			r(">> #Feed", { Size = UDim2.new(0, 0, 1, 0) }),
		}),
	}
	for _, spec in toneRules() do
		table.insert(specs, spec)
	end
	return specs
end

local function buildRules(parent: Instance, specs: { Spec })
	for _, spec in specs do
		local rule = Instance.new("StyleRule")
		rule.Selector = spec.sel
		if spec.priority then
			rule.Priority = spec.priority
		end
		rule:SetProperties(spec.props)
		if spec.transitions then
			for property, info in spec.transitions do
				rule:SetPropertyTransition(property, info)
			end
		end
		rule.Parent = parent
		if rule.SelectorError ~= "" then
			warn(`[Umbilical] style rule {spec.sel}: {rule.SelectorError}`)
		end
		if spec.children then
			buildRules(rule, spec.children)
		end
	end
end

-- Helpers ------------------------------------------------------------------------------------------------------------

-- An instance with its tags and the properties Lua owns (never a styled one).
local function make(
	className: string,
	name: string,
	parent: Instance,
	tags: string?,
	props: { [string]: any }?
): any
	local inst = Instance.new(className :: any)
	inst.Name = name
	if tags then
		for tag in string.gmatch(tags, "%S+") do
			inst:AddTag(tag)
		end
	end
	if props then
		for key, value in props do
			(inst :: any)[key] = value
		end
	end
	inst.Parent = parent
	return inst
end

-- Text of a TextLabel, TextButton or TextBox, set only when it changes.
local function setText(label: GuiObject, text: string)
	local object = label :: any
	if object.Text ~= text then
		object.Text = text
	end
end

local function setVisible(object: GuiObject, visible: boolean)
	if object.Visible ~= visible then
		object.Visible = visible
	end
end

local function setTag(object: Instance, tag: string, on: boolean)
	if object:HasTag(tag) ~= on then
		if on then
			object:AddTag(tag)
		else
			object:RemoveTag(tag)
		end
	end
end

-- One tag of a family at a time (`u-text-ok`, `u-text-err`...).
local function setTone(object: Instance, family: string, tone: Tone?)
	for _, candidate in { "ok", "info", "warn", "err", "off", "muted" } do
		setTag(object, `{family}-{candidate}`, candidate == tone)
	end
end

local function thousands(n: number): string
	local digits = tostring(math.floor(n))
	local grouped = string.reverse((string.gsub(string.reverse(digits), "(%d%d%d)", "%1,")))
	return if string.sub(grouped, 1, 1) == "," then string.sub(grouped, 2) else grouped
end

-- "3 ms", or "<1 ms" for an apply too quick to round to a millisecond.
local function milliseconds(ms: number): string
	return if ms < 0.5 then "<1 ms" else `{math.floor(ms + 0.5)} ms`
end

local function plural(n: number, word: string): string
	return `{thousands(n)} {word}{if n == 1 then "" else "s"}`
end

-- The panel ----------------------------------------------------------------------------------------------------------

function UI.create(pluginObject: Plugin, callbacks: Callbacks): Handle
	local tokens, dark = themeTokens()
	local toolbar = pluginObject:CreateToolbar("Umbilical")
	local button = toolbar:CreateButton(
		"Umbilical",
		"Open the Umbilical panel: sync status, server port, activity",
		if dark then ICON_DARK else ICON_LIGHT,
		"Umbilical"
	)
	button.ClickableWhenViewportHidden = true

	local widget = pluginObject:CreateDockWidgetPluginGuiAsync(
		"UmbilicalStatusV3",
		DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 320, 360, 180, 120)
	)
	widget.Title = "Umbilical"
	widget.Name = "Umbilical"

	local root = make("Frame", "Root", widget) :: Frame
	local sheet = make("StyleSheet", "UmbilicalStyle", root) :: StyleSheet
	sheet:SetAttribute("Sans", Font.new(SANS, Enum.FontWeight.Regular))
	sheet:SetAttribute("Medium", Font.new(SANS, Enum.FontWeight.Medium))
	sheet:SetAttribute("Bold", Font.new(SANS, Enum.FontWeight.SemiBold))
	sheet:SetAttribute("Mono", Font.new(MONO, Enum.FontWeight.Regular))
	sheet:SetAttribute("Icon", Font.new(ICON_FONTS[1], Enum.FontWeight.Regular))
	for name, color in tokens do
		sheet:SetAttribute(name, color)
	end
	buildRules(sheet, sheetSpecs())
	local link = make("StyleLink", "Style", root) :: StyleLink
	link.StyleSheet = sheet
	local function sizeQuery(name: string, conditions: { [string]: any })
		local q = make("StyleQuery", name, root) :: StyleQuery
		q:SetConditions(conditions)
	end
	sizeQuery("Tiny", { MaxSize = Vector2.new(250, math.huge) })
	sizeQuery("Short", { MaxSize = Vector2.new(520, 300) })
	sizeQuery("Wide", { MinSize = Vector2.new(520, 0) })

	local main = make("Frame", "Main", root) :: Frame

	-- Icons: the glyph names, or text when the icon font is missing.
	local iconFontOk = true
	local iconNames: { [Instance]: string } = setmetatable({}, { __mode = "k" }) :: any
	local function setIcon(label: TextLabel | TextButton, name: string)
		iconNames[label] = name
		setText(label, if iconFontOk then name else ICON_FALLBACK[name] or "•")
	end
	local function icon(
		name: string,
		parent: Instance,
		objectName: string,
		tags: string?,
		order: number?
	): TextLabel
		local label =
			make("TextLabel", objectName, parent, "u-icon " .. (tags or ""), { LayoutOrder = order or 0 })
		setIcon(label, name)
		return label
	end
	task.spawn(function()
		for _, family in ICON_FONTS do
			local params = Instance.new("GetTextBoundsParams")
			params.Text = "pause-large"
			params.Font = Font.new(family)
			params.Size = 16
			params.Width = 1000
			local ok, bounds = pcall(TextService.GetTextBoundsAsync, TextService, params)
			if ok and bounds.X > 0 and bounds.X <= 32 then
				sheet:SetAttribute("Icon", Font.new(family, Enum.FontWeight.Regular))
				return
			end
		end
		iconFontOk = false
		sheet:SetAttribute("Icon", Font.new(SANS, Enum.FontWeight.Bold))
		for label, name in iconNames do
			setIcon(label :: any, name)
		end
	end)

	local connections: { RBXScriptConnection } = {}
	local function track(connection: RBXScriptConnection)
		table.insert(connections, connection)
	end

	-- Tooltip (icon buttons have no text of their own)
	local tooltip = make("TextLabel", "Tooltip", root, nil, { Visible = false, Text = "" }) :: TextLabel
	local tipToken = 0
	local function hideTip()
		tipToken += 1
		setVisible(tooltip, false)
	end
	local function attachTip(target: GuiObject, getText: () -> string)
		track(target.MouseEnter:Connect(function()
			tipToken += 1
			local token = tipToken
			task.delay(0.45, function()
				if token ~= tipToken or not target.Visible then
					return
				end
				local text = getText()
				if text == "" then
					return
				end
				tooltip.Text = text
				local width = tooltip.TextBounds.X + 14
				local origin = root.AbsolutePosition
				local area = root.AbsoluteSize
				local at = target.AbsolutePosition - origin
				local size = target.AbsoluteSize
				local x = math.clamp(at.X + size.X / 2 - width / 2, 4, math.max(4, area.X - width - 4))
				local y = at.Y + size.Y + 4
				if y + 26 > area.Y then
					y = at.Y - 26
				end
				tooltip.Position = UDim2.fromOffset(math.floor(x), math.floor(y))
				tooltip.Visible = true
			end)
		end))
		track(target.MouseLeave:Connect(hideTip))
	end

	-- A click, or the TestClick attribute that tests/studio/runner.luau sets.
	local function onClick(target: GuiButton, handler: () -> ())
		track(target.MouseButton1Click:Connect(function()
			hideTip()
			handler()
		end))
		track(target:GetAttributeChangedSignal("TestClick"):Connect(function()
			if target:GetAttribute("TestClick") ~= nil then
				target:SetAttribute("TestClick", nil)
				handler()
			end
		end))
	end

	local function iconButton(
		parent: Instance,
		name: string,
		glyph: string,
		order: number,
		small: boolean?
	): TextButton
		local btn = make(
			"TextButton",
			name,
			parent,
			"u-icon-btn" .. (if small then " u-small" else ""),
			{ LayoutOrder = order }
		) :: TextButton
		setIcon(btn, glyph)
		attachTip(btn, function()
			local label = btn:GetAttribute("Tip")
			return if type(label) == "string" then label else ""
		end)
		return btn
	end

	local function textButton(
		parent: Instance,
		name: string,
		text: string,
		tags: string,
		order: number
	): TextButton
		return make("TextButton", name, parent, tags, { Text = text, LayoutOrder = order }) :: TextButton
	end

	-- 1. Header ------------------------------------------------------------------------------------------------------
	local header = make("Frame", "Header", main, nil, { LayoutOrder = 1 }) :: Frame
	local statusDot = make("Frame", "StatusDot", header, "u-fill-off", { LayoutOrder = 1 }) :: Frame
	local titles = make("Frame", "Titles", header, nil, { LayoutOrder = 2 }) :: Frame
	local projectTitle =
		make("TextLabel", "ProjectTitle", titles, nil, { LayoutOrder = 1, Text = "Umbilical" }) :: TextLabel
	local statusValue =
		make("TextLabel", "StatusValue", titles, nil, { LayoutOrder = 2, Text = "Starting" }) :: TextLabel
	local headerActions = make("Frame", "HeaderActions", header, nil, { LayoutOrder = 3 }) :: Frame
	local pauseBtn = iconButton(headerActions, "PauseBtn", "pause-large", 1)
	local reconnectBtn = iconButton(headerActions, "Reconnect", "arrow-rotate-right", 2)
	reconnectBtn:SetAttribute("Tip", "Reconnect")
	reconnectBtn:SetAttribute("Label", "Reconnect")
	make("Frame", "HeaderLine", main, "u-divider", { LayoutOrder = 2 })

	-- 2. Callout -----------------------------------------------------------------------------------------------------
	local banner = make("Frame", "Diagnostics", main, nil, { LayoutOrder = 3, Visible = false }) :: Frame
	local calloutIcon = icon("circle-i", banner, "CalloutIcon", nil, 1)
	local bannerText = make("TextLabel", "Message", banner, nil, { LayoutOrder = 2, Text = "" }) :: TextLabel
	local calloutAction = textButton(banner, "CalloutAction", "", "u-btn u-small u-primary", 3)
	local calloutSecondary = textButton(banner, "CalloutSecondary", "", "u-btn u-small", 4)
	local function fitCallout()
		-- The icon (16) and each action, each followed by the 8 px gap.
		local reserved = 24
			+ (if calloutAction.Visible then calloutAction.AbsoluteSize.X + 8 else 0)
			+ (if calloutSecondary.Visible then calloutSecondary.AbsoluteSize.X + 8 else 0)
		bannerText.Size = UDim2.new(1, -reserved, 0, 0)
	end
	fitCallout()
	local bannerLine =
		make("Frame", "CalloutLine", main, "u-divider", { LayoutOrder = 4, Visible = false }) :: Frame

	-- 3. Body: details, divider, feed ----------------------------------------------------------------------------------
	local body = make("Frame", "Body", main, nil, { LayoutOrder = 5 }) :: Frame
	local side = make("ScrollingFrame", "Side", body, nil, { LayoutOrder = 1 }) :: ScrollingFrame
	local details = make("Frame", "Details", side, nil, { LayoutOrder = 1 }) :: Frame

	local function row(name: string, key: string, order: number): Frame
		local frame = make("Frame", name, details, "u-row", { LayoutOrder = order }) :: Frame
		make("TextLabel", "Key", frame, "u-key", { LayoutOrder = 1, Text = key })
		return frame
	end

	local portRow = row("PortRow", "Server", 1)
	local portValue = make("Frame", "PortValue", portRow, "u-value", { LayoutOrder = 2 }) :: Frame
	make("TextLabel", "HostPrefix", portValue, nil, { LayoutOrder = 1, Text = "127.0.0.1:" })
	local portBox = make("TextBox", "PortInput", portValue, nil, {
		LayoutOrder = 2,
		Text = "34873",
		PlaceholderText = "34873",
		ClearTextOnFocus = false,
	}) :: TextBox
	local pinnedChip = make("Frame", "Pinned", portValue, nil, { LayoutOrder = 3, Visible = false }) :: Frame
	icon("pin", pinnedChip, "PinIcon", nil, 1)
	make("TextLabel", "PinText", pinnedChip, nil, { LayoutOrder = 2, Text = "Pinned" })
	local unpinBtn = textButton(portValue, "Unpin", "Unpin", "u-link", 4)
	unpinBtn.Visible = false

	local pinHintRow =
		make("Frame", "PinHintRow", details, "u-hint-row", { LayoutOrder = 2, Visible = false }) :: Frame
	make("TextLabel", "PinHint", pinHintRow, "u-hint", {
		Text = "Pinned by Workspace.UmbilicalPort: this place always syncs from that port. Unpin to choose another.",
	})
	local portErrorRow =
		make("Frame", "PortErrorRow", details, "u-hint-row", { LayoutOrder = 3, Visible = false }) :: Frame
	make("TextLabel", "PortErrorLabel", portErrorRow, "u-hint u-text-err", {
		Text = "Enter a port between 1024 and 65535.",
	})

	local treeRow = row("TreeRow", "Tree", 4)
	local telemetryValue =
		make("TextLabel", "TelemetryValue", treeRow, "u-value", { LayoutOrder = 2, Text = "" }) :: TextLabel
	local syncRow = row("SyncRow", "Last sync", 5)
	local lastSyncValue =
		make("TextLabel", "LastSyncValue", syncRow, "u-value", { LayoutOrder = 2, Text = "" }) :: TextLabel

	make("Frame", "PaneDivider", body, nil, { LayoutOrder = 2 })

	local feed = make("Frame", "Feed", body, nil, { LayoutOrder = 3 }) :: Frame
	local feedHeader = make("Frame", "FeedHeader", feed, nil, { LayoutOrder = 1 }) :: Frame
	local segment = make("Frame", "Segment", feedHeader, nil, { LayoutOrder = 1 }) :: Frame

	type Tab = "activity" | "history" | "errors"
	type TabParts = { key: Tab, button: TextButton, count: TextLabel }
	local function tab(key: Tab, name: string, label: string, glyph: string, order: number): TabParts
		local btn =
			make("TextButton", name, segment, "u-tab", { LayoutOrder = order, Text = "" }) :: TextButton
		icon(glyph, btn, "Icon", "u-tab-icon", 1)
		make("TextLabel", "Label", btn, "u-tab-label", { LayoutOrder = 2, Text = label })
		local count = make(
			"TextLabel",
			"Count",
			btn,
			"u-count",
			{ LayoutOrder = 3, Text = "0", Visible = false }
		) :: TextLabel
		return { key = key, button = btn, count = count }
	end
	local tabs: { TabParts } = {
		tab("activity", "TabActivity", "Activity", "list-bulleted", 1),
		tab("history", "TabHistory", "History", "clock", 2),
		tab("errors", "TabErrors", "Errors", "triangle-exclamation", 3),
	}
	make("Frame", "FeedSpacer", feedHeader, nil, { LayoutOrder = 2 })
	local clearBtn = iconButton(feedHeader, "Clear", "trash-can", 3, true)
	clearBtn:SetAttribute("Tip", "Clear activity")
	clearBtn.Visible = false

	local activityScroll =
		make("ScrollingFrame", "ActivityScroll", feed, nil, { LayoutOrder = 2 }) :: ScrollingFrame
	local activityList = make("Frame", "ActivityList", activityScroll, "u-list") :: Frame
	local historyList = make("Frame", "HistoryList", activityScroll, "u-list", { Visible = false }) :: Frame
	local errorsList = make("Frame", "ErrorsList", activityScroll, "u-list", { Visible = false }) :: Frame

	type Empty = { frame: Frame, glyph: TextLabel, text: TextLabel }
	local function empty(parent: Frame, name: string, glyph: string, text: string): Empty
		local frame = make("Frame", name, parent, "u-empty", { LayoutOrder = 0 }) :: Frame
		local glyphLabel = icon(glyph, frame, "Icon", "u-empty-icon", 1)
		local label =
			make("TextLabel", "Text", frame, "u-empty-text", { LayoutOrder = 2, Text = text }) :: TextLabel
		return { frame = frame, glyph = glyphLabel, text = label }
	end
	local activityEmpty = empty(activityList, "ActivityEmpty", "list-bulleted", "No activity yet.")
	local historyEmpty =
		empty(historyList, "HistoryEmpty", "clock", "No syncs yet. Each revision shows up here.")
	local errorsEmpty =
		empty(errorsList, "ErrorsEmpty", "circle-check", "No errors. Studio matches your files.")
	setTone(errorsEmpty.glyph, "u-text", "ok")

	-- 4. Footer ------------------------------------------------------------------------------------------------------
	make("Frame", "FooterLine", main, "u-divider", { LayoutOrder = 6 })
	local footer = make("Frame", "Footer", main, nil, { LayoutOrder = 7 }) :: Frame
	local footerMain = make("Frame", "FooterMain", footer, nil, { LayoutOrder = 1 }) :: Frame
	local versionBadge =
		make("TextLabel", "Version", footerMain, nil, { LayoutOrder = 1, Text = "" }) :: TextLabel
	make("Frame", "FooterSpacer", footerMain, nil, { LayoutOrder = 2 })
	local forgetBtn = textButton(footerMain, "ForgetBtn", "Forget place", "u-link", 3)
	forgetBtn:SetAttribute("Tip", "Ask again before syncing this published place")
	local disableBtn = textButton(footerMain, "DisableBtn", "Disable sync", "u-link", 4)
	local disableConfirmRow =
		make("Frame", "DisableConfirmRow", footer, nil, { LayoutOrder = 2, Visible = false }) :: Frame
	make(
		"TextLabel",
		"ConfirmLabel",
		disableConfirmRow,
		nil,
		{ LayoutOrder = 1, Text = "Turn sync off for this place?" }
	)
	local confirmDisableBtn =
		textButton(disableConfirmRow, "ConfirmDisable", "Turn off", "u-btn u-small u-danger", 2)
	local cancelDisableBtn = textButton(disableConfirmRow, "CancelDisable", "Cancel", "u-btn u-small", 3)

	-- State ------------------------------------------------------------------------------------------------------------
	local portFocused = false
	local currentPort = 34873
	local currentPinned = false
	local confirmingDisable = false
	local activeTab: Tab = "activity"
	local expandedHistory: { [string]: boolean } = {}
	local lastVm: ViewModel? = nil
	local calloutHandler: (() -> ())? = nil
	local calloutSecondaryHandler: (() -> ())? = nil

	type ActivityRow = { frame: Frame, time: TextLabel, glyph: TextLabel, message: TextLabel }
	type HistoryRow = {
		frame: Frame,
		header: TextButton,
		chevron: TextLabel,
		rev: TextLabel,
		changes: TextLabel,
		meta: TextLabel,
		paths: TextLabel,
		key: string,
	}
	type ErrorRow = { button: TextButton, message: TextLabel, hint: TextLabel, path: string? }
	local activityRows: { ActivityRow } = {}
	local historyRows: { HistoryRow } = {}
	local errorRows: { ErrorRow } = {}

	local scheduled = false
	local draw: (vm: ViewModel) -> ()
	local function schedule()
		if scheduled then
			return
		end
		scheduled = true
		task.defer(function()
			scheduled = false
			if lastVm then
				draw(lastVm)
			end
		end)
	end

	-- Lists (only the visible one is drawn) -----------------------------------------------------------------------------
	local function drawActivity(vm: ViewModel)
		local count = #vm.activity
		setVisible(activityEmpty.frame, count == 0)
		if count == 0 then
			setText(
				activityEmpty.text,
				if vm.state == "connecting"
					then `Waiting for umbilical serve on port {vm.port}.`
					elseif vm.state == "disabled" then "Sync is off for this place."
					else "No activity yet."
			)
		end
		for i = 1, count do
			local item = activityRows[i]
			if not item then
				local frame = make("Frame", "ActivityRow", activityList, "u-act-row") :: Frame
				item = {
					frame = frame,
					time = make("TextLabel", "Time", frame, "u-time", { LayoutOrder = 1, Text = "" }),
					glyph = icon("middle-dot", frame, "Icon", "u-act-icon", 2),
					message = make(
						"TextLabel",
						"Message",
						frame,
						"u-act-msg",
						{ LayoutOrder = 3, Text = "" }
					),
				}
				activityRows[i] = item
			end
			local entry = vm.activity[count - i + 1]
			item.frame.LayoutOrder = i
			setVisible(item.frame, true)
			setText(item.time, entry.time)
			setText(item.message, entry.text)
			local glyph, tone: Tone? = "middle-dot", nil
			if entry.level == "error" then
				glyph, tone = "circle-x", "err"
			elseif entry.level == "warn" then
				glyph, tone = "triangle-exclamation", "warn"
			elseif entry.level == "ok" then
				glyph, tone = "circle-check", "ok"
			end
			setIcon(item.glyph, glyph)
			setTone(item.glyph, "u-text", tone)
			setTone(item.message, "u-text", if entry.level == "error" then "err" else nil)
		end
		for i = count + 1, #activityRows do
			setVisible(activityRows[i].frame, false)
		end
	end

	local function drawHistory(vm: ViewModel)
		local count = #vm.history
		setVisible(historyEmpty.frame, count == 0)
		local ok, info, err = tokens.Ok:ToHex(), tokens.Info:ToHex(), tokens.Err:ToHex()
		for i = 1, count do
			local item = historyRows[i]
			if not item then
				local frame = make("Frame", "HistoryRow", historyList, "u-hist-row") :: Frame
				local headerBtn = make(
					"TextButton",
					"HistoryHeader",
					frame,
					"u-hist-header",
					{ LayoutOrder = 1, Text = "" }
				) :: TextButton
				local created: HistoryRow = {
					frame = frame,
					header = headerBtn,
					chevron = icon("chevron-small-right", headerBtn, "Chevron", "u-chevron", 1),
					rev = make("TextLabel", "Revision", headerBtn, "u-rev", { LayoutOrder = 2, Text = "" }),
					changes = make("TextLabel", "Changes", headerBtn, "u-changes", {
						LayoutOrder = 3,
						Text = "",
						RichText = true,
					}),
					meta = make("TextLabel", "Meta", headerBtn, "u-meta", { LayoutOrder = 4, Text = "" }),
					paths = make("TextLabel", "HistoryPaths", frame, "u-paths", {
						LayoutOrder = 2,
						Text = "",
						Visible = false,
					}),
					key = "",
				}
				onClick(headerBtn, function()
					if created.key ~= "" then
						expandedHistory[created.key] = not expandedHistory[created.key]
						if lastVm then
							drawHistory(lastVm)
						end
					end
				end)
				item = created
				historyRows[i] = created
			end
			local entry = vm.history[count - i + 1]
			local key = `{entry.revision}:{entry.time}`
			item.key = key
			item.frame.LayoutOrder = i
			setVisible(item.frame, true)
			local expanded = expandedHistory[key] == true
			setIcon(item.chevron, if expanded then "chevron-small-down" else "chevron-small-right")
			setText(item.rev, `r{entry.revision}`)
			setTone(item.rev, "u-text", if entry.errors > 0 then "err" else nil)
			local parts: { string } = {}
			if entry.kind == "Sync" then
				-- A full sync counts the whole tree.
				table.insert(parts, `full · {plural(entry.added, "instance")}`)
			elseif entry.added > 0 then
				table.insert(parts, `<font color="#{ok}">+{entry.added}</font>`)
			end
			if entry.updated > 0 then
				table.insert(parts, `<font color="#{info}">~{entry.updated}</font>`)
			end
			if entry.removed > 0 then
				table.insert(parts, `<font color="#{err}">-{entry.removed}</font>`)
			end
			if entry.errors > 0 then
				table.insert(parts, `<font color="#{err}">{entry.errors} failed</font>`)
			end
			setText(item.changes, if #parts > 0 then table.concat(parts, "  ") else "no changes")
			setText(item.meta, `{entry.time} · {milliseconds(entry.latencyMs)}`)
			setVisible(item.paths, expanded)
			if expanded then
				setText(
					item.paths,
					if #entry.paths > 0
						then table.concat(entry.paths, "\n")
						else "(no instance paths recorded)"
				)
			end
		end
		for i = count + 1, #historyRows do
			setVisible(historyRows[i].frame, false)
		end
	end

	local function drawErrors(vm: ViewModel)
		local count = #vm.errorItems
		setVisible(errorsEmpty.frame, count == 0)
		for i = 1, count do
			local item = errorRows[i]
			if not item then
				local btn =
					make("TextButton", "ErrorRow", errorsList, "u-err-row", { Text = "" }) :: TextButton
				local created: ErrorRow = {
					button = btn,
					message = make("TextLabel", "ErrorMsg", btn, "u-err-msg", { LayoutOrder = 1, Text = "" }),
					hint = make("TextLabel", "ErrorHint", btn, "u-err-hint", { LayoutOrder = 2, Text = "" }),
					path = nil,
				}
				onClick(btn, function()
					if created.path then
						callbacks.onSelectInstance(created.path)
					end
				end)
				item = created
				errorRows[i] = created
			end
			local entry = vm.errorItems[i]
			item.path = entry.path
			item.button.LayoutOrder = i
			setVisible(item.button, true)
			setTag(item.button, "u-warnish", entry.kind == "rebuild")
			setText(item.message, entry.message)
			setVisible(item.hint, entry.path ~= nil)
			if entry.path then
				-- The message names the full path; the hint names the instance.
				setText(item.hint, `Click to select {string.match(entry.path, "[^.]+$") or entry.path}`)
			end
		end
		for i = count + 1, #errorRows do
			setVisible(errorRows[i].button, false)
		end
	end

	local function drawTabs(vm: ViewModel)
		for _, parts in tabs do
			local key = parts.key
			setTag(parts.button, "u-selected", key == activeTab)
		end
		for _, parts in tabs do
			local key = parts.key
			local n = if key == "activity"
				then #vm.activity
				elseif key == "history" then #vm.history
				else #vm.errorItems
			setVisible(parts.count, n > 0)
			setText(parts.count, if n > 99 then "99+" else tostring(n))
			setTag(parts.count, "u-count-err", key == "errors" and n > 0)
		end
		setVisible(activityList, activeTab == "activity")
		setVisible(historyList, activeTab == "history")
		setVisible(errorsList, activeTab == "errors")
		setVisible(clearBtn, activeTab == "activity" and #vm.activity > 0)
		if activeTab == "activity" then
			drawActivity(vm)
		elseif activeTab == "history" then
			drawHistory(vm)
		else
			drawErrors(vm)
		end
	end

	local function selectTab(key: Tab)
		if activeTab ~= key then
			activeTab = key
			activityScroll.CanvasPosition = Vector2.zero
		end
		if lastVm then
			drawTabs(lastVm)
		end
	end

	-- Status -----------------------------------------------------------------------------------------------------------
	type Callout = {
		tone: Tone,
		glyph: string,
		text: string,
		action: string?,
		run: (() -> ())?,
		secondary: string?,
		runSecondary: (() -> ())?,
	}

	local function callout(vm: ViewModel): Callout?
		local awaiting = vm.awaiting
		if awaiting then
			local why = if awaiting.reason then awaiting.reason .. " " else ""
			return {
				tone = "warn",
				glyph = "triangle-exclamation",
				text = `{why}Sync {awaiting.project} into this published place (PlaceId {vm.placeId})? Your files win over edits made in Studio.`,
				action = "Sync once",
				run = callbacks.onSyncOnce,
				secondary = if awaiting.canRemember then "Always for this place" else nil,
				runSecondary = if awaiting.canRemember then callbacks.onSyncAlways else nil,
			}
		elseif vm.state == "disabled" then
			return {
				tone = "off",
				glyph = "chain-link-slash",
				text = if vm.placeId ~= 0
					then "Sync is off for this session."
					else "Sync is off for this place.",
				action = "Enable sync",
				run = function()
					confirmingDisable = false
					callbacks.onSetSyncDisabled(false)
				end,
			}
		elseif vm.state == "paused" then
			return {
				tone = "warn",
				glyph = "pause-large",
				text = if vm.pendingRevisions > 0
					then `{plural(vm.pendingRevisions, "revision")} waiting. Resume applies them with a full sync.`
					else "Sync paused. Changes in your files wait until you resume.",
				action = "Resume",
				run = callbacks.onTogglePause,
			}
		elseif vm.state == "refused" then
			return {
				tone = "err",
				glyph = "circle-x",
				text = `Refused by the server: {vm.detail}. Check servePlaceIds and blockedPlaceIds, or use another port.`,
			}
		elseif vm.serverError then
			return {
				tone = "err",
				glyph = "circle-x",
				text = `Project error: {vm.serverError}. Fix the project file and save: sync resumes by itself.`,
				action = "Details",
				run = function()
					selectTab("errors")
				end,
			}
		elseif #vm.lastErrors > 0 then
			return {
				tone = "err",
				glyph = "triangle-exclamation",
				text = `{plural(#vm.lastErrors, "change")} failed to apply.`,
				action = "Details",
				run = function()
					selectTab("errors")
				end,
			}
		elseif vm.state == "connecting" and vm.detail ~= "" and string.sub(vm.detail, 1, 5) ~= "ws://" then
			return {
				tone = "warn",
				glyph = "triangle-exclamation",
				text = `No server on 127.0.0.1:{vm.port} ({vm.detail}). Run umbilical serve, or change the port.`,
				action = "Retry",
				run = callbacks.onReconnect,
			}
		end
		return nil
	end

	draw = function(vm: ViewModel)
		local hasErrors = #vm.errorItems > 0
		local live = vm.state == "connected" or vm.state == "busy"
		local tone: Tone = if hasErrors and live then "err" else STATE_TONE[vm.state] or "warn"

		-- Header
		setTone(statusDot, "u-fill", tone)
		setText(
			projectTitle,
			if (live or vm.state == "paused") and vm.project ~= "" then vm.project else "Umbilical"
		)
		local status: string
		if vm.awaiting then
			status = "Waiting for you"
		elseif hasErrors and live then
			status = if vm.revision > 0 then `Sync error · r{vm.revision}` else "Sync error"
		elseif vm.state == "connected" then
			status = if vm.revision > 0 then `In sync · r{vm.revision}` else "In sync"
		elseif vm.state == "busy" then
			status = if vm.detail ~= "" then vm.detail else "Applying changes"
		elseif vm.state == "paused" then
			status = if vm.pendingRevisions > 0 then `Paused · {vm.pendingRevisions} pending` else "Paused"
		elseif vm.state == "connecting" then
			status = `Waiting for server · :{vm.port}`
		elseif vm.state == "refused" then
			status = "Refused by server"
		else
			status = "Sync off"
		end
		setText(statusValue, status)
		setTone(statusValue, "u-text", if tone == "ok" then nil else tone)

		setVisible(pauseBtn, vm.state ~= "disabled")
		setIcon(pauseBtn, if vm.paused then "play-large" else "pause-large")
		pauseBtn:SetAttribute("Label", if vm.paused then "Resume" else "Pause")
		pauseBtn:SetAttribute("Tip", if vm.paused then "Resume sync" else "Pause sync")
		setVisible(reconnectBtn, vm.state ~= "disabled")

		-- Callout
		local note = callout(vm)
		setVisible(banner, note ~= nil)
		setVisible(bannerLine, note ~= nil)
		calloutHandler = if note then note.run else nil
		calloutSecondaryHandler = if note then note.runSecondary else nil
		if note then
			setText(bannerText, note.text)
			setIcon(calloutIcon, note.glyph)
			setTone(banner, "u-callout", note.tone)
			setVisible(calloutAction, note.action ~= nil)
			setText(calloutAction, note.action or "")
		end
		setVisible(calloutSecondary, note ~= nil and note.secondary ~= nil)
		setText(calloutSecondary, if note then note.secondary or "" else "")

		-- Details
		if not portFocused then
			setText(portBox, tostring(vm.port))
		end
		portBox.TextEditable = not vm.portPinned
		setTag(portBox, "u-locked", vm.portPinned)
		setVisible(pinnedChip, vm.portPinned)
		setVisible(unpinBtn, vm.portPinned)
		setVisible(pinHintRow, vm.portPinned)
		if vm.instances > 0 then
			setText(telemetryValue, `{plural(vm.instances, "instance")} · {plural(vm.logsCount, "log")}`)
		elseif vm.logsCount > 0 then
			setText(telemetryValue, `{plural(vm.logsCount, "log")} streamed`)
		elseif vm.placeId ~= 0 then
			setText(telemetryValue, `PlaceId {vm.placeId} (published)`)
		else
			setText(telemetryValue, "Waiting for the first sync")
		end
		setTone(telemetryValue, "u-text", if vm.instances > 0 then nil else "muted")
		if vm.lastSyncTime then
			local latency = vm.lastSyncLatencyMs
			setText(
				lastSyncValue,
				if latency then `{vm.lastSyncTime} · {milliseconds(latency)}` else vm.lastSyncTime
			)
		else
			setText(lastSyncValue, "Not yet")
		end
		setTone(lastSyncValue, "u-text", if vm.lastSyncTime then nil else "muted")

		-- Footer
		setText(versionBadge, "Umbilical v" .. vm.version)
		if vm.state == "disabled" then
			confirmingDisable = false
		end
		setVisible(disableBtn, vm.state ~= "disabled")
		setVisible(forgetBtn, vm.remembered)
		setVisible(footerMain, not confirmingDisable)
		setVisible(disableConfirmRow, confirmingDisable)

		drawTabs(vm)
	end

	-- Input ------------------------------------------------------------------------------------------------------------
	local function parsePortText(raw: string): number?
		local trimmed = string.match(raw, "^%s*(.-)%s*$") or ""
		local digits = string.match(trimmed, "^127%.0%.0%.1%s*:%s*(%d+)$")
			or string.match(trimmed, "^:(%d+)$")
			or trimmed
		local parsed = tonumber(digits)
		if parsed and parsed >= 1024 and parsed <= 65535 and math.floor(parsed) == parsed then
			return parsed
		end
		return nil
	end

	local function setPortError(visible: boolean)
		setVisible(portErrorRow, visible)
		setTag(portBox, "u-invalid", visible)
	end

	-- Applies the typed port; true when it changed the port (and so reconnects).
	local function commitPortInput(): boolean
		if currentPinned then
			if portBox.Text ~= tostring(currentPort) then
				portBox.Text = tostring(currentPort)
				callbacks.onInvalidPort("pinned")
			end
			setPortError(false)
			return false
		end
		local parsed = parsePortText(portBox.Text)
		if parsed then
			setPortError(false)
			portBox.Text = tostring(parsed)
			if parsed ~= currentPort then
				callbacks.onPortChanged(parsed)
				return true
			end
			return false
		end
		local raw = portBox.Text
		portBox.Text = tostring(currentPort)
		local typed = string.match(raw, "%S") ~= nil
		setPortError(typed)
		if typed then
			callbacks.onInvalidPort(raw)
		end
		return false
	end

	track(portBox.Focused:Connect(function()
		portFocused = true
		setTag(portBox, "u-focused", true)
		setPortError(false)
	end))
	track(portBox.FocusLost:Connect(function()
		portFocused = false
		setTag(portBox, "u-focused", false)
		commitPortInput()
	end))
	-- Typing a port without the keyboard focus, for scripts/screenshots.luau (Studio asserts when a script moves the
	-- focus of a visible window).
	track(portBox:GetAttributeChangedSignal("TestPort"):Connect(function()
		local typed = portBox:GetAttribute("TestPort")
		if typed ~= nil then
			portBox:SetAttribute("TestPort", nil)
			portBox.Text = tostring(typed)
			commitPortInput()
		end
	end))

	onClick(reconnectBtn, function()
		if portFocused then
			portFocused = false
			setTag(portBox, "u-focused", false)
			if portBox:IsFocused() then
				portBox:ReleaseFocus(false)
			end
		end
		if not commitPortInput() then
			callbacks.onReconnect()
		end
	end)
	onClick(pauseBtn, function()
		callbacks.onTogglePause()
	end)
	onClick(unpinBtn, function()
		callbacks.onUnpinPort()
	end)
	onClick(calloutAction, function()
		if calloutHandler then
			calloutHandler()
		end
	end)
	onClick(calloutSecondary, function()
		if calloutSecondaryHandler then
			calloutSecondaryHandler()
		end
	end)
	onClick(forgetBtn, function()
		callbacks.onForgetPlace()
	end)
	onClick(clearBtn, function()
		callbacks.onClearActivity()
	end)
	onClick(disableBtn, function()
		if lastVm and lastVm.state == "disabled" then
			confirmingDisable = false
			callbacks.onSetSyncDisabled(false)
		else
			confirmingDisable = not confirmingDisable
			schedule()
		end
	end)
	onClick(confirmDisableBtn, function()
		confirmingDisable = false
		callbacks.onSetSyncDisabled(true)
		schedule()
	end)
	onClick(cancelDisableBtn, function()
		confirmingDisable = false
		schedule()
	end)
	for _, parts in tabs do
		local key: Tab = parts.key
		onClick(parts.button, function()
			selectTab(key)
		end)
	end

	-- Theme and window -------------------------------------------------------------------------------------------------
	local function applyTheme()
		local override = widget:GetAttribute("TestTheme")
		tokens, dark = themeTokens(if type(override) == "string" then override else nil)
		for name, color in tokens do
			sheet:SetAttribute(name, color)
		end
		button.Icon = if dark then ICON_DARK else ICON_LIGHT
		schedule()
	end
	track(settings().Studio.ThemeChanged:Connect(applyTheme))
	track(widget:GetAttributeChangedSignal("TestTheme"):Connect(applyTheme))
	track(calloutAction:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitCallout))
	track(calloutAction:GetPropertyChangedSignal("Visible"):Connect(fitCallout))
	track(calloutSecondary:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitCallout))
	track(calloutSecondary:GetPropertyChangedSignal("Visible"):Connect(fitCallout))

	track(button.Click:Connect(function()
		widget.Enabled = not widget.Enabled
		button:SetActive(widget.Enabled)
	end))
	track(widget:GetPropertyChangedSignal("Enabled"):Connect(function()
		button:SetActive(widget.Enabled)
		if not widget.Enabled then
			hideTip()
		end
	end))

	return {
		render = function(vm: ViewModel)
			lastVm = vm
			currentPort = vm.port
			currentPinned = vm.portPinned
			schedule()
		end,
		setOpen = function(open: boolean)
			widget.Enabled = open
			button:SetActive(open)
		end,
		destroy = function()
			for _, connection in connections do
				connection:Disconnect()
			end
			table.clear(connections)
		end,
	}
end

return UI
