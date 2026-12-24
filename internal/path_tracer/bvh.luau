local BvhChunks = require("@internal/path_tracer/bvh_chunks")
local BvhForest = require("@internal/path_tracer/bvh_forest")

local SAH_TRIANGLE_LIMIT = 30000
local blockTrees = {}

local Bvh = {}

local function singleLeaf(triangleCount)
	local nodes = buffer.create(32)
	local order = buffer.create(math.max(triangleCount, 1) * 4)
	for axis = 0, 2 do
		buffer.writef32(nodes, axis * 4, -1e9)
		buffer.writef32(nodes, 16 + axis * 4, 1e9)
	end
	buffer.writeu32(nodes, 28, triangleCount)
	for i = 0, triangleCount - 1 do
		buffer.writeu32(order, i * 4, i)
	end
	return nodes, order
end

local SAH_BINS = 12
local SAH_MAX_LEAF = 4

local function buildSahTree(builder)
	local count = builder.TriangleCount
	local vb, ib = builder.VertexBuffer, builder.IndexBuffer
	local readf32, readu32 = buffer.readf32, buffer.readu32
	local min, max, huge = math.min, math.max, math.huge
	local loX, loY, loZ = table.create(count, 0), table.create(count, 0), table.create(count, 0)
	local hiX, hiY, hiZ = table.create(count, 0), table.create(count, 0), table.create(count, 0)
	local order = table.create(count, 0)
	for i = 1, count do
		local base = (i - 1) * 12
		local a, b, c = readu32(ib, base) * 32, readu32(ib, base + 4) * 32, readu32(ib, base + 8) * 32
		local x1, x2, x3 = readf32(vb, a), readf32(vb, b), readf32(vb, c)
		local y1, y2, y3 = readf32(vb, a + 4), readf32(vb, b + 4), readf32(vb, c + 4)
		local z1, z2, z3 = readf32(vb, a + 8), readf32(vb, b + 8), readf32(vb, c + 8)
		loX[i], hiX[i] = min(x1, x2, x3), max(x1, x2, x3)
		loY[i], hiY[i] = min(y1, y2, y3), max(y1, y2, y3)
		loZ[i], hiZ[i] = min(z1, z2, z3), max(z1, z2, z3)
		order[i] = i
	end
	local lows, highs = { loX, loY, loZ }, { hiX, hiY, hiZ }

	local nodes = buffer.create(max(count * 2 - 1, 1) * 32)
	local nodeCount = 1
	local pending = { 0, 1, count }
	local binCount = table.create(SAH_BINS, 0)
	local bounds = {}
	for k = 1, 6 do
		bounds[k] = table.create(SAH_BINS, 0)
	end
	local b1, b2, b3, b4, b5, b6 = bounds[1], bounds[2], bounds[3], bounds[4], bounds[5], bounds[6]
	local rightCost = table.create(SAH_BINS, 0)

	while #pending > 0 do
		local last = table.remove(pending)
		local first = table.remove(pending)
		local node = table.remove(pending)
		local n = last - first + 1

		local x0, y0, z0, x1, y1, z1 = huge, huge, huge, -huge, -huge, -huge
		local cLow, cHigh = { huge, huge, huge }, { -huge, -huge, -huge }
		for slot = first, last do
			local i = order[slot]
			local lx, ly, lz, hx, hy, hz = loX[i], loY[i], loZ[i], hiX[i], hiY[i], hiZ[i]
			x0, y0, z0 = min(x0, lx), min(y0, ly), min(z0, lz)
			x1, y1, z1 = max(x1, hx), max(y1, hy), max(z1, hz)
			local cx, cy, cz = lx + hx, ly + hy, lz + hz
			cLow[1], cHigh[1] = min(cLow[1], cx), max(cHigh[1], cx)
			cLow[2], cHigh[2] = min(cLow[2], cy), max(cHigh[2], cy)
			cLow[3], cHigh[3] = min(cLow[3], cz), max(cHigh[3], cz)
		end

		local bestCost, bestAxis, bestSplit = huge, 0, 0
		if n > 1 then
			for axis = 1, 3 do
				local origin, extent = cLow[axis], cHigh[axis] - cLow[axis]
				if extent > 1e-6 then
					local scale = SAH_BINS * 0.99999 / extent
					local low, high = lows[axis], highs[axis]
					for bin = 1, SAH_BINS do
						binCount[bin] = 0
						b1[bin], b2[bin], b3[bin] = huge, huge, huge
						b4[bin], b5[bin], b6[bin] = -huge, -huge, -huge
					end
					for slot = first, last do
						local i = order[slot]
						local bin = (low[i] + high[i] - origin) * scale // 1 + 1
						binCount[bin] += 1
						b1[bin], b2[bin], b3[bin] = min(b1[bin], loX[i]), min(b2[bin], loY[i]), min(b3[bin], loZ[i])
						b4[bin], b5[bin], b6[bin] = max(b4[bin], hiX[i]), max(b5[bin], hiY[i]), max(b6[bin], hiZ[i])
					end
					local total = 0
					local ax, ay, az, bx, by, bz = huge, huge, huge, -huge, -huge, -huge
					for bin = SAH_BINS, 2, -1 do
						total += binCount[bin]
						ax, ay, az = min(ax, b1[bin]), min(ay, b2[bin]), min(az, b3[bin])
						bx, by, bz = max(bx, b4[bin]), max(by, b5[bin]), max(bz, b6[bin])
						local dx, dy, dz = bx - ax, by - ay, bz - az
						rightCost[bin] = if total > 0 then total * (dx * dy + dy * dz + dz * dx) else huge
					end
					total = 0
					ax, ay, az, bx, by, bz = huge, huge, huge, -huge, -huge, -huge
					for bin = 1, SAH_BINS - 1 do
						total += binCount[bin]
						if total > 0 and rightCost[bin + 1] < huge then
							ax, ay, az = min(ax, b1[bin]), min(ay, b2[bin]), min(az, b3[bin])
							bx, by, bz = max(bx, b4[bin]), max(by, b5[bin]), max(bz, b6[bin])
							local dx, dy, dz = bx - ax, by - ay, bz - az
							local cost = total * (dx * dy + dy * dz + dz * dx) + rightCost[bin + 1]
							if cost < bestCost then
								bestCost, bestAxis, bestSplit = cost, axis, bin
							end
						elseif binCount[bin] > 0 then
							ax, ay, az = min(ax, b1[bin]), min(ay, b2[bin]), min(az, b3[bin])
							bx, by, bz = max(bx, b4[bin]), max(by, b5[bin]), max(bz, b6[bin])
						end
					end
				end
			end
		end

		local out = node * 32
		buffer.writef32(nodes, out, x0)
		buffer.writef32(nodes, out + 4, y0)
		buffer.writef32(nodes, out + 8, z0)
		buffer.writef32(nodes, out + 16, x1)
		buffer.writef32(nodes, out + 20, y1)
		buffer.writef32(nodes, out + 24, z1)

		local dx, dy, dz = x1 - x0, y1 - y0, z1 - z0
		local area = dx * dy + dy * dz + dz * dx
		if n <= SAH_MAX_LEAF and (bestAxis == 0 or bestCost + area >= n * area) then
			buffer.writeu32(nodes, out + 12, first - 1)
			buffer.writeu32(nodes, out + 28, n)
		else
			local middle
			if bestAxis > 0 then
				local low, high = lows[bestAxis], highs[bestAxis]
				local origin = cLow[bestAxis]
				local scale = SAH_BINS * 0.99999 / (cHigh[bestAxis] - origin)
				local left, right = first, last
				while left <= right do
					local i = order[left]
					if (low[i] + high[i] - origin) * scale // 1 + 1 <= bestSplit then
						left += 1
					else
						order[left], order[right] = order[right], i
						right -= 1
					end
				end
				middle = left - 1
			else
				middle = first + n // 2 - 1
			end
			local child = nodeCount
			nodeCount += 2
			buffer.writeu32(nodes, out + 12, child)
			buffer.writeu32(nodes, out + 28, 0)
			local top = #pending
			pending[top + 1], pending[top + 2], pending[top + 3] = child, first, middle
			pending[top + 4], pending[top + 5], pending[top + 6] = child + 1, middle + 1, last
		end
	end

	local orderBuffer = buffer.create(count * 4)
	for slot = 1, count do
		buffer.writeu32(orderBuffer, (slot - 1) * 4, order[slot] - 1)
	end
	return nodes, orderBuffer
end

local function buildTree(compute, vertices, indices, count)
	if count <= SAH_TRIANGLE_LIMIT then
		return buildSahTree({ VertexBuffer = vertices, IndexBuffer = indices, TriangleCount = count })
	end
	return BvhChunks.build(compute, vertices, indices, count)
end

local function buildBlock(compute, block, vertices, indices, used)
	local tree = blockTrees[block.Key]
	if not tree then
		local own = buffer.create(block.Count * 12)
		buffer.copy(own, 0, indices, block.First * 12, block.Count * 12)
		local nodes, order = buildTree(compute, vertices, own, block.Count)
		tree = { Nodes = nodes, Order = order }
	end
	used[block.Key] = tree
	return { Nodes = tree.Nodes, Order = tree.Order, First = block.First }
end

local function buildLoose(compute, builder, vertices, indices, count)
	local own, members = buffer.create(count * 12), buffer.create(count * 4)
	local slot, start = 0, 0
	local function take(finish)
		for triangle = start, finish - 1 do
			buffer.copy(own, slot * 12, indices, triangle * 12, 12)
			buffer.writeu32(members, slot * 4, triangle)
			slot += 1
		end
	end
	for _, block in ipairs(builder.Blocks) do
		take(block.First)
		start = block.First + block.Count
	end
	take(builder.TriangleCount)
	local nodes, order = buildTree(compute, vertices, own, count)
	return { Nodes = nodes, Order = order, Members = members }
end

local function buildForest(compute, builder, vertices, indices)
	local trees, used = {}, {}
	local loose = builder.TriangleCount
	for _, block in ipairs(builder.Blocks) do
		trees[#trees + 1] = buildBlock(compute, block, vertices, indices, used)
		loose -= block.Count
	end
	blockTrees = used
	if loose > 0 then
		trees[#trees + 1] = buildLoose(compute, builder, vertices, indices, loose)
	end
	return BvhForest.combine(trees, builder.TriangleCount)
end

function Bvh.clear()
	blockTrees = {}
end

function Bvh.build(compute, builder, vertices, indices)
	local count = builder.TriangleCount
	if count == 0 then
		return singleLeaf(0)
	end
	local ok, nodes, order = pcall(function()
		if #builder.Blocks > 0 then
			return buildForest(compute, builder, vertices, indices)
		end
		return buildTree(compute, vertices, indices, count)
	end)
	if ok then
		return nodes, order
	end
	warn("Path tracer BVH build failed, brute force:", nodes)
	return singleLeaf(count)
end

return Bvh
