local AssetService = game:GetService("AssetService")

local MAX_IMAGE_SIZE = 1024

local Preview = {}

function Preview.resolution(surface, scale)
	local size = surface.AbsoluteSize or Vector2.new(1280, 720)
	local valid = size.X >= 16 and size.Y >= 9
	local width = if valid then size.X else 1280
	local height = if valid then size.Y else 720
	local factor = math.min(scale, MAX_IMAGE_SIZE / math.max(width, height))
	return math.clamp(math.floor(width * factor + 0.5), 16, MAX_IMAGE_SIZE),
		math.clamp(math.floor(height * factor + 0.5), 9, MAX_IMAGE_SIZE)
end

local function createImage(width, height)
	local options = { Size = Vector2.new(width, height) }
	local ok, image = pcall(function()
		return AssetService:CreateEditableImage(options)
	end)
	return if ok and image then image else AssetService:CreateImage(options)
end

function Preview.new(surface, width, height)
	local ok, image = pcall(createImage, width, height)
	if not ok or not image then
		error("Could not create the path tracer image", 0)
	end
	image.Parent = surface
	local label = Instance.new("ImageLabel")
	label.Name = "PathTracerPreview"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Image = image
	label.ZIndex = 0
	label.Parent = surface
	return { Image = image, Label = label }
end

function Preview.show(preview, pixels)
	preview.Image:WritePixelsBuffer(Vector2.new(0, 0), preview.Image.Size, pixels)
end

function Preview.destroy(preview)
	preview.Image:Destroy()
	preview.Label:Destroy()
end

return Preview
