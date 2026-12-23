local UI = require("@internal/editor_ui")
local Sync = require("@internal/project_sync")
local Project = game:GetService("Project")
local TextService = game:GetService("TextService")

local Tools = {}
local available, backups = pcall(function()
	return Project.GetProjectBackups
end)
Tools.backupsAvailable = available and type(backups) == "function"

local function notify(kind, title, message)
	UI.toast("project-tools", { type = kind, title = title, message = message, duration = 5 })
end

function Tools.toggleSync()
	task.spawn(function()
		local callOK, changed = pcall(Sync.setPaused, not Sync.isPaused())
		if not callOK then
			notify("error", "Could not change source sync", tostring(changed))
			return
		end
		if changed then
			local paused = Sync.isPaused()
			notify(
				"success",
				paused and "Source sync paused" or "Source sync resumed",
				paused and "The editor and filesystem can be edited independently."
					or "The editor is syncing with the filesystem."
			)
		end
	end)
end

function Tools.toggleSyncDisabled()
	task.spawn(function()
		local disabled = not Sync.isDisabled()
		local callOK, changed = pcall(Sync.setDisabled, disabled)
		if not callOK then
			notify("error", "Could not change source sync", tostring(changed))
			return
		end
		if changed then
			notify(
				"success",
				disabled and "Source sync disabled" or "Source sync enabled",
				disabled and "Sync will not read or write source folders for this project, even after reopening it."
					or "Source sync is active again."
			)
		end
	end)
end

function Tools.syncNow()
	task.spawn(function()
		local callOK, ok, message = pcall(Sync.syncNow)
		if not callOK then
			notify("error", "Source sync failed", tostring(ok))
			return
		end
		notify(ok and "success" or "warning", ok and "Source sync completed" or "Source sync", message)
	end)
end

function Tools.migrateSync()
	task.spawn(function()
		local summaryOK, summary, isError = pcall(Sync.migrationSummary)
		if not summaryOK then
			notify("error", "Sync format", tostring(summary))
			return
		end
		if summary == nil then
			notify("info", "Sync format", "This project already uses the per-scene sync format.")
			return
		end
		if isError then
			notify("error", "Sync format", summary)
			return
		end
		UI.confirm(
			"Migrate sync format?",
			summary
				.. "\n\nFolders move into scenes/<scene>/<service>. The project keeps its single .kine file, and source sync is paused while folders move.",
			function()
				task.spawn(function()
					local callOK, ok, message, report = pcall(Sync.migrateToSceneFormat)
					if not callOK then
						notify("error", "Sync format migration", tostring(ok))
						return
					end
					notify(ok and "success" or "error", ok and "Sync format migrated" or "Sync format migration", message)
					if report and #report > 0 then
						UI.toast("project-tools", {
							type = "info",
							title = "Migration details",
							message = table.concat(report, "\n"),
							duration = 10,
						})
					end
				end)
			end,
			{ destructive = false }
		)
	end)
end

local manager

function Tools.mappings()
	if manager and manager.open then
		return
	end
	local state = Sync.status()
	if not state.active then
		notify("warning", "Source mappings", "Open a project first.")
		return
	end
	local tokens = UI.tokens
	local colors = tokens.color
	local inset = UI.metrics.panelInset
	local rowHeight = UI.metrics.inputHeight + tokens.space.md * 2
	local selected, pathInput, scroll, summary, controller
	local function destination(entry)
		return table.concat(entry.names, ".")
	end
	local function select(entry)
		selected = entry
		pathInput.Text = entry and entry.path or ""
		pathInput.TextEditable = entry ~= nil
		controller:SetButtonEnabled("apply", entry ~= nil)
		controller:SetButtonEnabled("remove", entry ~= nil)
	end
	local function refresh()
		local mappings, message = Sync.getMappings()
		local current = Sync.status()
		UI.forgetButtons(scroll)
		UI.clear(scroll)
		summary.Text = message
			or (
				(current.disabled and "Disabled" or current.paused and "Paused" or current.error and "Needs attention" or "Active")
				.. "  /  "
				.. #mappings
				.. " mappings  /  "
				.. current.conflicts
				.. " conflicts"
			)
		local records = {}
		local chosen
		for index, entry in ipairs(mappings) do
			local target = destination(entry)
			local row, label, record = UI.button(
				scroll,
				target,
				UDim2.fromOffset(0, (index - 1) * rowHeight),
				UDim2.new(1, -6, 0, rowHeight - tokens.space.xs),
				function()
					select(entry)
					for item, button in pairs(records) do
						UI.setButtonState(button, item == entry and "selected" or nil)
					end
				end,
				{ icon = "builtin://icons/Folder.svg", textSize = tokens.type.small }
			)
			label.TextTruncate = Enum.TextTruncate.AtEnd
			label.TextYAlignment = Enum.TextYAlignment.Top
			label.Position = UDim2.fromOffset(28, 3)
			label.Size = UDim2.new(1, -36, 0, tokens.type.small + 4)
			local source = UI.label(
				row,
				entry.path,
				UDim2.fromOffset(28, tokens.type.small + 7),
				UDim2.new(1, -36, 0, tokens.type.caption + 4),
				tokens.type.caption,
				colors.muted
			)
			source.TextTruncate = Enum.TextTruncate.AtEnd
			records[entry] = record
			if selected and target == destination(selected) then
				chosen = entry
			end
		end
		scroll.CanvasSize = UDim2.fromOffset(0, #mappings * rowHeight)
		select(chosen)
		if chosen then
			UI.setButtonState(records[chosen], "selected")
		end
	end
	local function apply(entry, value)
		if Sync.status().projectPath ~= state.projectPath then
			notify("warning", "Source mappings", "The active project changed.")
			return
		end
		task.spawn(function()
			local callOK, ok, message = pcall(Sync.editMapping, entry, value)
			if not callOK then
				notify("error", "Could not edit mapping", tostring(ok))
				return
			end
			notify(ok and "success" or "error", ok and "Mapping updated" or "Could not edit mapping", message)
			if ok then
				refresh()
			end
		end)
	end
	local _, _, created = UI.prompt({
		name = "SourceMappingManager",
		title = "Source Sync",
		description = "Manage directory mappings. Changes are saved to default.project.json.",
		size = UDim2.fromOffset(560, 440),
		destroyOnClose = true,
		buttonLayout = "horizontal",
		buttons = {
			{ id = "close", text = "Close", role = "secondary" },
			{
				id = "remove",
				text = "Remove",
				role = "danger",
				callback = function()
					local entry = selected
					if entry then
						UI.confirm(
							"Remove mapping?",
							destination(entry) .. " will stop syncing. Existing files and instances will be kept.",
							function()
								apply(entry, nil)
							end,
							{ destructive = false }
						)
					end
					return false
				end,
			},
			{
				id = "apply",
				text = "Apply",
				role = "primary",
				callback = function()
					local entry = selected
					local path = pathInput.Text:match("^%s*(.-)%s*$")
					if entry and path ~= "" and path ~= entry.path then
						UI.confirm(
							"Change source directory?",
							destination(entry)
								.. " will sync with "
								.. path
								.. ". Existing files remain on disk; unmapped scripts may be exported to the new directory.",
							function()
								apply(entry, path)
							end,
							{ destructive = false }
						)
					elseif path == "" then
						notify("warning", "Source directory", "Enter an existing project-relative folder.")
					end
					return false
				end,
			},
		},
		build = function(content, control)
			controller = control
			summary =
				UI.label(content, "", UDim2.fromOffset(0, 0), UDim2.new(1, -36, 0, 24), tokens.type.small, colors.muted)
			local reload = UI.iconButton(
				content,
				"builtin://global-icons/refresh.svg",
				UDim2.new(1, -28, 0, 0),
				UDim2.fromOffset(28, 24),
				refresh
			)
			UI.tooltip(reload, "Refresh mappings")
			scroll = UI.create("ScrollingFrame", {
				Position = UDim2.fromOffset(0, 32),
				Size = UDim2.new(1, 0, 1, -100),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				CanvasSize = UDim2.fromOffset(0, 0),
				ScrollBarThickness = 5,
				ClipsDescendants = true,
				Active = true,
			}, content)
			UI.label(
				content,
				"Source directory (relative to project)",
				UDim2.new(0, 0, 1, -62),
				UDim2.new(1, 0, 0, 20),
				tokens.type.caption,
				colors.muted
			)
			pathInput = UI.input(content, "Select a mapping", UDim2.new(0, 0, 1, -36), UDim2.new(1, 0, 0, 30))
			refresh()
		end,
		onClose = function()
			manager = nil
		end,
	})
	manager = created
end

local function sourcePane(parent, title, record, x)
	local text = record and record.source or "(deleted)"
	if text == "" then
		text = "(empty file)"
	end
	local heading = UI.label(parent, title, UDim2.new(x, 4, 0, 0), UDim2.new(0.5, -8, 0, 24), 13, UI.tokens.color.text)
	heading.TextXAlignment = Enum.TextXAlignment.Left
	local scroll = UI.create("ScrollingFrame", {
		Position = UDim2.new(x, 4, 0, 26),
		Size = UDim2.new(0.5, -8, 1, -60),
		CanvasSize = UDim2.fromOffset(0, 0),
		ScrollBarThickness = 6,
		BackgroundTransparency = 0.3,
		BorderSizePixel = 0,
	}, parent)
	local label = UI.label(scroll, text, UDim2.fromOffset(6, 4), UDim2.new(1, -20, 0, 0), 13, UI.tokens.color.text)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.TextWrapped = true
	label.RichText = false
	local function resize()
		local width = math.max(scroll.AbsoluteSize.X - 20, 1)
		local size = TextService:GetTextSize(text, label.TextSize, label.FontFace, Vector2.new(width, 1000000))
		label.Size = UDim2.new(1, -20, 0, size.Y + 8)
		scroll.CanvasSize = UDim2.fromOffset(0, size.Y + 16)
	end
	scroll:GetPropertyChangedSignal("AbsoluteSize"):Connect(resize)
	resize()
end

function Tools.conflicts(index, refresh)
	if refresh then
		task.spawn(function()
			local ok, err = pcall(Sync.step)
			if not ok then
				notify("error", "Source sync failed", tostring(err))
				return
			end
			Tools.conflicts(index, false)
		end)
		return
	end
	local conflicts = Sync.getConflicts()
	if #conflicts == 0 then
		notify("info", "Source sync", "There are no current conflicts.")
		return
	end
	index = math.clamp(index or 1, 1, #conflicts)
	local conflict = conflicts[index]
	local function resolve(choice)
		task.spawn(function()
			local callOK, ok, message = pcall(Sync.resolve, conflict, choice)
			if not callOK or not ok then
				notify("error", "Could not resolve conflict", tostring(callOK and message or ok))
			end
			task.defer(function()
				if #Sync.getConflicts() > 0 then
					Tools.conflicts(index)
				end
			end)
		end)
	end
	UI.prompt({
		name = "ProjectSyncConflicts",
		title = "Source conflict " .. index .. " of " .. #conflicts,
		description = conflict.mapping.id:match("^[^|]*") .. "/" .. conflict.key,
		size = UDim2.fromOffset(780, 480),
		destroyOnClose = true,
		buttons = {
			{ id = "close", text = "Close", role = "secondary" },
			{
				id = "disk",
				text = "Keep Filesystem",
				role = "secondary",
				callback = function()
					resolve("disk")
				end,
			},
			{
				id = "StudioThemeService",
				text = "Keep Editor",
				role = "primary",
				callback = function()
					resolve("StudioThemeService")
				end,
			},
		},
		build = function(content, controller)
			sourcePane(content, "StudioThemeService", conflict.object, 0)
			sourcePane(content, "Filesystem", conflict.file, 0.5)
			local function move(nextIndex)
				controller:Close()
				task.defer(Tools.conflicts, nextIndex)
			end
			if index > 1 then
				UI.button(content, "Previous", UDim2.new(0, 4, 1, -28), UDim2.fromOffset(90, 26), function()
					move(index - 1)
				end)
			end
			if index < #conflicts then
				UI.button(content, "Next", UDim2.new(1, -94, 1, -28), UDim2.fromOffset(90, 26), function()
					move(index + 1)
				end)
			end
		end,
	})
end

function Tools.backups()
	local backups = Project:GetProjectBackups()
	if #backups == 0 then
		notify("info", "Project backups", "A backup appears after a newer save replaces the current snapshot.")
		return
	end
	local selected
	UI.prompt({
		name = "ProjectBackups",
		title = "Restore Project Backup",
		description = "Select a snapshot. Restoring saves the current scene first and pauses source sync.",
		size = UDim2.fromOffset(560, 155 + #backups * 38),
		destroyOnClose = true,
		buttons = {
			{ id = "cancel", text = "Cancel", role = "secondary" },
			{
				id = "restore",
				text = "Restore",
				role = "primary",
				callback = function()
					if not selected then
						return false
					end
					local wasPaused = Sync.isPaused()
					if not Sync.setPaused(true) then
						return false
					end
					if not Project:RestoreProjectBackup(selected.Id) then
						Sync.setPaused(wasPaused)
						notify(
							"error",
							"Could not restore backup",
							"Check that the snapshot is readable and the project folder is writable."
						)
						return false
					end
					notify(
						"success",
						"Backup restored",
						"Source sync is paused. Resume it when you're ready to reconcile source changes."
					)
				end,
			},
		},
		build = function(content, controller)
			local records = {}
			for index, backup in ipairs(backups) do
				local date = backup.Timestamp and os.date("%Y-%m-%d %H:%M:%S", backup.Timestamp) or backup.Id
				local _, _, record = UI.button(
					content,
					date,
					UDim2.fromOffset(0, (index - 1) * 38),
					UDim2.new(1, 0, 0, 32),
					function()
						selected = backup
						for entry, state in pairs(records) do
							UI.setButtonState(state, entry == selected and "selected" or nil)
						end
						controller:SetButtonEnabled("restore", true)
					end
				)
				records[backup] = record
			end
			controller:SetButtonEnabled("restore", false)
		end,
	})
end

return Tools
