local UI = require("@internal/editor_ui")
local NativePlugins = require("@internal/native_plugins")

local Plugins = {}

local colors = UI.tokens.color
local Packages = game:GetService("Packages")
local RunService = game:GetService("RunService")

local window
local search
local scroll
local countLabel
local statusLabel
local luauSection
local luauList
local nativeSection
local nativeRefresh
local refreshConnection
local sourceEntries = {}
local query = ""

local INSET = UI.metrics.panelInset
local ROW_HEIGHT = 46
local SECTION_GAP = UI.tokens.space.lg

local function matches(entry, needle)
	if needle == "" then
		return true
	end

	local values = {
		entry.name,
		entry.namespace,
		entry.version,
		entry.pluginId,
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
		if entry.isPlugin == true and entry.isNativePlugin ~= true then
			local id = tostring(entry.pluginId or (tostring(entry.namespace) .. "/" .. tostring(entry.name)))
			local current = latest[id]
			if current == nil
				or (tonumber(entry.downloadedAt) or 0) > (tonumber(current.downloadedAt) or 0)
				or (
					(tonumber(entry.downloadedAt) or 0) == (tonumber(current.downloadedAt) or 0)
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
	if not ok or type(entries) ~= "table" then
		return false, tostring(entries or "Packages returned an invalid plugin list")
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
		UI.toast("luau-plugin-" .. tostring(entry.pluginId), {
			type = "error",
			title = "Could not update plugin",
			message = tostring(ok and "The package service rejected the change." or changed),
			duration = 7,
		})
		return
	end

	UI.toast("luau-plugin-" .. tostring(entry.pluginId), {
		type = "success",
		title = enabled and "Plugin enabled" or "Plugin disabled",
		message = tostring(entry.name or entry.pluginId),
		duration = 4,
	})
	Plugins.Refresh()
end

local function clearLuauRows()
	UI.forgetButtons(luauList)
	UI.clear(luauList)
end

local function renderLuauPlugins()
	clearLuauRows()

	local entries = filteredLuauPlugins()
	local rowY = 0

	if #entries == 0 then
		local group = UI.card(
			luauList,
			UDim2.fromOffset(1, 2),
			UDim2.new(1, -8, 0, 46),
			{ color = colors.panel, radius = UI.tokens.radius.sm, border = true, borderColor = colors.border, borderTransparency = 0 }
		)
		local icon = UI.image(
			group,
			"builtin://icons/Script.svg",
			UDim2.fromOffset(9, 15),
			UDim2.fromOffset(14, 14)
		)
		icon.ImageColor3 = colors.muted
		local label = UI.label(
			group,
			query == "" and "No Luau plugins installed." or "No Luau plugins match this search.",
			UDim2.fromOffset(31, 10),
			UDim2.new(1, -42, 0, 26),
			UI.tokens.type.small,
			colors.muted
		)
		label.TextWrapped = true
		rowY = 52
	else
		for index, entry in ipairs(entries) do
			local row = UI.frame(
				luauList,
				UDim2.fromOffset(1, rowY),
				UDim2.new(1, -8, 0, ROW_HEIGHT),
				index % 2 == 0 and colors.rowEven or colors.rowOdd
			)
			row.BackgroundTransparency = 0.12

			local icon = UI.image(
				row,
				"builtin://icons/Script.svg",
				UDim2.fromOffset(8, 15),
				UDim2.fromOffset(14, 14)
			)
			icon.ImageColor3 = colors.subtext

			local name = tostring(entry.name or entry.pluginId or "Unknown plugin")
			local namespace = tostring(entry.namespace or "Unknown publisher")
			local version = tostring(entry.version or "?")
			local enabled = entry.enabled ~= false
			local stateText = enabled and (entry.loaded and "Enabled · Running" or "Enabled · Not running") or "Disabled"

			local title = UI.label(
				row,
				name,
				UDim2.fromOffset(29, 4),
				UDim2.new(1, -186, 0, 19),
				UI.tokens.type.small,
				colors.text
			)
			title.TextTruncate = Enum.TextTruncate.AtEnd

			local detail = UI.label(
				row,
				namespace .. "  ·  v" .. version .. "  ·  " .. stateText,
				UDim2.fromOffset(29, 23),
				UDim2.new(1, -186, 0, 17),
				UI.tokens.type.caption,
				enabled and (entry.loaded and colors.success or colors.subtext) or colors.muted
			)
			detail.TextTruncate = Enum.TextTruncate.AtEnd

			UI.button(
				row,
				enabled and "Disable" or "Enable",
				UDim2.new(1, -94, 0.5, -12),
				UDim2.fromOffset(86, 24),
				function()
					setLuauPluginEnabled(entry, not enabled)
				end,
				{
					icon = enabled and "builtin://global-icons/x.svg" or "builtin://global-icons/check.svg",
					iconSize = 13,
					color = colors.panel,
					radius = UI.tokens.radius.sm,
				}
			)
			rowY += ROW_HEIGHT + 2
		end
	end

	luauList.Size = UDim2.new(1, -2 * INSET, 0, math.max(rowY, 1))
	return #entries
end

local function scrollToSection(section)
	if not UI.isAlive(section) or not UI.isAlive(scroll) then
		return
	end
	local offset = section.AbsolutePosition.Y - scroll.AbsolutePosition.Y + scroll.CanvasPosition.Y
	scroll.CanvasPosition = Vector2.new(0, math.max(0, offset - INSET))
end

local function refreshAll()
	if not UI.isAlive(window) then
		return
	end

	local ok, err = loadLuauPlugins()
	local count = renderLuauPlugins()
	if not ok then
		statusLabel.Text = "Luau plugins unavailable: " .. err
	else
		statusLabel.Text = string.format("%d Luau plugin(s)", count)
	end

	if nativeRefresh then
		nativeRefresh(query)
	end
	countLabel.Text = string.format("%d Luau plugin(s)", #sourceEntries)
end

local function createWindow()
	local panel, content = UI.window(
		"PluginsManager",
		UDim2.fromScale(0.5, 0.5),
		UDim2.fromOffset(720, 620),
		"Plugins",
		{ closable = true }
	)
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Parent = UI.widgetOverlay()
	window = panel

	local searchHeight = UI.metrics.inputHeight
	local toolbarHeight = UI.metrics.toolbarButton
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

	local toolbarY = INSET * 2 + searchHeight
	local toolbar = UI.frame(
		content,
		UDim2.fromOffset(INSET, toolbarY),
		UDim2.new(1, -INSET * 2, 0, toolbarHeight),
		colors.panel
	)
	toolbar.BackgroundTransparency = 1

	local refreshButton = UI.iconButton(
		toolbar,
		"builtin://global-icons/refresh.svg",
		UDim2.fromOffset(0, 2),
		UDim2.fromOffset(24, 24),
		refreshAll,
		{ iconSize = 14, color = colors.panel, border = false }
	)
	UI.tooltip(refreshButton, "Refresh plugin list", { placement = "below" })

	countLabel = UI.label(
		toolbar,
		"0 Luau plugin(s)",
		UDim2.new(1, -180, 0, 0),
		UDim2.fromOffset(180, toolbarHeight),
		UI.tokens.type.caption,
		colors.muted
	)
	countLabel.TextXAlignment = Enum.TextXAlignment.Right

	local listY = toolbarY + toolbarHeight + INSET
	scroll = UI.create("ScrollingFrame", {
		Position = UDim2.fromOffset(INSET, listY),
		Size = UDim2.new(1, -INSET * 2, 1, -(listY + 34 + INSET)),
		BackgroundColor3 = colors.panel,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasPosition = Vector2.new(0, 0),
		CanvasSize = UDim2.fromOffset(0, 0),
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

	local y = INSET
	local luauHeader, luauTitle = UI.sectionHeader(
		scroll,
		"Luau Plugins",
		UDim2.fromOffset(1, y),
		UDim2.new(1, -8, 0, UI.metrics.sectionRow),
		{ transparent = true, separator = true }
	)
	luauTitle.TextColor3 = colors.text
	luauSection = luauHeader
	y += UI.metrics.sectionRow + UI.tokens.space.xs

	luauList = UI.frame(
		scroll,
		UDim2.fromOffset(1, y),
		UDim2.new(1, -8, 0, 1),
		colors.panel
	)
	luauList.BackgroundTransparency = 1

	local nativeY = y + 8
	local nativeHeader = UI.sectionHeader(
		scroll,
		"Native Plugins",
		UDim2.fromOffset(1, nativeY),
		UDim2.new(1, -8, 0, UI.metrics.sectionRow),
		{ transparent = true, separator = true }
	)
	nativeSection = UI.frame(
		scroll,
		UDim2.fromOffset(1, nativeY + UI.metrics.sectionRow),
		UDim2.new(1, -8, 0, 410),
		colors.panel
	)
	nativeSection.BackgroundTransparency = 1
	nativeRefresh = NativePlugins.mount(nativeSection, { embedded = true })

	statusLabel = UI.label(
		content,
		"",
		UDim2.new(0, INSET, 1, -(UI.metrics.buttonHeight + INSET)),
		UDim2.new(1, -INSET * 2, 0, UI.metrics.buttonHeight),
		UI.tokens.type.caption,
		colors.muted
	)

	local function updateLayout()
		local count = renderLuauPlugins()
		local luauHeight = luauList.Size.Y.Offset
		local currentNativeY = y + luauHeight + SECTION_GAP
		luauList.Position = UDim2.fromOffset(1, y)
		nativeSection.Position = UDim2.fromOffset(1, currentNativeY + UI.metrics.sectionRow)
		nativeSection.Size = UDim2.new(1, -8, 0, 410)
		nativeHeader.Position = UDim2.fromOffset(1, currentNativeY)
		nativeHeader.Visible = true
		scroll.CanvasSize = UDim2.fromOffset(0, currentNativeY + UI.metrics.sectionRow + 410 + INSET)
		countLabel.Text = string.format("%d Luau plugin(s)", #sourceEntries)
		return count
	end

	local pendingQuery = query
	local searchDeadline = -1
	search:GetPropertyChangedSignal("Text"):Connect(function()
		pendingQuery = string.lower(search.Text or "")
		searchDeadline = os.clock() + 0.12
	end)
	refreshConnection = RunService.Heartbeat:Connect(function()
		if searchDeadline < 0 or os.clock() < searchDeadline then
			return
		end
		searchDeadline = -1
		query = pendingQuery
		updateLayout()
		if nativeRefresh then
			nativeRefresh(query)
		end
	end)

	refreshAll = function()
		local ok, err = loadLuauPlugins()
		updateLayout()
		if not ok then
			statusLabel.Text = "Luau plugin list unavailable: " .. err
		else
			statusLabel.Text = string.format("%d Luau plugin(s) installed", #sourceEntries)
		end
		if nativeRefresh then
			nativeRefresh(query)
		end
	end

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
		luauList = nil
		nativeSection = nil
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
	if not UI.isAlive(window) then
		return
	end
	refreshAll()
end

function Plugins.NotifyPending()
	NativePlugins.notifyPending(function()
		Plugins.openWindow("native")
	end)
end

return Plugins
