local UI = require("@internal/editor_ui")

local REQUIRED = {
	"ListSessions",
	"ListInvites",
	"StartSession",
	"RequestJoin",
	"AcceptInvite",
	"DeclineInvite",
	"EndSession",
	"LeaveSession",
	"Invite",
	"ListParticipants",
	"ListSessionJoinRequests",
	"ApproveJoinRequest",
	"DenyJoinRequest",
	"RotateJoinCode",
	"RemoveParticipant",
}
local WARNING = "Team collaboration requires a newer engine build."

local function getService()
	local service = game:GetService("CollaborationService")
	for _, name in ipairs(REQUIRED) do
		if type(service[name]) ~= "function" then
			return nil
		end
	end
	return service
end

local function trim(value)
	return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

return function()
	local window

	local function open()
		if window then
			window.Visible = true
			return
		end

		local supported, service = pcall(getService)
		local frame, _, _, controls = UI.window(
			"Team",
			UDim2.fromScale(0.5, 0.5),
			UDim2.fromOffset(560, supported and service and 480 or 120),
			"Team",
			{ tabs = { "Team" }, selectedTab = "Team", closable = true }
		)
		window = frame
		frame.AnchorPoint = Vector2.new(0.5, 0.5)
		frame.Parent = UI.widgetOverlay()
		frame.Visible = true

		local page = controls.pages.Team
		local colors = UI.tokens.color
		local tokens = UI.tokens

		if not supported or not service then
			warn(WARNING)
			local label = UI.label(
				page,
				WARNING,
				UDim2.fromOffset(12, 8),
				UDim2.new(1, -24, 0, 52),
				tokens.type.small,
				colors.text
			)
			label.TextWrapped = true
			return
		end

		local status = UI.label(
			page,
			"Sign in through Editor Settings to use Team.",
			UDim2.fromOffset(10, 2),
			UDim2.new(1, -20, 0, 34),
			tokens.type.small,
			colors.text
		)
		status.TextWrapped = true
		status.TextXAlignment = Enum.TextXAlignment.Left

		local matrix = game:GetService("MatrixService")

		local function setStatus(message, color)
			status.Text = tostring(message or "")
			status.TextColor3 = color or colors.text
		end

		local function failureMessage(name, meta)
			local code = type(meta) == "table" and tonumber(meta.status or meta.statusCode or meta.code)
			if code == 401 then
				return "Your sign-in has expired. Sign in through Editor Settings, then retry."
			elseif code == 403 then
				return "You do not have permission to perform this action. Check your account access."
			elseif code == 404 then
				return "The requested game, session, or invitation was not found. Refresh and try again."
			elseif code == 409 then
				return "The session changed before this action completed. Refresh the Team panel and retry."
			elseif code == 429 then
				return "The collaboration service is receiving too many requests. Wait a moment, then retry."
			elseif code and code >= 500 then
				return "The collaboration service is temporarily unavailable. Try again later."
			elseif code == 400 or code == 422 then
				if name == "StartSession" then
					return "The game ID was not accepted. Check that it belongs to a game you can host."
				elseif name == "RequestJoin" then
					return "The join code was not accepted. Check the code and try again."
				elseif name == "Invite" then
					return "The developer ID was not accepted. Check the Matrix ID and try again."
				end
				return "Some information was not accepted. Check the details and try again."
			end

			return "The collaboration request could not be completed. Check your connection and retry."
		end

		local function call(name, ...)
			local sessionOk, session = pcall(function()
				return matrix:GetSession()
			end)
			if not sessionOk or not session then
				setStatus("Sign in through Editor Settings, then retry.", colors.warning)
				return nil
			end

			local invoked, ok, data, meta = pcall(service[name], service, session, ...)
			if not invoked then
				warn("[Team] " .. name .. " failed: " .. tostring(ok))
				setStatus(failureMessage(name), colors.error)
				return nil
			end
			if not ok then
				local code = type(meta) == "table" and (meta.status or meta.statusCode or meta.code)
				warn("[Team] " .. name .. " failed" .. (code and (" (HTTP " .. tostring(code) .. ")") or ""))
				setStatus(failureMessage(name, meta), colors.error)
				return nil
			end

			return data or true
		end

		local list = UI.create("ScrollingFrame", {
			Name = "TeamList",
			Position = UDim2.fromOffset(10, 176),
			Size = UDim2.new(1, -20, 1, -186),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasSize = UDim2.fromOffset(0, 0),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			ScrollBarThickness = 5,
			ScrollBarImageColor3 = colors.subtext,
			ScrollBarImageTransparency = 0.4,
			ClipsDescendants = true,
		}, page)
		local layout = UI.create("UIListLayout", {
			Padding = UDim.new(0, 5),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, list)
		local listOrder = 0

		local function orderListItem(instance)
			listOrder += 1
			instance.LayoutOrder = listOrder
			return instance
		end

		local function button(parent, title, position, size, callback, options)
			local control = UI.button(parent, title, position, size, callback, {
				color = options and options.color or colors.panel,
				hoverColor = options and options.hoverColor or colors.hover,
				pressedColor = colors.pressed,
				textColor = options and options.textColor or colors.text,
				textSize = tokens.type.small,
				radius = tokens.radius.sm,
				border = false,
				enabled = not (options and options.enabled == false),
			})
			return control
		end

		local function row(title, callback)
			return orderListItem(button(
				list,
				title,
				UDim2.fromOffset(0, 0),
				UDim2.new(1, -12, 0, 28),
				callback
			))
		end

		local function section(title)
			local label = UI.label(
				list,
				title,
				UDim2.fromOffset(4, 0),
				UDim2.new(1, -12, 0, 20),
				tokens.type.caption,
				colors.subtext
			)
			label.TextXAlignment = Enum.TextXAlignment.Left
			return orderListItem(label)
		end

		local function note(message)
			local panel = UI.frame(
				list,
				UDim2.fromOffset(0, 0),
				UDim2.new(1, -12, 0, 54),
				colors.panel,
				tokens.radius.md
			)
			UI.stroke(panel, colors.border, 1, 0)
			local label = UI.label(
				panel,
				message,
				UDim2.fromOffset(10, 7),
				UDim2.new(1, -20, 1, -14),
				tokens.type.small,
				colors.subtext
			)
			label.TextWrapped = true
			label.TextYAlignment = Enum.TextYAlignment.Center
			return orderListItem(panel)
		end

		local function addField(parent, labelText, placeholder, height)
			local label = UI.label(
				parent,
				labelText,
				UDim2.fromOffset(0, 0),
				UDim2.new(1, -12, 0, 18),
				tokens.type.caption,
				colors.subtext
			)
			label.TextXAlignment = Enum.TextXAlignment.Left
			orderListItem(label)
			local input = UI.input(
				parent,
				placeholder,
				UDim2.fromOffset(0, 0),
				UDim2.new(1, -12, 0, height or 28),
				{
					accessibleLabel = labelText,
					focusColor = colors.focus,
					selectAllOnFocus = true,
				}
			)
			orderListItem(input)
			return input
		end

		local function clearRows()
			UI.forgetButtons(list)
			UI.clear(list, { [layout] = true })
			listOrder = 0
			list.CanvasPosition = Vector2.new(0, 0)
		end

		local refresh

		local function showSession(session, hosted)
			clearRows()
			local id = session.sessionId
			local sessionName = session.gameName or session.name or "Team session"
			setStatus(sessionName)

			row("Back to sessions", function()
				refresh()
			end)
			row("Refresh session", function()
				showSession(session, hosted)
			end)

			section("Participants")
			local participants = call("ListParticipants", id)
			if type(participants) == "table" then
				local participantCount = 0
				for _, participant in ipairs(participants.participants or {}) do
					participantCount += 1
					local participantId = participant.userId
					local participantName = participant.displayName or participantId or "Participant"
					local label = UI.label(
						list,
						participantName,
						UDim2.fromOffset(0, 0),
						UDim2.new(1, -12, 0, 24),
						tokens.type.small,
						colors.text
					)
					label.TextXAlignment = Enum.TextXAlignment.Left
					orderListItem(label)

					if hosted and participantId and participantId ~= session.hostUserId then
						row("Remove " .. participantName, function()
							UI.confirm(
								"Remove participant?",
								"Remove " .. participantName .. " from " .. sessionName .. "? They will lose access to this collaboration session.",
								function()
									if not call("RemoveParticipant", id, participantId) then
										return false
									end
									showSession(session, true)
									setStatus(participantName .. " was removed from the session.", colors.success)
								end
							)
						end)
					end
				end
				if participantCount == 0 then
					note("No other participants have joined this session yet.")
				end
			else
				note("Participants could not be loaded. Use Refresh session to try again.")
			end

			if hosted then
				section("Invite a developer")
				local invite = addField(list, "Developer Matrix ID", "@developer:server.example", 28)
				row("Send invitation", function()
					local userId = trim(invite.Text)
					if userId == "" then
						setStatus("Enter the developer's Matrix ID before sending an invitation.", colors.warning)
						invite:CaptureFocus()
						return
					end
					if call("Invite", id, { userId = userId }) then
						invite.Text = ""
						setStatus("Invitation sent to " .. userId .. ".", colors.success)
					end
				end)

				local pending = call("ListSessionJoinRequests", id, { status = "pending" })
				if type(pending) == "table" then
					local requestCount = 0
					for _, request in ipairs(pending.joinRequests or {}) do
						requestCount += 1
						local name = request.userId or "developer"
						row("Approve " .. name, function()
							if call("ApproveJoinRequest", id, request.requestId) then
								showSession(session, true)
								setStatus(name .. " joined the session.", colors.success)
							end
						end)
						row("Deny " .. name, function()
							if call("DenyJoinRequest", id, request.requestId) then
								showSession(session, true)
								setStatus("Join request from " .. name .. " was denied.", colors.success)
							end
						end)
					end
					if requestCount == 0 then
						note("There are no pending join requests.")
					end
				end

				row("Rotate join code", function()
					local result = call("RotateJoinCode", id)
					if type(result) == "table" and result.joinCode then
						setStatus("New join code: " .. result.joinCode, colors.success)
					elseif result then
						setStatus("The join code was rotated.", colors.success)
					end
				end)
			end

			row(hosted and "End session" or "Leave session", function()
				local title = hosted and "End team session?" or "Leave team session?"
				local message = hosted
					and ("End " .. sessionName .. "? All participants will lose access to this session.")
					or ("Leave " .. sessionName .. "? You will lose access until you are invited or join again.")
				UI.confirm(title, message, function()
					local method = hosted and "EndSession" or "LeaveSession"
					if not call(method, id) then
						return false
					end
					refresh()
					setStatus(hosted and "The team session was ended." or "You left the team session.", colors.success)
				end)
			end)
		end

		refresh = function()
			clearRows()
			setStatus("Team sessions")

			section("Hosted and joined sessions")
			local sessionCount = 0
			local sessionsLoaded = true
			for _, role in ipairs({ "hosted", "joined" }) do
				local result = call("ListSessions", { role = role })
				if type(result) == "table" then
					for _, session in ipairs(result.sessions or {}) do
						sessionCount += 1
						local roleLabel = role == "hosted" and "Hosted" or "Joined"
						local name = session.gameName or session.name or session.sessionId or "Untitled game"
						row(roleLabel .. ": " .. name, function()
							showSession(session, role == "hosted")
						end)
					end
				else
					sessionsLoaded = false
				end
			end
			if sessionCount == 0 and sessionsLoaded then
				note("No active sessions. Host a game with its ID above or request to join with a code.")
			end

			section("Invitations")
			local inviteResult = call("ListInvites", { status = "pending" })
			local inviteCount = 0
			if type(inviteResult) == "table" then
				for _, invite in ipairs(inviteResult.invites or {}) do
					inviteCount += 1
					local name = invite.gameName or invite.inviterUserId or "game"
					row("Accept invitation to " .. name, function()
						if call("AcceptInvite", invite.inviteId) then
							refresh()
							setStatus("Invitation accepted.", colors.success)
						end
					end)
					row("Decline invitation to " .. name, function()
						if call("DeclineInvite", invite.inviteId) then
							refresh()
							setStatus("Invitation declined.", colors.success)
						end
					end)
				end
				if inviteCount == 0 then
					note("No pending invitations.")
				end
			end
		end

		local gameIdLabel = UI.label(
			page,
			"Owned game ID",
			UDim2.fromOffset(10, 40),
			UDim2.new(1, -146, 0, 16),
			tokens.type.caption,
			colors.subtext
		)
		gameIdLabel.TextXAlignment = Enum.TextXAlignment.Left
		local gameId = UI.input(
			page,
			"Enter the ID of a game you own",
			UDim2.fromOffset(10, 58),
			UDim2.new(1, -146, 0, 28),
			{ accessibleLabel = "Owned game ID", selectAllOnFocus = true }
		)
		button(page, "Host", UDim2.new(1, -126, 0, 58), UDim2.fromOffset(116, 28), function()
			local gameIdValue = trim(gameId.Text)
			if gameIdValue == "" then
				setStatus("Enter the ID of a game you own before hosting a session.", colors.warning)
				gameId:CaptureFocus()
				return
			end
			local session = call("StartSession", gameIdValue, {})
			if type(session) == "table" then
				showSession(session, true)
				if session.joinCode then
					setStatus("Session created. Join code: " .. session.joinCode, colors.success)
				end
			end
		end)

		local joinCodeLabel = UI.label(
			page,
			"Join code",
			UDim2.fromOffset(10, 92),
			UDim2.new(1, -146, 0, 16),
			tokens.type.caption,
			colors.subtext
		)
		joinCodeLabel.TextXAlignment = Enum.TextXAlignment.Left
		local code = UI.input(
			page,
			"Enter a session join code",
			UDim2.fromOffset(10, 110),
			UDim2.new(1, -146, 0, 28),
			{ accessibleLabel = "Join code", selectAllOnFocus = true }
		)
		button(page, "Request to join", UDim2.new(1, -126, 0, 110), UDim2.fromOffset(116, 28), function()
			local joinCode = trim(code.Text)
			if joinCode == "" then
				setStatus("Enter a join code before requesting access.", colors.warning)
				code:CaptureFocus()
				return
			end
			if call("RequestJoin", { code = joinCode }) then
				code.Text = ""
				refresh()
				setStatus("Join request submitted. Refresh to check for approval.", colors.success)
			end
		end)

		button(page, "Refresh", UDim2.fromOffset(10, 144), UDim2.fromOffset(116, 24), refresh)
		refresh()
	end

	return open
end
