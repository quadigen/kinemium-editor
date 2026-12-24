local UI = require("@internal/editor_ui")
local Popup = require("@internal/value_popup")
local Values = require("@internal/code_values")
local Assets = require("@internal/value_assets")
local Catalog = require("@internal/font_catalog")

local Widget = {}

local WIDTH = 320
local LIST_HEIGHT = 176
local ROW_HEIGHT = 26
local PREFIX = "builtin://fonts/"

local WEIGHTS = {
	Thin = "Thin",
	["Extra Light"] = "ExtraLight",
	Light = "Light",
	Regular = "Regular",
	Medium = "Medium",
	["Semi Bold"] = "SemiBold",
	Semibold = "SemiBold",
	Bold = "Bold",
	["Extra Bold"] = "ExtraBold",
	Black = "Heavy",
}

function Widget.size()
	return WIDTH, 28 + 52 + 28 + LIST_HEIGHT + 34 + Popup.buttonRow
end

local function locate(family)
	for _, entry in ipairs(Catalog) do
		for index, file in ipairs(entry.files) do
			if PREFIX .. file[2] == family then
				return entry, index
			end
		end
	end
	return nil, 1
end

local function defaultFile(entry)
	for index, file in ipairs(entry.files) do
		if file[1] == "Regular" then
			return index
		end
	end
	return 1
end

function Widget.write(source, uri, variant)
	local quote = string.match(source, "[\"']") or '"'
	local text = "Font.new(" .. quote .. uri .. quote
	if string.match(source, "^Font%s*%.%s*new%s*%([^,]+,") ~= nil and variant ~= nil then
		local italic = string.find(variant, "Italic", 1, true) ~= nil
		local base = string.gsub(string.gsub(variant, "Italic", ""), "^%s*(.-)%s*$", "%1")
		text ..= ", Enum.FontWeight." .. (WEIGHTS[base] or "Regular")
		if italic or string.find(source, "FontStyle", 1, true) ~= nil then
			text ..= ", Enum.FontStyle." .. (italic and "Italic" or "Normal")
		end
	end
	return text .. ")"
end

function Widget.open(parent, position, source, options)
	local font = Values.parse(source)
	if typeof(font) ~= "Font" then
		return nil
	end

	local colors, tokens = UI.tokens.color, UI.tokens
	local width, height = Widget.size()
	local popup = Popup.new(parent, position, width, height, "Font", options)
	local frame = popup.frame
	local entry, variant = locate(font.Family)
	local editable = options.editable ~= false

	local sampleBox =
		UI.frame(frame, UDim2.fromOffset(10, 28), UDim2.fromOffset(width - 20, 46), colors.input, tokens.radius.sm)
	sampleBox.ClipsDescendants = true
	local sample = UI.label(
		sampleBox,
		"The quick brown fox 0123",
		UDim2.fromOffset(10, 0),
		UDim2.new(1, -20, 1, 0),
		22,
		colors.text
	)
	sample.TextXAlignment = Enum.TextXAlignment.Left

	local listTop = 28 + 52 + 28
	local variants, variantRow
	local rows, shown = {}, {}
	local scroll = UI.create("ScrollingFrame", {
		Name = "Fonts",
		Position = UDim2.fromOffset(10, listTop),
		Size = UDim2.fromOffset(width - 20, LIST_HEIGHT),
		BackgroundColor3 = colors.input,
		BorderSizePixel = 0,
		ScrollBarThickness = 6,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		CanvasSize = UDim2.fromOffset(0, 0),
		ClipsDescendants = true,
		Active = true,
		ZIndex = 100001,
	}, frame)
	UI.corner(scroll, tokens.radius.sm)

	local status = popup.label("", 70, listTop + LIST_HEIGHT + 9, width - 80, colors.muted)

	local function paint()
		sample.FontFace = font
		for item, row in pairs(rows) do
			local selected = item == entry
			row.BackgroundTransparency = selected and 0 or 1
			row.TextColor3 = selected and colors.text or colors.subtext
		end
		variantRow.Visible = entry ~= nil and #entry.files > 1
		status.Visible = not variantRow.Visible
		status.Text = entry and "One style" or font.Family
	end

	local function apply(uri, name)
		font = Font.new(uri)
		paint()
		options.onChanged(Widget.write(source, uri, name))
	end

	local function choose(item, index)
		if not editable then
			return
		end
		entry, variant = item, index
		local names = {}
		for _, file in ipairs(item.files) do
			table.insert(names, file[1])
		end
		variants:SetItems(names)
		variants:SetValue(item.files[index][1], true)
		apply(PREFIX .. item.files[index][2], item.files[index][1])
	end

	local names = {}
	for _, file in ipairs(entry and entry.files or {}) do
		table.insert(names, file[1])
	end
	popup.label("Style", 10, listTop + LIST_HEIGHT + 9, 56)
	variantRow, variants = popup.dropdown(
		entry and entry.files[variant][1] or "Regular",
		names,
		nil,
		70,
		listTop + LIST_HEIGHT + 8,
		130,
		function(value)
			for index, file in ipairs(entry and entry.files or {}) do
				if file[1] == value and index ~= variant then
					variant = index
					apply(PREFIX .. file[2], file[1])
				end
			end
		end
	)

	local function layout()
		local first = math.max(1, math.floor(scroll.CanvasPosition.Y / ROW_HEIGHT))
		local last = math.min(#shown, first + math.ceil(LIST_HEIGHT / ROW_HEIGHT) + 1)
		for index = first, last do
			local item = shown[index]
			local row = rows[item]
			if row == nil then
				row = UI.create("TextButton", {
					Name = item.name,
					Text = "  " .. item.name,
					FontFace = Font.new(PREFIX .. item.files[defaultFile(item)][2]),
					TextSize = 15,
					TextColor3 = colors.subtext,
					TextXAlignment = Enum.TextXAlignment.Left,
					BackgroundColor3 = colors.selection,
					BackgroundTransparency = item == entry and 0 or 1,
					BorderSizePixel = 0,
					AutoButtonColor = false,
					ZIndex = 100002,
				}, scroll)
				row.Size = UDim2.new(1, -8, 0, ROW_HEIGHT)
				row.Activated:Connect(function()
					choose(item, defaultFile(item))
				end)
				rows[item] = row
			end
			row.Position = UDim2.fromOffset(0, (index - 1) * ROW_HEIGHT)
			row.Visible = true
		end
	end

	local function filter(text)
		text = string.lower(string.gsub(text, "%s", ""))
		shown = {}
		for _, item in ipairs(Catalog) do
			local name = string.lower(string.gsub(item.name, "%s", ""))
			if string.find(name, text, 1, true) then
				table.insert(shown, item)
			end
		end
		for _, row in pairs(rows) do
			row.Visible = false
		end
		scroll.CanvasSize = UDim2.fromOffset(0, #shown * ROW_HEIGHT)
		scroll.CanvasPosition = Vector2.zero
		layout()
		paint()
	end

	local search = UI.input(frame, "Search fonts", UDim2.fromOffset(10, 80), UDim2.fromOffset(width - 94, 22), {
		text = "",
		textSize = tokens.type.caption,
		radius = tokens.radius.xs,
	})
	search:GetPropertyChangedSignal("Text"):Connect(function()
		filter(search.Text)
	end)
	UI.button(frame, "Browse", UDim2.fromOffset(width - 78, 80), UDim2.fromOffset(68, 22), function()
		if not editable then
			return
		end
		Assets.browse(function(kind)
			return kind == "Font"
		end, function(uri)
			if UI.isAlive(frame) then
				entry = nil
				apply(uri)
			end
		end)
	end, { variant = "secondary", textSize = 11 })

	popup.finish()
	scroll:GetPropertyChangedSignal("CanvasPosition"):Connect(layout)
	filter("")
	if entry then
		local index = table.find(shown, entry) or 1
		scroll.CanvasPosition = Vector2.new(0, math.max(0, (index - 3) * ROW_HEIGHT))
		layout()
		paint()
	end
	return frame, { choose = choose, filter = filter, catalog = Catalog, rows = rows, search = search }
end

return Widget
