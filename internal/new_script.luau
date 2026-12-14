local UI = require("@internal/editor_ui")
local viewport = require("@internal/viewport")
local Sync = require("@internal/project_sync")

local Selection = game:GetService("Selection")

local NewScript = {}

local MODULE_SOURCE = "local module = {}\n\nreturn module\n"

local KINDS = {
	{
		id = "server",
		label = "Server",
		className = "Script",
		suffix = ".server.luau",
		folder = "server",
		pathChain = { "ServerScriptService" },
		hint = "Runs on the server. Use it for game rules, spawning, and anything players must not control.",
		root = function()
			return game:GetService("ServerScriptService")
		end,
	},
	{
		id = "client",
		label = "Client",
		className = "LocalScript",
		suffix = ".client.luau",
		folder = "client",
		pathChain = { "StarterPlayer", "StarterPlayerScripts" },
		hint = "Runs on each player's device. Use it for input, cameras, and interface.",
		root = function()
			local player = game:GetService("StarterPlayer")
			return player:FindFirstChild("StarterPlayerScripts") or player
		end,
	},
	{
		id = "module",
		label = "Module",
		className = "ModuleScript",
		suffix = ".luau",
		folder = "replicated",
		pathChain = { "ReplicatedStorage" },
		hint = "Shared code that other scripts load with require(). Both sides can use it.",
		root = function()
			return game:GetService("ReplicatedStorage")
		end,
	},
}

local function folderFor(kind)
	return Sync.mappedPath(kind.pathChain) or kind.folder
end

local function kindFor(object)
	for _, kind in ipairs(KINDS) do
		local root = kind.root()
		if object == root or object:IsDescendantOf(root) then
			return kind, root
		end
	end
	return nil
end

local function initialChoice()
	local selected = Selection:Get()
	local object = selected and selected[1]
	if object then
		local kind, root = kindFor(object)
		if kind then
			local container = object
			while container ~= root and not container:IsA("Folder") do
				container = container.Parent
			end
			return kind, container
		end
	end
	return KINDS[1], nil
end

local function validName(name)
	if name == "" then
		return false, "Enter a name."
	end
	if #name > 64 then
		return false, "Use 64 characters or fewer."
	end
	if not string.match(name, "^[%w_%- ]+$") then
		return false, "Use only letters, numbers, spaces, dashes, and underscores."
	end
	return true
end

local function uniqueName(parent, base)
	if parent:FindFirstChild(base) == nil then
		return base
	end
	local index = 2
	while parent:FindFirstChild(base .. index) ~= nil do
		index += 1
	end
	return base .. index
end

local function create(kind, parent, name)
	local object = Instance.new(kind.className)
	object.Name = name
	if kind.className == "ModuleScript" then
		pcall(function()
			object.Source = MODULE_SOURCE
		end)
	end
	object.Parent = parent
	UI.history.recordParents("Create " .. kind.className, {
		{ object = object, before = nil, after = parent },
	})
	Selection:Set({ object })
	viewport.OpenScript(object)
	return object
end

function NewScript.open()
	local kind, container = initialChoice()
	local nameBox, whereLabel, errorLabel
	local suggested
	local kindGroup = nil

	local function parentFor()
		if container and container.Parent and kindFor(container) == kind then
			return container
		end
		return kind.root()
	end

	local function refresh(controller)
		if kindGroup then
			kindGroup:SetSelected(kind.id)
		end
		local parent = parentFor()
		local name = nameBox and string.match(nameBox.Text, "^%s*(.-)%s*$") or ""
		local ok, problem = validName(name)
		if ok and parent:FindFirstChild(name) ~= nil then
			ok, problem = false, "Something in " .. parent.Name .. " already has that name."
		end
		if whereLabel then
			local fileName = (name ~= "" and name or "Name") .. kind.suffix
			whereLabel.Text = kind.hint
				.. "\n\nCreates a "
				.. kind.className
				.. " in "
				.. parent:GetFullName()
				.. ", saved as "
				.. fileName
				.. " under "
				.. folderFor(kind)
				.. " when the folder is synced."
		end
		if errorLabel then
			errorLabel.Text = (name ~= "" and not ok) and problem or ""
		end
		if controller then
			controller:SetButtonEnabled("create", ok)
		end
		return ok, name, parent
	end

	local dialog
	local function submit()
		local ok, name, parent = refresh(dialog)
		if not ok then
			return false
		end
		create(kind, parent, name)
		return nil
	end

	UI.prompt({
		title = "New Script",
		size = UDim2.fromOffset(480, 330),
		buttonLayout = "horizontal",
		destroyOnClose = true,
		buttons = {
			{ id = "cancel", text = "Cancel", role = "secondary" },
			{ id = "create", text = "Create", role = "primary", callback = submit },
		},
		build = function(parent, controller)
			dialog = controller
			local tokens = UI.tokens
			local width = 136
			local kindItems = {}
			for _, option in ipairs(KINDS) do
				kindItems[#kindItems + 1] = { id = option.id, text = option.label }
			end
			local _, kindController = UI.toggleGroup(parent, UDim2.fromOffset(0, 0), {
				items = kindItems,
				selected = kind.id,
				gap = 6,
				itemSize = UDim2.fromOffset(width, UI.metrics.buttonHeight),
				onChanged = function(id)
					for _, option in ipairs(KINDS) do
						if option.id == id then
							kind = option
							break
						end
					end
					if nameBox and (nameBox.Text == "" or nameBox.Text == suggested) then
						suggested = uniqueName(parentFor(), kind.className)
						nameBox.Text = suggested
					end
					refresh(controller)
				end,
			})
			kindGroup = kindController

			local top = UI.metrics.buttonHeight + 12
			nameBox = UI.input(
				parent,
				"Script name",
				UDim2.fromOffset(0, top),
				UDim2.new(1, 0, 0, UI.metrics.inputHeight),
				{ textSize = tokens.type.body, maxLength = 64 }
			)
			suggested = uniqueName(parentFor(), kind.className)
			nameBox.Text = suggested

			errorLabel = UI.label(
				parent,
				"",
				UDim2.fromOffset(0, top + UI.metrics.inputHeight + 4),
				UDim2.new(1, 0, 0, 16),
				tokens.type.caption,
				tokens.color.error
			)
			errorLabel.TextXAlignment = Enum.TextXAlignment.Left

			whereLabel = UI.label(
				parent,
				"",
				UDim2.fromOffset(0, top + UI.metrics.inputHeight + 24),
				UDim2.new(1, 0, 0, 90),
				tokens.type.small,
				tokens.color.subtext
			)
			whereLabel.TextWrapped = true
			whereLabel.TextXAlignment = Enum.TextXAlignment.Left
			whereLabel.TextYAlignment = Enum.TextYAlignment.Top

			nameBox:GetPropertyChangedSignal("Text"):Connect(function()
				refresh(controller)
			end)
			nameBox.FocusLost:Connect(function(enterPressed)
				if enterPressed and submit() ~= false then
					controller:Close("create")
				end
			end)
			refresh(controller)
			task.defer(function()
				pcall(function()
					nameBox:CaptureFocus()
				end)
			end)
		end,
	})
end

return NewScript
