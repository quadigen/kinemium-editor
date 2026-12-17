local Preferences = require("@internal/preferences")
local UI = require("@internal/editor_ui")
local Sync = require("@internal/project_sync")
local Project = game:GetService("Project")
local Exit = {}
local prompt

local function editorIsActive()
	local home = game.CoreGui:FindFirstChild("Home")
	return UI.root().Enabled and (home == nil or not home.Enabled)
end

function Exit.confirm()
	if not editorIsActive() then
		Project:ExitEditor(true)
		return
	end
	if prompt then
		return
	end
	local function saveAndExit()
		if not editorIsActive() then
			return false
		end
		Sync.step()
		if not Project:SaveProject() then
			UI.toast("project-save", { type = "error", title = "Could not save project" })
			return false
		end
		Project:ExitEditor()
	end
	local _, _, controller = UI.prompt({
		title = "Exit Engine?",
		description = "The active project has unsaved changes.",
		modal = true,
		destroyOnClose = true,
		onClose = function()
			prompt = nil
		end,
		buttons = {
			{ id = "cancel", text = "Cancel" },
			{
				id = "discard",
				text = "Exit without saving",
				role = "danger",
				callback = function()
					Sync.stop()
					Project:ExitEditor(true)
				end,
			},
			{ id = "save", text = "Save and exit", role = "primary", callback = saveAndExit },
		},
	})
	prompt = controller
	controller:Open()
end

function Exit.request()
	if not editorIsActive() then
		Project:ExitEditor(true)
		return
	end
	if Preferences.get("confirmExit") and Project.HasUnsavedChanges and Project:HasUnsavedChanges() then
		Exit.confirm()
	else
		Project:ExitEditor()
	end
end

return Exit
