local Emu = {}

local function isCombining(cp)
	if cp >= 0x0300 and cp <= 0x036F then return true end
	if cp >= 0x0483 and cp <= 0x0489 then return true end
	if cp >= 0x0591 and cp <= 0x05BD then return true end
	if cp >= 0x0610 and cp <= 0x061A then return true end
	if cp >= 0x064B and cp <= 0x065F then return true end
	if cp >= 0x0670 and cp <= 0x0670 then return true end
	if cp >= 0x06D6 and cp <= 0x06ED then return true end
	if cp >= 0x1AB0 and cp <= 0x1AFF then return true end
	if cp >= 0x1DC0 and cp <= 0x1DFF then return true end
	if cp >= 0x20D0 and cp <= 0x20FF then return true end
	if cp >= 0xFE00 and cp <= 0xFE0F then return true end
	if cp >= 0xFE20 and cp <= 0xFE2F then return true end
	if cp == 0x200B or cp == 0x200C or cp == 0x200D or cp == 0xFEFF then return true end
	return false
end

local function charWidth(cp)
	if isCombining(cp) then return 0 end
	if cp >= 0x1100 and cp <= 0x115F then return 2 end
	if cp >= 0x2E80 and cp <= 0x303E then return 2 end
	if cp >= 0x3041 and cp <= 0x33FF then return 2 end
	if cp >= 0x3400 and cp <= 0x4DBF then return 2 end
	if cp >= 0x4E00 and cp <= 0x9FFF then return 2 end
	if cp >= 0xA000 and cp <= 0xA4CF then return 2 end
	if cp >= 0xAC00 and cp <= 0xD7A3 then return 2 end
	if cp >= 0xF900 and cp <= 0xFAFF then return 2 end
	if cp >= 0xFE10 and cp <= 0xFE19 then return 2 end
	if cp >= 0xFE30 and cp <= 0xFE6F then return 2 end
	if cp >= 0xFF00 and cp <= 0xFF60 then return 2 end
	if cp >= 0xFFE0 and cp <= 0xFFE6 then return 2 end
	if cp >= 0x16FE0 and cp <= 0x16FE4 then return 2 end
	if cp >= 0x17000 and cp <= 0x1884F then return 2 end
	if cp >= 0x18B00 and cp <= 0x18CD5 then return 2 end
	if cp >= 0x1B000 and cp <= 0x1B152 then return 2 end
	if cp >= 0x1F004 and cp <= 0x1F004 then return 2 end
	if cp >= 0x1F0CF and cp <= 0x1F0CF then return 2 end
	if cp >= 0x1F18E and cp <= 0x1F18E then return 2 end
	if cp >= 0x1F191 and cp <= 0x1F19A then return 2 end
	if cp >= 0x1F200 and cp <= 0x1F202 then return 2 end
	if cp >= 0x1F210 and cp <= 0x1F23B then return 2 end
	if cp >= 0x1F240 and cp <= 0x1F248 then return 2 end
	if cp >= 0x1F250 and cp <= 0x1F251 then return 2 end
	if cp >= 0x1F300 and cp <= 0x1F320 then return 2 end
	if cp >= 0x1F32D and cp <= 0x1F335 then return 2 end
	if cp >= 0x1F337 and cp <= 0x1F37C then return 2 end
	if cp >= 0x1F37E and cp <= 0x1F393 then return 2 end
	if cp >= 0x1F3A0 and cp <= 0x1F3CA then return 2 end
	if cp >= 0x1F3CF and cp <= 0x1F3D3 then return 2 end
	if cp >= 0x1F3E0 and cp <= 0x1F3F0 then return 2 end
	if cp >= 0x1F3F4 and cp <= 0x1F3F4 then return 2 end
	if cp >= 0x1F3F8 and cp <= 0x1F43E then return 2 end
	if cp >= 0x1F440 and cp <= 0x1F440 then return 2 end
	if cp >= 0x1F442 and cp <= 0x1F4FC then return 2 end
	if cp >= 0x1F4FF and cp <= 0x1F53D then return 2 end
	if cp >= 0x1F54B and cp <= 0x1F54E then return 2 end
	if cp >= 0x1F550 and cp <= 0x1F567 then return 2 end
	if cp >= 0x1F57A and cp <= 0x1F57A then return 2 end
	if cp >= 0x1F595 and cp <= 0x1F596 then return 2 end
	if cp >= 0x1F5A4 and cp <= 0x1F5A4 then return 2 end
	if cp >= 0x1F5FB and cp <= 0x1F64F then return 2 end
	if cp >= 0x1F680 and cp <= 0x1F6C5 then return 2 end
	if cp >= 0x1F6CC and cp <= 0x1F6CC then return 2 end
	if cp >= 0x1F6D0 and cp <= 0x1F6D2 then return 2 end
	if cp >= 0x1F6D5 and cp <= 0x1F6D7 then return 2 end
	if cp >= 0x1F6DC and cp <= 0x1F6DF then return 2 end
	if cp >= 0x1F6EB and cp <= 0x1F6EC then return 2 end
	if cp >= 0x1F6F4 and cp <= 0x1F6FC then return 2 end
	if cp >= 0x1F7E0 and cp <= 0x1F7EB then return 2 end
	if cp >= 0x1F7F0 and cp <= 0x1F7F0 then return 2 end
	if cp >= 0x1F90C and cp <= 0x1F93A then return 2 end
	if cp >= 0x1F93C and cp <= 0x1F945 then return 2 end
	if cp >= 0x1F947 and cp <= 0x1F9FF then return 2 end
	if cp >= 0x1FA70 and cp <= 0x1FA74 then return 2 end
	if cp >= 0x1FA78 and cp <= 0x1FA7C then return 2 end
	if cp >= 0x1FA80 and cp <= 0x1FA86 then return 2 end
	if cp >= 0x1FA90 and cp <= 0x1FAAC then return 2 end
	if cp >= 0x1FAB0 and cp <= 0x1FAB9 then return 2 end
	if cp >= 0x1FAC0 and cp <= 0x1FAC5 then return 2 end
	if cp >= 0x1FAD0 and cp <= 0x1FAD9 then return 2 end
	if cp >= 0x1FAE0 and cp <= 0x1FAE7 then return 2 end
	if cp >= 0x1FAF0 and cp <= 0x1FAF6 then return 2 end
	if cp >= 0x20000 and cp <= 0x2FFFD then return 2 end
	if cp >= 0x30000 and cp <= 0x3FFFD then return 2 end
	return 1
end

local function utf8Length(b)
	if b < 0x80 then return 1 end
	if b >= 0xC2 and b <= 0xDF then return 2 end
	if b >= 0xE0 and b <= 0xEF then return 3 end
	if b >= 0xF0 and b <= 0xF4 then return 4 end
	return 0
end

local function decode(bytes)
	local b1 = bytes:byte(1)
	if not b1 or b1 < 0x80 then return b1 or 0 end
	local b2 = bytes:byte(2) or 0
	if #bytes < 2 then return b1 end
	if #bytes < 3 then return (b1 - 0xC0) * 64 + (b2 - 0x80) end
	local b3 = bytes:byte(3) or 0
	if #bytes < 4 then return (b1 - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80) end
	local b4 = bytes:byte(4) or 0
	return (b1 - 0xF0) * 262144 + (b2 - 0x80) * 4096 + (b3 - 0x80) * 64 + (b4 - 0x80)
end

local function ensureLine(state, y)
	while #state.lines <= y do
		table.insert(state.lines, {})
	end
	return state.lines[y + 1]
end

local function lineString(line)
	local parts = {}
	for i = 1, #line do
		if line[i] ~= false then
			table.insert(parts, line[i])
		end
	end
	return table.concat(parts)
end

local function scrollUpRegion(state, top, bottom, count)
	for _ = 1, count do
		table.remove(state.lines, top + 1)
		table.insert(state.lines, bottom + 1, {})
	end
end

local function scrollDownRegion(state, top, bottom, count)
	for _ = 1, count do
		table.remove(state.lines, bottom + 1)
		table.insert(state.lines, top + 1, {})
	end
end

local function lineFeed(state)
	local bottom = state.scrollBottom
	if bottom ~= nil and state.y == bottom then
		local top = state.scrollTop or 0
		ensureLine(state, bottom)
		scrollUpRegion(state, top, bottom, 1)
	elseif state.scrollTop ~= nil and bottom == nil then
		state.y = state.y + 1
		ensureLine(state, state.y)
	else
		state.y = state.y + 1
		ensureLine(state, state.y)
	end
	state.lastWritten = nil
end

local function reverseIndex(state)
	local top = state.scrollTop or 0
	if state.y == top then
		local bottom = state.scrollBottom
		if bottom ~= nil then
			ensureLine(state, bottom)
			scrollDownRegion(state, top, bottom, 1)
		end
	elseif state.y > 0 then
		state.y = state.y - 1
	end
	state.lastWritten = nil
end

local function saveCursor(state)
	state.saved = {
		x = state.x,
		y = state.y,
		scrollTop = state.scrollTop,
		scrollBottom = state.scrollBottom,
		insertMode = state.insertMode,
	}
end

local function restoreCursor(state)
	local saved = state.saved
	if not saved then
		state.x, state.y = 0, 0
		return
	end
	state.x, state.y = saved.x or 0, saved.y or 0
	ensureLine(state, state.y)
end

local function enterAlt(state)
	if state.alt then
		return
	end
	state.main = {
		lines = state.lines,
		x = state.x,
		y = state.y,
		scrollTop = state.scrollTop,
		scrollBottom = state.scrollBottom,
		insertMode = state.insertMode,
		saved = state.saved,
	}
	state.lines = {}
	state.x, state.y = 0, 0
	state.scrollTop, state.scrollBottom = nil, nil
	state.insertMode = false
	state.saved = nil
	state.lastWritten = nil
	state.alt = true
end

local function exitAlt(state)
	if not state.alt then
		return
	end
	local main = state.main
	state.main = nil
	state.alt = false
	if main then
		state.lines = main.lines
		state.x, state.y = main.x, main.y
		state.scrollTop, state.scrollBottom = main.scrollTop, main.scrollBottom
		state.insertMode = main.insertMode or false
		state.saved = main.saved
	else
		state.lines = {}
		state.x, state.y = 0, 0
	end
	state.lastWritten = nil
end

local function resetAll(state)
	state.lines = {}
	state.main = nil
	state.alt = false
	state.x, state.y = 0, 0
	state.scrollTop, state.scrollBottom = nil, nil
	state.insertMode = false
	state.saved = nil
	state.lastWritten = nil
	state.lastChar = nil
end

local function writeChar(state, text, width)
	local line = ensureLine(state, state.y)
	if width == 0 then
		local written = state.lastWritten
		if written and written.line == line then
			local idx = written.index
			if type(line[idx]) == "string" then
				line[idx] = line[idx] .. text
				return
			end
		end
		for i = math.min(state.x, #line), 1, -1 do
			if type(line[i]) == "string" and line[i] ~= "" then
				line[i] = line[i] .. text
				return
			end
		end
		return
	end
	if state.x > 0 and line[state.x] == false then
		line[state.x - 1] = " "
	end
	if state.x + 1 <= #line and line[state.x + 1] == false then
		line[state.x + 1] = " "
	end
	if state.insertMode and state.x < #line then
		local tail = {}
		for i = state.x + 1, #line do
			tail[#tail + 1] = line[i]
		end
		local base = state.x
		for i = 1, #tail do
			line[base + i] = tail[i]
		end
	end
	for i = #line + 1, state.x do
		line[i] = " "
	end
	line[state.x + 1] = text
	state.lastWritten = {line = line, index = state.x + 1}
	state.lastChar = {text = text, width = width}
	if width == 2 then
		line[state.x + 2] = false
		state.lastWritten.continuation = state.x + 2
		state.x = state.x + 2
	else
		state.x = state.x + 1
	end
end

local function parseParams(raw)
	local private = raw:sub(1, 1) == "?"
	if private then
		raw = raw:sub(2)
	end
	local params = {}
	for part in (raw .. ";"):gmatch("([^;]*);") do
		table.insert(params, tonumber(part) or false)
	end
	return params, private
end

local function param(params, index, default)
	local value = params[index]
	if value == nil or value == false then
		return default
	end
	return value
end

local function countParam(params, index)
	local value = params[index]
	if value == nil or value == false or value <= 0 then
		return 1
	end
	return math.floor(value)
end

local function blankRange(line, first, last)
	for i = first, last do
		line[i] = " "
	end
end

local function handleMode(state, params, private, enabled)
	if not private then
		for i = 1, #params do
			if params[i] == 4 then
				state.insertMode = enabled
			end
		end
		return
	end
	for i = 1, #params do
		local mode = params[i]
		if mode == 47 or mode == 1047 or mode == 1049 then
			if enabled then
				enterAlt(state)
			else
				exitAlt(state)
			end
		elseif mode == 1048 then
			if enabled then
				saveCursor(state)
			else
				restoreCursor(state)
			end
		end
	end
end

local function handleCSI(state, raw, final)
	local params, private = parseParams(raw)
	local f = final
	if f == "A" then
		state.y = math.max(0, state.y - countParam(params, 1))
	elseif f == "B" then
		state.y = state.y + countParam(params, 1)
		ensureLine(state, state.y)
	elseif f == "C" or f == "a" then
		state.x = state.x + countParam(params, 1)
	elseif f == "D" then
		state.x = math.max(0, state.x - countParam(params, 1))
	elseif f == "E" then
		state.y = state.y + countParam(params, 1)
		state.x = 0
		ensureLine(state, state.y)
	elseif f == "F" then
		state.y = math.max(0, state.y - countParam(params, 1))
		state.x = 0
	elseif f == "G" or f == "`" then
		state.x = math.max(0, countParam(params, 1) - 1)
	elseif f == "H" or f == "f" then
		local row = countParam(params, 1)
		local col = countParam(params, 2)
		state.y = math.max(0, row - 1)
		state.x = math.max(0, col - 1)
		ensureLine(state, state.y)
	elseif f == "d" then
		state.y = math.max(0, countParam(params, 1) - 1)
		ensureLine(state, state.y)
	elseif f == "e" then
		state.y = state.y + countParam(params, 1)
		ensureLine(state, state.y)
	elseif f == "J" then
		local mode = param(params, 1, 0) or 0
		local line = ensureLine(state, state.y)
		if mode == 0 then
			for i = state.x + 1, #line do
				line[i] = nil
			end
			for y = state.y + 1, #state.lines do
				state.lines[y] = {}
			end
		elseif mode == 1 then
			blankRange(line, 1, math.min(state.x + 1, #line))
			for y = 1, state.y - 1 do
				state.lines[y] = {}
			end
		elseif mode == 2 or mode == 3 then
			for y = 1, #state.lines do
				state.lines[y] = {}
			end
		end
	elseif f == "K" then
		local mode = param(params, 1, 0) or 0
		local line = ensureLine(state, state.y)
		if mode == 0 then
			for i = state.x + 1, #line do
				line[i] = nil
			end
		elseif mode == 1 then
			blankRange(line, 1, math.min(state.x + 1, #line))
		elseif mode == 2 then
			for i = 1, #line do
				line[i] = nil
			end
		end
	elseif f == "X" then
		local line = ensureLine(state, state.y)
		local n = countParam(params, 1)
		for i = state.x + 1, math.min(#line, state.x + n) do
			line[i] = " "
		end
	elseif f == "@" then
		local line = ensureLine(state, state.y)
		local n = countParam(params, 1)
		for _ = 1, n do
			table.insert(line, state.x + 1, " ")
		end
	elseif f == "P" then
		local line = ensureLine(state, state.y)
		local n = countParam(params, 1)
		for _ = 1, n do
			if state.x + 1 <= #line then
				table.remove(line, state.x + 1)
			end
		end
	elseif f == "L" then
		local bottom = state.scrollBottom or #state.lines - 1
		ensureLine(state, bottom)
		local n = math.min(countParam(params, 1), bottom - state.y + 1)
		for _ = 1, n do
			table.insert(state.lines, state.y + 1, {})
			table.remove(state.lines, bottom + 2)
		end
	elseif f == "M" then
		local bottom = state.scrollBottom or #state.lines - 1
		ensureLine(state, bottom)
		local n = math.min(countParam(params, 1), bottom - state.y + 1)
		for _ = 1, n do
			table.remove(state.lines, state.y + 1)
			table.insert(state.lines, bottom + 1, {})
		end
	elseif f == "S" then
		local top = state.scrollTop or 0
		local bottom = state.scrollBottom or #state.lines - 1
		ensureLine(state, bottom)
		if bottom >= top then
			scrollUpRegion(state, top, bottom, math.min(countParam(params, 1), bottom - top + 1))
		end
	elseif f == "T" then
		local top = state.scrollTop or 0
		local bottom = state.scrollBottom or #state.lines - 1
		ensureLine(state, bottom)
		if bottom >= top then
			scrollDownRegion(state, top, bottom, math.min(countParam(params, 1), bottom - top + 1))
		end
	elseif f == "b" then
		local last = state.lastChar
		if last then
			for _ = 1, countParam(params, 1) do
				writeChar(state, last.text, last.width)
			end
		end
	elseif f == "g" then
		return
	elseif f == "r" then
		local top = param(params, 1, nil)
		local bottom = param(params, 2, nil)
		if top == nil and bottom == nil and raw == "" then
			state.scrollTop, state.scrollBottom = nil, nil
		else
			local t = math.max(0, (top or 1) - 1)
			local b = (bottom or (math.max(state.y, #state.lines - 1, t) + 1)) - 1
			if b < t then
				b = t
			end
			state.scrollTop, state.scrollBottom = t, b
		end
		state.x, state.y = 0, 0
	elseif f == "s" then
		saveCursor(state)
		return
	elseif f == "u" then
		restoreCursor(state)
		return
	elseif f == "h" then
		handleMode(state, params, private, true)
	elseif f == "l" then
		handleMode(state, params, private, false)
	else
		return
	end
	if f == "A" or f == "B" or f == "C" or f == "D" or f == "E" or f == "F" or f == "G" or f == "`" or f == "H" or f == "f" or f == "d" or f == "e" then
		state.lastWritten = nil
	end
end

local function handleEscape(state, final)
	if final == "D" then
		lineFeed(state)
	elseif final == "M" then
		reverseIndex(state)
	elseif final == "E" then
		state.x = 0
		lineFeed(state)
	elseif final == "7" then
		saveCursor(state)
	elseif final == "8" then
		restoreCursor(state)
	elseif final == "c" then
		resetAll(state)
	end
end

function Emu.new()
	return {
		lines = {},
		x = 0,
		y = 0,
		insertMode = false,
		alt = false,
		parserState = "text",
		csi = "",
		pending = "",
		saved = nil,
		main = nil,
		scrollTop = nil,
		scrollBottom = nil,
		lastChar = nil,
		lastWritten = nil,
	}
end

function Emu.isAlt(state)
	return state.alt == true
end

function Emu.leaveAlt(state)
	exitAlt(state)
end

function Emu.text(state)
	local parts = {}
	for i = 1, #state.lines do
		parts[i] = lineString(state.lines[i])
	end
	return table.concat(parts, "\n")
end

function Emu.trim(state, maxBytes)
	if state.alt then
		return 0
	end
	local total = 0
	for i = 1, #state.lines do
		total = total + #lineString(state.lines[i]) + 1
	end
	local dropped = 0
	local count = 0
	while total > maxBytes and #state.lines > 1 do
		local removed = table.remove(state.lines, 1)
		local bytes = #lineString(removed) + 1
		total = total - bytes
		dropped = dropped + bytes
		count = count + 1
	end
	if count > 0 then
		state.y = math.max(0, state.y - count)
		if state.saved then
			state.saved.y = math.max(0, (state.saved.y or 0) - count)
		end
		if state.scrollTop ~= nil then
			state.scrollTop = state.scrollTop - count
			if state.scrollTop < 0 then
				state.scrollTop = nil
				state.scrollBottom = nil
			elseif state.scrollBottom ~= nil then
				state.scrollBottom = state.scrollBottom - count
			end
		end
		state.lastWritten = nil
	end
	return dropped
end

function Emu.feed(state, chunk)
	if chunk == "" then
		return
	end
	local data = state.pending .. chunk
	state.pending = ""
	local i = 1
	while i <= #data do
		local b = data:byte(i)
		local ps = state.parserState
		if ps == "text" then
			if b == 27 then
				state.parserState = "escape"
				state.lastWritten = nil
				i = i + 1
			elseif b == 13 then
				state.x = 0
				state.lastWritten = nil
				i = i + 1
			elseif b == 10 then
				lineFeed(state)
				i = i + 1
			elseif b == 8 then
				state.x = math.max(0, state.x - 1)
				state.lastWritten = nil
				i = i + 1
			elseif b == 9 then
				local nextStop = (math.floor(state.x / 8) + 1) * 8
				while state.x < nextStop do
					writeChar(state, " ", 1)
				end
				i = i + 1
			elseif b == 11 or b == 12 then
				lineFeed(state)
				i = i + 1
			elseif b < 32 or b == 127 then
				i = i + 1
			else
				local len = utf8Length(b)
				if len == 0 then
					writeChar(state, data:sub(i, i), 1)
					i = i + 1
				elseif i + len - 1 > #data then
					state.pending = data:sub(i)
					break
				else
					local valid = true
					for j = 1, len - 1 do
						local cb = data:byte(i + j)
						if cb < 128 or cb >= 192 then
							valid = false
							break
						end
					end
					if not valid then
						writeChar(state, data:sub(i, i), 1)
						i = i + 1
					else
						local bytes = data:sub(i, i + len - 1)
						writeChar(state, bytes, charWidth(decode(bytes)))
						i = i + len
					end
				end
			end
		elseif ps == "escape" then
			if b == 91 then
				state.parserState = "csi"
				state.csi = ""
			elseif b == 93 or b == 80 or b == 95 or b == 94 then
				state.parserState = "string"
			elseif b >= 32 and b <= 47 then
				state.parserState = "escInter"
			elseif b >= 48 and b <= 126 then
				handleEscape(state, string.char(b))
				state.parserState = "text"
			else
				state.parserState = "text"
			end
			i = i + 1
		elseif ps == "escInter" then
			if b >= 48 and b <= 126 then
				handleEscape(state, string.char(b))
				state.parserState = "text"
			elseif b < 32 then
				state.parserState = "text"
			end
			i = i + 1
		elseif ps == "csi" then
			if b >= 64 and b <= 126 then
				handleCSI(state, state.csi, string.char(b))
				state.csi = ""
				state.parserState = "text"
			elseif b >= 32 and b <= 63 then
				state.csi = state.csi .. string.char(b)
			elseif b == 27 then
				state.parserState = "escape"
				state.csi = ""
			end
			i = i + 1
		elseif ps == "string" then
			if b == 7 then
				state.parserState = "text"
			elseif b == 27 then
				state.parserState = "stringEscape"
			end
			i = i + 1
		elseif ps == "stringEscape" then
			state.parserState = b == 92 and "text" or "string"
			i = i + 1
		else
			state.parserState = "text"
		end
	end
end

return Emu
