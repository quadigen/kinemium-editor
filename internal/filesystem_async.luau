local NativeFilesystem = game:GetService("Filesystem")
local Project = game:GetService("Project")

local Filesystem = {}

local function request(method, path, argument, content)
	local requestId = NativeFilesystem:RequestAsync(
		method,
		type(path) == "string" and path or "",
		type(argument) == "string" and argument or "",
		type(content) == "string" and content or ""
	)
	if type(requestId) ~= "number" then
		error("Could not queue filesystem request: " .. tostring(method), 2)
	end

	while true do
		local complete, result, requestError = NativeFilesystem:PollAsync(requestId)
		if complete then
			if requestError ~= nil then
				error(tostring(requestError), 2)
			end
			return result
		end
		task.wait()
	end
end

function Filesystem:PathExists(path)
	return request("PathExists", path)
end

function Filesystem:IsDirectory(path)
	return request("IsDirectory", path)
end

function Filesystem:CreateFile(parent, name)
	return request("CreateFile", parent, name)
end

function Filesystem:CreateFolder(parent, name)
	return request("CreateFolder", parent, name)
end

function Filesystem:DeletePath(path)
	return request("DeletePath", path)
end

function Filesystem:DeleteFile(path)
	return request("DeleteFile", path)
end

function Filesystem:RenamePath(path, name)
	return request("RenamePath", path, name)
end

function Filesystem:MovePath(path, destination)
	return request("MovePath", path, destination)
end

function Filesystem:CopyPath(path, destination)
	return request("CopyPath", path, destination)
end

function Filesystem:ReadFile(path)
	return request("ReadFile", path)
end

function Filesystem:GetFileVersion(path)
	return request("GetFileVersion", path)
end

function Filesystem:WriteFile(path, content)
	return request("WriteFile", path, "", content)
end

function Filesystem:WriteFileAtomic(path, content)
	return request("WriteFileAtomic", path, "", content)
end

function Filesystem:HashSource(source)
	return NativeFilesystem:HashSource(source)
end

function Filesystem:ExtractZip(path, destination)
	return request("ExtractZip", path, destination)
end

function Filesystem:GetProjectEntries(path)
	for attempt = 1, 200 do
		local entries = Project:GetProjectEntriesAsync(path)
		if type(entries) == "table" then
			return entries
		end
		task.wait(0.025)
	end
	error("Timed out while reading project directory: " .. tostring(path), 2)
end

return Filesystem
