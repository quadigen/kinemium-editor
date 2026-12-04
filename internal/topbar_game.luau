if (IsServer or IsClient) or IsPlaytest then
	return nil
end
local Playtest = require("@internal/playtest")
local PlaytestService = game:GetService("PlaytestService")

local function openGameSettings()
	local ok, settings = pcall(require, "@internal/game_settings")
	if not ok then
		warn("Could not open Game Settings: " .. tostring(settings))
		return
	end
	settings.openWindow()
end

return {
	name = "Game",
	buttons = {
		{
			name = "Play",
			icon = "Play.svg",
			callback = function()
				Playtest.start()
			end,
		},
		{
			name = "Stop",
			icon = "Stop.svg",
			callback = function()
				PlaytestService:Stop()
			end,
		},
		{
			name = "Game Settings",
			icon = "Settings.svg",
			callback = openGameSettings,
		},
	},
}
