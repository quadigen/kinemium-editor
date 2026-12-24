local Values = {}

local LIMIT = 1e7

Values.limit = LIMIT

local CALLS = {
	["Color3.new"] = Color3.new,
	["Color3.fromRGB"] = Color3.fromRGB,
	["Color3.fromHSV"] = Color3.fromHSV,
	["Color3.fromHex"] = Color3.fromHex,
	["ColorSequence.new"] = ColorSequence.new,
	["ColorSequenceKeypoint.new"] = ColorSequenceKeypoint.new,
	["NumberSequence.new"] = NumberSequence.new,
	["NumberSequenceKeypoint.new"] = NumberSequenceKeypoint.new,
	["TweenInfo.new"] = TweenInfo.new,
	["Ray.new"] = Ray.new,
	["Region3.new"] = Region3.new,
	["Font.new"] = Font.new,
	["Font.fromEnum"] = Font.fromEnum,
	["Font.fromName"] = Font.fromName,
	["Font.fromId"] = Font.fromId,
	["math.rad"] = math.rad,
	["math.deg"] = math.deg,
	["Vector3.new"] = Vector3.new,
	["CFrame.new"] = CFrame.new,
	["CFrame.lookAt"] = CFrame.lookAt,
	["CFrame.lookAlong"] = CFrame.lookAlong,
	["CFrame.Angles"] = CFrame.Angles,
	["CFrame.fromEulerAngles"] = CFrame.fromEulerAngles,
	["CFrame.fromEulerAnglesXYZ"] = CFrame.fromEulerAnglesXYZ,
	["CFrame.fromEulerAnglesYXZ"] = CFrame.fromEulerAnglesYXZ,
	["CFrame.fromOrientation"] = CFrame.fromOrientation,
	["CFrame.fromAxisAngle"] = CFrame.fromAxisAngle,
	["CFrame.fromMatrix"] = CFrame.fromMatrix,
}

local VALUES = {
	["math.pi"] = math.pi,
	["Vector3.zero"] = Vector3.zero,
	["Vector3.one"] = Vector3.one,
	["Vector3.xAxis"] = Vector3.xAxis,
	["Vector3.yAxis"] = Vector3.yAxis,
	["Vector3.zAxis"] = Vector3.zAxis,
	["CFrame.identity"] = CFrame.identity,
}

local ENUMS = {
	EasingStyle = true,
	EasingDirection = true,
	Font = true,
	FontWeight = true,
	FontStyle = true,
}

local function numbersOf(value)
	local kind = typeof(value)
	if kind == "CFrame" then
		return { value:GetComponents() }
	elseif kind == "Vector3" or kind == "vector" then
		return { value.X, value.Y, value.Z }
	elseif kind == "Ray" then
		local origin, direction = value.Origin, value.Direction
		return { origin.X, origin.Y, origin.Z, direction.X, direction.Y, direction.Z }
	elseif kind == "Region3" then
		local low, high = value.Min, value.Max
		return { low.X, low.Y, low.Z, high.X, high.Y, high.Z }
	end
	return {}
end

function Values.finite(value)
	for _, number in ipairs(numbersOf(value)) do
		if number ~= number or math.abs(number) > LIMIT then
			return false
		end
	end
	return true
end

function Values.parse(source)
	local position = 1
	local expression

	local function skip()
		position = string.match(source, "^%s*()", position)
	end

	local function take(character)
		skip()
		if string.sub(source, position, position) == character then
			position += 1
			return true
		end
		return false
	end

	local function primary()
		skip()
		if take("(") then
			local value = expression()
			assert(take(")"))
			return value
		end

		local number, after = string.match(source, "^(%d*%.?%d*[eE][%+%-]?%d+)()", position)
		if number == nil then
			number, after = string.match(source, "^(%d*%.?%d*)()", position)
		end
		if number ~= nil and tonumber(number) ~= nil then
			position = after
			return tonumber(number)
		end

		local quote, content, closing = string.match(source, "^([\"'])([^\"'\\\n]*)([\"'])", position)
		if quote ~= nil then
			assert(quote == closing)
			position += #content + 2
			return content
		end

		if take("{") then
			local items = {}
			while not take("}") do
				table.insert(items, (expression()))
				if not take(",") then
					assert(take("}"))
					break
				end
			end
			return items
		end

		local path, finish = string.match(source, "^([%a_][%w_%.]*)()", position)
		assert(path ~= nil)
		position = finish
		if string.sub(path, 1, 5) == "Enum." then
			local group, name = string.match(path, "^Enum%.([%w_]+)%.([%w_]+)$")
			assert(ENUMS[group])
			return (Enum :: any)[group][name]
		end
		if path == "true" or path == "false" then
			return path == "true"
		elseif path == "nil" then
			return nil
		end
		if VALUES[path] ~= nil then
			return VALUES[path]
		end

		local call = assert(CALLS[path])
		assert(take("("))
		local arguments, count = {}, 0
		if not take(")") then
			repeat
				count += 1
				arguments[count] = expression()
			until not take(",")
			assert(take(")"))
		end
		return call(table.unpack(arguments, 1, count))
	end

	local function unary()
		if take("-") then
			return -unary()
		end
		return primary()
	end

	local function product()
		local value = unary()
		while true do
			if take("*") then
				value *= unary()
			elseif take("/") then
				value /= unary()
			else
				return value
			end
		end
	end

	expression = function()
		local value = product()
		while true do
			if take("+") then
				value += product()
			elseif take("-") then
				value -= product()
			else
				return value
			end
		end
	end

	local ok, value = pcall(function()
		local result = expression()
		skip()
		assert(position > #source)
		for _, number in ipairs(numbersOf(result)) do
			assert(number == number and math.abs(number) <= LIMIT)
		end
		return result
	end)
	return ok and value or nil
end

function Values.number(value)
	value = math.floor(value * 1000 + 0.5) / 1000
	return value == 0 and "0" or string.format("%.10g", value)
end

function Values.angle(value)
	local text = Values.number(value)
	return text == "0" and text or "math.rad(" .. text .. ")"
end

function Values.vector(value)
	return "Vector3.new("
		.. Values.number(value.X)
		.. ", "
		.. Values.number(value.Y)
		.. ", "
		.. Values.number(value.Z)
		.. ")"
end

function Values.color(value)
	local function channel(number)
		return tostring(math.floor(math.clamp(number, 0, 1) * 255 + 0.5))
	end
	return "Color3.fromRGB(" .. channel(value.R) .. ", " .. channel(value.G) .. ", " .. channel(value.B) .. ")"
end

function Values.sequence(value, source)
	local isColor = typeof(value) == "ColorSequence"
	local name = isColor and "ColorSequence" or "NumberSequence"
	local points = value.Keypoints
	local function entry(point)
		return isColor and Values.color(point.Value) or Values.number(point.Value)
	end
	local plain = isColor or (points[1].Envelope == 0 and points[#points].Envelope == 0)
	if plain and #points == 2 then
		local first, last = entry(points[1]), entry(points[2])
		return name .. ".new(" .. (first == last and first or first .. ", " .. last) .. ")"
	end

	local lines = {}
	for _, point in ipairs(points) do
		local text = name .. "Keypoint.new(" .. Values.number(point.Time) .. ", " .. entry(point)
		if not isColor and point.Envelope ~= 0 then
			text ..= ", " .. Values.number(point.Envelope)
		end
		table.insert(lines, text .. ")")
	end
	local indent = string.match(source, "\n([ \t]*)[^\n]*$")
	if indent == nil then
		return name .. ".new({ " .. table.concat(lines, ", ") .. " })"
	end
	local inner = string.match(source, "\n([ \t]+)" .. name .. "Keypoint") or indent .. "\t"
	return name .. ".new({\n" .. inner .. table.concat(lines, ",\n" .. inner) .. ",\n" .. indent .. "})"
end

return Values
