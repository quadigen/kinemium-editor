if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")
local SceneService = game:GetService("SceneService")
local RunService = game:GetService("RunService")

local tokens = UI.tokens
local colors = tokens.color
local metrics = UI.metrics

local WINDOW_NAME = "Scenes"
local ROW_HEIGHT = metrics.propertyRow or 22
local INSET = metrics.panelInset or 6
local GAP = tokens.space.xs
local TOOLBAR_HEIGHT = metrics.buttonHeight or 24
local STATUS_HEIGHT = metrics.treeRow or 20
local OVERSCAN = 6

local ICON_MAIN = "builtin://icons/DataModel.svg"
local ICON_SCENE = "builtin://icons/Workspace.svg"
local ICON_ADD = "builtin://global-icons/plus.svg"
local ICON_OPEN = "builtin://icons/FolderOpen.svg"
local ICON_RENAME = "builtin://global-icons/pencil.svg"
local ICON_DUPLICATE = "builtin://global-icons/copy.svg"
local ICON_COPY_ID = "builtin://global-icons/copy.svg"
local ICON_DELETE = "builtin://icons/Debris.svg"
local ICON_START = "builtin://icons/Play.svg"
local ICON_ACTIVE = "builtin://global-icons/check.svg"
local ICON_CLOSE = "builtin://global-icons/x.svg"

local gui = UI.widgetOverlay()
local panel, content = UI.window(
	WINDOW_NAME,
	UDim2.fromOffset(6, 42),
	UDim2.fromOffset(320, 380),
	"Scenes",
	{ closable = true, closeIcon = ICON_CLOSE }
)
UI.keepBelowRibbon(panel)
panel.Parent = gui
panel.Visible = false
content.ClipsDescendants = true

local connections = {}
local destroyed = false
local heartbeat
local items = {}
local selectedName = nil
local renamingName = nil
local lastRevision = -1
local rowPool = {}
local firstRendered, lastRendered = -1, -1
local renderRows
local openMenu

local function connect(signal, callback)
	local connection = signal:Connect(callback)
	table.insert(connections, connection)
	return connection
end

local function errorText(err)
	local text = tostring(err)
	text = string.gsub(text, "^.-SceneService:%a+: ", "")
	return text
end

local function attempt(title, method, ...)
	local ok, result = pcall(method, SceneService, ...)
	if not ok then
		UI.toast(title, {
			type = "error",
			title = title,
			message = errorText(result),
			duration = 6,
		})
	end
	return ok, result
end

local function findItem(name)
	if name == nil then
		return nil, nil
	end
	local lowered = string.lower(name)
	for index, item in ipairs(items) do
		if string.lower(item.Name) == lowered then
			return item, index
		end
	end
	return nil, nil
end

local function activeItem()
	for _, item in ipairs(items) do
		if item.Active then
			return item
		end
	end
	return nil
end

local function uniqueName(base)
	local stem = string.gsub(base, "%-%d+$", "")
	local serial = 1
	while findItem(stem .. "-" .. serial) do
		serial += 1
	end
	return stem .. "-" .. serial
end

local toolbar =
	UI.frame(content, UDim2.fromOffset(INSET, INSET), UDim2.new(1, -INSET * 2, 0, TOOLBAR_HEIGHT), colors.panel)
toolbar.BackgroundTransparency = 1

local countLabel = UI.label(
	toolbar,
	"",
	UDim2.new(1, -140, 0, 0),
	UDim2.fromOffset(140, TOOLBAR_HEIGHT),
	tokens.type.caption,
	colors.muted
)
countLabel.TextXAlignment = Enum.TextXAlignment.Right

local listTop = INSET + TOOLBAR_HEIGHT + GAP
local scroll = UI.create("ScrollingFrame", {
	Position = UDim2.fromOffset(INSET, listTop),
	Size = UDim2.new(1, -INSET * 2, 1, -(listTop + STATUS_HEIGHT + GAP + INSET)),
	BackgroundColor3 = colors.surface,
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	CanvasPosition = Vector2.new(0, 0),
	CanvasSize = UDim2.new(1, 0, 0, 0),
	ScrollingEnabled = true,
	ScrollSpeed = 38,
	SmoothScrollingEnabled = true,
	ScrollSmoothness = 18,
	ScrollBarThickness = 5,
	ScrollBarImageColor3 = colors.subtext,
	ScrollBarImageTransparency = 0.4,
	ScrollBarAutoHide = true,
	ScrollBarFadeDelay = 0.45,
	ScrollBarFadeSpeed = 12,
	ScrollBarMinimumHandleSize = 24,
	ClipsDescendants = true,
	Active = true,
	InputSink = true,
}, content)

local status = UI.label(
	content,
	"",
	UDim2.new(0, INSET, 1, -(STATUS_HEIGHT + INSET)),
	UDim2.new(1, -INSET * 2, 0, STATUS_HEIGHT),
	tokens.type.caption,
	colors.muted
)

local function reload()
	local ok, scenes = pcall(SceneService.GetScenes, SceneService)
	if not ok or type(scenes) ~= "table" then
		scenes = {}
	end
	items = scenes
	lastRevision = SceneService.Revision
	if selectedName and not findItem(selectedName) then
		selectedName = nil
	end
	if renamingName and not findItem(renamingName) then
		renamingName = nil
	end
	scroll.CanvasSize = UDim2.new(1, 0, 0, #items * ROW_HEIGHT + 4)
	local count = #items
	countLabel.Text = string.format("%d scene%s", count, count == 1 and "" or "s")
	local active = activeItem()
	status.Text = active and ("Editing " .. active.Id) or ""
	renderRows(true)
end

local function openScene(item)
	if item == nil or item.Active then
		return
	end
	renamingName = nil
	if attempt("Could not open scene", SceneService.OpenScene, item.Name) then
		selectedName = item.Name
	end
	reload()
end

local function beginRename(item)
	if item == nil or item.Main then
		return
	end
	selectedName = item.Name
	renamingName = item.Name
	local _, index = findItem(item.Name)
	if index then
		scroll.CanvasPosition = Vector2.new(0, math.max(0, (index - 1) * ROW_HEIGHT - scroll.AbsoluteSize.Y / 2))
	end
	renderRows(true)
end

local function commitRename(item, text)
	renamingName = nil
	if item == nil or text == "" or text == item.Name then
		renderRows(true)
		return
	end
	if attempt("Could not rename scene", SceneService.RenameScene, item.Name, text) then
		selectedName = text
	end
	reload()
end

local function createScene()
	local name = uniqueName("scene")
	if attempt("Could not create scene", SceneService.CreateScene, name) then
		reload()
		local item = findItem(name)
		if item then
			beginRename(item)
		end
	end
end

local function duplicateScene(item)
	local name = uniqueName(item.Name)
	if attempt("Could not duplicate scene", SceneService.DuplicateScene, item.Name, name) then
		selectedName = name
		reload()
	end
end

local function deleteScene(item)
	if item.Main or item.Active then
		return
	end
	UI.confirm("Delete scene", "Delete " .. item.Id .. "? Saving the project removes it for good.", function()
		attempt("Could not delete scene", SceneService.DeleteScene, item.Name)
		reload()
	end)
end

local function setStartScene(item)
	if item.Start then
		return
	end
	if attempt("Could not set the start scene", SceneService.SetStartScene, item.Name) then
		UI.toast(item.Id, {
			type = "success",
			title = "Start scene set",
			message = "Exported games start in " .. item.Id .. ". Save the project to keep it.",
			duration = 5,
		})
	end
	reload()
end

local function copySceneId(item)
	local ok, copied = pcall(function()
		return game:GetService("Project"):CopyPathWindow(item.Id)
	end)
	if ok and copied ~= false then
		UI.toast(item.Id, { type = "success", title = "Scene ID copied", message = item.Id, duration = 4 })
	else
		UI.toast(
			item.Id,
			{ type = "error", title = "Could not copy scene ID", message = "Clipboard is unavailable.", duration = 6 }
		)
	end
end

local function makeSlot(slotIndex)
	local slot = {}
	local row, builtinLabel, record = UI.button(
		scroll,
		"",
		UDim2.fromOffset(1, 0),
		UDim2.new(1, -2, 0, ROW_HEIGHT),
		function()
			if slot.item then
				selectedName = slot.item.Name
				renderRows(true)
			end
		end,
		{
			color = colors.rowOdd,
			hoverColor = colors.hover,
			pressedColor = colors.pressed,
			bgTransparency = 0.12,
			radius = 0,
			border = false,
		}
	)
	builtinLabel.Visible = false
	row.Name = "SceneRow"
	slot.row = row
	slot.record = record
	slot.corner = UI.corner(row, 0)
	slot.icon =
		UI.image(row, ICON_SCENE, UDim2.fromOffset(7, math.floor((ROW_HEIGHT - 14) / 2)), UDim2.fromOffset(14, 14))
	slot.label = UI.label(
		row,
		"",
		UDim2.fromOffset(26, 2),
		UDim2.new(0.5, -26, 0, ROW_HEIGHT - 4),
		tokens.type.small,
		colors.text
	)
	slot.detail = UI.label(
		row,
		"",
		UDim2.new(0.5, 0, 0, 2),
		UDim2.new(0.5, -28, 0, ROW_HEIGHT - 4),
		tokens.type.caption,
		colors.muted
	)
	slot.detail.TextXAlignment = Enum.TextXAlignment.Right
	slot.active = UI.image(row, ICON_ACTIVE, UDim2.new(1, -20, 0.5, -6), UDim2.fromOffset(12, 12))
	slot.active.ImageColor3 = colors.accent
	slot.rename = UI.input(
		row,
		"Scene name",
		UDim2.fromOffset(26, 1),
		UDim2.new(1, -32, 0, ROW_HEIGHT - 2),
		{ textSize = tokens.type.small, focusColor = colors.focus }
	)
	slot.rename.Visible = false

	connect(slot.rename.FocusLost, function()
		local item = slot.renamingItem
		slot.renamingItem = nil
		if item then
			commitRename(item, slot.rename.Text)
		end
	end)
	connect(row.Activated, function(_, clickCount)
		if clickCount == 2 and slot.item and renamingName == nil then
			openScene(slot.item)
		end
	end)
	connect(row.InputBegan, function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton2 and slot.item then
			selectedName = slot.item.Name
			renderRows(true)
			openMenu(slot.item, input.Position)
		end
	end)
	rowPool[slotIndex] = slot
	return slot
end

renderRows = function(force)
	local height = scroll.AbsoluteSize.Y
	if height <= 0 then
		firstRendered, lastRendered = -1, -1
		for _, slot in ipairs(rowPool) do
			slot.item = nil
			slot.row.Visible = false
		end
		return
	end
	local first = math.max(1, math.floor(scroll.CanvasPosition.Y / ROW_HEIGHT) + 1 - OVERSCAN)
	local last = math.min(#items, first + math.ceil(height / ROW_HEIGHT) + OVERSCAN * 2 + 1)
	if not force and first == firstRendered and last == lastRendered then
		return
	end
	firstRendered, lastRendered = first, last

	local slotIndex = 0
	for index = first, last do
		slotIndex += 1
		local slot = rowPool[slotIndex] or makeSlot(slotIndex)
		local item = items[index]
		local selected = selectedName ~= nil and string.lower(item.Name) == string.lower(selectedName)
		slot.item = item
		slot.row.Position = UDim2.fromOffset(1, (index - 1) * ROW_HEIGHT)
		slot.row.BackgroundTransparency = selected and 0 or 0.12
		slot.record.defaultColor = index % 2 == 0 and colors.rowEven or colors.rowOdd
		UI.setButtonState(slot.record, selected and "selected" or nil)
		slot.corner.CornerRadius = UDim.new(0, selected and tokens.radius.sm or 0)
		slot.icon.Image = item.Main and ICON_MAIN or ICON_SCENE
		slot.icon.ImageColor3 = item.Active and colors.accent or colors.subtext
		slot.label.Text = item.Main and "Main" or item.Name
		slot.detail.Text = item.Start and ("start  " .. item.Id) or item.Id
		slot.active.Visible = item.Active == true

		local renaming = renamingName ~= nil and string.lower(item.Name) == string.lower(renamingName)
		slot.label.Visible = not renaming
		slot.detail.Visible = not renaming
		slot.rename.Visible = renaming
		if renaming then
			if slot.renamingItem ~= item then
				slot.renamingItem = item
				slot.rename.Text = item.Name
				task.defer(function()
					if slot.rename.Visible and slot.rename:IsDescendantOf(game) then
						slot.rename:CaptureFocus()
						slot.rename:SelectAll()
					end
				end)
			end
		else
			slot.renamingItem = nil
		end
		slot.row.Visible = true
	end
	for index = slotIndex + 1, #rowPool do
		local slot = rowPool[index]
		slot.item = nil
		slot.row.Visible = false
	end
end

local addButton = UI.iconButton(
	toolbar,
	ICON_ADD,
	UDim2.fromOffset(0, 0),
	UDim2.fromOffset(TOOLBAR_HEIGHT, TOOLBAR_HEIGHT),
	createScene,
	{ iconSize = 14, color = colors.panel, border = false }
)
UI.tooltip(addButton, "New scene", { placement = "below" })

local menu
local menuTarget
local menuPoint = UDim2.fromOffset(0, 0)

openMenu = function(item, point)
	menuTarget = item
	menuPoint = UDim2.fromOffset(point.X, point.Y)
	if menu == nil then
		menu = UI.contextMenu(UI.contextMenuOverlay(), "", UDim2.fromOffset(-400, -400), UDim2.fromOffset(1, 1), nil, {
			items = {},
			menuWidth = 176,
			itemHeight = metrics.inputHeight,
			maxVisibleItems = 7,
			itemBgTransparency = 1,
			showSearch = false,
			menuPosition = function()
				return menuPoint
			end,
			onChanged = function(action)
				local target = menuTarget
				menuTarget = nil
				if target == nil then
					return
				end
				if action == "open" then
					openScene(target)
				elseif action == "rename" then
					beginRename(target)
				elseif action == "duplicate" then
					duplicateScene(target)
				elseif action == "start" then
					setStartScene(target)
				elseif action == "copy" then
					copySceneId(target)
				elseif action == "delete" then
					deleteScene(target)
				end
			end,
		})
	end
	menu:SetItems({
		{ label = "Open", value = "open", icon = ICON_OPEN, enabled = not item.Active },
		{ label = "Rename", value = "rename", icon = ICON_RENAME, enabled = not item.Main },
		{ label = "Duplicate", value = "duplicate", icon = ICON_DUPLICATE },
		{ label = "Set as start scene", value = "start", icon = ICON_START, enabled = not item.Start },
		{ label = "Copy scene ID", value = "copy", icon = ICON_COPY_ID },
		{ separator = true },
		{ label = "Delete", value = "delete", icon = ICON_DELETE, enabled = not item.Main and not item.Active },
	})
	menu:Open()
end

local function update()
	if destroyed then
		return
	end
	if SceneService.Revision ~= lastRevision then
		reload()
	end
end

local function syncVisibility()
	if destroyed then
		return
	end
	if panel.Visible and gui.Enabled then
		if heartbeat == nil then
			heartbeat = RunService.Heartbeat:Connect(update)
			reload()
		end
	else
		if menu and menu:IsOpen() then
			menu:Close()
		end
		if heartbeat then
			heartbeat:Disconnect()
			heartbeat = nil
		end
	end
end

connect(scroll:GetPropertyChangedSignal("CanvasPosition"), function()
	renderRows(false)
end)
connect(scroll:GetPropertyChangedSignal("AbsoluteSize"), function()
	renderRows(true)
end)
connect(panel:GetPropertyChangedSignal("Visible"), syncVisibility)
connect(gui:GetPropertyChangedSignal("Enabled"), syncVisibility)

connect(panel.Destroying, function()
	if destroyed then
		return
	end
	destroyed = true
	if heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
	end
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)
	if menu then
		menu:Destroy()
		menu = nil
	end
	UI.forgetButtons(content)
	table.clear(rowPool)
end)

syncVisibility()

return {
	window = panel,
	Enable = function()
		panel.Visible = true
	end,
	Disable = function()
		panel.Visible = false
	end,
	Toggle = function()
		panel.Visible = not panel.Visible
	end,
	Refresh = function()
		if panel.Visible then
			reload()
		end
	end,
	IsVisible = function()
		return panel.Visible == true
	end,
}
