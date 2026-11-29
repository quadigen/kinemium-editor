local Graph = {}
Graph.__index = Graph
Graph.Attribute = "MaterialMakerGraph"

local function port(key, label, kind, min, max)
	return { key = key, label = label, kind = kind, min = min, max = max }
end

Graph.Outputs = {
	port("Color", "Base color", "Color"),
	port("ColorMap", "Color map", "Texture"),
	port("NormalMap", "Normal map", "Texture"),
	port("Roughness", "Roughness", "Number", 0, 1),
	port("RoughnessMap", "Roughness map", "Texture"),
	port("Metalness", "Metalness", "Number", 0, 1),
	port("MetalnessMap", "Metalness map", "Texture"),
	port("NormalStrength", "Normal strength", "Number", 0),
	port("AOMap", "Occlusion map", "Texture"),
	port("AOStrength", "Occlusion strength", "Number", 0, 1),
	port("EmissiveMap", "Emissive map", "Texture"),
	port("EmissiveColor", "Emissive color", "Color"),
	port("EmissiveStrength", "Emissive strength", "Number", 0),
	port("HeightMap", "Height map", "Texture"),
	port("StudsPerTile", "Studs per tile", "Number", 0.001),
}

Graph.Kinds = {
	{ id = "Texture", title = "Texture", output = "Texture", initial = "" },
	{ id = "Color", title = "Color", output = "Color", initial = "#FFFFFF" },
	{ id = "Number", title = "Number", output = "Number", initial = "0.5" },
	{ id = "Mix", title = "Mix Colors", output = "Color", inputs = {
		port("a", "Color A", "Color"), port("b", "Color B", "Color"), port("factor", "Factor", "Number"),
	} },
	{ id = "Multiply", title = "Multiply Numbers", output = "Number", inputs = {
		port("a", "A", "Number"), port("b", "B", "Number"),
	} },
}

local kinds, outputs = {}, {}
for _, kind in ipairs(Graph.Kinds) do kinds[kind.id] = kind end
for _, output in ipairs(Graph.Outputs) do outputs[output.key] = output end

local function finite(value)
	return type(value) == "number" and math.abs(value) < math.huge
end

local function parse(kind, text)
	local clean = text:match("^%s*(.-)%s*$")
	if kind == "Number" then
		local value = tonumber(clean)
		if finite(value) then return value, tostring(value) end
	elseif kind == "Color" then
		local hex = clean:match("^#?(%x%x%x%x%x%x)$")
		if hex then
			return Color3.fromRGB(tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16),
				tonumber(hex:sub(5, 6), 16)), "#" .. hex:upper()
		end
	elseif kind == "Texture" then
		return clean, clean
	end
	return nil
end

local function format(kind, value)
	if kind == "Color" then
		return string.format("#%02X%02X%02X", math.round(value.R * 255), math.round(value.G * 255), math.round(value.B * 255))
	end
	return tostring(value)
end

function Graph.new(base)
	local self = setmetatable({ base = base, nodes = {}, order = {}, links = { output = {} }, serial = 0 }, Graph)
	self.nodes.output = { id = "output", x = 313, y = 27 }
	table.insert(self.order, self.nodes.output)
	return self
end

function Graph:Seed()
	for index, key in ipairs({ "ColorMap", "NormalMap", "Color", "Roughness", "Metalness" }) do
		local spec = outputs[key]
		local node = self:Add(spec.kind, 25, 27 + (index - 1) * 77, key)
		self:Connect(node.id, "output", key)
	end
end

function Graph:Add(kind, x, y, baseKey)
	if #self.order >= 65 then return nil end
	self.serial += 1
	local id = tostring(self.serial)
	local node = { id = id, kind = kind, x = x, y = y, baseKey = baseKey }
	self.nodes[id] = node
	self.links[id] = {}
	table.insert(self.order, node)
	return node
end

function Graph:Remove(id)
	if id == "output" or not self.nodes[id] then return end
	table.remove(self.order, table.find(self.order, self.nodes[id]))
	self.nodes[id], self.links[id] = nil, nil
	for _, inputs in pairs(self.links) do
		for key, source in pairs(inputs) do
			if source == id then inputs[key] = nil end
		end
	end
end

function Graph:GetSpec(node)
	return kinds[node.kind]
end

function Graph:GetTitle(node)
	if node.id == "output" then return "Material Output" end
	return if node.baseKey then outputs[node.baseKey].label else kinds[node.kind].title
end

function Graph:GetInputs(node)
	return if node.id == "output" then Graph.Outputs else kinds[node.kind].inputs or {}
end

function Graph:GetValueText(node)
	local spec = kinds[node.kind]
	if not spec.initial then return nil end
	if node.value ~= nil then return node.value end
	if node.baseKey then return format(node.kind, self.base[node.baseKey]) end
	return spec.initial
end

function Graph:SetValue(node, text)
	local _, normalized = parse(node.kind, text)
	if normalized == nil then return false end
	node.value = normalized
	return true
end

function Graph:Connect(sourceId, targetId, key)
	local source, target = self.nodes[sourceId], self.nodes[targetId]
	if not source or not source.kind or not target then return false, "Choose an output and an input." end
	local kind = kinds[source.kind].output
	local input
	for _, entry in ipairs(self:GetInputs(target)) do
		if entry.key == key then input = entry break end
	end
	if not input or input.kind ~= kind then return false, "Connect sockets of the same type." end

	local visited = {}
	local function dependsOnTarget(id)
		if id == targetId then return true end
		if visited[id] then return false end
		visited[id] = true
		for _, upstream in pairs(self.links[id]) do
			if dependsOnTarget(upstream) then return true end
		end
		return false
	end
	if dependsOnTarget(sourceId) then return false, "This connection would make a cycle." end

	self.links[targetId][key] = sourceId
	return true
end

function Graph:Resolve()
	local result = table.clone(self.base)
	local evaluated = {}
	local function value(id)
		if evaluated[id] ~= nil then return evaluated[id] end
		local node, inputs = self.nodes[id], self.links[id]
		local function read(key, fallback)
			return if inputs[key] then value(inputs[key]) else fallback
		end
		local current
		if node.kind == "Mix" then
			local a = read("a", Color3.new(1, 1, 1))
			local b = read("b", Color3.new())
			current = a:Lerp(b, math.clamp(read("factor", 0.5), 0, 1))
		elseif node.kind == "Multiply" then
			current = read("a", 1) * read("b", 1)
			if not finite(current) then current = 0 end
		elseif node.baseKey and node.value == nil then
			current = self.base[node.baseKey]
		else
			current = parse(node.kind, self:GetValueText(node))
		end
		evaluated[id] = current
		return current
	end

	for key, id in pairs(self.links.output) do
		local spec = outputs[key]
		local current = value(id)
		if spec.kind == "Number" then
			current = math.clamp(current, spec.min or -math.huge, spec.max or math.huge)
		end
		result[key] = current
	end
	return result
end

function Graph:Serialize(resolved)
	resolved = resolved or self:Resolve()
	local nodes = {}
	for _, node in ipairs(self.order) do table.insert(nodes, table.clone(node)) end
	local base = {}
	for key in pairs(self.links.output) do
		local value = self.base[key]
		if value ~= resolved[key] then
			base[key] = if outputs[key].kind == "Color" then { value.R, value.G, value.B } else value
		end
	end
	return { version = 1, nodes = nodes, links = self.links, base = base }
end

function Graph.Deserialize(base, data)
	assert(type(data) == "table" and data.version == 1 and type(data.nodes) == "table"
		and type(data.links) == "table" and type(data.base) == "table", "Invalid material graph")
	assert(#data.nodes <= 65, "Too many material graph nodes")
	local self = Graph.new(base)
	local ids = {}
	for _, node in ipairs(data.nodes) do
		assert(type(node) == "table" and type(node.id) == "string" and not ids[node.id]
			and finite(node.x) and finite(node.y), "Invalid material graph node")
		local x, y = math.clamp(node.x, -10000, 10000), math.clamp(node.y, -10000, 10000)
		if node.id == "output" then
			ids.output = "output"
			self.nodes.output.x, self.nodes.output.y = x, y
		else
			local spec = kinds[node.kind]
			assert(spec and (node.baseKey == nil or (outputs[node.baseKey] and outputs[node.baseKey].kind == spec.id)),
				"Invalid material graph node type")
			local created = self:Add(node.kind, x, y, node.baseKey)
			assert(created, "Too many material graph nodes")
			ids[node.id] = created.id
			if node.value ~= nil then
				assert(spec.initial and type(node.value) == "string" and self:SetValue(created, node.value),
					"Invalid material graph node value")
			end
		end
	end
	assert(ids.output, "Missing material output")
	for target, links in pairs(data.links) do
		assert(ids[target] and type(links) == "table", "Invalid material graph input")
		for key, source in pairs(links) do
			assert(self:Connect(ids[source], ids[target], key))
		end
	end
	-- Apply saved fallback properties only after all graph data validates.
	local restored = {}
	for key in pairs(self.links.output) do
		local spec, value = outputs[key], data.base[key]
		if spec.kind == "Color" and type(value) == "table" and finite(value[1]) and finite(value[2]) and finite(value[3]) then
			restored[key] = Color3.new(value[1], value[2], value[3])
		elseif (spec.kind == "Number" and finite(value)) or (spec.kind == "Texture" and type(value) == "string") then
			restored[key] = value
		end
	end
	for key, value in pairs(restored) do base[key] = value end
	return self
end

return Graph
