if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local fip = require("@internal/fip")
local profiler = require("@internal/profiler")
local debugger = require("@internal/debugger")
local dep_explorer = require("@internal/dependency_explorer")
local console = require("@internal/console")
local new_script = require("@internal/new_script")

return {
	name = "Script",
	buttons = {
		{
			name = "New Script",
			icon = "Script.svg",
			callback = function()
				new_script.open()
			end,
		},
		{
			name = "Terminal",
			icon = "Script.svg",
			callback = function()
				console.ShowTerminal()
			end,
		},
		{
			name = "Find In Project",
			icon = "Script.svg",
			callback = function()
				fip.Toggle()
			end,
		},

		{
			name = "Profiler",
			icon = "ProfilerService.svg",
			callback = function()
				profiler.Toggle()
			end,
		},

		{
			name = "Debugger",
			icon = "DebugOverlay.svg",
			callback = function()
				debugger.Toggle()
			end,
		},
		{
			name = "Dependencies",
			icon = "ModuleScript.svg",
			callback = function()
				dep_explorer.Toggle()
			end,
		},
	},
}
