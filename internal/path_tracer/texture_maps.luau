local MAP_SHADER = require("@internal/path_tracer/map_shader")

local MEMORY_BUDGET = 96 * 1024 * 1024
local ARRAY_BUDGET = 64 * 1024 * 1024
local LARGEST_SIZE = 2048
local SMALLEST_SIZE = 64
local FIRST_LOAD_SECONDS = 0.25
local MAX_LAYERS = 1024
local MAX_BATCH_DISPATCHES = 64
local FIRST_BINDING = 8
local FILL_PASS = 9
local ARRAYS = { "Color", "Surface", "Detail" }
local PASSES = {
	Color = { Pass = 0, Array = "Color", Bits = 1, Srgb = true },
	Normal = { Pass = 1, Array = "Surface", Bits = 2 },
	Roughness = { Pass = 2, Array = "Surface", Bits = 4 },
	Metalness = { Pass = 3, Array = "Surface", Bits = 8 },
	Height = { Pass = 4, Array = "Detail", Bits = 16 },
	Occlusion = { Pass = 5, Array = "Color", Bits = 32 },
	Emission = { Pass = 6, Array = "Detail", Bits = 64, Srgb = true },
	ColorAlpha = { Pass = 7, Array = "Color", Bits = 1, Srgb = true },
	RoughnessMetalness = { Pass = 8, Array = "Surface", Bits = 12 },
	EmissionMask = { Pass = 9, Array = "Detail", Bits = 64 },
}
local PASS_ORDER = {
	"Color",
	"ColorAlpha",
	"Occlusion",
	"Normal",
	"Roughness",
	"Metalness",
	"RoughnessMetalness",
	"Height",
	"Emission",
	"EmissionMask",
}

local arrays = {}
local queue = {}
local failed = {}
local pipeline = nil
local dynamicKeys = 0

local TextureMaps = {}

function TextureMaps.source(value, name, nearest)
	if type(value) == "string" then
		if value == "" then
			return nil
		end
		return { Key = value, Value = value, Name = name, Nearest = nearest }
	end
	return if value then { Value = value, Name = name, Nearest = nearest } else nil
end

function TextureMaps.invalidate()
	table.clear(queue)
	table.clear(failed)
	for _, array in pairs(arrays) do
		table.clear(array.Layers)
	end
end

function TextureMaps.reset()
	table.clear(arrays)
	table.clear(queue)
	table.clear(failed)
	pipeline = nil
end

local function destroyTextures(compute)
	for _, array in pairs(arrays) do
		pcall(function()
			compute:DestroyTexture(array.Texture)
		end)
	end
	table.clear(arrays)
	table.clear(queue)
end

function TextureMaps.destroy(compute)
	destroyTextures(compute)
	if pipeline then
		pcall(function()
			compute:DestroyPipeline(pipeline)
		end)
	end
	TextureMaps.reset()
end

local function createArray(compute, size, layers)
	return assert(compute:CreateTexture({
		Dimension = "2DArray",
		Width = size,
		Height = size,
		Layers = layers,
		Format = "RGBA8",
		Usage = { "Storage", "Sampled" },
	}))
end

local function runPasses(compute, passes)
	local constants = buffer.create(12)
	for first = 1, #passes, MAX_BATCH_DISPATCHES do
		assert(compute:BeginCommands())
		for index = first, math.min(first + MAX_BATCH_DISPATCHES - 1, #passes) do
			local size, layer, pass = table.unpack(passes[index])
			buffer.writeu32(constants, 0, size)
			buffer.writeu32(constants, 4, layer)
			buffer.writeu32(constants, 8, pass)
			assert(compute:SetPushConstants(constants))
			assert(compute:DispatchShader(math.ceil(size / 8), math.ceil(size / 8)))
		end
		assert(compute:SubmitCommands())
		local deadline = os.clock() + 10
		repeat
			local done, pollError = compute:PollShader()
			assert(not pollError, pollError)
			assert(done or os.clock() < deadline, "copying the texture maps took too long")
		until done
	end
end

local function loadTexture(compute, source, srgb)
	local ok, id, reason = pcall(function()
		return compute:LoadTexture(if source.Load then source.Load() else source.Value, {
			ColorSpace = if srgb then "SRGB" else "Linear",
			Filter = if source.Nearest then "Nearest" else "Linear",
		})
	end)
	if ok and id then
		return id
	end
	return nil, if ok then reason else id
end

local function sourceKey(source)
	if not source.Key then
		dynamicKeys += 1
		source.Key = "dynamic" .. dynamicKeys
	end
	return source.Key .. (if source.Nearest then "|nearest" else "")
end

local function planLayers(requests)
	local plan = {}
	for _, name in ipairs(ARRAYS) do
		plan[name] = { Entries = {}, Index = {} }
	end
	for _, maps in ipairs(requests) do
		maps.Entries = {}
		for _, name in ipairs(ARRAYS) do
			local uses, keys = {}, {}
			for _, kind in ipairs(PASS_ORDER) do
				local source = maps.Sources[kind]
				if source and PASSES[kind].Array == name then
					uses[#uses + 1] = { Kind = kind, Source = source }
					keys[#keys + 1] = kind .. "=" .. sourceKey(source)
				end
			end
			if #uses > 0 then
				local array = plan[name]
				local key = table.concat(keys, "\0")
				local entry = array.Index[key]
				if not entry and #array.Entries < MAX_LAYERS then
					entry = { Key = key, Uses = uses }
					array.Entries[#array.Entries + 1] = entry
					array.Index[key] = entry
				elseif not entry then
					plan.Dropped = (plan.Dropped or 0) + 1
				end
				maps.Entries[name] = entry
			end
		end
	end
	if plan.Dropped then
		warn("Path tracer: too many textures, leaving out", plan.Dropped)
	end
	return plan
end

local function chooseSizes(plan)
	local sizes = {}
	for _, name in ipairs(ARRAYS) do
		sizes[name] = if #plan[name].Entries == 0 then 1 else LARGEST_SIZE
	end
	local function bytes(name)
		return math.max(#plan[name].Entries, 1) * sizes[name] ^ 2 * 4
	end
	while true do
		local total, largest = 0, ARRAYS[1]
		for _, name in ipairs(ARRAYS) do
			total += bytes(name)
			largest = if bytes(name) > bytes(largest) then name else largest
		end
		local fits = total <= MEMORY_BUDGET and bytes(largest) <= ARRAY_BUDGET
		if fits or sizes[largest] <= SMALLEST_SIZE then
			return sizes
		end
		sizes[largest] /= 2
	end
end

local function canReuse(plan, sizes)
	for _, name in ipairs(ARRAYS) do
		local array = arrays[name]
		if not array or #plan[name].Entries > array.Capacity then
			return false
		end
		if #plan[name].Entries > 0 and sizes[name] > array.Size * 2 then
			return false
		end
	end
	return true
end

local function createArrays(compute, plan, sizes)
	destroyTextures(compute)
	for index, name in ipairs(ARRAYS) do
		local count = math.max(#plan[name].Entries, 1)
		local room = ARRAY_BUDGET // (sizes[name] ^ 2 * 4)
		local capacity = math.clamp(count + count // 8, count, math.max(math.min(room, MAX_LAYERS), count))
		arrays[name] = {
			Texture = createArray(compute, sizes[name], capacity),
			Size = sizes[name],
			Capacity = capacity,
			Layers = {},
		}
		assert(compute:BindTexture(FIRST_BINDING + index - 1, arrays[name].Texture))
	end
end

local function assignLayers(plan)
	local added = {}
	for index, name in ipairs(ARRAYS) do
		local array = arrays[name]
		local kept, used = {}, {}
		for _, entry in ipairs(plan[name].Entries) do
			local layer = array.Layers[entry.Key]
			if layer then
				kept[entry.Key] = layer
				used[layer] = true
			end
		end
		local free = 0
		for _, entry in ipairs(plan[name].Entries) do
			if not kept[entry.Key] then
				while used[free] do
					free += 1
				end
				kept[entry.Key] = free
				used[free] = true
				added[#added + 1] = { Name = name, Fill = FILL_PASS + index, Layer = free, Entry = entry }
			end
		end
		array.Layers = kept
	end
	return added
end

local function enqueue(added)
	local files = {}
	for _, item in ipairs(added) do
		local size = arrays[item.Name].Size
		for _, use in ipairs(item.Entry.Uses) do
			local pass, source = PASSES[use.Kind], use.Source
			local key = (if pass.Srgb then "s" else "l") .. sourceKey(source)
			local file = files[key]
			if not file then
				file = { Source = source, Srgb = pass.Srgb, Copies = {}, Layers = {} }
				files[key] = file
				queue[#queue + 1] = file
			end
			table.insert(file.Copies, { size, item.Layer, pass.Pass })
			table.insert(file.Layers, { item.Name, item.Entry.Key })
		end
	end
end

local function forget(file)
	for _, layer in ipairs(file.Layers) do
		if arrays[layer[1]] then
			arrays[layer[1]].Layers[layer[2]] = nil
		end
	end
end

local function usePipeline(compute, blankTexture)
	pipeline = pipeline
		or assert(compute:CreatePipeline(MAP_SHADER, {
			[0] = "SampledTexture",
			[1] = "StorageTexture",
			[2] = "StorageTexture",
			[3] = "StorageTexture",
		}))
	assert(compute:UsePipeline(pipeline))
	assert(compute:BindTexture(0, blankTexture))
	for index, name in ipairs(ARRAYS) do
		assert(compute:BindTexture(index, arrays[name].Texture))
	end
end

local function loadNext(compute, blankTexture)
	local file = table.remove(queue, 1)
	local texture, reason = loadTexture(compute, file.Source, file.Srgb)
	if not texture then
		failed[sourceKey(file.Source)] = file
		warn("Path tracer: could not load a texture of", file.Source.Name, reason)
		return false
	end
	assert(compute:BindTexture(0, texture))
	runPasses(compute, file.Copies)
	assert(compute:BindTexture(0, blankTexture))
	compute:DestroyTexture(texture)
	return true
end

function TextureMaps.retryFailed()
	for _, file in pairs(failed) do
		forget(file)
	end
	table.clear(failed)
end

function TextureMaps.pending()
	return #queue
end

function TextureMaps.stream(compute, blankTexture, tracePipeline, seconds)
	local complete = true
	if #queue > 0 then
		local deadline = os.clock() + seconds
		usePipeline(compute, blankTexture)
		repeat
			complete = loadNext(compute, blankTexture) and complete
		until #queue == 0 or os.clock() >= deadline
		assert(compute:UsePipeline(tracePipeline or 0))
	end
	return complete
end

function TextureMaps.prepare(compute, requests, blankTexture, tracePipeline)
	local plan = planLayers(requests)
	for _, file in ipairs(queue) do
		forget(file)
	end
	table.clear(queue)
	local sizes = chooseSizes(plan)
	if not canReuse(plan, sizes) then
		createArrays(compute, plan, sizes)
	end
	local added = assignLayers(plan)
	if #added > 0 then
		local fills = {}
		for index, item in ipairs(added) do
			fills[index] = { arrays[item.Name].Size, item.Layer, item.Fill }
		end
		usePipeline(compute, blankTexture)
		runPasses(compute, fills)
		assert(compute:UsePipeline(tracePipeline or 0))
		enqueue(added)
		TextureMaps.stream(compute, blankTexture, tracePipeline, FIRST_LOAD_SECONDS)
	end
	for _, maps in ipairs(requests) do
		maps.Bits = 0
		maps.Slots = {}
		for _, name in ipairs(ARRAYS) do
			local entry = maps.Entries[name]
			if entry then
				maps.Slots[name] = arrays[name].Layers[entry.Key]
				for _, use in ipairs(entry.Uses) do
					if not failed[sourceKey(use.Source)] then
						maps.Bits += PASSES[use.Kind].Bits
					end
				end
			end
		end
	end
end

return TextureMaps
