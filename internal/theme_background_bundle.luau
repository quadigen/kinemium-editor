-- Packs local window background images into shareable theme JSON.
-- On import, extracts the image alongside the selected JSON file so themes
-- keep working across machines and Editor restarts.
local Http = game:GetService("HttpService")
local Encoding = game:GetService("EncodingService")
local Filesystem = game:GetService("Filesystem")

local MAX_BYTES = 8 * 1024 * 1024
local FORMATS = { png = true, jpg = true, jpeg = true, webp = true, gif = true, svg = true }
local FONT_FORMATS = { ttf = true, otf = true }

local function extension(path)
	if type(path) ~= "string" then
		return nil
	end
	local ext = path:lower():match("%.([%a%d]+)$")
	return FORMATS[ext] and ext or nil
end

local function fontExtension(path)
	if type(path) ~= "string" then
		return nil
	end
	local ext = path:lower():match("%.([%a%d]+)$")
	return FONT_FORMATS[ext] and ext or nil
end

local function builtinSource(source)
	return source:sub(1, 10) == "builtin://" or source:sub(1, 10) == "project://"
end

local function safeFileName(name)
	local result = tostring(name):gsub("[^%w_-]", "_"):sub(1, 48)
	return result ~= "" and result or "theme"
end

local function decodeJSON(data)
	local ok, object = pcall(function()
		return Http:JSONDecode(data)
	end)
	if not ok or type(object) ~= "table" or object.format ~= "kinemium-theme" or object.version ~= 1 then
		return nil, "Invalid theme JSON format"
	end
	if type(object.tokens) ~= "table" then
		return nil, "Theme tokens must be an object"
	end
	-- Older version-1 themes do not have window tokens; they still import.
	if object.windowImage ~= nil and type(object.tokens.window) ~= "table" then
		return nil, "Embedded image requires window settings"
	end
	return object
end

local function validImage(bytes, ext)
	if type(bytes) ~= "string" or #bytes < 8 or #bytes > MAX_BYTES then
		return false
	end
	if ext == "png" then
		return bytes:sub(1, 8) == "\137PNG\r\n\26\n"
	end
	if ext == "jpg" or ext == "jpeg" then
		return bytes:sub(1, 3) == "\255\216\255"
	end
	if ext == "webp" then
		return bytes:sub(1, 4) == "RIFF" and bytes:sub(9, 12) == "WEBP"
	end
	if ext == "gif" then
		local sig = bytes:sub(1, 6)
		return sig == "GIF87a" or sig == "GIF89a"
	end
	if ext == "svg" then
		return bytes:sub(1, 512):lower():find("<svg", 1, true) ~= nil
	end
	return false
end

local function validFont(bytes)
	if type(bytes) ~= "string" or #bytes < 12 or #bytes > MAX_BYTES then
		return false
	end
	local magic = bytes:sub(1, 4)
	return magic == "\0\1\0\0" or magic == "OTTO" or magic == "true"
end

local function writeAlongside(directory, stem, label, ext, bytes)
	local base = directory .. "/" .. stem .. "-" .. label
	local path = base .. "." .. ext
	local n = 2
	while Filesystem:PathExists(path) do
		path = base .. "-" .. n .. "." .. ext
		n += 1
		if n > 100 then
			return nil
		end
	end
	local written, result = pcall(function()
		return Filesystem:WriteFileAtomic(path, bytes)
	end)
	if not written or result ~= true then
		return nil
	end
	return path
end

local module = {}

function module.pack(data)
	local object, err = decodeJSON(data)
	if not object then
		return nil, err
	end

	local packed = false
	local window = object.tokens.window or {}
	local source = window.backgroundImage
	if type(source) == "string" and source ~= "" and not builtinSource(source) then
		local ext = extension(source)
		if not ext then
			return nil, "Window background is not a supported image"
		end
		local ok, bytes = pcall(function()
			return Filesystem:ReadFile(source)
		end)
		if not ok or not validImage(bytes, ext) then
			return nil, "Background file is missing, invalid, or exceeds 8 MB"
		end
		local encodedOK, encoded = pcall(function()
			return Encoding:EncodeBase64(bytes)
		end)
		if not encodedOK or type(encoded) ~= "string" then
			return nil, "Could not encode window background"
		end
		object.windowImage = { extension = ext, base64 = encoded }
		packed = true
	end

	local fontTokens = object.tokens.font or {}
	local family = fontTokens.family
	if type(family) == "string" and family ~= "" and not builtinSource(family) then
		local fontExt = fontExtension(family)
		if not fontExt then
			return nil, "Theme font is not a supported TTF/OTF file"
		end
		local fontOk, fontBytes = pcall(function()
			return Filesystem:ReadFile(family)
		end)
		if not fontOk or not validFont(fontBytes) then
			return nil, "Theme font file is missing, invalid, or exceeds 8 MB"
		end
		local fontEncodedOK, fontEncoded = pcall(function()
			return Encoding:EncodeBase64(fontBytes)
		end)
		if not fontEncodedOK or type(fontEncoded) ~= "string" then
			return nil, "Could not encode theme font"
		end
		object.fontFile = { extension = fontExt, base64 = fontEncoded }
		packed = true
	end

	if not packed then
		return data
	end

	local jsonOK, result = pcall(function()
		return Http:JSONEncode(object)
	end)
	if not jsonOK then
		return nil, "Could not package theme files"
	end
	return result
end

function module.unpack(data, importedJsonPath)
	if type(data) ~= "string" or #data > MAX_BYTES * 2 then
		return nil, "Theme JSON is too large"
	end
	local object, err = decodeJSON(data)
	if not object then
		return nil, err
	end
	if object.windowImage == nil and object.fontFile == nil then
		return data
	end

	local normalized = importedJsonPath:gsub("\\", "/")
	local directory = normalized:match("^(.*)/[^/]+$")
	if not directory or directory == "" then
		return nil, "Theme JSON must be imported from an existing folder"
	end
	local stem = safeFileName(object.name or "theme")

	if object.windowImage ~= nil then
		local image = object.windowImage
		if
			type(image) ~= "table"
			or not FORMATS[image.extension]
			or type(image.base64) ~= "string"
			or #image.base64 > (MAX_BYTES * 4 / 3 + 8)
		then
			return nil, "Invalid embedded window image"
		end
		local ok, bytes = pcall(function()
			return Encoding:DecodeBase64(image.base64)
		end)
		if not ok or not validImage(bytes, image.extension) then
			return nil, "Embedded window image is invalid or too large"
		end
		local path = writeAlongside(directory, stem, "background", image.extension, bytes)
		if not path then
			return nil, "Could not save imported image alongside theme JSON"
		end
		object.tokens.window.backgroundImage = path
		object.windowImage = nil
	end

	if object.fontFile ~= nil then
		local fontFile = object.fontFile
		if
			type(fontFile) ~= "table"
			or not FONT_FORMATS[fontFile.extension]
			or type(fontFile.base64) ~= "string"
			or #fontFile.base64 > (MAX_BYTES * 4 / 3 + 8)
		then
			return nil, "Invalid embedded theme font"
		end
		local ok, bytes = pcall(function()
			return Encoding:DecodeBase64(fontFile.base64)
		end)
		if not ok or not validFont(bytes) then
			return nil, "Embedded theme font is invalid or too large"
		end
		local path = writeAlongside(directory, stem, "font", fontFile.extension, bytes)
		if not path then
			return nil, "Could not save imported font alongside theme JSON"
		end
		object.tokens.font = object.tokens.font or {}
		object.tokens.font.family = path
		object.fontFile = nil
	end

	local jsonOK, unpacked = pcall(function()
		return Http:JSONEncode(object)
	end)
	if not jsonOK then
		return nil, "Could not prepare imported theme"
	end
	return unpacked
end

return module
