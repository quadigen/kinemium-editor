local RunService = game:GetService("RunService")
local UI = require("@internal/editor_ui")
local Popup = require("@internal/value_popup")
local Assets = require("@internal/value_assets")

local Widget = {}

local WIDTH = 320
local VIEW_HEIGHT = 190
local LOAD_TIMEOUT = 8

function Widget.size()
	return WIDTH, 28 + VIEW_HEIGHT + 8 + 20 + 28 + Popup.buttonRow
end

local function clock(seconds)
	seconds = math.max(0, math.floor(seconds))
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end

local VIEWS = {}

function VIEWS.Image(view, uri, setStatus)
	local image = UI.create("ImageLabel", {
		Name = "Image",
		Position = UDim2.fromOffset(8, 8),
		Size = UDim2.new(1, -16, 1, -16),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScaleType = Enum.ScaleType.Fit,
		Image = uri,
	}, view)
	return {
		update = function(elapsed)
			setStatus(image.IsLoaded and "Image" or elapsed > LOAD_TIMEOUT and "Couldn't load this image" or "Loading…")
		end,
	}
end

function VIEWS.Font(view, uri)
	local label = UI.label(
		view,
		"The quick brown fox\n0123456789",
		UDim2.fromOffset(8, 8),
		UDim2.new(1, -16, 1, -16),
		24,
		UI.tokens.color.text
	)
	label.FontFace = Font.new(uri)
	return {}
end

function VIEWS.File(view, uri)
	UI.label(
		view,
		string.match(uri, "([^/]+)$") or uri,
		UDim2.fromOffset(8, 8),
		UDim2.new(1, -16, 1, -16),
		UI.tokens.type.small,
		UI.tokens.color.muted
	)
	return {}
end

function VIEWS.Mesh(view, uri, setStatus)
	local viewport = UI.create("ViewportFrame", {
		Name = "World",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = false,
		InputSink = false,
		Ambient = Color3.new(0.25, 0.25, 0.25),
		LightDirection = Vector3.new(-0.6, -1, -0.4),
		Shadows = false,
		PostProcessing = false,
	}, view)
	local mesh = Instance.new("MeshPart")
	mesh.Anchored = true
	mesh.CanCollide = false
	mesh.Color = Color3.fromRGB(160, 164, 172)
	mesh.MeshId = uri
	mesh.Parent = viewport
	local camera = Instance.new("Camera")
	camera.FieldOfView = 35
	camera.Parent = viewport
	viewport.CurrentCamera = camera
	setStatus("3D model")
	return {
		update = function(elapsed)
			local distance = math.max(mesh.Size.Magnitude, 0.05) * 2
			local yaw = elapsed * 0.6
			camera.CFrame =
				CFrame.lookAt(Vector3.new(math.sin(yaw), 0.5, math.cos(yaw)).Unit * distance, Vector3.zero)
		end,
	}
end

function VIEWS.Sound(view, uri, setStatus)
	local colors = UI.tokens.color
	local sound = Instance.new("Sound")
	sound.Name = "CodePreview"
	sound.SoundId = uri
	sound.Parent = game:GetService("SoundService")

	local bar = UI.frame(view, UDim2.new(0, 16, 0.5, 26), UDim2.new(1, -32, 0, 4), colors.border, 2)
	local fill = UI.frame(bar, UDim2.new(), UDim2.fromScale(0, 1), colors.accent, 2)
	local button
	button = UI.button(view, "Play", UDim2.new(0.5, -42, 0.5, -22), UDim2.fromOffset(84, 30), function()
		if sound.IsPlaying then
			sound:Stop()
		else
			sound.TimePosition = 0
			sound:Play()
		end
	end, { variant = "primary", textSize = 12 })

	local playing = nil
	return {
		sound = sound,
		update = function(elapsed)
			local length = sound.TimeLength
			if sound.IsPlaying ~= playing then
				playing = sound.IsPlaying
				button.Text = playing and "Stop" or "Play"
			end
			local at = playing and sound.TimePosition or 0
			fill.Size = UDim2.fromScale(length > 0 and math.clamp(at / length, 0, 1) or 0, 1)
			if length > 0 then
				setStatus("Sound · " .. clock(at) .. " / " .. clock(length))
			else
				setStatus(elapsed > LOAD_TIMEOUT and "Couldn't load this sound" or "Loading…")
			end
		end,
		destroy = function()
			pcall(function()
				sound:Stop()
			end)
			sound:Destroy()
		end,
	}
end

function Widget.open(parent, position, source, options)
	local quote, uri = string.match(source, "^([\"'])(.*)[\"']$")
	if quote == nil then
		return nil
	end

	local colors, tokens = UI.tokens.color, UI.tokens
	local width, height = Widget.size()
	local popup = Popup.new(parent, position, width, height, "Asset", options)
	local frame = popup.frame
	local editable = options.editable ~= false
	local controller = {}

	local view = UI.frame(
		frame,
		UDim2.fromOffset(10, 28),
		UDim2.fromOffset(width - 20, VIEW_HEIGHT),
		colors.input,
		tokens.radius.sm
	)
	view.ClipsDescendants = true
	local status = popup.label("", 10, 28 + VIEW_HEIGHT + 6, width - 20, colors.muted)
	local started = os.clock()

	local function setStatus(text)
		if status.Text ~= text then
			status.Text = text
		end
	end

	local function clearView()
		local current = controller.view
		controller.view = nil
		if current and current.destroy then
			current.destroy()
		end
	end

	local function show()
		clearView()
		UI.forgetButtons(view)
		UI.clear(view)
		started = os.clock()
		controller.kind = Assets.kind(uri, options.context)
		setStatus(controller.kind)
		local ok, result = pcall(VIEWS[controller.kind], view, uri, setStatus)
		controller.view = ok and result or nil
		if not ok then
			setStatus("No preview for this asset")
		end
		popup.raise(view)
	end

	local field
	local function apply(value)
		value = string.gsub(value, "^%s*(.-)%s*$", "%1")
		if value ~= uri and value ~= "" and not string.find(value, "[\"'\\\n]") then
			uri = value
			options.onChanged(quote .. uri .. quote)
			show()
		end
		field.Text = uri
	end
	local fieldTop = 28 + VIEW_HEIGHT + 28
	field = popup.input(uri, 10, fieldTop, width - 94, apply)
	UI.button(frame, "Browse", UDim2.fromOffset(width - 78, fieldTop - 1), UDim2.fromOffset(68, 22), function()
		if editable then
			Assets.browse(function(kind)
				return kind == controller.kind or controller.kind == "File"
			end, function(value)
				if UI.isAlive(frame) then
					apply(value)
				end
			end)
		end
	end, { variant = "secondary", textSize = 11 })

	popup.track(RunService.RenderStepped:Connect(function()
		if controller.view and controller.view.update then
			controller.view.update(os.clock() - started)
		end
	end))
	popup.onDestroy = clearView
	popup.finish()
	show()
	controller.apply, controller.field, controller.status = apply, field, status
	return frame, controller
end

return Widget
