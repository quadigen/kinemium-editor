-- The Settings > Themes token editor. Controls are built from the shared UI library.
local UI = require("@internal/editor_ui")
local Preferences = require("@internal/preferences")
local Dialog = game:GetService("DialogService")
local Filesystem = require("@internal/filesystem_async")
local TextService = game:GetService("TextService")
local BackgroundBundle = require("@internal/theme_background_bundle")

local colors = UI.tokens.color
local FONT_CHOICES = {
	{ label = "Montserrat", path = "builtin://fonts/Montserrat-Regular.ttf" },
	{ label = "Roboto", path = "builtin://fonts/Roboto-Regular.ttf" },
	{ label = "Source Sans 3", path = "builtin://fonts/SourceSans3-Regular.ttf" },
	{ label = "Nunito", path = "builtin://fonts/Nunito-Regular.ttf" },
	{ label = "Ubuntu", path = "builtin://fonts/Ubuntu-Regular.ttf" },
	{ label = "Arimo", path = "builtin://fonts/Arimo-Regular.ttf" },
	{ label = "Google Sans Code", path = "builtin://fonts/GoogleSansCode-Regular.ttf" },
	{ label = "Roboto Mono", path = "builtin://fonts/RobotoMono-Regular.ttf" },
}

local WEIGHT_CHOICES = {
	"Thin",
	"ExtraLight",
	"Light",
	"Regular",
	"Medium",
	"SemiBold",
	"Bold",
	"ExtraBold",
	"Heavy",
}
local STYLE_CHOICES = { "Normal", "Italic" }

local sourceName = Preferences.get("theme")
if not UI.getThemeSpec(sourceName) then
	sourceName = "Dark"
end
local draft = UI.getThemeSpec(sourceName)
local draftName = UI.isCustomTheme(sourceName) and sourceName or (sourceName .. " Custom")
local selectedSaved = UI.isCustomTheme(sourceName) and sourceName or nil
local errorSerial = 0

local function notify(message, success)
	errorSerial += 1
	UI.toast("theme-editor-" .. errorSerial, {
		title = success and "Theme saved" or "Theme editor",
		message = tostring(message),
		type = success and "success" or "error",
	})
end

local function toHex(value)
	return string.format(
		"#%02X%02X%02X",
		math.floor(value.R * 255 + 0.5),
		math.floor(value.G * 255 + 0.5),
		math.floor(value.B * 255 + 0.5)
	)
end

local function fromHex(value)
	local r, g, b = tostring(value):match("^#?(%x%x)(%x%x)(%x%x)$")
	if r then
		return Color3.fromRGB(tonumber(r, 16), tonumber(g, 16), tonumber(b, 16))
	end
	return nil
end

local function cleanFileName(value)
	local base = tostring(value):gsub("[^%w_-]", "_"):sub(1, 60)
	return base ~= "" and base or "kinemium-theme"
end

-- Explicitly applying a designed theme should show its authored tokens, not
-- an older independent appearance override left active in General settings.
local function useThemeDefaults()
	for _, key in ipairs({
		"appearanceFont",
		"appearanceCorners",
		"appearanceDensity",
		"appearanceTextSize",
	}) do
		if Preferences.get(key) ~= "Theme Default" then
			Preferences.set(key, "Theme Default")
		end
	end
end

-- Return one root hosted inside the Settings scroller. All children are disposed
-- when the user navigates away; no persistent overlay or per-frame UI update.
return function(scroller)
	local root = UI.frame(scroller, UDim2.fromOffset(0, 0), UDim2.new(1, -8, 0, 0), colors.panel)
	root.BackgroundTransparency = 1
	root.LayoutOrder = 1
	-- The canvas is measured explicitly below; AutomaticSize would fight it.

	local currentTheme = Preferences.get("theme")
	if currentTheme ~= sourceName and UI.getThemeSpec(currentTheme) then
		sourceName = currentTheme
		draft = UI.getThemeSpec(currentTheme)
		selectedSaved = UI.isCustomTheme(currentTheme) and currentTheme or nil
		draftName = selectedSaved or (currentTheme .. " Custom")
	end

	local dropdowns = {}
	local selectedComponent = nil
	local disposed = false
	local rebuild
	local rebuildSerial = 0
	local picker
	local sections = {}
	local sectionByCard = {}
	local collapsedSections = {
		["Share Themes"] = true,
		["Typography"] = true,
		["Component Layout"] = true,
		["Custom Components"] = true,
		["Window Background"] = true,
		["Widget Backdrop"] = true,
		["Color Tokens"] = true,
		["Spacing Tokens"] = true,
		["Corner Radii"] = true,
		["Text Sizes"] = true,
	}
	local sectionGap = UI.tokens.space.lg
	local rowGap = UI.tokens.space.xs
	local valueWidth = 220
	local valueInset = valueWidth + 8

	-- This engine doesn't reliably include nested AutomaticSize frames in a
	-- ScrollingFrame's automatic canvas bounds. Measure the sections ourselves.
	scroller.AutomaticCanvasSize = Enum.AutomaticSize.None
	scroller.ScrollingEnabled = true
	scroller.ScrollingDirection = Enum.ScrollingDirection.Y
	-- Enter the Themes page from its header, never from a previous category's
	-- retained scroll offset. Rebuilding within this page preserves scroll.
	scroller.CanvasPosition = Vector2.new(0, 0)

	local function updateCanvas()
		local height = 12 + math.max(0, #sections - 1) * sectionGap
		for _, meta in ipairs(sections) do
			height += meta.frame.Size.Y.Offset
		end
		root.Size = UDim2.new(1, -16, 0, height)
		scroller.CanvasSize = UDim2.new(0, 0, 0, height + 20)
	end

	local function sectionBodyHeight(meta)
		local height = UI.tokens.space.md * 2 + meta.cardHeight
		if meta.description then
			height += (meta.descriptionHeight or 18) + rowGap
		end
		return height
	end

	local function measureSection(meta)
		meta.card.Size = UDim2.new(1, 0, 0, meta.cardHeight)

		local bodyHeight = sectionBodyHeight(meta)
		if bodyHeight ~= meta.bodyHeight then
			meta.bodyHeight = bodyHeight
			meta.controller:SetBodyHeight(bodyHeight)
		end

		updateCanvas()
	end

	local function section(title, description)
		local meta = {
			description = description ~= nil,
			descriptionHeight = 18,
			cardHeight = UI.tokens.space.sm * 2,
			count = 0,
			collapsed = collapsedSections[title] == true,
		}
		meta.bodyHeight = sectionBodyHeight(meta)

		local ready = false
		local frame, controller = UI.collapsible(root, title, UDim2.new(), UDim2.new(1, 0, 0, 24), {
			headerHeight = 24,
			bodyHeight = meta.bodyHeight,
			expanded = not meta.collapsed,
			headerColor = colors.panel,
			radius = UI.tokens.radius.md,
			onToggle = function(expanded)
				meta.collapsed = not expanded
				collapsedSections[title] = meta.collapsed
				if meta.collapsed and picker then
					picker:Destroy()
					picker = nil
				end
				if expanded and meta.measureHint then
					task.defer(meta.measureHint)
				end
			end,
			onHeightChanged = function()
				if ready and not disposed then
					updateCanvas()
				end
			end,
			build = function(body)
				meta.body = body
				UI.create("UIPadding", {
					PaddingTop = UDim.new(0, UI.tokens.space.md),
					PaddingBottom = UDim.new(0, UI.tokens.space.md),
				}, body)
				UI.create("UIListLayout", {
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, rowGap),
				}, body)

				if description then
					local hint = UI.label(
						body,
						description,
						UDim2.new(),
						UDim2.new(1, 0, 0, 18),
						UI.tokens.type.caption,
						colors.subtext
					)
					hint.LayoutOrder = 1
					hint.TextWrapped = true

					meta.measureHint = function()
						if disposed or not UI.isAlive(hint) then
							return
						end

						local width = hint.AbsoluteSize.X
						if width <= 0 then
							return
						end

						local ok, fullSize = pcall(function()
							return TextService:GetTextSize(
								description,
								UI.tokens.type.caption,
								UI.tokens.font.family,
								Vector2.new(100000, 10000)
							)
						end)
						if not ok or typeof(fullSize) ~= "Vector2" then
							return
						end

						local lineHeight = UI.tokens.type.caption + 4
						local lines = math.max(1, math.ceil(fullSize.X / width))
						local needed = lines * lineHeight

						if needed ~= meta.descriptionHeight then
							meta.descriptionHeight = needed
							hint.Size = UDim2.new(1, 0, 0, needed)
							meta.bodyHeight = sectionBodyHeight(meta)
							meta.controller:SetBodyHeight(meta.bodyHeight)
							if ready and not disposed then
								updateCanvas()
							end
						end
					end

					task.defer(meta.measureHint)
				end

				local card = UI.card(body, UDim2.new(), UDim2.new(1, 0, 0, meta.cardHeight), {
					color = colors.surface,
					radius = UI.tokens.radius.md,
					border = false,
				})
				card.BackgroundTransparency = 1
				card.LayoutOrder = description and 2 or 1
				UI.create("UIPadding", {
					PaddingTop = UDim.new(0, UI.tokens.space.sm),
					PaddingBottom = UDim.new(0, UI.tokens.space.sm),
					PaddingLeft = UDim.new(0, UI.tokens.space.md),
					PaddingRight = UDim.new(0, UI.tokens.space.md),
				}, card)
				UI.create("UIListLayout", {
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, rowGap),
				}, card)
				meta.card = card
			end,
		})

		meta.frame = frame
		meta.controller = controller
		ready = true
		table.insert(sections, meta)
		sectionByCard[meta.card] = meta
		updateCanvas()
		return meta.card
	end

	local function row(parent, label, order, height)
		local frame = UI.frame(parent, UDim2.new(), UDim2.new(1, 0, 0, height or 31), colors.surface)
		frame.BackgroundTransparency = 1
		frame.LayoutOrder = order

		local meta = sectionByCard[parent]
		if meta then
			meta.cardHeight += (height or 31) + (meta.count > 0 and rowGap or 0)
			meta.count += 1
			measureSection(meta)
		end
		if label then
			local name = UI.label(
				frame,
				label,
				UDim2.fromOffset(4, 5),
				UDim2.new(1, -(valueInset + 12), 0, 22),
				UI.tokens.type.small,
				colors.text
			)
			name.TextWrapped = false
			name.TextTruncate = Enum.TextTruncate.AtEnd
		end
		return frame
	end

	local function action(parent, text, x, width, onClick, danger)
		-- x is a pixel offset. Fractional positioning spread actions far apart
		-- and made them collide when the Settings window was resized.
		return UI.button(parent, text, UDim2.fromOffset(x, 3), UDim2.fromOffset(width, 26), onClick, {
			color = colors.input,
			hoverColor = colors.hover,
			textColor = danger and colors.error or colors.text,
			textSize = UI.tokens.type.small,
			radius = UI.tokens.radius.sm,
			border = false,
		})
	end

	local function dropdown(parent, current, options, changed)
		local items = {}
		for _, item in ipairs(options) do
			table.insert(items, { label = item.label or item, value = item.value or item })
		end
		local function display(value)
			for _, item in ipairs(items) do
				if item.value == value then
					return item.label
				end
			end
			return tostring(value or "")
		end
		local button, label, controller = UI.dropdown(
			parent,
			current,
			UDim2.new(1, -valueInset, 0, 3),
			UDim2.fromOffset(valueWidth, 25),
			"builtin://global-icons/chevron-down.svg",
			{
				items = items,
				showSearch = #items > 12,
				maxVisibleItems = 9,
				menuWidth = 200,
				menuParent = UI.contextMenuOverlay(),
				color = colors.input,
				hoverColor = colors.hover,
				borderColor = colors.border,
				radius = UI.tokens.radius.sm,
				textSize = UI.tokens.type.small,
				format = display,
				onChanged = changed,
			}
		)
		button.ClipsDescendants = true
		label.TextWrapped = false
		label.TextTruncate = Enum.TextTruncate.AtEnd
		table.insert(dropdowns, controller)
		return button
	end

	local function save()
		local ok, err = UI.saveCustomTheme(draftName, draft, draftName == sourceName and UI.isCustomTheme(sourceName))
		if not ok then
			notify(err, false)
			return false
		end
		sourceName = draftName
		selectedSaved = draftName
		useThemeDefaults()
		Preferences.set("theme", draftName)
		UI.setTheme(draftName, true)
		notify("Saved and applied " .. draftName, true)
		return true
	end

	local function performImport()
		task.spawn(function()
			local ok, path = pcall(function()
				return Dialog:PickFile()
			end)
			if disposed then
				return
			end
			if not ok then
				notify("Could not open the file picker", false)
				return
			end
			if not path then
				return
			end
			if not path:lower():match("%.json$") then
				notify("Choose a .json theme file", false)
				return
			end
			local readOK, data = pcall(function()
				return Filesystem:ReadFile(path)
			end)
			if not readOK or type(data) ~= "string" then
				notify("Unable to read the selected file", false)
				return
			end
			local unpacked, bundleError = BackgroundBundle.unpack(data, path)
			if not unpacked then
				notify(bundleError, false)
				return
			end
			local name, err = UI.importThemeJSON(unpacked)
			if not name then
				notify(err, false)
				return
			end
			sourceName, draftName, selectedSaved = name, name, name
			draft = UI.getThemeSpec(name)
			useThemeDefaults()
			Preferences.set("theme", name)
			UI.setTheme(name, true)
			notify("Imported and applied " .. name, true)
			if not disposed then
				task.defer(rebuild)
			end
		end)
	end

	local function performExport()
		-- Export saved themes only, so the filename always matches what is shared.
		if not selectedSaved or draftName ~= selectedSaved then
			notify("Save this theme before exporting it", false)
			return
		end
		local data, err = UI.exportThemeJSON(selectedSaved)
		if not data then
			notify(err, false)
			return
		end
		task.spawn(function()
			local packaged, packageError = BackgroundBundle.pack(data)
			if not packaged then
				notify(packageError, false)
				return
			end
			local ok, folder = pcall(function()
				return Dialog:PickFolder()
			end)
			if disposed then
				return
			end
			if not ok then
				notify("Could not open the folder picker", false)
				return
			end
			if not folder then
				return
			end
			local prefix = folder:sub(-1) == "/" and folder or folder .. "/"
			local basename = cleanFileName(selectedSaved)
			local path = prefix .. basename .. ".json"
			local index = 2
			local existsOK, exists = pcall(function()
				return Filesystem:PathExists(path)
			end)
			while existsOK and exists and index < 100 do
				path = prefix .. basename .. "-" .. index .. ".json"
				index += 1
				existsOK, exists = pcall(function()
					return Filesystem:PathExists(path)
				end)
			end
			if not existsOK or exists then
				notify("Cannot find a free export filename", false)
				return
			end
			local wrote, result = pcall(function()
				return Filesystem:WriteFileAtomic(path, packaged)
			end)
			if not wrote or result ~= true then
				notify("Could not write the theme JSON", false)
				return
			end
			notify("Exported to " .. path, true)
		end)
	end

	rebuild = function()
		if disposed then
			return
		end
		-- A rebuild briefly clears the scroll canvas. Remember the previous
		-- position before clearing, then restore it after the new bounds exist.
		local previousScrollY = scroller.CanvasPosition.Y
		rebuildSerial += 1
		local serial = rebuildSerial
		-- A newly applied theme can change the spacing tokens. Re-measure with
		-- the current values instead of reusing gaps from the previous theme.
		sectionGap = UI.tokens.space.lg
		rowGap = UI.tokens.space.xs
		for _, controller in ipairs(dropdowns) do
			if controller and controller.Close then
				controller:Close()
			end
		end
		dropdowns = {}
		if picker then
			picker:Destroy()
			picker = nil
		end
		sections = {}
		sectionByCard = {}
		UI.forgetButtons(root)
		UI.clear(root)
		UI.create("UIPadding", {
			PaddingTop = UDim.new(0, 12),
		}, root)
		UI.create("UIListLayout", {
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, UI.tokens.space.lg),
		}, root)

		local management = section("Theme Library", "Edit a preset, then save and apply it.")
		local sourceRow = row(management, "Source Theme", 1)
		local names = UI.getThemes()
		table.sort(names)
		dropdown(sourceRow, sourceName, names, function(name)
			sourceName = name
			draft = UI.getThemeSpec(name)
			selectedSaved = UI.isCustomTheme(name) and name or nil
			draftName = selectedSaved or (name .. " Custom")
			task.defer(rebuild)
		end)
		local nameRow = row(management, "Theme Name", 2)
		local nameInput = UI.input(
			nameRow,
			"Name your theme",
			UDim2.new(1, -valueInset, 0, 3),
			UDim2.fromOffset(valueWidth, 25),
			{ text = draftName, maxLength = 64 }
		)
		nameInput.FocusLost:Connect(function()
			draftName = nameInput.Text
		end)

		local controls = row(management, nil, 3, 33)
		action(controls, "Save & Apply", 0, 120, function()
			draftName = nameInput.Text
			if save() then
				task.defer(rebuild)
			end
		end)
		action(controls, "Restore Source", 128, 122, function()
			draft = UI.getThemeSpec(sourceName)
			selectedSaved = UI.isCustomTheme(sourceName) and sourceName or nil
			task.defer(rebuild)
		end)
		action(controls, "Delete Saved", 258, 109, function()
			if not UI.isCustomTheme(sourceName) then
				notify("Only saved custom themes can be deleted", false)
				return
			end
			UI.confirm("Delete Theme", "Delete the saved theme '" .. sourceName .. "'?", function()
				local ok, err = UI.deleteCustomTheme(sourceName)
				if not ok then
					notify(err, false)
					return
				end
				sourceName, draftName, selectedSaved = "Dark", "Dark Custom", nil
				draft = UI.getThemeSpec("Dark")
				notify("Theme deleted", true)
				task.defer(rebuild)
			end)
		end, true)

		local exchange = section("Share Themes", "Import or export a theme JSON file.")
		local exchangeRow = row(exchange, nil, 1, 34)
		action(exchangeRow, "Import JSON", 0, 130, performImport)
		action(exchangeRow, "Export JSON", 138, 130, performExport)

		local fontSection = section(
			"Typography",
			"Font family, weight, style, and sizes. Project fonts imported with the Fonts Library can be used by path."
		)
		local fontOptions = {}
		local currentFont = FONT_CHOICES[1].path
		local isBuiltinFont = false
		for _, choice in ipairs(FONT_CHOICES) do
			table.insert(fontOptions, { label = choice.label, value = choice.path })
			if draft.font.family == choice.path then
				currentFont = choice.path
				isBuiltinFont = true
			end
		end
		if not isBuiltinFont then
			local baseName = tostring(draft.font.family):match("([^/\\]+)$") or tostring(draft.font.family)
			table.insert(fontOptions, { label = baseName, value = draft.font.family })
			currentFont = draft.font.family
		end

		local customField
		local previewLabel
		local function updateFontPreview()
			if previewLabel then
				local ok, face = pcall(Font.new, draft.font.family, draft.font.weight, draft.font.style)
				if ok and face then
					previewLabel.FontFace = face
				end
			end
		end

		local fontRow = row(fontSection, "Font Family", 1)
		dropdown(fontRow, currentFont, fontOptions, function(family)
			draft.font.family = family
			selectedSaved = nil
			if customField then
				local builtin = false
				for _, choice in ipairs(FONT_CHOICES) do
					if choice.path == family then
						builtin = true
					end
				end
				customField.Text = builtin and "" or family
			end
			updateFontPreview()
		end)

		local customRow = row(fontSection, nil, 2, 62)
		UI.label(
			customRow,
			"Custom Font Path or URI",
			UDim2.fromOffset(4, 2),
			UDim2.new(1, -8, 0, 19),
			UI.tokens.type.small,
			colors.text
		)
		customField = UI.input(
			customRow,
			"project://assets/fonts/MyFont.ttf or a .ttf/.otf file path",
			UDim2.fromOffset(4, 26),
			UDim2.new(1, -140, 0, 26),
			{ text = isBuiltinFont and "" or draft.font.family, maxLength = 1024 }
		)
		customField.FocusLost:Connect(function()
			local value = customField.Text
			if value == "" then
				return
			end
			if UI.isValidFontFamily(value) then
				if draft.font.family ~= value then
					draft.font.family = value
					selectedSaved = nil
					updateFontPreview()
					task.defer(rebuild)
				end
			else
				notify("Font must be a .ttf/.otf path, project:// URI, or builtin://fonts/ file", false)
				customField.Text = isBuiltinFont and "" or draft.font.family
			end
		end)
		local browseFontButton = UI.button(
			customRow,
			"Browse...",
			UDim2.new(1, -132, 0, 27),
			UDim2.fromOffset(124, 25),
			function()
				task.spawn(function()
					local ok, path = pcall(function()
						return Dialog:PickFile()
					end)
					if disposed or not ok or not path then
						return
					end
					local lowerPath = path:lower()
					if lowerPath:sub(-4) ~= ".ttf" and lowerPath:sub(-4) ~= ".otf" then
						notify("Choose a .ttf or .otf font file", false)
						return
					end
					draft.font.family = path
					selectedSaved = nil
					if UI.isAlive(customField) then
						customField.Text = path
					end
					updateFontPreview()
					task.defer(rebuild)
				end)
			end,
			{
				color = colors.input,
				hoverColor = colors.hover,
				textColor = colors.text,
				textSize = UI.tokens.type.small,
				radius = UI.tokens.radius.sm,
				border = false,
			}
		)
		UI.tooltip(browseFontButton, "Pick a local .ttf or .otf font file", { placement = "below" })

		local weightRow = row(fontSection, "Font Weight", 3)
		dropdown(weightRow, draft.font.weight.Name, WEIGHT_CHOICES, function(name)
			draft.font.weight = Enum.FontWeight[name]
			selectedSaved = nil
			updateFontPreview()
		end)
		local styleRow = row(fontSection, "Font Style", 4)
		dropdown(styleRow, draft.font.style.Name, STYLE_CHOICES, function(name)
			draft.font.style = Enum.FontStyle[name]
			selectedSaved = nil
			updateFontPreview()
		end)

		local previewRow = row(fontSection, nil, 5, 58)
		previewLabel = UI.label(
			previewRow,
			"The quick brown fox jumps over the lazy dog 0123456789",
			UDim2.fromOffset(4, 4),
			UDim2.new(1, -150, 1, -8),
			UI.tokens.type.title + 4,
			colors.text
		)
		previewLabel.TextXAlignment = Enum.TextXAlignment.Left
		previewLabel.TextYAlignment = Enum.TextYAlignment.Center
		previewLabel.TextWrapped = true
		local fontsLibButton = UI.button(
			previewRow,
			"Fonts Library",
			UDim2.new(1, -142, 0, 16),
			UDim2.fromOffset(134, 26),
			function()
				UI.toggleWindow("Fonts")
			end,
			{
				color = colors.input,
				hoverColor = colors.hover,
				textColor = colors.text,
				textSize = UI.tokens.type.small,
				radius = UI.tokens.radius.sm,
				border = false,
			}
		)
		UI.tooltip(fontsLibButton, "Browse and import Google fonts into your project", { placement = "below" })
		updateFontPreview()

		draft.layout = draft.layout or (UI.getThemeSpec("Dark") or {}).layout or {}
		draft.components = draft.components or {}

		local layoutSection =
			section("Component Layout", "Window chrome, tabs, buttons, fields, groups and property rows.")
		local layoutChoices = {
			{ key = "window", label = "Window Chrome" },
			{ key = "windowControls", label = "Window Close Button" },
			{ key = "windowDrag", label = "Window Dragging" },
			{ key = "windowBorder", label = "Window Border" },
			{ key = "windowShadow", label = "Window Shadow" },
			{ key = "windowRadius", label = "Window Corners" },
			{ key = "titleAlign", label = "Window Title Alignment" },
			{ key = "headerHeight", label = "Window Header Height" },
			{ key = "tabs", label = "Tabs" },
			{ key = "button", label = "Buttons" },
			{ key = "input", label = "Text Fields" },
			{ key = "group", label = "Groups and Sections" },
			{ key = "property", label = "Property Rows" },
		}
		local layoutIndex = 1
		for _, choice in ipairs(layoutChoices) do
			local layoutRow = row(layoutSection, choice.label, layoutIndex)
			dropdown(layoutRow, draft.layout[choice.key], UI.layoutVariants[choice.key], function(value)
				draft.layout[choice.key] = value
				selectedSaved = nil
			end)
			layoutIndex += 1
		end

		local componentSection = section(
			"Custom Components",
			"Luau components installed when this theme is applied. Each chunk returns an install function receiving ctx.UI."
		)

		local function sortedComponentNames()
			local names = {}
			for name in pairs(draft.components) do
				table.insert(names, name)
			end
			table.sort(names)
			return names
		end

		if not selectedComponent or draft.components[selectedComponent] == nil then
			selectedComponent = sortedComponentNames()[1]
		end

		local allowRow = row(componentSection, "Allow theme component code", 1)
		local allowSwitch = UI.switch(allowRow, UDim2.new(1, -38, 0, 7), UI.areThemeComponentsAllowed(), function(value)
			Preferences.set("allowThemeCode", value)
			local ok, err = UI.reloadThemeComponents()
			if not ok then
				notify(err or UI.getThemeComponentError() or "Theme components failed to load", false)
			elseif value then
				notify("Theme components loaded", true)
			end
		end, { accessibleLabel = "Allow theme component code" })
		UI.tooltip(allowSwitch, "Run Luau components shipped inside themes", { placement = "below" })

		local nameRow = row(componentSection, "Component Name", 2)
		local nameField = UI.input(
			nameRow,
			"e.g. sectionHeader",
			UDim2.new(1, -valueInset, 0, 3),
			UDim2.fromOffset(valueWidth, 25),
			{ text = selectedComponent or "", maxLength = 48 }
		)
		nameField.FocusLost:Connect(function()
			local value = nameField.Text
			if value == "" then
				selectedComponent = nil
			elseif value:match("^[%w_%-]+$") then
				selectedComponent = value
			else
				notify("Component names use letters, numbers, _ and -", false)
				nameField.Text = selectedComponent or ""
			end
		end)

		local codeRow = row(componentSection, nil, 3, 158)
		UI.label(
			codeRow,
			"Component Code",
			UDim2.fromOffset(4, 2),
			UDim2.new(1, -8, 0, 19),
			UI.tokens.type.small,
			colors.text
		)
		local currentEntry = selectedComponent and draft.components[selectedComponent] or nil
		local codeField = UI.input(
			codeRow,
			"return function(ctx) ... end",
			UDim2.fromOffset(4, 25),
			UDim2.new(1, -8, 0, 128),
			{ text = currentEntry and currentEntry.code or "", maxLength = 96 * 1024 }
		)
		codeField.MultiLine = true
		codeField.TextWrapped = false

		local function persistComponentCode(showError)
			if not selectedComponent then
				if showError then
					notify("Name the component first", false)
				end
				return false
			end
			if not selectedComponent:match("^[%w_%-]+$") then
				if showError then
					notify("Component names use letters, numbers, _ and -", false)
				end
				return false
			end
			local existing = draft.components[selectedComponent] or {}
			draft.components[selectedComponent] = { code = codeField.Text, path = existing.path or "" }
			selectedSaved = nil
			return true
		end

		codeField.FocusLost:Connect(function()
			persistComponentCode(false)
		end)

		local componentControls = row(componentSection, nil, 4, 33)
		action(componentControls, "Load .luau File", 0, 120, function()
			if not selectedComponent then
				notify("Name the component first", false)
				return
			end
			task.spawn(function()
				local ok, path = pcall(function()
					return Dialog:PickFile()
				end)
				if disposed or not ok or not path then
					return
				end
				if not path:lower():match("%.lua[u]?$") then
					notify("Choose a .luau or .lua file", false)
					return
				end
				local readOk, data = pcall(function()
					return Filesystem:ReadFile(path)
				end)
				if not readOk or type(data) ~= "string" then
					notify("Unable to read the selected file", false)
					return
				end
				draft.components[selectedComponent] = { code = data, path = path }
				selectedSaved = nil
				codeField.Text = data
				notify("Loaded " .. selectedComponent .. " from " .. path, true)
			end)
		end)
		action(componentControls, "Example", 128, 80, function()
			if not selectedComponent then
				selectedComponent = "sectionHeader"
				nameField.Text = selectedComponent
			end
			local example = [==[
return function(ctx)
	local UI = ctx.UI

	function UI.sectionHeader(parent, text, position, size, options)
		options = options or {}
		local colors = UI.tokens.color
		local container = UI.frame(
			parent,
			position,
			size or UDim2.new(1, 0, 0, UI.metrics.sectionRow),
			colors.surfaceAlt
		)
		local label = UI.label(
			container,
			tostring(text),
			UDim2.fromOffset(8, 2),
			UDim2.new(1, -16, 1, -4),
			options.textSize or UI.tokens.type.small,
			options.textColor or colors.text
		)
		pcall(function()
			label.FontFace = Font.new(
				UI.tokens.font.family,
				Enum.FontWeight.SemiBold,
				UI.tokens.font.style
			)
		end)
		return container, label
	end
end
]==]
			draft.components[selectedComponent] = { code = example, path = "" }
			selectedSaved = nil
			codeField.Text = example
		end)
		action(componentControls, "Remove", 216, 84, function()
			if selectedComponent then
				draft.components[selectedComponent] = nil
				selectedComponent = nil
				selectedSaved = nil
				task.defer(rebuild)
			end
		end, true)
		action(componentControls, "Save & Reload", 308, 132, function()
			if not persistComponentCode(true) then
				return
			end
			draftName = nameInput.Text
			if save() then
				local err = UI.getThemeComponentError()
				if err then
					notify(err, false)
				else
					notify("Theme components reloaded", true)
				end
				task.defer(rebuild)
			end
		end)

		local statusRow = row(componentSection, nil, 5, 34)
		local installedNames = UI.getThemeComponents()
		local statusText
		if UI.getThemeComponentError() then
			statusText = "Error: " .. UI.getThemeComponentError()
		elseif #installedNames > 0 then
			statusText = "Active components: " .. table.concat(installedNames, ", ")
		elseif #sortedComponentNames() > 0 and not UI.areThemeComponentsAllowed() then
			statusText = "Theme code is off. Enable the toggle to run the components above."
		else
			statusText = "No theme components active."
		end
		local statusLabel = UI.label(
			statusRow,
			statusText,
			UDim2.fromOffset(4, 4),
			UDim2.new(1, -8, 0, 26),
			UI.tokens.type.caption,
			colors.subtext
		)
		statusLabel.TextWrapped = true

		-- Theme-wide ImageLabel background for editor windows.
		local background = section("Window Background", "Image behind editor windows.")
		-- Paths need more space than a normal token value. Place the editable
		-- path on a full-width second line rather than truncating it to 172px.
		local imageRow = row(background, nil, 1, 60)
		UI.label(
			imageRow,
			"Image Source",
			UDim2.fromOffset(4, 2),
			UDim2.new(1, -8, 0, 19),
			UI.tokens.type.small,
			colors.text
		)
		local imageField = UI.input(
			imageRow,
			"No image selected",
			UDim2.fromOffset(4, 27),
			UDim2.new(1, -8, 0, 26),
			{ text = draft.window.backgroundImage, maxLength = 2048 }
		)

		-- An empty theme should not reserve a large, unusable preview area.
		-- Create a compact preview only when a source has actually been set.
		local preview
		local overlay
		if draft.window.backgroundImage ~= "" then
			local previewRow = row(background, nil, 3, 90)
			preview =
				UI.image(previewRow, draft.window.backgroundImage, UDim2.fromOffset(4, 3), UDim2.new(1, -8, 1, -6))
			preview.ScaleType = Enum.ScaleType[draft.window.backgroundImageScaleType]
			preview.ImageTransparency = draft.window.backgroundImageTransparency
			overlay = UI.frame(previewRow, UDim2.fromOffset(4, 3), UDim2.new(1, -8, 1, -6), colors.panel)
			overlay.BackgroundTransparency = draft.window.contentTransparency
			overlay.ZIndex = preview.ZIndex + 1
		end

		local function updatePreview()
			local hasImage = draft.window.backgroundImage ~= ""
			if (preview ~= nil) ~= hasImage then
				-- The total section height changes when preview appears or
				-- disappears. Rebuild so scroll bounds are recalculated.
				task.defer(rebuild)
				return
			end
			if preview then
				preview.Image = draft.window.backgroundImage
				preview.Visible = hasImage
			end
		end

		imageField.FocusLost:Connect(function()
			if draft.window.backgroundImage ~= imageField.Text then
				draft.window.backgroundImage = imageField.Text
				selectedSaved = nil
				updatePreview()
			end
		end)

		local browseRow = row(background, nil, 2, 33)
		action(browseRow, "Browse Image", 0, 132, function()
			task.spawn(function()
				local ok, path = pcall(function()
					return Dialog:PickFile()
				end)
				if disposed or not ok or not path then
					return
				end
				local extension = path:lower():match("%.([%a%d]+)$")
				if not ({ png = true, jpg = true, jpeg = true, webp = true, gif = true, svg = true })[extension] then
					notify("Choose PNG, JPG, WebP, GIF or SVG", false)
					return
				end
				draft.window.backgroundImage = path
				selectedSaved = nil
				imageField.Text = path
				updatePreview()
			end)
		end)
		action(browseRow, "Remove Image", 140, 125, function()
			draft.window.backgroundImage = ""
			selectedSaved = nil
			imageField.Text = ""
			updatePreview()
		end)

		local scaleRow = row(background, "Image Scaling", 4)
		dropdown(scaleRow, draft.window.backgroundImageScaleType, { "Crop", "Fit", "Stretch" }, function(value)
			draft.window.backgroundImageScaleType = value
			if preview then
				preview.ScaleType = Enum.ScaleType[value]
			end
			selectedSaved = nil
		end)

		local function percentRow(label, key, order, inverse)
			local optionRow = row(background, label, order)
			local function displayed()
				local value = draft.window[key]
				return tostring(math.floor((inverse and (1 - value) or value) * 100 + 0.5))
			end
			local field = UI.input(
				optionRow,
				"0-100",
				UDim2.new(1, -valueInset, 0, 3),
				UDim2.fromOffset(valueWidth, 25),
				{ text = displayed(), maxLength = 3 }
			)
			field.FocusLost:Connect(function()
				local value = tonumber(field.Text)
				if value and value >= 0 and value <= 100 and value % 1 == 0 then
					draft.window[key] = inverse and (1 - value / 100) or (value / 100)
					if key == "backgroundImageTransparency" and preview then
						preview.ImageTransparency = draft.window[key]
					elseif key == "contentTransparency" and overlay then
						overlay.BackgroundTransparency = draft.window[key]
					end
					selectedSaved = nil
				else
					notify("Enter an opacity between 0 and 100", false)
				end
				field.Text = displayed()
			end)
		end

		percentRow("Image Opacity %", "backgroundImageTransparency", 5, true)
		percentRow("Panel Tint %", "contentTransparency", 6, true)

		local backdropSection =
			section("Widget Backdrop", "Configure the appearance of supported widgets when backdrops are enabled.")
		local backdropIndex = 1

		local function backdropToggle(label, key)
			local toggleRow = row(backdropSection, label, backdropIndex)
			local toggle = UI.switch(toggleRow, UDim2.new(1, -38, 0, 7), draft.backdrop[key] == true, function(value)
				draft.backdrop[key] = value
				selectedSaved = nil
			end, { accessibleLabel = label })
			UI.tooltip(toggle, label, { placement = "below" })
			backdropIndex += 1
		end

		backdropToggle("Enable backdrops on widgets", "widgetsEnabled")
		backdropToggle("Backdrop effect enabled", "enabled")
		backdropToggle("Sample the 3D viewport", "sample3DViewport")

		local tintRow = row(backdropSection, "Tint Color", backdropIndex)
		local tintValue = draft.backdrop.tintColor
		local tintField = UI.input(
			tintRow,
			"#RRGGBB",
			UDim2.new(1, -valueInset, 0, 3),
			UDim2.fromOffset(valueWidth - 32, 25),
			{ text = toHex(tintValue), maxLength = 7 }
		)
		local tintSwatch, _, tintSwatchRecord
		local function reflectTint(color)
			tintField.Text = toHex(color)
			if tintSwatch then
				tintSwatch.BackgroundColor3 = color
				tintSwatchRecord.color = color
				tintSwatchRecord.defaultColor = color
				tintSwatchRecord.hoverColor = color
				tintSwatchRecord.defaultHoverColor = color
				tintSwatchRecord.pressedColor = color
			end
		end
		tintSwatch, _, tintSwatchRecord = UI.button(
			tintRow,
			"",
			UDim2.new(1, -33, 0, 4),
			UDim2.fromOffset(25, 23),
			function()
				if picker then
					picker:Destroy()
					picker = nil
				end
				local overlayRoot = UI.widgetOverlay()
				local window = workspace:GetWindowDimensions()
				local x = math.max(0, math.min(tintSwatch.AbsolutePosition.X - 260, window.X - 260))
				local y = math.max(0, math.min(tintSwatch.AbsolutePosition.Y, window.Y - 466))
				picker = UI.colorPicker(
					overlayRoot,
					UDim2.fromOffset(x, y),
					UI.colorPickerSize and UI.colorPickerSize() or UDim2.fromOffset(252, 458),
					draft.backdrop.tintColor,
					function(color)
						draft.backdrop.tintColor = color
						selectedSaved = nil
						reflectTint(color)
					end,
					{
						onConfirm = function()
							if picker then
								picker:Destroy()
								picker = nil
							end
						end,
						onCancel = function()
							if picker then
								picker:Destroy()
								picker = nil
							end
						end,
					}
				)
				local closePicker = UI.iconButton(
					picker,
					"builtin://global-icons/x.svg",
					UDim2.new(1, -25, 0, 5),
					UDim2.fromOffset(19, 19),
					function()
						if picker then
							picker:Destroy()
							picker = nil
						end
					end,
					{ iconSize = 12 }
				)
				closePicker.ZIndex = picker.ZIndex + 2
				for _, child in ipairs(closePicker:GetDescendants()) do
					if child:IsA("GuiObject") then
						child.ZIndex = closePicker.ZIndex + 1
					end
				end
				picker.Visible = true
			end,
			{
				color = tintValue,
				hoverColor = tintValue,
				pressedColor = tintValue,
				radius = UI.tokens.radius.xs,
				border = false,
			}
		)
		tintField.FocusLost:Connect(function()
			local parsed = fromHex(tintField.Text)
			if parsed then
				draft.backdrop.tintColor = parsed
				selectedSaved = nil
				reflectTint(parsed)
			else
				tintField.Text = toHex(draft.backdrop.tintColor)
				notify("Invalid backdrop tint color", false)
			end
		end)
		backdropIndex += 1

		local backdropNumeric = {
			{ "Widget Surface Transparency", "surfaceTransparency", 0, 1 },
			{ "Effect Transparency", "transparency", 0, 1 },
			{ "Tint Transparency", "tintTransparency", 0, 1 },
			{ "Blur Radius", "blurRadius", 0, 128 },
			{ "Exponent", "exponent", 2, 12 },
			{ "Brightness", "brightness", -1, 1 },
			{ "Contrast", "contrast", 0, 4 },
			{ "Saturation", "saturation", 0, 4 },
			{ "Hue Shift", "hueShift", -360, 360 },
			{ "Morphology", "morphology", -64, 64 },
			{ "Displacement", "displacement", 0, 64 },
			{ "Pixelate", "pixelate", 0, 128 },
			{ "Zoom", "zoom", 0.01, 8 },
			{ "Offset X Scale", "offsetXScale", -4, 4 },
			{ "Offset X Offset", "offsetXOffset", -4096, 4096 },
			{ "Offset Y Scale", "offsetYScale", -4, 4 },
			{ "Offset Y Offset", "offsetYOffset", -4096, 4096 },
			{ "Parallax X", "parallaxX", -4, 4 },
			{ "Parallax Y", "parallaxY", -4, 4 },
		}
		for _, item in ipairs(backdropNumeric) do
			local label, key, minimum, maximum = item[1], item[2], item[3], item[4]
			local numericRow = row(backdropSection, label, backdropIndex)
			local field = UI.input(
				numericRow,
				tostring(minimum) .. " to " .. tostring(maximum),
				UDim2.new(1, -valueInset, 0, 3),
				UDim2.fromOffset(valueWidth, 25),
				{ text = tostring(draft.backdrop[key]), maxLength = 10 }
			)
			field.FocusLost:Connect(function()
				local number = tonumber(field.Text)
				if number and number == number and number >= minimum and number <= maximum then
					draft.backdrop[key] = number
					selectedSaved = nil
				else
					notify("Enter a value between " .. tostring(minimum) .. " and " .. tostring(maximum), false)
				end
				field.Text = tostring(draft.backdrop[key])
			end)
			backdropIndex += 1
		end

		local groups = {
			{ title = "Color Tokens", hint = "Edit each color using hex or the picker.", key = "color" },
			{ title = "Spacing Tokens", hint = "Control layout spacing in pixels.", key = "space" },
			{ title = "Corner Radii", hint = "Adjust control rounding.", key = "radius" },
			{ title = "Text Sizes", hint = "Interface text sizes in pixels.", key = "type" },
		}
		local index = 1
		for _, group in ipairs(groups) do
			local card = section(group.title, group.hint)
			local keys = {}
			for key in pairs(draft[group.key]) do
				table.insert(keys, key)
			end
			table.sort(keys)
			for _, token in ipairs(keys) do
				local tokenLabel = token:gsub("(%l)(%u)", "%1 %2"):gsub("^%l", string.upper)
				local tokenRow = row(card, tokenLabel, index)
				local value = draft[group.key][token]
				if group.key == "color" then
					local field = UI.input(
						tokenRow,
						"#RRGGBB",
						UDim2.new(1, -valueInset, 0, 3),
						UDim2.fromOffset(valueWidth - 32, 25),
						{ text = toHex(value), maxLength = 7 }
					)
					local swatch, _, swatchRecord
					local function reflectColor(color)
						field.Text = toHex(color)
						if swatch then
							swatch.BackgroundColor3 = color
							swatchRecord.color = color
							swatchRecord.defaultColor = color
							swatchRecord.hoverColor = color
							swatchRecord.defaultHoverColor = color
							swatchRecord.pressedColor = color
						end
					end
					swatch, _, swatchRecord = UI.button(
						tokenRow,
						"",
						UDim2.new(1, -33, 0, 4),
						UDim2.fromOffset(25, 23),
						function()
							if picker then
								picker:Destroy()
								picker = nil
							end
							local overlay = UI.widgetOverlay()
							local window = workspace:GetWindowDimensions()
							local x = math.max(0, math.min(swatch.AbsolutePosition.X - 260, window.X - 260))
							local y = math.max(0, math.min(swatch.AbsolutePosition.Y, window.Y - 466))
							picker = UI.colorPicker(
								overlay,
								UDim2.fromOffset(x, y),
								UI.colorPickerSize and UI.colorPickerSize() or UDim2.fromOffset(252, 458),
								draft.color[token],
								function(color)
									draft.color[token] = color
									selectedSaved = nil
									reflectColor(color)
								end,
								{
									onConfirm = function()
										if picker then
											picker:Destroy()
											picker = nil
										end
									end,
									onCancel = function()
										if picker then
											picker:Destroy()
											picker = nil
										end
									end,
								}
							)
							-- colorPicker returns the picker frame as its first value.
							local closePicker = UI.iconButton(
								picker,
								"builtin://global-icons/x.svg",
								UDim2.new(1, -25, 0, 5),
								UDim2.fromOffset(19, 19),
								function()
									if picker then
										picker:Destroy()
										picker = nil
									end
								end,
								{ iconSize = 12 }
							)
							closePicker.ZIndex = picker.ZIndex + 2
							for _, child in ipairs(closePicker:GetDescendants()) do
								if child:IsA("GuiObject") then
									child.ZIndex = closePicker.ZIndex + 1
								end
							end
							UI.tooltip(closePicker, "Close color picker", { placement = "below" })
							picker.Visible = true
						end,
						{
							color = value,
							hoverColor = value,
							pressedColor = value,
							radius = UI.tokens.radius.xs,
							border = false,
						}
					)
					UI.tooltip(swatch, "Pick " .. token .. " color", { placement = "below" })
					field.FocusLost:Connect(function()
						local parsed = fromHex(field.Text)
						if parsed then
							draft.color[token] = parsed
							selectedSaved = nil
							reflectColor(parsed)
						else
							field.Text = toHex(draft.color[token])
							notify("Invalid hex color for " .. token, false)
						end
					end)
				else
					local field = UI.input(
						tokenRow,
						"Pixels",
						UDim2.new(1, -valueInset, 0, 3),
						UDim2.fromOffset(valueWidth, 25),
						{ text = tostring(value), maxLength = 3 }
					)
					field.FocusLost:Connect(function()
						local n = tonumber(field.Text)
						local min, max =
							group.key == "type" and 8 or 0,
							group.key == "space" and 48 or (group.key == "radius" and 64 or 32)
						if n and n % 1 == 0 and n >= min and n <= max then
							draft[group.key][token] = n
							selectedSaved = nil
						else
							notify("Invalid " .. group.key .. " value for " .. token, false)
						end
						field.Text = tostring(draft[group.key][token])
					end)
				end
				index += 1
			end
		end
		updateCanvas()
		task.defer(function()
			if disposed or serial ~= rebuildSerial or root.Parent ~= scroller then
				return
			end
			local maximumY = math.max(0, scroller.CanvasSize.Y.Offset - scroller.AbsoluteSize.Y)
			scroller.CanvasPosition = Vector2.new(0, math.clamp(previousScrollY, 0, maximumY))
		end)
	end

	root.Destroying:Connect(function()
		disposed = true
		for _, controller in ipairs(dropdowns) do
			if controller and controller.Close then
				controller:Close()
			end
		end
		if picker then
			picker:Destroy()
			picker = nil
		end
		dropdowns = {}
	end)
	rebuild()
end
