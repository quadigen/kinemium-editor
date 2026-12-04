if (IsServer or IsClient) or IsPlaytest then
	return nil
end
local UI = require("@internal/editor_ui")

local Packages = game:GetService("Packages")
local MatrixService = game:GetService("MatrixService")
local HttpService = game:GetService("HttpService")
local tokens = UI.tokens
local marketplaceLayoutMode = "List"
local PackageDetails = require("@internal/package_details")
local Publisher = require("@internal/marketplace_publisher")

local NATIVE_CAPABILITY_LABELS = {
	http = "HTTP requests",
	logging = "Engine logging",
	filesystem = "Private plugin files (read/write/delete)",
	datastore = "Persistent plugin data",
	assets = "Loaded/project asset reads",
	input = "Input-device state",
	workspace = "Workspace state",
	gui = "GUI selection presence",
	physics = "Physics raycasts",
	camera = "Camera state (read-only)",
	lighting = "Lighting state (read-only)",
	collection = "Collection-tag queries (read-only)",
	terrain = "Terrain statistics (read-only)",
	audio = "Audio statistics (read-only)",
	instances = "Instance/class counts (read-only)",
	settings = "Declared extension settings (read-only)",
}

local function formatNativeCapabilities(values)
	local labels = {}
	for _, value in ipairs(values) do
		if type(value) == "string" and value ~= "" then
			table.insert(labels, (NATIVE_CAPABILITY_LABELS[value] or value) .. " (" .. value .. ")")
		end
	end
	return #labels > 0 and table.concat(labels, ", ") or "None declared"
end

return function(page, windowControls, gui)
	local BUTTON_SIZE = 28
	local CONTROL_GAP = tokens.space.sm
	local marketplacePlugins = {}
	local marketplacePage = windowControls.pages.Marketplace

	local MARKETPLACE_MARGIN = tokens.space.lg
	local MARKETPLACE_CONTROLS_HEIGHT = 30
	local MARKETPLACE_SERVER_GAP = 8
	local MARKETPLACE_CONTROLS_TOTAL_HEIGHT = MARKETPLACE_CONTROLS_HEIGHT * 2 + MARKETPLACE_SERVER_GAP
	local MARKETPLACE_GAP = 10

	local marketplaceControlsY = MARKETPLACE_MARGIN
	local marketplaceControls = UI.frame(
		marketplacePage,
		UDim2.new(0, MARKETPLACE_MARGIN, 0, marketplaceControlsY),
		UDim2.new(1, -(MARKETPLACE_MARGIN * 2), 0, MARKETPLACE_CONTROLS_TOTAL_HEIGHT),
		tokens.color.surfaceAlt,
		0
	)

	marketplaceControls.BackgroundTransparency = 1
	marketplaceControls.Parent = marketplacePage

	local marketplaceSearch = UI.input(
		marketplaceControls,
		"Search packages…",
		UDim2.new(0, 0, 0, 0),
		UDim2.new(1, -(BUTTON_SIZE * 3 + CONTROL_GAP * 3), 0, BUTTON_SIZE),
		{
			text = "",
			maxLength = 64,
			selectAllOnFocus = true,
			focusColor = tokens.color.accent,
		}
	)

	local refreshMarketplace = UI.iconButton(
		marketplaceControls,
		"builtin://global-icons/refresh.svg",
		UDim2.new(1, -BUTTON_SIZE, 0, 0),
		UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
		function() end,
		{
			bgTransparency = 0,
		}
	)

	local marketplaceServer = UI.input(
		marketplaceControls,
		"Marketplace server (e.g. https://opus.quadigen.com)",
		UDim2.new(0, 0, 0, MARKETPLACE_CONTROLS_HEIGHT + MARKETPLACE_SERVER_GAP),
		UDim2.new(1, 0, 0, MARKETPLACE_CONTROLS_HEIGHT),
		{
			text = Packages.MarketplaceServer,
			maxLength = 256,
			selectAllOnFocus = true,
			focusColor = tokens.color.accent,
		}
	)

	local marketplaceListY = marketplaceControlsY + MARKETPLACE_CONTROLS_TOTAL_HEIGHT + MARKETPLACE_GAP

	local marketplaceList = UI.create("ScrollingFrame", {
		Name = "MarketplaceResults",
		Position = UDim2.new(0, MARKETPLACE_MARGIN, 0, marketplaceListY),
		Size = UDim2.new(1, -(MARKETPLACE_MARGIN * 2), 1, -(marketplaceListY + MARKETPLACE_MARGIN)),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 6,
		ScrollBarImageColor3 = tokens.color.subtext,
		CanvasSize = UDim2.fromOffset(0, 0),
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ClipsDescendants = true,
	}, marketplacePage)
	local marketplaceCorner = UI.corner(marketplaceList, tokens.radius.md)

	local marketplaceLayout = Instance.new("UIListLayout")
	marketplaceLayout.FillDirection = Enum.FillDirection.Horizontal
	marketplaceLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
	marketplaceLayout.VerticalAlignment = Enum.VerticalAlignment.Top
	marketplaceLayout.Wraps = true
	marketplaceLayout.MaxItemsPerLine = 4
	marketplaceLayout.Padding = UDim.new(0, 10)
	marketplaceLayout.LinePadding = UDim.new(0, 10)
	marketplaceLayout.PaddingLeft = UDim.new(0, 10)
	marketplaceLayout.PaddingRight = UDim.new(0, 10)
	marketplaceLayout.PaddingTop = UDim.new(0, 10)
	marketplaceLayout.PaddingBottom = UDim.new(0, 10)
	marketplaceLayout.SortOrder = Enum.SortOrder.LayoutOrder
	marketplaceLayout.Parent = marketplaceList
	local function syncMarketplaceCanvas()
		local count = #marketplacePlugins
		local expected
		if marketplaceLayoutMode == "Grid" then
			local columns = math.clamp(math.floor((math.max(0, marketplaceList.AbsoluteSize.X - 20) + 10) / 310), 1, 4)
			expected = math.ceil(count / columns) * 246 + 20
		else
			expected = count * 132 + 20
		end
		local measured = marketplaceLayout.AbsoluteContentSize.Y + 20
		marketplaceList.CanvasSize = UDim2.fromOffset(0, math.max(expected, measured))
	end
	marketplaceLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(syncMarketplaceCanvas)
	marketplaceList:GetPropertyChangedSignal("AbsoluteSize"):Connect(syncMarketplaceCanvas)

	local function updateMarketplaceLayout()
		if marketplaceLayoutMode == "Grid" then
			marketplaceLayout.FillDirection = Enum.FillDirection.Horizontal
			marketplaceLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
			marketplaceLayout.VerticalAlignment = Enum.VerticalAlignment.Top

			marketplaceLayout.Wraps = true
			marketplaceLayout.MaxItemsPerLine = 4
			marketplaceLayout.Padding = UDim.new(0, 10)
			marketplaceLayout.LinePadding = UDim.new(0, 10)
		else
			marketplaceLayout.FillDirection = Enum.FillDirection.Vertical
			marketplaceLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
			marketplaceLayout.VerticalAlignment = Enum.VerticalAlignment.Top

			marketplaceLayout.Wraps = false
			marketplaceLayout.MaxItemsPerLine = 1
			marketplaceLayout.Padding = UDim.new(0, 8)
			marketplaceLayout.LinePadding = UDim.new(0, 0)
		end
	end

	local marketplaceImageCache = {}

	local function firstValue(...)
		-- `ipairs({...})` stops at the first nil; many marketplace API fields
		-- use alternate names, so their fallbacks must still be inspected.
		for index = 1, select("#", ...) do
			local value = select(index, ...)
			if value ~= nil and value ~= "" then
				return value
			end
		end

		return nil
	end

	local function stringList(value)
		local result = {}

		if type(value) ~= "table" then
			return result
		end

		for _, entry in ipairs(value) do
			if type(entry) == "string" then
				table.insert(result, entry)
			end
		end

		return result
	end

	local function packageEntries(response)
		if type(response) ~= "table" then
			return {}
		end

		if response[1] ~= nil then
			return response
		end

		for _, key in ipairs({ "packages", "results", "items", "entries", "data" }) do
			if type(response[key]) == "table" then
				return response[key]
			end
		end

		return {}
	end

	local function marketplaceRequest(path, callback)
		local server = Packages.MarketplaceServer
		if type(server) ~= "string" or server == "" then
			callback(false, nil, "No marketplace server configured.")
			return
		end

		local url = string.gsub(server, "/+$", "") .. "/_kinemium/v1" .. path
		local started, startError = pcall(function()
			HttpService:GetAsync(url, function(success, body)
				if not success then
					callback(false, nil, "Marketplace request failed.")
					return
				end

				local decoded, data = pcall(function()
					return HttpService:JSONDecode(body)
				end)
				if not decoded or type(data) ~= "table" then
					callback(false, nil, "Marketplace returned invalid JSON.")
					return
				end
				callback(true, data)
			end)
		end)

		if not started then
			callback(false, nil, tostring(startError))
		end
	end

	local function normalizePackage(entry)
		if type(entry) ~= "table" then
			return nil
		end

		if type(entry.package) == "table" then
			entry = entry.package
		elseif type(entry.Package) == "table" then
			entry = entry.Package
		end

		local manifest = entry.manifest or entry.Manifest or {}
		local assets = entry.assets or entry.Assets or {}

		local namespace = firstValue(
			entry.namespace,
			entry.Namespace,
			manifest.namespace,
			manifest.Namespace,
			entry.owner,
			entry.Owner
		)
		local name = firstValue(entry.name, entry.Name, manifest.name, manifest.Name, "Unknown Package")
		local version = firstValue(entry.version, entry.Version, manifest.version, manifest.Version, "?")
		local description = firstValue(
			entry.description,
			entry.Description,
			manifest.description,
			manifest.Description,
			"No description provided."
		)
		local packageType = firstValue(entry.type, entry.Type, manifest.type, manifest.Type, "package")
		local tags = stringList(firstValue(entry.tags, entry.Tags, manifest.tags, manifest.Tags))
		local icon = firstValue(
			entry.iconUrl,
			entry.icon_url,
			assets.iconUrl,
			assets.IconUrl,
			assets.icon_url,
			entry.icon,
			manifest.icon,
			manifest.Icon
		)
		local thumbnail = firstValue(
			entry.thumbnailUrl,
			entry.thumbnail_url,
			assets.thumbnailUrl,
			assets.ThumbnailUrl,
			assets.thumbnail_url,
			entry.thumbnail,
			manifest.thumbnail,
			manifest.Thumbnail
		)

		return {
			Slug = namespace and (namespace .. "/" .. name) or name,
			Namespace = namespace,
			Name = name,
			PackageId = firstValue(entry.packageId, entry.PackageId, entry.package_id, ""),
			License = firstValue(entry.license, entry.License, ""),
			Visibility = firstValue(entry.visibility, entry.Visibility, ""),
			ReviewStatus = firstValue(entry.reviewStatus, entry.review_status, ""),
			Rating = entry.rating or entry.Rating,
			AcquisitionCount = firstValue(
				entry.acquisitionCount,
				entry.acquisition_count,
				entry.downloads,
				entry.DownloadCount,
				entry.download_count,
				0
			),
			Downloads = firstValue(entry.downloads, entry.DownloadCount, entry.download_count, 0),
			UpdatedAt = firstValue(
				entry.updatedAt,
				entry.updated_at,
				entry.publishedAt,
				entry.published_at,
				entry.createdAt,
				entry.created_at,
				""
			),
			Manifest = {
				Name = name,
				Version = version,
				Description = description,
				Author = namespace,
				Type = packageType,
				Keywords = tags,
			},
			Assets = {
				IconUrl = icon or "",
				ThumbnailUrl = thumbnail or "",
			},
			Raw = entry,
		}
	end

	local function resolveAssetUrl(url)
		if type(url) ~= "string" or url == "" then
			return ""
		end

		if url:match("^https?://") then
			return url
		end

		if url:sub(1, 2) == "//" then
			return "https:" .. url
		end

		local server = Packages.MarketplaceServer

		if type(server) ~= "string" or server == "" then
			return url
		end

		return string.gsub(server, "/+$", "") .. "/" .. string.gsub(url, "^/+", "")
	end

	local function resolveImageSource(url)
		if type(url) ~= "string" or url == "" then
			return nil, nil
		end

		if string.sub(url, 1, 6) == "mxc://" then
			local session = MatrixService.Session

			if
				type(session) ~= "table"
				or type(session.homeserver) ~= "string"
				or type(session.accessToken) ~= "string"
			then
				return nil, nil
			end

			local resolved = MatrixService:MxcToHttp(session.homeserver, url, {
				authenticated = true,
			})

			if not resolved then
				return nil, nil
			end

			return resolved, {
				Authorization = "Bearer " .. session.accessToken,
			}
		end

		return resolveAssetUrl(url), nil
	end

	local function setCardImage(image, url)
		local headers
		url, headers = resolveImageSource(url)

		if not url or url == "" then
			return
		end

		local cached = marketplaceImageCache[url]

		if cached then
			image.Image = cached

			return
		end

		local started, startError = pcall(function()
			HttpService:GetImageBytesAsync(url, headers or {}, function(ok, content)
				if ok and content and UI.isAlive(image) then
					marketplaceImageCache[url] = content
					image.Image = content
				end
			end)
		end)
		if not started then
			print("[Marketplace] Image request could not start:", tostring(startError))
		end
	end

	local function isNativePackage(plugin, data, versionEntry)
		local function hasNativeMarker(value)
			if type(value) ~= "table" then
				return false
			end
			if value.isNative == true or value.nativePlugin == true or value.native == true then
				return true
			end
			if type(value.tags) == "table" then
				for _, tag in ipairs(value.tags) do
					if type(tag) == "string" then
						local lower = string.lower(tag)
						if lower == "native" or lower == "native-plugin" or lower == "native-extension" then
							return true
						end
					end
				end
			end
			for _, key in ipairs({ "runtime", "language", "kind", "type", "itemType" }) do
				local category = value[key]
				if type(category) == "string" then
					category = string.lower(tostring(category)):gsub("_", "-")
					if category == "native" or category == "native-plugin" or category == "native-extension" then
						return true
					end
				end
			end
			local library = firstValue(value.library, value.Library, value.binary, value.Binary)
			if type(library) == "string" then
				local lower = string.lower(library)
				if lower:match("%.so$") or lower:match("%.dll$") or lower:match("%.dylib$") then
					return true
				end
			end
			return false
		end

		local candidates = {}
		local function addCandidate(value)
			if type(value) == "table" then
				table.insert(candidates, value)
			end
		end
		addCandidate(plugin)
		addCandidate(plugin.Manifest)
		addCandidate(plugin.Raw)
		addCandidate(data)
		addCandidate(versionEntry)
		if type(data) == "table" then
			addCandidate(data.package)
			addCandidate(data.manifest)
			addCandidate(data.version)
			addCandidate(data.latestVersion)
			addCandidate(data.packageData)
			if type(data.versions) == "table" then
				for _, entry in ipairs(data.versions) do
					addCandidate(entry)
					if type(entry) == "table" then
						addCandidate(entry.manifest)
						addCandidate(entry.Manifest)
					end
				end
			end
			if type(data.packageData) == "table" then
				addCandidate(data.packageData.package)
				addCandidate(data.packageData.manifest)
				addCandidate(data.packageData.Manifest)
				addCandidate(data.packageData.version)
				if type(data.packageData.version) == "table" then
					addCandidate(data.packageData.version.manifest)
					addCandidate(data.packageData.version.Manifest)
				end
			end
		end
		if type(versionEntry) == "table" then
			addCandidate(versionEntry.manifest)
			addCandidate(versionEntry.Manifest)
		end
		for _, candidate in ipairs(candidates) do
			if hasNativeMarker(candidate)
				or (type(candidate) == "table" and hasNativeMarker(candidate.manifest))
				or (type(candidate) == "table" and hasNativeMarker(candidate.Manifest)) then
				return true
			end
		end
		return false
	end

	local function nativePackageDisclosure(plugin, data, versionEntry)
		local candidates = {}
		local function addCandidate(value)
			if type(value) == "table" then
				table.insert(candidates, value)
			end
		end
		addCandidate(plugin)
		addCandidate(plugin.Manifest)
		addCandidate(plugin.Raw)
		addCandidate(data)
		addCandidate(versionEntry)
		if type(data) == "table" then
			addCandidate(data.package)
			addCandidate(data.manifest)
			addCandidate(data.version)
			addCandidate(data.latestVersion)
			if type(data.versions) == "table" then
				for _, entry in ipairs(data.versions) do
					addCandidate(entry)
					if type(entry) == "table" then
						addCandidate(entry.manifest)
						addCandidate(entry.Manifest)
					end
				end
			end
			addCandidate(data.packageData)
			if type(data.version) == "table" then
				addCandidate(data.version.manifest)
				addCandidate(data.version.Manifest)
			end
			if type(data.packageData) == "table" then
				addCandidate(data.packageData.package)
				addCandidate(data.packageData.manifest)
				addCandidate(data.packageData.Manifest)
				addCandidate(data.packageData.version)
				if type(data.packageData.version) == "table" then
					addCandidate(data.packageData.version.manifest)
				addCandidate(data.packageData.version.Manifest)
			end
			end
		end
		if type(versionEntry) == "table" then
			addCandidate(versionEntry.manifest)
			addCandidate(versionEntry.Manifest)
		end

		local mode
		local declaredCapabilities = {}
		for _, candidate in ipairs(candidates) do
			local nestedManifest = type(candidate.manifest) == "table" and candidate.manifest
				or (type(candidate.Manifest) == "table" and candidate.Manifest or nil)
			mode = mode or firstValue(candidate.execution, candidate.Execution,
				nestedManifest and nestedManifest.execution, nestedManifest and nestedManifest.Execution)
			local rawCapabilities = firstValue(candidate.capabilities, candidate.Capabilities,
				candidate.nativeCapabilities, candidate.NativeCapabilities,
				nestedManifest and nestedManifest.capabilities,
				nestedManifest and nestedManifest.Capabilities)
			if #declaredCapabilities == 0 and type(rawCapabilities) == "table" then
				declaredCapabilities = stringList(rawCapabilities)
			end
		end

		local modeLabel = "Not published"
		if type(mode) == "string" and mode ~= "" then
			if string.lower(mode) == "worker" then
				modeLabel = "Worker (separate process; Kinemium service calls are capability-gated)"
			elseif string.lower(mode) == "trusted-in-process" then
				modeLabel = "Trusted in-process (declared capabilities are NOT a sandbox)"
			else
				modeLabel = mode
			end
		end
		local capabilitiesLabel = #declaredCapabilities > 0
			and formatNativeCapabilities(declaredCapabilities)
			or "Not published with Marketplace metadata"
		return modeLabel, capabilitiesLabel
	end

	local downloadPending = false
	local function downloadPackage(plugin, data, versionEntry)
		if downloadPending then
			return
		end
		data = type(data) == "table" and data or {}
		local namespace =
			firstValue(data.namespace, data.Namespace, data.package and data.package.namespace, plugin.Namespace)
		local name = firstValue(data.name, data.Name, data.package and data.package.name, plugin.Name)
		local latest = firstValue(data.latestVersion, data.latest_version, data.version, plugin.Manifest.Version)
		local version = firstValue(
			versionEntry and versionEntry.version,
			versionEntry and versionEntry.Version,
			type(latest) == "table" and firstValue(latest.version, latest.Version) or latest
		)
		if
			type(namespace) ~= "string"
			or namespace == ""
			or type(name) ~= "string"
			or name == ""
			or type(version) ~= "string"
			or version == ""
		then
			UI.toast("marketplace-download", {
				type = "error",
				title = "Cannot download package",
				message = "The package name or version is missing.",
			})
			return
		end

		local function proceed()
			local started, startError = pcall(function()
				Packages:DownloadPackageAsync(namespace, name, version, function(success, result)
					downloadPending = false
					if not success then
						UI.toast(
							"marketplace-download",
							{ type = "error", title = "Download failed", message = tostring(result or "Unknown error") }
						)
						return
					end

					UI.toast(
						"marketplace-download",
						{ type = "success", title = "Package downloaded", message = name .. " v" .. version }
					)
					local managerLoaded, pluginManager = pcall(require, "@internal/plugins")
					if managerLoaded and type(pluginManager.Refresh) == "function" then
						pluginManager.Refresh()
					end
				end)
			end)
			if not started then
				downloadPending = false
				UI.toast(
					"marketplace-download",
					{ type = "error", title = "Download failed", message = tostring(startError) }
				)
			end
		end

		downloadPending = true
		if isNativePackage(plugin, data, versionEntry) then
			local executionLabel, capabilitiesLabel = nativePackageDisclosure(plugin, data, versionEntry)
			local risk = "Native code runs outside the Luau sandbox and may crash Kinemium. Only install code from a publisher you trust."
			if string.find(executionLabel, "Trusted in-process", 1, true) then
				risk = "This plugin executes inside Kinemium with the editor's process privileges. Its declared capabilities are NOT an enforced security boundary. It can access files, network, process memory and OS facilities available to Kinemium, and may crash the editor. Only install code from a publisher you trust."
			elseif string.find(executionLabel, "Worker", 1, true) then
				risk = "This plugin uses a separate worker process. Kinemium service requests are capability-gated; operating-system isolation varies by platform and is weaker on Windows. Only install code from a publisher you trust."
			end
			local disclosure = "Execution mode: " .. executionLabel
				.. "\nMarketplace-declared capabilities: " .. capabilitiesLabel
				.. "\n\n" .. risk
				.. "\nThe installed extension manifest is checked and its actual capabilities are shown again before loading. Marketplace declarations are not authoritative."
			local _, _, warning = UI.prompt({
				name = "NativeMarketplaceWarning",
				title = "Native plugin warning",
				description = disclosure,
				icon = "builtin://global-icons/Warning.svg",
				size = UDim2.fromOffset(535, 350),
				destroyOnClose = true,
				modal = true,
				dim = true,
				height = 400,
				closeOnBackdrop = false,
				buttonAlignment = "right",
				buttons = {
					{
						id = "cancel",
						text = "Cancel",
						role = "secondary",
						callback = function()
							downloadPending = false
						end,
					},
					{ id = "continue", text = "Install anyway", role = "danger", callback = proceed },
				},
			})
			warning:Open()
		else
			proceed()
		end
	end

	local details = PackageDetails(marketplacePage, {
		setImage = setCardImage,
		fetchAsync = function(plugin, callback)
			local path = "/marketplace/"
				.. HttpService:UrlEncode(plugin.Namespace)
				.. "/"
				.. HttpService:UrlEncode(plugin.Name)
			marketplaceRequest(path, callback)
		end,
		onOpen = function()
			marketplaceControls.Visible = false
			marketplaceList.Visible = false
		end,
		onClose = function()
			marketplaceControls.Visible = true
			marketplaceList.Visible = true
		end,
		onInstall = function(plugin, data)
			downloadPackage(plugin, data, nil)
		end,
		onDownload = function(plugin, data, item)
			downloadPackage(plugin, data, item)
		end,
	})

	local function openPackagePage(plugin)
		details:Open(plugin)
	end

	local function marketplaceListCard(plugin)
		local manifest = plugin.Manifest
		local assets = plugin.Assets
		local imageSource = assets.ThumbnailUrl ~= "" and assets.ThumbnailUrl or assets.IconUrl

		local card = UI.button(marketplaceList, "", UDim2.new(0, 0, 0, 0), UDim2.new(1, -20, 0, 124), function()
			openPackagePage(plugin)
		end, {
			color = tokens.color.surface,
			radius = 18,
			hoverColor = tokens.color.surface,
			pressedColor = tokens.color.surface,
		})

		card.Parent = marketplaceList
		card.ClipsDescendants = true

		local iconFrame = UI.frame(card, UDim2.new(0, 14, 0, 14), UDim2.fromOffset(92, 96), tokens.color.surfaceAlt, 12)

		iconFrame.ClipsDescendants = true
		iconFrame.Parent = card

		local icon = UI.image(iconFrame, "", UDim2.new(0, 0, 0, 0), UDim2.new(1, 0, 1, 0))

		icon.Parent = iconFrame
		setCardImage(icon, imageSource)

		local contentX = 118

		local title = Instance.new("TextLabel")
		title.Name = "Title"
		title.BackgroundTransparency = 1
		title.Position = UDim2.new(0, contentX, 0, 14)
		title.Size = UDim2.new(1, -(contentX + 170), 0, 24)
		title.Text = manifest.Name or "Unknown Package"
		title.TextColor3 = tokens.color.text
		title.TextSize = 18
		title.TextXAlignment = Enum.TextXAlignment.Left
		title.TextYAlignment = Enum.TextYAlignment.Center
		title.Parent = card

		local function pill(text, rightOffset, width)
			local tag = Instance.new("TextLabel")
			tag.Name = text
			tag.BackgroundColor3 = tokens.color.surfaceAlt
			tag.Position = UDim2.new(1, -rightOffset - width, 0, 12)
			tag.Size = UDim2.fromOffset(width, 22)
			tag.Text = text
			tag.TextColor3 = tokens.color.text
			tag.TextSize = 11
			tag.TextXAlignment = Enum.TextXAlignment.Center
			tag.TextYAlignment = Enum.TextYAlignment.Center
			tag.Parent = card

			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(0, 7)
			corner.Parent = tag
		end

		local right = 14

		local typeLabel = string.upper(tostring(manifest.Type or "package"))
		pill(typeLabel, right, math.max(58, #typeLabel * 7 + 16))

		right = right + math.max(58, #typeLabel * 7 + 16) + 6

		local versionLabel = "V" .. tostring(manifest.Version or "?")
		pill(versionLabel, right, math.max(44, #versionLabel * 7 + 16))

		right = right + math.max(44, #versionLabel * 7 + 16) + 6

		local keyword = "PACKAGE"

		if manifest.Keywords and #manifest.Keywords > 0 then
			keyword = string.upper(manifest.Keywords[1])
		end

		pill(keyword, right, math.max(58, #keyword * 7 + 16))

		local description = Instance.new("TextLabel")
		description.Name = "Description"
		description.BackgroundTransparency = 1
		description.Position = UDim2.new(0, contentX, 0, 42)
		description.Size = UDim2.new(1, -(contentX + 16), 0, 38)
		description.Text = manifest.Description or "No description provided."
		description.TextColor3 = tokens.color.text
		description.TextTransparency = 0.12
		description.TextSize = 14
		description.TextWrapped = true
		description.TextXAlignment = Enum.TextXAlignment.Left
		description.TextYAlignment = Enum.TextYAlignment.Top
		description.Parent = card

		local divider = Instance.new("Frame")
		divider.BorderSizePixel = 0
		divider.BackgroundColor3 = tokens.color.surfaceAlt
		divider.BackgroundTransparency = 0.35
		divider.Position = UDim2.new(0, contentX, 1, -36)
		divider.Size = UDim2.new(1, -(contentX + 16), 0, 1)
		divider.Parent = card

		local author = Instance.new("TextLabel")
		author.Name = "Author"
		author.BackgroundTransparency = 1
		author.Position = UDim2.new(0, contentX, 1, -28)
		author.Size = UDim2.new(0, 140, 0, 18)
		author.Text = "by " .. (manifest.Author or "unknown")
		author.TextColor3 = tokens.color.accent
		author.TextSize = 13
		author.TextXAlignment = Enum.TextXAlignment.Left
		author.TextYAlignment = Enum.TextYAlignment.Center
		author.Parent = card

		local stats = Instance.new("TextLabel")
		stats.Name = "Stats"
		stats.BackgroundTransparency = 1
		stats.AnchorPoint = Vector2.new(1, 0)
		stats.Position = UDim2.new(1, -14, 1, -28)
		stats.Size = UDim2.new(0, 220, 0, 18)

		stats.Text = string.format(
			"%s downloads   %s",
			tostring(plugin.Downloads or 0),
			string.sub(tostring(plugin.UpdatedAt or ""), 1, 10)
		)

		stats.TextColor3 = tokens.color.subtext
		stats.TextSize = 12
		stats.TextXAlignment = Enum.TextXAlignment.Right
		stats.TextYAlignment = Enum.TextYAlignment.Center
		stats.Parent = card

		local shadow = Instance.new("UIShadow")
		shadow.BlurRadius = UDim.new(0, 8)
		shadow.Enabled = false
		shadow.Parent = card

		card.MouseEnter:Connect(function()
			shadow.Enabled = true
		end)

		card.MouseLeave:Connect(function()
			shadow.Enabled = false
		end)

		return card
	end

	local function marketplaceGridCard(plugin)
		local manifest = plugin.Manifest
		local assets = plugin.Assets

		local imageSource = assets.ThumbnailUrl ~= "" and assets.ThumbnailUrl or assets.IconUrl

		local CARD_WIDTH = 300
		local CARD_HEIGHT = 236
		local THUMBNAIL_HEIGHT = 154

		local card = UI.button(
			marketplaceList,
			"",
			UDim2.new(0, 0, 0, 0),
			UDim2.fromOffset(CARD_WIDTH, CARD_HEIGHT),
			function()
				openPackagePage(plugin)
			end,
			{
				color = tokens.color.surface,
				radius = 14,
				hoverColor = tokens.color.surface,
				pressedColor = tokens.color.surface,
			}
		)

		card.Parent = marketplaceList
		card.ClipsDescendants = true

		-- Thumbnail

		local thumbnailFrame =
			UI.frame(card, UDim2.new(0, 0, 0, 0), UDim2.new(1, 0, 0, THUMBNAIL_HEIGHT), tokens.color.surfaceAlt, 0)

		thumbnailFrame.ClipsDescendants = true
		thumbnailFrame.Parent = card

		local thumbnail = UI.image(thumbnailFrame, "", UDim2.new(0, 0, 0, 0), UDim2.new(1, 0, 1, 0))

		thumbnail.Parent = thumbnailFrame
		setCardImage(thumbnail, imageSource)

		-- Title

		local title = Instance.new("TextLabel")
		title.Name = "Title"
		title.BackgroundTransparency = 1
		title.Position = UDim2.new(0, 10, 0, THUMBNAIL_HEIGHT + 9)
		title.Size = UDim2.new(1, -20, 0, 24)
		title.Text = manifest.Name or "Unknown Package"
		title.TextColor3 = tokens.color.text
		title.TextSize = 16
		title.TextXAlignment = Enum.TextXAlignment.Left
		title.TextYAlignment = Enum.TextYAlignment.Center
		title.Parent = card

		-- Author/version

		local metadata = Instance.new("TextLabel")
		metadata.Name = "Metadata"
		metadata.BackgroundTransparency = 1
		metadata.Position = UDim2.new(0, 10, 0, THUMBNAIL_HEIGHT + 34)
		metadata.Size = UDim2.new(1, -20, 0, 18)
		metadata.Text = "by " .. (manifest.Author or "unknown") .. "    v" .. (manifest.Version or "?")
		metadata.TextColor3 = tokens.color.subtext
		metadata.TextSize = 12
		metadata.TextXAlignment = Enum.TextXAlignment.Left
		metadata.TextYAlignment = Enum.TextYAlignment.Center
		metadata.Parent = card

		-- Bottom metadata

		local stats = Instance.new("TextLabel")
		stats.Name = "Stats"
		stats.BackgroundTransparency = 1
		stats.Position = UDim2.new(0, 10, 1, -27)
		stats.Size = UDim2.new(1, -20, 0, 18)
		stats.Text = string.format(
			"%s downloads   %s",
			tostring(plugin.Downloads or 0),
			string.sub(tostring(plugin.UpdatedAt or ""), 1, 10)
		)

		stats.TextColor3 = tokens.color.subtext
		stats.TextSize = 12
		stats.TextXAlignment = Enum.TextXAlignment.Left
		stats.TextYAlignment = Enum.TextYAlignment.Center
		stats.Parent = card

		local shadow = Instance.new("UIShadow")
		shadow.BlurRadius = UDim.new(0, 8)
		shadow.Enabled = false
		shadow.Parent = card

		card.MouseEnter:Connect(function()
			shadow.Enabled = true
		end)

		card.MouseLeave:Connect(function()
			shadow.Enabled = false
		end)

		return card
	end

	local function clearMarketplace()
		marketplaceList.CanvasPosition = Vector2.new(0, 0)
		for _, child in pairs(marketplaceList:GetChildren()) do
			if child ~= marketplaceLayout and child ~= marketplaceCorner then
				-- The cards own UI.button records; drop them before the
				-- Instances are destroyed so no rebuild touches a dead Instance.
				UI.forgetButtons(child)

				child:Destroy()
			end
		end
	end

	local function renderMarketplace()
		clearMarketplace()

		updateMarketplaceLayout()

		for _, plugin in ipairs(marketplacePlugins) do
			if marketplaceLayoutMode == "Grid" then
				marketplaceGridCard(plugin)
			else
				marketplaceListCard(plugin)
			end
		end
		syncMarketplaceCanvas()
	end

	local loaded = false
	local marketplaceLoadSerial = 0
	local function loadMarketplace()
		marketplaceLoadSerial += 1
		local serial = marketplaceLoadSerial
		local query = marketplaceSearch.Text
		local queryParts = {
			"sort=" .. HttpService:UrlEncode("recent"),
			"limit=" .. HttpService:UrlEncode("24"),
		}
		if query and query ~= "" then
			table.insert(queryParts, "q=" .. HttpService:UrlEncode(query))
		end

		marketplaceRequest("/marketplace?" .. table.concat(queryParts, "&"), function(ok, data, requestError)
			if serial ~= marketplaceLoadSerial then
				return
			end

			marketplacePlugins = {}
			if ok then
				loaded = true
				for _, entry in ipairs(packageEntries(data)) do
					local package = normalizePackage(entry)
					if package then
						table.insert(marketplacePlugins, package)
					end
				end
			else
				loaded = false
				print("Marketplace load failed:", tostring(requestError))
			end
			renderMarketplace()
		end)
	end

	local layoutButton
	local settingsButton = UI.iconButton(
		marketplaceControls,
		"builtin://icons/Settings.svg",
		UDim2.new(1, -(BUTTON_SIZE * 3 + CONTROL_GAP * 2), 0, 0),
		UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
		function()
			Publisher.open(function()
				if UI.isAlive(marketplacePage) then
					loadMarketplace()
				end
			end)
		end
	)
	UI.tooltip(settingsButton, "Marketplace settings and published plugins", { placement = "below" })

	layoutButton = UI.iconButton(
		marketplaceControls,
		"builtin://global-icons/grid.svg",
		UDim2.new(1, -(BUTTON_SIZE * 2 + CONTROL_GAP), 0, 0),
		UDim2.fromOffset(BUTTON_SIZE, BUTTON_SIZE),
		function()
			if marketplaceLayoutMode == "List" then
				marketplaceLayoutMode = "Grid"
			else
				marketplaceLayoutMode = "List"
			end

			renderMarketplace()
		end,
		{
			bgTransparency = 0,
		}
	)

	refreshMarketplace.Activated:Connect(function()
		loadMarketplace()
	end)
	UI.tooltip(refreshMarketplace, "Refresh marketplace", { placement = "below" })

	marketplaceSearch.FocusLost:Connect(function()
		loadMarketplace()
	end)

	marketplaceServer.FocusLost:Connect(function()
		Packages.MarketplaceServer = marketplaceServer.Text
		marketplaceServer.Text = Packages.MarketplaceServer

		loadMarketplace()
	end)

	-- The caller requests data when the marketplace actually becomes visible.
	return function()
		if not loaded then
			loadMarketplace()
		end
	end
end
