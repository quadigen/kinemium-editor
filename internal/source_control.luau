if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")
local Preferences = require("@internal/preferences")

local tokens = UI.tokens
local colors = tokens.color

local SourceControl = {}

local gitService = nil
local gitServiceProbed = false

local function service()
	if not gitServiceProbed then
		gitServiceProbed = true
		pcall(function()
			gitService = game:GetService("GitService")
		end)
	end
	return gitService
end

local function probeCall(names, ...)
	local svc = service()
	if not svc then
		return nil, "GitService is not available in this build"
	end

	local lastError = nil
	for _, name in ipairs(names) do
		local fn = nil
		pcall(function()
			fn = svc[name]
		end)
		if type(fn) == "function" then
			local results = { pcall(fn, svc, ...) }
			if results[1] then
				return results[2]
			end
			lastError = tostring(results[2])
		end
	end

	return nil, lastError or ("No compatible git method found (" .. table.concat(names, ", ") .. ")")
end

local function probeProperty(names)
	local svc = service()
	if not svc then
		return nil
	end

	for _, name in ipairs(names) do
		local ok, value = pcall(function()
			return svc[name]
		end)
		if ok and value ~= nil then
			if type(value) == "function" then
				local callOk, result = pcall(value, svc)
				if callOk then
					return result
				end
			else
				return value
			end
		end
	end

	return nil
end

local function statusLetter(value)
	if value == nil or value == false then
		return nil
	end
	if value == true then
		return "M"
	end
	if type(value) ~= "string" then
		return nil
	end

	local trimmed = string.match(value, "^%s*(.-)%s*$") or ""
	if trimmed == "" then
		return nil
	end

	local lowered = string.lower(trimmed)
	if lowered == "modified" or lowered == "m" then
		return "M"
	elseif lowered == "added" or lowered == "a" or lowered == "new" then
		return "A"
	elseif lowered == "deleted" or lowered == "d" then
		return "D"
	elseif lowered == "renamed" or lowered == "r" then
		return "R"
	elseif lowered == "untracked" or lowered == "?" or lowered == "u" then
		return "U"
	elseif lowered == "unmodified" or lowered == "clean" or lowered == "-" then
		return nil
	end

	if #trimmed == 1 then
		return string.upper(trimmed)
	end

	return nil
end

local function normalizeEntry(raw)
	if type(raw) == "string" then
		return { path = raw, unstaged = "M" }
	end
	if type(raw) ~= "table" then
		return nil
	end

	local path = raw.path or raw.file or raw.Path or raw.File or raw.filename or raw.name or raw[1]
	if type(path) ~= "string" or path == "" then
		return nil
	end

	local staged = statusLetter(raw.stagedStatus or raw.indexStatus or raw.index or raw.staged or raw.inIndex)
	local unstaged = statusLetter(
		raw.unstagedStatus or raw.workingStatus or raw.workingTreeStatus or raw.workingTree or raw.unstaged
			or raw.worktree or raw.workTree
	)
	local status = statusLetter(raw.status or raw.state or raw.code or raw.type)

	if staged == nil and unstaged == nil and type(raw.status) == "string" and #raw.status >= 2 then
		staged = statusLetter(string.sub(raw.status, 1, 1))
		unstaged = statusLetter(string.sub(raw.status, 2, 2))
	end

	if staged == "U" then
		staged = nil
	end

	if staged == nil and unstaged == nil then
		unstaged = status or "M"
	end

	return { path = path, staged = staged, unstaged = unstaged }
end

local function normalizeChanges(result)
	local stagedEntries = {}
	local changeEntries = {}

	if type(result) ~= "table" then
		return stagedEntries, changeEntries
	end

	local stagedList = result.staged or result.Staged or result.stagedChanges or result.StagedChanges or result.index
	local unstagedList = result.unstaged or result.Unstaged or result.changes or result.Changes
		or result.workingTree or result.workingTreeChanges or result.unstagedChanges

	if type(stagedList) == "table" or type(unstagedList) == "table" then
		if type(stagedList) == "table" then
			for _, raw in ipairs(stagedList) do
				local entry = normalizeEntry(raw)
				if entry then
					entry.staged = entry.staged or entry.unstaged or "M"
					table.insert(stagedEntries, entry)
				end
			end
		end
		if type(unstagedList) == "table" then
			for _, raw in ipairs(unstagedList) do
				local entry = normalizeEntry(raw)
				if entry then
					entry.unstaged = entry.unstaged or entry.staged or "M"
					table.insert(changeEntries, entry)
				end
			end
		end
		return stagedEntries, changeEntries
	end

	for _, raw in ipairs(result) do
		local entry = normalizeEntry(raw)
		if entry then
			if entry.staged ~= nil then
				table.insert(stagedEntries, { path = entry.path, staged = entry.staged })
			end
			if entry.unstaged ~= nil then
				table.insert(changeEntries, { path = entry.path, unstaged = entry.unstaged })
			end
		end
	end

	return stagedEntries, changeEntries
end

local function normalizeLog(result)
	local entries = {}

	if type(result) ~= "table" then
		return entries
	end

	local list = result.commits or result.Commits or result.history or result.log or result
	if type(list) ~= "table" then
		return entries
	end

	for _, raw in ipairs(list) do
		if type(raw) == "table" then
			local hash = raw.hash or raw.id or raw.sha or raw.commit or raw[1]
			local message = raw.message or raw.subject or raw.title or raw.summary or raw[2] or ""
			local author = raw.author or raw.name or raw.committer or ""
			local date = raw.date or raw.time or raw.timestamp or ""
			local refs = raw.refs or raw.branches or raw.ref or raw.heads

			table.insert(entries, {
				hash = hash ~= nil and tostring(hash) or "",
				message = tostring(message),
				author = tostring(author),
				date = tostring(date),
				refs = refs,
			})
		elseif type(raw) == "string" then
			table.insert(entries, { hash = "", message = raw, author = "", date = "", refs = nil })
		end
	end

	return entries
end

local function branchBadgeText(refs)
	if type(refs) == "string" then
		return string.match(refs, "([%w%-%_%.%/]+)")
	end
	if type(refs) == "table" then
		for _, ref in ipairs(refs) do
			if type(ref) == "table" then
				local name = ref.name or ref.branch
				if type(name) == "string" then
					return name
				end
			elseif type(ref) == "string" then
				local name = string.match(ref, "([%w%-%_%.%/]+)")
				if name then
					return name
				end
			end
		end
	end
	return nil
end

local STATUS_COLORS = {
	M = colors.warning,
	A = colors.success,
	D = colors.error,
	R = colors.accent,
	U = colors.muted,
}

local function iconForPath(path)
	local lower = string.lower(path)
	if string.match(lower, "%.luau$") or string.match(lower, "%.lua$") then
		return "builtin://icons/Script.svg"
	elseif
		string.match(lower, "%.png$")
		or string.match(lower, "%.jpg$")
		or string.match(lower, "%.jpeg$")
		or string.match(lower, "%.webp$")
	then
		return "builtin://icons/Texture.svg"
	elseif string.match(lower, "%.mp3$") or string.match(lower, "%.ogg$") or string.match(lower, "%.wav$") then
		return "builtin://icons/Sound.svg"
	elseif string.match(lower, "%.ttf$") or string.match(lower, "%.otf$") then
		return "builtin://icons/Font.svg"
	elseif string.match(lower, "%.zip$") then
		return "builtin://global-icons/zip.svg"
	end
	return "builtin://icons/File.svg"
end

local panel = nil
local tree = nil
local treeList = nil
local messageInput = nil
local repoNameLabel = nil
local branchLabel = nil
local errorGroup = nil
local errorLabel = nil
local initButton = nil
local retryButton = nil
local created = false

local collapsed = {
	staged = false,
	changes = false,
	graph = false,
}

local stagedEntries = {}
local changeEntries = {}
local logEntries = {}
local gitError = nil
local branchName = nil
local repoName = "Repository"

local refresh
local rebuildRows

local function notifyError(title, err)
	UI.toast("source-control", {
		type = "error",
		title = title,
		message = tostring(err or "Unknown error"),
		duration = 6,
	})
end

local function runGit(names, ...)
	local value, err = probeCall(names, ...)
	if value == nil and err ~= nil then
		return nil, err
	end
	if value == false then
		return nil, "The operation was rejected"
	end
	return value or true
end

local function stagePath(path)
	return runGit({ "Stage", "Add", "StageFile", "AddFile" }, path)
end

local function unstagePath(path)
	return runGit({ "Unstage", "UnstageFile", "ResetFile" }, path)
end

local function stageAll()
	return runGit({ "StageAll", "AddAll", "StageAllChanges" })
end

local function doCommit(all)
	local message = string.match(messageInput.Text or "", "^%s*(.-)%s*$") or ""
	if message == "" then
		UI.toast("source-control", {
			type = "warning",
			title = "Enter a commit message",
			duration = 4,
		})
		pcall(function()
			messageInput:CaptureFocus()
		end)
		return
	end

	if all then
		local _, stageErr = stageAll()
		if stageErr ~= nil then
			notifyError("Could not stage all changes", stageErr)
			return
		end
	end

	local value, err = runGit({ "Commit", "CreateCommit" }, message)
	if value == nil then
		notifyError("Commit failed", err)
		return
	end

	messageInput.Text = ""
	UI.toast("source-control", { type = "success", title = "Committed", duration = 4 })
	refresh()
end

local function fetchBranch()
	local value = probeCall({ "GetCurrentBranch", "CurrentBranch", "GetBranch", "Branch" })
	if value == nil then
		value = probeProperty({ "CurrentBranch", "Branch", "branch", "currentBranch" })
	end
	if type(value) == "table" then
		value = value.name or value.Name
	end
	if type(value) == "string" and value ~= "" then
		return value
	end
	return nil
end

local function fetchRepoName()
	local value = probeCall({ "GetRepositoryName", "RepositoryName", "GetRepoName", "RepoName" })
	if value == nil then
		value = probeProperty({ "RepositoryName", "RepoName", "repositoryName" })
	end
	if type(value) == "string" and value ~= "" then
		return value
	end

	local session = Preferences.get("sessionProject")
	if type(session) == "string" and session ~= "" then
		local base = string.match(session, "([^/\\]+)/?$")
		if base then
			return base
		end
	end

	return "Repository"
end

local function fileNodes(entries, groupId, letterField)
	local nodes = {}
	for _, entry in ipairs(entries) do
		local fileName = string.match(entry.path, "([^/\\]+)$") or entry.path
		local directory = string.match(entry.path, "^(.*)[/\\][^/\\]*$")
		nodes[#nodes + 1] = {
			kind = "file",
			group = groupId,
			path = entry.path,
			letter = entry[letterField] or "M",
			fileName = fileName,
			directory = directory,
		}
	end
	return nodes
end

local function buildRows()
	local commitNodes = {}
	for _, entry in ipairs(logEntries) do
		commitNodes[#commitNodes + 1] = {
			kind = "commit",
			hash = entry.hash,
			message = entry.message,
			author = entry.author,
			date = entry.date,
			refs = entry.refs,
		}
	end

	local roots = {
		{
			kind = "group",
			id = "staged",
			title = "Staged Changes",
			count = #stagedEntries,
			children = fileNodes(stagedEntries, "staged", "staged"),
		},
		{
			kind = "group",
			id = "changes",
			title = "Changes",
			count = #changeEntries,
			children = fileNodes(changeEntries, "changes", "unstaged"),
		},
		{
			kind = "group",
			id = "graph",
			title = "GRAPH",
			children = commitNodes,
		},
	}

	return UI.treeRows(roots, {
		isOpen = function(node)
			return not collapsed[node.id]
		end,
		children = function(node)
			return node.children
		end,
		childCount = function(node)
			return node.children and #node.children or 0
		end,
	})
end

rebuildRows = function()
	if tree then
		tree:SetRows(buildRows())
	end
end

local function createRowExtras(registered)
	local row = registered.row
	local rowZ = row.ZIndex + 2
	local extras = {}

	extras.dirLabel = UI.label(
		row,
		"",
		UDim2.new(0.55, 2, 0, 3),
		UDim2.new(0.45, -44, 0, 14),
		tokens.type.caption,
		colors.muted
	)
	extras.dirLabel.ZIndex = rowZ
	extras.dirLabel.Visible = false

	extras.statusLabel = UI.label(
		row,
		"",
		UDim2.new(1, -24, 0, 2),
		UDim2.fromOffset(16, 16),
		tokens.type.small,
		colors.text
	)
	extras.statusLabel.ZIndex = rowZ
	extras.statusLabel.TextXAlignment = Enum.TextXAlignment.Center
	extras.statusLabel.Visible = false

	extras.countLabel = UI.label(
		row,
		"",
		UDim2.new(1, -34, 0, 2),
		UDim2.fromOffset(26, 16),
		tokens.type.caption,
		colors.muted
	)
	extras.countLabel.ZIndex = rowZ
	extras.countLabel.TextXAlignment = Enum.TextXAlignment.Right
	extras.countLabel.Visible = false

	extras.authorLabel = UI.label(
		row,
		"",
		UDim2.new(1, -196, 0, 3),
		UDim2.fromOffset(88, 14),
		tokens.type.caption,
		colors.muted
	)
	extras.authorLabel.ZIndex = rowZ
	extras.authorLabel.TextXAlignment = Enum.TextXAlignment.Right
	extras.authorLabel.Visible = false

	local actionButton, _, actionImage = UI.iconButton(
		row,
		"builtin://global-icons/plus.svg",
		UDim2.new(1, -44, 0, 1),
		UDim2.fromOffset(18, 18),
		function()
			local node = registered.node
			if node == nil or node.kind ~= "file" then
				return
			end
			local result, err
			if node.group == "staged" then
				result, err = unstagePath(node.path)
			else
				result, err = stagePath(node.path)
			end
			if result == nil then
				notifyError(node.group == "staged" and "Could not unstage" or "Could not stage", err)
			else
				refresh(true)
			end
		end,
		{ variant = "ghost", size = "xs", iconSize = 11, paddingX = 0, accessibleLabel = "Stage or unstage file" }
	)
	actionButton.ZIndex = rowZ
	actionButton.Visible = false
	UI.tooltip(actionButton, "Stage or unstage file", { placement = "below" })
	extras.actionButton = actionButton
	extras.actionImage = actionImage

	extras.graphLine = UI.create("Frame", {
		Name = "GraphLine",
		Size = UDim2.fromOffset(2, UI.metrics.treeRow),
		BackgroundColor3 = colors.borderStrong,
		BorderSizePixel = 0,
		ZIndex = row.ZIndex + 1,
		Visible = false,
	}, row)

	extras.badgeFrame = nil
	extras.badgeText = nil

	row.MouseEnter:Connect(function()
		local node = registered.node
		if node ~= nil and node.kind == "file" then
			extras.actionButton.Visible = true
			extras.statusLabel.Visible = false
		end
	end)
	row.MouseLeave:Connect(function()
		extras.actionButton.Visible = false
		local node = registered.node
		if node ~= nil and node.kind == "file" then
			extras.statusLabel.Visible = true
		end
	end)

	registered._scExtras = extras
	return extras
end

local function bindRow(registered, record)
	local node = record.node
	local extras = registered._scExtras or createRowExtras(registered)

	extras.dirLabel.Visible = false
	extras.statusLabel.Visible = false
	extras.actionButton.Visible = false
	extras.countLabel.Visible = false
	extras.authorLabel.Visible = false
	extras.graphLine.Visible = false
	if extras.badgeFrame and UI.isAlive(extras.badgeFrame) then
		extras.badgeFrame.Visible = false
	end
	registered.icon.ImageColor3 = colors.text
	registered.icon.ImageTransparency = 0

	if node.kind == "file" then
		registered.label.Size = UDim2.new(0.5, -(registered.label.Position.X.Offset + 4), 0, 17)
	else
		registered.label.Size = UDim2.new(1, -(registered.label.Position.X.Offset + 3), 0, 17)
	end

	if node.kind == "group" then
		registered.icon.ImageTransparency = 1
		if node.count ~= nil then
			extras.countLabel.Text = tostring(node.count)
			extras.countLabel.Visible = true
		end
	elseif node.kind == "file" then
		local rowWidth = registered.row.AbsoluteSize.X
		if rowWidth <= 0 then
			rowWidth = 268
		end

		local maxNameChars = math.max(8, math.floor((rowWidth * 0.5 - registered.label.Position.X.Offset - 10) / 6.5))
		if #node.fileName > maxNameChars then
			registered.label.Text = string.sub(node.fileName, 1, math.max(1, maxNameChars - 3)) .. "..."
		end

		if node.directory ~= nil and node.directory ~= "" then
			local maxDirChars = math.max(8, math.floor((rowWidth * 0.45 - 48) / 5.5))
			local dirText = node.directory
			if #dirText > maxDirChars then
				dirText = "..." .. string.sub(dirText, -math.max(1, maxDirChars - 3))
			end
			extras.dirLabel.Text = dirText
			extras.dirLabel.Visible = true
		end
		extras.statusLabel.Text = node.letter
		extras.statusLabel.TextColor3 = STATUS_COLORS[node.letter] or colors.muted
		extras.statusLabel.Visible = true
		extras.actionImage.Image = node.group == "staged" and "builtin://global-icons/minimize.png"
			or "builtin://global-icons/plus.svg"
	elseif node.kind == "commit" then
		registered.icon.Image = "builtin://global-icons/shadow_circle.png"
		registered.icon.ImageColor3 = colors.accent
		extras.graphLine.Position =
			UDim2.fromOffset(registered.icon.Position.X.Offset + 6, 0)
		extras.graphLine.Visible = true

		if node.author ~= "" then
			extras.authorLabel.Text = node.author
			extras.authorLabel.Visible = true
		end

		local badgeText = branchBadgeText(node.refs)
		if badgeText ~= nil and badgeText ~= "" then
			if extras.badgeText ~= badgeText then
				if extras.badgeFrame and UI.isAlive(extras.badgeFrame) then
					extras.badgeFrame:Destroy()
				end
				local badgeFrame, badgeLabel = UI.badge(
					registered.row,
					badgeText,
					UDim2.new(1, -8, 0, 1),
					{
						color = colors.accent,
						textColor = colors.primaryForeground or colors.text,
						height = 18,
					}
				)
				badgeFrame.AnchorPoint = Vector2.new(1, 0)
				badgeFrame.Position = UDim2.new(1, -8, 0, 1)
				badgeFrame.ZIndex = registered.row.ZIndex + 2
				badgeLabel.ZIndex = registered.row.ZIndex + 3
				extras.badgeFrame = badgeFrame
				extras.badgeText = badgeText
			end
			extras.badgeFrame.Visible = true
		end
	end
end

refresh = function(quiet)
	if not created then
		return
	end

	local statusValue, statusErr = probeCall({
		"GetStatus",
		"Status",
		"GetChanges",
		"Changes",
		"GetWorkingTreeStatus",
		"GetRepositoryStatus",
	})

	if statusValue == nil then
		gitError = statusErr or "Git status is unavailable"
		stagedEntries = {}
		changeEntries = {}
		logEntries = {}
	else
		gitError = nil
		stagedEntries, changeEntries = normalizeChanges(statusValue)

		local logValue = probeCall({ "GetLog", "Log", "GetHistory", "History", "GetCommits", "Commits" }, 50)
		if logValue == nil then
			logValue = probeCall({ "GetLog", "Log", "GetHistory", "History", "GetCommits", "Commits" })
		end
		logEntries = normalizeLog(logValue)
	end

	branchName = fetchBranch()
	repoName = fetchRepoName()

	if repoNameLabel and UI.isAlive(repoNameLabel) then
		repoNameLabel.Text = repoName
	end
	if branchLabel and UI.isAlive(branchLabel) then
		local dirty = (#stagedEntries > 0 or #changeEntries > 0) and "*" or ""
		local plus = #stagedEntries > 0 and "+" or ""
		branchLabel.Text = (branchName or "—") .. dirty .. plus
	end

	if gitError ~= nil then
		errorGroup.Visible = true
		treeList.Visible = false
		errorLabel.Text = gitError
	else
		errorGroup.Visible = false
		treeList.Visible = true
		rebuildRows()
	end
end

local function ensureWindow()
	if created then
		return
	end
	created = true

	local padding = tokens.space.md
	local gui = UI.widgetOverlay()
	local windowPanel, content = UI.window(
		"SourceControl",
		UDim2.fromOffset(16, 110),
		UDim2.fromOffset(300, 520),
		"Source Control",
		{ closable = true, backdrop = true }
	)
	panel = windowPanel
	panel.Parent = gui
	panel.Visible = false

	local folderIcon = UI.image(
		content,
		"builtin://icons/Folder.svg",
		UDim2.fromOffset(padding, padding + 2),
		UDim2.fromOffset(16, 16)
	)
	folderIcon.Name = "RepoIcon"

	repoNameLabel = UI.label(
		content,
		"Repository",
		UDim2.fromOffset(padding + 22, padding),
		UDim2.new(0.45, -(padding + 22), 0, 20),
		tokens.type.small,
		colors.text
	)
	repoNameLabel.Name = "RepoName"

	branchLabel = UI.label(
		content,
		"—",
		UDim2.new(0.52, 0, 0, padding + 2),
		UDim2.fromOffset(80, 16),
		tokens.type.caption,
		colors.accent
	)
	branchLabel.Name = "BranchName"

	local refreshButton = UI.iconButton(
		content,
		"builtin://global-icons/refresh.svg",
		UDim2.new(1, -(padding + 22), 0, padding),
		UDim2.fromOffset(22, 22),
		function()
			refresh()
		end,
		{ variant = "ghost", size = "xs", iconSize = 13, accessibleLabel = "Refresh source control" }
	)
	UI.tooltip(refreshButton, "Refresh", { placement = "below" })

	local stageAllButton = UI.iconButton(
		content,
		"builtin://global-icons/plus.svg",
		UDim2.new(1, -(padding + 46), 0, padding),
		UDim2.fromOffset(22, 22),
		function()
			local value, err = stageAll()
			if value == nil then
				notifyError("Could not stage all changes", err)
			else
				refresh(true)
			end
		end,
		{ variant = "ghost", size = "xs", iconSize = 13, accessibleLabel = "Stage all changes" }
	)
	UI.tooltip(stageAllButton, "Stage all changes", { placement = "below" })

	local inputY = padding + 26
	messageInput = UI.input(
		content,
		"Message (Enter to commit)",
		UDim2.fromOffset(padding, inputY),
		UDim2.new(1, -padding * 2, 0, UI.metrics.inputHeight),
		{ textSize = tokens.type.small }
	)
	messageInput.FocusLost:Connect(function(entered)
		if entered then
			doCommit(false)
		end
	end)

	local commitY = inputY + UI.metrics.inputHeight + tokens.space.sm
	local commitButton = UI.button(
		content,
		"Commit",
		UDim2.fromOffset(padding, commitY),
		UDim2.new(1, -(padding * 2 + 30), 0, 26),
		function()
			doCommit(false)
		end,
		{
			variant = "primary",
			size = "sm",
			icon = "builtin://global-icons/check.svg",
			iconSize = 13,
			accessibleLabel = "Commit staged changes",
		}
	)
	commitButton.Name = "CommitButton"

	local commitMenuButton = UI.button(
		content,
		"",
		UDim2.new(1, -(padding + 28), 0, commitY),
		UDim2.fromOffset(26, 26),
		function() end,
		{
			variant = "primary",
			size = "sm",
			icon = "builtin://global-icons/chevron-down.svg",
			iconSize = 13,
			paddingX = 4,
			accessibleLabel = "Commit options",
		}
	)
	commitMenuButton.Name = "CommitMenuButton"
	UI.tooltip(commitMenuButton, "Commit options", { placement = "below" })

	UI.dropdownMenu(commitMenuButton, {
		{ label = "Commit", callback = function() doCommit(false) end },
		{ label = "Commit All Changes", callback = function() doCommit(true) end },
	})

	local listY = commitY + 26 + tokens.space.md

	errorGroup = UI.group(content, UDim2.fromOffset(padding, listY), UDim2.new(1, -padding * 2, 1, -(listY + padding)), {
		color = colors.panel,
		radius = tokens.radius.md,
	})
	errorGroup.Name = "SourceControlError"
	errorGroup.Visible = false
	UI.stroke(errorGroup, colors.border, 1, 0)

	errorLabel = UI.label(
		errorGroup,
		"",
		UDim2.fromOffset(tokens.space.lg, tokens.space.lg),
		UDim2.new(1, -tokens.space.lg * 2, 0, 40),
		tokens.type.small,
		colors.error
	)
	errorLabel.TextWrapped = true

	initButton = UI.button(
		errorGroup,
		"Initialize Repository",
		UDim2.fromOffset(tokens.space.lg, 64),
		UDim2.new(1, -tokens.space.lg * 2, 0, 28),
		function()
			local value, err = runGit({ "Initialize", "Init", "InitializeRepository", "InitRepository" })
			if value == nil then
				notifyError("Could not initialize repository", err)
			else
				UI.toast("source-control", { type = "success", title = "Repository initialized", duration = 4 })
				refresh()
			end
		end,
		{ variant = "primary", accessibleLabel = "Initialize Repository" }
	)

	retryButton = UI.button(
		errorGroup,
		"Retry",
		UDim2.fromOffset(tokens.space.lg, 100),
		UDim2.new(1, -tokens.space.lg * 2, 0, 28),
		function()
			refresh()
		end,
		{ variant = "secondary", accessibleLabel = "Retry" }
	)

	treeList = UI.create("ScrollingFrame", {
		Name = "SourceControlTree",
		Position = UDim2.fromOffset(padding, listY),
		Size = UDim2.new(1, -padding * 2, 1, -(listY + padding)),
		BackgroundColor3 = colors.panel,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasPosition = Vector2.new(0, 0),
		CanvasSize = UDim2.new(1, 0, 0, 0),
		ScrollingEnabled = true,
		VirtualizedScrolling = true,
		ScrollSpeed = 38,
		SmoothScrollingEnabled = true,
		ScrollSmoothness = 18,
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = colors.subtext,
		ScrollBarImageTransparency = 0.4,
		ScrollBarAutoHide = true,
		ScrollBarFadeDelay = 0.45,
		ScrollBarFadeSpeed = 12,
		ScrollBarMinimumHandleSize = 24,
		ClipsDescendants = true,
		Active = true,
		InputSink = true,
	}, content)

	tree = UI.treeView(treeList, {
		name = "SourceControlRow",
		key = function(node)
			if node.kind == "group" then
				return "group:" .. node.id
			elseif node.kind == "file" then
				return node.group .. ":" .. node.path
			end
			return "commit:" .. (node.hash ~= "" and node.hash or node.message)
		end,
		label = function(node)
			if node.kind == "group" then
				return node.title
			elseif node.kind == "file" then
				return node.fileName
			end
			return node.message ~= "" and node.message or "(no message)"
		end,
		icon = function(node)
			if node.kind == "file" then
				return iconForPath(node.path)
			elseif node.kind == "commit" then
				return "builtin://global-icons/shadow_circle.png"
			end
			return nil
		end,
		lines = { thickness = 0 },
		isSelected = function()
			return false
		end,
		onToggle = function(node, open)
			if node.kind == "group" then
				collapsed[node.id] = not open
				rebuildRows()
			end
		end,
		onActivate = function(node)
			if node.kind ~= "commit" then
				return
			end
			local details = {}
			if node.hash ~= "" then
				table.insert(details, "Commit: " .. node.hash)
			end
			if node.author ~= "" then
				table.insert(details, "Author: " .. node.author)
			end
			if node.date ~= "" then
				table.insert(details, "Date: " .. node.date)
			end
			UI.toast("source-control-commit", {
				type = "info",
				title = node.message ~= "" and node.message or "(no message)",
				details = #details > 0 and table.concat(details, "\n") or nil,
				duration = 8,
			})
		end,
		onBind = bindRow,
	})

	task.defer(function()
		while UI.isAlive(panel) do
			task.wait(3)
			if UI.isAlive(panel) and panel.Visible then
				refresh(true)
			end
		end
	end)

	refresh()
end

function SourceControl.Toggle()
	ensureWindow()
	panel.Visible = not panel.Visible
	if panel.Visible then
		refresh(true)
	end
end

function SourceControl.Refresh()
	ensureWindow()
	refresh()
end

function SourceControl.IsVisible()
	return created and panel ~= nil and panel.Visible or false
end

SourceControl.ToggleWindow = SourceControl.Toggle

ensureWindow()

return SourceControl
