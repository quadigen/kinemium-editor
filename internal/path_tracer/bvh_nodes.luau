local NODE_BYTES = 32

local readf32, writef32 = buffer.readf32, buffer.writef32
local readu32, writeu32 = buffer.readu32, buffer.writeu32

local BvhNodes = { Bytes = NODE_BYTES }

function BvhNodes.splice(target, node, nodeCount, source, firstPrimitive)
	local size = buffer.len(source) // NODE_BYTES
	buffer.copy(target, node * NODE_BYTES, source, 0, NODE_BYTES)
	buffer.copy(target, nodeCount * NODE_BYTES, source, NODE_BYTES, (size - 1) * NODE_BYTES)
	local shift = nodeCount - 1
	local function relocate(at)
		local leaf = readu32(target, at + 28) > 0
		writeu32(target, at + 12, readu32(target, at + 12) + (if leaf then firstPrimitive else shift))
	end
	relocate(node * NODE_BYTES)
	for index = nodeCount, nodeCount + size - 2 do
		relocate(index * NODE_BYTES)
	end
	return nodeCount + size - 1
end

function BvhNodes.join(nodes, node, child)
	local to, left = node * NODE_BYTES, child * NODE_BYTES
	local right = left + NODE_BYTES
	for offset = 0, 8, 4 do
		writef32(nodes, to + offset, math.min(readf32(nodes, left + offset), readf32(nodes, right + offset)))
		writef32(
			nodes,
			to + 16 + offset,
			math.max(readf32(nodes, left + 16 + offset), readf32(nodes, right + 16 + offset))
		)
	end
	writeu32(nodes, to + 12, child)
	writeu32(nodes, to + 28, 0)
end

function BvhNodes.trim(nodes, count)
	local result = buffer.create(count * NODE_BYTES)
	buffer.copy(result, 0, nodes, 0, count * NODE_BYTES)
	return result
end

return BvhNodes
