local Preferences = require("@internal/preferences")
local UI = require("@internal/editor_ui")
local NativeExtensionDependencies = require("@internal/native_extension_dependencies")
local service = game:GetService("PlaytestService")
local Playtest = {}

function Playtest.start(mode, singleplayer)
	mode = mode or Preferences.get("playtestMode")
	if singleplayer == nil then
		singleplayer = Preferences.get("playtestSingleplayer")
	end
	if Preferences.get("playtestClearOutput") then
		game:GetService("LogService"):Clear()
	end
	local headlessClient = Preferences.get("playtestHeadlessClient")
	local headlessServer = Preferences.get("playtestHeadlessServer")
	local pauseOnError = Preferences.get("playtestPauseOnError")
	local mapPath = Preferences.get("playtestMapPath")
	if type(mapPath) ~= "string" or string.match(mapPath, "^%s*$") then
		mapPath = nil
	end
	local clientCount = math.floor(tonumber(Preferences.get("playtestClientCount")) or 1)
	clientCount = math.clamp(clientCount, 1, 8)
	local dependencyOk, nativeExtensions = pcall(NativeExtensionDependencies.GetRequiredArchivePaths)
	if not dependencyOk then
		UI.toast("playtest", { type = "error", title = "Could not resolve native extensions", message = tostring(nativeExtensions) })
		return
	end
	local unloaded = NativeExtensionDependencies.GetUnloaded()
	if #unloaded > 0 then
		UI.toast("playtest-extensions", {
			type = "warning",
			title = "Playing without some native extensions",
			message = table.concat(unloaded, ", "),
		})
	end
	local ok
	if singleplayer then
		ok = service:StartSinglePlayer(mapPath, headlessClient, pauseOnError, nativeExtensions)
	elseif mode == "Server" then
		ok = service:StartServer(mapPath, headlessServer, pauseOnError, nativeExtensions)
	elseif mode == "Client" then
		local address = Preferences.get("playtestAddress")
		if type(address) ~= "string" or address == "" then
			address = nil
		end
		local port = tonumber(Preferences.get("playtestPort"))
		if port == nil or port < 1 or port > 65535 then
			port = nil
		end
		ok = service:StartClient(address, port, headlessClient, pauseOnError, nativeExtensions, clientCount)
	else
		ok = service:Start(
			mapPath,
			false,
			headlessServer,
			headlessClient,
			pauseOnError,
			nativeExtensions,
			clientCount
		)
	end
	if not ok then
		UI.toast("playtest", { type = "error", title = "Could not start playtest", message = service.LastError })
	end
end

return Playtest
