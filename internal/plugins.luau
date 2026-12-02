local UI = require("@internal/editor_ui")
local NativePlugins = require("@internal/native_plugins")

local Plugins = {}

local colors = UI.tokens.color
local tokens = UI.tokens
local Packages = game:GetService("Packages")
local RunService = game:GetService("RunService")

local INSET = UI.metrics.panelInset
local ROW_HEIGHT = UI.metrics.propertyRow
local SEARCH_DELAY = 0.12

local window
local search
local scroll
local countLabel
local statusLabel
local luauSection
local luauList
local nativeSection
local nativeSectionHeader
local nativeRefresh
local refreshConnection
local refreshAll
local sourceEntries = {}
local query = ""

local function tagExists(tags, expected)
	if type(tags) ~= "table" then
		return false
	end
	for _, tag in ipairs(tags) do
		if type(tag) == "string" and string.lower(tag) == expected then
			return true
		end
	end
	return false
end

local function packageFields(entry)
	local packageData = type(entry.packageData) == "table" and entry.packageData or {}
	local package = type(packageData.package) == "table" and packageData.package or {}
	local version = type(packageData.version) == "table" and packageData.version or {}
	local manifest = type(version.manifest) == "table" and version.manifest or {}
	return package, version, manifest
end

local function isNativePlugin(entry)
	if entry.isNativePlugin == true then
		return true
	end
	local package, _, manifest = packageFields(entry)
	local types = {
		entry.itemType,
		entry.type,
		package.itemType,
		package.type,
		manifest.type,
	}
	for _, value in ipairs(types) do
		if type(value) == "string" then
			local kind = string.lower(value):gsub("_", "-")
			if kind == "native-plugin" or kind == "native-extension" or kind == "native" then
				return true
			end
		end
	end
	return entry.native == true
		or package.native == true
		or tagExists(entry.tags, "native-plugin")
		or tagExists(entry.tags, "native-extension")
		or tagExists(package.tags, "native-plugin")
		or tagExists(package.tags, "native-extension")
		or tagExists(manifest.tags, "native-plugin")
		or tagExists(manifest.tags, "native-extension")
end

local function isLuauPlugin(entry)
	if isNativePlugin(entry) then
		return false
	end
	if entry.isPlugin == true then
		return true
	end
	local package, _, manifest = packageFields(entry)
	local types = {
		entry.itemType,
		entry.type,
		package.itemType,
		package.type,
		manifest.type,
	}
	for _, value in ipairs(types) do
		if type(value) == "string" and string.lower(value) == "plugin" then
			return true
		end
	end
	return tagExists(entry.tags, "plugin")
		or tagExists(package.tags, "plugin")
		or tagExists(manifest.tags, "plugin")
end

local function matches(entry, needle)
	if needle == "" then
		return true
	end
	local package, _, manifest = packageFields(entry)
	local values = {
		entry.name,
		entry.namespace,
		entry.version,
		entry.pluginId,
		package.description,
		manifest.entrypoint,
	}
	for _, value in ipairs(values) do
		if type(value) == "string" and string.find(string.lower(value), needle, 1, true) then
			return true
		end
	end
	return false
end

local function latestLuauPlugins(entries)
	local latest = {}
	for _, entry in ipairs(entries) do
		if type(entry) == "table" and isLuauPlugin(entry) then
			local id = tostring(entry.pluginId or (tostring(entry.namespace) .. "/" .. tostring(entry.name)))
			local current = latest[id]
			local downloadedAt = tonumber(entry.downloadedAt) or 0
			local previousAt = current and (tonumber(current.downloadedAt) or 0) or -1
			if current == nil
				or downloadedAt > previousAt
				or (
					downloadedAt == previousAt
					and tostring(entry.version or "") > tostring(current.version or "")
				)
			then
				latest[id] = entry
			end
		end
	end

	local result = {}
	for _, entry in pairs(latest) do
		table.insert(result, entry)
	end
	table.sort(result, function(a, b)
		local aName = tostring(a.name or a.pluginId or "")
		local bName = tostring(b.name or b.pluginId or "")
		return string.lower(aName) < string.lower(bName)
	end)
	return result
end

local function loadLuauPlugins()
	local ok, entries = pcall(function()
		return Packages:ListDownloadedPackages()
	end)
	if not ok then
		return false, tostring(entries)
	end
	if type(entries) ~= "table" then
		return false, "Packages returned an invalid plugin list."
	end
	sourceEntries = latestLuauPlugins(entries)
	return true
end

local function filteredLuauPlugins()
	local result = {}
	for _, entry in ipairs(sourceEntries) do
		if matches(entry, query) then
			table.insert(result, entry)
		end
	end
	return result
end

local function toast(kind, title, message)
	UI.toast(title, {
		type = kind,
		title = title,
		message = message,
		duration = 5,
	})
end

local function setLuauPluginEnabled(entry, enabled)
	local ok, changed = pcall(function()
		return Packages:SetPluginEnabled(
			tostring(entry.namespace or ""),
			tostring(entry.name or ""),
			tostring(entry.version or ""),
			enabled
		)
	end)
	if not ok or changed ~= true then
		toast("error", "Could not update plugin", tostring(ok and "The package service rejected the change." or changed))
		return
	end
	toast("success", enabled and "Plugin enabled" or "Plugin disabled", tostring(entry.name or entry.pluginId))
	Plugins.Refresh()
end

local function clearLuauRows()
	UI.forgetButtons(luauList)
	UI.clear(luauList)
end

local function renderLuauPlugins()
	clearLuauRows()

	local entries = filteredLuauPlugins()
	local y = 0

	if #entries == 0 then
		local empty = UI.card(
			luauList,
			UDim2.fromOffset(1, 1),
			UDim2.new(1, -8, 0, 28),
			{ color = colors.panel, radius = tokens.radius.xs, border = true, borderColor = colors.border }
		)
		local label = UI.label(
			empty,
			query == "" and "No Luau plugins installed." or "No Luau plugins match this search.",
			UDim2.fromOffset(8, 3),
			UDim2.new(1, -16, 0, 22),
			tokens.type.caption,
			colors.muted
		)
		label.TextTruncate = Enum.TextTruncate.AtEnd
		y = 32
	else
		for index, entry in ipairs(entries) do
			local row = UI.frame(
				luauList,
				UDim2.fromOffset(1, y),
				UDim2.new(1, -8, 0, ROW_HEIGHT),
				index % 2 == 0 and colors.rowEven or colors.rowOdd
			)
			row.BackgroundTransparency = 0.12

			local icon = UI.image(
				row,
				"builtin://icons/Script.svg",
				UDim2.fromOffset(4, 4),
				UDim2.fromOffset(14, 14)
			)
			icon.ImageColor3 = colors.subtext

			local name = tostring(entry.name or entry.pluginId or "Unknown plugin")
			local namespace = tostring(entry.namespace or "Unknown publisher")
			local version = tostring(entry.version or "?")
			local enabled = entry.enabled ~= false
			local state = enabled and (entry.loaded and "Running" or "Enabled, not running") or "Disabled"

			local title = UI.label(
				row,
				name,
				UDim2.fromOffset(24, 0),
				UDim2.new(0.36, -24, 1, 0),
				tokens.type.caption,
				colors.text
			)
			title.TextTruncate = Enum.TextTruncate.AtEnd

			local detail = UI.label(
				row,
				namespace .. "  /  " .. version .. "  /  " .. state,
				UDim2.new(0.38, 0, 0, 0),
				UDim2.new(0.43, -4, 1, 0),
				tokens.type.caption,
				enabled and (entry.loaded and colors.success or colors.subtext) or colors.muted
			)
			detail.TextTruncate = Enum.TextTruncate.AtEnd

			UI.button(
				row,
				enabled and "Disable" or "Enable",
				UDim2.new(1, -76, 0.5, -10),
				UDim2.fromOffset(70, 20),
				function()
					setLuauPluginEnabled(entry, not enabled)
				end,
				{
					icon = enabled and "builtin://global-icons/x.svg" or "builtin://global-icons/check.svg",
					iconSize = 12,
					radius = tokens.radius.xs,
				}
			)
			y += ROW_HEIGHT + 1
		end
	end

	luauList.Size = UDim2.new(1, -2 * INSET, 0, math.max(y, 1))
	return #entries, y
end

local function scrollToSection(section)
	if not UI.isAlive(section) or not UI.isAlive(scroll) then
		return
	end
	local offset = section.AbsolutePosition.Y - scroll.AbsolutePosition.Y + scroll.CanvasPosition.Y
	scroll.CanvasPosition = Vector2.new(0, math.max(0, offset - INSET))
end

local function updateLayout()
	local luauCount, luauHeight = renderLuauPlugins()
	local y = INSET + tokens.space.xs + UI.metrics.sectionRow + luauHeight + tokens.space.md

	nativeSectionHeader.Position = UDim2.fromOffset(1, y)
	nativeSection.Position = UDim2.fromOffset(1, y + UI.metrics.sectionRow)
	local nativeHeight, nativeCount = nativeRefresh(query)
	nativeHeight = math.max(1, tonumber(nativeHeight) or 1)
	nativeSection.Size = UDim2.new(1, -2 * INSET, 0, nativeHeight)
	scroll.CanvasSize = UDim2.new(1, 0, 0, y + UI.metrics.sectionRow + nativeHeight + INSET)

	countLabel.Text = string.format("%d Luau / %d native", luauCount, tonumber(nativeCount) or 0)
	return luauCount, nativeCount
end

refreshAll = function()
	if not UI.isAlive(window) then
		return
	end
	local ok, err = loadLuauPlugins()
	updateLayout()
	if not ok then
		statusLabel.Text = "Luau plugin inventory unavailable: " .. tostring(err)
	else
		statusLabel.Text = "Luau changes apply immediately. Native plugins always require review."
	end
end

local function createWindow()
	local panel, content = UI.window(
		"PluginsManager",
		UDim2.fromScale(0.5, 0.5),
		UDim2.fromOffset(680, 500),
		"Plugins",
		{ closable = true }
	)
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Parent = UI.widgetOverlay()
	window = panel

	local searchHeight = UI.metrics.inputHeight
	search = UI.input(
		content,
		"Search installed plugins...",
		UDim2.fromOffset(INSET, INSET),
		UDim2.new(1, -INSET * 2, 0, searchHeight),
		{
			focusColor = colors.focus,
			caretColor = colors.accent,
			selectionColor = colors.selection,
		}
	)

	local toolbarY = INSET + searchHeight + tokens.space.xs
	local toolbar = UI.frame(
		content,
		UDim2.fromOffset(INSET, toolbarY),
		UDim2.new(1, -INSET * 2, 0, UI.metrics.toolbarButton),
		colors.panel
	)
	toolbar.BackgroundTransparency = 1

	local refreshButton = UI.iconButton(
		toolbar,
		"builtin://global-icons/refresh.svg",
		UDim2.fromOffset(0, 3),
		UDim2.fromOffset(24, 24),
		function()
			refreshAll()
		end,
		{ iconSize = 14, color = colors.panel, border = false }
	)
	UI.tooltip(refreshButton, "Refresh plugins", { placement = "below" })

	countLabel = UI.label(
		toolbar,
		"0 Luau / 0 native",
		UDim2.new(1, -180, 0, 0),
		UDim2.fromOffset(180, UI.metrics.toolbarButton),
		tokens.type.caption,
		colors.muted
	)
	countLabel.TextXAlignment = Enum.TextXAlignment.Right

	local listY = toolbarY + UI.metrics.toolbarButton + tokens.space.xs
	local footerHeight = UI.metrics.buttonHeight
	scroll = UI.create("ScrollingFrame", {
		Position = UDim2.fromOffset(INSET, listY),
		Size = UDim2.new(1, -INSET * 2, 1, -(listY + footerHeight + INSET)),
		BackgroundColor3 = colors.panel,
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

	local luauHeader, luauTitle = UI.sectionHeader(
		scroll,
		"Luau Plugins",
		UDim2.fromOffset(1, INSET),
		UDim2.new(1, -8, 0, UI.metrics.sectionRow),
		{ transparent = true, separator = true }
	)
	luauTitle.TextColor3 = colors.text
	luauSection = luauHeader

	luauList = UI.frame(
		scroll,
		UDim2.fromOffset(1, INSET + UI.metrics.sectionRow + tokens.space.xs),
		UDim2.new(1, -2 * INSET, 0, 1),
		colors.panel
	)
	luauList.BackgroundTransparency = 1

	local nativeY = INSET + UI.metrics.sectionRow + tokens.space.xs
	local nativeHeader, nativeTitle = UI.sectionHeader(
		scroll,
		"Native Plugins",
		UDim2.fromOffset(1, nativeY),
		UDim2.new(1, -8, 0, UI.metrics.sectionRow),
		{ transparent = true, separator = true }
	)
	nativeTitle.TextColor3 = colors.text
	nativeSectionHeader = nativeHeader

	nativeSection = UI.frame(
		scroll,
		UDim2.fromOffset(1, nativeY + UI.metrics.sectionRow),
		UDim2.new(1, -2 * INSET, 0, 1),
		colors.panel
	)
	nativeSection.BackgroundTransparency = 1
	nativeRefresh = NativePlugins.mountInline(nativeSection)

	statusLabel = UI.label(
		content,
		"",
		UDim2.new(0, INSET, 1, -(footerHeight + INSET)),
		UDim2.new(1, -INSET * 2, 0, footerHeight),
		tokens.type.caption,
		colors.muted
	)
	statusLabel.TextTruncate = Enum.TextTruncate.AtEnd

	local pendingQuery = ""
	local countdown = -1
	search:GetPropertyChangedSignal("Text"):Connect(function()
		pendingQuery = string.lower(search.Text or "")
		countdown = SEARCH_DELAY
	end)

	refreshConnection = RunService.Heartbeat:Connect(function(dt)
		if countdown < 0 then
			return
		end
		countdown -= dt
		if countdown < 0 then
			query = pendingQuery
			updateLayout()
		end
	end)

	refreshAll()
	panel.Destroying:Connect(function()
		if refreshConnection then
			refreshConnection:Disconnect()
			refreshConnection = nil
		end
		UI.forgetButtons(content)
		if nativeSection then
			UI.forgetButtons(nativeSection)
		end
		window = nil
		search = nil
		scroll = nil
		countLabel = nil
		statusLabel = nil
		luauSection = nil
		luauList = nil
		nativeSection = nil
		nativeSectionHeader = nil
		nativeRefresh = nil
	end)
end

function Plugins.openWindow(section)
	if not UI.isAlive(window) then
		createWindow()
	else
		window.Visible = true
		refreshAll()
	end

	task.defer(function()
		if not UI.isAlive(window) then
			return
		end
		if section == "native" then
			scrollToSection(nativeSection)
		elseif section == "luau" then
			scrollToSection(luauSection)
		end
	end)
end

function Plugins.Refresh()
	if UI.isAlive(window) then
		refreshAll()
	end
end

function Plugins.NotifyPending()
	NativePlugins.notifyPending(function()
		Plugins.openWindow("native")
	end)
end

return Plugins
