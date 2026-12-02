if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")
local tokens = UI.tokens
local colors = tokens.color
local metrics = UI.metrics
local ProfilerService = game:GetService("ProfilerService")
local RunService = game:GetService("RunService")

local WINDOW_NAME = "SceneAnalysis"
local ROW_HEIGHT = metrics.propertyRow or 22
local PAD = metrics.panelInset or 6
local REFRESH_INTERVAL = 1.25
local MAX_TREEMAP_ITEMS = 240
local MAX_GROUPS = 8
local OVERSCAN = 6

local modes = {
	{ value = "scripts", label = "Script Memory Usage" },
	{ value = "unparented", label = "Unparented Instances" },
	{ value = "instances", label = "Instance Composition" },
	{ value = "audio", label = "Audio Memory" },
	{ value = "animation", label = "Animation Memory" },
	{ value = "triangles", label = "Triangle Composition" },
	{ value = "render", label = "Profiler Render Stats" },
}

local unavailable = {
	unparented = "ProfilerService does not expose an unparented-instance query. This view requires an engine-side reference scan.",
	audio = "ProfilerService does not expose audio asset-memory measurements.",
	animation = "ProfilerService does not expose animation asset-memory measurements.",
	triangles = "ProfilerService does not expose triangle composition or per-mesh triangle counts.",
}

local function safeCall(methodName, ...)
	local method = ProfilerService[methodName]
	if type(method) ~= "function" then
		return nil, methodName .. " is not exposed by ProfilerService"
	end
	local args = table.pack(...)
	local ok, result = pcall(function()
		return method(ProfilerService, table.unpack(args, 1, args.n))
	end)
	if not ok then
		return nil, tostring(result)
	end
	return result
end

local function formatInt(value)
	local text = tostring(math.floor(tonumber(value) or 0))
	local reversed = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (reversed:gsub("^,", ""))
end

local function formatMemory(bytes)
	bytes = math.max(0, tonumber(bytes) or 0)
	if bytes >= 1024 * 1024 then
		return string.format("%.2f MB", bytes / (1024 * 1024))
	elseif bytes >= 1024 then
		return string.format("%.1f KB", bytes / 1024)
	end
	return string.format("%d B", math.floor(bytes))
end

local function basename(path)
	return string.match(path, "([^%.:/\\]+)$") or path
end

local function rootName(path, fallback)
	return string.match(path, "^([^%.:/\\]+)") or fallback
end

local function contrastText(color)
	local function linear(value)
		return value <= 0.04045 and value / 12.92 or ((value + 0.055) / 1.055) ^ 2.4
	end
	local luminance = 0.2126 * linear(color.R) + 0.7152 * linear(color.G) + 0.0722 * linear(color.B)
	return luminance > 0.179 and Color3.new(0, 0, 0) or Color3.new(1, 1, 1)
end

local function makeEntry(id, name, path, value, valueText, group, detail)
	return {
		id = id,
		name = tostring(name or "Unknown"),
		path = tostring(path or ""),
		value = math.max(0, tonumber(value) or 0),
		valueText = tostring(valueText or "--"),
		group = tostring(group or "Other"),
		detail = tostring(detail or ""),
	}
end

local function collectScripts()
	local scripts, err = safeCall("GetScripts")
	if type(scripts) ~= "table" then
		return {}, 0, err or "No script statistics have been reported yet."
	end

	local result = {}
	local totalBytes = 0
	for _, item in ipairs(scripts) do
		local path = tostring(item.Name or "Unknown")
		local bytes = math.max(0, tonumber(item.LiveBytes) or 0)
		totalBytes += bytes
		local name = basename(path)
		local root = rootName(path, "Scripts")
		local threads = tonumber(item.AliveThreads or item.Threads) or 0
		result[#result + 1] = makeEntry(
			"script|" .. path,
			name,
			path,
			bytes,
			formatMemory(bytes),
			root,
			string.format("%d live threads", threads)
		)
	end

	table.sort(result, function(a, b)
		if a.value ~= b.value then
			return a.value > b.value
		end
		return a.path < b.path
	end)
	return result, totalBytes
end

local function collectInstances()
	local stats, err = safeCall("GetObjectStats")
	if type(stats) ~= "table" or type(stats.classes) ~= "table" then
		return {}, 0, err or "Instance composition is unavailable."
	end

	local result = {}
	for _, item in ipairs(stats.classes) do
		local name = tostring(item.name or "Unknown")
		local count = math.max(0, tonumber(item.count) or 0)
		if count > 0 then
			result[#result + 1] = makeEntry(
				"instance|" .. name,
				name,
				"Class registry",
				count,
				formatInt(count),
				"Instance Classes",
				"Instances"
			)
		end
	end
	table.sort(result, function(a, b)
		if a.value ~= b.value then
			return a.value > b.value
		end
		return a.name < b.name
	end)
	return result, tonumber(stats.total) or 0
end

local function collectRenderStats()
	local stats, err = safeCall("GetFrameStats", false)
	if type(stats) ~= "table" then
		return {}, nil, err or "Frame statistics are unavailable."
	end

	local result = {}
	local function addMetric(group, name, value, suffix)
		value = tonumber(value)
		if value == nil then
			return
		end
		local formatted
		if suffix == "ms" then
			formatted = string.format("%.3f ms", value)
		elseif suffix == "Hz" then
			formatted = string.format("%.1f Hz", value)
		elseif suffix == "%" then
			formatted = string.format("%.1f%%", value * 100)
		else
			formatted = formatInt(value)
		end
		result[#result + 1] = makeEntry(
			"render|" .. group .. "|" .. name,
			name,
			"ProfilerService.GetFrameStats." .. group,
			value,
			formatted,
			group,
			suffix == "ms" and "Time" or suffix == "Hz" and "Refresh rate" or "Count / value"
		)
	end

	addMetric("Frame Time (ms)", "Frame Time", stats.frameMs, "ms")
	addMetric("Frame Rate", "FPS", stats.fps, "count")
	if stats.gpuFrameValid then
		addMetric("Frame Time (ms)", "GPU Frame", stats.gpuFrameMs, "ms")
	end
	addMetric("Refresh Rate (Hz)", "Display Refresh", stats.displayRefreshHz, "Hz")
	addMetric("Render Scale (%)", "Render Scale", stats.renderScale, "%")
	addMetric("Shadow Map Size (px)", "Shadow Map Size", stats.effectiveShadowMapSize, "count")

	for name, value in pairs(stats.renderPasses or {}) do
		addMetric("Render Passes", name, value, "count")
	end
	for name, value in pairs(stats.renderBatches or {}) do
		addMetric("Render Batches", name, value, "count")
	end

	table.sort(result, function(a, b)
		if a.group ~= b.group then
			return a.group < b.group
		end
		return a.value > b.value
	end)
	return result, stats
end

-- Squarified treemap layout. Areas are proportional to the reported metric.
local function rowWorst(row, side)
	if #row == 0 or side <= 0 then
		return math.huge
	end
	local total, minimum, maximum = 0, math.huge, 0
	for _, entry in ipairs(row) do
		total += entry.area
		minimum = math.min(minimum, entry.area)
		maximum = math.max(maximum, entry.area)
	end
	if minimum <= 0 or total <= 0 then
		return math.huge
	end
	return math.max(
		(side * side * maximum) / (total * total),
		(total * total) / (side * side * minimum)
	)
end

local function squarify(items, rect)
	local result = {}
	local total = 0
	for _, item in ipairs(items) do
		total += math.max(0, item.value)
	end
	if total <= 0 or rect.w <= 1 or rect.h <= 1 then
		return result
	end

	local queue = {}
	for _, item in ipairs(items) do
		if item.value > 0 then
			queue[#queue + 1] = {
				item = item,
				area = item.value / total * rect.w * rect.h,
			}
		end
	end
	table.sort(queue, function(a, b)
		return a.area > b.area
	end)

	local x, y, width, height = rect.x, rect.y, rect.w, rect.h
	local index = 1
	while index <= #queue and width > 1 and height > 1 do
		local row = {}
		local side = math.min(width, height)
		while index <= #queue do
			local candidate = queue[index]
			local test = table.clone(row)
			test[#test + 1] = candidate
			if #row == 0 or rowWorst(test, side) <= rowWorst(row, side) then
				row[#row + 1] = candidate
				index += 1
			else
				break
			end
		end

		local rowArea = 0
		for _, entry in ipairs(row) do
			rowArea += entry.area
		end
		if width >= height then
			local bandHeight = math.min(height, rowArea / width)
			local cursorX = x
			for _, entry in ipairs(row) do
				local itemWidth = bandHeight > 0 and entry.area / bandHeight or 0
				result[#result + 1] = {
					item = entry.item,
					x = cursorX,
					y = y,
					w = itemWidth,
					h = bandHeight,
				}
				cursorX += itemWidth
			end
			y += bandHeight
			height -= bandHeight
		else
			local bandWidth = math.min(width, rowArea / height)
			local cursorY = y
			for _, entry in ipairs(row) do
				local itemHeight = bandWidth > 0 and entry.area / bandWidth or 0
				result[#result + 1] = {
					item = entry.item,
					x = x,
					y = cursorY,
					w = bandWidth,
					h = itemHeight,
				}
				cursorY += itemHeight
			end
			x += bandWidth
			width -= bandWidth
		end
	end
	return result
end

local function groupedEntries(entries, equalGroupWeight)
	local byGroup = {}
	for _, entry in ipairs(entries) do
		local group = byGroup[entry.group]
		if not group then
			group = { name = entry.group, value = 0, items = {} }
			byGroup[entry.group] = group
		end
		group.value += entry.value
		group.items[#group.items + 1] = entry
	end

	local result = {}
	for _, group in pairs(byGroup) do
		if equalGroupWeight then
			group.value = 1
		end
		table.sort(group.items, function(a, b)
			return a.value > b.value
		end)
		result[#result + 1] = group
	end
	table.sort(result, function(a, b)
		if a.value ~= b.value then
			return a.value > b.value
		end
		return a.name < b.name
	end)

	if #result > MAX_GROUPS then
		local other = { name = "Other", value = 0, items = {} }
		for index = MAX_GROUPS, #result do
			local group = result[index]
			other.value += group.value
			for _, item in ipairs(group.items) do
				other.items[#other.items + 1] = item
			end
		end
		for index = #result, MAX_GROUPS, -1 do
			table.remove(result, index)
		end
		result[#result + 1] = other
	end
	return result
end

local function matches(entry, query)
	if query == "" then
		return true
	end
	query = string.lower(query)
	return string.find(string.lower(entry.name), query, 1, true) ~= nil
		or string.find(string.lower(entry.path), query, 1, true) ~= nil
		or string.find(string.lower(entry.group), query, 1, true) ~= nil
end

local function getMode(mode)
	for _, item in ipairs(modes) do
		if item.value == mode then
			return item
		end
	end
	return modes[1]
end

local gui = UI.widgetOverlay()
local panel, content = UI.window(
	WINDOW_NAME,
	UDim2.fromOffset(6, 42),
	UDim2.new(0.38, 0, 0.90, 0),
	"SceneAnalysis",
	{ closable = true, closeIcon = "builtin://global-icons/x.svg" }
)
panel.Parent = gui
panel.Visible = false
content.ClipsDescendants = true

local connections = {}
local destroyed = false
local mode = "scripts"
local query = ""
local pendingQuery = ""
local queryChangedAt = 0
local paused = ProfilerService.Paused == true
local allEntries = {}
local visibleEntries = {}
local selectedID
local resetScroll = false
local totalValue = 0
local renderStats
local refreshError
local updateConnection
local lastRefresh = 0
local needsRefresh = true
local treemapDirty = true
local tableDirty = true

local function connect(signal, callback)
	local connection = signal:Connect(callback)
	connections[#connections + 1] = connection
	return connection
end

local function label(parent, value, position, size, color, alignment)
	local object = UI.label(parent, value, position, size, tokens.type.caption, color or colors.text)
	object.TextXAlignment = alignment or Enum.TextXAlignment.Left
	object.TextYAlignment = Enum.TextYAlignment.Center
	object.TextTruncate = Enum.TextTruncate.AtEnd
	return object
end

local toolbar = UI.frame(
	content,
	UDim2.fromOffset(PAD, PAD),
	UDim2.new(1, -PAD * 2, 0, 32),
	colors.panel
)
toolbar.BackgroundTransparency = 1

local modeButton, modeLabel, modeController = UI.dropdown(
	toolbar,
	"scripts",
	UDim2.fromOffset(0, 3),
	UDim2.fromOffset(210, 26),
	"builtin://global-icons/chevron-down.svg",
	{
		items = modes,
		format = function(value)
			for _, item in ipairs(modes) do
				if item.value == value then
					return item.label
				end
			end
			return tostring(value)
		end,
		showSearch = false,
		menuWidth = 230,
		maxVisibleItems = 8,
		onChanged = function(value)
			mode = value
			selectedID = nil
			resetScroll = true
			needsRefresh = true
			treemapDirty, tableDirty = true, true
		end,
	}
)
local searchBox = UI.input(
	toolbar,
	"Search...",
	UDim2.fromOffset(218, 3),
	UDim2.new(1, -340, 0, 26),
	{ text = "", textSize = tokens.type.small, color = colors.input }
)

local pauseButton, pauseCaption = UI.button(
	toolbar,
	paused and "Resume" or "Pause",
	UDim2.new(1, -112, 0, 3),
	UDim2.fromOffset(76, 26),
	function()
		local nextPaused = not paused
		safeCall(nextPaused and "Pause" or "Resume")
		paused = ProfilerService.Paused == true
		pauseCaption.Text = paused and "Resume" or "Pause"
		needsRefresh = true
		treemapDirty, tableDirty = true, true
	end,
	{ color = colors.panelRaised, textColor = colors.text, textSize = tokens.type.small }
)

local refreshButton = UI.iconButton(
	toolbar,
	"builtin://global-icons/refresh.svg",
	UDim2.new(1, -30, 0, 3),
	UDim2.fromOffset(26, 26),
	function()
		needsRefresh = true
		treemapDirty, tableDirty = true, true
	end,
	{ color = colors.panel, border = false, iconSize = 14 }
)
UI.tooltip(refreshButton, "Refresh scene analysis", { placement = "below" })

local MAP_Y = 42
local mapArea = UI.frame(
	content,
	UDim2.fromOffset(PAD, MAP_Y),
	UDim2.new(1, -PAD * 2, 0.49, -46),
	colors.panel
)
mapArea.BackgroundTransparency = 1
mapArea.ClipsDescendants = true

local listTitle = label(
	content,
	"Name",
	UDim2.new(0, PAD + 8, 0.49, 6),
	UDim2.new(0.38, -PAD, 0, 22),
	colors.subtext
)
local valueTitle = label(
	content,
	"Memory",
	UDim2.new(0.38, 0, 0.49, 6),
	UDim2.new(0.19, 0, 0, 22),
	colors.subtext,
	Enum.TextXAlignment.Right
)
local pathTitle = label(
	content,
	"Path",
	UDim2.new(0.57, 0, 0.49, 6),
	UDim2.new(0.43, -PAD - 8, 0, 22),
	colors.subtext
)
UI.separator(content, UDim2.new(0, PAD, 0.49, 29), UDim2.new(1, -PAD * 2, 0, 1), colors.border)

local list = UI.create("ScrollingFrame", {
	Name = "SceneAnalysisResults",
	Position = UDim2.new(0, PAD, 0.49, 31),
	Size = UDim2.new(1, -PAD * 2, 0.51, -62),
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	CanvasPosition = Vector2.new(0, 0),
	CanvasSize = UDim2.fromOffset(0, 0),
	ScrollingEnabled = true,
	ScrollSpeed = 36,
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

local status = label(
	content,
	"",
	UDim2.new(0, PAD + 4, 1, -26),
	UDim2.new(1, -PAD * 2 - 8, 0, 22),
	colors.subtext
)
status.TextTruncate = Enum.TextTruncate.AtEnd

local rowSlots = {}
local drawRows
local function makeRow()
	local slot = {}
	local button, _, record = UI.button(
		list,
		"",
		UDim2.fromOffset(0, 0),
		UDim2.new(1, -6, 0, ROW_HEIGHT),
		function()
			if slot.entry then
				selectedID = slot.entry.id
				tableDirty = true
				drawRows()
			end
		end,
		{ color = colors.rowEven, hoverColor = colors.hover, border = false, radius = 0, textSize = tokens.type.caption }
	)
	slot.button = button
	slot.record = record
	slot.name = label(button, "", UDim2.fromOffset(8, 0), UDim2.new(0.38, -8, 1, 0), colors.text)
	slot.value = label(button, "", UDim2.new(0.38, 0, 0, 0), UDim2.new(0.19, -6, 1, 0), colors.text, Enum.TextXAlignment.Right)
	slot.path = label(button, "", UDim2.new(0.57, 0, 0, 0), UDim2.new(0.43, -14, 1, 0), colors.subtext)
	slot.name.ZIndex = button.ZIndex + 1
	slot.value.ZIndex = button.ZIndex + 1
	slot.path.ZIndex = button.ZIndex + 1
	return slot
end

drawRows = function()
	local count = #visibleEntries
	list.CanvasSize = UDim2.fromOffset(0, count * ROW_HEIGHT)
	local first = math.max(1, math.floor(list.CanvasPosition.Y / ROW_HEIGHT) + 1)
	local visibleCount = math.ceil(math.max(1, list.AbsoluteSize.Y) / ROW_HEIGHT) + OVERSCAN
	for index = 1, visibleCount do
		local entryIndex = first + index - 1
		local entry = visibleEntries[entryIndex]
		local slot = rowSlots[index]
		if not slot then
			slot = makeRow()
			rowSlots[index] = slot
		end

		if entry then
			slot.entry = entry
			slot.button.Visible = true
			slot.button.Position = UDim2.fromOffset(0, (entryIndex - 1) * ROW_HEIGHT)
			slot.name.Text = entry.name
			slot.value.Text = entry.valueText
			slot.path.Text = entry.path
			local rowColor = entryIndex % 2 == 0 and colors.rowOdd or colors.rowEven
			slot.button.BackgroundColor3 = rowColor
			if slot.record then
				slot.record.color = rowColor
				slot.record.defaultColor = rowColor
				slot.record.hoverColor = colors.hover
				slot.record.defaultHoverColor = colors.hover
			end
			UI.setButtonState(slot.record, selectedID == entry.id and "selected" or nil)
		else
			slot.entry = nil
			slot.button.Visible = false
		end
	end
	for index = visibleCount + 1, #rowSlots do
		rowSlots[index].button.Visible = false
		rowSlots[index].entry = nil
	end
end

local function clearTreemap()
	UI.forgetButtons(mapArea)
	UI.clear(mapArea)
end

local function drawEmptyMap(message)
	clearTreemap()
	local empty = label(
		mapArea,
		message,
		UDim2.fromOffset(12, 8),
		UDim2.new(1, -24, 1, -16),
		colors.muted
	)
	empty.TextWrapped = true
	empty.TextYAlignment = Enum.TextYAlignment.Center
end

local function drawTreemap()
	treemapDirty = false
	clearTreemap()

	local mapEntries = {}
	for _, entry in ipairs(visibleEntries) do
		if entry.value > 0 then
			mapEntries[#mapEntries + 1] = entry
			if #mapEntries >= MAX_TREEMAP_ITEMS then
				break
			end
		end
	end
	if #mapEntries == 0 then
		local message
		if unavailable[mode] then
			message = unavailable[mode]
		elseif query ~= "" and #visibleEntries == 0 then
			message = "No results match the current search."
		elseif #allEntries == 0 then
			message = refreshError or "No data is available for this analysis mode."
		else
			message = "No positive values are available to size the treemap."
		end
		drawEmptyMap(message)
		return
	end

	local width = mapArea.AbsoluteSize.X
	local height = mapArea.AbsoluteSize.Y
	if width <= 1 or height <= 1 then
		treemapDirty = true
		return
	end

	local palette = {
		colors.accent,
		colors.success,
		colors.warning,
		colors.error,
		(UI.axisColors and UI.axisColors.X) or colors.accent,
		(UI.axisColors and UI.axisColors.Y) or colors.success,
		(UI.axisColors and UI.axisColors.Z) or colors.warning,
	}
	local groups = groupedEntries(mapEntries, mode == "render")
	local groupRects = squarify(groups, { x = 0, y = 0, w = width, h = height })

	for groupIndex, groupRect in ipairs(groupRects) do
		local group = groupRect.item
		local base = palette[(groupIndex - 1) % #palette + 1]
		local groupFrame = UI.frame(
			mapArea,
			UDim2.fromOffset(math.floor(groupRect.x), math.floor(groupRect.y)),
			UDim2.fromOffset(math.max(1, math.floor(groupRect.w) - 2), math.max(1, math.floor(groupRect.h) - 2)),
			base:Lerp(colors.panel, 0.55)
		)
		groupFrame.ClipsDescendants = true
		UI.stroke(groupFrame, colors.border, 1, 0.35)

		if groupRect.w >= 62 and groupRect.h >= 27 then
			local heading = label(
				groupFrame,
				group.name,
				UDim2.fromOffset(5, 1),
				UDim2.new(1, -10, 0, 19),
				colors.text
			)
			heading.TextSize = tokens.type.caption
		end

		local tileY = groupRect.y + 22
		local tileHeight = math.max(1, groupRect.h - 23)
		local tileRects = squarify(group.items, {
			x = groupRect.x + 2,
			y = tileY,
			w = math.max(1, groupRect.w - 4),
			h = tileHeight,
		})
		for tileIndex, tileRect in ipairs(tileRects) do
			local entry = tileRect.item
			local shade = base:Lerp(colors.panel, 0.12 + ((tileIndex - 1) % 4) * 0.08)
			local caption = ""
			if tileRect.w >= 72 and tileRect.h >= 34 then
				caption = entry.name .. "\n" .. entry.valueText
			elseif tileRect.w >= 54 and tileRect.h >= 22 then
				caption = entry.name
			end

			local tile, tileLabel, record = UI.button(
				groupFrame,
				caption,
				UDim2.fromOffset(
					math.floor(tileRect.x - groupRect.x + 1),
					math.floor(tileRect.y - groupRect.y + 1)
				),
				UDim2.fromOffset(
					math.max(1, math.floor(tileRect.w) - 2),
					math.max(1, math.floor(tileRect.h) - 2)
				),
				function()
					selectedID = entry.id
					tableDirty = true
					drawRows()
				end,
				{
					color = shade,
					hoverColor = shade:Lerp(colors.hover, 0.35),
					pressedColor = shade,
					textColor = contrastText(shade),
					textSize = tokens.type.caption,
					radius = 0,
					border = false,
					paddingX = 4,
				}
			)
			tile.Name = "SceneTile"
			tileLabel.TextWrapped = true
			tileLabel.TextTruncate = Enum.TextTruncate.AtEnd
			if record then
				record.color = shade
				record.defaultColor = shade
			end
		end
	end
end

local function filterEntries()
	table.clear(visibleEntries)
	for _, entry in ipairs(allEntries) do
		if matches(entry, query) then
			visibleEntries[#visibleEntries + 1] = entry
		end
	end
	if selectedID then
		local found = false
		for _, entry in ipairs(visibleEntries) do
			if entry.id == selectedID then
				found = true
				break
			end
		end
		if not found then
			selectedID = nil
		end
	end
end

local function updateStatus()
	local modeInfo = getMode(mode)
	valueTitle.Text = mode == "scripts" and "Memory" or mode == "instances" and "Instances" or "Value"
	pathTitle.Text = mode == "scripts" and "Path" or "Source"
	if mode == "scripts" then
		status.Text = string.format(
			"Total Script Memory (tracked): %s  |  Total Scripts: %s",
			formatMemory(totalValue),
			formatInt(#allEntries)
		)
	elseif mode == "instances" then
		status.Text = string.format(
			"Total Instances: %s  |  Instance Classes: %s",
			formatInt(totalValue),
			formatInt(#allEntries)
		)
	elseif mode == "render" then
		local frameText = renderStats and string.format("  |  Frame Time: %.2f ms  |  FPS: %.1f",
			tonumber(renderStats.frameMs) or 0,
			tonumber(renderStats.fps) or 0
		) or ""
		status.Text = "Profiler metrics: " .. formatInt(#allEntries)
			.. "  |  Treemap tiles compare values only within each unit group" .. frameText
	else
		status.Text = modeInfo.label .. "  |  Not exposed by the current ProfilerService API"
	end
	if refreshError then
		status.Text = tostring(refreshError)
	end
end

local function redraw()
	filterEntries()
	if resetScroll then
		resetScroll = false
		list.CanvasPosition = Vector2.new(0, 0)
	end
	treemapDirty, tableDirty = true, true
	drawTreemap()
	drawRows()
	updateStatus()
end

local function refreshData()
	refreshError = nil
	renderStats = nil
	if mode == "scripts" then
		allEntries, totalValue, refreshError = collectScripts()
	elseif mode == "instances" then
		allEntries, totalValue, refreshError = collectInstances()
	elseif mode == "render" then
		local result, stats, err = collectRenderStats()
		allEntries, renderStats, refreshError = result, stats, err
		totalValue = 0
	else
		allEntries = {}
		totalValue = 0
		refreshError = unavailable[mode]
	end
	lastRefresh = os.clock()
	needsRefresh = false
	redraw()
end

local function updatePauseCaption()
	paused = ProfilerService.Paused == true
	local text = paused and "Resume" or "Pause"
	if pauseCaption.Text ~= text then
		pauseCaption.Text = text
	end
end

local function update(dt)
	if destroyed or not panel.Visible or not gui.Enabled then
		return
	end

	local now = os.clock()
	if queryChangedAt > 0 and now - queryChangedAt >= 0.14 then
		queryChangedAt = 0
		query = pendingQuery
		resetScroll = true
		redraw()
	end

	updatePauseCaption()
	if needsRefresh or (not paused and now - lastRefresh >= REFRESH_INTERVAL) then
		if not paused or needsRefresh then
			refreshData()
		end
	end
end

local function syncVisibility()
	if destroyed then
		return
	end
	if panel.Visible and gui.Enabled then
		if not updateConnection then
			needsRefresh = true
			updateConnection = RunService.Heartbeat:Connect(update)
			update(0)
		end
	else
		if modeController and modeController:IsOpen() then
			modeController:Close(true)
		end
		if updateConnection then
			updateConnection:Disconnect()
			updateConnection = nil
		end
	end
end

connect(searchBox:GetPropertyChangedSignal("Text"), function()
	pendingQuery = searchBox.Text
	queryChangedAt = os.clock()
end)
connect(list:GetPropertyChangedSignal("CanvasPosition"), function()
	drawRows()
end)
connect(list:GetPropertyChangedSignal("AbsoluteSize"), function()
	drawRows()
end)
connect(mapArea:GetPropertyChangedSignal("AbsoluteSize"), function()
	treemapDirty = true
	if panel.Visible then
		drawTreemap()
	end
end)
connect(panel:GetPropertyChangedSignal("Visible"), syncVisibility)
connect(gui:GetPropertyChangedSignal("Enabled"), syncVisibility)

local themeConnection = UI.onThemeChanged(function()
	if destroyed then
		return
	end
	needsRefresh = true
	treemapDirty, tableDirty = true, true
end)

connect(panel.Destroying, function()
	if destroyed then
		return
	end
	destroyed = true
	if updateConnection then
		updateConnection:Disconnect()
		updateConnection = nil
	end
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)
	if themeConnection then
		themeConnection:Disconnect()
	end
	if modeController then
		modeController:Destroy()
	end
	UI.forgetButtons(content)
	table.clear(rowSlots)
	table.clear(allEntries)
	table.clear(visibleEntries)
end)

syncVisibility()

return {
	Enable = function()
		panel.Visible = true
		needsRefresh = true
		syncVisibility()
	end,
	Disable = function()
		panel.Visible = false
	end,
	Toggle = function()
		panel.Visible = not panel.Visible
		needsRefresh = true
		syncVisibility()
	end,
	Refresh = function()
		needsRefresh = true
		if panel.Visible then
			refreshData()
		end
	end,
	IsVisible = function()
		return panel.Visible
	end,
}
