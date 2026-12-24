if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local HttpService = game:GetService("HttpService")
local Preferences = require("@internal/preferences")
local UI = require("@internal/editor_ui")
local plugin_marketplace = require("@internal/marketplace")
local credits_page = require("@internal/credits")
local user = require("@internal/user")
local Project = game:GetService("Project")
local nativeExit, exitEditor = pcall(function()
	return Project.ExitEditor
end)
nativeExit = nativeExit and type(exitEditor) == "function"
local Exit = require("@internal/editor_exit")

local size = UDim2.new(0, 600, 0.6, 0)
local position = UDim2.new(0.5, 0, 0.5, 0)

local MarketplaceWindow, _, _, Marketplace_windowControls =
	UI.window("Marketplace", position, UDim2.new(0.65, 0, 0.82, 0), "Marketplace", {
		closable = true,
	})
MarketplaceWindow.AnchorPoint = Vector2.new(0.5, 0.5)
MarketplaceWindow.Visible = false
MarketplaceWindow.Parent = UI.widgetOverlay()
UI.keepBelowRibbon(MarketplaceWindow)

local CreditsWindow, _, _, Credits_windowControls = UI.window("Credits", position, size, "Credits", {
	closable = true,
})
CreditsWindow.AnchorPoint = Vector2.new(0.5, 0.5)
CreditsWindow.Visible = false
CreditsWindow.Parent = UI.widgetOverlay()
UI.keepBelowRibbon(CreditsWindow)

local SettingsWindow, _, _, Settings_windowControls =
	UI.window("Settings", position, UDim2.new(0.5, 0, 0.9, 0), "Settings", {
		closable = true,
	})
SettingsWindow.AnchorPoint = Vector2.new(0.5, 0.5)
SettingsWindow.Visible = false
SettingsWindow.Parent = UI.widgetOverlay()
UI.keepBelowRibbon(SettingsWindow)

local ensureMarketplace =
	plugin_marketplace(Marketplace_windowControls.pages.Marketplace, Marketplace_windowControls, gui)
credits_page(Credits_windowControls.pages.Credits, Credits_windowControls, gui)
local refreshSettings = user(Settings_windowControls.pages.Settings, false)

local category = {
	name = "Editor",
	buttons = {
		{
			name = "Report Bug",
			callback = function()
				HttpService:OpenURL("https://github.com/quadigen/canary-recode/issues/new")
			end,
		},
		{
			name = "Exit",
			route = not nativeExit and "exit" or nil,
			callback = nativeExit and Exit.request or nil,
		},
		{
			name = "Settings",
			callback = function()
				MarketplaceWindow.Visible = false
				CreditsWindow.Visible = false
				refreshSettings()
				SettingsWindow.Visible = true
			end,
		},
		{
			name = "Credits",
			callback = function()
				MarketplaceWindow.Visible = false
				CreditsWindow.Visible = true
				SettingsWindow.Visible = false
			end,
		},
		{
			name = "Marketplace",
			callback = function()
				MarketplaceWindow.Visible = true
				ensureMarketplace()
				CreditsWindow.Visible = false
				SettingsWindow.Visible = false
			end,
		},
	},
}

task.defer(function()
	local topbar = require("@internal/topbar")
	Preferences.observe("developerMode", function(enabled)
		if enabled then
			topbar.AddButton("Editor", {
				name = "Developer Console",
				callback = function()
					UI.toggleWindow("Console")
				end,
			})
		else
			topbar.RemoveButton("Editor", "Developer Console")
		end
	end)
end)

return category
