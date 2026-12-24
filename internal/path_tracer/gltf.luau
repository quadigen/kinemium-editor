local HttpService = game:GetService("HttpService")

local COMPONENTS = { SCALAR = 1, VEC2 = 2, VEC3 = 3, VEC4 = 4, MAT4 = 16 }
local FORMATS = {
	[5120] = { buffer.readi8, 1, 127 },
	[5121] = { buffer.readu8, 1, 255 },
	[5122] = { buffer.readi16, 2, 32767 },
	[5123] = { buffer.readu16, 2, 65535 },
	[5125] = { buffer.readu32, 4, 4294967295 },
	[5126] = { buffer.readf32, 4, 1 },
}
local UNSUPPORTED = {
	KHR_draco_mesh_compression = true,
	EXT_meshopt_compression = true,
	KHR_meshopt_compression = true,
}
local IMAGE_EXTENSIONS = { "KHR_texture_basisu", "EXT_texture_webp" }
local IDENTITY = { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0 }

local function multiply(a, b)
	local result = table.create(12, 0)
	for row = 0, 8, 4 do
		for column = 1, 4 do
			result[row + column] = a[row + 1] * b[column] + a[row + 2] * b[4 + column] + a[row + 3] * b[8 + column]
		end
		result[row + 4] += a[row + 4]
	end
	return result
end

local function determinant(m)
	return m[1] * (m[6] * m[11] - m[7] * m[10])
		- m[2] * (m[5] * m[11] - m[7] * m[9])
		+ m[3] * (m[5] * m[10] - m[6] * m[9])
end

local function inverse(m)
	local scale = determinant(m)
	if math.abs(scale) < 1e-20 then
		return IDENTITY
	end
	scale = 1 / scale
	local a, b, c = (m[6] * m[11] - m[7] * m[10]) * scale, (m[3] * m[10] - m[2] * m[11]) * scale, (m[2] * m[7] - m[3] * m[6]) * scale
	local d, e, f = (m[7] * m[9] - m[5] * m[11]) * scale, (m[1] * m[11] - m[3] * m[9]) * scale, (m[3] * m[5] - m[1] * m[7]) * scale
	local g, h, i = (m[5] * m[10] - m[6] * m[9]) * scale, (m[2] * m[9] - m[1] * m[10]) * scale, (m[1] * m[6] - m[2] * m[5]) * scale
	return {
		a, b, c, -(a * m[4] + b * m[8] + c * m[12]),
		d, e, f, -(d * m[4] + e * m[8] + f * m[12]),
		g, h, i, -(g * m[4] + h * m[8] + i * m[12]),
	}
end

local function fromColumns(m)
	return { m[1], m[5], m[9], m[13], m[2], m[6], m[10], m[14], m[3], m[7], m[11], m[15] }
end

local function nodeMatrix(node)
	if node.matrix then
		return fromColumns(node.matrix)
	end
	local t, r, s = node.translation or { 0, 0, 0 }, node.rotation or { 0, 0, 0, 1 }, node.scale or { 1, 1, 1 }
	local x, y, z, w = r[1], r[2], r[3], r[4]
	return {
		(1 - 2 * (y * y + z * z)) * s[1], 2 * (x * y - z * w) * s[2], 2 * (x * z + y * w) * s[3], t[1],
		2 * (x * y + z * w) * s[1], (1 - 2 * (x * x + z * z)) * s[2], 2 * (y * z - x * w) * s[3], t[2],
		2 * (x * z - y * w) * s[1], 2 * (y * z + x * w) * s[2], (1 - 2 * (x * x + y * y)) * s[3], t[3],
	}
end

local function decodeBase64(text)
	local values = {}
	for index = 0, 63 do
		values[string.byte("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", index + 1)] = index
	end
	local result = buffer.create(#text // 4 * 3 + 3)
	local size, bits, held = 0, 0, 0
	for position = 1, #text do
		local value = values[string.byte(text, position)]
		if value then
			held = held * 64 + value
			bits += 6
			if bits >= 8 then
				bits -= 8
				local byte = held // 2 ^ bits
				held -= byte * 2 ^ bits
				buffer.writeu8(result, size, byte)
				size += 1
			end
		end
	end
	local trimmed = buffer.create(size)
	buffer.copy(trimmed, 0, result, 0, size)
	return trimmed
end

local function resolveUri(document, uri)
	if string.sub(uri, 1, 5) == "data:" then
		local comma = assert(string.find(uri, ",", 1, true), "malformed data URI")
		return decodeBase64(string.sub(uri, comma + 1)), nil
	end
	local decoded = string.gsub(uri, "%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end)
	return nil, document.Folder .. decoded
end

local function readBuffer(document, index)
	local known = document.Buffers[index]
	if known then
		return known, if known == document.Binary then document.BinaryStart else 0
	end
	local source = document.Json.buffers[index + 1]
	local data
	if source.uri then
		local embedded, path = resolveUri(document, source.uri)
		if embedded then
			data = embedded
		else
			local text = document.ReadFile(path)
			data = buffer.fromstring(assert(text, "missing buffer file"))
		end
	else
		data = assert(document.Binary, "missing binary chunk")
	end
	document.Buffers[index] = data
	return data, if data == document.Binary then document.BinaryStart else 0
end

local function openAccessor(document, index)
	local accessor = document.Json.accessors[index + 1]
	assert(accessor.bufferView and not accessor.sparse, "sparse accessors are not supported")
	local view = document.Json.bufferViews[accessor.bufferView + 1]
	local data, start = readBuffer(document, view.buffer)
	local components = COMPONENTS[accessor.type]
	local format = FORMATS[accessor.componentType]
	return {
		Data = data,
		Start = start + (view.byteOffset or 0) + (accessor.byteOffset or 0),
		Stride = view.byteStride or components * format[2],
		Count = accessor.count,
		Components = components,
		Read = format[1],
		Size = format[2],
		Scale = if accessor.normalized then 1 / format[3] else 1,
	}
end

local function readAccessor(document, index)
	local source = openAccessor(document, index)
	local data, components, read, size, scale = source.Data, source.Components, source.Read, source.Size, source.Scale
	local result = table.create(source.Count * components, 0)
	local out = 0
	for element = 0, source.Count - 1 do
		local offset = source.Start + element * source.Stride
		for component = 0, components - 1 do
			out += 1
			result[out] = read(data, offset + component * size) * scale
		end
	end
	return result, source.Count, components
end

local function packFloats(values, components)
	local data = buffer.create(math.max(#values, 1) * 4)
	for index, value in ipairs(values) do
		buffer.writef32(data, index * 4 - 4, value)
	end
	return data, 0, components * 4
end

local function readFloats(document, index)
	local source = openAccessor(document, index)
	if source.Read == buffer.readf32 then
		return source.Data, source.Start, source.Stride
	end
	return packFloats(readAccessor(document, index), source.Components)
end

local function imageIndex(texture)
	local extensions = texture.extensions
	if extensions then
		for _, name in ipairs(IMAGE_EXTENSIONS) do
			local extension = extensions[name]
			if extension and extension.source then
				return extension.source
			end
		end
	end
	return texture.source
end

local function readImage(document, reference)
	local texture = reference and document.Json.textures and document.Json.textures[reference.index + 1]
	local index = texture and imageIndex(texture)
	local image = index and document.Json.images and document.Json.images[index + 1]
	if not image then
		return nil
	end
	local known = document.Images[index]
	if known then
		return known
	end
	local value, load
	if image.bufferView then
		local view = document.Json.bufferViews[image.bufferView + 1]
		local data, start = readBuffer(document, view.buffer)
		start += view.byteOffset or 0
		load = function()
			local encoded = buffer.create(view.byteLength)
			buffer.copy(encoded, 0, data, start, view.byteLength)
			return encoded
		end
	else
		local embedded, path = resolveUri(document, image.uri)
		value = embedded or path
	end
	local source = { Key = document.Key .. "#" .. index, Value = value, Load = load, Name = document.Key }
	document.Images[index] = source
	return source
end

local function readMaterial(document, index)
	if not index then
		return document.DefaultMaterial
	end
	local known = document.Materials[index]
	if known then
		return known
	end
	local source = document.Json.materials[index + 1]
	local surface = source.pbrMetallicRoughness or {}
	local material = {
		Color = surface.baseColorFactor or { 1, 1, 1, 1 },
		Metallic = surface.metallicFactor or 1,
		Roughness = surface.roughnessFactor or 1,
		ColorImage = readImage(document, surface.baseColorTexture),
		SurfaceImage = readImage(document, surface.metallicRoughnessTexture),
		NormalImage = readImage(document, source.normalTexture),
		Cutoff = if source.alphaMode == "MASK" then source.alphaCutoff or 0.5 else 0,
		DoubleSided = source.doubleSided == true,
	}
	document.Materials[index] = material
	return material
end

local function triangleList(document, primitive, vertexCount)
	if not primitive.indices then
		local count = vertexCount // 3 * 3
		local result = buffer.create(math.max(count, 1) * 4)
		for index = 0, count - 1 do
			buffer.writeu32(result, index * 4, index)
		end
		return result, count
	end
	local source = openAccessor(document, primitive.indices)
	local count = source.Count // 3 * 3
	local result = buffer.create(math.max(count, 1) * 4)
	local data, start, stride, read = source.Data, source.Start, source.Stride, source.Read
	if read == buffer.readu32 and stride == 4 then
		buffer.copy(result, 0, data, start, count * 4)
	else
		for index = 0, count - 1 do
			buffer.writeu32(result, index * 4, read(data, start + index * stride))
		end
	end
	return result, count
end

local function readIndices(document, primitive, vertexCount)
	local mode = primitive.mode or 4
	if mode == 4 then
		return triangleList(document, primitive, vertexCount)
	end
	local source = if primitive.indices then readAccessor(document, primitive.indices) else nil
	local count = if source then #source else vertexCount
	local function at(index)
		return if source then source[index + 1] else index
	end
	local result = buffer.create(math.max(count - 2, 1) * 12)
	for corner = 0, count - 3 do
		local a, b, c
		if mode == 6 then
			a, b, c = at(0), at(corner + 1), at(corner + 2)
		elseif corner % 2 == 0 then
			a, b, c = at(corner), at(corner + 1), at(corner + 2)
		else
			a, b, c = at(corner + 1), at(corner), at(corner + 2)
		end
		buffer.writeu32(result, corner * 12, a)
		buffer.writeu32(result, corner * 12 + 4, b)
		buffer.writeu32(result, corner * 12 + 8, c)
	end
	return result, math.max(count - 2, 0) * 3
end

local function smoothNormals(positions, indices, indexCount)
	local sums = {}
	local keys = table.create(#positions // 3, "")
	for vertex = 0, #positions // 3 - 1 do
		local key = positions[vertex * 3 + 1] .. "," .. positions[vertex * 3 + 2] .. "," .. positions[vertex * 3 + 3]
		keys[vertex + 1] = key
		sums[key] = Vector3.zero
	end
	local function point(vertex)
		return Vector3.new(positions[vertex * 3 + 1], positions[vertex * 3 + 2], positions[vertex * 3 + 3])
	end
	for first = 0, indexCount - 3, 3 do
		local a = buffer.readu32(indices, first * 4)
		local b = buffer.readu32(indices, first * 4 + 4)
		local c = buffer.readu32(indices, first * 4 + 8)
		local origin = point(a)
		local normal = (point(b) - origin):Cross(point(c) - origin)
		if normal.Magnitude > 0 then
			normal = normal.Unit
			for _, vertex in ipairs({ a, b, c }) do
				sums[keys[vertex + 1]] += normal
			end
		end
	end
	local result = table.create(#positions, 0)
	for vertex, key in ipairs(keys) do
		local sum = sums[key]
		result[vertex * 3 - 2], result[vertex * 3 - 1], result[vertex * 3] = sum.X, sum.Y, sum.Z
	end
	return result
end

local function packColors(values, count, components)
	local result = buffer.create(count * 4)
	for vertex = 0, count - 1 do
		for channel = 0, 3 do
			local value = if channel < components then values[vertex * components + channel + 1] else 1
			buffer.writeu8(result, vertex * 4 + channel, math.clamp(value, 0, 1) * 255 + 0.5)
		end
	end
	return result
end

local function readWeights(document, attributes, count)
	local joints = readAccessor(document, attributes.JOINTS_0)
	local weights = readAccessor(document, attributes.WEIGHTS_0)
	for vertex = 0, count - 1 do
		local total = 0
		for slot = vertex * 4 + 1, vertex * 4 + 4 do
			total += weights[slot]
		end
		if total > 0 then
			for slot = vertex * 4 + 1, vertex * 4 + 4 do
				weights[slot] /= total
			end
		else
			joints[vertex * 4 + 1], weights[vertex * 4 + 1] = 0, 1
		end
	end
	return joints, weights
end

local function flipTriangles(indices, count)
	for first = 0, count - 3, 3 do
		local b, c = buffer.readu32(indices, first * 4 + 4), buffer.readu32(indices, first * 4 + 8)
		buffer.writeu32(indices, first * 4 + 4, c)
		buffer.writeu32(indices, first * 4 + 8, b)
	end
end

local function readVertices(document, attributes, matrix, count, indices, indexCount)
	local readf32, writef32 = buffer.readf32, buffer.writef32
	local points, pointStart, pointStride = readFloats(document, attributes.POSITION)
	local normals, normalStart, normalStride
	if attributes.NORMAL then
		normals, normalStart, normalStride = readFloats(document, attributes.NORMAL)
	else
		local smooth = smoothNormals(readAccessor(document, attributes.POSITION), indices, indexCount)
		normals, normalStart, normalStride = packFloats(smooth, 3)
	end
	local vertices = buffer.create(math.max(count, 1) * 32)
	local m1, m2, m3, m4, m5, m6, m7, m8, m9, m10, m11, m12 = table.unpack(matrix)
	local r1, r2, r3, _, r5, r6, r7, _, r9, r10, r11 = table.unpack(inverse(matrix))
	for vertex = 0, count - 1 do
		local offset = vertex * 32
		local point = pointStart + vertex * pointStride
		local normal = normalStart + vertex * normalStride
		local x, y, z = readf32(points, point), readf32(points, point + 4), readf32(points, point + 8)
		local nx, ny, nz = readf32(normals, normal), readf32(normals, normal + 4), readf32(normals, normal + 8)
		writef32(vertices, offset, m1 * x + m2 * y + m3 * z + m4)
		writef32(vertices, offset + 4, m5 * x + m6 * y + m7 * z + m8)
		writef32(vertices, offset + 8, m9 * x + m10 * y + m11 * z + m12)
		writef32(vertices, offset + 12, r1 * nx + r5 * ny + r9 * nz)
		writef32(vertices, offset + 16, r2 * nx + r6 * ny + r10 * nz)
		writef32(vertices, offset + 20, r3 * nx + r7 * ny + r11 * nz)
	end
	if attributes.TEXCOORD_0 then
		local uvs, start, stride = readFloats(document, attributes.TEXCOORD_0)
		for vertex = 0, count - 1 do
			buffer.copy(vertices, vertex * 32 + 24, uvs, start + vertex * stride, 8)
		end
	end
	return vertices
end

local function readPrimitive(document, primitive, matrix, bones)
	local attributes = primitive.attributes
	local count = document.Json.accessors[attributes.POSITION + 1].count
	local indices, indexCount = readIndices(document, primitive, count)
	local vertices = readVertices(document, attributes, matrix, count, indices, indexCount)
	if determinant(matrix) < 0 then
		flipTriangles(indices, indexCount)
	end
	local colors = nil
	if attributes.COLOR_0 then
		local values, _, components = readAccessor(document, attributes.COLOR_0)
		colors = packColors(values, count, components)
	end
	local mesh = {
		Vertices = vertices,
		VertexCount = count,
		Indices = indices,
		IndexCount = indexCount,
		Colors = colors,
		Material = readMaterial(document, primitive.material),
	}
	if bones and attributes.JOINTS_0 and attributes.WEIGHTS_0 then
		mesh.Joints, mesh.Weights = readWeights(document, attributes, count)
		mesh.Bones = bones
	end
	return mesh
end

local function readBones(document, skin, globals, rootInverse)
	local values = if skin.inverseBindMatrices then readAccessor(document, skin.inverseBindMatrices) else nil
	local bones = {}
	for index, joint in ipairs(skin.joints) do
		local inverseBind = IDENTITY
		if values then
			inverseBind = fromColumns(table.move(values, index * 16 - 15, index * 16, 1, {}))
		end
		bones[index] = {
			Name = document.Json.nodes[joint + 1].name,
			Bind = multiply(rootInverse, globals[joint] or IDENTITY),
			InverseBind = inverseBind,
		}
	end
	return bones
end

local function openDocument(text, key, folder, readFile)
	local json, binary, binaryStart = text, nil, 0
	if string.sub(text, 1, 4) == "glTF" then
		local data = buffer.fromstring(text)
		local offset = 12
		while offset + 8 <= buffer.len(data) do
			local size, kind = buffer.readu32(data, offset), buffer.readu32(data, offset + 4)
			if kind == 0x4E4F534A then
				json = string.sub(text, offset + 9, offset + 8 + size)
			elseif kind == 0x004E4942 and not binary then
				binary, binaryStart = data, offset + 8
			end
			offset += 8 + size
		end
	end
	local decoded = HttpService:JSONDecode(json)
	for _, extension in ipairs(decoded.extensionsRequired or {}) do
		assert(not UNSUPPORTED[extension], extension .. " is not supported")
	end
	return {
		Json = decoded,
		Binary = binary,
		BinaryStart = binaryStart,
		Key = key,
		Folder = folder,
		ReadFile = readFile,
		Buffers = {},
		Images = {},
		Materials = {},
		DefaultMaterial = {
			Color = { 1, 1, 1, 1 },
			Metallic = 1,
			Roughness = 1,
			Cutoff = 0,
			DoubleSided = false,
		},
	}
end

local Gltf = { multiply = multiply, inverse = inverse }

function Gltf.parse(text, key, folder, readFile, meshIndex)
	local document = openDocument(text, key, folder, readFile)
	local json = document.Json
	local nodes = json.nodes or {}
	local scene = json.scenes and json.scenes[(json.scene or 0) + 1]
	local roots = if scene then scene.nodes or {} else { 0 }
	local globals = {}
	local instances = {}
	local skinned = false
	local function visit(index, parent)
		local node = nodes[index + 1]
		local matrix = multiply(parent, nodeMatrix(node))
		globals[index] = matrix
		if node.mesh then
			instances[#instances + 1] = { Node = node, Matrix = matrix }
			if node.skin then
				for _, primitive in ipairs(json.meshes[node.mesh + 1].primitives) do
					skinned = skinned or primitive.attributes.JOINTS_0 ~= nil
				end
			end
		end
		for _, child in ipairs(node.children or {}) do
			visit(child, matrix)
		end
	end
	for _, root in ipairs(roots) do
		visit(root, IDENTITY)
	end

	local rootInverse = if #roots == 1 then inverse(nodeMatrix(nodes[roots[1] + 1])) else IDENTITY
	local skins = {}
	local meshes = {}
	local counted = 0
	for _, instance in ipairs(instances) do
		local node = instance.Node
		local bones = nil
		if skinned and node.skin then
			bones = skins[node.skin] or readBones(document, json.skins[node.skin + 1], globals, rootInverse)
			skins[node.skin] = bones
		end
		for _, primitive in ipairs(json.meshes[node.mesh + 1].primitives) do
			local mode = primitive.mode or 4
			if mode >= 4 and primitive.attributes.POSITION then
				counted += 1
				if meshIndex == 0 or meshIndex == counted then
					local matrix = if skinned then IDENTITY else instance.Matrix
					meshes[#meshes + 1] = readPrimitive(document, primitive, matrix, bones)
				end
			end
		end
	end
	assert(#meshes > 0, "the file has no triangle meshes")
	return meshes
end

return Gltf
