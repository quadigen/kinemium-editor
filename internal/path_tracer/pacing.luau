local Settings = require("@internal/path_tracer/settings")

local values = Settings.Values

local MAX_SAMPLES_PER_DISPATCH = 32
local DEFAULT_FRAME_MS = 16.7
local THROTTLE_ABOVE_MS = 48
local RESUME_BELOW_MS = 35

local Pacing = {}

function Pacing.new()
	return { FrameMs = nil, Throttled = false, SamplesPerDispatch = values.SamplesPerDispatch }
end

function Pacing.reset(pacing)
	pacing.SamplesPerDispatch = values.SamplesPerDispatch
end

function Pacing.frame(pacing, delta)
	if not delta or delta <= 0 then
		return
	end
	local frameMs = delta * 1000
	pacing.FrameMs = if pacing.FrameMs then pacing.FrameMs * 0.9 + frameMs * 0.1 else frameMs
	if pacing.Throttled then
		pacing.Throttled = pacing.FrameMs >= RESUME_BELOW_MS
	else
		pacing.Throttled = pacing.FrameMs > THROTTLE_ABOVE_MS
	end
end

function Pacing.finished(pacing, polls)
	if not values.Adaptive then
		return
	end
	local frameMs = pacing.FrameMs or DEFAULT_FRAME_MS
	if polls <= 1 and frameMs < 22 then
		pacing.SamplesPerDispatch = math.min(pacing.SamplesPerDispatch + 2, MAX_SAMPLES_PER_DISPATCH)
	elseif polls >= 3 or frameMs > 34 then
		pacing.SamplesPerDispatch = math.max(pacing.SamplesPerDispatch // 2, 1)
	end
end

return Pacing
