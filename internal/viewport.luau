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
local picker = require("@internal/picker")

local StudioThemeService = game:GetService("StudioThemeService")
local theme = StudioThemeService.SelectedTheme
local ProfilerService = game:GetService("ProfilerService")
local TextService = game:GetService("TextService")
local Selection = game:GetService("Selection")
local PlaytestService = game:GetService("PlaytestService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local colors = UI.colors
local tokens = UI.tokens

local iconRoot = "builtin://icons/"

local panel, content, header, controls =
	UI.window("Viewport", theme.ViewportCoordinates.Position, theme.ViewportCoordinates.Size, "Viewport", {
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

local disable_server_bool = false
local disable_client_bool = false
local startSinglePlayer = Preferences.get("playtestSingleplayer")
local client_count = 1
local playGroup, playControls = UI.iconButtonGroup(header, UDim2.fromScale(0.5, 0.5), {
	{
		name = "Play",
		icon = iconRoot .. "Play.svg",
		tooltip = "Play",
		key = Enum.KeyCode.F5,
		onClick = function()
			if disable_server_bool and disable_client_bool and not startSinglePlayer then
				UI.toast("playtest", { type = "warning", title = "Enable a server or client to playtest" })
				return
			end
			Playtest.start(
				disable_server_bool and "Client" or disable_client_bool and "Server" or nil,
				startSinglePlayer
			)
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
}, { anchorPoint = Vector2.new(0.5, 0.5), color = tokens.color.surfaceAlt })

local settingsBtn = playControls:GetButton("Settings")

local frame = Instance.new("ScrollingFrame")
frame.Position =
	UDim2.fromOffset(settingsBtn.AbsolutePosition.X, settingsBtn.AbsolutePosition.Y + settingsBtn.AbsoluteSize.Y)
frame.AnchorPoint = Vector2.new(0.5, -0.02)
frame.BackgroundTransparency = 0.5
frame.Name = "PlaytestSettings"
frame.Size = UDim2.new(0, 140, 0, 200)
frame.BackgroundColor3 = colors.input
frame.Visible = false
frame.Parent = rootOverlay

settingsBtn.Activated:Connect(function()
	frame.Visible = not frame.Visible
end)

UI.corner(frame, tokens.radius.sm)
UI.backdrop(frame)

local settings_layout = Instance.new("UIListLayout")
settings_layout.FillDirection = Enum.FillDirection.Vertical
settings_layout.HorizontalAlignment = Enum.HorizontalAlignment.Left
settings_layout.VerticalAlignment = Enum.VerticalAlignment.Top
settings_layout.PaddingLeft = UDim.new(0, 10)
settings_layout.PaddingTop = UDim.new(0, 8)
settings_layout.Padding = UDim.new(0, 4)
settings_layout.Parent = frame

local _, disable_server = UI.checkbox(frame, "Disable Server", UDim2.fromOffset(8, 8), false, function(value)
	disable_server_bool = value
end)

local _, disable_client = UI.checkbox(frame, "Disable Client", UDim2.fromOffset(8, 8), false, function(value)
	disable_client_bool = value
end)

local _, singlePlayer = UI.checkbox(frame, "Single Player", UDim2.fromOffset(8, 8), startSinglePlayer, function(value)
	Preferences.set("playtestSingleplayer", value)
end)
Preferences.observe("playtestSingleplayer", function(value)
	startSinglePlayer = value
	singlePlayer:SetValue(value, true)
end)

local field, _, stroke = UI.input(frame, "Client Count", UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 24), {
	placeholder = "Client Count",
	text = tostring(client_count),
	maxLength = 30,
	borderColor = Color3.new(0.2, 0.2, 0.2),
})

field.FocusLost:Connect(function()
	local text = field.Text
	local num = tonumber(text)
	if num then
		client_count = math.max(0, math.floor(num))
		field.Text = tostring(client_count)
	else
		field.Text = tostring(client_count)
	end
end)

-- 2D view transform, assigned with the 2D camera code below.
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
	UI.colorPicker(viewportOverlay, UDim2.fromOffset(48, 99), UDim2.fromOffset(226, 286), selectedColor(), applyColor)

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

local toolbar, toolControls =
	UI.iconButtonGroup(viewportOverlay, UDim2.fromOffset(renderer.Dimension == "2D" and 22 or 8, 8), toolItems, {
		name = "TransformToolbar",
		orientation = "vertical",
		mode = "radio",
		selected = activeTool,
		buttonSize = toolButtonSize,
		iconSize = 18,
		paddingToken = "xs",
		gapToken = "xs",
		animateResize = false,
		color = tokens.color.surface,
		radius = tokens.radius.md,
	})

toolbar.BackgroundTransparency = 0.5

local toolbarBackdrop = UI.widgetBackdrop(toolbar)

local styleBar, styleControls
local materialMenu

local function closeMenus()
	colorPicker.Visible = false

	if materialMenu then
		materialMenu.Visible = false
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
		paddingToken = "xs",
		gapToken = "xs",
		animateResize = false,
		color = tokens.color.surface,
		radius = tokens.radius.md,
	})

	styleBar.BackgroundTransparency = 0.5

	local styleBackdrop = UI.widgetBackdrop(styleBar)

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
			end
		elseif name == "Color" then
			colorPicker.Visible = open
			if open then
				colorPickerController:SetColor(selectedColor(), true)
				materialMenu.Visible = false
				styleControls:SetActive("Material", false, true)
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
	local picking = picker.isActive()
	if picking ~= wasPicking then
		wasPicking = picking
		updateGizmos()
	end

	theme = StudioThemeService.SelectedTheme

	local coordinates = theme.ViewportCoordinates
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
-- Screen offset (viewport-local) of the world origin, and the zoom factor:
-- screen = origin + world * zoom2D + pan2D.
local pan2D = Vector2.new(0, 0)
local zoom2D = 1
local MIN_ZOOM_2D, MAX_ZOOM_2D = 0.05, 20
local panDrag2D -- { button, last }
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
			-- The camera's Position is the world point at the viewport's center.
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

-- Pan with the middle mouse button, or Space + left drag. Zoom with the wheel.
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

	-- 32 world pixels per cell, coarsened when zoomed out so lines stay apart.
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
	docker.Update(panel, "Viewport")

	updateAxisGizmo()
	local camera = workspace.CurrentCamera
	if camera and camera.InputEnabled ~= nil and camera.InputEnabled ~= viewportSettings.viewportCameraControls then
		camera.InputEnabled = viewportSettings.viewportCameraControls
	end
	updateGrid()

	frame.Position =
		UDim2.fromOffset(settingsBtn.AbsolutePosition.X, settingsBtn.AbsolutePosition.Y + settingsBtn.AbsoluteSize.Y)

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

	toolbar.Position = UDim2.fromOffset(renderer.Dimension == "2D" and 22 or 8, 8 + overlayInset)

	if styleBar then
		styleBar.Position = UDim2.fromOffset(
			toolbar.Position.X.Offset,
			toolbar.Position.Y.Offset + toolbar.AbsoluteSize.Y + tokens.space.md
		)

		placeMenu(colorPicker, "Color")
		placeMenu(materialMenu, "Material")
	end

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
		viewportActionMenu = UI.contextMenu(UI.contextMenuOverlay(), "", UDim2.fromOffset(-400, -400),
			UDim2.fromOffset(1, 1), nil, {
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
			if part then viewportRightPress = { point = point, part = part, motion = 0 } end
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
	if press and press.motion <= 4 and canOpenViewportContext(press.point) then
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
