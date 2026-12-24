if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")
local colors = UI.tokens.color
local tokens = UI.tokens

local NativeExtensions = {}

local CAPABILITY_LABELS = {
	http = "HTTP requests",
	logging = "Engine logging",
	filesystem = "Private plugin files",
	datastore = "Persistent plugin data",
	assets = "Project asset reads",
	input = "Input state",
	workspace = "Workspace state",
	gui = "GUI selection",
	physics = "Physics raycasts",
	camera = "Camera state",
	lighting = "Lighting state",
	collection = "Collection queries",
	terrain = "Terrain statistics",
	audio = "Audio statistics",
	instances = "Instance/class counts",
	settings = "Its own settings",
}

local STATE_LABELS = {
	Loaded = "Running",
	NeedsApproval = "Needs your approval",
	NotInstalled = "Not installed",
	Unavailable = "Can't run here",
	Failed = "Failed to load",
	Skipped = "Skipped",
}

local function loader()
	local ok, service = pcall(function()
		return game:GetService("NativePluginLoader")
	end)
	return ok and service or nil
end

local function call(method, ...)
	local service = loader()
	if not service then
		return false, "Native extensions are not available in this build."
	end
	local arguments = table.pack(...)
	local ok, result, message = pcall(function()
		return service[method](service, table.unpack(arguments, 1, arguments.n))
	end)
	if not ok then
		return false, tostring(result)
	end
	return result, message
end

local function notify(kind, title, message)
	UI.toast("native-extensions", { type = kind, title = title, message = message, duration = 7 })
end

local function finish(onDone)
	if onDone then
		onDone()
	end
end

local function plural(count, word)
	return string.format("%d %s%s", count, word, count == 1 and "" or "s")
end

local function capabilityLabel(capability)
	return CAPABILITY_LABELS[capability] or capability
end

local function countObjects(classes)
	local wanted = {}
	for _, class in ipairs(classes or {}) do
		wanted[class] = true
	end
	if next(wanted) == nil then
		return 0
	end
	local count = 0
	for _, object in ipairs(game:GetDescendants()) do
		if wanted[object.ClassName] then
			count += 1
		end
	end
	return count
end

function NativeExtensions.stateLabel(state)
	return STATE_LABELS[state] or tostring(state)
end

function NativeExtensions.status()
	local status = call("GetProjectStatus")
	if type(status) ~= "table" then
		return { Extensions = {}, MissingClasses = {}, SaveBlock = "", SettingsError = "", SafeMode = false }
	end
	return status
end

function NativeExtensions.unloaded()
	local unloaded = {}
	for _, extension in ipairs(NativeExtensions.status().Extensions) do
		if extension.State ~= "Loaded" then
			table.insert(unloaded, extension)
		end
	end
	return unloaded
end

local function changesFrom(review)
	local previous = review.Previous
	if not previous or previous.Current then
		return nil
	end
	local before = {}
	for _, capability in ipairs(previous.Capabilities) do
		before[capability] = true
	end
	local changes = {}
	if previous.Version ~= review.Version then
		table.insert(changes, string.format("Version %s → %s", previous.Version, review.Version))
	else
		table.insert(changes, "Same version number, different files")
	end
	if previous.Execution ~= review.Execution then
		table.insert(changes, string.format("Runs as %s (was %s)", review.Execution, previous.Execution))
	end
	local added = {}
	for _, capability in ipairs(review.Capabilities) do
		if not before[capability] then
			table.insert(added, capabilityLabel(capability))
		end
	end
	table.insert(changes, #added > 0 and "New permissions: " .. table.concat(added, ", ") or "No new permissions")
	return table.concat(changes, "\n")
end

function NativeExtensions.approve(id, options)
	options = options or {}
	local review, reviewError = call("ReviewPlugin", id)
	if type(review) ~= "table" then
		notify("error", "Could not review the extension", tostring(reviewError))
		finish(options.onDone)
		return
	end
	local trusted = review.Execution == "trusted-in-process"
	local changes = changesFrom(review)
	local labels = {}
	for _, capability in ipairs(review.Capabilities) do
		table.insert(labels, capabilityLabel(capability))
	end
	local reloads = #NativeExtensions.status().MissingClasses > 0
	local height = 176 + (changes and 74 or 0) + (reloads and 40 or 0)

	local _, _, controller = UI.prompt({
		name = "NativeExtensionApproval",
		title = (changes and "Approve the new version of " or "Let this project run ") .. review.Name .. "?",
		description = "Native extensions run outside the Luau sandbox. Your approval covers these exact files, in this project, on this computer.",
		size = UDim2.fromOffset(560, height + 176),
		transparency = 0,
		destroyOnClose = true,
		modal = true,
		dim = true,
		closeOnBackdrop = false,
		buttonAlignment = "right",
		contentHeight = height,
		onClose = function(reason)
			if reason ~= "approve" then
				finish(options.onDone)
			end
		end,
		buttons = {
			{ id = "cancel", text = "Not Now", role = "secondary" },
			{
				id = "approve",
				text = reloads and "Approve and Reload Map" or "Approve and Run",
				role = trusted and "danger" or "primary",
				callback = function(promptController)
					promptController:Close("approve")
					task.spawn(function()
						local method = options.enable and "SetProjectPluginEnabled" or "ApproveProjectPlugin"
						local ok, message
						if options.enable then
							ok, message = call(method, id, true, review.Fingerprint)
						else
							ok, message = call(method, id, review.Fingerprint)
						end
						if ok == true then
							notify("success", review.Name .. " is running in this project")
						else
							notify("error", review.Name .. " could not start", tostring(message))
						end
						finish(options.onDone)
					end)
					return false
				end,
			},
		},
		build = function(content)
			local y = 0
			local function row(value, rowHeight, color)
				local label = UI.label(
					content,
					value,
					UDim2.fromOffset(8, y),
					UDim2.new(1, -16, 0, rowHeight),
					tokens.type.small,
					color or colors.subtext
				)
				label.TextXAlignment = Enum.TextXAlignment.Left
				label.TextYAlignment = Enum.TextYAlignment.Top
				label.TextWrapped = true
				y += rowHeight + 6
			end
			if changes then
				row("Changed since you approved it\n" .. changes, 68, colors.warning)
			end
			row(
				string.format(
					"Publisher: %s\nVersion: %s\nPermissions: %s",
					review.Author ~= "" and review.Author or "Unknown",
					review.Version,
					#labels > 0 and table.concat(labels, ", ") or "None requested"
				),
				68,
				colors.text
			)
			row(
				trusted
						and "Runs inside Kinemium with full access to your files, network and memory. The permissions above are not enforced, and it can crash the editor."
					or "Runs in a separate process. Kinemium checks its requests against the permissions above. How well the process is isolated depends on your system.",
				56,
				trusted and colors.error or colors.subtext
			)
			if reloads then
				row(
					"The map reloads from its last save to bring back missing objects. Changes made since you opened it are lost.",
					34,
					colors.warning
				)
			end
		end,
	})
	controller:Open()
end

function NativeExtensions.retry(id, onDone)
	local function run()
		local ok, message = call("RetryProjectPlugin", id)
		if ok == true then
			notify("success", "Extension loaded", id)
		else
			for _, extension in ipairs(NativeExtensions.status().Extensions) do
				if extension.Id == id and extension.State == "NeedsApproval" then
					NativeExtensions.approve(id, { onDone = onDone })
					return
				end
			end
			notify("error", "Extension could not load", tostring(message))
		end
		finish(onDone)
	end
	if #NativeExtensions.status().MissingClasses > 0 then
		UI.confirm(
			"Try loading it again?",
			"If it loads, the map reloads from its last save to bring back missing objects. Changes made since you opened it are lost.",
			run,
			{ confirmText = "Retry", destructive = false }
		)
	else
		run()
	end
end

function NativeExtensions.install(extension, onDone)
	local namespace, name, version = string.match(tostring(extension.Package or ""), "^([^/]+)/([^@]+)@(.+)$")
	if not namespace then
		notify(
			"info",
			"Install " .. extension.Id,
			"This project doesn't record where the extension came from. Install it from Editor → Marketplace, then choose Retry."
		)
		return
	end
	notify("info", "Downloading extension", namespace .. "/" .. name)
	local ok, message = pcall(function()
		game:GetService("Packages"):DownloadPackageAsync(namespace, name, version, function(success, result)
			if not success then
				notify("error", "Could not install the extension", tostring(result or "The download failed."))
				return
			end
			NativeExtensions.retry(extension.Id, onDone)
		end)
	end)
	if not ok then
		notify("error", "Could not install the extension", tostring(message))
	end
end

function NativeExtensions.turnOff(id, name, classes, onDone)
	local function run()
		task.spawn(function()
			local ok, message = call("SetProjectPluginEnabled", id, false)
			if ok == true then
				notify("success", "Extension removed from project", name)
			else
				notify("error", "Could not turn the extension off", tostring(message))
			end
			finish(onDone)
		end)
	end
	local status = NativeExtensions.status()
	local live = countObjects(classes)
	local warning
	if live > 0 then
		warning = string.format("%s in this map will be deleted.", plural(live, "object"))
	elseif status.SaveBlock ~= "" then
		warning = "Objects it provided will be saved as plain Folders and lose their properties."
	end
	if not warning then
		run()
		return
	end
	UI.confirm("Turn off " .. name .. "?", warning, run, { confirmText = "Turn Off" })
end

function NativeExtensions.uninstall(id, name, onDone)
	local review = call("ReviewPlugin", id)
	local lines = { "This removes the extension from this computer, along with its settings and your approvals." }
	if type(review) == "table" then
		if #review.Projects > 0 then
			table.insert(lines, "Used by: " .. table.concat(review.Projects, ", ") .. ".")
		end
		local live = countObjects(review.Classes)
		if live > 0 then
			table.insert(lines, string.format("%s in the open map will be deleted.", plural(live, "object")))
		end
	end
	table.insert(lines, "Files the extension saved itself are kept.")
	UI.confirm("Uninstall " .. name .. "?", table.concat(lines, "\n\n"), function()
		task.spawn(function()
			local ok, message = call("UninstallPlugin", id)
			if ok == true then
				notify("success", "Extension uninstalled", name)
			else
				notify("error", "Could not uninstall the extension", tostring(message))
			end
			finish(onDone)
		end)
	end, { confirmText = "Uninstall" })
end

function NativeExtensions.openSettings()
	require("@internal/game_settings").openWindow("Native Extensions")
end

function NativeExtensions.check()
	local status = NativeExtensions.status()
	local unloaded = NativeExtensions.unloaded()
	if #unloaded == 0 and status.SettingsError == "" then
		return
	end
	if status.SafeMode then
		notify(
			"info",
			"Opened without native extensions",
			status.SaveBlock ~= "" and status.SaveBlock or "Reopen the project normally to load them."
		)
		return
	end
	if #unloaded == 1 and unloaded[1].State == "NeedsApproval" then
		NativeExtensions.approve(unloaded[1].Id)
		return
	end
	local lines = {}
	if status.SettingsError ~= "" then
		table.insert(lines, status.SettingsError)
	end
	for index, extension in ipairs(unloaded) do
		if index > 5 then
			table.insert(lines, string.format("…and %d more", #unloaded - 5))
			break
		end
		table.insert(lines, extension.Id .. ": " .. NativeExtensions.stateLabel(extension.State))
	end
	if status.SaveBlock ~= "" then
		table.insert(lines, "\n" .. status.SaveBlock)
	end
	local _, _, controller = UI.prompt({
		name = "NativeExtensionsNotRunning",
		title = "Some native extensions aren't running",
		description = table.concat(lines, "\n"),
		width = 460,
		modal = true,
		dim = true,
		destroyOnClose = true,
		buttons = {
			{ id = "later", text = "Not Now", role = "secondary" },
			{
				id = "review",
				text = "Review",
				role = "primary",
				callback = function(promptController)
					promptController:Close("review")
					NativeExtensions.openSettings()
					return false
				end,
			},
		},
	})
	controller:Open()
end

return NativeExtensions
