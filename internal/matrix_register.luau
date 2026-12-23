local HttpService = game:GetService("HttpService")

local MatrixRegister = {}

local DEVICE_NAME = "Kinemium Engine"
local REGISTER_PATH = "/_matrix/client/v3/register?kind=user"
local EMAIL_TOKEN_PATH = "/_matrix/client/v3/register/email/requestToken"

local DUMMY_STAGE = "m.login.dummy"
local EMAIL_STAGE = "m.login.email.identity"

local TOKEN_STAGES = {
	["m.login.registration_token"] = true,
	["org.matrix.msc3231.login.registration_token"] = true,
}

local STAGE_NAMES = {
	["m.login.recaptcha"] = "a captcha",
	["m.login.email.identity"] = "email verification",
	["m.login.msisdn"] = "phone verification",
	["m.login.sso"] = "single sign-on",
	["m.login.terms"] = "accepting terms of service",
	["m.login.registration_token"] = "a registration token",
	["org.matrix.msc3231.login.registration_token"] = "a registration token",
}

local function trim(value)
	return (tostring(value or ""):match("^%s*(.-)%s*$"))
end

local function joinLabels(labels)
	if #labels <= 1 then
		return labels[1] or ""
	end
	if #labels == 2 then
		return labels[1] .. " and " .. labels[2]
	end
	return table.concat(labels, ", ", 1, #labels - 1) .. ", and " .. labels[#labels]
end

local function describeError(status, data)
	if type(data) == "table" then
		local code = data.errcode
		local message = type(data.error) == "string" and data.error or ""

		if code == "M_LIMIT_EXCEEDED" then
			local seconds = math.ceil((tonumber(data.retry_after_ms) or 2000) / 1000)
			return "Too many attempts. Try again in " .. tostring(seconds) .. "s."
		elseif code == "M_USER_IN_USE" then
			return "That username is already taken."
		elseif code == "M_INVALID_USERNAME" then
			return message ~= "" and message or "That username is not valid."
		elseif code == "M_WEAK_PASSWORD" then
			return message ~= "" and message or "That password is too weak."
		elseif code == "M_FORBIDDEN" then
			return message ~= "" and message or "Forbidden. Registration may be disabled."
		elseif code == "M_USER_DEACTIVATED" then
			return "This account has been deactivated."
		elseif code == "M_EXCLUSIVE" then
			return "That username is reserved."
		elseif code == "M_THREEPID_IN_USE" then
			return "That email address is already linked to an account."
		elseif code == "M_THREEPID_DENIED" then
			return message ~= "" and message or "This server does not allow that email address."
		elseif message ~= "" then
			return message
		end
	end

	if status == 0 then
		return "Could not reach the homeserver."
	end

	return "Request failed (HTTP " .. tostring(status) .. ")."
end

local function emailFieldFor(data)
	local code = type(data) == "table" and data.errcode or nil

	if
		code == "M_THREEPID_IN_USE"
		or code == "M_THREEPID_DENIED"
		or code == "M_INVALID_PARAM"
		or code == "M_UNKNOWN"
	then
		return "email"
	end

	return nil
end

local function registrationFieldFor(data)
	local code = type(data) == "table" and data.errcode or nil

	if code == "M_USER_IN_USE" or code == "M_INVALID_USERNAME" or code == "M_EXCLUSIVE" then
		return "username"
	elseif code == "M_WEAK_PASSWORD" then
		return "password"
	end

	return nil
end

local function errorResult(message, field)
	return {
		status = "error",
		message = message or "Something went wrong.",
		field = field,
	}
end

local function RequestAwait(request)
	local current = coroutine.running()

	if current == nil then
		return HttpService:RequestAsync(request)
	end

	local queued, queueError = pcall(function()
		HttpService:RequestAsync(request, function(response)
			if coroutine.status(current) == "suspended" then
				local resumed, resumeError = coroutine.resume(current, response)

				if not resumed then
					warn("[MatrixRegister] request continuation failed:", tostring(resumeError))
				end
			end
		end)
	end)

	if not queued then
		error(queueError, 0)
	end

	return coroutine.yield()
end

local function request(base, method, path, body)
	local headers = { Accept = "application/json" }
	local encoded = nil

	if body ~= nil then
		headers["Content-Type"] = "application/json"
		encoded = HttpService:JSONEncode(body)
	end

	local ok, response = pcall(function()
		return RequestAwait({
			Url = base .. path,
			Method = method,
			Headers = headers,
			Body = encoded,
		})
	end)

	if not ok then
		return {
			ok = false,
			status = 0,
			error = "Network error: " .. tostring(response),
		}
	end

	if type(response) ~= "table" then
		return {
			ok = false,
			status = 0,
			error = "Network error: the server returned no response.",
		}
	end

	local status = tonumber(response.StatusCode) or 0
	local data = nil

	if type(response.Body) == "string" and response.Body ~= "" then
		local decoded, value = pcall(function()
			return HttpService:JSONDecode(response.Body)
		end)

		if decoded and type(value) == "table" then
			data = value
		end
	end

	local success = (status >= 200 and status < 300) or (status == 0 and response.Success == true)

	return {
		ok = success,
		status = status,
		data = data,
		error = (not success) and describeError(status, data) or nil,
	}
end

local function sessionFrom(base, data)
	if type(data) ~= "table" or type(data.access_token) ~= "string" or data.access_token == "" then
		return nil
	end

	return {
		homeserver = base,
		userId = data.user_id,
		accessToken = data.access_token,
		deviceId = data.device_id,
	}
end

local function completeWithSession(base, data)
	local session = sessionFrom(base, data)

	if not session then
		return errorResult("Account created, but the server returned no access token. Try logging in.")
	end

	return {
		status = "success",
		session = session,
	}
end

local function postRegister(state, auth)
	return request(state.base, "POST", REGISTER_PATH, {
		username = state.username,
		password = state.password,
		initial_device_display_name = DEVICE_NAME,
		auth = auth,
	})
end

local function requestEmailToken(state)
	state.clientSecret = state.clientSecret or ("kinemium_" .. HttpService:GenerateGUID(false))
	state.sendAttempt = (state.sendAttempt or 0) + 1

	local response = request(state.base, "POST", EMAIL_TOKEN_PATH, {
		client_secret = state.clientSecret,
		email = state.email,
		send_attempt = state.sendAttempt,
	})

	if not response.ok then
		return {
			ok = false,
			message = response.error or describeError(response.status, response.data),
			field = emailFieldFor(response.data),
		}
	end

	local data = response.data

	if type(data) ~= "table" or type(data.sid) ~= "string" or data.sid == "" then
		return {
			ok = false,
			message = "The server did not start email verification.",
		}
	end

	state.sid = data.sid

	return {
		ok = true,
		sid = data.sid,
	}
end

local function supportedStages(state)
	local supported = { [DUMMY_STAGE] = true }

	if state.registrationToken ~= "" then
		for stage in pairs(TOKEN_STAGES) do
			supported[stage] = true
		end
	end

	if state.email ~= "" or state.sid ~= nil then
		supported[EMAIL_STAGE] = true
	end

	return supported
end

local function missingStages(flow, supported)
	local missing = {}
	local seen = {}

	if type(flow) ~= "table" or type(flow.stages) ~= "table" then
		return missing
	end

	for _, stage in ipairs(flow.stages) do
		if type(stage) == "string" and not supported[stage] and not seen[stage] then
			seen[stage] = true
			table.insert(missing, stage)
		end
	end

	return missing
end

local function chooseFlow(state, flows)
	local supported = supportedStages(state)
	local chosen = nil
	local bestMissing = nil
	local emailMissing = false

	for _, flow in ipairs(flows) do
		local stages = type(flow) == "table" and flow.stages or nil

		if type(stages) == "table" and #stages > 0 and chosen == nil then
			local missing = missingStages(flow, supported)

			if #missing == 0 then
				chosen = stages
			else
				if bestMissing == nil or #missing < #bestMissing then
					bestMissing = missing
				end
				if state.email == "" and #missing == 1 and missing[1] == EMAIL_STAGE then
					emailMissing = true
				end
			end
		end
	end

	if chosen then
		return { flow = chosen }
	end

	if emailMissing then
		return { emailRequired = true }
	end

	local labels = {}

	for _, stage in ipairs(bestMissing or {}) do
		table.insert(labels, STAGE_NAMES[stage] or stage)
	end

	if #labels == 0 then
		return { message = "This server's sign-up requirements are not supported." }
	end

	return { message = "This server requires " .. joinLabels(labels) .. " to sign up." }
end

local function hasCompleted(data, stage)
	if type(data) ~= "table" or type(data.completed) ~= "table" then
		return false
	end

	return table.find(data.completed, stage) ~= nil
end

local function proceed(state, stageIndex)
	local index = stageIndex or 1

	while index <= #state.stages do
		local stage = state.stages[index]
		local auth = {
			type = stage,
			session = state.sessionId,
		}

		if TOKEN_STAGES[stage] then
			auth.token = state.registrationToken
		elseif stage == EMAIL_STAGE then
			if not state.sid then
				local token = requestEmailToken(state)

				if not token.ok then
					return errorResult(token.message, token.field)
				end
			end

			auth.threepid_creds = {
				sid = state.sid,
				client_secret = state.clientSecret,
			}
		end

		local response = postRegister(state, auth)

		if response.ok then
			return completeWithSession(state.base, response.data)
		end

		local data = response.data
		local isChallenge = type(data) == "table" and type(data.flows) == "table"

		if response.status == 401 and isChallenge and type(data.session) == "string" and data.session ~= "" then
			state.sessionId = data.session
		end

		local pendingEmailError = isChallenge
			and not hasCompleted(data, EMAIL_STAGE)
			and (
				data.errcode == nil
				or data.errcode == "M_UNAUTHORIZED"
				or data.errcode == "M_UNKNOWN"
				or (type(data.error) == "string" and string.find(data.error, "threepid", 1, true) ~= nil)
			)

		if stage == EMAIL_STAGE and response.status == 401 and pendingEmailError then
			state.stageIndex = index
			return {
				status = "pending",
				ticket = state,
			}
		end

		if response.status == 401 and isChallenge and data.errcode == nil then
			index += 1
		else
			return errorResult(response.error or describeError(response.status, data), registrationFieldFor(data))
		end
	end

	return errorResult("Registration did not complete. Try again.")
end

function MatrixRegister.begin(base, username, password, options)
	options = options or {}

	local state = {
		base = base,
		username = username,
		password = password,
		email = trim(options.email),
		registrationToken = trim(options.registrationToken),
		sendAttempt = 0,
	}

	local response = postRegister(state, nil)

	if response.ok then
		return completeWithSession(base, response.data)
	end

	local data = response.data

	if response.status ~= 401 or type(data) ~= "table" or type(data.flows) ~= "table" then
		return errorResult(response.error or describeError(response.status, data), registrationFieldFor(data))
	end

	if type(data.session) == "string" and data.session ~= "" then
		state.sessionId = data.session
	end

	local choice = chooseFlow(state, data.flows)

	if choice.emailRequired then
		return {
			status = "email_required",
			message = "Enter your email address to verify your account.",
			field = "email",
		}
	end

	if not choice.flow then
		return errorResult(choice.message or "This server's sign-up requirements are not supported.")
	end

	state.stages = choice.flow
	state.stageIndex = 1

	return proceed(state, 1)
end

function MatrixRegister.checkEmail(ticket)
	if type(ticket) ~= "table" or type(ticket.stages) ~= "table" or type(ticket.stageIndex) ~= "number" then
		return errorResult("Email verification is not active. Try signing up again.")
	end

	return proceed(ticket, ticket.stageIndex)
end

function MatrixRegister.resend(ticket)
	if type(ticket) ~= "table" or type(ticket.email) ~= "string" or ticket.email == "" or not ticket.sid then
		return errorResult("Email verification is not active. Try signing up again.")
	end

	local token = requestEmailToken(ticket)

	if not token.ok then
		return errorResult(token.message, token.field)
	end

	return {
		status = "pending",
		ticket = ticket,
		resent = true,
	}
end

return MatrixRegister
