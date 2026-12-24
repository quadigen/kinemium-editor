if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("./editor_ui")
local Preferences = require("@internal/preferences")
local Playtest = require("@internal/playtest")
local CodeEditor = require("@internal/code_editor")
local docker = require("@internal/docker")
local UIEditor = require("@internal/ui_editor")
local material_editor = require("@internal/material_editor")
local MultiTransform = require("@internal/multi_transform")
local ClothSelection = require("@internal/cloth_selection")
local SelectionActions = require("@internal/viewport_selection_actions")
local PathTracer = require("@internal/path_tracer")
local picker = require("@internal/picker")

local StudioThemeService = game:GetService("StudioThemeService")
local theme = StudioThemeService.SelectedTheme
local ProfilerService = game:GetService("ProfilerService")
local TextService = game:GetService("TextService")
local Selection = game:GetService("Selection")
local PlaytestService = game:GetService("PlaytestService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local colors = UI.tokens.color
local tokens = UI.tokens

local iconRoot = "builtin://icons/"

local panel, content, header, controls =
	UI.window("Viewport", UI.paneCoordinates("ViewportCoordinates").Position, UI.paneCoordinates("ViewportCoordinates").Size, "Viewport", {
		managedLayout = true,
		panelTransparency = 1,
		contentTransparencyWithoutImage = 1,
	})

local chromeHeight = UI.metrics.windowHeader + 1

local root = UI.root()
local rootOverlay = UI.RootOverlay()

local scriptLayer = UI.create("ScreenGui", {
	Name = "ScriptEditorLayer",
	DisplayOrder = 1000,
	IgnoreGuiInset = true,
}, game.CoreGui)

shared.ScriptLayer = scriptLayer

scriptLayer.RenderOnTop = true

local scriptRoot = UI.frame(scriptLayer, UDim2.new(), UDim2.new(), tokens.color.canvas)

scriptRoot.Name = "ScriptEditorRoot"
scriptRoot.BackgroundTransparency = 1
scriptRoot.Visible = false

local function getViewportPosition()
	return UDim2.new(
		panel.Position.X.Scale,
		panel.Position.X.Offset,
		panel.Position.Y.Scale,
		panel.Position.Y.Offset + chromeHeight
	)
end

local function getViewportSize()
	return UDim2.new(panel.Size.X.Scale, panel.Size.X.Offset, panel.Size.Y.Scale, panel.Size.Y.Offset - chromeHeight)
end

local viewportRoot = UI.frame(root, getViewportPosition(), getViewportSize(), tokens.color.canvas)

viewportRoot.Name = "ViewportRoot"
viewportRoot.BackgroundTransparency = 1

local viewportOverlay = UI.frame(rootOverlay, getViewportPosition(), getViewportSize(), tokens.color.canvas)

viewportOverlay.Name = "ViewportOverlay"
viewportOverlay.BackgroundTransparency = 1
viewportOverlay.ClipsDescendants = true

local pathTracerLayer = UI.create("Frame", {
	Name = "PathTracerLayer",
	Size = UDim2.fromScale(1, 1),
	BackgroundTransparency = 1,
	ClipsDescendants = true,
	Visible = false,
	ZIndex = 0,
}, viewportOverlay)

local dropHighlight = UI.frame(viewportOverlay, UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1), colors.accent)

dropHighlight.Name = "DropHighlight"
dropHighlight.BackgroundTransparency = 0.92
dropHighlight.Active = false
dropHighlight.Visible = false
dropHighlight.ZIndex = 50

UI.stroke(dropHighlight, colors.accent, 2, 0.2)

local activeTool = renderer.Dimension == "2D" and "Select" or "Move"
local snapEnabled = true
local selectionTool

local handles = Instance.new("Handles")
handles.Name = "ViewportHandles"
handles.Snap = 0 -- Sub-stud precision by default; grid snapping is opt-in
UI.mountSceneHelper(handles)

local arcHandles = Instance.new("ArcHandles")
arcHandles.Name = "ViewportArcHandles"
arcHandles.Snap = 30
UI.mountSceneHelper(arcHandles)

local viewportSettings = {}
for _, key in ipairs({
	"viewportGrid",
	"viewportAxes",
	"viewportGizmos",
	"viewportSelectionOutline",
	"viewportCameraControls",
}) do
	Preferences.observe(key, function(value)
		viewportSettings[key] = value
	end)
end

local function selectedTransformTarget(allowAttachment)
	local selected = Selection:Get()
	local object = selected and selected[1]
	if
		UI.isAlive(object)
		and (
			object:IsA("Part")
			or object:IsA("SoftBody")
			or object:IsA("MeshPart")
			or object:IsA("Model")
			or (allowAttachment and object:IsA("Attachment"))
		)
	then
		return object
	end
	return nil
end

local SELECTION_BLUE = Color3.fromRGB(0, 170, 255)

-- BoxHandleAdornment targets one BasePart, so model and multi-part selections
-- share a reusable pool of wireframes instead of one model-wide Highlight.
local MAX_SELECTION_BOXES = 256
local selectionBoxes = {}

-- A temporary editor-only pivot lets native Handles manipulate several parts.
local multiProxy
local multiProxyBaseCFrame
local multiProxyBaseSize
local multiSelectionActive = false
if renderer.Dimension == "3D" then
	multiProxy = Instance.new("Part")
	multiProxy.Name = "EditorMultiTransformProxy"
	multiProxy.Size = Vector3.new(0.05, 0.05, 0.05)
	multiProxy.Anchored = true
	multiProxy.Locked = true
	multiProxy.Transparency = 1
	multiProxy.CanCollide = false
	multiProxy.CanTouch = false
	multiProxy.CanQuery = false
	multiProxy.CastShadow = false
	UI.mountSceneHelper(multiProxy)
end

local function refreshMultiProxy(parts)
	if not multiProxy or handles.Dragging or arcHandles.Dragging then
		return
	end
	local center, size = MultiTransform.bounds(parts)
	if center then
		multiProxy.CFrame = CFrame.new(center)
		multiProxy.Size = size
		multiProxyBaseCFrame = multiProxy.CFrame
		multiProxyBaseSize = size
	end
end

local function updateSelectionBoxes(selected, enabled)
	local parts = {}
	local seen = {}
	if enabled then
		for _, instance in ipairs(selected) do
			if UI.isAlive(instance) then
				local function addPart(part)
					if
						#parts < MAX_SELECTION_BOXES
						and not seen[part]
						and (part:IsA("BasePart") or part:IsA("Cloth"))
						and UI.isAlive(part)
					then
						seen[part] = true
						table.insert(parts, part)
					end
				end
				addPart(instance)
				if #parts < MAX_SELECTION_BOXES then
					for _, descendant in ipairs(instance:GetDescendants()) do
						addPart(descendant)
						if #parts >= MAX_SELECTION_BOXES then
							break
						end
					end
				end
			end
			if #parts >= MAX_SELECTION_BOXES then
				break
			end
		end
	end
	for i = 1, #parts do
		if not selectionBoxes[i] then
			local box = Instance.new("BoxHandleAdornment")
			box.Name = "EditorSelectionBox"
			box.Color3 = SELECTION_BLUE
			box.Enabled = false
			UI.mountSceneHelper(box)
			selectionBoxes[i] = box
		end
	end
	for i, box in ipairs(selectionBoxes) do
		box.Adornee = parts[i]
		box.Enabled = parts[i] ~= nil
	end
end

local function updateGizmos()
	local moving = activeTool == "Move"
	handles.Snap = Preferences.get("moveGridSnap") and (tonumber(Preferences.get("moveGridSize")) or 1) or 0
	arcHandles.Snap = Preferences.get("rotationGridSnap") and (tonumber(Preferences.get("rotationGridSize")) or 30) or 0
	local resizing = activeTool == "Size"
	local rotating = activeTool == "Rotate"
	local selected = Selection:Get() or {}
	local is3D = renderer.Dimension == "3D" and not picker.isActive()
	local enabled = is3D and selectionTool == nil
	local multiParts = if enabled and #selected > 1 then MultiTransform.collect(selected) else {}
	multiSelectionActive = enabled and #selected > 1 and #multiParts > 1
	if multiSelectionActive then
		refreshMultiProxy(multiParts)
	end
	local adornee
	if enabled then
		adornee = if multiSelectionActive then multiProxy else selectedTransformTarget(moving)
	end
	updateSelectionBoxes(selected, enabled and viewportSettings.viewportSelectionOutline)

	handles.Adornee = adornee
	arcHandles.Adornee = if rotating then adornee else nil
	handles.Visible = is3D and adornee ~= nil and (moving or resizing) and viewportSettings.viewportGizmos
	arcHandles.Visible = is3D and adornee ~= nil and rotating and viewportSettings.viewportGizmos

	if moving then
		handles.Style = Enum.HandlesStyle.Movement
	elseif resizing then
		handles.Style = Enum.HandlesStyle.Resize
	end
end

local playGroup, playControls = UI.iconButtonGroup(header, UDim2.fromScale(0.5, 0.5), {
	{
		name = "Play",
		icon = iconRoot .. "Play.svg",
		tooltip = "Play",
		key = Enum.KeyCode.F5,
		onClick = function()
			Playtest.start()
		end,
	},
	{ separator = true },
	{
		name = "Stop",
		icon = iconRoot .. "Stop.svg",
		tooltip = "Stop",
		key = Enum.KeyCode.F8,
		onClick = function()
			PlaytestService:Stop()
		end,
	},
	{ separator = true },
	{
		name = "Settings",
		icon = iconRoot .. "Settings.svg",
		tooltip = "Playtest settings",
		toggle = true,
		onClick = function(open) end,
	},
}, {
	anchorPoint = Vector2.new(0.5, 0.5),
	color = tokens.color.surfaceAlt,
	buttonRadius = tokens.radius.xl,
})

local settingsBtn = playControls:GetButton("Settings")

local frame = UI.create("Frame", {
	Name = "PlaytestSettings",
	Position = UDim2.fromOffset(
		settingsBtn.AbsolutePosition.X,
		settingsBtn.AbsolutePosition.Y + settingsBtn.AbsoluteSize.Y + tokens.space.sm
	),
	AnchorPoint = Vector2.new(0.5, 0),
	Size = UDim2.fromOffset(240, 403),
	BackgroundColor3 = tokens.color.popover,
	BorderSizePixel = 0,
	ClipsDescendants = true,
	ZIndex = 40,
	Visible = false,
}, rootOverlay)

local playtestCorner = UI.create("UICorner", {
	CornerRadius = UDim.new(0, tokens.radius.lg or tokens.radius.md),
}, frame)
UI.shared().themeCornerRoles[playtestCorner] = "lg"
UI.backdrop(frame)

local playtestPadding = tokens.space.lg
UI.create("UIPadding", {
	PaddingLeft = UDim.new(0, playtestPadding),
	PaddingRight = UDim.new(0, playtestPadding),
	PaddingTop = UDim.new(0, playtestPadding),
	PaddingBottom = UDim.new(0, playtestPadding),
}, frame)

local settings_layout = Instance.new("UIListLayout")
settings_layout.FillDirection = Enum.FillDirection.Vertical
settings_layout.HorizontalAlignment = Enum.HorizontalAlignment.Left
settings_layout.VerticalAlignment = Enum.VerticalAlignment.Top
settings_layout.SortOrder = Enum.SortOrder.LayoutOrder
settings_layout.Padding = UDim.new(0, tokens.space.xs)
settings_layout.Parent = frame

local playtestRowOrder = 0

local function playtestCheckbox(label, key)
	playtestRowOrder += 1

	local container, controller = UI.checkbox(
		frame,
		label,
		UDim2.fromOffset(0, 0),
		Preferences.get(key) == true,
		function(value)
			Preferences.set(key, value)
		end,
		{ size = UDim2.new(1, 0, 0, UI.metrics.propertyRow) }
	)
	container.LayoutOrder = playtestRowOrder

	Preferences.observe(key, function(value)
		controller:SetValue(value == true, true)
	end)

	return controller
end

playtestRowOrder += 1

local modeLabel = UI.label(
	frame,
	"Mode",
	UDim2.fromOffset(0, 0),
	UDim2.new(1, 0, 0, 16),
	tokens.type.caption,
	tokens.color.muted
)
modeLabel.LayoutOrder = playtestRowOrder

playtestRowOrder += 1

local modeButton, _, modeController = UI.dropdown(
	frame,
	Preferences.get("playtestMode"),
	UDim2.fromOffset(0, 0),
	UDim2.new(1, 0, 0, UI.metrics.inputHeight),
	nil,
	{
		items = { "Local Server", "Server", "Client" },
		onChanged = function(value)
			Preferences.set("playtestMode", value)
		end,
	}
)
modeButton.LayoutOrder = playtestRowOrder

Preferences.observe("playtestMode", function(value)
	modeController:SetValue(value, true)
end)

playtestCheckbox("Single Player", "playtestSingleplayer")
playtestCheckbox("Headless Server", "playtestHeadlessServer")
playtestCheckbox("Headless Client", "playtestHeadlessClient")
playtestCheckbox("Pause on Error", "playtestPauseOnError")
playtestCheckbox("Clear Output on Start", "playtestClearOutput")
playtestCheckbox("Show Playtest Output", "playtestOutput")

local function playtestTextRow(label, key, placeholder, validate)
	playtestRowOrder += 1

	local labelObject = UI.label(
		frame,
		label,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, 16),
		tokens.type.caption,
		tokens.color.muted
	)
	labelObject.LayoutOrder = playtestRowOrder

	playtestRowOrder += 1

	local field = UI.input(
		frame,
		placeholder,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		{ text = tostring(Preferences.get(key) or "") }
	)
	field.LayoutOrder = playtestRowOrder

	field.FocusLost:Connect(function()
		local value = field.Text
		if validate then
			local valid, parsed = validate(value)
			if not valid then
				UI.toast("playtest-settings", { type = "error", title = parsed, duration = 4 })
				field.Text = tostring(Preferences.get(key) or "")
				return
			end
			value = parsed
		end
		Preferences.set(key, value)
	end)

	Preferences.observe(key, function(value)
		if UI.isAlive(field) and not field:IsFocused() then
			field.Text = tostring(value or "")
		end
	end)

	return field
end

playtestTextRow("Address (Client mode)", "playtestAddress", "127.0.0.1", function(value)
	value = string.match(value, "^%s*(.-)%s*$") or ""
	if value == "" then
		return false, "Enter a client address."
	end
	return true, value
end)

playtestTextRow("Port (Client mode)", "playtestPort", "1234", function(value)
	local port = tonumber(value)
	if port == nil or port < 1 or port > 65535 or port % 1 ~= 0 then
		return false, "Port must be between 1 and 65535."
	end
	return true, port
end)

playtestTextRow("Map Path (blank = current scene)", "playtestMapPath", "Optional map path")

playtestTextRow("Client Count (max 8)", "playtestClientCount", "1", function(value)
	local count = tonumber(value)
	if count == nil or count < 1 or count > 8 or count % 1 ~= 0 then
		return false, "Client count must be between 1 and 8."
	end
	return true, count
end)

local playtestFadeAlpha = 0
local playtestFadeTarget = 0
local playtestFadeFrom = 0
local playtestFadeStart = 0
local playtestFades = {}

local function capturePlaytestFades()
	playtestFades = {}

	local function add(obj)
		if obj:IsA("GuiObject") then
			table.insert(
				playtestFades,
				{ obj = obj, prop = "BackgroundTransparency", base = obj.BackgroundTransparency }
			)
		end
		if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
			table.insert(playtestFades, { obj = obj, prop = "TextTransparency", base = obj.TextTransparency })
		end
		if obj:IsA("ImageLabel") or obj:IsA("ImageButton") then
			table.insert(playtestFades, { obj = obj, prop = "ImageTransparency", base = obj.ImageTransparency })
		end
		if obj:IsA("ScrollingFrame") then
			table.insert(
				playtestFades,
				{ obj = obj, prop = "ScrollBarImageTransparency", base = obj.ScrollBarImageTransparency }
			)
		end
		if obj:IsA("UIStroke") then
			table.insert(playtestFades, { obj = obj, prop = "Transparency", base = obj.Transparency })
		end
		if obj:IsA("UIBackdrop") then
			local okBlur, blur = pcall(function()
				return obj.BlurRadius
			end)
			local okTint, tint = pcall(function()
				return obj.TintTransparency
			end)
			if okBlur and type(blur) == "number" then
				table.insert(playtestFades, { obj = obj, prop = "BlurRadius", base = blur, blur = true })
			end
			if okTint and type(tint) == "number" then
				table.insert(playtestFades, { obj = obj, prop = "TintTransparency", base = tint })
			end
		end
	end

	add(frame)
	for _, descendant in ipairs(frame:GetDescendants()) do
		add(descendant)
	end
end

local function applyPlaytestFade(value)
	local eased = value * value * (3 - 2 * value)

	for _, fade in ipairs(playtestFades) do
		if UI.isAlive(fade.obj) then
			pcall(function()
				if fade.blur then
					fade.obj[fade.prop] = fade.base * eased
				else
					fade.obj[fade.prop] = 1 - (1 - fade.base) * eased
				end
			end)
		end
	end
end

capturePlaytestFades()
applyPlaytestFade(0)

local playtestFadeTask = UI.animations.newTask(function()
	if not UI.isAlive(frame) then
		return false
	end

	local reduced = UI.shared and UI.shared().reduceMotion
	local duration = reduced and 0 or (playtestFadeTarget > 0 and 0.22 or 0.15)
	local t = 1
	if duration > 0 then
		t = math.clamp((os.clock() - playtestFadeStart) / duration, 0, 1)
	end

	playtestFadeAlpha = playtestFadeFrom + (playtestFadeTarget - playtestFadeFrom) * t
	applyPlaytestFade(playtestFadeAlpha)

	if t >= 1 and playtestFadeTarget <= 0 then
		frame.Visible = false
		return false
	end

	return t < 1
end)

local function setPlaytestSettingsOpen(open)
	playtestFadeTarget = open and 1 or 0
	playtestFadeFrom = playtestFadeAlpha
	playtestFadeStart = os.clock()

	if open then
		frame.Visible = true
		applyPlaytestFade(playtestFadeAlpha)
	end

	playtestFadeTask:Wake()
end

settingsBtn.Activated:Connect(function()
	setPlaytestSettingsOpen(playtestFadeTarget <= 0)
end)

local worldToScreen2D, screenToWorld2D, getZoom2D, isPanning2D

local function sceneIs2D()
	return workspace.Dimension == Enum.Dimension.D2
end

local uiEditor = UIEditor.new({
	overlay = viewportOverlay,
	canPick = true,
	clearOnEmpty = sceneIs2D,
	contextOnEmpty = sceneIs2D,
	editWorld2D = sceneIs2D,
	worldToScreen = function(point)
		return worldToScreen2D(point)
	end,
	screenToWorld = function(point)
		return screenToWorld2D(point)
	end,
	worldZoom = function()
		return getZoom2D()
	end,
	isPanning = function()
		return isPanning2D()
	end,
	getTool = function()
		return activeTool
	end,
	getSnap = function()
		return snapEnabled
	end,
	snapStep = 4,
	rotateSnap = 15,
	smoothDrag = true,
	guides = true,
	shortcuts = true,
})

local colorPicker
local colorPickerController
local styleControls

local function selectedStyleTarget()
	local first = (Selection:Get() or {})[1]
	if UI.isAlive(first) and first:IsA("Cloth") then
		return first
	end
	return selectedTransformTarget()
end

local function selectedColor()
	local object = selectedStyleTarget()
	if UI.isAlive(object) and (object:IsA("Part") or object:IsA("SoftBody") or object:IsA("MeshPart") or object:IsA("Cloth")) then
		return object.Color
	end
	return Color3.new(1, 1, 1)
end

local function applyColor(color)
	local object = selectedStyleTarget()
	if UI.isAlive(object) and (object:IsA("Part") or object:IsA("SoftBody") or object:IsA("MeshPart") or object:IsA("Cloth")) then
		local previous = object.Color
		if previous ~= color then
			object.Color = color
			UI.history.recordProperty(object, "Color", previous, object.Color, tostring(object) .. "|Color")
		end
	end
end

colorPicker, colorPickerController =
	UI.colorPicker(viewportOverlay, UDim2.fromOffset(48, 99), UI.colorPickerSize and UI.colorPickerSize() or UDim2.fromOffset(252, 458), selectedColor(), applyColor, {
		onConfirm = function()
			if styleControls then
				styleControls:SetActive("Color", false, true)
			end
			colorPicker.Visible = false
		end,
		onCancel = function()
			if styleControls then
				styleControls:SetActive("Color", false, true)
			end
			colorPicker.Visible = false
		end,
	})

-- Transform toolbar (radio group; "Snap" is a toggle inside it in 2D)
local toolButtonSize = Vector2.new(30, UI.metrics.toolbarButton)

local toolItems = {
	{ name = "Select", icon = iconRoot .. "Cursor.svg", tooltip = "Select", key = Enum.KeyCode.One },
	{ name = "Move", icon = iconRoot .. "Move.svg", tooltip = "Move", key = Enum.KeyCode.Two },
	{ name = "Size", icon = iconRoot .. "Size.svg", tooltip = "Resize", key = Enum.KeyCode.Three },
	{ name = "Rotate", icon = iconRoot .. "Rotate.svg", tooltip = "Rotate", key = Enum.KeyCode.Four },
}

if renderer.Dimension == "2D" then
	table.insert(toolItems, { separator = true })
	table.insert(toolItems, {
		name = "Snap",
		icon = iconRoot .. "Snap.svg",
		tooltip = "Toggle Snap",
		toggle = true,
		active = snapEnabled,
	})
end

table.insert(toolItems, { separator = true })
table.insert(toolItems, {
	name = "Settings",
	icon = iconRoot .. "Settings.svg",
	tooltip = "Rendering and viewport settings",
	toggle = true,
})

local toolbar, toolControls =
	UI.iconButtonGroup(viewportOverlay, UDim2.fromOffset(renderer.Dimension == "2D" and 22 or 8, 8), toolItems, {
		name = "TransformToolbar",
		orientation = "vertical",
		mode = "radio",
		selected = activeTool,
		buttonSize = toolButtonSize,
		iconSize = 18,
		buttonRadius = tokens.radius.xl,
		paddingToken = "xs",
		gapToken = "xs",
		animateResize = false,
		color = tokens.color.surface,
		radius = tokens.radius.md,
	})

toolbar.BackgroundTransparency = 0.5

local toolbarBackdrop = UI.backdrop(toolbar)

local styleBar
local materialMenu
local viewportSettingsPanel
local qualityDropdownController
local appliedQualityName
local setViewportSettingsOpen
local viewportSettingsAmount = 0
local viewportSettingsTargetAmount = 0
local viewportSettingsFromAmount = 0
local viewportSettingsAnimStart = 0
local VIEWPORT_SETTINGS_WIDTH = 268
local VIEWPORT_SETTINGS_SLIDE_DURATION = 0.32

local function closeMenus()
	colorPicker.Visible = false

	if materialMenu then
		materialMenu.Visible = false
	end

	if setViewportSettingsOpen then
		setViewportSettingsOpen(false)
	end

	if toolControls then
		toolControls:SetActive("Settings", false, true)
	end

	if styleControls then
		styleControls:SetActive("Material", false, true)
		styleControls:SetActive("Color", false, true)
	end
end

toolControls.Changed:Connect(function(name, value)
	if name == "Snap" then
		snapEnabled = value
		return
	end

	if name == "Settings" then
		if value then
			colorPicker.Visible = false
			if materialMenu then
				materialMenu.Visible = false
			end
			if styleControls then
				styleControls:SetActive("Material", false, true)
				styleControls:SetActive("Color", false, true)
			end
			if setViewportSettingsOpen then
				setViewportSettingsOpen(true)
			end
		elseif setViewportSettingsOpen then
			setViewportSettingsOpen(false)
		end
		return
	end

	activeTool = name
	closeMenus()
	updateGizmos()
end)

if renderer.Dimension == "3D" then
	Preferences.observe("moveGridSnap", function()
		updateGizmos()
	end)
	Preferences.observe("moveGridSize", function()
		updateGizmos()
	end)
	Preferences.observe("rotationGridSnap", function()
		updateGizmos()
	end)
	Preferences.observe("rotationGridSize", function()
		updateGizmos()
	end)
end

local MENU_GAP = 8

if renderer.Dimension == "3D" then
	styleBar, styleControls = UI.iconButtonGroup(viewportOverlay, UDim2.fromOffset(8, 8), {
		{ name = "Material", icon = iconRoot .. "MaterialVariant.svg", tooltip = "Material", toggle = true },
		{ name = "Color", icon = iconRoot .. "ColorEffect.svg", tooltip = "Color", toggle = true },
	}, {
		name = "StyleToolbar",
		orientation = "vertical",
		buttonSize = toolButtonSize,
		iconSize = 18,
		buttonRadius = tokens.radius.xl,
		paddingToken = "xs",
		gapToken = "xs",
		animateResize = false,
		color = tokens.color.surface,
		radius = tokens.radius.md,
	})

	styleBar.BackgroundTransparency = 0.5

	local styleBackdrop = UI.backdrop(styleBar)

	local materialNames = Enum.Material:GetEnumItems()
	local columns, cellWidth, cellHeight, cellGap = 3, 66, 78, 4
	materialMenu = UI.group(viewportOverlay, UDim2.fromOffset(0, 0), UDim2.fromOffset(226, 340), {
		color = tokens.color.surface,
		radius = tokens.radius.md,
	})
	materialMenu.Name = "MaterialMenu"
	materialMenu.Visible = false
	materialMenu.ZIndex = 20

	local list = Instance.new("ScrollingFrame")
	list.Name = "MaterialList"
	list.Position = UDim2.fromOffset(6, 6)
	list.Size = UDim2.new(1, -12, 1, -50)
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 4
	list.ZIndex = materialMenu.ZIndex + 1
	list.ClipsDescendants = true
	list.Parent = materialMenu

	local listLayout = Instance.new("UIGridLayout")
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.CellSize = UDim2.fromOffset(cellWidth, cellHeight)
	listLayout.CellPadding = UDim2.fromOffset(cellGap, cellGap)
	listLayout.Parent = list

	local function applyMaterial(material)
		local parts = {}
		local seen = {}
		for _, object in ipairs(Selection:Get() or {}) do
			local function include(part)
				if part:IsA("BasePart") and not seen[part] then
					seen[part] = true
					table.insert(parts, part)
				end
			end
			include(object)
			if object:IsA("Model") or object:IsA("Folder") then
				for _, descendant in ipairs(object:GetDescendants()) do
					include(descendant)
				end
			end
		end
		if #parts == 0 then
			UI.toast("material-selection", {
				type = "info",
				title = "Select a part",
				message = "Select one or more parts before applying a material.",
			})
			return
		end
		for _, part in ipairs(parts) do
			local old = part.Material
			if old ~= material then
				part.Material = material
				UI.history.recordProperty(part, "Material", old, material, tostring(part) .. "|Material")
			end
		end
		materialMenu.Visible = false
		styleControls:SetActive("Material", false, true)
	end

	for index, material in ipairs(materialNames) do
		local materialName = material.Name
		local button = UI.button(
			list, "", UDim2.fromOffset(0, 0), UDim2.fromOffset(cellWidth, cellHeight),
			function()
				applyMaterial(material)
			end,
			{ color = tokens.color.surfaceAlt, hoverColor = tokens.color.hover,
				radius = tokens.radius.sm, paddingX = 0, border = false }
		)
		button.Name = "Material_" .. materialName
		button.ZIndex = list.ZIndex + 1
		button.LayoutOrder = index
		button.BackgroundTransparency = 0.35
		UI.tooltip(button, "Apply " .. materialName .. " to selected parts", { placement = "right" })

		local preview = Instance.new("ViewportFrame")
		preview.Name = "MaterialPreview"
		preview.Position = UDim2.fromOffset(2, 2)
		preview.Size = UDim2.new(1, -4, 0, 51)
		preview.BackgroundTransparency = 1
		preview.ZIndex = button.ZIndex + 1
		preview.Active = false
		preview.InputSink = false
		preview.Parent = button

		local part = Instance.new("Part")
		part.Size = Vector3.new(3, 3, 3)
		part.Position = Vector3.zero
		part.Anchored = true
		part.Shape = Enum.PartType.Ball
		part.Material = material
		part.Parent = preview

		local camera = Instance.new("Camera")
		camera.FieldOfView = 30
		camera.CFrame = CFrame.lookAt(Vector3.new(0, 0, 7.5), part.Position)
		camera.Parent = preview
		preview.CurrentCamera = camera

		local text = UI.label(
			button, materialName, UDim2.fromOffset(2, 55),
			UDim2.new(1, -4, 0, 19), tokens.type.caption, tokens.color.text
		)
		text.Name = "MaterialName"
		text.ZIndex = button.ZIndex + 2
		text.TextXAlignment = Enum.TextXAlignment.Center
		text.TextTruncate = Enum.TextTruncate.AtEnd
	end

	list.CanvasSize = UDim2.fromOffset(
		0, math.ceil(#materialNames / columns) * (cellHeight + cellGap)
	)

	local createMaterial = UI.button(
		materialMenu, "Create Custom Material",
		UDim2.new(0, 6, 1, -38), UDim2.new(1, -12, 0, 30),
		function()
			materialMenu.Visible = false
			styleControls:SetActive("Material", false, true)
			material_editor.Enable()
		end,
		{ color = tokens.color.surfaceAlt, hoverColor = tokens.color.hover, radius = tokens.radius.sm }
	)
	createMaterial.Name = "CreateCustomMaterial"
	createMaterial.ZIndex = materialMenu.ZIndex + 1
	UI.tooltip(createMaterial, "Open the Material Maker", { placement = "below" })

	styleControls.Changed:Connect(function(name, open)
		if name == "Material" then
			materialMenu.Visible = open
			if open then
				colorPicker.Visible = false
				styleControls:SetActive("Color", false, true)
				if setViewportSettingsOpen then
					setViewportSettingsOpen(false)
				end
				toolControls:SetActive("Settings", false, true)
			end
		elseif name == "Color" then
			colorPicker.Visible = open
			if open then
				colorPickerController:SetColor(selectedColor(), true)
				materialMenu.Visible = false
				styleControls:SetActive("Material", false, true)
				if setViewportSettingsOpen then
					setViewportSettingsOpen(false)
				end
				toolControls:SetActive("Settings", false, true)
			end
		end
	end)
end

local function placeMenu(menu, buttonName)
	if not menu or not styleControls or not menu.Visible then
		return
	end

	local button = styleControls:GetButton(buttonName)
	local origin = viewportOverlay.AbsolutePosition

	local x = styleBar.AbsolutePosition.X - origin.X + styleBar.AbsoluteSize.X + MENU_GAP
	local y = button.AbsolutePosition.Y - origin.Y
	local maxY = viewportOverlay.AbsoluteSize.Y - menu.AbsoluteSize.Y - 8

	menu.Position = UDim2.fromOffset(x, math.max(8, math.min(y, maxY)))
end

local function placeViewportSettingsPanel()
	if not viewportSettingsPanel or viewportSettingsAmount <= 0 then
		return
	end

	if qualityDropdownController then
		local currentName = nil
		pcall(function()
			currentName = game:GetService("Lighting").QualityPreset.Name
		end)
		if currentName and currentName ~= appliedQualityName then
			appliedQualityName = currentName
			qualityDropdownController:SetValue(currentName, true)
		end
	end
end

setViewportSettingsOpen = function(open)
	viewportSettingsTargetAmount = open and 1 or 0
	viewportSettingsFromAmount = viewportSettingsAmount
	viewportSettingsAnimStart = os.clock()

	if open and viewportSettingsPanel then
		viewportSettingsPanel.Visible = true
	end
end

viewportSettingsPanel = UI.create("Frame", {
	Name = "ViewportSettingsPanel",
	Position = UDim2.fromOffset(46, 8),
	Size = UDim2.fromOffset(VIEWPORT_SETTINGS_WIDTH, 404),
	BackgroundColor3 = tokens.color.popover,
	BorderSizePixel = 0,
	ClipsDescendants = true,
	ZIndex = 0,
	Visible = false,
}, viewportOverlay)

local settingsCorner = UI.create("UICorner", {
	CornerRadius = UDim.new(0, tokens.radius.lg or tokens.radius.md),
}, viewportSettingsPanel)
UI.shared().themeCornerRoles[settingsCorner] = "lg"
UI.backdrop(viewportSettingsPanel)

local settingsPadding = tokens.space.lg
UI.create("UIPadding", {
	PaddingLeft = UDim.new(0, settingsPadding),
	PaddingRight = UDim.new(0, settingsPadding),
	PaddingTop = UDim.new(0, settingsPadding),
	PaddingBottom = UDim.new(0, settingsPadding),
}, viewportSettingsPanel)

local settingsScroll = UI.scrollArea(
	viewportSettingsPanel,
	UDim2.fromOffset(0, 0),
	UDim2.new(1, 0, 1, 0),
	{
		padding = false,
		bgTransparency = 1,
		automaticCanvasSize = Enum.AutomaticSize.None,
		scrollingEnabled = true,
		canvasSize = UDim2.new(1, 0, 0, 404),
	}
)
settingsScroll.ZIndex = 31

local settingsContent = UI.create("Frame", {
	Name = "Content",
	Size = UDim2.new(1, 0, 0, 404),
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	ZIndex = 31,
}, settingsScroll)

local settingsPanelLayout = Instance.new("UIListLayout")
settingsPanelLayout.FillDirection = Enum.FillDirection.Vertical
settingsPanelLayout.SortOrder = Enum.SortOrder.LayoutOrder
settingsPanelLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
settingsPanelLayout.Padding = UDim.new(0, tokens.space.sm)
settingsPanelLayout.Parent = settingsContent

local settingsRowOrder = 0
local settingsContentHeight = 0

local function settingsSection(text)
	settingsRowOrder += 1
	settingsContentHeight += 18

	local label = UI.label(
		settingsContent,
		text,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, 18),
		tokens.type.caption,
		tokens.color.muted
	)
	label.LayoutOrder = settingsRowOrder
	pcall(function()
		local font = UI.tokens.font
		label.FontFace = Font.new(font.family, Enum.FontWeight.SemiBold, font.style)
	end)

	return label
end

local function syncRenderSetting(key, value)
	local renderSettings = nil
	pcall(function()
		renderSettings = game:GetService("RenderSettings")
	end)
	if not renderSettings then
		return
	end

	pcall(function()
		if key == "vsync" then
			renderSettings.VSync = value == true
		elseif key == "potato" then
			renderSettings.Potato = value == true
		elseif key == "maxFPS" then
			if value == "Unlimited" then
				renderSettings.MaxFPS = 0
			else
				local fps = tonumber(string.match(tostring(value), "%d+"))
				if fps ~= nil then
					renderSettings.MaxFPS = fps
				end
			end
		end
	end)
end

local function settingsCheckbox(label, key)
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.propertyRow

	local container, controller = UI.checkbox(
		settingsContent,
		label,
		UDim2.fromOffset(0, 0),
		Preferences.get(key) == true,
		function(value)
			Preferences.set(key, value)
			syncRenderSetting(key, value)
		end,
		{ size = UDim2.new(1, 0, 0, UI.metrics.propertyRow) }
	)
	container.LayoutOrder = settingsRowOrder

	Preferences.observe(key, function(value)
		controller:SetValue(value == true, true)
	end)

	return controller
end

local function settingsDropdown(label, items, key)
	settingsSection(label)
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.inputHeight

	local button, _, controller = UI.dropdown(
		settingsContent,
		Preferences.get(key),
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		nil,
		{
			items = items,
			onChanged = function(value)
				Preferences.set(key, value)
				syncRenderSetting(key, value)
			end,
		}
	)
	button.LayoutOrder = settingsRowOrder

	Preferences.observe(key, function(value)
		controller:SetValue(value, true)
	end)

	return controller
end

settingsSection("Rendering")

local qualityPresets = nil
pcall(function()
	qualityPresets = {
		Low = Enum.QualityPreset.Low,
		Medium = Enum.QualityPreset.Medium,
		High = Enum.QualityPreset.High,
		Ultra = Enum.QualityPreset.Ultra,
	}
end)

if qualityPresets then
	settingsSection("Quality Preset")
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.inputHeight

	local currentQuality = "Medium"
	pcall(function()
		currentQuality = game:GetService("Lighting").QualityPreset.Name
	end)

	local qualityButton, _, createdQualityController = UI.dropdown(
		settingsContent,
		currentQuality,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		nil,
		{
			items = { "Low", "Medium", "High", "Ultra" },
			onChanged = function(value)
				local preset = qualityPresets[value]
				local ok = preset ~= nil
					and pcall(function()
						game:GetService("Lighting").QualityPreset = preset
					end)
				if not ok then
					UI.toast("viewport-quality", { type = "error", title = "Could not apply quality preset" })
				else
					appliedQualityName = value
				end
			end,
		}
	)
	qualityButton.LayoutOrder = settingsRowOrder
	qualityDropdownController = createdQualityController
	appliedQualityName = currentQuality
end

settingsDropdown("Renderer Backend", { "Vulkan", "OpenGL" }, "rendererBackend")
settingsDropdown("Max Frame Rate", { "30 FPS", "60 FPS", "120 FPS", "240 FPS", "Unlimited" }, "maxFPS")
settingsDropdown(
	"Unfocused Frame Rate",
	{ "5 FPS", "10 FPS", "15 FPS", "30 FPS", "60 FPS", "120 FPS", "Unlimited" },
	"unfocusedFPS"
)
settingsCheckbox("VSync", "vsync")
settingsCheckbox("Potato Mode", "potato")

syncRenderSetting("vsync", Preferences.get("vsync"))
syncRenderSetting("potato", Preferences.get("potato"))
syncRenderSetting("maxFPS", Preferences.get("maxFPS"))

local function lightingPropertyExists(property)
	local ok, value = pcall(function()
		return game:GetService("Lighting")[property]
	end)
	return ok and value ~= nil
end

local function lightingTextValue(value)
	if type(value) == "string" then
		return value
	end
	if type(value) == "boolean" then
		return value and "On" or "Off"
	end
	if type(value) == "number" then
		return tostring(value)
	end

	local name = nil
	pcall(function()
		name = value.Name
	end)
	return name
end

local function setLightingProperty(property, value)
	local lighting = game:GetService("Lighting")
	local ok = pcall(function()
		lighting[property] = value
	end)
	if ok then
		return true
	end

	if type(value) == "string" and (value == "On" or value == "Off") then
		ok = pcall(function()
			lighting[property] = value == "On"
		end)
		if ok then
			return true
		end
	end

	local enumValue = nil
	pcall(function()
		enumValue = Enum[property][value]
	end)
	if enumValue ~= nil then
		ok = pcall(function()
			lighting[property] = enumValue
		end)
		if ok then
			return true
		end
	end

	return false
end

local function lightingDropdown(label, property, items)
	if not lightingPropertyExists(property) then
		return nil
	end

	settingsSection(label)
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.inputHeight

	local current = nil
	pcall(function()
		current = lightingTextValue(game:GetService("Lighting")[property])
	end)
	if current == nil or not table.find(items, current) then
		current = items[1]
	end

	local button = UI.dropdown(
		settingsContent,
		current,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		nil,
		{
			items = items,
			onChanged = function(value)
				local toWrite = value
				local numeric = tonumber(value)
				if numeric ~= nil then
					local isNumber = false
					pcall(function()
						isNumber = type(game:GetService("Lighting")[property]) == "number"
					end)
					if isNumber then
						toWrite = numeric
					end
				end

				if not setLightingProperty(property, toWrite) then
					UI.toast("viewport-lighting", { type = "error", title = "Could not apply " .. label })
				end
			end,
		}
	)
	button.LayoutOrder = settingsRowOrder

	return button
end

local function lightingBoolCheckbox(label, property)
	if not lightingPropertyExists(property) then
		return nil
	end

	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.propertyRow

	local current = false
	pcall(function()
		current = game:GetService("Lighting")[property] == true
	end)

	local container, controller = UI.checkbox(
		settingsContent,
		label,
		UDim2.fromOffset(0, 0),
		current,
		function(value)
			if not setLightingProperty(property, value) then
				UI.toast("viewport-lighting", { type = "error", title = "Could not apply " .. label })
				controller:SetValue(not value, true)
			end
		end,
		{ size = UDim2.new(1, 0, 0, UI.metrics.propertyRow) }
	)
	container.LayoutOrder = settingsRowOrder

	return controller
end

local function findLightingEffect(className)
	local found = nil
	pcall(function()
		found = game:GetService("Lighting"):FindFirstChild(className)
	end)
	return found
end

local function ensureLightingEffect(className)
	local found = findLightingEffect(className)
	if found then
		return found
	end

	local created = nil
	local ok = pcall(function()
		created = Instance.new(className)
		created.Parent = game:GetService("Lighting")
	end)
	if not ok then
		return nil
	end
	return created
end

local function lightingEffectCheckbox(label, className)
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.propertyRow

	local effect = findLightingEffect(className)
	local current = false
	if effect then
		pcall(function()
			current = effect.Enabled ~= false
		end)
	end

	local container, controller = UI.checkbox(
		settingsContent,
		label,
		UDim2.fromOffset(0, 0),
		current,
		function(value)
			local instance = ensureLightingEffect(className)
			if not instance then
				UI.toast("viewport-lighting", { type = "error", title = "Could not apply " .. label })
				controller:SetValue(not value, true)
				return
			end

			local ok = pcall(function()
				instance.Enabled = value
			end)
			if not ok then
				UI.toast("viewport-lighting", { type = "error", title = "Could not apply " .. label })
				controller:SetValue(not value, true)
			end
		end,
		{ size = UDim2.new(1, 0, 0, UI.metrics.propertyRow) }
	)
	container.LayoutOrder = settingsRowOrder

	return controller
end

local function antiAliasingRow()
	settingsSection("Anti-Aliasing")
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.inputHeight

	local current = "Off"
	local effect = findLightingEffect("AntiAliasingEffect")
	if effect then
		local fxaa, taa, msaa, enabled = false, false, false, true
		pcall(function()
			fxaa = effect.FXAA == true
			taa = effect.TAA == true
			msaa = effect.MSAA == true
			enabled = effect.Enabled ~= false
		end)
		if enabled then
			if fxaa then
				current = "FXAA"
			elseif taa then
				current = "TAA"
			elseif msaa then
				current = "MSAA"
			end
		end
	end

	local button = UI.dropdown(
		settingsContent,
		current,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		nil,
		{
			items = { "Off", "FXAA", "TAA", "MSAA" },
			onChanged = function(value)
				local instance = ensureLightingEffect("AntiAliasingEffect")
				if not instance then
					UI.toast("viewport-lighting", { type = "error", title = "Could not apply Anti-Aliasing" })
					return
				end

				local ok = pcall(function()
					instance.FXAA = value == "FXAA"
					instance.TAA = value == "TAA"
					instance.MSAA = value == "MSAA"
					instance.Enabled = value ~= "Off"
				end)
				if not ok then
					UI.toast("viewport-lighting", { type = "error", title = "Could not apply Anti-Aliasing" })
				end
			end,
		}
	)
	button.LayoutOrder = settingsRowOrder

	return button
end

local function presentModeRow()
	local renderSettings = nil
	pcall(function()
		renderSettings = game:GetService("RenderSettings")
	end)
	if not renderSettings then
		return nil
	end

	settingsSection("Present Mode")
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.inputHeight

	local current = "Default"
	pcall(function()
		local value = renderSettings.PresentMode
		if type(value) == "string" and value ~= "" then
			current = value
		end
	end)

	local button = UI.dropdown(
		settingsContent,
		current,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		nil,
		{
			items = { "Default", "Fast", "FIFO", "Mailbox", "Immediate", "Relaxed" },
			onChanged = function(value)
				local ok = pcall(function()
					renderSettings.PresentMode = value
				end)
				if not ok then
					UI.toast("viewport-lighting", { type = "error", title = "Could not apply Present Mode" })
				end
			end,
		}
	)
	button.LayoutOrder = settingsRowOrder

	return button
end

lightingDropdown("Render Scale", "ResolutionScale", { "0.25", "0.5", "0.75", "1" })
lightingBoolCheckbox("Dynamic Resolution", "DynamicResolution")
presentModeRow()
lightingBoolCheckbox("Global Shadows", "GlobalShadows")
lightingBoolCheckbox("Adaptive Shadow Resolution", "AdaptiveShadowResolution")
lightingDropdown("Shadow Type", "ShadowType", { "Auto", "PCF", "DPCF", "VSM", "PCSS" })
lightingDropdown("Shadow Map Size", "ShadowMapSize", { "256", "512", "1024", "2048", "4096", "8192" })
lightingDropdown("Shadow Cascades", "ShadowCascades", { "1", "2", "3", "4" })
antiAliasingRow()
lightingEffectCheckbox("Bloom", "BloomEffect")
lightingEffectCheckbox("Ambient Occlusion", "SSAOEffect")
lightingEffectCheckbox("Screen Reflections", "ScreenSpaceReflectionsEffect")

local function lightingSlider(label, property, minimum, maximum, step)
	if not lightingPropertyExists(property) then
		return nil
	end

	local current = nil
	pcall(function()
		current = game:GetService("Lighting")[property]
	end)
	if type(current) ~= "number" then
		return nil
	end

	settingsSection(label)
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.inputHeight

	local sliderMaximum = maximum or math.max(1000, current * 2)
	local slider, sliderController = UI.slider(
		settingsContent,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		minimum,
		sliderMaximum,
		math.clamp(current, minimum, sliderMaximum),
		function(value)
			if not setLightingProperty(property, value) then
				UI.toast("viewport-lighting", { type = "error", title = "Could not apply " .. label })
			end
		end,
		{ step = step }
	)
	slider.LayoutOrder = settingsRowOrder

	return sliderController
end

lightingSlider("Exposure", "ExposureCompensation", -2, 2, 0.05)
lightingSlider("Brightness", "Brightness", 0, 3, 0.1)
lightingSlider("Clock Time", "ClockTime", 0, 24, 0.25)
lightingSlider("Shadow Softness", "ShadowSoftness", 0, 1, 0.05)
lightingSlider("Shadow Distance", "ShadowDistance", 0, 4096, 50)

settingsSection("Path Tracing")
settingsRowOrder += 1
settingsContentHeight += UI.metrics.propertyRow

local rtUI = {
	ptEnabled = false,
	ptActive = false,
	ptPaused = false,
	ptCtrl = nil,
}

local function stopPathTracing()
	PathTracer.Stop()
	rtUI.ptActive = false
	rtUI.ptPaused = false
	pathTracerLayer.Visible = false
end

local function startPathTracing()
	if renderer.Dimension ~= "3D" then
		UI.toast("viewport-pathtracer", {
			type = "warning",
			title = "Path tracing needs the 3D viewport",
		})
		return false
	end

	local callOk, started, reason = pcall(PathTracer.Start, pathTracerLayer)
	if not callOk then
		started, reason = false, started
	end
	if not started then
		PathTracer.Stop()
		rtUI.ptActive = false
		rtUI.ptPaused = false
		pathTracerLayer.Visible = false
		UI.toast("viewport-pathtracer", {
			type = "error",
			title = "Could not start path tracing",
			message = tostring(reason),
		})
		return false
	end

	rtUI.ptActive = true
	rtUI.ptPaused = false
	pathTracerLayer.Visible = true
	return true
end

do
local pathContainer
pathContainer, rtUI.ptCtrl = UI.checkbox(
	settingsContent,
	"Path Tracing",
	UDim2.fromOffset(0, 0),
	rtUI.ptEnabled,
	function(value)
		if value then
			if startPathTracing() then
				rtUI.ptEnabled = true
			else
				rtUI.ptEnabled = false
				rtUI.ptCtrl:SetValue(false, true)
			end
		else
			rtUI.ptEnabled = false
			stopPathTracing()
		end
	end,
	{ size = UDim2.new(1, 0, 0, UI.metrics.propertyRow) }
)
pathContainer.LayoutOrder = settingsRowOrder

local ptSettings = PathTracer.GetSettings()

local function pathTracerSlider(label, key, minimum, maximum, step)
	local current = ptSettings[key]
	if type(current) ~= "number" then
		return
	end
	settingsSection(label)
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.inputHeight

	local slider = UI.slider(
		settingsContent,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		minimum,
		maximum,
		math.clamp(current, minimum, maximum),
		function(value)
			PathTracer.Configure({ [key] = value })
		end,
		{ step = step }
	)
	slider.LayoutOrder = settingsRowOrder
end

local function pathTracerCheckbox(label, key)
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.propertyRow

	local container = UI.checkbox(
		settingsContent,
		label,
		UDim2.fromOffset(0, 0),
		ptSettings[key] == true,
		function(value)
			PathTracer.Configure({ [key] = value })
		end,
		{ size = UDim2.new(1, 0, 0, UI.metrics.propertyRow) }
	)
	container.LayoutOrder = settingsRowOrder
end

local function pathTracerDropdown(label, key, items, convert)
	settingsSection(label)
	settingsRowOrder += 1
	settingsContentHeight += UI.metrics.inputHeight
	local dropdown = UI.dropdown(
		settingsContent,
		tostring(ptSettings[key]),
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		nil,
		{
			items = items,
			onChanged = function(value)
				PathTracer.Configure({ [key] = if convert then convert(value) else value })
			end,
		}
	)
	dropdown.LayoutOrder = settingsRowOrder
end

pathTracerDropdown("PT Resolution Scale", "ResolutionScale", { "0.25", "0.35", "0.5", "0.75", "1" }, tonumber)
pathTracerDropdown("PT View Transform", "ViewTransform", { "AgX", "Standard", "ACES" })

pathTracerSlider("PT Max Samples", "MaxSamples", 16, 1024, 16)
pathTracerSlider("PT Noise Threshold", "NoiseThreshold", 0, 0.5, 0.01)
pathTracerSlider("PT Total Bounces", "MaxBounces", 0, 16, 1)
pathTracerSlider("PT Diffuse Bounces", "DiffuseBounces", 0, 16, 1)
pathTracerSlider("PT Glossy Bounces", "GlossyBounces", 0, 16, 1)
pathTracerSlider("PT Transmission Bounces", "TransmissionBounces", 0, 16, 1)
pathTracerSlider("PT Transparent Bounces", "TransparentBounces", 0, 16, 1)
pathTracerSlider("PT Clamp Direct (0 = off)", "ClampDirect", 0, 50, 1)
pathTracerSlider("PT Clamp Indirect (0 = off)", "ClampIndirect", 0, 50, 1)
pathTracerSlider("PT Filter Glossy", "FilterGlossy", 0, 2, 0.1)
pathTracerSlider("PT Samples / Frame", "SamplesPerDispatch", 1, 16, 1)
pathTracerSlider("PT Exposure", "Exposure", 0.2, 3.0, 0.1)
pathTracerCheckbox("PT Denoise", "Denoise")
pathTracerCheckbox("PT Adaptive Quality", "Adaptive")

pathTracerCheckbox("PT Depth of Field", "DepthOfField")
pathTracerSlider("PT Aperture", "Aperture", 0.0, 1.5, 0.05)
pathTracerSlider("PT Focus Distance", "FocusDistance", 4, 250, 2)
pathTracerCheckbox("PT Atmosphere", "Atmosphere")
pathTracerSlider("PT Fog Density", "FogDensity", 0.0, 0.04, 0.002)
pathTracerCheckbox("PT Bloom", "Bloom")
pathTracerCheckbox("PT Subsurface", "Subsurface")
end

settingsSection("Viewport")
settingsCheckbox("Grid", "viewportGrid")
settingsCheckbox("Axes", "viewportAxes")
settingsCheckbox("Gizmos", "viewportGizmos")
settingsCheckbox("Selection Outline", "viewportSelectionOutline")
settingsCheckbox("Camera Controls", "viewportCameraControls")

local settingsTotalHeight = settingsContentHeight + math.max(0, settingsRowOrder - 1) * tokens.space.sm
settingsContent.Size = UDim2.new(1, 0, 0, settingsTotalHeight)
settingsScroll.CanvasSize = UDim2.new(1, 0, 0, settingsTotalHeight)

local fpsText = UI.label(
	viewportOverlay,
	"0 FPS",
	UDim2.fromScale(1, 1),
	UDim2.fromOffset(50, 20),
	tokens.type.caption,
	Color3.new(1, 1, 1)
)
fpsText.Position = UDim2.new(1, 0, 1, 0)
fpsText.AnchorPoint = Vector2.new(1, 1)
fpsText.Size = UDim2.new(0, 0, 0, 30)
fpsText.AutomaticSize = Enum.AutomaticSize.XY
Preferences.observe("showPerformanceStats", function(value)
	fpsText.Visible = value
end)

local breadcrumb = UI.group(viewportOverlay, UDim2.new(0, 8, 1, -30), UDim2.new(1, -16, 0, 26), {
	color = tokens.color.surface,
	radius = tokens.radius.sm,
})

breadcrumb.BackgroundTransparency = 1
breadcrumb.Name = "ViewportBreadcrumb"
breadcrumb.Visible = renderer.Dimension == "3D"
breadcrumb.ClipsDescendants = true

local FPS_UPDATE_INTERVAL = 0.25
local elapsed = FPS_UPDATE_INTERVAL

RunService.RenderStepped:Connect(function(dt: number)
	elapsed += dt
	if elapsed < FPS_UPDATE_INTERVAL then
		return
	end
	elapsed = 0

	if fpsText.Visible then
		fpsText.Text = string.format("%.0f FPS  %.1f ms", ProfilerService.FPS, ProfilerService.FrameTime)
	end
end)

local editor = CodeEditor.new(scriptRoot)
editor:bindWindowBackground(scriptRoot, content, controls.backgroundImage)

local GIZMO_SIZE = 110
local GIZMO_DISTANCE = 8
local GIZMO_FOV = 30
local AXIS_LENGTH = 1.6
local POS_SIZE = 22
local NEG_SIZE = 16

local gizmoFrame, gizmoViewport, gizmoCamera
local gizmoAxes = {}

if renderer.Dimension == "3D" then
	gizmoFrame = Instance.new("Frame")
	gizmoFrame.Name = "AxisGizmo"
	gizmoFrame.AnchorPoint = Vector2.new(1, 0)
	gizmoFrame.Position = UDim2.new(1, -8, 0, 8)
	gizmoFrame.Size = UDim2.fromOffset(GIZMO_SIZE, GIZMO_SIZE)
	gizmoFrame.BackgroundTransparency = 1
	gizmoFrame.BorderSizePixel = 0
	gizmoFrame.ZIndex = 10
	gizmoFrame.Parent = viewportOverlay

	gizmoViewport = Instance.new("ViewportFrame")
	gizmoViewport.Name = "AxisShafts"
	gizmoViewport.Size = UDim2.fromScale(1, 1)
	gizmoViewport.BackgroundTransparency = 1
	gizmoViewport.Ambient = Color3.new(1, 1, 1)
	gizmoViewport.LightColor = Color3.new(1, 1, 1)
	gizmoViewport.Active = false
	gizmoViewport.ZIndex = 11
	gizmoViewport.Parent = gizmoFrame

	gizmoCamera = Instance.new("Camera")
	gizmoCamera.FieldOfView = GIZMO_FOV
	gizmoCamera.Parent = gizmoViewport
	gizmoViewport.CurrentCamera = gizmoCamera

	local axisDefs = {
		{ label = "X", dir = Vector3.xAxis, up = Vector3.yAxis, color = Color3.fromRGB(240, 60, 80) },
		{ label = "Y", dir = Vector3.yAxis, up = Vector3.xAxis, color = Color3.fromRGB(140, 205, 30) },
		{ label = "Z", dir = Vector3.zAxis, up = Vector3.yAxis, color = Color3.fromRGB(50, 140, 245) },
	}

	local snapUps = {
		X = Vector3.yAxis,
		Y = Vector3.new(0, 0, -1),
		Z = Vector3.yAxis,
	}

	local function snapCamera(dir, up)
		if not viewportSettings.viewportCameraControls then
			return
		end

		local camera = workspace.CurrentCamera
		if not camera then
			return
		end

		local cframe = camera.CFrame
		local focus = camera.Focus and camera.Focus.Position or (cframe.Position + cframe.LookVector * 10)
		local distance = math.max((cframe.Position - focus).Magnitude, 1)

		camera.CFrame = CFrame.lookAt(focus + dir * distance, focus, up)
	end

	local function makeCircleButton(text, color, transparency)
		local button = UI.button(gizmoFrame, text, UDim2.fromOffset(0, 0), UDim2.fromOffset(POS_SIZE, POS_SIZE), {
			color = color,
			radius = 30,
			hoveringEnabled = false,
		})
		button.AnchorPoint = Vector2.new(0.5, 0.5)
		button.BackgroundColor3 = color
		button.BackgroundTransparency = transparency or 0
		button.TextColor3 = Color3.fromRGB(25, 25, 30)
		button.TextSize = 13
		button.AutoButtonColor = false
		return button
	end

	for _, def in ipairs(axisDefs) do
		local shaft = Instance.new("Part")
		shaft.Anchored = true
		shaft.CanCollide = false
		shaft.Shape = Enum.PartType.Cylinder
		shaft.Size = Vector3.new(AXIS_LENGTH, 0.07, 0.07)
		shaft.Color = def.color
		shaft.Material = Enum.Material.SmoothPlastic
		shaft.CFrame = CFrame.fromMatrix(def.dir * (AXIS_LENGTH / 2), def.dir, def.up)
		shaft.Parent = gizmoViewport

		local positive = makeCircleButton(def.label, def.color)
		if UI.setAccessibleName then
			UI.setAccessibleName(positive, "Snap camera to positive " .. def.label .. " axis")
		end

		local negativeColor = def.color:Lerp(Color3.fromRGB(30, 32, 38), 0.45)
		local negative = makeCircleButton("", negativeColor, 0.1)
		if UI.setAccessibleName then
			UI.setAccessibleName(negative, "Snap camera to negative " .. def.label .. " axis")
		end
		UI.stroke(negative, def.color:Lerp(Color3.new(1, 1, 1), 0.15), 1.5, 0.2)

		positive.Activated:Connect(function()
			snapCamera(def.dir, snapUps[def.label])
		end)

		negative.Activated:Connect(function()
			snapCamera(-def.dir, snapUps[def.label])
		end)

		table.insert(gizmoAxes, {
			dir = def.dir,
			positive = positive,
			negative = negative,
		})
	end
end

local function projectGizmoPoint(cameraCFrame, worldPoint)
	local local3 = cameraCFrame:PointToObjectSpace(worldPoint)
	local depth = -local3.Z
	local focalLength = (GIZMO_SIZE / 2) / math.tan(math.rad(GIZMO_FOV) / 2)
	local x = GIZMO_SIZE / 2 + (local3.X / depth) * focalLength
	local y = GIZMO_SIZE / 2 - (local3.Y / depth) * focalLength
	return Vector2.new(x, y), depth
end

local function placeGizmoButton(button, baseSize, cameraCFrame, worldPoint)
	local pixel, depth = projectGizmoPoint(cameraCFrame, worldPoint)

	local size = baseSize * (GIZMO_DISTANCE / depth)
	button.Position = UDim2.fromOffset(pixel.X, pixel.Y)
	button.Size = UDim2.fromOffset(size, size)

	button.ZIndex = math.clamp(math.floor(30 - depth * 2), 2, 60)
end

local function updateAxisGizmo()
	if not gizmoFrame then
		return
	end

	local camera = workspace.CurrentCamera
	if not camera then
		return
	end

	local rotation = camera.CFrame.Rotation
	local gizmoCFrame = CFrame.new(-rotation.LookVector * GIZMO_DISTANCE) * rotation
	gizmoCamera.CFrame = gizmoCFrame

	for _, axis in ipairs(gizmoAxes) do
		placeGizmoButton(axis.positive, POS_SIZE, gizmoCFrame, axis.dir * AXIS_LENGTH)
		placeGizmoButton(axis.negative, NEG_SIZE, gizmoCFrame, -axis.dir * AXIS_LENGTH)
	end
end

local function rebuildBreadcrumb(path)
	UI.clear(breadcrumb)

	local x = 8
	local items = string.split(path, ".")

	for index, item in ipairs(items) do
		local textSize = TextService:GetTextSize(
			item,
			tokens.type.caption,
			"builtin://fonts/Montserrat-Regular.ttf",
			Vector2.new(10000, 10000)
		)

		local width = math.max(34, math.ceil(textSize.X) + 4)

		local label = UI.label(
			breadcrumb,
			item,
			UDim2.fromOffset(x, 4),
			UDim2.fromOffset(width, 18),
			tokens.type.caption,
			Color3.new(1, 1, 1)
		)

		local shadow = Instance.new("UIShadow")
		shadow.ShowForText = true
		shadow.BlurRadius = UDim.new(0, 2.5)
		shadow.Offset = UDim2.fromOffset(2, 2)
		shadow.Spread = UDim2.fromOffset(0, 5)
		shadow.Color3 = Color3.fromRGB(0, 0, 0)
		shadow.Transparency = 0.8
		shadow.Parent = label

		x += width + 2

		if index < #items then
			local image =
				UI.image(breadcrumb, iconRoot .. "ArrowRight.svg", UDim2.fromOffset(x + 1, 7), UDim2.fromOffset(10, 10))

			local img_shadow = Instance.new("UIShadow")
			img_shadow.ShowForText = false
			img_shadow.BlurRadius = UDim.new(0, 2.5)
			img_shadow.Offset = UDim2.fromOffset(2, 2)
			img_shadow.Spread = UDim2.fromOffset(0, 5)
			img_shadow.Color3 = Color3.fromRGB(0, 0, 0)
			img_shadow.Transparency = 0.8
			img_shadow.Enabled = true
			img_shadow.Parent = image

			x += 17
		end
	end
end

rebuildBreadcrumb("Workspace.Part")

local lastPath = ""

Selection.SelectionChanged:Connect(function()
	lastPath = ""
	updateGizmos()
end)

updateGizmos()

Preferences.Changed:Connect(function(key)
	if key == "viewportGizmos" or key == "viewportSelectionOutline" then
		updateGizmos()
	end
	if key == "viewportSelectionOutline" and not viewportSettings.viewportSelectionOutline then
		dropHighlight.Visible = false
	end
end)

local wasPicking = picker.isActive()
renderer.Pool.new("2d", function()
	if not UI.isAlive(panel) then
		return
	end

	local picking = picker.isActive()
	if picking ~= wasPicking then
		wasPicking = picking
		updateGizmos()
	end

	theme = StudioThemeService.SelectedTheme

	local coordinates = UI.paneCoordinates("ViewportCoordinates")
	UI.applyWindowLayout(panel, coordinates.Position, coordinates.Size)

	local viewportPosition = getViewportPosition()
	local viewportSize = getViewportSize()

	viewportRoot.Position = viewportPosition
	viewportRoot.Size = viewportSize
	viewportOverlay.Position = viewportPosition
	viewportOverlay.Size = viewportSize
	scriptRoot.Position = viewportPosition
	scriptRoot.Size = viewportSize

	local selected = Selection:Get()
	local object = selected and selected[1]

	local path = UI.isAlive(object) and object:GetFullName() or "Workspace"
	if UI.isAlive(object) and Preferences.get("debugLabels") then
		path ..= " [" .. object.ClassName .. "]"
	end

	if path ~= lastPath then
		lastPath = path
		rebuildBreadcrumb(path)
	end

	do
		local relabelled = false
		local doomed = nil

		for _, document in ipairs(editor.documents) do
			local instance = document.instance

			if instance == nil and document.path == nil or instance ~= nil and not UI.isAlive(instance) then
				doomed = doomed or {}
				table.insert(doomed, document)
			elseif instance ~= nil and instance.Name ~= document.name then
				document.name = instance.Name
				relabelled = true
			end
		end

		for _, document in ipairs(doomed or {}) do
			editor:closeDocument(document)
		end

		if relabelled then
			editor:rebuildTabs()
		end

		local hasDocument = editor:hasDocument()

		scriptRoot.Visible = hasDocument
		toolbar.Visible = not hasDocument and Preferences.get("showToolbar")

		if styleBar then
			styleBar.Visible = toolbar.Visible
		end

		if hasDocument then
			closeMenus()
		end

		breadcrumb.Visible = not hasDocument and renderer.Dimension == "3D"
		if rtUI.ptActive and not PathTracer.IsActive() then
			rtUI.ptActive = false
			rtUI.ptEnabled = false
			pathTracerLayer.Visible = false
			rtUI.ptCtrl:SetValue(false, true)
		end
		local pathTracerVisible = rtUI.ptActive
			and not hasDocument
			and panel.Visible
			and rootOverlay.Enabled
		pathTracerLayer.Visible = pathTracerVisible
		if rtUI.ptActive then
			local shouldPause = not pathTracerVisible
			if shouldPause ~= rtUI.ptPaused then
				rtUI.ptPaused = shouldPause
				PathTracer.SetPaused(shouldPause)
			end
		end
		if gizmoFrame then
			gizmoFrame.Visible = not hasDocument and viewportSettings.viewportAxes
		end

		editor:updateVisibility()
	end
end)

local lastX = -1
local lastY = -1
local lastWidth = -1
local lastHeight = -1

local function getRenderBounds(): (Vector2, Vector2)
	local position = viewportRoot.AbsolutePosition
	local size = viewportRoot.AbsoluteSize
	local top = position.Y
	local topbarBottom = UI.shared().topbarBottom or 0
	if topbarBottom >= top then
		top = topbarBottom + 4
	end
	return Vector2.new(position.X, top), Vector2.new(size.X, position.Y + size.Y - top)
end

-- Camera projection uses viewport pixels; editor input uses window GUI units.
local function screenToViewportPoint(point: Vector2): Vector2?
	local camera = workspace.CurrentCamera
	local position, size = getRenderBounds()
	if not camera or size.X <= 0 or size.Y <= 0 then
		return nil
	end
	local pixels = camera.ViewportSize
	return Vector2.new((point.X - position.X) * pixels.X / size.X, (point.Y - position.Y) * pixels.Y / size.Y)
end

local function viewportToScreenPoint(point: Vector2): Vector2?
	local camera = workspace.CurrentCamera
	local position, size = getRenderBounds()
	if not camera or size.X <= 0 or size.Y <= 0 then
		return nil
	end
	local pixels = camera.ViewportSize
	if pixels.X <= 0 or pixels.Y <= 0 then
		return nil
	end
	return Vector2.new(position.X + point.X * size.X / pixels.X, position.Y + point.Y * size.Y / pixels.Y)
end

local grid = UI.create("Frame", {
	Name = "ViewportGrid",
	Size = UDim2.fromScale(1, 1),
	BackgroundTransparency = 1,
	ClipsDescendants = true,
}, viewportOverlay)
local gridLines = {}
for index = 1, 42 do
	gridLines[index] = UI.create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = tokens.color.subtext,
		BackgroundTransparency = 0.8,
		BorderSizePixel = 0,
	}, grid)
end

local grid2D = UI.create("Frame", {
	Name = "ViewportGrid2D",
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	ClipsDescendants = true,
	Visible = false,
}, viewportRoot)
local grid2DLines = {}
local camera2D
local pan2D = Vector2.new(0, 0)
local zoom2D = 1
local MIN_ZOOM_2D, MAX_ZOOM_2D = 0.05, 20
local panDrag2D
local lastGrid2DPan, lastGrid2DSize, lastGrid2DZoom

local function is2DViewportOpen()
	return workspace.Dimension == Enum.Dimension.D2 and rootOverlay.Enabled and not scriptRoot.Visible
end

function worldToScreen2D(point: Vector2): Vector2
	local origin = getRenderBounds()
	return origin + point * zoom2D + pan2D
end

function screenToWorld2D(point: Vector2): Vector2
	local origin = getRenderBounds()
	return (point - origin - pan2D) / zoom2D
end

function getZoom2D(): number
	return zoom2D
end

local function spaceHeld2D()
	return UserInputService:IsKeyDown(Enum.KeyCode.Space) and UserInputService:GetFocusedTextBox() == nil
end

function isPanning2D(): boolean
	return is2DViewportOpen() and (panDrag2D ~= nil or spaceHeld2D())
end

local function updateCamera2D()
	local enabled = is2DViewportOpen()
	if enabled and not UI.isAlive(camera2D) then
		camera2D = Instance.new("Camera2D")
		camera2D.Name = "EditorViewportCamera2D"
		UI.keepSceneHelper(camera2D)
		camera2D.Parent = game:GetService("Workspace2D")
	end
	if UI.isAlive(camera2D) then
		if enabled then
			local position = UDim2.new(0.5 / zoom2D, -pan2D.X / zoom2D, 0.5 / zoom2D, -pan2D.Y / zoom2D)
			if camera2D.Position ~= position then
				camera2D.Position = position
			end
			if camera2D.Zoom ~= zoom2D then
				camera2D.Zoom = zoom2D
			end
		end
		if camera2D.Enabled ~= enabled then
			camera2D.Enabled = enabled
		end
	end
	if not enabled then
		panDrag2D = nil
	end
end

local function pointIn2DViewport(point: Vector2): boolean
	if not is2DViewportOpen() or not viewportSettings.viewportCameraControls then
		return false
	end
	local origin, size = getRenderBounds()
	local localPoint = point - origin
	return localPoint.X >= 0 and localPoint.X < size.X and localPoint.Y >= 0 and localPoint.Y < size.Y
end

UserInputService.InputBegan:Connect(function(input)
	local button = input.UserInputType
	local panButton = button == Enum.UserInputType.MouseButton3
		or (button == Enum.UserInputType.MouseButton1 and spaceHeld2D())
	if not panButton then
		return
	end
	local mouse = Vector2.new(input.Position.X, input.Position.Y)
	if pointIn2DViewport(mouse) then
		panDrag2D = { button = button, last = mouse }
	end
end)

RunService.RenderStepped:Connect(function()
	local drag = panDrag2D
	if not drag then
		return
	end
	if not is2DViewportOpen() or not UserInputService:IsMouseButtonPressed(drag.button) then
		panDrag2D = nil
		return
	end
	local mouse = UserInputService:GetMouseLocation()
	if mouse ~= drag.last then
		pan2D += mouse - drag.last
		drag.last = mouse
		updateCamera2D()
	end
end)

UserInputService.InputChanged:Connect(function(input)
	if input.UserInputType ~= Enum.UserInputType.MouseWheel or input.Position.Z == 0 then
		return
	end
	local mouse = UserInputService:GetMouseLocation()
	if not pointIn2DViewport(mouse) or uiEditor:IsDragging() then
		return
	end
	local origin = getRenderBounds()
	local localPoint = mouse - origin
	local world = (localPoint - pan2D) / zoom2D
	local nextZoom = math.clamp(zoom2D * 1.15 ^ input.Position.Z, MIN_ZOOM_2D, MAX_ZOOM_2D)
	if math.abs(nextZoom - 1) < 0.03 then
		nextZoom = 1
	end
	zoom2D = nextZoom
	pan2D = localPoint - world * zoom2D
	updateCamera2D()
end)

UserInputService.InputEnded:Connect(function(input)
	if panDrag2D and input.UserInputType == panDrag2D.button then
		panDrag2D = nil
	end
end)

local function updateGrid2D()
	updateCamera2D()
	local origin, size = getRenderBounds()
	local visible = is2DViewportOpen() and viewportSettings.viewportGrid and size.X > 0 and size.Y > 0
	grid2D.Visible = visible == true
	if not visible then
		return
	end
	local offset = origin - viewportRoot.AbsolutePosition
	grid2D.Position = UDim2.fromOffset(offset.X, offset.Y)
	if pan2D == lastGrid2DPan and size == lastGrid2DSize and zoom2D == lastGrid2DZoom then
		return
	end
	lastGrid2DPan, lastGrid2DSize, lastGrid2DZoom = pan2D, size, zoom2D
	grid2D.Size = UDim2.fromOffset(size.X, size.Y)

	local cell = 32
	while cell * zoom2D < 8 do
		cell *= 4
	end
	local spacing = cell * zoom2D
	local used = 0
	local function drawLines(vertical, pan, extent, length)
		local first = math.ceil(-pan / spacing)
		local last = math.floor((extent - pan) / spacing)
		for index = first, last do
			used += 1
			local line = grid2DLines[used]
			if not line then
				line = UI.create("Frame", {
					BackgroundColor3 = tokens.color.subtext,
					BorderSizePixel = 0,
				}, grid2D)
				grid2DLines[used] = line
			end
			local coordinate = pan + index * spacing
			line.Position = if vertical then UDim2.fromOffset(coordinate, 0) else UDim2.fromOffset(0, coordinate)
			line.Size = if vertical then UDim2.fromOffset(1, length) else UDim2.fromOffset(length, 1)
			line.BackgroundTransparency = if index == 0 then 0.40 elseif index % 4 == 0 then 0.62 else 0.82
			line.Visible = true
		end
	end
	drawLines(true, pan2D.X, size.X, size.Y)
	drawLines(false, pan2D.Y, size.Y, size.X)
	for index = used + 1, #grid2DLines do
		grid2DLines[index].Visible = false
	end
end

local lastGridCFrame, lastGridFocus, lastGridSize, lastGridOrigin, lastGridDimension
local function updateGrid()
	updateGrid2D()
	grid.Visible = workspace.Dimension ~= Enum.Dimension.D2
		and viewportSettings.viewportGrid
		and not scriptRoot.Visible
		and rootOverlay.Enabled
	if not grid.Visible then
		return
	end
	local camera = workspace.CurrentCamera
	local origin, size = grid.AbsolutePosition, grid.AbsoluteSize
	local dimension = renderer.Dimension
	local cframe, focus = camera and camera.CFrame, camera and camera.Focus
	if
		cframe == lastGridCFrame
		and focus == lastGridFocus
		and size == lastGridSize
		and origin == lastGridOrigin
		and dimension == lastGridDimension
	then
		return
	end
	lastGridCFrame, lastGridFocus = cframe, focus
	lastGridSize, lastGridOrigin, lastGridDimension = size, origin, dimension
	local width, height = size.X, size.Y
	local is3D = dimension == "3D"
	local function project(point)
		local _, x, y = camera:WorldToViewportPoint(point)
		if x == nil or y == nil then
			return nil
		end
		local screen = viewportToScreenPoint(Vector2.new(x, y))
		return screen and (screen - origin)
	end
	for index, line in ipairs(gridLines) do
		local vertical = index <= 21
		local offset = (index - 1) % 21 - 10
		local a, b
		if is3D and camera then
			local center = focus.Position
			local x, z = math.round(center.X / 4) * 4, math.round(center.Z / 4) * 4
			local step = offset * 4
			a = project(Vector3.new(x + (vertical and step or -40), 0, z + (vertical and -40 or step)))
			b = project(Vector3.new(x + (vertical and step or 40), 0, z + (vertical and 40 or step)))
		elseif not is3D then
			local fraction = (offset + 10) / 20
			a = vertical and Vector2.new(width * fraction, 0) or Vector2.new(0, height * fraction)
			b = vertical and Vector2.new(width * fraction, height) or Vector2.new(width, height * fraction)
		end
		line.Visible = a ~= nil and b ~= nil
		if a and b then
			local direction = b - a
			local midpoint = (a + b) / 2
			line.Position = UDim2.fromOffset(midpoint.X, midpoint.Y)
			line.Size = UDim2.fromOffset(direction.Magnitude, 1)
			line.Rotation = math.deg(math.atan2(direction.Y, direction.X))
		end
	end
end

renderer.Pool.new("2da", function()
	if not UI.isAlive(panel) then
		return
	end

	docker.Update(panel, "Viewport")

	updateAxisGizmo()
	local camera = workspace.CurrentCamera
	if camera and camera.InputEnabled ~= nil and camera.InputEnabled ~= viewportSettings.viewportCameraControls then
		camera.InputEnabled = viewportSettings.viewportCameraControls
	end
	updateGrid()

	frame.Position = UDim2.fromOffset(
		settingsBtn.AbsolutePosition.X,
		settingsBtn.AbsolutePosition.Y + settingsBtn.AbsoluteSize.Y + tokens.space.sm
	)

	local absolutePosition = viewportRoot.AbsolutePosition
	local absoluteSize = viewportRoot.AbsoluteSize

	local absoluteX = absolutePosition.X
	local absoluteY = absolutePosition.Y
	local absoluteWidth = absoluteSize.X
	local absoluteHeight = absoluteSize.Y

	if absoluteWidth <= 0 or absoluteHeight <= 0 then
		renderer:SetViewportRect(0, 0, 0, 0)
		if selectionTool then
			selectionTool:Update()
		end
		return
	end

	local renderPosition, renderSize = getRenderBounds()
	local renderTop = renderPosition.Y
	local renderHeight = renderSize.Y

	if renderHeight <= 0 then
		renderer:SetViewportRect(0, 0, 0, 0)
		if selectionTool then
			selectionTool:Update()
		end
		return
	end

	pathTracerLayer.Position = UDim2.fromOffset(0, renderTop - absoluteY)
	pathTracerLayer.Size = UDim2.fromOffset(absoluteWidth, renderHeight)

	if absoluteX ~= lastX or renderTop ~= lastY or absoluteWidth ~= lastWidth or renderHeight ~= lastHeight then
		lastX = absoluteX
		lastY = renderTop
		lastWidth = absoluteWidth
		lastHeight = renderHeight
	end

	if rootOverlay.Enabled then
		renderer:SetViewportRect(absoluteX, renderTop, absoluteWidth, renderHeight)
	else
		renderer:SetViewportRect(0, 0, 0, 0)
	end

	if selectionTool then
		selectionTool:Update()
	end

	local overlayInset = math.max(0, renderTop - absoluteY)

	local settingsBaseX = renderer.Dimension == "2D" and 22 or 8
	local slideDuration = (UI.shared and UI.shared().reduceMotion) and 0 or VIEWPORT_SETTINGS_SLIDE_DURATION
	local slideT = 1
	if slideDuration > 0 then
		slideT = math.clamp((os.clock() - viewportSettingsAnimStart) / slideDuration, 0, 1)
	end
	local slideEased = slideT * slideT * (3 - 2 * slideT)
	viewportSettingsAmount = viewportSettingsFromAmount
		+ (viewportSettingsTargetAmount - viewportSettingsFromAmount) * slideEased

	local toolX = settingsBaseX + (VIEWPORT_SETTINGS_WIDTH + MENU_GAP) * viewportSettingsAmount

	if viewportSettingsPanel then
		local panelTop = 8 + overlayInset
		local panelHeight = math.max(120, viewportOverlay.AbsoluteSize.Y - panelTop - 8)
		viewportSettingsPanel.Size = UDim2.fromOffset(VIEWPORT_SETTINGS_WIDTH, panelHeight)
		viewportSettingsPanel.Position =
			UDim2.fromOffset(toolX - VIEWPORT_SETTINGS_WIDTH - MENU_GAP, panelTop)
		viewportSettingsPanel.Visible = viewportSettingsAmount > 0 or viewportSettingsTargetAmount > 0
	end

	toolbar.Position = UDim2.fromOffset(toolX, 8 + overlayInset)

	if styleBar then
		styleBar.Position = UDim2.fromOffset(
			toolbar.Position.X.Offset,
			toolbar.Position.Y.Offset + toolbar.AbsoluteSize.Y + tokens.space.md
		)

		placeMenu(colorPicker, "Color")
		placeMenu(materialMenu, "Material")
	end

	placeViewportSettingsPanel()

	for _, object in ipairs(game.StarterGui:GetChildren()) do
		if object:IsA("ScreenGui") then
			object.Size = Vector2.new(absoluteWidth, renderHeight)

			object.RenderOffset = Vector2.new(absoluteX, renderTop)
		end
	end
	uiEditor:SetEnabled(not scriptRoot.Visible)
	uiEditor.showSelectionOutline = viewportSettings.viewportSelectionOutline
	uiEditor.showGizmos = viewportSettings.viewportGizmos
	uiEditor:Update()
end)

local viewportActionMenu
local viewportActionSelection = {}
local viewportRightPress

local viewportContextRaycast = RaycastParams.new()
viewportContextRaycast.FilterType = Enum.RaycastFilterType.Exclude
viewportContextRaycast.RespectCanCollide = false

local function pointOverControl(point, control)
	if not control or not control.Visible then return false end
	local position, size = control.AbsolutePosition, control.AbsoluteSize
	return point.X >= position.X and point.Y >= position.Y
		and point.X < position.X + size.X and point.Y < position.Y + size.Y
end

local function canOpenViewportContext(point)
	if renderer.Dimension ~= "3D" or not panel.Visible or not rootOverlay.Enabled
		or scriptRoot.Visible or picker.isActive() or selectionTool ~= nil then
		return false
	end
	local origin, size = getRenderBounds()
	if size.X <= 0 or size.Y <= 0 or point.X < origin.X or point.Y < origin.Y
		or point.X >= origin.X + size.X or point.Y >= origin.Y + size.Y then
		return false
	end
	for _, control in ipairs({ toolbar, frame, breadcrumb }) do
		if pointOverControl(point, control) then return false end
	end
	if pointOverControl(point, styleBar) or pointOverControl(point, gizmoFrame) then
		return false
	end
	local guiHit = uiEditor and uiEditor:findAt(point, true)
	if guiHit and not uiEditor:isWorldObject(guiHit) then
		return false
	end
	return true
end

local function viewportContextPart(point)
	local camera = workspace.CurrentCamera
	local pixel = screenToViewportPoint(point)
	if not camera or not pixel then return nil end
	viewportContextRaycast.FilterDescendantsInstances = { UI.editorSceneFolder() }
	local ray = camera:ViewportPointToRay(pixel.X, pixel.Y)
	local result = workspace:Raycast(ray.Origin, ray.Direction * 5000, viewportContextRaycast)
	local part = result and result.Instance
	if part and not part:IsA("BasePart") then part = nil end
	local partDistance = result and (result.Position - ray.Origin).Magnitude or 5000
	local cloth = ClothSelection.pick(ray, partDistance)
	if cloth then return cloth end
	if part and not part.Locked and part.Parent and not UI.isEditorSceneObject(part) then
		return part
	end
	return nil
end

local function viewportContextSelected(part)
	for _, instance in ipairs(Selection:Get()) do
		if part == instance or part:IsDescendantOf(instance) then return true end
	end
	return false
end

local function focusViewportSelection(instances)
	local camera = workspace.CurrentCamera
	if not camera then return end
	local lower, upper
	for _, instance in ipairs(instances) do
		if UI.isAlive(instance) then
			local center, size
			if instance:IsA("BasePart") then
				center, size = instance.Position, instance.Size
			elseif instance:IsA("Attachment") then
				center, size = instance.WorldPosition, Vector3.one
			elseif instance:IsA("Cloth") then
				local ok, vertex = pcall(function()
					return instance:GetVertexPosition(1)
				end)
				if ok and vertex then
					center, size = vertex, Vector3.new(instance.Size.X, instance.Size.Y, 0.5)
				end
			elseif instance:IsA("Model") then
				local cf
				cf, size = instance:GetBoundingBox()
				center = cf.Position
			end
			if center and size then
				local minimum, maximum = center - size * 0.5, center + size * 0.5
				if not lower then
					lower, upper = minimum, maximum
				else
					lower = Vector3.new(math.min(lower.X, minimum.X), math.min(lower.Y, minimum.Y), math.min(lower.Z, minimum.Z))
					upper = Vector3.new(math.max(upper.X, maximum.X), math.max(upper.Y, maximum.Y), math.max(upper.Z, maximum.Z))
				end
			end
		end
	end
	if not lower then return end
	local center = (lower + upper) * 0.5
	local radius = (upper - lower).Magnitude * 0.5
	camera.CFrame = CFrame.lookAt(center - camera.CFrame.LookVector * math.max(radius * 2.5, 4), center)
end

local function openViewportContext(point, part)
	if not UI.isAlive(part) or not part.Parent then return end
	if not viewportContextSelected(part) then Selection:Set({ part }) end
	viewportActionSelection = table.clone(Selection:Get())
	local items = SelectionActions.items(viewportActionSelection)
	if #items == 0 then return end
	if not viewportActionMenu then
		viewportActionMenu = UI.menu({
				menuWidth = 235,
				itemHeight = UI.metrics.inputHeight,
				maxVisibleItems = 11,
				showSearch = false,
				itemBgTransparency = 1,
				onChanged = function(action)
					if SelectionActions.execute(action, viewportActionSelection) == "focus" then
						focusViewportSelection(viewportActionSelection)
					end
				end,
			})
	end
	viewportActionMenu:SetItems(items)
	viewportActionMenu:Open(point)
end

UserInputService.InputBegan:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton2 then
		viewportRightPress = nil
		local point = Vector2.new(input.Position.X, input.Position.Y)
		if viewportActionMenu and viewportActionMenu:IsOpen() then
			if viewportActionMenu:ContainsPoint(point.X, point.Y) then return end
			viewportActionMenu:Close()
		end
		if canOpenViewportContext(point) then
			local part = viewportContextPart(point)
			if part then
				local camera = workspace.CurrentCamera
				viewportRightPress = {
					point = point,
					part = part,
					motion = 0,
					look = camera and camera.CFrame.LookVector or nil,
				}
			end
		end
	elseif input.UserInputType == Enum.UserInputType.MouseButton1
		and viewportActionMenu and viewportActionMenu:IsOpen() then
		local point = Vector2.new(input.Position.X, input.Position.Y)
		if not viewportActionMenu:ContainsPoint(point.X, point.Y) then
			viewportActionMenu:Close()
		end
	end
end)

UserInputService.InputChanged:Connect(function(input)
	if viewportRightPress and input.UserInputType == Enum.UserInputType.MouseMovement then
		viewportRightPress.motion += math.abs(input.Delta.X) + math.abs(input.Delta.Y)
	end
end)

UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType ~= Enum.UserInputType.MouseButton2 then return end
	local press = viewportRightPress
	viewportRightPress = nil
	local camera = workspace.CurrentCamera
	local rotated = press ~= nil
		and press.look ~= nil
		and camera ~= nil
		and press.look:Dot(camera.CFrame.LookVector) < 0.99995
	if press and press.motion <= 4 and not rotated and canOpenViewportContext(press.point) then
		openViewportContext(press.point, press.part)
	end
end)

Selection.SelectionChanged:Connect(function()
	if viewportActionMenu and viewportActionMenu:IsOpen() then viewportActionMenu:Close() end
end)

local API = {
	OpenScript = function(instance, line)
		editor:OpenScript(instance, line)
	end,

	CloseScript = function(instance)
		editor:CloseScript(instance)
	end,

	CloseAllScripts = function()
		editor:CloseAllScripts()
	end,

	IsScriptOpen = function(instance)
		return editor:IsScriptOpen(instance)
	end,

	OpenScriptCount = function()
		return editor:OpenScriptCount()
	end,

	ActiveScript = function()
		return editor:ActiveScript()
	end,

	OpenFile = function(path, name)
		editor:OpenFile(path, name)
	end,

	CloseFile = function(path)
		editor:CloseFile(path)
	end,

	IsFileOpen = function(path)
		return editor:IsFileOpen(path)
	end,

	CodeEditor = editor.TextBox,

	GetSource = function()
		return editor:GetSource()
	end,

	SetSnap = function(tool: "handles" | "archandles", num)
		if type(num) ~= "number" or num ~= num or num <= 0 then
			return
		end
		if tool == "handles" then
			Preferences.set("moveGridSize", tostring(num))
		elseif tool == "archandles" then
			Preferences.set("rotationGridSize", tostring(num))
		end
		updateGizmos()
	end,

	ActivateTool = function(tool: "select" | "size" | "rotate" | "position")
		local tools = {
			select = "Select",
			size = "Size",
			rotate = "Rotate",
			position = "Move",
		}

		local target = tools[tool]
		if not target then
			return
		end

		toolControls:SetActive(target)
	end,

	ContainsPoint = function(point)
		if scriptRoot.Visible then
			return false, nil
		end

		local position, size = getRenderBounds()

		local inside = point.X >= position.X
			and point.X <= position.X + size.X
			and point.Y >= position.Y
			and point.Y <= position.Y + size.Y

		if not inside then
			return false, nil
		end

		return true, Vector2.new(point.X - position.X, point.Y - position.Y)
	end,

	GetOverlay = function()
		return viewportOverlay
	end,

	IsSceneVisible = function()
		local _, size = getRenderBounds()
		return panel.Visible
			and rootOverlay.Enabled
			and not scriptRoot.Visible
			and not picker.isActive()
			and size.X > 0
			and size.Y > 0
	end,

	SetSelectionTool = function(tool)
		if selectionTool ~= tool then
			selectionTool = tool
			updateGizmos()
		end
	end,

	GetSelectionTool = function()
		return selectionTool
	end,

	GetTransformProxy = function()
		return if multiSelectionActive then multiProxy else nil
	end,

	GetTransformProxyBase = function()
		return multiProxyBaseCFrame, multiProxyBaseSize
	end,

	RefreshTransformProxy = function()
		updateGizmos()
	end,

	ScreenToViewportPoint = screenToViewportPoint,
	ViewportToScreenPoint = viewportToScreenPoint,

	SetDropHighlight = function(visible)
		dropHighlight.Visible = visible == true and viewportSettings.viewportSelectionOutline
	end,

	GetUIEditor = function()
		return uiEditor
	end,

	Refresh = function()
		UI.refreshWindow("Viewport")
	end,

	IsVisible = function()
		local panel = UI.getWindow("Viewport")

		return panel ~= nil and panel.Visible
	end,
}

return API
