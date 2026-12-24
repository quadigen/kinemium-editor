local DENOISE_SHADER = require("@internal/path_tracer/denoise_shader")
local PACK_SHADER = require("@internal/path_tracer/pack_shader")
local TRACE_SHADER = require("@internal/path_tracer/trace_shader")
local Settings = require("@internal/path_tracer/settings")
local TextureMaps = require("@internal/path_tracer/texture_maps")
local View = require("@internal/path_tracer/view")

local values = Settings.Values

local PACK_GROUP_SIZE = 256
local PACK_ROW_GROUPS = 1024
local FILTER_PASSES = 5
local SCENE_BINDINGS = { 2, 3, 4, 5, 6, 7, 13 }
local TRACE_LAYOUT = {
	[0] = "StorageBuffer",
	[1] = "StorageBuffer",
	[2] = "StorageBuffer",
	[3] = "StorageBuffer",
	[4] = "StorageBuffer",
	[5] = "StorageBuffer",
	[6] = "StorageBuffer",
	[7] = "StorageBuffer",
	[8] = "SampledTexture",
	[9] = "SampledTexture",
	[10] = "SampledTexture",
	[11] = "StorageBuffer",
	[12] = "StorageBuffer",
	[13] = "StorageBuffer",
}

local Device = {}

local function createCompute()
	local ok, compute = pcall(Instance.new, "GPUCompute")
	if not ok or not compute then
		error("GPUCompute is not available in this build", 0)
	end
	local checked, supported, reason = pcall(function()
		return compute:IsSupported()
	end)
	if not checked or not supported then
		pcall(function()
			compute:Destroy()
		end)
		error("GPUCompute is not available: " .. tostring(if checked then reason else supported), 0)
	end
	return compute
end

local function createDenoiser(device)
	local compute = device.Compute
	local ok, pipeline, reason = pcall(function()
		return compute:CreatePipeline(DENOISE_SHADER, 4)
	end)
	if not ok or not pipeline then
		warn("Path tracer denoiser unavailable:", reason or pipeline)
		return
	end
	device.Scratch = compute:CreateBuffer(device.Width * device.Height * 32)
	local bound = device.Scratch
		and compute:UsePipeline(pipeline)
		and compute:BindBuffer(0, device.Accumulation)
		and compute:BindBuffer(1, device.Display)
		and compute:BindBuffer(2, device.Scratch)
		and compute:BindBuffer(3, device.Convergence)
	compute:UsePipeline(device.TracePipeline)
	if bound then
		device.DenoisePipeline = pipeline
	else
		warn("Path tracer denoiser unavailable: could not allocate or bind its buffers")
		compute:DestroyPipeline(pipeline)
	end
end

function Device.new(width, height)
	TextureMaps.reset()
	local compute = createCompute()
	local device = {
		Compute = compute,
		Width = width,
		Height = height,
		GroupsX = math.ceil(width / 8),
		GroupsY = math.ceil(height / 8),
		SceneBuffers = {},
		TraceConstants = buffer.create(128),
		DenoiseConstants = buffer.create(32),
	}
	local ok, reason = pcall(function()
		local pixel = buffer.create(4)
		buffer.writeu32(pixel, 0, 0xFFFFFFFF)
		device.BlankTexture = assert(compute:CreateTexture(1, 1, pixel))
		device.TracePipeline = assert(compute:CreatePipeline(TRACE_SHADER, TRACE_LAYOUT))
		device.Accumulation = assert(compute:CreateBuffer(width * height * 32))
		device.Convergence = assert(compute:CreateBuffer(4 + device.GroupsX * device.GroupsY * 4))
		device.Display = buffer.create(width * height * 4)
		device.Settings = buffer.create(32)
		Device.writeSettings(device)
		device.PackPipeline = assert(compute:CreatePipeline(PACK_SHADER, 6))
		assert(compute:UsePipeline(device.TracePipeline))
		assert(compute:BindBuffer(0, device.Accumulation))
		assert(compute:BindBuffer(1, device.Display))
		assert(compute:BindBuffer(11, device.Convergence))
		assert(compute:BindBuffer(12, device.Settings))
		createDenoiser(device)
	end)
	if not ok then
		Device.destroy(device)
		error(reason, 0)
	end
	return device
end

function Device.writeSettings(device)
	for index, value in ipairs({
		values.DiffuseBounces,
		values.GlossyBounces,
		values.TransmissionBounces,
		values.TransparentBounces,
		values.ClampDirect,
		values.ClampIndirect,
		values.FilterGlossy * 0.25,
		Settings.viewTransform(),
	}) do
		buffer.writef32(device.Settings, (index - 1) * 4, value)
	end
end

local function packTriangles(device, scene)
	local compute = device.Compute
	if scene.TriangleCount == 0 then
		return
	end
	assert(compute:UsePipeline(device.PackPipeline))
	assert(compute:BindBuffer(0, scene.Buffers[2]))
	assert(compute:BindBuffer(1, scene.Buffers[3]))
	for binding, input in pairs(scene.PackInputs) do
		assert(compute:BindBuffer(binding, input))
	end
	assert(compute:BindBuffer(5, scene.Buffers[7]))
	local groups = math.ceil(scene.TriangleCount / PACK_GROUP_SIZE)
	local constants = buffer.create(8)
	buffer.writeu32(constants, 0, scene.TriangleCount)
	buffer.writeu32(constants, 4, PACK_ROW_GROUPS)
	assert(compute:SetPushConstants(constants))
	assert(compute:DispatchShader(PACK_ROW_GROUPS, math.ceil(groups / PACK_ROW_GROUPS)))
	local deadline = os.clock() + 10
	repeat
		local done, reason = compute:PollShader()
		assert(not reason, reason)
		assert(done or os.clock() < deadline, "packing the triangles took too long")
	until done
	assert(compute:UsePipeline(device.TracePipeline))
	for _, input in pairs(scene.PackInputs) do
		compute:ReleaseBuffer(input)
	end
end

function Device.setScene(device, scene)
	local previous = device.SceneBuffers
	for _, binding in ipairs(SCENE_BINDINGS) do
		assert(device.Compute:BindBuffer(binding, scene.Buffers[binding]))
	end
	device.SceneBuffers = scene.Buffers
	packTriangles(device, scene)
	device.TriangleCount = scene.TriangleCount
	device.LightCount = scene.LightCount
	device.LightDataOffset = scene.LightDataOffset
	for _, old in pairs(previous) do
		pcall(function()
			device.Compute:ReleaseBuffer(old)
		end)
	end
end

function Device.reset(device)
	Device.writeSettings(device)
	assert(device.Compute:FillGPUBuffer(device.Accumulation, 0))
	assert(device.Compute:UploadBuffer(device.Settings))
	assert(device.Compute:FillGPUBuffer(device.Convergence, 0))
end

local function writeVector(target, offset, vector)
	buffer.writef32(target, offset, vector.X)
	buffer.writef32(target, offset + 4, vector.Y)
	buffer.writef32(target, offset + 8, vector.Z)
end

local function packFlags(device, samplesPerDispatch)
	local flags = (if values.DepthOfField then 2 else 0)
		+ (if values.Atmosphere then 4 else 0)
		+ (if values.Bloom then 8 else 0)
		+ (if values.Subsurface then 16 else 0)
		+ (if values.Denoise and device.DenoisePipeline then 0 else 32)
	local aperture = math.clamp(math.floor(values.Aperture * 100 + 0.5), 0, 255)
	local fog = math.clamp(math.floor(values.FogDensity * (255 / 0.04) + 0.5), 0, 255)
	return bit32.bor(
		flags,
		bit32.lshift(bit32.band(samplesPerDispatch, 0xff), 8),
		bit32.lshift(aperture, 16),
		bit32.lshift(fog, 24)
	)
end

local function writeTraceConstants(device, camera, work)
	local target = device.TraceConstants
	local focus = math.clamp(math.floor(values.FocusDistance + 0.5), 1, 1024)
	buffer.writeu32(target, 0, device.Width)
	buffer.writeu32(target, 4, device.Height)
	buffer.writeu32(target, 8, work.Frame)
	buffer.writeu32(target, 12, bit32.bor(bit32.band(values.MaxBounces, 0xff), bit32.lshift(focus, 8)))
	buffer.writeu32(target, 16, device.TriangleCount)
	buffer.writeu32(target, 20, 1)
	buffer.writef32(target, 24, View.exposure())
	buffer.writef32(target, 28, math.tan(math.rad(camera.FieldOfView * 0.5)))
	writeVector(target, 32, camera.Position)
	writeVector(target, 44, camera.Right)
	writeVector(target, 56, camera.Up)
	writeVector(target, 68, camera.Forward)
	writeVector(target, 80, View.sunDirection())
	buffer.writef32(target, 92, camera.FarPlane)
	buffer.writeu32(target, 96, 0)
	buffer.writeu32(target, 100, 0)
	buffer.writeu32(target, 104, device.Width)
	buffer.writeu32(target, 108, device.Height)
	buffer.writeu32(target, 112, work.Samples + 1)
	buffer.writeu32(target, 116, packFlags(device, work.SamplesPerDispatch))
	buffer.writeu32(target, 120, device.LightCount)
	buffer.writeu32(target, 124, device.LightDataOffset)
	assert(device.Compute:SetPushConstants(target))
end

local function dispatch(device)
	assert(device.Compute:DispatchShader(device.GroupsX, device.GroupsY))
end

local function recordDenoiserPass(device, mode, step, source)
	local target = device.DenoiseConstants
	buffer.writeu32(target, 8, mode)
	buffer.writeu32(target, 12, step)
	buffer.writeu32(target, 16, source)
	assert(device.Compute:SetPushConstants(target))
	dispatch(device)
end

local function recordNoiseCheck(device)
	buffer.writef32(device.DenoiseConstants, 28, values.NoiseThreshold)
	recordDenoiserPass(device, 4, 1, 0)
end

local function recordDenoise(device, camera)
	local target = device.DenoiseConstants
	buffer.writeu32(target, 20, (if values.Bloom then 1 else 0) + Settings.viewTransform() * 2)
	buffer.writef32(target, 28, 2 * math.tan(math.rad(camera.FieldOfView * 0.5)) / device.Height)
	recordDenoiserPass(device, 0, 1, 0)
	for pass = 1, FILTER_PASSES do
		recordDenoiserPass(device, 1, 2 ^ (pass - 1), (pass - 1) % 2)
	end
	if values.Bloom then
		recordDenoiserPass(device, 2, 1, FILTER_PASSES % 2)
	end
	recordDenoiserPass(device, 3, 1, FILTER_PASSES % 2)
end

function Device.canDenoise(device)
	return values.Denoise and device.DenoisePipeline ~= nil
end

function Device.submit(device, camera, work)
	local compute = device.Compute
	writeTraceConstants(device, camera, work)
	local filter = work.Present and Device.canDenoise(device)
	if work.Check then
		assert(compute:FillGPUBuffer(device.Convergence, 0, 4, 0))
	end
	if not filter and not work.Check then
		dispatch(device)
		return
	end
	assert(compute:BeginCommands())
	local ok, reason = pcall(function()
		if work.Trace then
			dispatch(device)
		end
		assert(compute:UsePipeline(device.DenoisePipeline))
		buffer.writeu32(device.DenoiseConstants, 0, device.Width)
		buffer.writeu32(device.DenoiseConstants, 4, device.Height)
		buffer.writef32(device.DenoiseConstants, 24, View.exposure())
		if work.Check then
			recordNoiseCheck(device)
		end
		if filter then
			recordDenoise(device, camera)
		end
		assert(compute:UsePipeline(device.TracePipeline))
	end)
	if not ok then
		compute:CancelCommands()
		error(reason, 0)
	end
	assert(compute:SubmitCommands())
end

function Device.poll(device)
	local done, reason = device.Compute:PollShader()
	assert(not reason, reason)
	return done
end

function Device.isConverged(device)
	local remaining = assert(device.Compute:ReadBuffer(device.Convergence, 0, 4))
	return buffer.readu32(remaining, 0) == 0
end

function Device.download(device)
	assert(device.Compute:DownloadBuffer(device.Display))
	return device.Display
end

function Device.destroy(device)
	local compute = device.Compute
	if not compute then
		return
	end
	device.Compute = nil
	local function release(method, resource)
		if resource then
			pcall(function()
				compute[method](compute, resource)
			end)
		end
	end
	release("DestroyPipeline", device.TracePipeline)
	release("DestroyPipeline", device.DenoisePipeline)
	release("DestroyPipeline", device.PackPipeline)
	release("ReleaseBuffer", device.Display)
	release("ReleaseBuffer", device.Settings)
	for _, owned in pairs(device.SceneBuffers) do
		release("ReleaseBuffer", owned)
	end
	release("DestroyBuffer", device.Accumulation)
	release("DestroyBuffer", device.Scratch)
	release("DestroyBuffer", device.Convergence)
	TextureMaps.destroy(compute)
	release("DestroyTexture", device.BlankTexture)
	pcall(function()
		compute:Destroy()
	end)
end

return Device
