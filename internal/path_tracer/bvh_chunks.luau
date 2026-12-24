local BvhNodes = require("@internal/path_tracer/bvh_nodes")

local CHUNK_TRIANGLES = 4096
local BALANCED_DEPTH = 12
local SAMPLES = 512
local BINS = 16
local LEAF_TRIANGLES = 2
local SAMPLE_BYTES = 36
local BIN_BYTES = 28

local readf32, writef32 = buffer.readf32, buffer.writef32
local readu32, writeu32 = buffer.readu32, buffer.writeu32
local min, max, huge = math.min, math.max, math.huge

local BvhChunks = {}

local function measure(vertices, indices, count)
	local centers = buffer.create(count * 12)
	for triangle = 0, count - 1 do
		local base = triangle * 12
		local a = readu32(indices, base) * 32
		local b = readu32(indices, base + 4) * 32
		local c = readu32(indices, base + 8) * 32
		for axis = 0, 8, 4 do
			local x, y, z = readf32(vertices, a + axis), readf32(vertices, b + axis), readf32(vertices, c + axis)
			writef32(centers, base + axis, (min(x, y, z) + max(x, y, z)) * 0.5)
		end
	end
	return centers
end

local function gather(work, first, count)
	local vertices, indices, centers, order = work.Vertices, work.Indices, work.Centers, work.Order
	local samples = work.Samples
	local size = min(count, SAMPLES)
	local step = count / size
	for index = 0, size - 1 do
		local base = readu32(order, (first + index * step // 1) * 4) * 12
		local a = readu32(indices, base) * 32
		local b = readu32(indices, base + 4) * 32
		local c = readu32(indices, base + 8) * 32
		local out = index * SAMPLE_BYTES
		for axis = 0, 8, 4 do
			local x, y, z = readf32(vertices, a + axis), readf32(vertices, b + axis), readf32(vertices, c + axis)
			writef32(samples, out + axis, min(x, y, z))
			writef32(samples, out + 12 + axis, max(x, y, z))
			writef32(samples, out + 24 + axis, readf32(centers, base + axis))
		end
	end
	return size
end

local function fillBins(work, size, axis, low, scale)
	local samples, bins = work.Samples, work.Bins
	for bin = 0, BINS - 1 do
		local at = bin * BIN_BYTES
		writef32(bins, at, 0)
		for offset = 4, 12, 4 do
			writef32(bins, at + offset, huge)
			writef32(bins, at + 12 + offset, -huge)
		end
	end
	for index = 0, size - 1 do
		local from = index * SAMPLE_BYTES
		local at = (readf32(samples, from + 24 + axis) - low) * scale // 1 * BIN_BYTES
		writef32(bins, at, readf32(bins, at) + 1)
		writef32(bins, at + 4, min(readf32(bins, at + 4), readf32(samples, from)))
		writef32(bins, at + 8, min(readf32(bins, at + 8), readf32(samples, from + 4)))
		writef32(bins, at + 12, min(readf32(bins, at + 12), readf32(samples, from + 8)))
		writef32(bins, at + 16, max(readf32(bins, at + 16), readf32(samples, from + 12)))
		writef32(bins, at + 20, max(readf32(bins, at + 20), readf32(samples, from + 16)))
		writef32(bins, at + 24, max(readf32(bins, at + 24), readf32(samples, from + 20)))
	end
end

local function sweep(work, firstBin, lastBin, direction)
	local bins, costs = work.Bins, work.Costs
	local total = 0
	local ax, ay, az, bx, by, bz = huge, huge, huge, -huge, -huge, -huge
	for bin = firstBin, lastBin, direction do
		local at = bin * BIN_BYTES
		total += readf32(bins, at)
		ax, ay, az = min(ax, readf32(bins, at + 4)), min(ay, readf32(bins, at + 8)), min(az, readf32(bins, at + 12))
		bx, by, bz = max(bx, readf32(bins, at + 16)), max(by, readf32(bins, at + 20)), max(bz, readf32(bins, at + 24))
		local cost = huge
		if total > 0 then
			local x, y, z = bx - ax, by - ay, bz - az
			cost = total * (x * y + y * z + z * x)
		end
		local slot = if direction > 0 then bin else bin - 1
		costs[slot + 1] = if direction > 0 then cost else costs[slot + 1] + cost
	end
end

local function chooseSplit(work, first, count)
	local size = gather(work, first, count)
	local samples, costs = work.Samples, work.Costs
	local best, bestAxis, bestPosition = huge, nil, nil
	for axis = 0, 8, 4 do
		local low, high = huge, -huge
		for index = 0, size - 1 do
			local value = readf32(samples, index * SAMPLE_BYTES + 24 + axis)
			low, high = min(low, value), max(high, value)
		end
		if high - low > 1e-6 then
			local scale = BINS * 0.99999 / (high - low)
			fillBins(work, size, axis, low, scale)
			sweep(work, 0, BINS - 2, 1)
			sweep(work, BINS - 1, 1, -1)
			for index = 1, BINS - 1 do
				if costs[index] < best then
					best, bestAxis, bestPosition = costs[index], axis, low + index / scale
				end
			end
		end
	end
	return bestAxis, bestPosition
end

local function partition(work, first, count, depth)
	local axis, position = chooseSplit(work, first, count)
	if not axis then
		return count // 2
	end
	local centers, order = work.Centers, work.Order
	local left, right = first, first + count - 1
	while left <= right do
		local triangle = readu32(order, left * 4)
		if readf32(centers, triangle * 12 + axis) < position then
			left += 1
		else
			writeu32(order, left * 4, readu32(order, right * 4))
			writeu32(order, right * 4, triangle)
			right -= 1
		end
	end
	local size = left - first
	local smallest = if depth < BALANCED_DEPTH then 1 else count // 8
	return if size < smallest or count - size < smallest then count // 2 else size
end

local function buildChunk(compute, work, node, first, count)
	local indices, order = work.Indices, work.Order
	local subset = buffer.create(count * 12)
	local members = buffer.create(count * 4)
	buffer.copy(members, 0, order, first * 4, count * 4)
	for slot = 0, count - 1 do
		buffer.copy(subset, slot * 12, indices, readu32(members, slot * 4) * 12, 12)
	end
	local tree, reason =
		compute:BuildBVH({ Vertices = work.Vertices, Indices = subset }, { MaxLeafTriangles = LEAF_TRIANGLES })
	if not tree then
		error(reason, 0)
	end
	for slot = 0, count - 1 do
		writeu32(order, (first + slot) * 4, readu32(members, readu32(tree.Triangles, slot * 4) * 4))
	end
	work.NodeCount = BvhNodes.splice(work.Nodes, node, work.NodeCount, tree.Nodes, first)
end

local function split(compute, work, node, first, count, depth)
	if count <= CHUNK_TRIANGLES then
		buildChunk(compute, work, node, first, count)
		return
	end
	local size = partition(work, first, count, depth)
	local child = work.NodeCount
	work.NodeCount += 2
	split(compute, work, child, first, size, depth + 1)
	split(compute, work, child + 1, first + size, count - size, depth + 1)
	BvhNodes.join(work.Nodes, node, child)
end

function BvhChunks.build(compute, vertices, indices, count)
	local order = buffer.create(count * 4)
	for triangle = 0, count - 1 do
		writeu32(order, triangle * 4, triangle)
	end
	local work = {
		Vertices = vertices,
		Indices = indices,
		Centers = measure(vertices, indices, count),
		Order = order,
		Nodes = buffer.create((count * 2 - 1) * BvhNodes.Bytes),
		NodeCount = 1,
		Samples = buffer.create(SAMPLES * SAMPLE_BYTES),
		Bins = buffer.create(BINS * BIN_BYTES),
		Costs = table.create(BINS, 0),
	}
	split(compute, work, 0, 0, count, 0)
	return BvhNodes.trim(work.Nodes, work.NodeCount), order
end

return BvhChunks
