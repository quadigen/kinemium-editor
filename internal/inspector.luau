local Preferences = require("@internal/preferences")
if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")

local StudioThemeService = game:GetService("StudioThemeService")
local theme = StudioThemeService.SelectedTheme
local Selection = game:GetService("Selection")
local PlaytestTree = require("@internal/playtest_tree")
local CollectionService = game:GetService("CollectionService")
local docker = require("@internal/docker")
local picker = require("@internal/picker")
local objectPreview = require("@internal/inspector_preview")
local FontPicker = require("@internal/font_widget")
local Values = require("@internal/code_values")

local colors = UI.tokens.color
local tokens = UI.tokens
local inspectorColorPopup
local inspectorSequencePopup

local function closeInspectorSequenceEditor()
	if inspectorSequencePopup then
		inspectorSequencePopup.close()
	end
end

local function closeInspectorColorPicker()
	if inspectorColorPopup then
		inspectorColorPopup.close()
	end
end

local instanceProperties = {
	PrimaryPart = true,
	Adornee = true,
	Part0 = true,
	Part1 = true,
	Attachment0 = true,
	Attachment1 = true,
	CameraSubject = true,
	SoundGroup = true,
}

local function is2DHolder(object)
	return object ~= nil and (object:IsA("Model2D") or object:IsA("Constraint2D"))
end

local function partFilter(i, object)
	if is2DHolder(object) then
		return i:IsA("Part2D")
	end
	return i:IsA("BasePart")
end

local function attachmentFilter(i, object)
	if is2DHolder(object) then
		return i:IsA("Attachment2D")
	end
	return i:IsA("Attachment")
end

local instanceFilters = {
	PrimaryPart = function(i, object)
		return partFilter(i, object) and i:IsDescendantOf(object)
	end,
	Part0 = partFilter,
	Part1 = partFilter,
	Attachment0 = attachmentFilter,
	Attachment1 = attachmentFilter,
}

local function resolveDatatype(object, name, value)
	if value == nil then
		if instanceProperties[name] or string.match(name, "^PinAttachment%d+$")
			or (name == "Value" and object:IsA("ObjectValue")) then
			return "Instance"
		end
	end
	return typeof(value)
end

local categories = {
	Name = "Object",
	Parent = "Object",
	Archivable = "Object",
	ClassName = "Object",

	Color = "Appearance",
	Transparency = "Appearance",
	Reflectance = "Appearance",
	Material = "Appearance",
	MaterialVariant = "Appearance",

	BackgroundColor3 = "Appearance",
	BackgroundTransparency = "Appearance",
	TextColor3 = "Appearance",
	TextTransparency = "Appearance",
	PlaceholderColor3 = "Appearance",
	CaretColor3 = "Appearance",
	SelectionColor3 = "Appearance",
	SelectionTransparency = "Appearance",
	FocusColor3 = "Appearance",
	Image = "Appearance",
	Visible = "Appearance",
	BorderSizePixel = "Appearance",

	CFrame = "Transform",
	Position = "Transform",
	Size = "Transform",
	Orientation = "Transform",
	AnchorPoint = "Transform",

	Anchored = "Behavior",
	CanCollide = "Behavior",
	CastShadow = "Behavior",
	CanTouch = "Behavior",
	Active = "Behavior",
	Selectable = "Behavior",
	ClipsDescendants = "Behavior",
	Enabled = "Behavior",
	Playing = "Behavior",
	Looped = "Behavior",
	TextEditable = "Behavior",
	ClearTextOnFocus = "Behavior",
	SelectAllOnFocus = "Behavior",

	Text = "Text",
	PlaceholderText = "Text",
	TextSize = "Text",
	MaxLength = "Text",

	Volume = "Sound",
	Pitch = "Sound",
	SoundId = "Sound",
	Attachment0 = "Cloth Pins",
	Attachment1 = "Cloth Pins",
	CustomPins = "Cloth Pins",
}

local categoryOrder = {
	Object = 1,
	Transform = 2,
	Appearance = 3,
	Text = 4,
	Behavior = 5,
	Sound = 6,
	["Cloth Pins"] = 7,
	Uncategorized = 8,
	Uniforms = 8,
	Attributes = 9,
	Tags = 10,
}

local readonlyProperties = {
	ClassName = true,
	Parent = true,
	AbsolutePosition = true,
	AbsoluteSize = true,
	SelectedText = true,
	CurrentPhysicalProperties = true,
}

local panel, content = UI.window(
	"Inspector",
	theme.InspectorCoordinates.Position,
	theme.InspectorCoordinates.Size,
	"Inspector",
	{ managedLayout = true, backdrop = true }
)
panel:GetPropertyChangedSignal("Visible"):Connect(function()
	StudioThemeService:SetDockWindowVisible("Inspector", panel.Visible)
end)
Preferences.observe("showProperties", function(value)
	panel.Visible = value
end)

local inset = UI.metrics.panelInset

local searchBox = UI.input(
	content,
	"Search Properties…",
	UDim2.fromOffset(inset, inset),
	UDim2.new(1, -inset * 2, 0, UI.metrics.inputHeight),
	{
		focusColor = tokens.color.focus,
		caretColor = tokens.color.accent,
		selectionColor = tokens.color.selection,
	}
)

local list = UI.create("ScrollingFrame", {
	Position = UDim2.fromOffset(inset, inset + UI.metrics.inputHeight + inset),

	Size = UDim2.new(1, -inset * 2, 1, -(inset * 3 + UI.metrics.inputHeight)),

	BackgroundColor3 = tokens.color.surface,
	BackgroundTransparency = 1,
	BorderSizePixel = 0,

	CanvasPosition = Vector2.new(0, 0),
	CanvasSize = UDim2.new(1, 0, 0, 0),

	ScrollingEnabled = true,
	ScrollSpeed = 38,

	SmoothScrollingEnabled = true,
	ScrollSmoothness = 18,

	ScrollBarThickness = 5,
	ScrollBarImageColor3 = tokens.color.subtext,
	ScrollBarImageTransparency = 0.4,
	ScrollBarAutoHide = true,
	ScrollBarFadeDelay = 0.45,
	ScrollBarFadeSpeed = 12,
	ScrollBarMinimumHandleSize = 24,

	ClipsDescendants = true,
	Active = true,
	InputSink = true,
}, content)

local collapsed = {}

local renderedControllers = {}

local lastStructure = ""
local signatureClock = 0

local SIGNATURE_INTERVAL = 6
local rebuilding = false
local pendingRows = {}
local nextPendingRow = 1
local PROPERTY_BUILD_BUDGET = 0.003

local BUBBLE_GAP = 7
local CATEGORY_HEADER_HEIGHT = 26
local PROPERTY_HEIGHT = UI.metrics.propertyRow

local TweenService = game:GetService("TweenService")

local TOGGLE_INFO = TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local outerLayout = UI.create("UIListLayout", {
	SortOrder = Enum.SortOrder.LayoutOrder,
	Padding = UDim.new(0, UI.variant("group") == "card" and BUBBLE_GAP or 0),
}, list)

local animations = {}
local heights = {}
local canvasTween
local lastObject

local function targetCanvasHeight()
	local total, count = 0, 0

	for _, anim in pairs(animations) do
		total += anim.target
		count += 1
	end

	total += math.max(count - 1, 0) * BUBBLE_GAP

	return math.max(total + inset, list.AbsoluteSize.Y)
end

local function setCanvas(animated)
	local goal = UDim2.new(1, 0, 0, targetCanvasHeight())

	if canvasTween then
		canvasTween:Cancel()
		canvasTween = nil
	end

	if animated and not (UI.shared and UI.shared().reduceMotion) then
		canvasTween = TweenService:Create(list, TOGGLE_INFO, { CanvasSize = goal })
		canvasTween:Play()
	else
		list.CanvasSize = goal
	end
end

local function animateBubble(anim)
	if anim.tween then
		anim.tween:Cancel()
		anim.tween = nil
	end

	if UI.shared and UI.shared().reduceMotion then
		anim.bubble.Size = UDim2.new(1, 0, 0, anim.target)
		return
	end

	anim.tween = TweenService:Create(anim.bubble, TOGGLE_INFO, {
		Size = UDim2.new(1, 0, 0, anim.target),
	})

	anim.tween:Play()
end

local function selectedObjects()
	if PlaytestTree.role then
		return PlaytestTree.selected and { PlaytestTree.selected } or {}
	end
	return table.clone(Selection:Get() or {})
end

local function attributeName(propertyName)
	return string.match(propertyName, "^attr:(.+)$")
end

local function propertyValue(object, property)
	if type(object) == "table" and object.__inspectorTargets then
		object = object.__inspectorBuildTarget or object.__inspectorTargets[1]
	end
	local attribute = attributeName(property)
	local ok, value = pcall(function()
		if attribute then
			return object:GetAttribute(attribute)
		end
		return object[property]
	end)

	if ok then
		return value
	end

	return nil
end

local function displayValue(value)
	if value == nil then
		return ""
	end

	local text = tostring(value)

	if #text > 25 then
		return string.sub(text, 1, 22) .. "…"
	end

	return text
end

local function propertiesFor(object)
	local names = {
		"Name",
		"ClassName",
		"Parent",
		"Archivable",
	}

	local seen = {
		Name = true,
		ClassName = true,
		Parent = true,
		Archivable = true,
	}

	local ok, reflected = pcall(function()
		return object:GetProperties()
	end)

	if ok and type(reflected) == "table" then
		for _, name in ipairs(reflected) do
			if not seen[name] then
				seen[name] = true
				table.insert(names, name)
			end
		end
	end

	if object:IsA("Cloth") and object.CustomPins then
		-- The grid can contain thousands of vertices. Expose only assigned
		-- pins instead of creating thousands of property rows every frame.
		local okPins, pins = pcall(function()
			return object:GetPins()
		end)
		local indices = {}
		if okPins and type(pins) == "table" then
			for index, attachment in pairs(pins) do
				if type(index) == "number" and attachment then
					table.insert(indices, index)
				end
			end
		end
		table.sort(indices)
		for _, index in ipairs(indices) do
			for _, prefix in ipairs({ "PinAttachment", "PinOffset", "PinWeight" }) do
				local name = prefix .. index
				if not seen[name] then
					seen[name] = true
					table.insert(names, name)
				end
			end
		end
	end

	return names
end

local function getSearchQuery()
	return string.lower(searchBox.Text or "")
end

local function propertyMatchesSearch(propertyName, value, query)
	if query == "" then
		return true
	end

	local name = string.lower(propertyName)
	local valueText = string.lower(displayValue(value))
	local datatype = string.lower(typeof(value))

	return string.find(name, query, 1, true) ~= nil
		or string.find(valueText, query, 1, true) ~= nil
		or string.find(datatype, query, 1, true) ~= nil
end

local uniformCounts = {
	float = 1,
	float2 = 2,
	float3 = 3,
	float4 = 4,
	float3x3 = 9,
	float4x4 = 16,
	mat3 = 9,
	mat4 = 16,
}

local uniformReserved = {
	inputTexture = true,
	sceneTexture = true,
	depthTexture = true,
	time = true,
	deltaTime = true,
	resolution = true,
	texelSize = true,
	focal = true,
	nearPlane = true,
	farPlane = true,
	cameraPosition = true,
	cameraRight = true,
	cameraUp = true,
	cameraForward = true,
	sunDirection = true,
	sunIntensity = true,
	sunLightIntensity = true,
	sunColor = true,
	skyColor = true,
	viewMatrix = true,
	projectionMatrix = true,
	inverseViewMatrix = true,
	inverseProjectionMatrix = true,
	viewProjectionMatrix = true,
	inverseViewProjectionMatrix = true,
	viewportOrigin = true,
	size = true,
	backgroundColor = true,
	guiTransform = true,
}

local function shaderUniformDefinitions(object)
	local source = object.Source or ""
	local definitions = {}
	for typeName, name in string.gmatch(source, "type%s*:%s*(%w+)%s*,%s*name%s*:%s*(%w+)") do
		if uniformCounts[typeName] and not uniformReserved[name] then
			definitions[name] = uniformCounts[typeName]
		end
	end
	for name, typeName in string.gmatch(source, "name%s*:%s*(%w+)%s*,%s*type%s*:%s*(%w+)") do
		if uniformCounts[typeName] and not uniformReserved[name] then
			definitions[name] = uniformCounts[typeName]
		end
	end
	for typeName, name in string.gmatch(source, "uniform%s+(%w+)%s+(%w+)%s*;") do
		if uniformCounts[typeName] and not uniformReserved[name] then
			definitions[name] = uniformCounts[typeName]
		end
	end
	return definitions
end

local function buildStructure(object, searchQuery)
	if not object then
		return nil, "none|search=" .. searchQuery
	end

	if PlaytestTree.role then
		local visible, pieces = {}, { PlaytestTree.role, object.Id, searchQuery }
		local values = PlaytestTree.properties()
		if propertyMatchesSearch("InstanceId", object.Id, searchQuery) then
			table.insert(
				visible,
				{ name = "InstanceId", value = object.Id, datatype = "__remoteId", category = "Uncategorized" }
			)
			table.insert(pieces, "InstanceId")
		end
		local keys = {}
		for name in pairs(values) do
			table.insert(keys, name)
		end
		table.sort(keys)
		for _, name in ipairs(keys) do
			local value = values[name]
			local isReference = type(value) == "table" and value.InstanceId ~= nil
			local referenceId = isReference and value.InstanceId or nil
			if isReference then
				local target = PlaytestTree.nodes[value.InstanceId]
				value = target and target.Name or value.InstanceId
			end
			if propertyMatchesSearch(name, value, searchQuery) then
				local datatype = isReference and "__remoteReference" or typeof(value)
				table.insert(visible, {
					name = name,
					value = value,
					referenceId = referenceId,
					datatype = datatype,
					category = categories[name] or (string.match(name, "^Pin[A-Z]") and "Cloth Pins") or "Uncategorized",
				})
				table.insert(pieces, name .. ":" .. datatype)
			end
		end
		return visible, table.concat(pieces, "|")
	end

	local visible = {}

	local pieces = {
		object:GetFullName(),
		"search=" .. searchQuery,
	}

	for _, name in ipairs(propertiesFor(object)) do
		local value = propertyValue(object, name)

		if propertyMatchesSearch(name, value, searchQuery) then
			-- Nil-valued reference fields still need their Instance picker.
			-- Preserve the same adapter before and after assigning an object.
			local datatype = resolveDatatype(object, name, value)

			table.insert(visible, {
				name = name,
				value = value,
				datatype = datatype,
				category = categories[name] or (string.match(name, "^Pin[A-Z]") and "Cloth Pins") or "Uncategorized",
			})

			table.insert(pieces, name .. ":" .. datatype)
		end
	end

	if object:IsA("PostProcess") or object:IsA("UIShader") or object:IsA("MaterialVariant") then
		local configured = {}
		local ok, uniforms = pcall(function()
			return object:GetUniforms()
		end)
		if ok and type(uniforms) == "table" then
			configured = uniforms
		end
		local definitions = shaderUniformDefinitions(object)
		local names = {}
		for name in pairs(configured) do
			if not uniformReserved[name] then
				definitions[name] = definitions[name] or (type(configured[name]) == "table" and #configured[name] or 1)
			end
		end
		for name in pairs(definitions) do
			table.insert(names, name)
		end
		table.sort(names)
		for _, name in ipairs(names) do
			local value = configured[name]
			if propertyMatchesSearch(name, value, searchQuery) then
				local propertyName = "uniform:" .. name
				table.insert(visible, {
					name = propertyName,
					label = name,
					sortName = name,
					value = value,
					uniformCount = definitions[name],
					uniform = true,
					datatype = "__uniform",
					category = "Uniforms",
					removable = value ~= nil
						and not (
							object:IsA("MaterialVariant")
							and (name == "baseColor" or name == "roughness" or name == "metallic")
						),
				})
				table.insert(
					pieces,
					propertyName .. ":" .. tostring(definitions[name]) .. ":" .. tostring(value ~= nil)
				)
			end
		end
		if searchQuery == "" then
			table.insert(visible, {
				name = "add:uniform",
				label = "Add Uniform",
				sortName = "~",
				datatype = "__addUniform",
				category = "Uniforms",
				isAdd = true,
			})
			table.insert(pieces, "add:uniform")
		end
	end

	-- Attributes (sorted so the signature is stable between ticks)
	local attributeNames = {}
	local okAttributes, attributes = pcall(function()
		return object:GetAttributes()
	end)

	if okAttributes and type(attributes) == "table" then
		for name in pairs(attributes) do
			table.insert(attributeNames, name)
		end
		table.sort(attributeNames)
	end

	for _, name in ipairs(attributeNames) do
		local value = attributes[name]

		if propertyMatchesSearch(name, value, searchQuery) then
			local datatype = typeof(value)
			local propertyName = "attr:" .. name

			table.insert(visible, {
				name = propertyName,
				label = name,
				sortName = name,
				value = value,
				datatype = datatype,
				category = "Attributes",
				attribute = true,
			})

			table.insert(pieces, propertyName .. ":" .. datatype)
		end
	end

	if searchQuery == "" then
		table.insert(visible, {
			name = "add:attribute",
			label = "Add Attribute",
			sortName = "~",
			datatype = "__addAttribute",
			category = "Attributes",
			isAdd = true,
		})
		table.insert(pieces, "add:attribute")
	end

	-- Tags
	local tagNames = {}
	local okTags, tags = pcall(function()
		return CollectionService:GetTags(object)
	end)

	if okTags and type(tags) == "table" then
		for _, tag in ipairs(tags) do
			table.insert(tagNames, tag)
		end
		table.sort(tagNames)
	end

	for _, tag in ipairs(tagNames) do
		if propertyMatchesSearch(tag, tag, searchQuery) then
			table.insert(visible, {
				name = "tag:" .. tag,
				label = "Tag",
				sortName = tag,
				value = tag,
				datatype = "__tag",
				category = "Tags",
			})

			table.insert(pieces, "tag:" .. tag)
		end
	end

	if searchQuery == "" then
		table.insert(visible, {
			name = "add:tag",
			label = "Add Tag",
			sortName = "~",
			datatype = "__addTag",
			category = "Tags",
			isAdd = true,
		})
		table.insert(pieces, "add:tag")
	end

	return visible, table.concat(pieces, "|")
end

local function buildMergedStructure(objects, searchQuery)
	local primary = objects[1]
	local target = { __inspectorTargets = objects }
	local pieces = { "merged", tostring(#objects), "search=" .. searchQuery }
	for _, object in ipairs(objects) do
		table.insert(pieces, tostring(object))
	end
	local common = {}
	for index = 2, #objects do
		local names = {}
		for _, name in ipairs(propertiesFor(objects[index])) do
			names[name] = true
		end
		common[index] = names
	end
	local visible = {}
	for _, name in ipairs(propertiesFor(primary)) do
		local shared = true
		for index = 2, #objects do
			if not common[index][name] then
				shared = false
				break
			end
		end
		if shared then
			local value = propertyValue(primary, name)
			local datatype = resolveDatatype(primary, name, value)
			local mixed = false
			for index = 2, #objects do
				local other = objects[index]
				local nextValue = propertyValue(other, name)
				local nextDatatype = resolveDatatype(other, name, nextValue)
				if nextDatatype ~= datatype
					or (datatype == "EnumItem" and value.EnumType ~= nextValue.EnumType)
				then
					shared = false
					break
				end
				if value ~= nextValue then
					mixed = true
				end
			end
			if shared and propertyMatchesSearch(name, mixed and "" or value, searchQuery) then
				table.insert(visible, {
					name = name,
					value = value,
					mixed = mixed,
					datatype = datatype,
					category = categories[name] or (string.match(name, "^Pin[A-Z]") and "Cloth Pins") or "Uncategorized",
				})
				table.insert(pieces, name .. ":" .. datatype)
			end
		end
	end
	local attributeTables = {}
	for index, object in ipairs(objects) do
		local ok, attributes = pcall(function()
			return object:GetAttributes()
		end)
		attributeTables[index] = ok and type(attributes) == "table" and attributes or {}
	end
	local primaryAttributes = attributeTables[1]
	if next(primaryAttributes) then
		local names = {}
		for name in pairs(primaryAttributes) do
			table.insert(names, name)
		end
		table.sort(names)
		for _, name in ipairs(names) do
			local value = primaryAttributes[name]
			local datatype = typeof(value)
			local mixed, shared = false, true
			for index = 2, #objects do
				local attributes = attributeTables[index]
				if typeof(attributes[name]) ~= datatype then
					shared = false
					break
				end
				if value ~= attributes[name] then
					mixed = true
				end
			end
			if shared and propertyMatchesSearch(name, mixed and "" or value, searchQuery) then
				local propertyName = "attr:" .. name
				table.insert(visible, {
					name = propertyName,
					label = name,
					sortName = name,
					value = value,
					mixed = mixed,
					datatype = datatype,
					category = "Attributes",
					attribute = true,
				})
				table.insert(pieces, propertyName .. ":" .. datatype)
			end
		end
	end
	return target, visible, table.concat(pieces, "|")
end

local function watchEditor(field, commit)
	field.FocusLost:Connect(function()
		if rebuilding or not UI.isAlive(field) then
			return
		end
		local ok, err = pcall(commit)
		if not ok then
			warn("Failed to commit property: " .. tostring(err))
		end
	end)
end

local setMergedProperty
local function setProperty(object, propertyName, value, suppressHistory)
	if type(object) == "table" and object.__detachedValue then
		return object.__detachedValue(value)
	end
	if type(object) == "table" and object.__inspectorTargets then
		return setMergedProperty(object, propertyName, function()
			return value
		end, suppressHistory)
	end
	if type(object) == "table" and object.Id then
		return PlaytestTree.setProperty(object, propertyName, value)
	end
	if PlaytestTree.role then
		return false
	end
	local attribute = attributeName(propertyName)
	local before = propertyValue(object, propertyName)
	if typeof(before) == "Content" and type(value) == "string" then
		value = Content.fromUri(value)
	end
	local success = pcall(function()
		if attribute then
			object:SetAttribute(attribute, value)
		else
			object[propertyName] = value
		end
	end)
	if success and not suppressHistory and not UI.history.isReplaying() then
		local after = propertyValue(object, propertyName)
		UI.history.recordProperty(object, propertyName, before, after, tostring(object) .. "|" .. propertyName)
	end
	return success
end

local function recordMergedHistory(propertyName, changes)
	if UI.history.isReplaying() or #changes == 0 then
		return
	end
	local function restore(key)
		for _, change in ipairs(changes) do
			setProperty(change.object, propertyName, change[key], true)
		end
	end
	UI.history.record("Edit " .. propertyName .. " on " .. tostring(#changes) .. " objects", function()
		restore("before")
	end, function()
		restore("after")
	end)
end

setMergedProperty = function(object, propertyName, valueForTarget, suppressHistory)
	local current = Selection:Get() or {}
	if #current ~= #object.__inspectorTargets then
		return false
	end
	local present = {}
	for _, target in ipairs(current) do
		present[target] = true
	end
	for _, target in ipairs(object.__inspectorTargets) do
		if not present[target] then
			return false
		end
	end
	local changes = {}
	local function rollback()
		for index = #changes, 1, -1 do
			local change = changes[index]
			setProperty(change.object, propertyName, change.before, true)
		end
	end
	for _, target in ipairs(object.__inspectorTargets) do
		local before = propertyValue(target, propertyName)
		local ok, value, valid = pcall(valueForTarget, target)
		if not ok or valid == false or not setProperty(target, propertyName, value, true) then
			rollback()
			return false
		end
		local after = propertyValue(target, propertyName)
		if before ~= after then
			table.insert(changes, { object = target, before = before, after = after })
		end
	end
	if not suppressHistory then
		recordMergedHistory(propertyName, changes)
	end
	return true
end

local function openInspectorColorPicker(anchor, color, callback)
	closeInspectorColorPicker()
	closeInspectorSequenceEditor()
	UI.closeDropdown(true)
	local root = UI.create("Frame", {
		Name = "InspectorColorPopup",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ZIndex = 99999,
	}, UI.contextMenuOverlay())
	local destroyConnection, keyConnection
	local popup = { anchor = anchor }
	function popup.close()
		if inspectorColorPopup ~= popup then
			return
		end
		inspectorColorPopup = nil
		if destroyConnection then
			destroyConnection:Disconnect()
		end
		if keyConnection then
			keyConnection:Disconnect()
		end
		UI.forgetButtons(root)
		root:Destroy()
	end
	inspectorColorPopup = popup
	local outside = UI.create("TextButton", {
		Name = "Dismiss",
		Text = "",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = true,
		Selectable = false,
		InputSink = true,
		AutoButtonColor = false,
		ZIndex = 99999,
	}, root)
	outside.Activated:Connect(popup.close)
	local p, s = anchor.AbsolutePosition, anchor.AbsoluteSize
	local bounds = workspace:GetWindowDimensions()
	local x = math.clamp(p.X, 4, math.max(4, bounds.X - 256))
	local y = p.Y + s.Y + 4
	if y + 458 > bounds.Y - 4 then
		y = p.Y - 462
	end
	y = math.clamp(y, 4, math.max(4, bounds.Y - 462))
	local frame, controller = UI.colorPicker(
		root,
		UDim2.fromOffset(x, y),
		UI.colorPickerSize and UI.colorPickerSize() or UDim2.fromOffset(252, 458),
		color,
		callback,
		{ onConfirm = popup.close, onCancel = popup.close }
	)
	frame.Active, frame.InputSink, frame.Visible = true, true, true
	popup.controller = controller
	local close = UI.create("TextButton", {
		Name = "Close",
		Text = "",
		Position = UDim2.new(1, -28, 0, 5),
		Size = UDim2.fromOffset(22, 22),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		TextColor3 = tokens.color.text,
		TextSize = 16,
		Active = true,
		Selectable = true,
		InputSink = true,
		AutoButtonColor = false,
		ZIndex = 100002,
	}, frame)
	if UI.registerFocusable then UI.registerFocusable(close) end
	if UI.setAccessibleName then UI.setAccessibleName(close, "Close color picker") end
	local closeGlyph = UI.image(
		close,
		"builtin://global-icons/x.svg",
		UDim2.new(0.5, -6, 0.5, -6),
		UDim2.fromOffset(12, 12)
	)
	closeGlyph.ImageColor3 = tokens.color.text
	closeGlyph.ZIndex = close.ZIndex + 1
	local closeFocus =
		UI.focusRing(close, { color = tokens.color.focus, thickness = UI.metrics.ringWidth or 2 })
	close.Activated:Connect(popup.close)
	destroyConnection = anchor.Destroying:Connect(popup.close)
	keyConnection = game:GetService("UserInputService").InputBegan:Connect(function(input)
		if input.KeyCode == Enum.KeyCode.Escape then
			popup.close()
		end
	end)
end

local function openInspectorSequenceEditor(anchor, object, property, value, isColor)
	closeInspectorColorPicker()
	closeInspectorSequenceEditor()
	UI.closeDropdown(true)
	local root = UI.create("Frame", {
		Name = "InspectorSequencePopup",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ZIndex = 99999,
	}, UI.contextMenuOverlay())
	local destroyConnection, keyConnection
	local popup = { anchor = anchor }
	function popup.close()
		if inspectorSequencePopup ~= popup then
			return
		end
		inspectorSequencePopup = nil
		if destroyConnection then
			destroyConnection:Disconnect()
		end
		if keyConnection then
			keyConnection:Disconnect()
		end
		UI.forgetButtons(root)
		root:Destroy()
	end
	inspectorSequencePopup = popup
	local outside = UI.create("TextButton", {
		Name = "Dismiss",
		Text = "",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = true,
		Selectable = false,
		InputSink = true,
		AutoButtonColor = false,
		ZIndex = 99999,
	}, root)
	outside.Activated:Connect(popup.close)

	local popupWidth = 336
	local popupHeight = isColor and 196 or 260
	local anchorX = tonumber(anchor.AbsolutePosition.X) or 0
	local anchorY = tonumber(anchor.AbsolutePosition.Y) or 0
	local anchorHeight = tonumber(anchor.AbsoluteSize.Y) or 0
	local bounds = workspace:GetWindowDimensions()
	local x = math.clamp(anchorX, 4, math.max(4, bounds.X - popupWidth - 4))
	local y = anchorY + anchorHeight + 6
	if y + popupHeight > bounds.Y - 4 then
		y = anchorY - popupHeight - 6
	end
	y = math.clamp(y, 4, math.max(4, bounds.Y - popupHeight - 4))

	local okName, objectName = pcall(function()
		return object.Name
	end)
	if not okName or type(objectName) ~= "string" then
		objectName = "Selection"
	end
	local frame, controller = UI.sequenceEditor(
		root,
		UDim2.fromOffset(x, y),
		UDim2.fromOffset(popupWidth, popupHeight),
		value,
		{
			isColor = isColor,
			title = objectName .. "." .. (property.label or property.name),
			onChange = function(nextValue)
				setProperty(object, property.name, nextValue)
			end,
			onClose = popup.close,
		}
	)
	popup.controller = controller
	keyConnection = game:GetService("UserInputService").InputBegan:Connect(function(input)
		if input.KeyCode == Enum.KeyCode.Escape then
			popup.close()
		end
	end)
	destroyConnection = anchor.Destroying:Connect(popup.close)
	return frame
end

local adapters = {}

local function registerAdapter(typeName, adapter)
	adapters[typeName] = adapter
end

local function formatNumber(value)
	if value == nil then
		return ""
	end

	if math.abs(value) < 0.000001 then
		value = 0
	end

	return string.format("%.6g", value)
end

local function valueField(row, text, options)
	options = options or {}

	return UI.input(
		row,
		options.placeholder or "",
		options.position or UDim2.new(0.45, 6, 0, 2),
		options.size or UDim2.new(0.55, -12, 0, 18),
		{
			text = tostring(text or ""),
			textColor = options.textColor or tokens.color.subtext,
			textSize = options.textSize or tokens.type.caption,
			textEditable = options.textEditable ~= false,
			focusColor = options.focusColor or tokens.color.accent,
			caretColor = options.caretColor or tokens.color.accent,
			selectionColor = options.selectionColor or tokens.color.selection,
			maxLength = options.maxLength,
			radius = options.radius or tokens.radius.xs,
		}
	)
end

local function readonlyField(row, value, options)
	options = options or {}

	options.textEditable = false
	options.textColor = options.textColor or tokens.color.muted

	return valueField(row, displayValue(value), options)
end

-- One shared pointer-scrub session for every editable compound numeric field.
-- Keeping the session at Inspector scope allows scrubbing beyond the original
-- label, including across the window edges.
local scrubInput = game:GetService("UserInputService")
local scrubRunService = game:GetService("RunService")
local scrubBindings = setmetatable({}, { __mode = "k" })
local activeComponentScrub

local function componentScrubStep(label, datatype)
	if label == "S" or label == "XS" or label == "YS" then
		return 0.01, false
	end
	if label == "O" or label == "XO" or label == "YO" then
		return 1, true
	end
	if label == "R" or label == "G" or label == "B" then
		return 1, true
	end
	if label == "RX" or label == "RY" or label == "RZ" then
		return 0.5, false
	end
	if datatype == "Vector2int16" or datatype == "Vector3int16" then
		return 1, true
	end
	return 0.1, false
end

local function finishComponentScrub(cancel)
	local scrub = activeComponentScrub
	if not scrub then
		return
	end
	activeComponentScrub = nil
	pcall(function()
		scrubInput:SetMouseCursor("Default")
	end)

	local binding = scrub.binding
	binding.suppressClick = scrub.dragged
	if cancel then
		if scrub.dragged then
			if scrub.beforeValues then
				for _, target in ipairs(binding.object.__inspectorTargets) do
					setProperty(target, binding.propertyName, scrub.beforeValues[target], true)
				end
			else
				setProperty(binding.object, binding.propertyName, scrub.before, true)
			end
		end
	elseif scrub.dragged then
		if scrub.beforeValues then
			local changes = {}
			for _, target in ipairs(binding.object.__inspectorTargets) do
				local before = scrub.beforeValues[target]
				local after = propertyValue(target, binding.propertyName)
				if before ~= after then
					table.insert(changes, { object = target, before = before, after = after })
				end
			end
			recordMergedHistory(binding.propertyName, changes)
		else
			local after = propertyValue(binding.object, binding.propertyName)
			local detached = type(binding.object) == "table" and binding.object.__detachedValue ~= nil
			if not detached and not UI.history.isReplaying() and after ~= scrub.before then
				UI.history.recordProperty(binding.object, binding.propertyName, scrub.before, after)
			end
		end
	end
	-- A failed builder or cancelled scrub must not leave stale text behind.
	if UI.isAlive(binding.field) then
		if cancel or not scrub.dragged then
			binding.field.Text = formatNumber(scrub.initialNumber)
		end
	end
end

local function startComponentScrub(binding)
	if activeComponentScrub then
		finishComponentScrub(false)
	end
	if not binding.builder or not UI.isAlive(binding.field) then
		return
	end
	local initial = tonumber(binding.field.Text)
	if initial == nil then
		return
	end
	local before = propertyValue(binding.object, binding.propertyName)
	if before == nil then
		return
	end
	local beforeValues
	if type(binding.object) == "table" and binding.object.__inspectorTargets then
		beforeValues = {}
		for _, target in ipairs(binding.object.__inspectorTargets) do
			beforeValues[target] = propertyValue(target, binding.propertyName)
		end
	end
	local step, integer = componentScrubStep(binding.label, typeof(before))
	binding.suppressClick = false
	activeComponentScrub = {
		binding = binding,
		before = before,
		beforeValues = beforeValues,
		initialNumber = initial,
		unrounded = initial,
		step = step,
		integer = integer,
		lastX = scrubInput:GetMouseLocation().X,
		pendingWarpX = nil,
		dragged = false,
	}
	pcall(function()
		scrubInput:SetMouseCursor("ResizeEW")
	end)
end

local function componentScrubMove(x, y, screenWidth, rawDeltaX)
	local scrub = activeComponentScrub
	if not scrub then
		return
	end
	local positionDx = x - scrub.lastX
	local dx = type(rawDeltaX) == "number" and rawDeltaX or positionDx
	if dx ~= dx or math.abs(dx) > 1000000 then
		dx = positionDx
	end
	if scrub.pendingWarpX then
		local targetX = scrub.pendingWarpX
		-- Some platforms send the old-side event after the warp. Ignore it
		-- without corrupting the new-side cursor position.
		if
			screenWidth > 0
			and math.abs(x - targetX) > screenWidth * 0.5
			and math.abs(dx - positionDx) > math.max(32, screenWidth * 0.1)
		then
			return
		end
		scrub.pendingWarpX = nil
		-- SDL may report the full screen-wide warp as a motion delta.
		-- Preserve any real movement that happened in the same event.
		if screenWidth > 0 and math.abs(dx - positionDx) > screenWidth * 0.5 then
			dx = positionDx
		end
	end
	scrub.lastX = x
	if math.abs(dx) > 0 then
		local factor = 1
		if scrubInput:IsKeyDown(Enum.KeyCode.LeftShift) or scrubInput:IsKeyDown(Enum.KeyCode.RightShift) then
			factor = 0.1
		elseif scrubInput:IsKeyDown(Enum.KeyCode.LeftControl) or scrubInput:IsKeyDown(Enum.KeyCode.RightControl) then
			factor = 10
		end
		scrub.unrounded += dx * scrub.step * factor
		if scrub.binding.label == "R" or scrub.binding.label == "G" or scrub.binding.label == "B" then
			scrub.unrounded = math.clamp(scrub.unrounded, 0, 255)
		elseif typeof(scrub.before) == "Vector2int16" or typeof(scrub.before) == "Vector3int16" then
			scrub.unrounded = math.clamp(scrub.unrounded, -32768, 32767)
		end
		local result = scrub.integer and math.round(scrub.unrounded) or scrub.unrounded
		scrub.binding.field.Text = formatNumber(result)
		local ok, value = pcall(scrub.binding.builder)
		if ok and value ~= nil then
			setProperty(scrub.binding.object, scrub.binding.propertyName, value, true)
		end
		scrub.dragged = true
	end

	if screenWidth > 64 then
		local nextX
		-- Warp before a fast-moving pointer can escape the SDL window.
		-- The guard grows with the real motion delta instead of depending
		-- on a tiny 5-pixel zone that rapid movement can skip entirely.
		local edgeGuard = math.min(screenWidth * 0.30, math.max(24, math.abs(dx) * 2))
		if dx > 0 and x >= screenWidth - edgeGuard then
			nextX = 8
		elseif dx < 0 and x <= edgeGuard then
			nextX = screenWidth - 9
		end
		if nextX then
			local didWarp, worked = pcall(function()
				return scrubInput:SetMouseLocation(Vector2.new(nextX, y))
			end)
			if didWarp and worked then
				scrub.lastX = nextX
				scrub.pendingWarpX = nextX
			end
		end
	end
end

scrubInput.InputChanged:Connect(function(input)
	if activeComponentScrub and input.UserInputType == Enum.UserInputType.MouseMovement then
		local bounds = workspace:GetWindowDimensions()
		componentScrubMove(input.Position.X, input.Position.Y, bounds.X, input.Delta.X)
	end
end)
scrubInput.InputEnded:Connect(function(input)
	if activeComponentScrub and input.UserInputType == Enum.UserInputType.MouseButton1 then
		finishComponentScrub(false)
	end
end)
scrubInput.InputBegan:Connect(function(input)
	if activeComponentScrub and input.KeyCode == Enum.KeyCode.Escape then
		finishComponentScrub(true)
	end
end)
scrubRunService.RenderStepped:Connect(function()
	if
		activeComponentScrub
		and (
			not UI.isAlive(activeComponentScrub.binding.field)
			or not scrubInput:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
		)
	then
		finishComponentScrub(not UI.isAlive(activeComponentScrub.binding.field))
	end
end)

local function componentField(row, label, value, index, count, line)
	line = line or 0
	local slotScale = 0.55 / count
	local xScale = 0.45 + slotScale * (index - 1)
	local y = 2 + line * PROPERTY_HEIGHT

	local field
	local binding = { label = label, suppressClick = false }
	local cell, strip
	field, cell, strip = UI.prefixedInput(row, label, UDim2.new(xScale, 6, 0, y), UDim2.new(slotScale, -8, 0, 18), {
		text = formatNumber(value),
		textSize = tokens.type.caption,
		textColor = tokens.color.subtext,
		selectAllOnFocus = true,
		scrub = true,
		onPrefixClick = function()
			local suppress = binding.suppressClick
			binding.suppressClick = false
			return suppress
		end,
	})
	binding.field = field
	scrubBindings[field] = binding
	strip.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			startComponentScrub(binding)
		end
	end)
	return field
end

local function textFieldController(field, formatter)
	return {
		refresh = function(value, property)
			if not field:IsFocused() then
				field.Text = property and property.mixed and "" or formatter(value)
			end
		end,
	}
end

local function componentController(fields, formatter)
	return {
		refresh = function(value, property)
			local parts = nil
			if not (property and property.mixed) then
				parts = formatter(value)
			end

			for index, field in ipairs(fields) do
				if not field:IsFocused() then
					field.Text = parts and parts[index] or ""
				end
			end
		end,
	}
end

local function parseComponent(text)
	return tonumber(text)
end

local function parseInteger(text)
	local value = tonumber(text)

	if value == nil or math.floor(value) ~= value then
		return nil
	end

	return value
end

local function clean(text)
	text = string.gsub(text, [[\]], "/")
	text = string.gsub(text, [["]], "")
	return text
end

local function watchValueField(field, object, propertyName, parser)
	watchEditor(field, function()
		local value = parser(field.Text)

		if value ~= nil then
			if type(value) == "string" then
				value = clean(value)
			end
			setProperty(object, propertyName, value)
		end
	end)
end

local function componentValueStrings(value)
	local datatype = typeof(value)
	local numbers
	if datatype == "Vector2" or datatype == "Vector2int16" then
		numbers = { value.X, value.Y }
	elseif datatype == "Vector3" or datatype == "vector" or datatype == "Vector3int16" then
		numbers = { value.X, value.Y, value.Z }
	elseif datatype == "UDim" then
		numbers = { value.Scale, value.Offset }
	elseif datatype == "UDim2" then
		numbers = { value.X.Scale, value.X.Offset, value.Y.Scale, value.Y.Offset }
	elseif datatype == "Color3" then
		numbers = {
			math.floor(math.clamp(value.R * 255, 0, 255) + 0.5),
			math.floor(math.clamp(value.G * 255, 0, 255) + 0.5),
			math.floor(math.clamp(value.B * 255, 0, 255) + 0.5),
		}
	elseif datatype == "Quaternion" then
		numbers = { value.X, value.Y, value.Z, value.W }
	elseif datatype == "CFrame" then
		local x, y, z = value:ToOrientation()
		numbers = { value.X, value.Y, value.Z, math.deg(x), math.deg(y), math.deg(z) }
	elseif datatype == "NumberRange" then
		numbers = { value.Min, value.Max }
	elseif datatype == "Rect" then
		numbers = { value.Min.X, value.Min.Y, value.Max.X, value.Max.Y }
	end
	if not numbers then
		return nil
	end
	local values = {}
	for index, number in ipairs(numbers) do
		values[index] = formatNumber(number)
	end
	return values
end

local function setMergedComponents(fields, object, propertyName, builder)
	local hasInput = false
	for _, field in ipairs(fields) do
		if field.Text ~= "" then
			hasInput = true
			break
		end
	end
	if not hasInput then
		return
	end
	setMergedProperty(object, propertyName, function(target)
		local defaults = componentValueStrings(propertyValue(target, propertyName))
		if not defaults or #defaults ~= #fields then
			return nil, false
		end
		local replaced = {}
		for index, field in ipairs(fields) do
			if field.Text == "" then
				field.Text = defaults[index]
				table.insert(replaced, index)
			end
		end
		object.__inspectorBuildTarget = target
		local ok, value = pcall(builder)
		object.__inspectorBuildTarget = nil
		for _, index in ipairs(replaced) do
			fields[index].Text = ""
		end
		return value, ok and value ~= nil
	end)
end

local function watchComponentFields(fields, object, propertyName, builder)
	for _, field in ipairs(fields) do
		local binding = scrubBindings[field]
		if binding then
			binding.object = object
			binding.propertyName = propertyName
			binding.builder = builder
		end
		watchEditor(field, function()
			if type(object) == "table" and object.__inspectorTargets then
				setMergedComponents(fields, object, propertyName, builder)
				return
			end
			local ok, value = pcall(builder)

			if ok and value ~= nil then
				setProperty(object, propertyName, value)
			end
		end)
	end
end

local function readonlyAdapter(height)
	return {
		height = height or PROPERTY_HEIGHT,

		render = function(row, object, property)
			return textFieldController(readonlyField(row, property.value), displayValue)
		end,
	}
end

local function trim(text)
	return string.match(text or "", "^%s*(.-)%s*$")
end

local function smallButtonOptions()
	return {
		color = tokens.color.input,
		hoverColor = tokens.color.hover,
		textSize = tokens.type.caption,
		textColor = tokens.color.subtext,
		radius = tokens.radius.xs,
		border = false,
	}
end

local function uniformText(value)
	if type(value) == "table" then
		local values = {}
		for _, component in ipairs(value) do
			table.insert(values, formatNumber(component))
		end
		return table.concat(values, ", ")
	end
	return type(value) == "number" and formatNumber(value) or ""
end

local function parseUniformText(text, componentCount)
	local values = {}
	for part in string.gmatch(text, "[^,%s]+") do
		local value = tonumber(part)
		if value == nil or value ~= value or value == math.huge or value == -math.huge then
			return nil
		end
		table.insert(values, value)
	end
	local count = #values
	if (count < 1 or count > 4) and count ~= 9 and count ~= 16 then
		return nil
	end
	if componentCount and count ~= componentCount then
		return nil
	end
	return count == 1 and values[1] or values
end

local function recordUniformChange(object, name, before, after)
	if UI.history.isReplaying() or uniformText(before) == uniformText(after) then
		return
	end
	local function restore(value)
		if value == nil then
			object:RemoveUniform(name)
		else
			object:SetUniform(name, value)
		end
	end
	UI.history.record("Edit uniform " .. name, function()
		restore(before)
	end, function()
		restore(after)
	end)
end

registerAdapter("__uniform", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		local name = property.label
		local field = valueField(row, uniformText(property.value), {
			placeholder = property.uniformCount and tostring(property.uniformCount) .. " component(s)" or "1, 0.5, 1",
			size = UDim2.new(0.55, -12, 0, 18),
			textColor = tokens.color.text,
		})

		watchEditor(field, function()
			local value = parseUniformText(field.Text, property.uniformCount)
			if value == nil then
				warn("Invalid uniform value for " .. name)
				return
			end
			local before = object:GetUniform(name)
			object:SetUniform(name, value)
			recordUniformChange(object, name, before, value)
		end)

		return textFieldController(field, uniformText)
	end,
})

registerAdapter("__addUniform", {
	height = PROPERTY_HEIGHT * 2,

	render = function(row, object)
		local nameField = valueField(row, "", {
			placeholder = "Uniform name",
			textColor = tokens.color.text,
		})
		local valueInput = valueField(row, "", {
			placeholder = "0.5 or 1, 0, 0",
			position = UDim2.new(0.45, 6, 0, 2 + PROPERTY_HEIGHT),
			size = UDim2.new(0.55, -12 - 46, 0, 18),
			textColor = tokens.color.text,
		})
		local function submit()
			local name = trim(nameField.Text)
			local value = parseUniformText(valueInput.Text)
			if name == "" or value == nil then
				return
			end
			local before = object:GetUniform(name)
			local ok, err = pcall(function()
				object:SetUniform(name, value)
			end)
			if not ok then
				warn("Failed to set uniform: " .. tostring(err))
				return
			end
			recordUniformChange(object, name, before, value)
			nameField.Text = ""
			valueInput.Text = ""
		end
		watchEditor(nameField, submit)
		watchEditor(valueInput, submit)
		UI.button(
			row,
			"Add",
			UDim2.new(1, -46, 0, 2 + PROPERTY_HEIGHT),
			UDim2.fromOffset(40, 18),
			submit,
			smallButtonOptions()
		)
	end,
})

registerAdapter("__tag", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		valueField(row, property.value, {
			size = UDim2.new(0.55, -12 - 24, 0, 18),
			textEditable = false,
		})

		local removeTagOptions = smallButtonOptions()
		removeTagOptions.accessibleLabel = "Remove tag"
		removeTagOptions.iconSize = 12
		local removeTagButton = UI.iconButton(
			row,
			"builtin://global-icons/x.svg",
			UDim2.new(1, -22, 0, 2),
			UDim2.fromOffset(18, 18),
			function()
				pcall(function()
					CollectionService:RemoveTag(object, property.value)
				end)
			end,
			removeTagOptions
		)
		UI.tooltip(removeTagButton, "Remove tag")

		return nil
	end,
})

registerAdapter("__addTag", {
	height = PROPERTY_HEIGHT,

	render = function(row, object)
		local field = valueField(row, "", {
			placeholder = "New tag…",
			size = UDim2.new(0.55, -12 - 46, 0, 18),
			textColor = tokens.color.text,
		})

		local function submit()
			local name = trim(field.Text)
			if name == "" then
				return
			end

			if pcall(function()
				CollectionService:AddTag(object, name)
			end) then
				field.Text = ""
			end
		end

		watchEditor(field, submit)

		UI.button(row, "Add", UDim2.new(1, -46, 0, 2), UDim2.fromOffset(40, 18), submit, smallButtonOptions())

		return nil
	end,
})

registerAdapter("__addAttribute", {
	height = PROPERTY_HEIGHT * 2,

	render = function(row, object)
		local nameField = valueField(row, "", {
			placeholder = "Name",
			textColor = tokens.color.text,
		})

		local valueFieldInput = valueField(row, "", {
			placeholder = "Value",
			position = UDim2.new(0.45, 6, 0, 2 + PROPERTY_HEIGHT),
			size = UDim2.new(0.55, -12 - 46, 0, 18),
			textColor = tokens.color.text,
		})

		local function submit()
			local name = trim(nameField.Text)
			local raw = trim(valueFieldInput.Text)

			if name == "" or raw == "" then
				return
			end

			local value
			if raw == "true" then
				value = true
			elseif raw == "false" then
				value = false
			else
				value = tonumber(raw)
				if value == nil then
					value = valueFieldInput.Text
				end
			end

			if pcall(function()
				object:SetAttribute(name, value)
			end) then
				nameField.Text = ""
				valueFieldInput.Text = ""
			end
		end

		watchEditor(nameField, submit)
		watchEditor(valueFieldInput, submit)

		UI.button(
			row,
			"Add",
			UDim2.new(1, -46, 0, 2 + PROPERTY_HEIGHT),
			UDim2.fromOffset(40, 18),
			submit,
			smallButtonOptions()
		)

		return nil
	end,
})

registerAdapter("nil", readonlyAdapter())

local imageContentProperties, addImageBrowseButton

registerAdapter("string", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local hasBrowse = imageContentProperties[property.name] == true
		local field = valueField(row, property.value, {
			size = hasBrowse and UDim2.new(0.55, -82, 0, 18) or nil,
		})
		if hasBrowse then
			addImageBrowseButton(row, object, property, field)
		end

		watchValueField(field, object, property.name, function(text)
			return text
		end)

		return textFieldController(field, function(value)
			return tostring(value or "")
		end)
	end,
})

imageContentProperties = {
	Image = true,
	Texture = true,
	TextureID = true,
	TextureId = true,
	ColorMap = true,
	NormalMap = true,
	RoughnessMap = true,
	MetalnessMap = true,
	EmissiveMask = true,
}

local function sameSelection(a, b)
	if #a ~= #b then
		return false
	end
	for index, object in ipairs(a) do
		if object ~= b[index] then
			return false
		end
	end
	return true
end

local function browseImageContent(object, property, field)
	local selectionAtOpen = selectedObjects()
	if #selectionAtOpen == 0 then
		return
	end

	task.spawn(function()
		local picked, path = pcall(function()
			return game:GetService("DialogService"):PickFile()
		end)
		if not picked then
			UI.toast("inspector-image-import", {
				type = "error",
				title = "Image selection failed",
				message = tostring(path),
			})
			return
		end
		if type(path) ~= "string" or path == "" then
			return
		end
		if not sameSelection(selectionAtOpen, selectedObjects()) then
			return
		end

		if not require("@internal/image_formats").supports(path) then
			UI.toast("inspector-image-import", {
				type = "warning",
				title = "Unsupported image",
				message = "Choose a common image format such as PNG, JPG, WebP, TGA, DDS, KTX2, EXR, or HDR.",
			})
			return
		end

		local imported, uri = pcall(function()
			return game:GetService("AssetService"):ImportFile(path)
		end)
		if not imported then
			UI.toast("inspector-image-import", {
				type = "error",
				title = "Image import failed",
				message = tostring(uri),
			})
			return
		end
		if type(uri) ~= "string" or uri == "" then
			return
		end
		if not sameSelection(selectionAtOpen, selectedObjects()) then
			return
		end
		if not setProperty(object, property.name, uri) then
			UI.toast("inspector-image-import", {
				type = "error",
				title = "Image assignment failed",
				message = "The selected image could not be assigned to this property.",
			})
			return
		end
		if UI.isAlive(field) then
			field.Text = uri
		end
		UI.toast("inspector-image-import", {
			type = "success",
			title = "Image imported",
			message = "The image was imported and assigned to " .. property.name .. ".",
		})
	end)
end

addImageBrowseButton = function(row, object, property, field)
	if imageContentProperties[property.name] ~= true then
		return false
	end
	local browse = UI.button(
		row,
		"Browse",
		UDim2.new(1, -70, 0, 2),
		UDim2.fromOffset(64, 18),
		function()
			browseImageContent(object, property, field)
		end,
		smallButtonOptions()
	)
	UI.tooltip(browse, "Choose an image from your filesystem")
	return true
end

registerAdapter("Content", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		local function contentUri(value)
			return value and value.Uri or ""
		end

		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, contentUri(property.value)), contentUri)
		end

		local hasBrowse = imageContentProperties[property.name] == true
		local field = valueField(row, property.mixed and "" or contentUri(property.value), {
			placeholder = hasBrowse and "Image asset URI or file path" or "Asset URI or file path",
			size = hasBrowse and UDim2.new(0.55, -82, 0, 18) or nil,
		})
		if hasBrowse then
			addImageBrowseButton(row, object, property, field)
		end

		local edited = false
		field.Focused:Connect(function()
			edited = false
		end)
		field:GetPropertyChangedSignal("Text"):Connect(function()
			if field:IsFocused() then
				edited = true
			end
		end)

		watchEditor(field, function()
			if not edited then
				return
			end
			edited = false
			local uri = clean(field.Text or "")
			setProperty(object, property.name, Content.fromUri(uri))
		end)

		return textFieldController(field, contentUri)
	end,
})

registerAdapter("number", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local field = valueField(row, formatNumber(property.value))

		watchValueField(field, object, property.name, tonumber)

		return textFieldController(field, formatNumber)
	end,
})

registerAdapter("boolean", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		local value = property.value

		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, value and "true" or "false"), displayValue)
		end

		local container, controller

		container, controller = UI.checkbox(
			row,
			value and "Enabled" or "Disabled",
			UDim2.new(0.45, 7, 0, 0),
			value,
			function(newValue)
				controller.label.Text = newValue and "Enabled" or "Disabled"

				setProperty(object, property.name, newValue)
			end,
			{
				size = UDim2.new(0.55, -13, 0, UI.metrics.propertyRow),
				boxSize = 16,
				markSize = 10,
				radius = tokens.radius.xs,
				textSize = tokens.type.caption,
				textColor = colors.subtext,
			}
		)

		return {
			refresh = function(newValue, current)
				local boolean = newValue == true and not (current and current.mixed)
				if controller:GetValue() ~= boolean then
					controller:SetValue(boolean, true)
				end
				controller.label.Text = current and current.mixed and "Multiple values"
					or (boolean and "Enabled" or "Disabled")
			end,
		}
	end,
})

local function materialPreview(parent, material, size)
	local frame = UI.create("ViewportFrame", {
		Name = "MaterialPreview",
		Position = UDim2.new(0, 3, 0.5, -size / 2),
		Size = UDim2.fromOffset(size, size),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = false,
		InputSink = false,
		Ambient = Color3.new(0.55, 0.55, 0.55),
		LightDirection = Vector3.new(-1, -1, -1),
		Shadows = false,
		PostProcessing = false,
		UpdateRate = 1,
	}, parent)
	local camera = Instance.new("Camera", frame)
	camera.FieldOfView = 35
	camera.CFrame = CFrame.lookAt(Vector3.new(3, 1.8, 3), Vector3.zero)
	frame.CurrentCamera = camera
	local sphere = Instance.new("Part", frame)
	sphere.Name = "MaterialSample"
	sphere.Shape = Enum.PartType.Ball
	sphere.Size = Vector3.new(2, 2, 2)
	sphere.Color = Color3.new(0.85, 0.85, 0.85)
	sphere.Material = material
	return sphere
end

registerAdapter("EnumItem", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		local value = property.value
		local enumType = value.EnumType
		local isMaterial = enumType == Enum.Material
		local sample

		if not enumType then
			return nil
		end

		local ok, enumItems = pcall(function()
			return enumType:GetEnumItems()
		end)

		if not ok or type(enumItems) ~= "table" or #enumItems == 0 then
			return nil
		end

		local items = {}

		for _, item in ipairs(enumItems) do
			table.insert(items, {
				value = item,
				label = item.Name,
			})
		end

		local formatValue = function(item)
			if item == nil then
				return "Multiple values"
			end
			return typeof(item) == "EnumItem" and item.Name or tostring(item)
		end

		local button, _, controller = UI.dropdown(
			row,
			value,
			UDim2.new(0.45, 6, 0, 2),
			UDim2.new(0.55, -12, 0, isMaterial and 30 or 18),
			"builtin://icons/ArrowDown.svg",
			{
				items = items,
				format = formatValue,
				showSearch = false,
				maxVisibleItems = 7,
				itemHeight = isMaterial and 32 or 20,
				menuWidth = isMaterial and 190 or 150,
				decorateItem = isMaterial and function(itemRow, material)
					materialPreview(itemRow, material, 26)
				end or nil,
				textSize = tokens.type.caption,
				color = tokens.color.input,
				hoverColor = tokens.color.hover,
				pressedColor = tokens.color.pressed,
				textColor = tokens.color.subtext,
				borderColor = tokens.color.border,
				menuColor = tokens.color.panelRaised,
				radius = tokens.radius.xs,
				paddingX = isMaterial and 33 or 7,
				textY = 1,
				chevronSize = 10,
				onChanged = function(newValue)
					if typeof(newValue) == "EnumItem" then
						setProperty(object, property.name, newValue)
						if sample then
							sample.Material = newValue
						end
					end
				end,
			}
		)
		if isMaterial then
			sample = materialPreview(button, value, 26)
		end

		return {
			refresh = function(newValue, current)
				local mixed = current and current.mixed
				local display = newValue
				if mixed then
					display = nil
				end
				if sample then
					sample.Parent.Visible = not mixed
				end
				if controller:GetValue() ~= display then
					if controller:IsOpen() then
						controller:Close(true)
					end
					controller:SetValue(display, true)
				end
				if sample and not mixed and typeof(newValue) == "EnumItem" then
					sample.Material = newValue
				end
			end,
		}
	end,
})

local function instanceName(value)
	return value ~= nil and value.Name or "nil"
end

registerAdapter("Instance", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		objectPreview.track(row, function()
			local value = propertyValue(object, property.name)
			if type(object) == "table" and object.__inspectorTargets then
				for _, target in ipairs(object.__inspectorTargets) do
					if propertyValue(target, property.name) ~= value then
						return nil
					end
				end
			end
			return value
		end)

		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local picking = false

		local field = valueField(row, property.mixed and "" or instanceName(property.value), {
			size = UDim2.new(0.55, -12 - 108, 0, 18),
			textEditable = false,
		})

		local function restore()
			picking = false
			if UI.isAlive(field) then
				field.Text = property.mixed and "" or instanceName(propertyValue(object, property.name))
			end
		end

		local goButton = UI.button(row, "Go", UDim2.new(1, -108, 0, 2), UDim2.fromOffset(34, 18), function()
			local target = propertyValue(object, property.name)
			if target and UI.isAlive(target) and target.Parent then
				Selection:Set({ target })
			end
		end, smallButtonOptions())
		UI.tooltip(goButton, "Select in Explorer")

		local pickButton = UI.button(row, "Pick", UDim2.new(1, -68, 0, 2), UDim2.fromOffset(38, 18), function()
			if picker.isActive(field) then
				picker.cancel()
				return
			end

			local filter = instanceFilters[property.name]
			if string.match(property.name, "^PinAttachment%d+$") then
				filter = function(instance)
					return instance:IsA("Attachment")
				end
			end
			picker.pick({
				owner = field,
				filter = filter and function(instance)
					for _, target in ipairs(object.__inspectorTargets or { object }) do
						if not filter(instance, target) then
							return false
						end
					end
					return true
				end,
				hint = "Select " .. property.name,
				onPicked = function(instance)
					if not setProperty(object, property.name, instance) then
						return false
					end
					restore()
				end,
				onCancel = restore,
			})
			picking = true
			field.Text = "Picking…"
		end, {
			color = tokens.color.input,
			hoverColor = tokens.color.hover,
			textSize = tokens.type.caption,
			textColor = tokens.color.subtext,
			radius = tokens.radius.xs,
			border = false,
		})
		UI.tooltip(pickButton, "Pick from viewport")

		local clearPickedOptions = smallButtonOptions()
		clearPickedOptions.accessibleLabel = "Clear picked object"
		clearPickedOptions.iconSize = 12
		local clearPickedButton = UI.iconButton(
			row,
			"builtin://global-icons/x.svg",
			UDim2.new(1, -24, 0, 2),
			UDim2.fromOffset(20, 18),
			function()
				picker.cancel()
				setProperty(object, property.name, nil)
				restore()
			end,
			clearPickedOptions
		)
		UI.tooltip(clearPickedButton, "Clear picked object")

		return {
			refresh = function(newValue, current)
				if not picking and UI.isAlive(field) then
					field.Text = current and current.mixed and "" or instanceName(newValue)
				end
			end,
		}
	end,
})

Selection.SelectionChanged:Connect(function()
	finishComponentScrub(true)
	closeInspectorColorPicker()
	objectPreview.clear()
	lastStructure = ""
	signatureClock = SIGNATURE_INTERVAL
end)

registerAdapter("Vector2", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local value = property.value

		local xField = componentField(row, "X", value.X, 1, 2)

		local yField = componentField(row, "Y", value.Y, 2, 2)

		watchComponentFields(
			{
				xField,
				yField,
			},
			object,
			property.name,
			function()
				local x = parseComponent(xField.Text)

				local y = parseComponent(yField.Text)

				if x == nil or y == nil then
					return nil
				end

				return Vector2.new(x, y)
			end
		)

		return componentController({ xField, yField }, function(newValue)
			return { formatNumber(newValue.X), formatNumber(newValue.Y) }
		end)
	end,
})

local vector3Adapter = {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local value = property.value

		local xField = componentField(row, "X", value.X, 1, 3)

		local yField = componentField(row, "Y", value.Y, 2, 3)

		local zField = componentField(row, "Z", value.Z, 3, 3)

		watchComponentFields(
			{
				xField,
				yField,
				zField,
			},
			object,
			property.name,
			function()
				local x = parseComponent(xField.Text)

				local y = parseComponent(yField.Text)

				local z = parseComponent(zField.Text)

				if x == nil or y == nil or z == nil then
					return nil
				end

				return Vector3.new(x, y, z)
			end
		)

		return componentController({ xField, yField, zField }, function(newValue)
			return { formatNumber(newValue.X), formatNumber(newValue.Y), formatNumber(newValue.Z) }
		end)
	end,
}

registerAdapter("Vector3", vector3Adapter)

registerAdapter("vector", vector3Adapter)

function UI.valueFields(row, value, onChanged)
	local adapter = adapters[typeof(value)]
	local source = { Value = value }
	local controller
	source.__detachedValue = function(newValue)
		if newValue == source.Value then
			return true
		end
		if onChanged(newValue) == false then
			controller.refresh(source.Value)
			return false
		end
		source.Value = newValue
		return true
	end
	controller = adapter.render(row, source, { name = "Value", value = value })
	return controller, adapter.height
end

registerAdapter("UDim", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local value = property.value

		local scaleField = componentField(row, "S", value.Scale, 1, 2)

		local offsetField = componentField(row, "O", value.Offset, 2, 2)

		watchComponentFields(
			{
				scaleField,
				offsetField,
			},
			object,
			property.name,
			function()
				local scale = parseComponent(scaleField.Text)

				local offset = parseComponent(offsetField.Text)

				if scale == nil or offset == nil then
					return nil
				end

				return UDim.new(scale, offset)
			end
		)

		return componentController({ scaleField, offsetField }, function(newValue)
			return { formatNumber(newValue.Scale), formatNumber(newValue.Offset) }
		end)
	end,
})

registerAdapter("UDim2", {
	height = PROPERTY_HEIGHT * 2,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local value = property.value

		local xs = componentField(row, "XS", value.X.Scale, 1, 2, 0)

		local xo = componentField(row, "XO", value.X.Offset, 2, 2, 0)

		local ys = componentField(row, "YS", value.Y.Scale, 1, 2, 1)

		local yo = componentField(row, "YO", value.Y.Offset, 2, 2, 1)

		watchComponentFields(
			{
				xs,
				xo,
				ys,
				yo,
			},
			object,
			property.name,
			function()
				local xScale = parseComponent(xs.Text)

				local xOffset = parseComponent(xo.Text)

				local yScale = parseComponent(ys.Text)

				local yOffset = parseComponent(yo.Text)

				if xScale == nil or xOffset == nil or yScale == nil or yOffset == nil then
					return nil
				end

				return UDim2.new(xScale, xOffset, yScale, yOffset)
			end
		)

		return componentController({ xs, xo, ys, yo }, function(newValue)
			return {
				formatNumber(newValue.X.Scale),

				formatNumber(newValue.X.Offset),

				formatNumber(newValue.Y.Scale),

				formatNumber(newValue.Y.Offset),
			}
		end)
	end,
})

local function rgbChannel(value)
	return math.floor(math.clamp(value * 255, 0, 255) + 0.5)
end

registerAdapter("Color3", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		local value = property.value

		local swatch = UI.frame(
			row,
			UDim2.new(0.45, -21, 0, 3),
			UDim2.fromOffset(16, 16),
			property.mixed and tokens.color.input or value,
			tokens.radius.xs
		)

		UI.stroke(swatch, tokens.color.borderStrong, 1, 0)

		if readonlyProperties[property.name] then
			local field = readonlyField(
				row,
				string.format("%d, %d, %d", rgbChannel(value.R), rgbChannel(value.G), rgbChannel(value.B))
			)

			return {
				refresh = function(newValue, current)
					local mixed = current and current.mixed
					if not field:IsFocused() then
						if mixed then
							field.Text = ""
						else
							field.Text = string.format(
								"%d, %d, %d",
								rgbChannel(newValue.R),
								rgbChannel(newValue.G),
								rgbChannel(newValue.B)
							)
						end
					end
					swatch.BackgroundColor3 = mixed and tokens.color.input or newValue
				end,
			}
		end
		local currentColor = property.mixed and tokens.color.input or value
		local swatchInput = UI.create("TextButton", {
			Name = "OpenColorPicker",
			Text = "",
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Active = true,
			Selectable = true,
			InputSink = true,
			AutoButtonColor = false,
		}, swatch)
		if UI.registerFocusable then UI.registerFocusable(swatchInput) end
		if UI.setAccessibleName then UI.setAccessibleName(swatchInput, "Edit " .. property.name .. " color") end
		local swatchFocus =
			UI.focusRing(swatchInput, { color = tokens.color.focus, thickness = UI.metrics.ringWidth or 2 })
		swatchInput.Activated:Connect(function()
			openInspectorColorPicker(swatch, currentColor, function(nextColor)
				if setProperty(object, property.name, nextColor) then
					currentColor = nextColor
					swatch.BackgroundColor3 = nextColor
				end
			end)
		end)

		local rField = componentField(row, "R", not property.mixed and rgbChannel(value.R) or nil, 1, 3)

		local gField = componentField(row, "G", not property.mixed and rgbChannel(value.G) or nil, 2, 3)

		local bField = componentField(row, "B", not property.mixed and rgbChannel(value.B) or nil, 3, 3)

		watchComponentFields(
			{
				rField,
				gField,
				bField,
			},
			object,
			property.name,
			function()
				local r = parseComponent(rField.Text)

				local g = parseComponent(gField.Text)

				local b = parseComponent(bField.Text)

				if r == nil or g == nil or b == nil then
					return nil
				end

				return Color3.fromRGB(math.clamp(r, 0, 255), math.clamp(g, 0, 255), math.clamp(b, 0, 255))
			end
		)

		local refreshFields = componentController({ rField, gField, bField }, function(newValue)
			return {
				formatNumber(rgbChannel(newValue.R)),
				formatNumber(rgbChannel(newValue.G)),
				formatNumber(rgbChannel(newValue.B)),
			}
		end).refresh

		return {
			refresh = function(newValue, current)
				local mixed = current and current.mixed
				local display = mixed and tokens.color.input or newValue
				swatch.BackgroundColor3 = display
				currentColor = display
				if
					inspectorColorPopup
					and inspectorColorPopup.anchor == swatch
					and inspectorColorPopup.controller:GetColor() ~= display
				then
					inspectorColorPopup.controller:SetColor(display, true)
				end

				refreshFields(newValue, current)
			end,
		}
	end,
})

registerAdapter("Quaternion", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local value = property.value

		local x = componentField(row, "X", value.X, 1, 4)

		local y = componentField(row, "Y", value.Y, 2, 4)

		local z = componentField(row, "Z", value.Z, 3, 4)

		local w = componentField(row, "W", value.W, 4, 4)

		watchComponentFields(
			{
				x,
				y,
				z,
				w,
			},
			object,
			property.name,
			function()
				local xv = parseComponent(x.Text)

				local yv = parseComponent(y.Text)

				local zv = parseComponent(z.Text)

				local wv = parseComponent(w.Text)

				if xv == nil or yv == nil or zv == nil or wv == nil then
					return nil
				end

				return Quaternion.new(xv, yv, zv, wv)
			end
		)

		return componentController({ x, y, z, w }, function(newValue)
			return {
				formatNumber(newValue.X),

				formatNumber(newValue.Y),

				formatNumber(newValue.Z),

				formatNumber(newValue.W),
			}
		end)
	end,
})

registerAdapter("CFrame", {
	height = PROPERTY_HEIGHT * 2,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local value = property.value
		local rx, ry, rz = value:ToOrientation()
		rx, ry, rz = math.deg(rx), math.deg(ry), math.deg(rz)

		local fields = {
			componentField(row, "X", value.X, 1, 3, 0),
			componentField(row, "Y", value.Y, 2, 3, 0),
			componentField(row, "Z", value.Z, 3, 3, 0),

			componentField(row, "RX", rx, 1, 3, 1),
			componentField(row, "RY", ry, 2, 3, 1),
			componentField(row, "RZ", rz, 3, 3, 1),
		}

		watchComponentFields(fields, object, property.name, function()
			local v = {}
			for i, field in ipairs(fields) do
				v[i] = parseComponent(field.Text)
				if v[i] == nil then
					return nil
				end
			end

			local current = propertyValue(object, property.name)
			if typeof(current) ~= "CFrame" then
				return nil
			end

			local crx, cry, crz = current:ToOrientation()
			local rotationEdited = formatNumber(math.deg(crx)) ~= fields[4].Text
				or formatNumber(math.deg(cry)) ~= fields[5].Text
				or formatNumber(math.deg(crz)) ~= fields[6].Text

			local rotation
			if rotationEdited then
				rotation = CFrame.fromOrientation(math.rad(v[4]), math.rad(v[5]), math.rad(v[6]))
			else
				rotation = CFrame.new(-current.Position) * current -- rotation only
			end

			return CFrame.new(v[1], v[2], v[3]) * rotation
		end)

		return componentController(fields, function(newValue)
			local a, b, c = newValue:ToOrientation()
			return {
				formatNumber(newValue.X),
				formatNumber(newValue.Y),
				formatNumber(newValue.Z),
				formatNumber(math.deg(a)),
				formatNumber(math.deg(b)),
				formatNumber(math.deg(c)),
			}
		end)
	end,
})

registerAdapter("Vector2int16", {
	height = PROPERTY_HEIGHT,
	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end
		local value = property.value
		local x = componentField(row, "X", value.X, 1, 2)
		local y = componentField(row, "Y", value.Y, 2, 2)
		watchComponentFields({ x, y }, object, property.name, function()
			local xv, yv = parseInteger(x.Text), parseInteger(y.Text)
			if xv == nil or yv == nil or xv < -32768 or xv > 32767 or yv < -32768 or yv > 32767 then
				return nil
			end
			return Vector2int16.new(xv, yv)
		end)
		return componentController({ x, y }, function(newValue)
			return { formatNumber(newValue.X), formatNumber(newValue.Y) }
		end)
	end,
})

registerAdapter("Vector3int16", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local value = property.value

		local x = componentField(row, "X", value.X, 1, 3)

		local y = componentField(row, "Y", value.Y, 2, 3)

		local z = componentField(row, "Z", value.Z, 3, 3)

		watchComponentFields(
			{
				x,
				y,
				z,
			},
			object,
			property.name,
			function()
				local xv = parseInteger(x.Text)

				local yv = parseInteger(y.Text)

				local zv = parseInteger(z.Text)

				if xv == nil or yv == nil or zv == nil then
					return nil
				end

				if xv < -32768 or xv > 32767 or yv < -32768 or yv > 32767 or zv < -32768 or zv > 32767 then
					return nil
				end

				return Vector3int16.new(xv, yv, zv)
			end
		)

		return componentController({ x, y, z }, function(newValue)
			return { formatNumber(newValue.X), formatNumber(newValue.Y), formatNumber(newValue.Z) }
		end)
	end,
})

registerAdapter("NumberRange", {
	height = PROPERTY_HEIGHT,

	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end

		local value = property.value

		local minField = componentField(row, "Min", value.Min, 1, 2)

		local maxField = componentField(row, "Max", value.Max, 2, 2)

		watchComponentFields(
			{
				minField,
				maxField,
			},
			object,
			property.name,
			function()
				local minimum = parseComponent(minField.Text)

				local maximum = parseComponent(maxField.Text)

				if minimum == nil or maximum == nil then
					return nil
				end
				if minimum > maximum then
					if activeComponentScrub and activeComponentScrub.binding.field == minField then
						minimum = maximum
					elseif activeComponentScrub and activeComponentScrub.binding.field == maxField then
						maximum = minimum
					else
						return nil
					end
				end

				return NumberRange.new(minimum, maximum)
			end
		)

		return componentController({ minField, maxField }, function(newValue)
			return { formatNumber(newValue.Min), formatNumber(newValue.Max) }
		end)
	end,
})

registerAdapter("Color4", readonlyAdapter())

registerAdapter("CFrameint16", readonlyAdapter())

registerAdapter("Region3", readonlyAdapter())

registerAdapter("Region3int16", readonlyAdapter())

registerAdapter("BrickColor", readonlyAdapter())

local function drawNumberSequencePreview(preview, value)
	UI.clear(preview)
	local width, height = preview.AbsoluteSize.X, preview.AbsoluteSize.Y
	if width < 4 or height < 4 then
		return
	end
	local points = {}
	local ok = pcall(function()
		for _, keypoint in ipairs(value.Keypoints) do
			table.insert(points, {
				Time = keypoint.Time,
				Value = keypoint.Value,
				Envelope = math.max(0, keypoint.Envelope or 0),
			})
		end
	end)
	if not ok or #points == 0 then
		return
	end
	table.sort(points, function(a, b)
		return a.Time < b.Time
	end)
	if #points == 1 then
		table.insert(points, { Time = 1, Value = points[1].Value, Envelope = points[1].Envelope })
	end
	local low, high = math.huge, -math.huge
	for _, keypoint in ipairs(points) do
		low = math.min(low, keypoint.Value - keypoint.Envelope)
		high = math.max(high, keypoint.Value + keypoint.Envelope)
	end
	if low == math.huge or high - low < 0.000001 then
		local center = low == math.huge and 0 or low
		low, high = center - 0.5, center + 0.5
	end
	local pad = (high - low) * 0.15
	low -= pad
	high += pad
	local function sample(time)
		for index = 1, #points - 1 do
			local a, b = points[index], points[index + 1]
			if time <= b.Time or index == #points - 1 then
				local span = b.Time - a.Time
				local alpha = span > 0 and math.clamp((time - a.Time) / span, 0, 1) or 0
				return a.Value + (b.Value - a.Value) * alpha,
					math.max(0, a.Envelope + (b.Envelope - a.Envelope) * alpha)
			end
		end
		return points[#points].Value, points[#points].Envelope
	end
	local steps = math.clamp(math.floor(width / 2), 8, 64)
	for index = 0, steps - 1 do
		local startTime, endTime = index / steps, (index + 1) / steps
		local startValue, startEnvelope = sample(startTime)
		local endValue, endEnvelope = sample(endTime)
		local top = (high - math.max(startValue + startEnvelope, endValue + endEnvelope)) / (high - low) * height
		local bottom = (high - math.min(startValue - startEnvelope, endValue - endEnvelope)) / (high - low) * height
		top = math.clamp(top, 0, height)
		bottom = math.clamp(bottom, 0, height)
		if bottom - top < 0.5 then
			bottom = math.min(height, top + 1)
		end
		local column = UI.frame(
			preview,
			UDim2.fromOffset(index / steps * width, top),
			UDim2.fromOffset(math.max(2, width / steps + 1), math.max(1, bottom - top)),
			tokens.color.error,
			0
		)
		column.BackgroundTransparency = 0.6
		column.ZIndex = 3
	end
end

local function sequenceAdapter(isColor)
	local typeName = isColor and "ColorSequence" or "NumberSequence"
	return {
		height = PROPERTY_HEIGHT,
		render = function(row, object, property)
			local button
			button = UI.button(
				row,
				"",
				UDim2.new(0.45, 6, 0, 2),
				UDim2.new(0.55, -12, 0, 18),
				function()
					local ok, current = pcall(propertyValue, object, property.name)
					if not ok or typeof(current) ~= typeName then
						current = property.value
					end
					openInspectorSequenceEditor(button, object, property, current, isColor)
				end,
				{
					color = tokens.color.input,
					hoverColor = tokens.color.hover,
					textSize = tokens.type.caption,
					radius = tokens.radius.xs,
					border = false,
				}
			)
			button.Name = typeName .. "Editor"
			UI.tooltip(button, "Edit " .. typeName, { placement = "below" })
			local preview = UI.frame(
				button,
				UDim2.fromOffset(2, 2),
				UDim2.new(1, -4, 1, -4),
				tokens.color.input,
				0
			)
			preview.Name = "Preview"
			preview.ZIndex = 2
			if isColor then
				preview.BackgroundTransparency = 0
				preview.ClipsDescendants = true
				local gradient = UI.create("UIGradient", {
					Color = typeof(property.value) == "ColorSequence" and property.value
						or ColorSequence.new(Color3.new(1, 1, 1)),
					Rotation = 0,
				}, preview)
				local lastValue = property.value
				return {
					refresh = function(newValue, current)
						if typeof(newValue) == "ColorSequence" then
							lastValue = newValue
						end
						gradient.Color = lastValue or ColorSequence.new(Color3.new(1, 1, 1))
						if current and current.mixed then
							preview.BackgroundTransparency = 0.15
						else
							preview.BackgroundTransparency = 0
						end
					end,
				}
			end
			preview.BackgroundTransparency = 1
			preview.ClipsDescendants = true
			preview.ZIndex = 2
			local lastValue = property.value
			local function render(nextValue)
				if typeof(nextValue) ~= "NumberSequence" then
					return
				end
				lastValue = nextValue
				drawNumberSequencePreview(preview, nextValue)
			end
			render(lastValue)
			preview:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
				render(lastValue)
			end)
			return {
				refresh = function(newValue)
					if newValue ~= lastValue then
						render(newValue)
					end
				end,
			}
		end,
	}
end

registerAdapter("NumberSequence", sequenceAdapter(false))

registerAdapter("ColorSequence", sequenceAdapter(true))

local function fontSource(font)
	if font.FromMemory or string.find(font.Family, "[\"\\\n]") then
		return 'Font.new("")'
	end
	local source = 'Font.new("' .. font.Family .. '"'
	if font.Weight ~= Enum.FontWeight.Regular or font.Style ~= Enum.FontStyle.Normal then
		source ..= ", Enum.FontWeight." .. font.Weight.Name .. ", Enum.FontStyle." .. font.Style.Name
	end
	return source .. ")"
end

local function fontLabel(font)
	if font.FromMemory then
		return "Embedded font"
	end
	local name = string.match(font.Family, "([^/\\]+)$") or font.Family
	return string.gsub(name, "%.%w+$", "")
end

local function openInspectorFontEditor(anchor, object, property)
	closeInspectorColorPicker()
	closeInspectorSequenceEditor()
	UI.closeDropdown(true)
	local root = UI.create("Frame", {
		Name = "InspectorFontPopup",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ZIndex = 99999,
	}, UI.contextMenuOverlay())
	local connections = {}
	local popup = { anchor = anchor }
	function popup.close()
		if inspectorSequencePopup ~= popup then
			return
		end
		inspectorSequencePopup = nil
		for _, connection in ipairs(connections) do
			connection:Disconnect()
		end
		UI.forgetButtons(root)
		root:Destroy()
	end
	inspectorSequencePopup = popup
	UI.create("TextButton", {
		Name = "Dismiss",
		Text = "",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = true,
		Selectable = false,
		InputSink = true,
		AutoButtonColor = false,
		ZIndex = 99999,
	}, root).Activated:Connect(popup.close)

	local targets = type(object) == "table" and object.__inspectorTargets or { object }
	local originals = {}
	for _, target in ipairs(targets) do
		originals[target] = propertyValue(target, property.name)
	end
	local changed = false
	local function cancel()
		if changed then
			if type(object) == "table" and object.__inspectorTargets then
				setMergedProperty(object, property.name, function(target)
					return originals[target]
				end)
			else
				setProperty(object, property.name, originals[object])
			end
		end
		popup.close()
	end

	local width, height = FontPicker.size()
	local bounds = workspace:GetWindowDimensions()
	local x = math.clamp(anchor.AbsolutePosition.X, 4, math.max(4, bounds.X - width - 4))
	local y = anchor.AbsolutePosition.Y + anchor.AbsoluteSize.Y + 6
	if y + height > bounds.Y - 4 then
		y = anchor.AbsolutePosition.Y - height - 6
	end
	y = math.clamp(y, 4, math.max(4, bounds.Y - height - 4))
	local current = originals[targets[1]]
	local frame, controller = FontPicker.open(root, UDim2.fromOffset(x, y), fontSource(current), {
		onChanged = function(source)
			local font = Values.parse(source)
			if typeof(font) == "Font" and setProperty(object, property.name, font) then
				changed = true
			end
		end,
		onConfirm = popup.close,
		onCancel = cancel,
	})
	if frame == nil then
		popup.close()
		return
	end
	frame.Active, frame.InputSink = true, true
	popup.controller = controller
	table.insert(connections, game:GetService("UserInputService").InputBegan:Connect(function(input)
		if input.KeyCode == Enum.KeyCode.Escape then
			popup.close()
		end
	end))
	table.insert(connections, anchor.Destroying:Connect(popup.close))
end

registerAdapter("Font", {
	height = PROPERTY_HEIGHT,
	render = function(row, object, property)
		if readonlyProperties[property.name] or (type(object) == "table" and object.Id) then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end
		local button
		button = UI.button(
			row,
			"",
			UDim2.new(0.45, 6, 0, 2),
			UDim2.new(0.55, -12, 0, 18),
			function()
				openInspectorFontEditor(button, object, property)
			end,
			{
				color = tokens.color.input,
				hoverColor = tokens.color.hover,
				textSize = tokens.type.caption,
				radius = tokens.radius.xs,
				border = false,
			}
		)
		button.Name = "FontEditor"
		local label = button:FindFirstChildOfClass("TextLabel")
		UI.tooltip(button, "Choose a font, or browse for a .ttf or .otf file", { placement = "below" })
		local function refresh(value, current)
			local text = current and current.mixed and "Mixed" or fontLabel(value)
			if label.Text ~= text then
				label.Text = text
			end
		end
		refresh(property.value, property)
		return { refresh = refresh }
	end,
})

registerAdapter("TweenInfo", readonlyAdapter())

registerAdapter("PhysicalProperties", readonlyAdapter())

registerAdapter("Ray", readonlyAdapter())

registerAdapter("Rect", {
	height = PROPERTY_HEIGHT * 2,
	render = function(row, object, property)
		if readonlyProperties[property.name] then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end
		local value = property.value
		local minX = componentField(row, "MinX", value.Min.X, 1, 2, 0)
		local minY = componentField(row, "MinY", value.Min.Y, 2, 2, 0)
		local maxX = componentField(row, "MaxX", value.Max.X, 1, 2, 1)
		local maxY = componentField(row, "MaxY", value.Max.Y, 2, 2, 1)
		local fields = { minX, minY, maxX, maxY }
		watchComponentFields(fields, object, property.name, function()
			local a, b = tonumber(minX.Text), tonumber(minY.Text)
			local c, d = tonumber(maxX.Text), tonumber(maxY.Text)
			if not a or not b or not c or not d then
				return nil
			end
			return Rect.new(a, b, c, d)
		end)
		return componentController(fields, function(nextValue)
			return {
				formatNumber(nextValue.Min.X),
				formatNumber(nextValue.Min.Y),
				formatNumber(nextValue.Max.X),
				formatNumber(nextValue.Max.Y),
			}
		end)
	end,
})

registerAdapter("Axes", readonlyAdapter())

registerAdapter("Faces", readonlyAdapter())

registerAdapter("DateTime", readonlyAdapter())

registerAdapter("Signal", readonlyAdapter())

registerAdapter("Promise", readonlyAdapter())

registerAdapter("table", readonlyAdapter())

registerAdapter("function", readonlyAdapter())

registerAdapter("thread", readonlyAdapter())

registerAdapter("userdata", readonlyAdapter())

registerAdapter("__remoteId", {
	height = PROPERTY_HEIGHT,
	render = function(row, _, property)
		return textFieldController(readonlyField(row, property.value), tostring)
	end,
})
registerAdapter("__remoteReference", {
	height = PROPERTY_HEIGHT,
	render = function(row, object, property)
		if property.name == "Parent" then
			return textFieldController(readonlyField(row, property.value), displayValue)
		end
		local field = valueField(row, property.referenceId or "")
		UI.tooltip(field, "Remote instance ID. Enter an ID from this game tree, or clear it to remove the reference.")
		watchEditor(field, function()
			local id = string.gsub(field.Text or "", "^%s*(.-)%s*$", "%1")
			if id == "" or PlaytestTree.nodes[id] then
				PlaytestTree.setProperty(object, property.name, { InstanceId = id })
			else
				UI.toast("playtest-reference", {
					type = "warning",
					title = "Unknown instance",
					message = "Use an instance ID from the current playtest tree.",
				})
			end
		end)
		return {
			refresh = function(_, current)
				if game:GetService("UserInputService"):GetFocusedTextBox() ~= field then
					field.Text = current and current.referenceId or ""
				end
			end,
		}
	end,
})
local fallbackAdapter = readonlyAdapter()

local function adapterFor(property)
	local datatype = property.datatype or typeof(property.value)
	return adapters[datatype] or fallbackAdapter, datatype
end

local function propertyEditorHeight(property)
	if typeof(property.value) == "EnumItem" and property.value.EnumType == Enum.Material then
		return 34
	end
	local adapter = adapterFor(property)
	return adapter.height or PROPERTY_HEIGHT
end

local function renderPropertyAdapter(row, object, property)
	local adapter = adapterFor(property)
	return adapter.render(row, object, property)
end

local function createPropertyRow(bubble, object, property, index)
	local propertyHeight = propertyEditorHeight(property)

	local rowColor = index % 2 == 0 and tokens.color.rowEven or tokens.color.rowOdd

	local row = UI.frame(bubble, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, propertyHeight), rowColor)

	row.Name = property.name
	row.LayoutOrder = 2 + index

	UI.label(
		row,
		property.label or property.name,
		UDim2.fromOffset(7, 3),
		UDim2.new(0.45, -8 - ((property.attribute or property.removable) and 20 or 0), 0, 17),
		tokens.type.caption,
		colors.subtext
	)

	if property.attribute then
		local removeAttributeOptions = smallButtonOptions()
		removeAttributeOptions.accessibleLabel = "Remove attribute"
		removeAttributeOptions.iconSize = 11
		local removeAttributeButton = UI.iconButton(
			row,
			"builtin://global-icons/x.svg",
			UDim2.new(0.45, -22, 0, 2),
			UDim2.fromOffset(18, 18),
			function()
				setProperty(object, property.name, nil)
			end,
			removeAttributeOptions
		)
		UI.tooltip(removeAttributeButton, "Remove attribute")
	end

	if property.uniform and property.removable then
		local removeUniformOptions = smallButtonOptions()
		removeUniformOptions.accessibleLabel = "Remove uniform"
		removeUniformOptions.iconSize = 11
		local removeUniformButton = UI.iconButton(
			row,
			"builtin://global-icons/x.svg",
			UDim2.new(0.45, -22, 0, 2),
			UDim2.fromOffset(18, 18),
			function()
				local previous = object:GetUniform(property.label)
				local ok, removed = pcall(function()
					return object:RemoveUniform(property.label)
				end)
				if not ok then
					warn("Failed to remove uniform: " .. tostring(removed))
				elseif removed and not UI.history.isReplaying() then
					UI.history.record("Remove uniform " .. property.label, function()
						object:SetUniform(property.label, previous)
					end, function()
						object:RemoveUniform(property.label)
					end)
				end
			end,
			removeUniformOptions
		)
		UI.tooltip(removeUniformButton, "Remove uniform")
	end

	UI.separator(
		row,
		UDim2.new(0.45, 0, 0, 3),
		UDim2.new(0, 1, 0, math.max(1, propertyHeight - 6)),
		tokens.color.border
	)

	local ok, controller = pcall(renderPropertyAdapter, row, object, property)
	if not ok then
		warn("[Inspector] Cannot render " .. property.name .. ": " .. tostring(controller))
		UI.label(
			row,
			"Unavailable",
			UDim2.new(0.45, 6, 0, 3),
			UDim2.new(0.55, -12, 0, 17),
			tokens.type.caption,
			tokens.color.muted
		)
		return
	end

	if controller then
		renderedControllers[property.name] = controller
		if controller.refresh then
			pcall(controller.refresh, property.value, property)
		end
		local inputs = {}
		for _, descendant in ipairs(row:GetDescendants()) do
			if descendant:IsA("TextBox") then
				table.insert(inputs, { field = descendant, placeholder = descendant.PlaceholderText })
				if property.mixed then
					descendant.PlaceholderText = "Mixed"
				end
			end
		end
		controller.mixedInputs = inputs
	end
end

local function createPendingRows()
	local deadline = os.clock() + PROPERTY_BUILD_BUDGET
	while nextPendingRow <= #pendingRows do
		local job = pendingRows[nextPendingRow]
		-- Advance before rendering: a single malformed property cannot stall the queue.
		nextPendingRow += 1
		if UI.isAlive(job[1]) then
			if job[5] ~= nil and UI.isAlive(job[5]) then
				job[5]:Destroy()
			end
			local ok, err = pcall(createPropertyRow, job[1], job[2], job[3], job[4])
			if not ok then
				warn("[Inspector] Failed to create " .. job[3].name .. ": " .. tostring(err))
			end
		end
		if nextPendingRow <= #pendingRows and os.clock() >= deadline then
			return
		end
	end
	pendingRows = {}
	nextPendingRow = 1
end

local function createSkeletonRow(bubble, property, index)
	local propertyHeight = propertyEditorHeight(property)
	local rowColor = index % 2 == 0 and tokens.color.rowEven or tokens.color.rowOdd

	local skeletonRow = UI.frame(bubble, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, propertyHeight), rowColor)

	skeletonRow.Name = "SkeletonRow"
	skeletonRow.LayoutOrder = 2 + index

	local labelHeight = math.min(9, math.max(propertyHeight - 4, 4))
	UI.skeleton(
		skeletonRow,
		UDim2.fromOffset(7, math.max(2, math.floor((propertyHeight - labelHeight) / 2))),
		UDim2.new(0.3, 0, 0, labelHeight),
		{ radius = tokens.radius.xs }
	)

	local valueHeight = math.min(12, math.max(propertyHeight - 4, 4))
	UI.skeleton(
		skeletonRow,
		UDim2.new(0.52, 0, 0, math.max(2, math.floor((propertyHeight - valueHeight) / 2))),
		UDim2.new(0.45, -14, 0, valueHeight),
		{ radius = tokens.radius.xs }
	)

	return skeletonRow
end

local function createCategoryBubble(parent, object, category, group, order)
	local isCollapsed = collapsed[category] == true

	local fullHeight = CATEGORY_HEADER_HEIGHT + 1

	for _, property in ipairs(group) do
		fullHeight += propertyEditorHeight(property)
	end

	local targetHeight = isCollapsed and CATEGORY_HEADER_HEIGHT or fullHeight

	local startHeight = heights[category] or targetHeight

	local groupVariant = UI.variant("group")

	local bubble = UI.group(parent, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, startHeight), {
		color = tokens.color.panel,
		radius = groupVariant == "card" and tokens.radius.md or 0,
	})

	bubble.Name = category .. "Category"
	bubble.LayoutOrder = order
	bubble.ClipsDescendants = true

	if groupVariant == "card" then
		UI.stroke(bubble, tokens.color.border, 1, 0)
	end

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 0)
	layout.Parent = bubble

	local anim = { bubble = bubble, target = targetHeight, full = fullHeight }

	animations[category] = anim

	local arrow

	local header = UI.button(
		bubble,
		category,
		UDim2.fromOffset(0, 0),
		UDim2.new(1, 0, 0, CATEGORY_HEADER_HEIGHT),
		function()
			collapsed[category] = not collapsed[category]

			local nowCollapsed = collapsed[category] == true

			anim.target = nowCollapsed and CATEGORY_HEADER_HEIGHT or anim.full
			arrow.Image = "builtin://icons/" .. (nowCollapsed and "ArrowRight.svg" or "ArrowDown.svg")

			animateBubble(anim)
			setCanvas(true)
		end,
		{
			color = groupVariant == "flat" and tokens.color.surfaceAlt
				or groupVariant == "bare" and tokens.color.panel
				or tokens.color.panelRaised,
			hoverColor = tokens.color.hover,
			textSize = tokens.type.small,
			textColor = tokens.color.text,
			textY = 4,
			paddingX = 27,
			radius = 0,
			border = false,
		}
	)

	header.Name = "Header"
	header.LayoutOrder = 1

	arrow = UI.image(
		header,
		"builtin://icons/" .. (isCollapsed and "ArrowRight.svg" or "ArrowDown.svg"),
		UDim2.fromOffset(9, math.floor((CATEGORY_HEADER_HEIGHT - 11) / 2)),
		UDim2.fromOffset(11, 11)
	)

	local shownCount = 0
	for _, property in ipairs(group) do
		if not property.isAdd then
			shownCount += 1
		end
	end

	UI.label(
		header,
		tostring(shownCount),
		UDim2.new(1, -38, 0, 4),
		UDim2.fromOffset(28, 17),
		tokens.type.caption,
		tokens.color.muted
	)

	local separator = UI.separator(bubble, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 1), tokens.color.border)

	separator.LayoutOrder = 2

	for index, property in ipairs(group) do
		local skeletonRow = nil
		if not isCollapsed and index <= 12 then
			skeletonRow = createSkeletonRow(bubble, property, index)
		end
		pendingRows[#pendingRows + 1] = { bubble, object, property, index, skeletonRow }
	end

	if startHeight ~= targetHeight then
		animateBubble(anim)
	end
end

local function setListCanvasHeight(height)
	list.CanvasSize = UDim2.new(1, 0, 0, math.max(height, list.AbsoluteSize.Y))
end

local function createEmptyMessage(text)
	local groupVariant = UI.variant("group")

	local empty = UI.group(list, UDim2.fromOffset(0, 0), UDim2.new(1, -8, 0, 44), {
		color = tokens.color.panel,
		radius = groupVariant == "card" and tokens.radius.md or 0,
	})

	if groupVariant == "card" then
		UI.stroke(empty, tokens.color.border, 1, 0)
	end

	UI.label(empty, text, UDim2.fromOffset(10, 12), UDim2.new(1, -20, 0, 20), tokens.type.small, colors.subtext)

	setListCanvasHeight(48)
end

local function rebuildUnchecked(object, visible)
	if rebuilding then
		return
	end

	rebuilding = true

	outerLayout.Padding = UDim.new(0, UI.variant("group") == "card" and BUBBLE_GAP or 0)

	UI.closeDropdown(true)

	local oldCanvasPosition = list.CanvasPosition

	for category, anim in pairs(animations) do
		heights[category] = anim.bubble.Size.Y.Offset

		if anim.tween then
			anim.tween:Cancel()
		end
	end

	if canvasTween then
		canvasTween:Cancel()
		canvasTween = nil
	end

	animations = {}
	renderedControllers = {}
	pendingRows = {}
	nextPendingRow = 1

	UI.clear(list, { [outerLayout] = true })

	if object ~= lastObject then
		heights = {}
		lastObject = object
	end

	if not object then
		createEmptyMessage("Select an object to inspect.")

		list.CanvasPosition = Vector2.new(oldCanvasPosition.X, 0)

		rebuilding = false
		return
	end

	if not visible or #visible == 0 then
		createEmptyMessage("No matching properties.")

		list.CanvasPosition = Vector2.new(oldCanvasPosition.X, 0)

		rebuilding = false
		return
	end

	local grouped = {}

	for _, property in ipairs(visible) do
		local category = property.category

		grouped[category] = grouped[category] or {}

		table.insert(grouped[category], property)
	end

	local groupNames = {}

	for category in pairs(grouped) do
		table.insert(groupNames, category)
	end

	table.sort(groupNames, function(a, b)
		local aOrder = categoryOrder[a] or 99

		local bOrder = categoryOrder[b] or 99

		if aOrder == bOrder then
			return a < b
		end

		return aOrder < bOrder
	end)

	for order, category in ipairs(groupNames) do
		local group = grouped[category]

		table.sort(group, function(a, b)
			return (a.sortName or a.name) < (b.sortName or b.name)
		end)

		createCategoryBubble(list, object, category, group, order)
	end

	local animating = false

	for _, anim in pairs(animations) do
		if anim.tween then
			animating = true
		end
	end

	setCanvas(animating)

	list.CanvasPosition = oldCanvasPosition

	rebuilding = false
end

local function rebuild(object, visible)
	local ok, err = pcall(rebuildUnchecked, object, visible)
	if not ok then
		warn("[Inspector] Category rebuild failed: " .. tostring(err))
		rebuilding = false
		pendingRows = {}
		nextPendingRow = 1
		lastStructure = ""
	end
end

local function refreshValueControllers(visible)
	if not visible then
		return
	end

	for _, property in ipairs(visible) do
		local controller = renderedControllers[property.name]

		if controller then
			if controller.refresh then
				pcall(controller.refresh, property.value, property)
			end
			if controller.mixedInputs then
				for _, input in ipairs(controller.mixedInputs) do
					if UI.isAlive(input.field) then
						input.field.PlaceholderText = property.mixed and "Mixed" or input.placeholder
					end
				end
			end
		end
	end
end

local lastRuntimeRole
local lastSelectedCount
local lastLayoutKey = ""
renderer.Pool.new("2d", function()
	if not UI.isAlive(panel) then
		return
	end

	local dragging = docker.Update(panel, "Inspector")

	if not dragging then
		local coordinates = StudioThemeService.SelectedTheme.InspectorCoordinates
		UI.applyWindowLayout(panel, coordinates.Position, coordinates.Size)
	end

	if lastRuntimeRole ~= PlaytestTree.role then
		lastRuntimeRole = PlaytestTree.role
		closeInspectorColorPicker()
		closeInspectorSequenceEditor()
		objectPreview.clear()
		lastStructure = ""
		signatureClock = SIGNATURE_INTERVAL
	end

	local layoutKey = UI.variant("group") .. "|" .. UI.variant("property") .. "|" .. UI.variant("input")
	if layoutKey ~= lastLayoutKey then
		lastLayoutKey = layoutKey
		lastStructure = ""
	end
	objectPreview.update(
		list,
		panel.Visible
			and not PlaytestTree.role
			and not dragging
			and not picker.isActive()
			and not inspectorColorPopup
			and not inspectorSequencePopup
	)

	signatureClock += 1

	if signatureClock < SIGNATURE_INTERVAL then
		if nextPendingRow <= #pendingRows then
			createPendingRows()
		end
		return
	end

	signatureClock = 0

	local selected = selectedObjects()
	if lastSelectedCount ~= #selected then
		lastSelectedCount = #selected
		searchBox.PlaceholderText = #selected > 1 and ("Search properties (" .. #selected .. " selected)")
			or "Search Properties…"
	end
	local object, visible, structure
	if not PlaytestTree.role and #selected > 1 then
		object, visible, structure = buildMergedStructure(selected, getSearchQuery())
	else
		object = selected[1]
		visible, structure = buildStructure(object, getSearchQuery())
	end

	if structure ~= lastStructure then
		lastStructure = structure

		rebuild(object, visible)
	end

	if nextPendingRow <= #pendingRows then
		createPendingRows()
	else
		refreshValueControllers(visible)
	end
end)
