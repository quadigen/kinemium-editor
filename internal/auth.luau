local UI = require("@internal/editor_ui")
local HttpService = game:GetService("HttpService")
local EncodingService = game:GetService("EncodingService")
local WebviewService = game:GetService("WebviewService")
local MatrixService = game:GetService("MatrixService")
local KinemiumService = game:FindService("KinemiumService")

local Auth = {}

local API_ORIGIN = "https://opus.quadigen.com"
local SIGNUP_URL = API_ORIGIN .. "/signup"
local CALLBACK_URI = API_ORIGIN .. "/signup/complete"
local CONFIG_PATH = "/_kinemium/v1/auth/oauth/config"
local TOKEN_PATH = "/_kinemium/v1/auth/oauth/token"
local WINDOW_TITLE = "Kinemium Account"
local POLL_INTERVAL = 0.2
local AUTH_TIMEOUT = 600

local windowId = nil
local attemptId = 0

local function closeWindow(id)
	if id then
		pcall(function()
			WebviewService:Close(id)
		end)
	end
	if windowId == id then
		windowId = nil
	end
end

local function reportError(options, message)
	message = tostring(message or "Sign-in could not be completed.")
	if options and type(options.onError) == "function" then
		local ok, err = pcall(options.onError, message)
		if not ok then
			warn("Auth: onError callback failed: " .. tostring(err))
		end
	else
		warn("Auth: " .. message)
	end
end

local function requestAwait(request)
	local current = coroutine.running()
	if current == nil then
		return HttpService:RequestAsync(request)
	end

	local queued, queueError = pcall(function()
		HttpService:RequestAsync(request, function(response)
			if coroutine.status(current) == "suspended" then
				local resumed, resumeError = coroutine.resume(current, response)
				if not resumed then
					warn("Auth: request continuation failed: " .. tostring(resumeError))
				end
			end
		end)
	end)
	if not queued then
		error(queueError, 0)
	end
	return coroutine.yield()
end

local function requestJson(method, path, body)
	local request = {
		Url = API_ORIGIN .. path,
		Method = method,
		Headers = {
			Accept = "application/json",
		},
	}
	if body ~= nil then
		request.Headers["Content-Type"] = "application/json"
		request.Body = HttpService:JSONEncode(body)
	end

	local response = requestAwait(request)
	if not response.Success then
		local message = "HTTP " .. tostring(response.StatusCode)
		if type(response.Body) == "string" and response.Body ~= "" then
			local decodedOk, decoded = pcall(HttpService.JSONDecode, HttpService, response.Body)
			if decodedOk and type(decoded) == "table" then
				message = tostring(decoded.error or decoded.message or message)
			end
		end
		error(message, 0)
	end

	local decodedOk, decoded = pcall(HttpService.JSONDecode, HttpService, response.Body)
	if not decodedOk or type(decoded) ~= "table" then
		error("The sign-in server returned invalid JSON.", 0)
	end
	return decoded
end

local function randomVerifier()
	local first = HttpService:GenerateGUID(false):gsub("-", "")
	local second = HttpService:GenerateGUID(false):gsub("-", "")
	return first .. second
end

local function createChallenge(verifier)
	local digestHex = EncodingService:ComputeStringHash(verifier, Enum.HashAlgorithm.Sha256)
	local digestBytes = table.create(#digestHex / 2)
	for index = 1, #digestHex, 2 do
		digestBytes[#digestBytes + 1] = string.char(tonumber(digestHex:sub(index, index + 1), 16))
	end
	return EncodingService:EncodeBase64(table.concat(digestBytes))
		:gsub("%+", "-")
		:gsub("/", "_")
		:gsub("=", "")
end

local function buildAuthorizationUrl(state, challenge)
	local query = table.concat({
		"redirect_uri=" .. HttpService:UrlEncode(CALLBACK_URI),
		"code_challenge=" .. HttpService:UrlEncode(challenge),
		"code_challenge_method=S256",
		"state=" .. HttpService:UrlEncode(state),
	}, "&")
	return SIGNUP_URL .. "?" .. query
end

local function callbackMatches(result, expectedState)
	if type(result) ~= "table" or type(result.url) ~= "string" then
		return false
	end
	if result.url:sub(1, #CALLBACK_URI) ~= CALLBACK_URI then
		return false
	end
	local nextCharacter = result.url:sub(#CALLBACK_URI + 1, #CALLBACK_URI + 1)
	if nextCharacter ~= "?" and nextCharacter ~= "#" then
		return false
	end
	return result.state == expectedState
end

local function finishLogin(code, verifier, options, id)
	local tokenResponse = requestJson("POST", TOKEN_PATH, {
		code = code,
		codeVerifier = verifier,
		redirectUri = CALLBACK_URI,
	})
	if type(tokenResponse.token) ~= "string" or tokenResponse.token == "" then
		error("The sign-in response did not include an access token.", 0)
	end
	if not KinemiumService then
		error("KinemiumService is unavailable in this build.", 0)
	end

	KinemiumService:UseApiToken(API_ORIGIN, tokenResponse.token)

	local user = type(tokenResponse.user) == "table" and tokenResponse.user or {}
	local session = {
		homeserver = API_ORIGIN,
		accessToken = tokenResponse.token,
		userId = tostring(user.userId or user.username or ""),
		username = tostring(user.username or ""),
		displayName = tostring(user.displayName or ""),
		deviceId = "oauth",
		authType = "kinemium",
	}

	-- Reuse the permission-protected session store. MatrixService now preserves
	-- optional username, displayName, and authType metadata for Kinemium sessions.
	MatrixService:SetSession(session)
	closeWindow(id)

	if options and type(options.onSuccess) == "function" then
		local ok, err = pcall(options.onSuccess, session)
		if not ok then
			warn("Auth: onSuccess callback failed: " .. tostring(err))
		end
	end
	return session
end

local function runLogin(options, currentAttempt)
	local id = nil
	local verifier = randomVerifier()
	local state = randomVerifier()

	local ok, err = pcall(function()
		local config = requestJson("GET", CONFIG_PATH)
		if config.enabled ~= true then
			error("Single sign-on is not configured on the account server yet.", 0)
		end

		local challenge = createChallenge(verifier)
		local url = buildAuthorizationUrl(state, challenge)

		id = WebviewService:Open(url, WINDOW_TITLE)
		if type(id) ~= "number" or id <= 0 then
			error("The sign-in window could not be opened.", 0)
		end
		windowId = id

		local deadline = os.clock() + AUTH_TIMEOUT
		while os.clock() < deadline do
			if currentAttempt ~= attemptId then
				return
			end

			local result = WebviewService:PollOAuthResult(id)
			if callbackMatches(result, state) then
				if type(result.error) == "string" and result.error ~= "" then
					error(result.errorDescription or result.error, 0)
				end
				if type(result.code) ~= "string" or result.code == "" then
					error("The identity provider returned no authorization code.", 0)
				end
				finishLogin(result.code, verifier, options, id)
				return
			end
			task.wait(POLL_INTERVAL)
		end
		error("Sign-in timed out. Please try again.", 0)
	end)

	if not ok then
		closeWindow(id)
		if currentAttempt == attemptId then
			reportError(options, err)
		end
	elseif currentAttempt ~= attemptId then
		closeWindow(id)
	end
end

function Auth.Login(options)
	options = type(options) == "table" and options or {}
	attemptId += 1
	local currentAttempt = attemptId
	closeWindow(windowId)

	task.spawn(runLogin, options, currentAttempt)
	return true
end

function Auth.SignUp(options)
	return Auth.Login(options)
end

function Auth.Close()
	attemptId += 1
	closeWindow(windowId)
end

function Auth.Refresh()
	return UI.refreshAllWindows()
end

return Auth
