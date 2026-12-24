local UI = require("@internal/editor_ui")
local Plugins = require("@internal/plugins")

local Packages = game:GetService("Packages")

local NewLocalPlugin = {}

local NEW_PLUGIN = "new plugin"
local CHEVRON = "builtin://global-icons/chevron-down.svg"

local function isServerScript(object)
	return object ~= nil and object:IsA("Script") and object.RunContext ~= Enum.RunContext.Client
end

local function packageName(text)
	local name = string.match(text, "^%s*(.-)%s*$")
	name = string.gsub(name, "%s+", "-")
	name = string.gsub(name, "[^%w%._%-]", "")
	return (string.gsub(name, "^[%.%-]+", ""))
end

local function problemWith(text, name)
	if string.match(text, "^%s*$") then
		return "Enter a name."
	end
	if name == "" then
		return "Use at least one letter or number."
	end
	if #name > 64 then
		return "Use 64 characters or fewer."
	end
	return nil
end

local function existingNames()
	local names, ordered = {}, {}
	local ok, entries = pcall(function()
		return Packages:ListDownloadedPackages()
	end)
	if ok and type(entries) == "table" then
		for _, entry in ipairs(entries) do
			if entry.isLocal then
				names[entry.name] = true
				table.insert(ordered, entry.name)
			end
		end
	end
	table.sort(ordered)
	return names, ordered
end

local function unusedName(base, installed)
	if not installed[base] then
		return base
	end
	local index = 2
	while installed[base .. "-" .. index] do
		index += 1
	end
	return base .. "-" .. index
end

function NewLocalPlugin.canConvert(object)
	local ok, result = pcall(isServerScript, object)
	return ok and result == true
end

function NewLocalPlugin.open(source)
	if not NewLocalPlugin.canConvert(source) then
		return
	end

	local installed, ordered = existingNames()
	local canReplace = #ordered > 0
	local canTurnOff = source.Enabled
	local turnOff = canTurnOff
	local nameBox, errorLabel, noteLabel, dialog, targetDropdown

	local function refresh()
		local text = nameBox and nameBox.Text or ""
		local name = packageName(text)
		local problem = problemWith(text, name)
		if errorLabel then
			errorLabel.Text = problem or ""
		end
		if noteLabel then
			if problem then
				noteLabel.Text = ""
			elseif installed[name] then
				noteLabel.Text = `Replaces the code of "{name}" with this script and restarts it. Its saved settings are kept.`
			else
				noteLabel.Text = `Installs "{name}" on this computer. It starts now and every time the editor opens.`
			end
		end
		if dialog then
			dialog:SetButtonEnabled("create", problem == nil)
			local button = dialog:GetButton("create")
			if button then
				button.label.Text = installed[name] and "Replace" or "Create"
			end
		end
		if targetDropdown then
			targetDropdown:SetValue(installed[name] and name or NEW_PLUGIN, true)
		end
		return problem == nil, name
	end

	local function submit()
		local valid, name = refresh()
		if not valid then
			return false
		end
		if source.Parent == nil then
			errorLabel.Text = "This script no longer exists."
			return false
		end
		local called, created, message = pcall(function()
			return Packages:CreateLocalPlugin(source, name)
		end)
		if not called or created ~= true then
			errorLabel.Text = tostring(called and message or created)
			return false
		end
		if turnOff and source.Enabled then
			source.Enabled = false
			UI.history.recordProperty(source, "Enabled", true, false)
		end
		Plugins.Refresh()
		UI.toast("local_plugin", {
			type = "success",
			title = installed[name] and "Plugin replaced" or "Plugin created",
			message = `{name} is running. Manage it from Plugins > See Luau Plugins.`,
			duration = 5,
		})
		return nil
	end

	UI.prompt({
		title = "New Local Plugin",
		size = UDim2.fromOffset(480, 210 + (canTurnOff and 40 or 0) + (canReplace and UI.metrics.inputHeight + 10 or 0)),
		buttonLayout = "horizontal",
		destroyOnClose = true,
		buttons = {
			{ id = "cancel", text = "Cancel", role = "secondary" },
			{ id = "create", text = "Create", role = "primary", callback = submit },
		},
		build = function(parent, controller)
			dialog = controller
			local tokens = UI.tokens
			local nameTop = 0
			if canReplace then
				local items = { { value = NEW_PLUGIN, label = "Create a new plugin" } }
				for _, name in ipairs(ordered) do
					table.insert(items, { value = name, label = "Replace " .. name })
				end
				local _, _, dropdown = UI.dropdown(
					parent,
					NEW_PLUGIN,
					UDim2.fromOffset(0, 0),
					UDim2.new(1, 0, 0, UI.metrics.inputHeight),
					CHEVRON,
					{
						items = items,
						menuWidth = 440,
						format = function(value)
							return value == NEW_PLUGIN and "Create a new plugin" or "Replace " .. value
						end,
						onChanged = function(value)
							if value ~= NEW_PLUGIN then
								nameBox.Text = value
							elseif installed[packageName(nameBox.Text)] then
								nameBox.Text = unusedName(packageName(source.Name), installed)
							end
						end,
					}
				)
				targetDropdown = dropdown
				nameTop = UI.metrics.inputHeight + 10
			end
			nameBox = UI.input(
				parent,
				"Plugin name",
				UDim2.fromOffset(0, nameTop),
				UDim2.new(1, 0, 0, UI.metrics.inputHeight),
				{ textSize = tokens.type.body, maxLength = 64 }
			)
			nameBox.Text = source.Name

			local top = nameTop + UI.metrics.inputHeight + 4
			errorLabel = UI.label(
				parent,
				"",
				UDim2.fromOffset(0, top),
				UDim2.new(1, 0, 0, 32),
				tokens.type.caption,
				tokens.color.error
			)
			errorLabel.TextWrapped = true
			errorLabel.TextXAlignment = Enum.TextXAlignment.Left
			errorLabel.TextYAlignment = Enum.TextYAlignment.Top

			noteLabel = UI.label(
				parent,
				"",
				UDim2.fromOffset(0, top),
				UDim2.new(1, 0, 0, 48),
				tokens.type.small,
				tokens.color.subtext
			)
			noteLabel.TextWrapped = true
			noteLabel.TextXAlignment = Enum.TextXAlignment.Left
			noteLabel.TextYAlignment = Enum.TextYAlignment.Top

			if canTurnOff then
				UI.checkbox(
					parent,
					"Turn off the original script in the game",
					UDim2.fromOffset(0, top + 56),
					turnOff,
					function(value)
						turnOff = value
					end
				)
			end

			nameBox:GetPropertyChangedSignal("Text"):Connect(refresh)
			nameBox.FocusLost:Connect(function(enterPressed)
				if enterPressed and submit() ~= false then
					controller:Close("create")
				end
			end)
			refresh()
			task.defer(function()
				refresh()
				pcall(function()
					nameBox:CaptureFocus()
				end)
			end)
		end,
	})
end

return NewLocalPlugin
