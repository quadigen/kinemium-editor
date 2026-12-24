local Bvh = require("@internal/path_tracer/bvh")
local Device = require("@internal/path_tracer/device")
local MeshLoader = require("@internal/path_tracer/mesh_loader")
local Pacing = require("@internal/path_tracer/pacing")
local Preview = require("@internal/path_tracer/preview")
local Scene = require("@internal/path_tracer/scene")
local SceneWatcher = require("@internal/path_tracer/scene_watcher")
local Settings = require("@internal/path_tracer/settings")
local TextureMaps = require("@internal/path_tracer/texture_maps")
local View = require("@internal/path_tracer/view")

local values = Settings.Values

local FIRST_DISPLAY = 1
local LONGEST_DISPLAY_INTERVAL = 8
local STREAM_SECONDS = 0.012
local STREAM_REFRESH_SECONDS = 0.5
local STREAM_SAMPLES = 2
local NOISE_MIN_SAMPLES = 32
local NOISE_CHECK_INTERVAL = 16

local Session = {}

local function loadScene(session)
	local device = session.Device
	local scene = Scene.collect(device.Compute, session.IsEditorObject, device.BlankTexture, device.TracePipeline)
	Device.setScene(device, scene)
	SceneWatcher.follow(session.Watcher, scene)
	session.RefreshAt = os.clock()
end

local function streamTextures(session)
	local device = session.Device
	if not TextureMaps.stream(device.Compute, device.BlankTexture, device.TracePipeline, STREAM_SECONDS) then
		session.TexturesFailed = true
	end
	local finished = TextureMaps.pending() == 0
	if finished and session.TexturesFailed then
		session.TexturesFailed = false
		loadScene(session)
	end
	if finished or os.clock() >= session.RefreshAt then
		session.ResetRequested = true
	end
end

function Session.start(surface, isEditorObject)
	local width, height = Preview.resolution(surface, values.ResolutionScale)
	local session = {
		IsEditorObject = isEditorObject,
		Pacing = Pacing.new(),
		Samples = 0,
		Frame = 0,
		NextDisplay = FIRST_DISPLAY,
		Work = nil,
		Paused = false,
		Converged = false,
		ResetRequested = true,
		RebuildRequested = false,
		DisplayRequested = false,
	}
	local ok, reason = pcall(function()
		session.Preview = Preview.new(surface, width, height)
		session.Device = Device.new(width, height)
		session.Watcher = SceneWatcher.new(isEditorObject)
		loadScene(session)
	end)
	if not ok then
		Session.stop(session)
		error(reason, 0)
	end
	return session
end

function Session.stop(session)
	if session.Watcher then
		SceneWatcher.stop(session.Watcher)
		session.Watcher = nil
	end
	if session.Device then
		Device.destroy(session.Device)
		session.Device = nil
	end
	if session.Preview then
		Preview.destroy(session.Preview)
		session.Preview = nil
	end
	MeshLoader.clear()
	Bvh.clear()
end

function Session.rebuild(session)
	TextureMaps.invalidate()
	session.RebuildRequested = true
end

local function finishWork(session)
	local work = session.Work
	session.Work = nil
	local now = os.clock()
	session.RefreshAt = now + math.max(STREAM_REFRESH_SECONDS, (now - work.Started) * 2)
	if work.Trace then
		session.Samples += work.SamplesPerDispatch
		Pacing.finished(session.Pacing, work.Polls)
	end
	if work.Check and Device.isConverged(session.Device) then
		session.Converged = true
		session.DisplayRequested = true
	end
	if work.Present then
		Preview.show(session.Preview, Device.download(session.Device))
	end
end

local function restart(session, camera)
	Device.reset(session.Device)
	Pacing.reset(session.Pacing)
	session.Camera = camera
	session.Samples = 0
	session.Frame = 0
	session.NextDisplay = FIRST_DISPLAY
	session.Converged = false
	session.ResetRequested = false
end

local function nextWork(session)
	local samples = session.Samples
	local finished = session.Converged or samples >= values.MaxSamples
	local idle = session.Paused or finished
	if session.Pacing.Throttled or (idle and not (session.DisplayRequested and samples > 0)) then
		return nil
	end
	local trace = not idle or not Device.canDenoise(session.Device)
	local allowed = if TextureMaps.pending() > 0 then STREAM_SAMPLES else session.Pacing.SamplesPerDispatch
	local count = if trace then math.max(1, math.min(allowed, values.MaxSamples - samples)) else 0
	local traced = samples + count
	return {
		Trace = trace,
		Present = session.DisplayRequested or traced >= session.NextDisplay or traced >= values.MaxSamples,
		Check = trace
			and values.NoiseThreshold > 0
			and session.Device.DenoisePipeline ~= nil
			and traced >= NOISE_MIN_SAMPLES
			and traced // NOISE_CHECK_INTERVAL > samples // NOISE_CHECK_INTERVAL,
		Samples = samples,
		SamplesPerDispatch = count,
		Frame = session.Frame,
		Polls = 0,
		Started = os.clock(),
	}
end

function Session.step(session, delta)
	Pacing.frame(session.Pacing, delta)
	if session.Work then
		session.Work.Polls += 1
		if not Device.poll(session.Device) then
			return
		end
		finishWork(session)
	end
	local edited = SceneWatcher.takeDue(session.Watcher)
	if edited then
		TextureMaps.retryFailed()
	end
	if edited or session.RebuildRequested then
		session.RebuildRequested = false
		session.Watcher.Due = nil
		loadScene(session)
		session.ResetRequested = true
	end
	local streaming = TextureMaps.pending() > 0
	if streaming then
		streamTextures(session)
	end
	local clock, exposure = View.lightingState()
	if clock ~= session.Clock or exposure ~= session.Exposure then
		session.Clock, session.Exposure = clock, exposure
		session.ResetRequested = true
	end
	local camera = View.camera()
	if not camera then
		session.Camera = nil
		return
	end
	if session.ResetRequested or View.moved(session.Camera, camera) then
		restart(session, camera)
	end
	local work = if streaming and session.Samples > 0 then nil else nextWork(session)
	if not work then
		return
	end
	Device.submit(session.Device, camera, work)
	if work.Present then
		local traced = work.Samples + work.SamplesPerDispatch
		session.DisplayRequested = false
		session.NextDisplay = traced + math.max(4, math.min(LONGEST_DISPLAY_INTERVAL, traced))
	end
	session.Frame += 1
	session.Work = work
end

return Session
