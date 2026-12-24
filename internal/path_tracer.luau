local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local UI = require("@internal/editor_ui")
local Session = require("@internal/path_tracer/session")
local Settings = require("@internal/path_tracer/settings")

local session = nil
local host = nil
local connections = {}

local PathTracer = {}

local function fail(message)
	warn("Path tracer stopped:", message)
	PathTracer.Stop()
end

local function keyPressed(input)
	if input.UserInputType ~= Enum.UserInputType.Keyboard or UserInputService:GetFocusedTextBox() ~= nil then
		return
	end
	if input.KeyCode == Enum.KeyCode.R then
		PathTracer.Reset()
	elseif input.KeyCode == Enum.KeyCode.B then
		PathTracer.Rebuild()
	elseif input.KeyCode == Enum.KeyCode.P and session then
		PathTracer.SetPaused(not session.Paused)
	end
end

function PathTracer.Start(surface)
	PathTracer.Stop()
	if not surface then
		return false, "Path tracing needs a viewport surface"
	end
	local ok, result = pcall(Session.start, surface, UI.isEditorSceneObject)
	if not ok then
		return false, tostring(result)
	end
	session = result
	host = surface
	connections = {
		RunService.Heartbeat:Connect(function(delta)
			if session then
				local stepped, reason = pcall(Session.step, session, delta)
				if not stepped then
					fail(reason)
				end
			end
		end),
		UserInputService.InputBegan:Connect(keyPressed),
	}
	if surface.Destroying then
		table.insert(connections, surface.Destroying:Connect(PathTracer.Stop))
	end
	return true
end

function PathTracer.Stop()
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)
	host = nil
	if session then
		local stopping = session
		session = nil
		Session.stop(stopping)
	end
end

function PathTracer.IsActive()
	return session ~= nil
end

function PathTracer.SetPaused(value)
	if session then
		session.Paused = value == true
	end
end

function PathTracer.Reset()
	if session then
		session.ResetRequested = true
	end
end

function PathTracer.Rebuild()
	if session then
		Session.rebuild(session)
	end
end

function PathTracer.GetSettings()
	return Settings.snapshot()
end

function PathTracer.Configure(options)
	if type(options) ~= "table" then
		return
	end
	local effects = Settings.configure(options)
	if not session then
		return
	end
	if effects.Restart then
		PathTracer.Start(host)
		return
	end
	if effects.Pace then
		session.Pacing.SamplesPerDispatch = Settings.Values.SamplesPerDispatch
	end
	session.DisplayRequested = session.DisplayRequested or effects.Display == true
	session.ResetRequested = session.ResetRequested or effects.Reset == true
end

return PathTracer
