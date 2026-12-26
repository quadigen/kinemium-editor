local Project = game:GetService("Project")
local AsyncFilesystem = require("@internal/filesystem_async")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local UI = require("@internal/editor_ui")

local found, save = pcall(function()
	return Project.SaveProject
end)
local Sync = { available = found and type(save) == "function" }
local active
local scheduled
local bootstrapConnection
local scheduleGeneration = 0
local stepThread
local stepState

local Filesystem = setmetatable({}, {
	__index = function(methods, name)
		local function call(_, ...)
			local result = AsyncFilesystem[name](AsyncFilesystem, ...)
			if stepThread == coroutine.running() and stepState ~= active then
				error("The project was closed while syncing", 0)
			end
			return result
		end
		rawset(methods, name, call)
		return call
	end,
})

local function stopPolling()
	scheduleGeneration += 1
	if scheduled then
		task.cancel(scheduled)
		scheduled = nil
	end
	if bootstrapConnection then
		bootstrapConnection:Disconnect()
		bootstrapConnection = nil
	end
end

local function schedulePoll()
	if not active or active.paused or scheduled then return end
	local generation = scheduleGeneration
	scheduled = task.delay(1, function()
		if generation ~= scheduleGeneration then return end
		scheduled = nil
		if not active or active.paused then return end
		task.spawn(function()
			local ok, err = pcall(Sync.step)
			if not ok then
				warn("Project sync failed: " .. tostring(err))
			end
			if generation == scheduleGeneration then schedulePoll() end
		end)
	end)
end
local suffixes = {
	{ ".server.luau", "Script" },
	{ ".server.lua", "Script" },
	{ ".client.luau", "LocalScript" },
	{ ".client.lua", "LocalScript" },
	{ ".luau", "ModuleScript" },
	{ ".lua", "ModuleScript" },
}
local outputSuffix = { Script = ".server.luau", LocalScript = ".client.luau", ModuleScript = ".luau" }

local function check(ok, message)
	if not ok then
		error(message, 0)
	end
	return ok
end

local function cachedScriptSource(path)
	local cache = active and active.fileCache
	if not cache then
		local source = Filesystem:ReadFile(path)
		check(type(source) == "string", "Could not read " .. path)
		return source
	end

	active.seenFiles[path] = true
	local version = Filesystem:GetFileVersion(path)
	check(type(version) == "string", "Could not stat " .. path)
	local hit = cache[path]
	if hit and hit.version == version then
		return hit.source
	end

	local source = Filesystem:ReadFile(path)
	check(type(source) == "string", "Could not read " .. path)
	local after = Filesystem:GetFileVersion(path)
	if after ~= version then
		version = after
		source = Filesystem:ReadFile(path)
		check(type(source) == "string", "Could not read " .. path)
		check(
			version ~= nil and Filesystem:GetFileVersion(path) == version,
			"Source was modified while syncing " .. path
		)
	end
	cache[path] = { version = version, source = source }
	return source
end

local function validName(name)
	return name ~= ""
		and name ~= "."
		and name ~= ".."
		and not name:find('[%z\1-\31/\\:*?"<>|]')
		and not name:find("[ .]$")
end

local function entries(path)
	local byName = {}
	for _, entry in ipairs(Filesystem:GetProjectEntries(path)) do
		local key = entry.Name:lower()
		check(not byName[key], "Case-insensitive filename collision in " .. path)
		byName[key] = entry
	end
	return byName
end

local function directory(root, relative, create)
	local path = root
	for _, name in ipairs(relative) do
		check(validName(name), "Invalid project path component " .. name)
		local rootPath = path
		local entry = entries(path)[name:lower()]
		path ..= "/" .. name
		if entry then
			check(entry.Type == "Directory", "Expected a real directory at " .. path)
			path = rootPath .. "/" .. entry.Name
		elseif create then
			check(Filesystem:CreateFolder(rootPath, name) ~= "", "Could not create " .. path)
		else
			error("Missing source directory " .. path, 0)
		end
	end
	return path
end

local serviceNames = {
	"Workspace", "ReplicatedStorage", "ReplicatedFirst", "ServerScriptService",
	"ServerStorage", "StarterGui", "StarterPack", "StarterPlayer", "Lighting",
	"SoundService", "Teams",
}

local function chainWith(names, name)
	local result = table.clone(names)
	table.insert(result, name)
	return result
end

local function sanitizeSceneFolder(name)
	if type(name) ~= "string" then
		return "main"
	end
	name = string.gsub(name, '[%z\1-\31/\\:*?"<>|]', "-")
	name = string.gsub(name, "[ .]+$", "")
	if not validName(name) then
		return "main"
	end
	return name
end

local function allScenes()
	local scenes, used = {}, {}
	local ok, listed = pcall(function()
		return game:GetService("SceneService"):GetScenes()
	end)
	if ok and type(listed) == "table" then
		for _, item in ipairs(listed) do
			if type(item) == "table" and type(item.Name) == "string" and item.Name ~= "" then
				local folder = sanitizeSceneFolder(item.Name)
				local base = folder
				local serial = 2
				while used[string.lower(folder)] do
					folder = base .. "-" .. serial
					serial += 1
				end
				used[string.lower(folder)] = true
				table.insert(scenes, {
					Name = item.Name,
					Id = item.Id,
					Main = item.Main == true,
					Start = item.Start == true,
					Active = item.Active == true,
					Folder = folder,
				})
			end
		end
	end
	if #scenes == 0 then
		table.insert(scenes, { Name = "main", Main = true, Start = true, Active = true, Folder = "main" })
	end
	return scenes
end

local function pickScenes(scenes)
	local activeItem, startItem, mainItem
	for _, item in ipairs(scenes) do
		if item.Active and not activeItem then
			activeItem = item
		end
		if item.Start and not startItem then
			startItem = item
		end
		if item.Main and not mainItem then
			mainItem = item
		end
	end
	return activeItem or startItem or mainItem or scenes[1], startItem or mainItem or scenes[1], mainItem or scenes[1]
end

local function sceneManifestRel(folder)
	return "scenes/" .. folder .. "/default.project.json"
end

local function generatedSceneManifest(projectName, folder)
	local base = "scenes/" .. folder
	return {
		name = projectName,
		tree = {
			["$className"] = "DataModel",
			ReplicatedStorage = { ["$path"] = base .. "/replicated" },
			ReplicatedFirst = { ["$path"] = base .. "/replicatedfirst" },
			ServerScriptService = { ["$path"] = base .. "/server" },
			ServerStorage = { ["$path"] = base .. "/serverstorage" },
			StarterGui = { ["$path"] = base .. "/gui" },
			StarterPack = { ["$path"] = base .. "/starterpack" },
			StarterPlayer = { StarterPlayerScripts = { ["$path"] = base .. "/client" } },
			Lighting = { ["$path"] = base .. "/lighting" },
			SoundService = { ["$path"] = base .. "/soundservice" },
			Teams = { ["$path"] = base .. "/teams" },
		},
	}
end

local function rootMarkerManifest(projectName)
	return {
		name = projectName,
		tree = {
			["$className"] = "DataModel",
		},
	}
end

local function escapePattern(text)
	return string.gsub(text, "[%W]", "%%%1")
end

local kindChains = {
	server = { "ServerScriptService" },
	shared = { "ReplicatedStorage" },
	client = { "StarterPlayer", "StarterPlayerScripts" },
}

local function chainForSegment(segment)
	local lower = string.lower(segment)
	if kindChains[lower] then
		return table.clone(kindChains[lower])
	end
	if table.find(serviceNames, segment) then
		return { segment }
	end
	return nil
end

local function namesKeyOf(names)
	return string.lower(table.concat(names, "/"))
end

local serviceShortNames = {
	Workspace = "workspace",
	ReplicatedStorage = "replicated",
	ReplicatedFirst = "replicatedfirst",
	ServerScriptService = "server",
	ServerStorage = "serverstorage",
	StarterGui = "gui",
	StarterPack = "starterpack",
	StarterPlayer = "starterplayer",
	Lighting = "lighting",
	SoundService = "soundservice",
	Teams = "teams",
}

local function folderChainForNames(names)
	local out = {}
	local startIndex = 1
	if names[1] == "StarterPlayer" and names[2] == "StarterPlayerScripts" then
		table.insert(out, "client")
		startIndex = 3
	elseif names[1] then
		table.insert(out, serviceShortNames[names[1]] or names[1])
		startIndex = 2
	end
	for index = startIndex, #names do
		table.insert(out, names[index])
	end
	return out
end

local function destRelFor(sceneFolder, names)
	return "scenes/" .. sceneFolder .. "/" .. table.concat(folderChainForNames(names), "/")
end

local function readManifestFile(projectPath, relative)
	local pieces = string.split(relative, "/")
	local dir = projectPath
	for index = 1, #pieces - 1 do
		dir ..= "/" .. pieces[index]
	end
	if not Filesystem:PathExists(dir) then
		return nil, nil
	end
	local entry = entries(dir)[string.lower(pieces[#pieces])]
	if not entry or entry.Type ~= "File" then
		return nil, nil
	end
	local path = dir .. "/" .. entry.Name
	local original = Filesystem:ReadFile(path)
	if type(original) ~= "string" then
		return nil, path
	end
	local ok, manifest = pcall(HttpService.JSONDecode, HttpService, original)
	if not ok or type(manifest) ~= "table" or type(manifest.tree) ~= "table" then
		return nil, path
	end
	return manifest, path
end

local function collectManifestPaths(tree)
	local out = {}
	local function visit(node, names)
		if type(node) ~= "table" then
			return
		end
		if type(node["$path"]) == "string" then
			table.insert(out, { names = table.clone(names), rel = string.gsub(node["$path"], "\\", "/") })
		end
		for name, child in pairs(node) do
			if type(name) == "string" and name:sub(1, 1) ~= "$" then
				visit(child, chainWith(names, name))
			end
		end
	end
	visit(tree, {})
	return out
end

local function subtreeHasFile(abs)
	for _, entry in pairs(entries(abs)) do
		if entry.Type == "File" then
			return true
		end
		if entry.Type == "Directory" and subtreeHasFile(abs .. "/" .. entry.Name) then
			return true
		end
	end
	return false
end

local function planMigration(project, sourcemapPresent, explicit)
	local scenes = allScenes()
	local activeItem, _, mainItem = pickScenes(scenes)
	local byFolder, byName = {}, {}
	for _, item in ipairs(scenes) do
		byFolder[string.lower(item.Folder)] = item
		byName[string.lower(item.Name)] = item
		byName[string.lower(item.Folder)] = item
	end

	local plan = {
		moves = {},
		assignments = {},
		assignmentByKey = {},
		legacyByKey = {},
		leftBehind = {},
		conflicts = {},
		existingTrees = {},
		legacy = false,
		hasSceneManifests = false,
		rootPath = nil,
		oldTree = nil,
		oldName = nil,
		scenes = scenes,
	}

	local function addAssignment(sceneFolder, names, destRel, srcRel, move)
		local key = string.lower(sceneFolder) .. "|" .. namesKeyOf(names)
		local existing = plan.assignmentByKey[key]
		if existing then
			if existing.destRel == destRel then
				if move and not existing.move then
					existing.move = move
					move.assignment = existing
				end
				return existing
			end
			table.insert(
				plan.conflicts,
				table.concat(names, ".") .. " is mapped to both " .. existing.destRel .. " and " .. destRel .. "; resolve this before migrating"
			)
			return nil
		end
		local assignment = {
			sceneFolder = sceneFolder,
			names = table.clone(names),
			destRel = destRel,
			srcRel = srcRel,
			move = move,
		}
		if move then
			move.assignment = assignment
		end
		plan.assignmentByKey[key] = assignment
		table.insert(plan.assignments, assignment)
		plan.legacyByKey["/" .. table.concat(names, "/") .. "|" .. srcRel] = assignment
		plan.legacyByKey[sceneFolder .. "|/" .. table.concat(names, "/") .. "|" .. srcRel] = assignment
		return assignment
	end

	local movesByFrom = {}
	local function addMove(fromRel, toRel, sceneFolder, names, orphan)
		local fromKey = string.lower(fromRel)
		local existingMove = movesByFrom[fromKey]
		if existingMove then
			if existingMove.toRel ~= toRel then
				table.insert(plan.conflicts, fromRel .. " would move to both " .. existingMove.toRel .. " and " .. toRel)
			end
			return existingMove
		end
		local move = {
			fromRel = fromRel,
			toRel = toRel,
			sceneFolder = sceneFolder,
			names = table.clone(names),
			orphan = orphan == true,
		}
		movesByFrom[fromKey] = move
		table.insert(plan.moves, move)
		return move
	end

	local rootManifest, rootPath = readManifestFile(project.Path, "default.project.json")
	plan.rootPath = rootPath
	if rootPath and not rootManifest then
		plan.error = "default.project.json exists but is not a valid Rojo manifest. Fix it before migrating."
		return plan
	end
	if sourcemapPresent and not explicit and not rootPath then
		return nil
	end

	local referenced = {}
	if rootManifest then
		local rootPaths = collectManifestPaths(rootManifest.tree)
		plan.legacy = #rootPaths > 0
		plan.oldName = type(rootManifest.name) == "string" and rootManifest.name or nil
		if plan.legacy then
			plan.oldTree = rootManifest.tree
		end
		for _, entry in ipairs(rootPaths) do
			referenced[string.lower(entry.rel)] = true
			if #entry.names == 0 then
				table.insert(plan.leftBehind, entry.rel .. " (a $path on the DataModel root cannot be migrated)")
			else
				local pieces = string.split(entry.rel, "/")
				local sceneFolder, destRel
				if string.lower(pieces[1]) == "scenes" and byFolder[string.lower(pieces[2] or "")] then
					local scene = byFolder[string.lower(pieces[2])]
					sceneFolder = scene.Folder
					local scenePrefix = "scenes/" .. sceneFolder .. "/"
					if string.sub(entry.rel, 1, #scenePrefix) == scenePrefix then
						destRel = destRelFor(sceneFolder, entry.names)
					else
						destRel = entry.rel
					end
				elseif string.lower(pieces[1]) == "scripts" then
					local scene = mainItem
					if #pieces >= 3 then
						scene = byName[string.lower(pieces[2])] or scene
					end
					sceneFolder = scene.Folder
					destRel = destRelFor(sceneFolder, entry.names)
				else
					sceneFolder, destRel = activeItem.Folder, entry.rel
				end
				local move = nil
				if destRel ~= entry.rel then
					move = addMove(entry.rel, destRel, sceneFolder, entry.names, false)
				end
				addAssignment(sceneFolder, entry.names, destRel, entry.rel, move)
			end
		end
	end

	for _, item in ipairs(scenes) do
		local manifest, path = readManifestFile(project.Path, sceneManifestRel(item.Folder))
		if path and not manifest then
			plan.error = sceneManifestRel(item.Folder) .. " exists but is not a valid Rojo manifest. Fix it before migrating."
			return plan
		end
		if manifest then
			plan.hasSceneManifests = true
			plan.existingTrees[item.Folder] = manifest.tree
			for _, entry in ipairs(collectManifestPaths(manifest.tree)) do
				referenced[string.lower(entry.rel)] = true
				if #entry.names > 0 then
					local destRel = entry.rel
					local scenePrefix = "scenes/" .. item.Folder .. "/"
					if string.sub(entry.rel, 1, #scenePrefix) == scenePrefix then
						destRel = destRelFor(item.Folder, entry.names)
					end
					local move = nil
					if destRel ~= entry.rel then
						move = addMove(entry.rel, destRel, item.Folder, entry.names, false)
					end
					addAssignment(item.Folder, entry.names, destRel, entry.rel, move)
				end
			end
		end
	end

	local scriptsAbs = project.Path .. "/scripts"
	local includeOrphans = explicit or plan.legacy or not plan.hasSceneManifests
	if includeOrphans and Filesystem:PathExists(scriptsAbs) then
		for _, entry in pairs(entries(scriptsAbs)) do
			if entry.Type == "Directory" then
				local kindChain = chainForSegment(entry.Name)
				if kindChain then
					local fromRel = "scripts/" .. entry.Name
					if not referenced[string.lower(fromRel)] then
						if subtreeHasFile(scriptsAbs .. "/" .. entry.Name) then
							local destRel = destRelFor(mainItem.Folder, kindChain)
							local move = addMove(fromRel, destRel, mainItem.Folder, kindChain, true)
							addAssignment(mainItem.Folder, kindChain, destRel, fromRel, move)
						else
							table.insert(plan.leftBehind, fromRel .. " (empty folder)")
						end
					end
				else
					local scene = byName[string.lower(entry.Name)]
					for _, sub in pairs(entries(scriptsAbs .. "/" .. entry.Name)) do
						if sub.Type == "Directory" then
							local subChain = chainForSegment(sub.Name)
							local fromRel = "scripts/" .. entry.Name .. "/" .. sub.Name
							if referenced[string.lower(fromRel)] then
								continue
							elseif subChain then
								local target = scene or mainItem
								if subtreeHasFile(scriptsAbs .. "/" .. entry.Name .. "/" .. sub.Name) then
									local destRel = destRelFor(target.Folder, subChain)
									local move = addMove(fromRel, destRel, target.Folder, subChain, true)
									addAssignment(target.Folder, subChain, destRel, fromRel, move)
								else
									table.insert(plan.leftBehind, fromRel .. " (empty folder)")
								end
							else
								table.insert(plan.leftBehind, fromRel)
							end
						end
					end
				end
			end
		end
	end

	if plan.error then
		return plan
	end
	if not plan.legacy and #plan.moves == 0 then
		return nil
	end
	return plan
end

local function movePathInto(sourceAbs, destDirAbs)
	local ok, moved = pcall(function()
		return Filesystem:MovePath(sourceAbs, destDirAbs)
	end)
	return ok and moved == true
end

local function deleteFolderBestEffort(abs)
	local ok, deleted = pcall(function()
		return Filesystem:DeletePath(abs)
	end)
	if not (ok and deleted == true) then
		pcall(function()
			Filesystem:DeleteFile(abs)
		end)
	end
end

local function mergeMoveFolder(sourceAbs, destAbs)
	for _, entry in pairs(entries(sourceAbs)) do
		local source = sourceAbs .. "/" .. entry.Name
		local dest = destAbs .. "/" .. entry.Name
		local destEntry = entries(destAbs)[string.lower(entry.Name)]
		if entry.Type == "Directory" then
			if destEntry then
				check(destEntry.Type == "Directory", "Expected a directory at " .. dest)
				mergeMoveFolder(source, dest)
			else
				check(movePathInto(source, destAbs), "Could not move " .. source)
			end
		elseif destEntry then
			check(destEntry.Type == "File", "Expected a file at " .. dest)
			check(
				Filesystem:ReadFile(source) == Filesystem:ReadFile(dest),
				"Conflicting file " .. dest .. "; resolve it before migrating"
			)
			check(Filesystem:DeleteFile(source), "Could not remove duplicate " .. source)
		else
			check(movePathInto(source, destAbs), "Could not move " .. source)
		end
	end
end

local function findMergeConflicts(projectPath, moves)
	local conflicts, seen = {}, {}
	local function walk(sourceAbs, destAbs)
		for _, entry in pairs(entries(sourceAbs)) do
			local source = sourceAbs .. "/" .. entry.Name
			local dest = destAbs .. "/" .. entry.Name
			local destEntry = nil
			if Filesystem:PathExists(destAbs) then
				destEntry = entries(destAbs)[string.lower(entry.Name)]
			end
			if entry.Type == "Directory" then
				if destEntry and destEntry.Type ~= "Directory" then
					table.insert(conflicts, dest .. " is a file but a folder needs to move there")
				else
					walk(source, dest)
				end
			else
				local content = Filesystem:ReadFile(source)
				local key = string.lower(dest)
				if seen[key] and seen[key] ~= content then
					table.insert(conflicts, dest .. " would be overwritten by two different files; resolve them before migrating")
				end
				seen[key] = content
				if destEntry then
					if destEntry.Type ~= "File" then
						table.insert(conflicts, dest .. " is a folder but a file needs to move there")
					elseif Filesystem:ReadFile(dest) ~= content then
						table.insert(conflicts, dest .. " already exists with different contents; resolve it before migrating")
					end
				end
			end
		end
	end
	for _, move in ipairs(moves) do
		local sourceAbs = projectPath .. "/" .. move.fromRel
		if Filesystem:PathExists(sourceAbs) then
			if Filesystem:IsDirectory(sourceAbs) then
				walk(sourceAbs, projectPath .. "/" .. move.toRel)
			else
				table.insert(conflicts, move.fromRel .. " is not a folder")
			end
		end
	end
	return conflicts
end

local function buildSceneTree(project, plan, folder)
	local source = plan.existingTrees[folder] or plan.oldTree
	local tree = { ["$className"] = "DataModel" }
	if type(source) == "table" then
		local function clone(node, names)
			local result = {}
			if type(node) ~= "table" then
				return result
			end
			if type(node["$className"]) == "string" then
				result["$className"] = node["$className"]
			end
			for name, child in pairs(node) do
				if type(name) == "string" and name:sub(1, 1) ~= "$" and type(child) == "table" then
					local childNames = chainWith(names, name)
					if type(child["$path"]) == "string" then
						local assignment = plan.assignmentByKey[string.lower(folder) .. "|" .. namesKeyOf(childNames)]
						if assignment then
							local leaf = table.clone(child)
							leaf["$path"] = assignment.destRel
							result[name] = leaf
						end
					else
						local childClone = clone(child, childNames)
						if next(childClone) then
							result[name] = childClone
						end
					end
				end
			end
			return result
		end
		local cloned = clone(source, {})
		for name, value in pairs(cloned) do
			tree[name] = value
		end
	end
	tree["$className"] = "DataModel"
	for _, assignment in ipairs(plan.assignments) do
		if assignment.sceneFolder == folder then
			local node = tree
			for index, name in ipairs(assignment.names) do
				if index == #assignment.names then
					local leaf = type(node[name]) == "table" and node[name] or {}
					leaf["$path"] = assignment.destRel
					node[name] = leaf
				else
					if type(node[name]) ~= "table" then
						node[name] = {}
					end
					node = node[name]
				end
			end
		end
	end
	for _, entry in ipairs(collectManifestPaths(generatedSceneManifest(project.Name, folder).tree)) do
		local node = tree
		local hasPath = false
		for index, name in ipairs(entry.names) do
			node = type(node) == "table" and node[name] or nil
			if node == nil then
				break
			end
			if index == #entry.names and type(node["$path"]) == "string" then
				hasPath = true
			end
		end
		if not hasPath then
			local insertNode = tree
			for index, name in ipairs(entry.names) do
				if index == #entry.names then
					local leaf = type(insertNode[name]) == "table" and insertNode[name] or {}
					leaf["$path"] = entry.rel
					insertNode[name] = leaf
				else
					if type(insertNode[name]) ~= "table" then
						insertNode[name] = {}
					end
					insertNode = insertNode[name]
				end
			end
		end
	end
	local hasService = false
	for name in pairs(tree) do
		if type(name) == "string" and name:sub(1, 1) ~= "$" then
			hasService = true
		end
	end
	if not hasService then
		tree = generatedSceneManifest(project.Name, folder).tree
	end
	return tree
end

local function performMigration(project, plan)
	if plan.error then
		return false, plan.error, {}
	end
	if #plan.conflicts > 0 then
		return false, "Sync format migration aborted:\n" .. table.concat(plan.conflicts, "\n"), plan.conflicts
	end
	for _, conflict in ipairs(findMergeConflicts(project.Path, plan.moves)) do
		table.insert(plan.conflicts, conflict)
	end
	if #plan.conflicts > 0 then
		return false, "Sync format migration aborted; resolve these first:\n" .. table.concat(plan.conflicts, "\n"), plan.conflicts
	end

	local failures, report = {}, {}
	for _, move in ipairs(plan.moves) do
		local sourceAbs = project.Path .. "/" .. move.fromRel
		if not Filesystem:PathExists(sourceAbs) then
			table.insert(report, move.fromRel .. " no longer exists; " .. move.toRel .. " will be recreated empty")
		else
			local ok, message = pcall(function()
				local pieces = string.split(move.toRel, "/")
				local destName = pieces[#pieces]
				local parentPieces = table.move(pieces, 1, #pieces - 1, 1, {})
				local destDir = directory(project.Path, parentPieces, true)
				local destEntry = entries(destDir)[string.lower(destName)]
				if destEntry then
					local destAbs = destDir .. "/" .. destEntry.Name
					check(Filesystem:IsDirectory(destAbs), "Expected a directory at " .. destAbs)
					mergeMoveFolder(sourceAbs, destAbs)
					deleteFolderBestEffort(sourceAbs)
				else
					local destAbs = destDir .. "/" .. destName
					check(Filesystem:CreateFolder(destDir, destName) ~= "", "Could not create " .. destAbs)
					for _, entry in pairs(entries(sourceAbs)) do
						check(movePathInto(sourceAbs .. "/" .. entry.Name, destAbs), "Could not move " .. move.fromRel .. " to " .. move.toRel)
					end
					deleteFolderBestEffort(sourceAbs)
				end
			end)
			if ok then
				table.insert(report, "Moved " .. move.fromRel .. " -> " .. move.toRel)
			else
				move.failed = true
				if move.assignment then
					move.assignment.destRel = move.fromRel
				end
				table.insert(failures, move.fromRel .. " could not move to " .. move.toRel .. ": " .. tostring(message))
			end
		end
	end

	for _, item in ipairs(plan.scenes) do
		local sceneDir = directory(project.Path, { "scenes", item.Folder }, true)
		local manifest = { name = plan.oldName or project.Name, tree = buildSceneTree(project, plan, item.Folder) }
		check(
			Filesystem:WriteFileAtomic(sceneDir .. "/default.project.json", HttpService:JSONEncode(manifest)),
			"Could not write " .. sceneDir .. "/default.project.json"
		)
	end

	if plan.rootPath and #failures == 0 then
		if
			Filesystem:WriteFileAtomic(
				plan.rootPath,
				HttpService:JSONEncode(rootMarkerManifest(plan.oldName or project.Name))
			)
		then
			table.insert(
				report,
				"Replaced the root default.project.json with a project marker; per-scene manifests live under scenes/<scene>/"
			)
		else
			table.insert(failures, "Could not replace the root default.project.json with a project marker")
		end
	end

	local journalAbs = project.Path .. "/.kinemium-sync.json"
	local rawJournal = Filesystem:ReadFile(journalAbs)
	if type(rawJournal) == "string" then
		local decoded, saved = pcall(HttpService.JSONDecode, HttpService, rawJournal)
		if decoded and type(saved) == "table" and type(saved.mappings) == "table" then
			local remapped = {}
			for id, state in pairs(saved.mappings) do
				local assignment = plan.legacyByKey[id]
				if not assignment then
					local namesPart, pathPart = string.match(id, "^([^|]*)|?(.*)$")
					assignment = plan.legacyByKey[namesPart .. "|" .. pathPart]
				end
				local newId = id
				if assignment then
					newId = assignment.sceneFolder .. "|/" .. table.concat(assignment.names, "/") .. "|" .. assignment.destRel
				end
				remapped[newId] = state
			end
			local scenesById = {}
			for _, item in ipairs(plan.scenes) do
				if item.Id ~= nil then
					scenesById[tostring(item.Id)] = { name = item.Name, folder = item.Folder }
				end
			end
			saved.mappings = remapped
			saved.formatVersion = 4
			saved.scenes = scenesById
			pcall(function()
				Filesystem:WriteFileAtomic(journalAbs, HttpService:JSONEncode(saved))
			end)
		end
	end

	local function removeEmpty(abs)
		if Filesystem:PathExists(abs) and Filesystem:IsDirectory(abs) and not next(entries(abs)) then
			deleteFolderBestEffort(abs)
		end
	end
	for _, move in ipairs(plan.moves) do
		if not move.failed then
			local pieces = string.split(move.fromRel, "/")
			for index = #pieces, 1, -1 do
				removeEmpty(project.Path .. "/" .. table.concat(pieces, "/", 1, index))
			end
		end
	end

	for _, leftover in ipairs(plan.leftBehind) do
		table.insert(report, "Left in place: " .. leftover)
	end
	if #failures > 0 then
		return false, "Sync format migration finished with problems:\n" .. table.concat(failures, "\n"), report
	end
	return true, "Sync format migrated to per-scene folders.", report
end

local function executeMigrationPlan(project, plan)
	local ok, migrated, message, report = pcall(performMigration, project, plan)
	if ok then
		return migrated, message, report
	end
	return false, tostring(migrated), {}
end

local function scriptFile(name)
	for _, definition in ipairs(suffixes) do
		local suffix = definition[1]
		if #name > #suffix and name:sub(-#suffix) == suffix then
			return name:sub(1, -#suffix - 1), definition[2]
		end
	end
end

local function add(records, names, record)
	local key = table.concat(names, "/"):lower()
	check(not records[key], "Multiple instances or files map to " .. key)
	record.names = names
	records[key] = record
end

local function appendName(names, name)
	local result = table.clone(names)
	table.insert(result, name)
	return result
end

local function readSourcemap(projectPath)
	local entry = entries(projectPath)["sourcemap.json"]
	if not entry then
		return nil
	end
	check(entry.Type == "File", "Expected a regular sourcemap.json file")
	local path = projectPath .. "/" .. entry.Name
	local tree = HttpService:JSONDecode(check(Filesystem:ReadFile(path), "Could not read " .. path))
	check(type(tree) == "table" and tree.className == "DataModel", "Invalid Rojo sourcemap")
	return tree
end

local function scanSourcemap(projectPath, tree)
	local sources, directories = {}, {}
	local function findFile(relative)
		local pieces = string.split(relative:gsub("\\", "/"), "/")
		for _, piece in ipairs(pieces) do
			check(validName(piece), "Invalid sourcemap path " .. relative)
		end
		local path = projectPath
		for index, name in ipairs(pieces) do
			local contents = directories[path]
			if not contents then
				contents = entries(path)
				directories[path] = contents
			end
			local entry = contents[name:lower()]
			if not entry then
				return nil
			end
			local expected = index == #pieces and "File" or "Directory"
			check(entry.Type == expected, "Expected a regular source path in " .. relative)
			path ..= "/" .. entry.Name
		end
		return path
	end
	local function visit(node, names)
		if outputSuffix[node.className] then
			for _, relative in ipairs(node.filePaths or {}) do
				if type(relative) == "string" and scriptFile(relative) then
					local path = findFile(relative)
					if path then
						local source = cachedScriptSource(path)
						local filename = path:match("[^/]+$")
						add(sources, names, {
							path = path,
							class = node.className,
							source = source,
							isInit = scriptFile(filename) == "init",
							sourcemapped = true,
						})
					end
					break
				end
			end
		end
		for _, child in ipairs(node.children or {}) do
			check(type(child.name) == "string" and validName(child.name), "Invalid sourcemap instance name")
			visit(child, appendName(names, child.name))
		end
	end
	if tree then
		visit(tree, {})
	end
	return sources
end

local function scanDisk(root, names, records, mappedPaths, excluded)
	for _, entry in pairs(entries(root)) do
		local name = entry.Name
		local path = root .. "/" .. name
		if #names == 0 and excluded then
			local scriptName = entry.Type == "File" and scriptFile(name)
			local reserved = entry.Type == "Directory" and excluded[name:lower()]
				or scriptName and excluded[scriptName:lower()]
			check(not reserved, "Explicit mapping collides with source path " .. path)
		end
		if entry.Type == "Directory" and validName(name) and name:sub(1, 1) ~= "." then
			scanDisk(path, appendName(names, name), records, mappedPaths, excluded)
		elseif entry.Type == "File" and not mappedPaths[path:lower()] then
			local scriptName, class = scriptFile(name)
			if scriptName and validName(scriptName) then
				local isInit = scriptName == "init"
				check(not isInit or #names > 0, "An init script cannot replace a mapped service: " .. path)
				local source = cachedScriptSource(path)
				add(
					records,
					isInit and names or appendName(names, scriptName),
					{ path = path, class = class, source = source, isInit = isInit }
				)
			end
		end
	end
end

-- An imported .kine scene may contain duplicate sibling script names, which
-- Roblox permits but a Rojo directory mapping cannot represent. Cache that
-- unresolvable mapping rather than rebuilding 22k-instance trees every second.
local function clearModelConflict(mapping)
	if mapping.conflictConnections then
		for _, connection in ipairs(mapping.conflictConnections) do
			connection:Disconnect()
		end
	end
	mapping.conflictConnections = nil
	mapping.invalidModel = nil
	mapping.conflictRetryAt = nil
	mapping.conflictMessage = nil
	mapping.modelDirty = true
end

local function recordModelConflict(mapping, first, second, key)
	if not mapping or mapping.invalidModel then
		return
	end
	mapping.invalidModel = true
	mapping.conflictMessage = "Multiple instances or files map to " .. key
	mapping.conflictRetryAt = os.clock() + 60
	mapping.conflictConnections = {}

	-- Track just the two offending instances. No observers on the other
	-- thousands of scene objects, and normal source sync remains enabled.
	local function retry()
		clearModelConflict(mapping)
	end
	for _, object in ipairs({ first, second }) do
		if object then
			for _, property in ipairs({ "Name", "Parent" }) do
				local ok, connection = pcall(function()
					return object:GetPropertyChangedSignal(property):Connect(retry)
				end)
				if ok and connection then
					table.insert(mapping.conflictConnections, connection)
				end
			end
			local ok, connection = pcall(function()
				return object.Destroying:Connect(retry)
			end)
			if ok and connection then
				table.insert(mapping.conflictConnections, connection)
			end
		end
	end
end

-- Keep a cached snapshot of the in-memory scripts until a relevant
-- hierarchy or property edit occurs. Disk polling continues independently.
local function disposeModelObservers(mapping)
	if mapping.modelRootConnections then
		for _, connection in ipairs(mapping.modelRootConnections) do
			connection:Disconnect()
		end
	end
	if mapping.modelObjectConnections then
		for _, connections in pairs(mapping.modelObjectConnections) do
			for _, connection in ipairs(connections) do
				connection:Disconnect()
			end
		end
	end
	mapping.modelRootConnections = nil
	mapping.modelObjectConnections = nil
	mapping.modelSnapshot = nil
	mapping.modelDirty = true
end

local function installModelObservers(mapping)
	if mapping.modelRootConnections then
		return
	end
	local tracked = {}
	mapping.modelObjectConnections = tracked
	local function dirty()
		mapping.modelDirty = true
	end
	local function relevant(instance)
		return instance.ClassName == "Folder" or outputSuffix[instance.ClassName] ~= nil
	end
	local function unwatch(instance)
		local connections = tracked[instance]
		if not connections then
			return
		end
		tracked[instance] = nil
		for _, connection in ipairs(connections) do
			connection:Disconnect()
		end
	end
	local function watch(instance)
		if not relevant(instance) or tracked[instance] then
			return
		end
		local connections = {}
		table.insert(connections, instance:GetPropertyChangedSignal("Name"):Connect(dirty))
		table.insert(connections, instance:GetPropertyChangedSignal("Parent"):Connect(dirty))
		if outputSuffix[instance.ClassName] then
			table.insert(connections, instance:GetPropertyChangedSignal("Source"):Connect(dirty))
		end
		table.insert(connections, instance.Destroying:Connect(dirty))
		tracked[instance] = connections
	end
	mapping.modelRootConnections = {
		mapping.root.DescendantAdded:Connect(function(instance)
			if relevant(instance) then
				dirty()
				watch(instance)
			end
		end),
		mapping.root.DescendantRemoving:Connect(function(instance)
			if relevant(instance) then
				dirty()
				unwatch(instance)
			end
		end),
	}
	for _, instance in ipairs(mapping.root:GetDescendants()) do
		watch(instance)
	end
end

local function scanModel(root, names, records, mapping)
	for _, child in ipairs(root:GetChildren()) do
		if #names == 0 and mapping and mapping.excluded and mapping.excluded[child.Name:lower()] then
			continue
		end
		if validName(child.Name) and child.Name:sub(1, 1) ~= "." then
			local childNames = appendName(names, child.Name)
			if child.ClassName == "Folder" then
				scanModel(child, childNames, records, mapping)
			elseif outputSuffix[child.ClassName] then
				check(child.Name ~= "init", "The name init is reserved for Rojo directory scripts")
				local children = child:GetChildren()
				local key = table.concat(childNames, "/"):lower()
				if records[key] and not (mapping and mapping.validating) then
					recordModelConflict(mapping, records[key].object, child, key)
				end
				add(records, childNames, {
					object = child,
					class = child.ClassName,
					source = child.Source,
					isInit = #children > 0,
				})
				scanModel(child, childNames, records, mapping)
			end
		end
	end
end

-- The on-disk journal stores SHA-256 rather than full script contents.
-- In-memory records still retain Source for conflict resolution and exports.
local function sourceHash(record)
	if not record then
		return nil
	end
	if type(record.hash) == "string" then
		return record.hash
	end
	if type(record.source) ~= "string" then
		return nil
	end
	record.hash = Filesystem:HashSource(record.source)
	check(type(record.hash) == "string" and #record.hash == 64, "Could not hash script source")
	return record.hash
end

local function same(a, b)
	if a == b then
		return true
	end
	if not a or not b or a.class ~= b.class then
		return false
	end
	if table.concat(a.names, "/") ~= table.concat(b.names, "/") then
		return false
	end
	if type(a.source) == "string" and type(b.source) == "string" then
		return a.source == b.source
	end
	local ah, bh = sourceHash(a), sourceHash(b)
	return ah ~= nil and ah == bh
end

local function modelParent(root, names)
	for index = 1, #names - 1 do
		local name = names[index]
		local child = root:FindFirstChild(name)
		if child then
			check(
				child.ClassName == "Folder" or outputSuffix[child.ClassName],
				"Source folder collides with instance " .. name
			)
		else
			child = Instance.new("Folder")
			child.Name = name
			child.Parent = root
		end
		root = child
	end
	return root
end

local function replaceModel(existing, parent, name, class, source)
	local replacement = Instance.new(class)
	replacement.Name = name
	if source ~= nil then
		replacement.Source = source
	end
	replacement.Parent = parent
	if existing then
		for _, child in ipairs(existing:GetChildren()) do
			child.Parent = replacement
		end
		existing:Destroy()
	end
end

local function applyModel(root, disk, model)
	if not disk then
		local object = model.object
		if #object:GetChildren() > 0 then
			replaceModel(object, object.Parent, object.Name, "Folder")
		else
			object:Destroy()
		end
		return
	end
	local name = disk.names[#disk.names]
	if model and model.class == disk.class then
		model.object.Name = name
		model.object.Source = disk.source
		return
	end

	local parent = modelParent(root, disk.names)
	local existing = model and model.object or parent:FindFirstChild(name)
	check(
		not existing or model or (disk.isInit and existing.ClassName == "Folder"),
		"Source file collides with instance " .. name
	)
	replaceModel(existing, parent, name, disk.class, disk.source)
end

local function applyDisk(root, disk, model)
	if disk then
		check(Filesystem:ReadFile(disk.path) == disk.source, "Source changed while syncing " .. disk.path)
	end
	if not model then
		check(Filesystem:DeleteFile(disk.path), "Could not remove " .. disk.path)
		return
	end

	if disk and disk.sourcemapped then
		check(
			disk.class == model.class and table.concat(disk.names, "/") == table.concat(model.names, "/"),
			"Update the sourcemap before renaming or reclassifying " .. disk.path
		)
		check(Filesystem:WriteFileAtomic(disk.path, model.source), "Could not write " .. disk.path)
		return
	end
	check(root, "Add a directory mapping in default.project.json before exporting a new source file")

	local names = table.clone(model.names)
	local name = table.remove(names)
	local useInit = model.isInit or (disk and disk.isInit)
	if useInit then
		table.insert(names, name)
		name = "init"
	end
	local parent = directory(root, names, true)
	local filename = name .. outputSuffix[model.class]
	if disk and disk.class == model.class and disk.isInit == (useInit == true) then
		check(
			table.concat(disk.names, "/") == table.concat(model.names, "/"),
			"Rename the existing source file on disk to change its spelling: " .. disk.path
		)
		check(Filesystem:WriteFileAtomic(disk.path, model.source), "Could not write " .. disk.path)
		return
	end

	local path = parent .. "/" .. filename
	check(not entries(parent)[filename:lower()], "Source path already exists: " .. path)
	check(Filesystem:WriteFileAtomic(path, model.source), "Could not write " .. path)
	if disk and not Filesystem:DeleteFile(disk.path) then
		Filesystem:DeleteFile(path)
		error("Could not replace " .. disk.path, 0)
	end
end

local function scanPair(mapping, mappedSources)
	local disk, model, mappedPaths = {}, {}, {}
	for _, source in pairs(mappedSources) do
		mappedPaths[source.path:lower()] = true
		local prefix = mapping.names
		local underMapping = #source.names > #prefix
		for index, name in ipairs(prefix) do
			if source.names[index] ~= name then
				underMapping = false
				break
			end
		end
		if underMapping and mapping.excluded and mapping.excluded[source.names[#prefix + 1]:lower()] then
			underMapping = false
		end
		if underMapping then
			local relative = table.move(source.names, #prefix + 1, #source.names, 1, {})
			add(disk, relative, table.clone(source))
		end
	end
	if mapping.pieces then
		mapping.path = directory(mapping.projectPath, mapping.pieces, false)
		scanDisk(mapping.path, {}, disk, mappedPaths, mapping.excluded)
	end
	if mapping.modelSnapshot and not mapping.modelDirty and os.clock() < (mapping.modelRefreshAt or 0) then
		model = mapping.modelSnapshot
	else
		scanModel(mapping.root, {}, model, mapping)
		mapping.modelSnapshot = model
		mapping.modelDirty = false
		mapping.modelRefreshAt = os.clock() + 60
		installModelObservers(mapping)
	end
	if not mapping.path then
		model = table.clone(model) -- Never prune records from the cached snapshot.
		-- A sourcemap-only project has no rule for emitting unmapped objects.
		for key in pairs(model) do
			if not disk[key] and not mapping.previous[key] then
				model[key] = nil
			end
		end
	end
	return disk, model
end

local function remember(mapping, key, record)
	if same(mapping.previous[key], record) then
		return
	end
	mapping.previous[key] = record
		and {
			names = record.names,
			class = record.class,
			source = record.source,
			hash = record.hash,
		}
	active.dirty = true
end

local function importSource(mapping, key, file, object)
	if object and object.object.Source ~= object.source then
		mapping.modelDirty = true
		return false
	end
	applyModel(mapping.root, file, object)
	remember(mapping, key, file)
	return true
end

local function reconcile(mapping, conflicts, mappedSources)
	mapping.settled = mapping.settled or {}
	local settled = mapping.settled
	local disk, model = scanPair(mapping, mappedSources)
	local keys, ordered = {}, {}
	for key in pairs(disk) do
		keys[key] = true
	end
	for key in pairs(model) do
		keys[key] = true
	end
	for key in pairs(mapping.previous) do
		keys[key] = true
	end
	for key in pairs(keys) do
		table.insert(ordered, key)
	end
	table.sort(ordered, function(a, b)
		return #a == #b and a < b or #a < #b
	end)

	-- Parents are applied before their children. Deletions run in reverse order.
	local removals = {}
	for _, key in ipairs(ordered) do
		local file, object = disk[key], model[key]
		local baseline = mapping.previous[key]
		local fresh = not settled[key]
		if fresh and mapping.recovering and file then
			if same(file, object) then
				remember(mapping, key, file)
			else
				importSource(mapping, key, file, object)
			end
		elseif fresh and mapping.opening and file and not same(file, object) then
			-- On opening a disk-backed project, the serialized .kine snapshot can
			-- be older than both the on-disk source and the sync journal. Always
			-- import the on-disk source here instead of overwriting external edits
			-- with a stale snapshot (including after a previous successful sync).
			importSource(mapping, key, file, object)
		elseif same(file, object) then
			if file and object.isInit and not file.isInit and not file.sourcemapped and not mapping.opening then
				applyDisk(mapping.path, file, object)
			end
			remember(mapping, key, file)
		elseif fresh and not mapping.initialized then
			if file then
				importSource(mapping, key, file, object)
			elseif mapping.path then
				applyDisk(mapping.path, nil, object)
				remember(mapping, key, object)
			end
		elseif same(file, baseline) then
			if object then
				applyDisk(mapping.path, file, object)
				remember(mapping, key, object)
			else
				table.insert(removals, { key = key, file = file })
			end
		elseif same(object, baseline) then
			if file then
				importSource(mapping, key, file, object)
			else
				table.insert(removals, { key = key, object = object })
			end
		else
			table.insert(conflicts, { mapping = mapping, key = key, file = file, object = object })
		end
		settled[key] = true
	end
	for index = #removals, 1, -1 do
		local removal = removals[index]
		-- A child conflict must survive a deletion of its ancestor.
		local blocked = false
		for _, conflict in ipairs(conflicts) do
			if conflict.mapping == mapping and conflict.key:sub(1, #removal.key + 1) == removal.key .. "/" then
				blocked = true
				break
			end
		end
		if not blocked then
			if removal.file then
				applyDisk(mapping.path, removal.file, nil)
				remember(mapping, removal.key, nil)
			else
				importSource(mapping, removal.key, nil, removal.object)
			end
		end
	end
	if not mapping.initialized then
		active.dirty = true
	end
	mapping.initialized = true
	mapping.opening = false
	mapping.recovering = false
end

local function configureSourcemap(project, sourcemap)
	local mappings = {}
	for _, node in ipairs(sourcemap.children or {}) do
		local ok, root = pcall(game.GetService, game, node.name)
		if ok and root then
			table.insert(mappings, {
				root = root,
				projectPath = project.Path,
				names = { node.name },
				id = "/" .. node.name .. "|sourcemap",
				previous = {},
				opening = true,
			})
		end
	end
	return mappings
end

local function configure(project, sourcemap, override, created)
	local sceneItem = pickScenes(allScenes())
	local folder = sceneItem.Folder
	local sceneDir = project.Path .. "/scenes/" .. folder
	local manifestPath = sceneDir .. "/default.project.json"
	local manifestEntry = nil
	if Filesystem:PathExists(sceneDir) then
		manifestEntry = entries(sceneDir)["default.project.json"]
	end
	local generated = manifestEntry == nil and override == nil
	local manifest
	if generated and sourcemap then
		return configureSourcemap(project, sourcemap)
	end
	if override then
		manifest = override
	elseif generated then
		manifest = generatedSceneManifest(project.Name, folder)
	else
		check(manifestEntry.Type == "File", "Expected a regular default.project.json file")
		manifestPath = sceneDir .. "/" .. manifestEntry.Name
		manifest =
			HttpService:JSONDecode(check(Filesystem:ReadFile(manifestPath), "Could not read default.project.json"))
	end
	check(type(manifest) == "table" and type(manifest.tree) == "table", "Missing Rojo project tree")
	check(
		not manifest.globIgnorePaths or next(manifest.globIgnorePaths) == nil,
		"Source sync does not support globIgnorePaths"
	)
	check(manifest.emitLegacyScripts ~= false, "Source sync requires legacy script classes")

	local mappings = {}
	local function visit(node, root, names)
		local relative = node["$path"]
		if relative then
			check(type(relative) == "string", "Expected a relative directory in $path")
			local pieces = string.split(relative:gsub("\\", "/"), "/")
			check(root ~= game, "Map source directories under a DataModel service")
			local path = directory(project.Path, pieces, generated or (pieces[1] == "scenes" and pieces[2] == folder))
			local folded = path:lower()
			for _, mapping in ipairs(mappings) do
				local existing = mapping.path:lower()
				check(
					folded ~= existing
						and folded:sub(1, #existing + 1) ~= existing .. "/"
						and existing:sub(1, #folded + 1) ~= folded .. "/",
					"Overlapping source paths"
				)
			end
			local excluded = {}
			for name in pairs(node) do
				if name:sub(1, 1) ~= "$" then
					excluded[name:lower()] = true
				end
			end
			table.insert(mappings, {
				root = root,
				path = path,
				excluded = excluded,
				projectPath = project.Path,
				pieces = pieces,
				names = names,
				id = folder .. "|/" .. table.concat(names, "/") .. "|" .. table.concat(pieces, "/"),
				previous = {},
				opening = true,
			})
		end
		for name, child in pairs(node) do
			if name:sub(1, 1) ~= "$" then
				check(type(child) == "table", "Invalid project node " .. name)
				local target = root:FindFirstChild(name)
				if root == game then
					local ok, service = pcall(game.GetService, game, name)
					if ok then
						target = service
					end
				end
				if not target and child["$className"] == "Folder" then
					target = Instance.new("Folder")
					target.Name = name
					target.Parent = root
					if created then
						table.insert(created, target)
					end
				end
				check(target, "Source mapping target does not exist: " .. name)
				visit(child, target, appendName(names, name))
			end
		end
	end
	visit(manifest.tree, game, {})
	if #mappings == 0 and sourcemap then
		return configureSourcemap(project, sourcemap)
	end
	return mappings, generated and manifestPath or nil, manifest
end

local function manifestFor(project)
	local folder = pickScenes(allScenes()).Folder
	local relative = sceneManifestRel(folder)
	local dirAbs = project.Path .. "/scenes/" .. folder
	check(Filesystem:PathExists(dirAbs), "Source mappings require a per-scene default.project.json (" .. relative .. ")")
	local entry = entries(dirAbs)["default.project.json"]
	check(entry and entry.Type == "File", "Source mappings require a per-scene default.project.json (" .. relative .. ")")
	local path = dirAbs .. "/" .. entry.Name
	local original = Filesystem:ReadFile(path)
	check(type(original) == "string", "Could not read default.project.json")
	local manifest = HttpService:JSONDecode(original)
	check(type(manifest) == "table" and type(manifest.tree) == "table", "Invalid project tree")
	return manifest, path, original
end

local function pathContains(parent, child)
	parent, child = parent:gsub("\\", "/"):lower(), child:gsub("\\", "/"):lower()
	return parent == child or child:sub(1, #parent + 1) == parent .. "/"
end

local function folderPieces(project, path)
	local root = project.Path:gsub("\\", "/"):gsub("/+$", "")
	path = path:gsub("\\", "/"):gsub("/+$", "")
	check(path:sub(1, #root + 1):lower() == root:lower() .. "/", "Select a folder inside the current project")
	local pieces = string.split(path:sub(#root + 2), "/")
	for _, piece in ipairs(pieces) do
		check(validName(piece) and piece:sub(1, 1) ~= ".", "Invalid source folder " .. piece)
	end
	return pieces, directory(project.Path, pieces, false)
end

Sync.services = serviceNames

function Sync.mappedPath(chain)
	if not active then
		return nil
	end
	local ok, manifest = pcall(manifestFor, active.project)
	local node = ok and manifest.tree or nil
	for _, name in ipairs(chain) do
		node = type(node) == "table" and node[name] or nil
	end
	return type(node) == "table" and node["$path"] or nil
end

function Sync.servicePath(serviceName)
	return Sync.mappedPath({ serviceName })
end

function Sync.activeManifestRelPath()
	if not active then
		return "default.project.json"
	end
	return sceneManifestRel(pickScenes(allScenes()).Folder)
end

local function validateNewMapping(mapping)
	local disk, model = {}, {}
	scanDisk(mapping.path, {}, disk, {}, mapping.excluded)
	scanModel(mapping.root, {}, model, { excluded = mapping.excluded, validating = true })
	for key, file in pairs(disk) do
		local existing = model[key]
		check(not existing or same(file, existing), "Source conflict at " .. table.concat(mapping.names, ".") .. "." .. table.concat(file.names, ".") .. "; resolve the differing sources first")
		local parent = mapping.root
		for index, name in ipairs(file.names) do
			local child = parent:FindFirstChild(name)
			if not child then
				break
			end
			if index == #file.names then
				check(existing or (file.isInit and child.ClassName == "Folder"), "Source collides with existing instance " .. name)
			else
				check(child.ClassName == "Folder" or outputSuffix[child.ClassName], "Source folder collides with existing instance " .. name)
			end
			parent = child
		end
	end
end

local function journalPath()
	return active.project.Path .. "/.kinemium-sync.json"
end

local function saveJournal()
	if not active.dirty or not active.mappings then
		return
	end
	local scenesById = {}
	if active.sceneFoldersById then
		for id, info in pairs(active.sceneFoldersById) do
			scenesById[id] = { name = info.name, folder = info.folder }
		end
	end
	local saved = { formatVersion = 4, paused = active.paused, disabled = active.disabled == true, scenes = scenesById, mappings = {} }
	if active.journalExtra then
		for id, state in pairs(active.journalExtra) do
			saved.mappings[id] = state
		end
	end
	for _, mapping in ipairs(active.mappings) do
		if mapping.initialized then
			local compact = {}
			for key, record in pairs(mapping.previous) do
				compact[key] = {
					names = record.names,
					class = record.class,
					hash = sourceHash(record),
				}
			end
			saved.mappings[mapping.id] = compact
		end
	end
	check(Filesystem:WriteFileAtomic(journalPath(), HttpService:JSONEncode(saved)), "Could not save source sync state")
	active.dirty = false
end

local function readJournal(mappings)
	local state = Filesystem:ReadFile(journalPath())
	if not state then
		return
	end
	local decoded, saved = pcall(HttpService.JSONDecode, HttpService, state)
	if not decoded or type(saved) ~= "table" or type(saved.mappings) ~= "table" then
		check(active.recovering, "Invalid source sync state")
		active.dirty = true
		return
	end
	active.paused = saved.paused == true
	active.disabled = saved.disabled == true
	active.journalVersion = type(saved.formatVersion) == "number" and saved.formatVersion or 1
	-- Transparently upgrade older journals (v1 embeds full script bodies).
	if saved.formatVersion ~= 4 then
		active.dirty = true
	end
	if type(saved.scenes) == "table" then
		active.sceneFoldersById = active.sceneFoldersById or {}
		for id, info in pairs(saved.scenes) do
			if type(info) == "table" and type(info.folder) == "string" then
				active.sceneFoldersById[tostring(id)] = { name = info.name, folder = info.folder }
			end
		end
	end
	local wanted = {}
	for _, mapping in ipairs(mappings) do
		wanted[mapping.id] = true
		local legacyId = string.match(mapping.id, "^[^|]*|(/.*)$")
		if legacyId then
			wanted[legacyId] = true
		end
		local previous = saved.mappings[mapping.id]
		if previous == nil then
			previous = legacyId and saved.mappings[legacyId] or nil
		end
		if type(previous) == "table" then
			if not active.recovering then
				mapping.previous = previous
				mapping.initialized = true
			end
		end
	end
	active.journalExtra = {}
	for id, state in pairs(saved.mappings) do
		if not wanted[id] then
			active.journalExtra[id] = state
		end
	end
end

function Sync.stop()
	stopPolling()
	if active and active.mappings then
		for _, mapping in ipairs(active.mappings) do
			clearModelConflict(mapping)
			disposeModelObservers(mapping)
		end
	end
	active = nil
end

local function refreshSceneFoldersById(scenes)
	active.sceneFoldersById = active.sceneFoldersById or {}
	for _, item in ipairs(scenes) do
		if item.Id ~= nil then
			local id = tostring(item.Id)
			local known = active.sceneFoldersById[id]
			if known then
				known.name = item.Name
				known.folder = item.Folder
			else
				active.sceneFoldersById[id] = { name = item.Name, folder = item.Folder }
			end
		end
	end
end

local function handleSceneRenames(scenes)
	if not active.sceneFoldersById then
		local rawJournal = Filesystem:ReadFile(active.project.Path .. "/.kinemium-sync.json")
		if type(rawJournal) == "string" then
			local decoded, saved = pcall(HttpService.JSONDecode, HttpService, rawJournal)
			if decoded and type(saved) == "table" and type(saved.scenes) == "table" then
				active.sceneFoldersById = {}
				for id, info in pairs(saved.scenes) do
					if type(info) == "table" and type(info.folder) == "string" then
						active.sceneFoldersById[tostring(id)] = { name = info.name, folder = info.folder }
					end
				end
			end
		end
	end
	if not active.sceneFoldersById then
		return
	end
	for _, item in ipairs(scenes) do
		if item.Id == nil then
			continue
		end
		local known = active.sceneFoldersById[tostring(item.Id)]
		if known and known.folder ~= item.Folder then
			local oldAbs = active.project.Path .. "/scenes/" .. known.folder
			local newAbs = active.project.Path .. "/scenes/" .. item.Folder
			if Filesystem:PathExists(oldAbs) and not Filesystem:PathExists(newAbs) then
				local ok, message = pcall(function()
					local newDir = directory(active.project.Path, { "scenes", item.Folder }, true)
					for _, entry in pairs(entries(oldAbs)) do
						check(movePathInto(oldAbs .. "/" .. entry.Name, newDir), "Could not move " .. entry.Name .. " into the renamed scene folder")
					end
					deleteFolderBestEffort(oldAbs)
					local manifestPath = newDir .. "/default.project.json"
					if Filesystem:PathExists(manifestPath) then
						local decoded, manifest = pcall(HttpService.JSONDecode, HttpService, Filesystem:ReadFile(manifestPath))
						if decoded and type(manifest) == "table" and type(manifest.tree) == "table" then
							local oldPrefix = "scenes/" .. known.folder .. "/"
							local newPrefix = "scenes/" .. item.Folder .. "/"
							local function rewrite(node)
								if type(node) ~= "table" then
									return
								end
								if type(node["$path"]) == "string" and string.sub(node["$path"], 1, #oldPrefix) == oldPrefix then
									node["$path"] = newPrefix .. string.sub(node["$path"], #oldPrefix + 1)
								end
								for name, child in pairs(node) do
									if type(name) == "string" and name:sub(1, 1) ~= "$" then
										rewrite(child)
									end
								end
							end
							rewrite(manifest.tree)
							check(Filesystem:WriteFileAtomic(manifestPath, HttpService:JSONEncode(manifest)), "Could not update the renamed scene manifest")
						end
					end
					local journalAbs = active.project.Path .. "/.kinemium-sync.json"
					local rawJournal = Filesystem:ReadFile(journalAbs)
					if type(rawJournal) == "string" then
						local decoded, saved = pcall(HttpService.JSONDecode, HttpService, rawJournal)
						if decoded and type(saved) == "table" and type(saved.mappings) == "table" then
							local remapped = {}
							local oldSegment = "scenes/" .. escapePattern(known.folder) .. "/"
							local newSegment = "scenes/" .. item.Folder .. "/"
							for id, state in pairs(saved.mappings) do
								local newId = id
								local prefix = string.match(id, "^([^|]*)|")
								if prefix == known.folder then
									newId = string.gsub(id, "^[^|]*|", item.Folder .. "|")
									newId = string.gsub(newId, oldSegment, newSegment)
								end
								remapped[newId] = state
							end
							saved.mappings = remapped
							if type(saved.scenes) == "table" and type(saved.scenes[tostring(item.Id)]) == "table" then
								saved.scenes[tostring(item.Id)] = { name = item.Name, folder = item.Folder }
							end
							pcall(function()
								Filesystem:WriteFileAtomic(journalAbs, HttpService:JSONEncode(saved))
							end)
						end
					end
				end)
				if ok then
					if active.journalExtra then
						local remappedExtra = {}
						local oldSegment = "scenes/" .. escapePattern(known.folder) .. "/"
						for id, state in pairs(active.journalExtra) do
							local newId = id
							local prefix = string.match(id, "^([^|]*)|")
							if prefix == known.folder then
								newId = string.gsub(id, "^[^|]*|", item.Folder .. "|")
								newId = string.gsub(newId, oldSegment, "scenes/" .. item.Folder .. "/")
							end
							remappedExtra[newId] = state
						end
						active.journalExtra = remappedExtra
					end
					known.folder = item.Folder
					known.name = item.Name
					active.dirty = true
					UI.toast("project-sync", {
						type = "success",
						title = "Scene folder renamed",
						message = item.Folder .. " syncs from scenes/" .. item.Folder .. ".",
						duration = 6,
					})
				else
					UI.toast("project-sync", {
						type = "warning",
						title = "Could not rename scene sync folder",
						message = tostring(message) .. " The old folder was kept.",
						duration = 8,
					})
				end
			elseif Filesystem:PathExists(oldAbs) and Filesystem:PathExists(newAbs) then
				UI.toast("project-sync", {
					type = "warning",
					title = "Both old and renamed scene folders exist",
					message = "scenes/" .. known.folder .. " and scenes/" .. item.Folder .. " both exist; syncing with the new folder.",
					duration = 8,
				})
			end
		end
	end
end

local function ensureSceneFolders(scenes, sourcemapPresent)
	if sourcemapPresent and not Filesystem:PathExists(active.project.Path .. "/scenes") then
		return
	end
	if not Filesystem:PathExists(active.project.Path .. "/default.project.json") then
		local ok, message = pcall(function()
			check(
				Filesystem:WriteFileAtomic(
					active.project.Path .. "/default.project.json",
					HttpService:JSONEncode(rootMarkerManifest(active.project.Name))
				),
				"Could not write the root project marker"
			)
		end)
		if not ok then
			UI.toast("project-sync", {
				type = "warning",
				title = "Could not write project marker",
				message = tostring(message),
				duration = 8,
			})
		end
	end
	for _, item in ipairs(scenes) do
		if item.Folder == active.sceneFolder then
			continue
		end
		local ok, message = pcall(function()
			local sceneDir = directory(active.project.Path, { "scenes", item.Folder }, true)
			if not entries(sceneDir)["default.project.json"] then
				check(
					Filesystem:WriteFileAtomic(
						sceneDir .. "/default.project.json",
						HttpService:JSONEncode(generatedSceneManifest(active.project.Name, item.Folder))
					),
					"Could not write the scene manifest for " .. item.Folder
				)
			end
			for _, entry in ipairs(collectManifestPaths(generatedSceneManifest(active.project.Name, item.Folder).tree)) do
				directory(active.project.Path, string.split(entry.rel, "/"), true)
			end
		end)
		if not ok then
			UI.toast("project-sync", {
				type = "warning",
				title = "Could not prepare scene folder",
				message = item.Folder .. ": " .. tostring(message),
				duration = 8,
			})
		end
	end
end

local function runStep()
	local state = active
	if not active then
		return true
	end
	if active.migrating then
		return true
	end
	if active.disabled then
		return true
	end
	local ok, message = pcall(function()
		local sourcemap = readSourcemap(active.project.Path)
		local scenes = allScenes()
		local folder = pickScenes(scenes).Folder
		local signatureParts = {}
		for _, item in ipairs(scenes) do
			table.insert(signatureParts, item.Folder)
		end
		local signature = table.concat(signatureParts, ",")

		if active.sceneSignature ~= signature then
			handleSceneRenames(scenes)
			if active.mappings and active.sceneFolder ~= folder then
				for _, mapping in ipairs(active.mappings) do
					clearModelConflict(mapping)
					disposeModelObservers(mapping)
				end
				active.mappings = nil
				active.manifest = nil
				active.manifestPath = nil
				active.conflicts = {}
			end
			active.sceneSignature = signature
			active.sceneCount = #scenes
			refreshSceneFoldersById(scenes)
		end
		if active.mappings and active.sceneFolder ~= folder then
			for _, mapping in ipairs(active.mappings) do
				clearModelConflict(mapping)
				disposeModelObservers(mapping)
			end
			active.mappings = nil
			active.manifest = nil
			active.manifestPath = nil
			active.conflicts = {}
		end
		active.sceneFolder = folder

		if not active.mappings then
			local plan = planMigration(active.project, sourcemap ~= nil, false)
			if plan then
				local migrated, migrateMessage = executeMigrationPlan(active.project, plan)
				if not migrated then
					error(migrateMessage, 0)
				end
			end
			local configured, mappings, manifestPath, manifest = pcall(configure, active.project, sourcemap)
			if not configured then
				-- Rojo can describe explicit files and filters that directory
				-- sync cannot infer. Use its resolved file paths when available.
				check(sourcemap, mappings)
				mappings = configureSourcemap(active.project, sourcemap)
			end
			readJournal(mappings)
			for _, mapping in ipairs(mappings) do
				mapping.recovering = active.recovering
			end
			active.mappings, active.manifestPath, active.manifest = mappings, manifestPath, manifest
		end
		if active.paused then
			return
		end
		active.seenFiles = {}
		local mappedSources = scanSourcemap(active.project.Path, sourcemap)
		local conflicts = {}
		local blockingError
		for _, mapping in ipairs(active.mappings) do
			if mapping.invalidModel and os.clock() >= mapping.conflictRetryAt then
				-- Safety retry if an engine path changed without firing an event.
				clearModelConflict(mapping)
			end
			if mapping.invalidModel then
				blockingError = blockingError or mapping.conflictMessage
				continue
			end
			local success, err = pcall(reconcile, mapping, conflicts, mappedSources)
			if not success then
				if not mapping.invalidModel then
					error(err, 0)
				end
				blockingError = blockingError or mapping.conflictMessage
			end
		end
		active.conflicts = conflicts
		-- Drop deleted/renamed files so stale sources cannot leak across scans.
		for path in pairs(active.fileCache) do
			if not active.seenFiles[path] then
				active.fileCache[path] = nil
			end
		end
		if active.manifestPath then
			check(
				not Filesystem:PathExists(active.manifestPath),
				"default.project.json appeared while configuring sync"
			)
			check(
				Filesystem:WriteFileAtomic(active.manifestPath, HttpService:JSONEncode(active.manifest)),
				"Could not write default.project.json"
			)
			active.manifestPath = nil
		end
		ensureSceneFolders(scenes, sourcemap ~= nil)
		saveJournal()
		if blockingError then
			error(blockingError, 0)
		end
		check(#conflicts == 0, tostring(#conflicts) .. " source conflicts. Open File > Sync Conflicts to review.")
	end)
	if active ~= state then
		return false
	end
	if not ok and message ~= active.error then
		UI.toast(
			"project-sync",
			{ type = "error", title = "Project source sync", message = tostring(message), duration = 8 }
		)
	end
	active.error = not ok and message or nil
	return ok
end

function Sync.step()
	while stepThread do
		task.wait()
	end
	stepThread, stepState = coroutine.running(), active
	local ok, result = pcall(runStep)
	stepThread, stepState = nil, nil
	if not ok then
		error(result, 0)
	end
	return result
end

local function commitMappings(state, manifest, manifestPath, original, created, committed)
	local mappings = configure(state.project, nil, manifest, created)
	check(#mappings > 0 or not readSourcemap(state.project.Path), "Remove or regenerate sourcemap.json before removing the last directory mapping")
	local oldById = {}
	for _, mapping in ipairs(state.mappings) do
		oldById[mapping.id] = mapping
	end
	for _, mapping in ipairs(mappings) do
		local oldMapping = oldById[mapping.id]
		if not oldMapping then
			validateNewMapping(mapping)
		elseif mapping.excluded then
			for name in pairs(mapping.excluded) do
				if not (oldMapping.excluded and oldMapping.excluded[name]) then
					scanDisk(mapping.path, {}, {}, {}, mapping.excluded)
					break
				end
			end
		end
	end

	check(active == state and Filesystem:ReadFile(manifestPath) == original, "Project mapping changed while editing")
	check(Filesystem:WriteFileAtomic(manifestPath, HttpService:JSONEncode(manifest)), "Could not save default.project.json")
	committed.value = true
	for index, mapping in ipairs(mappings) do
		local oldMapping = oldById[mapping.id]
		if oldMapping and oldMapping.root == mapping.root then
			oldById[mapping.id] = nil
			oldMapping.excluded = mapping.excluded
			clearModelConflict(oldMapping)
			for key in pairs(oldMapping.previous) do
				if mapping.excluded and mapping.excluded[key:match("^[^/]+")] then
					oldMapping.previous[key] = nil
				end
			end
			mappings[index] = oldMapping
		end
	end
	for _, mapping in pairs(oldById) do
		clearModelConflict(mapping)
		disposeModelObservers(mapping)
	end
	state.mappings = mappings
	state.manifest = manifest
	state.manifestPath = nil
	local retained = {}
	for _, conflict in ipairs(state.conflicts) do
		if table.find(mappings, conflict.mapping) then
			table.insert(retained, conflict)
		end
	end
	state.conflicts = retained
	state.dirty = true
end

local function changeMappings(callback)
	if not active or not active.mappings then
		return false, "Open a project and wait for source sync to initialize."
	end
	local state = active
	local created, committed = {}, { value = false }
	local ok, message = pcall(function()
		callback(state, created, committed)
	end)
	if not ok then
		if not committed.value then
			for index = #created, 1, -1 do
				created[index]:Destroy()
			end
		end
		return false, tostring(message)
	end
	if state.paused then
		local saved, err = pcall(saveJournal)
		return true, saved and "Mapping saved; resume source sync to apply it." or ("Mapping saved, but the sync journal could not be updated: " .. tostring(err))
	end
	local synced = Sync.step()
	return true, synced and "Folder mappings saved and synced." or "Mapping saved; review source sync conflicts or errors."
end

function Sync.mapFolder(path, serviceName, asChild, expectedPrevious)
	return changeMappings(function(state, created, committed)
		check(table.find(Sync.services, serviceName), "Unsupported source mapping service")
		local service = game:GetService(serviceName)
		check(service ~= nil, "Service unavailable: " .. serviceName)
		local pieces, realPath = folderPieces(state.project, path)
		local relative = table.concat(pieces, "/")
		local manifest, manifestPath, original = manifestFor(state.project)
		local serviceNode = manifest.tree[serviceName]
		check(serviceNode == nil or type(serviceNode) == "table", "Invalid service node")
		serviceNode = serviceNode or {}
		manifest.tree[serviceName] = serviceNode
		local node = serviceNode
		local names = {serviceName}
		if asChild then
			local name = pieces[#pieces]
			check(name:sub(1, 1) ~= "$", "Folder name cannot begin with a Rojo metadata prefix")
			local existing = service:FindFirstChild(name)
			check(not existing or existing.ClassName == "Folder", "Destination is not a Folder: " .. name)
			node = serviceNode[name] or {["$className"] = "Folder"}
			check(type(node) == "table" and (node["$className"] == nil or node["$className"] == "Folder"), "Destination node is not a Folder")
			serviceNode[name] = node
			table.insert(names, name)
		end
		local old = node["$path"]
		if old == relative then
			return
		end
		if old ~= nil then
			check(not asChild and old == expectedPrevious, "Destination already maps to " .. tostring(old) .. ". Confirm replacement or choose a named folder.")
		end
		node["$path"] = relative
		local sourcemap = readSourcemap(state.project.Path)
		if sourcemap then
			local priorPath = old and directory(state.project.Path, string.split(old:gsub("\\", "/"), "/"), false)
			for _, source in pairs(scanSourcemap(state.project.Path, sourcemap)) do
				check(not (priorPath and pathContains(priorPath, source.path)) and not pathContains(realPath, source.path),
					"Regenerate or remove sourcemap.json before remapping a directory already represented in it.")
			end
		end
		commitMappings(state, manifest, manifestPath, original, created, committed)
	end)
end

function Sync.status()
	local manifestRel = nil
	local formatVersion = active and active.journalVersion or nil
	if active and active.sceneFolder then
		manifestRel = sceneManifestRel(active.sceneFolder)
		if active.project and Filesystem:PathExists(active.project.Path .. "/" .. manifestRel) then
			formatVersion = 4
		end
	end
	return {
		active = active ~= nil,
		ready = active ~= nil and active.mappings ~= nil,
		paused = active ~= nil and active.paused,
		error = active and active.error,
		conflicts = active and #active.conflicts or 0,
		projectPath = active and active.project.Path,
		disabled = active ~= nil and active.disabled == true,
		activeScene = active and active.sceneFolder or nil,
		sceneCount = active and active.sceneCount or 0,
		formatVersion = formatVersion,
		manifestRel = manifestRel,
	}
end

function Sync.getMappings()
	if not active then
		return {}, "No active project."
	end
	local ok, result = pcall(function()
		local folder = pickScenes(allScenes()).Folder
		local manifest = manifestFor(active.project)
		local mappings = {}
		local function visit(node, names)
			if type(node) ~= "table" then return end
			if type(node["$path"]) == "string" then
				table.insert(mappings, { names = names, path = node["$path"], projectPath = active.project.Path, folder = folder })
			end
			for name, child in pairs(node) do
				if type(name) == "string" and name:sub(1, 1) ~= "$" then
					visit(child, appendName(names, name))
				end
			end
		end
		visit(manifest.tree, {})
		table.sort(mappings, function(a, b)
			return table.concat(a.names, ".") < table.concat(b.names, ".")
		end)
		return mappings
	end)
	if not ok then
		return {}, tostring(result)
	end
	return result
end

function Sync.editMapping(entry, newPath)
	return changeMappings(function(state, created, committed)
		check(entry.projectPath == state.project.Path, "This project is no longer open.")
		check(
			not (entry.folder and state.sceneFolder) or entry.folder == state.sceneFolder,
			"This mapping list is for a different scene. Refresh it."
		)
		local manifest, manifestPath, original = manifestFor(state.project)
		local node = manifest.tree
		for _, name in ipairs(entry.names) do
			node = node[name]
			check(type(node) == "table", "Mapping no longer exists.")
		end
		check(node["$path"] == entry.path, "Mapping changed. Refresh the mapping list.")
		local oldPath = state.project.Path .. "/" .. entry.path
		local relative, realPath
		if newPath ~= nil then
			local pieces
			pieces, realPath = folderPieces(state.project, state.project.Path .. "/" .. newPath)
			relative = table.concat(pieces, "/")
			if relative == entry.path then return end
		end
		local sourcemap = readSourcemap(state.project.Path)
		if sourcemap then
			for _, source in pairs(scanSourcemap(state.project.Path, sourcemap)) do
				check(not pathContains(oldPath, source.path) and not (realPath and pathContains(realPath, source.path)),
					"Regenerate or remove sourcemap.json before changing this mapping.")
			end
		end
		node["$path"] = relative
		commitMappings(state, manifest, manifestPath, original, created, committed)
	end)
end

function Sync.syncNow()
	if not active then
		return false, "No active project."
	end
	if active.disabled then
		return false, "Source sync is disabled for this project."
	end
	if active.paused then
		return false, "Source sync is paused. Resume it first."
	end
	local ok = Sync.step()
	return ok, ok and "Source sync completed." or tostring(active.error or "Source sync failed.")
end


function Sync.migrationSummary()
	if not active then
		return nil, true
	end
	local plan = planMigration(active.project, readSourcemap(active.project.Path) ~= nil, true)
	if not plan then
		return nil, false
	end
	if plan.error then
		return plan.error, true
	end
	local lines = {}
	for _, move in ipairs(plan.moves) do
		table.insert(lines, move.fromRel .. " -> " .. move.toRel)
	end
	for _, conflict in ipairs(plan.conflicts) do
		table.insert(lines, "Conflict: " .. conflict)
	end
	for _, leftover in ipairs(plan.leftBehind) do
		table.insert(lines, "Left in place: " .. leftover)
	end
	if #lines == 0 then
		return "Mappings move into per-scene manifests under scenes/. No folders need to move.", false
	end
	return table.concat(lines, "\n"), false
end

function Sync.migrateToSceneFormat()
	if not active then
		return false, "No active project.", {}
	end
	if active.migrating then
		return false, "Sync format migration is already running.", {}
	end
	if active.disabled then
		return false, "Source sync is disabled for this project. Enable it to migrate.", {}
	end
	local plan = planMigration(active.project, readSourcemap(active.project.Path) ~= nil, true)
	if not plan then
		return true, "This project already uses the per-scene sync format.", {}
	end
	active.migrating = true
	stopPolling()
	if active.mappings then
		for _, mapping in ipairs(active.mappings) do
			clearModelConflict(mapping)
			disposeModelObservers(mapping)
		end
	end
	local ok, message, report = executeMigrationPlan(active.project, plan)
	active.migrating = false
	active.mappings = nil
	active.manifest = nil
	active.manifestPath = nil
	active.conflicts = {}
	active.dirty = true
	active.sceneSignature = nil
	if not active.paused then
		local stepped = Sync.step()
		schedulePoll()
		if stepped then
			return ok, message, report
		end
		return false, message .. " (then sync needs attention: " .. tostring(active.error) .. ")", report
	end
	return ok, message, report
end

local function writeSyncFlags()
	local path = journalPath()
	local saved = { formatVersion = 4, mappings = {}, scenes = {} }
	local raw = Filesystem:ReadFile(path)
	if type(raw) == "string" then
		local decoded, existing = pcall(HttpService.JSONDecode, HttpService, raw)
		if decoded and type(existing) == "table" then
			saved = existing
		end
	end
	saved.formatVersion = 4
	saved.disabled = active.disabled == true
	saved.paused = active.paused == true
	if type(saved.mappings) ~= "table" then
		saved.mappings = {}
	end
	if type(saved.scenes) ~= "table" then
		saved.scenes = {}
	end
	check(Filesystem:WriteFileAtomic(path, HttpService:JSONEncode(saved)), "Could not save source sync settings")
end

function Sync.isDisabled()
	return active ~= nil and active.disabled == true
end

function Sync.setDisabled(disabled)
	if not active then
		return false
	end
	if disabled == (active.disabled == true) then
		return true
	end
	active.disabled = disabled
	if disabled then
		active.paused = true
		stopPolling()
		if active.mappings then
			for _, mapping in ipairs(active.mappings) do
				clearModelConflict(mapping)
				disposeModelObservers(mapping)
			end
			active.mappings = nil
			active.manifest = nil
			active.manifestPath = nil
		end
		active.conflicts = {}
	else
		active.paused = false
	end
	active.dirty = false
	local ok, message = pcall(writeSyncFlags)
	if not ok then
		UI.toast(
			"project-sync",
			{ type = "error", title = "Could not save sync settings", message = tostring(message), duration = 8 }
		)
		return false
	end
	if not disabled then
		Sync.step()
		schedulePoll()
	end
	return true
end

function Sync.setPaused(paused)
	if not active then
		return false
	end
	if active.disabled then
		return false
	end
	active.paused = paused
	stopPolling()
	active.dirty = true
	local ok, message = pcall(saveJournal)
	if not ok then
		UI.toast(
			"project-sync",
			{ type = "error", title = "Could not save sync settings", message = tostring(message), duration = 8 }
		)
	end
	if not paused then
		Sync.step()
		schedulePoll()
	end
	return ok
end

function Sync.isPaused()
	return active ~= nil and active.paused
end

function Sync.getConflicts()
	return active and active.conflicts or {}
end

function Sync.resolve(conflict, choice)
	if not active then
		return false, "This project is no longer open."
	end
	local currentIndex
	for index, current in ipairs(active.conflicts) do
		if current.mapping == conflict.mapping and current.key == conflict.key then
			currentIndex = index
			break
		end
	end
	if not currentIndex then
		return false, "This conflict is no longer current."
	end
	local ok, message = pcall(function()
		local mapping, key = conflict.mapping, conflict.key
		local sourcemap = readSourcemap(active.project.Path)
		local disk, model = scanPair(mapping, scanSourcemap(active.project.Path, sourcemap))
		local file, object = disk[key], model[key]
		check(
			same(file, conflict.file) and same(object, conflict.object),
			"The sources changed. Review the current conflict before resolving it."
		)
		if choice == "disk" then
			applyModel(mapping.root, file, object)
			remember(mapping, key, file)
		else
			applyDisk(mapping.path, file, object)
			remember(mapping, key, object)
		end
		table.remove(active.conflicts, currentIndex)
		saveJournal()
	end)
	if not active.paused then
		Sync.step()
	end
	return ok, message
end

function Sync.start(project, nextHeartbeat)
	if not Sync.available then
		return true
	end
	Sync.stop()
	active = {
		project = project,
		paused = false,
		conflicts = {},
		recovering = not Filesystem:PathExists(project.Path .. "/autosave.kine"),
		fileCache = {},
		seenFiles = {},
	}
	local rawState = Filesystem:ReadFile(project.Path .. "/.kinemium-sync.json")
	if type(rawState) == "string" then
		local decoded, saved = pcall(HttpService.JSONDecode, HttpService, rawState)
		if decoded and type(saved) == "table" and saved.disabled == true then
			active.disabled = true
			active.paused = true
		end
	end
	if active.disabled then
		return true
	end

	-- Editor bootstrap can run before the .kine scene deserializes. Never
	-- reconcile with an empty world: an older in-memory source could otherwise
	-- overwrite changes made on disk before project startup.
	if nextHeartbeat then
		bootstrapConnection = RunService.Heartbeat:Connect(function()
			bootstrapConnection:Disconnect()
			bootstrapConnection = nil
			if active and not active.paused then
				task.spawn(function()
					local ok, err = pcall(Sync.step)
					if not ok then
						warn("Project sync bootstrap failed: " .. tostring(err))
					end
					schedulePoll()
				end)
			end
		end)
		return true
	end
	local result = Sync.step()
	schedulePoll()
	return result
end

return Sync
