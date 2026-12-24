local Slot = require("@internal/path_tracer/material_slots")
local TextureMaps = require("@internal/path_tracer/texture_maps")
local Util = require("@internal/path_tracer/util")

local colorToLinear = Util.colorToLinear
local read = Util.read

local MATERIAL_ROUGHNESS = {
	Plastic = 0.48,
	SmoothPlastic = 0.24,
	Metal = 0.22,
	CorrodedMetal = 0.78,
	DiamondPlate = 0.32,
	Foil = 0.14,
	Glass = 0.045,
	Ice = 0.09,
	Glacier = 0.14,
	Neon = 0.42,
	Wood = 0.72,
	WoodPlanks = 0.66,
	Fabric = 0.92,
	Carpet = 0.95,
	Leather = 0.62,
	Cardboard = 0.86,
	Rubber = 0.74,
	Marble = 0.24,
	Granite = 0.72,
	Concrete = 0.88,
	Pavement = 0.84,
	Plaster = 0.86,
	Brick = 0.82,
	Cobblestone = 0.80,
	CeramicTiles = 0.22,
	ClayRoofTiles = 0.74,
	RoofShingles = 0.82,
	Slate = 0.82,
	Basalt = 0.88,
	Limestone = 0.84,
	Sandstone = 0.86,
	Rock = 0.90,
	Pebble = 0.84,
	Asphalt = 0.90,
	Grass = 0.95,
	LeafyGrass = 0.94,
	Ground = 0.94,
	Sand = 0.94,
	Salt = 0.78,
	Snow = 0.82,
	Mud = 0.92,
	CrackedLava = 0.76,
	ForceField = 0.15,
	Water = 0.05,
}

local MATERIAL_METALLIC = {
	Metal = 0.96,
	CorrodedMetal = 0.72,
	DiamondPlate = 0.90,
	Foil = 0.98,
}

local MATERIAL_TRANSMISSION = {
	Glass = 0.94,
	Ice = 0.72,
	Glacier = 0.55,
	Water = 0.88,
	ForceField = 0.78,
}

local MATERIAL_PATTERNS = {
	Wood = 1,
	WoodPlanks = 1,
	Brick = 2,
	Cobblestone = 2,
	CeramicTiles = 2,
	ClayRoofTiles = 2,
	RoofShingles = 2,
	Marble = 3,
	Granite = 3,
	Concrete = 3,
	Slate = 3,
	Sandstone = 3,
	Limestone = 3,
	Basalt = 3,
	Rock = 3,
	Asphalt = 3,
	Pavement = 3,
	Plaster = 3,
	DiamondPlate = 4,
	CorrodedMetal = 5,
	Fabric = 6,
	Carpet = 6,
	Leather = 6,
	Grass = 7,
	LeafyGrass = 7,
	Ground = 7,
	Sand = 7,
	Snow = 7,
	Mud = 7,
	Pebble = 7,
	CrackedLava = 8,
	ForceField = 9,
}

local SPECIAL_MATERIALS = { Glass = true, Neon = true, Water = true, ForceField = true }

local LAYER_COAT = 1
local LAYER_SHEEN = 2
local LAYER_ANISOTROPY = 4
local LAYER_IRIDESCENCE = 8
local LAYER_SUBSURFACE = 16
local LAYER_HAIR = 32

local MAPPING_UV = 1
local MAPPING_ALPHA = 2
local MAPPING_VERTEX_COLOR = 4

local COLOR_PRODUCT = 0
local COLOR_OVERLAY = 1
local COLOR_TINT_MASK = 2
local COLOR_TEXTURE = 3

local CULL_BACK = 1
local DECAL = 2

local DECAL_ROUGHNESS = 0.85
local FADE_THRESHOLD = 0.02

local Materials = {}

function Materials.newList()
	return { Values = {}, Count = 0, Requests = {} }
end

function Materials.add(list, values, maps)
	local index = list.Count
	table.move(values, 1, Slot.Stride, index * Slot.Stride + 1, list.Values)
	list.Count += 1
	if maps then
		list.Requests[#list.Requests + 1] =
			{ Material = index, Sources = maps.Sources, Missing = maps.Missing }
	end
	return index
end

function Materials.applyMaps(list)
	local values = list.Values
	for _, request in ipairs(list.Requests) do
		local base = request.Material * Slot.Stride
		values[base + Slot.MapBits] = request.Bits
		values[base + Slot.ColorLayer] = request.Slots.Color or 0
		values[base + Slot.SurfaceLayer] = request.Slots.Surface or 0
		values[base + Slot.DetailLayer] = request.Slots.Detail or 0
		if request.Bits % 2 == 0 then
			local mapping = values[base + Slot.Mapping]
			if mapping // MAPPING_ALPHA % 2 == 1 then
				values[base + Slot.Mapping] = mapping - MAPPING_ALPHA
				values[base + Slot.Cutoff] = 0
			end
		end
		for bit, fallback in pairs(request.Missing or {}) do
			if request.Bits // bit % 2 == 0 then
				values[base + fallback[1]] = fallback[2]
			end
		end
	end
end

function Materials.collectVariants()
	local variants = {}
	local function scan(root)
		for _, object in ipairs(root:GetDescendants()) do
			if object:IsA("MaterialVariant") and object.Enabled ~= false and not variants[object.Name] then
				variants[object.Name] = object
			end
		end
	end
	pcall(function()
		scan(game:GetService("MaterialService"))
	end)
	pcall(scan, game)
	return variants
end

function Materials.variantOf(object, variants)
	local name = read(object, "MaterialVariant", "")
	return if type(name) == "string" and name ~= "" then variants[name] else nil
end

local function setColor(values, slot, r, g, b)
	values[slot], values[slot + 1], values[slot + 2] = r, g, b
end

local function applyLook(values, look)
	local layers = 0
	local subsurface = look.Subsurface
	if subsurface > 0 then
		layers += LAYER_SUBSURFACE
		values[Slot.Subsurface] = subsurface
		setColor(values, Slot.SubsurfaceColor, colorToLinear(look.SubsurfaceColor))
	else
		local coat, coatRoughness = look.ClearCoat, look.ClearCoatRoughness
		local sr, sg, sb = colorToLinear(look.SheenColor)
		local sheenRoughness = look.SheenRoughness
		local anisotropy = look.Anisotropy
		local hasSheen = math.max(sr, sg, sb) > 0
		local shading = read(look, "Shading", nil)
		shading = shading and shading.Name
		if shading == "Hair" then
			layers += LAYER_HAIR
			sheenRoughness = if hasSheen then sheenRoughness else 0.4
			hasSheen = true
			anisotropy = if anisotropy == 0 then 0.85 else anisotropy
		elseif shading == "Eye" and coat <= 0 then
			coat, coatRoughness = 1, 0.03
		end
		if coat > 0 then
			layers += LAYER_COAT
			values[Slot.Coat], values[Slot.CoatRoughness] = coat, coatRoughness
		end
		if hasSheen then
			layers += LAYER_SHEEN
			setColor(values, Slot.Sheen, sr, sg, sb)
			values[Slot.SheenRoughness] = sheenRoughness
		end
		if anisotropy ~= 0 then
			layers += LAYER_ANISOTROPY
			values[Slot.Anisotropy] = math.clamp(anisotropy, -0.95, 0.95)
		end
	end
	if look.Iridescence > 0 then
		layers += LAYER_IRIDESCENCE
		values[Slot.Iridescence], values[Slot.Thickness] = look.Iridescence, look.IridescenceThickness
	end
	values[Slot.Layers] = layers
end

local function clearLook(values)
	setColor(values, Slot.Emission, 0, 0, 0)
	values[Slot.Reflectance] = 0
	values[Slot.Transmission] = 0
	values[Slot.Flags] %= 2
end

local function setEmissive(values, color, strength)
	local r, g, b = colorToLinear(color)
	setColor(values, Slot.EmissiveTint, r * strength, g * strength, b * strength)
end

local function variantSources(variant)
	local name = variant.Name
	return {
		Color = TextureMaps.source(variant.ColorMap, name),
		Normal = TextureMaps.source(variant.NormalMap, name),
		Roughness = TextureMaps.source(variant.RoughnessMap, name),
		Metalness = TextureMaps.source(variant.MetalnessMap, name),
		Height = TextureMaps.source(variant.HeightMap, name),
		Occlusion = TextureMaps.source(variant.AOMap, name),
		Emission = TextureMaps.source(variant.EmissiveMap, name),
	}
end

local function applyVariant(values, variant, r, g, b)
	local vr, vg, vb = colorToLinear(variant.Color)
	clearLook(values)
	setColor(values, Slot.Albedo, r * vr, g * vg, b * vb)
	values[Slot.Metallic] = variant.Metalness
	values[Slot.Roughness] = math.clamp(variant.Roughness, 0.035, 1)
	values[Slot.UvScale] = 1 / math.max(variant.StudsPerTile, 1e-4)
	values[Slot.NormalStrength] = variant.NormalStrength
	values[Slot.OcclusionStrength] = variant.AOStrength
	values[Slot.HeightScale] = variant.HeightScale
	values[Slot.ParallaxDepth] = variant.ParallaxDepth
	values[Slot.ParallaxSteps] = variant.ParallaxSteps
	applyLook(values, variant)
	setEmissive(values, variant.EmissiveColor, variant.EmissiveStrength)
	return { Sources = variantSources(variant) }
end

function Materials.withVariant(values, variant, r, g, b)
	local ok, result = pcall(applyVariant, values, variant, r, g, b)
	if ok then
		return result
	end
	warn("Path tracer: could not read material variant", variant.Name, result)
	return nil
end

local function partValues(part, color)
	local r, g, b = colorToLinear(color)
	local name = part.Material.Name
	local values = table.create(Slot.Stride, 0)
	setColor(values, Slot.Albedo, r, g, b)
	values[Slot.Metallic] = MATERIAL_METALLIC[name] or 0
	if name == "Neon" then
		setColor(values, Slot.Emission, r * 3.5, g * 3.5, b * 3.5)
	end
	local roughness = MATERIAL_ROUGHNESS[name] or 0.78
	local reflectance = math.clamp(read(part, "Reflectance", 0), 0, 1)
	values[Slot.Roughness] = roughness + (math.min(roughness, 0.05) - roughness) * math.min(reflectance * 4, 1)
	values[Slot.Reflectance] = reflectance
	values[Slot.Opacity] = 1 - math.clamp(part.Transparency, 0, 1)
	values[Slot.Transmission] = MATERIAL_TRANSMISSION[name] or 0
	values[Slot.Flags] = (MATERIAL_PATTERNS[name] or 0) * 2 + (if read(part, "CastShadow", true) then 1 else 0)
	return values, r, g, b
end

local function appearanceSource(appearance, key)
	local content = read(appearance, key .. "Content", nil)
	local value = content and read(content, "Object", nil)
	if not value then
		value = read(appearance, key, "")
		if value == "" and content then
			value = read(content, "Uri", "")
		end
	end
	local mode = read(appearance, "ResampleMode", nil)
	return TextureMaps.source(value, appearance:GetFullName(), mode and mode.Name == "Pixelated")
end

local function applyAppearance(values, appearance, transparency)
	local sources = {
		ColorAlpha = appearanceSource(appearance, "ColorMap"),
		Normal = appearanceSource(appearance, "NormalMap"),
		Roughness = appearanceSource(appearance, "RoughnessMap"),
		Metalness = appearanceSource(appearance, "MetalnessMap"),
		EmissionMask = appearanceSource(appearance, "EmissiveMask"),
	}
	clearLook(values)
	local fades = transparency >= FADE_THRESHOLD
	values[Slot.Opacity] = if fades then 1 - transparency else 1
	values[Slot.Mapping] = MAPPING_UV
	local mode = appearance.AlphaMode.Name
	values[Slot.ColorMode] = COLOR_TEXTURE
	if mode == "Overlay" then
		values[Slot.ColorMode] = COLOR_OVERLAY
	elseif mode == "TintMask" then
		values[Slot.ColorMode] = COLOR_TINT_MASK
	elseif mode == "Transparency" then
		values[Slot.Mapping] += MAPPING_ALPHA
		values[Slot.Cutoff] = if fades then 0 else 0.5
	end
	setColor(values, Slot.TextureTint, colorToLinear(appearance.Color))
	local missing = {}
	if sources.Roughness then
		missing[4] = { Slot.Roughness, values[Slot.Roughness] }
		values[Slot.Roughness] = 1
	end
	if sources.Metalness then
		missing[8] = { Slot.Metallic, values[Slot.Metallic] }
		values[Slot.Metallic] = 1
	end
	setEmissive(values, appearance.EmissiveTint, appearance.EmissiveStrength)
	applyLook(values, appearance)
	return { Sources = sources, Missing = missing }
end

local function applyImported(values, material, transparency, r, g, b)
	values[Slot.Flags] %= 2
	values[Slot.Reflectance] = 0
	values[Slot.Transmission] = 0
	values[Slot.Mapping] = MAPPING_UV
	values[Slot.ColorMode] = COLOR_PRODUCT
	local sources = { ColorAlpha = material.ColorImage }
	if transparency > 0 then
		return { Sources = sources }
	end
	local color = material.Color
	setColor(values, Slot.Albedo, r * color[1], g * color[2], b * color[3])
	values[Slot.Metallic] = material.Metallic
	values[Slot.Roughness] = math.max(material.Roughness, 0.035)
	sources.RoughnessMetalness = material.SurfaceImage
	sources.Normal = material.NormalImage
	if material.Cutoff > 0 then
		values[Slot.Opacity] = color[4] or 1
		values[Slot.Cutoff] = material.Cutoff
		if material.ColorImage then
			values[Slot.Mapping] += MAPPING_ALPHA
		end
	end
	if not material.DoubleSided then
		values[Slot.PrimitiveBits] = CULL_BACK
	end
	return { Sources = sources }
end

function Materials.partSurface(part, special, variants)
	local color = part.Color
	if special then
		local tint = special.VertexColor
		color = Color3.new(color.R * tint.X, color.G * tint.Y, color.B * tint.Z)
	end
	local appearance = if part:IsA("MeshPart") then part:FindFirstChildOfClass("SurfaceAppearance") else nil
	local variant = if appearance then nil else Materials.variantOf(part, variants)
	local plain = not SPECIAL_MATERIALS[part.Material.Name]
	local texture = if special and plain and not variant
		then TextureMaps.source(special.TextureId, special:GetFullName())
		else nil
	return {
		Part = part,
		Color = color,
		Appearance = appearance,
		Variant = variant,
		Texture = texture,
		Imports = plain and not appearance and not variant and not texture,
		Mapped = texture ~= nil,
	}
end

function Materials.addSurface(list, surface, mesh, firstMaterial)
	local part = surface.Part
	local values, r, g, b = partValues(part, surface.Color)
	local maps = nil
	if surface.Appearance then
		local ok, result = pcall(applyAppearance, values, surface.Appearance, part.Transparency)
		if ok then
			maps = result
		else
			warn("Path tracer: could not read", surface.Appearance:GetFullName(), result)
		end
	elseif surface.Variant then
		maps = Materials.withVariant(values, surface.Variant, r, g, b)
	elseif surface.Texture then
		values[Slot.Flags] %= 2
		values[Slot.Mapping] = MAPPING_UV
		maps = { Sources = { ColorAlpha = surface.Texture } }
	elseif surface.Imports and mesh and mesh.Material then
		local material = if part.Transparency > 0 then firstMaterial or mesh.Material else mesh.Material
		maps = applyImported(values, material, part.Transparency, r, g, b)
	end
	if mesh and mesh.Colors then
		values[Slot.Mapping] += MAPPING_VERTEX_COLOR
	end
	return Materials.add(list, values, maps)
end

function Materials.addDecal(list, decal, projected)
	local values = table.create(Slot.Stride, 0)
	setColor(values, Slot.Albedo, colorToLinear(decal.Color3))
	values[Slot.Roughness] = DECAL_ROUGHNESS
	values[Slot.Opacity] = 1 - math.clamp(decal.Transparency, 0, 1)
	values[Slot.Flags] = if read(decal, "CastShadows", false) then 1 else 0
	values[Slot.Mapping] = MAPPING_UV + MAPPING_ALPHA
	values[Slot.PrimitiveBits] = DECAL + (if projected then CULL_BACK else 0)
	return Materials.add(list, values, {
		Sources = { ColorAlpha = TextureMaps.source(decal.Texture, decal:GetFullName()) },
		Missing = { [1] = { Slot.Opacity, 0 } },
	})
end

function Materials.addTerrain(list, terrain, name, color, variants)
	local r, g, b = colorToLinear(color)
	local values = table.create(Slot.Stride, 0)
	setColor(values, Slot.Albedo, r, g, b)
	values[Slot.Roughness] = if name == "Water" then 0.05 else MATERIAL_ROUGHNESS[name] or 0.85
	values[Slot.Opacity] = 1
	values[Slot.Transmission] = if name == "Water" then 0.78 else 0
	values[Slot.Flags] = (MATERIAL_PATTERNS[name] or 0) * 2 + 1
	local variant = Materials.variantOf(terrain, variants)
	return Materials.add(list, values, variant and Materials.withVariant(values, variant, 1, 1, 1))
end

return Materials
