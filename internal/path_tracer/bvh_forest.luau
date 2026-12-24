local BvhNodes = require("@internal/path_tracer/bvh_nodes")

local BvhForest = {}

local function center(tree, axis)
	return buffer.readf32(tree.Nodes, axis * 4) + buffer.readf32(tree.Nodes, 16 + axis * 4)
end

local function widestAxis(trees)
	local widest, extent = 0, -1
	for axis = 0, 2 do
		local low, high = math.huge, -math.huge
		for _, tree in ipairs(trees) do
			low, high = math.min(low, center(tree, axis)), math.max(high, center(tree, axis))
		end
		if high - low > extent then
			widest, extent = axis, high - low
		end
	end
	return widest
end

local function place(work, node, trees)
	if #trees == 1 then
		local tree = trees[1]
		local first = work.PrimitiveCount
		work.NodeCount = BvhNodes.splice(work.Nodes, node, work.NodeCount, tree.Nodes, first)
		local count = buffer.len(tree.Order) // 4
		for slot = 0, count - 1 do
			local member = buffer.readu32(tree.Order, slot * 4)
			buffer.writeu32(
				work.Order,
				(first + slot) * 4,
				if tree.Members then buffer.readu32(tree.Members, member * 4) else member + tree.First
			)
		end
		work.PrimitiveCount += count
		return
	end
	local axis = widestAxis(trees)
	table.sort(trees, function(a, b)
		return center(a, axis) < center(b, axis)
	end)
	local middle = #trees // 2
	local child = work.NodeCount
	work.NodeCount += 2
	place(work, child, table.move(trees, 1, middle, 1, {}))
	place(work, child + 1, table.move(trees, middle + 1, #trees, 1, {}))
	BvhNodes.join(work.Nodes, node, child)
end

function BvhForest.combine(trees, primitiveCount)
	local nodeCount = #trees * 2
	for _, tree in ipairs(trees) do
		nodeCount += buffer.len(tree.Nodes) // BvhNodes.Bytes
	end
	local work = {
		Nodes = buffer.create(nodeCount * BvhNodes.Bytes),
		Order = buffer.create(primitiveCount * 4),
		NodeCount = 1,
		PrimitiveCount = 0,
	}
	place(work, 0, trees)
	return BvhNodes.trim(work.Nodes, work.NodeCount), work.Order
end

return BvhForest
