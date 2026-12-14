local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared
	local colors = UI.tokens.color
	local smoothTowards = ctx.tooltipSmoothTowards

	local function option(value, fallback)
		if value == nil then
			return fallback
		end
		return value
	end

	shared.promptStack = shared.promptStack or {}

	local function restackPrompts()
		for index = #shared.promptStack, 1, -1 do
			local prompt = shared.promptStack[index]
			if not prompt.screenGui or not UI.isAlive(prompt.screenGui) then
				table.remove(shared.promptStack, index)
			end
		end
		for index, prompt in ipairs(shared.promptStack) do
			if prompt.screenGui and UI.isAlive(prompt.screenGui) then
				prompt.screenGui.DisplayOrder = (prompt._displayOrderBase or 4000) + index * 10
			end
		end
		shared.activePrompt = shared.promptStack[#shared.promptStack] or nil
	end

	local function pushPrompt(prompt)
		for index, existing in ipairs(shared.promptStack) do
			if existing == prompt then
				table.remove(shared.promptStack, index)
				break
			end
		end
		table.insert(shared.promptStack, prompt)
		restackPrompts()
	end

	local function removePrompt(prompt)
		for index, existing in ipairs(shared.promptStack) do
			if existing == prompt then
				table.remove(shared.promptStack, index)
				break
			end
		end
		restackPrompts()
	end

	local function textLines(value, charsPerLine)
		local text = tostring(value or "")
		if text == "" then
			return 0
		end

		local lines = 0
		for line in (text .. "\n"):gmatch("(.-)\n") do
			local length = utf8.len(line) or #line
			lines += math.max(1, math.ceil(length / math.max(1, charsPerLine)))
		end
		return lines
	end

	local function scaledSize(size, factor)
		return UDim2.new(
			size.X.Scale * factor,
			math.floor(size.X.Offset * factor + 0.5),
			size.Y.Scale * factor,
			math.floor(size.Y.Offset * factor + 0.5)
		)
	end

	function UI.prompt(options)
		options = options or {}

		local variant = options.variant or "dialog"
		local isAlert = variant == "alert"
		local title = tostring(options.title or (isAlert and "" or "Prompt"))
		local description = tostring(options.description or "")
		local closeOnBackdrop = options.closeOnBackdrop == true and not isAlert

		if isAlert and title == "" then
			warn("AlertDialog requires a title")
		end
		local modal = options.modal ~= false
		local dim = options.dim ~= false
		local closable = options.closable == true
		local draggable = options.draggable ~= false
		local showHeader = options.showHeader ~= false
		local showFooter = options.showFooter ~= false
		local buttonLayout = options.buttonLayout or "stacked"
		local autoSize = options.size == nil and options.autoSize ~= false
		local padding = options.padding or 20
		local width = options.width or 376
		local radius = options.radius or UI.tokens.radius.md
		local position = options.position or UDim2.fromScale(0.5, 0.5)
		local anchorPoint = options.anchorPoint or Vector2.new(0.5, 0.5)
		local iconSize = options.iconSize or 46
		local titleSize = options.titleSize or UI.tokens.type.title
		local descriptionSize = options.descriptionSize or UI.tokens.type.body
		local buttonHeight = options.buttonHeight or 32
		local buttonGap = options.buttonGap or 7
		local buttonInset = options.footerPadding or 20
		local footerTop = options.footerTopPadding or 8
		local footerBottom = options.footerBottomPadding or 17
		local contentHeight = options.contentHeight or (options.build and 112 or 0)

		shared.promptSerial = (shared.promptSerial or 0) + 1
		local promptId = shared.promptSerial
		local baseZIndex = options.zIndex or (200000 + promptId * 20)

		local initialButtons = options.buttons
		if initialButtons == nil and showFooter then
			initialButtons = {
				{
					id = "ok",
					text = options.defaultButtonText or "OK",
					role = "primary",
				},
			}
		end

		local screenGui = UI.create("ScreenGui", {
			Name = options.screenGuiName or ("PromptGui" .. tostring(promptId)),
			RenderOnTop = options.renderOnTop ~= false,
			DisplayOrder = options.displayOrder or 4000,
		}, options.parent or game.CoreGui)

		local host = UI.create("Frame", {
			Name = options.name or ("Prompt" .. tostring(promptId)),
			Position = UDim2.fromOffset(0, 0),
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Active = false,
			InputSink = false,
			Selectable = false,
			ZIndex = baseZIndex,
		}, screenGui)

		local controller = {
			screenGui = screenGui,
			host = host,
			frame = nil,
			backdrop = nil,
			header = nil,
			contentArea = nil,
			content = nil,
			footer = nil,
			title = nil,
			description = nil,
			icon = nil,
			buttons = {},
			buttonConfigs = initialButtons or {},
			open = options.startVisible ~= false,
			_displayOrderBase = options.displayOrder or 4000,
			promptDestroyPending = false,
			busy = false,
			destroyed = false,
		}

		local needsBackdrop = modal or dim or closeOnBackdrop
			or (options.blur ~= nil and options.blur ~= false)
		local backdrop
		if needsBackdrop then
			backdrop = UI.create(closeOnBackdrop and "TextButton" or "Frame", {
				Name = "Backdrop",
				Text = closeOnBackdrop and "" or nil,
				AutoButtonColor = closeOnBackdrop and false or nil,
				Position = UDim2.fromOffset(0, 0),
				Size = UDim2.fromScale(1, 1),
				BackgroundColor3 = options.dimColor or colors.scrim or Color3.new(0, 0, 0),
				BackgroundTransparency = dim and option(options.dimTransparency, 0.70) or 1,
				BorderSizePixel = 0,
				Active = modal or closeOnBackdrop,
				Selectable = false,
				InputSink = modal,
				ZIndex = baseZIndex,
			}, host)
			controller.backdrop = backdrop

			if options.blur then
				UI.create("UIBackdrop", {
					Enabled = true,
					BlurRadius = options.blur,
					TintColor3 = options.blurTintColor,
					TintTransparency = options.blurTintTransparency,
				}, backdrop)
			end

			if closeOnBackdrop then
				backdrop.Activated:Connect(function()
					controller:Close("backdrop")
				end)
			end
		end

		local panelColor = options.color or colors.panel
		local panel = UI.frame(host, position, options.size or UDim2.fromOffset(width, 220), panelColor, radius)
		panel.Name = "PromptPanel"
		panel.AnchorPoint = anchorPoint
		panel.ClipsDescendants = options.clip == true
		panel.ZIndex = baseZIndex + 1
		panel.BackgroundTransparency = option(options.transparency, 0.06)
		controller.frame = panel

		if options.border ~= false then
			controller.border = UI.stroke(
				panel,
				options.borderColor or colors.border,
				options.borderThickness or 1,
				option(options.borderTransparency, 0.66)
			)
		end

		if options.shadow ~= false then
			controller.shadow = UI.create("UIShadow", {
				BlurRadius = UDim.new(0, options.shadowBlur or 32),
				Offset = UDim2.fromOffset(options.shadowOffsetX or 0, options.shadowOffsetY or 12),
				Spread = UDim2.fromOffset(options.shadowSpread or 0, options.shadowSpread or 0),
				Color3 = options.shadowColor or colors.shadow or Color3.new(0, 0, 0),
				Transparency = option(options.shadowTransparency, 0.65),
				Enabled = true,
			}, panel)
		end

		if options.glass ~= false then
			controller.panelBackdrop = UI.backdrop(panel, {
				BlurRadius = options.glassBlur,
				TintColor3 = options.glassColor,
				TintTransparency = options.glassTransparency,
			}, { transparency = options.transparency })
		end

		local header
		local titleLabel
		local descriptionLabel
		local closeButton
		local image
		local headerHeight = 0
		local footerHeight = 0
		local titleHeight = 0
		local descriptionHeight = 0
		local titleY = 0
		local descriptionY = 0
		local contentArea
		local content
		local footer
		local buttonGroup

		if showHeader then
			header = UI.create("TextButton", {
				Name = "Header",
				Text = "",
				AutoButtonColor = false,
				Position = UDim2.fromOffset(0, 0),
				Size = UDim2.new(1, 0, 0, 0),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				Active = draggable,
				InputSink = draggable,
				ZIndex = baseZIndex + 2,
			}, panel)
			controller.header = header

			if options.icon then
				image = UI.image(
					header,
					options.icon,
					UDim2.new(0.5, -iconSize / 2, 0, 0),
					UDim2.fromOffset(iconSize, iconSize)
				)
				image.Name = "Icon"
				controller.icon = image
			end

			titleLabel = UI.label(
				header,
				title,
				UDim2.fromOffset(padding, 0),
				UDim2.new(1, -padding * 2, 0, 24),
				titleSize,
				options.titleColor or colors.text
			)
			titleLabel.Name = "Title"
			titleLabel.TextXAlignment = Enum.TextXAlignment.Center
			titleLabel.TextYAlignment = Enum.TextYAlignment.Center
			titleLabel.TextWrapped = true
			controller.title = titleLabel

			descriptionLabel = UI.label(
				header,
				description,
				UDim2.fromOffset(padding, 0),
				UDim2.new(1, -padding * 2, 0, 0),
				descriptionSize,
				options.descriptionColor or colors.subtext
			)
			descriptionLabel.Name = "Description"
			descriptionLabel.TextXAlignment = Enum.TextXAlignment.Center
			descriptionLabel.TextYAlignment = Enum.TextYAlignment.Center
			descriptionLabel.TextWrapped = true
			controller.description = descriptionLabel

			-- UI.label applies the active UI.tokens.font family by default.
			-- Keep the legacy font options as explicit per-prompt overrides.
			if options.titleFont then
				pcall(function()
					titleLabel.Font = options.titleFont
				end)
			end
			if options.descriptionFont then
				pcall(function()
					descriptionLabel.Font = options.descriptionFont
				end)
			end

			if options.headerSeparator == true then
				controller.headerSeparator = UI.separator(
					header,
					UDim2.fromOffset(padding, 0),
					UDim2.new(1, -padding * 2, 0, 1),
					options.separatorColor or colors.border
				)
			end

			if closable then
				closeButton = UI.iconButton(
					header,
					options.closeIcon or "builtin://global-icons/x.svg",
					UDim2.new(1, -34, 0, 9),
					UDim2.fromOffset(24, 24),
					function()
						controller:Close("close")
					end,
					{
						color = panelColor,
						hoverColor = colors.hover,
						pressedColor = colors.pressed,
						iconSize = options.closeIconSize or 11,
						radius = options.closeRadius or UI.tokens.radius.sm,
						border = false,
						accessibleLabel = "Close",
					}
				)
				controller.closeButton = closeButton
			end
		end

		contentArea = UI.frame(panel, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 0), options.contentColor or panelColor)
		contentArea.Name = "ContentArea"
		contentArea.BackgroundTransparency = option(options.contentTransparency, 1)
		contentArea.ClipsDescendants = options.clipContent == true
		contentArea.ZIndex = baseZIndex + 2
		controller.contentArea = contentArea

		local contentProperties = {
			Name = "Content",
			Position = UDim2.fromOffset(padding, 0),
			Size = UDim2.new(1, -padding * 2, 1, 0),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ClipsDescendants = options.clipContent == true,
			ZIndex = baseZIndex + 3,
		}

		if options.scrollable == true then
			content = UI.scrollArea(contentArea, contentProperties.Position, contentProperties.Size, {
				name = "Content",
				canvasSize = options.canvasSize or UDim2.fromOffset(0, 0),
				canvasPosition = options.canvasPosition or Vector2.new(0, 0),
				scrollingEnabled = options.scrollingEnabled ~= false,
				scrollBarThickness = options.scrollBarThickness or 5,
				scrollBarColor = options.scrollBarColor or colors.subtext,
				scrollBarTransparency = option(options.scrollBarTransparency, 0.4),
				scrollBarAutoHide = options.scrollBarAutoHide ~= false,
				bgTransparency = 1,
				padding = false,
			})
			content.ClipsDescendants = options.clipContent == true
			content.ZIndex = baseZIndex + 3
		else
			content = UI.create("Frame", contentProperties, contentArea)
		end
		controller.content = content

		if showFooter then
			footer = UI.frame(panel, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 0), options.footerColor or panelColor)
			footer.Name = "Footer"
			footer.BackgroundTransparency = option(options.footerTransparency, 1)
			footer.ZIndex = baseZIndex + 2
			controller.footer = footer

			if options.footerSeparator == true then
				controller.footerSeparator = UI.separator(
					footer,
					UDim2.fromOffset(buttonInset, 0),
					UDim2.new(1, -buttonInset * 2, 0, 1),
					options.separatorColor or colors.border
				)
			end

			buttonGroup = UI.frame(footer, UDim2.fromOffset(0, 0), UDim2.fromOffset(0, 0), panelColor)
			buttonGroup.Name = "Buttons"
			buttonGroup.BackgroundTransparency = 1
			buttonGroup.ZIndex = baseZIndex + 3
			controller.buttonGroup = buttonGroup
		end

		local animatePrompt = options.animate ~= false
		local promptSpeed = options.animationSpeed or 19
		local promptCloseSpeed = options.closeSpeed or 24
		local promptProgress = 0
		local promptTarget = 0
		local promptTask
		local promptBaseSize
		local promptVisualActive = false
		local promptBackdropTransparency = backdrop and backdrop.BackgroundTransparency or 1
		local promptBorderTransparency = controller.border and controller.border.Transparency or nil
		local promptShadowTransparency = controller.shadow and controller.shadow.Transparency or nil

		local function updateLayout()
			local availableWidth = width
			if options.size and options.size.X.Offset > 0 then
				availableWidth = options.size.X.Offset
			elseif promptBaseSize and promptBaseSize.X.Offset > 0 then
				availableWidth = promptBaseSize.X.Offset
			end

			if showHeader then
				local charsInTitle = math.max(14, math.floor((availableWidth - padding * 2) / 8.0))
				local charsInDescription = math.max(16, math.floor((availableWidth - padding * 2) / 6.7))
				titleHeight = math.max(23, textLines(title, charsInTitle) * 21)
				descriptionHeight = description ~= "" and math.max(18, textLines(description, charsInDescription) * 17)
					or 0

				local top = options.headerTopPadding or 22
				if image then
					image.Position = UDim2.new(0.5, -iconSize / 2, 0, top)
					top += iconSize + (options.iconGap or 12)
				end

				titleY = top
				descriptionY = titleY + titleHeight + (descriptionHeight > 0 and 8 or 0)
				headerHeight =
					option(options.headerHeight, descriptionY + descriptionHeight + (options.headerBottomPadding or 11))

				header.Size = UDim2.new(1, 0, 0, headerHeight)
				if controller.headerSeparator then
					controller.headerSeparator.Position = UDim2.fromOffset(padding, headerHeight - 1)
				end
				titleLabel.Position = UDim2.fromOffset(padding, titleY)
				titleLabel.Size = UDim2.new(1, -padding * 2, 0, titleHeight)
				descriptionLabel.Position = UDim2.fromOffset(padding, descriptionY)
				descriptionLabel.Size = UDim2.new(1, -padding * 2, 0, descriptionHeight)
			else
				headerHeight = 0
			end

			if showFooter then
				if buttonLayout == "horizontal" then
					footerHeight =
						option(options.footerHeight, #controller.buttonConfigs > 0 and buttonHeight + 24 or 0)
				else
					local buttonsHeight = 0
					for index, config in ipairs(controller.buttonConfigs) do
						buttonsHeight += (config.height or buttonHeight)
						if index > 1 then
							buttonsHeight += buttonGap
						end
					end
					footerHeight = option(
						options.footerHeight,
						#controller.buttonConfigs > 0 and footerTop + buttonsHeight + footerBottom or 0
					)
				end
			else
				footerHeight = 0
			end

			if autoSize then
				local measuredHeight = headerHeight + contentHeight + footerHeight + (options.bottomPadding or 0)
				promptBaseSize = UDim2.fromOffset(width, math.max(110, measuredHeight))
			elseif not promptBaseSize then
				promptBaseSize = options.size or UDim2.fromOffset(width, 220)
			end

			contentArea.Position = UDim2.fromOffset(0, headerHeight)
			contentArea.Size = UDim2.new(1, 0, 1, -(headerHeight + footerHeight))
			content.Position = UDim2.fromOffset(padding, options.contentTopPadding or 0)
			content.Size =
				UDim2.new(1, -padding * 2, 1, -(options.contentTopPadding or 0) - (options.contentBottomPadding or 0))

			if footer then
				footer.Position = UDim2.new(0, 0, 1, -footerHeight)
				footer.Size = UDim2.new(1, 0, 0, footerHeight)
			end

			if not promptVisualActive then
				panel.Size = promptBaseSize
			end
		end

		local function applyPrompt(alpha)
			alpha = math.clamp(alpha, 0, 1)
			local eased = alpha * alpha * (3 - 2 * alpha)

			if promptBaseSize then
				if animatePrompt and promptVisualActive then
					panel.Size = scaledSize(promptBaseSize, 0.985 + 0.015 * eased)
				else
					panel.Size = promptBaseSize
				end
			end

			if backdrop then
				backdrop.BackgroundTransparency = 1 - (1 - promptBackdropTransparency) * eased
			end
			if controller.border and promptBorderTransparency ~= nil then
				controller.border.Transparency = 1 - (1 - promptBorderTransparency) * eased
			end
			if controller.shadow and promptShadowTransparency ~= nil then
				controller.shadow.Transparency = 1 - (1 - promptShadowTransparency) * eased
			end
		end

		local function stopAnimation()
			if promptTask then
				promptTask:Stop()
			end
		end

		local function finishClose()
			if promptBaseSize then
				panel.Size = promptBaseSize
			end
			promptVisualActive = false
			if controller.promptDestroyPending then
				controller.promptDestroyPending = false
				if not controller.destroyed then
					controller:Destroy()
				end
			end
		end

		promptTask = ctx.animations.newTask(function(dt)
			local speed = promptTarget <= 0 and promptCloseSpeed or promptSpeed
			if smoothTowards then
				promptProgress = smoothTowards(promptProgress, promptTarget, speed, dt)
			else
				promptProgress += (promptTarget - promptProgress) * (1 - math.exp(-speed * dt))
			end

			local finished = math.abs(promptProgress - promptTarget) < 0.002
			if finished then
				promptProgress = promptTarget
			end
			applyPrompt(promptProgress)

			if finished then
				stopAnimation()
				if promptTarget <= 0 then
					screenGui.Enabled = false
					finishClose()
				end
			end

			return not finished
		end)

		local function wakePrompt(target)
			promptTarget = target
			if not animatePrompt then
				stopAnimation()
				promptProgress = target
				applyPrompt(target)
				if target <= 0 then
					screenGui.Enabled = false
					finishClose()
				end
				return
			end

			promptTask:Wake()
		end

		local escapeConnection = UserInputService.InputBegan:Connect(function(input)
			if input.KeyCode ~= Enum.KeyCode.Escape or not controller.open or controller.destroyed then
				return
			end
			if shared.promptStack[#shared.promptStack] ~= controller then
				return
			end
			if isAlert and options.dismissible ~= true then
				return
			end
			controller:Close("escape")
		end)

		panel.Destroying:Connect(function()
			stopAnimation()
			if promptTask then
				promptTask:Destroy()
			end
			escapeConnection:Disconnect()
		end)

		local function buttonColors(config)
			local role = config.role or "secondary"
			if role == "primary" then
				return config.color or colors.accent,
					config.hoverColor or colors.selectionHover or colors.accent,
					config.pressedColor or colors.pressed or colors.accent,
					config.textColor or colors.primaryForeground or Color3.fromRGB(255, 255, 255),
					option(config.backgroundTransparency, 0)
			elseif role == "danger" or role == "destructive" then
				local destructiveColor = colors.destructive or colors.error
				return config.color or destructiveColor,
					config.hoverColor or destructiveColor:Lerp(Color3.new(1, 1, 1), 0.08),
					config.pressedColor or colors.pressed,
					config.textColor or colors.destructiveForeground or Color3.fromRGB(255, 255, 255),
					option(config.backgroundTransparency, 0)
			elseif role == "ghost" then
				return config.color or colors.panelRaised,
					config.hoverColor or colors.hover,
					config.pressedColor or colors.pressed,
					config.textColor or colors.subtext,
					option(config.backgroundTransparency, 1)
			end

			return config.color or colors.panelRaised,
				config.hoverColor or colors.hover,
				config.pressedColor or colors.pressed,
				config.textColor or colors.text,
				option(config.backgroundTransparency, 0.12)
		end

		local function buttonWidth(config)
			if config.width then
				return config.width
			end
			local caption = tostring(config.text or config.label or config.id or "Button")
			return math.max(options.buttonWidth or 84, #caption * (options.buttonCharacterWidth or 7) + 28)
		end

		local function renderButtons()
			if not buttonGroup then
				return
			end

			UI.clear(buttonGroup)
			controller.buttons = {}
			local configs = controller.buttonConfigs

			if buttonLayout == "horizontal" then
				local totalWidth = 0
				for index, config in ipairs(configs) do
					totalWidth += buttonWidth(config)
					if index > 1 then
						totalWidth += buttonGap
					end
				end

				local alignment = options.buttonAlignment or "right"
				if alignment == "left" then
					buttonGroup.AnchorPoint = Vector2.new(0, 0)
					buttonGroup.Position = UDim2.fromOffset(buttonInset, 0)
				elseif alignment == "center" then
					buttonGroup.AnchorPoint = Vector2.new(0.5, 0)
					buttonGroup.Position = UDim2.fromScale(0.5, 0)
				else
					buttonGroup.AnchorPoint = Vector2.new(1, 0)
					buttonGroup.Position = UDim2.new(1, -buttonInset, 0, 0)
				end
				buttonGroup.Size = UDim2.fromOffset(totalWidth, footerHeight)
			else
				buttonGroup.AnchorPoint = Vector2.new(0, 0)
				buttonGroup.Position = UDim2.fromOffset(buttonInset, 0)
				buttonGroup.Size = UDim2.new(1, -buttonInset * 2, 0, footerHeight)
			end

			local x = 0
			local y = footerTop
			for index, config in ipairs(configs) do
				local id = config.id or config.name or tostring(index)
				local caption = config.text or config.label or tostring(id)
				local height = config.height or buttonHeight
				local bg, hover, pressed, fg, alpha = buttonColors(config)
				local buttonPosition
				local buttonSize

				if buttonLayout == "horizontal" then
					local w = buttonWidth(config)
					buttonPosition = UDim2.fromOffset(x, math.floor((footerHeight - height) / 2))
					buttonSize = UDim2.fromOffset(w, height)
					x += w + buttonGap
				elseif config.width then
					buttonPosition = UDim2.new(0.5, -config.width / 2, 0, y)
					buttonSize = UDim2.fromOffset(config.width, height)
				else
					buttonPosition = UDim2.fromOffset(0, y)
					buttonSize = UDim2.new(1, 0, 0, height)
				end

				local button
				local label
				local record
				button, label, record = UI.button(buttonGroup, caption, buttonPosition, buttonSize, function()
					if not controller.open or controller.busy or (record and not record.enabled) then
						return
					end

					local callbackResult
					if config.callback then
						callbackResult = config.callback(controller, config, content)
					end

					local resultValue = id
					if config.value ~= nil then
						resultValue = config.value
					end
					if options.onResult then
						options.onResult(id, resultValue, config, controller, callbackResult)
					end
					if callbackResult ~= false and config.close ~= false then
						controller:Close(id, resultValue)
					end
				end, {
					color = bg,
					hoverColor = hover,
					pressedColor = pressed,
					textColor = fg,
					textSize = config.textSize or options.buttonTextSize or UI.tokens.type.body,
					radius = config.radius or options.buttonRadius or UI.tokens.radius.sm,
					border = option(config.border, option(options.buttonBorder, false)),
					borderColor = config.borderColor or options.buttonBorderColor or colors.border,
					borderTransparency = option(
						config.borderTransparency,
						option(options.buttonBorderTransparency, 0.7)
					),
					paddingX = config.paddingX or options.buttonPaddingX or UI.tokens.space.md,
					icon = config.icon,
					iconSize = config.iconSize or options.buttonIconSize or 14,
					enabled = config.enabled ~= false,
				})
				button.Name = tostring(id)
				button.BackgroundTransparency = alpha
				controller.buttons[id] = {
					id = id,
					button = button,
					label = label,
					record = record,
					config = config,
					color = bg,
					hoverColor = hover,
					textColor = fg,
					transparency = alpha,
					enabled = config.enabled ~= false,
				}
				if buttonLayout ~= "horizontal" then
					y += height + buttonGap
				end
			end
		end

		function controller:IsOpen()
			return self.open and not self.destroyed
		end

		local function focusFirstButton()
			local focusButton = nil
			for index, config in ipairs(controller.buttonConfigs or {}) do
				local entry = controller.buttons and controller.buttons[config.id or config.name or tostring(index)]
				if entry and entry.enabled then
					focusButton = entry.button
					break
				end
			end

			if focusButton then
				pcall(function()
					GuiService.SelectedObject = focusButton
				end)
			end
		end

		function controller:Open()
			if self.destroyed then
				return false
			end
			if self.open then
				return true
			end

			self.open = true
			pushPrompt(self)
			self.promptDestroyPending = false
			promptVisualActive = animatePrompt
			self.screenGui.Enabled = true
			wakePrompt(1)

			focusFirstButton()

			if options.onOpen then
				options.onOpen(self)
			end
			return true
		end

		function controller:Close(reason, result)
			if self.destroyed or not self.open then
				return false
			end
			if options.beforeClose and options.beforeClose(reason, result, self) == false then
				return false
			end

			self.open = false
			removePrompt(self)
			self.promptDestroyPending = options.destroyOnClose == true
			promptVisualActive = animatePrompt

			if options.onClose then
				options.onClose(reason, result, self)
			end
			wakePrompt(0)
			return true
		end

		function controller:Destroy()
			if self.destroyed then
				return
			end
			self.destroyed = true
			self.open = false
			removePrompt(self)
			self.promptDestroyPending = false
			stopAnimation()
			escapeConnection:Disconnect()
			UI.forgetButtons(self.screenGui)
			self.screenGui:Destroy()
		end

		function controller:SetTitle(value)
			title = tostring(value or "")
			if self.title then
				self.title.Text = title
				updateLayout()
				applyPrompt(promptProgress)
			end
		end

		function controller:SetDescription(value)
			description = tostring(value or "")
			if self.description then
				self.description.Text = description
				updateLayout()
				applyPrompt(promptProgress)
			end
		end

		function controller:SetSize(newSize)
			autoSize = false
			promptBaseSize = newSize
			updateLayout()
			applyPrompt(promptProgress)
		end

		function controller:SetPosition(newPosition)
			panel.Position = newPosition
		end

		function controller:SetModal(value)
			modal = value == true
			if backdrop then
				backdrop.Active = modal or closeOnBackdrop
				backdrop.InputSink = modal
			end
		end

		function controller:GetButton(id)
			return self.buttons[id]
		end

		function controller:SetButtonEnabled(id, enabled)
			local data = self.buttons[id]
			if not data then
				return false
			end

			enabled = enabled == true
			data.enabled = enabled
			data.record.enabled = enabled
			data.button.Active = enabled
			data.button.Selectable = enabled

			if enabled then
				data.record.color = data.color
				data.record.hoverColor = data.hoverColor
				data.button.BackgroundColor3 = data.color
				data.button.BackgroundTransparency = data.transparency
				data.label.TextColor3 = data.textColor
			else
				data.record.color = options.disabledButtonColor or colors.surface
				data.record.hoverColor = options.disabledButtonColor or colors.surface
				data.button.BackgroundColor3 = options.disabledButtonColor or colors.surface
				data.button.BackgroundTransparency = option(options.disabledButtonTransparency, 0.48)
				data.label.TextColor3 = options.disabledTextColor or colors.muted
			end
			return true
		end

		function controller:SetButtons(buttons)
			self.buttonConfigs = buttons or {}
			updateLayout()
			renderButtons()
			applyPrompt(promptProgress)
		end

		function controller:AddButton(config)
			table.insert(self.buttonConfigs, config)
			updateLayout()
			renderButtons()
			applyPrompt(promptProgress)
			return self.buttons[config.id or config.name or tostring(#self.buttonConfigs)]
		end

		function controller:SetBusy(value, targetButton, busyText)
			value = value == true
			if self.busy == value then
				return
			end
			self.busy = value

			if value then
				self._busyStates = {}
				for id, data in pairs(self.buttons) do
					self._busyStates[id] = data.enabled
					self:SetButtonEnabled(id, false)
				end
				if targetButton and self.buttons[targetButton] then
					local data = self.buttons[targetButton]
					data._normalText = data.label.Text
					if busyText then
						data.label.Text = busyText
					end
				end
			else
				for id, wasEnabled in pairs(self._busyStates or {}) do
					self:SetButtonEnabled(id, wasEnabled)
				end
				if targetButton and self.buttons[targetButton] then
					local data = self.buttons[targetButton]
					if data._normalText then
						data.label.Text = data._normalText
						data._normalText = nil
					end
				end
				self._busyStates = nil
			end
		end

		if header and draggable then
			local dragging = false
			local startX = 0
			local startY = 0
			local startPosition

			header.MouseButton1Down:Connect(function(x, y)
				dragging = true
				startX = x
				startY = y
				startPosition = panel.Position
				if options.onDragBegin then
					options.onDragBegin(controller)
				end
			end)

			header.MouseMoved:Connect(function(x, y)
				if not dragging or not startPosition then
					return
				end
				panel.Position = UDim2.new(
					startPosition.X.Scale,
					startPosition.X.Offset + x - startX,
					startPosition.Y.Scale,
					startPosition.Y.Offset + y - startY
				)
				if options.onDrag then
					options.onDrag(panel.Position, controller)
				end
			end)

			header.MouseButton1Up:Connect(function()
				if not dragging then
					return
				end
				dragging = false
				if options.onDragEnd then
					options.onDragEnd(panel.Position, controller)
				end
			end)
		end

		updateLayout()
		renderButtons()
		panel.Size = promptBaseSize

		if options.build then
			options.build(content, controller)
		end
		if options.onCreated then
			options.onCreated(controller, content)
		end

		if controller.open then
			promptVisualActive = animatePrompt
			pushPrompt(controller)
			screenGui.Enabled = true
			if animatePrompt then
				applyPrompt(0)
				wakePrompt(1)
			else
				promptProgress = 1
				applyPrompt(1)
			end

			focusFirstButton()
		else
			screenGui.Enabled = false
			applyPrompt(0)
		end

		if controller.open and options.onOpen then
			options.onOpen(controller)
		end

		return panel, content, controller
	end
end
