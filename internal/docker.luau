if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")
local Preferences = require("@internal/preferences")
local ThemeService = game:GetService("StudioThemeService")
local UserInputService = game:GetService("UserInputService")

local radius = UI.tokens.radius.sm
local colors = UI.tokens.color

local SCRIM_TEXT = Color3.new(1, 1, 1)

local BUTTON_SIZE = 50

local ANCHORS = {
	{ name = "TopLeft", col = 0, row = 0 },
	{ name = "TopCenter", col = 1, row = 0 },
	{ name = "TopRight", col = 2, row = 0 },
	{ name = "MiddleLeft", col = 0, row = 1 },
	{ name = "Center", col = 1, row = 1 },
	{ name = "MiddleRight", col = 2, row = 1 },
	{ name = "BottomLeft", col = 0, row = 2 },
	{ name = "BottomCenter", col = 1, row = 2 },
	{ name = "BottomRight", col = 2, row = 2 },
}

local HiddenSignal = Signal.new()

local overlay = Instance.new("ScreenGui")
overlay.RenderOnTop = true
overlay.IgnoreGuiInset = true
overlay.DisplayOrder = 2000
overlay.RenderOnTop = true
overlay.Name = "DockingOverlay"
overlay.Parent = game.CoreGui
UI.trackRoot(overlay)

local container = UI.frame(overlay, UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1), Color3.new(0, 0, 0), 0)
container.BackgroundTransparency = 1
container.Visible = false

local Dock = {}
local pendingWindow: string? = nil
local builtIn = {
	Topbar = true,
	Viewport = true,
	CodeEditor = true,
	Explorer = true,
	Inspector = true,
	Output = true,
	Console = true,
}
local custom = {}
local dragMode = false
local dragOrigin = nil
local hovered = nil
local targets = {}

local dim = UI.frame(container, UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1), Color3.new(0, 0, 0), 0)
dim.BackgroundTransparency = 0.6
dim.ZIndex = 1

local preview = UI.frame(container, UDim2.fromOffset(0, 0), UDim2.fromScale(1 / 3, 1 / 3), colors.accentSoft, radius)
preview.BackgroundTransparency = 0.75
preview.Visible = false
preview.ZIndex = 2
UI.stroke(preview, colors.accent, 2)

local function showPreview(col: number, row: number)
	preview.Position = UDim2.fromScale(col / 3, row / 3)
	preview.Size = UDim2.fromScale(1 / 3, 1 / 3)
	preview.Visible = true
end

local function showBarPreview(top: boolean)
	preview.Position = UDim2.fromScale(0, top and 0 or 0.9)
	preview.Size = UDim2.fromScale(1, 0.1)
	preview.Visible = true
end

local function hidePreview()
	preview.Visible = false
end

function Dock.Hide()
	local wasVisible = container.Visible

	container.Visible = false
	pendingWindow = nil
	dragMode = false
	dragOrigin = nil
	hovered = nil
	hidePreview()

	if wasVisible then
		HiddenSignal:Fire()
	end
end

local function dockTo(anchor: string, fullSpan: boolean)
	local windowName = pendingWindow
	if not windowName then
		Dock.Hide()
		return
	end

	local ok, err = pcall(function()
		ThemeService:DockWindow(windowName, anchor, fullSpan)
		UI.restoreDockWindowWeight(windowName)
		local record = custom[windowName]
		if record then
			record.docked = true
			record.visible = true
		end
		Preferences.set("dock." .. windowName, anchor .. (fullSpan and ":full" or ""))
	end)

	if not ok then
		warn("[Docking] DockWindow failed:", err)
	end

	Dock.Hide()
end

local backdrop = UI.button(container, "", UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1), function()
	Dock.Hide()
end, {
	color = Color3.new(0, 0, 0),
	hoverColor = Color3.new(0, 0, 0),
	pressedColor = Color3.new(0, 0, 0),
	bgTransparency = 1,
	border = false,
	radius = 0,
})
backdrop.ZIndex = 1

local function buildMiniGrid(parent: GuiObject, activeCol: number, activeRow: number)
	local cell, gap = 8, 2
	local total = cell * 3 + gap * 2

	local holder = UI.frame(parent, UDim2.fromScale(0.5, 0.5), UDim2.fromOffset(total, total), colors.panelRaised, 0)
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.BackgroundTransparency = 1
	holder.ZIndex = 4

	for row = 0, 2 do
		for col = 0, 2 do
			local active = col == activeCol and row == activeRow
			local square = UI.frame(
				holder,
				UDim2.fromOffset(col * (cell + gap), row * (cell + gap)),
				UDim2.fromOffset(cell, cell),
				active and colors.accent or colors.text,
				2
			)
			square.BackgroundTransparency = active and 0 or 0.72
			square.ZIndex = 5
		end
	end
end

for _, anchor in ANCHORS do
	local button = UI.button(
		container,
		"",
		UDim2.fromScale((anchor.col + 0.5) / 3, (anchor.row + 0.5) / 3),
		UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
		function()
			dockTo(anchor.name, false)
		end,
		{
			color = colors.accentSoft,
			hoverColor = colors.hover,
			pressedColor = colors.pressed,
			bgTransparency = 0.5,
			border = false,
			radius = radius,
		}
	)
	button.AnchorPoint = Vector2.new(0.5, 0.5)
	button.ZIndex = 3
	UI.stroke(button, colors.borderStrong, 2)

	buildMiniGrid(button, anchor.col, anchor.row)

	local function onHover()
		showPreview(anchor.col, anchor.row)
	end

	button.MouseEnter:Connect(onHover)
	button.MouseLeave:Connect(hidePreview)

	table.insert(targets, { button = button, anchor = anchor.name, fullSpan = false, preview = onHover })
end

local function makeBarButton(text: string, top: boolean, anchorName: string)
	local button = UI.button(
		container,
		text,
		UDim2.new(0.5, 0, top and 0 or 1, top and 16 or -16),
		UDim2.fromOffset(220, 28),
		function()
			dockTo(anchorName, true)
		end,
		{
			color = colors.accentSoft,
			hoverColor = colors.hover,
			pressedColor = colors.pressed,
			textColor = colors.text,
			bgTransparency = 0.5,
			border = false,
			radius = radius,
		}
	)
	button.AnchorPoint = Vector2.new(0.5, top and 0 or 1)
	button.ZIndex = 3
	UI.stroke(button, colors.borderStrong, 2)

	local function onHover()
		showBarPreview(top)
	end

	button.MouseEnter:Connect(onHover)
	button.MouseLeave:Connect(hidePreview)

	table.insert(targets, { button = button, anchor = anchorName, fullSpan = true, preview = onHover })
end

makeBarButton("Full-width top bar", true, "TopCenter")
makeBarButton("Full-width bottom bar", false, "BottomCenter")

local title = UI.label(container, "", UDim2.new(0.5, 0, 0, 56), UDim2.fromOffset(420, 20), UI.tokens.type.body, SCRIM_TEXT)
title.AnchorPoint = Vector2.new(0.5, 0)
title.TextXAlignment = Enum.TextXAlignment.Center
title.ZIndex = 3

local function updateHover()
	local mouse = UserInputService:GetMouseLocation()
	local found = nil

	for _, target in targets do
		local position = target.button.AbsolutePosition
		local size = target.button.AbsoluteSize

		if
			mouse.X >= position.X
			and mouse.X <= position.X + size.X
			and mouse.Y >= position.Y
			and mouse.Y <= position.Y + size.Y
		then
			found = target
			break
		end
	end

	if found ~= hovered then
		hovered = found

		if found then
			found.preview()
		else
			hidePreview()
		end
	end
end

UserInputService.InputBegan:Connect(function(input, processed)
	if container.Visible and input.KeyCode == Enum.KeyCode.Escape then
		Dock.Hide()
	end
end)

function Dock.Show(windowName: string)
	pendingWindow = windowName
	dragMode = false
	hovered = nil
	backdrop.Visible = true
	title.Text = `Dock {windowName}  (Esc to cancel)`
	hidePreview()
	container.Visible = true
end

function Dock.BeginDrag(windowName: string)
	dragOrigin = UserInputService:GetMouseLocation()
	pendingWindow = windowName
	dragMode = true
	hovered = nil
	backdrop.Visible = false
	title.Text = `Drop {windowName} on a position  (Esc to cancel)`
	hidePreview()
	container.Visible = true
end

function Dock.EndDrag()
	if not container.Visible or not dragMode then
		return
	end

	if dragOrigin and (UserInputService:GetMouseLocation() - dragOrigin).Magnitude < 6 then
		Dock.Hide()
		return
	end
	updateHover()

	local target = hovered
	if target then
		dockTo(target.anchor, target.fullSpan)
	else
		local name = pendingWindow
		local record = name and custom[name]
		if record and record.docked then
			ThemeService:UndockWindow(name)
			record.docked = false
			Preferences.set("dock." .. name, "")
			record.panel.AnchorPoint = Vector2.new(0, 0)
			UI.restoreFloatingWindow(record.panel, record.floatingSize)
		end
		Dock.Hide()
	end
end

local wasDragging = {}

function Dock.Update(panel: GuiObject, windowName: string): boolean
	if not UI.isAlive(panel) then
		return false
	end

	local dragging = panel:GetAttribute("Dragging") == true
	local was = wasDragging[panel] == true

	if dragging and not was then
		Dock.BeginDrag(windowName)
	elseif was and not dragging then
		Dock.EndDrag()
	end

	wasDragging[panel] = dragging

	if dragging and container.Visible and dragMode then
		updateHover()
	end

	return dragging
end

function Dock.IsVisible(): boolean
	return container.Visible
end

function Dock.Refresh()
	return UI.refreshAllWindows()
end

local function restoreCustom(name, record)
	if not Preferences.get("restoreLayout") then
		return
	end
	local saved = Preferences.get("dock." .. name)
	local anchor, span = string.match(saved or "", "^(%a+)(.*)$")
	if anchor then
		local ok = pcall(function()
			ThemeService:DockWindow(name, anchor, span == ":full")
			UI.restoreDockWindowWeight(name)
		end)
		record.docked = ok
		record.visible = ok
	end
end

renderer.Pool.new("2d", function()
	local windows = UI.shared().windows
	for name, record in pairs(custom) do
		if not UI.isAlive(record.panel) or windows[string.lower(name)] ~= record.panel then
			if record.docked then
				pcall(function()
					ThemeService:UndockWindow(name)
				end)
			end
			wasDragging[record.panel] = nil
			custom[name] = nil
		end
	end
	for _, panel in pairs(windows) do
		if not UI.isAlive(panel) then
			continue
		end
		local name = panel.Name
		if builtIn[name] or panel:GetAttribute("Dockable") == false then
			continue
		end
		if panel.Parent ~= UI.root() and panel.Parent ~= UI.widgetOverlay() and panel.Parent ~= UI.RootOverlay() then
			continue
		end
		local record = custom[name]
		if not record then
			record = { panel = panel, docked = false, visible = false, floatingSize = panel.Size }
			custom[name] = record
		end
		if not panel.Visible then
			if record.docked and record.visible then
				ThemeService:SetDockWindowVisible(name, false)
				record.visible = false
			end
			continue
		end
		if not record.initialized then
			record.initialized = true
			restoreCustom(name, record)
		end
		if record.docked and not record.visible then
			ThemeService:SetDockWindowVisible(name, true)
			record.visible = true
		end
		if not record.docked and panel:GetAttribute("Dragging") ~= true then
			record.floatingSize = panel.Size
		end
		local dragging = Dock.Update(panel, name)
		if record.docked and not dragging then
			local coordinates = ThemeService.SelectedTheme.DockedWindows
			local slot = coordinates and coordinates[name]
			if slot then
				panel.AnchorPoint = Vector2.new(0, 0)
				UI.applyWindowLayout(panel, slot.Position, slot.Size, "docked")
			elseif record.visible then
				record.docked = false
				record.initialized = false
				UI.restoreFloatingWindow(panel, record.floatingSize)
			end
		end
	end
end)

Dock.HiddenSignal = HiddenSignal

return Dock
