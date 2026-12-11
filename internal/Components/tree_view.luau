local Path2D = require("@internal/path2d")

--[[
	UI.treeView(list, options) -> tree

	A pooled tree on an existing ScrollingFrame. The caller decides which rows
	are visible and hands them over flattened; the tree owns the row instances
	(expander, icon, label), selection painting, connector lines, and the
	expand reveal animation.

	Row records passed to tree:SetRows(rows):
		node        the caller's object (Instance, file entry, ...)
		depth       0 for roots
		childCount  > 0 shows the expander
		open        expanded (arrow down)
		childrenShown  optional; false when an open row has no visible children,
		            so no guide line runs below it (defaults to `open`)
		guides      guides[level] = true while the ancestor at that level has a
		            later sibling; UI.treeRows fills this in
		isLast      last visible sibling under its parent

	options:
		key(node)                   stable identity for a node (default: node)
		label(node) -> string
		icon(node) -> image
		isSelected(node) -> boolean
		onToggle(node, open)        expander clicked; update state, then SetRows
		onActivate(node, input, clickCount, entry)
		onInput(node, input, entry) InputBegan (primary clicks on the expander
		                            are not forwarded)
		onBind(entry, record, index) after a row is bound; add per-row extras
		canRefresh() -> boolean     return false to freeze rows (e.g. renaming)
		virtualize                  default true; false mounts every row
		recycle                     default true; false rebuilds row instances on
		                            every SetRows (for rows that host attachments)
		rowHeight, indent, overscan, name
		lines = { thickness, color, transparency }  (default 1px, muted, opaque)

	Each mounted row has an entry: row, button, corner, arrow, arrowHitbox,
	icon, label, lines, node, key, record, index, depth, y, h,
	baseTransparency, baseColor, dropTarget.
]]
return function(ctx)
	local UI = ctx.UI

	local REVEAL_DURATION = 0.15
	local REVEAL_OFFSET = 7
	local REVEAL_STAGGER = 0.009
	local REVEAL_MAX_STAGGERED = 8
	local ROW_TRANSPARENCY = 0.12

	local function controlPoint(x, y, leftX, leftY, rightX, rightY)
		return Path2D.ControlPoint.new(
			UDim2.fromOffset(x, y),
			UDim2.fromOffset(leftX or 0, leftY or 0),
			UDim2.fromOffset(rightX or 0, rightY or 0)
		)
	end

	-- Guide lines drawn into one row. Lines run through the centre of each
	-- level's expander column and stop short of the expander or icon they lead
	-- to, so they never cross an image.
	local function createLines(row, rowHeight, layout, style)
		local thickness = style.thickness or 1
		local transparency = style.transparency or 0
		-- Odd widths sit on pixel centres so 1px lines stay crisp.
		local snap = thickness % 2 == 1 and 0.5 or 0
		local lines = { paths = {}, thickness = thickness }
		local used = 0

		local function nextPath()
			used += 1
			local path = lines.paths[used]
			if path == nil then
				path = Path2D.new(row)
				path.ZIndex = row.ZIndex
				lines.paths[used] = path
			end
			path.Visible = true
			path.Thickness = thickness
			path.Color3 = style.color or UI.tokens.color.muted
			path.Transparency = transparency
			return path
		end

		local function columnX(level)
			return math.floor(layout.arrowX + layout.arrowSize / 2) + level * layout.indent + snap
		end

		local function vertical(x, top, bottom)
			nextPath():SetControlPoints({
				controlPoint(x, top),
				controlPoint(x, bottom),
			})
		end

		-- Rounded corner from the parent's column into this row, ending at `endX`.
		local function branch(x, top, middle, endX)
			local radius = math.max(0, math.min(4, endX - x - 1, middle - top))
			local k = radius * 0.55
			nextPath():SetControlPoints({
				controlPoint(x, top),
				controlPoint(x, middle - radius, 0, 0, 0, k),
				controlPoint(x + radius, middle, -k, 0, 0, 0),
				controlPoint(endX, middle),
			})
		end

		function lines:Update(depth, guides, isLast, open, hasExpander)
			used = 0
			local middle = math.floor(rowHeight / 2) + snap
			if depth > 0 then
				local x = columnX(depth - 1)
				local contentX = layout.arrowX + depth * layout.indent
				local endX = hasExpander and contentX - layout.gap or contentX + layout.iconOffset - layout.gap
				if isLast then
					branch(x, 0, middle, endX)
				else
					vertical(x, 0, rowHeight)
					branch(x, middle - 4, middle, endX)
				end
			end
			for level = 0, depth - 2 do
				if guides and guides[level + 1] then
					vertical(columnX(level), 0, rowHeight)
				end
			end
			if open then
				-- Starts below the expander image, not behind it.
				vertical(columnX(depth), layout.arrowY + layout.arrowSize, rowHeight)
			end
			for index = used + 1, #lines.paths do
				lines.paths[index].Visible = false
			end
		end

		return lines
	end

	--[[
		UI.treeRows(roots, options) -> rows
		Flattens a hierarchy into SetRows records.
			children(node) -> array    visible children of an open node
			isOpen(node) -> boolean    whether to walk into node
			childCount(node) -> number optional; defaults to #children(node)
			                           for open nodes and 0 otherwise
	]]
	function UI.treeRows(roots, options)
		local rows = {}
		local function walk(nodes, depth, guides)
			for index, node in ipairs(nodes) do
				local isLast = index == #nodes
				local open = options.isOpen(node) == true
				local children = open and options.children(node) or nil
				local childCount = options.childCount and options.childCount(node) or (children and #children or 0)
				local shown = children ~= nil and #children > 0
				rows[#rows + 1] = {
					node = node,
					depth = depth,
					childCount = childCount,
					open = open,
					childrenShown = shown,
					guides = guides,
					isLast = isLast,
				}
				if shown then
					local childGuides = table.clone(guides)
					childGuides[depth + 1] = not isLast
					walk(children, depth + 1, childGuides)
				end
			end
		end
		walk(roots, 0, {})
		return rows
	end

	function UI.treeView(list, options)
		options = options or {}
		local tokens = UI.tokens
		local rowHeight = options.rowHeight or UI.metrics.treeRow
		local indent = options.indent or 16
		local arrowX = 7
		local arrowSize = 12
		local overscan = options.overscan or 5
		local virtualize = options.virtualize ~= false
		local recycle = options.recycle ~= false
		local lineStyle = options.lines or {}
		local keyOf = options.key or function(node)
			return node
		end

		local tree = { list = list }
		local records = {}
		local index = {}
		local registry = {}
		local pool = {}
		local pendingReveal = nil
		local reveals = {}
		local destroyed = false
		local lastFirst, lastLast, lastWidth, lastHeight, lastCount = -1, -1, -1, -1, -1

		local function isSelected(node)
			return options.isSelected ~= nil and options.isSelected(node) == true
		end

		local function paintSelection(entry, selected)
			UI.setButtonState(entry.button, selected and "selected" or nil)
			entry.corner.CornerRadius = UDim.new(0, selected and tokens.radius.sm or 0)
			entry.label.TextColor3 = tokens.color.text
			entry.baseTransparency = selected and 0 or ROW_TRANSPARENCY
			entry.baseColor = entry.row.BackgroundColor3
			if not entry.dropTarget then
				entry.row.BackgroundTransparency = entry.baseTransparency
			end
		end

		local function createSlot()
			local row, _, button = UI.button(
				list,
				"",
				UDim2.fromOffset(1, 0),
				UDim2.new(1, -2, 0, rowHeight),
				nil,
				{ color = tokens.color.rowOdd, hoverColor = tokens.color.hover, radius = 0, border = false }
			)
			row.Name = options.name or "TreeRow"
			row.Visible = false

			local entry = {
				row = row,
				button = button,
				corner = UI.corner(row, 0),
				h = rowHeight,
				baseTransparency = ROW_TRANSPARENCY,
				dropTarget = false,
			}
			entry.lines = createLines(row, rowHeight, {
				arrowX = arrowX,
				arrowY = 4,
				arrowSize = arrowSize,
				indent = indent,
				iconOffset = 16,
				gap = 2,
			}, lineStyle)
			entry.arrow = UI.image(
				row,
				"builtin://icons/ArrowRight.svg",
				UDim2.fromOffset(arrowX, 4),
				UDim2.fromOffset(arrowSize, arrowSize)
			)
			-- Full-height expander hit target; selection stays on the row itself.
			entry.arrowHitbox = UI.create("TextButton", {
				Text = "",
				BackgroundTransparency = 1,
				AutoButtonColor = false,
				Active = true,
				Size = UDim2.fromOffset(28, rowHeight),
				Position = UDim2.fromOffset(1, 0),
			}, row)
			entry.icon = UI.image(row, "builtin://icons/Folder.svg", UDim2.fromOffset(23, 3), UDim2.fromOffset(14, 14))
			entry.label = UI.label(
				row,
				"",
				UDim2.fromOffset(38, 2),
				UDim2.new(1, -41, 0, 17),
				tokens.type.small,
				tokens.color.text
			)
			entry.arrow.ZIndex = row.ZIndex + 1
			entry.icon.ZIndex = row.ZIndex + 1
			entry.label.ZIndex = row.ZIndex + 1
			entry.arrowHitbox.ZIndex = row.ZIndex + 2

			local function hasExpander()
				return entry.node ~= nil and (entry.record.childCount or 0) > 0
			end
			local function onExpander(input)
				return hasExpander() and input ~= nil and UI.pointInside(entry.arrowHitbox, input.Position)
			end

			entry.arrowHitbox.Activated:Connect(function()
				if not hasExpander() then
					return
				end
				local opening = not entry.record.open
				if opening then
					pendingReveal = entry.key
				elseif pendingReveal == entry.key then
					pendingReveal = nil
				end
				if options.onToggle then
					options.onToggle(entry.node, opening)
				end
			end)
			row.Activated:Connect(function(input, clickCount)
				if entry.node == nil or onExpander(input) then
					return
				end
				if options.onActivate then
					options.onActivate(entry.node, input, clickCount, entry)
				end
			end)
			row.InputBegan:Connect(function(input)
				if entry.node == nil then
					return
				end
				if input.UserInputType == Enum.UserInputType.MouseButton1 and onExpander(input) then
					return
				end
				if options.onInput then
					options.onInput(entry.node, input, entry)
				end
			end)
			return entry
		end

		local function bind(entry, record, rowIndex)
			local node = record.node
			local depth = record.depth or 0
			local childCount = record.childCount or 0
			local open = record.open == true and childCount > 0
			local x = arrowX + depth * indent
			local y = 1 + (rowIndex - 1) * rowHeight
			local row = entry.row

			entry.node = node
			entry.key = keyOf(node)
			entry.record = record
			entry.index = rowIndex
			entry.depth = depth
			entry.y = y
			entry.dropTarget = false

			row.Position = UDim2.fromOffset(1, y)
			local childrenShown = open
			if record.childrenShown ~= nil then
				childrenShown = open and record.childrenShown
			end
			entry.lines:Update(depth, record.guides, record.isLast == true, childrenShown, childCount > 0)

			local rowColor = rowIndex % 2 == 0 and tokens.color.rowEven or tokens.color.rowOdd
			entry.button.color = rowColor
			entry.button.defaultColor = rowColor
			row.BackgroundColor3 = rowColor
			paintSelection(entry, isSelected(node))

			entry.arrow.Visible = childCount > 0
			entry.arrowHitbox.Visible = childCount > 0
			entry.arrow.Image = "builtin://icons/" .. (open and "ArrowDown.svg" or "ArrowRight.svg")
			entry.arrow.Position = UDim2.fromOffset(x, 4)
			entry.arrowHitbox.Position = UDim2.fromOffset(x - 6, 0)
			entry.arrow.ImageTransparency = 0

			entry.icon.Image = options.icon and options.icon(node) or "builtin://icons/Folder.svg"
			entry.icon.Position = UDim2.fromOffset(x + 16, 3)
			entry.icon.ImageTransparency = 0

			entry.label.Text = options.label and options.label(node) or tostring(node)
			entry.label.Position = UDim2.fromOffset(x + 31, 2)
			entry.label.Size = UDim2.new(1, -(x + 34), 0, 17)
			entry.label.TextTransparency = 0
			entry.label.Visible = true

			row.Visible = true
			registry[entry.key] = entry
			if options.onBind then
				options.onBind(entry, record, rowIndex)
			end
		end

		local function visibleRange()
			local count = #records
			if not virtualize then
				return 1, count
			end
			local first = math.max(1, math.floor(list.CanvasPosition.Y / rowHeight) + 1 - overscan)
			first = math.min(first, math.max(1, count))
			local last = math.min(count, first + math.ceil(list.AbsoluteSize.Y / rowHeight) + overscan * 2 + 2)
			return first, last
		end

		function tree:Refresh(force)
			if destroyed or (options.canRefresh and not options.canRefresh()) then
				return
			end
			local first, last = visibleRange()
			local width, height = list.AbsoluteSize.X, list.AbsoluteSize.Y
			if
				not force
				and first == lastFirst
				and last == lastLast
				and width == lastWidth
				and height == lastHeight
				and #records == lastCount
			then
				return
			end
			lastFirst, lastLast, lastWidth, lastHeight, lastCount = first, last, width, height, #records

			table.clear(registry)
			local used = 0
			for rowIndex = first, last do
				used += 1
				local entry = pool[used]
				if entry == nil then
					entry = createSlot()
					pool[used] = entry
				end
				bind(entry, records[rowIndex], rowIndex)
			end
			for slot = used + 1, #pool do
				local entry = pool[slot]
				entry.node = nil
				entry.key = nil
				entry.row.Visible = false
			end
		end

		local function finishReveals()
			for i = #reveals, 1, -1 do
				local state = reveals[i]
				if UI.isAlive(state.entry.row) and state.entry.key == state.key then
					state.apply(1)
				end
				reveals[i] = nil
			end
		end

		local revealTask = UI.animations.newTask(function(dt)
			local active = false
			for i = #reveals, 1, -1 do
				local state = reveals[i]
				if not UI.isAlive(state.entry.row) or state.entry.key ~= state.key then
					table.remove(reveals, i)
					continue
				end
				state.elapsed += dt
				local progress = math.clamp((state.elapsed - state.delay) / REVEAL_DURATION, 0, 1)
				state.apply(1 - (1 - progress) ^ 3)
				if progress >= 1 then
					table.remove(reveals, i)
				else
					active = true
				end
			end
			return active
		end)

		local function startReveal(entry)
			local row = entry.row
			local x, y = row.Position.X.Offset, entry.y
			local rowTransparency = entry.baseTransparency
			local paths = {}
			for _, path in ipairs(entry.lines.paths) do
				if path.Visible then
					table.insert(paths, path)
				end
			end
			local thickness = entry.lines.thickness
			local state = {
				entry = entry,
				key = entry.key,
				elapsed = 0,
				delay = math.min(#reveals, REVEAL_MAX_STAGGERED) * REVEAL_STAGGER,
			}
			function state.apply(eased)
				local hidden = 1 - eased
				row.Position = UDim2.fromOffset(x, y - hidden * REVEAL_OFFSET)
				if not entry.dropTarget then
					row.BackgroundTransparency = 1 - (1 - rowTransparency) * eased
				end
				entry.label.TextTransparency = hidden
				entry.icon.ImageTransparency = hidden
				entry.arrow.ImageTransparency = hidden
				for _, path in ipairs(paths) do
					path.Thickness = thickness * eased
				end
			end
			state.apply(0)
			table.insert(reveals, state)
		end

		-- Slides in the mounted, on-screen children of `key`.
		function tree:RevealChildren(key)
			finishReveals()
			revealTask:Stop()
			if UI.shared().reduceMotion then
				return
			end
			local parentIndex = index[key]
			if parentIndex == nil then
				return
			end
			local parentDepth = records[parentIndex].depth or 0
			local top = list.CanvasPosition.Y - rowHeight
			local bottom = list.CanvasPosition.Y + list.AbsoluteSize.Y + rowHeight
			for rowIndex = parentIndex + 1, #records do
				local record = records[rowIndex]
				if (record.depth or 0) <= parentDepth then
					break
				end
				local rowTop = 1 + (rowIndex - 1) * rowHeight
				if rowTop > bottom then
					break
				end
				local entry = registry[keyOf(record.node)]
				if rowTop + rowHeight >= top and entry ~= nil and UI.isAlive(entry.row) then
					startReveal(entry)
				end
			end
			if #reveals > 0 then
				revealTask:Wake()
			end
		end

		-- Animate `key`'s children after the next SetRows (when it opens).
		function tree:QueueReveal(key)
			pendingReveal = key
		end

		function tree:CancelReveal(key)
			if key == nil or pendingReveal == key then
				pendingReveal = nil
			end
		end

		function tree:SetRows(rows)
			if destroyed then
				return
			end
			finishReveals()
			revealTask:Stop()
			records = rows or {}
			table.clear(index)
			for rowIndex, record in ipairs(records) do
				index[keyOf(record.node)] = rowIndex
			end
			if not recycle then
				for _, entry in ipairs(pool) do
					UI.forgetButtons(entry.row)
					entry.row:Destroy()
				end
				table.clear(pool)
				table.clear(registry)
			end
			local canvasHeight = #records * rowHeight + 5
			list.CanvasSize = UDim2.new(1, 0, 0, canvasHeight)
			local maxY = math.max(0, canvasHeight - list.AbsoluteSize.Y)
			if list.CanvasPosition.Y > maxY then
				list.CanvasPosition = Vector2.new(list.CanvasPosition.X, maxY)
			end
			tree:Refresh(true)
			if pendingReveal ~= nil then
				local key = pendingReveal
				pendingReveal = nil
				local parent = index[key] and records[index[key]]
				if parent and parent.open then
					tree:RevealChildren(key)
				end
			end
		end

		function tree:Count()
			return #records
		end

		function tree:NodeAt(rowIndex)
			local record = records[rowIndex]
			return record and record.node
		end

		function tree:RecordAt(rowIndex)
			return records[rowIndex]
		end

		function tree:IndexOf(key)
			return index[key]
		end

		-- Mounted row for `key`, or nil when it is scrolled out of the pool.
		function tree:Entry(key)
			return registry[key]
		end

		-- key -> entry for every mounted row. Do not modify.
		function tree:Entries()
			return registry
		end

		function tree:RowTop(rowIndex)
			return 1 + (rowIndex - 1) * rowHeight
		end

		-- Scroll so `rowIndex` is visible; "center" centres it.
		function tree:ScrollToIndex(rowIndex, mode)
			if rowIndex == nil then
				return
			end
			local rowTop = (rowIndex - 1) * rowHeight
			local viewTop = list.CanvasPosition.Y
			local height = list.AbsoluteSize.Y
			if mode == "center" then
				viewTop = rowTop - height / 2
			elseif rowTop < viewTop then
				viewTop = rowTop
			elseif rowTop + rowHeight > viewTop + height then
				viewTop = rowTop + rowHeight - height
			end
			list.CanvasPosition = Vector2.new(0, math.max(0, viewTop))
			tree:Refresh(true)
		end

		-- Repaint the selection state of one mounted row.
		function tree:Repaint(key)
			local entry = registry[key]
			if entry ~= nil and UI.isAlive(entry.row) then
				paintSelection(entry, isSelected(entry.node))
			end
		end

		function tree:Destroy()
			if destroyed then
				return
			end
			finishReveals()
			revealTask:Destroy()
			destroyed = true
			for _, connection in ipairs(tree._connections) do
				connection:Disconnect()
			end
			for _, entry in ipairs(pool) do
				if UI.isAlive(entry.row) then
					UI.forgetButtons(entry.row)
					entry.row:Destroy()
				end
			end
			table.clear(pool)
			table.clear(registry)
		end

		tree._connections = {
			list:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
				if virtualize then
					tree:Refresh(false)
				end
			end),
			list:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
				tree:Refresh(false)
			end),
			list.Destroying:Connect(function()
				tree:Destroy()
			end),
		}

		return tree
	end
end
