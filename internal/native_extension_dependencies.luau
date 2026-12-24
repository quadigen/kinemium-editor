local NativeExtensionDependencies = {}

local function collectGameUsage()
	local objects = game:GetDescendants()
	local usedClasses = {}
	local scriptSources = {}

	for _, object in ipairs(objects) do
		usedClasses[object.ClassName] = true
		if object:IsA("Script") or object:IsA("LocalScript") or object:IsA("ModuleScript") then
			local ok, source = pcall(function()
				return object.Source
			end)
			if ok and type(source) == "string" and source ~= "" then
				table.insert(scriptSources, source)
			end
		end
	end

	return usedClasses, scriptSources
end

function NativeExtensionDependencies.GetRequiredArchivePaths()
	local loader = game:GetService("NativePluginLoader")
	local loadedPlugins = loader:GetLoadedPlugins()
	local usedClasses, scriptSources = collectGameUsage()
	local paths = {}

	for _, plugin in ipairs(loadedPlugins) do
		local providedClasses = plugin.Classes
		local required = type(providedClasses) ~= "table" or #providedClasses == 0

		if type(providedClasses) == "table" then
			for _, className in ipairs(providedClasses) do
				if usedClasses[className] then
					required = true
					break
				end
				for _, source in ipairs(scriptSources) do
					if string.find(source, className, 1, true) then
						required = true
						break
					end
				end
				if required then
					break
				end
			end
		end

		if required and type(plugin.Path) == "string" and plugin.Path ~= "" then
			table.insert(paths, plugin.Path)
		end
	end

	return paths
end

function NativeExtensionDependencies.GetUnloaded()
	local ok, extensions = pcall(require, "@internal/native_extensions")
	local names = {}
	if ok and extensions then
		for _, extension in ipairs(extensions.unloaded()) do
			table.insert(names, extension.Id)
		end
	end
	return names
end

return NativeExtensionDependencies
