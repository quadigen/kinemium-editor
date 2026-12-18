local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Preferences = require("@internal/preferences")
local Editor = game:GetService("Studio")
local ThemeService = game:GetService("StudioThemeService")
local HttpService = game:GetService("HttpService")

return function(ctx)
	local UI = ctx.UI
	local shared = ctx.shared
	local layouts = setmetatable({}, { __mode = "k" })
	local dockResizeState = {}

	function UI.restoreDockResizeState(enabled)
		table.clear(dockResizeState)
		if not enabled then
			return
		end

		local encoded = Editor:GetSetting("dockResizeState", "")
		local ok, saved = pcall(function()
			return HttpService:JSONDecode(encoded)
		end)
		if ok and type(saved) == "table" then
			dockResizeState = saved
			ThemeService:SetDockResizeState(saved)
		end
	end

	function UI.restoreDockWindowWeight(name)
		local key = "window." .. name
		local value = dockResizeState[key]
		if value ~= nil then
			ThemeService:SetDockResizeState({ [key] = value })
		end
	end

	local function saveDockResizeState()
		for key, value in pairs(ThemeService:GetDockResizeState()) do
			dockResizeState[key] = value
		end
		Editor:SetSetting("dockResizeState", HttpService:JSONEncode(dockResizeState))
	end

	local function dockName(panel)
		return panel.Name == "Console" and "Output" or panel.Name
	end

	local function dockCoordinates(panel)
		local theme = ThemeService.SelectedTheme
		local name = dockName(panel)
		return theme[name .. "Coordinates"] or (theme.DockedWindows and theme.DockedWindows[name])
	end

	local function encode(position, size)
		return string.format(
			"%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g",
			position.X.Scale,
			position.X.Offset,
			position.Y.Scale,
			position.Y.Offset,
			size.X.Scale,
			size.X.Offset,
			size.Y.Scale,
			size.Y.Offset
		)
	end

	local function decode(value)
		if type(value) ~= "string" then
			return nil
		end
		local numbers = {}
		for field in string.gmatch(value, "[^,]+") do
			local number = tonumber(field)
			if not number or number ~= number or math.abs(number) > 1000000 then
				return nil
			end
			table.insert(numbers, number)
		end
		if #numbers ~= 8 then
			return nil
		end
		return {
			position = UDim2.new(numbers[1], numbers[2], numbers[3], numbers[4]),
			size = UDim2.new(numbers[5], numbers[6], numbers[7], numbers[8]),
		}
	end

	local function settingKey(state, mode)
		return "windowLayout." .. state.key .. "." .. mode
	end

	local function savedLayout(state, mode)
		if state.saved[mode] == nil then
			local saved = Editor:GetSetting("restoreLayout", true)
					and decode(Editor:GetSetting(settingKey(state, mode), ""))
				or nil
			state.saved[mode] = saved or false
		end
		return state.saved[mode]
	end

	local upperPanes = { ExplorerCoordinates = true, ViewportCoordinates = true, CodeEditorCoordinates = true }
	UI.upperPaneInset = 0

	function UI.paneCoordinates(name)
		local coordinates = ThemeService.SelectedTheme[name]
		local inset = upperPanes[name] and UI.upperPaneInset or 0
		if coordinates == nil or inset == 0 then
			return coordinates
		end
		return {
			Position = coordinates.Position + UDim2.fromOffset(0, inset),
			Size = coordinates.Size - UDim2.fromOffset(0, inset),
		}
	end

	function UI.keepBelowRibbon(panel)
		local function fit()
			if not panel.Visible or panel:GetAttribute("Dragging") then
				return
			end
			local root = UI.root()
			local coordinates = UI.paneCoordinates("ViewportCoordinates")
			if root == nil or coordinates == nil then
				return
			end
			local rootSize = root.AbsoluteSize
			if rootSize.Y <= 0 then
				return
			end
			local top = coordinates.Position.Y.Scale * rootSize.Y + coordinates.Position.Y.Offset
			local panelTop = panel.AbsolutePosition.Y - root.AbsolutePosition.Y
			if panelTop >= top - 0.5 then
				return
			end
			local available = rootSize.Y - top - 8
			if panel.AbsoluteSize.Y > available and available > 64 then
				panel.Size = UDim2.new(panel.Size.X.Scale, panel.Size.X.Offset, 0, available)
				return
			end
			panel.Position = panel.Position + UDim2.fromOffset(0, math.ceil(top - panelTop))
		end
		local connection = RunService.Heartbeat:Connect(fit)
		panel.Destroying:Connect(function()
			connection:Disconnect()
		end)
	end

	function UI.applyWindowLayout(panel, position, size, mode)
		if not UI.isAlive(panel) then
			return
		end

		local state = layouts[panel]
		if state then
			mode = mode or "docked"
			state.mode = mode
			state.basePosition = position
			state.baseSize = size
			if panel:GetAttribute("Dragging") == true then
				return
			end
		end
		if panel.Position ~= position then
			panel.Position = position
		end
		if panel.Size ~= size then
			panel.Size = size
		end
	end

	function UI.restoreFloatingWindow(panel, fallbackSize)
		local state = layouts[panel]
		if state then
			state.mode = "floating"
			state.basePosition = nil
			state.baseSize = nil
			local saved = savedLayout(state, "floating")
			if saved then
				panel.Size = saved.size
				return
			end
		end
		if fallbackSize then
			panel.Size = fallbackSize
		end
	end

	function UI.applyWindowBackground(label, source, transparency, scaleType, color)
		local theme = UI.tokens.window
		source = source or theme.backgroundImage
		transparency = transparency or theme.backgroundImageTransparency
		scaleType = scaleType or theme.backgroundImageScaleType
		if type(scaleType) == "string" then
			scaleType = Enum.ScaleType[scaleType]
		end

		local visible = type(source) == "string" and source ~= "" and transparency < 1
		label.Image = visible and source or ""
		label.ImageTransparency = transparency
		label.ImageColor3 = color or Color3.new(1, 1, 1)
		label.ScaleType = scaleType or Enum.ScaleType.Crop
		label.Visible = visible
		return visible
	end

	local function cascadeRect(position, size, options)
		if not position or not size or options.cascade == false or options.managedLayout then
			return nil
		end

		if position.X.Scale ~= 0 or position.Y.Scale ~= 0 or size.X.Scale ~= 0 or size.Y.Scale ~= 0 then
			return nil
		end

		shared.floatingCascadeRects = shared.floatingCascadeRects or {}
		local alive = {}
		for _, entry in ipairs(shared.floatingCascadeRects) do
			if UI.isAlive(entry.panel) then
				table.insert(alive, entry)
			end
		end
		shared.floatingCascadeRects = alive

		local steps = math.min(#alive, 10)

		return {
			x = position.X.Offset + steps * 36,
			y = position.Y.Offset + steps * 36,
			w = size.X.Offset,
			h = size.Y.Offset,
		}
	end

	local WINDOW_VARIANTS = {
		tabbed = { headerHeight = 30, tabTop = 4 },
		docktab = { headerHeight = 24, tabTop = 0 },
		flatbar = { headerHeight = 28, tabTop = 2 },
	}

	local function windowVariantSpec(variant)
		return WINDOW_VARIANTS[variant] or WINDOW_VARIANTS.tabbed
	end

	function UI.window(name, position, size, title, options)
		options = options or {}

		local colors = UI.tokens.color

		local function currentWindowVariant()
			return options.layoutVariant or UI.variant("window")
		end

		local function variantRadius()
			if options.radius ~= nil then
				return options.radius
			end

			local radiusMode = UI.tokens.layout.windowRadius or "auto"
			if radiusMode == "square" then
				return 0
			end
			if radiusMode == "rounded" then
				return UI.tokens.radius.md
			end

			local variant = currentWindowVariant()
			if variant == "docktab" then
				return 0
			end
			if variant == "flatbar" then
				return UI.tokens.radius.sm
			end

			return UI.tokens.radius.md
		end

		local radius = variantRadius()
		local draggable = options.draggable ~= false
		local gripSize = 10
		local gripOffset = 6

		local function effectiveWindowSettings()
			local variant = currentWindowVariant()
			local spec = windowVariantSpec(variant)
			local layout = UI.tokens.layout

			local drag = layout.windowDrag or "auto"
			if drag == "auto" then
				drag = variant == "tabbed" and "grip" or "header"
			end

			local controls = layout.windowControls or "auto"
			if controls == "auto" then
				controls = "right"
			end

			local borderMode = layout.windowBorder or "auto"
			if borderMode == "auto" then
				borderMode = "full"
			end

			local shadow = layout.windowShadow or "auto"
			if shadow == "auto" then
				shadow = "off"
			end

			local align = layout.titleAlign or "auto"
			if align == "auto" then
				align = variant == "tabbed" and "center" or "left"
			end

			local headerScale = layout.headerHeight or "auto"
			local headerHeightEff = spec.headerHeight
			if headerScale == "compact" then
				headerHeightEff = math.max(20, spec.headerHeight - 8)
			elseif headerScale == "spacious" then
				headerHeightEff = spec.headerHeight + 8
			end

			return {
				variant = variant,
				spec = spec,
				drag = drag,
				gripVisible = draggable and (drag == "grip" or drag == "both"),
				gripX = controls == "left" and 32 or gripOffset,
				controls = controls,
				border = borderMode,
				shadow = shadow,
				align = align,
				headerHeight = headerHeightEff,
			}
		end

		local function titleXFor(settings)
			if settings.variant == "docktab" then
				return settings.controls == "left" and 34 or 6
			end
			if settings.variant == "flatbar" then
				return settings.controls == "left" and 36 or 10
			end
			if settings.gripVisible then
				return settings.gripX + gripSize + 4
			end
			if settings.controls == "left" then
				return 32
			end

			return 10
		end

		local titleX = titleXFor(effectiveWindowSettings())

		local tabs = options.tabs or {}
		local hasTabs = #tabs > 0

		local initialVariant = windowVariantSpec(currentWindowVariant())
		local headerHeight = options.headerHeight or effectiveWindowSettings().headerHeight
		local tabTop = options.tabTop or initialVariant.tabTop
		local tabPaddingX = options.tabPaddingX or 12
		local tabRadius = options.tabRadius or UI.tokens.radius.sm

		local function variantHeaderColor()
			if options.headerColor ~= nil then
				return options.headerColor
			end

			return currentWindowVariant() == "flatbar" and colors.panel or colors.panelRaised
		end

		local headerColor = variantHeaderColor()
		local contentColor = options.contentColor or colors.panel

		local filletRadius = options.tabFilletRadius or 8

		local cascade = cascadeRect(position, size, options)
		local effectivePosition = cascade and UDim2.fromOffset(cascade.x, cascade.y) or position

		local function radiusRole()
			if options.radius ~= nil then
				return nil
			end

			local radiusMode = UI.tokens.layout.windowRadius or "auto"
			if radiusMode == "square" then
				return nil
			end
			if radiusMode == "rounded" then
				return "md"
			end

			local variant = currentWindowVariant()
			if variant == "flatbar" then
				return "sm"
			end
			if variant == "docktab" then
				return nil
			end

			return "md"
		end

		local panel = UI.frame(
			options.parent or UI.root(),
			effectivePosition,
			size,
			colors.panel,
			radius,
			radiusRole()
		)

		panel.Name = name
		panel:SetAttribute("Dockable", draggable and options.dockable ~= false)
		panel.ClipsDescendants = true

		shared.windows[string.lower(name)] = panel
		UI.bringWindowToFront(panel)

		if cascade then
			table.insert(
				shared.floatingCascadeRects,
				{ panel = panel, x = cascade.x, y = cascade.y, w = cascade.w, h = cascade.h }
			)
		end

		local windowKey = string.lower(name)
		local controls = {}

		if options.resizable ~= false then
			local state = {
				key = windowKey,
				mode = "floating",
				saved = {},
				resizing = false,
			}
			layouts[panel] = state

			if not options.managedLayout then
				UI.restoreFloatingWindow(panel)
			end

			local detector = UI.create("UIScaleDetector", {
				EdgeThickness = options.resizeEdgeThickness or 6,
				MinSize = options.minSize or Vector2.new(160, headerHeight + 64),
				MaxSize = options.maxSize or Vector2.new(0, 0),
			}, panel)
			controls.resizeDetector = detector

			detector.ScaleStart:Connect(function(pointer)
				state.resizing = true
				state.startPosition = panel.Position
				state.startSize = panel.Size
				state.dockChanged = false
				state.startDockResizeState = state.mode == "docked" and ThemeService:GetDockResizeState() or nil

				local position, size = panel.AbsolutePosition, panel.AbsoluteSize
				local x, y = pointer.X - position.X, pointer.Y - position.Y
				local edge = detector.EdgeThickness
				state.edges = (x <= edge and 1 or 0)
					+ (size.X - x <= edge and 2 or 0)
					+ (y <= edge and 4 or 0)
					+ (size.Y - y <= edge and 8 or 0)
			end)

			detector.ScaleContinue:Connect(function()
				if not state.resizing or state.mode == "floating" then
					return
				end

				local position, size = panel.Position, panel.Size
				local changed = ThemeService:ResizeDockWindow(
					dockName(panel),
					position.X.Offset,
					position.Y.Offset,
					size.X.Offset,
					size.Y.Offset,
					state.edges
				)
				state.dockChanged = state.dockChanged or changed
				local coordinates = dockCoordinates(panel)
				if coordinates then
					UI.applyWindowLayout(panel, coordinates.Position, coordinates.Size)
				end
			end)

			detector.ScaleEnd:Connect(function()
				state.resizing = false
				if state.mode ~= "floating" then
					local collapseKey
					if panel.Name == "Explorer" and panel.AbsoluteSize.X <= 48 then
						collapseKey = "showExplorer"
					elseif (panel.Name == "Console" or panel.Name == "Output") and panel.AbsoluteSize.Y <= 46 then
						collapseKey = "showOutput"
					end
					if collapseKey then
						if state.startDockResizeState then
							ThemeService:SetDockResizeState(state.startDockResizeState)
						end
						saveDockResizeState()
						Preferences.set(collapseKey, false)
						return
					end
					if state.dockChanged then
						saveDockResizeState()
					end
					return
				end
				if panel.Size == state.startSize and panel.Position == state.startPosition then
					return
				end

				local position = UDim2.new()
				local size = panel.Size
				state.saved.floating = { position = position, size = size }
				Editor:SetSetting(settingKey(state, "floating"), encode(position, size))
			end)

			panel:GetPropertyChangedSignal("Visible"):Connect(function()
				if not panel.Visible then
					state.resizing = false
				end
			end)
		end

		local backgroundImageLabel = UI.image(panel, "", UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1))
		backgroundImageLabel.Name = "BackgroundImage"
		backgroundImageLabel.ZIndex = panel.ZIndex
		backgroundImageLabel.Active = false
		backgroundImageLabel.Selectable = false
		backgroundImageLabel.Visible = false
		local backgroundImageCorner = UI.corner(backgroundImageLabel, radius)

		local border = UI.stroke(
			panel,
			options.borderColor or colors.borderStrong,
			options.borderThickness or 1,
			options.borderTransparency or 0.35
		)

		local windowShadow = UI.create("UIShadow", {
			Name = "WindowShadow",
			BlurRadius = UDim.new(0, 12),
			Offset = UDim2.fromOffset(0, 4),
			Spread = UDim2.fromOffset(0, 0),
			Color3 = colors.shadow or Color3.fromRGB(0, 0, 0),
			Transparency = 0.65,
			Enabled = false,
		}, panel)

		local header = UI.frame(panel, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, headerHeight), headerColor, 0)

		header.Name = "Header"
		header.ClipsDescendants = true

		local headerSeparator =
			UI.separator(header, UDim2.new(0, 8, 1, -1), UDim2.new(1, -16, 0, 1), colors.border)

		local tabHeight = headerHeight - tabTop
		local titleTab = nil
		local titleText = tostring(title or name)
		local titleLabel
		local descriptionLabel = nil
		local titleWidth = nil

		if not hasTabs then
			titleWidth = function(text)
				return options.titleTabWidth or (#text * 7 + tabPaddingX * 2)
			end

			titleTab = UI.tabShape(
				header,
				UDim2.fromOffset(titleX, tabTop),
				UDim2.fromOffset(titleWidth(titleText), tabHeight),
				options.activeTabColor or contentColor,
				{
					radius = tabRadius,
					filletRadius = filletRadius,
					barColor = headerColor,
					accentColor = options.tabAccentColor,
				}
			)

			titleTab.Name = "TitleTab"

			titleLabel = UI.label(
				titleTab,
				titleText,
				UDim2.fromOffset(0, 0),
				UDim2.fromScale(1, 1),
				options.titleSize or UI.tokens.type.small,
				options.titleColor or colors.text
			)

			titleLabel.TextXAlignment = Enum.TextXAlignment.Center
			titleLabel.TextYAlignment = Enum.TextYAlignment.Center

			if options.description then
				local descriptionX = titleX + titleWidth(titleText) + tabPaddingX
				descriptionLabel = UI.label(
					header,
					tostring(options.description),
					UDim2.fromOffset(descriptionX, tabTop + 2),
					UDim2.new(1, -(descriptionX + tabPaddingX + (options.closable and 40 or 8)), 0, tabHeight - 4),
					options.descriptionSize or UI.tokens.type.small,
					options.descriptionColor or colors.muted
				)
				descriptionLabel.Name = "Description"
			end

			titleLabel:GetPropertyChangedSignal("Text"):Connect(function()
				titleTab.Size = UDim2.fromOffset(titleWidth(titleLabel.Text), titleTab.Size.Y.Offset)
			end)
		else
			titleLabel =
				UI.label(header, titleText, UDim2.fromOffset(titleX, 0), UDim2.fromOffset(0, 0), 12, colors.text)
			titleLabel.Visible = false
		end

		titleLabel.Name = "Title"

		local closeButton = nil

		if options.closable then
			closeButton = UI.iconButton(
				header,
				options.closeIcon or "builtin://global-icons/x.svg",
				UDim2.new(1, -27, 0.5, -math.floor(19 / 2)),
				UDim2.fromOffset(22, 19),
				function()
					if options.onClose then
						options.onClose(panel)
					else
						panel.Visible = false
					end
				end,
				{
					color = headerColor,
					hoverColor = options.closeHoverColor or colors.hover,
					pressedColor = colors.pressed,
					iconSize = 11,
					radius = UI.tokens.radius.sm,
					border = false,
				}
			)
		end

		local dragHandle = nil

		if draggable then
			dragHandle = UI.iconButton(
				header,
				options.gripIcon or "builtin://global-icons/grip.svg",
				UDim2.new(0, gripOffset, 0.5, -math.floor(19 / 2)),
				UDim2.fromOffset(gripSize, 19),
				function() end,
				{
					color = headerColor,
					hoverColor = colors.hover,
					pressedColor = colors.pressed,
					iconSize = 11,
					radius = UI.tokens.radius.sm,
					border = false,
				}
			)

			dragHandle.Name = "DragHandle"
			UI.tooltip(dragHandle, "Drag to move or dock this window")

			local dragging = false
			local dragStartX, dragStartY = 0, 0
			local startPos = nil

			local function isPointer(input)
				return input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
			end

			local connections = {}

			local function beginDrag(input)
				if not isPointer(input) then
					return
				end

				local startPoint = input.UserInputType == Enum.UserInputType.Touch and input.Position
					or UserInputService:GetMouseLocation()

				dragging = true
				dragStartX, dragStartY = startPoint.X, startPoint.Y
				local absolute = panel.AbsolutePosition
				local parent = panel.Parent
				local offset = parent and parent:IsA("GuiObject") and parent.AbsolutePosition or Vector2.new(0, 0)
				panel.AnchorPoint = Vector2.new(0, 0)
				panel.Position = UDim2.fromOffset(absolute.X - offset.X, absolute.Y - offset.Y)
				startPos = panel.Position

				panel:SetAttribute("Dragging", true)
			end

			table.insert(
				connections,
				dragHandle.InputBegan:Connect(function(input)
					if effectiveWindowSettings().gripVisible then
						beginDrag(input)
					end
				end)
			)

			table.insert(
				connections,
				header.InputBegan:Connect(function(input)
					local dragMode = effectiveWindowSettings().drag

					if dragMode == "header" or dragMode == "both" then
						beginDrag(input)
					end
				end)
			)

			table.insert(
				connections,
				UserInputService.InputChanged:Connect(function(input)
					if not dragging or not startPos then
						return
					end

					if
						input.UserInputType ~= Enum.UserInputType.MouseMovement
						and input.UserInputType ~= Enum.UserInputType.Touch
					then
						return
					end

					local mouse = input.UserInputType == Enum.UserInputType.Touch and input.Position
						or UserInputService:GetMouseLocation()

					local newX = startPos.X.Offset + (mouse.X - dragStartX)
					local newY = startPos.Y.Offset + (mouse.Y - dragStartY)

					local root = UI.root()
					local rootSize = root and root.AbsoluteSize
					local panelSize = panel.AbsoluteSize

					if rootSize and panelSize then
						newX = math.clamp(newX, 0, math.max(0, rootSize.X - panelSize.X))
						newY = math.clamp(newY, 0, math.max(0, rootSize.Y - headerHeight))
					end

					panel.Position = UDim2.new(startPos.X.Scale, newX, startPos.Y.Scale, newY)
				end)
			)

			table.insert(
				connections,
				UserInputService.InputEnded:Connect(function(input)
					if isPointer(input) then
						dragging = false
						startPos = nil

						panel:SetAttribute("Dragging", false)
					end
				end)
			)

			panel.Destroying:Connect(function()
				for _, connection in ipairs(connections) do
					connection:Disconnect()
				end
			end)
		end

		local content =
			UI.frame(panel, UDim2.fromOffset(0, headerHeight), UDim2.new(1, 0, 1, -headerHeight), contentColor)

		content.Name = "Content"
		content.ClipsDescendants = true

		-- The content frame is the visible surface; a backdrop on the outer
		-- panel is covered by this frame and cannot be seen.
		if options.backdrop == true then
			UI.widgetBackdrop(content, {
				BlurRadius = options.backdropBlur,
				TintColor3 = options.backdropColor,
				TintTransparency = options.backdropTransparency,
			})
		end

		local tabsController = nil

		if hasTabs then
			local _, controller = UI.tabs(nil, nil, nil, {
				tabs = tabs,
				selectedTab = options.selectedTab,
				barFrame = header,
				contentFrame = content,
				startX = titleX,
				barHeight = headerHeight,
				barColor = headerColor,
				contentColor = contentColor,

				tabGap = options.tabGap,
				tabTop = tabTop,
				tabPaddingX = tabPaddingX,
				tabRadius = tabRadius,
				tabSpeed = options.tabSpeed,
				tabWidth = options.tabWidth,
				tabTextSize = options.tabTextSize,
				tabFilletRadius = filletRadius,
				tabAccentColor = options.tabAccentColor,

				activeTabColor = options.activeTabColor,
				inactiveTabColor = options.inactiveTabColor,
				tabHoverColor = options.tabHoverColor,
				tabPressedColor = options.tabPressedColor,
				activeTabTextColor = options.activeTabTextColor,
				inactiveTabTextColor = options.inactiveTabTextColor,

				onTabChanged = function(tabName, previousTab, page)
					if options.onTabChanged then
						options.onTabChanged(tabName, previousTab, page, panel)
					end
				end,
			})

			tabsController = controller
		end

		local clip = UI.frame(
			panel,
			UDim2.fromOffset(0, 0),
			UDim2.new(1, 0, 1, 0),
			colors.panel,
			radius,
			radiusRole()
		)

		clip.Name = "WindowClip"
		clip.BackgroundTransparency = 1
		clip.InputSink = false
		clip.Selectable = false

		local function styleValue(props, key)
			local value = props[key]

			if value ~= nil then
				return value
			end

			if options[key] ~= nil then
				return options[key]
			end

			return UI.tokens.window[key]
		end

		local function updateCorner(instance, cornerRadius)
			if not instance then
				return
			end

			local corner = instance:FindFirstChildOfClass("UISquircle")
				or instance:FindFirstChildOfClass("UICorner")
				or UI.corner(instance, cornerRadius)

			UI.setCornerRadius(corner, cornerRadius)
		end

		local function applyOverrides(props)
			local target = props.name or props.window or props.Name

			if type(target) == "string" and string.lower(target) ~= windowKey then
				return
			end

			local tokens = UI.tokens.color
			local nextRadius = styleValue(props, "radius") or variantRadius()
			local nextHeaderColor = styleValue(props, "headerColor") or variantHeaderColor()
			local nextContentColor = styleValue(props, "contentColor") or options.contentColor or tokens.panel
			local nextActiveTabColor = styleValue(props, "activeTabColor") or nextContentColor
			local imageVisible = UI.applyWindowBackground(
				backgroundImageLabel,
				styleValue(props, "backgroundImage"),
				styleValue(props, "backgroundImageTransparency"),
				styleValue(props, "backgroundImageScaleType"),
				styleValue(props, "backgroundImageColor")
			)
			local themeTint = UI.tokens.window.contentTransparency
			local backdropTransparency = options.backdrop == true and UI.widgetBackdropsActive()
				and UI.tokens.backdrop.surfaceTransparency
				or 0
			local contentTransparency = props.contentTransparency
				or options.contentTransparency
				or (imageVisible and themeTint or options.contentTransparencyWithoutImage or backdropTransparency)
			local headerTransparency = styleValue(props, "headerTransparency") or (imageVisible and themeTint or 0)

			panel.BackgroundColor3 = styleValue(props, "panelColor") or tokens.panel

			local panelTransparency = styleValue(props, "panelTransparency")

			if panelTransparency ~= nil then
				panel.BackgroundTransparency = panelTransparency
			end

			header.BackgroundColor3 = nextHeaderColor
			header.BackgroundTransparency = headerTransparency

			content.BackgroundColor3 = nextContentColor
			content.BackgroundTransparency = contentTransparency

			border.Color = styleValue(props, "borderColor") or tokens.borderStrong
			border.Thickness = styleValue(props, "borderThickness") or 1
			border.Transparency = styleValue(props, "borderTransparency") or 0.35

			if titleLabel then
				titleLabel.TextColor3 = styleValue(props, "titleColor") or tokens.text

				local nextTitle = styleValue(props, "title")

				if type(nextTitle) == "string" and nextTitle ~= "" then
					titleLabel.Text = nextTitle
				end
			end

			if titleTab then
				local fill = titleTab:FindFirstChild("BottomFill")

				titleTab.BackgroundColor3 = nextActiveTabColor

				if fill then
					fill.BackgroundColor3 = nextActiveTabColor
				end
			elseif tabsController then
				tabsController.setColors({
					bar = nextHeaderColor,
					content = nextContentColor,
					activeTab = nextActiveTabColor,
					inactiveTab = styleValue(props, "inactiveTabColor") or nextHeaderColor,
					hover = styleValue(props, "tabHoverColor") or tokens.hover,
					pressed = styleValue(props, "tabPressedColor") or tokens.pressed,
					activeText = styleValue(props, "activeTabTextColor") or tokens.text,
					inactiveText = styleValue(props, "inactiveTabTextColor") or tokens.muted,
				})
			end

			updateCorner(panel, nextRadius)
			updateCorner(clip, nextRadius)

			UI.setCornerRadius(backgroundImageCorner, nextRadius)
		end

		local function applyWindowVariant()
			local settings = effectiveWindowSettings()
			local variant = settings.variant
			local spec = settings.spec

			if options.headerHeight == nil then
				headerHeight = settings.headerHeight
			end
			if options.tabTop == nil then
				tabTop = spec.tabTop
			end
			tabHeight = headerHeight - tabTop
			titleX = titleXFor(settings)

			header.Size = UDim2.new(1, 0, 0, headerHeight)
			content.Position = UDim2.fromOffset(0, headerHeight)
			content.Size = UDim2.new(1, 0, 1, -headerHeight)

			if tabsController then
				tabsController.setBarHeight(headerHeight)
				tabsController.setStartX(titleX)
			end

			if dragHandle then
				dragHandle.Visible = settings.gripVisible
				dragHandle.Position =
					UDim2.new(0, settings.gripX, 0.5, -math.floor(19 / 2))
			end

			if closeButton then
				if settings.controls == "hidden" then
					closeButton.Visible = false
				elseif settings.controls == "left" then
					closeButton.Visible = true
					closeButton.Position =
						UDim2.new(0, 6, 0.5, -math.floor(19 / 2))
				else
					closeButton.Visible = true
					closeButton.Position =
						UDim2.new(1, -27, 0.5, -math.floor(19 / 2))
				end
			end

			border.Enabled = settings.border == "full"
			windowShadow.Enabled = settings.shadow == "on"

			headerSeparator.Visible = settings.border ~= "none"

			if variant == "tabbed" and settings.border ~= "bottom" then
				headerSeparator.Position = UDim2.new(0, 8, 1, -1)
				headerSeparator.Size = UDim2.new(1, -16, 0, 1)
			else
				headerSeparator.Position = UDim2.new(0, 0, 1, -1)
				headerSeparator.Size = UDim2.new(1, 0, 0, 1)
			end

			if not hasTabs and titleTab and titleLabel then
				local width = titleWidth and titleWidth(titleLabel.Text) or 0

				if variant == "flatbar" then
					titleTab.Visible = false

					if titleLabel.Parent ~= header then
						titleLabel.Parent = header
					end

					titleLabel.Position = UDim2.fromOffset(titleX, 0)
					titleLabel.Size = UDim2.new(1, -44, 1, 0)
					titleLabel.TextXAlignment = settings.align == "center"
							and Enum.TextXAlignment.Center
						or Enum.TextXAlignment.Left
					titleLabel.TextYAlignment = Enum.TextYAlignment.Center
				else
					titleTab.Visible = true

					if titleLabel.Parent ~= titleTab then
						titleLabel.Parent = titleTab
					end

					local tabCorner = titleTab:FindFirstChildOfClass("UISquircle")
						or titleTab:FindFirstChildOfClass("UICorner")
						or UI.corner(titleTab, tabRadius)

					if variant == "docktab" then
						local tabX = settings.controls == "left" and 34 or 0
						titleTab.Position = UDim2.fromOffset(tabX, 0)
						titleTab.Size = UDim2.fromOffset(width, headerHeight)
						UI.setCornerRadius(tabCorner, 0)

						if settings.align == "center" then
							titleLabel.Position = UDim2.fromOffset(0, 0)
							titleLabel.Size = UDim2.fromScale(1, 1)
							titleLabel.TextXAlignment = Enum.TextXAlignment.Center
						else
							titleLabel.Position =
								UDim2.fromOffset(settings.controls == "left" and 2 or 8, 0)
							titleLabel.Size = UDim2.new(1, -16, 1, 0)
							titleLabel.TextXAlignment = Enum.TextXAlignment.Left
						end
					else
						titleTab.Position = UDim2.fromOffset(titleX, tabTop)
						titleTab.Size = UDim2.fromOffset(width, tabHeight)
						UI.setCornerRadius(tabCorner, tabRadius)

						if settings.align == "center" then
							titleLabel.Position = UDim2.fromOffset(0, 0)
							titleLabel.Size = UDim2.fromScale(1, 1)
							titleLabel.TextXAlignment = Enum.TextXAlignment.Center
						else
							titleLabel.Position = UDim2.fromOffset(8, 0)
							titleLabel.Size = UDim2.new(1, -16, 1, 0)
							titleLabel.TextXAlignment = Enum.TextXAlignment.Left
						end
					end

					titleLabel.TextYAlignment = Enum.TextYAlignment.Center

					for _, side in ipairs({ "FilletLeft", "FilletRight" }) do
						local fillet = titleTab:FindFirstChild(side)
						if fillet then
							fillet.Visible = variant == "tabbed"
						end
					end
				end

				if descriptionLabel then
					descriptionLabel.Visible = variant ~= "flatbar"
					descriptionLabel.Position = UDim2.fromOffset(
						titleX + width + tabPaddingX,
						tabTop + 2
					)
				end
			end
		end

		controls.title = titleLabel
		controls.titleTab = titleTab
		controls.indicator = tabsController and tabsController.indicator or nil
		controls.closeButton = closeButton
		controls.dragHandle = dragHandle
		controls.border = border
		controls.shadow = windowShadow
		controls.clip = clip
		controls.backgroundImage = backgroundImageLabel

		controls.tabBar = nil
		controls.tabs = tabsController and tabsController.tabs or {}
		controls.pages = tabsController and tabsController.pages or { [titleText] = content }

		controls.selectTab = tabsController and tabsController.selectTab or function() end
		controls.setTabDetached = tabsController and tabsController.setTabDetached
		controls.getSelectedTab = tabsController and tabsController.getSelectedTab or function()
			return nil
		end
		controls.getPage = tabsController and tabsController.getPage or function()
			return nil
		end

		local componentKey = "window:" .. windowKey

		local function applyWindowComponent(componentProps)
			local props = {}
			local global = shared.componentOverrides.window
			local globalName = global and (global.name or global.window or global.Name)
			local globalMatches = type(globalName) ~= "string" or string.lower(globalName) == windowKey

			if globalMatches then
				for key, value in pairs(global or {}) do
					props[key] = value
				end
			end

			for key, value in pairs(componentProps or {}) do
				props[key] = value
			end

			applyOverrides(props)
		end

		shared.windowBindings[windowKey] = applyWindowComponent

		local function refreshStyle()
			applyWindowComponent(UI.getComponentProps(componentKey))
		end

		controls.refreshBindings = {
			UI.onComponentRefresh("window", refreshStyle),
			UI.onComponentRefresh(componentKey, applyWindowComponent),
			UI.onThemeChanged(refreshStyle),
		}

		UI.registerLayoutRestyler(panel, function()
			applyWindowVariant()
			refreshStyle()
		end)

		applyWindowVariant()

		-- Restores component styling for windows created after a theme switch.
		refreshStyle()

		panel.Destroying:Connect(function()
			shared.windowBindings[windowKey] = nil
			if shared.windows[windowKey] == panel then
				shared.windows[windowKey] = nil
			end

			for _, binding in ipairs(controls.refreshBindings) do
				binding:Disconnect()
			end

			controls.refreshBindings = {}
		end)

		return panel, content, header, controls
	end

	function UI.bringWindowToFront(panel)
		if not panel or not UI.isAlive(panel) then
			return
		end
		shared.windowZIndex = (shared.windowZIndex or 0) + 1
		panel.ZIndex = 1000 + shared.windowZIndex
	end

	function UI.toggleWindow(name)
		local id = string.lower(name)
		local window = shared.windows[id] or (id == "output" and shared.windows.console)
		if window and UI.isAlive(window) then
			local visible = not window.Visible
			window.Visible = visible
			if visible then
				UI.bringWindowToFront(window)
			end
			local key = if id == "explorer" then "showExplorer" else if id == "output" or id == "console" then "showOutput" else nil
			if key then
				Preferences.set(key, visible)
			end
		end
	end

	function UI.getWindow(name)
		local window = shared.windows[string.lower(name)]

		return window and UI.isAlive(window) and window or nil
	end

	function UI.refreshWindow(name)
		local windowKey = string.lower(name)

		if not shared.windowBindings[windowKey] then
			return false
		end

		UI.refreshComponent("window:" .. windowKey)

		return true
	end

	function UI.refreshAllWindows(props)
		return UI.refreshComponent("window", props)
	end

	function UI.setWindowProps(name, props)
		return UI.setComponentProps("window:" .. string.lower(name), props)
	end

	function UI.clearWindowProps(name)
		return UI.clearComponentProps("window:" .. string.lower(name))
	end
end
