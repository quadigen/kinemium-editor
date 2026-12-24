local UI = require("@internal/editor_ui")
local ImageFormats = require("@internal/image_formats")
local ProjectAssets = require("@internal/project_assets")

local Assets = {}

local SOUNDS = { wav = true, mp3 = true, ogg = true, flac = true }
local MESHES = { glb = true, gltf = true, obj = true, fbx = true, stl = true }
local FONTS = { ttf = true, otf = true }

function Assets.extension(uri)
	local path = string.match(uri, "^[^%?#]*") or uri
	return string.lower(string.match(path, "%.(%w+)$") or "")
end

function Assets.kind(uri, context)
	local extension = Assets.extension(uri)
	if extension == "svg" or ImageFormats.supports("x." .. extension) then
		return "Image"
	elseif SOUNDS[extension] then
		return "Sound"
	elseif MESHES[extension] then
		return "Mesh"
	elseif FONTS[extension] then
		return "Font"
	elseif extension ~= "" then
		return "File"
	end
	local property = string.match(context or "", "([%a_][%w_]*)%s*=%s*$") or ""
	if string.find(property, "[Ss]ound") or string.find(property, "[Aa]udio") then
		return "Sound"
	elseif string.find(property, "[Mm]esh") then
		return "Mesh"
	elseif string.find(property, "[Aa]nimation") then
		return "File"
	end
	return "Image"
end

function Assets.browse(accepts, onPicked)
	task.spawn(function()
		local ok, path = pcall(function()
			return game:GetService("DialogService"):PickFile()
		end)
		if not ok or type(path) ~= "string" or path == "" then
			return
		end
		if not accepts(Assets.kind(path)) then
			UI.toast("code-asset", {
				type = "warning",
				title = "Unsupported file",
				message = "That file type can't be used here.",
			})
			return
		end
		local uri = ProjectAssets.uri(path)
		if uri == path then
			local imported, result = pcall(function()
				return game:GetService("AssetService"):ImportFile(path)
			end)
			if not imported or type(result) ~= "string" or result == "" then
				UI.toast("code-asset", {
					type = "error",
					title = "Import failed",
					message = tostring(result),
				})
				return
			end
			uri = result
		end
		if not string.find(uri, "[\"'\\\n]") then
			onPicked(uri)
		end
	end)
end

return Assets
