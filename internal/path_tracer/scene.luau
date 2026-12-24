local Bvh = require("@internal/path_tracer/bvh")
local Decals = require("@internal/path_tracer/decals")
local Lights = require("@internal/path_tracer/lights")
local Materials = require("@internal/path_tracer/materials")
local MeshLoader = require("@internal/path_tracer/mesh_loader")
local PrimitivePacker = require("@internal/path_tracer/primitive_packer")
local SceneBuilder = require("@internal/path_tracer/scene_builder")
local Shapes = require("@internal/path_tracer/shapes")
local Terrain = require("@internal/path_tracer/terrain")
local TextureMaps = require("@internal/path_tracer/texture_maps")
local Util = require("@internal/path_tracer/util")

local read = Util.read
local Workspace = game:GetService("Workspace")

local MAX_TRIANGLES = 1000000
local MAX_VERTICES = 2000000
local BLOCK_TRIANGLES = 20000
local SPECIAL_SHAPES = {
	Head = "Ball",
	Sphere = "Ball",
	Cylinder = "Cylinder",
	Wedge = "Wedge",
	RightAngleRamp = "Wedge",
	CornerWedge = "CornerWedge",
	Pyramid = "Pyramid",
}

local Scene = {}

local function blockKey(meshes, frame, scale, center)
	if not meshes.Key then
		return nil
	end
	for _, mesh in ipairs(meshes) do
		if mesh.Bones then
			return nil
		end
	end
	return table.concat({ meshes.Key, tostring(center), scale.X, scale.Y, scale.Z, frame:GetComponents() }, "|")
end

local function addMeshes(builder, materials, surface, meshes, frame, scale, center)
	local needed, vertices = 0, builder.VertexCount
	for _, mesh in ipairs(meshes) do
		needed += mesh.IndexCount // 3
		vertices += mesh.VertexCount
	end
	if needed > SceneBuilder.remaining(builder) or vertices > MAX_VERTICES then
		return false
	end
	local first = builder.TriangleCount
	local shared = {}
	local firstMaterial = meshes[1].Material
	for _, mesh in ipairs(meshes) do
		local key = if surface.Imports and mesh.Material then mesh.Material else surface
		local variation = if mesh.Colors then "Colored" else "Plain"
		shared[key] = shared[key] or {}
		local material = shared[key][variation]
		if not material then
			material = Materials.addSurface(materials, surface, mesh, firstMaterial)
			shared[key][variation] = material
		end
		SceneBuilder.addMesh(builder, mesh, frame, scale, material, center, MeshLoader.skin(mesh, surface.Part))
	end
	local key = if needed >= BLOCK_TRIANGLES then blockKey(meshes, frame, scale, center) else nil
	if key then
		SceneBuilder.markBlock(builder, first, key)
	end
	return true
end

local function addPart(compute, builder, materials, part, special, variants)
	local surface = Materials.partSurface(part, special, variants)
	if part:IsA("MeshPart") then
		local meshes, scale, center = MeshLoader.fromPart(compute, part)
		if meshes then
			return addMeshes(builder, materials, surface, meshes, part.CFrame, scale, center)
		end
		return Shapes.addSolid(
			builder,
			"Block",
			part.CFrame,
			part.Size,
			Materials.addSurface(materials, surface, nil, nil),
			false
		)
	end
	local frame, size = part.CFrame, part.Size
	local shape = read(part, "Shape", nil)
	local name = if shape then shape.Name else "Block"
	if special then
		frame += frame:VectorToWorldSpace(special.Offset)
		local kind = special.MeshType.Name
		if kind == "FileMesh" then
			local meshes = if special.MeshId ~= "" then MeshLoader.fromFile(compute, special.MeshId) else nil
			if meshes then
				return addMeshes(builder, materials, surface, meshes, frame, special.Scale, nil)
			end
		else
			name = SPECIAL_SHAPES[kind] or "Block"
			size *= special.Scale
			if name == "Ball" and not surface.Mapped then
				size *= Shapes.BallScale
			end
		end
	end
	local material = Materials.addSurface(materials, surface, nil, nil)
	return Shapes.addSolid(builder, name, frame, size, material, surface.Mapped)
end

local function isTraceable(object, isEditorObject)
	return object:IsA("BasePart")
		and not object:IsA("NegateOperation")
		and not object:IsA("Terrain")
		and object.Transparency < 0.999
		and not isEditorObject(object)
end

local function addTerrain(builder, terrain, materials, variants)
	local ok, triangles = pcall(Terrain.emit, builder, terrain, materials, variants)
	if not ok then
		warn("Path tracer terrain error:", triangles)
	end
	return ok and triangles and triangles > 0
end

local function addTarget(targets, builder, part, first)
	if builder.TriangleCount == first then
		return
	end
	local sphere = builder.Spheres[first]
	targets[#targets + 1] = {
		First = first,
		Last = builder.TriangleCount - 1,
		Position = part.CFrame.Position,
		Radius = part.Size.Magnitude * 0.5,
		BallRadius = sphere and sphere[2],
	}
end

local function addDecals(builder, materials, decals, targets, isEditorObject)
	local skipped = 0
	for _, decal in ipairs(decals) do
		if Decals.isVisible(decal) then
			if decal:IsA("ProjectedDecal") then
				Decals.addProjected(builder, materials, decal, targets)
			else
				local parent = decal.Parent
				if parent and parent:IsA("BasePart") and not isEditorObject(parent) then
					skipped += if Decals.addFace(builder, materials, decal, parent) then 0 else 1
				end
			end
		end
	end
	return skipped
end

local function packMaterials(materials, lights)
	local values = table.clone(materials.Values)
	for _, light in ipairs(lights) do
		table.move(light, 1, #light, #values + 1, values)
	end
	local packed = buffer.create(math.max(#values, 1) * 4)
	for index, value in ipairs(values) do
		buffer.writef32(packed, (index - 1) * 4, value)
	end
	return packed
end

function Scene.collect(compute, isEditorObject, blankTexture, tracePipeline)
	MeshLoader.refresh()
	local builder = SceneBuilder.new(MAX_TRIANGLES)
	local materials = Materials.newList()
	local variants = Materials.collectVariants()
	local lights, decals, targets, parts, sources = {}, {}, {}, {}, {}
	local partCount, skipped = 0, 0
	local terrain = nil

	local function note(object)
		if object then
			sources[object] = true
		end
	end
	for _, object in ipairs(Workspace:GetDescendants()) do
		if object:IsA("Terrain") then
			terrain = object
		elseif isTraceable(object, isEditorObject) then
			local special = if object:IsA("MeshPart") then nil else object:FindFirstChildOfClass("SpecialMesh")
			local first = builder.TriangleCount
			local ok, added = pcall(addPart, compute, builder, materials, object, special, variants)
			if not ok then
				warn("Path tracer: skipped", object:GetFullName(), added)
			elseif added then
				partCount += 1
				addTarget(targets, builder, object, first)
			else
				skipped += 1
			end
			parts[#parts + 1] = object
			note(special)
			note(object:IsA("MeshPart") and object:FindFirstChildOfClass("SurfaceAppearance"))
			note(Materials.variantOf(object, variants))
		elseif Decals.isDecal(object) then
			decals[#decals + 1] = object
			note(object)
		elseif Lights.isLight(object) then
			Lights.add(lights, object)
		end
	end
	pcall(function()
		terrain = terrain or game:GetService("Terrain")
	end)
	if terrain then
		note(Materials.variantOf(terrain, variants))
		parts[#parts + 1] = terrain
		if addTerrain(builder, terrain, materials, variants) then
			partCount += 1
		end
	end
	skipped += addDecals(builder, materials, decals, targets, isEditorObject)

	TextureMaps.prepare(compute, materials.Requests, blankTexture, tracePipeline)
	Materials.applyMaps(materials)

	local vertices, indices, colors = SceneBuilder.finish(builder)
	local nodes, order = Bvh.build(compute, builder, vertices, indices)
	local emitters, emitterCount = PrimitivePacker.emitters(builder, materials.Values)
	print(
		string.format(
			"Path tracer scene: %d parts, %d primitives, %d lights, %d emitters, %d skipped over limit",
			partCount,
			builder.TriangleCount,
			#lights,
			emitterCount,
			skipped
		)
	)
	return {
		Buffers = {
			[2] = vertices,
			[3] = indices,
			[4] = emitters,
			[5] = packMaterials(materials, lights),
			[6] = nodes,
			[7] = buffer.create(math.max(builder.TriangleCount, 1) * 48),
			[13] = colors,
		},
		PackInputs = {
			[2] = order,
			[3] = PrimitivePacker.triangleMaterials(builder),
			[4] = PrimitivePacker.materialBits(materials.Values),
		},
		Parts = parts,
		Sources = sources,
		TriangleCount = builder.TriangleCount,
		PartCount = partCount,
		LightCount = #lights,
		LightDataOffset = #materials.Values,
	}
end

return Scene
