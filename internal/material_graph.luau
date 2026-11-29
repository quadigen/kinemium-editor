local UserInputService = game:GetService("UserInputService")
local DialogService = game:GetService("DialogService")

local UI = require("@internal/editor_ui")
local Graph = require("@internal/material_graph_model")
local Path2D = require("@internal/path2d")

local colors, textSize = UI.tokens.color, UI.tokens.type
local ZERO = Vector2.new()
local ZERO_TANGENT = UDim2.new()
local WIDTH, TITLE, ROW = 164, 25, 20
local TOP, BOTTOM = 33, 73
local MIN_ZOOM, MAX_ZOOM = 0.5, 1.6
local POINTER, LEFT = Enum.UserInputType, Enum.UserInputType.MouseButton1
local portColors = { Color = "success", Number = "accent", Texture = "warning" }
local instructions = "Connect matching sockets. Middle drag pans. Scroll to zoom."

local function offset(x, y)
	return UDim2.fromOffset(math.round(x), math.round(y))
end

local function transparent(parent, position, size)
	local frame = UI.frame(parent, position, size, colors.panel)
	frame.BackgroundTransparency = 1
	frame.Active = false
	frame.InputSink = false
	return frame
end

local function updateCurve(path, from, to)
	local reach = math.clamp(math.abs(to.X - from.X) * 0.52 + math.abs(to.Y - from.Y) * 0.10, 20, 180)
	path:SetControlPoints({
		Path2D.ControlPoint.new(offset(from.X, from.Y), ZERO_TANGENT, offset(reach, 0)),
		Path2D.ControlPoint.new(offset(to.X, to.Y), offset(-reach, 0), ZERO_TANGENT),
	})
end

local function newPath(parent)
	local path = Path2D.new(parent)
	path.Thickness = 2
	path.ZIndex = 2
	return path
end

local function new(parent, graph, isVisible, onChange)
	local canvas = transparent(parent, UDim2.fromOffset(0, TOP), UDim2.new(1, 0, 1, -TOP - BOTTOM))
	canvas.Name = "MaterialGraphCanvas"
	canvas.ClipsDescendants = true
	canvas.Active, canvas.InputSink = true, true
	UI.stroke(canvas, colors.border, 1)

	local gridLayer = transparent(canvas, nil, UDim2.fromScale(1, 1))
	local wireLayer = transparent(canvas, nil, UDim2.fromScale(1, 1))
	local nodeLayer = transparent(canvas, nil, UDim2.fromScale(1, 1))
	local inspector = transparent(parent, UDim2.new(0, 0, 1, -BOTTOM), UDim2.new(1, 0, 0, BOTTOM - 20))
	local status = UI.label(parent, instructions, UDim2.new(0, 7, 1, -20), UDim2.new(1, -14, 0, 20),
		textSize.caption, colors.subtext)
	status.TextTruncate = Enum.TextTruncate.AtEnd

	local zoom, pan = 1, ZERO
	local views, wires = {}, {}
	local vertical, horizontal = {}, {}
	local selected, drag, pending, pointerStart
	local ghost = newPath(wireLayer)
	ghost.Visible = false

	local function setStatus(message)
		status.Text = message or instructions
	end

	local function layoutGrid(lines, origin, axisSize, crossSize, isVertical)
		local step = 32 * zoom
		local first = origin % step
		local count = math.max(0, math.floor((axisSize - first) / step) + 1)
		for index = 1, count do
			local line = lines[index]
			if not line then
				line = UI.separator(gridLayer, nil, nil, colors.border)
				line.BackgroundTransparency = 0.55
				line.ZIndex = 1
				lines[index] = line
			end
			local at = first + (index - 1) * step
			line.Position = if isVertical then offset(at, 0) else offset(0, at)
			line.Size = if isVertical then offset(1, crossSize) else offset(crossSize, 1)
			line.Visible = true
		end
		for index = count + 1, #lines do lines[index].Visible = false end
	end

	local function pointFor(node, x, y)
		return pan + Vector2.new(node.x + x, node.y + y) * zoom
	end

	local function layoutNode(view)
		local point = pointFor(view.node, 0, 0)
		view.card.Position = offset(point.X, point.Y)
		view.card.Size = offset(WIDTH * zoom, view.height * zoom)
		for _, child in ipairs(view.parts) do
			child.gui.Position = offset(child.x * zoom, child.y * zoom)
			child.gui.Size = offset(child.width * zoom, child.height * zoom)
			if child.size then child.gui.TextSize = math.max(8, math.round(child.size * zoom)) end
		end
	end

	local function placeWire(record, from, to)
		if record.from ~= from or record.to ~= to then
			record.from, record.to = from, to
			updateCurve(record.path, from, to)
		end
	end

	local function layoutWires()
		for id, inputs in pairs(graph.links) do
			local records = wires[id]
			if not records then
				records = {}
				wires[id] = records
			end
			for key, record in pairs(records) do
				if not inputs[key] then record.path:Destroy() records[key] = nil end
			end
			for key, sourceId in pairs(inputs) do
				local source, target = views[sourceId], views[id]
				local socket = target.inputs[key]
				local record = records[key]
				if not record then
					record = { path = newPath(wireLayer) }
					record.path.Color3 = colors[portColors[socket.spec.kind]]
					records[key] = record
				end
				placeWire(record, pointFor(source.node, WIDTH, source.output.y), pointFor(target.node, 0, socket.y))
			end
		end
	end

	local function layoutGhost()
		if not pending then
			ghost.Visible = false
			return
		end
		local source = views[pending]
		local point = UserInputService:GetMouseLocation() - canvas.AbsolutePosition
		local size = canvas.AbsoluteSize
		point = Vector2.new(math.clamp(point.X, 0, size.X), math.clamp(point.Y, 0, size.Y))
		updateCurve(ghost, pointFor(source.node, WIDTH, source.output.y), point)
		ghost.Color3 = colors[portColors[graph:GetSpec(source.node).output]]
		ghost.Visible = true
	end

	local function layout()
		local size = canvas.AbsoluteSize
		layoutGrid(vertical, pan.X, size.X, size.Y, true)
		layoutGrid(horizontal, pan.Y, size.Y, size.X, false)
		for _, view in pairs(views) do layoutNode(view) end
		layoutWires()
		if pending then layoutGhost() end
	end

	local function fit()
		local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
		for _, view in pairs(views) do
			local node = view.node
			minX, minY = math.min(minX, node.x - 8), math.min(minY, node.y)
			maxX, maxY = math.max(maxX, node.x + WIDTH + 8), math.max(maxY, node.y + view.height)
		end
		local size = canvas.AbsoluteSize
		if size.X > 0 and size.Y > 0 and maxX > minX then
			local extent = Vector2.new(maxX - minX, maxY - minY)
			zoom = math.clamp(math.min((size.X - 26) / extent.X, (size.Y - 26) / extent.Y), MIN_ZOOM, 1)
			pan = (size - extent * zoom) * 0.5 - Vector2.new(minX, minY) * zoom
		end
		layout()
	end

	local function refreshValues()
		for _, view in pairs(views) do
			if view.value then
				local node = view.node
				local value = graph:GetValueText(node)
				if node.kind == "Texture" then
					view.value.Text = if value == "" then "No image" else value:match("[^/\\]+$") or value
					view.thumbnail.Image = value
					view.thumbnail.Visible = value ~= ""
				else
					view.value.Text = value
					if view.swatch then
						local hex = value:sub(2)
						view.swatch.BackgroundColor3 = Color3.fromRGB(tonumber(hex:sub(1, 2), 16),
							tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16))
					end
				end
			end
		end
	end

	local removeButton
	local function refreshInspector()
		UI.clear(inspector)
		removeButton.Visible = selected ~= nil and selected ~= "output"
		local node = selected and graph.nodes[selected]
		if not node then return end

		UI.label(inspector, graph:GetTitle(node), UDim2.fromOffset(7, 1), UDim2.new(1, -14, 0, 22),
			textSize.small, colors.text)
		local value = node.kind and graph:GetValueText(node)
		if value == nil then
			local spec = graph:GetSpec(node)
			local description = if not spec then "Unlinked inputs use the Surface and Textures settings."
				elseif spec.id == "Mix" then "Unlinked defaults are white, black and a factor of 0.5."
				else "Unlinked inputs default to 1."
			local label = UI.label(inspector, description, UDim2.fromOffset(7, 24), UDim2.new(1, -14, 0, 24),
				textSize.caption, colors.subtext)
			label.TextTruncate = Enum.TextTruncate.AtEnd
			return
		end

		local browseWidth = if node.kind == "Texture" then 65 else 0
		local resetWidth = if node.baseKey then 94 else 0
		local field = UI.input(inspector, if node.kind == "Texture" then "Image path or content URI" else node.kind,
			UDim2.fromOffset(7, 24), UDim2.new(1, -14 - browseWidth - resetWidth, 0, 24), { text = value })
		local function commit(text)
			if graph.nodes[node.id] ~= node then return end
			if text == graph:GetValueText(node) then return end
			if graph:SetValue(node, text) then
				onChange()
				setStatus()
				refreshValues()
			else
				setStatus(if node.kind == "Color" then "Enter a six-digit hex color." else "Enter a finite number.")
			end
			if UI.isAlive(field) then field.Text = graph:GetValueText(node) end
		end
		field.FocusLost:Connect(function()
			if UI.isAlive(field) then commit(field.Text) end
		end)
		if browseWidth > 0 then
			UI.button(inspector, "Browse", UDim2.new(1, -7 - browseWidth - resetWidth, 0, 24),
				UDim2.fromOffset(browseWidth - 5, 24), function()
					local path = DialogService:PickFile()
					if path and path ~= "" then commit(path) end
				end)
		end
		if resetWidth > 0 then
			UI.button(inspector, "Use property", UDim2.new(1, -7 - resetWidth, 0, 24),
				UDim2.fromOffset(resetWidth - 5, 24), function()
					node.value = nil
					field.Text = graph:GetValueText(node)
					refreshValues()
					onChange()
					setStatus("The node now follows the material property.")
				end)
		end
	end

	local function selectNode(id)
		local previous = selected
		selected = id
		if previous ~= id then
			if views[previous] then UI.setButtonState(views[previous].header, nil) end
			if views[id] then UI.setButtonState(views[id].header, "selected") end
			refreshInspector()
		end
	end

	local function clearPending()
		pending, pointerStart = nil, nil
		ghost.Visible = false
	end

	local function connect(id, key)
		local success, message = graph:Connect(pending, id, key)
		if success then
			clearPending()
			layoutWires()
			onChange()
		end
		setStatus(message)
	end

	local function nodeView(node)
		local inputs = graph:GetInputs(node)
		local spec = graph:GetSpec(node)
		local height = if spec and spec.initial then 64 else TITLE + #inputs * ROW + 6
		local card = UI.card(nodeLayer, nil, nil, { color = colors.surface, borderColor = colors.borderStrong })
		card.Name = graph:GetTitle(node)
		card.ZIndex = 3
		card.Active, card.InputSink = true, true
		local view = { node = node, card = card, parts = {}, inputs = {}, height = height }
		views[node.id] = view

		local function part(gui, x, y, width, height, layer, size)
			gui.ZIndex = layer
			table.insert(view.parts, { gui = gui, x = x, y = y, width = width, height = height, size = size })
			return gui
		end

		local button, label, record = UI.button(card, graph:GetTitle(node), nil, nil, nil, {
			textColor = colors.text, color = colors.panelRaised, textY = 0,
			textSize = textSize.small, border = false, radius = UI.tokens.radius.xs,
		})
		label.TextTruncate = Enum.TextTruncate.AtEnd
		part(button, 1, 1, WIDTH - 2, TITLE - 2, 4)
		part(label, 7, 0, WIDTH - 16, TITLE - 2, 5, textSize.small)
		view.header = record
		button.InputBegan:Connect(function(input)
			if input.UserInputType ~= LEFT then return end
			clearPending()
			selectNode(node.id)
			drag = { node = node, mouse = UserInputService:GetMouseLocation(), origin = Vector2.new(node.x, node.y), button = LEFT }
		end)

		local function socket(x, y, kind)
			local dot = UI.button(card, "", nil, nil, nil, {
				color = colors[portColors[kind]], hoverColor = colors.text,
				borderColor = colors.panel, radius = 6, paddingX = 0,
			})
			part(dot, x - 6, y - 6, 12, 12, 6)
			return dot
		end

		for index, input in ipairs(inputs) do
			local y = TITLE + (index - 0.5) * ROW
			local dot = socket(0, y, input.kind)
			view.inputs[input.key] = { gui = dot, y = y, spec = input }
			part(UI.label(card, input.label, nil, nil, textSize.caption, colors.subtext),
				13, y - ROW / 2, WIDTH - 30, ROW, 5, textSize.caption)
			dot.InputBegan:Connect(function(event)
				if event.UserInputType == LEFT and pending then
					connect(node.id, input.key)
					pointerStart = nil
				elseif event.UserInputType == POINTER.MouseButton2 and graph.links[node.id][input.key] then
					graph.links[node.id][input.key] = nil
					layoutWires()
					onChange()
					setStatus("Disconnected " .. input.label .. ".")
				end
			end)
		end

		if spec then
			local y = TITLE + ROW / 2
			local dot = socket(WIDTH, y, spec.output)
			view.output = { y = y }
			dot.InputBegan:Connect(function(input)
				if input.UserInputType ~= LEFT then return end
				selectNode(node.id)
				pending = node.id
				pointerStart = UserInputService:GetMouseLocation()
				setStatus("Connect " .. graph:GetTitle(node) .. " to a " .. spec.output:lower() .. " input.")
				layoutGhost()
			end)
			if spec.initial then
				local x = 8
				if node.kind == "Texture" then
					view.thumbnail = part(UI.image(card, "", nil, nil), 8, 31, 31, 25, 5)
					view.thumbnail.ScaleType = Enum.ScaleType.Fit
					x = 44
				elseif node.kind == "Color" then
					view.swatch = part(UI.frame(card, nil, nil, colors.input, UI.tokens.radius.xs), 8, 33, 23, 20, 5)
					x = 37
				end
				view.value = part(UI.label(card, "", nil, nil, textSize.caption, colors.subtext),
					x, 30, WIDTH - x - 16, 28, 5, textSize.caption)
				view.value.TextTruncate = Enum.TextTruncate.AtEnd
			end
		end
	end

	local function rebuild()
		for _, records in pairs(wires) do
			for _, record in pairs(records) do record.path:Destroy() end
		end
		UI.clear(nodeLayer)
		table.clear(views)
		table.clear(wires)
		for _, node in ipairs(graph.order) do nodeView(node) end
		if views[selected] then UI.setButtonState(views[selected].header, "selected") end
		refreshValues()
		refreshInspector()
		layout()
	end

	local items = {}
	for _, kind in ipairs(Graph.Kinds) do table.insert(items, { value = kind.id, label = kind.title }) end
	local _, _, addMenu = UI.dropdown(parent, "Add node", UDim2.fromOffset(0, 0), UDim2.fromOffset(105, 25),
		"builtin://global-icons/chevron-down.svg", {
			items = items, keepLabel = true, showSearch = false, onChanged = function(kind)
				local point = (canvas.AbsoluteSize * 0.5 - pan) / zoom
				local x, y = point.X - WIDTH * 0.5, point.Y - 32
				-- Stagger repeated adds at the same view center so each header stays reachable.
				for _, node in ipairs(graph.order) do
					if math.abs(node.x - x) < 10 and math.abs(node.y - y) < 10 then x += 16 y += 28 end
				end
				local node = graph:Add(kind, x, y)
				if not node then setStatus("The graph has reached its node limit.") return end
				clearPending()
				selected = node.id
				rebuild()
				onChange()
				setStatus()
			end,
		})
	UI.button(parent, "Frame all", UDim2.fromOffset(110, 0), UDim2.fromOffset(73, 25), fit)
	removeButton = UI.button(parent, "Delete node", UDim2.fromOffset(188, 0), UDim2.fromOffset(97, 25), function()
		local target = selected and graph.nodes[selected]
		local current = graph
		if not target or target.id == "output" then return end
		UI.confirm("Delete node", "Delete " .. graph:GetTitle(target) .. " and its connections?", function()
			if graph ~= current or graph.nodes[target.id] ~= target then return end
			clearPending()
			graph:Remove(target.id)
			if selected == target.id then selected = nil end
			rebuild()
			onChange()
			setStatus()
		end)
	end)

	local connections = {}
	table.insert(connections, UI.onThemeChanged(function()
		for id, records in pairs(wires) do
			for key, record in pairs(records) do
				record.path.Color3 = colors[portColors[views[id].inputs[key].spec.kind]]
			end
		end
		refreshValues()
		if pending then layoutGhost() end
	end))
	local needsFit = true
	table.insert(connections, canvas:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		if needsFit and canvas.AbsoluteSize.X > 0 and canvas.AbsoluteSize.Y > 0 then
			needsFit = false
			fit()
		else
			layout()
		end
	end))
	table.insert(connections, UserInputService.InputBegan:Connect(function(input)
		if not isVisible() or addMenu:IsOpen() then return end
		if input.KeyCode == Enum.KeyCode.Escape and pending then
			clearPending()
			setStatus()
		end
		local mouse = UserInputService:GetMouseLocation()
		if input.UserInputType == POINTER.MouseButton3 and UI.pointInside(canvas, mouse) then
			clearPending()
			drag = { mouse = mouse, origin = pan, button = POINTER.MouseButton3 }
		end
	end))
	canvas.InputBegan:Connect(function(input)
		if input.UserInputType ~= LEFT then return end
		local mouse = UserInputService:GetMouseLocation()
		for _, view in pairs(views) do
			if UI.pointInside(view.card, mouse) then return end
		end
		clearPending()
		selectNode(nil)
		setStatus()
	end)

	table.insert(connections, UserInputService.InputChanged:Connect(function(input)
		if not isVisible() then
			drag = nil
			clearPending()
			return
		end
		local mouse = UserInputService:GetMouseLocation()
		if input.UserInputType == POINTER.MouseMovement then
			if drag then
				local delta = mouse - drag.mouse
				if drag.node then
					local point = drag.origin + delta / zoom
					drag.node.x, drag.node.y = math.clamp(point.X, -10000, 10000), math.clamp(point.Y, -10000, 10000)
					layoutNode(views[drag.node.id])
					layoutWires()
				else
					pan = drag.origin + delta
					layout()
				end
			elseif pending then
				layoutGhost()
			end
		elseif input.UserInputType == POINTER.MouseWheel and not drag and not addMenu:IsOpen()
			and UI.pointInside(canvas, mouse) then
			local point = mouse - canvas.AbsolutePosition
			local nextZoom = math.clamp(zoom * 1.14 ^ input.Position.Z, MIN_ZOOM, MAX_ZOOM)
			pan = point - (point - pan) * (nextZoom / zoom)
			zoom = nextZoom
			layout()
		end
	end))

	table.insert(connections, UserInputService.InputEnded:Connect(function(input)
		if drag and input.UserInputType == drag.button then drag = nil end
		if input.UserInputType ~= LEFT or not pending or not pointerStart then return end
		local mouse = UserInputService:GetMouseLocation()
		local start = pointerStart
		pointerStart = nil
		if isVisible() and UI.pointInside(canvas, mouse) then
			for id, view in pairs(views) do
				for key, target in pairs(view.inputs) do
					if UI.pointInside(target.gui, mouse) then connect(id, key) return end
				end
			end
		end
		if (mouse - start).Magnitude > 6 then clearPending() setStatus() end
	end))

	parent.Destroying:Connect(function()
		for _, connection in ipairs(connections) do connection:Disconnect() end
	end)

	rebuild()
	return {
		SetGraph = function(nextGraph)
			clearPending()
			graph, drag, selected = nextGraph, nil, nil
			rebuild()
			fit()
			setStatus()
		end,
		RefreshValues = function(refreshField)
			refreshValues()
			if refreshField then refreshInspector() end
		end,
		CancelInteraction = function()
			drag = nil
			clearPending()
			setStatus()
		end,
	}
end

return { new = new }
