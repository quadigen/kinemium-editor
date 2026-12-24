local Editor = game:GetService("Studio")

local defaults = {
	theme = "Dark",
	language = "en-us",
	appearanceFont = "Theme Default",
	appearanceCorners = "Theme Default",
	appearanceDensity = "Theme Default",
	appearanceTextSize = "Theme Default",
	widgetBackdrops = false,
	allowThemeCode = false,
	monochrome = false,
	reduceMotion = false,
	pageZoom = "100%",
	resolution = "Automatic",
	restoreSession = false,
	autoSave = true,
	autoSaveInterval = "1 minute",
	confirmExit = true,
	unfocusedFPS = "10 FPS",
	focusRecoveryDelay = "Instant",
	vsync = true,
	maxFPS = "Unlimited",
	rendererBackend = "Vulkan",
	potato = false,
	showStartPage = true,
	hour24 = true,
	dateFormat = "19 Oct 2026",
	enterNewline = true,
	tabSpaces = true,
	tabSize = "4",
	editorTextSize = 14,
	editorFont = "Theme Default",
	smoothCaret = true,
	lineNumbers = true,
	relativeLineNumbers = false,
	wordWrap = false,
	minimap = true,
	highlightCurrentLine = true,
	bracketMatching = true,
	autoIndent = true,
	autoClosingBrackets = true,
	autoClosingQuotes = true,
	autocomplete = true,
	parameterHints = true,
	hoverDocumentation = true,
	diagnostics = true,
	formatOnSave = true,
	restoreLayout = true,
	showStatusBar = true,
	showToolbar = true,
	showExplorer = true,
	showAllExplorerServices = false,
	showProperties = true,
	showOutput = true,
	viewportGrid = true,
	viewportAxes = true,
	viewportGizmos = true,
	moveMagnetSnap = true,
	moveMagnetDistance = "0.5",
	moveGridSnap = false,
	moveGridSize = "1",
	rotationGridSnap = true,
	rotationGridSize = "30",
	viewportSelectionOutline = true,
	viewportCameraControls = true,
	showRecentProjects = true,
	confirmDelete = true,
	confirmDeleteObjects = false,
	showFileExtensions = true,
	reopenLastProject = false,
	playtestMode = "Local Server",
	playtestHeadlessServer = false,
	playtestHeadlessClient = false,
	playtestSingleplayer = false,
	playtestPauseOnError = false,
	playtestOutput = true,
	playtestClearOutput = false,
	playtestAddress = "127.0.0.1",
	playtestPort = 1234,
	playtestMapPath = "",
	playtestClientCount = 1,
	enableKeyboardShortcuts = true,
	vimMode = false,
	developerMode = false,
	debugLabels = false,
	verboseLogging = false,
	showPerformanceStats = true,
	profilerEnabled = false,
}

local Preferences = { Changed = Editor.SettingChanged }

function Preferences.get(key)
	local default = defaults[key]
	if string.sub(key, 1, 5) == "dock." or (key == "lastProject" or key == "sessionProject") then
		default = ""
	elseif string.sub(key, 1, 12) == "editorColor." then
		default = ""
	end
	local value = Editor:GetSetting(key, default)
	if type(value) == type(default) then
		return value
	end
	return default
end

function Preferences.set(key, value)
	Editor:SetSetting(key, value)
end

function Preferences.observe(key, callback)
	local function update(changed)
		if changed == key then
			callback(Preferences.get(key))
		end
	end
	update(key)
	return Editor.SettingChanged:Connect(update)
end

return Preferences
