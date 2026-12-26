if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local Preferences = require("@internal/preferences")
local PartSnap = require("@internal/part_snap")
local MultiTransform = require("@internal/multi_transform")
local ClothSelection = require("@internal/cloth_selection")
local ClothMarkers = require("@internal/cloth_attachment_markers")
local RunService = game:GetService("RunService")
local Selection = game:GetService("Selection")
local UserInputService = game:GetService("UserInputService")

local editor_ui = require("@internal/editor_ui")
local viewport = require("@internal/viewport")
local picker = require("@internal/picker")
local tokens = editor_ui.tokens

local MAX_RAY_DISTANCE = 2000
local MAX_RAY_SKIPS = 8
local DRAG_THRESHOLD = 4
local DOUBLE_CLICK_TIME = 0.3
local DOUBLE_CLICK_DISTANCE = 6
local GRID_SIZES = { 0.25, 0.5, 1, 2, 4, 8 }
local DRAG_COLOR = Color3.fromRGB(255, 180, 60)

local KEY_MOVE_MODE = Enum.KeyCode.M
local KEY_CYCLE_GRID = Enum.KeyCode.G
local KEY_TOGGLE_SNAP = Enum.KeyCode.N
local KEY_TOGGLE_MAGNET = Enum.KeyCode.B
local KEY_ROTATE = Enum.KeyCode.R
local KEY_CANCEL = Enum.KeyCode.Escape

local state = {
	moveMode = false,
	gridIndex = 3,
	lastClickTime = 0,
	lastClickPart = nil :: Instance?,
}

local drag = {
	pending = false,
	active = false,
	grabbed = nil :: BasePart?,
	startMouse = Vector2.zero,
	parts = {} :: { BasePart },
	startCFrames = {} :: { [BasePart]: CFrame },
	pivotStart = Vector3.zero,
	offset = Vector3.zero,
	rotY = 0,
	lastPoint = nil :: Vector3?,
	lastMode = nil :: string?,
}

local SELECTION_BLUE = Color3.fromRGB(0, 170, 255)
local highlight = Instance.new("BoxHandleAdornment")
highlight.Name = "EditorHoverSelectionBox"
highlight.Color3 = SELECTION_BLUE
highlight.Enabled = false
editor_ui.mountSceneHelper(highlight)

local hud = nil

local HUD_HEIGHT = 26
local HUD_Z = 5900
local HUD_GAP = 6
local HUD_GRID_WIDTH = 112

local HUD_HINTS = {
	{ key = "Shift", text = "height" },
	{ key = "Ctrl", text = "disable grid" },
	{ key = "R", text = "rotate" },
	{ key = "Esc", text = "cancel" },
}

local function createHud()
	local colors = tokens.color
	local overlay = viewport.GetOverlay()

	local bar = editor_ui.frame(
		overlay,
		UDim2.new(0.5, 0, 1, -40),
		UDim2.fromOffset(0, HUD_HEIGHT),
		colors.panelRaised
	)
	bar.Name = "SelectionToolHud"
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.BackgroundTransparency = 1
	bar.AutomaticSize = Enum.AutomaticSize.X
	bar.ZIndex = HUD_Z
	bar.Visible = false
	bar.Active = false
	bar.InputSink = false

	editor_ui.create("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		Padding = UDim.new(0, HUD_GAP),
	}, bar)

	local function pill(width, order)
		local frame = editor_ui.frame(
			bar,
			UDim2.fromOffset(0, 0),
			UDim2.fromOffset(width, HUD_HEIGHT),
			colors.panelRaised,
			tokens.radius.md
		)
		frame.LayoutOrder = order
		frame.ZIndex = HUD_Z
		frame.BackgroundTransparency = 0.1
		frame.Active = false
		frame.InputSink = false
		editor_ui.stroke(frame, colors.borderStrong, 1, 0.25)
		return frame
	end

	local gridPill = pill(HUD_GRID_WIDTH, 1)
	local snapLabel = editor_ui.label(
		gridPill,
		"",
		UDim2.fromOffset(8, 0),
		UDim2.new(1, -16, 1, 0),
		tokens.type.caption,
		colors.text
	)
	snapLabel.ZIndex = HUD_Z + 1

	local hints = {}
	for index, hint in ipairs(HUD_HINTS) do
		local keyWidth = math.max(24, #hint.key * 7 + 12)
		local width = keyWidth + #hint.text * 6 + 24
		local frame = pill(width, index + 1)

		local keycap = editor_ui.frame(
			frame,
			UDim2.fromOffset(5, 4),
			UDim2.fromOffset(keyWidth, HUD_HEIGHT - 8),
			colors.input,
			tokens.radius.sm
		)
		keycap.ZIndex = HUD_Z + 1
		keycap.Active = false
		keycap.InputSink = false

		local keyLabel = editor_ui.label(
			keycap,
			hint.key,
			UDim2.fromOffset(0, 0),
			UDim2.fromScale(1, 1),
			tokens.type.caption,
			colors.text
		)
		keyLabel.TextXAlignment = Enum.TextXAlignment.Center
		keyLabel.ZIndex = HUD_Z + 2

		local actionLabel = editor_ui.label(
			frame,
			hint.text,
			UDim2.fromOffset(keyWidth + 12, 0),
			UDim2.new(1, -keyWidth - 16, 1, 0),
			tokens.type.caption,
			colors.subtext
		)
		actionLabel.ZIndex = HUD_Z + 1
		hints[index] = { frame = frame, width = width }
	end

	return { bar = bar, snap = snapLabel, hints = hints, overlay = overlay, width = -1 }
end

local function updateHud()
	if not hud then
		local ok, result = pcall(createHud)
		if not ok then
			return
		end
		hud = result
	end

	if not state.moveMode or not viewport.IsSceneVisible() then
		hud.bar.Visible = false
		return
	end

	local grid = tonumber(Preferences.get("moveGridSize")) or GRID_SIZES[state.gridIndex]
	hud.snap.Text = Preferences.get("moveGridSnap") and ("Grid: " .. grid .. " studs") or "Grid: off"

	local available = math.max(0, hud.overlay.AbsoluteSize.X - 24)
	local occupied = HUD_GRID_WIDTH
	for _, hint in ipairs(hud.hints) do
		local fits = occupied + HUD_GAP + hint.width <= available
		hint.frame.Visible = fits
		if fits then
			occupied += HUD_GAP + hint.width
		end
	end
	hud.width = hud.overlay.AbsoluteSize.X
	hud.bar.Visible = true
end

local AXIS_COLORS = {
	x = Color3.fromRGB(231, 91, 91),
	y = Color3.fromRGB(81, 184, 122),
	z = Color3.fromRGB(82, 150, 235),
}

local READOUT_ROWS = {
	{ key = "x", prefix = "X", color = AXIS_COLORS.x },
	{ key = "y", prefix = "Y", color = AXIS_COLORS.y },
	{ key = "z", prefix = "Z", color = AXIS_COLORS.z },
	{ key = "dist", prefix = "Dist" },
	{ key = "rot", prefix = "Rot" },
	{ key = "size", prefix = "Size" },
}

local READOUT_WIDTH = 196
local READOUT_ROW_HEIGHT = 16
local READOUT_PAD = 8
local READOUT_Z = 6000

local readout = nil

local function createReadout()
	local tokens = editor_ui.tokens
	local colors = tokens.color

	local height = READOUT_PAD * 2 + 18 + #READOUT_ROWS * READOUT_ROW_HEIGHT + 18

	local frame = editor_ui.frame(
		editor_ui.widgetOverlay(),
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(READOUT_WIDTH, height),
		colors.panelRaised,
		tokens.radius.md
	)
	frame.Name = "MoveReadout"
	frame.BackgroundTransparency = 0.1
	frame.ZIndex = READOUT_Z
	frame.Visible = false
	pcall(function()
		frame.InputSink = false
	end)
	editor_ui.stroke(frame, colors.borderStrong, 1, 0.25)

	local innerWidth = READOUT_WIDTH - READOUT_PAD * 2

	local header = editor_ui.label(
		frame,
		"",
		UDim2.fromOffset(READOUT_PAD, READOUT_PAD),
		UDim2.fromOffset(innerWidth, 18),
		tokens.type.small,
		colors.text
	)
	header.ZIndex = READOUT_Z + 1

	local parts = { frame = frame, header = header }

	local y = READOUT_PAD + 18
	for _, row in ipairs(READOUT_ROWS) do
		local prefix = editor_ui.label(
			frame,
			row.prefix,
			UDim2.fromOffset(READOUT_PAD, y),
			UDim2.fromOffset(34, READOUT_ROW_HEIGHT),
			tokens.type.caption,
			row.color or colors.subtext
		)
		prefix.ZIndex = READOUT_Z + 1

		local value = editor_ui.label(
			frame,
			"",
			UDim2.fromOffset(READOUT_PAD + 34, y),
			UDim2.fromOffset(innerWidth - 34, READOUT_ROW_HEIGHT),
			tokens.type.small,
			colors.text
		)
		value.TextXAlignment = Enum.TextXAlignment.Right
		value.ZIndex = READOUT_Z + 1

		parts[row.key] = value
		y += READOUT_ROW_HEIGHT
	end

	local footer = editor_ui.label(
		frame,
		"",
		UDim2.fromOffset(READOUT_PAD, y + 2),
		UDim2.fromOffset(innerWidth, 14),
		tokens.type.caption,
		colors.muted
	)
	footer.ZIndex = READOUT_Z + 1
	parts.footer = footer

	return parts
end

local function positionReadout(worldPosition: Vector3, radius: number): boolean
	local camera = workspace.CurrentCamera
	if not readout or not camera then
		return false
	end

	local onScreen, centerX, centerY = camera:WorldToViewportPoint(worldPosition)
	if not onScreen or type(centerX) ~= "number" or type(centerY) ~= "number" then
		return false
	end
	local center = viewport.ViewportToScreenPoint(Vector2.new(centerX, centerY))
	if not center then
		return false
	end
	centerX, centerY = center.X, center.Y

	local spread = 40
	local _, edgeX = camera:WorldToViewportPoint(worldPosition + camera.CFrame.RightVector * radius)
	if type(edgeX) == "number" then
		local edge = viewport.ViewportToScreenPoint(Vector2.new(edgeX, 0))
		if edge then
			spread = math.clamp(math.abs(edge.X - centerX), 12, 400)
		end
	end

	local screen = workspace:GetWindowDimensions()
	local width = readout.frame.Size.X.Offset
	local height = readout.frame.Size.Y.Offset
	local margin = 4
	local gap = 16

	local x = centerX + spread + gap
	if x + width > screen.X - margin then
		x = centerX - spread - gap - width
	end
	local y = centerY - height / 2

	x = math.clamp(x, margin, math.max(margin, screen.X - width - margin))
	y = math.clamp(y, margin, math.max(margin, screen.Y - height - margin))

	readout.frame.Position = UDim2.fromOffset(x, y)
	return true
end

local function hideReadout()
	if readout then
		readout.frame.Visible = false
	end
end

local function updateReadout(info)
	if not readout then
		readout = createReadout()
	end

	readout.header.Text = info.header
	readout.x.Text = string.format("%+.2f studs", info.delta.X)
	readout.y.Text = string.format("%+.2f studs", info.delta.Y)
	readout.z.Text = string.format("%+.2f studs", info.delta.Z)
	readout.dist.Text = string.format("%.2f studs", info.delta.Magnitude)
	readout.rot.Text = string.format("%d°", math.round(math.deg(info.rotation)))

	local sizeDelta = info.sizeDelta
	if sizeDelta.Magnitude < 1e-3 then
		readout.size.Text = "none"
	else
		readout.size.Text = string.format("%+.2f, %+.2f, %+.2f", sizeDelta.X, sizeDelta.Y, sizeDelta.Z)
	end

	readout.footer.Text = info.footer

	readout.frame.Visible = positionReadout(info.position, info.radius)
end

local hoveredPart
local function setHover(part: Instance?)
	if part and not editor_ui.isAlive(part) then
		part = nil
	end
	if hoveredPart == part and highlight.Enabled == (part ~= nil) then
		return
	end
	hoveredPart = part
	highlight.Adornee = part
	highlight.Enabled = part ~= nil
end

local GIZMO_ADORNMENT_NAMES = { "ViewportHandles", "ViewportArcHandles" }
local gizmoPointerCaptured = false

local function gizmoCapturesMouse(point: Vector2?): boolean
	if gizmoPointerCaptured then
		return true
	end
	point = point or UserInputService:GetMouseLocation()
	for _, name in ipairs(GIZMO_ADORNMENT_NAMES) do
		local adornment = editor_ui.findSceneHelper(name)
		if adornment and adornment.Visible then
			if adornment.Dragging then
				return true
			end
			local success, hit = pcall(function()
				return adornment:HitTest(point.X, point.Y)
			end)
			if success then
				if hit then
					return true
				end
			elseif adornment.Hovered then
				return true
			end
		end
	end
	return false
end

local hoverDirty = true
local hoverElapsed = 0
local lastReferenceMode = false
-- The processed flag is also set for the viewport's own GUI surface, so it
-- cannot tell us whether the cursor is over a button or over a 3D part.
UserInputService.InputChanged:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseMovement then
		hoverDirty = true
	end
end)

-- The engine's processed flag ignores passive panels and transparent hit
-- targets. Test overlay geometry too, before selection changes can dismiss UI.
local function paintsOverlay(gui: GuiObject): boolean
	if gui.BackgroundTransparency < 1 then
		return true
	end
	if gui:IsA("TextLabel") or gui:IsA("TextButton") or gui:IsA("TextBox") then
		return gui.TextTransparency < 1 and gui.Text ~= ""
	end
	if gui:IsA("ImageLabel") or gui:IsA("ImageButton") then
		return gui.ImageTransparency < 1 and gui.Image ~= ""
	end
	return false
end

local function overlayContainsPointer(root: Instance, point: Vector2, ignored: Instance?): boolean
	for _, child in ipairs(root:GetChildren()) do
		if child:IsA("GuiObject") then
			if
				not child.Visible
				or child == ignored
				or child == (hud and hud.bar)
				or child == (readout and readout.frame)
			then
				continue
			end
			local position, size = child.AbsolutePosition, child.AbsoluteSize
			local inside = point.X >= position.X
				and point.X < position.X + size.X
				and point.Y >= position.Y
				and point.Y < position.Y + size.Y
			-- Empty transparent buttons can be layout/hit-test containers too.
			-- Their visible children still block; their empty bounds do not.
			if inside and paintsOverlay(child) then
				return true
			end
			if (inside or not child.ClipsDescendants) and overlayContainsPointer(child, point, ignored) then
				return true
			end
		end
	end
	return false
end

local function canUseViewport(point: Vector2?): boolean
	point = point or UserInputService:GetMouseLocation()
	if not viewport.ContainsPoint(point) then
		return false
	end
	local tool = viewport.GetSelectionTool()
	for _, root in ipairs(game.CoreGui:GetChildren()) do
		if
			root:IsA("ScreenGui")
			and root.Enabled
			and root.RenderOnTop
			and overlayContainsPointer(root, point, tool and tool.overlay)
		then
			return false
		end
	end

	-- Project ScreenGuis live under StarterGui rather than CoreGui. The
	-- processed flag can still be set for the transparent viewport surface,
	-- so include the project's actual GUI hit-test before allowing 3D picks.
	local guiEditor = viewport.GetUIEditor and viewport.GetUIEditor()
	if guiEditor then
		local hit = guiEditor:findAt(point, true)
		if hit and not guiEditor:isWorldObject(hit) then
			return false
		end
	end
	return true
end

local function isPickable(inst: Instance, forReference: boolean?): boolean
	if not inst then
		return false
	end
	if not inst:IsA("BasePart") then
		return false
	end
	if inst:IsA("Terrain") then
		return false
	end
	if forReference then
		return true
	end
	if inst.Locked then
		return false
	end
	return true
end

local raycastParams = RaycastParams.new()
raycastParams.FilterType = Enum.RaycastFilterType.Exclude
raycastParams.RespectCanCollide = false

local function getMouseRay(point: Vector2?): Ray?
	local camera = workspace.CurrentCamera
	if not camera then
		return nil
	end
	local pos = viewport.ScreenToViewportPoint(point or UserInputService:GetMouseLocation())
	if not pos then
		return nil
	end
	return camera:ViewportPointToRay(pos.X, pos.Y)
end

local PICK_RADIUS_2D = 2

local function pickPart2D(point: Vector2?): Instance?
	local pos = viewport.ScreenToViewportPoint(point or UserInputService:GetMouseLocation())
	if not pos then
		return nil
	end
	local ok, hit = pcall(function()
		local physics = game:GetService("Workspace2D")
		local camera = physics.CurrentCamera
		local world = if camera and camera.Enabled then camera:ScreenToWorldPoint(pos) else pos
		local zoom = if camera and camera.Enabled then math.max(camera.Zoom, 0.01) else 1
		local params = OverlapParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { editor_ui.editorSceneFolder() }
		local parts = physics:GetPartBoundsInRadius(world, PICK_RADIUS_2D / zoom, params)
		return parts[1]
	end)
	return if ok then hit else nil
end

local function is2DScene(): boolean
	local ok, d2 = pcall(function()
		return workspace.Dimension == Enum.Dimension.D2
	end)
	return ok and d2
end

local function pickPart(forReference: boolean?, point: Vector2?): (Instance?, RaycastResult?)
	if forReference and is2DScene() then
		return pickPart2D(point), nil
	end
	local ray = getMouseRay(point)
	if not ray then
		return nil, nil
	end

	-- Exclude all editor-owned helpers (including invisible transform proxies)
	-- from picking, not just the hover adornment.
	local excluded = { editor_ui.editorSceneFolder() }
	for _ = 1, MAX_RAY_SKIPS do
		raycastParams.FilterDescendantsInstances = excluded
		local result = workspace:Raycast(ray.Origin, ray.Direction * MAX_RAY_DISTANCE, raycastParams)
		if not result then
			break
		end
		if isPickable(result.Instance, forReference) then
			if not forReference then
				local distance = (result.Position - ray.Origin).Magnitude
				local cloth = ClothSelection.pick(ray, distance)
				if cloth then
					return cloth, nil
				end
			end
			return result.Instance :: BasePart, result
		end
		table.insert(excluded, result.Instance)
	end
	if not forReference then
		local cloth = ClothSelection.pick(ray, MAX_RAY_DISTANCE)
		if cloth then
			return cloth, nil
		end
	end
	return nil, nil
end

local function isSelected(part: Instance): boolean
	for _, inst in ipairs(Selection:Get()) do
		if inst == part or part:IsDescendantOf(inst) then
			return true
		end
	end
	return false
end

local function toggleInSelection(inst: Instance)
	local current = Selection:Get()
	for i, existing in ipairs(current) do
		if existing == inst then
			table.remove(current, i)
			Selection:Set(current)
			return
		end
	end
	table.insert(current, inst)
	Selection:Set(current)
end

local function getSelectableModel(part: Instance): Instance?
	local model = part:FindFirstAncestorOfClass("Model")
	if model and model ~= workspace then
		return model
	end
	return nil
end

local function collectMovableParts(): { BasePart }
	return MultiTransform.collect(Selection:Get())
end

local snapHighlight = Instance.new("BoxHandleAdornment")
snapHighlight.Name = "PartSnapTarget"
snapHighlight.Color3 = Color3.fromRGB(85, 215, 175)
snapHighlight.Enabled = false
editor_ui.mountSceneHelper(snapHighlight)

local gizmo = {
	active = false,
	cancelled = false,
	correction = Vector3.zero,
	snapPart = nil :: BasePart?,
	snapKind = nil :: string?,
	candidates = {} :: { BasePart },
	lastQuery = 0,
	lastQueryPosition = Vector3.zero,
	axes = {} :: { Vector3 },
	nativeFirst = nil :: BasePart?,
	nativeParts = {} :: { [BasePart]: boolean },
	excluded = {} :: { [BasePart]: boolean },
	parts = {} :: { BasePart },
	startCFrames = {} :: { [BasePart]: CFrame },
	startSizes = {} :: { [BasePart]: Vector3 },
	startCenter = Vector3.zero,
	first = nil :: BasePart?,
	proxy = nil :: BasePart?,
	proxyStartCFrame = nil :: CFrame?,
	proxyStartSize = nil :: Vector3?,
	mode = nil :: string?,
}

local function gizmoDragging(): boolean
	for _, name in ipairs(GIZMO_ADORNMENT_NAMES) do
		local adornment = editor_ui.findSceneHelper(name)
		if adornment and adornment.Visible and adornment.Dragging then
			return true
		end
	end
	return false
end

local function centroidOf(parts: { BasePart }): Vector3
	local sum = Vector3.zero
	local count = 0
	for _, part in ipairs(parts) do
		if editor_ui.isAlive(part) and part.Parent then
			sum += part.Position
			count += 1
		end
	end
	return count > 0 and sum / count or Vector3.zero
end

-- Record only the final manipulation once, not the hundreds of intermediate
-- CFrame/Size updates emitted by dragging handles.
local function recordTransform(label, parts, startCFrames, startSizes)
	local before = {}
	local after = {}
	local changed = false
	for _, part in ipairs(parts) do
		if editor_ui.isAlive(part) and part.Parent and startCFrames[part] then
			local oldSize = startSizes and startSizes[part] or part.Size
			local newCFrame, newSize = part.CFrame, part.Size
			before[part] = { cframe = startCFrames[part], size = oldSize }
			after[part] = { cframe = newCFrame, size = newSize }
			if newCFrame ~= startCFrames[part] or newSize ~= oldSize then
				changed = true
			end
		end
	end
	if not changed then
		return
	end
	local function restore(states)
		for part, values in pairs(states) do
			if editor_ui.isAlive(part) and part.Parent then
				part.Size = values.size
				part.CFrame = values.cframe
			end
		end
		viewport.RefreshTransformProxy()
	end
	editor_ui.history.record(label, function()
		restore(before)
	end, function()
		restore(after)
	end)
end

local function beginGizmoTracking()
	local selected = Selection:Get()[1]
	if not selected then
		return
	end

	local proxy = viewport.GetTransformProxy()
	local parts = {}
	local excluded = {}
	for _, part in ipairs(collectMovableParts()) do
		-- A proxy is moved natively; all selected parts must follow it.
		-- Without a proxy, native Handles only moves the first Adornee.
		if proxy or part == selected or part:IsDescendantOf(selected) then
			table.insert(parts, part)
		end
		excluded[part] = true
	end
	if #parts == 0 then
		return
	end

	local handles = editor_ui.findSceneHelper("ViewportHandles")
	local rotating = editor_ui.findSceneHelper("ViewportArcHandles")
	local mode = if rotating and rotating.Dragging
		then "Rotate"
		else if handles and handles.Style == Enum.HandlesStyle.Resize then "Size" else "Move"

	gizmo.active = true
	gizmo.cancelled = false
	gizmo.proxy = proxy
	gizmo.mode = mode
	if proxy then
		gizmo.proxyStartCFrame, gizmo.proxyStartSize = viewport.GetTransformProxyBase()
	else
		gizmo.proxyStartCFrame, gizmo.proxyStartSize = nil, nil
	end
	gizmo.parts = parts
	gizmo.first = parts[1]
	gizmo.excluded = excluded
	gizmo.startCFrames = {}
	gizmo.startSizes = {}
	gizmo.correction = Vector3.zero
	gizmo.candidates = {}
	gizmo.lastQuery = math.huge
	gizmo.lastQueryPosition = Vector3.zero
	gizmo.snapPart = nil
	gizmo.snapKind = nil
	for _, part in ipairs(parts) do
		gizmo.startCFrames[part] = part.CFrame
		gizmo.startSizes[part] = part.Size
	end
	gizmo.startCenter = centroidOf(parts)
	local firstCF = parts[1].CFrame
	if proxy or selected:IsA("Model") then
		gizmo.axes = { Vector3.xAxis, Vector3.yAxis, Vector3.zAxis }
	else
		gizmo.axes = { firstCF.RightVector, firstCF.UpVector, -firstCF.LookVector }
	end
end

local function restoreGizmoSelection()
	for _, part in ipairs(gizmo.parts) do
		if editor_ui.isAlive(part) and part.Parent and gizmo.startCFrames[part] then
			part.Size = gizmo.startSizes[part]
			part.CFrame = gizmo.startCFrames[part]
		end
	end
end

local function applyMultiGizmo()
	local proxy = gizmo.proxy
	if not proxy or not editor_ui.isAlive(proxy) or not gizmo.proxyStartCFrame then
		return
	end
	MultiTransform.apply(
		gizmo.parts,
		gizmo.startCFrames,
		gizmo.startSizes,
		gizmo.proxyStartCFrame,
		gizmo.proxyStartSize,
		proxy.CFrame,
		proxy.Size,
		gizmo.mode
	)
end

local function updateMagnetSnap(dt: number?)
	if not gizmo.active or not gizmo.first or not editor_ui.isAlive(gizmo.first) then
		return
	end

	local handles = editor_ui.findSceneHelper("ViewportHandles")
	local moving = handles and handles.Visible and handles.Dragging and handles.Style == Enum.HandlesStyle.Movement
	local enabled = moving
		and Preferences.get("moveMagnetSnap")
		and not UserInputService:IsKeyDown(Enum.KeyCode.LeftAlt)
		and not UserInputService:IsKeyDown(Enum.KeyCode.RightAlt)
	local tolerance = tonumber(Preferences.get("moveMagnetDistance")) or 0.5
	if not enabled or tolerance <= 0 then
		-- Multi-selection is rebuilt from the immutable drag snapshot each
		-- frame, so there is no previous correction to subtract.
		if not gizmo.proxy and gizmo.correction.Magnitude > 0 then
			for _, part in ipairs(gizmo.parts) do
				if editor_ui.isAlive(part) and part.Parent then
					part.CFrame += -gizmo.correction
				end
			end
		end
		gizmo.correction = Vector3.zero
		gizmo.snapPart = nil
		gizmo.snapKind = nil
		snapHighlight.Enabled = false
		return
	end

	local center = centroidOf(gizmo.parts)
	gizmo.lastQuery += math.max(0, dt or 0)
	if gizmo.lastQuery >= 0.12 or (center - gizmo.lastQueryPosition).Magnitude >= 0.75 then
		gizmo.lastQuery = 0
		gizmo.lastQueryPosition = center
		local radius = 0
		for _, part in ipairs(gizmo.parts) do
			if editor_ui.isAlive(part) and part.Parent then
				radius = math.max(radius, (part.Position - center).Magnitude + part.Size.Magnitude * 0.5)
			end
		end
		local ok, candidates = pcall(function()
			return workspace:GetPartBoundsInRadius(center, math.max(2, radius + tolerance + 1))
		end)
		gizmo.candidates = {}
		if ok and type(candidates) == "table" then
			for _, part in ipairs(candidates) do
				if part:IsA("BasePart") and not part:IsA("Terrain") and not gizmo.excluded[part]
					and not editor_ui.isEditorSceneObject(part) then
					table.insert(gizmo.candidates, part)
				end
			end
		end
	end

	-- Remove the previous correction to recover the native mouse movement.
	-- Always resolve against the original transforms, never an accumulated snap.
	local rawDelta = if gizmo.proxy and gizmo.proxyStartCFrame
		then gizmo.proxy.CFrame.Position - gizmo.proxyStartCFrame.Position
		else centroidOf(gizmo.parts) - gizmo.startCenter - gizmo.correction
	local centersOnly = UserInputService:IsKeyDown(Enum.KeyCode.C)
	local correction, target, kind = PartSnap.find(
		gizmo.parts,
		gizmo.startCFrames,
		gizmo.candidates,
		gizmo.excluded,
		rawDelta,
		gizmo.axes,
		tolerance,
		centersOnly
	)
	local nextCorrection = correction or Vector3.zero
	local change = if gizmo.proxy then nextCorrection else nextCorrection - gizmo.correction
	if change.Magnitude > 0 then
		for _, part in ipairs(gizmo.parts) do
			if editor_ui.isAlive(part) and part.Parent then
				part.CFrame += change
			end
		end
	end
	gizmo.correction = nextCorrection
	gizmo.snapPart = target
	gizmo.snapKind = kind
	snapHighlight.Adornee = target
	snapHighlight.Enabled = target ~= nil
end

local function updateGizmoTracking(dt: number?)
	if gizmo.cancelled then
		restoreGizmoSelection()
		return
	end
	applyMultiGizmo()
	updateMagnetSnap(dt)
	local first = gizmo.first
	if not editor_ui.isAlive(first) or not first.Parent then
		return
	end

	local center = centroidOf(gizmo.parts)
	local delta = center - gizmo.startCenter

	local startCFrame = gizmo.startCFrames[first]
	local startRotation = startCFrame - startCFrame.Position
	local currentRotation = first.CFrame - first.CFrame.Position
	local _, angle = (startRotation:Inverse() * currentRotation):ToAxisAngle()

	local sizeDelta = first.Size - gizmo.startSizes[first]

	local header = "Moving"
	if gizmo.mode == "Size" or sizeDelta.Magnitude >= 1e-3 then
		header = "Resizing"
	elseif gizmo.mode == "Rotate" or angle >= math.rad(0.05) then
		header = "Rotating"
	end
	local count = #gizmo.parts
	header = header .. (count == 1 and " 1 part" or (" " .. count .. " parts"))

	updateReadout({
		position = center,
		radius = first.Size.Magnitude / 2,
		delta = delta,
		rotation = angle,
		sizeDelta = sizeDelta,
		header = header,
		footer = gizmo.snapKind and ("Gizmo | " .. gizmo.snapKind .. " snap") or "Gizmo",
	})
end

local function endGizmoTracking()
	if gizmo.cancelled then
		restoreGizmoSelection()
	else
		recordTransform("Transform parts", gizmo.parts, gizmo.startCFrames, gizmo.startSizes)
	end
	local hadProxy = gizmo.proxy ~= nil
	gizmo.active = false
	gizmo.cancelled = false
	gizmo.proxy = nil
	gizmo.proxyStartCFrame = nil
	gizmo.proxyStartSize = nil
	gizmo.mode = nil
	gizmo.parts = {}
	gizmo.startCFrames = {}
	gizmo.startSizes = {}
	gizmo.candidates = {}
	gizmo.excluded = {}
	gizmo.axes = {}
	gizmo.correction = Vector3.zero
	gizmo.snapPart = nil
	gizmo.snapKind = nil
	gizmo.first = nil
	snapHighlight.Adornee = nil
	snapHighlight.Enabled = false
	if hadProxy then
		viewport.RefreshTransformProxy()
	end
	hideReadout()
end

local function intersectPlane(ray: Ray, origin: Vector3, normal: Vector3): Vector3?
	local denom = ray.Direction:Dot(normal)
	if math.abs(denom) < 1e-3 then
		return nil
	end
	local t = (origin - ray.Origin):Dot(normal) / denom
	if t < 0 or t > MAX_RAY_DISTANCE then
		return nil
	end
	return ray.Origin + ray.Direction * t
end

local function snapValue(value: number, grid: number): number
	return math.round(value / grid) * grid
end

local function beginDrag()
	drag.pending = false

	local parts = collectMovableParts()
	if #parts == 0 or not editor_ui.isAlive(drag.grabbed) then
		return
	end

	drag.active = true
	drag.parts = parts
	drag.startCFrames = {}
	for _, part in ipairs(parts) do
		drag.startCFrames[part] = part.CFrame
	end
	drag.pivotStart = drag.grabbed.CFrame.Position
	drag.offset = Vector3.zero
	drag.rotY = 0
	drag.lastPoint = nil
	drag.lastMode = nil

	highlight.Color3 = DRAG_COLOR
	setHover(drag.grabbed)
end

local function applyDrag()
	local camera = workspace.CurrentCamera
	local ray = getMouseRay()
	if not camera or not ray then
		return
	end

	local vertical = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
	local mode = vertical and "vertical" or "horizontal"

	local current = drag.pivotStart + drag.offset
	local normal
	if vertical then
		local look = camera.CFrame.LookVector
		local flat = Vector3.new(look.X, 0, look.Z)
		normal = flat.Magnitude > 1e-3 and -flat.Unit or Vector3.zAxis
	else
		normal = Vector3.yAxis
	end

	local point = intersectPlane(ray, current, normal)
	if point then
		if drag.lastPoint and drag.lastMode == mode then
			local delta = point - drag.lastPoint
			if vertical then
				delta = Vector3.new(0, delta.Y, 0)
			else
				delta = Vector3.new(delta.X, 0, delta.Z)
			end
			drag.offset += delta
		end
		drag.lastPoint = point
		drag.lastMode = mode
	end

	local ctrl = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
	local snap = Preferences.get("moveGridSnap") and not ctrl
	local target = drag.pivotStart + drag.offset
	if snap then
		local grid = tonumber(Preferences.get("moveGridSize")) or GRID_SIZES[state.gridIndex]
		if vertical then
			target = Vector3.new(target.X, snapValue(target.Y, grid), target.Z)
		else
			target = Vector3.new(snapValue(target.X, grid), target.Y, snapValue(target.Z, grid))
		end
	end

	local rotation = CFrame.Angles(0, drag.rotY, 0)
	local pivotInverse = CFrame.new(drag.pivotStart):Inverse()
	for _, part in ipairs(drag.parts) do
		if editor_ui.isAlive(part) and part.Parent then
			local relative = pivotInverse * drag.startCFrames[part]
			part.CFrame = CFrame.new(target) * rotation * relative
		end
	end

	local grabbed = drag.grabbed
	if grabbed then
		local count = #drag.parts
		updateReadout({
			position = grabbed.Position,
			radius = grabbed.Size.Magnitude / 2,
			delta = target - drag.pivotStart,
			rotation = drag.rotY % (math.pi * 2),
			sizeDelta = Vector3.zero,
			header = count == 1 and "Moving 1 part" or ("Moving " .. count .. " parts"),
			footer = (vertical and "Vertical" or "Horizontal")
				.. "  |  "
				.. (snap and ("Snap " .. GRID_SIZES[state.gridIndex]) or "Snap off"),
		})
	end
end

local function endDrag(commit: boolean)
	if not drag.active then
		drag.pending = false
		return
	end

	if not commit then
		for part, cf in pairs(drag.startCFrames) do
			if editor_ui.isAlive(part) and part.Parent then
				part.CFrame = cf
			end
		end
	else
		recordTransform("Move parts", drag.parts, drag.startCFrames)
	end

	drag.active = false
	drag.pending = false
	drag.grabbed = nil
	drag.parts = {}
	drag.startCFrames = {}
	drag.lastPoint = nil
	drag.lastMode = nil

	highlight.Color3 = SELECTION_BLUE
	setHover(nil)
	hideReadout()
end

local function setMoveMode(enabled: boolean)
	if state.moveMode == enabled then
		return
	end
	if drag.active then
		endDrag(true)
	end
	state.moveMode = enabled
	updateHud()
end

RunService.RenderStepped:Connect(function(dt)
	ClothMarkers.update(viewport)
	if gizmoPointerCaptured and not UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then
		gizmoPointerCaptured = false
	end
	if hud and state.moveMode then
		local visible = viewport.IsSceneVisible()
		if hud.width ~= hud.overlay.AbsoluteSize.X or hud.bar.Visible ~= visible then
			updateHud()
		end
	end

	if drag.active then
		if
			not editor_ui.isAlive(drag.grabbed)
			or not UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
		then
			endDrag(true)
			return
		end
		applyDrag()
		return
	end

	if drag.pending then
		local moved = (UserInputService:GetMouseLocation() - drag.startMouse).Magnitude
		if moved >= DRAG_THRESHOLD then
			beginDrag()
		end
		return
	end

	if (gizmo.active or UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)) and gizmoDragging() then
		if not gizmo.active then
			beginGizmoTracking()
		end
		if gizmo.active then
			updateGizmoTracking(dt)
		end
		setHover(nil)
		return
	elseif gizmo.active then
		endGizmoTracking()
	end

	local referenceMode = picker.isActive()
	if referenceMode ~= lastReferenceMode then
		lastReferenceMode = referenceMode
		hoverDirty = true
	end

	if not referenceMode and viewport.GetSelectionTool() ~= nil then
		setHover(nil)
		if referenceMode then
			picker.setViewportTarget(nil)
		end
		hoverDirty = true
		return
	end

	hoverElapsed += math.max(dt or 0, 0)
	if not hoverDirty and hoverElapsed < 1 / 30 then
		return
	end
	hoverDirty = false
	hoverElapsed = 0

	local point = UserInputService:GetMouseLocation()
	if referenceMode then
		setHover(nil)
		picker.setViewportTarget(canUseViewport(point) and pickPart(true, point) or nil)
		return
	end

	if is2DScene() then
		setHover(nil)
		return
	end

	if
		UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
		or not canUseViewport(point)
		or gizmoCapturesMouse()
	then
		setHover(nil)
		return
	end

	setHover(pickPart(false, point))
end)

local function doubleClickedModel(target: Instance?, point: Vector2): Instance?
	local previous = state.lastClickPoint
	if
		not target
		or target ~= state.lastClickPart
		or os.clock() - state.lastClickTime > DOUBLE_CLICK_TIME
		or not previous
		or (point - previous).Magnitude > DOUBLE_CLICK_DISTANCE
	then
		return nil
	end
	return getSelectableModel(target)
end

local function handleClick(target: Instance?, point: Vector2)
	local additive = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
		or UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)

	if state.moveMode then
		additive = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
			or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
	end

	if not target then
		if not additive then
			Selection:Set({})
		end
		return
	end

	local model = doubleClickedModel(target, point)
	state.lastClickPart = target
	state.lastClickTime = os.clock()
	state.lastClickPoint = point

	if model then
		Selection:Set({ model })
		return
	end

	if additive then
		toggleInSelection(target)
	elseif state.moveMode and isSelected(target) then
		return
	else
		Selection:Set({ target })
	end
end

UserInputService.InputBegan:Connect(function(input, processed)
	hoverDirty = true
	-- MouseButton1 can be marked processed merely because the pointer is
	-- inside the transparent viewport overlay. Only block real UI occlusion.
	if processed and not (input.UserInputType == Enum.UserInputType.MouseButton1 and canUseViewport()) then
		return
	end

	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		local point = Vector2.new(input.Position.X, input.Position.Y)
		if picker.isActive() then
			if canUseViewport(point) then
				picker.queueViewportPick(pickPart(true, point))
			end
			return
		end
		if not canUseViewport(point) then
			return
		end
		if is2DScene() then
			return
		end
		local guiEditor = viewport.GetUIEditor and viewport.GetUIEditor()
		if guiEditor and (guiEditor:IsDragging() or guiEditor:SelectionContains(point)) then
			return
		end
		if gizmoCapturesMouse(point) then
			local model = viewport.GetSelectionTool() == nil and doubleClickedModel(pickPart(false, point), point)
			if model then
				state.lastClickPart = nil
				Selection:Set({ model })
			end
			gizmoPointerCaptured = true
			drag.pending = false
			return
		end
		local tool = viewport.GetSelectionTool()
		if tool then
			tool:Pick(UserInputService:GetMouseLocation())
			return
		end

		local target = pickPart(false, point)
		handleClick(target, point)

		if state.moveMode and target and target:IsA("BasePart") and isSelected(target) then
			drag.pending = true
			drag.grabbed = target
			drag.startMouse = UserInputService:GetMouseLocation()
		end
		return
	end

	if not Preferences.get("enableKeyboardShortcuts") or input.UserInputType ~= Enum.UserInputType.Keyboard then
		return
	end
	if UserInputService:GetFocusedTextBox() ~= nil or picker.isActive() then
		return
	end

	local key = input.KeyCode
	if key == KEY_MOVE_MODE then
		setMoveMode(not state.moveMode)
	elseif key == KEY_CYCLE_GRID
		and not UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
		and not UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
	then
		state.gridIndex = state.gridIndex % #GRID_SIZES + 1
		Preferences.set("moveGridSize", tostring(GRID_SIZES[state.gridIndex]))
		updateHud()
	elseif key == KEY_TOGGLE_SNAP
		and not UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
		and not UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
	then
		Preferences.set("moveGridSnap", not Preferences.get("moveGridSnap"))
		updateHud()
	elseif key == KEY_TOGGLE_MAGNET then
		Preferences.set("moveMagnetSnap", not Preferences.get("moveMagnetSnap"))
	elseif
		key == KEY_ROTATE
		and drag.active
		and not UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
		and not UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
	then
		drag.rotY += math.pi / 2
	elseif key == KEY_CANCEL then
		if drag.active then
			endDrag(false)
		elseif gizmo.active then
			gizmo.cancelled = true
			restoreGizmoSelection()
		else
			drag.pending = false
		end
	end
end)

local function focusOn(target: Instance)
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end

	local center, radius
	if target:IsA("BasePart") then
		center = target.CFrame.Position
		radius = target.Size.Magnitude / 2
	elseif target:IsA("Attachment") then
		center = target.WorldPosition
		radius = 0.5
	elseif target:IsA("Cloth") then
		local ok, position = pcall(function()
			return target:GetVertexPosition(1)
		end)
		if not ok or not position then return end
		center = position
		radius = math.max(target.Size.X, target.Size.Y) / 2
	elseif target:IsA("Model") then
		local cf, size = target:GetBoundingBox()
		center = cf.Position
		radius = size.Magnitude / 2
	else
		return
	end

	local look = camera.CFrame.LookVector
	local distance = math.max(radius * 2.5, 4)
	local position = center - look * distance

	camera.CFrame = CFrame.lookAt(position, center)
end

UserInputService.InputEnded:Connect(function(input, processed)
	hoverDirty = true
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		gizmoPointerCaptured = false
		if drag.active then
			endDrag(true)
		else
			drag.pending = false
		end
	elseif
		Preferences.get("enableKeyboardShortcuts")
		and input.KeyCode == Enum.KeyCode.F
		and not processed
		and not picker.isActive()
		and canUseViewport()
		and UserInputService:GetFocusedTextBox() == nil
	then
		local selection = Selection:Get()[1]
		if selection then
			focusOn(selection)
		end
	end
end)
