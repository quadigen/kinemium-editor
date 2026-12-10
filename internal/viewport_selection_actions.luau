if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local Selection = game:GetService("Selection")
local HttpService = game:GetService("HttpService")
local ServerStorage = game:GetService("ServerStorage")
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

local UNION_SOURCE_ATTRIBUTE = "KinemiumUnionSourceFolder"
local INTERNAL_FOLDER_ATTRIBUTE = "KinemiumInternal"
local INTERNAL_FOLDER_PREFIX = "__KinemiumUnionSources_"

local function newInternalSourceFolder()
	local folder = Instance.new("Folder")
	folder.Name = INTERNAL_FOLDER_PREFIX .. HttpService:GenerateGUID(false)
	folder:SetAttribute(INTERNAL_FOLDER_ATTRIBUTE, true)
	return folder
end

local cloneUnionSourceFolder
local cloneUnionMetadataTree

local function storeUnionSources(instances)
	local folder = newInternalSourceFolder()
	local nestedFolders = {}
	local ok, message = pcall(function()
		for _, instance in ipairs(instances) do
			assert(instance.Archivable, instance.Name .. " is not Archivable and cannot be preserved for Separate")
			local clone = instance:Clone()
			assert(clone ~= nil, "Could not preserve " .. instance.Name)
			cloneUnionMetadataTree(instance, clone, nestedFolders, 0)
			clone.Parent = folder
		end
		folder.Parent = ServerStorage
	end)
	if not ok then
		pcall(function() folder:Destroy() end)
		for _, nested in ipairs(nestedFolders) do
			pcall(function() nested:Destroy() end)
		end
		return nil, tostring(message)
	end
	return folder
end

cloneUnionMetadataTree = function(source, clone, createdFolders, depth)
	assert(depth <= 16, "Nested union source data exceeds the nesting limit")
	if source:IsA("UnionOperation") then
		local sourceFolder = cloneUnionSourceFolder(source, clone, createdFolders, depth + 1)
		if sourceFolder then
			clone.Destroying:Connect(function()
				pcall(function() sourceFolder:Destroy() end)
			end)
		end
	end

	local sourceChildren = source:GetChildren()
	local cloneChildren = clone:GetChildren()
	assert(#sourceChildren == #cloneChildren, "Duplicated hierarchy changed while preserving union sources")
	for index, sourceChild in ipairs(sourceChildren) do
		cloneUnionMetadataTree(sourceChild, cloneChildren[index], createdFolders, depth + 1)
	end
end

cloneUnionSourceFolder = function(sourceUnion, cloneUnion, createdFolders, depth)
	assert(depth <= 16, "Nested union source data exceeds the nesting limit")
	local sourceName = sourceUnion:GetAttribute(UNION_SOURCE_ATTRIBUTE)
	if type(sourceName) ~= "string" or sourceName == "" then return end
	local sourceFolder = ServerStorage:FindFirstChild(sourceName)
	assert(sourceFolder and sourceFolder:GetAttribute(INTERNAL_FOLDER_ATTRIBUTE) == true,
		"Cannot duplicate a union whose saved source parts are missing")

	local folder = newInternalSourceFolder()
	table.insert(createdFolders, folder)
	for _, sourcePart in ipairs(sourceFolder:GetChildren()) do
		assert(sourcePart.Archivable, sourcePart.Name .. " is not Archivable")
		local clonePart = sourcePart:Clone()
		assert(clonePart ~= nil, "Could not duplicate union source part " .. sourcePart.Name)
		cloneUnionMetadataTree(sourcePart, clonePart, createdFolders, depth + 1)
		clonePart.Parent = folder
	end
	folder.Parent = ServerStorage
	cloneUnion:SetAttribute(UNION_SOURCE_ATTRIBUTE, folder.Name)
	return folder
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
	local sourceFolder
	if action == "union" then
		local folder, storeError = storeUnionSources(instances)
		if not folder then
			result:Destroy()
			notice("Cannot create union", "The original parts could not be preserved for Separate: " .. tostring(storeError), "error")
			return
		end
		sourceFolder = folder
		local stored, attributeError = pcall(function()
			result:SetAttribute(UNION_SOURCE_ATTRIBUTE, folder.Name)
		end)
		if not stored then
			folder:Destroy()
			result:Destroy()
			notice("Cannot create union", "Could not link its saved source parts: " .. tostring(attributeError), "error")
			return
		end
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
	local committed = runTransaction(names[action] .. " " .. #instances .. " part(s)", perform, restore)
	if not committed and sourceFolder then
		sourceFolder:Destroy()
		result:Destroy()
	end
	if sourceFolder then
		result.Destroying:Connect(function()
			pcall(function() sourceFolder:Destroy() end)
		end)
	end
end

local function separate(instances)
	local entries, separated = {}, {}
	local originalSelection = table.clone(Selection:Get())

	local ok, message = pcall(function()
		for _, union in ipairs(instances) do
			if union:IsA("UnionOperation") then
				local folderName = union:GetAttribute(UNION_SOURCE_ATTRIBUTE)
				assert(type(folderName) == "string" and folderName ~= "", "This union has no saved source parts. Only unions created with Separate support can be separated.")
				assert(string.sub(folderName, 1, #INTERNAL_FOLDER_PREFIX) == INTERNAL_FOLDER_PREFIX,
					"Invalid union source folder")
				local folder = ServerStorage:FindFirstChild(folderName)
				assert(folder and folder:IsA("Folder") and folder:GetAttribute(INTERNAL_FOLDER_ATTRIBUTE) == true,
					"Saved union source parts are missing. The project may have been saved without its internal source data.")
				local parts = folder:GetChildren()
				assert(#parts >= 2, "The union's saved source folder is empty or incomplete")
				local entry = { union = union, parent = union.Parent, folder = folder, parts = parts }
				for _, part in ipairs(parts) do table.insert(separated, part) end
				table.insert(entries, entry)
			end
		end
		assert(#entries > 0, "Select at least one UnionOperation")
	end)

	if not ok then
		notice("Separate failed", tostring(message), "error")
		return
	end

	local function perform()
		for _, entry in ipairs(entries) do
			entry.union.Parent = nil
			for _, part in ipairs(entry.parts) do part.Parent = entry.parent end
			entry.folder.Parent = nil
		end
		Selection:Set(separated)
	end
	local function restore()
		for _, entry in ipairs(entries) do
			entry.folder.Parent = ServerStorage
			for _, part in ipairs(entry.parts) do part.Parent = entry.folder end
			entry.union.Parent = entry.parent
		end
		Selection:Set(originalSelection)
	end
	runTransaction("Separate " .. #entries .. " union(s)", perform, restore)
end

local function propertyParts(instances)
	local parts = {}
	for _, instance in ipairs(instances) do
		if instance:IsA("BasePart") then table.insert(parts, instance) end
	end
	return parts
end

local function togglePartProperty(instances, property)
	local parts = propertyParts(instances)
	if #parts == 0 then return end
	local records, hasFalse, hasTrue = {}, false, false
	for _, part in ipairs(parts) do
		local before = part[property]
		table.insert(records, { part = part, before = before })
		if before == false then hasFalse = true else hasTrue = true end
	end
	local target = property == "Anchored" and hasFalse or not hasTrue
	local function perform()
		for _, entry in ipairs(records) do entry.part[property] = target end
	end
	local function restore()
		for _, entry in ipairs(records) do entry.part[property] = entry.before end
	end
	local actionName = target and (property == "Anchored" and "Anchor" or "Enable Collision")
		or (property == "Anchored" and "Unanchor" or "Disable Collision")
	runTransaction(actionName .. " " .. #records .. " part(s)", perform, restore)
end

local function selectParent(instances)
	local selected, seen = {}, {}
	for _, instance in ipairs(instances) do
		local parent = instance.Parent
		if allowed(parent) and not seen[parent] then
			seen[parent] = true
			table.insert(selected, parent)
		end
	end
	if #selected > 0 then
		Selection:Set(selected)
	else
		notice("No selectable parent", "The selected object(s) do not have a selectable parent.")
	end
end

local function selectChildren(instances)
	local selected, seen = {}, {}
	for _, instance in ipairs(instances) do
		for _, child in ipairs(instance:GetChildren()) do
			if allowed(child) and not seen[child] then
				seen[child] = true
				table.insert(selected, child)
			end
		end
	end
	if #selected > 0 then
		Selection:Set(selected)
	else
		notice("No children", "The selected object(s) do not contain selectable direct children.")
	end
end

local function duplicate(instances)
	local copies = {}
	local ok, err = pcall(function()
		for _, instance in ipairs(instances) do
			local copy = instance:Clone()
			assert(copy ~= nil, "Could not duplicate " .. instance.Name)
			local entry = { object = copy, parent = instance.Parent, sourceFolders = {} }
			table.insert(copies, entry)
			cloneUnionMetadataTree(instance, copy, entry.sourceFolders, 0)
			copy.Parent = entry.parent
			copy.Destroying:Connect(function()
				for _, folder in ipairs(entry.sourceFolders) do
					pcall(function() folder:Destroy() end)
				end
			end)
		end
	end)
	if not ok then
		for _, entry in ipairs(copies) do
			pcall(function() entry.object:Destroy() end)
			for _, folder in ipairs(entry.sourceFolders) do
				pcall(function() folder:Destroy() end)
			end
		end
		notice("Duplicate failed", tostring(err), "error")
		return
	end
	local previous = table.clone(Selection:Get())
	local function perform()
		local selected = {}
		for _, entry in ipairs(copies) do
			for _, folder in ipairs(entry.sourceFolders) do folder.Parent = ServerStorage end
			entry.object.Parent = entry.parent
			table.insert(selected, entry.object)
		end
		Selection:Set(selected)
	end
	local function restore()
		for _, entry in ipairs(copies) do
			entry.object.Parent = nil
			for _, folder in ipairs(entry.sourceFolders) do folder.Parent = nil end
		end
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
	if Preferences.get("confirmDeleteObjects") then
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
	local propertySelection = propertyParts(selected)
	local allAnchored, anyCollidable = #propertySelection > 0, false
	for _, part in ipairs(propertySelection) do
		if not part.Anchored then allAnchored = false end
		if part.CanCollide then anyCollidable = true end
	end
	return {
		{ label = "Group as Model", value = "group", icon = "builtin://icons/Model.svg", enabled = sameParent(selected) ~= nil, shortcut = "Ctrl+G" },
		{ label = "Ungroup", value = "ungroup", icon = "builtin://icons/Model.svg", enabled = hasModel, shortcut = "Ctrl+Shift+G" },
		{ separator = true },
		{ label = "Union", value = "union", icon = "builtin://icons/UnionOperation.svg", enabled = #parts >= 2 and same },
		{ label = "Subtract", value = "subtract", enabled = #parts >= 2 and same },
		{ label = "Intersect", value = "intersect", enabled = #parts >= 2 and same },
		{ label = "Negate", value = "negate", enabled = #parts == 1 },
		{ label = "Separate", value = "separate", icon = "builtin://icons/UnionOperation.svg", enabled = (function()
			for _, object in ipairs(selected) do
				if object:IsA("UnionOperation") then
					local folderName = object:GetAttribute(UNION_SOURCE_ATTRIBUTE)
					local folder = type(folderName) == "string" and ServerStorage:FindFirstChild(folderName) or nil
					if folder and folder:GetAttribute(INTERNAL_FOLDER_ATTRIBUTE) == true and #folder:GetChildren() >= 2 then
						return true
					end
				end
			end
			return false
		end)() },
		{ separator = true },
		{ label = "Select Parent", value = "select-parent", enabled = true },
		{ label = "Select Children", value = "select-children", enabled = true },
		{ separator = true },
		{ label = allAnchored and "Unanchor" or "Anchor", value = "toggle-anchor", enabled = #propertySelection > 0 },
		{ label = anyCollidable and "Disable Collision" or "Enable Collision", value = "toggle-collision", enabled = #propertySelection > 0 },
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
	elseif action == "separate" then
		separate(selected)
	elseif action == "select-parent" then
		selectParent(selected)
	elseif action == "select-children" then
		selectChildren(selected)
	elseif action == "toggle-anchor" then
		togglePartProperty(selected, "Anchored", "Anchor")
	elseif action == "toggle-collision" then
		togglePartProperty(selected, "CanCollide", "Collision")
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
