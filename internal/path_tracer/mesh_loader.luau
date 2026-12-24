local Gltf = require("@internal/path_tracer/gltf")
local Util = require("@internal/path_tracer/util")

local read = Util.read

local CACHE_FOLDERS = {
	{ "^(/home/[^/]+)/", "/.cache/kinemium-assets/" },
	{ "^(/root)/", "/.cache/kinemium-assets/" },
	{ "^(/Users/[^/]+)/", "/Library/Caches/kinemium-assets/" },
	{ "^(%a:[/\\]Users[/\\][^/\\]+)[/\\]", "/AppData/Local/kinemium-assets/" },
}
local DEFAULT_MATERIAL = {
	Color = { 0.6, 0.6, 0.6, 1 },
	Metallic = 0,
	Roughness = 1,
	Cutoff = 0,
	DoubleSided = true,
}

local cache = {}
local warned = {}
local paths = {}
local projects = nil

local MeshLoader = {}

local function readFile(path)
	local ok, text = pcall(function()
		return game:GetService("Filesystem"):ReadFile(path)
	end)
	return if ok and type(text) == "string" then text else nil
end

local function fileVersion(path)
	local ok, version = pcall(function()
		return game:GetService("Filesystem"):GetFileVersion(path)
	end)
	return if ok and type(version) == "string" then version else nil
end

local function projectPaths()
	if projects then
		return projects
	end
	local found = {}
	pcall(function()
		local project = game:GetService("Project"):GetActiveProject()
		if project then
			found[1] = project.Path
		end
	end)
	pcall(function()
		for _, project in ipairs(game:GetService("Project"):GetProjects()) do
			found[#found + 1] = project.Path
		end
	end)
	projects = found
	return found
end

local function assetFile(id)
	for _, path in ipairs(projectPaths()) do
		for _, folder in ipairs(CACHE_FOLDERS) do
			local home = string.match(path, folder[1])
			if home then
				local base = home .. folder[2] .. id
				for _, candidate in ipairs({ base .. ".glb", base .. "/" .. id .. ".gltf", base .. ".gltf" }) do
					if fileVersion(candidate) then
						return candidate
					end
				end
			end
		end
	end
	return nil
end

local function localPath(id)
	if string.sub(id, 1, 12) == "kineasset://" then
		return assetFile(string.sub(id, 13))
	elseif string.sub(id, 1, 10) == "project://" then
		local root = projectPaths()[1]
		return if root then root .. "/" .. string.sub(id, 11) else nil
	elseif string.find(id, "://", 1, true) then
		return nil
	end
	return id
end

local function isGltf(path)
	local extension = string.lower(string.match(path, "%.(%w+)$") or "")
	return extension == "glb" or extension == "gltf"
end

local function convert(mesh, flipV)
	local count = math.floor(mesh.VertexCount or 0)
	local indexCount = math.floor(mesh.IndexCount or 0)
	local stride = math.floor(mesh.VertexStride or 32)
	if count <= 0 or indexCount < 3 or stride < 24 or buffer.len(mesh.Vertices) < count * stride then
		return nil
	end
	local vertices = buffer.create(count * 32)
	local width = math.min(stride, 32)
	for vertex = 0, count - 1 do
		buffer.copy(vertices, vertex * 32, mesh.Vertices, vertex * stride, width)
		if flipV and width == 32 then
			buffer.writef32(vertices, vertex * 32 + 28, 1 - buffer.readf32(vertices, vertex * 32 + 28))
		end
	end
	local indices = mesh.Indices
	if buffer.len(indices) < indexCount * 4 then
		indices = buffer.create(indexCount * 4)
		for index = 0, indexCount - 1 do
			buffer.writeu32(indices, index * 4, buffer.readu16(mesh.Indices, index * 2))
		end
	end
	return { Vertices = vertices, VertexCount = count, Indices = indices, IndexCount = indexCount }
end

local function measure(mesh)
	local low = { math.huge, math.huge, math.huge }
	local high = { -math.huge, -math.huge, -math.huge }
	for vertex = 0, mesh.VertexCount - 1 do
		for axis = 1, 3 do
			local value = buffer.readf32(mesh.Vertices, vertex * 32 + axis * 4 - 4)
			low[axis] = math.min(low[axis], value)
			high[axis] = math.max(high[axis], value)
		end
	end
	return Vector3.new(low[1], low[2], low[3]), Vector3.new(high[1], high[2], high[3])
end

local function loadNative(compute, id, meshIndex, path)
	local ok, loaded, loadError = pcall(function()
		return compute:LoadMesh(id, meshIndex)
	end)
	local mesh = if ok and loaded then convert(loaded, true) else nil
	if not mesh then
		return nil, if ok then loadError else loaded
	end
	if path and string.lower(string.sub(path, -4)) == ".obj" then
		local text = readFile(path)
		if text and not string.find(text, "mtllib", 1, true) then
			mesh.Material = DEFAULT_MATERIAL
		end
	end
	return { mesh }
end

local function loadFile(compute, id, meshIndex)
	local path = paths[id] or localPath(id)
	if not path and string.sub(id, 1, 12) == "kineasset://" then
		pcall(function()
			compute:LoadMesh(id, meshIndex)
		end)
		path = localPath(id)
	end
	paths[id] = path
	local key = table.concat({ id, meshIndex, path and fileVersion(path) or "" }, "|")
	local known = cache[key]
	if known then
		return known
	end
	local meshes, reason
	if path and isGltf(path) then
		local text = readFile(path)
		if text then
			local folder = string.match(path, "^(.*[/\\])") or ""
			local ok, result = pcall(Gltf.parse, text, key, folder, readFile, meshIndex)
			if ok then
				meshes = result
			else
				reason = result
			end
		end
	end
	if not meshes then
		if reason and not warned[key] then
			warned[key] = true
			warn("Path tracer: using", id, "without its own materials:", reason)
		end
		meshes, reason = loadNative(compute, id, meshIndex, path)
	end
	if meshes then
		meshes.Key = key
		cache[key] = meshes
	elseif not warned[key] then
		warned[key] = true
		warn("Path tracer: could not load mesh", id, reason)
	end
	return meshes
end

local function fitted(mesh, size)
	local low, high = measure(mesh)
	local extent = high - low
	local function ratio(target, length)
		return if length > 1e-4 then target / length else 1
	end
	return Vector3.new(ratio(size.X, extent.X), ratio(size.Y, extent.Y), ratio(size.Z, extent.Z)), (low + high) * 0.5
end

function MeshLoader.fromFile(compute, id)
	return loadFile(compute, id, 0)
end

function MeshLoader.fromPart(compute, part)
	local content = read(part, "MeshContent", nil)
	local object = content and read(content, "Object", nil)
	local id = content and read(content, "Uri", nil)
	if type(id) ~= "string" or id == "" then
		id = read(part, "MeshId", "")
	end
	local solid = part:IsA("PartOperation")
	if object or solid then
		local key = if solid and id ~= "" then "solid|" .. id else nil
		local mesh = key and cache[key]
		if not mesh then
			local source = compute:GetMeshFromInstance(part)
			mesh = source and convert(source, true)
			if not mesh and id ~= "" then
				local meshes = loadNative(compute, id, 0, nil)
				mesh = meshes and meshes[1]
			end
			if key then
				cache[key] = mesh
			end
		end
		if not mesh then
			return nil
		end
		local scale, center = fitted(mesh, part.Size)
		return { mesh }, scale, center
	end
	if id == "" then
		return nil
	end
	return loadFile(compute, id, math.max(math.floor(read(part, "MeshIndex", 0)), 0)), part.Size * 0.5, nil
end

function MeshLoader.skin(mesh, part)
	if not mesh.Bones then
		return nil
	end
	local ok, pose = pcall(function()
		return part:GetBoneWorldCFrames()
	end)
	pose = if ok and type(pose) == "table" then pose else {}
	local half = part.Size * 0.5
	local matrices = {}
	for index, bone in ipairs(mesh.Bones) do
		local matrix = bone.Bind
		local frame = bone.Name and pose[bone.Name]
		if frame then
			local x, y, z, a, b, c, d, e, f, g, h, i = part.CFrame:ToObjectSpace(frame):GetComponents()
			matrix = { a, b, c, x / half.X, d, e, f, y / half.Y, g, h, i, z / half.Z }
		end
		matrices[index] = Gltf.multiply(matrix, bone.InverseBind)
	end
	return { Matrices = matrices, Joints = mesh.Joints, Weights = mesh.Weights }
end

function MeshLoader.refresh()
	table.clear(paths)
	projects = nil
end

function MeshLoader.clear()
	MeshLoader.refresh()
	table.clear(cache)
	table.clear(warned)
end

return MeshLoader
