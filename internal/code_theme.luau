local UI = require("@internal/editor_ui")
local Preferences = require("@internal/preferences")

local CodeTheme = {}

local FONT_ROOT = "builtin://fonts/"

CodeTheme.ThemeDefault = "Theme Default"
CodeTheme.ChooseFile = "Choose File..."
CodeTheme.MinTextSize = 8
CodeTheme.MaxTextSize = 40

CodeTheme.fonts = {
	{ value = CodeTheme.ThemeDefault, label = CodeTheme.ThemeDefault },
	{ value = FONT_ROOT .. "JetBrainsMono-Regular.ttf", label = "JetBrains Mono" },
	{ value = FONT_ROOT .. "GoogleSansCode-Regular.ttf", label = "Google Sans Code" },
	{ value = FONT_ROOT .. "RobotoMono-Regular.ttf", label = "Roboto Mono" },
	{ value = FONT_ROOT .. "IBMPlexMono-Regular.ttf", label = "IBM Plex Mono" },
	{ value = FONT_ROOT .. "DMMono-Regular.ttf", label = "DM Mono" },
	{ value = FONT_ROOT .. "SpaceMono-Regular.ttf", label = "Space Mono" },
	{ value = FONT_ROOT .. "Inconsolata-Regular.ttf", label = "Inconsolata" },
	{ value = CodeTheme.ChooseFile, label = CodeTheme.ChooseFile },
}

CodeTheme.colors = {
	{ name = "background", label = "Background", token = "canvas" },
	{ name = "text", label = "Text", token = "syntaxPlain" },
	{ name = "keyword", label = "Keywords", token = "accent" },
	{ name = "global", label = "Globals", token = "syntaxLocal" },
	{ name = "type", label = "Types", token = "syntaxType" },
	{ name = "string", label = "Strings", token = "success" },
	{ name = "number", label = "Numbers", token = "warning" },
	{ name = "comment", label = "Comments", token = "muted" },
	{ name = "operator", label = "Operators", token = "subtext" },
	{ name = "bracket1", label = "Brackets, Level 1", dark = "#FFD700", light = "#0431FA" },
	{ name = "bracket2", label = "Brackets, Level 2", dark = "#DA70D6", light = "#319331" },
	{ name = "bracket3", label = "Brackets, Level 3", dark = "#179FFF", light = "#7B3814" },
	{ name = "cursor", label = "Cursor", token = "text" },
	{ name = "selection", label = "Selection", token = "selection" },
	{ name = "lineNumber", label = "Line Numbers", token = "muted" },
}

local byName = {}
for _, entry in ipairs(CodeTheme.colors) do
	entry.key = "editorColor." .. entry.name
	byName[entry.name] = entry
end

function CodeTheme.toHex(color)
	local function channel(value)
		return math.clamp(math.floor(value * 255 + 0.5), 0, 255)
	end
	return string.format("#%02X%02X%02X", channel(color.R), channel(color.G), channel(color.B))
end

function CodeTheme.parseHex(value)
	local r, g, b = string.match(tostring(value), "^%s*#?(%x%x)(%x%x)(%x%x)%s*$")
	if r == nil then
		return nil
	end
	return Color3.fromRGB(tonumber(r, 16), tonumber(g, 16), tonumber(b, 16))
end

function CodeTheme.isLight()
	local panel = UI.tokens.color.panel or UI.tokens.color.canvas or Color3.new(0, 0, 0)
	return panel.R * 0.2126 + panel.G * 0.7152 + panel.B * 0.0722 > 0.45
end

function CodeTheme.isEditorKey(key)
	return key == "editorFont" or string.sub(key, 1, 12) == "editorColor."
end

function CodeTheme.override(name)
	return CodeTheme.parseHex(Preferences.get(byName[name].key))
end

function CodeTheme.color(name)
	local entry = byName[name]
	local color = CodeTheme.override(name)
	if color == nil and entry.token then
		color = UI.tokens.color[entry.token]
	end
	return color or CodeTheme.parseHex(CodeTheme.isLight() and entry.light or entry.dark or "#CCCCCC")
end

function CodeTheme.overrides()
	local result = {}
	for _, entry in ipairs(CodeTheme.colors) do
		local color = CodeTheme.override(entry.name)
		if color then
			result[entry.name] = CodeTheme.toHex(color)
		end
	end
	return result
end

function CodeTheme.resetColors()
	for _, entry in ipairs(CodeTheme.colors) do
		if Preferences.get(entry.key) ~= "" then
			Preferences.set(entry.key, "")
		end
	end
end

function CodeTheme.font()
	local font = Preferences.get("editorFont")
	if font == "" or font == CodeTheme.ThemeDefault then
		return nil
	end
	return font
end

function CodeTheme.fontLabel(value)
	for _, entry in ipairs(CodeTheme.fonts) do
		if entry.value == value then
			return entry.label
		end
	end
	return string.match(tostring(value), "([^/\\]+)$") or tostring(value)
end

function CodeTheme.chooseFont()
	task.spawn(function()
		local ok, path = pcall(function()
			return game:GetService("DialogService"):PickFile()
		end)
		if ok and not path then
			return
		end
		local extension = ok and string.lower(string.match(path, "%.(%w+)$") or "")
		if extension ~= "ttf" and extension ~= "otf" then
			UI.toast("code-editor-font", {
				type = "error",
				title = "Code font",
				message = ok and "Choose a .ttf or .otf font file." or "Could not open the file picker.",
			})
			return
		end
		Preferences.set("editorFont", path)
	end)
end

return CodeTheme
