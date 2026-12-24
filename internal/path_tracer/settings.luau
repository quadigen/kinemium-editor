local VIEW_TRANSFORMS = { AgX = 0, Standard = 1, ACES = 2 }

local values = {
	ResolutionScale = 0.35,
	MaxSamples = 128,
	MaxBounces = 8,
	SamplesPerDispatch = 4,
	Denoise = true,
	Adaptive = true,
	Exposure = 1.1,
	DepthOfField = false,
	Aperture = 0.25,
	FocusDistance = 32,
	Atmosphere = true,
	FogDensity = 0.006,
	Bloom = true,
	Subsurface = true,
	DiffuseBounces = 4,
	GlossyBounces = 4,
	TransmissionBounces = 12,
	TransparentBounces = 8,
	ClampDirect = 0,
	ClampIndirect = 10,
	FilterGlossy = 1,
	NoiseThreshold = 0.1,
	ViewTransform = "AgX",
}

local NUMBERS = {
	ResolutionScale = { 0.15, 1, false, "Restart" },
	MaxSamples = { 1, 4096, true, nil },
	MaxBounces = { 0, 32, true, "Reset" },
	SamplesPerDispatch = { 1, 32, true, "Pace" },
	Exposure = { 0.1, 5, false, "Reset" },
	Aperture = { 0, 2.55, false, "Reset" },
	FocusDistance = { 1, 1024, false, "Reset" },
	FogDensity = { 0, 0.04, false, "Reset" },
	DiffuseBounces = { 0, 32, true, "Reset" },
	GlossyBounces = { 0, 32, true, "Reset" },
	TransmissionBounces = { 0, 32, true, "Reset" },
	TransparentBounces = { 0, 64, true, "Reset" },
	ClampDirect = { 0, 1000, false, "Reset" },
	ClampIndirect = { 0, 1000, false, "Reset" },
	FilterGlossy = { 0, 4, false, "Reset" },
	NoiseThreshold = { 0, 1, false, "Reset" },
}
local SWITCHES = {
	Denoise = "Display",
	Adaptive = "Pace",
	DepthOfField = "Reset",
	Atmosphere = "Reset",
	Bloom = "Display",
	Subsurface = "Reset",
}

local Settings = { Values = values }

function Settings.snapshot()
	return table.clone(values)
end

function Settings.viewTransform()
	return VIEW_TRANSFORMS[values.ViewTransform]
end

function Settings.configure(options)
	local effects = {}
	for key, rule in pairs(NUMBERS) do
		local value = options[key]
		if type(value) == "number" and value == value then
			value = math.clamp(if rule[3] then math.floor(value + 0.5) else value, rule[1], rule[2])
			if math.abs(value - values[key]) > 1e-6 then
				values[key] = value
				if rule[4] then
					effects[rule[4]] = true
				end
			end
		end
	end
	for key, effect in pairs(SWITCHES) do
		if type(options[key]) == "boolean" and options[key] ~= values[key] then
			values[key] = options[key]
			effects[effect] = true
		end
	end
	if VIEW_TRANSFORMS[options.ViewTransform] and options.ViewTransform ~= values.ViewTransform then
		values.ViewTransform = options.ViewTransform
		effects.Display = true
		effects.Reset = effects.Reset or not values.Denoise
	end
	return effects
end

return Settings
