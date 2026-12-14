if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local Preferences = require("@internal/preferences")
local UI = require("@internal/editor_ui")
local gameCategory = require("@internal/topbar_game")
local projectsCategory = require("@internal/topbar_projects")
local homeCategory = require("@internal/topbar_home")
local fileCategory = require("@internal/topbar_file")
local UICategory = require("@internal/topbar_ui")
local modelCategory = require("@internal/topbar_model")
local testCategory = require("@internal/topbar_test")
local viewCategory = require("@internal/topbar_view")
local scriptCategory = require("@internal/topbar_script")
local EditorCategory = require("@internal/topbar_studio")
local Plugins = require("@internal/plugins")
local NativePluginUpdates = require("@internal/native_plugin_updates")
task.defer(NativePluginUpdates.start)
local menuBarController
local user = require("@internal/user")

local StudioThemeService = game:GetService("StudioThemeService")
local theme = StudioThemeService.SelectedTheme

local root = UI.widgetOverlay()

local tokens = UI.tokens

local FLYOUT_HEIGHT = 70

local FLYOUT_GAP = 0
local FLYOUT_BOTTOM_PADDING = 0

local expanded = true
local selectedCategory

local lastTheme = theme

local topbar
local topbarStroke
local backgroundImage
local headerSurface
local headerBottomFill
local logoPlate
local headerLine
local flyout
local collapseButton
local collapseIcon

local toolbarTabs

local categoryByName = {}
local pageKeep = {}

local rebuildFlyout
local setExpanded
local lastTabClick

local function safeAction(callback)
	return function()
		if not callback then
			return
		end

		local ok, message = pcall(callback)

		if not ok then
			warn("Editor command failed: " .. tostring(message))
		end
	end
end

local engineCategories = {
	fileCategory,
	gameCategory,
	projectsCategory,
	EditorCategory,
}

local pluginsCategory = {
	name = "Plugins",
	buttons = {
		{
			name = "Marketplace",
			section = "Plugins",
			icon = "Script.svg",
			callback = function()
				for _, item in ipairs(EditorCategory.buttons) do
					if item.name == "Marketplace" and item.callback then
						item.callback()
						return
					end
				end
			end,
		},
		{
			name = "See Luau Plugins",
			section = "Plugins",
			icon = "Script.svg",
			callback = function()
				Plugins.openWindow("luau")
			end,
		},
	},
}

local toolbarCategories = {
	homeCategory,
	pluginsCategory,
	modelCategory,
	testCategory,
	viewCategory,
	UICategory,
	scriptCategory,
}

UI.buttonCategories = {
	{
		name = "Engine",
		buttons = engineCategories,
	},
	{
		name = "Toolbar",
		buttons = toolbarCategories,
	},
}

selectedCategory = homeCategory

local function themeColor(value, fallback)
	if value == nil then
		return fallback
	end

	if typeof(value) == "Color3" then
		return value
	end

	if type(value) == "table" and value.R ~= nil and value.G ~= nil and value.B ~= nil then
		return Color3.new(value.R, value.G, value.B)
	end

	return fallback
end

local function palette()
	local colors = tokens.color

	return {
		base = colors.canvas,

		panel = colors.panel,

		raised = colors.panelRaised,

		surface = colors.surface,

		input = colors.input,

		border = colors.borderStrong,

		accent = colors.accent,

		text = colors.text,

		subtext = colors.subtext,

		muted = colors.muted,
	}
end

local function windowRadius()
	return tokens.radius.md
end

local function buttonRadius()
	return tokens.radius.sm
end

local function copyUDim2(value)
	return UDim2.new(value.X.Scale, value.X.Offset, value.Y.Scale, value.Y.Offset)
end

local function layoutExtraHeight()
	if not expanded or not Preferences.get("showToolbar") then
		return 0
	end

	return FLYOUT_GAP + FLYOUT_HEIGHT + FLYOUT_BOTTOM_PADDING
end

local function applyWorkspaceLayout()
	UI.upperPaneInset = layoutExtraHeight()
end

local function fireRoute(route)
	if not route then
		return
	end

	if UI.EditorSystem then
		UI.EditorSystem:Fire(route)
		return
	end

	-- The Projects page is owned by Home, not by the editor toolbar itself.
	-- Use its registered controller when no native route bridge is available.
	local projectManager = UI.ProjectManager
	if projectManager then
		if route == "open_projects" and projectManager.showProjects then
			projectManager.showProjects()
			return
		elseif route == "new_project" and projectManager.openCreateProject then
			projectManager.showProjects()
			projectManager.openCreateProject()
			return
		end
	end

	local windowName = string.match(route, "^toggle_(.+)$")

	if windowName then
		UI.toggleWindow(windowName)
	end
end

local function baseHeaderHeight()
	local coordinates = theme.TopbarCoordinates

	if not coordinates then
		return 33
	end

	return coordinates.Size.Y.Offset
end

local function expandedTopbarHeight()
	return baseHeaderHeight() + layoutExtraHeight()
end

local function updateTopbarGeometry()
	local coordinates = theme.TopbarCoordinates

	if not coordinates then
		return
	end

	topbar.Position = coordinates.Position

	topbar.Size = UDim2.new(
		coordinates.Size.X.Scale,
		coordinates.Size.X.Offset,
		coordinates.Size.Y.Scale,
		expanded and expandedTopbarHeight() or baseHeaderHeight()
	)

	local headerHeight = baseHeaderHeight()

	headerSurface.Size = UDim2.new(1, 0, 0, headerHeight)

	flyout.Position = UDim2.fromOffset(0, headerHeight + FLYOUT_GAP)

	flyout.Size = UDim2.new(1, 0, 0, FLYOUT_HEIGHT)

	flyout.Visible = expanded and Preferences.get("showToolbar")
end

local function applyTabColors()
	if not toolbarTabs then
		return
	end

	local colors = palette()

	toolbarTabs.setColors({
		bar = colors.panel,
		content = colors.surface,
		activeTab = colors.surface,
		inactiveTab = colors.panel,
		hover = colors.raised,
		pressed = colors.input,
		activeText = colors.text,
		inactiveText = colors.subtext,
		accent = colors.accent,
	})
end

local function applyTheme()
	local colors = palette()

	topbar.BackgroundColor3 = colors.panel

	headerSurface.BackgroundColor3 = colors.panel

	if headerBottomFill then
		headerBottomFill.BackgroundColor3 = colors.panel
	end

	if logoPlate then
		logoPlate.BackgroundColor3 = colors.surface
	end

	flyout.BackgroundColor3 = colors.surface

	topbarStroke.Color = colors.border

	topbarStroke.Transparency = 0.45

	if headerLine then
		headerLine.BackgroundColor3 = tokens.color.border
	end

	if collapseButton then
		collapseButton.BackgroundColor3 = colors.panel
	end

	if menuBarController then
		menuBarController:SetColors({
			bar = colors.panel,
			border = colors.border,
			hover = colors.raised,
			text = colors.text,
			subtext = colors.subtext,
		})
	end

	applyTabColors()
end

local function applyBackground()
	local visible = UI.applyWindowBackground(backgroundImage)
	local transparency = visible and tokens.window.contentTransparency or 0
	headerSurface.BackgroundTransparency = transparency
	headerBottomFill.BackgroundTransparency = visible and 1 or 0
	flyout.BackgroundTransparency = transparency
end

setExpanded = function(value)
	expanded = value == true

	updateTopbarGeometry()
	applyWorkspaceLayout()

	if collapseIcon then
		collapseIcon.Image = "builtin://global-icons/" .. (expanded and "chevron-up.svg" or "chevron-down.svg")
	end
end

local initialColors = palette()

topbar =
	UI.frame(root, theme.TopbarCoordinates.Position, theme.TopbarCoordinates.Size, initialColors.panel, windowRadius())

topbar.Name = "Topbar"
topbar.ClipsDescendants = true
topbar.ZIndex = 100

backgroundImage = UI.image(topbar, "", UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1))
backgroundImage.Name = "BackgroundImage"
backgroundImage.ZIndex = -1
backgroundImage.Visible = false
UI.corner(backgroundImage, windowRadius(), "md")

topbarStroke = UI.stroke(topbar, initialColors.border, 1, 0.45)

headerSurface = UI.frame(
	topbar,
	UDim2.fromOffset(0, 0),
	UDim2.new(1, 0, 0, baseHeaderHeight()),
	initialColors.panel,
	windowRadius()
)

headerSurface.Name = "Header"

headerBottomFill = UI.frame(
	headerSurface,
	UDim2.new(0, 0, 1, -windowRadius()),
	UDim2.new(1, 0, 0, windowRadius()),
	initialColors.panel
)

headerLine = UI.separator(headerSurface, UDim2.new(0, 8, 1, -1), UDim2.new(1, -16, 0, 1), tokens.color.border)

logoPlate =
	UI.frame(headerSurface, UDim2.fromOffset(5, 4), UDim2.fromOffset(25, 25), initialColors.surface, buttonRadius())

logoPlate.Name = "Logo"

UI.image(logoPlate, "builtin://global-icons/KinemiumWhite.png", UDim2.fromOffset(2, 2), UDim2.fromOffset(21, 21))

flyout = UI.group(topbar, UDim2.fromOffset(0, baseHeaderHeight() + FLYOUT_GAP), UDim2.new(1, 0, 0, FLYOUT_HEIGHT), {
	color = initialColors.surface,

	radius = 0,
})

flyout.Name = "CategoryDropdown"

flyout.ClipsDescendants = true

local function toolbarButtonWidth(definition)
	local text = tostring(definition.name or "")
	local captionWidth = math.ceil(#text * tokens.type.caption * 0.72 + tokens.space.sm * 4)
	return math.max(definition.width or 52, captionWidth)
end

rebuildFlyout = function()
	local page = toolbarTabs and toolbarTabs.pages[selectedCategory.name]

	if not page then
		return
	end

	local scrollParent = page:FindFirstChild("FlyoutScroll") or page

	UI.clear(page, pageKeep[page])

	if scrollParent ~= page then
		UI.clear(scrollParent, pageKeep[scrollParent])
		page = scrollParent
	end

	local colors = palette()

	if #selectedCategory.buttons == 0 then
		UI.label(
			page,
			"No tools in this category",
			UDim2.new(),
			UDim2.new(1, -24, 0, 18),
			tokens.type.small,
			colors.muted
		)

		return
	end

	local function renderButton(parent, definition, height)
		local item, _, controller = UI.TopbarButton(parent, definition, {
			position = UDim2.new(),
			size = UDim2.fromOffset(toolbarButtonWidth(definition), height or (FLYOUT_HEIGHT - 12)),
			colors = colors,
			radius = buttonRadius(),
			selected = definition.selected == true,
			enabled = definition.enabled ~= false,
			onClick = safeAction(function(item)
				fireRoute(definition.route)

				if definition.callback then
					definition.callback(item)
				end
			end),
		})
		if definition.tooltip then
			UI.tooltip(item, definition.tooltip)
		end
		if definition.bind then
			local connection = definition.bind(controller)
			if connection then
				item.Destroying:Connect(function()
					connection:Disconnect()
				end)
			end
		end
	end

	local renderedSections = {}

	for _, definition in ipairs(selectedCategory.buttons) do
		if definition.type == "separator" then
			local holder = UI.create("Frame", {
				Name = "Separator",
				Size = UDim2.fromOffset(10, FLYOUT_HEIGHT - 20),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
			}, page)

			UI.separator(holder, UDim2.fromOffset(4, 0), UDim2.new(0, 1, 1, 0), colors.border)
		elseif definition.type == "custom" then
			local width = definition.width or 100

			local element = definition.create(page, colors, UDim2.new(), UDim2.fromOffset(width, FLYOUT_HEIGHT - 12))

			if element then
				element.Name = definition.name or "CustomElement"
			end
		elseif type(definition.section) == "string" and not renderedSections[definition.section] then
			renderedSections[definition.section] = true

			local members = {}

			for _, candidate in ipairs(selectedCategory.buttons) do
				if candidate.section == definition.section and candidate.type ~= "separator" then
					table.insert(members, candidate)
				end
			end

			local groupWidth = 8

			for _, member in ipairs(members) do
				groupWidth = groupWidth + toolbarButtonWidth(member) + 3
			end

			groupWidth = math.max(groupWidth, #definition.section * 6 + 10)

			local group = UI.create("Frame", {
				Name = definition.section .. "Section",
				Size = UDim2.fromOffset(groupWidth, FLYOUT_HEIGHT - 6),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
			}, page)

			UI.label(
				group,
				definition.section,
				UDim2.fromOffset(2, 0),
				UDim2.new(1, -4, 0, 12),
				tokens.type.small,
				colors.subtext
			)

			local row = UI.create("Frame", {
				Name = "Buttons",
				Position = UDim2.fromOffset(0, 12),
				Size = UDim2.new(1, 0, 1, -12),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
			}, group)

			local rowLayout = Instance.new("UIListLayout")
			rowLayout.FillDirection = Enum.FillDirection.Horizontal
			rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
			rowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
			rowLayout.Padding = UDim.new(0, 3)
			rowLayout.Parent = row

			for _, member in ipairs(members) do
				renderButton(row, member, FLYOUT_HEIGHT - 18)
			end
		elseif type(definition.section) == "string" then
			continue
		else
			renderButton(page, definition)
		end
	end
end

local headerX = 35

local function iconPath(icon)
	if not icon or icon == "" then
		return nil
	end

	if string.find(icon, "://", 1, true) then
		return icon
	end

	return "builtin://icons/" .. icon
end

local function buildMenuItems(category)
	local items = {}

	for _, definition in ipairs(category.buttons) do
		if definition.type == "separator" then
			table.insert(items, { separator = true })
		elseif definition.type ~= "custom" then
			table.insert(items, {
				label = definition.name,
				icon = iconPath(definition.icon),
				shortcut = definition.shortcut,
				submenu = definition.submenu,
				enabled = definition.enabled,
				callback = safeAction(function()
					fireRoute(definition.route)

					if definition.callback then
						definition.callback()
					end
				end),
			})
		end
	end

	return items
end

local menuDefinitions = {}

for _, category in ipairs(engineCategories) do
	table.insert(menuDefinitions, {
		name = category.name,
		items = function()
			return buildMenuItems(category)
		end,
	})
end

local menuBar
menuBar, menuBarController = UI.menuBar(headerSurface, UDim2.fromOffset(headerX, 3), nil, menuDefinitions, {
	height = baseHeaderHeight() - 6,
	inset = 2,
	radius = buttonRadius() + 2,
	triggerRadius = buttonRadius(),
	color = initialColors.panel,
	borderColor = initialColors.border,
	hoverColor = initialColors.raised,
	textColor = initialColors.text,
	subtextColor = initialColors.subtext,
	menuWidth = 200,
	menuOptions = { animateBlur = false },
})

headerX += menuBarController:GetWidth() + 10

local tabDefinitions = {}

for _, category in ipairs(toolbarCategories) do
	categoryByName[category.name] = category

	table.insert(tabDefinitions, {
		name = category.name,
		text = category.name,
		width = #category.name * 8 + 22,
	})
end

local _
_, toolbarTabs = UI.tabs(nil, nil, nil, {
	tabs = tabDefinitions,
	selectedTab = selectedCategory.name,

	barFrame = headerSurface,
	contentFrame = flyout,
	startX = headerX,

	barHeight = baseHeaderHeight(),
	tabTop = 4,
	tabGap = 2,
	tabPaddingX = 8,
	tabRadius = buttonRadius(),
	tabTextSize = tokens.type.small,
	tabFilletRadius = 8,

	barColor = initialColors.panel,
	contentColor = initialColors.surface,
	activeTabColor = initialColors.surface,
	inactiveTabColor = initialColors.panel,
	tabHoverColor = initialColors.raised,
	tabPressedColor = initialColors.input,
	activeTabTextColor = initialColors.text,
	inactiveTabTextColor = initialColors.subtext,

	onTabChanged = function(tabName)
		selectedCategory = categoryByName[tabName] or selectedCategory

		if not toolbarTabs then
			return
		end

		rebuildFlyout()

		if not expanded then
			setExpanded(true)
		end
	end,

	onTabClicked = function(tabName, wasSelected)
		local now = os.clock()
		local doubleClick = lastTabClick ~= nil and lastTabClick.name == tabName and now - lastTabClick.time < 0.4
		lastTabClick = { name = tabName, time = now }
		if doubleClick then
			lastTabClick = nil
			setExpanded(not expanded)
		elseif wasSelected and not expanded then
			setExpanded(true)
		end
	end,
})

for _, category in ipairs(toolbarCategories) do
	local page = toolbarTabs.pages[category.name]

	local scroller = UI.create("ScrollingFrame", {
		Name = "FlyoutScroll",
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollingEnabled = true,
		ScrollingDirection = Enum.ScrollingDirection.X,
		AutomaticCanvasSize = Enum.AutomaticSize.X,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		ScrollBarThickness = 0,
		ScrollSpeed = 60,
		ClipsDescendants = true,
		Active = true,
		InputSink = true,
	}, page)

	local layout = Instance.new("UIListLayout")
	layout.Name = "FlyoutLayout"
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Left
	layout.Padding = UDim.new(0, 3)
	layout.Parent = scroller

	local padding = Instance.new("UIPadding")
	padding.Name = "FlyoutPadding"
	padding.PaddingLeft = UDim.new(0, 6)
	padding.Parent = scroller

	pageKeep[page] = {
		[scroller] = true,
	}
	pageKeep[scroller] = {
		[layout] = true,
		[padding] = true,
	}
end

local collapseSize = 24

local collapseRecord

do
	local button, _, record = UI.button(
		headerSurface,
		"",
		UDim2.new(1, -(collapseSize + 5), 0, 4),
		UDim2.fromOffset(collapseSize, 24),
		function()
			setExpanded(not expanded)
		end,
		{
			color = initialColors.panel,

			hoverColor = initialColors.raised,

			pressedColor = initialColors.input,

			border = false,

			radius = buttonRadius(),
		}
	)

	collapseButton = button

	collapseRecord = record

	collapseIcon =
		UI.image(button, "builtin://global-icons/chevron-up.svg", UDim2.new(0.5, -5, 0.5, -5), UDim2.fromOffset(10, 10))
end

local function refreshTheme()
	local selectedTheme = StudioThemeService.SelectedTheme

	local themeChanged = selectedTheme ~= lastTheme

	if themeChanged then
		theme = selectedTheme

		lastTheme = selectedTheme
	end

	local colors = palette()

	if collapseRecord then
		collapseRecord.color = colors.panel

		collapseRecord.defaultColor = colors.panel

		collapseRecord.hoverColor = colors.raised

		collapseRecord.defaultHoverColor = colors.raised

		collapseRecord.pressedColor = colors.input

		if UI.isAlive(collapseRecord.gui) then
			collapseRecord.gui.BackgroundColor3 = colors.panel
		end
	end

	if themeChanged then
		rebuildFlyout()
	end

	applyTheme()
	updateTopbarGeometry()
	applyWorkspaceLayout()
end

if type(user) == "table" and type(user.mount) == "function" then
	user.mount(topbar)
elseif type(user) == "function" then
	user(topbar)
end
rebuildFlyout()
setExpanded(true)
applyTheme()
applyBackground()

local backgroundConnection = UI.onThemeChanged(applyBackground)
local flyoutThemeConnection = UI.onThemeChanged(function()
	rebuildFlyout()
end)
topbar.Destroying:Connect(function()
	backgroundConnection:Disconnect()
	flyoutThemeConnection:Disconnect()
end)

renderer.Pool.new("2d", function()
	refreshTheme()
end)

local function getCategory(name)
	for i, category in pairs(toolbarCategories) do
		if category.name == name then
			return i, category
		end
	end
	return 0, false
end

local API

local function refreshCategory(categoryName)
	local category = categoryName and categoryByName[categoryName]

	if selectedCategory and (categoryName == nil or selectedCategory.name == categoryName) then
		rebuildFlyout()
	end
end

local function findButton(category, buttonName)
	if not category or type(category.buttons) ~= "table" then
		return nil, nil
	end

	for i, button in ipairs(category.buttons) do
		if button.name == buttonName then
			return i, button
		end
	end

	return nil, nil
end

local function isValidButton(button)
	return type(button) == "table"
		and (button.type == "separator" or button.type == "custom" or type(button.name) == "string")
end

local function getCategoryInfo(category)
	if not category then
		return nil
	end

	return {
		name = category.name,
		buttonCount = #category.buttons,
		selected = selectedCategory == category,
	}
end

API = {
	AddCategory = function(categoryName, buttons)
		if
			type(categoryName) ~= "string"
			or categoryName == ""
			or type(buttons) ~= "table"
			or categoryByName[categoryName]
		then
			return false
		end

		local category = {
			name = categoryName,
			buttons = buttons,
		}

		table.insert(toolbarCategories, category)
		categoryByName[categoryName] = category

		return true
	end,

	RemoveCategory = function(categoryName)
		local index, category = getCategory(categoryName)

		if not category then
			return false
		end

		if selectedCategory == category then
			selectedCategory = homeCategory
		end

		table.remove(toolbarCategories, index)
		categoryByName[categoryName] = nil

		if toolbarTabs and toolbarTabs.pages[categoryName] then
			local page = toolbarTabs.pages[categoryName]
			pageKeep[page] = nil
			UI.clear(page)
			page:Destroy()
			toolbarTabs.pages[categoryName] = nil
		end

		if selectedCategory then
			rebuildFlyout()
		end

		return true
	end,

	GetCategory = function(categoryName)
		return getCategoryInfo(categoryByName[categoryName])
	end,

	GetCategories = function()
		local result = {}

		for _, category in ipairs(toolbarCategories) do
			table.insert(result, getCategoryInfo(category))
		end

		return result
	end,

	HasCategory = function(categoryName)
		return categoryByName[categoryName] ~= nil
	end,

	SelectCategory = function(categoryName)
		local category = categoryByName[categoryName]

		if not category then
			return false
		end

		if not toolbarTabs.pages[categoryName] then
			return false
		end

		selectedCategory = category
		toolbarTabs.selectTab(categoryName)
		rebuildFlyout()
		setExpanded(true)

		return true
	end,

	GetSelectedCategory = function()
		return selectedCategory and selectedCategory.name or nil
	end,

	AddButton = function(categoryName, definition, index)
		local category = categoryByName[categoryName]

		if not category or not isValidButton(definition) then
			return false
		end

		if definition.type ~= "separator" and definition.type ~= "custom" and findButton(category, definition.name) then
			return false
		end

		if index ~= nil then
			if type(index) ~= "number" then
				return false
			end

			index = math.floor(index)

			if index < 1 or index > #category.buttons + 1 then
				return false
			end

			table.insert(category.buttons, index, definition)
		else
			table.insert(category.buttons, definition)
		end

		refreshCategory(categoryName)
		return true
	end,

	RemoveButton = function(categoryName, buttonName)
		local category = categoryByName[categoryName]
		local index = findButton(category, buttonName)

		if not index then
			return false
		end

		table.remove(category.buttons, index)
		refreshCategory(categoryName)

		return true
	end,

	GetButton = function(categoryName, buttonName)
		local category = categoryByName[categoryName]
		local _, button = findButton(category, buttonName)

		return button
	end,

	GetButtons = function(categoryName)
		local category = categoryByName[categoryName]

		if not category then
			return nil
		end

		local result = {}

		for i, button in ipairs(category.buttons) do
			result[i] = button
		end

		return result
	end,

	UpdateButton = function(categoryName, buttonName, properties)
		local category = categoryByName[categoryName]
		local _, button = findButton(category, buttonName)

		if not button or type(properties) ~= "table" then
			return false
		end

		for key, value in pairs(properties) do
			button[key] = value
		end

		refreshCategory(categoryName)
		return true
	end,

	MoveButton = function(categoryName, buttonName, newIndex)
		local category = categoryByName[categoryName]

		if not category or type(newIndex) ~= "number" then
			return false
		end

		local oldIndex, button = findButton(category, buttonName)

		if not oldIndex then
			return false
		end

		newIndex = math.floor(newIndex)

		if newIndex < 1 or newIndex > #category.buttons then
			return false
		end

		table.remove(category.buttons, oldIndex)
		table.insert(category.buttons, newIndex, button)

		refreshCategory(categoryName)
		return true
	end,

	AddSeparator = function(categoryName, index)
		return API.AddButton(categoryName, {
			type = "separator",
		}, index)
	end,

	SetExpanded = function(value)
		setExpanded(value == true)
	end,

	ToggleExpanded = function()
		setExpanded(not expanded)
	end,

	IsExpanded = function()
		return expanded
	end,

	GetConsumedHeight = function()
		return layoutExtraHeight()
	end,

	GetHeight = function()
		return expandedTopbarHeight()
	end,

	Refresh = function()
		refreshTheme()
		rebuildFlyout()
		applyTheme()
	end,
}

return API
