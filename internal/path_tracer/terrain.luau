local Materials = require("@internal/path_tracer/materials")
local SceneBuilder = require("@internal/path_tracer/scene_builder")
local Util = require("@internal/path_tracer/util")

local read = Util.read
local Workspace = game:GetService("Workspace")

local TERRAIN_COLOR_FALLBACK = {
	Grass = Color3.fromRGB(98, 134, 62),
	LeafyGrass = Color3.fromRGB(84, 128, 52),
	Ground = Color3.fromRGB(112, 86, 62),
	Mud = Color3.fromRGB(82, 62, 48),
	Sand = Color3.fromRGB(214, 194, 146),
	Sandstone = Color3.fromRGB(168, 126, 92),
	Rock = Color3.fromRGB(118, 118, 122),
	Basalt = Color3.fromRGB(58, 60, 66),
	Slate = Color3.fromRGB(92, 98, 108),
	Limestone = Color3.fromRGB(192, 186, 168),
	CrackedLava = Color3.fromRGB(72, 34, 24),
	Snow = Color3.fromRGB(238, 242, 248),
	Ice = Color3.fromRGB(166, 214, 240),
	Glacier = Color3.fromRGB(142, 198, 232),
	Salt = Color3.fromRGB(232, 232, 236),
	Concrete = Color3.fromRGB(146, 148, 150),
	Pavement = Color3.fromRGB(136, 134, 130),
	Asphalt = Color3.fromRGB(64, 66, 70),
	Cobblestone = Color3.fromRGB(132, 126, 118),
	Brick = Color3.fromRGB(152, 84, 68),
	WoodPlanks = Color3.fromRGB(146, 108, 70),
	Water = Color3.fromRGB(48, 126, 178),
}

local Terrain = {}

local function materialColor(terrain, material)
	local name = read(material, "Name", "Ground")
	local color = TERRAIN_COLOR_FALLBACK[name] or Color3.fromRGB(112, 86, 62)
	pcall(function()
		local custom = terrain:GetMaterialColor(material)
		if typeof(custom) == "Color3" then
			color = custom
		end
	end)
	return name, color
end

function Terrain.emit(builder, terrain, materials, variants)
	local maxRemainingTris = SceneBuilder.remaining(builder)
	local VOXEL = 4
	local center = Vector3.new(0, 0, 0)
	local half = Vector3.new(128, 64, 128)
	local okBounds, tPos, tSize = pcall(function()
		return terrain.Position, terrain.Size
	end)
	if okBounds and typeof(tPos) == "Vector3" and typeof(tSize) == "Vector3" and tSize.Magnitude > 1 then
		center = tPos
		half = Vector3.new(
			math.clamp(tSize.X * 0.5 + VOXEL * 2, 16, 160),
			math.clamp(tSize.Y * 0.5 + VOXEL * 2, 16, 80),
			math.clamp(tSize.Z * 0.5 + VOXEL * 2, 16, 160)
		)
	else
		pcall(function()
			local cam = Workspace.CurrentCamera
			if cam then
				center = cam.CFrame.Position
			end
		end)
	end

	local region = Region3.new(center - half, center + half):ExpandToGrid(VOXEL)
	local okRead, mats, occs = pcall(function()
		return terrain:ReadVoxels(region, VOXEL)
	end)
	if not okRead or type(mats) ~= "table" or type(occs) ~= "table" then
		warn("Path tracer terrain ReadVoxels failed:", if okRead then "no voxel data" else mats)
		return 0
	end
	if #occs < 2 or #occs[1] < 2 or #occs[1][1] < 2 then
		return 0
	end
	local minW = region.CFrame.Position - region.Size * 0.5

	local sx, sy, szz = #occs, #occs[1], #occs[1][1]

	local iso = 0.5
	pcall(function()
		if type(terrain.IsoLevel) == "number" and terrain.IsoLevel > 0.01 and terrain.IsoLevel < 0.99 then
			iso = terrain.IsoLevel
		end
	end)

	local origin = minW
	local strideY = sx
	local strideZ = sx * sy
	local cellVert = {}
	local vx = {}
	local vy = {}
	local vz = {}
	local nx = {}
	local ny = {}
	local nz = {}
	local cellMat = {}
	local localVertCount = 0

	local matIndexByName = {}
	local function getTerrainMatIndex(material)
		local name, color = materialColor(terrain, material)
		local index = matIndexByName[name]
		if not index then
			index = Materials.addTerrain(materials, terrain, name, color, variants)
			matIndexByName[name] = index
		end
		return index
	end

	local edgeA = { 1, 3, 5, 7, 1, 2, 5, 6, 1, 2, 3, 4 }
	local edgeB = { 2, 4, 6, 8, 3, 4, 7, 8, 5, 6, 7, 8 }
	local cxOff = { 0, 1, 0, 1, 0, 1, 0, 1 }
	local cyOff = { 0, 0, 1, 1, 0, 0, 1, 1 }
	local czOff = { 0, 0, 0, 0, 1, 1, 1, 1 }
	local cOcc = { 0, 0, 0, 0, 0, 0, 0, 0 }
	local airMat = nil
	pcall(function()
		airMat = Enum.Material.Air
	end)

	for z = 1, szz - 1 do
		local occZ0 = occs
		for y = 1, sy - 1 do
			for x = 1, sx - 1 do
				local o1 = occZ0[x][y][z] or 0
				local o2 = occZ0[x + 1][y][z] or 0
				local o3 = occZ0[x][y + 1][z] or 0
				local o4 = occZ0[x + 1][y + 1][z] or 0
				local o5 = occZ0[x][y][z + 1] or 0
				local o6 = occZ0[x + 1][y][z + 1] or 0
				local o7 = occZ0[x][y + 1][z + 1] or 0
				local o8 = occZ0[x + 1][y + 1][z + 1] or 0

				local mask = 0
				if o1 >= iso then
					mask += 1
				end
				if o2 >= iso then
					mask += 2
				end
				if o3 >= iso then
					mask += 4
				end
				if o4 >= iso then
					mask += 8
				end
				if o5 >= iso then
					mask += 16
				end
				if o6 >= iso then
					mask += 32
				end
				if o7 >= iso then
					mask += 64
				end
				if o8 >= iso then
					mask += 128
				end

				if mask ~= 0 and mask ~= 255 then
					cOcc[1] = o1
					cOcc[2] = o2
					cOcc[3] = o3
					cOcc[4] = o4
					cOcc[5] = o5
					cOcc[6] = o6
					cOcc[7] = o7
					cOcc[8] = o8

					local sumX, sumY, sumZ, hits = 0, 0, 0, 0
					for e = 1, 12 do
						local ia, ib = edgeA[e], edgeB[e]
						local oa, ob = cOcc[ia], cOcc[ib]
						if (oa >= iso) ~= (ob >= iso) then
							local denom = ob - oa
							local t = if math.abs(denom) > 1e-5 then math.clamp((iso - oa) / denom, 0, 1) else 0.5
							sumX += cxOff[ia] + (cxOff[ib] - cxOff[ia]) * t
							sumY += cyOff[ia] + (cyOff[ib] - cyOff[ia]) * t
							sumZ += czOff[ia] + (czOff[ib] - czOff[ia]) * t
							hits += 1
						end
					end

					if hits > 0 then
						local inv = 1 / hits
						localVertCount += 1
						local cid = (z - 1) * strideZ + (y - 1) * strideY + x
						cellVert[cid] = localVertCount
						vx[localVertCount] = origin.X + (x - 0.5 + sumX * inv) * VOXEL
						vy[localVertCount] = origin.Y + (y - 0.5 + sumY * inv) * VOXEL
						vz[localVertCount] = origin.Z + (z - 0.5 + sumZ * inv) * VOXEL
						nx[localVertCount] = 0
						ny[localVertCount] = 0
						nz[localVertCount] = 0

						local bestOcc = -1
						local bestMat = nil
						for c = 1, 8 do
							if cOcc[c] > bestOcc then
								local m = mats[x + cxOff[c]][y + cyOff[c]][z + czOff[c]]
								if m and m ~= airMat then
									bestOcc = cOcc[c]
									bestMat = m
								end
							end
						end
						cellMat[cid] = getTerrainMatIndex(bestMat or Enum.Material.Ground)
					end
				end
			end
		end
	end

	if localVertCount == 0 then
		return 0
	end

	local qA, qB, qC, qD, qMat = {}, {}, {}, {}, {}
	local quadCount = 0

	local function pushQuad(a, b, c, d, matIdx, flip)
		if not a or not b or not c or not d then
			return
		end
		if (quadCount + 1) * 2 > maxRemainingTris then
			return
		end
		if flip then
			b, d = d, b
		end
		quadCount += 1
		qA[quadCount] = a
		qB[quadCount] = b
		qC[quadCount] = c
		qD[quadCount] = d
		qMat[quadCount] = matIdx

		local abx, aby, abz = vx[b] - vx[a], vy[b] - vy[a], vz[b] - vz[a]
		local acx, acy, acz = vx[c] - vx[a], vy[c] - vy[a], vz[c] - vz[a]
		local fnx = aby * acz - abz * acy
		local fny = abz * acx - abx * acz
		local fnz = abx * acy - aby * acx
		nx[a] += fnx
		ny[a] += fny
		nz[a] += fnz
		nx[b] += fnx
		ny[b] += fny
		nz[b] += fnz
		nx[c] += fnx
		ny[c] += fny
		nz[c] += fnz
		nx[d] += fnx
		ny[d] += fny
		nz[d] += fnz
	end

	for z = 2, szz - 1 do
		for y = 2, sy - 1 do
			for x = 1, sx - 1 do
				local s0 = occs[x][y][z] >= iso
				local s1 = occs[x + 1][y][z] >= iso
				if s0 ~= s1 then
					local c00 = (z - 2) * strideZ + (y - 2) * strideY + x
					local c10 = (z - 2) * strideZ + (y - 1) * strideY + x
					local c11 = (z - 1) * strideZ + (y - 1) * strideY + x
					local c01 = (z - 1) * strideZ + (y - 2) * strideY + x
					pushQuad(cellVert[c00], cellVert[c10], cellVert[c11], cellVert[c01], cellMat[c11] or 0, not s0)
				end
			end
		end
	end

	for z = 2, szz - 1 do
		for y = 1, sy - 1 do
			for x = 2, sx - 1 do
				local s0 = occs[x][y][z] >= iso
				local s1 = occs[x][y + 1][z] >= iso
				if s0 ~= s1 then
					local c00 = (z - 2) * strideZ + (y - 1) * strideY + (x - 1)
					local c01 = (z - 1) * strideZ + (y - 1) * strideY + (x - 1)
					local c11 = (z - 1) * strideZ + (y - 1) * strideY + x
					local c10 = (z - 2) * strideZ + (y - 1) * strideY + x
					pushQuad(cellVert[c00], cellVert[c01], cellVert[c11], cellVert[c10], cellMat[c11] or 0, not s0)
				end
			end
		end
	end

	for z = 1, szz - 1 do
		for y = 2, sy - 1 do
			for x = 2, sx - 1 do
				local s0 = occs[x][y][z] >= iso
				local s1 = occs[x][y][z + 1] >= iso
				if s0 ~= s1 then
					local c00 = (z - 1) * strideZ + (y - 2) * strideY + (x - 1)
					local c10 = (z - 1) * strideZ + (y - 2) * strideY + x
					local c11 = (z - 1) * strideZ + (y - 1) * strideY + x
					local c01 = (z - 1) * strideZ + (y - 1) * strideY + (x - 1)
					pushQuad(cellVert[c00], cellVert[c10], cellVert[c11], cellVert[c01], cellMat[c11] or 0, not s0)
				end
			end
		end
	end

	if quadCount == 0 then
		return 0
	end

	local vertexBase = builder.VertexCount
	SceneBuilder.reserve(builder, localVertCount, quadCount * 2)
	local vb = builder.VertexBuffer
	for i = 1, localVertCount do
		local gx, gy, gz = nx[i], ny[i], nz[i]
		local len = math.sqrt(gx * gx + gy * gy + gz * gz)
		if len > 1e-5 then
			gx /= len
			gy /= len
			gz /= len
		else
			gx, gy, gz = 0, 1, 0
		end
		local off = (vertexBase + i - 1) * 32
		buffer.writef32(vb, off, vx[i])
		buffer.writef32(vb, off + 4, vy[i])
		buffer.writef32(vb, off + 8, vz[i])
		buffer.writef32(vb, off + 12, gx)
		buffer.writef32(vb, off + 16, gy)
		buffer.writef32(vb, off + 20, gz)
		buffer.writef32(vb, off + 24, 0)
		buffer.writef32(vb, off + 28, 0)
	end
	builder.VertexCount += localVertCount

	local triCount = quadCount * 2
	local indexBase = builder.IndexCount
	local ib = builder.IndexBuffer
	local triBase = builder.TriangleCount
	local tb = builder.TriMaterialBuffer

	for q = 1, quadCount do
		local a = vertexBase + qA[q] - 1
		local b = vertexBase + qB[q] - 1
		local c = vertexBase + qC[q] - 1
		local d = vertexBase + qD[q] - 1
		local ioff = (indexBase + (q - 1) * 6) * 4
		buffer.writeu32(ib, ioff, a)
		buffer.writeu32(ib, ioff + 4, b)
		buffer.writeu32(ib, ioff + 8, c)
		buffer.writeu32(ib, ioff + 12, a)
		buffer.writeu32(ib, ioff + 16, c)
		buffer.writeu32(ib, ioff + 20, d)

		local toff = (triBase + (q - 1) * 2) * 4
		local m = qMat[q]
		buffer.writeu32(tb, toff, m)
		buffer.writeu32(tb, toff + 4, m)
	end
	builder.IndexCount += triCount * 3
	builder.TriangleCount += triCount
	return triCount
end

return Terrain
