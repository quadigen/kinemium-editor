if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local sceneAnalysis = require("@internal/scene_analysis")

return {
	name = "View",
	buttons = {
		{
			name = "Explorer",
			icon = "FolderOpen.svg",
			route = "toggle_explorer",
		},
		{
			name = "Inspector",
			icon = "Property.svg",
			route = "toggle_inspector",
		},
		{
			name = "Output",
			icon = "LogService.svg",
			route = "toggle_output",
		},
		{
			name = "Source Control",
			icon = "Settings.svg",
			route = "toggle_sourcecontrol",
		},
		{
			name = "Scenes",
			icon = "Workspace.svg",
			callback = function()
				local ok, scenes = pcall(require, "@internal/scenes")
				if not ok or scenes == nil then
					warn("Could not open Scenes: " .. tostring(scenes))
					return
				end
				scenes.Toggle()
			end,
		},
		{
			name = "Scene Analysis",
			icon = "ProfilerService.svg",
			callback = function()
				sceneAnalysis.Toggle()
			end,
		},
	},
}
