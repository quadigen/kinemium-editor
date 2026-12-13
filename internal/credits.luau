if (IsServer or IsClient) or IsPlaytest then
	return nil
end
local UI = require("@internal/editor_ui")

local Project = game.Project

local colors = UI.tokens.color
local tokens = UI.tokens

return function(page, windowControls, gui)
	local creditsPage = page

	local CREDITS_MARGIN = tokens.space.lg
	local CREDIT_ROW_HEIGHT = 56

	local peopleToCredit = {
		{
			Name = "devcell",
			Role = "Creator and lead maintainer",
		},
		{
			Name = "Nicobloxy",
			Role = "Windows Tester & Modeller",
		},
		{
			Name = "Lynxmountain",
			Role = "MacOS tester & Contributor",
		},
		{
			Name = "Abby",
			Role = "Linux tester",
		},
		{
			Name = "Contrastual",
			Role = "Contributor (old repo)",
		},
	}

	local technologies = {
		{
			Name = "Odin",
			Description = "Native engine runtime and systems programming",
		},
		{
			Name = "Luau",
			Description = "Scripting language and game runtime API",
		},
		{
			Name = "SDL3",
			Description = "Windowing, input, and platform integration",
		},
		{
			Name = "Skia",
			Description = "2D rendering and editor user interface",
		},
		{
			Name = "Filament",
			Description = "Physically based 3D rendering",
		},
		{
			Name = "Jolt Physics",
			Description = "3D rigid body physics and collision",
		},
		{
			Name = "Tabler icons",
			Description = "Explorer icons",
		},
		{
			Name = "Codicons",
			Description = "Code editor symbol icons · © Microsoft Corporation, CC BY 4.0",
		},
		{
			Name = "Manifold",
			Description = "CSG and Unions",
		},
		{
			Name = "MINIAUDIO",
			Description = "Sounds and music",
		},
	}

	local creditsScroll = Instance.new("ScrollingFrame")

	creditsScroll.Name = "CreditsScroll"
	creditsScroll.Position = UDim2.new(0, CREDITS_MARGIN, 0, CREDITS_MARGIN)

	creditsScroll.Size = UDim2.new(1, -(CREDITS_MARGIN * 2), 1, -(CREDITS_MARGIN * 2))

	creditsScroll.BackgroundTransparency = 1
	creditsScroll.BorderSizePixel = 0
	creditsScroll.ClipsDescendants = true

	creditsScroll.CanvasPosition = Vector2.new(0, 0)
	creditsScroll.ScrollingEnabled = true
	creditsScroll.ScrollSpeed = 42
	creditsScroll.SmoothScrollingEnabled = true
	creditsScroll.ScrollSmoothness = 18

	creditsScroll.ScrollBarThickness = 6
	creditsScroll.ScrollBarImageColor3 = tokens.color.subtext
	creditsScroll.ScrollBarImageTransparency = 0.35
	creditsScroll.ScrollBarAutoHide = true

	creditsScroll.Parent = creditsPage

	local scrollCorner = Instance.new("UISquircle")
	scrollCorner.Radius = UDim.new(0, 15)
	scrollCorner.Parent = creditsScroll

	local creditsLayout = Instance.new("UIListLayout")

	creditsLayout.FillDirection = Enum.FillDirection.Vertical
	creditsLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	creditsLayout.VerticalAlignment = Enum.VerticalAlignment.Top

	creditsLayout.Padding = UDim.new(0, 10)

	creditsLayout.PaddingTop = UDim.new(0, 24)
	creditsLayout.PaddingBottom = UDim.new(0, 24)
	creditsLayout.PaddingLeft = UDim.new(0, 22)
	creditsLayout.PaddingRight = UDim.new(0, 22)

	creditsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	creditsLayout.Parent = creditsScroll

	local function sectionTitle(text, order)
		local label = UI.label(
			creditsScroll,
			text,
			UDim2.fromOffset(0, 0),
			UDim2.new(1, -44, 0, 30),
			tokens.type.title,
			tokens.color.text
		)
		label.Name = text
		label.LayoutOrder = order
		return label
	end

	local function creditRow(name, description, order)
		local row = UI.frame(
			creditsScroll,
			UDim2.new(0, 0, 0, 0),
			UDim2.new(1, -44, 0, CREDIT_ROW_HEIGHT),
			tokens.color.surface,
			10
		)

		row.LayoutOrder = order
		row.Parent = creditsScroll

		local nameLabel = UI.label(
			row,
			name,
			UDim2.new(0, 14, 0, 7),
			UDim2.new(1, -28, 0, 21),
			tokens.type.title,
			tokens.color.text
		)
		nameLabel.Name = "Name"

		local descriptionLabel = UI.label(
			row,
			description,
			UDim2.new(0, 14, 0, 29),
			UDim2.new(1, -28, 0, 18),
			tokens.type.small,
			tokens.color.subtext
		)
		descriptionLabel.Name = "Description"

		return row
	end

	-- Header

	local creditsLogo = UI.image(
		creditsScroll,
		"builtin://global-icons/KinemiumFull.png",
		UDim2.new(0, 0, 0, 0),
		UDim2.fromOffset(320, 120)
	)

	creditsLogo.LayoutOrder = 1
	creditsLogo.Parent = creditsScroll

	local creditsTitle = UI.label(
		creditsScroll,
		"Kinemium Engine",
		UDim2.fromOffset(0, 0),
		UDim2.new(1, -44, 0, 32),
		24,
		tokens.color.text
	)
	creditsTitle.Name = "Title"
	creditsTitle.Font = "builtin://fonts/EvenStevens.ttf"
	creditsTitle.TextXAlignment = Enum.TextXAlignment.Center
	creditsTitle.LayoutOrder = 2

	local subtitle = UI.label(
		creditsScroll,
		"An open sandbox game engine made for building standalone games.",
		UDim2.fromOffset(0, 0),
		UDim2.new(1, -44, 0, 42),
		tokens.type.body,
		tokens.color.subtext
	)
	subtitle.Name = "Subtitle"
	subtitle.TextWrapped = true
	subtitle.TextTruncate = Enum.TextTruncate.None
	subtitle.TextXAlignment = Enum.TextXAlignment.Center
	subtitle.LayoutOrder = 3

	-- People

	sectionTitle("People", 10)

	for index, person in pairs(peopleToCredit) do
		creditRow(person.Name, person.Role, 10 + index)
	end

	-- Technology

	sectionTitle("Core Technology", 100)

	for index, technology in pairs(technologies) do
		creditRow(technology.Name, technology.Description, 100 + index)
	end

	-- Open source

	sectionTitle("Open Source", 200)

	local openSource = UI.label(
		creditsScroll,
		"Kinemium is built with open-source software and libraries. "
			.. "Thanks to their maintainers and contributors for making "
			.. "these projects available.",
		UDim2.fromOffset(0, 0),
		UDim2.new(1, -44, 0, 64),
		tokens.type.small,
		tokens.color.subtext
	)
	openSource.TextWrapped = true
	openSource.TextTruncate = Enum.TextTruncate.None
	openSource.TextYAlignment = Enum.TextYAlignment.Top
	openSource.LayoutOrder = 201

	-- Footer

	local footer = UI.label(
		creditsScroll,
		"Made with Kinemium",
		UDim2.fromOffset(0, 0),
		UDim2.new(1, -44, 0, 40),
		tokens.type.small,
		tokens.color.subtext
	)
	footer.TextTransparency = 0.25
	footer.TextXAlignment = Enum.TextXAlignment.Center
	footer.LayoutOrder = 300

	-- Canvas height

	local PEOPLE_HEIGHT = #peopleToCredit * (CREDIT_ROW_HEIGHT + 10)

	local TECHNOLOGY_HEIGHT = #technologies * (CREDIT_ROW_HEIGHT + 10)

	local canvasHeight = 260 + PEOPLE_HEIGHT + TECHNOLOGY_HEIGHT + 220

	creditsScroll.CanvasSize = UDim2.new(0, 0, 0, canvasHeight)
end
