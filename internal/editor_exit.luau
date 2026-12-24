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
		task.spawn(function()
			local ok, err = pcall(function()
				Sync.step()
				if not Project:SaveProject() then
					error("Could not save project")
				end
				Project:ExitEditor(true)
			end)
			if not ok then
				UI.toast("project-save", { type = "error", title = "Could not save project", message = tostring(err) })
			end
		end)
		return false
	end
	local blockOk, block = pcall(function()
		return Project:GetSaveBlock()
	end)
	local blocked = blockOk and type(block) == "string" and block ~= ""
	local _, _, controller = UI.prompt({
		title = "Exit Engine?",
		description = blocked and block .. " Any changes you made will be lost."
			or "The active project has unsaved changes.",
		modal = true,
		destroyOnClose = true,
		onClose = function(reason)
			prompt = nil
			if reason ~= "discard" and reason ~= "save" then
				pcall(function()
					Project:ResumeAutoSave()
				end)
			end
		end,
		buttons = {
			{ id = "cancel", text = "Cancel" },
			{
				id = "discard",
				text = "Exit without saving",
				role = "danger",
				callback = function()
					-- Queue the exit before tearing down project synchronization so
					-- a sync cleanup error cannot strand the editor in this prompt.
					local ok, requested = pcall(function()
						return Project:ExitEditor(true)
					end)
					if not ok or not requested then
						UI.toast("project-exit", {
							type = "error",
							title = "Could not exit editor",
							message = ok and "The engine rejected the exit request." or tostring(requested),
						})
						return false
					end
					local stopped, stopError = pcall(Sync.stop)
					if not stopped then
						warn("[editor-exit] project sync cleanup failed: " .. tostring(stopError))
					end
				end,
			},
			not blocked and { id = "save", text = "Save and exit", role = "primary", callback = saveAndExit } or nil,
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
