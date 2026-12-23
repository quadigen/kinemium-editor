local UI = require("@internal/editor_ui")
local Project = game:GetService("Project")
local Loader = game:GetService("NativePluginLoader")
local colors = UI.tokens.color
local tokens = UI.tokens

local Packages = game:GetService("Packages")
local HttpService = game:GetService("HttpService")
local DialogService = game:GetService("DialogService")
local Filesystem = require("@internal/filesystem_async")

local GameSettings = {}
local activeWindow
local activeRefresh
local currentTab = "General"
local marketplaceCache = {}
local marketplacePending = {}
local marketplaceAttempted = {}

local function firstValue(...)
	for index = 1, select("#", ...) do
		local value = select(index, ...)
		if value ~= nil and value ~= "" then
			return value
		end
	end
	return nil
end

local function marketplaceDetails(plugin)
	local reference = tostring(plugin.MarketplacePackage or "")
	local namespace, name = string.match(reference, "^([^/]+)/([^@]+)@")
	if not namespace or not name then
		return
	end
	local cached = marketplaceCache[namespace .. "/" .. name]
	if cached then
		plugin.MarketplaceDetails = cached
		return
	end
	local key = namespace .. "/" .. name
	if marketplacePending[key] or marketplaceAttempted[key] then
		return
	end
	marketplacePending[key] = true
	task.spawn(function()
		local ok, success, data = pcall(function()
			return Packages:GetMarketplacePackage(namespace, name)
		end)
		marketplacePending[key] = nil
		marketplaceAttempted[key] = true
		if not ok or success ~= true or type(data) ~= "table" then
			return
		end
		local package = type(data.package) == "table" and data.package
			or (type(data.Package) == "table" and data.Package or data)
		local manifest = type(package.manifest) == "table" and package.manifest
			or (type(package.Manifest) == "table" and package.Manifest or {})
		local assets = type(package.assets) == "table" and package.assets
			or (type(package.Assets) == "table" and package.Assets or {})
		local details = {
			Name = firstValue(package.name, package.Name, manifest.name, manifest.Name),
			Description = firstValue(
				package.description,
				package.Description,
				manifest.description,
				manifest.Description
			),
			Author = firstValue(package.author, package.Author, package.publisher, package.Publisher, namespace),
			Icon = firstValue(
				assets.iconUrl,
				assets.IconUrl,
				assets.icon_url,
				package.iconUrl,
				package.icon_url,
				package.icon,
				manifest.icon,
				manifest.Icon
			),
			Thumbnail = firstValue(
				assets.thumbnailUrl,
				assets.ThumbnailUrl,
				assets.thumbnail_url,
				package.thumbnailUrl,
				package.thumbnail_url,
				package.thumbnail
			),
		}
		marketplaceCache[key] = details
		if activeRefresh and UI.isAlive(activeWindow) then
			activeRefresh()
		end
	end)
end

local function loadMarketplaceIcon(image, url)
	if type(url) ~= "string" or url == "" or not string.match(url, "^https?://") then
		return
	end
	pcall(function()
		HttpService:GetImageBytesAsync(url, {}, function(ok, bytes)
			if ok and bytes and UI.isAlive(image) then
				image.Image = bytes
			end
		end)
	end)
end

local CAPABILITY_LABELS = {
	http = "HTTP requests",
	logging = "Engine logging",
	filesystem = "Private plugin files",
	datastore = "Persistent plugin data",
	assets = "Project asset reads",
	input = "Input state",
	workspace = "Workspace state",
	gui = "GUI selection",
	physics = "Physics raycasts",
	camera = "Camera state",
	lighting = "Lighting state",
	collection = "Collection queries",
	terrain = "Terrain statistics",
	audio = "Audio statistics",
	instances = "Instance/class counts",
}

local function capabilities(plugin)
	local labels = {}
	for _, capability in ipairs(plugin.Capabilities or {}) do
		table.insert(labels, (CAPABILITY_LABELS[capability] or capability) .. " (" .. capability .. ")")
	end
	return #labels > 0 and table.concat(labels, ", ") or "No capabilities declared"
end

local function notify(kind, title, message)
	UI.toast("game-settings-native-extensions", {
		type = kind,
		title = title,
		message = message,
		duration = 6,
	})
end

local function executionRisk(plugin)
	if tostring(plugin.Execution) == "trusted-in-process" then
		return "Trusted in-process native code runs with Kinemium's process permissions. It can access local files, network APIs, process memory and operating-system facilities, and can crash the editor. Manifest capabilities do not sandbox it."
	end
	return "Worker extensions run in a separate process and Kinemium service requests are checked against declared capabilities. OS-level isolation varies by platform; Windows restrictions are weaker than Linux/macOS."
end

local function loadInventory()
	local ok, project, entries = pcall(function()
		return Project:GetActiveProject(), Loader:GetNativePlugins()
	end)
	if not ok then
		return nil, {}, tostring(project)
	end
	if type(project) ~= "table" or type(project.Path) ~= "string" or project.Path == "" then
		return nil, {}, "Open a project before configuring its extensions."
	end
	if type(entries) ~= "table" then
		return project, {}, "NativePluginLoader returned an invalid extension list."
	end
	table.sort(entries, function(a, b)
		return string.lower(tostring(a.Name or a.Id)) < string.lower(tostring(b.Name or b.Id))
	end)
	for _, extension in ipairs(entries) do
		marketplaceDetails(extension)
	end
	return project, entries, nil
end

local function showApproval(plugin, projectName, onApproved)
	local _, _, controller = UI.prompt({
		name = "ProjectNativeExtensionConsent",
		title = "Add native extension to project?",
		description = string.format(
			"%s will be enabled in %s. Native code executes outside the Luau sandbox. Review the publisher, execution mode and requested capabilities before continuing.",
			tostring(plugin.Name or plugin.Id),
			projectName
		),
		size = UDim2.fromOffset(590, 430),
		destroyOnClose = true,
		modal = true,
		dim = true,
		closeOnBackdrop = false,
		buttonAlignment = "right",
		contentHeight = 255,
		buttons = {
			{ id = "cancel", text = "Cancel", role = "secondary" },
			{
				id = "enable",
				text = "Always Load in This Project",
				role = "danger",
				callback = function(promptController)
					promptController:Close("enable")
					onApproved()
					return false
				end,
			},
		},
		build = function(parent)
			local warning =
				UI.image(parent, "builtin://global-icons/Warning.svg", UDim2.fromOffset(4, 5), UDim2.fromOffset(18, 18))
			warning.ImageColor3 = colors.warning
			local detail = string.format(
				"Publisher: %s\nVersion: %s\nExecution: %s\nCapabilities: %s\n\n%s",
				tostring(plugin.Author ~= "" and plugin.Author or "Unknown"),
				tostring(plugin.Version or "?"),
				tostring(plugin.Execution or "worker"),
				capabilities(plugin),
				executionRisk(plugin)
			)
			local label = UI.label(
				parent,
				detail,
				UDim2.fromOffset(30, 2),
				UDim2.new(1, -38, 0, 235),
				tokens.type.small,
				colors.text
			)
			label.TextWrapped = true
			label.TextYAlignment = Enum.TextYAlignment.Top
		end,
	})
	controller:Open()
end

local function setProjectEnabled(plugin, enabled, projectName, refresh)
	local function apply()
		task.spawn(function()
			local ok, changed, message = pcall(function()
				return Loader:SetProjectPluginEnabled(plugin.Id, enabled)
			end)
			if not ok or changed ~= true then
				notify("error", "Could not update project extensions", tostring(ok and message or changed))
			else
				notify(
					"success",
					enabled and "Extension added to project" or "Extension removed from project",
					tostring(plugin.Name or plugin.Id)
				)
			end
			refresh()
		end)
	end

	if enabled then
		showApproval(plugin, projectName, apply)
	else
		apply()
	end
end

local function text(parent, value, position, size, fontSize, color)
	local label = UI.label(parent, value, position, size, fontSize or tokens.type.small, color or colors.subtext)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextWrapped = true
	return label
end

local function makeExtensionCard(parent, plugin, index, projectName, refresh, y)
	local warning = tostring(plugin.Warning or "")
	local height = 128
	local card = UI.card(parent, UDim2.fromOffset(1, y), UDim2.new(1, -10, 0, height), {
		color = index % 2 == 0 and colors.surface or colors.panel,
		radius = tokens.radius.md,
		border = true,
		borderColor = colors.border,
		borderTransparency = 0.65,
	})

	local shadow = Instance.new("UIShadow")
	shadow.Name = "Shadow"
	shadow.Transparency = 0.8
	shadow.BlurRadius = UDim.new(0, 0.8)
	shadow.Parent = card

	card.ClipsDescendants = true

	local marketplaceInfo = plugin.MarketplaceDetails
	local marketplaceIcon = marketplaceInfo and marketplaceInfo.Icon or ""
	local iconSource = tostring(marketplaceIcon ~= "" and marketplaceIcon or plugin.Icon or "")
	if iconSource == "" or string.match(iconSource, "^https?://") then
		iconSource = "builtin://global-icons/package.svg"
	end
	local icon = UI.image(card, iconSource, UDim2.fromOffset(12, 13), UDim2.fromOffset(36, 36))
	icon.ScaleType = Enum.ScaleType.Fit
	loadMarketplaceIcon(icon, marketplaceIcon ~= "" and marketplaceIcon or plugin.Icon)

	local extensionName = marketplaceInfo and marketplaceInfo.Name or plugin.Name or plugin.Id
	local title = text(
		card,
		tostring(extensionName) .. "  ·  v" .. tostring(plugin.Version or "?"),
		UDim2.fromOffset(60, 10),
		UDim2.new(1, -160, 0, 22),
		tokens.type.body,
		colors.text
	)
	title.TextTruncate = Enum.TextTruncate.AtEnd

	local publisher = tostring(
		marketplaceInfo and marketplaceInfo.Author or (plugin.Author ~= "" and plugin.Author or "Unknown publisher")
	)
	local marketplace = tostring(plugin.MarketplacePackage or "")
	if marketplace ~= "" then
		publisher ..= "  ·  Marketplace"
	end
	text(card, publisher, UDim2.fromOffset(60, 33), UDim2.new(1, -160, 0, 16), tokens.type.caption, colors.muted)

	local description =
		tostring(marketplaceInfo and marketplaceInfo.Description or plugin.Description or "No description provided.")
	local details = description
		.. "\nExecution: "
		.. tostring(plugin.Execution or "worker")
		.. "  ·  "
		.. capabilities(plugin)
	local detail = text(
		card,
		details,
		UDim2.fromOffset(12, 58),
		UDim2.new(1, -24, 0, 42),
		tokens.type.caption,
		warning ~= "" and colors.error or colors.subtext
	)
	detail.TextYAlignment = Enum.TextYAlignment.Top

	if warning ~= "" then
		text(card, warning, UDim2.fromOffset(12, 101), UDim2.new(1, -24, 0, 20), tokens.type.caption, colors.error)
	end

	local toggle = UI.switch(card, UDim2.new(1, -60, 0, 17), plugin.ProjectEnabled == true, function(enabled)
		if warning ~= "" then
			refresh()
			return
		end
		setProjectEnabled(plugin, enabled, projectName, refresh)
	end, {
		width = 38,
		height = 20,
		accessibleLabel = "Load " .. tostring(plugin.Name or plugin.Id) .. " in this project",
		enabledColor = colors.accent,
		disabledColor = colors.input,
	})
	if warning ~= "" then
		pcall(function()
			toggle.Active = false
		end)
	end
end

local function renderExtensions(parent, project, plugins, errorMessage, refresh)
	UI.forgetButtons(parent)
	UI.clear(parent)
	if errorMessage then
		text(parent, errorMessage, UDim2.fromOffset(8, 8), UDim2.new(1, -16, 0, 56), tokens.type.small, colors.error)
		return
	end

	text(
		parent,
		"Installed extensions are shared in your user library, but they are only loaded in projects where this switch is enabled. The selected extensions are saved in this project's .kinemium settings.",
		UDim2.fromOffset(8, 8),
		UDim2.new(1, -16, 0, 56),
		tokens.type.small,
		colors.muted
	)

	if #plugins == 0 then
		text(
			parent,
			"No native extensions are installed yet. Install a native extension from Marketplace, then return here to enable it for this project.",
			UDim2.fromOffset(8, 76),
			UDim2.new(1, -16, 0, 60),
			tokens.type.small,
			colors.subtext
		)
		return
	end

	local y = 72
	for index, plugin in ipairs(plugins) do
		makeExtensionCard(parent, plugin, index, tostring(project.Name or "this project"), refresh, y)
		y += 134
	end
	parent.CanvasSize = UDim2.fromOffset(0, y + 8)
end

local function renderGeneral(parent, project)
	UI.forgetButtons(parent)
	UI.clear(parent)

	local ok, settings = pcall(function()
		return Project:GetGameSettings()
	end)
	if not ok or type(settings) ~= "table" then
		text(
			parent,
			"Could not load game settings: " .. tostring(settings),
			UDim2.fromOffset(8, 8),
			UDim2.new(1, -16, 0, 48),
			tokens.type.small,
			colors.error
		)
		return
	end

	text(parent, "Game Details", UDim2.fromOffset(8, 8), UDim2.new(1, -16, 0, 28), tokens.type.title, colors.text)
	text(
		parent,
		"These details describe the game itself, not the project folder. They are saved inside the project and follow it when shared.",
		UDim2.fromOffset(8, 40),
		UDim2.new(1, -16, 0, 42),
		tokens.type.small,
		colors.muted
	)

	local draft = {
		Name = tostring(settings.Name or project.Name or "Untitled Game"),
		Version = tostring(settings.Version or "1.0.0"),
		Icon = tostring(settings.Icon or ""),
		VSync = settings.VSync ~= false,
		MaxFPS = tonumber(settings.MaxFPS) or 0,
		Backend = tostring(settings.Backend or "Vulkan"),
		Potato = settings.Potato == true,
		PresentMode = tostring(settings.PresentMode or "Default"),
		SwapchainImages = tonumber(settings.SwapchainImages) or 0,
		QualityPreset = tostring(settings.QualityPreset or "Default"),
		RenderScale = tonumber(settings.RenderScale) or 0,
		DynamicResolution = tostring(settings.DynamicResolution or "Default"),
		AAMode = tostring(settings.AAMode or "Default"),
		ShadowQuality = tostring(settings.ShadowQuality or "Default"),
		Bloom = tostring(settings.Bloom or "Default"),
		AmbientOcclusion = tostring(settings.AmbientOcclusion or "Default"),
		ScreenReflections = tostring(settings.ScreenReflections or "Default"),
		Fullscreen = settings.Fullscreen == true,
		Borderless = settings.Borderless == true,
		LockWindowSize = settings.LockWindowSize == true,
		WindowWidth = tonumber(settings.WindowWidth) or 0,
		WindowHeight = tonumber(settings.WindowHeight) or 0,
		UIScale = tonumber(settings.UIScale) or 0,
		CrashReporting = settings.CrashReporting ~= false,
		AudioVolume = tonumber(settings.AudioVolume) or 100,
		AudioMuted = settings.AudioMuted == true,
		PhysicsSubsteps = tonumber(settings.PhysicsSubsteps) or 0,
		PhysicsMaxDt = tonumber(settings.PhysicsMaxDt) or 0,
		StartScene = "main",
	}
	local function maxFPSLabel(value)
		if value == 0 then
			return "Unlimited"
		end
		return tostring(value) .. " FPS"
	end
	draft.VSyncLabel = draft.VSync and "On" or "Off"
	draft.PotatoLabel = draft.Potato and "On" or "Off"
	draft.MaxFPSLabel = maxFPSLabel(draft.MaxFPS)
	local function swapchainImagesLabel(value)
		if value == 0 then
			return "Auto"
		end
		return tostring(value) .. " Images"
	end
	draft.SwapchainImagesLabel = swapchainImagesLabel(draft.SwapchainImages)
	local appliedStartScene = "main"
	local sceneItems = { { value = "main", label = "Main" } }
	local scenesOk, sceneService = pcall(function()
		return game:GetService("SceneService")
	end)
	if scenesOk and sceneService then
		local listed, scenes = pcall(function()
			return sceneService:GetScenes()
		end)
		if listed and type(scenes) == "table" then
			for _, scene in ipairs(scenes) do
				if not scene.Main then
					table.insert(sceneItems, { value = scene.Name, label = scene.Name })
				end
				if scene.Start then
					draft.StartScene = scene.Name
					appliedStartScene = scene.Name
				end
			end
		end
	end
	local rowSize = UDim2.new(1, -16, 0, 32)
	local rowOptions = { labelWidth = 142, transparent = true }
	local iconPathLabel
	local identityCard

	UI.collapsible(parent, "Game Identity", UDim2.fromOffset(8, 94), UDim2.new(1, -16, 0, 34), {
		headerHeight = 34,
		bodyHeight = 1244,
		expanded = true,
		color = colors.surface,
		headerColor = colors.surface,
		radius = tokens.radius.md,
		border = true,
		summary = "Project metadata",
		onHeightChanged = function(height)
			parent.CanvasSize = UDim2.fromOffset(0, 94 + height + 16)
		end,
		build = function(body)
			identityCard = UI.card(body, UDim2.fromOffset(8, 8), UDim2.new(1, -16, 0, 1228), {
				color = colors.panel,
				radius = tokens.radius.md,
				border = false,
			})
			local y = 12

			local _, nameInput = UI.property(
				identityCard,
				"Game Name",
				UDim2.fromOffset(8, y),
				rowSize,
				draft.Name,
				function(value)
					draft.Name = value
				end,
				rowOptions
			)
			y += 38


			local _, versionInput = UI.property(
				identityCard,
				"Version",
				UDim2.fromOffset(8, y),
				rowSize,
				draft.Version,
				function(value)
					draft.Version = value
				end,
				rowOptions
			)
			pcall(UI.tooltip, versionInput.label, "Use major.minor.patch, for example 1.2.0.", { placement = "above" })
			y += 38


			local genreItems = {
				{ value = "All", label = "All" },
				{ value = "TownAndCity", label = "Town and City" },
				{ value = "Fantasy", label = "Fantasy" },
				{ value = "SciFi", label = "Sci-Fi" },
				{ value = "Ninja", label = "Ninja" },
				{ value = "Scary", label = "Scary" },
				{ value = "Pirate", label = "Pirate" },
				{ value = "Adventure", label = "Adventure" },
				{ value = "Sports", label = "Sports" },
				{ value = "Funny", label = "Funny" },
				{ value = "WildWest", label = "Wild West" },
				{ value = "War", label = "War" },
				{ value = "SkatePark", label = "Skate Park" },
				{ value = "Tutorial", label = "Tutorial" },
			}



			local function dropdownRow(label, items, initial, onChangedValue)
				return UI.property(identityCard, label, UDim2.fromOffset(8, y), rowSize, initial, onChangedValue, {
					labelWidth = rowOptions.labelWidth,
					transparent = true,
					custom = function(holder, propertyController)
						local innerHeight = UI.metrics.propertyRow - 2
						local dropdownButton, dropdownController
						local dropdownOptions = {
							items = items,
							menuWidth = 210,
							showSearch = false,
							format = function(value)
								for _, item in ipairs(items) do
									if item.value == value then
										return item.label
									end
								end
								return tostring(value or "")
							end,
							menuPosition = function()
								local position, size = dropdownButton.AbsolutePosition, dropdownButton.AbsoluteSize
								return UDim2.fromOffset(position.X, position.Y + size.Y + 2)
							end,
							onChanged = function(value)
								propertyController:Fire(value)
							end,
						}
						dropdownButton, _dropdownLabel, dropdownController = UI.dropdown(
							holder,
							initial,
							UDim2.new(0, 0, 0.5, -math.floor(innerHeight / 2)),
							UDim2.new(1, 0, 0, innerHeight),
							"builtin://global-icons/chevron-down.svg",
							dropdownOptions
						)
						return {
							GetValue = function()
								return dropdownController:GetValue()
							end,
							SetValue = function(_, value, silent)
								dropdownController:SetValue(value, silent)
							end,
							Destroy = function()
								dropdownController:Destroy()
							end,
						}
					end,
				})
			end

			local _, vsyncInput = dropdownRow("VSync", {
				{ value = "On", label = "On" },
				{ value = "Off", label = "Off" },
			}, draft.VSyncLabel, function(value)
				draft.VSyncLabel = value
			end)
			y += 38

			local maxFPSItems = {
				{ value = "30 FPS", label = "30 FPS" },
				{ value = "60 FPS", label = "60 FPS" },
				{ value = "120 FPS", label = "120 FPS" },
				{ value = "240 FPS", label = "240 FPS" },
				{ value = "Unlimited", label = "Unlimited" },
			}
			local hasMaxFPSItem = false
			for _, item in ipairs(maxFPSItems) do
				if item.value == draft.MaxFPSLabel then
					hasMaxFPSItem = true
				end
			end
			if not hasMaxFPSItem then
				table.insert(maxFPSItems, { value = draft.MaxFPSLabel, label = draft.MaxFPSLabel })
			end
			local _, maxFPSInput = dropdownRow("Max Frame Rate", maxFPSItems, draft.MaxFPSLabel, function(value)
				draft.MaxFPSLabel = value
			end)
			y += 38

			local _, backendInput = dropdownRow("Renderer Backend", {
				{ value = "Vulkan", label = "Vulkan" },
				{ value = "OpenGL", label = "OpenGL" },
			}, draft.Backend, function(value)
				draft.Backend = value
			end)
			y += 38

			local _, potatoInput = dropdownRow("Potato Mode", {
				{ value = "Off", label = "Off" },
				{ value = "On", label = "On" },
			}, draft.PotatoLabel, function(value)
				draft.PotatoLabel = value
			end)
			y += 38

			local _, presentModeInput = dropdownRow("Present Mode", {
				{ value = "Default", label = "Default (follow VSync)" },
				{ value = "Mailbox", label = "Mailbox (vsync, no stall)" },
				{ value = "FIFO", label = "FIFO (classic vsync)" },
				{ value = "Relaxed", label = "FIFO Relaxed" },
				{ value = "Immediate", label = "Immediate (no vsync)" },
				{ value = "Fast", label = "Fast (low latency)" },
			}, draft.PresentMode, function(value)
				draft.PresentMode = value
			end)
			pcall(
				UI.tooltip,
				presentModeInput.label,
				"How frames are presented to the display in exported games. Mailbox avoids the acquire stall FIFO can cause on the main thread; Default follows the VSync setting above.",
				{ placement = "above" }
			)
			y += 38

			local swapchainImageItems = {
				{ value = "0", label = "Auto" },
				{ value = "2", label = "2 Images" },
				{ value = "3", label = "3 Images" },
				{ value = "4", label = "4 Images" },
				{ value = "6", label = "6 Images" },
				{ value = "8", label = "8 Images" },
			}
			local _, swapchainImagesInput = dropdownRow(
				"Swapchain Images",
				swapchainImageItems,
				tostring(draft.SwapchainImages),
				function(value)
					draft.SwapchainImagesLabel = swapchainImagesLabel(tonumber(value) or 0)
				end
			)
			pcall(
				UI.tooltip,
				swapchainImagesInput.label,
				"Requested minimum number of swapchain images (Vulkan). More images can smooth FIFO pacing but cost memory and latency; Auto uses the surface default.",
				{ placement = "above" }
			)
			y += 38

			text(identityCard, "Rendering", UDim2.fromOffset(8, y), UDim2.new(1, -16, 0, 22), tokens.type.title, colors.text)
			y += 30

			local _, qualityInput = dropdownRow("Quality Preset", {
				{ value = "Default", label = "Default" },
				{ value = "Low", label = "Low" },
				{ value = "Medium", label = "Medium" },
				{ value = "High", label = "High" },
				{ value = "Ultra", label = "Ultra" },
			}, draft.QualityPreset, function(value)
				draft.QualityPreset = value
			end)
			y += 38

			local _, renderScaleInput = dropdownRow("Render Scale", {
				{ value = "0", label = "Auto (100%)" },
				{ value = "0.5", label = "50%" },
				{ value = "0.75", label = "75%" },
				{ value = "1", label = "100%" },
				{ value = "1.25", label = "125%" },
				{ value = "1.5", label = "150%" },
				{ value = "2", label = "200%" },
			}, tostring(draft.RenderScale), function(value)
				draft.RenderScale = tonumber(value) or 0
			end)
			pcall(
				UI.tooltip,
				renderScaleInput.label,
				"Resolution the 3D view renders at, relative to the window. Lower values are faster but softer; with Dynamic Resolution on this becomes the minimum scale.",
				{ placement = "above" }
			)
			y += 38

			local _, dynamicResInput = dropdownRow("Dynamic Resolution", {
				{ value = "Default", label = "Default" },
				{ value = "On", label = "On" },
				{ value = "Off", label = "Off" },
			}, draft.DynamicResolution, function(value)
				draft.DynamicResolution = value
			end)
			y += 38

			local _, aaInput = dropdownRow("Anti-Aliasing", {
				{ value = "Default", label = "Default" },
				{ value = "Off", label = "Off" },
				{ value = "FXAA", label = "FXAA" },
				{ value = "TAA", label = "TAA" },
				{ value = "MSAA2", label = "MSAA 2x" },
				{ value = "MSAA4", label = "MSAA 4x" },
				{ value = "MSAA8", label = "MSAA 8x" },
			}, draft.AAMode, function(value)
				draft.AAMode = value
			end)
			y += 38

			local _, shadowInput = dropdownRow("Shadow Quality", {
				{ value = "Default", label = "Default" },
				{ value = "Off", label = "Off" },
				{ value = "Low", label = "Low" },
				{ value = "Medium", label = "Medium" },
				{ value = "High", label = "High" },
			}, draft.ShadowQuality, function(value)
				draft.ShadowQuality = value
			end)
			y += 38

			local _, bloomInput = dropdownRow("Bloom", {
				{ value = "Default", label = "Default" },
				{ value = "On", label = "On" },
				{ value = "Off", label = "Off" },
			}, draft.Bloom, function(value)
				draft.Bloom = value
			end)
			y += 38

			local _, aoInput = dropdownRow("Ambient Occlusion", {
				{ value = "Default", label = "Default" },
				{ value = "On", label = "On" },
				{ value = "Off", label = "Off" },
			}, draft.AmbientOcclusion, function(value)
				draft.AmbientOcclusion = value
			end)
			y += 38

			local _, ssrInput = dropdownRow("Screen Reflections", {
				{ value = "Default", label = "Default" },
				{ value = "On", label = "On" },
				{ value = "Off", label = "Off" },
			}, draft.ScreenReflections, function(value)
				draft.ScreenReflections = value
			end)
			y += 38

			text(identityCard, "Window & Engine", UDim2.fromOffset(8, y), UDim2.new(1, -16, 0, 22), tokens.type.title, colors.text)
			y += 30

			local _, fullscreenInput = dropdownRow("Fullscreen", {
				{ value = "Off", label = "Off" },
				{ value = "On", label = "On" },
			}, draft.Fullscreen and "On" or "Off", function(value)
				draft.Fullscreen = value == "On"
			end)
			y += 38

			local _, borderlessInput = dropdownRow("Borderless", {
				{ value = "Off", label = "Off" },
				{ value = "On", label = "On" },
			}, draft.Borderless and "On" or "Off", function(value)
				draft.Borderless = value == "On"
			end)
			y += 38

			local _, lockSizeInput = dropdownRow("Lock Window Size", {
				{ value = "Off", label = "Off" },
				{ value = "On", label = "On" },
			}, draft.LockWindowSize and "On" or "Off", function(value)
				draft.LockWindowSize = value == "On"
			end)
			y += 38

			local windowSizeValue = "0x0"
			if draft.WindowWidth > 0 and draft.WindowHeight > 0 then
				windowSizeValue = tostring(draft.WindowWidth) .. "x" .. tostring(draft.WindowHeight)
			end
			local _, windowSizeInput = dropdownRow("Window Size", {
				{ value = "0x0", label = "Auto (800 x 600)" },
				{ value = "800x600", label = "800 x 600" },
				{ value = "1280x720", label = "1280 x 720" },
				{ value = "1600x900", label = "1600 x 900" },
				{ value = "1920x1080", label = "1920 x 1080" },
				{ value = "2560x1440", label = "2560 x 1440" },
			}, windowSizeValue, function(value)
				local widthText, heightText = string.match(tostring(value), "^(%d+)x(%d+)$")
				draft.WindowWidth = tonumber(widthText) or 0
				draft.WindowHeight = tonumber(heightText) or 0
			end)
			y += 38

			local _, uiScaleInput = dropdownRow("UI Scale", {
				{ value = "0", label = "Auto" },
				{ value = "0.75", label = "75%" },
				{ value = "1", label = "100%" },
				{ value = "1.25", label = "125%" },
				{ value = "1.5", label = "150%" },
				{ value = "2", label = "200%" },
			}, tostring(draft.UIScale), function(value)
				draft.UIScale = tonumber(value) or 0
			end)
			y += 38

			local _, crashInput = dropdownRow("Crash Reporting", {
				{ value = "On", label = "On" },
				{ value = "Off", label = "Off" },
			}, draft.CrashReporting and "On" or "Off", function(value)
				draft.CrashReporting = value == "On"
			end)
			pcall(
				UI.tooltip,
				crashInput.label,
				"Sends crash minidumps to the developer's Sentry project. Turn off for shipped games that must not phone home.",
				{ placement = "above" }
			)
			y += 38

			local _, volumeInput = dropdownRow("Audio Volume", {
				{ value = "0", label = "0%" },
				{ value = "25", label = "25%" },
				{ value = "50", label = "50%" },
				{ value = "75", label = "75%" },
				{ value = "100", label = "100%" },
			}, tostring(draft.AudioVolume), function(value)
				draft.AudioVolume = tonumber(value) or 100
			end)
			y += 38

			local _, mutedInput = dropdownRow("Start Muted", {
				{ value = "Off", label = "Off" },
				{ value = "On", label = "On" },
			}, draft.AudioMuted and "On" or "Off", function(value)
				draft.AudioMuted = value == "On"
			end)
			y += 38

			local _, substepsInput = dropdownRow("Physics Substeps", {
				{ value = "0", label = "Auto" },
				{ value = "1", label = "1" },
				{ value = "2", label = "2" },
				{ value = "4", label = "4" },
				{ value = "8", label = "8 (max)" },
			}, tostring(draft.PhysicsSubsteps), function(value)
				draft.PhysicsSubsteps = tonumber(value) or 0
			end)
			y += 38

			local _, maxDtInput = dropdownRow("Physics Max Step", {
				{ value = "0", label = "Auto (100ms)" },
				{ value = "0.016", label = "16ms" },
				{ value = "0.033", label = "33ms" },
				{ value = "0.05", label = "50ms" },
				{ value = "0.1", label = "100ms" },
			}, tostring(draft.PhysicsMaxDt), function(value)
				draft.PhysicsMaxDt = tonumber(value) or 0
			end)
			y += 38

			local _, startSceneInput = UI.property(
				identityCard,
				"Start Scene",
				UDim2.fromOffset(8, y),
				rowSize,
				draft.StartScene,
				function(value)
					draft.StartScene = value
				end,
				{
					labelWidth = rowOptions.labelWidth,
					transparent = true,
					custom = function(holder, propertyController)
						local innerHeight = UI.metrics.propertyRow - 2
						local dropdownButton, _dropdownLabel, dropdownController
						dropdownButton, _dropdownLabel, dropdownController = UI.dropdown(
							holder,
							draft.StartScene,
							UDim2.new(0, 0, 0.5, -math.floor(innerHeight / 2)),
							UDim2.new(1, 0, 0, innerHeight),
							"builtin://global-icons/chevron-down.svg",
							{
								items = sceneItems,
								menuWidth = 210,
								showSearch = #sceneItems > 8,
								format = function(value)
									for _, item in ipairs(sceneItems) do
										if item.value == value then
											return item.label
										end
									end
									return tostring(value or "main")
								end,
								menuPosition = function()
									local position, size = dropdownButton.AbsolutePosition, dropdownButton.AbsoluteSize
									return UDim2.fromOffset(position.X, position.Y + size.Y + 2)
								end,
								onChanged = function(value)
									propertyController:Fire(value)
								end,
							}
						)
						return {
							GetValue = function()
								return dropdownController:GetValue()
							end,
							SetValue = function(_, value, silent)
								dropdownController:SetValue(value, silent)
							end,
							Destroy = function()
								dropdownController:Destroy()
							end,
						}
					end,
				}
			)
			pcall(
				UI.tooltip,
				startSceneInput.label,
				"The scene exported games start in. Playtests start in the scene open in the editor.",
				{ placement = "above" }
			)
			y += 38

			local _, iconInput = UI.property(
				identityCard,
				"Icon",
				UDim2.fromOffset(8, y),
				UDim2.new(1, -166, 0, 32),
				draft.Icon,
				function(value)
					draft.Icon = value
				end,
				rowOptions
			)
			UI.button(identityCard, "Browse", UDim2.new(1, -158, 0, y + 2), UDim2.fromOffset(82, 28), function()
				task.spawn(function()
					local picked, selectedPath = pcall(function()
						return DialogService:PickFile()
					end)
					if not picked then
						notify("error", "Icon selection failed", tostring(selectedPath))
						return
					end
					if type(selectedPath) ~= "string" or selectedPath == "" then
						return
					end
					if not string.match(string.lower(selectedPath), "%.ico$") and not string.match(string.lower(selectedPath), "%.png$") then
						notify("warning", "Unsupported icon", "Choose a .ico or .png file.")
						return
					end
					if not UI.isAlive(iconInput.frame) then
						return
					end
					local activeOk, active = pcall(function()
						return Project:GetActiveProject()
					end)
					if not activeOk or not active or active.Path ~= project.Path then
						notify(
							"warning",
							"Project changed",
							"Reopen Game Settings for the active project and try again."
						)
						return
					end
					local assetsDirectory = project.Path .. "/assets"
					local folderOk, assetsExist = pcall(function()
						return Filesystem:IsDirectory(assetsDirectory)
					end)
					if not folderOk then
						notify("error", "Icon import failed", tostring(assetsExist))
						return
					end
					if not assetsExist then
						local createdOk, created = pcall(function()
							return Filesystem:CreateFolder(project.Path, "assets")
						end)
						if not createdOk or created == "" then
							notify("error", "Icon import failed", "Could not create the project's assets folder.")
							return
						end
					end
					local copied, copiedPath = pcall(function()
						return Filesystem:CopyPath(selectedPath, assetsDirectory)
					end)
					if not copied or type(copiedPath) ~= "string" or copiedPath == "" then
						notify("error", "Icon import failed", tostring(copiedPath))
						return
					end
					local filename = string.match(copiedPath, "[^/\\]+$")
					if not filename then
						notify("error", "Icon import failed", "Could not resolve the copied icon filename.")
						return
					end
					draft.Icon = "assets/" .. filename
					iconInput:SetValue(draft.Icon, true)
					if iconPathLabel then
						iconPathLabel.Text = "Icon path: " .. draft.Icon
					end
					notify("success", "Game icon imported", "The icon is now stored inside this project.")
				end)
			end, { textSize = tokens.type.small, color = colors.input })
			UI.button(identityCard, "Clear", UDim2.new(1, -68, 0, y + 2), UDim2.fromOffset(60, 28), function()
				draft.Icon = ""
				iconInput:SetValue("", true)
				if iconPathLabel then
					iconPathLabel.Text = "Icon path: No custom icon selected"
				end
			end, { textSize = tokens.type.small, color = colors.input })
			pcall(
				UI.tooltip,
				iconInput.label,
				"An .ico or .png file copied into the project's assets folder. Used as the app icon on every platform: embedded in Windows executables (.ico) and Android/web exports (.png).",
				{ placement = "above" }
			)
			y += 44

			iconPathLabel = text(
				identityCard,
				"Icon path: " .. (draft.Icon ~= "" and draft.Icon or "No custom icon selected"),
				UDim2.fromOffset(8, y),
				UDim2.new(1, -16, 0, 20),
				tokens.type.caption,
				colors.muted
			)
			y += 28

			UI.button(identityCard, "Save Game Settings", UDim2.fromOffset(8, y), UDim2.fromOffset(164, 30), function()
				local name = tostring(nameInput:GetValue() or "")
				local version = tostring(versionInput:GetValue() or "")
				local icon = tostring(iconInput:GetValue() or "")
				local startScene = tostring(startSceneInput:GetValue() or "main")
				if scenesOk and sceneService and startScene ~= appliedStartScene then
					local startSaved, startError = pcall(function()
						sceneService:SetStartScene(startScene)
					end)
					if not startSaved then
						notify("error", "Could not set the start scene", tostring(startError))
						return
					end
					appliedStartScene = startScene
					draft.StartScene = startScene
				end
				local vsyncLabel = tostring(vsyncInput:GetValue() or draft.VSyncLabel)
				local vsync = vsyncLabel ~= "Off"
				local maxFPSLabelValue = tostring(maxFPSInput:GetValue() or draft.MaxFPSLabel)
				local maxFPS = 0
				if maxFPSLabelValue ~= "Unlimited" then
					maxFPS = tonumber(string.match(maxFPSLabelValue, "%d+")) or 0
				end
				local backend = tostring(backendInput:GetValue() or draft.Backend)
				local potatoLabel = tostring(potatoInput:GetValue() or draft.PotatoLabel)
				local potato = potatoLabel ~= "Off"
				local presentMode = tostring(presentModeInput:GetValue() or draft.PresentMode)
				local swapchainImages = tonumber(swapchainImagesInput:GetValue()) or draft.SwapchainImages or 0
				local qualityPreset = tostring(qualityInput:GetValue() or draft.QualityPreset)
				local renderScale = tonumber(renderScaleInput:GetValue()) or draft.RenderScale or 0
				local dynamicResolution = tostring(dynamicResInput:GetValue() or draft.DynamicResolution)
				local aaMode = tostring(aaInput:GetValue() or draft.AAMode)
				local shadowQuality = tostring(shadowInput:GetValue() or draft.ShadowQuality)
				local bloom = tostring(bloomInput:GetValue() or draft.Bloom)
				local ambientOcclusion = tostring(aoInput:GetValue() or draft.AmbientOcclusion)
				local screenReflections = tostring(ssrInput:GetValue() or draft.ScreenReflections)
				local fullscreen = tostring(fullscreenInput:GetValue() or "") == "On"
				local borderless = tostring(borderlessInput:GetValue() or "") == "On"
				local lockWindowSize = tostring(lockSizeInput:GetValue() or "") == "On"
				local windowWidth = draft.WindowWidth or 0
				local windowHeight = draft.WindowHeight or 0
				local uiScale = tonumber(uiScaleInput:GetValue()) or draft.UIScale or 0
				local crashReporting = tostring(crashInput:GetValue() or "") == "On"
				local audioVolume = tonumber(volumeInput:GetValue()) or draft.AudioVolume or 100
				local audioMuted = tostring(mutedInput:GetValue() or "") == "On"
				local physicsSubsteps = tonumber(substepsInput:GetValue()) or draft.PhysicsSubsteps or 0
				local physicsMaxDt = tonumber(maxDtInput:GetValue()) or draft.PhysicsMaxDt or 0
				local saved, result = pcall(function()
					return Project:SetGameSettings(
						name,
						version,
						icon,
						vsync,
						maxFPS,
						backend,
						potato,
						presentMode,
						swapchainImages,
						qualityPreset,
						renderScale,
						dynamicResolution,
						aaMode,
						shadowQuality,
						bloom,
						ambientOcclusion,
						screenReflections,
						fullscreen,
						borderless,
						lockWindowSize,
						windowWidth,
						windowHeight,
						uiScale,
						crashReporting,
						audioVolume,
						audioMuted,
						physicsSubsteps,
						physicsMaxDt
					)
				end)
				if not saved or result ~= true then
					notify(
						"error",
						"Could not save game settings",
						"Check the name, version and icon path."
					)
					return
				end
				draft.Name, draft.Version, draft.Icon = name, version, icon
				draft.VSync, draft.MaxFPS = vsync, maxFPS
				draft.VSyncLabel, draft.MaxFPSLabel = vsyncLabel, maxFPSLabelValue
				draft.Backend = backend
				draft.Potato, draft.PotatoLabel = potato, potatoLabel
				draft.QualityPreset = qualityPreset
				draft.RenderScale = renderScale
				draft.DynamicResolution = dynamicResolution
				draft.AAMode = aaMode
				draft.ShadowQuality = shadowQuality
				draft.Bloom = bloom
				draft.AmbientOcclusion = ambientOcclusion
				draft.ScreenReflections = screenReflections
				draft.Fullscreen = fullscreen
				draft.Borderless = borderless
				draft.LockWindowSize = lockWindowSize
				draft.WindowWidth = windowWidth
				draft.WindowHeight = windowHeight
				draft.UIScale = uiScale
				draft.CrashReporting = crashReporting
				draft.AudioVolume = audioVolume
				draft.AudioMuted = audioMuted
				draft.PhysicsSubsteps = physicsSubsteps
				draft.PhysicsMaxDt = physicsMaxDt
				draft.PresentMode = presentMode
				draft.SwapchainImages = swapchainImages
				draft.SwapchainImagesLabel = swapchainImagesLabel(swapchainImages)
				iconPathLabel.Text = "Icon path: " .. (icon ~= "" and icon or "No custom icon selected")
				notify("success", "Game settings saved", "These details are stored in this project.")
			end, { textSize = tokens.type.small, color = colors.accent })
		end,
	})
end

function GameSettings.openWindow()
	if activeWindow and UI.isAlive(activeWindow) then
		activeWindow.Visible = true
		if activeRefresh then
			activeRefresh(true)
		end
		return
	end

	local panel, content = UI.window(
		"GameSettings",
		UDim2.fromScale(0.5, 0.5),
		UDim2.fromOffset(760, 540),
		"Game Settings",
		{ closable = true }
	)
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Parent = UI.widgetOverlay()
	panel.Visible = true
	activeWindow = panel
	UI.keepBelowRibbon(panel)

	local projectOk, project = pcall(function()
		return Project:GetActiveProject()
	end)
	if not projectOk then
		project = nil
	end
	local extensions = {}
	local inventoryError
	local inventoryGeneration = 0
	local origin = UDim2.new()
	local sidebarWidth = 190

	UI.create("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 0),
	}, content)

	local sidebar = UI.card(content, origin, UDim2.new(0, sidebarWidth, 1, 0), {
		color = colors.panel,
		radius = 0,
		border = false,
	})
	sidebar.LayoutOrder = 1
	UI.create("UIPadding", {
		PaddingLeft = UDim.new(0, 12),
		PaddingTop = UDim.new(0, 12),
		PaddingRight = UDim.new(0, 12),
		PaddingBottom = UDim.new(0, 12),
	}, sidebar)
	UI.create("UIListLayout", {
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 8),
	}, sidebar)

	local search = UI.input(
		sidebar,
		"Search Game Settings…",
		origin,
		UDim2.new(1, 0, 0, UI.metrics.inputHeight),
		{ textSize = tokens.type.small }
	)
	search.LayoutOrder = 2

	local navList = UI.create("Frame", {
		Name = "Navigation",
		Size = UDim2.new(1, 0, 1, -(UI.metrics.inputHeight + 54)),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		LayoutOrder = 3,
	}, sidebar)
	UI.create("UIListLayout", {
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 3),
	}, navList)

	local divider = UI.separator(content, origin, UDim2.new(0, 1, 1, 0), colors.border)
	divider.LayoutOrder = 2
	divider.BackgroundTransparency = 0.5

	local contentPanel = UI.card(content, origin, UDim2.new(1, -(sidebarWidth + 1), 1, 0), {
		color = colors.panel,
		radius = 0,
		border = false,
	})
	contentPanel.LayoutOrder = 3
	contentPanel.ClipsDescendants = true

	local page = UI.create("ScrollingFrame", {
		Name = "GameSettingsPage",
		Position = UDim2.fromOffset(20, 14),
		Size = UDim2.new(1, -34, 1, -28),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasPosition = Vector2.new(0, 0),
		CanvasSize = UDim2.fromOffset(0, 0),
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollingEnabled = true,
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = colors.subtext,
		ScrollBarImageTransparency = 0.4,
		ClipsDescendants = true,
		Active = true,
	}, contentPanel)

	local categories = {
		{
			name = "General",
			icon = "builtin://icons/Settings.svg",
		},
		{
			name = "Native Extensions",
			icon = "builtin://global-icons/package.svg",
		},
	}
	local navigation = {}
	local renderCurrentTab

	local function updateNavigation()
		local query = string.lower(search.Text or "")
		local selectedVisible = false
		local firstVisible
		for _, item in ipairs(navigation) do
			local matches = query == "" or string.find(string.lower(item.name), query, 1, true) ~= nil
			item.button.Visible = matches
			if matches then
				firstVisible = firstVisible or item.name
				if item.name == currentTab then
					selectedVisible = true
				end
			end
		end
		if not selectedVisible and firstVisible and renderCurrentTab then
			renderCurrentTab(firstVisible)
		end
	end

	renderCurrentTab = function(tab)
		currentTab = tab
		inventoryGeneration += 1
		local requestGeneration = inventoryGeneration
		for _, item in ipairs(navigation) do
			local selected = item.name == tab
			item.button.BackgroundColor3 = selected and colors.surface or colors.panel
			item.label.TextColor3 = selected and colors.text or colors.subtext
			item.icon.ImageColor3 = selected and colors.text or colors.subtext
		end

		UI.forgetButtons(page)
		UI.clear(page)
		page.CanvasPosition = Vector2.new(0, 0)

		if tab == "General" then
			if project then
				renderGeneral(page, project)
			else
				text(
					page,
					"Open a project to configure its game details.",
					UDim2.fromOffset(8, 8),
					UDim2.new(1, -16, 0, 50),
					tokens.type.small,
					colors.warning
				)
				page.CanvasSize = UDim2.fromOffset(0, 64)
			end
		elseif tab == "Native Extensions" then
			if not project then
				text(
					page,
					"Open a project to manage its native extensions.",
					UDim2.fromOffset(8, 8),
					UDim2.new(1, -16, 0, 50),
					tokens.type.small,
					colors.warning
				)
				page.CanvasSize = UDim2.fromOffset(0, 64)
			else
				text(
					page,
					"Loading installed native extensions…",
					UDim2.fromOffset(8, 8),
					UDim2.new(1, -16, 0, 32),
					tokens.type.small,
					colors.muted
				)
				page.CanvasSize = UDim2.fromOffset(0, 48)
				task.spawn(function()
					local refreshedProject, refreshedExtensions, refreshedError = loadInventory()
					if
						requestGeneration ~= inventoryGeneration
						or not UI.isAlive(activeWindow)
						or not activeWindow.Visible
						or currentTab ~= "Native Extensions"
					then
						return
					end
					if refreshedProject then
						project = refreshedProject
					end
					extensions = refreshedExtensions or {}
					inventoryError = refreshedError
					renderExtensions(page, project, extensions, inventoryError, function()
						renderCurrentTab("Native Extensions")
					end)
				end)
			end
		end
	end

	for index, category in ipairs(categories) do
		if index == 1 then
			local heading = UI.label(navList, "Game", origin, UDim2.new(1, 0, 0, 22), tokens.type.caption, colors.muted)
			heading.LayoutOrder = 1
			heading.TextXAlignment = Enum.TextXAlignment.Left
		end

		local button, label, record = UI.button(navList, category.name, origin, UDim2.new(1, 0, 0, 30), function()
			renderCurrentTab(category.name)
		end, {
			color = colors.panel,
			hoverColor = colors.hover,
			pressedColor = colors.pressed,
			textColor = colors.subtext,
			textSize = tokens.type.small,
			radius = tokens.radius.sm,
			border = false,
			paddingX = 32,
		})
		button.LayoutOrder = index + 1
		local icon = UI.image(button, category.icon, UDim2.fromOffset(9, 8), UDim2.fromOffset(14, 14))
		icon.ImageColor3 = colors.subtext
		table.insert(navigation, {
			name = category.name,
			button = button,
			label = label,
			record = record,
			icon = icon,
		})
	end

	search.TextChanged:Connect(updateNavigation)
	search.FocusLost:Connect(updateNavigation)

	activeRefresh = function(force)
		if not UI.isAlive(activeWindow) then
			return
		end
		local refreshedProjectOk, refreshedProject = pcall(function()
			return Project:GetActiveProject()
		end)
		if refreshedProjectOk then
			project = refreshedProject
		end
		if force then
			renderCurrentTab(currentTab)
		elseif currentTab == "Native Extensions" then
			for _, extension in ipairs(extensions) do
				marketplaceDetails(extension)
			end
			renderExtensions(page, project, extensions, inventoryError, function()
				renderCurrentTab("Native Extensions")
			end)
		end
	end

	updateNavigation()
	renderCurrentTab(currentTab)

	panel.Destroying:Connect(function()
		inventoryGeneration += 1
		UI.forgetButtons(content)
		activeWindow = nil
		activeRefresh = nil
	end)
end

return GameSettings
