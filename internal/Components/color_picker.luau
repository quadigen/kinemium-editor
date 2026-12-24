return function(ctx)
	local UI = ctx.UI
	local colors = UI.tokens.color
	local UserInputService = game:GetService("UserInputService")
	local GuiService = game:GetService("GuiService")

	local function clamp01(value)
		return math.clamp(value, 0, 1)
	end

	local function atan2(y, x)
		if x > 0 then
			return math.atan(y / x)
		elseif x < 0 then
			return math.atan(y / x) + (y >= 0 and math.pi or -math.pi)
		elseif y > 0 then
			return math.pi / 2
		elseif y < 0 then
			return -math.pi / 2
		end
		return 0
	end

	local function rgbToHsl(r, g, b)
		local maxComponent = math.max(r, g, b)
		local minComponent = math.min(r, g, b)
		local delta = maxComponent - minComponent
		local lightness = (maxComponent + minComponent) / 2
		if delta == 0 then
			return 0, 0, lightness
		end
		local saturation
		if lightness < 0.5 then
			saturation = delta / (maxComponent + minComponent)
		else
			saturation = delta / (2 - maxComponent - minComponent)
		end
		local hue
		if maxComponent == r then
			hue = (g - b) / delta
			if hue < 0 then
				hue += 6
			end
		elseif maxComponent == g then
			hue = (b - r) / delta + 2
		else
			hue = (r - g) / delta + 4
		end
		return hue / 6, saturation, lightness
	end

	local function hslToRgb(hue, saturation, lightness)
		hue = hue - math.floor(hue)
		local chroma = (1 - math.abs(2 * lightness - 1)) * saturation
		local x = chroma * (1 - math.abs((hue * 6) % 2 - 1))
		local m = lightness - chroma / 2
		local sector = math.floor(hue * 6) % 6
		local r, g, b
		if sector == 0 then
			r, g, b = chroma, x, 0
		elseif sector == 1 then
			r, g, b = x, chroma, 0
		elseif sector == 2 then
			r, g, b = 0, chroma, x
		elseif sector == 3 then
			r, g, b = 0, x, chroma
		elseif sector == 4 then
			r, g, b = x, 0, chroma
		else
			r, g, b = chroma, 0, x
		end
		return Color3.new(clamp01(r + m), clamp01(g + m), clamp01(b + m))
	end

	local function srgbToLinear(channel)
		if channel <= 0.04045 then
			return channel / 12.92
		end
		return ((channel + 0.055) / 1.055) ^ 2.4
	end

	local function linearToSrgb(channel)
		if channel <= 0.0031308 then
			return 12.92 * channel
		end
		return 1.055 * (channel ^ (1 / 2.4)) - 0.055
	end

	local function rgbToOklch(color)
		local r = srgbToLinear(clamp01(color.R))
		local g = srgbToLinear(clamp01(color.G))
		local b = srgbToLinear(clamp01(color.B))
		local l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
		local m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
		local s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
		l = l ^ (1 / 3)
		m = m ^ (1 / 3)
		s = s ^ (1 / 3)
		local lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
		local a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
		local bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
		local chroma = math.sqrt(a * a + bb * bb)
		local hue = math.deg(atan2(bb, a)) % 360
		return lightness, chroma, hue
	end

	local function oklchToRgb(lightness, chroma, hueDegrees)
		local hue = math.rad(hueDegrees)
		local a = chroma * math.cos(hue)
		local b = chroma * math.sin(hue)
		local l = lightness + 0.3963377774 * a + 0.2158037573 * b
		local m = lightness - 0.1055613458 * a - 0.0638541728 * b
		local s = lightness - 0.0894841775 * a - 1.2914855480 * b
		l = l * l * l
		m = m * m * m
		s = s * s * s
		local r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
		local g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
		local b2 = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
		return Color3.new(clamp01(linearToSrgb(r)), clamp01(linearToSrgb(g)), clamp01(linearToSrgb(b2)))
	end

	UI.colorMath = {
		rgbToHsl = rgbToHsl,
		hslToRgb = hslToRgb,
		rgbToOklch = rgbToOklch,
		oklchToRgb = oklchToRgb,
	}

	local wheelImage = nil
	local wheelImageTried = false
	local function getWheelImage()
		if wheelImageTried then
			return wheelImage
		end
		wheelImageTried = true
		local okService, assetService = pcall(function()
			return game:GetService("AssetService")
		end)
		if not okService or not assetService then
			return nil
		end
		local size = 220
		local okImage, image = pcall(function()
			return assetService:CreateEditableImage({ Size = Vector2.new(size, size) })
		end)
		if not okImage or not image then
			return nil
		end
		local center = (size - 1) / 2
		local pixels = buffer.create(size * size * 4)
		local function byte(channel)
			return math.floor(clamp01(channel) * 255 + 0.5)
		end
		for py = 0, size - 1 do
			local dy = (py - center) / center
			for px = 0, size - 1 do
				local dx = (px - center) / center
				local radius2 = dx * dx + dy * dy
				if radius2 <= 1 then
					local saturation = math.sqrt(radius2)
					local hueDegrees = (-math.deg(atan2(dy, dx))) % 360
					local pixel = Color3.fromHSV(hueDegrees / 360, saturation, 1)
					local alpha = math.clamp((1 - saturation) * center, 0, 1)
					local offset = (py * size + px) * 4
					buffer.writeu8(pixels, offset, byte(pixel.R))
					buffer.writeu8(pixels, offset + 1, byte(pixel.G))
					buffer.writeu8(pixels, offset + 2, byte(pixel.B))
					buffer.writeu8(pixels, offset + 3, byte(alpha))
				end
			end
		end
		local okWrite = pcall(function()
			image:WritePixelsBuffer(Vector2.new(0, 0), Vector2.new(size, size), pixels)
		end)
		if not okWrite then
			pcall(function()
				image:Destroy()
			end)
			return nil
		end
		local okParent = pcall(function()
			local holder =
				UI.frame(UI.widgetOverlay(), UDim2.fromOffset(0, 0), UDim2.fromOffset(1, 1), Color3.new(0, 0, 0), 0)
			holder.Visible = false
			image.Parent = holder
		end)
		if not okParent then
			pcall(function()
				image:ParentTo(game)
			end)
		end
		wheelImage = image
		return image
	end

	local PICKER_WIDTH = 252
	local FOOTER_HEIGHT = 34
	local MODE_ORDER = { "HSV", "HSL", "RGB", "OKLCH" }

	function UI.colorPicker(parent, position, size, initialColor, callback, options)
		options = options or {}
		local footerEnabled = options.footer ~= false
		local pickerHeight = 424 + (footerEnabled and FOOTER_HEIGHT or 0)
		local picker =
			UI.frame(parent, position, UDim2.fromOffset(PICKER_WIDTH, pickerHeight), colors.panel, UI.tokens.radius.md)
		picker.Name = "ColorPicker"
		picker.ZIndex = 100000
		picker.BackgroundTransparency = 0.5
		picker.BackgroundColor3 = Color3.new(0, 0, 0)
		UI.stroke(picker, colors.borderStrong, 1, 0)

		UI.backdrop(picker, {})

		if options.backdrop == true then
			UI.backdrop(picker, options.backdropProperties)
		end

		local title = UI.label(
			picker,
			"Color",
			UDim2.fromOffset(10, 5),
			UDim2.new(1, -44, 0, 18),
			UI.tokens.type.small,
			colors.text
		)
		title.TextXAlignment = Enum.TextXAlignment.Left

		local color = initialColor or Color3.new(1, 1, 1)
		local snapshot = color
		local hue = 0
		local hsvSaturationMemory = 0
		local hslSaturationMemory = 0
		local oklchHue = 0
		local mode = "HSV"
		if options.mode then
			for _, candidate in ipairs(MODE_ORDER) do
				if candidate == options.mode then
					mode = candidate
				end
			end
		end

		local function colorChannelToByte(channel)
			return math.floor(clamp01(channel) * 255 + 0.5)
		end
		local function colorToHex(value)
			return string.format(
				"#%02X%02X%02X",
				colorChannelToByte(value.R),
				colorChannelToByte(value.G),
				colorChannelToByte(value.B)
			)
		end

		local function syncStoredHues(value)
			local maxComponent = math.max(value.R, value.G, value.B)
			local minComponent = math.min(value.R, value.G, value.B)
			if maxComponent - minComponent > 0.0001 then
				hue = select(1, value:ToHSV())
			end
			if maxComponent > 0.0001 then
				hsvSaturationMemory = select(2, value:ToHSV())
			end
			if maxComponent > 0.0001 and minComponent < 0.9999 then
				hslSaturationMemory = select(2, rgbToHsl(value.R, value.G, value.B))
			end
			local _, chroma, hueDegrees = rgbToOklch(value)
			if chroma > 0.0004 then
				oklchHue = hueDegrees
			end
		end
		syncStoredHues(color)

		local function derived(value)
			local hsvHue, hsvSaturation, hsvValue = value:ToHSV()
			if hsvSaturation <= 0.0001 then
				hsvHue = hue
			end
			if hsvValue <= 0.0001 then
				hsvSaturation = hsvSaturationMemory
			end
			local hslHue, hslSaturation, lightness = rgbToHsl(value.R, value.G, value.B)
			if hslSaturation <= 0.0001 then
				hslHue = hue
			end
			if lightness <= 0.0001 or lightness >= 0.9999 then
				hslSaturation = hslSaturationMemory
			end
			local oklchL, oklchC, oklchH = rgbToOklch(value)
			if oklchC <= 0.0004 then
				oklchH = oklchHue
			end
			return {
				hsv = { h = hsvHue, s = hsvSaturation, v = hsvValue },
				hsl = { h = hslHue, s = hslSaturation, l = lightness },
				rgb = { r = value.R, g = value.G, b = value.B },
				oklch = { l = oklchL, c = oklchC, h = oklchH },
			}
		end

		local function isFocused(box)
			local focused
			pcall(function()
				focused = UserInputService:GetFocusedTextBox()
			end)
			return focused == box
		end

		local function sequence(points)
			local keypoints = {}
			for _, point in ipairs(points) do
				table.insert(keypoints, ColorSequenceKeypoint.new(point[1], point[2]))
			end
			return ColorSequence.new(keypoints)
		end

		local function hueGradient(lightnessValues)
			local points = {}
			for index = 0, 6 do
				local extracted = derived(color)
				local l = lightnessValues and extracted.oklch.l or 0.5
				local c = lightnessValues and extracted.oklch.c or 0
				local pixel
				if lightnessValues == "hsv" then
					pixel = Color3.fromHSV(index / 6, 1, 1)
				elseif lightnessValues == "hsl" then
					pixel = hslToRgb(index / 6, 1, 0.5)
				else
					pixel = oklchToRgb(l, c, index * 60)
				end
				table.insert(points, { index / 6, pixel })
			end
			return sequence(points)
		end

		local channelSpecs = {
			HSV = {
				{
					label = "H",
					min = 0,
					max = 360,
					get = function(d)
						return d.hsv.h * 360
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return Color3.fromHSV(v / 360, d.hsv.s, d.hsv.v)
					end,
					gradient = function(d)
						return hueGradient("hsv")
					end,
				},
				{
					label = "S",
					min = 0,
					max = 100,
					get = function(d)
						return d.hsv.s * 100
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return Color3.fromHSV(hue, v / 100, d.hsv.v)
					end,
					gradient = function(d)
						return sequence({
							{ 0, Color3.fromHSV(hue, 0, d.hsv.v) },
							{ 1, Color3.fromHSV(hue, 1, d.hsv.v) },
						})
					end,
				},
				{
					label = "V",
					min = 0,
					max = 100,
					get = function(d)
						return d.hsv.v * 100
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return Color3.fromHSV(hue, d.hsv.s, v / 100)
					end,
					gradient = function(d)
						return sequence({
							{ 0, Color3.new(0, 0, 0) },
							{ 1, Color3.fromHSV(hue, d.hsv.s, 1) },
						})
					end,
				},
			},
			HSL = {
				{
					label = "H",
					min = 0,
					max = 360,
					get = function(d)
						return d.hsl.h * 360
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return hslToRgb(v / 360, d.hsl.s, d.hsl.l)
					end,
					gradient = function(d)
						return hueGradient("hsl")
					end,
				},
				{
					label = "S",
					min = 0,
					max = 100,
					get = function(d)
						return d.hsl.s * 100
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return hslToRgb(hue, v / 100, d.hsl.l)
					end,
					gradient = function(d)
						return sequence({
							{ 0, hslToRgb(hue, 0, d.hsl.l) },
							{ 1, hslToRgb(hue, 1, d.hsl.l) },
						})
					end,
				},
				{
					label = "L",
					min = 0,
					max = 100,
					get = function(d)
						return d.hsl.l * 100
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return hslToRgb(hue, d.hsl.s, v / 100)
					end,
					gradient = function(d)
						return sequence({
							{ 0, Color3.new(0, 0, 0) },
							{ 0.5, hslToRgb(hue, d.hsl.s, 0.5) },
							{ 1, Color3.new(1, 1, 1) },
						})
					end,
				},
			},
			RGB = {
				{
					label = "R",
					min = 0,
					max = 255,
					get = function(d)
						return d.rgb.r * 255
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return Color3.fromRGB(v, d.rgb.g * 255, d.rgb.b * 255)
					end,
					gradient = function(d)
						return sequence({
							{ 0, Color3.fromRGB(0, d.rgb.g * 255, d.rgb.b * 255) },
							{ 1, Color3.fromRGB(255, d.rgb.g * 255, d.rgb.b * 255) },
						})
					end,
				},
				{
					label = "G",
					min = 0,
					max = 255,
					get = function(d)
						return d.rgb.g * 255
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return Color3.fromRGB(d.rgb.r * 255, v, d.rgb.b * 255)
					end,
					gradient = function(d)
						return sequence({
							{ 0, Color3.fromRGB(d.rgb.r * 255, 0, d.rgb.b * 255) },
							{ 1, Color3.fromRGB(d.rgb.r * 255, 255, d.rgb.b * 255) },
						})
					end,
				},
				{
					label = "B",
					min = 0,
					max = 255,
					get = function(d)
						return d.rgb.b * 255
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return Color3.fromRGB(d.rgb.r * 255, d.rgb.g * 255, v)
					end,
					gradient = function(d)
						return sequence({
							{ 0, Color3.fromRGB(d.rgb.r * 255, d.rgb.g * 255, 0) },
							{ 1, Color3.fromRGB(d.rgb.r * 255, d.rgb.g * 255, 255) },
						})
					end,
				},
			},
			OKLCH = {
				{
					label = "L",
					min = 0,
					max = 100,
					get = function(d)
						return d.oklch.l * 100
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return oklchToRgb(v / 100, d.oklch.c, d.oklch.h)
					end,
					gradient = function(d)
						return sequence({
							{ 0, oklchToRgb(0, d.oklch.c, d.oklch.h) },
							{ 0.5, oklchToRgb(0.5, d.oklch.c, d.oklch.h) },
							{ 1, oklchToRgb(1, d.oklch.c, d.oklch.h) },
						})
					end,
				},
				{
					label = "C",
					min = 0,
					max = 0.4,
					get = function(d)
						return d.oklch.c
					end,
					format = function(v)
						return string.format("%.3f", v)
					end,
					apply = function(d, v)
						return oklchToRgb(d.oklch.l, v, d.oklch.h)
					end,
					gradient = function(d)
						return sequence({
							{ 0, oklchToRgb(d.oklch.l, 0, d.oklch.h) },
							{ 0.5, oklchToRgb(d.oklch.l, 0.2, d.oklch.h) },
							{ 1, oklchToRgb(d.oklch.l, 0.4, d.oklch.h) },
						})
					end,
				},
				{
					label = "H",
					min = 0,
					max = 360,
					get = function(d)
						return d.oklch.h
					end,
					format = function(v)
						return string.format("%d", math.floor(v + 0.5))
					end,
					apply = function(d, v)
						return oklchToRgb(d.oklch.l, d.oklch.c, v)
					end,
					gradient = function(d)
						return hueGradient("oklch")
					end,
				},
			},
		}

		local function applyColor(nextColor, notify)
			color = Color3.new(clamp01(nextColor.R), clamp01(nextColor.G), clamp01(nextColor.B))
			syncStoredHues(color)
			if notify and callback then
				callback(color)
			end
		end

		local redraw
		local function setColorInternal(nextColor, notify, forcedHue, forcedOklchHue)
			applyColor(nextColor, notify)
			if forcedHue ~= nil then
				hue = forcedHue % 1
			end
			if forcedOklchHue ~= nil then
				oklchHue = forcedOklchHue % 360
			end
			redraw()
		end

		local function applyChannelValue(index, value)
			local spec = channelSpecs[mode][index]
			local nextColor = spec.apply(derived(color), value)
			local forcedHue = nil
			local forcedOklchHue = nil
			if (mode == "HSV" or mode == "HSL") and index == 1 then
				forcedHue = value / 360
			elseif mode == "OKLCH" and index == 3 then
				forcedOklchHue = value
			end
			if mode == "HSV" and index == 2 then
				hsvSaturationMemory = value / 100
			elseif mode == "HSL" and index == 2 then
				hslSaturationMemory = value / 100
			end
			setColorInternal(nextColor, true, forcedHue, forcedOklchHue)
		end

		local segmentButtons = {}
		for index, modeName in ipairs(MODE_ORDER) do
			local button = UI.create("TextButton", {
				Text = modeName,
				Position = UDim2.fromOffset(10 + (index - 1) * 59, 28),
				Size = UDim2.fromOffset(55, 24),
				BackgroundColor3 = colors.input,
				BorderSizePixel = 0,
				AutoButtonColor = false,
				Active = true,
				Selectable = true,
				InputSink = true,
				TextSize = 11,
				ZIndex = 100001,
			}, picker)
			UI.corner(button, UI.tokens.radius.xs)
			if UI.registerFocusable then
				UI.registerFocusable(button)
			end
			if UI.setAccessibleName then
				UI.setAccessibleName(button, modeName .. " color mode")
			end
			UI.focusRing(button, { color = colors.focus, thickness = UI.metrics.ringWidth or 2 })
			segmentButtons[modeName] = button
			button.Activated:Connect(function()
				mode = modeName
				redraw()
			end)
		end

		local wheelSize = 172
		local wheelX = (PICKER_WIDTH - wheelSize) / 2
		local wheelImageObject = getWheelImage()
		local wheelLabel = nil
		local square = nil
		local squareCursor = nil
		local squareInput = nil
		if wheelImageObject then
			wheelLabel = UI.create("ImageLabel", {
				Image = wheelImageObject,
				Position = UDim2.fromOffset(wheelX, 58),
				Size = UDim2.fromOffset(wheelSize, wheelSize),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
			}, picker)
			UI.corner(wheelLabel, wheelSize / 2)
		else
			square = UI.frame(
				picker,
				UDim2.fromOffset(10, 58),
				UDim2.new(1, -20, 0, wheelSize),
				Color3.fromHSV(hue, 1, 1),
				UI.tokens.radius.xs
			)
			square.ClipsDescendants = true
			local saturationLayer =
				UI.frame(square, UDim2.fromScale(0, 0), UDim2.fromScale(1, 1), Color3.new(1, 1, 1), 0)
			UI.create("UIGradient", {
				Color = ColorSequence.new(Color3.new(1, 1, 1)),
				Transparency = NumberSequence.new(0, 1),
				Rotation = 0,
			}, saturationLayer)
			local valueLayer = UI.frame(square, UDim2.fromScale(0, 0), UDim2.fromScale(1, 1), Color3.new(0, 0, 0), 0)
			UI.create("UIGradient", {
				Color = ColorSequence.new(Color3.new(1, 1, 1)),
				Transparency = NumberSequence.new(1, 0),
				Rotation = 90,
			}, valueLayer)
		end

		local padInput = UI.create("TextButton", {
			Text = "",
			Position = wheelLabel and UDim2.fromOffset(wheelX, 58) or UDim2.fromOffset(0, 0),
			Size = wheelLabel and UDim2.fromOffset(wheelSize, wheelSize) or UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Active = true,
			Selectable = true,
			InputSink = true,
		}, square or picker)
		if UI.registerFocusable then
			UI.registerFocusable(padInput)
		end
		if UI.setAccessibleName then
			UI.setAccessibleName(padInput, "Adjust hue and saturation", "Use the arrow keys or D-pad")
		end
		UI.focusRing(padInput, { color = colors.focus, thickness = UI.metrics.ringWidth or 2 })
		squareInput = padInput

		if square then
			squareCursor = UI.frame(square, UDim2.fromOffset(0, 0), UDim2.fromOffset(12, 12), Color3.new(1, 1, 1), 6)
			UI.stroke(squareCursor, Color3.new(0, 0, 0), 1, 0)
		end
		local wheelCursor = nil
		if wheelLabel then
			wheelCursor = UI.frame(picker, UDim2.fromOffset(0, 0), UDim2.fromOffset(15, 15), Color3.new(1, 1, 1), 8)
			UI.stroke(wheelCursor, Color3.new(0, 0, 0), 1, 0)
			wheelCursor.BackgroundTransparency = 0.15
		end

		local brightnessTrack =
			UI.frame(picker, UDim2.fromOffset(10, 240), UDim2.new(1, -20, 0, 12), Color3.new(1, 1, 1), 6)
		local brightnessGradient = UI.create("UIGradient", {
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.new(0, 0, 0)),
				ColorSequenceKeypoint.new(1, Color3.fromHSV(hue, 1, 1)),
			}),
			Rotation = 0,
		}, brightnessTrack)
		local brightnessInput = UI.create("TextButton", {
			Text = "",
			Position = UDim2.fromOffset(0, -4),
			Size = UDim2.new(1, 0, 0, 20),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Active = true,
			Selectable = true,
			InputSink = true,
		}, brightnessTrack)
		if UI.registerFocusable then
			UI.registerFocusable(brightnessInput)
		end
		if UI.setAccessibleName then
			UI.setAccessibleName(brightnessInput, "Adjust brightness", "Use Left and Right or the D-pad")
		end
		UI.focusRing(brightnessInput, { color = colors.focus, thickness = UI.metrics.ringWidth or 2 })
		local brightnessCursor =
			UI.frame(brightnessTrack, UDim2.fromOffset(0, -1), UDim2.fromOffset(14, 14), Color3.new(1, 1, 1), 7)
		UI.stroke(brightnessCursor, Color3.new(0, 0, 0), 1, 0)

		local channelRows = {}
		for index = 1, 3 do
			local rowY = 262 + (index - 1) * 28
			local label =
				UI.label(picker, "", UDim2.fromOffset(10, rowY + 2), UDim2.fromOffset(16, 18), 11, colors.subtext)
			label.TextXAlignment = Enum.TextXAlignment.Left
			local track =
				UI.frame(picker, UDim2.fromOffset(30, rowY + 5), UDim2.fromOffset(156, 12), Color3.new(1, 1, 1), 6)
			local gradient = UI.create("UIGradient", { Rotation = 0 }, track)
			local input = UI.create("TextButton", {
				Text = "",
				Position = UDim2.fromOffset(-2, -5),
				Size = UDim2.new(1, 4, 0, 22),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				AutoButtonColor = false,
				Active = true,
				Selectable = true,
				InputSink = true,
			}, track)
			if UI.registerFocusable then
				UI.registerFocusable(input)
			end
			if UI.setAccessibleName then
				UI.setAccessibleName(input, "Channel slider", "Use Left and Right or the D-pad")
			end
			UI.focusRing(input, { color = colors.focus, thickness = UI.metrics.ringWidth or 2 })
			local cursor = UI.frame(track, UDim2.fromOffset(0, -1), UDim2.fromOffset(14, 14), Color3.new(1, 1, 1), 7)
			UI.stroke(cursor, Color3.new(0, 0, 0), 1, 0)
			local numberInput = UI.input(picker, "", UDim2.fromOffset(194, rowY), UDim2.fromOffset(48, 22), {
				text = "",
				textSize = 11,
			})
			channelRows[index] = {
				label = label,
				track = track,
				gradient = gradient,
				input = input,
				cursor = cursor,
				numberInput = numberInput,
				dragging = false,
			}
		end

		local hexLabel =
			UI.label(picker, "HEX", UDim2.fromOffset(10, 350), UDim2.fromOffset(28, 20), 11, colors.subtext)
		hexLabel.TextXAlignment = Enum.TextXAlignment.Left
		local hexInput = UI.input(picker, "#FFFFFF", UDim2.fromOffset(42, 347), UDim2.new(1, -52, 0, 24), {
			text = colorToHex(color),
			maxLength = 7,
			textSize = 12,
		})

		local preview =
			UI.frame(picker, UDim2.fromOffset(10, 379), UDim2.fromOffset(36, 39), color, UI.tokens.radius.xs)
		UI.stroke(preview, colors.border, 1, 0)

		local presetColors = {
			Color3.fromRGB(255, 255, 255),
			Color3.fromRGB(0, 0, 0),
			Color3.fromRGB(231, 76, 60),
			Color3.fromRGB(241, 196, 15),
			Color3.fromRGB(46, 204, 113),
			Color3.fromRGB(52, 152, 219),
			Color3.fromRGB(155, 89, 182),
			Color3.fromRGB(149, 165, 166),
			Color3.fromRGB(255, 133, 27),
			Color3.fromRGB(46, 215, 200),
			Color3.fromRGB(255, 65, 180),
			Color3.fromRGB(128, 84, 49),
			Color3.fromRGB(190, 220, 60),
			Color3.fromRGB(90, 100, 220),
			Color3.fromRGB(245, 100, 100),
			Color3.fromRGB(100, 200, 245),
		}
		for index, preset in ipairs(presetColors) do
			local column = (index - 1) % 8
			local row = math.floor((index - 1) / 8)
			local swatchButton = UI.create("TextButton", {
				Text = "",
				Position = UDim2.fromOffset(54 + column * 23, 379 + row * 21),
				Size = UDim2.fromOffset(19, 18),
				BackgroundColor3 = preset,
				BorderSizePixel = 0,
				AutoButtonColor = false,
				Active = true,
				Selectable = true,
				InputSink = true,
			}, picker)
			if UI.registerFocusable then
				UI.registerFocusable(swatchButton)
			end
			if UI.setAccessibleName then
				UI.setAccessibleName(swatchButton, "Set color to " .. colorToHex(preset))
			end
			UI.focusRing(swatchButton, { color = colors.focus, thickness = UI.metrics.ringWidth or 2 })
			UI.corner(swatchButton, 2)
			UI.stroke(swatchButton, colors.border, 1, 0.35)
			swatchButton.Activated:Connect(function()
				setColorInternal(preset, true)
			end)
		end

		local function closeCancelled()
			applyColor(snapshot, true)
			if options.onCancel then
				options.onCancel()
			else
				picker.Visible = false
			end
		end
		local function closeConfirmed()
			if options.onConfirm then
				options.onConfirm(color)
			else
				picker.Visible = false
			end
		end

		if footerEnabled then
			UI.button(
				picker,
				options.cancelText or "Cancel",
				UDim2.fromOffset(10, 424),
				UDim2.fromOffset(112, 26),
				closeCancelled,
				{
					variant = "secondary",
					textSize = 12,
				}
			)
			UI.button(
				picker,
				options.confirmText or "OK",
				UDim2.fromOffset(130, 424),
				UDim2.fromOffset(112, 26),
				closeConfirmed,
				{
					variant = "primary",
					textSize = 12,
				}
			)
		end

		local function fractionFromPoint(track, x)
			local trackPosition, trackSize = track.AbsolutePosition, track.AbsoluteSize
			if not trackPosition or not trackSize or trackSize.X <= 0 then
				return nil
			end
			return math.clamp((x - trackPosition.X) / trackSize.X, 0, 1)
		end

		redraw = function()
			local d = derived(color)
			for modeName, button in pairs(segmentButtons) do
				local selected = modeName == mode
				button.BackgroundColor3 = selected and colors.selection or colors.input
				button.TextColor3 = selected and colors.text or colors.subtext
			end
			if wheelLabel then
				wheelLabel.ImageColor3 = Color3.new(d.hsv.v, d.hsv.v, d.hsv.v)
				local angle = hue * math.pi * 2
				local radius = (wheelSize / 2 - 8) * d.hsv.s
				local centerX = wheelSize / 2
				wheelCursor.Position = UDim2.fromOffset(
					wheelX + centerX + math.cos(angle) * radius - 7,
					58 + centerX - math.sin(angle) * radius - 7
				)
			end
			if square then
				square.BackgroundColor3 = Color3.fromHSV(hue, 1, 1)
				squareCursor.Position = UDim2.new(d.hsv.s, -6, 1 - d.hsv.v, -6)
			end
			brightnessGradient.Color = sequence({
				{ 0, Color3.new(0, 0, 0) },
				{ 1, Color3.fromHSV(hue, d.hsv.s, 1) },
			})
			brightnessCursor.Position = UDim2.new(d.hsv.v, -7, 0, -1)
			local specs = channelSpecs[mode]
			for index, row in ipairs(channelRows) do
				local spec = specs[index]
				row.label.Text = spec.label
				row.gradient.Color = spec.gradient(d)
				local fraction = (spec.get(d) - spec.min) / (spec.max - spec.min)
				row.cursor.Position = UDim2.new(math.clamp(fraction, 0, 1), -7, 0, -1)
				if not isFocused(row.numberInput) then
					row.numberInput.Text = spec.format(spec.get(d))
				end
			end
			if not isFocused(hexInput) then
				hexInput.Text = colorToHex(color)
			end
			preview.BackgroundColor3 = color
		end

		local function setFromWheelPoint(x, y)
			local padPosition, padSize = squareInput.AbsolutePosition, squareInput.AbsoluteSize
			if not padPosition or not padSize or padSize.X <= 0 or padSize.Y <= 0 then
				return
			end
			if wheelLabel then
				local centerX = padPosition.X + padSize.X / 2
				local centerY = padPosition.Y + padSize.Y / 2
				local half = padSize.X / 2
				local dx = math.clamp((x - centerX) / half, -1, 1)
				local dy = math.clamp((y - centerY) / half, -1, 1)
				local saturation = math.sqrt(dx * dx + dy * dy)
				if saturation > 1 then
					dx /= saturation
					dy /= saturation
					saturation = 1
				end
				hue = ((-math.deg(atan2(dy, dx))) % 360) / 360
				local d = derived(color)
				setColorInternal(Color3.fromHSV(hue, saturation, d.hsv.v > 0.0001 and d.hsv.v or 1), true, hue)
			else
				local saturation = math.clamp((x - padPosition.X) / padSize.X, 0, 1)
				local value = 1 - math.clamp((y - padPosition.Y) / padSize.Y, 0, 1)
				setColorInternal(Color3.fromHSV(hue, saturation, value), true, hue)
			end
		end

		local draggingPad = false
		padInput.MouseButton1Down:Connect(function(x, y)
			draggingPad = true
			setFromWheelPoint(x, y)
		end)
		padInput.MouseMoved:Connect(function(x, y)
			if draggingPad then
				setFromWheelPoint(x, y)
			end
		end)
		padInput.MouseButton1Up:Connect(function()
			draggingPad = false
		end)

		local draggingBrightness = false
		local function setBrightnessFromPoint(x)
			local fraction = fractionFromPoint(brightnessTrack, x)
			if fraction == nil then
				return
			end
			local d = derived(color)
			setColorInternal(Color3.fromHSV(hue, d.hsv.s, fraction), true)
		end
		brightnessInput.MouseButton1Down:Connect(function(x)
			draggingBrightness = true
			setBrightnessFromPoint(x)
		end)
		brightnessInput.MouseMoved:Connect(function(x)
			if draggingBrightness then
				setBrightnessFromPoint(x)
			end
		end)
		brightnessInput.MouseButton1Up:Connect(function()
			draggingBrightness = false
		end)

		for index, row in ipairs(channelRows) do
			row.input.MouseButton1Down:Connect(function(x)
				row.dragging = true
				local fraction = fractionFromPoint(row.track, x)
				if fraction ~= nil then
					local spec = channelSpecs[mode][index]
					applyChannelValue(index, spec.min + (spec.max - spec.min) * fraction)
				end
			end)
			row.input.MouseMoved:Connect(function(x)
				if row.dragging then
					local fraction = fractionFromPoint(row.track, x)
					if fraction ~= nil then
						local spec = channelSpecs[mode][index]
						applyChannelValue(index, spec.min + (spec.max - spec.min) * fraction)
					end
				end
			end)
			row.input.MouseButton1Up:Connect(function()
				row.dragging = false
			end)
			row.numberInput.FocusLost:Connect(function()
				if not UI.isAlive(row.numberInput) then
					return
				end
				local spec = channelSpecs[mode][index]
				local value = tonumber(row.numberInput.Text)
				if value ~= nil and value == value then
					applyChannelValue(index, math.clamp(value, spec.min, spec.max))
				else
					redraw()
				end
			end)
		end

		local function applyHex()
			local raw = string.gsub(hexInput.Text or "", "#", "")
			local parsed = nil
			if #raw == 6 then
				local red, green, blue =
					tonumber(string.sub(raw, 1, 2), 16),
					tonumber(string.sub(raw, 3, 4), 16),
					tonumber(string.sub(raw, 5, 6), 16)
				if red and green and blue then
					parsed = Color3.fromRGB(red, green, blue)
				end
			elseif #raw == 3 then
				local red, green, blue =
					tonumber(string.sub(raw, 1, 1), 16),
					tonumber(string.sub(raw, 2, 2), 16),
					tonumber(string.sub(raw, 3, 3), 16)
				if red and green and blue then
					parsed = Color3.fromRGB(red * 17, green * 17, blue * 17)
				end
			end
			if parsed then
				setColorInternal(parsed, true)
			else
				redraw()
			end
		end
		hexInput.FocusLost:Connect(function()
			if UI.isAlive(hexInput) then
				applyHex()
			end
		end)

		local keyboardConnection = UserInputService.InputBegan:Connect(function(input)
			if UserInputService:GetFocusedTextBox() then
				return
			end
			local selected
			pcall(function()
				selected = GuiService.SelectedObject
			end)
			local key = input.KeyCode
			local left = key == Enum.KeyCode.Left or key == Enum.KeyCode.DPadLeft
			local right = key == Enum.KeyCode.Right or key == Enum.KeyCode.DPadRight
			local up = key == Enum.KeyCode.Up or key == Enum.KeyCode.DPadUp
			local down = key == Enum.KeyCode.Down or key == Enum.KeyCode.DPadDown
			if selected == padInput then
				if left then
					hue = (hue - 0.01) % 1
				elseif right then
					hue = (hue + 0.01) % 1
				else
					local d = derived(color)
					local saturation = d.hsv.s
					if up then
						saturation = math.min(1, saturation + 0.01)
					elseif down then
						saturation = math.max(0, saturation - 0.01)
					else
						return
					end
					setColorInternal(Color3.fromHSV(hue, saturation, d.hsv.v), true)
					return
				end
				local d = derived(color)
				setColorInternal(Color3.fromHSV(hue, d.hsv.s, d.hsv.v), true)
			elseif selected == brightnessInput then
				local d = derived(color)
				if left then
					setColorInternal(Color3.fromHSV(hue, d.hsv.s, math.max(0, d.hsv.v - 0.01)), true)
				elseif right then
					setColorInternal(Color3.fromHSV(hue, d.hsv.s, math.min(1, d.hsv.v + 0.01)), true)
				end
			else
				for index, row in ipairs(channelRows) do
					if selected == row.input then
						if left or right then
							local spec = channelSpecs[mode][index]
							local step = (spec.max - spec.min) / 100
							local nextValue = spec.get(derived(color)) + (right and step or -step)
							applyChannelValue(index, math.clamp(nextValue, spec.min, spec.max))
						end
						return
					end
				end
			end
		end)
		picker.Destroying:Connect(function()
			keyboardConnection:Disconnect()
		end)

		pcall(function()
			picker:GetPropertyChangedSignal("Visible"):Connect(function()
				if picker.Visible then
					snapshot = color
				end
			end)
		end)

		local function setZIndex()
			for _, child in ipairs(picker:GetDescendants()) do
				if child:IsA("GuiObject") then
					child.ZIndex = 100001
				end
			end
		end
		setZIndex()
		redraw()

		local controller = { frame = picker }
		function controller:GetColor()
			return color
		end
		function controller:SetColor(nextColor, silent)
			color = nextColor or Color3.new(1, 1, 1)
			syncStoredHues(color)
			snapshot = color
			redraw()
			if not silent and callback then
				callback(color)
			end
		end
		function controller:SetMode(nextMode)
			for _, candidate in ipairs(MODE_ORDER) do
				if candidate == nextMode then
					mode = candidate
					redraw()
					return true
				end
			end
			return false
		end
		function controller:GetMode()
			return mode
		end
		function controller:Confirm()
			closeConfirmed()
		end
		function controller:Cancel()
			closeCancelled()
		end

		picker.Visible = false
		return picker, controller
	end

	UI.colorPickerSize = function(footerEnabled)
		return UDim2.fromOffset(PICKER_WIDTH, 424 + (footerEnabled ~= false and FOOTER_HEIGHT or 0))
	end
end
