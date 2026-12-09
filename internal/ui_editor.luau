local Preferences = require("@internal/preferences")
local UI = require("@internal/editor_ui")
local picker = require("@internal/picker")

local Selection = game:GetService("Selection")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local colors = UI.colors
local tokens = UI.tokens

local HANDLE_SIZE = 7
local MIN_SIZE = 4
local Z = 10
local MENU_Z = 50000
local ROW_H, MENU_W = 24, 214
local GUIDE_THRESHOLD = 6
local WHITE = Color3.new(1, 1, 1)
local GUIDE_COLOR = Color3.fromRGB(255, 82, 170)
local NONE = {}
local LOCK_ATTR = "GuiEditorLocked"
local SNAP_PROPS = { "Name", "Position", "Size", "AnchorPoint", "Rotation", "ZIndex", "Visible", "Parent" }
local INSERTABLE = { "Frame", "TextLabel", "TextButton", "TextBox", "ImageLabel", "ImageButton", "ScrollingFrame" }

local RESIZE_HANDLES = {
	{ name = "NW", x = 0, y = 0, l = true, t = true, corner = true },
	{ name = "N", x = 0.5, y = 0, t = true },
	{ name = "NE", x = 1, y = 0, r = true, t = true, corner = true },
	{ name = "E", x = 1, y = 0.5, r = true },
	{ name = "SE", x = 1, y = 1, r = true, b = true, corner = true },
	{ name = "S", x = 0.5, y = 1, b = true },
	{ name = "SW", x = 0, y = 1, l = true, b = true, corner = true },
	{ name = "W", x = 0, y = 0.5, l = true },
}

local ARROWS = {
	[Enum.KeyCode.Left] = Vector2.new(-1, 0),
	[Enum.KeyCode.Right] = Vector2.new(1, 0),
	[Enum.KeyCode.Up] = Vector2.new(0, -1),
	[Enum.KeyCode.Down] = Vector2.new(0, 1),
}

local ANCHORS = {
	{ "Top Left", Vector2.new(0, 0) },
	{ "Top", Vector2.new(0.5, 0) },
	{ "Top Right", Vector2.new(1, 0) },
	{ "Left", Vector2.new(0, 0.5) },
	{ "Center", Vector2.new(0.5, 0.5) },
	{ "Right", Vector2.new(1, 0.5) },
	{ "Bottom Left", Vector2.new(0, 1) },
	{ "Bottom", Vector2.new(0.5, 1) },
	{ "Bottom Right", Vector2.new(1, 1) },
}

local function toastMessage(kind, title, message)
	pcall(function()
		UI.toast("files", {
			type = kind,
			title = title,
			message = message,
			details = "",
			detailsTitle = "",
			backgroundTransparency = 0.4,
			blur = true,
			duration = 5,
		})
	end)
end

local Editor = {}
Editor.__index = Editor

local function damp(current, target, speed, dt)
	return current + (target - current) * (1 - math.exp(-speed * dt))
end

local function dampAngle(current, target, speed, dt)
	local delta = ((target - current + 180) % 360) - 180
	return current + delta * (1 - math.exp(-speed * dt))
end

local function round(n)
	return math.floor(n + 0.5)
end

local function shiftUDim(u, deltaPx, span)
	if u.Scale ~= 0 and u.Offset == 0 and span > 0 then
		return UDim.new(u.Scale + deltaPx / span, 0)
	end

	return UDim.new(u.Scale, round(u.Offset + deltaPx))
end

local function udim2(x, y)
	return UDim2.new(x.Scale, x.Offset, y.Scale, y.Offset)
end

local function optionValue(value)
	if type(value) == "function" then
		return value() == true
	end
	return value == true
end

local function snapValue(value, origin, step)
	return math.floor((value - origin) / step + 0.5) * step + origin
end

local function stepUDim2(current, goal, k)
	local function s(a, b)
		return a + (b - a) * k
	end

	return UDim2.new(
		s(current.X.Scale, goal.X.Scale),
		s(current.X.Offset, goal.X.Offset),
		s(current.Y.Scale, goal.Y.Scale),
		s(current.Y.Offset, goal.Y.Offset)
	)
end

local function closeUDim2(a, b)
	return math.abs(a.X.Scale - b.X.Scale) < 0.0005
		and math.abs(a.Y.Scale - b.Y.Scale) < 0.0005
		and math.abs(a.X.Offset - b.X.Offset) < 0.2
		and math.abs(a.Y.Offset - b.Y.Offset) < 0.2
end

local function isShift()
	return UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)
end

local function isCtrl()
	return UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
end

local function isAlt()
	return UserInputService:IsKeyDown(Enum.KeyCode.LeftAlt)
end

local function newRect()
	return { x = 0, y = 0, w = 0, h = 0, rot = 0, alpha = 0, ready = false }
end

local function stepRect(r, x, y, w, h, rot, speed, dt, instant)
	if instant or not r.ready then
		r.x, r.y, r.w, r.h, r.rot = x, y, w, h, rot
		r.ready = true
		return
	end

	r.x = damp(r.x, x, speed, dt)
	r.y = damp(r.y, y, speed, dt)
	r.w = damp(r.w, w, speed, dt)
	r.h = damp(r.h, h, speed, dt)
	r.rot = dampAngle(r.rot, rot, speed, dt)

	if math.abs(r.x - x) < 0.05 then
		r.x = x
	end
	if math.abs(r.y - y) < 0.05 then
		r.y = y
	end
	if math.abs(r.w - w) < 0.05 then
		r.w = w
	end
	if math.abs(r.h - h) < 0.05 then
		r.h = h
	end
	if math.abs(((rot - r.rot + 180) % 360) - 180) < 0.05 then
		r.rot = rot
	end
end

local function snapshot(obj)
	local props = {}

	for _, key in ipairs(SNAP_PROPS) do
		local ok, value = pcall(function()
			return obj[key]
		end)

		if ok then
			if key == "Parent" and value == nil then
				value = NONE
			end

			props[key] = value
		end
	end

	return props
end

local function snapAxis(values, cands)
	local bestDelta = nil

	for _, v in ipairs(values) do
		for _, c in ipairs(cands) do
			local d = c.v - v

			if math.abs(d) <= GUIDE_THRESHOLD and (bestDelta == nil or math.abs(d) < math.abs(bestDelta)) then
				bestDelta = d
			end
		end
	end

	return bestDelta
end

function Editor.new(options)
	options = options or {}

	local self = setmetatable({}, Editor)

	self.overlay = options.overlay
	self.getTool = options.getTool or function()
		return "Select"
	end
	self.getSnap = options.getSnap or function()
		return true
	end
	self.snapStep = options.snapStep or 4
	self.rotateSnap = options.rotateSnap or 15
	self.canPick = options.canPick ~= false
	-- clearOnEmpty, contextOnEmpty and editWorld2D may be booleans or functions.
	self.clearOnEmptyOption = options.clearOnEmpty
	self.contextMenu = options.contextMenu ~= false
	self.contextOnEmptyOption = options.contextOnEmpty
	-- 2D world objects (Part2D, Sprite2D, ...) are drawn through the 2D camera;
	-- these map between world space and window coordinates.
	self.editWorld2D = options.editWorld2D
	self.worldToScreen = options.worldToScreen
	self.screenToWorld = options.screenToWorld
	self.worldZoom = options.worldZoom or function()
		return 1
	end
	self.isPanning = options.isPanning or function()
		return false
	end
	self.shortcuts = options.shortcuts ~= false
	self.guides = options.guides ~= false
	self.smoothDrag = options.smoothDrag ~= false
	self.smoothSpeed = options.smoothSpeed or 38
	self.followSpeed = options.followSpeed or 30

	self.enabled = true
	self.target = nil
	self.selection = {}
	self.hoverObj = nil
	self.drag = nil
	self.goals = {}
	self.guideList = {}
	self.guideFrames = {}
	self.extraFrames = {}
	self.clipboard = {}
	self.pasteCount = 0
	self.menu = nil
	self.menuContext = { point = Vector2.zero, over = false }
	self.connections = {}

	self.view = newRect()
	self.hv = newRect()
	self.dragAlpha = 0
	self.readoutAlpha = 0

	local overlay = self.overlay

	self.hit = UI.create("TextButton", {
		Name = "GuiEditorHit",
		Text = "",
		Size = UDim2.fromScale(0.97, 1),
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, 0, 0, 0),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Active = true,
		InputSink = false,
		ZIndex = 0,
		Visible = self.canPick,
	}, overlay)

	self.hover = UI.create("Frame", {
		Name = "GuiEditorHover",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = false,
		InputSink = false,
		Visible = false,
		ZIndex = Z - 1,
	}, overlay)

	self.hoverStroke = UI.stroke(self.hover, colors.accent, 1, 1)

	self.box = UI.create("TextButton", {
		Name = "GuiEditorBox",
		Text = "",
		BackgroundColor3 = colors.accent,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Active = true,
		InputSink = true,
		Visible = false,
		ZIndex = Z,
	}, overlay)

	self.boxStroke = UI.stroke(self.box, colors.accent, 1, 1)

	self.handles = {}
	self.handleDefs = {}
	self.handleStrokes = {}
	self.handleState = {}

	for _, definition in ipairs(RESIZE_HANDLES) do
		local handle = UI.create("TextButton", {
			Name = "Handle" .. definition.name,
			Text = "",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(definition.x, definition.y),
			Size = UDim2.fromOffset(HANDLE_SIZE, HANDLE_SIZE),
			BackgroundColor3 = WHITE,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Active = true,
			InputSink = true,
			Visible = false,
			ZIndex = Z + 1,
		}, self.box)

		UI.corner(handle, 2)

		local state = { show = 0, hover = 0, hovered = false }

		handle.MouseButton1Down:Connect(function()
			self:beginDrag("resize", definition)
		end)

		handle.MouseEnter:Connect(function()
			state.hovered = true
		end)

		handle.MouseLeave:Connect(function()
			state.hovered = false
		end)

		self.handles[definition.name] = handle
		self.handleDefs[definition.name] = definition
		self.handleStrokes[definition.name] = UI.stroke(handle, colors.accent, 1, 0)
		self.handleState[definition.name] = state
	end

	self.rotateStem = UI.create("Frame", {
		Name = "RotateStem",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 0, 0),
		Size = UDim2.fromOffset(1, 16),
		BackgroundColor3 = colors.accent,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = Z + 1,
	}, self.box)

	self.rotateHandle = UI.create("TextButton", {
		Name = "RotateHandle",
		Text = "",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0, -22),
		Size = UDim2.fromOffset(11, 11),
		BackgroundColor3 = WHITE,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Active = true,
		InputSink = true,
		Visible = false,
		ZIndex = Z + 2,
	}, self.box)

	UI.corner(self.rotateHandle, 6)
	self.rotateStroke = UI.stroke(self.rotateHandle, colors.accent, 1, 0)
	self.rotateState = { show = 0, hover = 0, hovered = false }

	self.rotateHandle.MouseButton1Down:Connect(function()
		self:beginDrag("rotate")
	end)

	self.rotateHandle.MouseEnter:Connect(function()
		self.rotateState.hovered = true
	end)

	self.rotateHandle.MouseLeave:Connect(function()
		self.rotateState.hovered = false
	end)

	self.readout = UI.label(overlay, "", UDim2.fromOffset(0, 0), UDim2.fromOffset(80, 18), tokens.type.caption, WHITE)
	self.readout.BackgroundColor3 = colors.accent
	self.readout.BackgroundTransparency = 1
	self.readout.TextTransparency = 1
	self.readout.TextXAlignment = Enum.TextXAlignment.Center
	self.readout.TextYAlignment = Enum.TextYAlignment.Center
	self.readout.ZIndex = Z + 3
	self.readout.Visible = false
	UI.corner(self.readout, 4)

	self.catcher = UI.create("TextButton", {
		Name = "GuiEditorMenuCatcher",
		Text = "",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Active = true,
		InputSink = true,
		Visible = false,
		ZIndex = MENU_Z - 1,
	}, overlay)

	self.catcher.MouseButton1Down:Connect(function()
		self:closeMenus()
	end)

	self.catcher.MouseButton2Down:Connect(function(x, y)
		self:closeMenus()
		self:onRightClick(Vector2.new(x, y))
	end)

	self.box.MouseButton1Down:Connect(function(x, y)
		if picker.isActive() then
			picker.submit(self:findAt(Vector2.new(x, y), true))
			return
		end
		if self.isPanning() then
			return
		end
		self:beginDrag("move")
	end)

	self.box.MouseButton2Down:Connect(function(x, y)
		self:onRightClick(Vector2.new(x, y))
	end)

	self.box.MouseEnter:Connect(function()
		self.hoverObj = nil
		self:wakeTick()
	end)

	self.hit.MouseButton1Down:Connect(function(x, y)
		self:pickAt(Vector2.new(x, y))
	end)

	self.hit.MouseButton2Down:Connect(function(x, y)
		self:onRightClick(Vector2.new(x, y))
	end)

	self.hit.MouseMoved:Connect(function(x, y)
		if not self.drag then
			local hovered = self:findAt(Vector2.new(x, y))
			if self.hoverObj ~= hovered then
				self.hoverObj = hovered
				self:wakeTick()
			end
		end
	end)

	self.hit.MouseLeave:Connect(function()
		self.hoverObj = nil
		self:wakeTick()
	end)

	table.insert(
		self.connections,
		UserInputService.InputChanged:Connect(function(input)
			if self.drag and input.UserInputType == Enum.UserInputType.MouseMovement then
				self:applyDrag(UserInputService:GetMouseLocation())
			end
		end)
	)

	table.insert(
		self.connections,
		UserInputService.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				self:endDrag()
			end
		end)
	)

	table.insert(
		self.connections,
		UserInputService.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				local point = UserInputService:GetMouseLocation()
				if not self:hasNativeInputAt(point) then
					self:tryBeginMoveAt(point)
				end
			end
			self:onKey(input)
		end)
	)

	table.insert(
		self.connections,
		Selection.SelectionChanged:Connect(function()
			self:refresh()
		end)
	)

	self:refresh()

	return self
end

-- ---- 2D world objects ------------------------------------------------------
--
-- GUI objects live in window coordinates. Part2D and the other WorldObject2D
-- classes parented under Workspace live in world coordinates: their
-- AbsolutePosition/AbsoluteSize are world pixels, drawn through the editor's
-- Camera2D. Each object's drag math runs in its own space; only drawing and
-- pointer input are converted.

function Editor:worldEnabled()
	return self.worldToScreen ~= nil and self.screenToWorld ~= nil and optionValue(self.editWorld2D)
end

function Editor:isWorldObject(obj)
	if not obj:IsA("WorldObject2D") or obj:IsA("Camera2D") or not obj:IsDescendantOf(workspace) then
		return false
	end
	return obj:FindFirstAncestorWhichIsA("ScreenGui") == nil and obj:FindFirstAncestorWhichIsA("SurfaceGui") == nil
end

function Editor:isEditable(obj)
	if not UI.isAlive(obj) or not obj:IsA("GuiObject") then
		return false
	end
	if self:isWorldObject(obj) then
		local helpers = UI.editorSceneFolder()
		return self:worldEnabled() and not (helpers and obj:IsDescendantOf(helpers))
	end
	return self:screenGuiOf(obj) ~= nil
end

-- Window pixels per unit of the object's own space.
function Editor:spaceScale(obj)
	if obj and self:isWorldObject(obj) then
		return self.worldZoom()
	end
	return 1
end

function Editor:toScreen(obj, point)
	if obj and self:isWorldObject(obj) then
		return self.worldToScreen(point)
	end
	return point
end

function Editor:toSpace(obj, point)
	if obj and self:isWorldObject(obj) then
		return self.screenToWorld(point)
	end
	return point
end

-- Top-left corner and size of the object's unrotated box, in window pixels.
function Editor:screenRect(obj)
	local position, size = obj.AbsolutePosition, obj.AbsoluteSize
	if self:isWorldObject(obj) then
		return self.worldToScreen(position), size * self.worldZoom()
	end
	return position, size
end

function Editor:screenGuiOf(obj)
	local screenGui = obj:FindFirstAncestorWhichIsA("ScreenGui")

	if screenGui and screenGui.Parent == StarterGui then
		return screenGui
	end

	return nil
end

function Editor:parentInfo(obj)
	local parent = obj.Parent

	-- World objects outside a 2D parent resolve Scale against the 2D viewport.
	if self:isWorldObject(obj) and not (parent and parent:IsA("GuiBase2d")) then
		local ok, size = pcall(function()
			return game:GetService("Workspace2D").ViewportSize
		end)
		size = ok and size or Vector2.new(1280, 720)
		return Vector2.new(math.max(size.X, 1), math.max(size.Y, 1)), Vector2.zero
	end

	if parent and parent:IsA("GuiBase2d") then
		local size = parent.AbsoluteSize

		if parent:IsA("ScreenGui") and (size.X <= 0 or size.Y <= 0) then
			size = parent.Size
		end

		return Vector2.new(math.max(size.X, 1), math.max(size.Y, 1)), parent.AbsolutePosition
	end

	return Vector2.new(1, 1), Vector2.zero
end

function Editor:isLocked(obj)
	local ok, value = pcall(function()
		return obj:GetAttribute(LOCK_ATTR)
	end)

	return ok and value == true
end

function Editor:snapping()
	if isAlt() then
		return false
	end

	return self.getSnap() == true
end

function Editor:targets()
	local out = {}

	for _, obj in ipairs(self.selection) do
		if not self:isLocked(obj) then
			table.insert(out, obj)
		end
	end

	return out
end

function Editor:setSelection(list)
	pcall(function()
		Selection:Set(list)
	end)

	self:refresh()
end

function Editor:refresh()
	local list = {}
	local selected = Selection:Get()

	for _, obj in ipairs(selected or {}) do
		if self:isEditable(obj) then
			table.insert(list, obj)
		end
	end

	self.selection = list

	local newTarget = list[1]

	if newTarget ~= self.target then
		self.drag = nil
	end

	self.target = newTarget
	self:wakeTick()
end

function Editor:SetEnabled(value)
	value = value == true

	if self.enabled and not value then
		self:closeMenus()
		self:cancelDrag()
	end

	self.enabled = value
	self:wakeTick()
end

function Editor:IsDragging()
	return self.drag ~= nil
end

function Editor:hasNativeInputAt(point)
	local target = self:findAt(point, true)
	return target ~= nil and target.HasNativeInput == true
end

function Editor:Update()
	local nativeInput = self.enabled
		and self.canPick
		and not self:isMenuOpen()
		and self:hasNativeInputAt(UserInputService:GetMouseLocation())

	local hitActive = self.enabled and self.canPick and not nativeInput
	if self.hit.Active ~= hitActive then
		self.hit.Active = hitActive
	end
	if self.hit.Interactable ~= hitActive then
		self.hit.Interactable = hitActive
	end

	local selectionActive = self.enabled and not nativeInput
	if self.box.Active ~= selectionActive then
		self.box.Active = selectionActive
	end
	if self.box.Interactable ~= selectionActive then
		self.box.Interactable = selectionActive
	end
	if self.box.InputSink ~= selectionActive then
		self.box.InputSink = selectionActive
	end

	for _, handle in pairs(self.handles) do
		if handle.Active ~= selectionActive then
			handle.Active = selectionActive
		end
		if handle.Interactable ~= selectionActive then
			handle.Interactable = selectionActive
		end
		if handle.InputSink ~= selectionActive then
			handle.InputSink = selectionActive
		end
	end

	if self.rotateHandle.Active ~= selectionActive then
		self.rotateHandle.Active = selectionActive
	end
	if self.rotateHandle.Interactable ~= selectionActive then
		self.rotateHandle.Interactable = selectionActive
	end
	if self.rotateHandle.InputSink ~= selectionActive then
		self.rotateHandle.InputSink = selectionActive
	end
end

function Editor:Notify(text)
	toastMessage("success", "Notification", text)
end

Editor.notify = Editor.Notify

function Editor:SetSnapStep(step)
	self.snapStep = math.max(1, step or 1)
end

function Editor:SetGuides(value)
	self.guides = value == true
end

function Editor:SetSmoothDrag(value)
	self.smoothDrag = value == true
end

local function isVisibleChain(obj)
	local current = obj

	while current and current:IsA("GuiObject") do
		if not current.Visible then
			return false
		end

		current = current.Parent
	end

	return true
end

local function depthOf(obj)
	local depth = 0
	local current = obj.Parent

	while current do
		depth += 1
		current = current.Parent
	end

	return depth
end

function Editor:findAt(point, includeLocked)
	local best, bestZ, bestDepth, bestOrder = nil, -math.huge, -1, -1
	local order = 0

	for _, screenGui in ipairs(StarterGui:GetChildren()) do
		if screenGui:IsA("ScreenGui") and screenGui.Enabled ~= false then
			for _, obj in ipairs(screenGui:GetDescendants()) do
				if obj:IsA("GuiObject") then
					order += 1

					-- Do not let the editor's own transparent viewport hit surface
					-- mask project GUI objects while resolving native input targets.
					local isEditorOverlay = obj == self.overlay or obj:IsDescendantOf(self.overlay)
					if not isEditorOverlay and isVisibleChain(obj) and (includeLocked or not self:isLocked(obj)) then
						local size = obj.AbsoluteSize
						local center = obj.AbsolutePosition + size / 2
						local v = point - center
						local r = math.rad(-obj.Rotation)
						local lx = v.X * math.cos(r) - v.Y * math.sin(r)
						local ly = v.X * math.sin(r) + v.Y * math.cos(r)

						if math.abs(lx) <= size.X / 2 and math.abs(ly) <= size.Y / 2 then
							local z = obj.ZIndex
							local depth = depthOf(obj)

							if
								z > bestZ
								or (z == bestZ and depth > bestDepth)
								or (z == bestZ and depth == bestDepth and order > bestOrder)
							then
								best, bestZ, bestDepth, bestOrder = obj, z, depth, order
							end
						end
					end
				end
			end
		end
	end

	-- Screen GUI draws over the 2D world, so world objects only win when no
	-- GUI object is under the pointer.
	if best == nil and self:worldEnabled() then
		best = self:findWorldAt(point, includeLocked)
	end

	return best
end

function Editor:findWorldAt(point, includeLocked)
	local world = self.screenToWorld(point)
	local helpers = UI.editorSceneFolder()
	local best, bestZ, bestDepth, bestOrder = nil, -math.huge, -1, -1
	local order = 0

	for _, obj in ipairs(workspace:GetDescendants()) do
		if obj:IsA("WorldObject2D") and not obj:IsA("Camera2D") then
			order += 1
			local size = obj.AbsoluteSize
			if
				size.X > 0
				and size.Y > 0
				and isVisibleChain(obj)
				and (includeLocked or not self:isLocked(obj))
				and self:isWorldObject(obj)
				and not (helpers and obj:IsDescendantOf(helpers))
			then
				local v = world - (obj.AbsolutePosition + size / 2)
				local r = math.rad(-obj.Rotation)
				local lx = v.X * math.cos(r) - v.Y * math.sin(r)
				local ly = v.X * math.sin(r) + v.Y * math.cos(r)

				if math.abs(lx) <= size.X / 2 and math.abs(ly) <= size.Y / 2 then
					local z = obj.ZIndex
					local depth = depthOf(obj)

					if
						z > bestZ
						or (z == bestZ and depth > bestDepth)
						or (z == bestZ and depth == bestDepth and order > bestOrder)
					then
						best, bestZ, bestDepth, bestOrder = obj, z, depth, order
					end
				end
			end
		end
	end

	return best
end

function Editor:inSelection(obj)
	for _, o in ipairs(self.selection) do
		if o == obj then
			return true
		end
	end

	return false
end

function Editor:pickAt(point)
	if self.isPanning() then
		return
	end

	if picker.isActive() then
		picker.submit(self:findAt(point, true))
		return
	end

	local best = self:findAt(point)

	if best and isShift() then
		local list = {}
		local removed = false

		for _, o in ipairs(self.selection) do
			if o == best then
				removed = true
			else
				table.insert(list, o)
			end
		end

		if not removed then
			table.insert(list, best)
		end

		self:setSelection(list)
		return
	end

	if best then
		if not self:inSelection(best) then
			self:setSelection({ best })
		end
	elseif optionValue(self.clearOnEmptyOption) then
		self:setSelection({})
	end

	if best and self.target then
		local tool = self.getTool()

		if tool == "Select" or tool == "Move" then
			self:beginDrag("move")
		end
	end
end

function Editor:restore(map)
	for obj, props in pairs(map) do
		self.goals[obj] = nil

		for _, key in ipairs(SNAP_PROPS) do
			local value = props[key]

			if value ~= nil and key ~= "Parent" then
				pcall(function()
					obj[key] = value
				end)
			end
		end

		if props.Parent ~= nil then
			pcall(function()
				obj.Parent = props.Parent ~= NONE and props.Parent or nil
			end)
		end
	end
end

function Editor:commit(label, before, mergeKey)
	local after = {}
	local changed = false

	for obj, props in pairs(before) do
		local current = snapshot(obj)

		after[obj] = current

		for key, value in pairs(props) do
			if current[key] ~= value then
				changed = true
			end
		end
	end

	if not changed then
		return false
	end

	local function restoreSelection(values, description)
		self.drag = nil
		self:flushGoals()
		self:restore(values)
		self:syncSelection()
		self:notify(description .. " " .. label)
	end

	UI.history.record(label, function()
		restoreSelection(before, "Undo")
	end, function()
		restoreSelection(after, "Redo")
	end, mergeKey and (tostring(self) .. "|" .. mergeKey) or nil)

	return true
end

function Editor:transact(label, fn, mergeKey)
	local before = {}
	local ctx = {}

	function ctx.touch(obj)
		if before[obj] == nil then
			before[obj] = snapshot(obj)
		end
	end

	function ctx.created(obj)
		before[obj] = { Parent = NONE }
	end

	fn(ctx)

	return self:commit(label, before, mergeKey)
end

function Editor:syncSelection()
	local alive = {}

	for _, obj in ipairs(self.selection) do
		if self:isEditable(obj) then
			table.insert(alive, obj)
		end
	end

	self:setSelection(alive)
end

function Editor:Undo()
	return UI.history.undo()
end

function Editor:Redo()
	return UI.history.redo()
end

function Editor:collectCandidates(obj)
	local xs, ys = {}, {}
	local parentSize, parentAbs = self:parentInfo(obj)

	local function add(ax, ay, aw, ah)
		table.insert(xs, { v = ax, lo = ay, hi = ay + ah })
		table.insert(xs, { v = ax + aw / 2, lo = ay, hi = ay + ah })
		table.insert(xs, { v = ax + aw, lo = ay, hi = ay + ah })

		table.insert(ys, { v = ay, lo = ax, hi = ax + aw })
		table.insert(ys, { v = ay + ah / 2, lo = ax, hi = ax + aw })
		table.insert(ys, { v = ay + ah, lo = ax, hi = ax + aw })
	end

	add(parentAbs.X, parentAbs.Y, parentSize.X, parentSize.Y)

	local parent = obj.Parent
	local count = 0

	if parent then
		for _, sibling in ipairs(parent:GetChildren()) do
			if sibling:IsA("GuiObject") and sibling.Visible and not self:inSelection(sibling) then
				local p, s = sibling.AbsolutePosition, sibling.AbsoluteSize

				add(p.X, p.Y, s.X, s.Y)

				count += 1

				if count >= 200 then
					break
				end
			end
		end
	end

	return xs, ys
end

function Editor:beginDrag(mode, handle)
	local obj = self.target

	if picker.isActive() or not obj or not self.enabled or self.drag or self.isPanning() then
		return
	end

	if self:isLocked(obj) then
		self:notify("Object is locked")
		return
	end

	local targetScale = self:spaceScale(obj)

	local parentSize, parentAbs = self:parentInfo(obj)
	local pos, size = obj.AbsolutePosition, obj.AbsoluteSize

	local before = {}
	local others = {}

	before[obj] = snapshot(obj)

	if mode == "move" then
		for _, other in ipairs(self.selection) do
			if other ~= obj and not self:isLocked(other) then
				local otherParentSize = self:parentInfo(other)

				before[other] = snapshot(other)

				table.insert(others, {
					obj = other,
					position = other.Position,
					parentSize = otherParentSize,
					-- Converts the target's movement into this object's space.
					ratio = targetScale / math.max(self:spaceScale(other), 1e-6),
				})
			end
		end
	end

	local xc, yc = {}, {}

	if mode ~= "rotate" then
		xc, yc = self:collectCandidates(obj)
	end

	self.drag = {
		mode = mode,
		handle = handle,
		mouse = self:toSpace(obj, UserInputService:GetMouseLocation()),
		pos = pos,
		size = size,
		position = obj.Position,
		sizeValue = obj.Size,
		rotation = obj.Rotation,
		anchor = obj.AnchorPoint,
		parentSize = parentSize,
		parentAbs = parentAbs,
		center = pos + size / 2,
		before = before,
		others = others,
		xc = xc,
		yc = yc,
		active = false,
	}
end

-- Whether the window point is inside the selected object's box.
function Editor:SelectionContains(point)
	local obj = self.target
	if not self.enabled or not obj or not self:isEditable(obj) or not self.box.Visible then
		return false
	end
	local position, size = obj.AbsolutePosition, obj.AbsoluteSize
	local offset = self:toSpace(obj, point) - (position + size / 2)
	local angle = math.rad(-obj.Rotation)
	local x = offset.X * math.cos(angle) - offset.Y * math.sin(angle)
	local y = offset.X * math.sin(angle) + offset.Y * math.cos(angle)
	return math.abs(x) <= size.X / 2 + 4 and math.abs(y) <= size.Y / 2 + 4
end

function Editor:tryBeginMoveAt(point)
	local obj = self.target
	if not self.enabled or not obj or self.drag or picker.isActive() or self:isMenuOpen() or self.isPanning() then
		return false
	end
	local tool = self.getTool()
	if (tool ~= "Move" and tool ~= "Select") or self:isLocked(obj) or isShift() then
		return false
	end
	if not self.box.Visible or not self.box.Active or not UI.pointInside(self.overlay, point) then
		return false
	end
	local position, size = obj.AbsolutePosition, obj.AbsoluteSize
	if size.X <= 0 or size.Y <= 0 then
		return false
	end
	local center = position + size / 2
	local offset = self:toSpace(obj, point) - center
	local angle = math.rad(-obj.Rotation)
	local x = offset.X * math.cos(angle) - offset.Y * math.sin(angle)
	local y = offset.X * math.sin(angle) + offset.Y * math.cos(angle)
	if math.abs(x) > size.X / 2 or math.abs(y) > size.Y / 2 then
		return false
	end
	for _, handle in pairs(self.handles) do
		if handle.Visible and UI.pointInside(handle, point) then
			return false
		end
	end
	if self.rotateHandle.Visible and UI.pointInside(self.rotateHandle, point) then
		return false
	end
	self:beginDrag("move")
	return self.drag ~= nil
end

function Editor:applyProps(obj, props)
	if self.smoothDrag and self.drag then
		local goal = self.goals[obj]

		if not goal then
			goal = {}
			self.goals[obj] = goal
		end

		for key, value in pairs(props) do
			goal[key] = value
		end
	else
		for key, value in pairs(props) do
			obj[key] = value
		end
	end
end

function Editor:flushGoals()
	for obj, goal in pairs(self.goals) do
		if UI.isAlive(obj) then
			for key, value in pairs(goal) do
				obj[key] = value
			end
		end
	end

	self.goals = {}
end

function Editor:collectGuides(d, left, top, right, bottom)
	local out, seen = {}, {}

	local function scan(values, cands, axis)
		for _, v in ipairs(values) do
			for _, c in ipairs(cands) do
				if math.abs(c.v - v) < 0.5 then
					local lo, hi

					if axis == "x" then
						lo, hi = math.min(c.lo, top), math.max(c.hi, bottom)
					else
						lo, hi = math.min(c.lo, left), math.max(c.hi, right)
					end

					local key = axis .. tostring(math.floor(c.v * 2))
					local guide = seen[key]

					if guide then
						guide.lo = math.min(guide.lo, lo)
						guide.hi = math.max(guide.hi, hi)
					else
						guide = { axis = axis, pos = c.v, lo = lo, hi = hi }
						seen[key] = guide
						table.insert(out, guide)
					end
				end
			end
		end
	end

	local xv, yv

	if d.mode == "move" then
		xv = { left, (left + right) / 2, right }
		yv = { top, (top + bottom) / 2, bottom }
	else
		local h = d.handle

		xv, yv = {}, {}

		if h.l then
			table.insert(xv, left)
		end
		if h.r then
			table.insert(xv, right)
		end
		if h.t then
			table.insert(yv, top)
		end
		if h.b then
			table.insert(yv, bottom)
		end
	end

	scan(xv, d.xc, "x")
	scan(yv, d.yc, "y")

	return out
end

function Editor:applyDrag(mouse)
	local d = self.drag
	local obj = self.target

	if not d or not obj or not UI.isAlive(obj) then
		self.drag = nil
		return
	end

	mouse = self:toSpace(obj, mouse)
	local dx, dy = mouse.X - d.mouse.X, mouse.Y - d.mouse.Y

	if not d.active then
		if (math.abs(dx) + math.abs(dy)) * self:spaceScale(obj) < 3 then
			return
		end

		d.active = true
	end

	local snap = self:snapping()
	local guidesOn = self.guides and not isAlt()
	local step = self.snapStep
	local pa = d.parentAbs

	if d.mode == "rotate" then
		local v0 = d.mouse - d.center
		local v1 = mouse - d.center
		local delta = math.deg(math.atan2(v1.Y, v1.X) - math.atan2(v0.Y, v0.X))
		local rotation = d.rotation + delta

		if snap then
			rotation = math.floor(rotation / self.rotateSnap + 0.5) * self.rotateSnap
		end

		self:applyProps(obj, { Rotation = rotation % 360 })
		return
	end

	local left, top = d.pos.X, d.pos.Y
	local right, bottom = left + d.size.X, top + d.size.Y

	local function moveEdge(value, delta, cands, origin)
		value += delta

		if guidesOn then
			local snapped = snapAxis({ value }, cands)

			if snapped then
				return value + snapped
			end
		end

		if snap then
			return snapValue(value, origin, step)
		end

		return value
	end

	if d.mode == "move" then
		local w, h = d.size.X, d.size.Y

		left += dx
		top += dy

		local snappedX, snappedY = false, false

		if guidesOn then
			local ddx = snapAxis({ left, left + w / 2, left + w }, d.xc)
			local ddy = snapAxis({ top, top + h / 2, top + h }, d.yc)

			if ddx then
				left += ddx
				snappedX = true
			end

			if ddy then
				top += ddy
				snappedY = true
			end
		end

		if snap then
			if not snappedX then
				left = snapValue(left, pa.X, step)
			end

			if not snappedY then
				top = snapValue(top, pa.Y, step)
			end
		end

		right = left + w
		bottom = top + h
	else
		local h = d.handle

		if h.l then
			left = moveEdge(left, dx, d.xc, pa.X)
		end
		if h.r then
			right = moveEdge(right, dx, d.xc, pa.X)
		end
		if h.t then
			top = moveEdge(top, dy, d.yc, pa.Y)
		end
		if h.b then
			bottom = moveEdge(bottom, dy, d.yc, pa.Y)
		end

		if right - left < MIN_SIZE then
			if h.l then
				left = right - MIN_SIZE
			else
				right = left + MIN_SIZE
			end
		end

		if bottom - top < MIN_SIZE then
			if h.t then
				top = bottom - MIN_SIZE
			else
				bottom = top + MIN_SIZE
			end
		end
	end

	self.guideList = guidesOn and self:collectGuides(d, left, top, right, bottom) or {}

	local newW, newH = right - left, bottom - top
	local a = d.anchor

	local dPosX = (left + a.X * newW) - (d.pos.X + a.X * d.size.X)
	local dPosY = (top + a.Y * newH) - (d.pos.Y + a.Y * d.size.Y)

	local props = {
		Position = udim2(
			shiftUDim(d.position.X, dPosX, d.parentSize.X),
			shiftUDim(d.position.Y, dPosY, d.parentSize.Y)
		),
	}

	if d.mode == "resize" then
		props.Size = udim2(
			shiftUDim(d.sizeValue.X, newW - d.size.X, d.parentSize.X),
			shiftUDim(d.sizeValue.Y, newH - d.size.Y, d.parentSize.Y)
		)
	end

	self:applyProps(obj, props)

	if d.mode == "move" then
		local appliedX, appliedY = left - d.pos.X, top - d.pos.Y

		for _, entry in ipairs(d.others) do
			self:applyProps(entry.obj, {
				Position = udim2(
					shiftUDim(entry.position.X, appliedX * (entry.ratio or 1), entry.parentSize.X),
					shiftUDim(entry.position.Y, appliedY * (entry.ratio or 1), entry.parentSize.Y)
				),
			})
		end
	end
end

function Editor:endDrag()
	local d = self.drag

	if not d then
		return
	end

	self.drag = nil
	self.guideList = {}

	self:flushGoals()

	if d.active then
		local label = d.mode == "move" and "Move" or d.mode == "resize" and "Resize" or "Rotate"

		self:commit(label, d.before)
	end
end

function Editor:cancelDrag()
	local d = self.drag

	if not d then
		return
	end

	self.drag = nil
	self.guideList = {}
	self.goals = {}

	self:restore(d.before)
	self:notify("Cancelled")
end

function Editor:nudge(direction)
	local list = self:targets()

	if #list == 0 then
		return
	end

	self:transact("Nudge", function(ctx)
		for _, obj in ipairs(list) do
			ctx.touch(obj)

			local parentSize = self:parentInfo(obj)
			local p = obj.Position

			obj.Position = udim2(shiftUDim(p.X, direction.X, parentSize.X), shiftUDim(p.Y, direction.Y, parentSize.Y))
		end
	end, "nudge")
end

function Editor:ensureScreenGui(ctx)
	for _, child in ipairs(StarterGui:GetChildren()) do
		if child:IsA("ScreenGui") then
			return child
		end
	end

	local screenGui = Instance.new("ScreenGui")

	ctx.created(screenGui)

	screenGui.Name = "ScreenGui"
	screenGui.Parent = StarterGui

	return screenGui
end

function Editor:Delete()
	local list = self:targets()

	if #list == 0 then
		return
	end

	self:transact("Delete", function(ctx)
		for _, obj in ipairs(list) do
			ctx.touch(obj)

			obj.Parent = nil
		end
	end)

	self:setSelection({})
	self:notify(#list == 1 and "Deleted" or ("Deleted " .. #list .. " objects"))
end

function Editor:Copy()
	local clones = {}

	for _, obj in ipairs(self.selection) do
		local ok, clone = pcall(function()
			return obj:Clone()
		end)

		if ok and clone then
			table.insert(clones, clone)
		end
	end

	if #clones == 0 then
		return
	end

	self.clipboard = clones
	self.pasteCount = 0

	self:notify(#clones == 1 and "Copied" or ("Copied " .. #clones .. " objects"))
end

function Editor:Paste()
	if #self.clipboard == 0 then
		self:notify("Clipboard is empty")
		return
	end

	self.pasteCount += 1

	local created = {}
	local offset = 10 * self.pasteCount

	self:transact("Paste", function(ctx)
		local parent = self.target and self.target.Parent
		if not parent then
			local first = self.clipboard[1]
			if first:IsA("WorldObject2D") and self:worldEnabled() then
				parent = workspace
			else
				parent = self:ensureScreenGui(ctx)
			end
		end

		for _, source in ipairs(self.clipboard) do
			local ok, clone = pcall(function()
				return source:Clone()
			end)

			if ok and clone then
				ctx.created(clone)

				local parentSize = select(1, self:parentInfo(clone))

				clone.Parent = parent

				parentSize = select(1, self:parentInfo(clone))

				local p = clone.Position

				clone.Position = udim2(shiftUDim(p.X, offset, parentSize.X), shiftUDim(p.Y, offset, parentSize.Y))

				table.insert(created, clone)
			end
		end
	end)

	self:setSelection(created)
	self:notify(#created == 1 and "Pasted" or ("Pasted " .. #created .. " objects"))
end

function Editor:SelectAll()
	local all = {}

	for _, screenGui in ipairs(StarterGui:GetChildren()) do
		if screenGui:IsA("ScreenGui") then
			for _, child in ipairs(screenGui:GetChildren()) do
				if child:IsA("GuiObject") then
					table.insert(all, child)
				end
			end
		end
	end

	self:setSelection(all)
	self:notify("Selected " .. #all .. " objects")
end

function Editor:Group()
	local list = self:targets()

	if #list == 0 then
		return
	end

	local parent = list[1].Parent
	local members = {}

	for _, obj in ipairs(list) do
		if obj.Parent == parent then
			table.insert(members, obj)
		end
	end

	-- World objects group into a Model2D, which keeps their positions.
	if self:isWorldObject(members[1]) then
		local model = Instance.new("Model2D")
		self:transact("Group", function(ctx)
			ctx.created(model)
			model.Name = "Model2D"
			model.Parent = parent
			for _, obj in ipairs(members) do
				ctx.touch(obj)
				obj.Parent = model
			end
		end)
		self:setSelection(members)
		self:notify("Grouped " .. #members .. " objects into a Model2D")
		return
	end

	local minX, minY, maxX, maxY, maxZ = math.huge, math.huge, -math.huge, -math.huge, -math.huge

	for _, obj in ipairs(members) do
		local p, s = obj.AbsolutePosition, obj.AbsoluteSize

		minX = math.min(minX, p.X)
		minY = math.min(minY, p.Y)
		maxX = math.max(maxX, p.X + s.X)
		maxY = math.max(maxY, p.Y + s.Y)
		maxZ = math.max(maxZ, obj.ZIndex)
	end

	local _, parentAbs = self:parentInfo(members[1])
	local frame = Instance.new("Frame")

	self:transact("Group", function(ctx)
		ctx.created(frame)

		frame.Name = "Group"
		frame.BackgroundTransparency = 1
		frame.BorderSizePixel = 0
		frame.Position = UDim2.fromOffset(round(minX - parentAbs.X), round(minY - parentAbs.Y))
		frame.Size = UDim2.fromOffset(round(maxX - minX), round(maxY - minY))
		frame.ZIndex = maxZ
		frame.Parent = parent

		for _, obj in ipairs(members) do
			ctx.touch(obj)

			local p, s, a = obj.AbsolutePosition, obj.AbsoluteSize, obj.AnchorPoint
			local anchorAbs = p + Vector2.new(a.X * s.X, a.Y * s.Y)

			obj.Parent = frame
			obj.Position = UDim2.fromOffset(round(anchorAbs.X - minX), round(anchorAbs.Y - minY))
			obj.Size = UDim2.fromOffset(round(s.X), round(s.Y))
		end
	end)

	self:setSelection({ frame })
	self:notify("Grouped " .. #members .. " objects")
end

function Editor:Ungroup()
	local frame = self.target

	if not frame or self:isLocked(frame) then
		return
	end

	local kids = {}

	for _, child in ipairs(frame:GetChildren()) do
		if child:IsA("GuiObject") then
			table.insert(kids, child)
		end
	end

	if #kids == 0 then
		self:notify("Nothing to ungroup")
		return
	end

	local _, parentAbs = self:parentInfo(frame)
	local newParent = frame.Parent

	self:transact("Ungroup", function(ctx)
		ctx.touch(frame)

		for _, kid in ipairs(kids) do
			ctx.touch(kid)

			local p, s, a = kid.AbsolutePosition, kid.AbsoluteSize, kid.AnchorPoint
			local anchorAbs = p + Vector2.new(a.X * s.X, a.Y * s.Y)

			kid.Parent = newParent
			kid.Position = UDim2.fromOffset(round(anchorAbs.X - parentAbs.X), round(anchorAbs.Y - parentAbs.Y))
			kid.Size = UDim2.fromOffset(round(s.X), round(s.Y))
		end

		frame.Parent = nil
	end)

	self:setSelection(kids)
	self:notify("Ungrouped")
end

function Editor:align(mode)
	local list = self:targets()

	if #list == 0 then
		return
	end

	self:transact("Align", function(ctx)
		for _, obj in ipairs(list) do
			ctx.touch(obj)

			if mode == "fill" then
				obj.AnchorPoint = Vector2.new(0, 0)
				obj.Position = UDim2.new(0, 0, 0, 0)
				obj.Size = UDim2.new(1, 0, 1, 0)
			else
				local ps, pa = self:parentInfo(obj)
				local pos, size = obj.AbsolutePosition, obj.AbsoluteSize
				local dx, dy = 0, 0

				if mode == "left" then
					dx = pa.X - pos.X
				elseif mode == "hcenter" or mode == "center" then
					dx = pa.X + (ps.X - size.X) / 2 - pos.X
				elseif mode == "right" then
					dx = pa.X + ps.X - size.X - pos.X
				end

				if mode == "top" then
					dy = pa.Y - pos.Y
				elseif mode == "vcenter" or mode == "center" then
					dy = pa.Y + (ps.Y - size.Y) / 2 - pos.Y
				elseif mode == "bottom" then
					dy = pa.Y + ps.Y - size.Y - pos.Y
				end

				local p = obj.Position

				obj.Position = udim2(shiftUDim(p.X, dx, ps.X), shiftUDim(p.Y, dy, ps.Y))
			end
		end
	end)
end

function Editor:setAnchor(anchor)
	local list = self:targets()

	if #list == 0 then
		return
	end

	self:transact("Anchor", function(ctx)
		for _, obj in ipairs(list) do
			ctx.touch(obj)

			local ps = self:parentInfo(obj)
			local a1, size, p = obj.AnchorPoint, obj.AbsoluteSize, obj.Position
			local dx, dy = (anchor.X - a1.X) * size.X, (anchor.Y - a1.Y) * size.Y

			obj.AnchorPoint = anchor
			obj.Position = udim2(shiftUDim(p.X, dx, ps.X), shiftUDim(p.Y, dy, ps.Y))
		end
	end)
end

function Editor:convertUnits(toScale)
	local list = self:targets()

	if #list == 0 then
		return
	end

	local function convert(u, span)
		local px = u.Scale * span + u.Offset

		if toScale then
			return UDim.new(px / span, 0)
		end

		return UDim.new(0, round(px))
	end

	self:transact("Convert units", function(ctx)
		for _, obj in ipairs(list) do
			ctx.touch(obj)

			local ps = self:parentInfo(obj)
			local p, s = obj.Position, obj.Size

			obj.Position = udim2(convert(p.X, ps.X), convert(p.Y, ps.Y))
			obj.Size = udim2(convert(s.X, ps.X), convert(s.Y, ps.Y))
		end
	end)

	self:notify(toScale and "Converted to Scale" or "Converted to Offset")
end

function Editor:reorder(mode)
	local list = self:targets()

	if #list == 0 then
		return
	end

	self:transact("Reorder", function(ctx)
		for _, obj in ipairs(list) do
			ctx.touch(obj)

			local maxZ, minZ = obj.ZIndex, obj.ZIndex

			if obj.Parent then
				for _, sibling in ipairs(obj.Parent:GetChildren()) do
					if sibling:IsA("GuiObject") then
						maxZ = math.max(maxZ, sibling.ZIndex)
						minZ = math.min(minZ, sibling.ZIndex)
					end
				end
			end

			if mode == "front" then
				obj.ZIndex = maxZ + 1
			elseif mode == "back" then
				obj.ZIndex = minZ - 1
			elseif mode == "forward" then
				obj.ZIndex = obj.ZIndex + 1
			elseif mode == "backward" then
				obj.ZIndex = obj.ZIndex - 1
			end
		end
	end)
end

function Editor:resetRotation()
	local list = self:targets()

	self:transact("Reset rotation", function(ctx)
		for _, obj in ipairs(list) do
			ctx.touch(obj)

			obj.Rotation = 0
		end
	end)
end

function Editor:toggleVisible()
	local list = self.selection
	local hide = self.target and self.target.Visible

	self:transact(hide and "Hide" or "Show", function(ctx)
		for _, obj in ipairs(list) do
			ctx.touch(obj)

			obj.Visible = not hide
		end
	end)
end

function Editor:toggleLock()
	local lock = self.target and not self:isLocked(self.target)

	for _, obj in ipairs(self.selection) do
		pcall(function()
			obj:SetAttribute(LOCK_ATTR, lock and true or nil)
		end)
	end

	self:notify(lock and "Locked" or "Unlocked")
end

function Editor:insertObject(class)
	local ok, obj = pcall(Instance.new, class)

	if not ok or not obj then
		self:notify("Cannot create " .. class)
		return
	end

	local point = self.menuContext.point
	local over = self.menuContext.over and self.target ~= nil

	self:transact("Insert " .. class, function(ctx)
		ctx.created(obj)

		local parent = over and self.target or self:ensureScreenGui(ctx)
		local parentAbs = Vector2.zero

		if parent:IsA("GuiBase2d") then
			parentAbs = parent.AbsolutePosition
		end

		obj.Name = class
		obj.Position = UDim2.fromOffset(round(point.X - parentAbs.X), round(point.Y - parentAbs.Y))
		obj.Size = UDim2.fromOffset(class:find("Label") and 120 or 100, class:find("Text") and 30 or 100)

		pcall(function()
			obj.BackgroundColor3 = WHITE
			obj.BorderSizePixel = 0
		end)

		if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
			obj.Text = class == "TextBox" and "" or class
			obj.TextColor3 = Color3.new(0, 0, 0)
		end

		obj.Parent = parent
	end)

	self:setSelection({ obj })
	self:notify("Inserted " .. class)
end

function Editor:onKey(input)
	if not Preferences.get("enableKeyboardShortcuts") then return end
	if not self.enabled or picker.isActive() then
		return
	end

	local key = input.KeyCode

	if key == Enum.KeyCode.Unknown then
		return
	end

	local ok, focused = pcall(function()
		return UserInputService:GetFocusedTextBox()
	end)

	if ok and focused then
		return
	end

	if key == Enum.KeyCode.Escape then
		if self:isMenuOpen() then
			self:closeMenus()
		elseif self.drag then
			self:cancelDrag()
		end

		return
	end

	local direction = ARROWS[key]

	if direction and self.target and not self:isMenuOpen() and not self.drag then
		self:nudge(direction * (isShift() and 10 or 1))
		return
	end

	if not self.shortcuts then
		return
	end

	if key == Enum.KeyCode.Delete and self.target then
		self:Delete()
		return
	end

	if not isCtrl() then
		return
	end

	if key == Enum.KeyCode.Z or key == Enum.KeyCode.Y or key == Enum.KeyCode.R then
		-- The shared ChangeHistoryService shortcut handler owns undo/redo.
		return
	elseif key == Enum.KeyCode.C and self.target then
		self:Copy()
	elseif key == Enum.KeyCode.V and #self.clipboard > 0 then
		self:Paste()
	elseif key == Enum.KeyCode.G and self.target then
		if isShift() then
			self:Ungroup()
		else
			self:Group()
		end
	elseif key == Enum.KeyCode.A and self.target then
		self:SelectAll()
	elseif key == Enum.KeyCode.RightBracket and self.target then
		self:reorder(isShift() and "front" or "forward")
	elseif key == Enum.KeyCode.LeftBracket and self.target then
		self:reorder(isShift() and "back" or "backward")
	end
end

function Editor:onRightClick(point)
	if picker.isActive() or not self.contextMenu or not self.enabled or self.drag then
		return
	end

	local hit = self:findAt(point, true)
	local over = false

	if hit then
		over = true

		if not self:inSelection(hit) then
			self:setSelection({ hit })
		end
	elseif not optionValue(self.contextOnEmptyOption) then
		return
	end

	self.menuContext = { point = point, over = over }

	self:openMenu(self:contextItems(over), point)
end

function Editor:contextItems(over)
	local hasSel = #self.selection > 0 and over
	local primary = self.target
	local locked = primary ~= nil and self:isLocked(primary)

	local function item(text, callback, o)
		o = o or {}

		return {
			text = text,
			callback = callback,
			shortcut = o.shortcut,
			enabled = o.enabled ~= false,
			check = o.check,
			submenu = o.submenu,
		}
	end

	local sep = { separator = true }

	local insertItems = {}

	for _, class in ipairs(INSERTABLE) do
		table.insert(
			insertItems,
			item(class, function()
				self:insertObject(class)
			end)
		)
	end

	local settingsItems = {}

	for _, stepSize in ipairs({ 1, 2, 4, 8, 16 }) do
		table.insert(
			settingsItems,
			item(stepSize .. " px snap", function()
				self.snapStep = stepSize
				self:notify("Snap step " .. stepSize .. " px")
			end, { check = self.snapStep == stepSize })
		)
	end

	table.insert(settingsItems, sep)

	table.insert(
		settingsItems,
		item("Smart guides", function()
			self.guides = not self.guides
			self:notify(self.guides and "Smart guides on" or "Smart guides off")
		end, { check = self.guides })
	)

	table.insert(
		settingsItems,
		item("Smooth drag", function()
			self.smoothDrag = not self.smoothDrag
			self:notify(self.smoothDrag and "Smooth drag on" or "Smooth drag off")
		end, { check = self.smoothDrag })
	)

	local items = {}

	local function add(entry)
		table.insert(items, entry)
	end

	if hasSel then
		local canUngroup = false

		if primary and primary:IsA("Frame") then
			for _, child in ipairs(primary:GetChildren()) do
				if child:IsA("GuiObject") then
					canUngroup = true
					break
				end
			end
		end

		local orderItems = {
			item("Bring to front", function()
				self:reorder("front")
			end, { shortcut = "Ctrl+Shift+]" }),
			item("Move forward", function()
				self:reorder("forward")
			end, { shortcut = "Ctrl+]" }),
			item("Move backward", function()
				self:reorder("backward")
			end, { shortcut = "Ctrl+[" }),
			item("Send to back", function()
				self:reorder("back")
			end, { shortcut = "Ctrl+Shift+[" }),
		}

		local alignItems = {
			item("Left", function()
				self:align("left")
			end),
			item("Centre horizontally", function()
				self:align("hcenter")
			end),
			item("Right", function()
				self:align("right")
			end),
			sep,
			item("Top", function()
				self:align("top")
			end),
			item("Centre vertically", function()
				self:align("vcenter")
			end),
			item("Bottom", function()
				self:align("bottom")
			end),
			sep,
			item("Centre in parent", function()
				self:align("center")
			end),
			item("Fill parent", function()
				self:align("fill")
			end),
		}

		local anchorItems = {}

		for _, entry in ipairs(ANCHORS) do
			local name, vector = entry[1], entry[2]

			table.insert(
				anchorItems,
				item(name, function()
					self:setAnchor(vector)
				end, { check = primary ~= nil and primary.AnchorPoint == vector })
			)
		end

		local unitItems = {
			item("Convert to Scale", function()
				self:convertUnits(true)
			end),
			item("Convert to Offset", function()
				self:convertUnits(false)
			end),
		}

		add(item("Copy", function()
			self:Copy()
		end, { shortcut = "Ctrl+C" }))
		add(item("Paste", function()
			self:Paste()
		end, { shortcut = "Ctrl+V", enabled = #self.clipboard > 0 }))
		add(item("Delete", function()
			self:Delete()
		end, { shortcut = "Del", enabled = not locked }))
		add(sep)
		add(item("Insert object", nil, { submenu = insertItems }))
		add(item("Group", function()
			self:Group()
		end, { shortcut = "Ctrl+G", enabled = not locked }))
		add(item("Ungroup", function()
			self:Ungroup()
		end, { shortcut = "Ctrl+Shift+G", enabled = canUngroup and not locked }))
		add(sep)
		add(item("Order", nil, { submenu = orderItems, enabled = not locked }))
		add(item("Align to parent", nil, { submenu = alignItems, enabled = not locked }))
		add(item("Anchor point", nil, { submenu = anchorItems, enabled = not locked }))
		add(item("Units", nil, { submenu = unitItems, enabled = not locked }))
		add(item("Reset rotation", function()
			self:resetRotation()
		end, { enabled = not locked }))
		add(sep)
		add(item(primary and primary.Visible and "Hide" or "Show", function()
			self:toggleVisible()
		end))
		add(item(locked and "Unlock" or "Lock", function()
			self:toggleLock()
		end))
		add(sep)
		add(item("Editor settings", nil, { submenu = settingsItems }))
		add(item("Deselect", function()
			self:setSelection({})
		end))
	else
		add(item("Paste", function()
			self:Paste()
		end, { shortcut = "Ctrl+V", enabled = #self.clipboard > 0 }))
		add(item("Insert object", nil, { submenu = insertItems }))
		add(item("Select all", function()
			self:SelectAll()
		end, { shortcut = "Ctrl+A" }))
		add(sep)
		add(item("Editor settings", nil, { submenu = settingsItems }))
	end

	return items
end

function Editor:isMenuOpen()
	return self.menu ~= nil and self.menu:IsOpen()
end

function Editor:closeMenus()
	if self.menu ~= nil then
		self.menu:Close()
	end

	self.catcher.Visible = false
end

function Editor:openMenu(items, point)
	local controller = self.menu

	if controller == nil then
		controller =
			UI.contextMenu(UI.contextMenuOverlay(), "", UDim2.fromOffset(-400, -400), UDim2.fromOffset(1, 1), nil, {
				items = {},
				menuWidth = MENU_W,
				itemHeight = ROW_H,
				onClose = function()
					if self.catcher ~= nil then
						self.catcher.Visible = false
					end
				end,
			})

		self.menu = controller
	end

	controller:SetItems(items)
	controller:Open(point, self.menuContext)

	self.catcher.Visible = true
end

function Editor:hasTickWork()
	return self.drag ~= nil or next(self.goals) ~= nil
		or (self.enabled and (self.target ~= nil or self.hoverObj ~= nil))
		or self.view.alpha ~= 0 or self.hv.alpha ~= 0
		or self.hadExtras or self.hadGuides
end

function Editor:wakeTick()
	if self.destroyed or self.tickConnection or not self:hasTickWork() then return end
	self.tickConnection = RunService.Heartbeat:Connect(function(dt)
		self:tick(dt)
		if self.tickConnection and not self:hasTickWork() then
			self.tickConnection:Disconnect()
			self.tickConnection = nil
		end
	end)
end

function Editor:tick(dt)
	dt = math.min(dt, 0.1)

	self:tickGoals(dt)
	self:tickBox(dt)
	self:tickExtras()
	self:tickHover(dt)
	self:tickGuides()
end

function Editor:tickGoals(dt)
	local k = 1 - math.exp(-self.smoothSpeed * dt)

	for obj, goal in pairs(self.goals) do
		if not UI.isAlive(obj) then
			self.goals[obj] = nil
		else
			local done = true

			if goal.Position then
				local current = obj.Position

				if closeUDim2(current, goal.Position) then
					obj.Position = goal.Position
				else
					obj.Position = stepUDim2(current, goal.Position, k)
					done = false
				end
			end

			if goal.Size then
				local current = obj.Size

				if closeUDim2(current, goal.Size) then
					obj.Size = goal.Size
				else
					obj.Size = stepUDim2(current, goal.Size, k)
					done = false
				end
			end

			if goal.Rotation then
				local current = obj.Rotation
				local delta = ((goal.Rotation - current + 180) % 360) - 180

				if math.abs(delta) < 0.05 then
					obj.Rotation = goal.Rotation
				else
					obj.Rotation = current + delta * k
					done = false
				end
			end

			if done then
				self.goals[obj] = nil
			end
		end
	end
end

function Editor:tickBox(dt)
	local obj = self.target

	if obj and not self:isEditable(obj) then
		self.target = nil
		self.drag = nil
		obj = nil
	end

	local show = self.enabled and obj ~= nil
	local v = self.view

	local canMove, canSize, canRotate = false, false, false
	local locked = false

	if show then
		local pos, size = self:screenRect(obj)
		pos -= self.overlay.AbsolutePosition
		local rotation = obj.Rotation
		local tool = self.getTool()
		local r = rotation % 360
		local unrotated = r < 0.01 or r > 359.99

		locked = self:isLocked(obj)

		canMove = not locked and (tool == "Select" or tool == "Move")
		canSize = not locked and (tool == "Select" or tool == "Size") and unrotated
		canRotate = not locked and tool == "Rotate"

		stepRect(v, pos.X, pos.Y, size.X, size.Y, rotation, self.followSpeed, dt, self.drag ~= nil)
	end

	local alphaTarget = show and 1 or 0

	v.alpha = damp(v.alpha, alphaTarget, 16, dt)

	if math.abs(v.alpha - alphaTarget) < 0.01 then
		v.alpha = alphaTarget
	end

	if v.alpha <= 0.01 and not show then
		if self.box.Visible then self.box.Visible = false end
		if self.readout.Visible then self.readout.Visible = false end
		v.ready = false
		return
	end

	local box = self.box
	local rotated = math.abs(((v.rot + 180) % 360) - 180) > 0.05

	if not rotated then
		box.AnchorPoint = Vector2.new(0, 0)
		box.Position = UDim2.fromOffset(round(v.x), round(v.y))
		box.Size = UDim2.fromOffset(math.max(round(v.w), 1), math.max(round(v.h), 1))
		box.Rotation = 0
	else
		box.AnchorPoint = Vector2.new(0.5, 0.5)
		box.Position = UDim2.fromOffset(v.x + v.w / 2, v.y + v.h / 2)
		box.Size = UDim2.fromOffset(math.max(v.w, 1), math.max(v.h, 1))
		box.Rotation = v.rot
	end

	box.Visible = true
	box.Active = canMove
	box.InputSink = canMove

	self.dragAlpha = damp(self.dragAlpha, (self.drag and self.drag.active) and 1 or 0, 18, dt)
	box.BackgroundTransparency = 1 - 0.1 * self.dragAlpha

	self.boxStroke.Color = locked and colors.warning or colors.accent
	self.boxStroke.Transparency = self.showSelectionOutline == false and 1 or 1 - v.alpha

	local small = v.w < 30 or v.h < 30

	for name, handle in pairs(self.handles) do
		local state = self.handleState[name]
		local want = (self.showGizmos ~= false and canSize and (not small or self.handleDefs[name].corner)) and 1 or 0

		state.show = damp(state.show, want, 20, dt)
		state.hover = damp(state.hover, state.hovered and 1 or 0, 24, dt)

		local a = state.show * v.alpha
		local size = (HANDLE_SIZE + 3 * state.hover) * (0.5 + 0.5 * state.show)

		handle.Visible = a > 0.02
		handle.Size = UDim2.fromOffset(size, size)
		handle.BackgroundColor3 = WHITE:Lerp(colors.accent, state.hover)
		handle.BackgroundTransparency = 1 - a

		self.handleStrokes[name].Transparency = 1 - a
	end

	local rs = self.rotateState

	rs.show = damp(rs.show, self.showGizmos ~= false and canRotate and 1 or 0, 20, dt)
	rs.hover = damp(rs.hover, rs.hovered and 1 or 0, 24, dt)

	local ra = rs.show * v.alpha
	local rsize = (11 + 3 * rs.hover) * (0.5 + 0.5 * rs.show)

	self.rotateHandle.Visible = ra > 0.02
	self.rotateHandle.Size = UDim2.fromOffset(rsize, rsize)
	self.rotateHandle.BackgroundColor3 = WHITE:Lerp(colors.accent, rs.hover)
	self.rotateHandle.BackgroundTransparency = 1 - ra
	self.rotateStroke.Transparency = 1 - ra
	self.rotateStem.Visible = ra > 0.02
	self.rotateStem.BackgroundTransparency = 1 - ra

	local dragging = self.drag ~= nil and self.drag.active

	self.readoutAlpha = damp(self.readoutAlpha, dragging and show and 1 or 0, 20, dt)

	if dragging and show then
		local _, parentAbs = self:parentInfo(obj)
		local rel = obj.AbsolutePosition - parentAbs
		local size = obj.AbsoluteSize
		local mode = self.drag.mode
		local text

		if mode == "rotate" then
			text = string.format("%d", round(obj.Rotation))
		elseif mode == "resize" then
			text = string.format("%d  %d", round(size.X), round(size.Y))
		else
			text = string.format("%d, %d", round(rel.X), round(rel.Y))
		end

		local width = #text * 6.5 + 18
		local bounds = self.overlay.AbsoluteSize

		self.readout.Text = text
		self.readout.Size = UDim2.fromOffset(width, 18)
		self.readout.Position = UDim2.fromOffset(
			math.clamp(v.x + v.w / 2 - width / 2, 0, math.max(bounds.X - width, 0)),
			math.clamp(v.y + v.h + 10, 0, math.max(bounds.Y - 18, 0))
		)
	end

	self.readout.Visible = self.readoutAlpha > 0.02
	self.readout.BackgroundTransparency = 1 - 0.9 * self.readoutAlpha
	self.readout.TextTransparency = 1 - self.readoutAlpha
end

function Editor:tickExtras()
	local used = 0

	if self.enabled and self.showSelectionOutline ~= false then
		for _, obj in ipairs(self.selection) do
			if obj ~= self.target and UI.isAlive(obj) then
				used += 1

				local frame = self.extraFrames[used]

				if not frame then
					frame = UI.create("Frame", {
						Name = "GuiEditorExtra",
						AnchorPoint = Vector2.new(0.5, 0.5),
						BackgroundTransparency = 1,
						BorderSizePixel = 0,
						Active = false,
						InputSink = false,
						ZIndex = Z - 1,
					}, self.overlay)

					UI.stroke(frame, colors.accent, 1, 0.35)

					self.extraFrames[used] = frame
				end

				local position, size = self:screenRect(obj)
				local center = position - self.overlay.AbsolutePosition + size / 2

				frame.Position = UDim2.fromOffset(center.X, center.Y)
				frame.Size = UDim2.fromOffset(math.max(size.X, 1), math.max(size.Y, 1))
				frame.Rotation = obj.Rotation
				frame.Visible = true
			end
		end
	end

	for i = used + 1, #self.extraFrames do
		if self.extraFrames[i].Visible then self.extraFrames[i].Visible = false end
	end
	self.hadExtras = used > 0
end

function Editor:tickHover(dt)
	local obj = self.hoverObj
	if obj and not UI.isAlive(obj) then
		self.hoverObj = nil
		obj = nil
	end

	if self.showSelectionOutline == false or (obj and (obj == self.target or self.drag or not self.enabled or self:isMenuOpen())) then
		obj = nil
	end

	local hv = self.hv

	if obj then
		local pos, size = self:screenRect(obj)
		pos -= self.overlay.AbsolutePosition

		stepRect(hv, pos.X, pos.Y, size.X, size.Y, obj.Rotation, 34, dt, false)
	end

	local target = obj and 1 or 0

	hv.alpha = damp(hv.alpha, target, 18, dt)

	if math.abs(hv.alpha - target) < 0.01 then
		hv.alpha = target
	end

	if not obj and hv.alpha <= 0.01 then
		if self.hover.Visible then self.hover.Visible = false end
		hv.ready = false
		return
	end

	self.hover.Visible = true
	self.hover.Position = UDim2.fromOffset(hv.x + hv.w / 2, hv.y + hv.h / 2)
	self.hover.Size = UDim2.fromOffset(math.max(hv.w, 1), math.max(hv.h, 1))
	self.hover.Rotation = hv.rot
	self.hoverStroke.Transparency = 1 - 0.55 * hv.alpha
end

function Editor:tickGuides()
	if not (self.drag and self.drag.active) and not self.hadGuides then return end
	local used = 0

	if self.drag and self.drag.active then
		local origin = self.overlay.AbsolutePosition
		local space = self.target
		for _, source in ipairs(self.guideList) do
			local guide = source
			if space and self:isWorldObject(space) then
				local a, b
				if source.axis == "x" then
					a = self:toScreen(space, Vector2.new(source.pos, source.lo))
					b = self:toScreen(space, Vector2.new(source.pos, source.hi))
					guide = { axis = "x", pos = a.X, lo = a.Y, hi = b.Y }
				else
					a = self:toScreen(space, Vector2.new(source.lo, source.pos))
					b = self:toScreen(space, Vector2.new(source.hi, source.pos))
					guide = { axis = "y", pos = a.Y, lo = a.X, hi = b.X }
				end
			end
			used += 1

			local frame = self.guideFrames[used]

			if not frame then
				frame = UI.create("Frame", {
					Name = "GuiEditorGuide",
					BackgroundColor3 = GUIDE_COLOR,
					BorderSizePixel = 0,
					Active = false,
					InputSink = false,
					ZIndex = Z - 2,
				}, self.overlay)

				self.guideFrames[used] = frame
			end

			if guide.axis == "x" then
				frame.Position = UDim2.fromOffset(round(guide.pos - origin.X), round(guide.lo - origin.Y))
				frame.Size = UDim2.fromOffset(1, math.max(round(guide.hi - guide.lo), 1))
			else
				frame.Position = UDim2.fromOffset(round(guide.lo - origin.X), round(guide.pos - origin.Y))
				frame.Size = UDim2.fromOffset(math.max(round(guide.hi - guide.lo), 1), 1)
			end

			frame.Visible = true
		end
	end

	for i = used + 1, #self.guideFrames do
		if self.guideFrames[i].Visible then self.guideFrames[i].Visible = false end
	end
	self.hadGuides = used > 0
end

function Editor:Destroy()
	if self.destroyed then return end
	self.destroyed = true
	if self.tickConnection then
		self.tickConnection:Disconnect()
		self.tickConnection = nil
	end
	for _, connection in ipairs(self.connections) do
		connection:Disconnect()
	end

	self.connections = {}

	self:closeMenus()

	if self.menu ~= nil then
		self.menu:Destroy()
		self.menu = nil
	end

	UI.forgetButtons(self.hit)
	UI.forgetButtons(self.box)

	self.hit:Destroy()
	self.hover:Destroy()
	self.box:Destroy()
	self.readout:Destroy()
	self.catcher:Destroy()

	for _, frame in ipairs(self.guideFrames) do
		frame:Destroy()
	end

	for _, frame in ipairs(self.extraFrames) do
		frame:Destroy()
	end
end

return Editor
