if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")
local RunService = game:GetService("RunService")
local colors = UI.tokens.color
local NativePlugins = {}
local mounted = {}
local window
local windowRefresh
local windowRefreshConnection
local startupWarningShown = false

local CAPABILITY_LABELS = {
	http = "HTTP requests",
	logging = "Engine logging",
	filesystem = "Private plugin files (read/write/delete)",
	datastore = "Persistent plugin data",
	assets = "Project and loaded-asset reads",
	input = "Input-device state",
	workspace = "Workspace state",
	gui = "Whether a GUI selection exists",
	physics = "Physics raycasts",
	camera = "Camera state (read-only)",
	lighting = "Lighting state (read-only)",
	collection = "Collection-tag queries (read-only)",
	terrain = "Terrain cell, chunk, and mesh statistics (read-only)",
	audio = "Sound playback and loading counts (read-only)",
	instances = "Live instance and registered-class counts (read-only)",
	settings = "Declared extension settings (read-only)",
}

local function executionMode(plugin)
	local mode = string.lower(tostring(plugin.Execution or "worker"))
	if mode == "trusted-in-process" then
		return "Trusted in-process"
	end
	if mode == "worker" then
		return "Isolated worker process"
	end
	return "Unknown (" .. mode .. ")"
end

local function riskText(plugin)
	if string.lower(tostring(plugin.Execution or "worker")) == "trusted-in-process" then
		return "This plugin executes native code inside the Kinemium process. Its declared capabilities are informational only and are NOT an enforced security boundary. It can access resources available to Kinemium, including local files, network APIs, process memory and operating-system facilities, and can crash the editor. Only load code from a publisher you trust."
	end
	return "This plugin runs in a separate worker process. Its Kinemium service requests are brokered and checked against the declared capabilities below. OS-level isolation depends on the platform (Windows provides weaker restrictions than Linux/macOS), so this is not a guarantee that the worker cannot access anything else. Only load code from a publisher you trust."
end

local function query()
	local ok, entries, directory = pcall(function()
		local loader = game:GetService("NativePluginLoader")
		return loader:GetNativePlugins(), loader:GetExtensionDirectory()
	end)
	if not ok then
		return {}, tostring(entries), nil
	end
	if type(entries) ~= "table" or type(directory) ~= "string" then
		return {}, "NativePluginLoader returned an invalid response", nil
	end
	table.sort(entries, function(a, b)
		return tostring(a.Name or a.Id) < tostring(b.Name or b.Id)
	end)
	return entries, nil, directory
end

local function text(parent, caption, position, size, color, fontSize)
	local label = UI.label(parent, caption, position, size, fontSize or UI.tokens.type.small, color or colors.subtext)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextWrapped = true
	return label
end

local function notification(kind, title, message)
	UI.toast("native-plugins", {
		type = kind,
		title = title,
		message = message,
		duration = 7,
	})
end

local function capabilities(plugin, separator)
	local values = {}
	if type(plugin.Capabilities) == "table" then
		for _, value in ipairs(plugin.Capabilities) do
			if type(value) == "string" and value ~= "" then
				table.insert(values, (CAPABILITY_LABELS[value] or value) .. " (" .. value .. ")")
			end
		end
	end
	return #values > 0 and table.concat(values, separator or "\n") or "None declared"
end

local function approval(plugin, refresh)
	if plugin.Loaded or plugin.Enabled == false or tostring(plugin.Warning or "") ~= "" then
		return
	end
	local name = tostring(plugin.Name or plugin.Id)
	local _, _, controller = UI.prompt({
		name = "NativePluginConsent",
		title = "Allow native plugin: " .. name .. "?",
		description = "Review its execution mode and requested engine capabilities before loading.",
		size = UDim2.fromOffset(610, 555),
		destroyOnClose = true,
		modal = true,
		dim = true,
		closeOnBackdrop = false,
		buttonAlignment = "right",
		contentHeight = 375,
		buttons = {
			{ id = "cancel", text = "Keep Disabled", role = "secondary" },
			{
				id = "load",
				text = "Load This Session",
				role = "danger",
				callback = function()
					local ok, loaded, err = pcall(function()
						return game:GetService("NativePluginLoader"):LoadNativePlugin(plugin.Id)
					end)
					if not ok or not loaded then
						notification("error", "Native plugin could not load", tostring(ok and err or loaded))
					else
						notification("success", "Native plugin loaded", name)
					end
					refresh()
				end,
			},
		},
		build = function(content)
			local warning = UI.image(
				content,
				"builtin://global-icons/Warning.svg",
				UDim2.fromOffset(4, 5),
				UDim2.fromOffset(18, 18)
			)
			warning.ImageColor3 = colors.warning
			text(
				content,
				riskText(plugin),
				UDim2.fromOffset(30, 2),
				UDim2.new(1, -38, 0, 126),
				colors.text,
				UI.tokens.type.small
			)
			local publisher = "Publisher: " .. tostring(plugin.Author ~= "" and plugin.Author or "Unknown")
			local library = "Library: " .. tostring(plugin.Library or "Unspecified")
			local mode = "Execution mode: " .. executionMode(plugin)
			local declarations = "Declared capabilities: " .. capabilities(plugin, ", ")
			text(
				content,
				publisher .. "\n" .. library .. "\n" .. mode .. "\n" .. declarations,
				UDim2.fromOffset(6, 132),
				UDim2.new(1, -12, 0, 235),
				colors.subtext,
				UI.tokens.type.small
			)
		end,
	})
	controller:Open()
end

local function unload(plugin, refresh)
	local ok, unloaded, err = pcall(function()
		return game:GetService("NativePluginLoader"):UnloadNativePlugin(plugin.Id)
	end)
	if not ok or not unloaded then
		notification("error", "Could not unload plugin", tostring(ok and err or unloaded))
	else
		notification("success", "Plugin unloaded", tostring(plugin.Name or plugin.Id))
	end
	refresh()
end

local function rebuild(mount)
	if not UI.isAlive(mount.page) then
		return
	end
	local entries, err, extensionDirectory = query()
	local scroll = mount.list
	UI.forgetButtons(scroll)
	UI.clear(scroll)
	scroll.CanvasPosition = Vector2.new(0, 0)
	if err then
		text(
			scroll,
			"Could not query native plugins: " .. err,
			UDim2.fromOffset(12, 8),
			UDim2.new(1, -24, 0, 80),
			colors.error,
			UI.tokens.type.small
		)
		scroll.CanvasSize = UDim2.fromOffset(0, 80)
		mount.status.Text = "Native plugin service unavailable"
		return
	end
	local needle = mount.filter or ""
	if needle ~= "" then
		local filtered = {}
		for _, plugin in ipairs(entries) do
			local fields = {
				tostring(plugin.Name or ""),
				tostring(plugin.Id or ""),
				tostring(plugin.Description or ""),
				tostring(plugin.Author or ""),
				tostring(plugin.Library or ""),
				tostring(plugin.MarketplacePackage or ""),
			}
			if string.find(string.lower(table.concat(fields, " ")), needle, 1, true) then
				table.insert(filtered, plugin)
			end
		end
		entries = filtered
	end

	local pending = 0
	for _, plugin in ipairs(entries) do
		if not plugin.Loaded and plugin.Enabled ~= false and tostring(plugin.Warning or "") == "" then
			pending += 1
		end
	end
	mount.status.Text = string.format(
		"%d native plugin(s) shown, %d awaiting review. No native code is loaded during discovery.\nExtension directory: %s",
		#entries,
		pending,
		tostring(extensionDirectory or "Unavailable")
	)
	if #entries == 0 then
		local emptyMessage = needle ~= "" and "No native plugins match this search."
			or "No native plugins installed. Place an extension ZIP containing extension.json in the extensions directory."
		text(
			scroll,
			emptyMessage,
			UDim2.fromOffset(12, 12),
			UDim2.new(1, -24, 0, 60),
			colors.muted,
			UI.tokens.type.small
		)
		scroll.CanvasSize = UDim2.fromOffset(0, 64)
		return
	end
	local height = 0
	for i, plugin in ipairs(entries) do
		local hasWarning = plugin.Warning ~= ""
		local details = "Mode: " .. executionMode(plugin)
			.. "    Library: " .. tostring(plugin.Library or "Unspecified")
			.. "\nCapabilities: " .. capabilities(plugin, ", ")
		local detailLines = math.max(2, math.min(8, math.ceil(#details / 82)))
		local detailHeight = detailLines * 14
		local warningHeight = hasWarning and 22 or 0
		local rowHeight = 41 + detailHeight + warningHeight + 8
		local card = UI.frame(
			scroll,
			UDim2.fromOffset(1, height + 2),
			UDim2.new(1, -8, 0, rowHeight),
			i % 2 == 0 and colors.rowEven or colors.rowOdd
		)
		card.BackgroundTransparency = 0.12
		local icon = UI.image(
			card,
			"builtin://global-icons/package.svg",
			UDim2.fromOffset(8, 8),
			UDim2.fromOffset(14, 14)
		)
		icon.ImageColor3 = colors.subtext
		local title = tostring(plugin.Name or plugin.Id)
		if tostring(plugin.MarketplacePackage or "") ~= "" then
			title = tostring(plugin.MarketplacePackage) .. "  ·  " .. title
		end
		text(
			card,
			title .. "   v" .. tostring(plugin.Version or "?"),
			UDim2.fromOffset(29, 5),
			UDim2.new(1, -190, 0, 18),
			colors.text,
			UI.tokens.type.small
		)
		local status = plugin.Loaded and "Loaded for this session"
			or (hasWarning and "Unavailable on this platform"
				or (plugin.Enabled == false and "Disabled by manifest" or "Awaiting review"))
		text(
			card,
			status,
			UDim2.fromOffset(29, 24),
			UDim2.new(1, -190, 0, 15),
			plugin.Loaded and colors.success or (hasWarning and colors.error or colors.warning),
			UI.tokens.type.caption
		)
		text(
			card,
			details,
			UDim2.fromOffset(29, 41),
			UDim2.new(1, -190, 0, detailHeight),
			colors.muted,
			UI.tokens.type.caption
		)
		if hasWarning then
			text(
				card,
				plugin.Warning,
				UDim2.fromOffset(29, 43 + detailHeight),
				UDim2.new(1, -38, 0, warningHeight - 4),
				colors.error,
				UI.tokens.type.caption
			)
		end
		if plugin.Loaded then
			UI.button(
				card,
				"Unload",
				UDim2.new(1, -126, 0.5, -12),
				UDim2.fromOffset(116, 24),
				function()
					unload(plugin, mount.refresh)
				end,
				{ icon = "builtin://global-icons/x.svg", iconSize = 14 }
			)
		elseif plugin.Enabled ~= false and not hasWarning then
			UI.button(
				card,
				"Review and Load",
				UDim2.new(1, -158, 0.5, -12),
				UDim2.fromOffset(148, 24),
				function()
					approval(plugin, mount.refresh)
				end,
				{ icon = "builtin://global-icons/Warning.svg", iconSize = 14, textColor = colors.warning }
			)
		end
		height += rowHeight + 4
	end
	scroll.CanvasSize = UDim2.fromOffset(0, height + 4)
end

function NativePlugins.mount(page, options)
	local existing = mounted[page]
	if existing then
		existing.refresh()
		return existing.refresh
	end
	options = options or {}
	local embedded = options.embedded == true
	local inset = UI.metrics.panelInset
	local bannerY = embedded and 6 or 46
	local statusY = embedded and 48 or 90
	local listY = embedded and 92 or 134
	if not embedded then
		text(
			page,
			"Native SDK Plugins",
			UDim2.fromOffset(14, 8),
			UDim2.new(1, -180, 0, 27),
			colors.text,
			UI.tokens.type.title
		)
		UI.button(page, "Refresh", UDim2.new(1, -118, 0, 9), UDim2.fromOffset(104, 25), function()
			local mount = mounted[page]
			if mount then
				mount.refresh()
			end
		end, { icon = "builtin://global-icons/refresh.svg" })
	end
	local banner = UI.image(
		page,
		"builtin://global-icons/Warning.svg",
		UDim2.fromOffset(14, bannerY + 3),
		UDim2.fromOffset(16, 16)
	)
	banner.ImageColor3 = colors.warning
	text(
		page,
		"Native plugins run outside the Luau sandbox. Worker capabilities are brokered; trusted in-process plugins are not sandboxed. Review the execution mode and declared capabilities before loading.",
		UDim2.fromOffset(37, bannerY),
		UDim2.new(1, -49, 0, 38),
		colors.warning,
		UI.tokens.type.small
	)
	local status = text(
		page,
		"Scanning native extensions…",
		UDim2.fromOffset(14, statusY),
		UDim2.new(1, -28, 0, embedded and 38 or 40),
		colors.muted,
		UI.tokens.type.caption
	)
	local scroll = UI.create("ScrollingFrame", {
		Position = UDim2.fromOffset(inset, listY),
		Size = UDim2.new(1, -2 * inset, 1, -listY - inset),
		BackgroundColor3 = colors.panel,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasPosition = Vector2.new(0, 0),
		CanvasSize = UDim2.fromOffset(0, 0),
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = colors.subtext,
		ScrollingEnabled = true,
		ScrollSpeed = 38,
		SmoothScrollingEnabled = true,
		ScrollSmoothness = 18,
		ClipsDescendants = true,
		Active = true,
		InputSink = true,
	}, page)
	local mount = { page = page, list = scroll, status = status, filter = "" }
	mount.refresh = function(filter)
		if filter ~= nil then
			mount.filter = string.lower(tostring(filter))
		end
		rebuild(mount)
	end
	mounted[page] = mount
	page.Destroying:Connect(function()
		mounted[page] = nil
	end)
	mount.refresh()
	return mount.refresh
end


local inlineMounted = {}

local function rebuildInline(mount)
	local parent = mount.page
	if not UI.isAlive(parent) then
		return 0, 0
	end

	local entries, err, extensionDirectory = query()
	local needle = mount.filter or ""
	if not err and needle ~= "" then
		local filtered = {}
		for _, plugin in ipairs(entries) do
			local fields = {
				tostring(plugin.Name or ""),
				tostring(plugin.Id or ""),
				tostring(plugin.Description or ""),
				tostring(plugin.Author or ""),
				tostring(plugin.Library or ""),
				tostring(plugin.MarketplacePackage or ""),
			}
			if string.find(string.lower(table.concat(fields, " ")), needle, 1, true) then
				table.insert(filtered, plugin)
			end
		end
		entries = filtered
	end

	local signatureParts = {
		mount.filter or "",
		err or "",
		extensionDirectory or "",
	}
	for _, plugin in ipairs(entries) do
		table.insert(signatureParts, table.concat({
			tostring(plugin.Id or ""),
			tostring(plugin.Name or ""),
			tostring(plugin.Version or ""),
			tostring(plugin.Loaded),
			tostring(plugin.Enabled),
			tostring(plugin.Warning or ""),
			tostring(plugin.Library or ""),
			tostring(plugin.MarketplacePackage or ""),
			capabilities(plugin),
		}, "\\31"))
	end
	local signature = table.concat(signatureParts, "\\30")
	if signature == mount.signature then
		return mount.lastHeight or 0, #entries
	end
	mount.signature = signature

	UI.forgetButtons(parent)
	UI.clear(parent)

	local y = 0
	local warningIcon = UI.image(
		parent,
		"builtin://global-icons/Warning.svg",
		UDim2.fromOffset(2, 8),
		UDim2.fromOffset(16, 16)
	)
	warningIcon.ImageColor3 = colors.warning
	local warningText = text(
		parent,
		"Native code runs outside the Luau sandbox. Worker service calls are restricted by declared capabilities; trusted in-process plugins are not sandboxed. Review each plugin before loading.",
		UDim2.fromOffset(24, 0),
		UDim2.new(1, -30, 0, 34),
		colors.warning,
		UI.tokens.type.caption
	)
	warningText.TextWrapped = true
	warningText.TextYAlignment = Enum.TextYAlignment.Center
	y = 36

	local summary
	if err then
		summary = "Native plugin service unavailable: " .. tostring(err)
	else
		local pending = 0
		for _, plugin in ipairs(entries) do
			if not plugin.Loaded and plugin.Enabled ~= false and tostring(plugin.Warning or "") == "" then
				pending += 1
			end
		end
		summary = string.format("%d native plugin(s), %d awaiting review", #entries, pending)
	end
	local status = text(
		parent,
		summary,
		UDim2.fromOffset(2, y),
		UDim2.new(1, -4, 0, 17),
		err and colors.error or colors.muted,
		UI.tokens.type.caption
	)
	status.TextTruncate = Enum.TextTruncate.AtEnd
	y += 18

	if not err and type(extensionDirectory) == "string" and extensionDirectory ~= "" then
		local directory = text(
			parent,
			"Extensions: " .. extensionDirectory,
			UDim2.fromOffset(2, y),
			UDim2.new(1, -4, 0, 16),
			colors.muted,
			UI.tokens.type.caption
		)
		directory.TextTruncate = Enum.TextTruncate.AtEnd
		directory.TextWrapped = false
		y += 18
	end

	if err then
		mount.lastHeight = y + 2
		return mount.lastHeight, 0
	end
	if #entries == 0 then
		local empty = UI.card(
			parent,
			UDim2.fromOffset(1, y + 1),
			UDim2.new(1, -8, 0, 30),
			{ color = colors.panel, radius = UI.tokens.radius.xs, border = true, borderColor = colors.border }
		)
		local label = text(
			empty,
			needle ~= "" and "No native plugins match this search." or "No native plugins installed.",
			UDim2.fromOffset(8, 4),
			UDim2.new(1, -16, 0, 22),
			colors.muted,
			UI.tokens.type.caption
		)
		label.TextTruncate = Enum.TextTruncate.AtEnd
		mount.lastHeight = y + 34
		return mount.lastHeight, 0
	end

	for index, plugin in ipairs(entries) do
		local row = UI.frame(
			parent,
			UDim2.fromOffset(1, y),
			UDim2.new(1, -8, 0, 23),
			index % 2 == 0 and colors.rowEven or colors.rowOdd
		)
		row.BackgroundTransparency = 0.12

		local icon = UI.image(
			row,
			"builtin://icons/File.svg",
			UDim2.fromOffset(4, 4),
			UDim2.fromOffset(14, 14)
		)
		icon.ImageColor3 = colors.subtext

		local name = tostring(plugin.Name or plugin.Id)
		if tostring(plugin.MarketplacePackage or "") ~= "" then
			name = tostring(plugin.MarketplacePackage) .. "  ·  " .. name
		end
		local version = tostring(plugin.Version or "?")
		local title = text(
			row,
			name .. "  v" .. version,
			UDim2.fromOffset(24, 0),
			UDim2.new(0.48, -24, 1, 0),
			colors.text,
			UI.tokens.type.caption
		)
		title.TextTruncate = Enum.TextTruncate.AtEnd

		local isUnavailable = tostring(plugin.Warning or "") ~= ""
		local state = plugin.Loaded and "Loaded"
			or (isUnavailable and "Unavailable" or (plugin.Enabled == false and "Disabled" or "Awaiting review"))
		local stateLabel = text(
			row,
			state,
			UDim2.new(0.5, 0, 0, 0),
			UDim2.new(0.22, -4, 1, 0),
			plugin.Loaded and colors.success or (isUnavailable and colors.error or (plugin.Enabled == false and colors.muted or colors.warning)),
			UI.tokens.type.caption
		)
		stateLabel.TextTruncate = Enum.TextTruncate.AtEnd

		if plugin.Loaded then
			UI.button(
				row,
				"Unload",
				UDim2.new(1, -76, 0.5, -10),
				UDim2.fromOffset(70, 20),
				function()
					unload(plugin, mount.refresh)
				end,
				{ icon = "builtin://global-icons/x.svg", iconSize = 12, radius = UI.tokens.radius.xs }
			)
		elseif plugin.Enabled ~= false and not isUnavailable then
			UI.button(
				row,
				"Review and Load",
				UDim2.new(1, -116, 0.5, -10),
				UDim2.fromOffset(110, 20),
				function()
					approval(plugin, mount.refresh)
				end,
				{ icon = "builtin://global-icons/Warning.svg", iconSize = 12, textColor = colors.warning, radius = UI.tokens.radius.xs }
			)
		end
		y += 25
	end

	mount.lastHeight = y + 2
	return mount.lastHeight, #entries
end

function NativePlugins.mountInline(page)
	local existing = inlineMounted[page]
	if existing then
		return existing.refresh
	end
	local mount = { page = page, filter = "" }
	mount.refresh = function(filter)
		if filter ~= nil then
			mount.filter = string.lower(tostring(filter))
		end
		return rebuildInline(mount)
	end
	inlineMounted[page] = mount
	page.Destroying:Connect(function()
		UI.forgetButtons(page)
		inlineMounted[page] = nil
	end)
	mount.refresh()
	return mount.refresh
end

function NativePlugins.openWindow()
	if window and UI.isAlive(window) then
		window.Visible = true
		if windowRefresh then
			windowRefresh()
		end
		return
	end
	local panel, content = UI.window(
		"NativePlugins",
		UDim2.fromScale(0.5, 0.5),
		UDim2.fromOffset(630, 490),
		"Native Plugins",
		{ closable = true }
	)
	local overlay = UI.widgetOverlay()
	overlay.Enabled = true
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Visible = true
	panel.Parent = overlay
	window = panel
	UI.keepBelowRibbon(panel)
	windowRefresh = NativePlugins.mount(content)

	local elapsed = 0
	windowRefreshConnection = RunService.Heartbeat:Connect(function(dt)
		if not UI.isAlive(panel) then
			if windowRefreshConnection then
				windowRefreshConnection:Disconnect()
				windowRefreshConnection = nil
			end
			return
		end
		if not panel.Visible then
			elapsed = 0
			return
		end
		elapsed += dt
		if elapsed >= 2 then
			elapsed = 0
			if windowRefresh then
				windowRefresh()
			end
		end
	end)

	panel.Destroying:Connect(function()
		if windowRefreshConnection then
			windowRefreshConnection:Disconnect()
			windowRefreshConnection = nil
		end
		if window == panel then
			window = nil
			windowRefresh = nil
		end
	end)
end

function NativePlugins.notifyPending(onReview)
	if startupWarningShown then
		return
	end

	startupWarningShown = true
	local plugins, err = query()
	if err then
		return
	end
	local count = 0
	for _, plugin in ipairs(plugins) do
		if plugin.Enabled ~= false and not plugin.Loaded and plugin.Warning == "" then
			count += 1
		end
	end
	if count == 0 then
		return
	end
	local _, _, controller = UI.prompt({
		name = "NativePluginsStartupWarning",
		title = "Native plugins detected",
		description = string.format(
			"%d native plugin(s) were found and left disabled. Unlike Luau scripts, native plugins can access files, the network, operating-system processes and Kinemium memory. Only load plugins you trust.",
			count
		),
		size = UDim2.fromOffset(510, 260),
		modal = true,
		dim = true,
		destroyOnClose = true,
		animate = false,
		buttons = {
			{ id = "later", text = "Keep Disabled", role = "secondary" },
			{
				id = "review",
				text = "Review Plugins",
				role = "primary",
				callback = function(promptController)
					promptController:Close("review")
					local ok, openError = pcall(function()
						if onReview then
							onReview()
						else
							NativePlugins.openWindow()
						end
					end)
					if not ok then
						warn("[NativePlugins] failed to open review window: " .. tostring(openError))
						notification("error", "Could not open native plugin review", tostring(openError))
					end
					return false
				end,
			},
		},
	})
end

return NativePlugins
