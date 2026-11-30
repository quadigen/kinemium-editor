-- Editor-only picking for cloth surfaces, which have no BasePart collider.
-- Samples the physics mesh directly rather than constructing invisible parts.
local ClothSelection = {}
local RESOLUTION = 16
local SCAN_INTERVAL = 1
local SAMPLE_INTERVAL = 0.12
local cachedCloths = {}
local sampledSurfaces = setmetatable({}, { __mode = "k" })
local nextScan = -math.huge

local function refreshCloths()
	local now = os.clock()
	if now < nextScan then
		return cachedCloths
	end
	nextScan = now + SCAN_INTERVAL
	cachedCloths = {}
	for _, object in ipairs(workspace:GetDescendants()) do
		if object:IsA("Cloth") and object.Enabled then
			table.insert(cachedCloths, object)
		end
	end
	return cachedCloths
end

local function triangleDistance(origin, direction, a, b, c, maximum)
	local ab, ac = b - a, c - a
	local normal = direction:Cross(ac)
	local determinant = ab:Dot(normal)
	if math.abs(determinant) < 0.0000001 then
		return nil
	end
	local inverse = 1 / determinant
	local offset = origin - a
	local u = offset:Dot(normal) * inverse
	if u < 0 or u > 1 then
		return nil
	end
	local q = offset:Cross(ab)
	local v = direction:Dot(q) * inverse
	if v < 0 or u + v > 1 then
		return nil
	end
	local distance = ac:Dot(q) * inverse
	if distance > 0 and distance < maximum then
		return distance
	end
	return nil
end

-- The simulation grid may be 64x64. Bound Lua calls per cloth; a 16x16
-- sampled surface is enough for selecting coarse folds without per-frame
-- cost proportional to every tessellation vertex.
local function raycastCloth(cloth, origin, direction, distance)
	local ok, nx, ny = pcall(function()
		return cloth.SegmentsX, cloth.SegmentsY
	end)
	if not ok or type(nx) ~= "number" or type(ny) ~= "number" or nx < 1 or ny < 1 then
		return nil
	end
	local sx = math.max(1, math.ceil(nx / RESOLUTION))
	local sy = math.max(1, math.ceil(ny / RESOLUTION))
	local countX = math.ceil(nx / sx)
	local countY = math.ceil(ny / sy)
	local stride = nx + 1
	local cached = sampledSurfaces[cloth]
	local vertices = cached and cached.nx == nx and cached.ny == ny
		and cached.expires > os.clock() and cached.vertices or nil
	if not vertices then
		vertices = {}
		local success = pcall(function()
			for y = 0, countY do
				local row = math.min(ny, y * sy)
				for x = 0, countX do
					local column = math.min(nx, x * sx)
					local index = row * stride + column + 1
					local point = cloth:GetVertexPosition(index)
					if typeof(point) ~= "Vector3" then return end
					vertices[y * (countX + 1) + x + 1] = point
				end
			end
		end)
		if not success or #vertices ~= (countX + 1) * (countY + 1) then
			return nil
		end
		sampledSurfaces[cloth] = {
			nx = nx, ny = ny, vertices = vertices, expires = os.clock() + SAMPLE_INTERVAL,
		}
	end
	local nearest = distance
	local hit
	for y = 0, countY - 1 do
		for x = 0, countX - 1 do
			local i = y * (countX + 1) + x + 1
			local a, b, c, d = vertices[i], vertices[i + countX + 1], vertices[i + 1], vertices[i + countX + 2]
			local front = triangleDistance(origin, direction, a, b, c, nearest)
			local back = triangleDistance(origin, direction, c, b, d, nearest)
			local t = front and back and math.min(front, back) or front or back
			if t and t < nearest then
				nearest = t
				hit = t
			end
		end
	end
	return hit
end

function ClothSelection.pick(ray, maximum, filter)
	if not ray then
		return nil, nil
	end
	local closest = maximum or 2000
	local selected, depth
	for _, cloth in ipairs(refreshCloths()) do
		if cloth.Parent and cloth.Enabled and (not filter or filter(cloth)) then
			local distance = raycastCloth(cloth, ray.Origin, ray.Direction, closest)
			if distance and distance < closest then
				closest = distance
				selected, depth = cloth, distance
			end
		end
	end
	return selected, depth
end

function ClothSelection.invalidate()
	nextScan = -math.huge
	sampledSurfaces = setmetatable({}, { __mode = "k" })
end

workspace.DescendantAdded:Connect(function(object)
	if object:IsA("Cloth") then
		ClothSelection.invalidate()
	end
end)
workspace.DescendantRemoving:Connect(function(object)
	if object:IsA("Cloth") then
		ClothSelection.invalidate()
	end
end)

return ClothSelection
