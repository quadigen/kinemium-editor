local Decals = require("@internal/path_tracer/decals")
local Util = require("@internal/path_tracer/util")

local Workspace = game:GetService("Workspace")

local SETTLE_TIME = 0.25
local PART_PROPERTIES = { "MaterialVariant", "MeshId", "MeshContent", "MeshIndex" }
local IGNORED_KEYS = { Compiled = true, LastError = true, TriangleCount = true }

local SceneWatcher = {}

function SceneWatcher.new(isEditorObject)
	local watcher = { Due = nil, Objects = {}, Hierarchy = {} }
	local function edited()
		watcher.Due = os.clock() + SETTLE_TIME
	end
	watcher.Edited = edited
	local function changed(object)
		if
			object:IsA("Light")
			or Decals.isDecal(object)
			or object:IsA("SpecialMesh")
			or object:IsA("SurfaceAppearance")
			or (object:IsA("BasePart") and not isEditorObject(object))
		then
			edited()
		end
	end
	local function listed(object)
		if object:IsA("MaterialVariant") then
			edited()
		end
	end
	table.insert(watcher.Hierarchy, Workspace.DescendantAdded:Connect(changed))
	table.insert(watcher.Hierarchy, Workspace.DescendantRemoving:Connect(changed))
	pcall(function()
		local service = game:GetService("MaterialService")
		table.insert(watcher.Hierarchy, service.DescendantAdded:Connect(listed))
		table.insert(watcher.Hierarchy, service.DescendantRemoving:Connect(listed))
	end)
	return watcher
end

local function disconnect(connections)
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)
end

function SceneWatcher.follow(watcher, scene)
	disconnect(watcher.Objects)
	local function changed(key)
		if not IGNORED_KEYS[key] then
			watcher.Edited()
		end
	end
	for object in pairs(scene.Sources) do
		table.insert(watcher.Objects, object.Changed:Connect(changed))
	end
	for _, part in ipairs(scene.Parts) do
		for _, property in ipairs(PART_PROPERTIES) do
			if property == "MaterialVariant" or (part:IsA("MeshPart") and Util.read(part, property, nil) ~= nil) then
				table.insert(watcher.Objects, part:GetPropertyChangedSignal(property):Connect(watcher.Edited))
			end
		end
	end
end

function SceneWatcher.takeDue(watcher)
	if watcher.Due and os.clock() >= watcher.Due then
		watcher.Due = nil
		return true
	end
	return false
end

function SceneWatcher.stop(watcher)
	disconnect(watcher.Objects)
	disconnect(watcher.Hierarchy)
	watcher.Due = nil
end

return SceneWatcher
