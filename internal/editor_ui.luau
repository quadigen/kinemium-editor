local UI = {}

local Preferences = require("@internal/preferences")
local FilesystemAsync = require("@internal/filesystem_async")
local LocalizationService = game:GetService("LocalizationService")
local StudioThemeService = game:GetService("StudioThemeService")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local shared = {
	buttons = {},
	root = nil,
	background = nil,
	windows = {},
	windowControllers = {},
	scriptDiagnostics = true,
	reduceMotion = false,

	themeObjects = setmetatable({}, { __mode = "k" }),
	themeBindings = setmetatable({}, { __mode = "k" }),
	themeSpacingBindings = setmetatable({}, { __mode = "k" }),
	layoutRestylers = setmetatable({}, { __mode = "k" }),
	themeBackdropBindings = setmetatable({}, { __mode = "k" }),
	backdropSurfaces = setmetatable({}, { __mode = "k" }),
	autoWidgetBackdrops = setmetatable({}, { __mode = "k" }),
	widgetBackdropsEnabled = false,
	themeFontFaces = setmetatable({}, { __mode = "k" }),
	themeCornerRoles = setmetatable({}, { __mode = "k" }),
	themes = {},
	themeOrder = {},
	themeListeners = {},
	themeListListeners = {},
	themeName = "Dark",
	allowThemeCode = false,
	appearanceOptions = {
		font = "Theme Default",
		corners = "Theme Default",
		density = "Theme Default",
		textSize = "Theme Default",
	},
	trackedRoots = setmetatable({}, { __mode = "k" }),
	focusInputs = setmetatable({}, { __mode = "k" }),
	focusInputConnection = nil,
	componentOverrides = {},
	componentBindings = {},
	windowBindings = {},
}
function UI.getLanguages()
	local locales = LocalizationService:GetAvailableLocales()
	table.sort(locales)
	return locales
end

function UI.setLanguage(locale)
	return LocalizationService:SetStudioLocale(locale)
end

function UI.getLanguage()
	return LocalizationService.StudioLocaleId
end

function UI.translate(text)
	return LocalizationService:TranslateStudio(text)
end

Preferences.observe("language", function(locale)
	if not UI.setLanguage(locale) then
		UI.setLanguage("en-us")
	end
end)

local THEME_ANIMATION_DURATION = 0.24
local EMPTY_MAP = {}

local function tooltipLerp(a, b, t)
	return a + (b - a) * t
end

local function tooltipSmoothTowards(current, target, speed, dt)
	if shared.reduceMotion then
		return target
	end
	local t = 1 - math.exp(-speed * dt)

	return tooltipLerp(current, target, t)
end

local function copyTable(source)
	local result = {}

	for key, value in pairs(source or {}) do
		result[key] = value
	end

	return result
end

local DEFAULT_BACKDROP = {
	widgetsEnabled = true,
	enabled = true,
	sample3DViewport = true,
	blurRadius = 18,
	surfaceTransparency = 0.45,
	transparency = 0,
	exponent = 2,
	tintColor = Color3.fromRGB(20, 24, 36),
	tintTransparency = 0.78,
	brightness = 0,
	contrast = 1,
	saturation = 1,
	hueShift = 0,
	morphology = 0,
	displacement = 0,
	pixelate = 0,
	zoom = 1,
	offsetXScale = 0,
	offsetXOffset = 0,
	offsetYScale = 0,
	offsetYOffset = 0,
	parallaxX = 0,
	parallaxY = 0,
}

local function colorLuminance(color)
	local function channel(value)
		return value <= 0.04045 and value / 12.92 or ((value + 0.055) / 1.055) ^ 2.4
	end

	return 0.2126 * channel(color.R) + 0.7152 * channel(color.G) + 0.0722 * channel(color.B)
end

local function colorContrast(a, b)
	local la, lb = colorLuminance(a), colorLuminance(b)

	return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05)
end

local function ensureContrast(color, background, target)
	if colorContrast(color, background) >= target then
		return color
	end

	local goal = colorLuminance(background) > 0.35 and Color3.new(0, 0, 0) or Color3.new(1, 1, 1)
	local low, high = 0, 1
	for _ = 1, 14 do
		local middle = (low + high) * 0.5
		if colorContrast(color:Lerp(goal, middle), background) >= target then
			high = middle
		else
			low = middle
		end
	end

	return color:Lerp(goal, high)
end

local function clampColorContrast(colors)
	if not colors.panel then
		return
	end

	for _, key in ipairs({ "text", "subtext", "muted", "warning", "error", "success" }) do
		if colors[key] then
			colors[key] = ensureContrast(colors[key], colors.panel, 4.5)
		end
	end

	if colors.text and colors.selection then
		colors.text = ensureContrast(colors.text, colors.selection, 4.5)
	end

	local foregroundPairs = {
		{ "primaryForeground", "accent" },
		{ "secondaryForeground", "secondary" },
		{ "cardForeground", "card" },
		{ "popoverForeground", "popover" },
		{ "accentForeground", "hover" },
		{ "destructiveForeground", "destructive" },
		{ "warningForeground", "warning" },
		{ "successForeground", "success" },
	}

	for _, pair in ipairs(foregroundPairs) do
		if colors[pair[1]] and colors[pair[2]] then
			colors[pair[1]] = ensureContrast(colors[pair[1]], colors[pair[2]], 4.5)
		end
	end
end

UI.tokens = {
	color = {
		canvas = Color3.new(
			StudioThemeService.SelectedTheme.BaseColor.R,
			StudioThemeService.SelectedTheme.BaseColor.G,
			StudioThemeService.SelectedTheme.BaseColor.B
		),
		panel = Color3.new(
			StudioThemeService.SelectedTheme.BgColor.R,
			StudioThemeService.SelectedTheme.BgColor.G,
			StudioThemeService.SelectedTheme.BgColor.B
		),

		panelRaised = Color3.new(
			StudioThemeService.SelectedTheme.SecondaryColor.R,
			StudioThemeService.SelectedTheme.SecondaryColor.G,
			StudioThemeService.SelectedTheme.SecondaryColor.B
		),

		surface = Color3.new(
			StudioThemeService.SelectedTheme.ThirdColor.R,
			StudioThemeService.SelectedTheme.ThirdColor.G,
			StudioThemeService.SelectedTheme.ThirdColor.B
		),

		surfaceAlt = Color3.new(
			StudioThemeService.SelectedTheme.SecondaryColor.R,
			StudioThemeService.SelectedTheme.SecondaryColor.G,
			StudioThemeService.SelectedTheme.SecondaryColor.B
		):Lerp(Color3.new(1, 1, 1), 0.04),

		rowEven = Color3.new(
			StudioThemeService.SelectedTheme.AlternatingColor1.R,
			StudioThemeService.SelectedTheme.AlternatingColor1.G,
			StudioThemeService.SelectedTheme.AlternatingColor1.B
		),

		rowOdd = Color3.new(
			StudioThemeService.SelectedTheme.AlternatingColor2.R,
			StudioThemeService.SelectedTheme.AlternatingColor2.G,
			StudioThemeService.SelectedTheme.AlternatingColor2.B
		),

		hover = Color3.new(
			StudioThemeService.SelectedTheme.SecondaryColor.R,
			StudioThemeService.SelectedTheme.SecondaryColor.G,
			StudioThemeService.SelectedTheme.SecondaryColor.B
		):Lerp(Color3.new(1, 1, 1), 0.08),

		pressed = Color3.new(
			StudioThemeService.SelectedTheme.ThirdColor.R,
			StudioThemeService.SelectedTheme.ThirdColor.G,
			StudioThemeService.SelectedTheme.ThirdColor.B
		),

		input = Color3.new(
			StudioThemeService.SelectedTheme.InputColor.R,
			StudioThemeService.SelectedTheme.InputColor.G,
			StudioThemeService.SelectedTheme.InputColor.B
		),

		border = Color3.new(
			StudioThemeService.SelectedTheme.SecondaryColor.R,
			StudioThemeService.SelectedTheme.SecondaryColor.G,
			StudioThemeService.SelectedTheme.SecondaryColor.B
		):Lerp(Color3.new(1, 1, 1), 0.14),

		borderStrong = Color3.new(
			StudioThemeService.SelectedTheme.InputFocusColor.R,
			StudioThemeService.SelectedTheme.InputFocusColor.G,
			StudioThemeService.SelectedTheme.InputFocusColor.B
		),

		text = Color3.new(
			StudioThemeService.SelectedTheme.TextColor.R,
			StudioThemeService.SelectedTheme.TextColor.G,
			StudioThemeService.SelectedTheme.TextColor.B
		),

		subtext = Color3.new(
			StudioThemeService.SelectedTheme.SecondaryTextColor.R,
			StudioThemeService.SelectedTheme.SecondaryTextColor.G,
			StudioThemeService.SelectedTheme.SecondaryTextColor.B
		),

		muted = Color3.new(
			StudioThemeService.SelectedTheme.TextColorDimmed.R,
			StudioThemeService.SelectedTheme.TextColorDimmed.G,
			StudioThemeService.SelectedTheme.TextColorDimmed.B
		),

		accent = Color3.new(
			StudioThemeService.SelectedTheme.AccentColor.R,
			StudioThemeService.SelectedTheme.AccentColor.G,
			StudioThemeService.SelectedTheme.AccentColor.B
		),

		accentSoft = Color3.new(
			StudioThemeService.SelectedTheme.AccentColor.R,
			StudioThemeService.SelectedTheme.AccentColor.G,
			StudioThemeService.SelectedTheme.AccentColor.B
		):Lerp(
			Color3.new(
				StudioThemeService.SelectedTheme.BgColor.R,
				StudioThemeService.SelectedTheme.BgColor.G,
				StudioThemeService.SelectedTheme.BgColor.B
			),
			0.78
		),

		selection = Color3.new(
			StudioThemeService.SelectedTheme.AccentColor.R,
			StudioThemeService.SelectedTheme.AccentColor.G,
			StudioThemeService.SelectedTheme.AccentColor.B
		),

		selectionHover = Color3.new(
			StudioThemeService.SelectedTheme.AccentColor.R,
			StudioThemeService.SelectedTheme.AccentColor.G,
			StudioThemeService.SelectedTheme.AccentColor.B
		):Lerp(Color3.new(1, 1, 1), 0.1),

		focus = Color3.new(
			StudioThemeService.SelectedTheme.InputFocusColor.R,
			StudioThemeService.SelectedTheme.InputFocusColor.G,
			StudioThemeService.SelectedTheme.InputFocusColor.B
		),

		warning = Color3.fromRGB(224, 168, 74),

		error = Color3.fromRGB(231, 91, 91),

		success = Color3.fromRGB(81, 184, 122),

		primaryForeground = Color3.fromRGB(250, 250, 250),

		secondary = Color3.new(
			StudioThemeService.SelectedTheme.SecondaryColor.R,
			StudioThemeService.SelectedTheme.SecondaryColor.G,
			StudioThemeService.SelectedTheme.SecondaryColor.B
		),

		secondaryForeground = Color3.new(
			StudioThemeService.SelectedTheme.TextColor.R,
			StudioThemeService.SelectedTheme.TextColor.G,
			StudioThemeService.SelectedTheme.TextColor.B
		),

		card = Color3.new(
			StudioThemeService.SelectedTheme.ThirdColor.R,
			StudioThemeService.SelectedTheme.ThirdColor.G,
			StudioThemeService.SelectedTheme.ThirdColor.B
		),

		cardForeground = Color3.new(
			StudioThemeService.SelectedTheme.TextColor.R,
			StudioThemeService.SelectedTheme.TextColor.G,
			StudioThemeService.SelectedTheme.TextColor.B
		),

		popover = Color3.new(
			StudioThemeService.SelectedTheme.SecondaryColor.R,
			StudioThemeService.SelectedTheme.SecondaryColor.G,
			StudioThemeService.SelectedTheme.SecondaryColor.B
		),

		popoverForeground = Color3.new(
			StudioThemeService.SelectedTheme.TextColor.R,
			StudioThemeService.SelectedTheme.TextColor.G,
			StudioThemeService.SelectedTheme.TextColor.B
		),

		mutedSurface = Color3.new(
			StudioThemeService.SelectedTheme.SecondaryColor.R,
			StudioThemeService.SelectedTheme.SecondaryColor.G,
			StudioThemeService.SelectedTheme.SecondaryColor.B
		),

		accentForeground = Color3.new(
			StudioThemeService.SelectedTheme.TextColor.R,
			StudioThemeService.SelectedTheme.TextColor.G,
			StudioThemeService.SelectedTheme.TextColor.B
		),

		destructive = Color3.fromRGB(231, 91, 91),

		destructiveForeground = Color3.fromRGB(250, 250, 250),

		warningForeground = Color3.fromRGB(45, 32, 8),

		successForeground = Color3.fromRGB(10, 38, 22),

		shadow = Color3.fromRGB(0, 0, 0),

		scrim = Color3.fromRGB(0, 0, 0),

		ring = Color3.new(
			StudioThemeService.SelectedTheme.InputFocusColor.R,
			StudioThemeService.SelectedTheme.InputFocusColor.G,
			StudioThemeService.SelectedTheme.InputFocusColor.B
		),
		chart1 = Color3.fromRGB(78, 121, 167),
		chart2 = Color3.fromRGB(242, 142, 43),
		chart3 = Color3.fromRGB(89, 161, 79),
		chart4 = Color3.fromRGB(193, 60, 72),
		chart5 = Color3.fromRGB(126, 86, 164),
		chart6 = Color3.fromRGB(44, 125, 135),
		chart7 = Color3.fromRGB(155, 114, 0),
		chart8 = Color3.fromRGB(174, 76, 131),
		syntaxPlain = Color3.fromRGB(204, 204, 204),
		syntaxLocal = Color3.fromRGB(117, 190, 255),
		syntaxType = Color3.fromRGB(238, 157, 40),
		syntaxFunction = Color3.fromRGB(177, 128, 215),
	},

	space = { xs = 3, sm = 5, md = 8, lg = 12 },
	radius = { xs = 3, sm = 4, md = 6, lg = 9, xl = 13 },

	motion = { fast = 0.08, standard = 0.16, slow = 0.24 },
	type = { caption = 11, small = 12, body = 13, title = 14 },
	font = {
		family = "builtin://fonts/Montserrat-Regular.ttf",
		weight = Enum.FontWeight.Regular,
		style = Enum.FontStyle.Normal,
	},
	window = {
		backgroundImage = "",
		backgroundImageTransparency = 0.18,
		backgroundImageScaleType = "Crop",
		contentTransparency = 0.78,
	},
	backdrop = copyTable(DEFAULT_BACKDROP),
	layout = {
		window = "tabbed",
		tabs = "fillet",
		button = "filled",
		input = "boxed",
		group = "card",
		property = "split",
		windowControls = "auto",
		windowDrag = "auto",
		windowBorder = "auto",
		windowShadow = "auto",
		windowRadius = "auto",
		titleAlign = "auto",
		headerHeight = "auto",
	},
}

clampColorContrast(UI.tokens.color)

local function themedFont(font)
	if not font or not font.family then
		return nil
	end

	local ok, face =
		pcall(Font.new, font.family, font.weight or Enum.FontWeight.Regular, font.style or Enum.FontStyle.Normal)

	return ok and face or nil
end

function UI.isValidFontFamily(family)
	if type(family) ~= "string" or family == "" or #family > 1024 or family:find("[%c]") then
		return false
	end

	local lower = family:lower()
	if lower:sub(-4) ~= ".ttf" and lower:sub(-4) ~= ".otf" then
		return false
	end

	if family:sub(1, 10) == "builtin://" then
		return family:sub(1, 16) == "builtin://fonts/" and family:match("^builtin://fonts/[%w_%-%.]+$") ~= nil
	end

	if family:sub(1, 10) == "project://" then
		return family:match("^project://[%w_%-%.%/]+$") ~= nil
	end

	return family:find("://") == nil
end

local function fontFaceKey(face)
	if not face then
		return nil
	end

	local ok, family = pcall(function()
		return face.Family
	end)

	if not ok then
		return nil
	end

	local weightOk, weight = pcall(function()
		return face.Weight
	end)

	local styleOk, style = pcall(function()
		return face.Style
	end)
	return tostring(family) .. "|" .. tostring(weightOk and weight or "") .. "|" .. tostring(styleOk and style or "")
end

local function isAlive(instance)
	if instance == nil then
		return false
	end

	return pcall(function()
		return instance:IsDescendantOf(instance)
	end)
end

UI.metrics = {

	windowHeader = 27,

	buttonHeight = 24,

	inputHeight = 24,

	tabHeight = 28,

	toolbarButton = 30,

	treeRow = 20,

	propertyRow = 22,

	sectionRow = 23,

	panelInset = 6,

	strokeWidth = 1,

	ringWidth = 2,
}

UI.colors = {

	base = UI.tokens.color.canvas,

	panel = UI.tokens.color.panel,

	secondary = UI.tokens.color.panelRaised,

	hover = UI.tokens.color.hover,

	pressed = UI.tokens.color.pressed,

	input = UI.tokens.color.input,

	line = UI.tokens.color.border,

	text = UI.tokens.color.text,

	subtext = UI.tokens.color.subtext,

	muted = UI.tokens.color.muted,

	accent = UI.tokens.color.accent,

	selection = UI.tokens.color.selection,

	warning = UI.tokens.color.warning,

	error = UI.tokens.color.error,
}

local BACKDROP_PROPERTY_KEYS = {
	Enabled = "enabled",
	Sample3DViewport = "sample3DViewport",
	BlurRadius = "blurRadius",
	Transparency = "transparency",
	Exponent = "exponent",
	TintColor3 = "tintColor",
	TintTransparency = "tintTransparency",
	Brightness = "brightness",
	Contrast = "contrast",
	Saturation = "saturation",
	HueShift = "hueShift",
	Morphology = "morphology",
	Displacement = "displacement",
	Pixelate = "pixelate",
	Zoom = "zoom",
	Offset = "offset",
	Parallax = "parallax",
}

local function backdropProperties(config, overrides)
	local values = copyTable(config or DEFAULT_BACKDROP)
	for key, value in pairs(overrides or {}) do
		local token = BACKDROP_PROPERTY_KEYS[key]
		if token then
			values[token] = value
		end
	end
	return {
		Enabled = values.enabled ~= false,
		Sample3DViewport = values.sample3DViewport ~= false,
		BlurRadius = values.blurRadius,
		Transparency = values.transparency,
		Exponent = values.exponent,
		TintColor3 = values.tintColor,
		TintTransparency = values.tintTransparency,
		Brightness = values.brightness,
		Contrast = values.contrast,
		Saturation = values.saturation,
		HueShift = values.hueShift,
		Morphology = values.morphology,
		Displacement = values.displacement,
		Pixelate = values.pixelate,
		Zoom = values.zoom,
		Offset = values.offset or UDim2.new(
			values.offsetXScale or 0, values.offsetXOffset or 0,
			values.offsetYScale or 0, values.offsetYOffset or 0
		),
		Parallax = values.parallax or Vector2.new(values.parallaxX or 0, values.parallaxY or 0),
	}
end

function UI.widgetBackdropsActive()
	return shared.widgetBackdropsEnabled
		and UI.tokens.backdrop.widgetsEnabled ~= false
		and UI.tokens.backdrop.enabled ~= false
end

local function applyBackdropProperties(instance, overrides)
	local properties = backdropProperties(UI.tokens.backdrop, overrides)
	local parent = shared.autoWidgetBackdrops[instance]
	local state = parent and shared.backdropSurfaces[parent]
	if parent then
		properties.Enabled = properties.Enabled
			and UI.widgetBackdropsActive()
			and (not state or state.enabled ~= false)
	end
	for key, value in pairs(properties) do
		pcall(function()
			instance[key] = value
		end)
	end
end

function UI.bindBackdrop(instance, properties)
	if not instance then
		return instance
	end
	shared.themeBackdropBindings[instance] = copyTable(properties)
	applyBackdropProperties(instance, properties)
	return instance
end

function UI.refreshBackdrop(instance)
	local overrides = instance and shared.themeBackdropBindings[instance]
	if not overrides then
		return false
	end
	applyBackdropProperties(instance, overrides)
	return true
end

local function syncBackdropCorner(parent)
	local squircle = nil
	local existing = nil

	for _, child in ipairs(parent:GetChildren()) do
		if child.ClassName == "UISquircle" then
			squircle = child
		elseif child.ClassName == "UICorner" and child.Name == "BackdropCorner" then
			existing = child
		end
	end

	if existing or not squircle then
		return
	end

	local radiusOffset = 0
	pcall(function()
		radiusOffset = squircle.Radius.Offset
	end)

	if radiusOffset <= 0 then
		return
	end

	local role = shared.themeCornerRoles[squircle]
	squircle:Destroy()

	local corner = UI.create("UICorner", {
		Name = "BackdropCorner",
		CornerRadius = UDim.new(0, radiusOffset),
	}, parent)

	local cornerRoles = { md = "xl", sm = "lg", xs = "sm" }
	if role and cornerRoles[role] then
		shared.themeCornerRoles[corner] = cornerRoles[role]
	end
end

local function refreshBackdropSurface(parent, state)
	if not parent or not state then return end

	if not state.backdrop or state.backdrop.Parent ~= parent then
		state.backdrop = UI.create("UIBackdrop", state.properties or {}, parent)
	end

	syncBackdropCorner(parent)

	if state.widget then
		shared.autoWidgetBackdrops[state.backdrop] = parent
	else
		shared.autoWidgetBackdrops[state.backdrop] = nil
	end

	local properties = backdropProperties(UI.tokens.backdrop, state.properties)
	local enabled = properties.Enabled and state.enabled ~= false
	if state.widget then
		enabled = enabled and UI.widgetBackdropsActive()
	end
	state.backdrop.Enabled = enabled

	if state.manageTransparency ~= false then
		if enabled then
			if state.originalTransparency ~= nil then
				parent.BackgroundTransparency = state.transparency
					or UI.tokens.backdrop.surfaceTransparency
			end
		elseif state.originalTransparency ~= nil then
			parent.BackgroundTransparency = state.originalTransparency
		end
	end
end

function UI.manageBackdropSurface(parent, properties, options, isWidget)
	if not parent then return nil end
	options = options or {}

	local state = shared.backdropSurfaces[parent]
	if not state then
		local transparency
		pcall(function() transparency = parent.BackgroundTransparency end)
		state = { originalTransparency = transparency }
		shared.backdropSurfaces[parent] = state
	end

	state.properties = copyTable(properties)
	state.transparency = options.transparency
	state.manageTransparency = options.manageTransparency ~= false
	state.widget = isWidget == true
	refreshBackdropSurface(parent, state)
	return state.backdrop
end

function UI.setBackdropEnabled(parent, enabled)
	local state = parent and shared.backdropSurfaces[parent]
	if not state then
		return false
	end

	state.enabled = enabled == true
	refreshBackdropSurface(parent, state)
	return true
end

function UI.setWidgetBackdropEnabled(parent, enabled)
	return UI.setBackdropEnabled(parent, enabled)
end

function UI.widgetBackdrop(parent, properties, options)
	return UI.manageBackdropSurface(parent, properties, options, true)
end

function UI.setWidgetBackdrops(enabled)
	shared.widgetBackdropsEnabled = enabled == true
	for instance in pairs(shared.themeBackdropBindings) do
		if isAlive(instance) then
			UI.refreshBackdrop(instance)
		end
	end
	for parent, state in pairs(shared.backdropSurfaces) do
		if state.widget then
			refreshBackdropSurface(parent, state)
		end
	end
end

local function assign(object, properties)
	for key, value in pairs(properties or {}) do
		local ok, message = pcall(function()
			object[key] = value
		end)

		if not ok then
			error(object.ClassName .. "." .. key .. ": " .. tostring(message))
		end
	end

	return object
end

function UI.track(object)
	if
		object
		and (
			object:IsA("GuiObject")
			or object:IsA("UIBase")
			or object:IsA("UICorner")
			or object:IsA("UISquircle")
			or object:IsA("UIStroke")
			or object:IsA("UIGradient")
			or object:IsA("UIShadow")
			or object:IsA("UIBackdrop")
			or object:IsA("UIPadding")
			or object:IsA("UIListLayout")
		)
	then
		shared.themeObjects[object] = true
	end

	return object
end

local WHITE = Color3.new(1, 1, 1)

local function isBuiltinIcon(image)
	return type(image) == "string"
		and (string.find(image, "^builtin://") ~= nil or string.find(image, "^data:image/svg") ~= nil)
end

function UI.isLightTheme()
	local canvas = UI.tokens.color.canvas
	if typeof(canvas) ~= "Color3" then
		return false
	end
	return 0.2126 * canvas.R + 0.7152 * canvas.G + 0.0722 * canvas.B > 0.5
end

function UI.tintIcon(object)
	if
		(object:IsA("ImageLabel") or object:IsA("ImageButton"))
		and object.ImageColor3 == WHITE
		and isBuiltinIcon(object.Image)
		and UI.isLightTheme()
	then
		object.ImageColor3 = UI.tokens.color.text
	end
	return object
end

function UI.create(className, properties, parent)
	local object = Instance.new(className)

	if object:IsA("TextLabel") or object:IsA("TextButton") or object:IsA("TextBox") then
		local face = themedFont(UI.tokens.font)

		if face then
			pcall(function()
				object.FontFace = face
			end)

			shared.themeFontFaces[object] = fontFaceKey(object.FontFace)
		end
	end

	assign(object, properties)

	if object:IsA("ImageLabel") or object:IsA("ImageButton") then
		UI.tintIcon(object)
	end

	if parent then
		object.Parent = parent
	end

	if object:IsA("UIBackdrop") then
		UI.bindBackdrop(object, properties)
	end

	UI.track(object)

	if object:IsA("ScreenGui") and UI.trackRoot then
		UI.trackRoot(object)
	end

	return object
end

do
	local function systemThemeSpec()
		local theme = StudioThemeService.SelectedTheme
		local secondaryColor =
			Color3.new(theme.SecondaryColor.R, theme.SecondaryColor.G, theme.SecondaryColor.B)
		local panelColor = Color3.new(theme.BgColor.R, theme.BgColor.G, theme.BgColor.B)
		local accentColor = Color3.new(theme.AccentColor.R, theme.AccentColor.G, theme.AccentColor.B)
		local textColor = Color3.new(theme.TextColor.R, theme.TextColor.G, theme.TextColor.B)
		local surfaceColor = Color3.new(theme.ThirdColor.R, theme.ThirdColor.G, theme.ThirdColor.B)
		local focusColor = Color3.new(theme.InputFocusColor.R, theme.InputFocusColor.G, theme.InputFocusColor.B)
		local stateGoal = colorLuminance(panelColor) > 0.35 and Color3.new(0, 0, 0) or Color3.new(1, 1, 1)

		return {
			color = {
				canvas = Color3.new(theme.BaseColor.R, theme.BaseColor.G, theme.BaseColor.B),
				panel = Color3.new(theme.BgColor.R, theme.BgColor.G, theme.BgColor.B),
				panelRaised = Color3.new(theme.SecondaryColor.R, theme.SecondaryColor.G, theme.SecondaryColor.B),
				surface = Color3.new(theme.ThirdColor.R, theme.ThirdColor.G, theme.ThirdColor.B),
				surfaceAlt = secondaryColor:Lerp(stateGoal, 0.04),
				rowEven = Color3.new(theme.AlternatingColor1.R, theme.AlternatingColor1.G, theme.AlternatingColor1.B),
				rowOdd = Color3.new(theme.AlternatingColor2.R, theme.AlternatingColor2.G, theme.AlternatingColor2.B),
				hover = secondaryColor:Lerp(stateGoal, 0.08),
				pressed = Color3.new(theme.ThirdColor.R, theme.ThirdColor.G, theme.ThirdColor.B),
				input = Color3.new(theme.InputColor.R, theme.InputColor.G, theme.InputColor.B),
				border = secondaryColor:Lerp(stateGoal, 0.14),
				borderStrong = Color3.new(theme.InputFocusColor.R, theme.InputFocusColor.G, theme.InputFocusColor.B),
				text = Color3.new(theme.TextColor.R, theme.TextColor.G, theme.TextColor.B),
				subtext = Color3.new(
					theme.SecondaryTextColor.R,
					theme.SecondaryTextColor.G,
					theme.SecondaryTextColor.B
				),
				muted = Color3.new(theme.TextColorDimmed.R, theme.TextColorDimmed.G, theme.TextColorDimmed.B),
				accent = Color3.new(theme.AccentColor.R, theme.AccentColor.G, theme.AccentColor.B),
				accentSoft = accentColor:Lerp(panelColor, 0.78),
				selection = Color3.new(theme.AccentColor.R, theme.AccentColor.G, theme.AccentColor.B),
				selectionHover = accentColor:Lerp(stateGoal, 0.1),
				focus = Color3.new(theme.InputFocusColor.R, theme.InputFocusColor.G, theme.InputFocusColor.B),
				warning = Color3.fromRGB(224, 168, 74),
				error = Color3.fromRGB(231, 91, 91),
				success = Color3.fromRGB(81, 184, 122),
				primaryForeground = Color3.fromRGB(250, 250, 250),
				secondary = secondaryColor,
				secondaryForeground = textColor,
				card = surfaceColor,
				cardForeground = textColor,
				popover = secondaryColor,
				popoverForeground = textColor,
				mutedSurface = secondaryColor:Lerp(stateGoal, 0.04),
				accentForeground = textColor,
				destructive = Color3.fromRGB(231, 91, 91),
				destructiveForeground = Color3.fromRGB(250, 250, 250),
				warningForeground = Color3.fromRGB(45, 32, 8),
				successForeground = Color3.fromRGB(10, 38, 22),
				shadow = Color3.fromRGB(0, 0, 0),
				scrim = Color3.fromRGB(0, 0, 0),
				ring = focusColor,
				chart1 = Color3.fromRGB(78, 121, 167),
				chart2 = Color3.fromRGB(242, 142, 43),
				chart3 = Color3.fromRGB(89, 161, 79),
				chart4 = Color3.fromRGB(193, 60, 72),
				chart5 = Color3.fromRGB(126, 86, 164),
				chart6 = Color3.fromRGB(44, 125, 135),
				chart7 = Color3.fromRGB(155, 114, 0),
				chart8 = Color3.fromRGB(174, 76, 131),
				syntaxPlain = Color3.fromRGB(204, 204, 204),
				syntaxLocal = Color3.fromRGB(117, 190, 255),
				syntaxType = Color3.fromRGB(238, 157, 40),
				syntaxFunction = Color3.fromRGB(177, 128, 215),
			},
			space = { xs = 3, sm = 5, md = 8, lg = 12 },
			radius = {
				xs = 3,
				sm = theme.ButtonCornerRadius or 4,
				md = theme.CornerRadius or 6,
			},
			type = { caption = 11, small = 12, body = 13, title = 14 },
			font = {
				family = "builtin://fonts/Montserrat-Regular.ttf",
				weight = Enum.FontWeight.Regular,
				style = Enum.FontStyle.Normal,
			},
			-- Keep the fallback stable across theme switches: never inherit the
			-- currently active theme's window image into a different preset.
			window = {
				backgroundImage = "",
				backgroundImageTransparency = 0.18,
				backgroundImageScaleType = "Crop",
				contentTransparency = 0.78,
			},
			backdrop = copyTable(DEFAULT_BACKDROP),
			layout = {
				window = "tabbed",
				tabs = "fillet",
				button = "filled",
				input = "boxed",
				group = "card",
				property = "split",
				windowControls = "auto",
				windowDrag = "auto",
				windowBorder = "auto",
				windowShadow = "auto",
				windowRadius = "auto",
				titleAlign = "auto",
				headerHeight = "auto",
			},
		}
	end

	local function syncLegacyColors()
		local tokens = UI.tokens.color

		UI.colors.base = tokens.canvas
		UI.colors.panel = tokens.panel
		UI.colors.secondary = tokens.panelRaised
		UI.colors.hover = tokens.hover
		UI.colors.pressed = tokens.pressed
		UI.colors.input = tokens.input
		UI.colors.line = tokens.border
		UI.colors.text = tokens.text
		UI.colors.subtext = tokens.subtext
		UI.colors.muted = tokens.muted
		UI.colors.accent = tokens.accent
		UI.colors.selection = tokens.selection
		UI.colors.warning = tokens.warning
		UI.colors.error = tokens.error
		UI.colors.primary = tokens.accent
		UI.colors.primaryForeground = tokens.primaryForeground
		UI.colors.secondaryForeground = tokens.secondaryForeground
		UI.colors.card = tokens.card
		UI.colors.cardForeground = tokens.cardForeground
		UI.colors.popover = tokens.popover
		UI.colors.popoverForeground = tokens.popoverForeground
		UI.colors.mutedSurface = tokens.mutedSurface
		UI.colors.destructive = tokens.destructive
		UI.colors.destructiveForeground = tokens.destructiveForeground
		UI.colors.ring = tokens.ring
		UI.colors.shadow = tokens.shadow
		UI.colors.scrim = tokens.scrim
	end

	local function packColor(color)
		return math.floor(color.R * 255 + 0.5) * 65536
			+ math.floor(color.G * 255 + 0.5) * 256
			+ math.floor(color.B * 255 + 0.5)
	end

	local BACKGROUND_KEYS = {
		"canvas",
		"panel",
		"panelRaised",
		"accentSoft",
		"surface",
		"surfaceAlt",
		"input",
		"rowEven",
		"rowOdd",
		"accent",
		"selection",
		"selectionHover",
		"hover",
		"pressed",
		"muted",
		"border",
		"borderStrong",
		"text",
		"subtext",
		"error",
		"warning",
		"success",
		"card",
		"popover",
		"secondary",
		"mutedSurface",
		"destructive",
		"shadow",
		"scrim",
	}

	local TEXT_KEYS = {
		"text",
		"subtext",
		"muted",
		"accent",
		"error",
		"warning",
		"success",
		"selection",
		"primaryForeground",
		"secondaryForeground",
		"cardForeground",
		"popoverForeground",
		"accentForeground",
		"destructiveForeground",
		"warningForeground",
		"successForeground",
	}

	local STROKE_KEYS = { "border", "borderStrong", "focus", "accent", "selection", "muted", "ring", "destructive", "error" }

	local IMAGE_KEYS = {
		"text",
		"subtext",
		"muted",
		"accent",
		"warning",
		"error",
		"success",
		"primaryForeground",
		"destructiveForeground",
		"popoverForeground",
	}

	local PLACEHOLDER_KEYS = { "muted", "subtext" }

	local CARET_KEYS = { "accent", "focus" }

	local SELECTION_KEYS = { "selection", "selectionHover", "accent" }

	local HOVER_KEYS = { "hover", "panelRaised" }

	local PRESSED_KEYS = { "pressed", "surface" }

	local function buildKeyMap(oldColors, newColors, keys)
		local map = {}

		for _, key in ipairs(keys) do
			local oldColor = oldColors[key]
			local newColor = newColors[key]

			if oldColor and newColor and oldColor ~= newColor then
				local packed = packColor(oldColor)

				if map[packed] == nil then
					map[packed] = newColor
				end
			end
		end

		return map
	end

	local function buildNumberMap(oldValues, newValues)
		local map = {}

		for key, oldValue in pairs(oldValues) do
			local newValue = newValues[key]

			if newValue and oldValue ~= newValue then
				map[oldValue] = newValue
			end
		end

		return map
	end

	local function notifyThemeListChanged()
		for _, callback in ipairs(shared.themeListListeners) do
			pcall(callback)
		end
	end

	function UI.onThemeListChanged(callback)
		table.insert(shared.themeListListeners, callback)
	end

	function UI.registerTheme(name, spec)
		if type(name) ~= "string" or name == "" then
			error("theme name must be a non-empty string")
		end

		spec = spec or {}

		local theme = {
			name = name,
			basedOn = spec.basedOn,
			preserveColors = spec.preserveColors == true,
			color = copyTable(spec.color or {}),
			space = copyTable(spec.space or {}),
			radius = copyTable(spec.radius or {}),
			type = copyTable(spec.type or {}),
			font = copyTable(spec.font or {}),
			window = copyTable(spec.window or {}),
			backdrop = copyTable(spec.backdrop or {}),
			layout = copyTable(spec.layout or {}),
			components = copyTable(spec.components or {}),
		}

		local added = shared.themes[name] == nil
		if added then
			table.insert(shared.themeOrder, name)
		end

		shared.themes[name] = theme
		if added then
			notifyThemeListChanged()
		end

		if UI.setTheme and shared.themeOverride == name then
			UI.setTheme(name, true)
		end

		return theme
	end

	local function mergeSpec(base, overrides)
		local result = {
			color = {},
			space = {},
			radius = {},
			type = {},
			font = {},
			window = {},
			backdrop = {},
			layout = {},
			components = {},
		}

		for _, section in ipairs({
			"color", "space", "radius", "type", "font", "window", "backdrop", "layout", "components",
		}) do
			for key, value in pairs(base[section] or {}) do
				result[section][key] = value
			end

			for key, value in pairs(overrides[section] or {}) do
				result[section][key] = value
			end
		end

		return result
	end

	local function resolveTheme(name, visited)
		local theme = shared.themes[name]

		if not theme then
			return nil
		end

		local base = systemThemeSpec()

		visited = visited or {}
		visited[name] = true
		if theme.basedOn and not visited[theme.basedOn] then
			base = resolveTheme(theme.basedOn, visited) or base
		end

		local resolved = mergeSpec(base, theme)

		local aliasSources = {
			card = "surface",
			cardForeground = "text",
			popover = "panelRaised",
			popoverForeground = "text",
			secondary = "panelRaised",
			secondaryForeground = "text",
			mutedSurface = "surfaceAlt",
			accentForeground = "text",
			destructive = "error",
			ring = "focus",
		}
		for token, source in pairs(aliasSources) do
			if theme.color[token] == nil and resolved.color[source] then
				resolved.color[token] = resolved.color[source]
			end
		end

		if not theme.preserveColors then
			clampColorContrast(resolved.color)
		end

		return resolved
	end

	shared.themeOrder = {}

	UI.registerTheme("Dark", {
		color = UI.tokens.color,
	})

	UI.registerTheme("Red", {
		color = {
			canvas = Color3.fromRGB(20, 20, 20),
			panel = Color3.fromRGB(26, 26, 26),
			panelRaised = Color3.fromRGB(32, 32, 32),
			surface = Color3.fromRGB(40, 40, 40),
			surfaceAlt = Color3.fromRGB(32, 32, 32),
			rowEven = Color3.fromRGB(26, 26, 26),
			rowOdd = Color3.fromRGB(29, 29, 29),
			hover = Color3.fromRGB(43, 43, 43),
			pressed = Color3.fromRGB(50, 38, 38),
			input = Color3.fromRGB(22, 22, 22),

			border = Color3.fromRGB(52, 52, 52),
			borderStrong = Color3.fromRGB(210, 55, 55),

			text = Color3.fromRGB(235, 235, 235),
			subtext = Color3.fromRGB(185, 185, 185),
			muted = Color3.fromRGB(134, 134, 134),

			accent = Color3.fromRGB(220, 50, 50),
			accentSoft = Color3.fromRGB(55, 30, 30),
			selection = Color3.fromRGB(100, 35, 35),
			selectionHover = Color3.fromRGB(125, 42, 42),
			focus = Color3.fromRGB(245, 75, 75),

			warning = Color3.fromRGB(230, 175, 75),
			error = Color3.fromRGB(245, 85, 85),
			success = Color3.fromRGB(100, 195, 125),
		},
	})

	UI.registerTheme("Void", {
		color = {
			canvas = Color3.fromRGB(5, 5, 8),
			panel = Color3.fromRGB(9, 9, 13),
			panelRaised = Color3.fromRGB(13, 13, 19),
			surface = Color3.fromRGB(18, 18, 25),
			surfaceAlt = Color3.fromRGB(13, 13, 19),
			rowEven = Color3.fromRGB(9, 9, 13),
			rowOdd = Color3.fromRGB(11, 11, 16),
			hover = Color3.fromRGB(22, 22, 32),
			pressed = Color3.fromRGB(29, 26, 43),
			input = Color3.fromRGB(11, 11, 16),

			-- No visible outlines
			border = Color3.fromRGB(9, 9, 13),
			borderStrong = Color3.fromRGB(110, 95, 160),

			text = Color3.fromRGB(235, 235, 245),
			subtext = Color3.fromRGB(165, 165, 185),
			muted = Color3.fromRGB(120, 120, 144),

			accent = Color3.fromRGB(155, 110, 255),
			accentSoft = Color3.fromRGB(30, 22, 46),
			selection = Color3.fromRGB(48, 35, 75),
			selectionHover = Color3.fromRGB(62, 45, 95),
			focus = Color3.fromRGB(180, 145, 255),

			warning = Color3.fromRGB(245, 190, 100),
			error = Color3.fromRGB(245, 100, 125),
			success = Color3.fromRGB(100, 210, 155),
		},
	})

	UI.registerTheme("Catppuccin Mocha", {
		color = {
			canvas = Color3.fromRGB(30, 30, 46), -- Base
			panel = Color3.fromRGB(24, 24, 37), -- Mantle
			panelRaised = Color3.fromRGB(49, 50, 68), -- Surface 0
			surface = Color3.fromRGB(69, 71, 90), -- Surface 1
			surfaceAlt = Color3.fromRGB(49, 50, 68), -- Surface 0
			rowEven = Color3.fromRGB(24, 24, 37), -- Mantle
			rowOdd = Color3.fromRGB(35, 35, 52),
			hover = Color3.fromRGB(49, 50, 68), -- Surface 0
			pressed = Color3.fromRGB(69, 71, 90), -- Surface 1
			input = Color3.fromRGB(24, 24, 37), -- Mantle
			border = Color3.fromRGB(88, 91, 112), -- Surface 2
			borderStrong = Color3.fromRGB(203, 166, 247), -- Mauve
			text = Color3.fromRGB(205, 214, 244), -- Text
			subtext = Color3.fromRGB(186, 194, 222), -- Subtext 1
			muted = Color3.fromRGB(133, 139, 164), -- Overlay 0
			accent = Color3.fromRGB(203, 166, 247), -- Mauve
			accentSoft = Color3.fromRGB(69, 61, 91),
			selection = Color3.fromRGB(88, 91, 112), -- Surface 2
			selectionHover = Color3.fromRGB(108, 112, 134), -- Overlay 0
			focus = Color3.fromRGB(180, 190, 254), -- Lavender
			warning = Color3.fromRGB(249, 226, 175), -- Yellow
			error = Color3.fromRGB(243, 139, 168), -- Red
			success = Color3.fromRGB(166, 227, 161), -- Green
		},
	})

	UI.registerTheme("Night", {
		color = {
			canvas = Color3.fromRGB(12, 12, 18),
			panel = Color3.fromRGB(18, 18, 27),
			panelRaised = Color3.fromRGB(25, 25, 37),
			surface = Color3.fromRGB(31, 31, 46),
			surfaceAlt = Color3.fromRGB(25, 25, 37),
			rowEven = Color3.fromRGB(18, 18, 27),
			rowOdd = Color3.fromRGB(22, 22, 33),
			hover = Color3.fromRGB(35, 35, 51),
			pressed = Color3.fromRGB(43, 43, 62),
			input = Color3.fromRGB(23, 23, 35),
			border = Color3.fromRGB(47, 47, 65),
			borderStrong = Color3.fromRGB(124, 108, 255),
			text = Color3.fromRGB(240, 240, 250),
			subtext = Color3.fromRGB(180, 180, 200),
			muted = Color3.fromRGB(127, 127, 154),
			accent = Color3.fromRGB(124, 108, 255),
			accentSoft = Color3.fromRGB(39, 35, 65),
			selection = Color3.fromRGB(75, 65, 150),
			selectionHover = Color3.fromRGB(91, 79, 175),
			focus = Color3.fromRGB(145, 132, 255),
			warning = Color3.fromRGB(240, 180, 90),
			error = Color3.fromRGB(245, 100, 115),
			success = Color3.fromRGB(80, 205, 145),
		},
	})

	UI.registerTheme("Blue", {
		color = {
			canvas = Color3.fromRGB(30, 30, 30),
			panel = Color3.fromRGB(37, 37, 38),
			panelRaised = Color3.fromRGB(45, 45, 48),
			surface = Color3.fromRGB(51, 51, 55),
			surfaceAlt = Color3.fromRGB(45, 45, 48),
			rowEven = Color3.fromRGB(37, 37, 38),
			rowOdd = Color3.fromRGB(42, 42, 45),
			hover = Color3.fromRGB(45, 45, 48),
			pressed = Color3.fromRGB(51, 51, 55),
			input = Color3.fromRGB(60, 60, 60),
			border = Color3.fromRGB(63, 63, 70),
			borderStrong = Color3.fromRGB(0, 122, 204),
			text = Color3.fromRGB(255, 255, 255),
			subtext = Color3.fromRGB(204, 204, 204),
			muted = Color3.fromRGB(146, 146, 146),
			accent = Color3.fromRGB(0, 122, 204),
			accentSoft = Color3.fromRGB(45, 45, 48),
			selection = Color3.fromRGB(0, 122, 204),
			selectionHover = Color3.fromRGB(0, 122, 204),
			focus = Color3.fromRGB(0, 122, 204),
			warning = Color3.fromRGB(224, 168, 74),
			error = Color3.fromRGB(245, 96, 96),
			success = Color3.fromRGB(81, 184, 122),
		},
	})

	UI.registerTheme("Light", {
		color = {
			canvas = Color3.fromRGB(243, 243, 243),
			panel = Color3.fromRGB(255, 255, 255),
			panelRaised = Color3.fromRGB(236, 236, 236),
			surface = Color3.fromRGB(245, 245, 245),
			surfaceAlt = Color3.fromRGB(236, 236, 236),
			rowEven = Color3.fromRGB(255, 255, 255),
			rowOdd = Color3.fromRGB(245, 245, 245),
			hover = Color3.fromRGB(229, 229, 229),
			pressed = Color3.fromRGB(218, 218, 218),
			input = Color3.fromRGB(255, 255, 255),
			border = Color3.fromRGB(212, 212, 212),
			borderStrong = Color3.fromRGB(0, 120, 212),
			text = Color3.fromRGB(31, 31, 31),
			subtext = Color3.fromRGB(97, 97, 97),
			muted = Color3.fromRGB(110, 110, 110),
			accent = Color3.fromRGB(0, 120, 212),
			accentSoft = Color3.fromRGB(236, 236, 236),
			selection = Color3.fromRGB(204, 228, 247),
			selectionHover = Color3.fromRGB(187, 222, 251),
			focus = Color3.fromRGB(0, 120, 212),
			warning = Color3.fromRGB(152, 100, 26),
			error = Color3.fromRGB(209, 52, 56),
			success = Color3.fromRGB(16, 124, 16),
			syntaxPlain = Color3.fromRGB(110, 110, 110),
			syntaxLocal = Color3.fromRGB(70, 114, 153),
			syntaxType = Color3.fromRGB(152, 100, 26),
			syntaxFunction = Color3.fromRGB(133, 96, 161),
		},
	})

	-- A preset describes the entire visual language, not just its palette.
	-- These fonts are bundled with Kinemium and do not require a network request.
	local APPEARANCE_FONTS = {
		Montserrat = "builtin://fonts/Montserrat-Regular.ttf",
		Roboto = "builtin://fonts/Roboto-Regular.ttf",
		["Source Sans 3"] = "builtin://fonts/SourceSans3-Regular.ttf",
		Nunito = "builtin://fonts/Nunito-Regular.ttf",
		Ubuntu = "builtin://fonts/Ubuntu-Regular.ttf",
		Arimo = "builtin://fonts/Arimo-Regular.ttf",
		["Google Sans Code"] = "builtin://fonts/GoogleSansCode-Regular.ttf",
		["Roboto Mono"] = "builtin://fonts/RobotoMono-Regular.ttf",
	}

	local THEME_APPEARANCE = {
		Dark = { font = "Montserrat", radius = { xs = 3, sm = 4, md = 6 }, space = { xs = 3, sm = 5, md = 8, lg = 12 } },
		Light = {
			font = "Source Sans 3",
			radius = { xs = 4, sm = 6, md = 9 },
			space = { xs = 3, sm = 6, md = 9, lg = 13 },
		},
		Blue = { font = "Nunito", radius = { xs = 5, sm = 8, md = 12 }, space = { xs = 4, sm = 6, md = 10, lg = 14 } },
		Night = { font = "Roboto", radius = { xs = 1, sm = 2, md = 3 }, space = { xs = 2, sm = 4, md = 7, lg = 10 } },
		["Catppuccin Mocha"] = {
			font = "Nunito",
			radius = { xs = 6, sm = 10, md = 14 },
			space = { xs = 4, sm = 7, md = 10, lg = 15 },
		},
		Void = {
			font = "Google Sans Code",
			radius = { xs = 0, sm = 1, md = 2 },
			space = { xs = 2, sm = 3, md = 6, lg = 9 },
			type = { caption = 10, small = 11, body = 12, title = 13 },
		},
		Red = { font = "Ubuntu", radius = { xs = 2, sm = 3, md = 4 }, space = { xs = 3, sm = 5, md = 7, lg = 11 } },
	}

	for name, appearance in pairs(THEME_APPEARANCE) do
		local theme = shared.themes[name]
		theme.font.family = APPEARANCE_FONTS[appearance.font]
		theme.radius = copyTable(appearance.radius)
		theme.space = copyTable(appearance.space)
		if appearance.type then
			theme.type = copyTable(appearance.type)
		end
	end

	local CORNER_STYLES = {
		Square = { xs = 0, sm = 0, md = 0 },
		Subtle = { xs = 1, sm = 3, md = 5 },
		Rounded = { xs = 6, sm = 9, md = 13 },
		Pill = { xs = 10, sm = 16, md = 22 },
	}
	local DENSITY_STYLES = {
		Compact = { xs = 2, sm = 3, md = 5, lg = 8 },
		Comfortable = { xs = 3, sm = 5, md = 8, lg = 12 },
		Spacious = { xs = 5, sm = 8, md = 12, lg = 18 },
	}
	local TEXT_STYLES = {
		Small = { caption = 10, small = 11, body = 12, title = 13 },
		Normal = { caption = 11, small = 12, body = 13, title = 14 },
		Large = { caption = 12, small = 14, body = 16, title = 18 },
	}

	local function applyAppearanceOptions(spec)
		local options = shared.appearanceOptions
		local family = APPEARANCE_FONTS[options.font]

		if not family and UI.isValidFontFamily(options.font) then
			family = options.font
		end

		if family then
			spec.font.family = family
		end
		for key, value in pairs(CORNER_STYLES[options.corners] or {}) do
			spec.radius[key] = value
		end
		for key, value in pairs(DENSITY_STYLES[options.density] or {}) do
			spec.space[key] = value
		end
		for key, value in pairs(TEXT_STYLES[options.textSize] or {}) do
			spec.type[key] = value
		end
		return spec
	end

	function UI.getTheme()
		return shared.themeName
	end

	-- Return an independent, fully resolved token snapshot for editing/export.
	function UI.getThemeSpec(name)
		local spec = resolveTheme(name)
		return spec and mergeSpec(spec, {}) or nil
	end

	function UI.unregisterTheme(name)
		if type(name) ~= "string" or not shared.themes[name] then
			return false
		end
		shared.themes[name] = nil
		for index, value in ipairs(shared.themeOrder) do
			if value == name then
				table.remove(shared.themeOrder, index)
				break
			end
		end
		notifyThemeListChanged()
		return true
	end

	function UI.getThemes()
		local list = {}

		for index, name in ipairs(shared.themeOrder) do
			list[index] = name
		end

		return list
	end

	function UI.bindTheme(instance, property, key)
		if not instance then
			return instance
		end

		local bindings = shared.themeBindings[instance]

		if not bindings then
			bindings = {}
			shared.themeBindings[instance] = bindings
		end

		for _, binding in ipairs(bindings) do
			if binding.property == property then
				binding.key = key

				return instance
			end
		end

		table.insert(bindings, { property = property, key = key })

		return instance
	end

	-- Pixel distances are ambiguous (e.g. a deliberate 3px toolbar gap may
	-- equal space.xs). Only explicitly bound layout properties follow density.
	function UI.bindSpacing(instance, property, token)
		if not instance or type(property) ~= "string" or UI.tokens.space[token] == nil then
			return instance
		end
		local bindings = shared.themeSpacingBindings[instance]
		if not bindings then
			bindings = {}
			shared.themeSpacingBindings[instance] = bindings
		end
		bindings[property] = token
		pcall(function()
			instance[property] = UDim.new(0, UI.tokens.space[token])
		end)
		return instance
	end

	local function resolveToken(key)
		local value = UI.tokens

		for part in string.gmatch(key, "[^%.]+") do
			if type(value) ~= "table" then
				return nil
			end

			value = value[part]
		end

		return value
	end

	local function applyColorProperty(instance, property, colorMap)
		local ok, value = pcall(function()
			return instance[property]
		end)

		if not ok or typeof(value) ~= "Color3" then
			return
		end

		local mapped = colorMap[packColor(value)]

		if mapped then
			pcall(function()
				instance[property] = mapped
			end)
		end
	end

	local function applyFont(instance, font)
		if not font or not font.family then
			return
		end

		local previousKey = shared.themeFontFaces[instance]

		if previousKey == nil then
			return
		end

		local ok, currentKey = pcall(function()
			return fontFaceKey(instance.FontFace)
		end)

		if not ok or currentKey ~= previousKey then
			shared.themeFontFaces[instance] = nil

			return
		end

		local face = themedFont(font)

		if not face then
			return
		end

		pcall(function()
			instance.FontFace = face
		end)

		shared.themeFontFaces[instance] = fontFaceKey(instance.FontFace)
	end

	local function applyGradient(gradient, colorMap)
		local ok, sequence = pcall(function()
			return gradient.ColorSequence
		end)

		if not ok or typeof(sequence) ~= "ColorSequence" then
			return
		end

		local keypoints = {}

		for index, keypoint in ipairs(sequence.Keypoints) do
			keypoints[index] =
				ColorSequenceKeypoint.new(keypoint.Time, colorMap[packColor(keypoint.Value)] or keypoint.Value)
		end

		pcall(function()
			gradient.ColorSequence = ColorSequence.new(keypoints)
		end)
	end

	local function applyToInstance(instance, maps, radiusMap, typeMap, font)
		if instance == nil then
			return
		end

		if not isAlive(instance) then
			shared.themeObjects[instance] = nil
			shared.themeFontFaces[instance] = nil

			return
		end

		local className = instance.ClassName

		if instance:IsA("GuiObject") then
			applyColorProperty(instance, "BackgroundColor3", maps.background)
			applyColorProperty(instance, "BorderColor3", maps.stroke)
		end

		if instance:IsA("ImageLabel") or instance:IsA("ImageButton") then
			applyColorProperty(instance, "ImageColor3", maps.image)

			if instance.ImageColor3 == Color3.new(1, 1, 1) then
				local image = instance.Image

				if
					type(image) == "string"
					and (string.find(image, "^builtin://") ~= nil or string.find(image, "^data:image/svg") ~= nil)
				then
					instance.ImageColor3 = UI.tokens.color.text
				end
			end
		end

		if instance:IsA("TextLabel") or instance:IsA("TextButton") or instance:IsA("TextBox") then
			applyColorProperty(instance, "TextColor3", maps.text)
			applyColorProperty(instance, "TextStrokeColor3", maps.text)
			applyFont(instance, font)

			local newSize = typeMap[instance.TextSize]

			if newSize then
				pcall(function()
					instance.TextSize = newSize
				end)
			end
		end

		if instance:IsA("TextBox") then
			applyColorProperty(instance, "PlaceholderColor3", maps.placeholder)
			applyColorProperty(instance, "CaretColor3", maps.caret)
			applyColorProperty(instance, "SelectionColor3", maps.selection)
			applyColorProperty(instance, "FocusColor3", maps.focus)
		end

		if instance:IsA("ScrollingFrame") then
			applyColorProperty(instance, "ScrollBarImageColor3", maps.stroke)
		end

		if className == "UICorner" or className == "UISquircle" then
			local property = className == "UISquircle" and "Radius" or "CornerRadius"
			local ok, corner = pcall(function()
				return instance[property]
			end)

			if ok and typeof(corner) == "UDim" and corner.Scale == 0 then
				local role = shared.themeCornerRoles[instance]
				local mapped = nil
				if className == "UISquircle" and UI.squircleRadius then
					if role and UI.tokens.radius[role] then
						mapped = UI.squircleRadius(UI.tokens.radius[role])
					else
						for oldValue, newValue in pairs(radiusMap) do
							if UI.squircleRadius(oldValue) == corner.Offset then
								mapped = UI.squircleRadius(newValue)
								break
							end
						end
					end
				else
					mapped = role and UI.tokens.radius[role] or radiusMap[corner.Offset]
				end
				if mapped ~= nil then
					pcall(function()
						instance[property] = UDim.new(0, mapped)
					end)
				end
			end
		elseif className == "UIStroke" then
			applyColorProperty(instance, "Color", maps.stroke)
		elseif className == "UIShadow" then
			applyColorProperty(instance, "Color3", maps.background)
		elseif className == "UIBackdrop" then
			applyColorProperty(instance, "TintColor3", maps.background)
		elseif className == "UIGradient" then
			applyGradient(instance, maps.background)
		end
	end

	local function remapRecordColor(record, field, map)
		local value = record[field]

		if typeof(value) ~= "Color3" then
			return
		end

		local mapped = map[packColor(value)]

		if mapped then
			record[field] = mapped
		end
	end

	local function applyButtonRecords(maps)
		local colors = UI.tokens.color

		for _, record in ipairs(shared.buttons) do
			local previous = {
				record.color,
				record.hoverColor,
				record.pressedColor,
				record.defaultColor,
				record.defaultHoverColor,
			}

			remapRecordColor(record, "defaultColor", maps.background)
			remapRecordColor(record, "defaultHoverColor", maps.hover)
			remapRecordColor(record, "pressedColor", maps.pressed)

			if record.state == "selected" then
				record.color = colors.selection
				record.hoverColor = colors.selectionHover
			elseif record.state == "accent" then
				record.color = colors.accentSoft
				record.hoverColor = colors.accent
			else
				record.color = record.defaultColor
				record.hoverColor = record.defaultHoverColor
			end

			local current = UI.isAlive(record.gui) and record.gui.BackgroundColor3 or nil
			local known = false

			for _, value in ipairs(previous) do
				if current and current == value then
					known = true

					break
				end
			end

			if known then
				if current == previous[3] then
					record.gui.BackgroundColor3 = record.pressedColor
				elseif current == previous[2] then
					record.gui.BackgroundColor3 = record.hoverColor
				else
					record.gui.BackgroundColor3 = record.color
				end
			end
		end
	end

	local function applyThemeBindings()
		for instance, bindings in pairs(shared.themeBindings) do
			if isAlive(instance) then
				for _, binding in ipairs(bindings) do
					local value = resolveToken(binding.key)
					if value ~= nil then
						pcall(function()
							instance[binding.property] = value
						end)
					end
				end
			end
		end
		for instance, bindings in pairs(shared.themeSpacingBindings) do
			if isAlive(instance) then
				for property, token in pairs(bindings) do
					local pixels = UI.tokens.space[token]
					if pixels ~= nil then
						pcall(function()
							local desired = UDim.new(0, pixels)
							if instance[property] ~= desired then
								instance[property] = desired
							end
						end)
					end
				end
			end
		end
		for instance in pairs(shared.themeBackdropBindings) do
			if isAlive(instance) then
				UI.refreshBackdrop(instance)
			end
		end
		for parent, state in pairs(shared.backdropSurfaces) do
			if isAlive(parent) then
				refreshBackdropSurface(parent, state)
			end
		end
	end

	local function buildColorMaps(oldColors, newColors)
		return {
			background = buildKeyMap(oldColors, newColors, BACKGROUND_KEYS),
			text = buildKeyMap(oldColors, newColors, TEXT_KEYS),
			stroke = buildKeyMap(oldColors, newColors, STROKE_KEYS),
			image = buildKeyMap(oldColors, newColors, IMAGE_KEYS),
			placeholder = buildKeyMap(oldColors, newColors, PLACEHOLDER_KEYS),
			caret = buildKeyMap(oldColors, newColors, CARET_KEYS),
			selection = buildKeyMap(oldColors, newColors, SELECTION_KEYS),
			hover = buildKeyMap(oldColors, newColors, HOVER_KEYS),
			pressed = buildKeyMap(oldColors, newColors, PRESSED_KEYS),
			focus = buildKeyMap(oldColors, newColors, CARET_KEYS),
		}
	end

	local function mapsHaveChanges(maps)
		for _, map in pairs(maps) do
			if next(map) ~= nil then
				return true
			end
		end

		return false
	end

	local function applyThemeDimensions(spec)
		for key, value in pairs(spec.space) do
			UI.tokens.space[key] = value
		end

		for key, value in pairs(spec.radius) do
			UI.tokens.radius[key] = value
		end

		local baseRadius = UI.tokens.radius.md or 6
		UI.tokens.radius.lg = math.floor(baseRadius * 1.5 + 0.5)
		UI.tokens.radius.xl = math.floor(baseRadius * 2.2 + 0.5)

		for key, value in pairs(spec.type) do
			UI.tokens.type[key] = value
		end

		local titleSize = UI.tokens.type.title or 14
		UI.metrics.treeRow = math.clamp(titleSize + 6, 20, 30)
		UI.metrics.propertyRow = math.clamp(titleSize + 8, 22, 32)
		UI.metrics.buttonHeight = math.clamp(titleSize + 10, 24, 34)
		UI.metrics.inputHeight = UI.metrics.buttonHeight

		for key, value in pairs(spec.font) do
			UI.tokens.font[key] = value
		end
		for key, value in pairs(spec.window) do
			UI.tokens.window[key] = value
		end
		for key, value in pairs(spec.backdrop or DEFAULT_BACKDROP) do
			UI.tokens.backdrop[key] = value
		end
		for key, value in pairs(spec.layout or {}) do
			UI.tokens.layout[key] = value
		end
	end

	local installedComponentCodes = {}
	local installedComponentRecord = nil
	local themeComponentError = nil

	local function componentCodeOf(entry)
		if type(entry) == "string" then
			return entry
		end
		if type(entry) == "table" and type(entry.code) == "string" then
			return entry.code
		end

		return ""
	end

	local function componentPathOf(entry)
		if type(entry) == "table" and type(entry.path) == "string" then
			return entry.path
		end

		return ""
	end

	local function componentCodesEqual(a, b)
		for name, code in pairs(a) do
			if b[name] ~= code then
				return false
			end
		end

		for name in pairs(b) do
			if a[name] == nil then
				return false
			end
		end

		return true
	end

	local function effectiveComponentCodes(target)
		local effective = {}

		for name, entry in pairs(target or {}) do
			effective[name] = componentCodeOf(entry)
		end

		return effective
	end

	local function snapshotUI()
		local snapshot = {}

		for key, value in pairs(UI) do
			snapshot[key] = value
		end

		return snapshot
	end

	local function restoreUI(snapshot)
		for key in pairs(UI) do
			if snapshot[key] == nil then
				UI[key] = nil
			end
		end

		for key, value in pairs(snapshot) do
			UI[key] = value
		end
	end

	local function destroyComponentModule(instance)
		if instance then
			pcall(function()
				instance:Destroy()
			end)
		end
	end

	local function unloadThemeComponents()
		local record = installedComponentRecord

		installedComponentRecord = nil
		installedComponentCodes = {}

		if not record then
			return
		end

		restoreUI(record.snapshot)

		for _, module in ipairs(record.modules) do
			destroyComponentModule(module)
		end
	end

	local function mountComponentModule(module)
		local mounted = pcall(function()
			UI.mountSceneHelper(module)
		end)

		if not mounted or module.Parent == nil then
			pcall(function()
				module.Parent = workspace
			end)
		end
	end

	local function readComponentCode(entry)
		local path = componentPathOf(entry)

		if path ~= "" then
			local readOk, data = pcall(function()
				return FilesystemAsync:ReadFile(path)
			end)

			if not readOk or type(data) ~= "string" then
				return nil, "Could not read component file: " .. path
			end

			return data
		end

		return componentCodeOf(entry)
	end

	local function installThemeComponents(target)
		target = target or {}

		local effective = {}
		for name, entry in pairs(target) do
			local code, err = readComponentCode(entry)

			if code == nil then
				themeComponentError = err
				return false, err
			end

			effective[name] = code
		end

		if componentCodesEqual(effective, installedComponentCodes) then
			themeComponentError = nil
			return true
		end

		local names = {}
		for name in pairs(effective) do
			table.insert(names, name)
		end
		table.sort(names)

		local modules = {}
		local installers = {}

		for _, name in ipairs(names) do
			local module = Instance.new("ModuleScript")
			module.Name = "ThemeComponent_" .. name
			module.Source = effective[name]
			mountComponentModule(module)

			local ok, result = pcall(require, module)
			local installer = nil

			if ok then
				if type(result) == "function" then
					installer = result
				elseif type(result) == "table" and type(result.install) == "function" then
					installer = result.install
				end
			end

			if not installer then
				destroyComponentModule(module)

				for _, pending in ipairs(modules) do
					destroyComponentModule(pending)
				end

				themeComponentError = "Theme component '" .. name .. "' failed to load: "
					.. (ok and "chunk must return an install function" or tostring(result))

				return false, themeComponentError
			end

			table.insert(modules, module)
			installers[name] = installer
		end

		unloadThemeComponents()

		local snapshot = snapshotUI()
		local ctx = {
			UI = UI,
			shared = shared,
			tooltipSmoothTowards = tooltipSmoothTowards,
			animations = UI.animations,
			isVisible = function(gui)
				local current = gui

				while current do
					if current:IsA("GuiObject") and not current.Visible then
						return false
					end
					if current:IsA("ScreenGui") then
						return current.Enabled and current.Parent ~= nil
					end
					current = current.Parent
				end

				return false
			end,
		}

		for _, name in ipairs(names) do
			local ok, err = pcall(installers[name], ctx)

			if not ok then
				restoreUI(snapshot)

				for _, module in ipairs(modules) do
					destroyComponentModule(module)
				end

				themeComponentError = "Theme component '" .. name .. "' failed to install: " .. tostring(err)

				return false, themeComponentError
			end
		end

		installedComponentRecord = { modules = modules, snapshot = snapshot }
		installedComponentCodes = effective
		themeComponentError = nil

		return true
	end

	local function targetComponentsFor(spec)
		if not shared.allowThemeCode then
			return {}
		end

		return (spec and spec.components) or {}
	end

	function UI.reloadThemeComponents()
		local spec = resolveTheme(shared.themeName)

		if not spec then
			return false, "unknown theme: " .. tostring(shared.themeName)
		end

		spec = applyAppearanceOptions(spec)

		return installThemeComponents(targetComponentsFor(spec))
	end

	function UI.getThemeComponentError()
		return themeComponentError
	end

	function UI.getThemeComponents()
		local names = {}

		for name in pairs(installedComponentCodes) do
			table.insert(names, name)
		end

		table.sort(names)

		return names
	end

	function UI.areThemeComponentsAllowed()
		return shared.allowThemeCode == true
	end

	local function notifyThemeChanged(name)
		for instance, apply in pairs(shared.layoutRestylers) do
			if isAlive(instance) then
				pcall(apply, UI.tokens.layout)
			else
				shared.layoutRestylers[instance] = nil
			end
		end

		for _, callback in ipairs(shared.themeListeners) do
			pcall(callback, name, UI.tokens)
		end
	end

	local function applyThemeNow(spec, maps, radiusMap, typeMap)
		for key, value in pairs(spec.color) do
			UI.tokens.color[key] = value
		end

		applyThemeDimensions(spec)
		syncLegacyColors()

		for instance in pairs(shared.themeObjects) do
			applyToInstance(instance, maps, radiusMap, typeMap, spec.font)
		end

		applyButtonRecords(maps)
		applyThemeBindings()
	end

	local function finishThemeTransition(notify)
		local transition = shared.themeTransition

		if not transition then
			return
		end

		shared.themeTransition = nil

		if transition.connection then
			transition.connection:Disconnect()
		end

		local maps = buildColorMaps(transition.previous, transition.target)

		for key, value in pairs(transition.target) do
			UI.tokens.color[key] = value
		end

		syncLegacyColors()

		for instance in pairs(shared.themeObjects) do
			applyToInstance(instance, maps, transition.radiusMap, transition.typeMap, transition.font)
		end

		applyButtonRecords(maps)
		applyThemeBindings()

		if notify then
			notifyThemeChanged(transition.name)
		end
	end

	local function beginThemeTransition(name, spec, old, radiusMap, typeMap)
		local transition = {
			name = name,
			target = spec.color,
			previous = old.color,
			radiusMap = radiusMap,
			typeMap = typeMap,
			font = spec.font,
			elapsed = 0,
			duration = THEME_ANIMATION_DURATION,
		}

		applyThemeDimensions(spec)

		shared.themeName = name
		shared.themeTransition = transition

		local firstStep = true

		transition.connection = RunService.Heartbeat:Connect(function(dt)
			if shared.themeTransition ~= transition then
				return
			end

			transition.elapsed += dt

			local alpha = math.min(transition.elapsed / transition.duration, 1)
			local eased = alpha * alpha * (3 - 2 * alpha)
			local current = {}

			for key, targetValue in pairs(transition.target) do
				local oldValue = old.color[key] or targetValue

				current[key] = oldValue:Lerp(targetValue, eased)
			end

			local maps = buildColorMaps(transition.previous, current)

			for key, value in pairs(current) do
				UI.tokens.color[key] = value
			end

			syncLegacyColors()

			local stepRadiusMap = firstStep and radiusMap or EMPTY_MAP
			local stepTypeMap = firstStep and typeMap or EMPTY_MAP
			local stepFont = firstStep and spec.font or nil

			for instance in pairs(shared.themeObjects) do
				applyToInstance(instance, maps, stepRadiusMap, stepTypeMap, stepFont)
			end

			applyButtonRecords(maps)
			applyThemeBindings()

			transition.previous = current
			firstStep = false

			if alpha >= 1 then
				finishThemeTransition(true)
			end
		end)
	end

	function UI.setTheme(name, instant)
		if name == "System" then
			return false, "system theme is disabled"
		end

		local spec = resolveTheme(name)

		if spec then
			spec = applyAppearanceOptions(spec)
		end

		if not spec then
			return false, "unknown theme: " .. tostring(name)
		end

		finishThemeTransition(false)

		local old = {
			color = copyTable(UI.tokens.color),
			radius = copyTable(UI.tokens.radius),
			type = copyTable(UI.tokens.type),
		}

		if shared.monochrome then
			spec = copyTable(spec)
			spec.color = copyTable(spec.color)
			for key, color in pairs(spec.color) do
				local gray = 0.2126 * color.R + 0.7152 * color.G + 0.0722 * color.B
				spec.color[key] = Color3.new(gray, gray, gray)
			end
		end

		local maps = buildColorMaps(old.color, spec.color)
		local radiusMap = buildNumberMap(old.radius, spec.radius)
		local typeMap = buildNumberMap(old.type, spec.type)

		local layoutChanged = false
		for key, value in pairs(spec.layout or {}) do
			if UI.tokens.layout[key] ~= value then
				layoutChanged = true
				break
			end
		end

		local targetComponents = targetComponentsFor(spec)
		local componentsChanged =
			not componentCodesEqual(effectiveComponentCodes(targetComponents), installedComponentCodes)

		local animate = not instant
			and not layoutChanged
			and not componentsChanged
			and THEME_ANIMATION_DURATION > 0
			and not shared.reduceMotion
			and mapsHaveChanges(maps)
			and next(shared.themeObjects) ~= nil

		if componentsChanged then
			installThemeComponents(targetComponents)
		end

		if not animate then
			applyThemeNow(spec, maps, radiusMap, typeMap)

			shared.themeName = name

			notifyThemeChanged(name)

			return true
		end

		beginThemeTransition(name, spec, old, radiusMap, typeMap)

		return true
	end

	function UI.setAppearanceOption(key, value)
		if shared.appearanceOptions[key] == nil or type(value) ~= "string" then
			return false, "unknown appearance option"
		end
		if value ~= "Theme Default" then
			local options =
				{ font = APPEARANCE_FONTS, corners = CORNER_STYLES, density = DENSITY_STYLES, textSize = TEXT_STYLES }
			if not options[key][value] and not (key == "font" and UI.isValidFontFamily(value)) then
				return false, "unknown appearance value"
			end
		end
		if shared.appearanceOptions[key] ~= value then
			shared.appearanceOptions[key] = value
			UI.setTheme(shared.themeName, true)
		end
		return true
	end

	function UI.getAppearanceOption(key)
		return shared.appearanceOptions[key]
	end

	function UI.registerAppearanceFont(name, family)
		if type(name) ~= "string" or name == "" or #name > 64 or not UI.isValidFontFamily(family) then
			return false, "invalid appearance font"
		end

		APPEARANCE_FONTS[name] = family

		return true
	end

	function UI.getAppearanceFonts()
		local names = {}

		for name in pairs(APPEARANCE_FONTS) do
			table.insert(names, name)
		end

		table.sort(names)

		return names
	end

	function UI.setMonochrome(value)
		if (shared.monochrome == true) ~= value then
			shared.monochrome = value
			UI.setTheme(shared.themeName, true)
		end
	end

	function UI.refreshTheme()
		return UI.setTheme(shared.themeName)
	end

	shared.themeOverride = nil

	function UI.overrideTheme(name)
		if type(name) ~= "string" or name == "" then
			return false, "theme name must be a non-empty string"
		end

		shared.themeOverride = name

		return UI.setTheme(name, true)
	end

	function UI.clearThemeOverride()
		shared.themeOverride = nil
	end

	function UI.getThemeOverride()
		return shared.themeOverride
	end

	function UI.setReduceMotion(value)
		shared.reduceMotion = value == true
		if shared.reduceMotion and shared.themeTransition then
			local transition = shared.themeTransition
			if transition.connection then
				transition.connection:Disconnect()
				transition.connection = nil
			end
			shared.themeTransition = nil
			local maps = buildColorMaps(transition.previous, transition.target)
			for key, val in pairs(transition.target) do
				UI.tokens.color[key] = val
			end
			syncLegacyColors()
			for instance in pairs(shared.themeObjects) do
				applyToInstance(instance, maps, transition.radiusMap, transition.typeMap, transition.font)
			end
			applyButtonRecords(maps)
			applyThemeBindings()
			notifyThemeChanged(transition.name)
		end
	end

	function UI.onThemeChanged(callback)
		if type(callback) ~= "function" then
			error("callback must be a function")
		end

		table.insert(shared.themeListeners, callback)

		return {
			Disconnect = function()
				for index, value in ipairs(shared.themeListeners) do
					if value == callback then
						table.remove(shared.themeListeners, index)

						break
					end
				end
			end,
		}
	end

	UI.layoutVariants = {
		window = { "tabbed", "docktab", "flatbar" },
		tabs = { "fillet", "flat", "underline" },
		button = { "filled", "flat", "outline" },
		input = { "boxed", "inset", "underline" },
		group = { "card", "flat", "bare" },
		property = { "split", "stacked" },
		windowControls = { "auto", "right", "left", "hidden" },
		windowDrag = { "auto", "grip", "header", "both", "none" },
		windowBorder = { "auto", "full", "bottom", "none" },
		windowShadow = { "auto", "on", "off" },
		windowRadius = { "auto", "square", "rounded" },
		titleAlign = { "auto", "left", "center" },
		headerHeight = { "auto", "compact", "standard", "spacious" },
	}

	local LAYOUT_DEFAULTS = {
		window = "tabbed",
		tabs = "fillet",
		button = "filled",
		input = "boxed",
		group = "card",
		property = "split",
		windowControls = "auto",
		windowDrag = "auto",
		windowBorder = "auto",
		windowShadow = "auto",
		windowRadius = "auto",
		titleAlign = "auto",
		headerHeight = "auto",
	}

	function UI.variant(key)
		return UI.tokens.layout[key] or LAYOUT_DEFAULTS[key]
	end

	function UI.registerLayoutRestyler(instance, apply)
		if not instance or type(apply) ~= "function" then
			return {
				Disconnect = function() end,
			}
		end

		shared.layoutRestylers[instance] = apply

		instance.Destroying:Connect(function()
			if shared.layoutRestylers[instance] == apply then
				shared.layoutRestylers[instance] = nil
			end
		end)

		return {
			Disconnect = function()
				if shared.layoutRestylers[instance] == apply then
					shared.layoutRestylers[instance] = nil
				end
			end,
		}
	end

	local function trackTree(root)
		if not root then
			return
		end

		for _, descendant in ipairs(root:GetDescendants()) do
			UI.track(descendant)
		end

		if shared.trackedRoots[root] then
			return
		end

		shared.trackedRoots[root] = true

		pcall(function()
			root.DescendantAdded:Connect(function(descendant)
				UI.track(descendant)
			end)
		end)
	end

	function UI.trackRoot(root)
		pcall(trackTree, root)

		return root
	end

	UI.setTheme("Dark")
end

function UI.keepSceneHelper(instance)
	local ok, project, keep = pcall(function()
		local service = game:GetService("Project")
		return service, service.KeepEditorSceneHelper
	end)
	if ok and type(keep) == "function" and keep(project, instance) then
		return
	end
	instance.Archivable = false
	instance.CanReplicate = false
end

-- Studio-owned 3D helpers live together in Workspace, but never appear in
-- Explorer or in saved/replicated game content. Keep the exact instance as the
-- identity: user-created folders with the same name are ordinary game objects.
local editorSceneFolder

function UI.editorSceneFolder()
	if not editorSceneFolder or editorSceneFolder.Parent ~= workspace then
		editorSceneFolder = Instance.new("Folder")
		editorSceneFolder.Name = "__KinemiumEditorHelpers"
		UI.keepSceneHelper(editorSceneFolder)
		editorSceneFolder.Parent = workspace
	end
	return editorSceneFolder
end

function UI.isEditorSceneObject(instance)
	return instance ~= nil
		and editorSceneFolder ~= nil
		and (instance == editorSceneFolder or instance:IsDescendantOf(editorSceneFolder))
end

function UI.mountSceneHelper(instance)
	UI.keepSceneHelper(instance)
	instance.Parent = UI.editorSceneFolder()
	return instance
end

function UI.findSceneHelper(name)
	return UI.editorSceneFolder():FindFirstChild(name)
end

function UI.isAlive(gui)
	return isAlive(gui)
end

function UI.forgetButtons(container)
	if container == nil then
		return
	end

	local retained = {}

	for _, item in ipairs(shared.buttons) do
		local gui = item.gui

		if gui ~= nil and gui ~= container and UI.isAlive(gui) and not gui:IsDescendantOf(container) then
			table.insert(retained, item)
		else
			item.destroyed = true
		end
	end

	shared.buttons = retained
end

function UI.clear(parent, keep)
	local doomedChildren = {}
	local doomed = {}

	for _, child in ipairs(parent:GetChildren()) do
		local decoration = child:IsA("UICorner")
			or child:IsA("UISquircle")
			or child:IsA("UIStroke")
			or child:IsA("UIShadow")
			or child:IsA("UIBackdrop")

		if not decoration and (not keep or not keep[child]) then
			table.insert(doomedChildren, child)

			doomed[child] = true

			for _, descendant in ipairs(child:GetDescendants()) do
				doomed[descendant] = true
			end
		end
	end

	local retained = {}

	for _, item in ipairs(shared.buttons) do
		local gui = item.gui

		if gui ~= nil and not doomed[gui] and UI.isAlive(gui) then
			table.insert(retained, item)
		else
			item.destroyed = true
		end
	end

	shared.buttons = retained

	for _, child in ipairs(doomedChildren) do
		child:Destroy()
	end
end

local function pointInside(gui, point)
	local position, size = gui.AbsolutePosition, gui.AbsoluteSize

	return position
		and size
		and point.X >= position.X
		and point.Y >= position.Y
		and point.X <= position.X + size.X
		and point.Y <= position.Y + size.Y
end

UI.pointInside = pointInside

local nextComponentBindingId = 0

local function copyProps(props)
	local copy = {}

	for key, value in pairs(props or {}) do
		copy[key] = value
	end

	return copy
end

local function mergeProps(component, props)
	local merged = shared.componentOverrides[component]

	if not merged then
		merged = {}
		shared.componentOverrides[component] = merged
	end

	for key, value in pairs(props) do
		merged[key] = value
	end

	return merged
end

local function dispatchComponentRefresh(component)
	local merged = shared.componentOverrides[component] or {}
	local bindings = shared.componentBindings[component]
	local updated = 0

	if bindings then
		for _, apply in pairs(bindings) do
			local ok = pcall(apply, merged, component)

			if ok then
				updated += 1
			end
		end
	end

	return updated
end

function UI.onComponentRefresh(component, apply)
	assert(type(component) == "string" and component ~= "", "component must be a non-empty string")
	assert(type(apply) == "function", "apply must be a function")

	nextComponentBindingId += 1

	local token = nextComponentBindingId
	local bindings = shared.componentBindings[component]

	if not bindings then
		bindings = {}
		shared.componentBindings[component] = bindings
	end

	bindings[token] = apply

	if shared.componentOverrides[component] then
		pcall(apply, shared.componentOverrides[component], component)
	end

	return {
		Disconnect = function()
			local current = shared.componentBindings[component]

			if current then
				current[token] = nil
			end
		end,
	}
end

function UI.setComponentProps(component, props)
	assert(type(component) == "string" and component ~= "", "component must be a non-empty string")
	assert(type(props) == "table", "props must be a table")

	mergeProps(component, props)

	return dispatchComponentRefresh(component)
end

function UI.getComponentProps(component)
	return copyProps(shared.componentOverrides[component])
end

function UI.clearComponentProps(component)
	shared.componentOverrides[component] = nil

	return dispatchComponentRefresh(component)
end

function UI.refreshComponent(component, props)
	if type(component) ~= "string" or component == "" then
		return 0
	end

	if type(props) == "table" then
		mergeProps(component, props)
	end

	return dispatchComponentRefresh(component)
end

function UI.getComponentNames()
	local names, seen = {}, {}

	for name in pairs(shared.componentBindings) do
		if not seen[name] then
			seen[name] = true
			table.insert(names, name)
		end
	end

	for name in pairs(shared.componentOverrides) do
		if not seen[name] then
			seen[name] = true
			table.insert(names, name)
		end
	end

	table.sort(names)

	return names
end

function UI.refreshComponents()
	local updated = 0

	for _, component in ipairs(UI.getComponentNames()) do
		updated += dispatchComponentRefresh(component)
	end

	return updated
end

local componentModules = {
	require("./Components/corner"),
	require("./Components/backdrop"),
	require("./Components/stroke"),
	require("./Components/frame"),
	require("./Components/prompt"),
	require("./Components/range_slider"),
	require("./Components/point2d"),
	require("./Components/label"),
	require("./Components/image"),
	require("./Components/property"),
	require("./Components/toast"),
	require("./Components/menu_bar"),
	require("./Components/button"),
	require("./Components/icon_button"),
	require("./Components/graph"),
	require("./Components/flamegraph"),
	require("./Components/color_picker"),
	require("./Components/sequence_editor"),
	require("./Components/separator"),
	require("./Components/group"),
	require("./Components/tree_view"),
	require("./Components/window"),
	require("./Components/input"),
	require("./Components/dropdown"),
	require("./Components/checkbox"),
	require("./Components/radio"),
	require("./Components/radio_group"),
	require("./Components/switch"),
	require("./Components/slider"),
	require("./Components/progress_bar"),
	require("./Components/section_header"),
	require("./Components/badge"),
	require("./Components/card"),
	require("./Components/alert"),
	require("./Components/empty"),
	require("./Components/popover"),
	require("./Components/skeleton"),
	require("./Components/spinner"),
	require("./Components/avatar"),
	require("./Components/scroll_area"),
	require("./Components/toggle_group"),
	require("./Components/command"),
	require("./Components/root"),
	require("./Components/context_menu"),
	require("./Components/widget_overlay"),
	require("./Components/context_menu_overlay"),
	require("./Components/root_overlay"),
	require("./Components/topbar_button"),
	require("./Components/button_list"),
	require("./Components/tooltip"),
	require("./Components/collapsible"),
	require("./Components/tabs"),
	require("./Components/iconbuttongroup"),
}

local components = {
	UI = UI,
	shared = shared,
	tooltipSmoothTowards = tooltipSmoothTowards,
	animations = require("./animation_scheduler")(RunService.Heartbeat),
	isVisible = function(gui)
		local current = gui
		while current do
			if current:IsA("GuiObject") and not current.Visible then
				return false
			end
			if current:IsA("ScreenGui") then
				return current.Enabled and current.Parent ~= nil
			end
			current = current.Parent
		end
		return false
	end,
}
UI.animations = components.animations

for _, install in ipairs(componentModules) do
	install(components)
end

function UI.confirm(title, message, action, options)
	options = options or {}
	local _, _, controller = UI.prompt({
		variant = options.variant or "alert",
		title = title,
		description = message,
		modal = true,
		destroyOnClose = true,
		dismissible = options.dismissible,
		buttons = {
			{ id = "cancel", text = options.cancelText or "Cancel" },
			{
				id = "confirm",
				text = options.confirmText or options.actionText or "Confirm",
				role = options.destructive == false and "primary" or (options.role or "danger"),
				callback = action,
			},
		},
	})
	controller:Open()
end

function UI.shared()
	return shared
end

UI.history = require("@internal/change_history")

local StudioAvailable, Studio = pcall(function()
	return game:GetService("Studio")
end)
if StudioAvailable and Studio then
	-- Restore validated custom themes before applying the selected theme name.
	require("@internal/theme_store")(UI)

	local function applyStudioPreference(key)
		if key == "widgetBackdrops" then
			UI.setWidgetBackdrops(Studio:GetSetting(key, false) == true)
		elseif key == "monochrome" then
			UI.setMonochrome(Studio:GetSetting(key, false) == true)
		elseif key == "reduceMotion" then
			UI.setReduceMotion(Studio:GetSetting(key, false) == true)
		elseif key == "appearanceFont" then
			UI.setAppearanceOption("font", Studio:GetSetting(key, "Theme Default"))
		elseif key == "appearanceCorners" then
			UI.setAppearanceOption("corners", Studio:GetSetting(key, "Theme Default"))
		elseif key == "appearanceDensity" then
			UI.setAppearanceOption("density", Studio:GetSetting(key, "Theme Default"))
		elseif key == "appearanceTextSize" then
			UI.setAppearanceOption("textSize", Studio:GetSetting(key, "Theme Default"))
		elseif key == "diagnostics" then
			shared.scriptDiagnostics = Studio:GetSetting(key, true) ~= false
		elseif key == "theme" then
			local value = Studio:GetSetting(key, "Dark")
			if type(value) == "string" and value ~= "" then
				shared.themeOverride = nil
				UI.setTheme(value)
			end
		elseif key == "allowThemeCode" then
			shared.allowThemeCode = Studio:GetSetting(key, false) == true
			UI.reloadThemeComponents()
		end
	end

	if Studio.SettingChanged then
		shared._StudioSettingConn = Studio.SettingChanged:Connect(applyStudioPreference)
	end
	for _, key in ipairs({
		"reduceMotion",
		"diagnostics",
		"widgetBackdrops",
		"theme",
		"monochrome",
		"appearanceFont",
		"appearanceCorners",
		"appearanceDensity",
		"appearanceTextSize",
		"allowThemeCode",
	}) do
		applyStudioPreference(key)
	end
end

return UI
