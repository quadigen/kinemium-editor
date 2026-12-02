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
			name = "Scene Analysis",
			icon = "ProfilerService.svg",
			callback = function()
				sceneAnalysis.Toggle()
			end,
		},
	},
}
