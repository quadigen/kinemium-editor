local UI = require("@internal/editor_ui")
local Packages = game:GetService("Packages")
local Loader = game:GetService("NativePluginLoader")
local RunService = game:GetService("RunService")

local Updates = {}
local started = false
local checking = false
local pending = {}
local prompted = {}
local elapsed = 0
local CHECK_INTERVAL = 30 * 60

local function parseVersion(value)
	if type(value) ~= "string" or value == "" then
		return nil
	end
	local parts = {}
	for part in string.gmatch(value, "%d+") do
		table.insert(parts, tonumber(part))
		if #parts >= 4 then
			break
		end
	end
	if #parts == 0 then
		return nil
	end
	return parts
end

local function versionIsNewer(candidate, current)
	local candidateParts = parseVersion(candidate)
	local currentParts = parseVersion(current)
	if not candidateParts or not currentParts then
		return false
	end
	for index = 1, math.max(#candidateParts, #currentParts) do
		local left = candidateParts[index] or 0
		local right = currentParts[index] or 0
		if left ~= right then
			return left > right
		end
	end
	if candidate == current then
		return false
	end
	local candidatePrerelease = string.find(candidate, "-", 1, true) ~= nil
	local currentPrerelease = string.find(current, "-", 1, true) ~= nil
	if candidatePrerelease ~= currentPrerelease then
		return not candidatePrerelease
	end
	return candidate > current
end

local function firstValue(...)
	for index = 1, select("#", ...) do
		local value = select(index, ...)
		if value ~= nil and value ~= "" then
			return value
		end
	end
	return nil
end

local function latestVersionFrom(data)
	if type(data) ~= "table" then
		return nil
	end
	local candidates = {}
	local function add(value)
		if type(value) == "table" then
			table.insert(candidates, value)
		end
	end
	add(data)
	add(data.package)
	add(data.Package)
	add(data.manifest)
	add(data.Manifest)
	add(data.latestVersion)
	add(data.latest_version)
	add(data.version)
	add(data.Version)
	add(data.packageData)
	if type(data.packageData) == "table" then
		add(data.packageData.package)
		add(data.packageData.manifest)
		add(data.packageData.version)
	end
	if type(data.versions) == "table" then
		for _, versionEntry in ipairs(data.versions) do
			add(versionEntry)
			if type(versionEntry) == "table" then
				add(versionEntry.manifest)
				add(versionEntry.Manifest)
			end
		end
	end

	local result = firstValue(
		type(data.latestVersion) == "string" and data.latestVersion,
		type(data.latest_version) == "string" and data.latest_version
	)
	for _, candidate in ipairs(candidates) do
		local value = firstValue(
			candidate.latestVersion,
			candidate.latest_version,
			candidate.latest,
			candidate.version,
			candidate.Version
		)
		if type(value) == "table" then
			value = firstValue(value.version, value.Version, value.name, value.tag)
		end
		if type(value) == "string" and value ~= "" then
			result = value
			-- Prefer an explicit latest field over a package's installed version.
			if candidate.latestVersion ~= nil or candidate.latest_version ~= nil or candidate.latest ~= nil then
				return result
			end
		end
	end
	return result
end

local function latestManifestFrom(data)
	if type(data) ~= "table" then
		return nil
	end
	local candidates = {}
	local function add(value)
		if type(value) == "table" then
			table.insert(candidates, value)
		end
	end
	add(data.manifest)
	add(data.Manifest)
	add(data.package)
	add(data.Package)
	add(data.latestVersion)
	add(data.latest_version)
	add(data.version)
	add(data.Version)
	if type(data.package) == "table" then
		add(data.package.manifest)
		add(data.package.Manifest)
	end
	if type(data.latestVersion) == "table" then
		add(data.latestVersion.manifest)
		add(data.latestVersion.Manifest)
	end
	if type(data.versions) == "table" then
		for _, item in ipairs(data.versions) do
			if type(item) == "table" then
				add(item.manifest)
				add(item.Manifest)
			end
		end
	end
	for _, candidate in ipairs(candidates) do
		if type(candidate.execution) == "string"
			or type(candidate.Execution) == "string"
			or type(candidate.capabilities) == "table"
			or type(candidate.Capabilities) == "table"
		then
			return candidate
		end
		if type(candidate.manifest) == "table" then
			return candidate.manifest
		elseif type(candidate.Manifest) == "table" then
			return candidate.Manifest
		end
	end
	return nil
end

local function capabilitySummary(values)
	if type(values) ~= "table" or #values == 0 then
		return "None published"
	end
	local names = {}
	for _, value in ipairs(values) do
		if type(value) == "string" and value ~= "" then
			table.insert(names, value)
		end
	end
	return #names > 0 and table.concat(names, ", ") or "None published"
end

local function marketplaceIdentity(plugin)
	local reference = tostring(plugin.MarketplacePackage or "")
	local namespace, name, version = string.match(reference, "^([^/]+)/([^@]+)@(.+)$")
	if not namespace or not name or not version then
		return nil
	end
	return namespace, name, version
end

local function notify(kind, title, message)
	UI.toast("native-plugin-updates", {
		type = kind,
		title = title,
		message = message,
		duration = 7,
	})
end

local function downloadUpdate(plugin, namespace, name, version, key)
	if pending[key] then
		return
	end
	pending[key] = true
	local startedCall, startError = pcall(function()
		Packages:DownloadPackageAsync(namespace, name, version, function(success, message)
			pending[key] = nil
			if success then
				notify("success", "Native extension updated", string.format("%s is installed at v%s. The new version loads the next time the project starts or its extension set is reloaded.", tostring(plugin.Name or plugin.Id), version))
			else
				notify("error", "Native extension update failed", tostring(message or "Marketplace download failed."))
			end
		end)
	end)
	if not startedCall then
		pending[key] = nil
		notify("error", "Could not start extension update", tostring(startError))
	end
end

local function promptUpdate(plugin, namespace, name, installedVersion, latestVersion, latestManifest)
	local key = tostring(plugin.Id) .. "@" .. latestVersion
	if prompted[key] or pending[key] then
		return
	end
	prompted[key] = true
	local execution = latestManifest and firstValue(
		latestManifest.execution,
		latestManifest.Execution
	) or tostring(plugin.Execution or "Not published")
	local requestedCapabilities = latestManifest and firstValue(
		latestManifest.capabilities,
		latestManifest.Capabilities
	) or plugin.Capabilities
	local capabilityText = capabilitySummary(requestedCapabilities)
	local risk = execution == "trusted-in-process"
		and "Trusted in-process code runs with Kinemium's process permissions; manifest capabilities do not sandbox it."
		or "Worker service requests are checked against declared capabilities. OS-level isolation varies by platform."
	if latestManifest == nil then
		risk ..= " Marketplace did not publish the new manifest details in this response."
	end
	local _, _, controller = UI.prompt({
		name = "NativePluginUpdate_" .. tostring(plugin.Id),
		title = "Native extension update available",
		description = string.format(
			"%s has an update available.\n\nInstalled version: %s\nLatest version: %s\nPublisher: %s\nExecution mode: %s\nCapabilities: %s\n\n%s\n\nUpdating replaces the shared installed package. Projects that have this extension enabled keep their selection, and load the new version the next time the project is opened or its extension set is reloaded.",
			tostring(plugin.Name or plugin.Id),
			installedVersion,
			latestVersion,
			tostring(plugin.Author or "Unknown"),
			tostring(execution),
			capabilityText,
			risk
		),
		size = UDim2.fromOffset(520, 310),
		destroyOnClose = true,
		modal = true,
		dim = true,
		closeOnBackdrop = false,
		buttonAlignment = "right",
		buttons = {
			{
				id = "later",
				text = "Later",
				role = "secondary",
				callback = function()
					prompted[key] = nil
				end,
			},
			{
				id = "update",
				text = "Update",
				role = "primary",
				callback = function(promptController)
					promptController:Close("update")
					downloadUpdate(plugin, namespace, name, latestVersion, key)
					return false
				end,
			},
		},
	})
	controller:Open()
end

local function checkPlugin(plugin)
	local namespace, name, installedVersion = marketplaceIdentity(plugin)
	if not namespace then
		return
	end
	local ok, data = pcall(function()
		local success, response = Packages:GetMarketplacePackage(namespace, name)
		if success ~= true then
			return nil
		end
		return response
	end)
	if not ok or type(data) ~= "table" then
		return
	end
	local latestVersion = latestVersionFrom(data)
	if type(latestVersion) == "string" and versionIsNewer(latestVersion, installedVersion) then
		promptUpdate(
			plugin,
			namespace,
			name,
			installedVersion,
			latestVersion,
			latestManifestFrom(data)
		)
	end
end

function Updates.check()
	if checking then
		return
	end
	checking = true
	task.spawn(function()
		local ok, plugins = pcall(function()
			return Loader:GetNativePlugins()
		end)
		if ok and type(plugins) == "table" then
			for _, plugin in ipairs(plugins) do
				if type(plugin) == "table" and tostring(plugin.MarketplacePackage or "") ~= "" then
					checkPlugin(plugin)
				end
			end
		end
		checking = false
	end)
end

function Updates.start()
	if started then
		return
	end
	started = true
	task.defer(Updates.check)
	RunService.Heartbeat:Connect(function(deltaTime)
		elapsed += deltaTime
		if elapsed >= CHECK_INTERVAL then
			elapsed = 0
			Updates.check()
		end
	end)
end

return Updates
