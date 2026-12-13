if (IsServer or IsClient) or IsPlaytest then
	return nil
end
local UpdateService = game:GetService("UpdateService")
local RunService = game:GetService("RunService")
local UI = require("@internal/editor_ui")

local function ShowEngineUpdatePrompt(report)
	if not report or not report.available then
		return
	end

	local current = report.current
	local latest = report.latest
	local staged = report.staged

	local progressConnection
	local progressPanel
	local progressTitle
	local progressDetail
	local progressBar
	local installing = false

	local function formatBytes(bytes)
		if not bytes then
			return "Unknown size"
		end

		if bytes >= 1024 * 1024 * 1024 then
			return string.format("%.2f GB", bytes / (1024 * 1024 * 1024))
		elseif bytes >= 1024 * 1024 then
			return string.format("%.1f MB", bytes / (1024 * 1024))
		elseif bytes >= 1024 then
			return string.format("%.1f KB", bytes / 1024)
		end

		return string.format("%d B", bytes)
	end

	local prompt, content, controller = UI.prompt({
		name = "EngineUpdate",

		title = "Kinemium Update Available",
		description = "A newer build is ready to install.",

		size = UDim2.fromOffset(640, 640),
		clipContent = true,

		modal = true,
		dim = true,
		dimTransparency = 0.5,
		renderOnTop = true,

		blur = 12,
		glass = true,
		transparency = 0.5,
		glassBlur = 18,

		draggable = false,
		closable = true,
		closeOnBackdrop = false,
		beforeClose = function()
			return not installing
		end,
		shadow = true,

		buttonAlignment = "right",
		buttonLayout = "horizontal",
		buttonHeight = 36,
		footerHeight = 62,

		buttons = {
			{
				id = "later",
				text = "Later",
				role = "secondary",

				callback = function(controller)
					controller:Close("later")
				end,
			},

			{
				id = "install",
				text = "Install & Restart",
				role = "primary",
				close = false,

				callback = function(controller)
					if installing then
						return false
					end

					installing = true
					controller:SetBusy(true, "install", "Installing…")
					if progressPanel then
						progressTitle.Text = "Checking for updates"
						progressDetail.Text = "Preparing download…"
						progressBar:SetValue(0, true)
					end

					local started = UpdateService:ApplyUpdate()
					if not started then
						installing = false
						controller:SetBusy(false, "install")
						if progressPanel then
							progressTitle.Text = "Update unavailable"
							progressDetail.Text = "Could not start the update. Please try again."
						end
						return false
					end

					progressConnection = RunService.Heartbeat:Connect(function()
						local progress = UpdateService:GetUpdateProgress()
						if not progress then
							return
						end

						local status = progress.status or "waiting"
						local percent = typeof(progress.percent) == "number"
							and math.clamp(progress.percent, 0, 100) or 0
						if progressBar then
							progressBar:SetValue(percent / 100)
						end
						if progressPanel then
							if status == "downloading" then
								progressTitle.Text = string.format("Downloading update - %d%%", math.floor(percent + 0.5))
								progressDetail.Text = formatBytes(progress.downloaded) .. " / " .. formatBytes(progress.total)
							elseif status == "extracting" then
								progressTitle.Text = "Download verified"
								progressDetail.Text = "Unpacking and preparing the new version…"
							elseif status == "fetching" then
								progressTitle.Text = "Checking for updates"
								progressDetail.Text = "Finding the latest release…"
							end
						end

						if status == "ready" then
							if progressConnection then
								progressConnection:Disconnect()
							end
							progressConnection = nil

							local restarted = UpdateService:FinishUpdateRestart()
							if not restarted then
								installing = false
								controller:SetBusy(false, "install")
								if progressPanel then
									progressTitle.Text = "Restart failed"
									progressDetail.Text = "The download succeeded, but the installer could not start."
								end
								warn("Failed to launch the update installer, please retry.")
							end
							return
						end

						if status == "failed" then
							if progressConnection then
								progressConnection:Disconnect()
							end
							progressConnection = nil
							installing = false
							controller:SetBusy(false, "install")
							if progressPanel then
								progressTitle.Text = "Update failed"
								progressDetail.Text = tostring(progress.message or "Try again.")
							end
							warn("Update failed: " .. tostring(progress.message or "unknown error"))
							return
						end

					end)
					return false
				end,
			},
		},

		build = function(content, controller)
			local leftWidth = UDim2.new(0.5, -20, 0, 21)
			local rightStart = UDim2.new(0.5, 6, 0, 0)
			local currentCommit = tostring(current.git or "Unknown")
			local releaseCommit = tostring(latest.commit or (latest.notes or ""):match("commit %`([0-9a-f]+)%`") or "Unknown")
			local notesText = tostring(latest.notes or "")
			if notesText == "" then
				notesText = "No release notes were provided for this update."
			end

			local versionPanel = UI.frame(
				content, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 94),
				UI.tokens.color.panel, 9
			)
			local installedTitle = UI.label(
				versionPanel, "INSTALLED VERSION",
				UDim2.fromOffset(15, 11), leftWidth, 11, UI.tokens.color.subtext
			)
			local installedVersion = UI.label(
				versionPanel, tostring(current.display or "Unknown"),
				UDim2.fromOffset(15, 34), UDim2.new(0.5, -26, 0, 44), 16,
				UI.tokens.color.text
			)
			local latestTitle = UI.label(
				versionPanel, "AVAILABLE VERSION",
				UDim2.new(0.5, 12, 0, 11), leftWidth, 11, UI.tokens.color.subtext
			)
			local latestVersion = UI.label(
				versionPanel, tostring(latest.version or latest.tag or "Unknown"),
				UDim2.new(0.5, 12, 0, 34), UDim2.new(0.5, -26, 0, 44), 16,
				UI.tokens.color.accent
			)
			for _, label in ipairs({installedTitle, installedVersion, latestTitle, latestVersion}) do
				label.TextXAlignment = Enum.TextXAlignment.Left
			end
			installedVersion.TextWrapped = true
			latestVersion.TextWrapped = true

			local published = tostring(latest.published or "")
			published = published:gsub("T", " "):gsub("Z$", " UTC")
			local releaseInfo = UI.label(
				content, formatBytes(latest.asset_size) .. "   •   " ..
					(staged and staged.ready and "Already downloaded" or "Ready to download") ..
					(published ~= "" and "   •   " .. published or ""),
				UDim2.fromOffset(2, 106), UDim2.new(1, -4, 0, 26), 12,
				UI.tokens.color.subtext
			)
			releaseInfo.TextXAlignment = Enum.TextXAlignment.Left
			releaseInfo.TextWrapped = true

			local commitPanel = UI.frame(
				content, UDim2.fromOffset(0, 141), UDim2.new(1, 0, 0, 61),
				UI.tokens.color.panel, 9
			)
			local installedCommitTitle = UI.label(
				commitPanel, "INSTALLED COMMIT",
				UDim2.fromOffset(14, 8), leftWidth, 10, UI.tokens.color.subtext
			)
			local installedCommit = UI.label(
				commitPanel, currentCommit:sub(1, 16),
				UDim2.fromOffset(14, 29), leftWidth, 13, UI.tokens.color.text
			)
			local releasedCommitTitle = UI.label(
				commitPanel, "RELEASE COMMIT",
				UDim2.new(0.5, 12, 0, 8), leftWidth, 10, UI.tokens.color.subtext
			)
			local releasedCommit = UI.label(
				commitPanel, releaseCommit:sub(1, 16),
				UDim2.new(0.5, 12, 0, 29), leftWidth, 13, UI.tokens.color.accent
			)
			for _, label in ipairs({installedCommitTitle, installedCommit, releasedCommitTitle, releasedCommit}) do
				label.TextXAlignment = Enum.TextXAlignment.Left
			end

			local notesTitle = UI.label(
				content, "Release details",
				UDim2.fromOffset(1, 214), UDim2.new(1, -2, 0, 22),
				14, UI.tokens.color.text
			)
			notesTitle.TextXAlignment = Enum.TextXAlignment.Left

			local notesPanel = UI.frame(
				content, UDim2.fromOffset(0, 241), UDim2.new(1, 0, 0, 137),
				UI.tokens.color.panel, 9
			)
			local releaseNotesScroll = UI.create("ScrollingFrame", {
				Name = "ReleaseNotesScroll",
				Position = UDim2.fromOffset(12, 9),
				Size = UDim2.new(1, -24, 1, -18),
				CanvasPosition = Vector2.new(0, 0),
				CanvasSize = UDim2.fromOffset(0, 0),
				ScrollBarThickness = 4,
				ScrollingEnabled = true,
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
			}, notesPanel)
			local lineCount = 0
			for line in (notesText .. "\n"):gmatch("(.-)\n") do
				lineCount += math.max(1, math.ceil(#line / 68))
			end
			local notesHeight = math.max(120, lineCount * 17 + 12)
			releaseNotesScroll.CanvasSize = UDim2.new(0, 0, 0, notesHeight)
			local notes = UI.label(
				releaseNotesScroll, notesText,
				UDim2.fromOffset(2, 1), UDim2.new(1, -14, 0, notesHeight),
				12, UI.tokens.color.subtext
			)
			notes.TextXAlignment = Enum.TextXAlignment.Left
			notes.TextYAlignment = Enum.TextYAlignment.Top
			notes.TextWrapped = true

			progressPanel = UI.frame(
				content, UDim2.fromOffset(0, 391), UDim2.new(1, 0, 0, 99),
				UI.tokens.color.panel, 9
			)
			progressTitle = UI.label(
				progressPanel, "Ready to install",
				UDim2.fromOffset(15, 11), UDim2.new(1, -30, 0, 23),
				15, UI.tokens.color.text
			)
			progressTitle.TextXAlignment = Enum.TextXAlignment.Center
			local _, bar = UI.progressBar(
				progressPanel, UDim2.fromOffset(15, 43),
				UDim2.new(1, -30, 0, 9), 0, {animate = true}
			)
			progressBar = bar
			progressDetail = UI.label(
				progressPanel, "The editor stays open until the update is verified.",
				UDim2.fromOffset(15, 58), UDim2.new(1, -30, 0, 32),
				12, UI.tokens.color.subtext
			)
			progressDetail.TextWrapped = true
			progressDetail.TextXAlignment = Enum.TextXAlignment.Center
			progressDetail.TextYAlignment = Enum.TextYAlignment.Center
		end,


		onClose = function(reason, result)

			if progressConnection then
				progressConnection:Disconnect()
			end
			progressConnection = nil
			installing = false
		end,
	})

	prompt.BackgroundTransparency = 0.12

	return prompt, controller
end

local RunCheck
local function ShowUpdateCheckFailedPrompt(report)
	UI.prompt({
		name = "EngineUpdateCheckFailed",

		title = "Couldn't Check for Updates",
		description = "Kinemium couldn't reach the update server. Check your connection and try again."
			.. (report and report.error and "\n\n" .. report.error or ""),

		size = UDim2.fromOffset(480, 260),
		modal = true,
		dim = true,
		dimTransparency = 0.5,
		renderOnTop = true,
		draggable = false,
		closable = true,
		closeOnBackdrop = true,
		shadow = true,

		buttonAlignment = "right",
		buttonLayout = "horizontal",
		buttonHeight = 36,
		footerHeight = 62,

		buttons = {
			{
				id = "later",
				text = "Later",
				role = "secondary",
				callback = function(controller)
					controller:Close("later")
				end,
			},
			{
				id = "retry",
				text = "Retry",
				role = "primary",
				callback = function(controller)
					controller:Close("retry")
					RunCheck(true)
				end,
			},
		},
	})
end

RunCheck = function(force)
	local report = UpdateService:IsUpdateAvailable(force == true)
	if report then
		if report.available then
			ShowEngineUpdatePrompt(report)
		elseif report.status == "check_failed" then
			warn("Kinemium update check failed:", report.error or "Unknown error")
			ShowUpdateCheckFailedPrompt(report)
		end
	end
end

-- Defer the check until the first heartbeat: running it synchronously at
-- module load can create the prompt before the editor UI is ready (so it
-- never becomes visible) and blocks startup on the network fetch.
task.spawn(function()
	RunService.Heartbeat:Wait()
	RunCheck(false)
end)
