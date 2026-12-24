if (IsServer or IsClient) or IsPlaytest then
	return nil
end
local UI = require("@internal/editor_ui")
local Explorer = require("@internal/explorer")
local Sync = require("@internal/project_sync")
local Playtest = require("@internal/playtest")
local exporter = require("@internal/exporter")

local Project = game.Project
local Filesystem = require("@internal/filesystem_async")
local Dialog = game.DialogService
local UserInputService = game:GetService("UserInputService")
local tokens = UI.tokens

local DEFAULT_ICON = "builtin://icons/Folder.svg"

local Preferences = require("@internal/preferences")
local DELETE_METHODS = { "DeleteProject", "RemoveProject" }
local UPDATE_METHODS = { "UpdateProject", "EditProject", "SetProjectProperties" }

local QUALITY_ITEMS = {
	{ value = "Low", text = "Low" },
	{ value = "Medium", text = "Medium" },
	{ value = "High", text = "High" },
	{ value = "Ultra", text = "Ultra" },
}

local DIMENSION_ITEMS = {
	{ value = "2D", text = "2D" },
	{ value = "3D", text = "3D" },
}

local DIMENSION_NUMBERS = { ["2D"] = 2, ["3D"] = 1 }

local DEFAULT_QUALITY = "Medium"
local DEFAULT_DIMENSION = "3D"
local DEFAULT_GIT = true

local CHEVRON_ICON = "builtin://icons/ArrowDown.svg"

local QUALITY_PRESETS = {
	Low = Enum.QualityPreset.Low,
	Medium = Enum.QualityPreset.Medium,
	High = Enum.QualityPreset.High,
	Ultra = Enum.QualityPreset.Ultra,
}

local function applyQuality(quality)
	local preset = QUALITY_PRESETS[quality]
	if preset then
		game:GetService("Lighting").QualityPreset = preset
	end
end

local function callProject(methodNames, ...)
	for _, methodName in ipairs(methodNames) do
		local found, method = pcall(function()
			return Project[methodName]
		end)

		if found and type(method) == "function" then
			local ok, result = pcall(method, Project, ...)

			if not ok then
				return false, tostring(result)
			end

			if result == false then
				return false, "The operation was rejected."
			end

			return true
		end
	end

	return false, "Project:" .. methodNames[1] .. " is not available in this build."
end

return function(page, windowControls, gui)
	local BUTTON_SIZE = 28
	local GAP = 6
	local CARD_HEIGHT = 90
	local LIST_PADDING = 10
	local DOUBLE_CLICK = 0.35
	local ACTION_PLAY_WIDTH = 138
	local ACTION_BUILD_WIDTH = 90
	local ACTION_GAP = 6
	local ACTION_RIGHT = 14
	local ACTION_TOP = 12
	local ACTION_HEIGHT = UI.metrics.buttonHeight + 4
	local ACTIONS_WIDTH = ACTION_PLAY_WIDTH + ACTION_BUILD_WIDTH + ACTION_GAP + ACTION_RIGHT

	local projectsPage = windowControls.pages.Projects

	local function notify(kind, title, message, details, detailsTitle)
		UI.toast("projects", {
			type = kind,
			title = title,
			message = message,
			details = details,
			detailsTitle = detailsTitle,
			backgroundTransparency = 0.4,
			blur = true,
			duration = 5,
		})
	end

	local refreshList

	local function showProject(project)
		Preferences.set("lastProject", project.Path)
		Preferences.set("sessionProject", project.Path)
		task.spawn(function()
			local ok, err = pcall(Sync.start, project, true)
			if not ok then
				notify("error", "Project source sync failed", tostring(err))
			end
		end)
		exporter.UseEditorOverlay()
		Explorer.filesController.Refresh()
		if UI.isAlive(gui) then
			gui.Enabled = false
		end
		UI.root().Enabled = true
		UI.widgetOverlay().Enabled = true
		UI.RootOverlay().Enabled = true
		UI.tooltipRoot().Enabled = true
		if shared.ScriptLayer and UI.isAlive(shared.ScriptLayer) then
			shared.ScriptLayer.Enabled = true
		end
		task.defer(function()
			local ok, extensions = pcall(require, "@internal/native_extensions")
			if ok and extensions then
				extensions.check()
			end
		end)
	end

	local function showProjects()
		windowControls.selectTab("Projects")
		if refreshList then
			refreshList()
		end
		if UI.isAlive(gui) then
			gui.Enabled = true
		end
		UI.root().Enabled = false
		UI.widgetOverlay().Enabled = false
		UI.RootOverlay().Enabled = false
		UI.tooltipRoot().Enabled = false
		if shared.ScriptLayer and UI.isAlive(shared.ScriptLayer) then
			shared.ScriptLayer.Enabled = false
		end
	end

	local function openProject(project, withoutExtensions)
		if IsWeb then
			local opened = Project:SetActiveProject(project.Path)
			if opened then
				showProject(project)
			else
				notify("error", "Could not open project", project.Path)
			end
			return
		end

		-- Android runs inside one Activity, so load the project in-place instead
		-- of asking the native desktop launcher to spawn another engine process.
		if UserInputService.TouchEnabled then
			local active = Project:GetActiveProject()
			if active and active.Path ~= project.Path then
				local dirtyOk, dirty = pcall(function()
					return Project:HasUnsavedChanges()
				end)
				if not dirtyOk then
					notify("error", "Could not check unsaved changes", tostring(dirty))
					return
				end
				if dirty then
					notify("warning", "Unsaved changes", "Save the current project before switching projects.")
					return
				end
			end

			local ok, opened = pcall(function()
				return Project:OpenProject(project.Path)
			end)
			if not ok or not opened then
				notify(
					"error",
					"Could not open project",
					ok and "The engine could not load this project." or tostring(opened)
				)
				return
			end
			showProject(project)
			return
		end

		local opened = Project:OpenProjectWindow(project.Path, withoutExtensions == true)
		notify(nil, "Opening project", project.Path)

		if not opened then
			print(opened, project)
			notify("error", "Could not open project", project.Path)
		end
	end

	local function prepareProjectAction(project, onReady)
		task.spawn(function()
			local ok, readyOrError = pcall(function()
				if type(project.Path) ~= "string" or project.Path == "" then
					error("This project has no folder path.")
				end

				local active = Project:GetActiveProject()
				if not active or active.Path ~= project.Path then
					if active and Project:HasUnsavedChanges() then
						error("Save the current project before switching projects.")
					end
					local opened = Project:OpenProject(project.Path)
					if not opened then
						error("Could not load " .. project.Path)
					end
				end

				-- Sync can wait for filesystem workers, so it runs on this task.
				if Sync.available and not Sync.start(project) then
					error("Resolve source conflicts before playtesting or building.")
				end
				return true
			end)

			if not ok or not readyOrError then
				notify("error", "Project action unavailable", tostring(readyOrError))
				return
			end
			if onReady then
				local actionOK, actionError = pcall(onReady)
				if not actionOK then
					notify("error", "Project action failed", tostring(actionError))
				end
			end
		end)
	end

	local function validateName(name)
		if name == "" then
			return "Please enter a project name."
		end

		if name == "." or name == ".." then
			return 'The project name cannot be "." or "..".'
		end

		if string.find(name, '[/\\:%*%?"<>|]') then
			return 'The project name cannot contain / \\ : * ? " < > or |.'
		end

		if not string.find(name, "[^ \t]") then
			return "The project name cannot be only spaces."
		end

		local last = string.sub(name, -1)

		if last == " " or last == "." then
			return "The project name cannot end with a space or a dot."
		end

		return nil
	end

	local function validate(props)
		local nameError = validateName(props.Name)

		if nameError then
			return nameError
		end

		if props.FolderPath == "" then
			return "Please choose a folder path."
		end

		return nil
	end

	local function buildProjectPrompt(config)
		local _, _, controller = UI.prompt({
			name = config.name,

			title = config.title,
			description = config.description,

			size = UDim2.fromOffset(480, config.showGameOptions and 520 or 410),

			modal = true,
			dim = true,
			dimTransparency = 0.5,
			renderOnTop = true,
			blur = 12,

			glass = true,
			transparency = 0.5,
			glassBlur = 18,

			draggable = false,
			closable = false,
			closeOnBackdrop = false,

			shadow = true,

			buttonAlignment = "right",

			buttons = {
				{
					id = "cancel",
					text = "Cancel",
					role = "secondary",
					callback = function()
						UI.closeDropdown(true)
					end,
				},

				{
					id = "submit",
					text = config.submitText,
					role = "primary",

					callback = function(controller)
						UI.closeDropdown(true)

						controller:SetBusy(true, "submit", config.busyText)

						local props = controller:GetProjectProperties()

						local ok, result = false, validate(props)

						if not result then
							ok, result = config.onSubmit(props, controller)
						end

						controller:SetBusy(false, "submit")

						if not ok then
							notify("error", config.failTitle, result or "Unknown error")

							return false
						end
					end,
				},
			},

			build = function(content, controller)
				local LABEL_HEIGHT = 18
				local INPUT_HEIGHT = 28
				local FIELD_GAP = 12
				local BROWSE_BUTTON_SIZE = 28
				local BROWSE_GAP = 6
				local COLUMN_GAP = 12

				local y = 0

				local function addLabel(text)
					local label = UI.label(
						content,
						text,
						UDim2.fromOffset(0, y),
						UDim2.new(1, 0, 0, LABEL_HEIGHT),
						12,
						UI.tokens.color.subtext
					)

					label.TextXAlignment = Enum.TextXAlignment.Left

					y += LABEL_HEIGHT + 4

					return label
				end

				local function addField(labelText, placeholder, defaultValue, maxLength)
					addLabel(labelText)

					local input =
						UI.input(content, placeholder, UDim2.fromOffset(0, y), UDim2.new(1, 0, 0, INPUT_HEIGHT), {
							text = defaultValue or "",
							maxLength = maxLength or -1,
							selectAllOnFocus = true,
							focusColor = UI.tokens.color.accent,
						})

					y += INPUT_HEIGHT + FIELD_GAP

					return input
				end

				local nameInput = addField("Project Name", "My Project", "New Project", 64)

				local descriptionInput = addField("Description", "A short description of your project", "", 256)

				local iconInput = addField("Icon", DEFAULT_ICON, DEFAULT_ICON, 512)

				addLabel("Folder Path")

				local folderRow = UI.frame(
					content,
					UDim2.fromOffset(0, y),
					UDim2.new(1, 0, 0, INPUT_HEIGHT),
					UI.tokens.color.panel,
					0
				)

				folderRow.BackgroundTransparency = 1

				local folderInput = UI.input(
					folderRow,
					"Choose a project folder…",
					UDim2.fromOffset(0, 0),
					UDim2.new(1, -(BROWSE_BUTTON_SIZE + BROWSE_GAP), 0, INPUT_HEIGHT),
					{
						text = "",
						maxLength = 1024,
						selectAllOnFocus = true,
						focusColor = UI.tokens.color.accent,
						textEditable = not config.lockFolder,
					}
				)

				local folderButton = UI.iconButton(
					folderRow,
					"builtin://global-icons/folder.svg",
					UDim2.new(1, -BROWSE_BUTTON_SIZE, 0, 0),
					UDim2.fromOffset(BROWSE_BUTTON_SIZE, BROWSE_BUTTON_SIZE),
					function()
						local path = Dialog:PickFolder(folderInput.Text)
						if path then
							folderInput.Text = string.gsub(path, [[\]], "/")
						end
					end,
					{
						iconSize = 16,
						bgTransparency = 0,
						enabled = not config.lockFolder,
					}
				)
				UI.tooltip(folderButton, "Choose a project folder", { placement = "below" })

				if config.lockFolder then
					folderButton.Visible = false
					folderInput.Size = UDim2.new(1, 0, 0, INPUT_HEIGHT)
					folderInput.TextColor3 = UI.tokens.color.muted
				end

				y += INPUT_HEIGHT + FIELD_GAP

				local quality = DEFAULT_QUALITY
				local dimension = DEFAULT_DIMENSION
				local git = DEFAULT_GIT

				local qualityDropdown, dimensionDropdown
				local setGit

				if config.showGameOptions then
					local function transparentFrame(parent, position, size)
						local frame = UI.frame(parent, position, size, UI.tokens.color.panel, 0)
						frame.BackgroundTransparency = 1
						return frame
					end

					local function addDropdownColumn(parent, position, size, labelText, items, defaultValue, onChange)
						local column = transparentFrame(parent, position, size)

						local label = UI.label(
							column,
							labelText,
							UDim2.fromOffset(0, 0),
							UDim2.new(1, 0, 0, LABEL_HEIGHT),
							12,
							UI.tokens.color.subtext
						)

						label.TextXAlignment = Enum.TextXAlignment.Left

						local _, _, dropdownController = UI.dropdown(
							column,
							defaultValue,
							UDim2.fromOffset(0, LABEL_HEIGHT + 4),
							UDim2.new(1, 0, 0, INPUT_HEIGHT),
							CHEVRON_ICON,
							{
								items = items,
								menuWidth = 190,
								onChanged = onChange,
							}
						)

						return dropdownController
					end

					local dropdownRowHeight = LABEL_HEIGHT + 4 + INPUT_HEIGHT

					local dropdownRow =
						transparentFrame(content, UDim2.fromOffset(0, y), UDim2.new(1, 0, 0, dropdownRowHeight))

					qualityDropdown = addDropdownColumn(
						dropdownRow,
						UDim2.fromOffset(0, 0),
						UDim2.new(0.5, -(COLUMN_GAP / 2), 1, 0),
						"Game Quality",
						QUALITY_ITEMS,
						DEFAULT_QUALITY,
						function(value)
							quality = value
						end
					)

					dimensionDropdown = addDropdownColumn(
						dropdownRow,
						UDim2.new(0.5, COLUMN_GAP / 2, 0, 0),
						UDim2.new(0.5, -(COLUMN_GAP / 2), 1, 0),
						"Dimension",
						DIMENSION_ITEMS,
						DEFAULT_DIMENSION,
						function(value)
							dimension = value
						end
					)

					y += dropdownRowHeight + FIELD_GAP

					-- Git switch (built from a button + knob, no native switch was available)
					local SWITCH_WIDTH, SWITCH_HEIGHT, KNOB_SIZE, KNOB_PAD = 40, 22, 18, 2
					local SWITCH_ROW_HEIGHT = 34

					local switchRow =
						transparentFrame(content, UDim2.fromOffset(0, y), UDim2.new(1, 0, 0, SWITCH_ROW_HEIGHT))

					local switchTitle = UI.label(
						switchRow,
						"Git Support",
						UDim2.fromOffset(0, 0),
						UDim2.new(1, -(SWITCH_WIDTH + 12), 0, 16),
						UI.tokens.type.small,
						UI.tokens.color.text
					)

					switchTitle.TextXAlignment = Enum.TextXAlignment.Left

					local switchHint = UI.label(
						switchRow,
						"Initialize a git repository for this project",
						UDim2.fromOffset(0, 17),
						UDim2.new(1, -(SWITCH_WIDTH + 12), 0, 16),
						11,
						UI.tokens.color.muted
					)

					switchHint.TextXAlignment = Enum.TextXAlignment.Left

					local track, _, trackRecord
					local knob

					local function renderSwitch()
						local trackColor = git and UI.tokens.color.accent or UI.tokens.color.input

						if trackRecord then
							trackRecord.color = trackColor
							trackRecord.defaultColor = trackColor
							trackRecord.hoverColor = trackColor
							trackRecord.defaultHoverColor = trackColor
							trackRecord.pressedColor = trackColor
						end

						track.BackgroundColor3 = trackColor

						knob.Position = git and UDim2.fromOffset(SWITCH_WIDTH - KNOB_SIZE - KNOB_PAD, KNOB_PAD)
							or UDim2.fromOffset(KNOB_PAD, KNOB_PAD)
					end

					setGit = function(value)
						git = value == true
						renderSwitch()
					end

					track, _, trackRecord = UI.button(
						switchRow,
						"",
						UDim2.new(1, -SWITCH_WIDTH, 0, (SWITCH_ROW_HEIGHT - SWITCH_HEIGHT) / 2),
						UDim2.fromOffset(SWITCH_WIDTH, SWITCH_HEIGHT),
						function()
							setGit(not git)
						end,
						{
							color = UI.tokens.color.input,
							hoverColor = UI.tokens.color.input,
							pressedColor = UI.tokens.color.input,
							radius = SWITCH_HEIGHT / 2,
							border = true,
							borderColor = UI.tokens.color.border,
						}
					)

					knob = UI.frame(
						track,
						UDim2.fromOffset(KNOB_PAD, KNOB_PAD),
						UDim2.fromOffset(KNOB_SIZE, KNOB_SIZE),
						Color3.new(1, 1, 1),
						KNOB_SIZE / 2
					)

					knob.Name = "Knob"
					knob.Active = false

					renderSwitch()

					y += SWITCH_ROW_HEIGHT + FIELD_GAP
				end

				controller.fields = {
					name = nameInput,
					description = descriptionInput,
					icon = iconInput,
					folderPath = folderInput,
					qualityDropdown = qualityDropdown,
					dimensionDropdown = dimensionDropdown,
				}

				controller.folderButton = folderButton

				function controller:SetFolderPath(path)
					folderInput.Text = path or ""
				end

				function controller:GetFolderPath()
					return folderInput.Text
				end

				function controller:GetProjectProperties()
					return {
						Name = nameInput.Text,
						Description = descriptionInput.Text,
						Icon = iconInput.Text,
						FolderPath = folderInput.Text,
						Quality = quality,
						Dimension = dimension,
						Git = git,
					}
				end

				function controller:SetProjectProperties(props)
					props = props or {}

					nameInput.Text = props.Name or "New Project"
					descriptionInput.Text = props.Description or ""
					iconInput.Text = props.Icon or DEFAULT_ICON
					folderInput.Text = props.FolderPath or ""

					quality = props.Quality or DEFAULT_QUALITY
					dimension = props.Dimension or DEFAULT_DIMENSION

					if props.Git == nil then
						git = DEFAULT_GIT
					else
						git = props.Git == true
					end

					if qualityDropdown then
						qualityDropdown:SetValue(quality, true)
					end

					if dimensionDropdown then
						dimensionDropdown:SetValue(dimension, true)
					end

					if setGit then
						setGit(git)
					end
				end
			end,
		})

		controller:Close()

		return controller
	end

	local createController = buildProjectPrompt({
		name = "CreateProject",
		title = "Create Project",
		description = "Configure your new Kinemium project.",
		submitText = "Create",
		busyText = "Creating…",
		failTitle = "Could not create project",
		showGameOptions = true,

		onSubmit = function(props)
			local success, reason = Project:CreateProject(
				props.Name,
				props.FolderPath,
				props.Description,
				props.Icon,
				props.Git,
				DIMENSION_NUMBERS[props.Dimension] or DIMENSION_NUMBERS[DEFAULT_DIMENSION]
			)

			if not success then
				return false, reason or "The project could not be created."
			end

			local created = Project:GetActiveProject()

			applyQuality(props.Quality)

			showProject(created)
			refreshList()

			notify(
				"success",
				"Successfully created project!",
				`Successfully created project {props.Name}.`,
				`Description: {props.Description}\nIcon: {props.Icon}\nPath: {props.FolderPath}\nDimension: {props.Dimension}\nQuality: {props.Quality}\nGit: {props.Git and "Enabled" or "Disabled"}`,
				"Project details"
			)

			return true
		end,
	})

	local editTarget = nil

	local editController = buildProjectPrompt({
		name = "EditProject",
		title = "Edit Project",
		description = "Change the details of this project.",
		submitText = "Save",
		busyText = "Saving…",
		failTitle = "Could not save project",
		lockFolder = true,

		onSubmit = function(props)
			if not editTarget then
				return false, "No project selected."
			end

			local ok, err = callProject(UPDATE_METHODS, editTarget.Path, props.Name, props.Description, props.Icon)

			if not ok then
				return false, err
			end

			refreshList()

			notify("success", "Project updated", `Saved changes to {props.Name}.`)

			return true
		end,
	})

	local deleteTargets = nil
	local deleteProjects

	local _, _, deleteController = UI.prompt({
		name = "DeleteProject",

		title = "Remove Project",
		description = "This action cannot be undone.",

		size = UDim2.fromOffset(420, 210),

		modal = true,
		dim = true,
		dimTransparency = 0.5,
		renderOnTop = true,
		blur = 12,

		glass = true,
		transparency = 0.5,
		glassBlur = 18,

		draggable = false,
		closable = false,
		closeOnBackdrop = false,

		shadow = true,

		buttonAlignment = "right",

		buttons = {
			{
				id = "cancel",
				text = "Cancel",
				role = "secondary",
				callback = function()
					deleteTargets = nil
				end,
			},

			{
				id = "remove",
				text = "Remove",
				role = "danger",

				callback = function(controller)
					if not deleteTargets or #deleteTargets == 0 then
						return
					end

					local targets = deleteTargets
					deleteTargets = nil
					deleteProjects(targets)
				end,
			},
		},

		build = function(content, controller)
			local message = UI.label(
				content,
				"",
				UDim2.fromOffset(0, 0),
				UDim2.new(1, 0, 1, 0),
				UI.tokens.type.body,
				UI.tokens.color.text
			)

			message.TextWrapped = true
			message.TextXAlignment = Enum.TextXAlignment.Left
			message.TextYAlignment = Enum.TextYAlignment.Top

			controller.message = message
		end,
	})

	deleteController:Close()

	local bannerFrame = UI.frame(
		projectsPage,
		UDim2.new(0, tokens.space.lg, 0, tokens.space.lg),
		UDim2.new(1, -(tokens.space.lg * 2), 0, 140),
		Color3.new(0, 0, 0),
		15
	)

	bannerFrame.ClipsDescendants = true
	bannerFrame.Parent = projectsPage

	local banner =
		UI.image(bannerFrame, "builtin://global-icons/banner.png", UDim2.new(0, 0, 0, 0), UDim2.new(1, 0, 1, 0))
	banner.Parent = bannerFrame

	local filter = Instance.new("BlurImageFilter")
	filter.BlurRadius = UDim.new(0, 30)
	filter.Parent = banner

	local shadow = Instance.new("UIShadow")
	shadow.Parent = bannerFrame

	local logo = UI.image(
		bannerFrame,
		"builtin://global-icons/KinemiumFull.png",
		UDim2.new(0.01, 0, 0.5, 0),
		UDim2.new(0, 400, 0, 140)
	)

	logo.AnchorPoint = Vector2.new(0, 0.5)
	logo.ZIndex = 10

	local PROJECTS_Y = 140 + tokens.space.lg * 2

	local projectsList = UI.frame(
		projectsPage,
		UDim2.new(0, tokens.space.lg, 0, PROJECTS_Y),
		UDim2.new(1, -(tokens.space.lg * 2), 1, -(PROJECTS_Y + tokens.space.lg)),
		tokens.color.surfaceAlt,
		15
	)

	projectsList.ClipsDescendants = true
	projectsList.Parent = projectsPage

	local list = Instance.new("UIListLayout")
	list.FillDirection = Enum.FillDirection.Vertical
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.VerticalAlignment = Enum.VerticalAlignment.Top
	list.Padding = UDim.new(0, 6)
	list.SortOrder = Enum.SortOrder.LayoutOrder

	local cards = UI.create("ScrollingFrame", {
		Name = "ProjectCards",
		Position = UDim2.fromOffset(LIST_PADDING, LIST_PADDING + BUTTON_SIZE + GAP),
		Size = UDim2.new(1, -LIST_PADDING * 2, 1, -(LIST_PADDING * 2 + BUTTON_SIZE + GAP)),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.fromOffset(0, 0),
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = tokens.color.subtext,
		ClipsDescendants = true,
	}, projectsList)
	list.Parent = cards

	local controls = UI.frame(
		projectsList,
		UDim2.fromOffset(LIST_PADDING, LIST_PADDING),
		UDim2.new(1, -LIST_PADDING * 2, 0, BUTTON_SIZE),
		tokens.color.surfaceAlt,
		0
	)

	controls.BackgroundTransparency = 1
	controls.LayoutOrder = 0
	controls.Parent = projectsList

	local selectedPaths = {}
	local cardEntries = {}
	local emptyState

	local deleteButton, deleteRecord, deleteIcon
	local editButton, editRecord, editIcon
	local openButton, openRecord, openIcon

	local function ctrlHeld()
		return UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
			or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
	end

	local function isSelected(project)
		return project ~= nil and project.Path ~= nil and selectedPaths[project.Path] ~= nil
	end

	local function selectedList()
		local selected = {}
		for _, entry in ipairs(cardEntries) do
			if isSelected(entry.project) then
				table.insert(selected, entry.project)
			end
		end
		return selected
	end

	local function setSingleSelection(project)
		table.clear(selectedPaths)
		if project and project.Path then
			selectedPaths[project.Path] = project
		end
	end

	local function toggleSelection(project)
		if not project or not project.Path then
			return
		end
		if selectedPaths[project.Path] then
			selectedPaths[project.Path] = nil
		else
			selectedPaths[project.Path] = project
		end
	end

	local function updateControls()
		local count = #selectedList()
		local canDelete = count > 0
		local single = count == 1

		deleteRecord.enabled = canDelete
		deleteButton.Active = canDelete
		deleteIcon.ImageTransparency = canDelete and 0 or 0.6

		editRecord.enabled = single
		editButton.Active = single
		editIcon.ImageTransparency = single and 0 or 0.6

		openRecord.enabled = single
		openButton.Active = single
		openIcon.ImageTransparency = single and 0 or 0.6
	end

	deleteProjects = function(targets)
		local removedCount = 0
		local lastRemoved = nil
		local firstError = nil

		for _, target in ipairs(targets) do
			local ok, err = Project:DeleteProject(target.Path)
			if ok then
				removedCount += 1
				lastRemoved = target
			elseif not firstError then
				firstError = err or "Unknown error"
			end
		end

		refreshList()

		if firstError then
			notify(
				"error",
				removedCount > 0 and "Some projects could not be removed" or "Could not remove project",
				firstError
			)
		end

		if removedCount == 1 and lastRemoved then
			notify("success", "Project removed", `Removed {lastRemoved.Name or "project"}.`)
		elseif removedCount > 1 then
			notify("success", "Projects removed", `Removed {removedCount} projects.`)
		end
	end

	local function formatDeleteMessage(targets)
		if #targets == 1 then
			local target = targets[1]
			return `Remove "{target.Name or "Untitled Project"}" from your projects?\n\n{target.Path or ""}`
		end
		local names = {}
		local limit = math.min(#targets, 4)
		for index = 1, limit do
			table.insert(names, `• {targets[index].Name or "Untitled Project"}`)
		end
		if #targets > limit then
			table.insert(names, `…and {#targets - limit} more`)
		end
		return `Remove {#targets} selected projects from your projects?\n\n{table.concat(names, "\n")}`
	end

	deleteButton, deleteRecord, deleteIcon = UI.iconButton(
		controls,
		"builtin://global-icons/x.svg",
		UDim2.new(1, -BUTTON_SIZE, 0, 0),
		UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
		function()
			local targets = selectedList()
			if #targets == 0 then
				return
			end

			if not Preferences.get("confirmDelete") then
				deleteProjects(targets)
				return
			end
			deleteTargets = targets

			deleteController.message.Text = formatDeleteMessage(targets)

			deleteController:Open()
		end,
		{
			bgTransparency = 0,
		}
	)
	UI.tooltip(deleteButton, "Remove selected projects (Ctrl+Click to multi-select)", { placement = "below" })

	editButton, editRecord, editIcon = UI.iconButton(
		controls,
		"builtin://global-icons/pencil.svg",
		UDim2.new(1, -(BUTTON_SIZE * 2 + GAP), 0, 0),
		UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
		function()
			local selected = selectedList()
			if #selected ~= 1 then
				return
			end
			local target = selected[1]

			editTarget = target

			editController:SetProjectProperties({
				Name = target.Name,
				Description = target.Description,
				Icon = target.Icon,
				FolderPath = target.Path,
			})

			editController:Open()
		end,
		{
			bgTransparency = 0,
		}
	)
	UI.tooltip(editButton, "Edit the selected project", { placement = "below" })

	openButton, openRecord, openIcon = UI.iconButton(
		controls,
		"builtin://global-icons/folder.svg",
		UDim2.new(1, -(BUTTON_SIZE * 3 + GAP * 2), 0, 0),
		UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
		function()
			local selected = selectedList()
			if #selected == 1 then
				openProject(selected[1])
			end
		end,
		{
			bgTransparency = 0,
		}
	)
	UI.tooltip(openButton, "Open the selected project", { placement = "below" })

	local function nextProjectName()
		local taken = {}

		for _, project in Project:GetProjects() or {} do
			if project.Name then
				taken[string.lower(project.Name)] = true
			end
		end

		local name = "New Project"
		local index = 2

		while taken[string.lower(name)] do
			name = `New Project {index}`
			index += 1
		end

		return name
	end

	local function openCreateProject()
		createController:SetProjectProperties({ Name = nextProjectName() })
		createController:Open()
	end

	local newProject = UI.iconButton(
		controls,
		"builtin://global-icons/plus.svg",
		UDim2.new(1, -(BUTTON_SIZE * 4 + GAP * 3), 0, 0),
		UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
		openCreateProject,
		{
			bgTransparency = 0,
		}
	)
	UI.tooltip(newProject, "Create a new project", { placement = "below" })

	local function importProject()
		local path = Dialog:PickFolder()
		if not path or path == "" then
			return
		end
		task.spawn(function()
			local ok, manifest = pcall(function()
				local source = Filesystem:ReadFile(path .. "/default.project.json")
				if type(source) == "string" then
					return game.HttpService:JSONDecode(source)
				end
				for _, entry in ipairs(Filesystem:GetProjectEntries(path .. "/scenes")) do
					if entry.Type == "Directory" then
						local sceneSource = Filesystem:ReadFile(path .. "/scenes/" .. entry.Name .. "/default.project.json")
						if type(sceneSource) == "string" then
							local manifest = game.HttpService:JSONDecode(sceneSource)
						pcall(function()
							Filesystem:WriteFileAtomic(
								path .. "/default.project.json",
								game.HttpService:JSONEncode({
									name = manifest.name,
									tree = { ["$className"] = "DataModel" },
								})
							)
						end)
						return manifest
						end
					end
				end
				return nil
			end)
			if not ok or type(manifest) ~= "table" or type(manifest.name) ~= "string" or
			   type(manifest.tree) ~= "table" or not Project:RegisterProject(path, manifest.name) then
				notify(
					"error",
					"Could not add project",
					"Choose an unregistered folder containing a default.project.json or scenes folder."
				)
				return
			end
			refreshList()
			notify("success", "Project added", manifest.name)
		end)
	end

	if Sync.available then
		local importProjectButton = UI.iconButton(
			controls,
			"builtin://global-icons/folder.svg",
			UDim2.new(1, -(BUTTON_SIZE * 5 + GAP * 4), 0, 0),
			UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
			importProject,
			{ bgTransparency = 0 }
		)
		UI.tooltip(importProjectButton, "Import an existing project folder", { placement = "below" })
	end

	local search = UI.input(
		controls,
		"Search projects…",
		UDim2.new(0, 0, 0, 0),
		UDim2.new(1, -((BUTTON_SIZE + GAP) * (Sync.available and 5 or 4)), 0, BUTTON_SIZE),
		{
			text = "",
			maxLength = 64,
			selectAllOnFocus = true,
			focusColor = tokens.color.accent,
		}
	)

	local function applySelection()
		for _, entry in ipairs(cardEntries) do
			local selected = isSelected(entry.project)

			UI.setButtonState(entry.record, selected and "selected" or nil)
			entry.shadow.Enabled = selected
		end

		updateControls()
	end

	local menuTarget
	local menuPoint = Vector2.new(0, 0)
	local projectMenu
	if not IsWeb and not UserInputService.TouchEnabled then
		projectMenu = UI.menu({
			items = {
				{ value = "open", label = "Open" },
				{ value = "safe", label = "Open Without Native Extensions" },
			},
			menuWidth = 236,
			itemHeight = UI.metrics.inputHeight,
			showSearch = false,
			menuPosition = function()
				return UDim2.fromOffset(menuPoint.X, menuPoint.Y)
			end,
			onChanged = function(action)
				if menuTarget then
					openProject(menuTarget, action == "safe")
				end
			end,
		})
	end

	local function addCard(project, order)
		local lastClick = 0

		local card, _, record
		card, _, record = UI.button(cards, "", UDim2.fromOffset(0, 0), UDim2.new(1, -8, 0, CARD_HEIGHT), function()
			if ctrlHeld() then
				lastClick = 0
				toggleSelection(project)
				applySelection()
				return
			end

			local now = os.clock()

			if now - lastClick < DOUBLE_CLICK then
				lastClick = 0
				openProject(project)
				return
			end

			lastClick = now

			setSingleSelection(project)
			applySelection()
		end, {
			color = tokens.color.surface,
			radius = 15,
			hoverColor = tokens.color.surface,
			pressedColor = tokens.color.surface,
			activationCooldown = 0,
		})
		card.Parent = cards
		card.LayoutOrder = order
		card.InputBegan:Connect(function(input)
			if projectMenu and input.UserInputType == Enum.UserInputType.MouseButton2 then
				setSingleSelection(project)
				applySelection()
				menuTarget = project
				menuPoint = input.Position
				projectMenu:Open()
			end
		end)

		local iconFrame = UI.frame(card, UDim2.new(0, 8, 0.5, 0), UDim2.fromOffset(74, 74), tokens.color.surfaceAlt, 8)

		iconFrame.AnchorPoint = Vector2.new(0, 0.5)
		iconFrame.ClipsDescendants = true
		iconFrame.Parent = card

		local iconCorner = Instance.new("UISquircle")
		iconCorner.Radius = UDim.new(0, 8)
		iconCorner.Parent = iconFrame

		local icon = UI.image(iconFrame, project.Icon, UDim2.new(0, 0, 0, 0), UDim2.new(1, 0, 1, 0))

		icon.Parent = iconFrame

		local title = UI.label(
			card,
			project.Name or "Untitled Project",
			UDim2.new(0, 94, 0, 18),
			UDim2.new(1, -(94 + ACTIONS_WIDTH + 8), 0, 24),
			tokens.type.title,
			tokens.color.text
		)
		title.Name = "Title"
		title.TextXAlignment = Enum.TextXAlignment.Left
		title.TextYAlignment = Enum.TextYAlignment.Center

		local description = UI.label(
			card,
			Preferences.get("debugLabels") and project.Path or project.Description or "Kinemium project",
			UDim2.new(0, 94, 0, 44),
			UDim2.new(1, -110, 0, 28),
			tokens.type.body,
			tokens.color.subtext
		)
		description.Name = "Description"
		description.TextWrapped = true
		description.TextXAlignment = Enum.TextXAlignment.Left
		description.TextYAlignment = Enum.TextYAlignment.Top

		local _, _, playDropdown = UI.dropdown(
			card,
			"Playtest",
			UDim2.new(1, -(ACTION_RIGHT + ACTION_BUILD_WIDTH + ACTION_GAP + ACTION_PLAY_WIDTH), 0, ACTION_TOP),
			UDim2.fromOffset(ACTION_PLAY_WIDTH, ACTION_HEIGHT),
			CHEVRON_ICON,
			{
				icon = "builtin://icons/Play.svg",
				iconSize = 14,
				keepLabel = true,
				showSearch = false,
				menuWidth = 185,
				menuSide = "left",
				items = {
					{ value = "Local Server", label = "Client + Server" },
					{ value = "Server", label = "Server" },
					{ value = "Client", label = "Client" },
				},
				onChanged = function(mode)
					setSingleSelection(project)
					applySelection()
					prepareProjectAction(project, function()
						-- Client-only joins a server already running on localhost.
						Playtest.start(mode, false)
					end)
				end,
			}
		)
		UI.tooltip(playDropdown.button, "Start a local playtest (Client needs a running local server)", {
			placement = "below",
		})

		local buildButton = UI.button(
			card,
			"Build",
			UDim2.new(1, -(ACTION_RIGHT + ACTION_BUILD_WIDTH), 0, ACTION_TOP),
			UDim2.fromOffset(ACTION_BUILD_WIDTH, ACTION_HEIGHT),
			function()
				setSingleSelection(project)
				applySelection()
				prepareProjectAction(project, function()
					exporter.OpenFromHome(gui)
				end)
			end,
			{
				icon = "builtin://icons/Process.svg",
				iconSize = 14,
			}
		)
		UI.tooltip(buildButton, "Open build and export settings for this project", { placement = "below" })

		local projectsShadow = Instance.new("UIShadow")
		projectsShadow.BlurRadius = UDim.new(0, 5)
		projectsShadow.Enabled = false
		projectsShadow.Parent = card

		local entry = {
			frame = card,
			record = record,
			shadow = projectsShadow,
			playDropdown = playDropdown,
			project = project,
		}

		card.MouseEnter:Connect(function()
			projectsShadow.Enabled = true
		end)

		card.MouseLeave:Connect(function()
			projectsShadow.Enabled = isSelected(project)
		end)

		table.insert(cardEntries, entry)
	end

	refreshList = function()
		for _, entry in ipairs(cardEntries) do
			entry.playDropdown:Destroy()
			UI.forgetButtons(entry.frame)
			entry.frame:Destroy()
		end

		cardEntries = {}
		if emptyState then
			UI.forgetButtons(emptyState)
			emptyState:Destroy()
			emptyState = nil
		end

		local query = string.lower(search.Text or "")
		local allProjects = Project:GetProjects() or {}
		local showRecentProjects = Preferences.get("showRecentProjects")
		local projects = showRecentProjects and allProjects or {}
		local order = 0
		local visiblePaths = {}

		for _, project in pairs(projects) do
			local haystack = string.lower((project.Name or "") .. " " .. (project.Description or ""))

			if query == "" or string.find(haystack, query, 1, true) then
				order += 1

				addCard(project, order)

				if project.Path and selectedPaths[project.Path] then
					selectedPaths[project.Path] = project
					visiblePaths[project.Path] = true
				end
			end
		end

		if order == 0 then
			local titleText
			local descriptionText
			local showClearSearch = query ~= ""

			if showClearSearch then
				titleText = "No projects match your search"
				descriptionText = "Try another project name or clear your search."
			elseif not showRecentProjects and next(allProjects) ~= nil then
				titleText = "Recent projects are hidden"
				descriptionText = "Enable Show Recent Projects in Settings to display your project list."
			else
				titleText = "No projects yet"
				descriptionText = "Create a project or import an existing project folder to get started."
			end

			local showProjectActions = not showClearSearch and (showRecentProjects or next(allProjects) == nil)
			local emptyHeight = showClearSearch and 104 or (showProjectActions and 112 or 82)
			emptyState = UI.frame(
				cards,
				UDim2.fromOffset(0, 0),
				UDim2.new(1, -8, 0, emptyHeight),
				tokens.color.panel,
				tokens.radius.md
			)
			emptyState.Name = "EmptyProjectsState"
			emptyState.LayoutOrder = 1
			UI.stroke(emptyState, tokens.color.border, 1, 0)

			local title = UI.label(
				emptyState,
				titleText,
				UDim2.fromOffset(12, 8),
				UDim2.new(1, -24, 0, 20),
				tokens.type.body,
				tokens.color.text
			)
			title.TextXAlignment = Enum.TextXAlignment.Left

			local description = UI.label(
				emptyState,
				descriptionText,
				UDim2.fromOffset(12, 31),
				UDim2.new(1, -24, 0, 34),
				tokens.type.small,
				tokens.color.subtext
			)
			description.TextWrapped = true
			description.TextXAlignment = Enum.TextXAlignment.Left
			description.TextYAlignment = Enum.TextYAlignment.Top

			if showClearSearch then
				UI.button(
					emptyState,
					"Clear search",
					UDim2.fromOffset(12, 70),
					UDim2.fromOffset(104, 26),
					function()
						search.Text = ""
					end,
					{
						color = tokens.color.surfaceAlt,
						hoverColor = tokens.color.hover,
						pressedColor = tokens.color.pressed,
						textColor = tokens.color.text,
					}
				)
			elseif showProjectActions then
				UI.button(
					emptyState,
					"Create project",
					UDim2.fromOffset(12, 72),
					UDim2.fromOffset(132, 28),
					openCreateProject,
					{
						icon = "builtin://global-icons/plus.svg",
						iconSize = 14,
						color = tokens.color.accent,
						hoverColor = tokens.color.accent,
						pressedColor = tokens.color.accent,
						textColor = tokens.color.text,
						radius = tokens.radius.md,
					}
				)
				if Sync.available then
					UI.button(
						emptyState,
						"Import project",
						UDim2.fromOffset(150, 72),
						UDim2.fromOffset(132, 28),
						importProject,
						{
							icon = "builtin://global-icons/folder.svg",
							iconSize = 14,
						color = tokens.color.surfaceAlt,
						hoverColor = tokens.color.hover,
						pressedColor = tokens.color.pressed,
						textColor = tokens.color.text,
						radius = tokens.radius.md,
						border = true,
						borderColor = tokens.color.border,
					}
					)
				end
			end

			cards.CanvasSize = UDim2.fromOffset(0, emptyHeight + GAP)
		else
			cards.CanvasSize = UDim2.fromOffset(0, order * CARD_HEIGHT + math.max(order - 1, 0) * GAP)
		end

		for path in pairs(selectedPaths) do
			if not visiblePaths[path] then
				selectedPaths[path] = nil
			end
		end

		applySelection()
	end

	search.TextChanged:Connect(function()
		cards.CanvasPosition = Vector2.new(0, 0)
		refreshList()
	end)

	Preferences.Changed:Connect(function(key)
		if key == "showRecentProjects" or key == "debugLabels" then
			refreshList()
		end
	end)

	refreshList()
	task.defer(function()
		local active = Project:GetActiveProject()
		if active then
			showProject(active)
			return
		end
		if
			Preferences.get("reopenLastProject")
			or Preferences.get("restoreSession")
			or not Preferences.get("showStartPage")
		then
			local last = Preferences.get("sessionProject")
			if Preferences.get("reopenLastProject") or not Preferences.get("showStartPage") then
				last = Preferences.get("lastProject")
			end
			for _, project in pairs(Project:GetProjects()) do
				if project.Path == last then
					openProject(project)
					return
				end
			end
		end
	end)

	return {
		showProject = showProject,
		showProjects = showProjects,
		openProject = openProject,
		openCreateProject = openCreateProject,
		refreshList = refreshList,
	}
end
