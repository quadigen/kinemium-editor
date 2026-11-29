if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local Selection = game:GetService("Selection")
local UI = require("@internal/editor_ui")
local Preferences = require("@internal/preferences")

local Actions = {}

local function allowed(object)
	return UI.isAlive(object)
		and object.Parent ~= nil
		and object ~= game
		and not object:IsA("Service")
		and not object:IsA("DataModel")
		and not UI.isEditorSceneObject(object)
end

local function roots(selection)
	local eligible = {}
	for _, instance in ipairs(selection or {}) do
		if allowed(instance) then
			local ancestorSelected = false
			for _, other in ipairs(selection) do
				if other ~= instance and allowed(other) and instance:IsDescendantOf(other) then
					ancestorSelected = true
					break
				end
			end
			if not ancestorSelected then
				table.insert(eligible, instance)
			end
		end
	end
	return eligible
end

local function sameParent(instances)
	local parent = instances[1] and instances[1].Parent
	if parent == nil then return nil end
	for _, instance in ipairs(instances) do
		if instance.Parent ~= parent then return nil end
	end
	return parent
end

local function solidParts(instances)
	local parts = {}
	for _, instance in ipairs(instances) do
		if not instance:IsA("BasePart") or not instance:IsA("Part") or instance.Locked then
			return {}
		end
		table.insert(parts, instance)
	end
	return parts
end

local function notice(title, message, kind)
	UI.toast("viewport-selection-action", {
		type = kind or "warning",
		title = title,
		message = message,
		duration = 5,
	})
end

local function runTransaction(label, perform, restore)
	local ok, message = pcall(perform)
	if not ok then
		pcall(restore)
		warn(label .. ": " .. tostring(message))
		notice(label .. " failed", tostring(message), "error")
		return false
	end
	UI.history.record(label, restore, perform)
	return true
end

local function group(instances)
	local parent = sameParent(instances)
	if not parent then
		notice("Cannot group selection", "Select objects that share the same parent.")
		return
	end
	local originals = table.clone(Selection:Get())
	local model = Instance.new("Model")
	model.Name = "Model"
	local function perform()
		model.Parent = parent
		for _, instance in ipairs(instances) do instance.Parent = model end
		Selection:Set({ model })
	end
	local function restore()
		for _, instance in ipairs(instances) do instance.Parent = parent end
		model.Parent = nil
		Selection:Set(originals)
	end
	runTransaction("Group " .. #instances .. " object(s)", perform, restore)
end

local function ungroup(instances)
	local entries, children = {}, {}
	for _, model in ipairs(instances) do
		if model:IsA("Model") then
			local members = model:GetChildren()
			table.insert(entries, { model = model, parent = model.Parent, members = members })
			for _, child in ipairs(members) do table.insert(children, child) end
		end
	end
	if #entries == 0 then return end
	local originalSelection = table.clone(Selection:Get())
	local function perform()
		for _, entry in ipairs(entries) do
			for _, child in ipairs(entry.members) do child.Parent = entry.parent end
			entry.model.Parent = nil
		end
		Selection:Set(children)
	end
	local function restore()
		for _, entry in ipairs(entries) do
			entry.model.Parent = entry.parent
			for _, child in ipairs(entry.members) do child.Parent = entry.model end
		end
		Selection:Set(originalSelection)
	end
	runTransaction("Ungroup " .. #entries .. " Model(s)", perform, restore)
end

local function booleanOperation(action, instances)
	local parent = sameParent(instances)
	if not parent then
		notice("Cannot perform solid operation", "Select parts that share the same parent.")
		return
	end
	local first = instances[1]
	local others = {}
	for i = 2, #instances do table.insert(others, instances[i]) end
	local names = {
		union = "Union", subtract = "Subtract", intersect = "Intersect", negate = "Negate",
	}
	local ok, result = pcall(function()
		if action == "union" then return first:UnionAsync(others) end
		if action == "subtract" then return first:SubtractAsync(others) end
		if action == "intersect" then return first:IntersectAsync(others) end
		return first:Negate()
	end)
	if not ok or result == nil then
		warn("Viewport " .. action .. " failed: " .. tostring(result))
		notice("Solid modeling failed", tostring(result), "error")
		return
	end
	local previous = table.clone(Selection:Get())
	local function perform()
		result.Parent = parent
		for _, instance in ipairs(instances) do instance.Parent = nil end
		Selection:Set({ result })
	end
	local function restore()
		for _, instance in ipairs(instances) do instance.Parent = parent end
		result.Parent = nil
		Selection:Set(previous)
	end
	runTransaction(names[action] .. " " .. #instances .. " part(s)", perform, restore)
end

local function duplicate(instances)
	local copies = {}
	local ok, err = pcall(function()
		for _, instance in ipairs(instances) do
			local copy = instance:Clone()
			copy.Parent = instance.Parent
			table.insert(copies, { object = copy, parent = instance.Parent })
		end
	end)
	if not ok then
		for _, entry in ipairs(copies) do entry.object:Destroy() end
		notice("Duplicate failed", tostring(err), "error")
		return
	end
	local previous = table.clone(Selection:Get())
	local function perform()
		local selected = {}
		for _, entry in ipairs(copies) do
			entry.object.Parent = entry.parent
			table.insert(selected, entry.object)
		end
		Selection:Set(selected)
	end
	local function restore()
		for _, entry in ipairs(copies) do entry.object.Parent = nil end
		Selection:Set(previous)
	end
	runTransaction("Duplicate " .. #copies .. " object(s)", perform, restore)
end

local function deleteSelected(instances)
	local previous = table.clone(Selection:Get())
	local records = {}
	for _, instance in ipairs(instances) do
		table.insert(records, { object = instance, parent = instance.Parent })
	end
	local function perform()
		for _, entry in ipairs(records) do entry.object.Parent = nil end
		Selection:Set({})
	end
	local function restore()
		for _, entry in ipairs(records) do entry.object.Parent = entry.parent end
		Selection:Set(previous)
	end
	local function remove()
		runTransaction("Delete " .. #instances .. " object(s)", perform, restore)
	end
	if Preferences.get("confirmDelete") then
		UI.confirm("Delete objects?", "Delete " .. #instances .. " selected object(s)?", remove)
	else
		remove()
	end
end

function Actions.items(selection)
	local selected = roots(selection)
	if #selected == 0 then return {} end
	local parts = solidParts(selected)
	local same = sameParent(parts) ~= nil
	local hasModel = false
	for _, object in ipairs(selected) do
		if object:IsA("Model") then hasModel = true end
	end
	return {
		{ label = "Group as Model", value = "group", icon = "builtin://icons/Model.svg", enabled = sameParent(selected) ~= nil, shortcut = "Ctrl+G" },
		{ label = "Ungroup", value = "ungroup", icon = "builtin://icons/Model.svg", enabled = hasModel, shortcut = "Ctrl+Shift+G" },
		{ separator = true },
		{ label = "Union", value = "union", icon = "builtin://icons/UnionOperation.svg", enabled = #parts >= 2 and same },
		{ label = "Subtract", value = "subtract", enabled = #parts >= 2 and same },
		{ label = "Intersect", value = "intersect", enabled = #parts >= 2 and same },
		{ label = "Negate", value = "negate", enabled = #parts == 1 },
		{ separator = true },
		{ label = "Duplicate", value = "duplicate", icon = "builtin://global-icons/copy.svg", shortcut = "Ctrl+D" },
		{ label = "Delete", value = "delete", icon = "builtin://global-icons/x.svg", shortcut = "Del" },
		{ label = "Focus Selection", value = "focus", shortcut = "F" },
	}
end

function Actions.execute(action, selection)
	local selected = roots(selection)
	if #selected == 0 then return false end
	if action == "group" and sameParent(selected) ~= nil then
		group(selected)
	elseif action == "ungroup" then
		ungroup(selected)
	elseif action == "duplicate" then
		duplicate(selected)
	elseif action == "delete" then
		deleteSelected(selected)
	elseif action == "union" or action == "subtract" or action == "intersect" or action == "negate" then
		local parts = solidParts(selected)
		if #parts == (action == "negate" and 1 or #selected) and
			((action == "negate" and #parts == 1) or (#parts >= 2 and sameParent(parts) ~= nil)) then
			booleanOperation(action, parts)
		end
	elseif action == "focus" then
		return "focus"
	end
	return true
end

return Actions
