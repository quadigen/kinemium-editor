local Auth = require("@internal/auth")
local UI = require("@internal/editor_ui")
local MatrixService = game:GetService("MatrixService")
local KinemiumService = game:FindService("KinemiumService")
local AccountService = game:FindService("AccountService")
local http = game:GetService("HttpService")

local colors = UI.tokens.color
local tokens = UI.tokens

shared.CurrentSession = MatrixService:GetSession()
if
	shared.CurrentSession
	and type(shared.CurrentSession.accessToken) == "string"
	and shared.CurrentSession.accessToken:sub(1, 4) == "knm_"
	and KinemiumService
then
	pcall(function()
		KinemiumService:UseApiToken(shared.CurrentSession.homeserver, shared.CurrentSession.accessToken)
	end)
end

local function svgIcon(body)
	return "data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24' viewBox='0 0 24 24' fill='none' stroke='white' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'>"
		.. body
		.. "</svg>"
end

local ICONS = {
	general = "builtin://icons/Settings.svg",
	account = "builtin://icons/Player.svg",
	notifications = "builtin://icons/UINotificationLayout.svg",
	devices = "builtin://icons/MultipleDevices.svg",
	emojis = "builtin://icons/Sparkles.svg",
	developer = "builtin://icons/Script.svg",
	about = "builtin://global-icons/Info.svg",
	power = svgIcon("<path d='M12 2v10'/><path d='M18.4 6.6a9 9 0 1 1-12.77.04'/>"),
}

local Preferences = require("@internal/preferences")
local BuildThemeEditor = require("@internal/theme_editor")
local CodeTheme = require("@internal/code_theme")

local function SetImage(session, image)
	if
		type(session.accessToken) == "string"
		and session.accessToken:sub(1, 4) == "knm_"
		and AccountService
	then
		local ok, profile = AccountService:GetMe()
		if not ok or type(profile) ~= "table" or type(profile.avatarUrl) ~= "string" then
			return
		end
		local url = profile.avatarUrl
		if url:sub(1, 1) == "/" then
			url = (session.homeserver or "https://opus.quadigen.com"):gsub("/+$", "") .. url
		end
		local content = http:GetImageBytes(url, {
			Authorization = "Bearer " .. session.accessToken,
		})
		if content then
			image.Image = content
		end
		return
	end

	local ok, profile = MatrixService:GetProfile(session)
	if not ok or not profile.avatarUrl then
		return
	end
	local url = MatrixService:MxcToHttp(session.homeserver, profile.avatarUrl, {
		authenticated = true,
		width = 128,
		height = 128,
		method = "crop",
	})
	if not url then
		return
	end
	local content = http:GetImageBytes(url, {
		Authorization = "Bearer " .. session.accessToken,
	})
	image.Image = content
end

local function dropdownItems(values)
	local result = {}

	for _, value in ipairs(values) do
		table.insert(result, type(value) == "table" and value or {
			value = value,
			label = value,
		})
	end

	return result
end

local function buildPluginSections()
	local sections = {}
	local nativeLoader
	pcall(function()
		nativeLoader = game:GetService("NativePluginLoader")
	end)
	if nativeLoader then
		local ok, extensions = pcall(function()
			return nativeLoader:GetNativePlugins()
		end)
		if ok and type(extensions) == "table" then
			for _, extension in ipairs(extensions) do
				local rows = {}
				for _, setting in ipairs(extension.Settings or {}) do
					local extensionId = tostring(extension.Id or "")
					local settingKey = tostring(setting.Key or "")
					local settingType = tostring(setting.Type or "")
					local row = {
						key = "native-plugin:" .. extensionId .. ":" .. settingKey,
						title = tostring(setting.Label or settingKey),
						description = tostring(setting.Description or ""),
						valueType = settingType,
						width = 166,
						getValue = function()
							local readOk, value = pcall(function()
								local current = nativeLoader:GetPluginSetting(extensionId, settingKey)
								return current
							end)
							if readOk and value ~= nil then
								return value
							end
							return setting.Value
						end,
						setValue = function(value)
							local writeOk, stored, err = pcall(function()
								return nativeLoader:SetPluginSetting(extensionId, settingKey, value)
							end)
							if not writeOk or stored ~= true then
								UI.toast("native-plugin-setting", {
									type = "error",
									title = "Could not save plugin setting",
									message = tostring(writeOk and err or stored),
								})
								return false
							end
							return true
						end,
					}
					if settingType == "boolean" then
						row.kind = "switch"
					elseif settingType == "select" then
						row.kind = "dropdown"
						row.items = setting.Options or {}
					else
						row.kind = "input"
						row.minimum = setting.Min
						row.maximum = setting.Max
						row.step = setting.Step
					end
					table.insert(rows, row)
				end
				if #rows == 0 then
					table.insert(rows, {
						kind = "value",
						title = "No settings",
						value = "This extension does not declare editable settings.",
						valueWidth = 250,
					})
				end
				table.insert(sections, {
					title = tostring(extension.Name or extension.Id or "Native extension"),
					rows = rows,
				})
			end
		end
	end
	local pluginService
	pcall(function()
		pluginService = game:GetService("Plugin")
	end)
	if pluginService then
		local ok, registeredSettings = pcall(function()
			return pluginService:GetRegisteredSettings()
		end)
		if ok and type(registeredSettings) == "table" then
			table.sort(registeredSettings, function(left, right)
				local leftPlugin, rightPlugin = tostring(left.PluginId), tostring(right.PluginId)
				if leftPlugin ~= rightPlugin then
					return leftPlugin < rightPlugin
				end
				return tostring(left.Label) < tostring(right.Label)
			end)
			local sectionsByPlugin = {}
			local sectionOrder = {}
			for _, setting in ipairs(registeredSettings) do
				local pluginId = tostring(setting.PluginId or "")
				local pluginName = tostring(setting.PluginName or pluginId or "Luau plugin")
				local settingKey = tostring(setting.Key or "")
				local settingType = tostring(setting.Type or "string")
				if pluginId ~= "" and settingKey ~= "" then
					local section = sectionsByPlugin[pluginId]
					if not section then
						section = {
							title = pluginName,
							rows = {},
						}
						sectionsByPlugin[pluginId] = section
						table.insert(sectionOrder, pluginId)
					end
					local row = {
						key = "luau-plugin:" .. pluginId .. ":" .. settingKey,
						title = tostring(setting.Label or settingKey),
						description = tostring(setting.Description or ""),
						valueType = settingType,
						getValue = function()
							local readOk, value = pcall(function()
								return pluginService:GetPluginSetting(pluginId, settingKey)
							end)
							if readOk and value ~= nil then
								return value
							end
							return setting.Value
						end,
						setValue = function(value)
							local writeOk, stored, err = pcall(function()
								return pluginService:SetPluginSetting(pluginId, settingKey, value)
							end)
							if not writeOk or stored ~= true then
								UI.toast("luau-plugin-setting", {
									type = "error",
									title = "Could not save plugin setting",
									message = tostring(writeOk and err or stored),
								})
								return false
							end
							return true
						end,
					}
					if settingType == "boolean" then
						row.kind = "switch"
					elseif settingType == "select" then
						row.kind = "dropdown"
						row.items = setting.Options or {}
					else
						row.kind = "input"
						row.minimum = setting.HasMin and setting.Min or nil
						row.maximum = setting.HasMax and setting.Max or nil
						row.step = setting.HasStep and setting.Step or nil
					end
					table.insert(section.rows, row)
				end
			end
			for _, pluginId in ipairs(sectionOrder) do
				table.insert(sections, sectionsByPlugin[pluginId])
			end
		end
	end
	if #sections == 0 then
		table.insert(sections, {
			title = "Plugins",
			rows = {
				{
					kind = "value",
					title = "No plugin settings registered",
					value = "Luau plugins register settings through Plugin:RegisterSetting(); native extensions declare them in extension.json.",
					valueWidth = 300,
				},
			},
		})
	end
	return sections
end

local function codeColorRows()
	local rows = {}
	for _, entry in ipairs(CodeTheme.colors) do
		table.insert(rows, {
			kind = "color",
			key = entry.key,
			title = entry.label,
			colorName = entry.name,
		})
	end
	table.insert(rows, {
		kind = "button",
		title = "Reset Code Colors",
		description = "Go back to the colors of the current theme.",
		buttonText = "Reset All",
		callback = CodeTheme.resetColors,
	})
	return rows
end

local function buildCategories()
	local categories = {
		{
			name = "General",
			icon = ICONS.general,
			description = "Editor appearance, behavior, and preferences.",
			sections = {
				{
					title = "Appearance",
					rows = {
						{
							kind = "dropdown",
							key = "language",
							title = "Interface Language",
							description = "Choose the language used throughout Editor.",
							items = UI.getLanguages(),
							width = 152,
						},
						{
							kind = "dropdown",
							key = "theme",
							title = "Theme",
							description = "Theme used throughout the interface.",
							items = UI.getThemes(),
						},
						{
							kind = "dropdown",
							key = "appearanceFont",
							title = "Interface Font",
							description = "Override the theme font across Editor. Theme Default follows the preset.",
							items = (function()
								local items = { "Theme Default" }
								for _, name in ipairs(UI.getAppearanceFonts()) do
									table.insert(items, name)
								end
								return items
							end)(),
						},
						{
							kind = "dropdown",
							key = "appearanceCorners",
							title = "Corner Shape",
							description = "Switch between square, subtle, rounded, and pill-shaped controls.",
							items = { "Theme Default", "Square", "Subtle", "Rounded", "Pill" },
						},
						{
							kind = "dropdown",
							key = "appearanceDensity",
							title = "Spacing",
							description = "Adjust padding and gaps between elements.",
							items = { "Theme Default", "Compact", "Comfortable", "Spacious" },
						},
						{
							kind = "dropdown",
							key = "appearanceTextSize",
							title = "Interface Text Size",
							description = "Scale interface labels independently of the code editor.",
							items = { "Theme Default", "Small", "Normal", "Large" },
						},
						{
							kind = "switch",
							key = "widgetBackdrops",
							title = "Widget Backdrops",
							description = "Enable sampled 3D glass backdrops for supported editor widgets. Disabled by default.",
						},
						{
							kind = "switch",
							key = "monochrome",
							title = "Monochrome Mode",
							description = "Use a monochromatic interface appearance.",
						},
						{
							kind = "switch",
							key = "reduceMotion",
							title = "Reduce Motion",
							description = "Reduce nonessential interface animations.",
						},
						{
							kind = "dropdown",
							key = "pageZoom",
							title = "UI Scale",
							description = "Adjust the scale of Editor's interface.",
							items = { "75%", "90%", "100%", "110%", "125%", "150%", "200%" },
							width = 110,
						},
						{
							kind = "dropdown",
							key = "resolution",
							title = "Window Resolution",
							description = "Set the size of the Editor window. Automatic uses the startup size.",
							items = {
								"Automatic",
								"800 × 600",
								"1024 × 768",
								"1280 × 720",
								"1600 × 900",
								"1920 × 1080",
								"2560 × 1440",
								"3840 × 2160",
							},
							width = 152,
						},
					},
				},
				{
					title = "Behavior",
					rows = {
						{
							kind = "switch",
							key = "restoreSession",
							title = "Restore Previous Session",
							description = "Restore the previous workspace when Editor starts.",
						},
						{
							kind = "switch",
							key = "autoSave",
							title = "Auto Save",
							description = "Periodically save changes to the project.",
						},
						{
							kind = "dropdown",
							key = "autoSaveInterval",
							title = "Auto Save Interval",
							items = { "1 minute", "3 minutes", "5 minutes", "10 minutes", "15 minutes" },
							width = 130,
						},
						{
							kind = "dropdown",
							key = "unfocusedFPS",
							title = "Unfocused Frame Rate",
							description = "Limit Editor rendering while its window is not focused. Does not cap focused FPS.",
							items = { "5 FPS", "10 FPS", "15 FPS", "30 FPS", "60 FPS", "120 FPS", "Unlimited" },
							width = 130,
						},
						{
							kind = "dropdown",
							key = "focusRecoveryDelay",
							title = "Focus FPS Recovery Delay",
							description = "How long to keep the background FPS cap after refocusing. Instant restores full FPS on the next frame.",
							items = { "Instant", "50 ms", "100 ms", "250 ms", "500 ms", "1 second", "2 seconds" },
							width = 130,
						},
						{
							kind = "switch",
							key = "vsync",
							title = "VSync",
							description = "Present frames on the display refresh rate. Turn off for lower latency when the frame rate exceeds the refresh rate.",
						},
						{
							kind = "dropdown",
							key = "maxFPS",
							title = "Max Frame Rate",
							description = "Cap Editor rendering while focused. Unlimited renders as fast as possible.",
							items = { "30 FPS", "60 FPS", "120 FPS", "240 FPS", "Unlimited" },
							width = 130,
						},
						{
							kind = "dropdown",
							key = "rendererBackend",
							title = "Renderer Backend",
							description = "Graphics backend used by the editor. Takes effect the next time Editor starts.",
							items = { "Vulkan", "OpenGL" },
							width = 130,
						},
						{
							kind = "switch",
							key = "potato",
							title = "Potato Mode",
							description = "Extremely low quality rendering for weak devices: quarter-resolution 3D, no post-processing, shadows, or effects, capped at 30 FPS.",
						},
						{
							kind = "switch",
							key = "confirmExit",
							title = "Confirm Before Exiting",
							description = "Ask before closing Editor with unsaved changes.",
						},
						{
							kind = "switch",
							key = "showStartPage",
							title = "Show Start Page",
							description = "Open the start page on launch when no workspace is being restored.",
						},
					},
				},
				{
					title = "Date & Time",
					rows = {
						{
							kind = "switch",
							key = "hour24",
							title = "24-Hour Time Format",
						},
						{
							kind = "dropdown",
							key = "dateFormat",
							title = "Date Format",
							items = { "19 Oct 2026", "Oct 19, 2026", "2026-10-19", "19/10/2026" },
							width = 152,
						},
					},
				},
			},
		},

		{
			name = "Themes",
			icon = "builtin://icons/Settings.svg",
			description = "Design, save, import, and share complete Editor themes.",
			themeEditor = true,
			sections = {},
		},
		{
			name = "Editor",
			icon = ICONS.editor or ICONS.general,
			description = "Code editing, formatting, and scripting preferences.",
			sections = {
				{
					title = "Code Font",
					rows = {
						{
							kind = "dropdown",
							key = "editorFont",
							title = "Font",
							description = "Font used for code. Theme Default follows the interface font.",
							items = CodeTheme.fonts,
							format = CodeTheme.fontLabel,
							setValue = function(value)
								if value == CodeTheme.ChooseFile then
									CodeTheme.chooseFont()
									return false
								end
								return Preferences.set("editorFont", value)
							end,
						},
						{
							kind = "input",
							key = "editorTextSize",
							title = "Font Size",
							description = "Text size of code, from 8 to 40.",
							valueType = "number",
							width = 90,
							setValue = function(value)
								local size =
									math.clamp(math.floor(value + 0.5), CodeTheme.MinTextSize, CodeTheme.MaxTextSize)
								Preferences.set("editorTextSize", size)
								return size == value
							end,
						},
					},
				},
				{
					title = "Text Editor",
					rows = {
						{
							kind = "switch",
							key = "enterNewline",
							title = "Enter for Newline",
							description = "Press Enter for a newline. When off, Enter accepts a suggestion or saves the script.",
						},
						{
							kind = "switch",
							key = "tabSpaces",
							title = "Insert Spaces on Tab",
							description = "Insert spaces instead of tab characters.",
						},
						{
							kind = "dropdown",
							key = "tabSize",
							title = "Tab Size",
							items = { "2", "4", "8" },
							width = 90,
						},
						{
							kind = "switch",
							key = "lineNumbers",
							title = "Line Numbers",
						},
						{
							kind = "switch",
							key = "relativeLineNumbers",
							title = "Relative Line Numbers",
						},
						{
							kind = "switch",
							key = "wordWrap",
							title = "Word Wrap",
							description = "Wrap long lines within the editor.",
						},
						{
							kind = "switch",
							key = "minimap",
							title = "Show Minimap",
							description = "Display a code overview beside the editor.",
						},
						{
							kind = "switch",
							key = "highlightCurrentLine",
							title = "Highlight Current Line",
						},
						{
							kind = "switch",
							key = "smoothCaret",
							title = "Smooth Caret",
							description = "Glide the caret between positions and fade it as it blinks.",
						},
						{
							kind = "switch",
							key = "bracketMatching",
							title = "Bracket Matching",
						},
						{
							kind = "switch",
							key = "autoIndent",
							title = "Automatic Indentation",
						},
						{
							kind = "switch",
							key = "autoClosingBrackets",
							title = "Auto-Close Brackets",
						},
						{
							kind = "switch",
							key = "autoClosingQuotes",
							title = "Auto-Close Quotes",
						},
					},
				},
				{
					title = "Code Assistance",
					rows = {
						{
							kind = "switch",
							key = "autocomplete",
							title = "Autocomplete",
							description = "Suggest identifiers and API members while typing.",
						},
						{
							kind = "switch",
							key = "parameterHints",
							title = "Parameter Hints",
						},
						{
							kind = "switch",
							key = "hoverDocumentation",
							title = "Hover Documentation",
							description = "Show API documentation and diagnostic messages when hovering in the editor.",
						},
						{
							kind = "switch",
							key = "diagnostics",
							title = "Live Diagnostics",
							description = "Show syntax and type diagnostics while editing.",
						},
						{
							kind = "switch",
							key = "formatOnSave",
							title = "Format on Save",
							description = "Trim trailing whitespace and ensure a final newline when saving a script.",
						},
					},
				},
				{
					title = "Code Colors",
					rows = codeColorRows(),
				},
			},
		},

		{
			name = "Workspace",
			icon = ICONS.general,
			description = "Workspace layout, panels, and viewport behavior.",
			sections = {
				{
					title = "Workspace",
					rows = {
						{
							kind = "switch",
							key = "restoreLayout",
							title = "Restore Workspace Layout",
						},
						{
							kind = "switch",
							key = "showStatusBar",
							title = "Show Status Bar",
						},
						{
							kind = "switch",
							key = "showToolbar",
							title = "Show Toolbar",
						},
						{
							kind = "switch",
							key = "showExplorer",
							title = "Show Explorer",
						},
						{
							kind = "switch",
							key = "showProperties",
							title = "Show Properties",
						},
						{
							kind = "switch",
							key = "showOutput",
							title = "Show Output",
						},
					},
				},
				{
					title = "Viewport",
					rows = {
						{
							kind = "switch",
							key = "viewportGrid",
							title = "Show Grid",
						},
						{
							kind = "switch",
							key = "viewportAxes",
							title = "Show Axes",
						},
						{
							kind = "switch",
							key = "viewportGizmos",
							title = "Show Gizmos",
						},
						{
							kind = "switch",
							key = "moveMagnetSnap",
							title = "Magnetic Part Snapping",
							description = "Align part faces while moving with the 3D gizmo.",
						},
						{
							kind = "dropdown",
							key = "moveMagnetDistance",
							title = "Magnetic Snap Distance",
							items = dropdownItems({ "0.1", "0.25", "0.5", "1", "2" }),
						},
						{
							kind = "switch",
							key = "moveGridSnap",
							title = "Move Grid Snapping",
						},
						{
							kind = "dropdown",
							key = "moveGridSize",
							title = "Move Grid Step (studs)",
							items = dropdownItems({ "0.001", "0.01", "0.05", "0.1", "0.25", "0.5", "1", "2", "4", "8" }),
						},
						{
							kind = "switch",
							key = "viewportSelectionOutline",
							title = "Selection Outline",
						},
						{
							kind = "switch",
							key = "viewportCameraControls",
							title = "Camera Controls",
						},
					},
				},
			},
		},

		{
			name = "Projects",
			icon = ICONS.projects or ICONS.general,
			description = "Project files, saving, and asset handling.",
			sections = {
				{
					title = "Project Management",
					rows = {
						{
							kind = "switch",
							key = "showRecentProjects",
							title = "Recent Projects",
							description = "Show the project cards on the start page.",
						},
						{
							kind = "switch",
							key = "confirmDelete",
							title = "Confirm Before Deleting Files",
							description = "Ask before deleting files or projects from disk. These can't be undone.",
						},
						{
							kind = "switch",
							key = "confirmDeleteObjects",
							title = "Confirm Before Deleting Objects",
							description = "Ask before deleting objects in the scene. Deleting objects can always be undone with Ctrl+Z.",
						},
						{
							kind = "switch",
							key = "showFileExtensions",
							title = "Show File Extensions",
						},
						{
							kind = "switch",
							key = "reopenLastProject",
							title = "Reopen Last Project",
						},
					},
				},
			},
		},

		{
			name = "Playtest",
			icon = ICONS.playtest or ICONS.general,
			description = "Configure local testing and simulation.",
			sections = {
				{
					title = "Testing",
					rows = {
						{
							kind = "dropdown",
							key = "playtestMode",
							title = "Default Playtest Mode",
							items = { "Client", "Server", "Local Server" },
							width = 140,
						},
						{
							kind = "switch",
							key = "playtestHeadlessServer",
							title = "Headless Server",
						},
						{
							kind = "switch",
							key = "playtestHeadlessClient",
							title = "Headless Client",
						},
						{
							kind = "switch",
							key = "playtestSingleplayer",
							title = "Launch singleplayer",
						},
						{
							kind = "switch",
							key = "playtestPauseOnError",
							title = "Pause on Error",
							description = "Pause a playtest on errors. Press F6 to resume a windowed playtest.",
						},
						{
							kind = "switch",
							key = "playtestOutput",
							title = "Show Playtest Output",
						},
						{
							kind = "switch",
							key = "playtestClearOutput",
							title = "Clear Output on Start",
						},
						{
							kind = "input",
							key = "playtestAddress",
							title = "Client Address",
							description = "Address used for Client playtests.",
							valueType = "string",
							width = 166,
						},
						{
							kind = "input",
							key = "playtestPort",
							title = "Client Port",
							description = "Port used for Client playtests.",
							valueType = "number",
							width = 110,
						},
						{
							kind = "input",
							key = "playtestMapPath",
							title = "Map Path",
							description = "Leave blank to use the active scene.",
							valueType = "string",
							width = 220,
						},
						{
							kind = "input",
							key = "playtestClientCount",
							title = "Client Count",
							description = "Clients to launch for Local Server and Client playtests (1-8).",
							valueType = "number",
							width = 90,
						},
					},
				},
			},
		},

		{
			name = "Shortcuts",
			icon = ICONS.shortcuts or ICONS.general,
			description = "Keyboard shortcuts and input preferences.",
			sections = {
				{
					title = "Keyboard",
					rows = {
						{
							kind = "switch",
							key = "enableKeyboardShortcuts",
							title = "Enable Keyboard Shortcuts",
						},
						{
							kind = "switch",
							key = "vimMode",
							title = "Vim Mode",
							description = "Use Vim-style editing controls.",
						},
					},
				},
			},
		},

		{
			name = "Developer Tools",
			icon = ICONS.developer,
			description = "Diagnostics, profiling, and development options.",
			sections = {
				{
					title = "Development",
					rows = {
						{
							kind = "switch",
							key = "developerMode",
							title = "Developer Mode",
							description = "Expose additional development tools.",
						},
						{
							kind = "switch",
							key = "debugLabels",
							title = "Show Debug Labels",
							description = "Display internal identifiers in the interface.",
						},
						{
							kind = "switch",
							key = "verboseLogging",
							title = "Verbose Logging",
						},
						{
							kind = "switch",
							key = "showPerformanceStats",
							title = "Show Performance Statistics",
						},
						{
							kind = "switch",
							key = "profilerEnabled",
							title = "Enable Profiler",
						},
					},
				},
			},
		},

		{
			name = "About",
			icon = ICONS.about,
			description = "Version and project information.",
			sections = {
				{
					title = "Kinemium Editor",
					rows = {
						{
							kind = "value",
							title = "Version",
							value = _RUNTIME.version.display,
							valueWidth = 180,
						},
						{
							kind = "value",
							title = "Application",
							value = "Kinemium Editor",
							valueWidth = 180,
						},
					},
				},
			},
		},
	}

	table.insert(categories, {
		name = "Plugins",
		icon = "builtin://global-icons/package.svg",
		group = "Advanced",
		description = "Configure settings registered by Luau plugins and installed native extensions.",
		sections = buildPluginSections(),
		refresh = buildPluginSections,
	})
	return categories
end

return function(parent, createProfileButton)
	local embedded = createProfileButton == false

	local tooltip
	local profileButton, image
	local settingsOpen = false
	local settingsWindow
	local settingsPage
	local dropdowns = {}

	local function isSettingsVisible()
		if embedded then
			return settingsOpen
		end

		return settingsWindow ~= nil and settingsWindow.Visible
	end

	local function closeDropdowns()
		local active = dropdowns

		dropdowns = {}

		for _, controller in ipairs(active) do
			if controller and controller.Close then
				controller:Close()
			end
		end
	end

	local function performLogout(session)
		closeDropdowns()

		session = session or shared.CurrentSession

		if not session then
			return
		end

		task.spawn(function()
			local ok, err = true, nil
			local isKinemiumSession = type(session.accessToken) == "string"
				and session.accessToken:sub(1, 4) == "knm_"

			if isKinemiumSession then
				if KinemiumService then
					local clearOk, clearError = pcall(function()
						KinemiumService:ClearApiToken()
					end)
					if not clearOk then
						ok, err = false, clearError
					end
				end
				if ok then
					local clearSessionOk, clearSessionError = pcall(function()
						MatrixService:SetSession(nil)
					end)
					if not clearSessionOk then
						ok, err = false, clearSessionError
					end
				end
			else
				ok, err = MatrixService:Logout(session)
			end

			if not ok then
				UI.toast("logout", {
					type = "error",
					title = "Could not log out",
					message = tostring(err or "Try again."),
				})
				return
			end

			if shared.CurrentSession == session then
				shared.CurrentSession = nil
			end

			if image then
				image.Image = "builtin://icons/Player.svg"
			end

			if tooltip then
				tooltip:SetText("Not logged in")
			end

			if not embedded then
				settingsOpen = false

				if settingsWindow then
					settingsWindow.Visible = false
				end
			end
		end)
	end

	local function buildSettings(page)
		closeDropdowns()
		UI.clear(page)

		local SIDEBAR_WIDTH = 214
		local INSET = tokens.space.md
		local ORIGIN = UDim2.new()

		local function list(parent, props)
			props = props or {}
			props.SortOrder = Enum.SortOrder.LayoutOrder
			return UI.create("UIListLayout", props, parent)
		end

		local function pad(parent, left, top, right, bottom)
			return UI.create("UIPadding", {
				PaddingLeft = UDim.new(0, left or 0),
				PaddingTop = UDim.new(0, top or 0),
				PaddingRight = UDim.new(0, right or 0),
				PaddingBottom = UDim.new(0, bottom or 0),
			}, parent)
		end

		local function box(parent, size, props)
			props = props or {}
			props.BackgroundTransparency = 1
			props.BorderSizePixel = 0
			props.Size = size
			return UI.create("Frame", props, parent)
		end

		local function clearKeepingLayout(parent)
			for _, child in ipairs(parent:GetChildren()) do
				if not (child:IsA("UIListLayout") or child:IsA("UIPadding")) then
					child:Destroy()
				end
			end
		end

		local categories = buildCategories()

		-- Sidebar groups (like Obsidian's "Options" / "Core plugins" headings)
		local OPTION_CATEGORIES = { General = true, Themes = true, Editor = true, Projects = true }

		local function groupOf(category)
			return category.group or (OPTION_CATEGORIES[category.name] and "Options" or "Advanced")
		end

		-- Sidebar and content sit flush against each other, split by a 1px divider.
		list(page, {
			FillDirection = Enum.FillDirection.Horizontal,
			Padding = UDim.new(0, 0),
		})

		local sidebar = UI.card(page, ORIGIN, UDim2.new(0, SIDEBAR_WIDTH, 1, 0), {
			color = colors.panel,
			radius = 0,
			border = false,
		})
		sidebar.LayoutOrder = 1

		local divider = UI.separator(page, ORIGIN, UDim2.new(0, 1, 1, 0), colors.border)
		divider.LayoutOrder = 2
		divider.BackgroundTransparency = 0.5

		local contentPanel = UI.card(page, ORIGIN, UDim2.new(1, -(SIDEBAR_WIDTH + 1), 1, 0), {
			color = colors.panelRaised,
			radius = 0,
			border = false,
		})
		contentPanel.LayoutOrder = 3
		contentPanel.ClipsDescendants = true

		pad(sidebar, INSET, INSET, INSET, INSET)
		list(sidebar, { Padding = UDim.new(0, 4) })

		local search = UI.input(
			sidebar,
			"Search settings…",
			ORIGIN,
			UDim2.new(1, -INSET * 2, 0, UI.metrics.inputHeight),
			{ textSize = tokens.type.small }
		)
		search.LayoutOrder = 1

		local navReserved = UI.metrics.inputHeight + 16 + 30 + 4 * 3

		local navList = UI.create("ScrollingFrame", {
			Name = "NavList",
			Size = UDim2.new(1, -INSET * 2, 1, -(navReserved + INSET * 2)),
			LayoutOrder = 3,
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			ScrollingEnabled = true,
			ScrollSpeed = 38,
			SmoothScrollingEnabled = true,
			ScrollSmoothness = 18,
			ScrollBarThickness = 5,
			ScrollBarImageColor3 = colors.subtext,
			ScrollBarImageTransparency = 0.4,
			ScrollBarAutoHide = true,
			ClipsDescendants = true,
			Active = true,
		}, sidebar)
		list(navList, { Padding = UDim.new(0, 3) })

		local logoutButton = UI.button(sidebar, "Log out", ORIGIN, UDim2.new(1, -INSET * 2, 0, 30), function()
			performLogout(shared.CurrentSession)
		end, {
			color = colors.panel,
			hoverColor = colors.hover,
			pressedColor = colors.pressed,
			textColor = colors.error,
			textSize = tokens.type.small,
			radius = tokens.radius.sm,
			border = false,
			paddingX = 32,
		})
		logoutButton.LayoutOrder = 4

		local logoutIcon = UI.image(logoutButton, ICONS.power, UDim2.fromOffset(9, 8), UDim2.fromOffset(14, 14))
		logoutIcon.ImageColor3 = colors.error

		pad(contentPanel, 24, 16, 16, 16)

		local scroller = UI.create("ScrollingFrame", {
			Name = "SettingsScroller",
			Size = UDim2.new(1, -40, 1, -32),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasPosition = Vector2.new(0, 0),
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollingDirection = Enum.ScrollingDirection.Y,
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
		}, contentPanel)

		pad(scroller, 0, 4, 8, 4)
		local scrollLayout = list(scroller, { Padding = UDim.new(0, 24) })

		local pendingScroll
		scrollLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
			if pendingScroll then
				scroller.CanvasPosition = pendingScroll
				pendingScroll = nil
			end
		end)

		local navItems = {}
		local groupLabels = {}
		local selectedCategory = categories[1]
		local renderCategory

		local function updateNavigation()
			for _, nav in ipairs(navItems) do
				local selected = nav.category == selectedCategory

				nav.record.color = selected and colors.surface or colors.panel
				nav.record.defaultColor = nav.record.color
				nav.record.hoverColor = colors.hover
				nav.record.defaultHoverColor = colors.hover

				nav.button.BackgroundColor3 = nav.record.color
				nav.label.TextColor3 = selected and colors.text or colors.subtext
				nav.icon.ImageColor3 = selected and colors.text or colors.subtext
			end
		end

		local function rowHeight(row)
			return row.description and 64 or 50
		end

		local function controlWidth(row)
			if row.kind == "switch" then
				return 34
			elseif row.kind == "dropdown" then
				return row.width or 152
			elseif row.kind == "input" then
				return row.width or 166
			elseif row.kind == "color" then
				return 152
			elseif row.kind == "button" then
				return row.width or 90
			elseif row.kind == "value" then
				return row.valueWidth or 220
			end

			return 0
		end

		local function controlHeight(row)
			if row.kind == "switch" then
				return UDim.new(0, 18)
			elseif row.kind == "dropdown" then
				return UDim.new(0, UI.metrics.inputHeight)
			elseif row.kind == "button" then
				return UDim.new(0, UI.metrics.buttonHeight)
			end

			return UDim.new(1, 0)
		end

		local function createText(rowFrame, row)
			local text = box(rowFrame, UDim2.new(1, -(controlWidth(row) + 56), 0, 0), {
				Name = "Text",
				LayoutOrder = 1,
				AutomaticSize = Enum.AutomaticSize.Y,
			})
			list(text, { Padding = UDim.new(0, 2) })

			local title = UI.label(text, row.title, ORIGIN, UDim2.new(1, 0, 0, 18), tokens.type.body, colors.text)
			title.LayoutOrder = 1
			title.TextXAlignment = Enum.TextXAlignment.Left

			if row.description then
				local description =
					UI.label(text, row.description, ORIGIN, UDim2.new(1, 0, 0, 0), tokens.type.caption, colors.subtext)

				description.LayoutOrder = 2
				description.AutomaticSize = Enum.AutomaticSize.Y
				description.TextXAlignment = Enum.TextXAlignment.Left
				description.TextYAlignment = Enum.TextYAlignment.Top
				description.TextWrapped = true
			end
		end

		local controlValues = {}
		local function readRowValue(row)
			if row.getValue then
				return row.getValue()
			end
			return Preferences.get(row.key)
		end

		local function writeRowValue(row, value)
			if row.setValue then
				return row.setValue(value)
			end
			return Preferences.set(row.key, value)
		end

		local closeColorPicker

		local function createColorControl(holder, row)
			local inputHeight = UI.metrics.inputHeight
			local swatch, swatchRecord, picker, pending
			local saveSerial = 0

			local group = box(holder, UDim2.fromOffset(152, inputHeight))
			local field = UI.input(group, "#RRGGBB", ORIGIN, UDim2.fromOffset(88, inputHeight), {
				text = CodeTheme.toHex(CodeTheme.color(row.colorName)),
				maxLength = 7,
				focusColor = colors.focus,
			})

			local function reflect()
				if not UI.isAlive(swatch) then
					return
				end
				local color = CodeTheme.color(row.colorName)
				field.Text = CodeTheme.toHex(color)
				swatch.BackgroundColor3 = color
				swatchRecord.color = color
				swatchRecord.defaultColor = color
				swatchRecord.hoverColor = color
				swatchRecord.defaultHoverColor = color
				swatchRecord.pressedColor = color
			end

			local function store(value)
				saveSerial += 1
				pending = nil
				controlValues[row.key] = value
				if Preferences.get(row.key) ~= value then
					Preferences.set(row.key, value)
				end
				reflect()
			end

			local function storeSoon(value)
				saveSerial += 1
				pending = value
				local serial = saveSerial
				task.delay(0.1, function()
					if serial == saveSerial and pending then
						store(pending)
					end
				end)
			end

			local function closePicker()
				if picker then
					local closing = picker
					picker = nil
					closeColorPicker = nil
					closing:Destroy()
					if pending then
						store(pending)
					end
				end
			end
			table.insert(dropdowns, { Close = closePicker })

			local function openPicker()
				if picker then
					closePicker()
					return
				end
				if closeColorPicker then
					closeColorPicker()
				end
				closeColorPicker = closePicker

				local original = Preferences.get(row.key)
				local size = UI.colorPickerSize()
				local overlay = UI.widgetOverlay()
				local window = overlay.AbsoluteSize
				local position = swatch.AbsolutePosition
				picker = UI.colorPicker(
					overlay,
					UDim2.fromOffset(
						math.clamp(position.X - size.X.Offset - 8, 0, math.max(0, window.X - size.X.Offset)),
						math.clamp(position.Y, 0, math.max(0, window.Y - size.Y.Offset))
					),
					size,
					CodeTheme.color(row.colorName),
					function(color)
						storeSoon(CodeTheme.toHex(color))
					end,
					{
						onConfirm = closePicker,
						onCancel = function()
							store(original)
							closePicker()
						end,
					}
				)
				picker.Visible = true
			end

			local _
			swatch, _, swatchRecord = UI.button(
				group,
				"",
				UDim2.fromOffset(94, 0),
				UDim2.fromOffset(26, inputHeight),
				openPicker,
				{ radius = tokens.radius.xs, border = true, accessibleLabel = row.title }
			)
			reflect()

			field.FocusLost:Connect(function()
				local color = CodeTheme.parseHex(field.Text)
				if color and CodeTheme.toHex(color) ~= CodeTheme.toHex(CodeTheme.color(row.colorName)) then
					closePicker()
					store(CodeTheme.toHex(color))
				else
					reflect()
				end
			end)

			local reset = UI.iconButton(
				group,
				"builtin://global-icons/x.svg",
				UDim2.fromOffset(126, 0),
				UDim2.fromOffset(26, inputHeight),
				function()
					closePicker()
					store("")
				end,
				{ iconSize = 12 }
			)
			UI.tooltip(reset, "Use the theme color", { placement = "below" })
		end

		local function createControl(rowFrame, row)
			if row.key then
				controlValues[row.key] = readRowValue(row)
			end
			local width = controlWidth(row)
			local height = controlHeight(row)

			local holder = box(rowFrame, UDim2.new(0, width, height.Scale, height.Offset), {
				Name = "Control",
				LayoutOrder = 2,
			})

			list(holder, {
				FillDirection = Enum.FillDirection.Horizontal,
				HorizontalAlignment = Enum.HorizontalAlignment.Right,
				VerticalAlignment = Enum.VerticalAlignment.Center,
			})

			if row.kind == "switch" then
				UI.switch(holder, ORIGIN, readRowValue(row) == true, function(value)
					controlValues[row.key] = value
					local saved = writeRowValue(row, value)
					if saved == false then
						renderCategory(selectedCategory, true)
					end
				end, {
					width = 34,
					height = 18,
					accessibleLabel = row.title or row.key or "Setting",
					enabledColor = colors.accent,
					disabledColor = colors.input,
				})

				return
			end

			if row.kind == "dropdown" then
				if row.key == "theme" then
					row.items = UI.getThemes()
				end
				if row.key == "language" then
					row.items = UI.getLanguages()
				end
				local enabled = row.disabledKey == nil or not Preferences.get(row.disabledKey)

				local dropdown
				local label
				local controller

				dropdown, label, controller = UI.dropdown(
					holder,
					readRowValue(row),
					ORIGIN,
					UDim2.fromOffset(width, UI.metrics.inputHeight),
					"builtin://global-icons/chevron-down.svg",
					{
						items = dropdownItems(row.items),
						format = row.format,
						showSearch = false,
						menuWidth = width,
						maxVisibleItems = 8,
						color = colors.input,
						hoverColor = colors.hover,
						pressedColor = colors.pressed,
						textColor = colors.subtext,
						menuColor = colors.panelRaised,
						borderColor = colors.border,
						borderTransparency = 1,
						radius = tokens.radius.sm,
						textSize = tokens.type.small,
						menuParent = UI.contextMenuOverlay(),
						backdrop = true,
						backdropBlur = 14,
						backdropTransparency = 0.88,
						menuPosition = function()
							local position = dropdown.AbsolutePosition
							local size = dropdown.AbsoluteSize

							return UDim2.fromOffset(math.floor(position.X), math.floor(position.Y + size.Y + 2))
						end,
						onChanged = function(value)
							controlValues[row.key] = value
							local saved = writeRowValue(row, value)
							if saved == false then
								renderCategory(selectedCategory, true)
							end
						end,
					}
				)

				table.insert(dropdowns, controller)

				if not enabled then
					controller.record.enabled = false
					controller.record.color = colors.input
					dropdown.Active = false
					dropdown.BackgroundColor3 = colors.input
					dropdown.BackgroundTransparency = 0.25
					label.TextColor3 = colors.muted
				end

				return
			end

			if row.kind == "color" then
				createColorControl(holder, row)
				return
			end

			if row.kind == "input" then
				local input = UI.input(holder, "", ORIGIN, UDim2.fromOffset(width, UI.metrics.inputHeight), {
					text = tostring(readRowValue(row) or ""),
					maxLength = row.valueType == "string" and 4096 or 32,
					focusColor = colors.focus,
				})
				input.FocusLost:Connect(function()
					local value = input.Text
					if row.valueType == "number" then
						value = tonumber(value)
						if value == nil then
							UI.toast("native-plugin-setting", {
								type = "error",
								title = "Invalid setting value",
								message = "Enter a valid number.",
							})
							renderCategory(selectedCategory, true)
							return
						end
					end
					local saved = writeRowValue(row, value)
					if saved == false then
						renderCategory(selectedCategory, true)
					end
				end)
				return
			end

			if row.kind == "button" then
				UI.button(
					holder,
					row.buttonText or "Open",
					ORIGIN,
					UDim2.fromOffset(width, UI.metrics.buttonHeight),
					row.callback,
					{
						color = colors.input,
						hoverColor = colors.hover,
						pressedColor = colors.pressed,
						textColor = row.danger and colors.error or colors.text,
						textSize = tokens.type.small,
						radius = tokens.radius.sm,
						border = false,
						paddingX = tokens.space.md,
					}
				)

				return
			end

			if row.kind == "value" then
				local value = UI.label(
					holder,
					tostring(row.value or ""),
					ORIGIN,
					UDim2.fromScale(1, 1),
					tokens.type.small,
					colors.subtext
				)

				value.TextXAlignment = Enum.TextXAlignment.Right
				value.TextYAlignment = Enum.TextYAlignment.Center
			end
		end

		local function createRow(card, row, order)
			local rowFrame = box(card, UDim2.new(1, 0, 0, rowHeight(row)), {
				Name = "Row",
				LayoutOrder = order,
				AutomaticSize = Enum.AutomaticSize.Y,
			})

			pad(rowFrame, 18, 12, 18, 12)
			list(rowFrame, {
				FillDirection = Enum.FillDirection.Horizontal,
				VerticalAlignment = Enum.VerticalAlignment.Center,
				Padding = UDim.new(0, 24),
			})

			createText(rowFrame, row)
			createControl(rowFrame, row)
		end

		local function createSection(section, order)
			local sectionFrame = box(scroller, UDim2.new(1, -8, 0, 0), {
				Name = "Section",
				LayoutOrder = order,
				AutomaticSize = Enum.AutomaticSize.Y,
			})
			list(sectionFrame, { Padding = UDim.new(0, 6) })

			local sectionTitle = UI.label(
				sectionFrame,
				section.title,
				ORIGIN,
				UDim2.new(1, 0, 0, 26),
				tokens.type.heading or tokens.type.body,
				colors.text
			)
			sectionTitle.LayoutOrder = 1
			sectionTitle.TextXAlignment = Enum.TextXAlignment.Left
			pad(sectionTitle, 16, 0, 4, 0)

			local card = UI.card(sectionFrame, ORIGIN, UDim2.new(1, 0, 0, 0), {
				color = colors.surface,
				radius = tokens.radius.md,
				border = true,
				borderColor = colors.border,
				borderTransparency = 0.7,
			})
			card.LayoutOrder = 2
			card.AutomaticSize = Enum.AutomaticSize.Y

			pad(card, 0, 4, 0, 4)
			list(card, { HorizontalAlignment = Enum.HorizontalAlignment.Center })

			for index, row in ipairs(section.rows) do
				createRow(card, row, index * 2 - 1)

				if index < #section.rows then
					local separator = UI.separator(card, ORIGIN, UDim2.new(1, -36, 0, 1), colors.border)

					separator.LayoutOrder = index * 2
					separator.BackgroundTransparency = 0.5
				end
			end
		end

		local function layoutNavigation(autoselect)
			local query = string.lower(search.Text or "")
			local firstMatch
			local selectedVisible = false
			local groupVisible = {}

			for _, nav in ipairs(navItems) do
				local matches = query == ""
					or (
						string.find(string.lower(nav.category.name), query, 1, true) ~= nil
						or string.find(string.lower(UI.translate(nav.category.name)), query, 1, true) ~= nil
					)

				nav.button.Visible = matches

				if matches then
					groupVisible[nav.group] = true
				end

				if matches then
					firstMatch = firstMatch or nav.category

					if nav.category == selectedCategory then
						selectedVisible = true
					end
				end
			end

			for group, groupLabel in pairs(groupLabels) do
				groupLabel.Visible = groupVisible[group] == true
			end

			if autoselect and not selectedVisible and firstMatch then
				renderCategory(firstMatch)
			end
		end

		renderCategory = function(category, keepScroll)
			pendingScroll = keepScroll and scroller.CanvasPosition or nil
			selectedCategory = category

			closeDropdowns()
			clearKeepingLayout(scroller)

			if category.refresh then
				category.sections = category.refresh()
			end

			if category.themeEditor then
				BuildThemeEditor(scroller)
			else
				-- Restore automatic scrolling on regular Settings pages.
				scroller.CanvasSize = UDim2.new()
				scroller.AutomaticCanvasSize = Enum.AutomaticSize.Y
				for index, section in ipairs(category.sections) do
					createSection(section, index)
				end
			end

			if not keepScroll then
				scroller.CanvasPosition = Vector2.new(0, 0)
			end

			updateNavigation()
		end

		local navOrder = 0
		local lastGroup

		for _, category in ipairs(categories) do
			local group = groupOf(category)

			if group ~= lastGroup then
				lastGroup = group
				navOrder = navOrder + 1

				local groupLabel =
					UI.label(navList, group, ORIGIN, UDim2.new(1, 0, 0, 24), tokens.type.caption, colors.muted)
				groupLabel.LayoutOrder = navOrder
				groupLabel.TextXAlignment = Enum.TextXAlignment.Left
				pad(groupLabel, 8, 0, 0, 0)

				groupLabels[group] = groupLabel
			end

			local button, label, record = UI.button(navList, category.name, ORIGIN, UDim2.new(1, 0, 0, 30), function()
				renderCategory(category)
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
			navOrder = navOrder + 1
			button.LayoutOrder = navOrder

			local icon = UI.image(button, category.icon, UDim2.fromOffset(9, 8), UDim2.fromOffset(14, 14))
			icon.ImageColor3 = colors.subtext

			table.insert(navItems, {
				category = category,
				button = button,
				label = label,
				record = record,
				icon = icon,
				group = group,
			})
		end

		scroller:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
			local active = shared.activeDropdown

			if not active then
				return
			end

			for _, controller in ipairs(dropdowns) do
				if active.controller == controller then
					controller:Close()
					return
				end
			end
		end)

		search.TextChanged:Connect(function()
			layoutNavigation(true)
		end)

		search.FocusLost:Connect(function()
			layoutNavigation(true)
		end)

		local settingsConnection = Preferences.Changed:Connect(function()
			task.defer(function()
				if UI.isAlive(scroller) and isSettingsVisible() then
					for _, section in ipairs(selectedCategory.sections) do
						for _, row in ipairs(section.rows) do
							if row.key and not row.getValue and controlValues[row.key] ~= Preferences.get(row.key) then
								renderCategory(selectedCategory, true)
								return
							end
						end
					end
				end
			end)
		end)
		scroller.Destroying:Connect(function()
			settingsConnection:Disconnect()
		end)

		layoutNavigation(false)
		renderCategory(selectedCategory)

		return function()
			if selectedCategory.refresh and UI.isAlive(scroller) then
				renderCategory(selectedCategory, true)
			end
		end
	end

	-- Embedded mode: no profile button, no window. Build the settings straight into `parent`.
	if embedded then
		settingsPage = parent
		settingsOpen = true

		return buildSettings(settingsPage)
	end

	local function ensureWindow()
		if settingsWindow then
			return
		end

		local screen = workspace:GetWindowDimensions()
		local screenWidth = screen and screen.X or 960
		local screenHeight = screen and screen.Y or 720
		local width = math.clamp(screenWidth - 120, 660, 820)
		local height = math.clamp(screenHeight - 120, 500, 620)
		local position = UDim2.fromOffset(
			math.max(0, math.floor((screenWidth - width) / 2)),
			math.max(0, math.floor((screenHeight - height) / 2))
		)

		local panel, content = UI.window("MatrixSettings", position, UDim2.fromOffset(width, height), "Settings", {
			closable = true,
			onClose = function(window)
				closeDropdowns()
				window.Visible = false
				settingsOpen = false
			end,
		})

		panel.Parent = UI.widgetOverlay()
		panel.Visible = false

		settingsWindow = panel
		settingsPage = content
	end

	local function open()
		local session = shared.CurrentSession

		if not session then
			return
		end

		ensureWindow()

		if settingsOpen then
			settingsWindow.Visible = true
			return
		end

		buildSettings(settingsPage)

		settingsOpen = true
		settingsWindow.Visible = true
	end

	profileButton, _, image = UI.iconButton(
		parent,
		"builtin://icons/Player.svg",
		UDim2.new(1, -5, 0, 5),
		UDim2.fromOffset(25, 25),
		function()
			if shared.CurrentSession then
				open()
				return
			end

			Auth.Login({
				onSuccess = function(session)
					shared.CurrentSession = session

					if tooltip then
						tooltip:SetText((type(session.displayName) == "string" and session.displayName ~= "" and session.displayName) or session.username or session.userId)
					end

					task.spawn(function()
						SetImage(session, image)
					end)
				end,
			})
		end
	)

	image.Size = UDim2.new(1, 0, 1, 0)
	image.AnchorPoint = Vector2.new(0.5, 0.5)
	profileButton.ClipsDescendants = true
	image.Position = UDim2.new(0.5, 0, 0.5, 0)

	local session = shared.CurrentSession

	tooltip = UI.tooltip(profileButton, session and ((type(session.displayName) == "string" and session.displayName ~= "" and session.displayName) or session.username or session.userId) or "Not logged in", {
		placement = "below",
		hoverDelay = 0.35,
	})

	if session then
		SetImage(session, image)
	end

	profileButton.AnchorPoint = Vector2.new(1, 0)
end
