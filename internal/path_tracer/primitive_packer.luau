local Slot = require("@internal/path_tracer/material_slots")
local Util = require("@internal/path_tracer/util")

local cross = Util.cross

local SPHERE_MARK = 2 ^ 31
local PRIM_NO_SHADOW = 2 ^ 25
local PRIM_TRANSLUCENT = 2 ^ 26
local PRIM_CULL = 2 ^ 27

local PrimitivePacker = {}

function PrimitivePacker.materialBits(materials)
	local count = #materials // Slot.Stride
	local packed = buffer.create(math.max(count, 1) * 4)
	for index = 0, count - 1 do
		local base = index * Slot.Stride
		local bits = index
		if materials[base + Slot.Flags] % 2 < 1 then
			bits += PRIM_NO_SHADOW
		end
		if
			materials[base + Slot.Opacity] < 0.999
			or materials[base + Slot.Transmission] > 0.001
			or materials[base + Slot.Cutoff] > 0
			or materials[base + Slot.Mapping] // 2 % 2 == 1
		then
			bits += PRIM_TRANSLUCENT
		end
		buffer.writeu32(packed, index * 4, bits + materials[base + Slot.PrimitiveBits] * PRIM_CULL)
	end
	return packed
end

function PrimitivePacker.triangleMaterials(builder)
	local count = builder.TriangleCount
	local packed = buffer.create(math.max(count, 1) * 4)
	buffer.copy(packed, 0, builder.TriMaterialBuffer, 0, count * 4)
	for triangle in pairs(builder.Spheres) do
		buffer.writeu32(packed, triangle * 4, buffer.readu32(packed, triangle * 4) + SPHERE_MARK)
	end
	return packed
end

function PrimitivePacker.emitters(builder, materials)
	local vb = builder.VertexBuffer
	local ib = builder.IndexBuffer
	local tb = builder.TriMaterialBuffer
	local readf32, readu32 = buffer.readf32, buffer.readu32

	local radiance = {}
	local anyEmissive = false
	for index = 0, math.floor(#materials / Slot.Stride) - 1 do
		local base = index * Slot.Stride
		local value = materials[base + Slot.Emission] * 0.2126 + materials[base + Slot.Emission + 1] * 0.7152 + materials[base + Slot.Emission + 2] * 0.0722
		radiance[index] = value
		anyEmissive = anyEmissive or value > 0
	end

	local entries = {}
	local totalPower = 0
	if anyEmissive then
		for triangle = 0, builder.TriangleCount - 1 do
			local material = readu32(tb, triangle * 4)
			local value = radiance[material]
			if value > 0 then
				local sphere = builder.Spheres[triangle]
				local v0, e1, e2, area
				if sphere then
					v0, e1, e2 = sphere[1], Vector3.new(sphere[2], 0, 0), Vector3.new(0, 0, 0)
					area = 4 * math.pi * sphere[2] * sphere[2]
				else
					local corners = {}
					for k = 0, 2 do
						local offset = readu32(ib, triangle * 12 + k * 4) * 32
						corners[k + 1] = Vector3.new(readf32(vb, offset), readf32(vb, offset + 4), readf32(vb, offset + 8))
					end
					v0, e1, e2 = corners[1], corners[2] - corners[1], corners[3] - corners[1]
					area = cross(e1, e2).Magnitude * 0.5
				end
				if area > 1e-8 then
					totalPower += area * value
					entries[#entries + 1] = { v0, e1, e2, sphere ~= nil, material * Slot.Stride, totalPower }
				end
			end
		end
	end

	local packed = buffer.create(16 + math.max(#entries, 1) * 64)
	buffer.writef32(packed, 0, #entries)
	buffer.writef32(packed, 4, totalPower)
	for i, entry in ipairs(entries) do
		local out = 16 + (i - 1) * 64
		local base = entry[5]
		for k = 1, 3 do
			local value = entry[k]
			buffer.writef32(packed, out + (k - 1) * 16, value.X)
			buffer.writef32(packed, out + (k - 1) * 16 + 4, value.Y)
			buffer.writef32(packed, out + (k - 1) * 16 + 8, value.Z)
			buffer.writef32(packed, out + 48 + (k - 1) * 4, materials[base + Slot.Emission - 1 + k])
		end
		buffer.writef32(packed, out + 12, entry[6] / totalPower)
		buffer.writef32(packed, out + 28, if entry[4] then 1 else 0)
		buffer.writef32(packed, out + 44, materials[base + Slot.Opacity])
	end
	return packed, #entries
end

return PrimitivePacker
