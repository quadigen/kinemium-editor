return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared
	local colors = UI.tokens.color
	local tooltipSmoothTowards = ctx.tooltipSmoothTowards

	function UI.toast(text, options)
		options = options or {}

		local colors = UI.tokens.color

		shared.toasts = shared.toasts or {}
		shared.toastSerial = (shared.toastSerial or 0) + 1

		local toastId = options.id
		if toastId == nil and options.title ~= nil and text ~= nil then
			toastId = tostring(text)
		end

		shared.toastsById = shared.toastsById or {}

		if toastId ~= nil then
			local existing = shared.toastsById[toastId]
			if existing and existing:IsOpen() then
				existing:SetTitle(options.title or tostring(text or "Notification"))
				if options.message ~= nil then
					existing:SetMessage(options.message)
				end
				if options.details ~= nil then
					existing:SetDetails(options.details)
				end
				if options.type then
					existing:SetType(options.type)
				end
				existing:SetDuration(options.duration or 9)
				return existing
			end
		end

		shared.toastMargin = shared.toastMargin or (options.margin or 20)
		shared.toastGap = shared.toastGap or (options.gap or 10)

		local margin = shared.toastMargin
		local gap = shared.toastGap

		if not shared.toastRoot then
			shared.toastRoot = UI.create("ScreenGui", {
				Name = "ToastOverlay",

				DisplayOrder = options.displayOrder or 4600,

				IgnoreGuiInset = true,
				RenderOnTop = true,
			}, options.parent or game.CoreGui)
		end

		local root = shared.toastRoot

		local kind = options.type or "info"

		local typeConfigs = {
			info = {
				color = colors.accent,
				icon = "builtin://global-icons/Info.svg",
			},

			success = {
				color = colors.success,
				icon = "builtin://global-icons/check.svg",
			},

			warning = {
				color = colors.warning,
				icon = "builtin://global-icons/Warning.svg",
			},

			error = {
				color = colors.error,
				icon = "builtin://global-icons/Error.svg",
			},
		}

		local typeConfig = typeConfigs[kind] or typeConfigs.info

		local accentColor = options.accentColor or typeConfig.color
		local iconCharacter = options.icon or typeConfig.icon
		local blur
		local controller = {}

		local title = options.title or tostring(text or "Notification")
		local messagePrefix = options.message or ""

		local details = tostring(options.details or "")

		local hasDetails = details ~= "" or options.buildDetails ~= nil

		local width = options.width or 372

		local headerHeight = options.headerHeight or 32
		local summaryHeight = options.summaryHeight or 36
		local collapsedHeight =
			options.height or (headerHeight + summaryHeight + (options.action and 32 or 0))

		local expandedHeight = options.expandedHeight or (collapsedHeight + 120)

		expandedHeight = math.max(expandedHeight, collapsedHeight + 50)

		local duration = options.duration

		if duration == nil then
			duration = 9
		end

		local fadeSpeed = options.fadeSpeed or 22
		local closeSpeed = options.closeSpeed or 34
		local moveSpeed = options.moveSpeed or 22
		local slideDistance = options.slideDistance or 18

		local backgroundTransparency = options.backgroundTransparency or 0.8
		local borderTransparency = options.borderTransparency or 0.25

		local zIndex = options.zIndex or (150000 + shared.toastSerial * 10)

		local frame = UI.create("Frame", {
			Name = "Toast" .. tostring(shared.toastSerial),
			ClipsDescendants = true,

			AnchorPoint = Vector2.new(0.5, 0),

			Position = UDim2.new(0.5, 0, 0, margin - slideDistance),

			Size = UDim2.fromOffset(width, collapsedHeight),

			BackgroundColor3 = options.backgroundColor or colors.panelRaised:Lerp(accentColor, 0.08),
			BackgroundTransparency = 1,

			BorderSizePixel = 0,

			Active = false,
			InputSink = false,

			ZIndex = zIndex,
		}, root)

		-- Soften the rectangular notification into the reference's squircle shape.
		UI.create("UISquircle", {
			Radius = UDim.new(0, options.radius or UI.tokens.radius.md * 3),
			Exponent = options.squircleExponent or 4,
		}, frame)

		local shadow = nil

		if options.shadow ~= false then
			shadow = UI.create("UIShadow", {
				BlurRadius = UDim.new(0, options.shadowBlur or 18),

				Offset = UDim2.fromOffset(0, options.shadowOffset or 6),

				Spread = UDim2.fromOffset(0, 0),

				Color3 = options.shadowColor or colors.shadow or Color3.new(0, 0, 0),

				Transparency = 1,

				Enabled = true,
			}, frame)
		end

		if options.blur ~= false then
			blur = UI.backdrop(frame, {
				BlurRadius = options.blurRadius,
				TintColor3 = options.backdropTintColor,
				TintTransparency = options.backdropTintTransparency,
			}, { manageTransparency = false })
		end

		local statusIcon = UI.image(
			frame,
			iconCharacter,
			UDim2.fromOffset(16, math.floor((collapsedHeight - 18) / 2)),
			UDim2.fromOffset(18, 18)
		)
		statusIcon.Name = "StatusIcon"
		statusIcon.ImageColor3 = accentColor
		statusIcon.ImageTransparency = 1
		statusIcon.ZIndex = zIndex + 3

		local titleLabel = UI.label(
			frame,
			title,
			UDim2.fromOffset(44, 8),
			UDim2.new(1, -114, 0, 22),
			options.titleSize or UI.tokens.type.body,
			options.titleColor or colors.text
		)

		titleLabel.Name = "Title"

		titleLabel.TextXAlignment = Enum.TextXAlignment.Left
		titleLabel.TextTransparency = 1

		titleLabel.ZIndex = zIndex + 2

		local summaryButton = UI.create("TextButton", {
			Name = "Summary",

			Text = "",

			Position = UDim2.fromOffset(0, headerHeight),

			Size = UDim2.new(1, 0, 0, summaryHeight),

			BackgroundTransparency = 1,

			BorderSizePixel = 0,

			Active = true,
			Selectable = true,
			InputSink = true,
			AutoButtonColor = false,

			ZIndex = zIndex + 2,
		}, frame)

		if UI.setAccessibleName then
			UI.setAccessibleName(summaryButton, title .. " " .. messagePrefix)
		end
		if UI.registerFocusable then
			UI.registerFocusable(summaryButton)
		end

		local summaryLabel = UI.create("TextLabel", {
			Name = "Message",

			Text = "",

			Position = UDim2.fromOffset(44, -1),

			Size = UDim2.new(1, -108, 1, 0),

			BackgroundTransparency = 1,

			BorderSizePixel = 0,

			TextSize = options.textSize or UI.tokens.type.body,

			TextColor3 = options.textColor or colors.subtext,

			TextTransparency = 1,

			TextWrapped = true,

			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,

			ZIndex = zIndex + 3,
		}, summaryButton)

		local detailsFrame = UI.create("Frame", {
			Name = "Details",

			Position = UDim2.fromOffset(0, collapsedHeight),

			Size = UDim2.new(1, 0, 0, expandedHeight - collapsedHeight),

			BackgroundTransparency = 1,

			BorderSizePixel = 0,

			Visible = false,

			ZIndex = zIndex + 2,
		}, frame)

		local detailsTitle = nil

		if options.detailsTitle then
			detailsTitle = UI.label(
				detailsFrame,
				options.detailsTitle,
				UDim2.fromOffset(20, 12),
				UDim2.new(1, -40, 0, 20),
				options.detailsTitleSize or UI.tokens.type.small,
				options.detailsTitleColor or colors.text
			)

			detailsTitle.TextXAlignment = Enum.TextXAlignment.Left

			detailsTitle.TextTransparency = 1

			detailsTitle.ZIndex = zIndex + 3
		end

		local detailsY = options.detailsTitle and 38 or 12

		local detailsLabel = UI.create("TextLabel", {
			Name = "DetailsText",

			Text = details,

			Position = UDim2.fromOffset(20, detailsY),

			Size = UDim2.new(1, -40, 1, -(detailsY + 12)),

			BackgroundTransparency = 1,

			BorderSizePixel = 0,

			TextSize = options.detailsTextSize or UI.tokens.type.small,

			TextColor3 = options.detailsTextColor or colors.subtext,

			TextTransparency = 1,

			TextWrapped = true,

			TextXAlignment = Enum.TextXAlignment.Left,

			ZIndex = zIndex + 3,
		}, detailsFrame)

		local expandIconImage = options.expandIcon or "builtin://global-icons/chevron-down.svg"
		local collapseIconImage = options.collapseIcon or "builtin://global-icons/chevron-up.svg"

		local expandButton, _, expandIcon = UI.iconButton(
			frame,
			expandIconImage,
			UDim2.new(1, -60, 0, math.floor((collapsedHeight - 22) / 2)),
			UDim2.fromOffset(22, 22),
			function() end,
			{
				color = colors.panelRaised,
				bgTransparency = 1,
				hoverColor = colors.hover,
				pressedColor = colors.pressed,
				iconSize = options.closeIconSize or 12,
				border = false,
			}
		)

		local closeButton, _, closeIcon = UI.iconButton(
			frame,
			options.closeIcon or "builtin://global-icons/x.svg",
			UDim2.new(1, -34, 0, math.floor((collapsedHeight - 22) / 2)),
			UDim2.fromOffset(22, 22),
			function() end,
			{
				color = colors.panelRaised,
				bgTransparency = 1,
				hoverColor = colors.hover,
				pressedColor = colors.pressed,
				iconSize = options.closeIconSize or 12,
				border = false,
			}
		)

		if options.action then
			local actionButton, actionLabel = UI.button(
				frame,
				tostring(options.action.label or "Action"),
				UDim2.new(1, -100, 0, collapsedHeight - 30),
				UDim2.fromOffset(88, 24),
				function()
					local keepOpen = false
					if options.action.onClick then
						keepOpen = options.action.onClick(controller) == false
					end
					if not keepOpen then
						controller:Close("action")
					end
				end,
				{ variant = "secondary", size = "sm", accessibleLabel = tostring(options.action.label or "Action") }
			)
			actionButton.ZIndex = zIndex + 3
			actionLabel.ZIndex = zIndex + 3
		end

		expandButton.Visible = hasDetails
		expandButton.Active = hasDetails
		expandButton.InputSink = hasDetails

		-- The close timer remains functional, but no progress bar is rendered.
		local function applyKindStyle()
			local currentColors = UI.tokens.color
			local colorKey = ({ info = "accent", success = "success", warning = "warning", error = "error" })[kind]
				or "accent"
			accentColor = options.accentColor or currentColors[colorKey]
			statusIcon.Image = options.icon or (typeConfigs[kind] or typeConfigs.info).icon
			statusIcon.ImageColor3 = accentColor
			frame.BackgroundColor3 = options.backgroundColor or currentColors.panelRaised:Lerp(accentColor, 0.08)
			titleLabel.TextColor3 = options.titleColor or currentColors.text
			summaryLabel.TextColor3 = options.textColor or currentColors.subtext
		end

		local themeListener = UI.onThemeChanged(applyKindStyle)
		applyKindStyle()

		local state = {
			alpha = 0,

			y = margin - slideDistance,
			targetY = margin,

			timerStopped = false,

			expanded = false,

			closing = false,
			destroyed = false,

			reason = nil,
		}

		local animTask
		local timeoutToken = 0
		local wakeAnimation
		local applyVisualState

		local record = {
			frame = frame,
			state = state,
			controller = controller,
			wakeAnimation = function()
				if wakeAnimation then
					wakeAnimation()
				end
			end,
		}

		table.insert(shared.toasts, 1, record)

		local function unregisterToastId()
			if toastId ~= nil and shared.toastsById[toastId] == controller then
				shared.toastsById[toastId] = nil
			end
		end

		if toastId ~= nil then
			shared.toastsById[toastId] = controller
		end

		local function reflowToasts()
			local y = margin

			for _, toast in ipairs(shared.toasts) do
				if not toast.state.destroyed then
					toast.state.targetY = y
					if toast.wakeAnimation then
						toast.wakeAnimation()
					end

					y += toast.frame.Size.Y.Offset + gap
				end
			end
		end

		local function removeToast()
			for index, toast in ipairs(shared.toasts) do
				if toast == record then
					table.remove(shared.toasts, index)

					break
				end
			end

			reflowToasts()
		end

		local function updateSummary()
			-- Static supporting text: no visible timer or clutter under the title.
			summaryLabel.Text = messagePrefix
			titleLabel.Position =
				UDim2.fromOffset(44, messagePrefix == "" and math.floor((collapsedHeight - 22) / 2) or 8)
		end

		local function scheduleTimeout()
			timeoutToken += 1
			local token = timeoutToken

			if duration <= 0 or state.timerStopped or state.destroyed or state.closing then
				return
			end

			task.delay(duration, function()
				if token ~= timeoutToken or state.destroyed or state.closing or state.timerStopped then
					return
				end
				controller:Close("timeout")
			end)
		end

		local function setExpanded(expanded)
			if not hasDetails then
				return false
			end

			expanded = expanded == true

			if state.expanded == expanded then
				return true
			end

			state.expanded = expanded

			if expanded then
				frame.Size = UDim2.fromOffset(width, expandedHeight)

				detailsFrame.Visible = true

				expandIcon.Image = collapseIconImage

				if options.stopOnExpand ~= false and duration > 0 then
					state.timerStopped = true
					timeoutToken += 1
				end
			else
				frame.Size = UDim2.fromOffset(width, collapsedHeight)

				detailsFrame.Visible = false

				expandIcon.Image = expandIconImage
			end

			updateSummary()
			reflowToasts()
			if applyVisualState then
				applyVisualState()
			end

			if options.onExpand then
				options.onExpand(expanded, controller)
			end

			return true
		end

		controller.frame = frame
		controller.detailsFrame = detailsFrame
		controller.summary = summaryLabel
		controller.details = detailsLabel

		function controller:IsOpen()
			return not state.destroyed and not state.closing
		end

		function controller:IsExpanded()
			return state.expanded
		end

		function controller:Expand()
			return setExpanded(true)
		end

		function controller:Collapse()
			return setExpanded(false)
		end

		function controller:Toggle()
			return setExpanded(not state.expanded)
		end

		function controller:StopTimer()
			if state.timerStopped then
				return
			end

			state.timerStopped = true
			timeoutToken += 1

			updateSummary()

			if options.onStop then
				options.onStop(controller)
			end
		end

		function controller:SetTitle(newTitle)
			title = tostring(newTitle or "")

			titleLabel.Text = title
		end

		function controller:SetMessage(newMessage)
			messagePrefix = tostring(newMessage or "")

			updateSummary()
		end

		function controller:SetDetails(newDetails)
			details = tostring(newDetails or "")

			detailsLabel.Text = details

			hasDetails = details ~= "" or options.buildDetails ~= nil

			expandButton.Visible = hasDetails
			expandButton.Active = hasDetails
			expandButton.InputSink = hasDetails

			if not hasDetails and state.expanded then
				setExpanded(false)
			end
		end

		function controller:SetDuration(seconds)
			duration = math.max(tonumber(seconds) or 0, 0)

			state.timerStopped = false
			scheduleTimeout()

			updateSummary()
		end

		function controller:SetType(newType)
			local config = typeConfigs[newType]

			if not config then
				return false
			end

			kind = newType
			typeConfig = config

			applyKindStyle()

			return true
		end

		function controller:Close(reason)
			if state.destroyed or state.closing then
				return false
			end

			state.closing = true
			timeoutToken += 1

			state.reason = reason or "closed"
			if wakeAnimation then
				wakeAnimation()
			end

			return true
		end

		function controller:Destroy()
			if state.destroyed then
				return
			end

			state.destroyed = true
			timeoutToken += 1

			if animTask then
				animTask:Destroy()
			end

			removeToast()
			unregisterToastId()
			if themeListener then
				themeListener.Disconnect()
				themeListener = nil
			end

			UI.forgetButtons(frame)

			frame:Destroy()
		end

		summaryButton.Activated:Connect(function()
			controller:StopTimer()
		end)

		expandButton.Activated:Connect(function()
			controller:Toggle()
		end)

		closeButton.Activated:Connect(function()
			controller:Close("close")
		end)
		UI.tooltip(closeButton, "Dismiss notification", { placement = "below" })
		UI.tooltip(expandButton, "Show notification details", { placement = "below" })

		if options.buildDetails then
			options.buildDetails(detailsFrame, controller)
		end

		local function finishClose()
			if state.destroyed then
				return
			end

			state.destroyed = true
			timeoutToken += 1
			if animTask then
				animTask:Destroy()
			end

			removeToast()
			unregisterToastId()
			if themeListener then
				themeListener.Disconnect()
				themeListener = nil
			end

			UI.forgetButtons(frame)
			frame:Destroy()

			if options.onClose then
				options.onClose(state.reason, controller)
			end
		end

		applyVisualState = function()
			local slide = (1 - state.alpha) * -slideDistance
			frame.Position = UDim2.new(0.5, 0, 0, state.y + slide)
			frame.BackgroundTransparency = 1 - state.alpha * (1 - backgroundTransparency)
			titleLabel.TextTransparency = 1 - state.alpha
			summaryLabel.TextTransparency = 1 - state.alpha
			statusIcon.ImageTransparency = 1 - state.alpha

			if state.expanded then
				detailsLabel.TextTransparency = 1 - state.alpha
				if detailsTitle then
					detailsTitle.TextTransparency = 1 - state.alpha
				end
			end

			if shadow then
				local wantedShadowTransparency = options.shadowTransparency or 0.5
				shadow.Transparency = 1 - state.alpha * (1 - wantedShadowTransparency)
			end
		end

		local function stepAnimation(dt)
			if state.destroyed then
				return false
			end

			local targetAlpha = state.closing and 0 or 1
			local speed = state.closing and closeSpeed or fadeSpeed
			state.alpha = tooltipSmoothTowards(state.alpha, targetAlpha, speed, dt)
			state.y = tooltipSmoothTowards(state.y, state.targetY, moveSpeed, dt)

			if math.abs(state.alpha - targetAlpha) < 0.005 then
				state.alpha = targetAlpha
			end
			if math.abs(state.y - state.targetY) < 0.1 then
				state.y = state.targetY
			end

			applyVisualState()

			if state.closing and state.alpha <= 0.001 then
				finishClose()
				return false
			end

			if state.alpha == targetAlpha and state.y == state.targetY then
				return false
			end

			return true
		end

		animTask = ctx.animations.newTask(stepAnimation)

		wakeAnimation = function()
			if state.destroyed then
				return
			end

			if UI.shared and UI.shared().reduceMotion then
				state.alpha = state.closing and 0 or 1
				state.y = state.targetY
				applyVisualState()
				if state.closing then
					finishClose()
				end
				return
			end

			animTask:Wake()
		end

		updateSummary()
		reflowToasts()
		scheduleTimeout()
		wakeAnimation()

		frame.Destroying:Connect(function()
			if state.destroyed then
				return
			end

			state.destroyed = true
			timeoutToken += 1
			if animTask then
				animTask:Destroy()
			end
			removeToast()
			unregisterToastId()
			if themeListener then
				themeListener.Disconnect()
				themeListener = nil
			end
			UI.forgetButtons(frame)
		end)

		return controller
	end

	local function typedToast(kind)
		return function(text, options)
			local opts = {}
			for key, value in pairs(options or {}) do
				opts[key] = value
			end
			opts.type = kind
			return UI.toast(text, opts)
		end
	end

	UI.toastSuccess = typedToast("success")
	UI.toastError = typedToast("error")
	UI.toastWarning = typedToast("warning")
	UI.toastInfo = typedToast("info")
end
