if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")
local tokens = UI.tokens
local colors = tokens.color
local metrics = UI.metrics
local ProfilerService = game:GetService("ProfilerService")
local PlaytestTree = require("@internal/playtest_tree")
local RunService = game:GetService("RunService")

local WINDOW_NAME = "SceneAnalysis"
local ROW_HEIGHT = metrics.propertyRow or 22
local PAD = metrics.panelInset or 6
local REFRESH_INTERVAL = 1.25
local MAX_TREEMAP_ITEMS = 240
local MAX_GROUPS = 8
local OVERSCAN = 6

local modes = {
	{ value = "scripts", label = "Script Memory Usage" },
	{ value = "memory", label = "Memory Overview" },
	{ value = "unparented", label = "Unparented Instances" },
	{ value = "instances", label = "Instance Composition" },
	{ value = "audio", label = "Audio Memory" },
	{ value = "animation", label = "Animation Memory" },
	{ value = "triangles", label = "Triangle Composition" },
	{ value = "render", label = "Profiler Render Stats" },
}

local modeStats

local function safeCall(methodName, ...)
	if PlaytestTree.role then
		return PlaytestTree.profiler(methodName, ...)
	end
	local method = ProfilerService[methodName]
	if type(method) ~= "function" then
		return nil, methodName .. " is not exposed by ProfilerService"
	end
	local args = table.pack(...)
	local ok, result = pcall(function()
		return method(ProfilerService, table.unpack(args, 1, args.n))
	end)
	if not ok then
		return nil, tostring(result)
	end
	return result
end

local function formatInt(value)
	local text = tostring(math.floor(tonumber(value) or 0))
	local reversed = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (reversed:gsub("^,", ""))
end

local function formatMemory(bytes)
	bytes = math.max(0, tonumber(bytes) or 0)
	if bytes >= 1024 * 1024 then
		return string.format("%.2f MB", bytes / (1024 * 1024))
	elseif bytes >= 1024 then
		return string.format("%.1f KB", bytes / 1024)
	end
	return string.format("%d B", math.floor(bytes))
end

local function basename(path)
	return string.match(path, "([^%.:/\\]+)$") or path
end

local function rootName(path, fallback)
	return string.match(path, "^([^%.:/\\]+)") or fallback
end

local function contrastText(color)
	local function linear(value)
		return value <= 0.04045 and value / 12.92 or ((value + 0.055) / 1.055) ^ 2.4
	end
	local luminance = 0.2126 * linear(color.R) + 0.7152 * linear(color.G) + 0.0722 * linear(color.B)
	return luminance > 0.179 and Color3.new(0, 0, 0) or Color3.new(1, 1, 1)
end

local function makeEntry(id, name, path, value, valueText, group, detail)
	return {
		id = id,
		name = tostring(name or "Unknown"),
		path = tostring(path or ""),
		value = math.max(0, tonumber(value) or 0),
		valueText = tostring(valueText or "--"),
		group = tostring(group or "Other"),
		detail = tostring(detail or ""),
	}
end

local function collectScripts()
	local scripts, err = safeCall("GetScripts")
	if type(scripts) ~= "table" then
		return {}, 0, err or "No script statistics have been reported yet."
	end

	local result = {}
	local totalBytes = 0
	for _, item in ipairs(scripts) do
		local path = tostring(item.Name or "Unknown")
		local bytes = math.max(0, tonumber(item.LiveBytes) or 0)
		totalBytes += bytes
		local name = basename(path)
		local root = rootName(path, "Scripts")
		local threads = tonumber(item.AliveThreads or item.Threads) or 0
		result[#result + 1] = makeEntry(
			"script|" .. path,
			name,
			path,
			bytes,
			formatMemory(bytes),
			root,
			string.format("%d live threads", threads)
		)
	end

	table.sort(result, function(a, b)
		if a.value ~= b.value then
			return a.value > b.value
		end
		return a.path < b.path
	end)
	return result, totalBytes
end

local function collectInstances()
	local stats, err = safeCall("GetInstanceStats")
	if type(stats) ~= "table" or type(stats.classes) ~= "table" then
		return {}, 0, err or "Instance composition is unavailable."
	end

	local result = {}
	for _, item in ipairs(stats.classes) do
		local name = tostring(item.name or "Unknown")
		local live = math.max(0, tonumber(item.live) or 0)
		local destroyed = math.max(0, tonumber(item.destroyed) or 0)
		if live > 0 then
			result[#result + 1] = makeEntry(
				"instance|live|" .. name,
				name,
				"Live instances · " .. name,
				live,
				formatInt(live),
				"Live Instances",
				string.format("%s tracked · %s destroyed · %s parented · %s unparented",
					formatInt(item.tracked), formatInt(destroyed),
					formatInt(item.parented), formatInt(item.unparented))
			)
		end
		if destroyed > 0 then
			result[#result + 1] = makeEntry(
				"instance|destroyed|" .. name,
				name .. " (destroyed)",
				"Retained userdata · " .. name,
				destroyed,
				formatInt(destroyed),
				"Destroyed but Retained",
				"Destroyed instances still retained by userdata"
			)
		end
	end
	table.sort(result, function(a, b)
		if a.value ~= b.value then
			return a.value > b.value
		end
		return a.name < b.name
	end)
	modeStats = stats
	return result, tonumber(stats.live) or 0
end

local function collectUnparented()
	local stats, err = safeCall("GetUnparentedInstances", 1024)
	if type(stats) ~= "table" or type(stats.instances) ~= "table" then
		return {}, 0, err or "Unparented-instance statistics are unavailable."
	end

	local result = {}
	for index, item in ipairs(stats.instances) do
		local name = tostring(item.name or "Unknown")
		local className = tostring(item.className or "Unknown")
		result[#result + 1] = makeEntry(
			"orphan|" .. className .. "|" .. name .. "|" .. index,
			name,
			"<No Parent> / " .. className,
			1,
			"1",
			className,
			"Live instance with no parent"
		)
	end
	modeStats = stats
	local detail = stats.truncated and "Results are capped; increase the GetUnparentedInstances limit to inspect more." or nil
	return result, tonumber(stats.total) or 0, detail
end

local function collectAudio()
	local stats, err = safeCall("GetAudioStats")
	if type(stats) ~= "table" then
		return {}, 0, err or "Audio statistics are unavailable."
	end

	local result = {}
	local function addBytes(id, name, value, group, source)
		value = math.max(0, tonumber(value) or 0)
		if value > 0 then
			result[#result + 1] = makeEntry(id, name, source, value, formatMemory(value), group, "Sample payload or source bytes")
		end
	end
	local function addCount(id, name, value, detail)
		value = math.max(0, tonumber(value) or 0)
		if value > 0 then
			result[#result + 1] = makeEntry(id, name, "ProfilerService.GetAudioStats", value, formatInt(value), "Runtime Counts", detail)
		end
	end

	for _, asset in ipairs(stats.assets or {}) do
		local bytes = math.max(0, tonumber(asset.bytes) or 0)
		if bytes > 0 then
			result[#result + 1] = makeEntry(
				"audioasset|" .. tostring(asset.name),
				tostring(asset.name or "Audio asset"),
				tostring(asset.path or "AssetStore Audio"),
				bytes,
				formatMemory(bytes),
				"Audio Asset Store",
				"Encoded/source asset bytes"
			)
		end
	end
	addBytes("audio|editable", "EditableSound sample arrays", stats.editableSampleBytes, "Editable PCM Buffers", "EditableSound samples")
	for _, sound in ipairs(stats.soundDetails or {}) do
		if sound.isLoaded then
			local name = tostring(sound.name or "Sound")
			local source = tostring(sound.source or "")
			local pcmBytes = math.max(0, tonumber(sound.pcmSamplePayloadBytes) or 0)
			if pcmBytes > 0 then
				result[#result + 1] = makeEntry(
					"audiosound|pcm|" .. name .. "|" .. source,
					name,
					source,
					pcmBytes,
					formatMemory(pcmBytes),
					"Loaded PCM Buffers",
					"PCM sample payload; excludes allocator/decoder overhead"
				)
			else
				result[#result + 1] = makeEntry(
					"audiosound|file|" .. name .. "|" .. source,
					name,
					source,
					1,
					"Decoder-managed",
					"File-backed Sound Instances",
					"Loaded file-backed sound; miniaudio decoder memory is not exposed"
				)
			end
		end
	end
	addCount("audio|sounds", "Sound instances", stats.sounds, "Live Sound objects")
	addCount("audio|loaded", "Loaded sounds", stats.loadedSounds, "Loaded Sound objects")
	addCount("audio|playing", "Playing sounds", stats.playingSounds, "Currently playing Sound objects")
	addCount("audio|file", "File-backed sounds", stats.loadedFileSounds, "Loaded file-backed sounds")
	addCount("audio|pcm", "PCM-backed sounds", stats.loadedPcmSounds, "Loaded PCM-backed sounds")
	addCount("audio|editablecount", "EditableSound instances", stats.editableSounds, "Live EditableSound objects")

	modeStats = stats
	local notes = {}
	if stats.fileDecoderMemoryMeasured == false then
		notes[#notes + 1] = "File decoder resident memory is not exposed by miniaudio; only PCM sample payload and asset-store source bytes are shown."
	end
	if stats.soundDetailsTruncated or stats.audioAssetsTruncated then
		notes[#notes + 1] = "Audio detail rows are capped at 1,024; aggregate counts and bytes remain complete."
	end
	return result, 0, #notes > 0 and table.concat(notes, " ") or nil
end

local function collectAnimation()
	local stats, err = safeCall("GetAnimationStats")
	if type(stats) ~= "table" then
		return {}, 0, err or "Animation statistics are unavailable."
	end

	local result = {}
	local function addCount(key, name, value, detail)
		value = math.max(0, tonumber(value) or 0)
		if value > 0 then
			result[#result + 1] = makeEntry(
				"animation|" .. key,
				name,
				"ProfilerService.GetAnimationStats",
				value,
				formatInt(value),
				"Animation Runtime",
				detail
			)
		end
	end

	addCount("animations", "Animation objects", stats.animations, "Live Animation instances")
	addCount("animators", "Animator objects", stats.animators, "Live Animator instances")
	addCount("tracks", "Animation tracks", stats.tracks, "Live AnimationTrack instances")
	addCount("playing", "Playing tracks", stats.playingTracks, "Tracks currently playing")
	addCount("sequences", "Keyframe sequences", stats.keyframeSequences, "KeyframeSequence instances")
	addCount("keyframes", "Keyframes", stats.keyframes, "Keyframe instances")
	addCount("poses", "Poses", stats.poses, "Pose instances")
	addCount("nativeClips", "Native mesh animation clips", stats.nativeAnimationClipCount, "Unique native mesh clip records")
	local nativeClipBytes = math.max(0, tonumber(stats.nativeClipCpuBufferBytes) or 0)
	if nativeClipBytes > 0 then
		result[#result + 1] = makeEntry(
			"animation|nativeclipbuffers",
			"Native animation clip buffers",
			"Loaded KineMesh animations",
			nativeClipBytes,
			formatMemory(nativeClipBytes),
			"Native Clip CPU Buffers",
			tostring(stats.nativeClipCpuBufferBytesScope or "CPU vector capacities")
		)
	end
	for _, animation in ipairs(stats.animationDetails or {}) do
		local name = tostring(animation.name or "Animation")
		local source = tostring(animation.source or "")
		result[#result + 1] = makeEntry(
			"animation|object|" .. name .. "|" .. source,
			name,
			source,
			1,
			"1",
			"Animation Objects",
			"Clip index " .. formatInt(animation.clipIndex)
		)
	end
	for _, track in ipairs(stats.trackDetails or {}) do
		local name = tostring(track.name or "AnimationTrack")
		local isPlaying = track.isPlaying == true
		result[#result + 1] = makeEntry(
			"animation|track|" .. name .. "|" .. tostring(track.animation),
			name,
			tostring(track.animation or "Unbound animation"),
			1,
			isPlaying and "Playing" or "Stopped",
			"Animation Tracks",
			string.format("%.2f / %.2f s · speed %.2f · weight %.2f",
				tonumber(track.timePosition) or 0,
				tonumber(track.length) or 0,
				tonumber(track.speed) or 0,
				tonumber(track.weightCurrent) or 0)
		)
	end
	for _, asset in ipairs(stats.assets or {}) do
		local bytes = math.max(0, tonumber(asset.bytes) or 0)
		if bytes > 0 then
			result[#result + 1] = makeEntry(
				"animation|asset|" .. tostring(asset.name),
				tostring(asset.name or "Animation asset"),
				tostring(asset.path or "AssetStore Animation"),
				bytes,
				formatMemory(bytes),
				"Animation Asset Store",
				"Encoded/source asset bytes, not decoded native clip memory"
			)
		end
	end

	modeStats = stats
	local notes = {}
	if stats.nativeClipCpuBufferBytesMeasured == false then
		notes[#notes + 1] = "Native clip CPU buffers are not available on this target; source assets and live tracks are still reported."
	end
	if stats.animationsTruncated or stats.tracksTruncated or stats.assetsTruncated then
		notes[#notes + 1] = "Animation, track, and asset detail rows are capped at 1,024; aggregate counts and bytes remain complete."
	end
	return result, 0, #notes > 0 and table.concat(notes, " ") or nil
end

local function collectTriangles()
	local stats, err = safeCall("GetMeshStats", 1024)
	if type(stats) ~= "table" or type(stats.meshes) ~= "table" then
		return {}, 0, err or "Native mesh statistics are unavailable."
	end

	local result = {}
	for _, mesh in ipairs(stats.meshes) do
		local name = tostring(mesh.name or mesh.className or "Mesh")
		local className = tostring(mesh.className or "Mesh")
		local references = tonumber(mesh.references) or 1
		local triangles = math.max(0, tonumber(mesh.triangleCount) or 0)
		local cpuBytes = math.max(0, tonumber(mesh.cpuGeometryBufferBytes) or 0)
		if triangles > 0 then
			result[#result + 1] = makeEntry(
				"mesh|triangles|" .. className .. "|" .. name,
				name,
				className .. " · " .. formatInt(references) .. " references",
				triangles * references,
				formatInt(triangles * references),
				"Triangles",
				formatInt(mesh.vertexCount) .. " vertices · " .. formatInt(mesh.indexCount) .. " indices"
			)
		end
		if cpuBytes > 0 then
			result[#result + 1] = makeEntry(
				"mesh|cpu|" .. className .. "|" .. name,
				name,
				className .. " CPU geometry",
				cpuBytes,
				formatMemory(cpuBytes),
				"CPU Geometry Buffers",
				"Vector capacity bytes for unique loaded mesh"
			)
		end
	end

	modeStats = stats
	if stats.nativeMeshMetricsAvailable == false then
		return result, tonumber(stats.triangleCount) or 0, "Native mesh counters are not available on this target."
	end
	local note = stats.truncated and "The mesh details list is capped; summary totals include all loaded meshes." or nil
	return result, tonumber(stats.triangleCount) or 0, note
end

local function collectMemory()
	local stats, err = safeCall("GetMemoryStats")
	if type(stats) ~= "table" then
		return {}, 0, err or "Memory statistics are unavailable."
	end

	local result = {}
	local function addBytes(id, name, value, group, source)
		value = math.max(0, tonumber(value) or 0)
		if value > 0 then
			result[#result + 1] = makeEntry(id, name, source, value, formatMemory(value), group, "Reported byte payload/capacity")
		end
	end

	addBytes("memory|luau", "Luau heap", stats.luauHeapBytes, "Memory Components", "ProfilerService Lua VM heap")
	if stats.assetStore and type(stats.assetStore.assets) == "table" then
		for _, item in ipairs(stats.assetStore.assets) do
			addBytes(
				"memory|asset|" .. tostring(item.kind) .. "|" .. tostring(item.name),
				tostring(item.name or "Asset"),
				item.bytes,
				"Asset Store · " .. tostring(item.kind),
				tostring(item.path or "Stored source/encoded bytes")
			)
		end
	else
		addBytes("memory|assets", "Asset store", stats.assetStore and stats.assetStore.totalBytes, "Asset Store", "Stored source/encoded bytes")
	end
	addBytes("memory|editable", "EditableSound samples", stats.audio and stats.audio.editableSampleBytes, "Memory Components", "PCM sample arrays")
	addBytes("memory|pcm", "Loaded PCM samples", stats.audio and stats.audio.pcmSamplePayloadBytes, "Memory Components", "PCM sample payload")
	addBytes("memory|mesh", "Mesh CPU geometry", stats.meshes and stats.meshes.cpuGeometryBufferBytes, "Memory Components", "Unique native mesh vector capacities")
	addBytes("memory|animation", "Native animation clip buffers", stats.animation and stats.animation.nativeClipCpuBufferBytes, "Memory Components", "Unique KineMesh animation vector/string capacities")
	addBytes("memory|compute", "Compute textures", stats.computeTextures and stats.computeTextures.bytes, "Compute Texture Bytes", "Vulkan compute texture allocations")

	modeStats = stats
	local note = "Subsystem byte counters have different ownership scopes; do not sum them into a process-RAM total."
	if stats.assetStore and stats.assetStore.truncated then
		note ..= " Asset detail rows are capped at 2,048; kind totals and byte totals remain complete."
	end
	return result, 0, note
end

local function collectRenderStats()
	local stats, err = safeCall("GetFrameStats", false)
	if type(stats) ~= "table" then
		return {}, nil, err or "Frame statistics are unavailable."
	end

	local result = {}
	modeStats = stats
	local function addMetric(group, name, value, suffix)
		value = tonumber(value)
		if value == nil then
			return
		end
		local formatted
		if suffix == "ms" then
			formatted = string.format("%.3f ms", value)
		elseif suffix == "Hz" then
			formatted = string.format("%.1f Hz", value)
		elseif suffix == "%" then
			formatted = string.format("%.1f%%", value * 100)
		else
			formatted = formatInt(value)
		end
		result[#result + 1] = makeEntry(
			"render|" .. group .. "|" .. name,
			name,
			"ProfilerService.GetFrameStats." .. group,
			value,
			formatted,
			group,
			suffix == "ms" and "Time" or suffix == "Hz" and "Refresh rate" or "Count / value"
		)
	end

	addMetric("Frame Time (ms)", "Frame Time", stats.frameMs, "ms")
	addMetric("Frame Rate", "FPS", stats.fps, "count")
	if stats.gpuFrameValid then
		addMetric("Frame Time (ms)", "GPU Frame", stats.gpuFrameMs, "ms")
	end
	addMetric("Refresh Rate (Hz)", "Display Refresh", stats.displayRefreshHz, "Hz")
	addMetric("Render Scale (%)", "Render Scale", stats.renderScale, "%")
	addMetric("Shadow Map Size (px)", "Shadow Map Size", stats.effectiveShadowMapSize, "count")

	for name, value in pairs(stats.renderPasses or {}) do
		addMetric("Render Passes", name, value, "count")
	end
	for name, value in pairs(stats.renderBatches or {}) do
		addMetric("Render Batches", name, value, "count")
	end

	table.sort(result, function(a, b)
		if a.group ~= b.group then
			return a.group < b.group
		end
		return a.value > b.value
	end)
	return result, stats
end

-- Squarified treemap layout. Areas are proportional to the reported metric.
local function rowWorst(row, side)
	if #row == 0 or side <= 0 then
		return math.huge
	end
	local total, minimum, maximum = 0, math.huge, 0
	for _, entry in ipairs(row) do
		total += entry.area
		minimum = math.min(minimum, entry.area)
		maximum = math.max(maximum, entry.area)
	end
	if minimum <= 0 or total <= 0 then
		return math.huge
	end
	return math.max(
		(side * side * maximum) / (total * total),
		(total * total) / (side * side * minimum)
	)
end

local function squarify(items, rect)
	local result = {}
	local total = 0
	for _, item in ipairs(items) do
		total += math.max(0, item.value)
	end
	if total <= 0 or rect.w <= 1 or rect.h <= 1 then
		return result
	end

	local queue = {}
	for _, item in ipairs(items) do
		if item.value > 0 then
			queue[#queue + 1] = {
				item = item,
				area = item.value / total * rect.w * rect.h,
			}
		end
	end
	table.sort(queue, function(a, b)
		return a.area > b.area
	end)

	local x, y, width, height = rect.x, rect.y, rect.w, rect.h
	local index = 1
	while index <= #queue and width > 1 and height > 1 do
		local row = {}
		local side = math.min(width, height)
		while index <= #queue do
			local candidate = queue[index]
			local test = table.clone(row)
			test[#test + 1] = candidate
			if #row == 0 or rowWorst(test, side) <= rowWorst(row, side) then
				row[#row + 1] = candidate
				index += 1
			else
				break
			end
		end

		local rowArea = 0
		for _, entry in ipairs(row) do
			rowArea += entry.area
		end
		if width >= height then
			local bandHeight = math.min(height, rowArea / width)
			local cursorX = x
			for _, entry in ipairs(row) do
				local itemWidth = bandHeight > 0 and entry.area / bandHeight or 0
				result[#result + 1] = {
					item = entry.item,
					x = cursorX,
					y = y,
					w = itemWidth,
					h = bandHeight,
				}
				cursorX += itemWidth
			end
			y += bandHeight
			height -= bandHeight
		else
			local bandWidth = math.min(width, rowArea / height)
			local cursorY = y
			for _, entry in ipairs(row) do
				local itemHeight = bandWidth > 0 and entry.area / bandWidth or 0
				result[#result + 1] = {
					item = entry.item,
					x = x,
					y = cursorY,
					w = bandWidth,
					h = itemHeight,
				}
				cursorY += itemHeight
			end
			x += bandWidth
			width -= bandWidth
		end
	end
	return result
end

local function groupedEntries(entries, equalGroupWeight)
	local byGroup = {}
	for _, entry in ipairs(entries) do
		local group = byGroup[entry.group]
		if not group then
			group = { name = entry.group, value = 0, items = {} }
			byGroup[entry.group] = group
		end
		group.value += entry.value
		group.items[#group.items + 1] = entry
	end

	local result = {}
	for _, group in pairs(byGroup) do
		if equalGroupWeight then
			group.value = 1
		end
		table.sort(group.items, function(a, b)
			return a.value > b.value
		end)
		result[#result + 1] = group
	end
	table.sort(result, function(a, b)
		if a.value ~= b.value then
			return a.value > b.value
		end
		return a.name < b.name
	end)

	if #result > MAX_GROUPS then
		local other = { name = "Other", value = 0, items = {} }
		for index = MAX_GROUPS, #result do
			local group = result[index]
			other.value += group.value
			for _, item in ipairs(group.items) do
				other.items[#other.items + 1] = item
			end
		end
		for index = #result, MAX_GROUPS, -1 do
			table.remove(result, index)
		end
		result[#result + 1] = other
	end
	return result
end

local function matches(entry, query)
	if query == "" then
		return true
	end
	query = string.lower(query)
	return string.find(string.lower(entry.name), query, 1, true) ~= nil
		or string.find(string.lower(entry.path), query, 1, true) ~= nil
		or string.find(string.lower(entry.group), query, 1, true) ~= nil
end

local function getMode(mode)
	for _, item in ipairs(modes) do
		if item.value == mode then
			return item
		end
	end
	return modes[1]
end

local gui = UI.widgetOverlay()
local panel, content = UI.window(
	WINDOW_NAME,
	UDim2.fromOffset(6, 42),
	UDim2.new(0.38, 0, 0.90, 0),
	"SceneAnalysis",
	{ closable = true, closeIcon = "builtin://global-icons/x.svg" }
)
UI.keepBelowRibbon(panel)
panel.Parent = gui
panel.Visible = false
content.ClipsDescendants = true

local connections = {}
local destroyed = false
local mode = "scripts"
local query = ""
local pendingQuery = ""
local queryChangedAt = 0
local paused = ProfilerService.Paused == true
local allEntries = {}
local visibleEntries = {}
local selectedID
local resetScroll = false
local totalValue = 0
local renderStats
local refreshError
local updateConnection
local lastRefresh = 0
local needsRefresh = true
local treemapDirty = true
local tableDirty = true

local function connect(signal, callback)
	local connection = signal:Connect(callback)
	connections[#connections + 1] = connection
	return connection
end

local function label(parent, value, position, size, color, alignment)
	local object = UI.label(parent, value, position, size, tokens.type.caption, color or colors.text)
	object.TextXAlignment = alignment or Enum.TextXAlignment.Left
	object.TextYAlignment = Enum.TextYAlignment.Center
	object.TextTruncate = Enum.TextTruncate.AtEnd
	return object
end

local toolbar = UI.frame(
	content,
	UDim2.fromOffset(PAD, PAD),
	UDim2.new(1, -PAD * 2, 0, 32),
	colors.panel
)
toolbar.BackgroundTransparency = 1

local modeButton, modeLabel, modeController = UI.dropdown(
	toolbar,
	"scripts",
	UDim2.fromOffset(0, 3),
	UDim2.fromOffset(210, 26),
	"builtin://global-icons/chevron-down.svg",
	{
		items = modes,
		format = function(value)
			for _, item in ipairs(modes) do
				if item.value == value then
					return item.label
				end
			end
			return tostring(value)
		end,
		showSearch = false,
		menuWidth = 230,
		maxVisibleItems = 8,
		onChanged = function(value)
			mode = value
			selectedID = nil
			resetScroll = true
			needsRefresh = true
			treemapDirty, tableDirty = true, true
		end,
	}
)
local searchBox = UI.input(
	toolbar,
	"Search…",
	UDim2.fromOffset(218, 3),
	UDim2.new(1, -340, 0, 26),
	{ text = "", textSize = tokens.type.small, color = colors.input }
)

local pauseButton, pauseCaption = UI.button(
	toolbar,
	paused and "Resume" or "Pause",
	UDim2.new(1, -112, 0, 3),
	UDim2.fromOffset(76, 26),
	function()
		local nextPaused = not paused
		safeCall(nextPaused and "Pause" or "Resume")
		paused = ProfilerService.Paused == true
		pauseCaption.Text = paused and "Resume" or "Pause"
		needsRefresh = true
		treemapDirty, tableDirty = true, true
	end,
	{ color = colors.panelRaised, textColor = colors.text, textSize = tokens.type.small }
)

local refreshButton = UI.iconButton(
	toolbar,
	"builtin://global-icons/refresh.svg",
	UDim2.new(1, -30, 0, 3),
	UDim2.fromOffset(26, 26),
	function()
		needsRefresh = true
		treemapDirty, tableDirty = true, true
	end,
	{ color = colors.panel, border = false, iconSize = 14 }
)
UI.tooltip(refreshButton, "Refresh scene analysis", { placement = "below" })

local MAP_Y = 42
local mapArea = UI.frame(
	content,
	UDim2.fromOffset(PAD, MAP_Y),
	UDim2.new(1, -PAD * 2, 0.49, -46),
	colors.panel
)
mapArea.BackgroundTransparency = 1
mapArea.ClipsDescendants = true

local listTitle = label(
	content,
	"Name",
	UDim2.new(0, PAD + 8, 0.49, 6),
	UDim2.new(0.38, -PAD, 0, 22),
	colors.subtext
)
local valueTitle = label(
	content,
	"Memory",
	UDim2.new(0.38, 0, 0.49, 6),
	UDim2.new(0.19, 0, 0, 22),
	colors.subtext,
	Enum.TextXAlignment.Right
)
local pathTitle = label(
	content,
	"Path",
	UDim2.new(0.57, 0, 0.49, 6),
	UDim2.new(0.43, -PAD - 8, 0, 22),
	colors.subtext
)
UI.separator(content, UDim2.new(0, PAD, 0.49, 29), UDim2.new(1, -PAD * 2, 0, 1), colors.border)

local list = UI.create("ScrollingFrame", {
	Name = "SceneAnalysisResults",
	Position = UDim2.new(0, PAD, 0.49, 31),
	Size = UDim2.new(1, -PAD * 2, 0.51, -62),
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	CanvasPosition = Vector2.new(0, 0),
	CanvasSize = UDim2.fromOffset(0, 0),
	ScrollingEnabled = true,
	ScrollSpeed = 36,
	SmoothScrollingEnabled = true,
	ScrollSmoothness = 18,
	ScrollBarThickness = 5,
	ScrollBarImageColor3 = colors.subtext,
	ScrollBarImageTransparency = 0.4,
	ScrollBarAutoHide = true,
	ScrollBarFadeDelay = 0.45,
	ScrollBarFadeSpeed = 12,
	ScrollBarMinimumHandleSize = 24,
	ClipsDescendants = true,
	Active = true,
	InputSink = true,
}, content)

local status = label(
	content,
	"",
	UDim2.new(0, PAD + 4, 1, -26),
	UDim2.new(1, -PAD * 2 - 8, 0, 22),
	colors.subtext
)
status.TextTruncate = Enum.TextTruncate.AtEnd

local rowSlots = {}
local drawRows
local function makeRow()
	local slot = {}
	local button, _, record = UI.button(
		list,
		"",
		UDim2.fromOffset(0, 0),
		UDim2.new(1, -6, 0, ROW_HEIGHT),
		function()
			if slot.entry then
				selectedID = slot.entry.id
				tableDirty = true
				drawRows()
			end
		end,
		{ color = colors.rowEven, hoverColor = colors.hover, border = false, radius = 0, textSize = tokens.type.caption }
	)
	slot.button = button
	slot.record = record
	slot.name = label(button, "", UDim2.fromOffset(8, 0), UDim2.new(0.38, -8, 1, 0), colors.text)
	slot.value = label(button, "", UDim2.new(0.38, 0, 0, 0), UDim2.new(0.19, -6, 1, 0), colors.text, Enum.TextXAlignment.Right)
	slot.path = label(button, "", UDim2.new(0.57, 0, 0, 0), UDim2.new(0.43, -14, 1, 0), colors.subtext)
	slot.name.ZIndex = button.ZIndex + 1
	slot.value.ZIndex = button.ZIndex + 1
	slot.path.ZIndex = button.ZIndex + 1
	return slot
end

drawRows = function()
	local count = #visibleEntries
	list.CanvasSize = UDim2.fromOffset(0, count * ROW_HEIGHT)
	local first = math.max(1, math.floor(list.CanvasPosition.Y / ROW_HEIGHT) + 1)
	local visibleCount = math.ceil(math.max(1, list.AbsoluteSize.Y) / ROW_HEIGHT) + OVERSCAN
	for index = 1, visibleCount do
		local entryIndex = first + index - 1
		local entry = visibleEntries[entryIndex]
		local slot = rowSlots[index]
		if not slot then
			slot = makeRow()
			rowSlots[index] = slot
		end

		if entry then
			slot.entry = entry
			slot.button.Visible = true
			slot.button.Position = UDim2.fromOffset(0, (entryIndex - 1) * ROW_HEIGHT)
			slot.name.Text = entry.name
			slot.value.Text = entry.valueText
			slot.path.Text = entry.path
			local rowColor = entryIndex % 2 == 0 and colors.rowOdd or colors.rowEven
			slot.button.BackgroundColor3 = rowColor
			if slot.record then
				slot.record.color = rowColor
				slot.record.defaultColor = rowColor
				slot.record.hoverColor = colors.hover
				slot.record.defaultHoverColor = colors.hover
			end
			UI.setButtonState(slot.record, selectedID == entry.id and "selected" or nil)
		else
			slot.entry = nil
			slot.button.Visible = false
		end
	end
	for index = visibleCount + 1, #rowSlots do
		rowSlots[index].button.Visible = false
		rowSlots[index].entry = nil
	end
end

local function clearTreemap()
	UI.forgetButtons(mapArea)
	UI.clear(mapArea)
end

local function drawEmptyMap(message)
	clearTreemap()
	local empty = label(
		mapArea,
		message,
		UDim2.fromOffset(12, 8),
		UDim2.new(1, -24, 1, -16),
		colors.muted
	)
	empty.TextWrapped = true
	empty.TextYAlignment = Enum.TextYAlignment.Center
end

local function drawTreemap()
	treemapDirty = false
	clearTreemap()

	local mapEntries = {}
	for _, entry in ipairs(visibleEntries) do
		if entry.value > 0 then
			mapEntries[#mapEntries + 1] = entry
			if #mapEntries >= MAX_TREEMAP_ITEMS then
				break
			end
		end
	end
	if #mapEntries == 0 then
		local message
		if query ~= "" and #visibleEntries == 0 then
			message = "No results match the current search."
		elseif #allEntries == 0 then
			message = refreshError or "No data is available for this analysis mode."
		else
			message = "No positive values are available to size the treemap."
		end
		drawEmptyMap(message)
		return
	end

	local width = mapArea.AbsoluteSize.X
	local height = mapArea.AbsoluteSize.Y
	if width <= 1 or height <= 1 then
		treemapDirty = true
		return
	end

	local palette = {
		colors.accent,
		colors.success,
		colors.warning,
		colors.error,
		(UI.axisColors and UI.axisColors.X) or colors.accent,
		(UI.axisColors and UI.axisColors.Y) or colors.success,
		(UI.axisColors and UI.axisColors.Z) or colors.warning,
	}
	local groups = groupedEntries(
		mapEntries,
		mode == "render" or mode == "audio" or mode == "animation" or mode == "triangles"
	)
	local groupRects = squarify(groups, { x = 0, y = 0, w = width, h = height })

	for groupIndex, groupRect in ipairs(groupRects) do
		local group = groupRect.item
		local base = palette[(groupIndex - 1) % #palette + 1]
		local groupFrame = UI.frame(
			mapArea,
			UDim2.fromOffset(math.floor(groupRect.x), math.floor(groupRect.y)),
			UDim2.fromOffset(math.max(1, math.floor(groupRect.w) - 2), math.max(1, math.floor(groupRect.h) - 2)),
			base:Lerp(colors.panel, 0.55)
		)
		groupFrame.ClipsDescendants = true
		UI.stroke(groupFrame, colors.border, 1, 0.35)

		if groupRect.w >= 62 and groupRect.h >= 27 then
			local heading = label(
				groupFrame,
				group.name,
				UDim2.fromOffset(5, 1),
				UDim2.new(1, -10, 0, 19),
				colors.text
			)
			heading.TextSize = tokens.type.caption
		end

		local tileY = groupRect.y + 22
		local tileHeight = math.max(1, groupRect.h - 23)
		local tileRects = squarify(group.items, {
			x = groupRect.x + 2,
			y = tileY,
			w = math.max(1, groupRect.w - 4),
			h = tileHeight,
		})
		for tileIndex, tileRect in ipairs(tileRects) do
			local entry = tileRect.item
			local shade = base:Lerp(colors.panel, 0.12 + ((tileIndex - 1) % 4) * 0.08)
			local caption = ""
			if tileRect.w >= 72 and tileRect.h >= 34 then
				caption = entry.name .. "\n" .. entry.valueText
			elseif tileRect.w >= 54 and tileRect.h >= 22 then
				caption = entry.name
			end

			local tile, tileLabel, record = UI.button(
				groupFrame,
				caption,
				UDim2.fromOffset(
					math.floor(tileRect.x - groupRect.x + 1),
					math.floor(tileRect.y - groupRect.y + 1)
				),
				UDim2.fromOffset(
					math.max(1, math.floor(tileRect.w) - 2),
					math.max(1, math.floor(tileRect.h) - 2)
				),
				function()
					selectedID = entry.id
					tableDirty = true
					drawRows()
				end,
				{
					color = shade,
					hoverColor = shade:Lerp(colors.hover, 0.35),
					pressedColor = shade,
					textColor = contrastText(shade),
					textSize = tokens.type.caption,
					radius = 0,
					border = false,
					paddingX = 4,
				}
			)
			tile.Name = "SceneTile"
			tileLabel.TextWrapped = true
			tileLabel.TextTruncate = Enum.TextTruncate.AtEnd
			if record then
				record.color = shade
				record.defaultColor = shade
			end
		end
	end
end

local function filterEntries()
	table.clear(visibleEntries)
	for _, entry in ipairs(allEntries) do
		if matches(entry, query) then
			visibleEntries[#visibleEntries + 1] = entry
		end
	end
	if selectedID then
		local found = false
		for _, entry in ipairs(visibleEntries) do
			if entry.id == selectedID then
				found = true
				break
			end
		end
		if not found then
			selectedID = nil
		end
	end
end

local function updateStatus()
	local modeInfo = getMode(mode)
	local stats = modeStats or {}
	local valueLabel = "Value"
	if mode == "scripts" or mode == "memory" or mode == "audio" then
		valueLabel = "Memory"
	elseif mode == "instances" or mode == "unparented" or mode == "animation" then
		valueLabel = "Count"
	elseif mode == "triangles" then
		valueLabel = "Triangles / Bytes"
	end
	valueTitle.Text = valueLabel
	pathTitle.Text = mode == "scripts" and "Path" or mode == "unparented" and "Parent / Class" or "Source"

	if mode == "scripts" then
		status.Text = string.format(
			"Total Script Memory (tracked): %s  |  Total Scripts: %s",
			formatMemory(totalValue),
			formatInt(#allEntries)
		)
	elseif mode == "memory" then
		status.Text = "Memory components are reported separately; values are not a process-RAM total."
	elseif mode == "unparented" then
		status.Text = string.format(
			"Unparented instances: %s  |  Showing: %s%s",
			formatInt(stats.total),
			formatInt(stats.returned),
			stats.truncated and " (truncated)" or ""
		)
	elseif mode == "instances" then
		status.Text = string.format(
			"Live instances: %s  |  Retained destroyed userdata: %s  |  Classes: %s",
			formatInt(stats.live),
			formatInt(stats.destroyed),
			formatInt(#allEntries)
		)
	elseif mode == "audio" then
		status.Text = string.format(
			"%s sounds · %s loaded · %s playing  |  PCM payload: %s  |  Audio source assets: %s",
			formatInt(stats.sounds),
			formatInt(stats.loadedSounds),
			formatInt(stats.playingSounds),
			formatMemory(stats.pcmSamplePayloadBytes),
			formatMemory(stats.audioAssetBytes)
		)
	elseif mode == "animation" then
		status.Text = string.format(
			"%s animations · %s animators · %s tracks (%s playing)  |  Native clip CPU buffers: %s · Source assets: %s",
			formatInt(stats.animations),
			formatInt(stats.animators),
			formatInt(stats.tracks),
			formatInt(stats.playingTracks),
			formatMemory(stats.nativeClipCpuBufferBytes),
			formatMemory(stats.animationAssetBytes)
		)
	elseif mode == "triangles" then
		status.Text = string.format(
			"%s triangles across instances · %s unique triangles  |  %s unique meshes · %s mesh instances · CPU geometry: %s",
			formatInt(stats.triangleCount),
			formatInt(stats.uniqueTriangleCount),
			formatInt(stats.uniqueLoadedMeshes),
			formatInt(stats.meshInstances),
			formatMemory(stats.cpuGeometryBufferBytes)
		)
	elseif mode == "render" then
		local frameText = renderStats and string.format("  |  Frame Time: %.2f ms  |  FPS: %.1f",
			tonumber(renderStats.frameMs) or 0,
			tonumber(renderStats.fps) or 0
		) or ""
		status.Text = "Profiler metrics: " .. formatInt(#allEntries)
			.. "  |  Treemap tiles compare values only within each unit group" .. frameText
	else
		status.Text = modeInfo.label
	end
	if PlaytestTree.role then
		local runtime = PlaytestTree.caption()
		status.Text = runtime .. " Runtime  |  " .. status.Text
	end
	if refreshError then
		status.Text ..= "  |  " .. tostring(refreshError)
	end
end

local function redraw()
	filterEntries()
	if resetScroll then
		resetScroll = false
		list.CanvasPosition = Vector2.new(0, 0)
	end
	treemapDirty, tableDirty = true, true
	drawTreemap()
	drawRows()
	updateStatus()
end

local function refreshData()
	refreshError = nil
	renderStats = nil
	modeStats = nil
	if mode == "scripts" then
		allEntries, totalValue, refreshError = collectScripts()
	elseif mode == "memory" then
		allEntries, totalValue, refreshError = collectMemory()
	elseif mode == "unparented" then
		allEntries, totalValue, refreshError = collectUnparented()
	elseif mode == "instances" then
		allEntries, totalValue, refreshError = collectInstances()
	elseif mode == "audio" then
		allEntries, totalValue, refreshError = collectAudio()
	elseif mode == "animation" then
		allEntries, totalValue, refreshError = collectAnimation()
	elseif mode == "triangles" then
		allEntries, totalValue, refreshError = collectTriangles()
	elseif mode == "render" then
		local result, stats, err = collectRenderStats()
		allEntries, renderStats, refreshError = result, stats, err
		totalValue = 0
	end
	lastRefresh = os.clock()
	needsRefresh = false
	redraw()
end

local function updatePauseCaption()
	if PlaytestTree.role then
		paused = false
		pauseCaption.Visible = false
		return
	end
	pauseCaption.Visible = true
	paused = ProfilerService.Paused == true
	local text = paused and "Resume" or "Pause"
	if pauseCaption.Text ~= text then
		pauseCaption.Text = text
	end
end

local function update(dt)
	if destroyed or not panel.Visible or not gui.Enabled then
		return
	end

	local now = os.clock()
	if queryChangedAt > 0 and now - queryChangedAt >= 0.14 then
		queryChangedAt = 0
		query = pendingQuery
		resetScroll = true
		redraw()
	end

	updatePauseCaption()
	if needsRefresh or (not paused and now - lastRefresh >= REFRESH_INTERVAL) then
		if not paused or needsRefresh then
			refreshData()
		end
	end
end

local function syncVisibility()
	if destroyed then
		return
	end
	if panel.Visible and gui.Enabled then
		if not updateConnection then
			needsRefresh = true
			updateConnection = RunService.Heartbeat:Connect(update)
			update(0)
		end
	else
		if modeController and modeController:IsOpen() then
			modeController:Close(true)
		end
		if updateConnection then
			updateConnection:Disconnect()
			updateConnection = nil
		end
	end
end

connect(searchBox:GetPropertyChangedSignal("Text"), function()
	pendingQuery = searchBox.Text
	queryChangedAt = os.clock()
end)
connect(list:GetPropertyChangedSignal("CanvasPosition"), function()
	drawRows()
end)
connect(list:GetPropertyChangedSignal("AbsoluteSize"), function()
	drawRows()
end)
connect(mapArea:GetPropertyChangedSignal("AbsoluteSize"), function()
	treemapDirty = true
	if panel.Visible then
		drawTreemap()
	end
end)
connect(panel:GetPropertyChangedSignal("Visible"), syncVisibility)
connect(gui:GetPropertyChangedSignal("Enabled"), syncVisibility)
connect(PlaytestTree.changed, function()
	needsRefresh = true
	if panel.Visible and gui.Enabled then
		refreshData()
	end
end)

local themeConnection = UI.onThemeChanged(function()
	if destroyed then
		return
	end
	needsRefresh = true
	treemapDirty, tableDirty = true, true
end)

connect(panel.Destroying, function()
	if destroyed then
		return
	end
	destroyed = true
	if updateConnection then
		updateConnection:Disconnect()
		updateConnection = nil
	end
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)
	if themeConnection then
		themeConnection:Disconnect()
	end
	if modeController then
		modeController:Destroy()
	end
	UI.forgetButtons(content)
	table.clear(rowSlots)
	table.clear(allEntries)
	table.clear(visibleEntries)
end)

syncVisibility()

return {
	Enable = function()
		panel.Visible = true
		needsRefresh = true
		syncVisibility()
	end,
	Disable = function()
		panel.Visible = false
	end,
	Toggle = function()
		panel.Visible = not panel.Visible
		needsRefresh = true
		syncVisibility()
	end,
	Refresh = function()
		needsRefresh = true
		if panel.Visible then
			refreshData()
		end
	end,
	IsVisible = function()
		return panel.Visible
	end,
}
