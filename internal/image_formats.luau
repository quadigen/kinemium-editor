local extensions = {
	"png", "jpg", "jpeg", "bmp", "gif", "webp", "tga", "ico", "dds", "ktx", "ktx2",
	"exr", "hdr", "qoi", "psd", "ppm", "pgm", "pnm",
}

local supported = {}
for _, extension in ipairs(extensions) do
	supported[extension] = true
end

return {
	extensions = extensions,

	supports = function(path)
		return supported[string.lower(string.match(path, "%.(%w+)$") or "")] == true
	end,
}
