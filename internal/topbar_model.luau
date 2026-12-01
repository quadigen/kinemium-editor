if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local Selection = game:GetService("Selection")
local History = require("@internal/change_history")
local SelectionActions = require("@internal/viewport_selection_actions")
local ServerStorage = game:GetService("ServerStorage")

local function hasSeparableUnion()
	for _, object in ipairs(Selection:Get() or {}) do
		if object:IsA("UnionOperation") then
			local folderName = object:GetAttribute("KinemiumUnionSourceFolder")
			local folder = type(folderName) == "string" and ServerStorage:FindFirstChild(folderName) or nil
			if folder and folder:GetAttribute("KinemiumInternal") == true and #folder:GetChildren() >= 2 then
				return true
			end
		end
	end
	return false
end

return {
	name = "Model",
	buttons = {
		{
			name = "Part",
			icon = "Part.svg",
			callback = function()
				local part = Instance.new("Part")
				part.Parent = game.Workspace
				History.recordParents("Insert " .. part.ClassName, {
					{ object = part, before = nil, after = game.Workspace },
				})
				Selection:Set({ part })
			end,
		},
		{
			name = "MeshPart",
			icon = "MeshPart.svg",
			callback = function()
				local part = Instance.new("MeshPart")
				part.Parent = game.Workspace
				History.recordParents("Insert " .. part.ClassName, {
					{ object = part, before = nil, after = game.Workspace },
				})
				Selection:Set({ part })
			end,
		},
		{ type = "separator" },
		{
			name = "Union",
			icon = "UnionOperation.svg",
			tooltip = "Combine the selected parts into one union.",
			callback = function()
				SelectionActions.execute("union", Selection:Get())
			end,
		},
		{
			name = "Separate",
			icon = "UnionOperation.svg",
			tooltip = "Restore the original parts stored in the selected union.",
			callback = function()
				SelectionActions.execute("separate", Selection:Get())
			end,
			bind = function(controller)
				local function refresh()
					controller:SetEnabled(hasSeparableUnion())
				end
				refresh()
				return Selection.SelectionChanged:Connect(refresh)
			end,
		},
		{
			name = "Group",
			icon = "Model.svg",
			tooltip = "Put the selected objects into a Model.",
			callback = function()
				SelectionActions.execute("group", Selection:Get())
			end,
		},
		{
			name = "Ungroup",
			icon = "Model.svg",
			tooltip = "Move a Model's children to its parent.",
			callback = function()
				SelectionActions.execute("ungroup", Selection:Get())
			end,
		},
		{ type = "separator" },
		{
			name = "Select Parent",
			tooltip = "Select the parent of the current selection.",
			callback = function()
				SelectionActions.execute("select-parent", Selection:Get())
			end,
		},
		{
			name = "Select Children",
			tooltip = "Select the direct children of the current selection.",
			callback = function()
				SelectionActions.execute("select-children", Selection:Get())
			end,
		},
		{
			name = "Duplicate",
			icon = "builtin://global-icons/copy.svg",
			tooltip = "Duplicate the current selection.",
			callback = function()
				SelectionActions.execute("duplicate", Selection:Get())
			end,
		},
	},
}
