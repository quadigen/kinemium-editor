-- Uses Roblox's own Path2D where available. Kinemium draws the same kind of
-- cubic spline with non-interactive GUI strokes.
local Path2D = {}
local MAX_POINTS = 100
local ZERO = UDim2.new()
local ZERO_VECTOR = Vector2.new()

local ControlPoint = Path2DControlPoint or {}
if not Path2DControlPoint then
	function ControlPoint.new(position, leftTangent, rightTangent)
		assert(position == nil or typeof(position) == "UDim2", "Expected a UDim2 position")
		assert(leftTangent == nil or typeof(leftTangent) == "UDim2", "Expected a UDim2 left tangent")
		assert(rightTangent == nil or typeof(rightTangent) == "UDim2", "Expected a UDim2 right tangent")
		return table.freeze({
			Position = position or ZERO,
			LeftTangent = leftTangent or ZERO,
			RightTangent = rightTangent or ZERO,
		})
	end
end
Path2D.ControlPoint = ControlPoint

local function copyPoint(point)
	assert(typeof(point.Position) == "UDim2"
		and typeof(point.LeftTangent) == "UDim2"
		and typeof(point.RightTangent) == "UDim2", "Expected a Path2DControlPoint")
	return ControlPoint.new(point.Position, point.LeftTangent, point.RightTangent)
end

local function resolve(value, size)
	return Vector2.new(
		value.X.Scale * size.X + value.X.Offset,
		value.Y.Scale * size.Y + value.Y.Offset
	)
end

local function segmentCount(state)
	local count = #state.points
	return if count < 2 then 0 elseif state.Closed then count else count - 1
end

local function validateParameter(t)
	assert(type(t) == "number" and t >= 0 and t <= 1, "t must be between 0 and 1")
end

local function segmentAt(state, t)
	validateParameter(t)
	local count = segmentCount(state)
	assert(count > 0, "Path2D requires at least two control points")
	local index = math.min(math.floor(t * count) + 1, count)
	return index, t * count - index + 1
end

local function resolveSegment(state, index, size)
	local first = state.points[index]
	local last = state.points[index % #state.points + 1]
	local a, d = resolve(first.Position, size), resolve(last.Position, size)
	return a, a + resolve(first.RightTangent, size), d + resolve(last.LeftTangent, size), d
end

local function weights(t)
	local s = 1 - t
	return s ^ 3, 3 * s * s * t, 3 * s * t * t, t ^ 3
end

local function cubic(a, b, c, d, t)
	local w0, w1, w2, w3 = weights(t)
	return a * w0 + b * w1 + c * w2 + d * w3
end

local function evaluatePosition(first, last, t)
	local w0, w1, w2, w3 = weights(t)
	local function axis(a, b, c, d)
		return a.Scale * (w0 + w1) + b.Scale * w1 + c.Scale * w2 + d.Scale * (w2 + w3),
			a.Offset * (w0 + w1) + b.Offset * w1 + c.Offset * w2 + d.Offset * (w2 + w3)
	end
	local xScale, xOffset = axis(first.Position.X, first.RightTangent.X, last.LeftTangent.X, last.Position.X)
	local yScale, yOffset = axis(first.Position.Y, first.RightTangent.Y, last.LeftTangent.Y, last.Position.Y)
	return UDim2.new(xScale, math.round(xOffset), yScale, math.round(yOffset))
end

local function boundsOnAxis(a, b, c, d)
	local lower, upper = math.min(a, d), math.max(a, d)
	local function includeRoot(t)
		if t > 0 and t < 1 then
			local value = cubic(a, b, c, d, t)
			lower, upper = math.min(lower, value), math.max(upper, value)
		end
	end
	local quadratic = -a + 3 * b - 3 * c + d
	local linear = 2 * (a - 2 * b + c)
	local constant = b - a
	if math.abs(quadratic) < 1e-8 then
		if math.abs(linear) >= 1e-8 then includeRoot(-constant / linear) end
	else
		local determinant = linear * linear - 4 * quadratic * constant
		if determinant >= 0 then
			local root = math.sqrt(determinant)
			includeRoot((-linear - root) / (2 * quadratic))
			includeRoot((-linear + root) / (2 * quadratic))
		end
	end
	return lower, upper
end

local function geometry(state)
	if state.geometry then return state.geometry end
	local size = state.Parent and state.Parent.AbsoluteSize or ZERO_VECTOR
	local samples, length = {}, 0
	local lower, upper

	local function append(position, t)
		local previous = samples[#samples]
		if previous then length += (position - previous.position).Magnitude end
		table.insert(samples, { position = position, length = length, t = t })
	end

	local count = segmentCount(state)
	if count == 0 and state.points[1] then
		lower = resolve(state.points[1].Position, size)
		upper = lower
	end

	-- Subdivision uses both bend and speed error. A straight cubic with
	-- uneven handles still needs multiple samples for arc-length queries.
	local function subdivide(a, b, c, d, t0, t1, depth)
		local ab, bc, cd = (a + b) * 0.5, (b + c) * 0.5, (c + d) * 0.5
		local abc, bcd = (ab + bc) * 0.5, (bc + cd) * 0.5
		local middle = (abc + bcd) * 0.5
		local chord = (d - a).Magnitude
		local polygon = (b - a).Magnitude + (c - b).Magnitude + (d - c).Magnitude
		if depth < 9 and (polygon - chord > 0.1
			or (middle - (a + d) * 0.5).Magnitude > 0.2
			or (b - (a + (d - a) / 3)).Magnitude > 0.3
			or (c - (d - (d - a) / 3)).Magnitude > 0.3) then
			local tm = (t0 + t1) * 0.5
			subdivide(a, ab, abc, middle, t0, tm, depth + 1)
			subdivide(middle, bcd, cd, d, tm, t1, depth + 1)
		else
			append(d, t1)
		end
	end

	for index = 1, count do
		local a, b, c, d = resolveSegment(state, index, size)
		local minX, maxX = boundsOnAxis(a.X, b.X, c.X, d.X)
		local minY, maxY = boundsOnAxis(a.Y, b.Y, c.Y, d.Y)
		lower = Vector2.new(math.min(minX, lower and lower.X or minX), math.min(minY, lower and lower.Y or minY))
		upper = Vector2.new(math.max(maxX, upper and upper.X or maxX), math.max(maxY, upper and upper.Y or maxY))
		if index == 1 then append(a, 0) end
		subdivide(a, b, c, d, (index - 1) / count, index / count, 0)
	end

	state.geometry = { samples = samples, length = length, lower = lower, upper = upper }
	return state.geometry
end

local function render(state)
	local root = state.root
	root.Visible = state.Visible
	root.ZIndex = state.ZIndex
	if not state.Parent or not state.Visible or state.Thickness == 0 then
		for _, stroke in ipairs(state.strokes) do stroke.Visible = false end
		return
	end

	local samples = geometry(state).samples
	local used = 0
	for i = 2, #samples do
		local a, b = samples[i - 1].position, samples[i].position
		local delta = b - a
		if delta.Magnitude > 0.001 then
			used += 1
			local stroke = state.strokes[used]
			if not stroke then
				stroke = Instance.new("Frame")
				stroke.BorderSizePixel = 0
				stroke.AnchorPoint = Vector2.new(0.5, 0.5)
				stroke.Active = false
				stroke.InputSink = false
				stroke.Parent = root
				state.strokes[used] = stroke
			end
			local midpoint = (a + b) * 0.5
			stroke.Position = UDim2.fromOffset(midpoint.X, midpoint.Y)
			stroke.Size = UDim2.fromOffset(delta.Magnitude + math.min(state.Thickness, 2), state.Thickness)
			stroke.Rotation = math.deg(math.atan2(delta.Y, delta.X))
			stroke.BackgroundColor3 = state.Color3
			stroke.BackgroundTransparency = state.Transparency
			stroke.ZIndex = state.ZIndex
			stroke.Visible = true
		end
	end
	for i = used + 1, #state.strokes do state.strokes[i].Visible = false end
end

local function invalidate(state)
	state.geometry = nil
	render(state)
end

local function arcParameter(state, t)
	validateParameter(t)
	assert(segmentCount(state) > 0, "Path2D requires at least two control points")
	local data = geometry(state)
	if t == 0 or t == 1 or data.length == 0 then return t end
	local distance = data.length * t
	local samples = data.samples
	local lo, hi = 2, #samples
	while lo < hi do
		local mid = math.floor((lo + hi) / 2)
		if samples[mid].length < distance then lo = mid + 1 else hi = mid end
	end
	local a, b = samples[lo - 1], samples[lo]
	local span = b.length - a.length
	return if span == 0 then b.t else a.t + (b.t - a.t) * (distance - a.length) / span
end

local function checkIndex(points, index, extra)
	assert(type(index) == "number" and index % 1 == 0 and index >= 1 and index <= #points + extra,
		"Path2D control point index out of bounds")
end

local function changed(state)
	invalidate(state)
	state.event:Fire()
end

function Path2D:GetMaxControlPoints()
	return MAX_POINTS
end

function Path2D:GetControlPoint(index)
	local points = self._state.points
	checkIndex(points, index, 0)
	return points[index]
end

function Path2D:GetControlPoints()
	return table.clone(self._state.points)
end

function Path2D:SetControlPoints(points)
	assert(type(points) == "table" and #points <= MAX_POINTS, "Expected at most 100 Path2D control points")
	local copy = table.create(#points)
	for index = 1, #points do copy[index] = copyPoint(points[index]) end
	self._state.points = copy
	changed(self._state)
end

function Path2D:InsertControlPoint(index, point)
	local state = self._state
	checkIndex(state.points, index, 1)
	assert(#state.points < MAX_POINTS, "Path2D supports at most 100 control points")
	table.insert(state.points, index, copyPoint(point))
	changed(state)
end

function Path2D:RemoveControlPoint(index)
	local state = self._state
	checkIndex(state.points, index, 0)
	table.remove(state.points, index)
	changed(state)
end

function Path2D:UpdateControlPoint(index, point)
	local state = self._state
	checkIndex(state.points, index, 0)
	state.points[index] = copyPoint(point)
	changed(state)
end

function Path2D:GetPositionOnCurve(t)
	local state = self._state
	local index, alpha = segmentAt(state, t)
	return evaluatePosition(state.points[index], state.points[index % #state.points + 1], alpha)
end

function Path2D:GetTangentOnCurve(t)
	local state = self._state
	local index, alpha = segmentAt(state, t)
	local size = state.Parent and state.Parent.AbsoluteSize or ZERO_VECTOR
	local a, b, c, d = resolveSegment(state, index, size)
	local oneMinus = 1 - alpha
	local tangent = (b - a) * (oneMinus ^ 2) + (c - b) * (2 * oneMinus * alpha) + (d - c) * (alpha ^ 2)
	if tangent.Magnitude < 1e-6 then
		-- Repeated endpoint handles can make the first derivative vanish.
		tangent = cubic(a, b, c, d, math.min(1, alpha + 0.001))
			- cubic(a, b, c, d, math.max(0, alpha - 0.001))
	end
	return if tangent.Magnitude > 0 then tangent.Unit else ZERO_VECTOR
end

function Path2D:GetPositionOnCurveArcLength(t)
	return self:GetPositionOnCurve(arcParameter(self._state, t))
end

function Path2D:GetTangentOnCurveArcLength(t)
	return self:GetTangentOnCurve(arcParameter(self._state, t))
end

function Path2D:GetLength()
	return geometry(self._state).length
end

function Path2D:GetBoundingRect()
	local state = self._state
	local data = geometry(state)
	if not data.lower then return Rect.new(0, 0, 0, 0) end
	local halfWidth = Vector2.new(state.Thickness * 0.5, state.Thickness * 0.5)
	return Rect.new(data.lower - halfWidth, data.upper + halfWidth)
end

local function disconnectParent(state)
	if state.resize then state.resize:Disconnect() end
	if state.parentDestroying then state.parentDestroying:Disconnect() end
	state.resize, state.parentDestroying = nil, nil
end

function Path2D:Destroy()
	local state = self._state
	if state.destroyed then return end
	state.destroyed = true
	disconnectParent(state)
	state.root:Destroy()
	state.event:Destroy()
	state.Parent = nil
	table.clear(state.strokes)
	state.geometry = nil
end

local propertyTypes = {
	Name = "string", Closed = "boolean", Thickness = "number",
	Color3 = "Color3", Transparency = "number", Visible = "boolean", ZIndex = "number",
}

local metatable = {
	__index = function(self, key)
		local state = self._state
		if key == "ControlPointChanged" then return state.event.Event end
		if key == "SelectedControlPoint" then return 1 end
		if key == "SelectedControlPointData" then return state.points[1] or ControlPoint.new() end
		if key == "ClassName" then return "Path2D" end
		return Path2D[key] or state[key]
	end,
	__newindex = function(self, key, value)
		local state = self._state
		assert(not state.destroyed, "Path2D has been destroyed")
		if key == "Parent" then
			assert(value == nil or value:IsA("GuiObject"), "Path2D Parent must be a GuiObject or nil")
			if state.Parent == value then return end
			disconnectParent(state)
			state.Parent = value
			state.root.Parent = value
			if value then
				state.resize = value:GetPropertyChangedSignal("AbsoluteSize"):Connect(function() invalidate(state) end)
				state.parentDestroying = value.Destroying:Connect(function() self:Destroy() end)
			end
			invalidate(state)
			return
		end
		assert(propertyTypes[key], key .. " is not a writable Path2D property")
		assert(typeof(value) == propertyTypes[key], "Invalid value for Path2D." .. key)
		if key == "Thickness" then value = math.clamp(value, 0, 100) end
		if key == "Transparency" then value = math.clamp(value, 0, 1) end
		if state[key] == value then return end
		state[key] = value
		if key == "Name" then
			state.root.Name = value
		elseif key == "Closed" then
			invalidate(state)
		else
			render(state)
		end
	end,
}

function Path2D.new(parent)
	if Path2DControlPoint then
		local native = Instance.new("Path2D")
		native.Parent = parent
		return native
	end

	local root = Instance.new("Frame")
	root.Name = "Path2D"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundTransparency = 1
	root.Active = false
	root.InputSink = false

	local self = setmetatable({ _state = {
		root = root,
		event = Instance.new("BindableEvent"),
		points = {},
		strokes = {},
		Name = "Path2D",
		Closed = false,
		Thickness = 1,
		Color3 = Color3.new(1, 1, 1),
		Transparency = 0,
		Visible = true,
		ZIndex = 1,
	} }, metatable)
	self.Parent = parent
	return self
end

return Path2D
