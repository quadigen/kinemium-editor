if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")

local Languages = require("@internal/code_languages")
local Preferences = require("@internal/preferences")
local TextService = game:GetService("TextService")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local Filesystem = game:GetService("Filesystem")
local LuauService = game:GetService("LuauService")

local function filesystemRequest(method, path, argument, content)
	local requestId = Filesystem:RequestAsync(
		method,
		type(path) == "string" and path or "",
		type(argument) == "string" and argument or "",
		type(content) == "string" and content or ""
	)
	if type(requestId) ~= "number" then
		error("Could not queue filesystem request: " .. tostring(method), 2)
	end
	while true do
		local complete, result, requestError = Filesystem:PollAsync(requestId)
		if complete then
			if requestError ~= nil then
				error(tostring(requestError), 2)
			end
			return result
		end
		task.wait()
	end
end

local function C(key)
	local colors = UI.tokens.color

	return colors[key] or colors.text
end

local function fontSize(key)
	return UI.tokens.type[key]
end

local function cornerRadius(key)
	return UI.tokens.radius[key]
end

local function snapshotColors()
	local snapshot = {}

	for key, value in pairs(UI.tokens.color) do
		snapshot[key] = value
	end

	return snapshot
end

local function colorsChanged(snapshot)
	if snapshot == nil then
		return true
	end

	local colors = UI.tokens.color

	for key, value in pairs(colors) do
		if snapshot[key] ~= value then
			return true
		end
	end

	for key in pairs(snapshot) do
		if colors[key] == nil then
			return true
		end
	end

	return false
end

local MONACO_THEME_COLOR_KEYS = {
	"panel",
	"panelRaised",
	"surface",
	"surfaceAlt",
	"hover",
	"border",
	"text",
	"subtext",
	"muted",
	"accent",
	"selection",
	"focus",
	"warning",
	"error",
	"success",
	"syntaxPlain",
	"syntaxLocal",
	"syntaxType",
	"syntaxFunction",
}

local function monacoColorHex(color)
	if typeof(color) ~= "Color3" then
		return nil
	end

	local r = math.clamp(math.floor(color.R * 255 + 0.5), 0, 255)
	local g = math.clamp(math.floor(color.G * 255 + 0.5), 0, 255)
	local b = math.clamp(math.floor(color.B * 255 + 0.5), 0, 255)

	return string.format("#%02X%02X%02X", r, g, b)
end

local function enumName(value, fallback)
	local ok, name = pcall(function()
		return value.Name
	end)

	return ok and type(name) == "string" and name or fallback
end

local function buildMonacoTheme()
	local source = UI.tokens.color
	local colors = {}

	for _, key in ipairs(MONACO_THEME_COLOR_KEYS) do
		local value = monacoColorHex(source[key])
		if value then
			colors[key] = value
		end
	end

	local panel = source.panel or source.canvas or Color3.new(0, 0, 0)
	local luminance = panel.R * 0.2126 + panel.G * 0.7152 + panel.B * 0.0722
	local font = UI.tokens.font or {}

	return {
		base = luminance > 0.45 and "vs" or "vs-dark",
		colors = colors,
		font = {
			family = font.family or "builtin://fonts/JetBrainsMono-Regular.ttf",
			weight = enumName(font.weight, "Regular"),
			style = enumName(font.style, "Normal"),
		},
	}
end

local TAB_STRIP_HEIGHT = 26
local STATUS_HEIGHT = 20
local FIND_WIDTH = 340
local FIND_HEIGHT = 28
local FIND_HEIGHT_REPLACE = FIND_HEIGHT * 2 - 4
local GOTO_WIDTH = 220
local TAB_MIN_WIDTH = 104
local TAB_MAX_WIDTH = 240
local TAB_CLOSE_SIZE = 18
local TAB_FONT = "builtin://fonts/Montserrat-Regular.ttf"

local SUGGEST_WIDTH = 340
local SUGGEST_DETAIL_WIDTH = 124
local SUGGEST_ROW_HEIGHT = 25
local SUGGEST_MAX_ROWS = 8
local SUGGEST_PADDING = 4
local SUGGEST_ICON_SIZE = 16
local SUGGEST_DETAILS_WIDTH = 300
local SUGGEST_LINE_HEIGHT = 22

local DIAGNOSTIC_WIDTH = 500
local DIAGNOSTIC_FOOTER_HEIGHT = 30
local DIAGNOSTIC_FONT = "builtin://fonts/JetBrainsMono-Regular.ttf"
local DIAGNOSTIC_DELAY = 0.18

local CODE_CHAR_WIDTH = 8

local AUTO_END_BLOCKS = true

local COMMIT_DELAY = 0.35
local MAX_FIND_MATCHES = 5000
local MAX_CLOSED_TABS = 10
local POPUP_LERP_SPEED = 26

local SELECTION_BASE = 0

-- Intellisense tuning
local MAX_TABLE_ENTRIES = 400 -- cap on keys listed for a runtime table (shared, _G, ...)
local REFLECTION_INHERIT_OPTIONS = { IncludeInherited = true } -- options table passed to ReflectionService getters

local iconRoot = "builtin://global-icons/"

local KIND_ICONS = {
	Keyword = "codicon-symbol-keyword.svg",
	Snippet = "codicon-symbol-snippet.svg",
	Local = "codicon-symbol-variable.svg",
	Global = "codicon-symbol-variable.svg",
	Type = "codicon-symbol-class.svg",
	Instance = "codicon-symbol-field.svg",
	Table = "codicon-symbol-namespace.svg",
	Property = "codicon-symbol-property.svg",
	Member = "codicon-symbol-field.svg",
	Value = "codicon-symbol-constant.svg",
	Function = "codicon-symbol-method.svg",
	Method = "codicon-symbol-method.svg",
	Callback = "codicon-symbol-method.svg",
	Event = "codicon-symbol-event.svg",
	Service = "codicon-symbol-class.svg",
}

-- Monaco's symbolIcon.*Foreground colours (vs-dark).
local KIND_ICON_COLOR_KEYS = {
	Keyword = "syntaxPlain",
	Snippet = "syntaxPlain",
	Local = "syntaxLocal",
	Global = "syntaxLocal",
	Type = "syntaxType",
	Instance = "syntaxLocal",
	Table = "syntaxPlain",
	Property = "syntaxPlain",
	Member = "syntaxLocal",
	Value = "syntaxPlain",
	Function = "syntaxFunction",
	Method = "syntaxFunction",
	Callback = "syntaxFunction",
	Event = "syntaxType",
	Service = "syntaxType",
}

local KIND_ICON_FALLBACKS = {
	Keyword = Color3.fromRGB(204, 204, 204),
	Snippet = Color3.fromRGB(204, 204, 204),
	Local = Color3.fromRGB(117, 190, 255),
	Global = Color3.fromRGB(117, 190, 255),
	Type = Color3.fromRGB(238, 157, 40),
	Instance = Color3.fromRGB(117, 190, 255),
	Table = Color3.fromRGB(204, 204, 204),
	Property = Color3.fromRGB(204, 204, 204),
	Member = Color3.fromRGB(117, 190, 255),
	Value = Color3.fromRGB(204, 204, 204),
	Function = Color3.fromRGB(177, 128, 215),
	Method = Color3.fromRGB(177, 128, 215),
	Callback = Color3.fromRGB(177, 128, 215),
	Event = Color3.fromRGB(238, 157, 40),
	Service = Color3.fromRGB(238, 157, 40),
}

local function kindIconColor(kind)
	local key = KIND_ICON_COLOR_KEYS[kind]
	if key then
		return C(key)
	end

	return KIND_ICON_FALLBACKS[kind] or Color3.fromRGB(204, 204, 204)
end

local KIND_COLOR_KEYS = {
	Keyword = "accent",
	Snippet = "accent",
	Global = "accent",
	Table = "warning",
	Function = "success",
	Method = "success",
	Callback = "success",
	Value = "subtext",
	Type = "subtext",
	Property = "text",
	Member = "text",
	Event = "warning",
	Instance = "text",
	Local = "subtext",
	Service = "text",
}

local function kindColor(kind)
	return C(KIND_COLOR_KEYS[kind] or "text")
end

local SIGNATURES = {}
local SIGNATURES_LOWER = {}

local function addSignatures(prefix, text)
	for name, params in string.gmatch(text, "([%w_]+)%(([^)]*)%)") do
		local list = {}

		for param in string.gmatch(params, "[^,%s]+") do
			table.insert(list, param)
		end

		local key = prefix == "" and name or (prefix .. "." .. name)

		SIGNATURES[key] = list
		SIGNATURES_LOWER[string.lower(key)] = list
	end
end

addSignatures(
	"math",
	[[abs(x) acos(x) asin(x) atan(x) atan2(y,x) ceil(x) clamp(value,min,max) cos(x) cosh(x) deg(x) exp(x)
	floor(x) fmod(x,y) frexp(x) ldexp(m,e) lerp(alpha,from,to) log(x,base) log10(x) max(a,b) min(a,b) modf(x)
	noise(x,y,z) pow(x,y) rad(x) random(m,n) randomseed(x) round(x) sign(x) sin(x) sinh(x) sqrt(x) tan(x) tanh(x)]]
)
addSignatures(
	"string",
	[[byte(s,i,j) char(...) find(s,pattern,init,plain) format(s,...) gmatch(s,pattern) gsub(s,pattern,replacement,n)
	len(s) lower(s) match(s,pattern,init) pack(...) packsize(s) rep(s,n,separator) reverse(s) split(s,separator)
	sub(s,i,j) unpack(s,pos) upper(s)]]
)
addSignatures(
	"table",
	[[clear(list) clone(list) concat(list,separator,i,j) create(count) find(list,value,init) foreach(list,callback)
	foreachi(list,callback) freeze(list) getn(list) insert(list,value) isarray(list) isfrozen(list) join(...)
	maxn(list) move(source,from,to,target,targetFrom) pack(...) remove(list,index) sort(list,comparator)
	unfreeze(list) unpack(list,i,j)]]
)
addSignatures(
	"task",
	[[cancel(thread) defer(callback,...) delay(seconds,callback,...) desynchronize(callback,...) spawn(callback,...)
	synchronize(callback,...) wait(seconds)]]
)
addSignatures("os", [[clock() date(format,time) difftime(t2,t1) time(table)]])
addSignatures("coroutine", [[close(co) create(f) isyieldable() resume(co,...) running() status(co) wrap(f) yield(...)]])
addSignatures(
	"utf8",
	[[char(...) codepoint(s,i,j) codes(s) graphemes(s) len(s,i,j) nfcnormalize(s) nfdnormalize(s) offset(s,n,i)]]
)
addSignatures(
	"bit32",
	[[arshift(x,disp) band(x,y) bnot(x) bor(x,y) btest(x,y) bxor(x,y) byteswap(x) countlz(x) countrz(x)
	extract(x,field,width) lrotate(x,disp) lshift(x,disp) replace(x,v,field,width) rrotate(x,disp) rshift(x,disp)]]
)
addSignatures("debug", [[info(...) profilebegin(label) profileend() traceback(message,level)]])
addSignatures("vector", [[create(x,y,z) angle(a,b) cross(a,b) dot(a,b) magnitude(v) normalize(v)]])
addSignatures(
	"buffer",
	[[create(size) copy(target,source,targetStart,sourceStart,count) fill(buffer,value,start,count) fromstring(s)
	len(buffer) readf32(buffer,offset) readf64(buffer,offset) readi8(buffer,offset) readi16(buffer,offset)
	readi32(buffer,offset) readu8(buffer,offset) readu16(buffer,offset) readu32(buffer,offset)
	readstring(buffer,offset,count) tostring(buffer) writef32(buffer,offset,value) writef64(buffer,offset,value)
	writei8(buffer,offset,value) writei16(buffer,offset,value) writei32(buffer,offset,value)
	writeu8(buffer,offset,value) writeu16(buffer,offset,value) writeu32(buffer,offset,value)
	writestring(buffer,offset,value,count)]]
)
addSignatures("Vector2", [[new(x,y) Unit(self) Cross(a,b) Dot(a,b) FuzzyEq(other,epsilon) Lerp(alpha,other)]])
addSignatures(
	"Vector3",
	[[new(x,y,z) FromNormalId(normalId) FromAxis(axis) Unit(self) Abs(self) Ceil(self) Floor(self) Sign(self)
	Cross(a,b) Angle(other) Dot(a,b) FuzzyEq(other,epsilon) Lerp(alpha,other) Max(other) Min(other)]]
)
addSignatures("Vector2int16", [[new(x,y)]])
addSignatures("Vector3int16", [[new(x,y,z)]])
addSignatures(
	"Color3",
	[[new(red,green,blue) fromRGB(red,green,blue) fromHSV(hue,saturation,value) fromHex(hex) Lerp(alpha,other)
	ToHSV(self) ToHex(self) ToRGB(self)]]
)
addSignatures(
	"CFrame",
	[[new(x,y,z) Angles(rx,ry,rz) fromEulerAnglesXYZ(rx,ry,rz) fromEulerAnglesYXZ(ry,rx,rz) fromOrientation(rx,ry,rz)
	fromAxisAngle(axis,angle) lookAt(at,look) lookAlong(at,dir) fromMatrix(pos,vX,vY,vZ) Lerp(alpha,other)
	ToWorldSpace(other) ToObjectSpace(other) PointToWorldSpace(otherPoint) PointToObjectSpace(otherPoint)
	VectorToWorldSpace(otherVector) VectorToObjectSpace(otherVector) Orthonormalize(self) AngleBetween(other)
	FuzzyEq(other,epsilon) ToEulerAnglesXYZ(self) ToEulerAnglesYXZ(self) ToOrientation(self) ToAxisAngle(self)]]
)
addSignatures(
	"Quaternion",
	[[new(x,y,z,w) fromAxisAngle(axis,angle) Unit(self) Conjugate(self) Inverse(self) Dot(a,b) Lerp(alpha,other)
	Slerp(alpha,other) ToAxisAngle(self)]]
)
addSignatures("Axes", [[new(x,y,z)]])
addSignatures("UDim", [[new(scale,offset) Lerp(alpha,other) FuzzyEq(other,epsilon)]])
addSignatures(
	"UDim2",
	[[new(xScale,xOffset,yScale,yOffset) fromScale(x,y) fromOffset(x,y) Lerp(alpha,other) FuzzyEq(other,epsilon)]]
)
addSignatures("Ray", [[new(origin,direction) Unit(self) ClosestPoint(point) Distance(point)]])
addSignatures("Rect", [[new(x,y,width,height)]])
addSignatures("Region3", [[new(cframe,size) ExpandToGrid(step)]])
addSignatures("Region3int16", [[new(cframe,size)]])
addSignatures("NumberRange", [[new(min,max)]])
addSignatures("NumberSequence", [[new(keypoints) Keypoint(time,value,envelope)]])
addSignatures("ColorSequence", [[new(keypoints) Keypoint(time,color)]])
addSignatures("TweenInfo", [[new(time,easingStyle,easingDirection,repeatCount,reverses,delayTime)]])
addSignatures("BrickColor", [[new(value)]])
addSignatures(
	"Random",
	[[new(seed) NextInteger(min,max) NextNumber(min,max) NextUnitVector() Shuffle(list) Clone(self)]]
)
addSignatures("DateTime", [[now() fromUnixTimestamp(seconds) fromUnixTimestampMillis(milliseconds)]])
addSignatures("PhysicalProperties", [[new(density,friction,elasticity,frictionWeight,elasticityWeight)]])
addSignatures("OverlapParams", [[AddToFilter(instance)]])
addSignatures(
	"Instance",
	[[new(className,parent) fromJSON(json) Clone(self) Destroy(self) FindFirstChild(name,recursive)
	FindFirstChildOfClass(className,recursive) GetChildren(self) GetDescendants(self) GetFullName(self)
	GetAttribute(attribute) GetAttributes(self) SetAttribute(attribute,value) IsA(className)
	IsAncestorOf(instance) IsDescendantOf(instance) GetService(className)]]
)
addSignatures("Classes", [[define(name,spec) undefine(name) get(name) list() fire(instance,eventName,...)]])
addSignatures(
	"",
	[[print(...) warn(...) error(message,level) assert(value,message) pcall(f,...) xpcall(f,handler) type(value)
	typeof(value) select(index,...) setmetatable(table,metatable) getmetatable(object) rawget(table,index)
	rawset(table,index,value) rawequal(a,b) rawlen(value) require(module) tostring(value) tonumber(value,base)
	next(table,key) unpack(table,i,j) pairs(table) ipairs(table) waitforchild(child,timeout) tick()
	delay(seconds,callback,...) spawn(callback,...) wait(seconds)]]
)

local function listOf(kind, text)
	local list = {}

	for name in string.gmatch(text, "[%w_]+") do
		table.insert(list, { name = name, kind = kind })
	end

	return list
end

local KEYWORDS = listOf(
	"Keyword",
	[[and break continue do else elseif end export false for function if in local nil not or repeat return then
	true type until while]]
)

local GLOBALS = {}

for _, group in ipairs({
	listOf("Global", "game workspace script shared _G"),
	listOf("Table", "Classes bit32 buffer coroutine debug math os string table task utf8 vector"),
	listOf(
		"Function",
		[[assert delay error getmetatable ipairs next pairs pcall print rawequal rawget rawlen rawset require select
		setmetatable spawn tick tonumber tostring type typeof unpack warn wait waitforchild xpcall]]
	),
	listOf(
		"Type",
		[[BrickColor Axes CFrame Color3 ColorSequence DateTime Enum Faces Font Instance NumberRange NumberSequence
		OverlapParams PathWaypoint PhysicalProperties Quaternion Random Ray Rect Region3 Region3int16 TweenInfo
		UDim UDim2 UniqueId Vector2 Vector2int16 Vector3 Vector3int16]]
	),
}) do
	for _, entry in ipairs(group) do
		table.insert(GLOBALS, entry)
	end
end

local KIND_LETTERS = { M = "Method", P = "Property", F = "Function", V = "Value" }
local BUILTIN_MEMBERS = {}
local BUILTIN_MEMBERS_LOWER = {}

local function addMembers(path, text)
	local list = {}

	for name, letter in string.gmatch(text, "([%w_]+):(%a)") do
		table.insert(list, { name = name, kind = KIND_LETTERS[letter] or "Member" })
	end

	BUILTIN_MEMBERS[path] = list
	BUILTIN_MEMBERS_LOWER[string.lower(path)] = list
end

addMembers("Vector2", "new:M X:P Y:P Magnitude:P Unit:M Cross:M Dot:M FuzzyEq:M Lerp:M")
addMembers(
	"Vector3",
	[[new:M FromNormalId:M FromAxis:M x:P X:P y:P Y:P z:P Z:P Magnitude:P Unit:M Abs:M Ceil:M Floor:M Sign:M
	Cross:M Angle:M Dot:M FuzzyEq:M Lerp:M Max:M Min:M]]
)
addMembers("Vector2int16", "new:M X:P Y:P")
addMembers("Vector3int16", "new:M X:P Y:P Z:P")
addMembers("Color3", "new:M fromRGB:M fromHSV:M fromHex:M R:P G:P B:P Lerp:M ToHSV:M ToHex:M ToRGB:M")
addMembers(
	"CFrame",
	[[new:M Angles:M fromEulerAnglesXYZ:M fromEulerAnglesYXZ:M fromOrientation:M fromAxisAngle:M lookAt:M
	lookAlong:M fromMatrix:M Position:P p:P Rotation:P RightVector:P XVector:P UpVector:P YVector:P LookVector:P
	ZVector:P X:P Y:P Z:P Inverse:M Lerp:M ToWorldSpace:M ToObjectSpace:M PointToWorldSpace:M
	PointToObjectSpace:M VectorToWorldSpace:M VectorToObjectSpace:M Orthonormalize:M GetComponents:M
	components:M ToEulerAnglesXYZ:M ToEulerAnglesYXZ:M ToOrientation:M ToAxisAngle:M FuzzyEq:M AngleBetween:M]]
)
addMembers(
	"Quaternion",
	"new:M fromAxisAngle:M X:P Y:P Z:P W:P Magnitude:P Unit:M Conjugate:M Inverse:M Dot:M Lerp:M Slerp:M ToAxisAngle:M"
)
addMembers("Axes", "new:M X:P Y:P Z:P")
addMembers("UDim", "new:M Scale:P Offset:P Lerp:M FuzzyEq:M")
addMembers(
	"UDim2",
	[[new:M fromScale:M fromOffset:M X:P Y:P XScale:P XOffset:P YScale:P YOffset:P Width:P Height:P Lerp:M
	FuzzyEq:M]]
)
addMembers("Ray", "new:M Origin:P Direction:P Unit:M ClosestPoint:M Distance:M")
addMembers("Rect", "new:M Min:P Max:P Width:P Height:P")
addMembers("Region3", "new:M Min:P Max:P Size:P CFrame:P ExpandToGrid:M")
addMembers("Region3int16", "new:M Min:P Max:P Size:P CFrame:P")
addMembers("NumberRange", "new:M Min:P Max:P")
addMembers("NumberSequence", "new:M Keypoint:M Time:P Value:P Envelope:P Keypoints:P")
addMembers("ColorSequence", "new:M Keypoint:M Time:P Value:P Keypoints:P")
addMembers("TweenInfo", "new:M Time:P EasingStyle:P EasingDirection:P RepeatCount:P Reverses:P DelayTime:P")
addMembers("BrickColor", "new:M Number:P Name:P Color:P")
addMembers("Random", "new:M NextInteger:M NextNumber:M NextUnitVector:M Shuffle:M Clone:M")
addMembers("DateTime", "now:M fromUnixTimestamp:M fromUnixTimestampMillis:M")
addMembers("PhysicalProperties", "new:M Density:P Friction:P Elasticity:P FrictionWeight:P ElasticityWeight:P")
addMembers(
	"OverlapParams",
	[[FilterDescendantsInstances:P ExcludeInstances:P IncludeInstances:P FilterType:P MaxParts:P CollisionGroup:P
	Tolerance:P RespectCanCollide:P BruteForceAllSlow:P AddToFilter:M]]
)
addMembers("PathWaypoint", "Position:P Action:P Label:P")
addMembers(
	"Instance",
	[[new:M fromJSON:M Clone:M Destroy:M FindFirstChild:M FindFirstChildOfClass:M GetChildren:M GetDescendants:M
	GetFullName:M GetAttribute:M GetAttributes:M SetAttribute:M IsA:M IsAncestorOf:M IsDescendantOf:M ClassName:P
	Name:P Parent:P]]
)
addMembers("Classes", "define:F undefine:F get:F list:F fire:F")
addMembers("Enum", "GetEnumItems:M")
addMembers(
	"math",
	[[abs:F acos:F asin:F atan:F atan2:F ceil:F clamp:F cos:F cosh:F deg:F exp:F floor:F fmod:F frexp:F ldexp:F
	lerp:F log:F log10:F max:F min:F modf:F noise:F pow:F rad:F random:F randomseed:F round:F sign:F sin:F sinh:F
	sqrt:F tan:F tanh:F huge:V pi:V]]
)
addMembers(
	"string",
	[[byte:F char:F find:F format:F gmatch:F gsub:F len:F lower:F match:F pack:F packsize:F rep:F reverse:F
	split:F sub:F unpack:F upper:F]]
)
addMembers(
	"table",
	[[clear:F clone:F concat:F create:F find:F foreach:F foreachi:F freeze:F getn:F insert:F isarray:F isfrozen:F
	join:F maxn:F move:F pack:F remove:F sort:F unfreeze:F unpack:F]]
)
addMembers("task", "cancel:F defer:F delay:F desynchronize:F spawn:F synchronize:F wait:F")
addMembers("os", "clock:F date:F difftime:F time:F")
addMembers("coroutine", "close:F create:F isyieldable:F resume:F running:F status:F wrap:F yield:F")
addMembers("utf8", "char:F codepoint:F codes:F graphemes:F len:F nfcnormalize:F nfdnormalize:F offset:F")
addMembers(
	"bit32",
	[[arshift:F band:F bnot:F bor:F btest:F bxor:F byteswap:F countlz:F countrz:F extract:F lrotate:F lshift:F
	replace:F rrotate:F rshift:F]]
)
addMembers("debug", "info:F profilebegin:F profileend:F traceback:F")
addMembers("vector", "angle:F create:F cross:F dot:F magnitude:F normalize:F")
addMembers(
	"buffer",
	[[copy:F create:F fill:F fromstring:F len:F readf32:F readf64:F readi16:F readi32:F readi8:F readstring:F
	readu16:F readu32:F readu8:F tostring:F writef32:F writef64:F writei16:F writei32:F writei8:F writestring:F
	writeu16:F writeu32:F writeu8:F]]
)

local SNIPPETS = {
	{ name = "fori", detail = "numeric for", body = "for ${1:i} = ${2:1}, ${3:count} do\n\t$0\nend" },
	{
		name = "foreach",
		detail = "ipairs loop",
		body = "for ${1:index}, ${2:value} in ipairs(${3:list}) do\n\t$0\nend",
	},
	{ name = "forpairs", detail = "pairs loop", body = "for ${1:key}, ${2:value} in pairs(${3:map}) do\n\t$0\nend" },
	{ name = "lfunc", detail = "local function", body = "local function ${1:name}(${2})\n\t$0\nend" },
	{ name = "ifelse", detail = "if / else", body = "if ${1:condition} then\n\t${2}\nelse\n\t$0\nend" },
	{ name = "whiledo", detail = "while loop", body = "while ${1:condition} do\n\t$0\nend" },
	{ name = "pcallf", detail = "protected call", body = "local ${1:ok}, ${2:result} = pcall(function()\n\t$0\nend)" },
	{ name = "svc", detail = "GetService", body = 'game:GetService("${1:Players}")$0' },
	{ name = "tspawn", detail = "task.spawn", body = "task.spawn(function()\n\t$0\nend)" },
	{ name = "conn", detail = ":Connect", body = ":Connect(function(${1})\n\t$0\nend)" },
	{ name = "module", detail = "module skeleton", body = "local Module = {}\n\n$0\n\nreturn Module" },
}

local SNIPPET_CANDIDATES = {}

for _, snippet in ipairs(SNIPPETS) do
	table.insert(SNIPPET_CANDIDATES, {
		name = snippet.name,
		kind = "Snippet",
		detail = snippet.detail,
		snippet = snippet.body,
	})
end

local OPEN_BRACKETS = { ["("] = ")", ["["] = "]", ["{"] = "}" }
local CLOSE_BRACKETS = { [")"] = "(", ["]"] = "[", ["}"] = "{" }

local function parseMember(entry)
	return entry
end

local function collectBuiltinMembers(path)
	return BUILTIN_MEMBERS[path] or BUILTIN_MEMBERS_LOWER[string.lower(path)]
end

local function approach(current, target, delta)
	local weight = 1 - math.exp(-POPUP_LERP_SPEED * delta)

	return current + (target - current) * weight
end

local function lineBounds(text, position)
	position = math.clamp(position, 1, #text + 1)

	local limit = position - 1
	local lineStart = 1

	if limit >= 1 then
		local window = 512
		while true do
			local from = math.max(1, limit - window + 1)
			local segment = string.sub(text, from, limit)
			local last = nil
			local init = 1
			while true do
				local hit = string.find(segment, "\n", init, true)
				if hit == nil then
					break
				end
				last = hit
				init = hit + 1
			end
			if last ~= nil then
				lineStart = from + last
				break
			end
			if from == 1 then
				break
			end
			window *= 4
		end
	end

	local newline = string.find(text, "\n", position, true)

	return lineStart, newline or (#text + 1)
end

local function lineColumn(text, cursor)
	local line = 1
	local lineStart = 1
	local position = 1

	while true do
		local newline = string.find(text, "\n", position, true)

		if newline == nil or newline >= cursor then
			break
		end

		line += 1
		lineStart = newline + 1
		position = newline + 1
	end

	return line, cursor - lineStart + 1
end

local function countLines(text)
	local _, newlines = string.gsub(text, "\n", "")

	return newlines + 1
end

local function positionOfLine(text, line)
	local position = 1
	local current = 1

	while current < line do
		local newline = string.find(text, "\n", position, true)

		if newline == nil then
			break
		end

		position = newline + 1
		current += 1
	end

	return position, current
end

local function scanTableFolds(text)
	local entries = {}
	local stack = {}
	local length = #text
	local index = 1
	local line = 1

	local function countNewlines(from, to)
		if to < from then
			return 0
		end
		local _, count = string.gsub(string.sub(text, from, to), "\n", "")
		return count
	end

	local specialPattern = "[{}\"'%[%-%\n]"

	while index <= length do
		local hit = string.find(text, specialPattern, index)
		if hit == nil then
			break
		end
		if hit > index then
			line += countNewlines(index, hit - 1)
			index = hit
		end

		local character = string.sub(text, index, index)
		local nextCharacter = string.sub(text, index + 1, index + 1)

		if character == '"' or character == "'" then
			local quote = character
			index += 1
			while index <= length do
				local quoteAt = string.find(text, quote, index, true)
				local escapeAt = string.find(text, "\\", index, true)
				local newlineAt = string.find(text, "\n", index, true)
				local first, kind = nil, nil
				if quoteAt ~= nil then
					first, kind = quoteAt, "quote"
				end
				if escapeAt ~= nil and (first == nil or escapeAt < first) then
					first, kind = escapeAt, "escape"
				end
				if newlineAt ~= nil and (first == nil or newlineAt < first) then
					first, kind = newlineAt, "newline"
				end
				if first == nil then
					index = length + 1
					break
				end
				if kind == "newline" then
					line += 1
					index = first + 1
				elseif kind == "escape" then
					index = first + 1
					if string.sub(text, index, index) == "\n" then
						line += 1
					end
					index += 1
				else
					index = first + 1
					break
				end
			end
		elseif character == "-" and nextCharacter == "-" then
			local level = string.match(string.sub(text, index + 2, index + 8), "^(=*)%[")
			if level ~= nil then
				local close = "]" .. level .. "]"
				local closeAt = string.find(text, close, index + 3 + #level, true)
				local stopAt = closeAt ~= nil and (closeAt + #close - 1) or length
				line += countNewlines(index, stopAt)
				index = stopAt + 1
			else
				local newlineAt = string.find(text, "\n", index, true)
				if newlineAt == nil then
					break
				end
				index = newlineAt
			end
		elseif character == "[" and (nextCharacter == "[" or nextCharacter == "=") then
			local level = string.match(string.sub(text, index + 1, index + 8), "^(=*)%[")
			if level ~= nil then
				local close = "]" .. level .. "]"
				local closeAt = string.find(text, close, index + 2 + #level, true)
				local stopAt = closeAt ~= nil and (closeAt + #close - 1) or length
				line += countNewlines(index, stopAt)
				index = stopAt + 1
			else
				index += 1
			end
		elseif character == "{" then
			table.insert(stack, { pos = index, line = line })
			index += 1
		elseif character == "}" then
			local open = table.remove(stack)
			if open ~= nil and open.line < line then
				table.insert(entries, { startPos = open.pos, endPos = index, startLine = open.line, endLine = line })
			end
			index += 1
		else
			if character == "\n" then
				line += 1
			end
			index += 1
		end
	end

	table.sort(entries, function(a, b)
		return a.startPos < b.startPos
	end)

	return entries
end

local function insideCommentOrString(text, cursor, lineComment)
	local lineStart = lineBounds(text, cursor)
	local beforeEnd = cursor - 1

	if beforeEnd < lineStart then
		return false
	end

	local comment = lineComment or "--"
	local index = lineStart
	local quote = nil

	while index <= beforeEnd do
		if quote ~= nil then
			local quoteAt = string.find(text, quote, index, true)
			local escapeAt = string.find(text, "\\", index, true)
			local nextPos, isEscape = nil, false
			if quoteAt ~= nil and quoteAt <= beforeEnd then
				nextPos = quoteAt
			end
			if escapeAt ~= nil and escapeAt <= beforeEnd and (nextPos == nil or escapeAt < nextPos) then
				nextPos, isEscape = escapeAt, true
			end
			if nextPos == nil then
				return true
			end
			if isEscape then
				index = nextPos + 2
			else
				quote = nil
				index = nextPos + 1
			end
		else
			local nextPos, nextQuote = nil, nil
			for _, candidate in ipairs({ '"', "'", "\96" }) do
				local found = string.find(text, candidate, index, true)
				if found ~= nil and found <= beforeEnd and (nextPos == nil or found < nextPos) then
					nextPos, nextQuote = found, candidate
				end
			end
			if comment ~= "" then
				local commentAt = string.find(text, comment, index, true)
				if
					commentAt ~= nil
					and commentAt + #comment - 1 <= beforeEnd
					and (nextPos == nil or commentAt < nextPos)
				then
					return true
				end
			end
			if nextPos == nil then
				return false
			end
			quote = nextQuote
			index = nextPos + 1
		end
	end

	return quote ~= nil
end

local function bracketPairs(text, maskLiterals)
	local chunks = maskLiterals and {} or nil
	local copyFrom = 1
	local map = {}
	local stack = {}
	local index = 1
	local length = #text

	local specialPattern = "[%-%\"'\96%[%]%(%){}]"

	local function maskSpan(spanStart, spanEnd)
		if chunks == nil then
			return
		end
		table.insert(chunks, string.sub(text, copyFrom, spanStart - 1))
		table.insert(chunks, (string.gsub(string.sub(text, spanStart, spanEnd), "[^\n]", " ")))
		copyFrom = spanEnd + 1
	end

	while index <= length do
		local hit = string.find(text, specialPattern, index)
		if hit == nil then
			break
		end
		index = hit

		local character = string.sub(text, index, index)
		local spanStart = index

		if character == "-" and string.sub(text, index + 1, index + 1) == "-" then
			local level = string.match(text, "^%-%-%[(=*)%[", index)

			if level ~= nil then
				local _, finish = string.find(text, "]" .. level .. "]", index, true)

				index = (finish or length) + 1
			else
				local newline = string.find(text, "\n", index, true)

				index = (newline or length) + 1
			end
			maskSpan(spanStart, index - 1)
		elseif character == '"' or character == "'" or character == "\96" then
			local quote = character
			index += 1

			while index <= length do
				local quoteAt = string.find(text, quote, index, true)
				local escapeAt = string.find(text, "\\", index, true)
				local newlineAt = string.find(text, "\n", index, true)
				local first, kind = nil, nil
				if quoteAt ~= nil then
					first, kind = quoteAt, "quote"
				end
				if escapeAt ~= nil and (first == nil or escapeAt < first) then
					first, kind = escapeAt, "escape"
				end
				if newlineAt ~= nil and (first == nil or newlineAt < first) then
					first, kind = newlineAt, "newline"
				end
				if first == nil then
					index = length + 1
					break
				end
				if kind == "escape" then
					index = first + 2
				else
					index = first + 1
					break
				end
			end

			maskSpan(spanStart, index - 1)
		elseif character == "[" and string.match(text, "^%[=*%[", index) ~= nil then
			local level = string.match(text, "^%[(=*)%[", index)
			local _, finish = string.find(text, "]" .. level .. "]", index, true)

			index = (finish or length) + 1
			maskSpan(spanStart, index - 1)
		elseif OPEN_BRACKETS[character] ~= nil then
			table.insert(stack, { index = index, character = character })

			index += 1
		elseif CLOSE_BRACKETS[character] ~= nil then
			local top = stack[#stack]

			if top ~= nil and top.character == CLOSE_BRACKETS[character] then
				stack[#stack] = nil
				map[top.index] = index
				map[index] = top.index
			end

			index += 1
		else
			index += 1
		end
	end

	if chunks ~= nil then
		table.insert(chunks, string.sub(text, copyFrom))
	end
	return map, chunks and table.concat(chunks) or nil
end
local QUOTES = { ['"'] = true, ["'"] = true, ["`"] = true }

local function blockBalance(text)
	text = (string.gsub(text, "%-%-[^\n]*", ""))
	text = (string.gsub(text, '"[^"\n]*"', ""))
	text = (string.gsub(text, "'[^'\n]*'", ""))

	local balance = 0

	for word in string.gmatch(text, "[%a_][%w_]*") do
		if word == "function" or word == "if" or word == "do" or word == "repeat" then
			balance += 1
		elseif word == "end" or word == "until" then
			balance -= 1
		end
	end

	return balance
end

local function identifierAt(text, cursor)
	local start = cursor
	local finish = cursor

	while start > 1 and string.match(string.sub(text, start - 1, start - 1), "[%w_]") ~= nil do
		start -= 1
	end

	while finish <= #text and string.match(string.sub(text, finish, finish), "[%w_]") ~= nil do
		finish += 1
	end

	if finish == start then
		return nil
	end

	return start, finish
end

local function isWordStart(name, position)
	if position == 1 then
		return true
	end
	local previous = string.sub(name, position - 1, position - 1)
	local current = string.sub(name, position, position)
	if previous == "_" or previous == "." or previous == ":" or previous == "-" or previous == " " then
		return true
	end
	return (string.match(previous, "%l") ~= nil and string.match(current, "%u") ~= nil)
		or (string.match(previous, "%a") ~= nil and string.match(current, "%d") ~= nil)
end

-- Monaco-style fuzzy match. Every typed character must appear in order and
-- the first must land on a word start; contiguous runs, word starts (camelCase,
-- snake_case) and matching case score higher. Returns a sort key (lower is
-- better) and the matched character positions, or nil when it doesn't match.
local function scoreMatch(name, prefix)
	local m, n = #prefix, #name
	if m == 0 then
		return 1, {}
	end
	if m > n then
		return nil
	end
	local lowered = string.lower(name)
	local loweredPrefix = string.lower(prefix)

	local scan = 1
	for index = 1, m do
		scan = string.find(lowered, string.sub(loweredPrefix, index, index), scan, true)
		if scan == nil then
			return nil
		end
		scan += 1
	end

	local previous = {}
	local back = {}
	for i = 1, m do
		local row, rowBack = {}, {}
		local wanted = string.byte(loweredPrefix, i)
		local wantedRaw = string.byte(prefix, i)
		local runBest, runIndex = nil, nil
		for j = i, n - (m - i) do
			if i > 1 and j >= 3 then
				local candidate = previous[j - 2]
				if candidate ~= nil and (runBest == nil or candidate > runBest) then
					runBest, runIndex = candidate, j - 2
				end
			end
			if string.byte(lowered, j) == wanted then
				local start = isWordStart(name, j)
				local bonus = 1 + (string.byte(name, j) == wantedRaw and 1 or 0) + (start and 6 or 0)
				if i == 1 then
					if start then
						row[j] = bonus + (j == 1 and 8 or 0)
					end
				else
					local best, from = nil, nil
					local adjacent = previous[j - 1]
					if adjacent ~= nil then
						best, from = adjacent + bonus + 5, j - 1
					end
					if runBest ~= nil then
						local gapped = runBest + bonus - (start and 0 or 3)
						if best == nil or gapped > best then
							best, from = gapped, runIndex
						end
					end
					if best ~= nil then
						row[j], rowBack[j] = best, from
					end
				end
			end
		end
		previous, back[i] = row, rowBack
	end

	local bestScore, bestEnd = nil, nil
	for j, value in pairs(previous) do
		if bestScore == nil or value > bestScore or (value == bestScore and j < bestEnd) then
			bestScore, bestEnd = value, j
		end
	end
	if bestScore == nil then
		return nil
	end

	local positions = table.create(m)
	local cursor = bestEnd
	for i = m, 1, -1 do
		positions[i] = cursor
		cursor = back[i][cursor]
	end

	if lowered == loweredPrefix then
		bestScore += 100
	elseif positions[1] == 1 and bestEnd == m then
		bestScore += 20
	end

	return -bestScore, positions
end

local RICH_ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" }

local function escapeRich(text)
	return (string.gsub(text, "[&<>]", RICH_ESCAPES))
end

local function colorHex(color)
	return string.format(
		"#%02X%02X%02X",
		math.floor(color.R * 255 + 0.5),
		math.floor(color.G * 255 + 0.5),
		math.floor(color.B * 255 + 0.5)
	)
end

-- Rich text for a suggestion label with the matched characters highlighted
-- like Monaco's editorSuggestWidget.highlightForeground.
local function highlightMatches(name, matches, highlight)
	if matches == nil or #matches == 0 then
		return escapeRich(name)
	end
	local marked = {}
	for _, position in ipairs(matches) do
		marked[position] = true
	end
	local parts = {}
	local index = 1
	while index <= #name do
		local on = marked[index] == true
		local finish = index
		while finish < #name and (marked[finish + 1] == true) == on do
			finish += 1
		end
		local chunk = escapeRich(string.sub(name, index, finish))
		if on then
			chunk = '<font color="' .. highlight .. '"><b>' .. chunk .. "</b></font>"
		end
		table.insert(parts, chunk)
		index = finish + 1
	end
	return table.concat(parts)
end

-- Parses a TextMate/Monaco snippet body ($1, ${1:default}, $0, \$) into plain
-- text and its tab stops (byte offsets), ordered 1, 2, ... with $0 last.
local function parseSnippet(body)
	local out, stops, seen = {}, {}, {}
	local length = 0
	local index = 1
	while index <= #body do
		local character = string.sub(body, index, index)
		local stopIndex, default, consumed = nil, nil, nil
		if character == "\\" and string.sub(body, index + 1, index + 1) == "$" then
			character, consumed = "$", 2
		elseif character == "$" then
			local digits = string.match(body, "^%$(%d+)", index)
			if digits then
				stopIndex, default, consumed = tonumber(digits), "", 1 + #digits
			else
				local number, text = string.match(body, "^%${(%d+):([^}]*)}", index)
				if number then
					stopIndex, default, consumed = tonumber(number), text, 4 + #number + #text
				else
					number = string.match(body, "^%${(%d+)}", index)
					if number then
						stopIndex, default, consumed = tonumber(number), "", 3 + #number
					end
				end
			end
		end
		if stopIndex ~= nil then
			if not seen[stopIndex] then
				seen[stopIndex] = true
				table.insert(stops, { index = stopIndex, offset = length, length = #default })
			end
			table.insert(out, default)
			length += #default
			index += consumed
		else
			table.insert(out, character)
			length += #character
			index += consumed or 1
		end
	end
	table.sort(stops, function(a, b)
		if (a.index == 0) ~= (b.index == 0) then
			return b.index == 0
		end
		return a.index < b.index
	end)
	return table.concat(out), stops
end

local MAGIC_CHARACTERS = {
	["^"] = true,
	["$"] = true,
	["("] = true,
	[")"] = true,
	["%"] = true,
	["."] = true,
	["["] = true,
	["]"] = true,
	["*"] = true,
	["+"] = true,
	["-"] = true,
	["?"] = true,
}

local function escapePattern(text)
	local buffer = {}

	for index = 1, #text do
		local character = string.sub(text, index, index)

		if MAGIC_CHARACTERS[character] then
			table.insert(buffer, "%")
		end

		table.insert(buffer, character)
	end

	return table.concat(buffer)
end

local function isModifierDown(code)
	local service = game:GetService("UserInputService")

	return service ~= nil and service:IsKeyDown(code) == true
end

local function modifierHeld()
	return isModifierDown(Enum.KeyCode.LeftControl)
		or isModifierDown(Enum.KeyCode.RightControl)
		or isModifierDown(Enum.KeyCode.LeftSuper)
		or isModifierDown(Enum.KeyCode.RightSuper)
end

local function shiftHeld()
	return isModifierDown(Enum.KeyCode.LeftShift) or isModifierDown(Enum.KeyCode.RightShift)
end

local function altHeld()
	return isModifierDown(Enum.KeyCode.LeftAlt) or isModifierDown(Enum.KeyCode.RightAlt)
end

local function selectAllText(input)
	if not pcall(function()
		input:SelectAll()
	end) then
		pcall(function()
			input.SelectAll()
		end)
	end
end

local function transparentFrame(parent, name)
	return UI.create("Frame", {
		Name = name,
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
	}, parent)
end

local serviceCache = nil
local serviceSetCache = nil
local serviceCacheTime = 0

local function refreshServiceCache()
	local now = os.clock()

	if serviceCache ~= nil and now - serviceCacheTime < 2 then
		return
	end

	local names = {}
	local set = {}

	for _, child in ipairs(game:GetChildren()) do
		table.insert(names, child.Name)
		set[child.Name] = true
	end

	if not set.HTMLRenderer then
		table.insert(names, "HTMLRenderer")
		set.HTMLRenderer = true
	end

	table.sort(names)

	serviceCache = names
	serviceSetCache = set
	serviceCacheTime = now
end

local function serviceNames()
	refreshServiceCache()

	return serviceCache
end

local function serviceCandidates()
	local candidates = {}

	for _, name in ipairs(serviceNames()) do
		table.insert(candidates, { name = name, kind = "Service", detail = "Service" })
	end

	return candidates
end

local enumTypeCache = nil
local enumItemCache = {}

local function enumTypeCandidates()
	if enumTypeCache == nil then
		enumTypeCache = {}

		local ok = pcall(function()
			for name, enumType in pairs(Enum) do
				if type(name) == "string" and enumType ~= nil then
					local count = 0

					pcall(function()
						count = #enumType:GetEnumItems()
					end)

					table.insert(enumTypeCache, {
						name = name,
						kind = "Type",
						detail = count > 0 and (count .. " items") or "Enum",
					})
				end
			end
		end)

		if not ok then
			enumTypeCache = {}
		end

		table.sort(enumTypeCache, function(a, b)
			return a.name < b.name
		end)
	end

	return enumTypeCache
end

local function enumItemCandidates(enumName)
	if enumItemCache[enumName] ~= nil then
		return enumItemCache[enumName]
	end

	local members = {}

	pcall(function()
		local enumType = Enum[enumName]

		if enumType == nil then
			return
		end

		for _, item in ipairs(enumType:GetEnumItems()) do
			local name = item.Name

			if type(name) == "string" then
				table.insert(members, { name = name, kind = "Value", detail = tostring(item.Value) })
			end
		end
	end)

	enumItemCache[enumName] = members

	return members
end

local function collectEnumMembers(receiver)
	if #receiver < 1 or #receiver > 2 then
		return nil
	end

	if string.lower(receiver[1]) ~= "enum" then
		return nil
	end

	if #receiver == 1 then
		return enumTypeCandidates()
	end

	local members = enumItemCandidates(receiver[2])

	if #members > 0 then
		return members
	end

	return enumTypeCandidates()
end

local function collectDocumentWords(source)
	local words = {}
	local seen = {}

	for word in string.gmatch(source, "[%a_][%w_]*") do
		if not seen[word] then
			seen[word] = true

			table.insert(words, { name = word, kind = "Local" })

			if #words >= 5000 then
				break
			end
		end
	end

	return words
end

--------------------------------------------------------------------------------
-- Intellisense engine
--
-- Expressions are parsed into "chains" (game:GetService("Players").LocalPlayer.),
-- evaluated against the live environment (game / workspace / shared / _G / script,
-- local aliases, a few side-effect-free calls) and the resulting value is turned
-- into completion candidates. Instances use ReflectionService; plain tables are
-- enumerated at runtime; datatypes fall back to the static member tables.
--------------------------------------------------------------------------------

local IDENTIFIER = "^[%a_][%w_]*$"

-- Static "this is a datatype" constructors, so `local v = Vector3.new()` types `v`.
local DATATYPES = {}

for name in
	string.gmatch(
		[[Vector2 Vector3 Vector2int16 Vector3int16 Color3 CFrame Quaternion UDim UDim2 Ray Rect Region3
		Region3int16 NumberRange NumberSequence ColorSequence TweenInfo BrickColor Random DateTime
		PhysicalProperties Axes]],
		"[%w_]+"
	)
do
	DATATYPES[name] = true
end

-- Methods whose result we may evaluate (read-only lookups) -> the real method to call.
local SAFE_CALLS = {
	GetService = "GetService",
	FindFirstChild = "FindFirstChild",
	WaitForChild = "FindFirstChild", -- never yield while typing
	FindFirstChildOfClass = "FindFirstChildOfClass",
	FindFirstChildWhichIsA = "FindFirstChildWhichIsA",
	FindFirstAncestor = "FindFirstAncestor",
	FindFirstAncestorOfClass = "FindFirstAncestorOfClass",
	FindFirstAncestorWhichIsA = "FindFirstAncestorWhichIsA",
}

-- What a string literal argument (first argument) of a given method should complete to.
local STRING_ARGUMENTS = {
	GetService = "service",
	IsA = "class",
	FindFirstChildOfClass = "class",
	FindFirstChildWhichIsA = "class",
	FindFirstAncestorOfClass = "class",
	FindFirstAncestorWhichIsA = "class",
	FindFirstChild = "child",
	WaitForChild = "child",
	GetPropertyChangedSignal = "property",
	GetAttribute = "attribute",
	SetAttribute = "attribute",
	GetAttributeChangedSignal = "attribute",
	new = "class", -- only valid as Instance.new
}

-- Virtual values: "something of this class/type" without touching a real object.
local VirtualMeta = {}

local function virtualOf(typeName)
	return setmetatable({ typeName = typeName }, VirtualMeta)
end

local function isVirtual(value)
	return type(value) == "table" and getmetatable(value) == VirtualMeta
end

local function filterMethods(list)
	local out = {}

	for _, entry in ipairs(list) do
		if entry.kind == "Method" or entry.kind == "Function" then
			table.insert(out, entry)
		end
	end

	return out
end

-- Chain parsing ---------------------------------------------------------------

-- Walks backwards from the cursor over `ident . : ( ... )` and returns where the chain starts.
local function chainStart(text, cursor)
	local index = cursor - 1
	local minIndex = math.max(1, cursor - 8192)

	while index >= minIndex do
		local byte = string.byte(text, index)

		if byte == nil then
			break
		end

		if
			(byte >= 65 and byte <= 90)
			or (byte >= 97 and byte <= 122)
			or (byte >= 48 and byte <= 57)
			or byte == 95
			or byte == 46
			or byte == 58
		then
			index -= 1
		elseif byte == 41 then
			local depth = 0
			local scan = index

			while scan >= minIndex do
				local inner = string.byte(text, scan)

				if inner == 41 then
					depth += 1
				elseif inner == 40 then
					depth -= 1

					if depth == 0 then
						break
					end
				end

				scan -= 1
			end

			if scan < minIndex then
				break
			end

			index = scan - 1
		else
			break
		end
	end

	return index + 1
end

-- "a.b:c(\"x\").d" -> { {name="a", sepAfter="."}, {name="b", sepAfter=":"}, {name="c", args="\"x\"", sepAfter="."}, {name="d"} }
-- Returns segments, trailingSeparator, endsWithSeparator (nil segments on a parse failure).
local function parseChain(raw)
	local segments = {}
	local position = 1
	local length = #raw

	while position <= length do
		local name = string.match(raw, "^[%a_][%w_]*", position)

		if name == nil then
			return nil
		end

		position += #name

		local segment = { name = name }

		if string.sub(raw, position, position) == "(" then
			local depth = 0
			local scan = position

			while scan <= length do
				local character = string.sub(raw, scan, scan)

				if character == "(" then
					depth += 1
				elseif character == ")" then
					depth -= 1

					if depth == 0 then
						break
					end
				end

				scan += 1
			end

			if scan > length then
				return nil
			end

			segment.args = string.sub(raw, position + 1, scan - 1)
			position = scan + 1
		end

		table.insert(segments, segment)

		local separator = string.sub(raw, position, position)

		if separator == "" then
			break
		end

		if separator ~= "." and separator ~= ":" then
			return nil
		end

		segment.sepAfter = separator
		position += 1

		if position > length then
			return segments, separator, true
		end
	end

	return segments, nil, false
end

local function callContextAt(text, cursor)
	local limit = math.max(cursor - 1, 0)

	local depth = 0
	local open = nil

	for index = limit, math.max(1, limit - 8191), -1 do
		local byte = string.byte(text, index)

		if byte == 41 or byte == 93 or byte == 125 then
			depth += 1
		elseif byte == 91 or byte == 123 then
			if depth == 0 then
				return nil
			end

			depth -= 1
		elseif byte == 40 then
			if depth == 0 then
				open = index

				break
			end

			depth -= 1
		end
	end

	if open == nil then
		return nil
	end

	local callee = string.sub(text, chainStart(text, open), open - 1)

	if callee == "" then
		return nil
	end

	local index = 0
	local nested = 0

	for position = open + 1, limit do
		local byte = string.byte(text, position)

		if byte == 40 or byte == 91 or byte == 123 then
			nested += 1
		elseif byte == 41 or byte == 93 or byte == 125 then
			nested -= 1
		elseif byte == 44 and nested == 0 then
			index += 1
		end
	end

	return callee, index, open
end

-- Reflection ------------------------------------------------------------------

local function describeType(value)
	if value == nil then
		return nil
	end

	if type(value) == "string" then
		return value
	end

	if type(value) == "table" then
		local name = value.Name or value.TypeName or value.Type

		if type(name) == "string" then
			return name
		end

		if type(name) == "table" then
			return describeType(name)
		end
	end

	local ok, text = pcall(tostring, value)

	return ok and text or nil
end

local function describeParams(list)
	if type(list) ~= "table" then
		return nil
	end

	local params = {}

	for _, parameter in ipairs(list) do
		if type(parameter) == "string" then
			table.insert(params, parameter)
		elseif type(parameter) == "table" then
			local name = parameter.Name or "arg"
			local typeName = describeType(parameter.Type)

			table.insert(params, typeName and (name .. ": " .. typeName) or name)
		end
	end

	return params
end

local function describeReturns(value)
	if value == nil then
		return nil
	end

	if type(value) == "table" and #value > 0 then
		local names = {}

		for _, entry in ipairs(value) do
			table.insert(names, describeType(entry) or "?")
		end

		return table.concat(names, ", ")
	end

	return describeType(value)
end

local function hasTag(member, wanted)
	local tags = member.Tags

	if type(tags) ~= "table" then
		return false
	end

	for key, value in next, tags do
		if value == wanted or (key == wanted and value == true) then
			return true
		end
	end

	return false
end

local reflectionServiceCache = nil

local function reflectionService()
	if reflectionServiceCache == nil then
		local ok, service = pcall(function()
			return game:GetService("ReflectionService")
		end)

		reflectionServiceCache = ok and service or false
	end

	return reflectionServiceCache or nil
end

-- Calls ReflectionService:<method>(className[, options]) trying a list of method names.
local function callReflection(service, methodNames, className)
	for _, methodName in ipairs(methodNames) do
		for _, options in ipairs({ REFLECTION_INHERIT_OPTIONS, false }) do
			local ok, result = pcall(function()
				if options then
					return service[methodName](service, className, options)
				end

				return service[methodName](service, className)
			end)

			if ok and type(result) == "table" then
				return result
			end
		end
	end

	return nil
end

local classListCache = nil
local classListSource = nil
local classListBuiltAt = 0
local classParents = {}
local classMemberCache = {}
local customClassSource = nil
local customClassCache = {}
local apiCache

local function skipTrivia(source, position, limit)
	limit = limit or #source
	while position <= limit do
		local character = string.sub(source, position, position)
		if string.match(character, "%s") ~= nil then
			position += 1
		elseif string.sub(source, position, position + 1) == "--" then
			local level = string.match(string.sub(source, position), "^%-%-%[(=*)%[")
			if level ~= nil then
				local _, finish = string.find(source, "]" .. level .. "]", position, true)
				position = (finish or limit) + 1
			else
				local newline = string.find(source, "\n", position, true)
				position = (newline or limit) + 1
			end
		else
			break
		end
	end
	return position
end

local function readStringAt(source, position)
	local quote = string.sub(source, position, position)
	if quote ~= '"' and quote ~= "'" then
		return nil
	end
	local cursor = position + 1
	while cursor <= #source do
		local character = string.sub(source, cursor, cursor)
		if character == "\\" then
			cursor += 2
		elseif character == quote then
			return string.sub(source, position + 1, cursor - 1), cursor + 1
		else
			cursor += 1
		end
	end
	return nil
end

local function functionEnd(code, brackets, start, limit)
	local depth = 0
	local pendingLoopDo = 0
	local position = start
	while position <= limit do
		local character = string.sub(code, position, position)
		if OPEN_BRACKETS[character] ~= nil and brackets[position] ~= nil then
			position = brackets[position] + 1
		else
			local word = string.match(string.sub(code, position), "^([%a_][%w_]*)")
			if word ~= nil then
				if word == "function" or word == "if" then
					depth += 1
				elseif word == "for" or word == "while" then
					depth += 1
					pendingLoopDo += 1
				elseif word == "do" then
					if pendingLoopDo > 0 then
						pendingLoopDo -= 1
					else
						depth += 1
					end
				elseif word == "end" then
					depth -= 1
					if depth <= 0 then
						return position
					end
				end
				position += #word
			else
				position += 1
			end
		end
	end
	return limit
end

local function skipExpression(source, code, brackets, position, limit)
	position = skipTrivia(source, position, limit)
	local first = string.sub(source, position, position)
	if first == '"' or first == "'" then
		local _, finish = readStringAt(source, position)
		return finish or (limit + 1)
	end
	if OPEN_BRACKETS[first] ~= nil and brackets[position] ~= nil then
		return brackets[position] + 1
	end
	if string.sub(code, position, position + 7) == "function" then
		return functionEnd(code, brackets, position, limit) + 1
	end

	while position <= limit do
		local character = string.sub(source, position, position)
		if character == '"' or character == "'" then
			local _, finish = readStringAt(source, position)
			position = finish or (limit + 1)
		elseif string.sub(source, position, position + 1) == "--" then
			position = skipTrivia(source, position, limit)
		elseif OPEN_BRACKETS[character] ~= nil and brackets[position] ~= nil then
			position = brackets[position] + 1
		elseif character == "," or character == ";" then
			break
		else
			position += 1
		end
	end
	return position
end

local function tableFieldRange(source, code, brackets, tableStart, wanted)
	if tableStart == nil or string.sub(source, tableStart, tableStart) ~= "{" then
		return nil
	end
	local limit = brackets[tableStart] or #source
	local position = tableStart + 1
	while position <= limit do
		position = skipTrivia(source, position, limit)
		local character = string.sub(source, position, position)
		if character == "," or character == ";" then
			position += 1
		else
			local name, afterName = string.match(string.sub(code, position), "^([%a_][%w_]*)()")
			if name ~= nil then
				afterName += position - 1
			end
			if name ~= nil then
				local equals = skipTrivia(source, afterName, limit)
				if string.sub(source, equals, equals) == "=" then
					local valueStart = skipTrivia(source, equals + 1, limit)
					local valueEnd = skipExpression(source, code, brackets, valueStart, limit)
					if name == wanted then
						return valueStart, valueEnd
					end
					position = math.max(valueEnd, valueStart + 1)
				else
					position = afterName + 1
				end
			else
				position = skipExpression(source, code, brackets, position, limit)
				if
					position <= limit
					and string.sub(source, position, position) ~= ","
					and string.sub(source, position, position) ~= ";"
				then
					position += 1
				end
			end
		end
	end
	return nil
end

local function tableEntries(source, code, brackets, tableStart)
	local entries = {}
	if tableStart == nil or string.sub(source, tableStart, tableStart) ~= "{" then
		return entries
	end
	local limit = brackets[tableStart] or #source
	local position = tableStart + 1
	while position <= limit do
		position = skipTrivia(source, position, limit)
		local character = string.sub(source, position, position)
		if character == "," or character == ";" then
			position += 1
		else
			local name, afterName = string.match(string.sub(code, position), "^([%a_][%w_]*)()")
			if name ~= nil then
				afterName += position - 1
			end
			if name ~= nil then
				local equals = skipTrivia(source, afterName, limit)
				if string.sub(source, equals, equals) == "=" then
					local valueStart = skipTrivia(source, equals + 1, limit)
					local valueEnd = skipExpression(source, code, brackets, valueStart, limit)
					table.insert(entries, { name = name, valueStart = valueStart, valueEnd = valueEnd })
					position = math.max(valueEnd, valueStart + 1)
				else
					position = afterName + 1
				end
			else
				position = skipExpression(source, code, brackets, position, limit)
				if
					position <= limit
					and string.sub(source, position, position) ~= ","
					and string.sub(source, position, position) ~= ";"
				then
					position += 1
				end
			end
		end
	end
	return entries
end

local function readStringField(source, code, brackets, tableStart, name)
	local valueStart = tableFieldRange(source, code, brackets, tableStart, name)
	if valueStart == nil then
		return nil
	end
	return readStringAt(source, valueStart)
end

local function functionParameters(source, code, brackets, valueStart)
	local functionStart = string.find(code, "function", valueStart, true)
	if functionStart == nil then
		return nil, nil
	end
	local open = string.find(code, "(", functionStart + 8, true)
	if open == nil or brackets[open] == nil then
		return {}, nil
	end
	local close = brackets[open]
	local raw = string.sub(source, open + 1, close - 1)
	local parameterBrackets, parameterCode = bracketPairs(raw, true)
	local params = {}
	local start = 1
	local position = 1
	while position <= #raw + 1 do
		local character = string.sub(parameterCode or raw, position, position)
		if OPEN_BRACKETS[character] ~= nil and parameterBrackets[position] ~= nil then
			position = parameterBrackets[position] + 1
		elseif character == "," or position == #raw + 1 then
			local parameter = string.match(string.sub(raw, start, position - 1), "^%s*(.-)%s*$")
			if parameter ~= "" and parameter ~= "self" then
				table.insert(params, parameter)
			end
			start = position + 1
			position += 1
		else
			position += 1
		end
	end
	local returns = string.match(string.sub(source, close + 1), "^%s*:%s*([%w_%.%?]+)")
	return params, returns
end

local function collectCustomClasses(source)
	source = type(source) == "string" and source or ""
	if customClassSource == source then
		return customClassCache
	end
	customClassSource = source
	customClassCache = {}
	if source == "" then
		return customClassCache
	end

	local brackets, code = bracketPairs(source, true)
	if code == nil then
		return customClassCache
	end
	local position = 1
	while position <= #code do
		local callStart = string.find(code, "Classes%s*%.%s*define%s*%(", position)
		if callStart == nil then
			break
		end
		local open = string.find(code, "(", callStart, true)
		if open == nil then
			break
		end
		local namePosition = skipTrivia(source, open + 1, #source)
		local name, nameEnd = readStringAt(source, namePosition)
		if name ~= nil and string.match(name, "^[A-Z][%w_]*$") ~= nil then
			local comma = string.find(code, ",", nameEnd, true)
			local specStart = comma and skipTrivia(source, comma + 1, #source) or nil
			local spec = {
				parent = "Folder",
				members = {},
			}
			if specStart ~= nil and string.sub(source, specStart, specStart) == "{" then
				local parent = readStringField(source, code, brackets, specStart, "Extends")
				if type(parent) == "string" and parent ~= "" then
					spec.parent = parent
				end

				local propertiesStart = tableFieldRange(source, code, brackets, specStart, "Properties")
				if propertiesStart ~= nil and string.sub(source, propertiesStart, propertiesStart) == "{" then
					for _, property in ipairs(tableEntries(source, code, brackets, propertiesStart)) do
						if string.match(property.name, "^[A-Z][%w_]*$") ~= nil then
							local typeName = readStringField(source, code, brackets, property.valueStart, "Type")
							local classFilter = readStringField(source, code, brackets, property.valueStart, "Class")
							if typeName == "Instance" and type(classFilter) == "string" and classFilter ~= "" then
								typeName = classFilter
							elseif type(typeName) == "string" and string.sub(typeName, 1, 5) == "Enum." then
								typeName = "EnumItem"
							end
							spec.members[property.name] = {
								name = property.name,
								kind = "Property",
								detail = type(typeName) == "string" and typeName or "any",
							}
						end
					end
				end

				local eventsStart = tableFieldRange(source, code, brackets, specStart, "Events")
				if eventsStart ~= nil and string.sub(source, eventsStart, eventsStart) == "{" then
					local eventsEnd = brackets[eventsStart] or #source
					local eventText = string.sub(source, eventsStart + 1, eventsEnd - 1)
					for eventName in string.gmatch(eventText, "[\\\"']([A-Z][%w_]*)[\\\"']") do
						spec.members[eventName] = { name = eventName, kind = "Event", detail = "RBXScriptSignal" }
					end
				end

				local methodsStart = tableFieldRange(source, code, brackets, specStart, "Methods")
				if methodsStart ~= nil and string.sub(source, methodsStart, methodsStart) == "{" then
					for _, method in ipairs(tableEntries(source, code, brackets, methodsStart)) do
						local params, returns = functionParameters(source, code, brackets, method.valueStart)
						if string.match(method.name, "^[A-Z][%w_]*$") ~= nil then
							params = params or {}
							spec.members[method.name] = {
								name = method.name,
								kind = "Method",
								params = params,
								returns = returns,
								detail = returns and ("-> " .. returns) or "Custom class method",
							}
						end
					end
				end
			end
			customClassCache[name] = spec
		end
		position = open + 1
	end
	return customClassCache
end
local function apiDefinitions()
	if apiCache then
		return apiCache
	end
	local data = { classes = {}, globals = {}, types = {} }
	apiCache = data
	local ok, definitions = pcall(function()
		return LuauService:GetApiDefinitions()
	end)
	if not ok or type(definitions) ~= "string" then
		return data
	end
	local current
	local global
	for line in definitions:gmatch("[^\n]+") do
		local name, parent = line:match("^declare extern type ([%w_]+) extends ([%w_]+) with")
		if not name then
			name = line:match("^declare extern type ([%w_]+) with")
		end
		if name then
			current = { parent = parent, members = {} }
			data.classes[name] = current
			data.types[name] = true
			if line:match("with end$") then
				current = nil
			end
			global = nil
		elseif line == "end" or line == "}" then
			current, global = nil, nil
		elseif current then
			local method, args, returns = line:match("^%s+function ([%w_]+)%((.*)%): (.+)$")
			if method then
				local params = {}
				args = args:gsub("^self,?%s*", "")
				local start, depth = 1, 0
				for i = 1, #args do
					local c = args:sub(i, i)
					if c == "(" or c == "{" or c == "[" or c == "<" then
						depth += 1
					end
					if c == ")" or c == "}" or c == "]" or c == ">" then
						depth -= 1
					end
					if c == "," and depth == 0 then
						table.insert(params, args:sub(start, i - 1):match("^%s*(.-)%s*$"))
						start = i + 1
					end
				end
				if start <= #args then
					table.insert(params, args:sub(start):match("^%s*(.-)%s*$"))
				end
				current.members[method] =
					{ name = method, kind = "Method", params = params, returns = returns, detail = "-> " .. returns }
			else
				local field, fieldType = line:match("^%s+([%w_]+): (.+)$")
				if field then
					current.members[field] = {
						name = field,
						kind = fieldType:find("ScriptSignal", 1, true) and "Event" or "Property",
						detail = fieldType,
					}
				end
			end
		else
			local alias = line:match("^export type ([%w_]+)") or line:match("^type ([%w_]+)")
			if alias then
				data.types[alias] = true
			end
			local static = line:match("^declare ([%w_]+): {%s*$")
			if static then
				global = {}
				data.globals[static] = global
			elseif global then
				local field, fieldType = line:match("^%s+([%w_]+): (.+),$")
				if field then
					local ret = fieldType:match("%-%>%s*([%w_]+)%s*$")
					global[field] =
						{ name = field, kind = ret and "Function" or "Property", detail = fieldType, returns = ret }
				end
			end
		end
	end
	return data
end

local function typeNameOf(annotation)
	if type(annotation) ~= "string" then
		return nil
	end
	local name = annotation:match("^%s*([%w_]+)%??%s*$")
	if not name or name == "any" or name == "unknown" or name == "nil" then
		return nil
	end
	return name
end

local function allTypeCandidates()
	local out, seen = {}, {}
	local function add(name, detail)
		if not seen[name] then
			seen[name] = true
			table.insert(out, { name = name, kind = "Type", detail = detail })
		end
	end
	for _, name in ipairs({
		"any",
		"unknown",
		"never",
		"nil",
		"boolean",
		"number",
		"string",
		"thread",
		"buffer",
		"vector",
	}) do
		add(name, "Luau type")
	end
	for name in pairs(apiDefinitions().types) do
		if not name:match("_INTERNAL$") then
			add(name, "Kinemium API")
		end
	end
	for name in pairs(DATATYPES) do
		add(name, "Datatype")
	end
	return out, seen
end

local function loadClasses(source)
	source = type(source) == "string" and source or ""
	local now = os.clock()
	if classListCache ~= nil and classListSource == source and now - classListBuiltAt < 2 then
		return classListCache
	end

	classListSource = source
	classListBuiltAt = now
	classListCache = {}
	classParents = {}
	classMemberCache = {}
	local seen = {}

	local function add(name, parent, detail)
		if type(name) ~= "string" or string.match(name, IDENTIFIER) == nil then
			return
		end
		if not seen[name] then
			seen[name] = true
			table.insert(classListCache, { name = name, kind = "Type", detail = detail or "Class" })
		end
		if type(parent) == "string" and parent ~= "" and parent ~= name then
			classParents[name] = parent
		end
	end

	local service = reflectionService()
	if service ~= nil then
		local ok, classes = pcall(function()
			return service:GetClasses()
		end)
		if ok and type(classes) == "table" then
			for key, entry in next, classes do
				local name = nil
				local parent = nil

				if type(entry) == "string" then
					name = entry
				elseif type(entry) == "table" then
					name = entry.Name
					parent = describeType(entry.Superclass or entry.Parent or entry.Base)
				end

				if name == nil and type(key) == "string" then
					name = key
				end
				add(name, parent, "Class")
			end
		end
	end

	for name, definition in pairs(collectCustomClasses(source)) do
		add(name, definition.parent, "Custom class")
	end

	table.sort(classListCache, function(a, b)
		return a.name < b.name
	end)

	return classListCache
end

local MEMBER_LISTS = {
	{ kind = "Property", methods = { "GetPropertiesOfClass" } },
	{ kind = "Method", methods = { "GetFunctionsOfClass", "GetMethodsOfClass" } },
	{ kind = "Event", methods = { "GetEventsOfClass" } },
	{ kind = "Callback", methods = { "GetCallbacksOfClass" } },
}

local function buildMember(kind, member, key)
	local name = nil

	if type(member) == "table" then
		name = member.Name

		if name == nil and type(key) == "string" then
			name = key
		end
	elseif type(member) == "string" then
		name = member
	end

	if type(name) ~= "string" then
		return nil
	end

	local entry = { name = name, kind = kind }

	if type(member) ~= "table" then
		return entry
	end

	if hasTag(member, "Hidden") or hasTag(member, "NotBrowsable") then
		return nil
	end

	entry.deprecated = hasTag(member, "Deprecated")

	if kind == "Property" then
		entry.detail = describeType(member.Type or member.ValueType)
	elseif kind == "Method" or kind == "Callback" then
		entry.params = describeParams(member.Parameters or member.Params)
		entry.returns = describeReturns(member.ReturnType or member.ReturnTypes or member.Returns)
		entry.detail = entry.returns and ("-> " .. entry.returns) or nil
	elseif kind == "Event" then
		entry.params = describeParams(member.Parameters or member.Params)
	end

	return entry
end

local ENGINE_CLASS_MEMBERS = {
	HTMLRenderer = {
		IsSupported = { name = "IsSupported", kind = "Property", detail = "boolean" },
		Available = { name = "Available", kind = "Property", detail = "boolean" },
		CallCount = { name = "CallCount", kind = "Property", detail = "number" },
		CreateView = {
			name = "CreateView",
			kind = "Method",
			params = { "width: number", "height: number" },
			returns = "number",
			detail = "-> number",
		},
		DestroyView = {
			name = "DestroyView",
			kind = "Method",
			params = { "handle: number" },
			returns = "boolean",
			detail = "-> boolean",
		},
		LoadHTML = {
			name = "LoadHTML",
			kind = "Method",
			params = { "handle: number", "html: string", "base_url: string?" },
			returns = "boolean",
			detail = "-> boolean",
		},
		LoadURL = {
			name = "LoadURL",
			kind = "Method",
			params = { "handle: number", "url: string" },
			returns = "boolean",
			detail = "-> boolean",
		},
		Resize = {
			name = "Resize",
			kind = "Method",
			params = { "handle: number", "width: number", "height: number" },
			returns = "boolean",
			detail = "-> boolean",
		},
		ExecuteJavaScript = {
			name = "ExecuteJavaScript",
			kind = "Method",
			params = { "handle: number", "script: string" },
			returns = "string?",
			detail = "-> string?",
		},
		GetText = {
			name = "GetText",
			kind = "Method",
			params = { "handle: number" },
			returns = "string",
			detail = "-> string",
		},
		SetText = {
			name = "SetText",
			kind = "Method",
			params = { "handle: number", "text: string" },
			returns = "boolean",
			detail = "-> boolean",
		},
		RenderView = {
			name = "RenderView",
			kind = "Method",
			params = { "handle: number" },
			returns = "boolean",
			detail = "-> boolean",
		},
		Focus = {
			name = "Focus",
			kind = "Method",
			params = { "handle: number" },
			returns = "boolean",
			detail = "-> boolean",
		},
		Blur = {
			name = "Blur",
			kind = "Method",
			params = { "handle: number" },
			returns = "boolean",
			detail = "-> boolean",
		},
		MouseMove = {
			name = "MouseMove",
			kind = "Method",
			params = { "handle: number", "x: number", "y: number", "button: number?" },
			returns = "boolean",
			detail = "-> boolean",
		},
		MouseDown = {
			name = "MouseDown",
			kind = "Method",
			params = { "handle: number", "x: number", "y: number", "button: number?" },
			returns = "boolean",
			detail = "-> boolean",
		},
		MouseUp = {
			name = "MouseUp",
			kind = "Method",
			params = { "handle: number", "x: number", "y: number", "button: number?" },
			returns = "boolean",
			detail = "-> boolean",
		},
		Scroll = {
			name = "Scroll",
			kind = "Method",
			params = { "handle: number", "deltaX: number", "deltaY: number" },
			returns = "boolean",
			detail = "-> boolean",
		},
		KeyDown = {
			name = "KeyDown",
			kind = "Method",
			params = { "handle: number", "scancode: number", "modifiers: number?" },
			returns = "boolean",
			detail = "-> boolean",
		},
		KeyUp = {
			name = "KeyUp",
			kind = "Method",
			params = { "handle: number", "scancode: number", "modifiers: number?" },
			returns = "boolean",
			detail = "-> boolean",
		},
		TextInput = {
			name = "TextInput",
			kind = "Method",
			params = { "handle: number", "text: string" },
			returns = "boolean",
			detail = "-> boolean",
		},
	},
}

-- { list = { entries... }, map = { [name] = entry } } including inherited members.
local function classMembers(className, source)
	loadClasses(source)
	local cached = classMemberCache[className]

	if cached ~= nil then
		return cached
	end

	local result = { list = {}, map = {} }
	classMemberCache[className] = result

	local service = reflectionService()
	local api = apiDefinitions()
	local customClasses = collectCustomClasses(source)
	local chain = {}
	local current = className

	while current ~= nil and #chain < 32 do
		table.insert(chain, current)
		current = classParents[current] or (api.classes[current] and api.classes[current].parent)
	end

	for _, name in ipairs(chain) do
		local generated = api.classes[name]
		for _, spec in ipairs(MEMBER_LISTS) do
			local members = service and callReflection(service, spec.methods, name)

			if members ~= nil then
				for key, member in next, members do
					local entry = buildMember(spec.kind, member, key)

					if entry ~= nil and result.map[entry.name] == nil then
						local owner = type(member) == "table" and api.classes[member.Owner] or generated
						local typed = owner and owner.members[entry.name]
						if typed then
							entry.detail = typed.detail
							entry.params = typed.params or entry.params
							entry.returns = typed.returns or entry.returns
						end
						result.map[entry.name] = entry
						table.insert(result.list, entry)
					end
				end
			end
		end
		if generated then
			for member, entry in pairs(generated.members) do
				if not result.map[member] then
					result.map[member] = entry
					table.insert(result.list, entry)
				end
			end
		end

		local custom = customClasses[name]
		if custom ~= nil then
			for member, entry in pairs(custom.members) do
				if not result.map[member] then
					result.map[member] = entry
					table.insert(result.list, entry)
				end
			end
		end

		local engineMembers = ENGINE_CLASS_MEMBERS[name]
		if engineMembers ~= nil then
			for member, entry in pairs(engineMembers) do
				local existing = result.map[member]
				if existing == nil then
					result.map[member] = entry
					table.insert(result.list, entry)
				elseif existing.kind == entry.kind and existing.kind == "Method" then
					-- The generated Luau API currently describes dynamic namecall
					-- returns as any; prefer the concrete HTMLRenderer contract.
					existing.params = entry.params or existing.params
					if existing.returns == nil or existing.returns == "any" then
						existing.returns = entry.returns
						existing.detail = entry.detail
					end
				end
			end
		end
	end

	return result
end

-- Instances -------------------------------------------------------------------

local function instanceClassName(instance)
	local ok, className = pcall(function()
		return instance.ClassName
	end)

	if ok and type(className) == "string" then
		return className
	end

	return nil
end

local function childEntries(instance, identifiersOnly)
	local entries = {}
	local ok, children = pcall(function()
		return instance:GetChildren()
	end)

	if not ok or type(children) ~= "table" then
		return entries
	end

	local seen = {}

	for _, child in ipairs(children) do
		local nameOk, name = pcall(function()
			return child.Name
		end)

		if
			nameOk
			and type(name) == "string"
			and not seen[name]
			and (not identifiersOnly or string.match(name, IDENTIFIER) ~= nil)
		then
			seen[name] = true

			table.insert(entries, { name = name, kind = "Instance", detail = instanceClassName(child) or "Instance" })
		end
	end

	return entries
end

local function instanceCandidates(instance, methodsOnly, source)
	local members = {}

	if not methodsOnly then
		for _, entry in ipairs(childEntries(instance, true)) do
			table.insert(members, entry)
		end
	end

	local className = instanceClassName(instance)

	if className ~= nil then
		for _, entry in ipairs(classMembers(className, source).list) do
			if not methodsOnly or entry.kind == "Method" then
				table.insert(members, entry)
			end
		end
	end

	return members
end

-- Runtime tables / values -------------------------------------------------------

local function arityOf(value)
	local ok, arity, vararg = pcall(debug.info, value, "a")

	if ok and type(arity) == "number" then
		return arity, vararg == true
	end

	return nil, false
end

local function arityParams(value)
	local arity, vararg = arityOf(value)

	if arity == nil then
		return nil
	end

	local params = {}

	for index = 1, arity do
		params[index] = "arg" .. index
	end

	if vararg then
		table.insert(params, "...")
	end

	return params
end

-- Returns kind, detail for a runtime value.
local function describeValue(value)
	local valueType = typeof(value)

	if valueType == "function" then
		local arity, vararg = arityOf(value)

		if arity ~= nil then
			return "Function", ("fn(%d%s)"):format(arity, vararg and "+" or "")
		end

		return "Function", "function"
	elseif valueType == "table" then
		local count = 0

		pcall(function()
			for _ in next, value do
				count += 1

				if count >= 99 then
					break
				end
			end
		end)

		return "Table", count >= 99 and "table {99+}" or ("table {" .. count .. "}")
	elseif valueType == "string" then
		local preview = string.gsub(string.sub(value, 1, 14), "%c", " ")

		if #value > 14 then
			preview ..= ".."
		end

		return "Value", '"' .. preview .. '"'
	elseif valueType == "number" or valueType == "boolean" then
		return "Value", tostring(value)
	elseif valueType == "Instance" then
		return "Instance", instanceClassName(value) or "Instance"
	end

	return "Value", valueType
end

local function tableCandidates(source, methodsOnly)
	local list = {}
	local seen = {}
	local count = 0

	local function collect(tbl)
		pcall(function()
			for key, value in next, tbl do
				if type(key) == "string" and not seen[key] and string.match(key, IDENTIFIER) ~= nil then
					local kind, detail = describeValue(value)

					if not methodsOnly or kind == "Function" then
						seen[key] = true
						count += 1

						table.insert(list, {
							name = key,
							kind = kind,
							detail = detail,
							params = kind == "Function" and arityParams(value) or nil,
						})

						if count >= MAX_TABLE_ENTRIES then
							return
						end
					end
				end
			end
		end)
	end

	collect(source)

	local metaOk, meta = pcall(getmetatable, source)

	if metaOk and type(meta) == "table" and count < MAX_TABLE_ENTRIES then
		local indexOk, index = pcall(rawget, meta, "__index")

		if indexOk and type(index) == "table" then
			collect(index)
		end
	end

	return list
end

-- Module completion reads source only. Executing require here would run user code
-- in the editor and could yield, mutate the scene, or change the module cache.
local ModuleExports = {}
local moduleCache = setmetatable({}, { __mode = "k" })

local function moduleParameters(arguments)
	local params = {}
	for argument in string.gmatch(arguments, "[^,]+") do
		local name = string.match(argument, "^%s*([%a_][%w_]*)") or string.match(argument, "^%s*(%.%.%.)")
		if name ~= nil then
			table.insert(params, name)
		end
	end
	return params
end

local function moduleExports(instance)
	if typeof(instance) ~= "Instance" or not instance:IsA("ModuleScript") then
		return nil
	end

	local ok, source = pcall(function()
		return instance.Source
	end)
	if not ok or type(source) ~= "string" or #source > 250000 then
		return nil
	end

	local cached = moduleCache[instance]
	if cached ~= nil and cached.source == source then
		return cached.exports
	end

	local _, code = bracketPairs(source, true)
	local entries = {}
	local types = {}
	local typesOk, names = pcall(function()
		return LuauService:GetExportedTypes(source)
	end)
	if typesOk and type(names) == "table" then
		for _, name in ipairs(names) do
			table.insert(types, { name = name, kind = "Type", detail = "export type · " .. instance.Name })
		end
	end
	local exports = setmetatable({ entries = entries, types = types }, ModuleExports)
	moduleCache[instance] = { source = source, exports = exports }
	local function add(name, arguments, method)
		if arguments == nil and entries[name] ~= nil then
			return
		end
		local params = arguments ~= nil and moduleParameters(arguments) or nil
		if method and params ~= nil then
			table.insert(params, 1, "self")
		end
		entries[name] = {
			name = name,
			kind = method and "Method" or (params ~= nil and "Function" or "Field"),
			detail = instance.Name,
			params = params,
		}
	end

	local module = string.match(code, "%f[%w_]return%s+([%a_][%w_]*)%s*;?%s*$")
	local tableStart = string.match(code, "%f[%w_]return%s+()%b{}%s*;?%s*$")
	if module ~= nil then
		local prefix = "%f[%w_]" .. module .. "%s*"
		tableStart = string.match(code, prefix .. "=%s*(){")
		for sep, name, arguments in
			string.gmatch(code, "%f[%w_]function%s+" .. prefix .. "([.:])%s*([%a_][%w_]*)%s*(%b())")
		do
			add(name, string.sub(arguments, 2, -2), sep == ":")
		end
		for name, position in string.gmatch(code, prefix .. "%.%s*([%a_][%w_]*)%s*=%s*()") do
			if string.sub(code, position, position) ~= "=" then
				local arguments = string.match(code, "^function%s*(%b())", position)
				add(name, arguments and string.sub(arguments, 2, -2), false)
			end
		end
	end

	if tableStart ~= nil then
		local literal = string.match(code, "^%b{}", tableStart)
		if literal ~= nil then
			local pairs = bracketPairs(literal)
			local position = 2
			while position < #literal do
				local name, valueStart = string.match(literal, "^%s*([%a_][%w_]*)%s*=%s*()", position)
				if name ~= nil then
					local arguments = string.match(literal, "^function%s*(%b())", valueStart)
					add(name, arguments and string.sub(arguments, 2, -2), false)
				end
				-- Skip nested tables and calls when looking for the next field.
				while position < #literal do
					local character = string.sub(literal, position, position)
					if character == "," or character == ";" then
						position += 1
						break
					end
					position = (pairs[position] or position) + 1
				end
			end
		end
	end

	return exports
end

local function modulePath(instance, document)
	local scriptInstance = document and document.instance
	if scriptInstance ~= nil and instance.Parent == scriptInstance.Parent then
		return "script.Parent:WaitForChild(" .. string.format("%q", instance.Name) .. ")"
	end

	local names = {}
	local current = instance
	while current ~= nil and current ~= game do
		table.insert(names, current.Name)
		current = current.Parent
	end
	if current ~= game then
		return nil
	end
	local parts = { "game" }
	for index = #names, 1, -1 do
		table.insert(parts, ":WaitForChild(" .. string.format("%q", names[index]) .. ")")
	end
	return table.concat(parts)
end

local function requireCandidates(prefix, document)
	local candidates = {}
	local scriptInstance = document and document.instance
	local pending = {}
	for _, name in ipairs({
		"Workspace",
		"ReplicatedStorage",
		"ReplicatedFirst",
		"ServerStorage",
		"ServerScriptService",
		"StarterPlayer",
		"StarterGui",
		"StarterPack",
	}) do
		local root = game:FindFirstChild(name)
		if root ~= nil then
			table.insert(pending, root)
		end
	end

	while #pending > 0 do
		local instance = table.remove(pending)
		if instance ~= scriptInstance and instance:IsA("ModuleScript") and scoreMatch(instance.Name, prefix) ~= nil then
			local path = modulePath(instance, document)
			if path ~= nil then
				table.insert(candidates, {
					name = instance.Name,
					kind = "Instance",
					detail = path,
					insert = path,
				})
			end
		end
		for _, child in ipairs(instance:GetChildren()) do
			table.insert(pending, child)
		end
	end
	return candidates
end

local function valueCandidates(value, methodsOnly, source)
	if getmetatable(value) == ModuleExports then
		local result = {}
		for _, entry in pairs(value.entries) do
			if not methodsOnly or entry.kind == "Method" or entry.kind == "Function" then
				table.insert(result, entry)
			end
		end
		return result
	end
	if value == nil then
		return nil
	end

	local typeName

	if isVirtual(value) then
		typeName = value.typeName

		local info = classMembers(typeName, source)

		if #info.list > 0 then
			return methodsOnly and filterMethods(info.list) or info.list
		end
	else
		typeName = typeof(value)

		if typeName == "Instance" then
			return instanceCandidates(value, methodsOnly, source)
		end

		if typeName == "table" then
			return tableCandidates(value, methodsOnly)
		end
	end

	local builtin = collectBuiltinMembers(typeName)

	if builtin == nil then
		return nil
	end

	return methodsOnly and filterMethods(builtin) or builtin
end

-- Evaluation ------------------------------------------------------------------

local function firstStringArgument(args)
	return string.match(args, '^%s*"([^"]*)"') or string.match(args, "^%s*'([^']*)'")
end

local function rootValue(name, document)
	if name == "Classes" then
		return virtualOf("Classes")
	end

	if name == "game" then
		return game
	end

	if name == "workspace" then
		return workspace
	end

	if name == "shared" then
		return shared
	end

	if name == "_G" then
		return _G
	end

	if name == "script" then
		return document and document.instance or nil
	end

	return nil
end

local PRIMITIVES = { ["nil"] = true, boolean = true, number = true, string = true, ["function"] = true, thread = true }

local function step(value, segment, source)
	local name = segment.name

	if segment.args ~= nil then
		local className = isVirtual(value) and value.typeName
			or (typeof(value) == "Instance" and instanceClassName(value))
		local argument = firstStringArgument(segment.args)
		if isVirtual(value) then
			if name == "Clone" then
				return value
			end
			if
				argument and (name == "GetService" or name:find("OfClass", 1, true) or name:find("WhichIsA", 1, true))
			then
				return virtualOf(argument)
			end
			local entry = classMembers(value.typeName, source).map[name]
			local returned = entry and typeNameOf(entry.returns)
			return returned and virtualOf(returned) or nil
		end

		if typeof(value) ~= "Instance" then
			return nil
		end

		if name == "Clone" then
			local className = instanceClassName(value)

			return className and virtualOf(className) or nil
		end

		local method = SAFE_CALLS[name]
		local argument = firstStringArgument(segment.args)

		if method == nil or argument == nil then
			local entry = className and classMembers(className, source).map[name]
			local returned = entry and typeNameOf(entry.returns)
			return returned and virtualOf(returned) or nil
		end

		local ok, result = pcall(function()
			return value[method](value, argument)
		end)

		if ok and typeof(result) == "Instance" then
			return result
		end

		if argument and (name == "GetService" or name:find("OfClass", 1, true) or name:find("WhichIsA", 1, true)) then
			return virtualOf(argument)
		end
		local entry = className and classMembers(className, source).map[name]
		local returned = entry and typeNameOf(entry.returns)
		return returned and virtualOf(returned) or nil
	end

	if isVirtual(value) then
		local entry = classMembers(value.typeName, source).map[name]
		local propertyType = entry and typeNameOf(entry.detail)
		if entry and (entry.kind == "Property" or entry.kind == "Event") and propertyType then
			return virtualOf(propertyType)
		end

		return nil
	end

	local valueType = typeof(value)

	if valueType == "table" then
		local ok, result = pcall(rawget, value, name)

		if ok and result ~= nil then
			return result
		end

		local metaOk, meta = pcall(getmetatable, value)

		if metaOk and type(meta) == "table" then
			local indexOk, index = pcall(rawget, meta, "__index")

			if indexOk and type(index) == "table" then
				local innerOk, inner = pcall(rawget, index, name)

				if innerOk then
					return inner
				end
			end
		end

		return nil
	end

	if valueType == "Instance" then
		local ok, child = pcall(function()
			return value:FindFirstChild(name)
		end)

		if ok and child ~= nil then
			return child
		end
	end

	if PRIMITIVES[valueType] then
		return nil
	end

	local ok, result = pcall(function()
		return value[name]
	end)

	if ok and result ~= nil then
		return result
	end
	local className = valueType == "Instance" and instanceClassName(value) or valueType
	local entry = className and classMembers(className, source).map[name]
	local propertyType = entry and typeNameOf(entry.detail)
	return propertyType and virtualOf(propertyType) or nil
end

local function evalChain(segments, count, aliases, document, depth, source)
	depth = depth or 0

	if count < 1 or depth > 8 then
		return nil
	end

	local first = segments[1]

	local value = nil
	local startIndex = 2
	local second = segments[2]

	if first.args ~= nil then
		if first.name ~= "require" or (aliases ~= nil and aliases.require ~= nil) then
			return nil
		end
		local argument = string.match(first.args, "^%s*(.-)%s*$")
		local path, _, trailing = parseChain(argument)
		if path == nil or trailing then
			return nil
		end
		value = moduleExports(evalChain(path, #path, aliases, document, depth + 1, source))
	elseif first.name == "Instance" and count >= 2 and second.name == "new" and second.args ~= nil then
		local className = firstStringArgument(second.args)

		if className == nil then
			return nil
		end

		value = virtualOf(className == "Animated" and "AnimatedImageInstance" or className)
		startIndex = 3
	elseif
		(DATATYPES[first.name] or apiDefinitions().globals[first.name])
		and count >= 2
		and second.args ~= nil
		and (aliases == nil or aliases[first.name] == nil)
	then
		value = virtualOf(first.name)
		startIndex = 3
	else
		value = rootValue(first.name, document)

		if value == nil and aliases ~= nil and aliases[first.name] ~= nil then
			local alias = aliases[first.name]
			if alias.typeName then
				value = virtualOf(alias.typeName)
			else
				value = evalChain(alias, #alias, aliases, document, depth + 1, source)
			end
		end

		if value == nil then
			local ok, service = pcall(function()
				return game:FindFirstChild(first.name)
			end)

			if ok then
				value = service
			end
		end
	end

	if value == nil then
		return nil
	end

	for index = startIndex, count do
		value = step(value, segments[index], source)

		if value == nil then
			return nil
		end
	end

	return value
end

-- `local x = <chain>` -> aliases[x] = parsed chain
local function collectAliases(source)
	local aliases = {}
	local brackets, code = bracketPairs(source, true)

	for name, position in string.gmatch(code, "%f[%w_]local[ \t]+([%a_][%w_]*)[ \t]*=[ \t]*()") do
		local rhs = string.match(source, "^[^\n]+", position) or ""
		local open = string.match(code, "^require%s*()%(", position)
		if open ~= nil and brackets[open] ~= nil then
			rhs = "require(" .. string.sub(source, open + 1, brackets[open] - 1) .. ")"
		else
			rhs = string.gsub(rhs, "%s*%-%-.*$", "")
			rhs = string.gsub(rhs, "[%s;]+$", "")
		end

		local segments, _, endsWithSeparator = parseChain(rhs)
		if segments ~= nil and not endsWithSeparator and #segments > 0 then
			aliases[name] = segments
		end
	end

	for name, typeName in code:gmatch("%f[%w_]local%s+([%a_][%w_]*)%s*:%s*([%a_][%w_]*)") do
		aliases[name] = { typeName = typeName }
	end
	for parameters in code:gmatch("%f[%w_]function%f[^%w_][^%(]*%(([^%)]*)%)") do
		for name, typeName in parameters:gmatch("([%a_][%w_]*)%s*:%s*([%a_][%w_]*)") do
			if not aliases[name] then
				aliases[name] = { typeName = typeName }
			end
		end
	end
	for name, typeName in code:gmatch("%f[%w_]local%s+([%a_][%w_]*)%s*=[^\n]-::%s*([%a_][%w_]*)") do
		aliases[name] = { typeName = typeName }
	end
	return aliases
end

-- Luau follows lexical aliases in its AST. This resolver only maps the
-- supported instance lookups to source and never runs the target ModuleScript.
local function typeCheckResolver(document, source)
	local instances = { ["@editor"] = document.instance }
	local ids = {}
	if document.instance ~= nil then
		ids[document.instance] = "@editor"
	end
	local count = 0

	return function(context, operation, name)
		local receiver = instances[context]
		local instance
		if operation == "global" then
			if name == "script" then
				instance = receiver
			elseif name == "game" then
				instance = game
			elseif name == "workspace" then
				instance = workspace
			end
		elseif operation == "path" then
			local alias, path = string.match(name, "^@([%a]+)/(.*)$")
			instance = alias == "self" and receiver or (alias == "game" and game or nil)
			for segment in string.gmatch(path or "", "[^/]+") do
				if instance == nil then
					break
				end
				instance = instance:FindFirstChild(segment)
			end
		elseif receiver ~= nil then
			if operation == "GetService" and receiver == game then
				instance = game:FindFirstChild(name)
			elseif operation == "member" and name == "Parent" then
				instance = receiver.Parent
			elseif operation == "member" or operation == "FindFirstChild" or operation == "WaitForChild" then
				instance = receiver:FindFirstChild(name)
			end
		end
		if instance == nil then
			return nil
		end

		local id = ids[instance]
		if id == nil then
			count += 1
			id = ("%s #%d"):format(string.sub(instance.Name, 1, 200), count)
			ids[instance] = id
			instances[id] = instance
		end
		if id == "@editor" then
			return id, source
		end
		if instance:IsA("ModuleScript") then
			return id, instance.Source
		end
		return id
	end
end

local function supportsBackgroundTypeCheck()
	local ok, method = pcall(function()
		return LuauService.BeginTypeCheck
	end)
	return ok and type(method) == "function"
end

local function typeCheck(source, resolver, isCurrent)
	if not supportsBackgroundTypeCheck() then
		return "Done", LuauService:TypeCheck(source, resolver)
	end
	local id = LuauService:BeginTypeCheck(source)
	if id == nil then
		return "Failed", nil
	end
	while isCurrent() do
		local status, results = LuauService:PollTypeCheck(id, resolver)
		if status ~= "Pending" then
			return status, results
		end
		task.wait()
	end
	return "Replaced", nil
end

local function lookupSignature(callee, aliases, document, source)
	if callee == nil then
		return nil
	end

	local static = SIGNATURES[callee] or SIGNATURES_LOWER[string.lower(callee)]

	if static ~= nil then
		return static, nil
	end

	local segments, _, endsWithSeparator = parseChain(callee)

	if segments == nil or endsWithSeparator or #segments == 0 then
		return nil
	end

	local count = #segments
	local name = segments[count].name

	if count >= 2 then
		local receiver = evalChain(segments, count - 1, aliases, document, nil, source)

		if getmetatable(receiver) == ModuleExports then
			local entry = receiver.entries[name]
			if entry ~= nil and entry.params ~= nil then
				if segments[count - 1].sepAfter == ":" and entry.params[1] == "self" then
					return { table.unpack(entry.params, 2) }, nil
				end
				return entry.params, nil
			end
		end

		if receiver ~= nil then
			local typeName = isVirtual(receiver) and receiver.typeName or typeof(receiver)
			local className = nil

			if isVirtual(receiver) then
				className = receiver.typeName
			elseif typeName == "Instance" then
				className = instanceClassName(receiver)
			end

			if className ~= nil then
				local entry = classMembers(className, source).map[name]

				if entry ~= nil and entry.params ~= nil then
					return entry.params, entry.returns
				end
			end

			if typeName ~= "table" and typeName ~= "Instance" then
				local typed = SIGNATURES[typeName .. "." .. name]

				if typed ~= nil then
					local method = segments[count - 1].sepAfter == ":"

					if method and (typed[1] == "self" or typeName == "string") then
						return { table.unpack(typed, 2) }, nil
					end

					return typed, nil
				end
			end
		end
	end

	local value = evalChain(segments, count, aliases, document, nil, source)

	if type(value) == "function" then
		local params = arityParams(value)

		if params ~= nil then
			return params, nil
		end
	end

	return nil
end

-- Candidates for a string literal argument (see STRING_ARGUMENTS).
local function stringCandidates(info, aliases, document, source)
	local provider = info.provider

	if provider == "service" then
		return serviceCandidates()
	end

	if provider == "class" then
		return loadClasses(source)
	end

	local segments = info.segments
	local receiverCount = #segments - 1

	if receiverCount < 1 then
		return nil
	end

	local receiver = evalChain(segments, receiverCount, aliases, document, nil, source)

	if receiver == nil then
		return nil
	end

	if provider == "child" then
		if typeof(receiver) ~= "Instance" then
			return nil
		end

		return childEntries(receiver, false)
	end

	if provider == "property" then
		local className = nil

		if isVirtual(receiver) then
			className = receiver.typeName
		elseif typeof(receiver) == "Instance" then
			className = instanceClassName(receiver)
		end

		if className == nil then
			return nil
		end

		local out = {}

		for _, entry in ipairs(classMembers(className, source).list) do
			if entry.kind == "Property" then
				table.insert(out, entry)
			end
		end

		return out
	end

	if provider == "attribute" then
		if typeof(receiver) ~= "Instance" then
			return nil
		end

		local ok, attributes = pcall(function()
			return receiver:GetAttributes()
		end)

		if not ok or type(attributes) ~= "table" then
			return nil
		end

		local out = {}

		for key, value in next, attributes do
			if type(key) == "string" then
				table.insert(out, { name = key, kind = "Value", detail = typeof(value) })
			end
		end

		table.sort(out, function(a, b)
			return a.name < b.name
		end)

		return out
	end

	return nil
end

local function diagnosticSpan(source, lineNumber, message)
	local lines = string.split(source, "\n")
	local line = lines[lineNumber]

	if line == nil or line == "" then
		return 1, 1
	end

	local token = message:match("near '([^']+)'")
		or message:match('near "([^"]+)"')
		or message:match("got '([^']+)'")
		or message:match('got "([^"]+)"')

	if token ~= nil and token ~= "" then
		local start = string.find(line, token, 1, true)

		if start ~= nil then
			return start, math.min(#line, start + #token - 1)
		end
	end

	local first = string.find(line, "%S")

	if first ~= nil then
		return first, #line
	end

	return 1, 1
end

local MONACO_SYMBOL_LIMIT = 4096
local MONACO_SYMBOL_DEPTH = 3
local MONACO_SYMBOL_SLICE = 0.002

local function collectMonacoSymbols()
	local symbols = {}
	local signature = {}
	local sliceEnd = os.clock() + MONACO_SYMBOL_SLICE
	local seen = {}
	local visited = {}
	local count = 0

	local function visit(parent, depth)
		if parent == nil or depth > MONACO_SYMBOL_DEPTH or count >= MONACO_SYMBOL_LIMIT or visited[parent] then
			return
		end
		visited[parent] = true

		if os.clock() >= sliceEnd then
			task.wait()
			sliceEnd = os.clock() + MONACO_SYMBOL_SLICE
		end

		local parentOK, parentType = pcall(function()
			return parent.ClassName
		end)
		if not parentOK or type(parentType) ~= "string" or parentType == "" then
			return
		end

		local childrenOK, children = pcall(function()
			return parent:GetChildren()
		end)
		if not childrenOK or type(children) ~= "table" then
			return
		end

		for _, child in ipairs(children) do
			if count >= MONACO_SYMBOL_LIMIT then
				break
			end

			local childOK, name, className = pcall(function()
				return child.Name, child.ClassName
			end)
			if childOK and type(name) == "string" and name ~= ""
				and type(className) == "string" and className ~= ""
			then
				local key = parentType .. "\0" .. name
				if not seen[key] then
					seen[key] = true
					table.insert(symbols, {
						owner = parentType,
						name = name,
						className = className,
					})
					table.insert(signature, key .. "\0" .. className)
					count += 1
				end
				if depth < MONACO_SYMBOL_DEPTH then
					visit(child, depth + 1)
				end
			end
		end
	end

	-- Prioritize Workspace so common paths remain available when the snapshot
	-- reaches its size cap, then include the rest of the live DataModel tree.
	pcall(function()
		visit(workspace, 0)
	end)
	local rootsOK, roots = pcall(function()
		return game:GetChildren()
	end)
	if rootsOK and type(roots) == "table" then
		for _, root in ipairs(roots) do
			if count >= MONACO_SYMBOL_LIMIT then
				break
			end
			visit(root, 0)
		end
	end

	return symbols, table.concat(signature, "\1")
end

local CodeEditor = {}
CodeEditor.__index = CodeEditor

function CodeEditor:bindTheme(instance, property, key)
	if instance == nil then
		return instance
	end

	if not pcall(function()
		local _ = instance[property]
	end) then
		return instance
	end

	local resolve = type(key) == "function" and key or function()
		return C(key)
	end

	table.insert(self.themed, { instance = instance, property = property, resolve = resolve })

	instance[property] = resolve()

	return instance
end

function CodeEditor:addStroke(target, key, thickness, transparency)
	local stroke = UI.stroke(target, C(key), thickness, transparency)

	if typeof(stroke) ~= "Instance" then
		stroke = nil

		for _, child in ipairs(target:GetChildren()) do
			if child.ClassName == "UIStroke" then
				stroke = child

				break
			end
		end
	end

	if stroke ~= nil then
		self:bindTheme(stroke, "Color", key)
	end
end

function CodeEditor:applyTheme()
	local list = self.themed
	local write = 0

	for read = 1, #list do
		local binding = list[read]

		if UI.isAlive(binding.instance) then
			write += 1
			list[write] = binding

			local value = binding.resolve()

			if binding.instance[binding.property] ~= value then
				binding.instance[binding.property] = value
			end
		end
	end

	for index = #list, write + 1, -1 do
		list[index] = nil
	end
end

function CodeEditor:rebuildThemedContent()
	self:rebuildTabs()

	self:buildFindButtons()

	if UI.isAlive(self.Popup) and self.Popup.Visible then
		self:renderSuggestions()
	end

	if UI.isAlive(self.Hint) and self.Hint.Visible then
		self:renderArgumentHint()
	end
end

function CodeEditor:syncTheme()
	if colorsChanged(self.themeSnapshot) then
		self.themeSnapshot = snapshotColors()
		self:applyTheme()
		self:rebuildThemedContent()
	end

	self:refreshMonacoTheme()
end

function CodeEditor:RefreshTheme()
	self.themeSnapshot = nil
	self:syncTheme()
end

function CodeEditor.new(parent)
	local self = setmetatable({}, CodeEditor)

	self.documents = {}
	self.documentByInstance = {}
	self.documentByPath = {}
	self.activeDocument = nil
	self.suppressTextSync = false
	self.destroyed = false

	self.themed = {}
	self.connections = {}
	self.themeSnapshot = snapshotColors()

	self.suggestions = {}
	self.suggestionIndex = 1
	self.suggestPrefix = nil
	self.suggestRange = nil
	self.suggestionScroll = 0
	self.applyingSuggestion = false
	self.forceSuggest = false
	self.hintSignature = nil
	self.usage = {}
	self.closedStack = {}
	self.pollTimer = 0
	self.statusTimer = 0

	self.currentDiagnostic = nil
	self.diagnosticActive = false
	self.diagnosticShown = nil
	self.diagnosticBounds = nil
	self.diagnosticAutomatic = false
	self.diagnosticPinned = false
	self.pinnedCursor = nil
	self.lastMouse = Vector2.new(0, 0)
	self.lastText = ""
	self.pendingCloser = nil
	self.toastExpires = nil

	local tabStrip = UI.create("ScrollingFrame", {
		Name = "ScriptTabs",
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.new(1, 0, 0, TAB_STRIP_HEIGHT),
		BackgroundTransparency = 0,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(),
		ScrollingEnabled = true,
		ScrollingDirection = Enum.ScrollingDirection.X,
		ScrollBarThickness = 4,
		ScrollBarImageTransparency = 0.4,
		ScrollBarAutoHide = true,
		ScrollBarFadeDelay = 0.45,
		ScrollBarFadeSpeed = 12,
		ScrollBarMinimumHandleSize = 24,
		ClipsDescendants = true,
		Active = true,
		InputSink = true,
		Visible = false,
	}, parent)

	self:bindTheme(tabStrip, "BackgroundColor3", "panel")
	self:bindTheme(tabStrip, "ScrollBarImageColor3", "subtext")

	local editor = UI.create("TextBox", {
		Name = "CodeEditor",
		Size = UDim2.new(1, 0, 1, -(TAB_STRIP_HEIGHT + STATUS_HEIGHT)),
		Position = UDim2.fromOffset(0, TAB_STRIP_HEIGHT),
		CodeEditor = true,
		AutoClose = false,
		Visible = false,
		Active = true,
		AutoIndent = true,
		ShowMinimap = true,
		ShowWhitespace = true,
		BackgroundTransparency = 1,
	}, parent)

	self:bindTheme(editor, "BackgroundColor3", "input")
	self:bindTheme(editor, "TextColor3", "text")
	self:bindTheme(editor, "SelectionColor3", "accent")
	self:bindTheme(editor, "BracketMatchColor3", "accent")
	self:bindTheme(editor, "CurrentLineColor3", "accent")
	self:bindTheme(editor, "MinimapColor3", "panel")
	self:bindTheme(editor, "GutterColor3", "panel")

	self.Highlighter = UI.create("SyntaxHighlighter", { Parent = editor })

	local statusBar =
		UI.frame(parent, UDim2.new(0, 0, 1, -STATUS_HEIGHT), UDim2.new(1, 0, 0, STATUS_HEIGHT), C("panel"), 0)

	statusBar.Name = "StatusBar"
	statusBar.Visible = false
	self:bindTheme(statusBar, "BackgroundColor3", "panel")

	local statusBorder = UI.separator(statusBar, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 1), C("border"))

	self:bindTheme(statusBorder, "BackgroundColor3", "border")

	self.StatusBar = statusBar
	self.StatusPosition = UI.label(
		statusBar,
		"Ln 1, Col 1",
		UDim2.fromOffset(10, 3),
		UDim2.fromOffset(170, 14),
		fontSize("caption"),
		C("subtext")
	)
	self.StatusMessage =
		UI.label(statusBar, "", UDim2.fromOffset(190, 3), UDim2.new(1, -580, 0, 14), fontSize("caption"), C("accent"))
	self.StatusInfo = UI.label(
		statusBar,
		"No problems",
		UDim2.new(1, -380, 0, 3),
		UDim2.fromOffset(370, 14),
		fontSize("caption"),
		C("subtext")
	)
	self.StatusInfo.TextXAlignment = Enum.TextXAlignment.Right

	self:bindTheme(self.StatusPosition, "TextColor3", "subtext")
	self:bindTheme(self.StatusMessage, "TextColor3", "accent")
	self:bindTheme(self.StatusInfo, "TextColor3", function()
		return self.diagnosticActive and C("error")
			or (self:isLuauDocument() and self.typeCheckUnavailable and C("warning"))
			or C("subtext")
	end)

	local suggestionLayer = UI.create("ScreenGui", {
		Name = "CodeEditorSuggestions",
		DisplayOrder = 2100,
		IgnoreGuiInset = true,
	}, game.CoreGui)

	suggestionLayer.RenderOnTop = true

	local popup = UI.frame(
		suggestionLayer,
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(SUGGEST_WIDTH, SUGGEST_ROW_HEIGHT + SUGGEST_PADDING * 2),
		C("surface"),
		cornerRadius("sm")
	)

	popup.Name = "SuggestionPopup"
	popup.Visible = false
	popup.Active = true
	popup.ClipsDescendants = true

	self:bindTheme(popup, "BackgroundColor3", "surface")
	self:addStroke(popup, "borderStrong", 1, 0)
	self:bindTheme(
		UI.create("UIShadow", {
			BlurRadius = UDim.new(0, 6),
			Offset = UDim2.fromOffset(0, 2),
			Spread = UDim2.fromOffset(0, 1),
			Transparency = 0.4,
			Parent = popup,
		}),
		"Color3",
		"canvas"
	)

	self.PopupRows = transparentFrame(popup, "Rows")
	self.PopupRows.Size = UDim2.new(0, SUGGEST_WIDTH, 1, 0)

	-- Monaco's "read more" side panel (Ctrl+Space while the list is open).
	self.PopupDetails = transparentFrame(popup, "Details")
	self.PopupDetails.Position = UDim2.fromOffset(SUGGEST_WIDTH, 0)
	self.PopupDetails.Size = UDim2.new(0, SUGGEST_DETAILS_WIDTH, 1, 0)
	self.PopupDetails.Visible = false

	local hint = UI.frame(
		suggestionLayer,
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(SUGGEST_WIDTH, SUGGEST_ROW_HEIGHT + SUGGEST_PADDING),
		C("panel"),
		cornerRadius("sm")
	)

	hint.Name = "ArgumentHint"
	hint.Visible = false

	self:bindTheme(hint, "BackgroundColor3", "panel")
	self:addStroke(hint, "border", 1, 0)

	self.HintContent = transparentFrame(hint, "Content")

	local diagnostic = UI.frame(
		suggestionLayer,
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(DIAGNOSTIC_WIDTH, 54),
		C("panel"),
		cornerRadius("sm")
	)

	diagnostic.Name = "DiagnosticPopup"
	diagnostic.Visible = false
	diagnostic.Active = false
	diagnostic.ClipsDescendants = true
	diagnostic.ZIndex = 100

	self:bindTheme(diagnostic, "BackgroundColor3", "panel")
	self:addStroke(diagnostic, "border", 1, 0)
	self:bindTheme(
		UI.create("UIShadow", {
			BlurRadius = UDim.new(0, 8),
			Offset = UDim2.fromOffset(0, 3),
			Spread = UDim2.fromOffset(0, 1),
			Transparency = 0.35,
			Parent = diagnostic,
		}),
		"Color3",
		"canvas"
	)

	local diagnosticBody =
		UI.frame(diagnostic, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 1, -DIAGNOSTIC_FOOTER_HEIGHT), C("error"), 0)
	diagnosticBody.BackgroundTransparency = 0.85
	diagnosticBody.ZIndex = 101
	self:bindTheme(diagnosticBody, "BackgroundColor3", "error")

	local diagnosticText =
		UI.label(diagnosticBody, "", UDim2.fromOffset(12, 9), UDim2.new(1, -24, 1, -18), fontSize("small"), C("text"))
	diagnosticText.FontFace = Font.new(DIAGNOSTIC_FONT)
	diagnosticText.TextWrapped = true
	diagnosticText.TextYAlignment = Enum.TextYAlignment.Top
	diagnosticText.ZIndex = 102
	self:bindTheme(diagnosticText, "TextColor3", "text")

	local diagnosticTitle = UI.label(
		diagnostic,
		"",
		UDim2.new(0, 12, 1, -DIAGNOSTIC_FOOTER_HEIGHT),
		UDim2.new(1, -24, 0, DIAGNOSTIC_FOOTER_HEIGHT),
		fontSize("caption"),
		C("subtext")
	)
	diagnosticTitle.FontFace = Font.new(DIAGNOSTIC_FONT)
	diagnosticTitle.ZIndex = 102
	self:bindTheme(diagnosticTitle, "TextColor3", "subtext")

	self.TabStrip = tabStrip
	self.TextBox = editor
	self.SuggestionLayer = suggestionLayer
	self.Popup = popup
	self.Hint = hint
	self.DiagnosticPopup = diagnostic
	self.DiagnosticTitle = diagnosticTitle
	self.DiagnosticText = diagnosticText
	self.diagnosticSerial = 0
	self.rows = {}

	local find = UI.frame(
		suggestionLayer,
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(FIND_WIDTH, FIND_HEIGHT),
		C("panel"),
		cornerRadius("sm")
	)

	find.Name = "FindWidget"
	find.Visible = false
	find.Active = true
	find.ClipsDescendants = true

	self:bindTheme(find, "BackgroundColor3", "panel")
	self:addStroke(find, "border", 1, 0)

	local function styleInput(input)
		self:bindTheme(input, "BackgroundColor3", "input")
		self:bindTheme(input, "TextColor3", "text")
		self:bindTheme(input, "PlaceholderColor3", "muted")
	end

	self.findInput = UI.create("TextBox", {
		Name = "FindInput",
		Size = UDim2.new(1, -(26 + 132), 0, FIND_HEIGHT - 8),
		Position = UDim2.fromOffset(26, 4),
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Find",
		TextSize = fontSize("small"),
		ClearTextOnFocus = false,
	}, find)

	styleInput(self.findInput)

	self.replaceInput = UI.create("TextBox", {
		Name = "ReplaceInput",
		Size = UDim2.new(1, -(26 + 8 + 36 + 4 + 56 + 4), 0, FIND_HEIGHT - 8),
		Position = UDim2.fromOffset(26, FIND_HEIGHT),
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Replace",
		TextSize = fontSize("small"),
		ClearTextOnFocus = false,
		Visible = false,
	}, find)

	styleInput(self.replaceInput)

	self.findCount = UI.label(
		find,
		"No results",
		UDim2.new(1, -(132 + 76), 0, 8),
		UDim2.fromOffset(72, 12),
		fontSize("caption"),
		C("muted")
	)
	self.findCount.TextXAlignment = Enum.TextXAlignment.Right
	self:bindTheme(self.findCount, "TextColor3", "muted")

	self.findButtonHost = transparentFrame(find, "Buttons")
	self.findButtons = {}
	self.replaceButtons = {}

	self.Find = find
	self.findVisible = false
	self.replaceMode = false
	self.findMatches = {}
	self.findIndex = 0
	self.findCaseSensitive = false
	self.findWholeWord = false

	local goTo = UI.frame(
		suggestionLayer,
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(GOTO_WIDTH, FIND_HEIGHT),
		C("panel"),
		cornerRadius("sm")
	)

	goTo.Name = "GoToLineWidget"
	goTo.Visible = false
	goTo.Active = true
	goTo.ClipsDescendants = true

	self:bindTheme(goTo, "BackgroundColor3", "panel")
	self:addStroke(goTo, "border", 1, 0)

	self.goToInput = UI.create("TextBox", {
		Name = "GoToInput",
		Size = UDim2.new(1, -96, 0, FIND_HEIGHT - 8),
		Position = UDim2.fromOffset(4, 4),
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Go to line",
		TextSize = fontSize("small"),
		ClearTextOnFocus = false,
	}, goTo)

	styleInput(self.goToInput)

	self.goToHint =
		UI.label(goTo, "", UDim2.new(1, -88, 0, 8), UDim2.fromOffset(82, 12), fontSize("caption"), C("muted"))
	self.goToHint.TextXAlignment = Enum.TextXAlignment.Right
	self:bindTheme(self.goToHint, "TextColor3", "muted")

	self.GoTo = goTo
	self.goToVisible = false

	self.popupPosition = Vector2.new(0, 0)
	self.popupTarget = Vector2.new(0, 0)
	self.hintPosition = Vector2.new(0, 0)
	self.hintTarget = Vector2.new(0, 0)
	self.popupPlaced = false
	self.hintPlaced = false
	self.popupSize = Vector2.new(SUGGEST_WIDTH, SUGGEST_ROW_HEIGHT)
	self.hintHeight = SUGGEST_ROW_HEIGHT + SUGGEST_PADDING

	local editorProperties = {
		lineNumbers = "ShowLineNumbers",
		relativeLineNumbers = "RelativeLineNumbers",
		wordWrap = "WordWrap",
		minimap = "ShowMinimap",
		highlightCurrentLine = "HighlightCurrentLine",
		bracketMatching = "BracketMatching",
		autoIndent = "AutoIndent",
		tabSpaces = "TabSpaces",
		tabSize = "TabSize",
	}
	local function applyPreference(key)
		local property = editorProperties[key]
		if property then
			local value = Preferences.get(key)
			if key == "tabSize" then
				value = tonumber(value) or 4
			end
			editor[property] = value
		elseif key == "diagnostics" then
			UI.shared().scriptDiagnostics = Preferences.get(key)
			self:refreshDiagnostics()
		elseif key == "hoverDocumentation" then
			self:hideDiagnosticPopup()
		elseif key == "autocomplete" or key == "parameterHints" then
			self:refreshSuggestions()
		elseif key == "showStatusBar" then
			self:updateVisibility()
		elseif key == "vimMode" then
			self.vimInsert = Preferences.get("vimMode")
			editor.TextEditable = true
		end
	end
	for key in pairs(editorProperties) do
		applyPreference(key)
	end
	applyPreference("vimMode")
	self:connect(Preferences.Changed, applyPreference)

	self:buildFindButtons()
	self:wireEditor()
	self.themeConnection = UI.onThemeChanged(function()
		if not self.destroyed then
			self:syncTheme()
		end
	end)
	self:registerRenderStep()

	return self
end

function CodeEditor:bindWindowBackground(parent, content, source)
	-- The code editor is drawn above the scene, in a separate GUI layer from the Viewport window.
	local background = UI.frame(parent, UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1), C("canvas"))
	background.Name = "CodeEditorBackground"
	background.ZIndex = -1
	self:bindTheme(background, "BackgroundColor3", "canvas")
	UI.manageBackdropSurface(background, nil, { transparency = UI.tokens.backdrop.surfaceTransparency }, false)
	self.Background = background

	local image = UI.image(background, "", UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1))
	local tint = UI.frame(background, UDim2.fromOffset(0, 0), UDim2.fromScale(1, 1))
	local function syncBackground()
		local imageVisible = source.Visible
		background.Visible = true
		image.Visible = imageVisible
		image.Image = source.Image
		image.ImageColor3 = source.ImageColor3
		image.ScaleType = source.ScaleType
		image.ImageTransparency = source.ImageTransparency
		tint.BackgroundColor3 = content.BackgroundColor3
		tint.BackgroundTransparency = content.BackgroundTransparency
		self.TabStrip.BackgroundTransparency = imageVisible and 1 or 0.3
		self.StatusBar.BackgroundTransparency = imageVisible and 1 or 0.3
		self.TextBox.BackgroundTransparency = imageVisible and 1 or 0.3
		UI.setBackdropEnabled(self.TextBox, false)
	end

	for _, property in ipairs({ "Visible", "Image", "ImageColor3", "ScaleType", "ImageTransparency" }) do
		self:connect(source:GetPropertyChangedSignal(property), syncBackground)
	end
	for _, property in ipairs({ "BackgroundColor3", "BackgroundTransparency" }) do
		self:connect(content:GetPropertyChangedSignal(property), syncBackground)
	end
	syncBackground()
end

function CodeEditor:Destroy()
	if self.destroyed then
		return
	end

	self.destroyed = true
	if self.themeConnection then
		self.themeConnection.Disconnect()
		self.themeConnection = nil
	end
	if self.renderConnection then
		self.renderConnection:Disconnect()
		self.renderConnection = nil
	end

	for _, document in ipairs(self.documents) do
		if document == self.activeDocument and UI.isAlive(self.TextBox) then
			document.source = self.TextBox.Text
		end

		self:commitDocument(document)
	end

	for _, connection in ipairs(self.connections) do
		connection:Disconnect()
	end

	self.connections = {}

	for _, instance in ipairs({ self.SuggestionLayer, self.TabStrip, self.TextBox, self.StatusBar, self.Background }) do
		if UI.isAlive(instance) then
			instance:Destroy()
		end
	end
end

function CodeEditor:connect(signal, callback)
	local connection = signal:Connect(callback)

	table.insert(self.connections, connection)

	return connection
end

function CodeEditor:registerRenderStep()
	if self.destroyed or self.renderConnection then
		return
	end
	if #self.documents == 0 and not self.toastExpires then
		return
	end
	self.renderConnection = RunService.Heartbeat:Connect(function(dt)
		self:update(dt or 1 / 60)
		if self.renderConnection and #self.documents == 0 and not self.toastExpires then
			self.renderConnection:Disconnect()
			self.renderConnection = nil
		end
	end)
end

function CodeEditor:update(delta)
	if self.destroyed then
		return
	end

	if type(delta) ~= "number" then
		delta = 1 / 60
	end

	if self.toastExpires ~= nil and os.clock() >= self.toastExpires then
		self.toastExpires = nil
		self.StatusMessage.Text = ""
	end
	if #self.documents == 0 then
		return
	end

	self.pollTimer += delta
	if self.pollTimer >= 1 then
		self.pollTimer %= 1
		self:pollDocuments()
	end

	if not self.activeDocument or not self.TextBox.Visible then
		return
	end
	self:refreshMonacoSymbols(false)
	self:updateAutomaticDiagnostic()
	if self.diagnosticShown ~= nil then
		if self.diagnosticPinned and self:cursorPosition() ~= self.pinnedCursor then
			self:hideDiagnosticPopup()
		else
			self:placeDiagnosticPopup()
		end
	end

	if self.findVisible or self.goToVisible then
		self:placeFindWidget()
	end

	self.statusTimer += delta
	if self.statusTimer >= 1 / 30 then
		self.statusTimer %= 1 / 30
		self:updateStatus()
	end
	-- Monaco owns folding in the embedded editor. The legacy Luau gutter
	-- arrows duplicate its controls and trigger full-source fold scans.
	if not self:monacoActive() then
		self:updateFoldArrows()
	end

	if not UI.isAlive(self.Popup) or not UI.isAlive(self.Hint) then
		return
	end

	self:followCursorMoves()

	local popupVisible = self.Popup.Visible
	local hintVisible = self.Hint.Visible

	if not popupVisible and not hintVisible then
		self.lastPopupScrollX = nil
		self.lastPopupScrollY = nil
		return
	end

	local scrollX, scrollY = 0, 0
	pcall(function()
		scrollX = self.TextBox.ScrollX or 0
		scrollY = self.TextBox.ScrollY or 0
	end)

	if self.lastPopupScrollX == nil then
		self.lastPopupScrollX = scrollX
	end
	if self.lastPopupScrollY == nil then
		self.lastPopupScrollY = scrollY
	end

	local scrollDeltaX = self.lastPopupScrollX - scrollX
	local scrollDeltaY = self.lastPopupScrollY - scrollY
	self.lastPopupScrollX = scrollX
	self.lastPopupScrollY = scrollY

	self:updateTargets()

	if popupVisible then
		if self.popupPlaced and (scrollDeltaX ~= 0 or scrollDeltaY ~= 0) then
			self.popupPosition = Vector2.new(self.popupPosition.X + scrollDeltaX, self.popupPosition.Y + scrollDeltaY)
		end

		if self.popupPlaced and self.diagnosticBounds == nil and not UI.shared().reduceMotion then
			self.popupPosition = Vector2.new(
				approach(self.popupPosition.X, self.popupTarget.X, delta),
				approach(self.popupPosition.Y, self.popupTarget.Y, delta)
			)
		else
			self.popupPosition = self.popupTarget
			self.popupPlaced = true
		end

		self.Popup.Position = UDim2.fromOffset(math.floor(self.popupPosition.X), math.floor(self.popupPosition.Y))
	end

	if hintVisible then
		if self.hintPlaced and (scrollDeltaX ~= 0 or scrollDeltaY ~= 0) then
			self.hintPosition = Vector2.new(self.hintPosition.X + scrollDeltaX, self.hintPosition.Y + scrollDeltaY)
		end

		if self.hintPlaced and not UI.shared().reduceMotion then
			self.hintPosition = Vector2.new(
				approach(self.hintPosition.X, self.hintTarget.X, delta),
				approach(self.hintPosition.Y, self.hintTarget.Y, delta)
			)
		else
			self.hintPosition = self.hintTarget
			self.hintPlaced = true
		end

		self.Hint.Position = UDim2.fromOffset(math.floor(self.hintPosition.X), math.floor(self.hintPosition.Y))
	end
end

function CodeEditor:pollDocuments()
	local renamed = false

	for _, document in ipairs(table.clone(self.documents)) do
		local instance = document.instance

		if instance ~= nil then
			if not UI.isAlive(instance) then
				self:closeDocument(document, true)
			else
				local ok, name = pcall(function()
					return instance.Name
				end)

				if ok and name ~= document.name then
					document.name = name
					renamed = true
				end
				if document.source == document.committed then
					local now = os.clock()
					if document.nextPollAt == nil or now >= document.nextPollAt then
						document.nextPollAt = now + ((document.source and #document.source > 500000) and 5 or 1)

						local sourceOK, source = pcall(function()
							return instance.Source
						end)
						if not document.language.luau and document == self.activeDocument then
							self:updateShaderStatus(document)
						end
						if sourceOK and source ~= document.committed then
							document.source = source
							document.committed = source
							if document == self.activeDocument then
								self:loadDocument(document)
							end
						end
					end
				end
			end
		elseif document.path and document.source == document.committed and not document.loading then
			local now = os.clock()
			if not document.filePollInFlight and
			   (document.nextPollAt == nil or now >= document.nextPollAt) then
				document.nextPollAt = now + ((document.source and #document.source > 500000) and 5 or 1)
				document.filePollInFlight = true
				task.spawn(function()
					local pollOK, pollError = pcall(function()
						local version = filesystemRequest("GetFileVersion", document.path)
						if type(version) ~= "string" or version == document.fileVersion then
							return
						end
						local source = filesystemRequest("ReadFile", document.path)
						if self.destroyed or self.documentByPath[document.path] ~= document then
							return
						end
						document.fileVersion = version
						if type(source) == "string" and source ~= document.committed and
						   document.source == document.committed then
							document.source = source
							document.committed = source
							if document == self.activeDocument then
								self:loadDocument(document)
							end
						end
					end)
					document.filePollInFlight = false
					if not pollOK then
						warn("Could not refresh " .. document.path .. ": " .. tostring(pollError))
					end
				end)
			end
		end
	end

	if renamed then
		self:rebuildTabs()
	end
end

function CodeEditor:updateShaderStatus(document)
	local message = ""
	if document and document.instance and not document.language.luau and document.source == document.committed then
		message = document.instance.LastError or ""
	end
	if self.shaderError == message then
		return
	end
	self.shaderError = message
	self.statusText = nil
	if message == "" then
		if self.diagnosticShown and self.diagnosticShown.Shader then
			self:hideDiagnosticPopup()
		end
	end
end

function CodeEditor:notify(text, seconds)
	if not UI.isAlive(self.StatusMessage) then
		return
	end

	self.StatusMessage.Text = text
	self.toastExpires = os.clock() + (seconds or 1.8)
	self:registerRenderStep()
end

function CodeEditor:cursorPosition()
	local now = os.clock()
	if self._cursorCache ~= nil and self._cursorAt ~= nil and now - self._cursorAt < 0.1 then
		return self._cursorCache
	end
	local value = self.TextBox.CursorPosition
	self._cursorCache = value
	self._cursorAt = now
	return value
end

function CodeEditor:invalidateCursor()
	self._cursorCache = nil
	self._cursorAt = nil
	self._selCacheAt = nil
end

function CodeEditor:getSelection()
	local box = self.TextBox
	local cursor = math.max(self:cursorPosition() or 1, 1)
	local now = os.clock()
	if self._selCacheAt ~= nil and now - self._selCacheAt < 0.1 then
		return self._selFirst, self._selFinish, self._selHas
	end

	local first, finish, hasSelection
	local selectedText = box.SelectedText

	if type(selectedText) ~= "string" or selectedText == "" then
		first, finish, hasSelection = cursor, cursor, false
	else
		local startPos = box.SelectionStart
		local endPos = box.SelectionEnd

		if
			type(startPos) ~= "number"
			or type(endPos) ~= "number"
			or startPos < 0
			or endPos < 0
			or startPos == endPos
		then
			first, finish, hasSelection = cursor, cursor, false
		else
			first = math.min(startPos, endPos) + 1 - SELECTION_BASE
			finish = math.max(startPos, endPos) + 1 - SELECTION_BASE
			hasSelection = true
		end
	end

	self._selFirst = first
	self._selFinish = finish
	self._selHas = hasSelection
	self._selCacheAt = now

	return first, finish, hasSelection
end

function CodeEditor:setSelection(first, finish)
	local box = self.TextBox

	if first == finish then
		box.CursorPosition = first
		self:invalidateCursor()

		return
	end

	box.SelectionStart = first - 1 + SELECTION_BASE
	box.SelectionEnd = finish - 1 + SELECTION_BASE
	self:invalidateCursor()
end

function CodeEditor:isScriptInstance(instance)
	return instance ~= nil and Languages.forInstance(instance) ~= nil
end

function CodeEditor:isLuauDocument()
	return self.activeDocument ~= nil and self.activeDocument.language.luau == true
end

function CodeEditor:monacoActive()
	if self._monacoActive == nil then
		local ok, renderer = pcall(function()
			return game:GetService("HTMLRenderer")
		end)
		self._monacoActive = ok and renderer ~= nil and renderer.IsSupported == true
	end

	return self._monacoActive
end

function CodeEditor:tabWidthFor(name)
	local textSize = TextService:GetTextSize(name, fontSize("small"), TAB_FONT, Vector2.new(10000, 10000))

	return math.clamp(math.ceil(textSize.X) + 52, TAB_MIN_WIDTH, TAB_MAX_WIDTH)
end

function CodeEditor:commitDocument(document)
	if document.folds ~= nil and #document.folds > 0 then
		self:unfoldAllFolds(document)
	end

	if document.committed == document.source then
		return
	end

	if document.path ~= nil then
		document.commitSerial = (document.commitSerial or 0) + 1
		if document.fileCommitInFlight then
			document.fileCommitPending = true
			return
		end

		document.fileCommitInFlight = true
		local after = document.source
		task.spawn(function()
			local ok, before, written, version = pcall(function()
				local diskSource = filesystemRequest("ReadFile", document.path)
				if document.committed ~= nil and diskSource ~= document.committed then
					return diskSource, false, nil
				end
				local saved = filesystemRequest("WriteFile", document.path, "", after)
				local nextVersion = saved and filesystemRequest("GetFileVersion", document.path) or nil
				return diskSource, saved, nextVersion
			end)

			document.fileCommitInFlight = false
			if ok and written then
				document.committed = after
				document.fileVersion = type(version) == "string" and version or nil
				if document.notifyOnSave then
					document.notifyOnSave = nil
					self:notify("Saved " .. document.name)
				end
				if type(before) == "string" and before ~= after and not UI.history.isReplaying() then
					local function restore(expected, source)
						task.spawn(function()
							local restoreOK, restoreError = pcall(function()
								local current = filesystemRequest("ReadFile", document.path)
							if current ~= expected then
								error("Cannot restore source: file changed outside the editor")
							end
							if not filesystemRequest("WriteFile", document.path, "", source) then
								error("Cannot restore source: file write failed")
							end
							document.fileVersion = filesystemRequest("GetFileVersion", document.path)
							document.committed = source
							document.source = source
							if self.activeDocument == document and not self.destroyed then
								self.TextBox.Text = source
								self.lastText = source
								self:refreshDiagnostics()
							end
						end)
						if not restoreOK then
							self:notify(tostring(restoreError), 5)
						end
					end)
					end
					UI.history.record("Edit file " .. document.name, function()
						restore(after, before)
					end, function()
						restore(before, after)
					end, document)
				end
			elseif ok and before ~= document.committed then
				document.notifyOnSave = nil
				self:notify("The source file changed on disk.", 5)
			elseif not ok then
				document.notifyOnSave = nil
				self:notify("Could not save " .. document.name .. ": " .. tostring(before), 5)
			else
				document.notifyOnSave = nil
				self:notify("Could not save " .. document.name, 5)
			end

			if document.fileCommitPending then
				document.fileCommitPending = nil
				self:commitDocument(document)
			end
		end)

		return
	end

	local instance = document.instance

	if instance == nil or not UI.isAlive(instance) then
		return
	end

	local before
	local okBefore, previousSource = pcall(function()
		return instance.Source
	end)
	if okBefore then
		before = previousSource
	end
	local after = document.source
	local ok = pcall(function()
		instance.Source = after
	end)

	if ok then
		document.committed = after
		if before ~= nil and before ~= after and not UI.history.isReplaying() then
			local function restore(source)
				instance.Source = source
				document.committed = source
				document.source = source
				if self.activeDocument == document and not self.destroyed then
					self.TextBox.Text = source
					self.lastText = source
					self:refreshDiagnostics()
				end
			end
			UI.history.record("Edit script " .. document.name, function()
				restore(before)
			end, function()
				restore(after)
			end, document)
		end
	end
end

function CodeEditor:scheduleCommit(document)
	document.commitSerial = (document.commitSerial or 0) + 1

	local serial = document.commitSerial

	task.delay(COMMIT_DELAY, function()
		if not self.destroyed and document.commitSerial == serial then
			self:commitDocument(document)
		end
	end)
end

local function mapTidyPosition(text, stageOne, position)
	local characterCount = utf8.len(text) or #text
	position = math.clamp(math.floor(tonumber(position) or 1), 1, characterCount + 1)

	local byteOffset = utf8.offset(text, position) or (#text + 1)
	local prefix = string.sub(text, 1, byteOffset - 1)
	prefix = string.gsub(prefix, "[ \t]+(\r?\n)", "%1")
	prefix = string.gsub(prefix, "[ \t]+$", "")
	local prefixLength = utf8.len(prefix) or #prefix

	local trailingNewlines = 0
	for index = #stageOne, 1, -1 do
		if string.sub(stageOne, index, index) ~= "\n" then
			break
		end
		trailingNewlines += 1
	end

	if trailingNewlines > 0 then
		local beforeTrailing = string.sub(stageOne, 1, #stageOne - trailingNewlines)
		local beforeLength = utf8.len(beforeTrailing) or #beforeTrailing
		if beforeLength == 0 then
			return 1
		end
		if prefixLength > beforeLength then
			return beforeLength + 2
		end
	end

	return prefixLength + 1
end

function CodeEditor:tidyForSave()
	local box = self.TextBox
	local text = box.Text

	local stageOne = string.gsub(text, "[ \t]+(\r?\n)", "%1")
	stageOne = string.gsub(stageOne, "[ \t]+$", "")
	local cleaned = string.gsub(stageOne, "\n+$", "")

	if cleaned ~= "" then
		cleaned ..= "\n"
	end

	if cleaned == text then
		return
	end

	local cursor = box.CursorPosition or 1
	local selectionStart = box.SelectionStart
	local selectionEnd = box.SelectionEnd
	local hasSelection = type(selectionStart) == "number"
		and type(selectionEnd) == "number"
		and selectionStart >= 0
		and selectionEnd >= 0
		and selectionStart ~= selectionEnd

	local selectionAnchor, selectionActive
	if hasSelection then
		if cursor <= selectionStart then
			selectionAnchor, selectionActive = selectionEnd, selectionStart
		else
			selectionAnchor, selectionActive = selectionStart, selectionEnd
		end
	end

	box:ReplaceRange(1, #text + 1, cleaned)

	if hasSelection then
		local anchor = mapTidyPosition(text, stageOne, selectionAnchor)
		local active = mapTidyPosition(text, stageOne, selectionActive)
		if anchor ~= active then
			box.SelectionStart = anchor
			box.SelectionEnd = active
		else
			box.CursorPosition = active
		end
	else
		box.CursorPosition = mapTidyPosition(text, stageOne, cursor)
	end
end

function CodeEditor:saveActive()
	local document = self.activeDocument

	if document == nil then
		return
	end

	if Preferences.get("formatOnSave") then
		self:tidyForSave()
	end

	document.source = self.TextBox.Text
	document.committed = nil

	if document.path ~= nil then
		document.notifyOnSave = true
	end
	self:commitDocument(document)
	if document.path == nil then
		self:notify("Saved " .. document.name)
	end
	self:invalidateCursor()
end

function CodeEditor:hasDocument()
	return self.activeDocument ~= nil
end

function CodeEditor:rebuildTabs()
	UI.clear(self.TabStrip)

	local x = 0
	local activeX, activeWidth = 0, 0

	for _, document in ipairs(self.documents) do
		local isActive = document == self.activeDocument
		local background = isActive and C("surfaceAlt") or C("panel")

		local width = self:tabWidthFor(document.name)

		local tab, _, record = UI.button(
			self.TabStrip,
			"",
			UDim2.fromOffset(x, 0),
			UDim2.fromOffset(width, TAB_STRIP_HEIGHT),
			function()
				self:focusDocument(document)
			end,
			{
				color = background,
				hoverColor = C("hover"),
				textColor = C("subtext"),
				radius = 0,
				border = false,
			}
		)

		document.tab = tab
		document.tabRecord = record
		document.tabWidth = width

		document.tabLabel = UI.label(
			tab,
			document.name,
			UDim2.fromOffset(10, 6),
			UDim2.new(1, -TAB_CLOSE_SIZE - 16, 0, 14),
			fontSize("small"),
			isActive and C("text") or C("subtext")
		)

		pcall(function()
			document.tabLabel.TextTruncate = Enum.TextTruncate.AtEnd
		end)

		UI.iconButton(
			tab,
			"builtin://global-icons/x.svg",
			UDim2.new(1, -TAB_CLOSE_SIZE - 4, 0.5, -math.floor(TAB_CLOSE_SIZE / 2)),
			UDim2.fromOffset(TAB_CLOSE_SIZE, TAB_CLOSE_SIZE),
			function()
				self:closeDocument(document)
			end,
			{
				color = background,
				hoverColor = C("error"),
				radius = 0,
				border = false,
				iconSize = 10,
			}
		)

		if isActive then
			UI.frame(tab, UDim2.new(0, 0, 1, -2), UDim2.new(1, 0, 0, 2), C("accent"), 0)

			activeX, activeWidth = x, width
		end

		x += width
	end

	self.TabStrip.CanvasSize = UDim2.fromOffset(x, 0)

	UI.separator(self.TabStrip, UDim2.new(0, 0, 1, -1), UDim2.new(1, 0, 0, 1), C("border"))

	pcall(function()
		local viewWidth = self.TabStrip.AbsoluteSize.X
		local position = self.TabStrip.CanvasPosition.X

		if viewWidth > 0 then
			if activeX < position then
				position = activeX
			elseif activeX + activeWidth > position + viewWidth then
				position = activeX + activeWidth - viewWidth
			end

			self.TabStrip.CanvasPosition = Vector2.new(math.max(position, 0), 0)
		end
	end)
end

function CodeEditor:refreshMonacoTheme()
	if not self:monacoActive() or not UI.isAlive(self.TextBox) then
		return
	end

	local theme = buildMonacoTheme()
	local font = theme.font
	local family = font.family
	if type(family) == "string" then
		if family:sub(1, 10) == "builtin://" then
			self.monacoFontSource = family
			self.monacoFontURL = family:sub(11)
		elseif self.monacoFontSource ~= family and self.monacoFontLoadPending ~= family then
			self.monacoFontLoadPending = family
			task.spawn(function()
				local readOK, fontData = pcall(function()
					return filesystemRequest("ReadFile", family)
				end)
				if self.destroyed or self.monacoFontLoadPending ~= family then
					return
				end
				self.monacoFontLoadPending = nil
				if readOK and type(fontData) == "string" and #fontData > 0 and #fontData <= 16 * 1024 * 1024 then
					local extension = family:lower():sub(-4) == ".otf" and "otf" or "ttf"
					local registered, url = pcall(function()
						return self.TextBox:SetEditorFont(fontData, extension)
					end)
					self.monacoFontSource = family
					self.monacoFontURL = registered and type(url) == "string"
						and url or "fonts/JetBrainsMono-Regular.ttf"
				else
					self.monacoFontSource = family
					self.monacoFontURL = "fonts/JetBrainsMono-Regular.ttf"
				end
				self:refreshMonacoTheme()
			end)
		end
	end
	font.url = self.monacoFontURL or "fonts/JetBrainsMono-Regular.ttf"

	local encodedOK, encoded = pcall(function()
		return HttpService:JSONEncode(theme)
	end)
	if not encodedOK or type(encoded) ~= "string" or #encoded > 64 * 1024 then
		return
	end
	if encoded == self.monacoThemeJSON then
		return
	end

	local applied = pcall(function()
		self.TextBox:SetEditorTheme(encoded)
	end)
	if applied then
		self.monacoThemeJSON = encoded
	end
end

function CodeEditor:refreshMonacoSymbols(force)
	if not self:monacoActive() or not UI.isAlive(self.TextBox) then
		return
	end

	local now = os.clock()
	if not force and now - (self.monacoSymbolsAt or 0) < 5 then
		return
	end
	if self.monacoSymbolsInFlight then
		return
	end
	self.monacoSymbolsAt = now
	self.monacoSymbolsInFlight = true

	task.spawn(function()
		local ok, symbols, signature = pcall(collectMonacoSymbols)
		self.monacoSymbolsInFlight = false
		if not ok then
			warn("Collecting script editor symbols failed: " .. tostring(symbols))
			return
		end
		if self.destroyed or not UI.isAlive(self.TextBox) or signature == self.monacoSymbolsSignature then
			return
		end

		local encodedOK, encoded = pcall(function()
			return HttpService:JSONEncode(symbols)
		end)
		if not encodedOK or type(encoded) ~= "string" or #encoded > 1024 * 1024 then
			return
		end

		local applied = pcall(function()
			self.TextBox:SetEditorSymbols(encoded)
		end)
		if applied then
			self.monacoSymbolsSignature = signature
		end
	end)
end

function CodeEditor:loadDocument(document)
	self.activeDocument = document
	if type(self.TextBox.SetEditorLanguage) == "function" then
		self.TextBox:SetEditorLanguage(document.language.monaco or "plaintext")
	end
	self:refreshMonacoTheme()
	self:refreshMonacoSymbols(true)

	if self.highlightedLanguage ~= document.language then
		Languages.apply(self.Highlighter, document.language)
		self.highlightedLanguage = document.language
	end
	self.statusText = nil
	self.lastDiagnosedSource = nil
	self.pendingCloser = nil
	self.suppressTextSync = true
	self.TextBox.Text = document.source
	self.suppressTextSync = false
	self.lastText = document.source

	if document.cursor ~= nil and document.cursor >= 1 then
		pcall(function()
			self.TextBox.CursorPosition = math.min(document.cursor, #document.source + 1)
		end)
	end
	pcall(function()
		self.TextBox.ScrollX = math.max(tonumber(document.scrollX) or 0, 0)
		self.TextBox.ScrollY = math.max(tonumber(document.scrollY) or 0, 0)
	end)
	self:invalidateCursor()

	self:dismissSuggestions()
	self:refreshDiagnostics()
	self:updateShaderStatus(document)

	if self.findVisible then
		self:scanFindMatches()
		self:updateFindCount()
	end

	self:refreshFoldScan(document, true)
	self:rebuildTabs()
	self:updateVisibility()
end

function CodeEditor:focusDocument(document)
	if document == nil or document == self.activeDocument then
		return
	end

	if self.activeDocument ~= nil then
		self:unfoldAllFolds(self.activeDocument)
		self.activeDocument.source = self.TextBox.Text
		self.activeDocument.cursor = self.TextBox.CursorPosition
		pcall(function()
			self.activeDocument.scrollX = self.TextBox.ScrollX
			self.activeDocument.scrollY = self.TextBox.ScrollY
		end)

		self:commitDocument(self.activeDocument)
	end

	self:loadDocument(document)
end

function CodeEditor:cycleDocument(direction)
	local count = #self.documents

	if count < 2 or self.activeDocument == nil then
		return
	end

	local index = table.find(self.documents, self.activeDocument) or 1
	local nextIndex = (index - 1 + direction) % count + 1

	self:focusDocument(self.documents[nextIndex])
	self.TextBox:CaptureFocus()
end

function CodeEditor:closeDocument(document, silent)
	if document == nil then
		return
	end

	local index = table.find(self.documents, document)

	if index == nil then
		return
	end

	local wasActive = document == self.activeDocument

	if wasActive then
		self:unfoldAllFolds(document)
		document.source = self.TextBox.Text
	end

	self:commitDocument(document)

	if not silent then
		table.insert(self.closedStack, { instance = document.instance, path = document.path, name = document.name })

		if #self.closedStack > MAX_CLOSED_TABS then
			table.remove(self.closedStack, 1)
		end
	end

	if document.instance ~= nil then
		self.documentByInstance[document.instance] = nil
	end

	if document.path ~= nil then
		self.documentByPath[document.path] = nil
	end

	table.remove(self.documents, index)

	if wasActive then
		self.activeDocument = nil

		local neighbour = self.documents[index] or self.documents[index - 1]

		if neighbour ~= nil then
			self:loadDocument(neighbour)
		else
			self.suppressTextSync = true
			self.TextBox.Text = ""
			self.suppressTextSync = false

			self.TextBox:ClearDiagnostics()
			self.currentDiagnostic = nil
			self:hideDiagnosticPopup()

			self:dismissSuggestions()

			if self.findVisible then
				self:closeFind(true)
			end

			if self.goToVisible then
				self:closeGoTo(true)
			end

			self:rebuildTabs()
			self:updateVisibility()
		end
	else
		self:rebuildTabs()
	end
end

function CodeEditor:reopenClosed()
	while #self.closedStack > 0 do
		local entry = table.remove(self.closedStack)

		if entry.path ~= nil then
			self:OpenFile(entry.path, entry.name)

			return true
		elseif entry.instance ~= nil and UI.isAlive(entry.instance) then
			self:OpenScript(entry.instance)

			return true
		end
	end

	self:notify("No recently closed tabs")

	return false
end

function CodeEditor:OpenScript(instance, line)
	if not self:isScriptInstance(instance) then
		return
	end

	local document = self.documentByInstance[instance]

	if document == nil then
		local source = ""
		local ok, value = pcall(function()
			return instance.Source
		end)

		if ok and type(value) == "string" then
			source = value
		end

		document = {
			instance = instance,
			language = Languages.forInstance(instance),
			name = instance.Name,
			source = source,
			committed = source,
		}

		table.insert(self.documents, document)
		self.documentByInstance[instance] = document
	end

	self:focusDocument(document)

	if line ~= nil then
		self:GoToLine(line)
	end
end

function CodeEditor:OpenFile(path, name, line)
	if type(path) ~= "string" then
		return
	end

	if name == nil or name == "" then
		name = path:match("[^/\\]+$") or path
	end

	local document = self.documentByPath[path]

	if document == nil then
		document = {
			path = path,
			language = Languages.forFile(path),
			name = name,
			source = "",
			committed = "",
			loading = true,
		}

		table.insert(self.documents, document)
		self.documentByPath[path] = document
		task.spawn(function()
			local loadOK, source, version = pcall(function()
				local contents = filesystemRequest("ReadFile", path)
				local fileVersion = filesystemRequest("GetFileVersion", path)
				return contents, fileVersion
			end)
			if self.documentByPath[path] ~= document then
				return
			end
			document.loading = false
			if not loadOK or type(source) ~= "string" then
				self:notify("Could not open " .. name, 5)
				return
			end
			document.source = source
			document.committed = source
			document.fileVersion = type(version) == "string" and version or nil
			if document == self.activeDocument and not self.destroyed then
				self:loadDocument(document)
			end
		end)
	end

	self:focusDocument(document)

	if document.loading then
		document.pendingLine = line
		pcall(function() self.TextBox.TextEditable = false end)
	elseif line ~= nil then
		self:GoToLine(line)
	end
end

function CodeEditor:CloseFile(path)
	self:closeDocument(self.documentByPath[path])
end

function CodeEditor:IsFileOpen(path)
	return self.documentByPath[path] ~= nil
end

function CodeEditor:CloseScript(instance)
	self:closeDocument(self.documentByInstance[instance])
end

function CodeEditor:CloseAllScripts()
	local snapshot = table.clone(self.documents)

	for _, document in ipairs(snapshot) do
		self:closeDocument(document)
	end
end

function CodeEditor:IsScriptOpen(instance)
	return self.documentByInstance[instance] ~= nil
end

function CodeEditor:OpenScriptCount()
	return #self.documents
end

function CodeEditor:ActiveScript()
	return self.activeDocument and self.activeDocument.instance or nil
end

function CodeEditor:GetSource()
	if self.activeDocument ~= nil then
		return self.activeDocument.source
	end

	return self.TextBox.Text
end

function CodeEditor:updateVisibility()
	self:registerRenderStep()
	local has = self:hasDocument()

	self.TextBox.Visible = has
	self.TabStrip.Visible = #self.documents > 0
	self.StatusBar.Visible = has and Preferences.get("showStatusBar")
	self.TextBox.Size = UDim2.new(1, 0, 1, -(TAB_STRIP_HEIGHT + (self.StatusBar.Visible and STATUS_HEIGHT or 0)))

	if not has and (self.Popup.Visible or self.Hint.Visible) then
		self:dismissSuggestions()
	end
end

function CodeEditor:activeSource()
	if self.activeDocument ~= nil then
		return self.activeDocument.source
	end

	return self.TextBox.Text
end

function CodeEditor:GoToLine(line, column)
	if not self:hasDocument() then
		return
	end

	local targetLine = math.max(1, math.floor(tonumber(line) or 1))
	local targetColumn = math.max(1, math.floor(tonumber(column) or 1))

	if type(self.TextBox.GoToLine) == "function" then
		self.TextBox:GoToLine(targetLine, targetColumn, 0, true)
	else
		local text = self.TextBox.Text
		local position = positionOfLine(text, targetLine)

		if column ~= nil then
			local _, finish = lineBounds(text, position)

			position = math.min(position + math.max(column - 1, 0), finish)
		end

		self.TextBox.CursorPosition = position
		self.TextBox:CaptureFocus()
	end

	self:invalidateCursor()
end

function CodeEditor:goToDiagnostic()
	if self.shaderError and self.shaderError ~= "" then
		self:showDiagnosticPopup({
			Kind = "Shader compiler",
			Line = 1,
			Column = 1,
			Message = self.shaderError,
			Shader = true,
		})
		self.diagnosticPinned = true
		self.pinnedCursor = self.TextBox.CursorPosition
		return
	end
	local diagnostic = self.currentDiagnostic

	if diagnostic == nil then
		self:notify("No syntax errors")

		return
	end

	self:GoToLine(diagnostic.Line, diagnostic.Column)

	self:showDiagnosticPopup(diagnostic)
	self.diagnosticPinned = true
	self.pinnedCursor = self.TextBox.CursorPosition
end

function CodeEditor:openGoTo()
	if not self:hasDocument() then
		return
	end

	self:closeFind(true)

	self.goToVisible = true
	self.GoTo.Visible = true
	self.goToInput.Text = ""
	self:updateGoToHint()
	self:placeFindWidget()
	self.goToInput:CaptureFocus()
end

function CodeEditor:closeGoTo(skipFocus)
	if not self.goToVisible then
		return
	end

	self.goToVisible = false
	self.GoTo.Visible = false

	if not skipFocus then
		self.TextBox:CaptureFocus()
	end
end

function CodeEditor:updateGoToHint()
	local total = countLines(self.TextBox.Text)
	local requested = tonumber(self.goToInput.Text)

	if requested == nil then
		self.goToHint.Text = "1 - " .. total
	elseif requested < 1 or requested > total then
		self.goToHint.Text = "max " .. total
	else
		self.goToHint.Text = "Line " .. math.floor(requested)
	end
end

function CodeEditor:updateStatus()
	if not self.TextBox.Visible or not self.activeDocument then
		return
	end

	local box = self.TextBox
	local text = self.lastText or box.Text
	local cursor = math.max(self:cursorPosition() or 1, 1)
	local first, finish, hasSelection = self:getSelection()

	if
		text == self.statusText
		and cursor == self.statusCursor
		and first == self.statusFirst
		and finish == self.statusFinish
		and self.currentDiagnostic == self.statusDiagnostic
	then
		return
	end

	if text ~= self.statusText then
		self.statusLines = countLines(text)
	end

	self.statusText = text
	self.statusCursor = cursor
	self.statusFirst = first
	self.statusFinish = finish
	self.statusDiagnostic = self.currentDiagnostic

	local line, column = lineColumn(text, cursor)
	local position = ("Ln %d, Col %d"):format(line, column)

	if hasSelection then
		position ..= (" (%d selected)"):format(finish - first)
	end

	self.StatusPosition.Text = position

	local diagnostic = self.currentDiagnostic
	local info

	if self.shaderError and self.shaderError ~= "" then
		self.diagnosticActive = true
		info = self.activeDocument.language.name .. " · Compiler error"
	elseif diagnostic ~= nil then
		self.diagnosticActive = true
		info = ("%s · Ln %d   %d lines"):format(diagnostic.Kind or "Syntax error", diagnostic.Line, self.statusLines)
	else
		self.diagnosticActive = false
		if self:isLuauDocument() and self.typeCheckUnavailable then
			info = ("Syntax only · type checking unavailable   %d lines"):format(self.statusLines)
		else
			info = self:isLuauDocument() and ("No problems   %d lines"):format(self.statusLines)
				or ("%s   %d lines"):format(self.activeDocument.language.name, self.statusLines)
		end
	end

	self.StatusInfo.Text = info
	self.StatusInfo.TextColor3 = self.diagnosticActive and C("error")
		or (self:isLuauDocument() and self.typeCheckUnavailable and C("warning"))
		or C("subtext")
end

-- Intellisense (editor side) ------------------------------------------------------

function CodeEditor:ensureAliases()
	local text = self.lastText or self.TextBox.Text

	if self.aliasSource ~= text then
		local now = os.clock()
		if self.aliasCache ~= nil and self.aliasBuiltAt ~= nil and now - self.aliasBuiltAt < 3 then
			return self.aliasCache
		end

		self.aliasSource = text
		self.aliasBuiltAt = now
		if #text <= 2000000 then
			self.aliasCache = collectAliases(#text > 250000 and string.sub(text, 1, 250000) or text)
		else
			self.aliasCache = self.aliasCache or {}
		end
	end

	return self.aliasCache
end

function CodeEditor:documentWords()
	local source = self:activeSource()

	if self.wordCacheSource ~= source then
		local now = os.clock()
		if self.wordCache ~= nil and self.wordCacheBuiltAt ~= nil and now - self.wordCacheBuiltAt < 3 then
			return self.wordCache
		end

		self.wordCacheSource = source
		self.wordCacheBuiltAt = now
		if #source <= 2000000 then
			self.wordCache = collectDocumentWords(#source > 250000 and string.sub(source, 1, 250000) or source)
		else
			self.wordCache = self.wordCache or {}
		end
	end

	return self.wordCache
end

-- Describes the expression being typed: its receiver chain, the prefix being completed and the range to replace.
local DIRECTIVES = {
	{ name = "strict", kind = "Keyword", detail = "Strict type checking" },
	{ name = "nonstrict", kind = "Keyword", detail = "Permissive type checking" },
	{ name = "nocheck", kind = "Keyword", detail = "Disable type checking for this file" },
	{ name = "nolint", kind = "Keyword", detail = "Suppress lint warnings, optionally by rule" },
	{ name = "optimize", kind = "Keyword", detail = "Bytecode optimization level 0, 1 or 2" },
	{ name = "native", kind = "Keyword", detail = "Luau native compilation hint" },
}
local OPTIMIZATION_LEVELS = {
	{ name = "0", kind = "Value", detail = "Minimal optimization" },
	{ name = "1", kind = "Value", detail = "Basic optimization" },
	{ name = "2", kind = "Value", detail = "Aggressive optimization" },
}
local lintRuleCandidates

local function directiveAtCursor(text, cursor)
	local first = lineBounds(text, cursor)
	local prefixText = string.sub(text, first, cursor - 1)
	local indent, tail = string.match(prefixText, "^([ \t]*)%-%-!(.*)$")
	if indent == nil then
		return nil
	end
	local marker = first + #indent
	local ok, tokens = pcall(function()
		return LuauService:Tokenize(string.sub(text, 1, cursor - 1))
	end)
	if not ok then
		return nil
	end
	for _, token in ipairs(tokens) do
		if token.Type ~= "Comment" then
			return nil
		end
		if token.Start == marker then
			local name, argument = string.match(tail, "^([%a]+)[ \t]+([%w_]*)$")
			local candidates, prefix = DIRECTIVES, tail
			if name == "optimize" then
				candidates, prefix = OPTIMIZATION_LEVELS, argument
			elseif name == "nolint" then
				if lintRuleCandidates == nil then
					lintRuleCandidates = {}
					local rulesOk, rules = pcall(function()
						return LuauService:GetLintRules()
					end)
					if rulesOk and type(rules) == "table" then
						for _, rule in ipairs(rules) do
							table.insert(lintRuleCandidates, { name = rule, kind = "Keyword", detail = "Lint rule" })
						end
					end
				end
				candidates, prefix = lintRuleCandidates, argument
			elseif string.match(tail, "^[%a]*$") == nil then
				return nil
			end
			local finish = cursor
			while string.match(string.sub(text, finish, finish), "[%w_]") ~= nil do
				finish += 1
			end
			return {
				directives = candidates,
				prefix = prefix,
				range = { start = cursor - #prefix, finish = finish },
			}
		end
	end
	return nil
end

local function isTypePosition(text, position)
	local first = lineBounds(text, position)
	local before = string.sub(text, first, position - 1)
	if string.match(before, "^%s*type%s+[%a_]") or string.match(before, "^%s*export%s+type%s+[%a_]") then
		return true
	end
	if string.match(before, "::[^=]*$") then
		return true
	end
	return string.match(before, "^%s*local%s+[%a_][%w_]*%s*:[^=]*$") ~= nil
		or string.match(before, "%f[%w_]function%f[^%w_].-[:][^=]*$") ~= nil
end

function CodeEditor:callContext(text, cursor)
	if self._callCtxText == text and self._callCtxCursor == cursor then
		return self._callCtxCallee, self._callCtxIndex, self._callCtxOpen
	end
	local callee, index, open = callContextAt(text, cursor)
	self._callCtxText = text
	self._callCtxCursor = cursor
	self._callCtxCallee = callee
	self._callCtxIndex = index
	self._callCtxOpen = open
	return callee, index, open
end

function CodeEditor:chainAtCursor(forced, textParam)
	local text = textParam or self.lastText or self.TextBox.Text
	local cursor = math.max(self:cursorPosition() or 1, 1)

	local finish = cursor

	while finish <= #text and string.match(string.sub(text, finish, finish), "[%w_]") ~= nil do
		finish += 1
	end

	local callee, argument, open = self:callContext(text, cursor)
	if callee == "require" and argument == 0 and self:ensureAliases().require == nil then
		local prefix = string.match(string.sub(text, open + 1, cursor - 1), "^%s*([%w_]*)$")
		if prefix ~= nil then
			return {
				moduleArgument = true,
				prefix = prefix,
				range = { start = cursor - #prefix, finish = finish },
			}
		end
	end

	local start = chainStart(text, cursor)
	local first = lineBounds(text, start)
	local before = string.sub(text, first, start - 1)
	local partial = string.sub(text, start, cursor - 1)
	local cast = string.match(partial, ".*::()")
	local annotation = string.match(partial, "^[%a_][%w_]*:()")
	if cast ~= nil then
		start += cast - 1
	elseif
		annotation ~= nil
		and (
			string.match(before, "^%s*local%s+$")
			or string.match(before, "%f[%w_]function%f[^%w_].*[(,][ \t]*$")
			or isTypePosition(text, start)
		)
	then
		start += annotation - 1
	end
	local typePosition = isTypePosition(text, start)
	local raw = string.sub(text, start, cursor - 1)
	local segments, _, endsWithSeparator = parseChain(raw)

	if segments == nil then
		-- Receiver we can't parse (e.g. `(a + b).`): only complete bare identifiers.
		local before = string.sub(text, 1, cursor - 1)
		local prefix = string.match(before, "[%a_][%w_]*$") or ""
		local preceding = string.sub(before, #before - #prefix, #before - #prefix)

		if preceding == "." or preceding == ":" or (prefix == "" and not forced) then
			return nil
		end

		return {
			segments = {},
			receiverCount = 0,
			prefix = prefix,
			sep = nil,
			range = { start = cursor - #prefix, finish = finish },
		}
	end

	if #segments == 0 then
		if not forced then
			return nil
		end

		return {
			segments = segments,
			receiverCount = 0,
			prefix = "",
			sep = nil,
			range = { start = cursor, finish = cursor },
		}
	end

	if endsWithSeparator then
		return {
			segments = segments,
			receiverCount = #segments,
			typePosition = typePosition,
			prefix = "",
			sep = segments[#segments].sepAfter,
			range = { start = cursor, finish = cursor },
		}
	end

	local last = segments[#segments]

	if last.args ~= nil then
		return nil
	end

	local receiverCount = #segments - 1

	return {
		segments = segments,
		receiverCount = receiverCount,
		typePosition = typePosition,
		prefix = last.name,
		sep = receiverCount > 0 and segments[receiverCount].sepAfter or nil,
		range = { start = cursor - #last.name, finish = finish },
	}
end

function CodeEditor:collectCandidates(chain)
	if chain.directives ~= nil then
		return chain.directives
	end
	if chain.moduleArgument then
		return requireCandidates(chain.prefix, self.activeDocument)
	end
	local aliases = self:ensureAliases()
	local source = self.lastText or self.TextBox.Text

	if chain.receiverCount > 0 then
		local segments = chain.segments
		local methodsOnly = chain.sep == ":"
		local names = {}

		for index = 1, chain.receiverCount do
			if segments[index].args ~= nil then
				names = nil

				break
			end

			names[index] = segments[index].name
		end

		if names ~= nil and aliases[names[1]] == nil then
			local enum = collectEnumMembers(names)

			if enum ~= nil and #enum > 0 then
				return enum
			end

			local static = apiDefinitions().globals[table.concat(names, ".")]
			if static and next(static) then
				local candidates = {}
				for _, entry in pairs(static) do
					table.insert(candidates, entry)
				end
				return methodsOnly and filterMethods(candidates) or candidates
			end
			local builtin = collectBuiltinMembers(table.concat(names, "."))

			if builtin ~= nil then
				return methodsOnly and filterMethods(builtin) or builtin
			end
		end

		local value = evalChain(segments, chain.receiverCount, aliases, self.activeDocument, nil, source)
		if chain.typePosition and getmetatable(value) == ModuleExports then
			return value.types
		end
		local members = valueCandidates(value, methodsOnly, source)

		if members ~= nil and #members > 0 then
			return members
		end

		return self:documentWords()
	end

	local candidates = {}
	if chain.typePosition then
		local types, seen = allTypeCandidates()
		for _, entry in ipairs(loadClasses(source)) do
			if not seen[entry.name] then
				seen[entry.name] = true
				table.insert(types, entry)
			end
		end
		for name in self.TextBox.Text:gmatch("%f[%w_]type%s+([%a_][%w_]*)") do
			if not seen[name] then
				seen[name] = true
				table.insert(types, { name = name, kind = "Type", detail = "Local type" })
			end
		end
		return types
	end

	for _, list in ipairs({ KEYWORDS, GLOBALS, SNIPPET_CANDIDATES }) do
		for _, entry in ipairs(list) do
			table.insert(candidates, entry)
		end
	end

	local firstChar = string.lower(string.sub(chain.prefix, 1, 1))
	for _, word in ipairs(self:documentWords()) do
		if firstChar == "" or string.find(string.lower(word.name), firstChar, 1, true) ~= nil then
			table.insert(candidates, word)
		end
	end

	return candidates
end

-- Monaco closes the suggest list when the cursor moves without typing (a
-- click, arrow keys) and re-checks parameter hints, so a hint never outlives
-- the call it belongs to.
function CodeEditor:followCursorMoves()
	local box = self.TextBox
	local cursor = self:cursorPosition()
	if cursor == self.watchedCursor then
		return
	end
	self.watchedCursor = cursor
	if not self.Hint.Visible and not self.Popup.Visible then
		self.watchedText = nil
		return
	end
	local text = self.lastText or box.Text
	local typed = text ~= self.watchedText
	self.watchedText = text
	if typed or self.applyingSuggestion then
		-- Typing refreshes the list itself; re-check the hint so it closes
		-- once the call's closing bracket is typed.
		if self.Hint.Visible then
			self:renderArgumentHint()
		end
		return
	end
	if self.Popup.Visible then
		self:hideSuggestionList()
	end
	self:renderArgumentHint()
end

function CodeEditor:dismissSuggestions()
	self.suggestions = {}
	self.suggestionIndex = 1
	self.suggestPrefix = nil
	self.suggestRange = nil
	self.suggestionScroll = 0

	if UI.isAlive(self.Popup) then
		self.Popup.Visible = false
	end

	self:dismissArgumentHint()
end

function CodeEditor:hideSuggestionList()
	self.suggestions = {}
	self.suggestionIndex = 1
	self.suggestPrefix = nil
	self.suggestRange = nil
	self.suggestionScroll = 0

	if UI.isAlive(self.Popup) then
		self.Popup.Visible = false
	end
end

function CodeEditor:refreshSuggestions()
	self:updateSuggestionList()

	self:renderArgumentHint()
end

function CodeEditor:updateSuggestionList()
	if not self:isLuauDocument() or not Preferences.get("autocomplete") or self:monacoActive() then
		self.forceSuggest = false
		self:hideSuggestionList()
		return
	end
	local box = self.TextBox
	local text = self.lastText or box.Text
	local cursor = self:cursorPosition() or 1
	local directive = directiveAtCursor(text, cursor)

	local forced = self.forceSuggest

	self.forceSuggest = false

	local stringArgument = self:stringArgumentAt(forced)

	if stringArgument ~= nil then
		self:showStringList(stringArgument)

		return
	end

	if directive == nil and cursor >= 1 and insideCommentOrString(text, cursor) then
		self:dismissSuggestions()

		return
	end

	local chain = directive or self:chainAtCursor(forced, text)

	if chain == nil then
		self:dismissSuggestions()

		return
	end

	-- Avoid covering the code for every one-letter identifier. Member access
	-- (game.|) and explicitly requested completions still open immediately.
	if
		not forced
		and directive == nil
		and not chain.moduleArgument
		and (chain.receiverCount or 0) == 0
		and #chain.prefix < 2
	then
		self:dismissSuggestions()
		return
	end

	local ranked = {}

	for _, candidate in ipairs(self:collectCandidates(chain)) do
		local skip = candidate.kind == "Local" and candidate.name == chain.prefix
		local score, matches
		if not skip then
			score, matches = scoreMatch(candidate.name, chain.prefix)
		end

		if score ~= nil then
			table.insert(ranked, {
				name = candidate.name,
				kind = candidate.kind,
				detail = candidate.detail,
				snippet = candidate.snippet,
				insert = candidate.insert,
				params = candidate.params,
				deprecated = candidate.deprecated,
				matches = matches,
				score = score + (candidate.snippet and 0.5 or 0) + (candidate.deprecated and 0.25 or 0),
				quote = false,
			})
		end
	end

	if not forced and #ranked == 1 and ranked[1].name == chain.prefix and ranked[1].insert == nil then
		self:dismissSuggestions()

		return
	end

	self:showRanked(ranked, chain.prefix, chain.range)
end

function CodeEditor:showRanked(ranked, prefix, range)
	if #ranked == 0 then
		self:dismissSuggestions()

		return
	end

	local usage = self.usage

	table.sort(ranked, function(a, b)
		if a.score ~= b.score then
			return a.score < b.score
		end

		local usageA = usage[a.name] or 0
		local usageB = usage[b.name] or 0

		if usageA ~= usageB then
			return usageA > usageB
		end

		return string.lower(a.name) < string.lower(b.name)
	end)

	self.suggestions = ranked
	self.suggestPrefix = prefix
	self.suggestRange = range
	self.suggestionIndex = 1
	self.suggestionScroll = 0

	self:renderSuggestions()
end

-- Detects a string-literal argument that has a known completion source, e.g. GetService("|"), Instance.new("|").
function CodeEditor:stringArgumentAt(forced)
	local text = self.lastText or self.TextBox.Text
	local cursor = math.max(self:cursorPosition() or 1, 1)
	local callee, index, open = self:callContext(text, cursor)

	if callee == nil or index ~= 0 then
		return nil
	end

	local segments, _, endsWithSeparator = parseChain(callee)

	if segments == nil or endsWithSeparator or #segments == 0 then
		return nil
	end

	local method = segments[#segments].name
	local provider = STRING_ARGUMENTS[method]

	if provider == nil then
		return nil
	end

	if method == "new" and not (#segments == 2 and segments[1].name == "Instance") then
		return nil
	end

	local raw = string.sub(text, open + 1, cursor - 1)
	local lead, quote, typed = string.match(raw, "^(%s*)([\"']?)(.*)$")

	if string.find(typed, "[\"'\\]") ~= nil then
		return nil
	end

	-- Only pop up inside a quote (or when explicitly requested) so Enter isn't hijacked while typing variables.
	if quote == "" and not forced then
		return nil
	end

	local finish = cursor
	local hasClose = false

	if quote ~= "" then
		while finish <= #text do
			local character = string.sub(text, finish, finish)

			if character == quote then
				hasClose = true

				break
			end

			if character == "\n" or character == ")" or character == "," then
				break
			end

			finish += 1
		end
	end

	return {
		provider = provider,
		segments = segments,
		prefix = typed,
		start = open + 1 + #lead + #quote,
		finish = finish,
		quote = quote,
		hasClose = hasClose,
	}
end

function CodeEditor:showStringList(info)
	local candidates =
		stringCandidates(info, self:ensureAliases(), self.activeDocument, self.lastText or self.TextBox.Text)
	local ranked = {}

	for _, candidate in ipairs(candidates or {}) do
		local score, matches = scoreMatch(candidate.name, info.prefix)

		if score ~= nil then
			table.insert(ranked, {
				name = candidate.name,
				kind = candidate.kind,
				detail = candidate.detail,
				deprecated = candidate.deprecated,
				matches = matches,
				score = score + (candidate.deprecated and 0.25 or 0),
				quote = info.quote == "",
				needsClose = (info.quote ~= "" and not info.hasClose) and info.quote or nil,
			})
		end
	end

	self:showRanked(ranked, info.prefix, { start = info.start, finish = info.finish })
end

function CodeEditor:visibleRowCount()
	return math.min(#self.suggestions, SUGGEST_MAX_ROWS)
end

function CodeEditor:scrollToSelection()
	local total = #self.suggestions
	local visible = self:visibleRowCount()

	if self.suggestionIndex < self.suggestionScroll + 1 then
		self.suggestionScroll = self.suggestionIndex - 1
	elseif self.suggestionIndex > self.suggestionScroll + visible then
		self.suggestionScroll = self.suggestionIndex - visible
	end

	self.suggestionScroll = math.clamp(self.suggestionScroll, 0, math.max(total - visible, 0))
end

function CodeEditor:moveSuggestion(delta)
	local count = #self.suggestions

	if count == 0 then
		return
	end

	self.suggestionIndex = ((self.suggestionIndex - 1 + delta) % count) + 1

	self:scrollToSelection()
	self:renderSuggestions()
end

function CodeEditor:updateTargets()
	local anchor = self.TextBox.CaretScreenPosition or Vector2.new(0, 0)
	local rect = self:viewportRect()
	local viewLeft = rect ~= nil and rect.x or 8
	local viewTop = rect ~= nil and rect.y or 8
	local viewRight = rect ~= nil and rect.right or workspace:GetWindowDimensions().X
	local viewBottom = rect ~= nil and rect.bottom or workspace:GetWindowDimensions().Y

	local popupHeight = self.popupSize.Y
	local hintVisible = self.Hint.Visible
	local diagnostic = self.diagnosticBounds
	if diagnostic ~= nil and self.Popup.Visible then
		local y = diagnostic.bottom + 3
		local x = math.clamp(diagnostic.x, viewLeft, math.max(viewLeft, viewRight - SUGGEST_WIDTH - 8))
		self.popupTarget = Vector2.new(x, y)
		local hintY = y + popupHeight + 4
		if hintVisible and hintY + self.hintHeight > viewBottom - 8 then
			hintY = diagnostic.y - self.hintHeight - 4
			if hintY < viewTop + 8 then
				self.Hint.Visible = false
			end
		end
		self.hintTarget = Vector2.new(x, hintY)
		return
	end

	local stack = hintVisible and (self.hintHeight + 4) or 0

	local y = anchor.Y + SUGGEST_LINE_HEIGHT

	if y + popupHeight > viewBottom - 8 then
		y = math.max(viewTop + 8, anchor.Y - popupHeight - 4 - stack)
	end

	local x = math.clamp(anchor.X, viewLeft, math.max(viewLeft, viewRight - self.popupSize.X - 8))

	self.popupTarget = Vector2.new(x, y)

	local hintY = hintVisible and (y - self.hintHeight - 4) or math.max(viewTop + 8, anchor.Y - self.hintHeight - 4)

	self.hintTarget =
		Vector2.new(x, math.clamp(hintY, viewTop + 8, math.max(viewTop + 8, viewBottom - self.hintHeight - 8)))
end

function CodeEditor:renderArgumentHint()
	if not self:isLuauDocument() or not Preferences.get("parameterHints") or self:monacoActive() then
		self:dismissArgumentHint()
		return
	end
	local callee, index = self:callContext(self.lastText or self.TextBox.Text, self:cursorPosition())

	if callee == nil then
		self:dismissArgumentHint()

		return
	end

	local aliases = self:ensureAliases()
	local hintKey = callee .. "\0" .. index .. "\0" .. tostring(aliases)
	if hintKey == self.hintKey and self.Hint.Visible then
		return
	end

	local params, returns = lookupSignature(callee, aliases, self.activeDocument, self.lastText or self.TextBox.Text)

	if params == nil then
		self:dismissArgumentHint()

		return
	end

	local current = params[index + 1]

	if #params > 0 and params[#params] ~= "..." and current == nil then
		self:dismissArgumentHint()

		return
	end

	if current == nil and #params > 0 and params[#params] == "..." then
		current = "..."
	end

	self.hintKey = hintKey

	self.hintHeight = SUGGEST_ROW_HEIGHT + SUGGEST_PADDING

	self.Hint.Size = UDim2.fromOffset(SUGGEST_WIDTH, self.hintHeight)

	UI.clear(self.HintContent)

	local padding = math.floor(SUGGEST_PADDING / 2)
	local display = string.match(callee, "[%w_]+[%.:][%w_]+$") or string.match(callee, "[%w_]+$") or callee

	if current ~= nil then
		local currentLabel = UI.label(
			self.HintContent,
			current,
			UDim2.fromOffset(8, padding + 1),
			UDim2.fromOffset(112, SUGGEST_ROW_HEIGHT - 2),
			fontSize("small"),
			C("accent")
		)

		pcall(function()
			currentLabel.TextTruncate = Enum.TextTruncate.AtEnd
		end)
	end

	local signatureX = current and 124 or 8

	local signatureLabel = UI.label(
		self.HintContent,
		display .. "(" .. table.concat(params, ", ") .. ")" .. (returns and (" -> " .. returns) or ""),
		UDim2.fromOffset(signatureX, padding + 1),
		UDim2.new(1, -(signatureX + 6), 1, -padding - 2),
		fontSize("caption"),
		C("subtext")
	)

	pcall(function()
		signatureLabel.TextTruncate = Enum.TextTruncate.AtEnd
	end)

	self.hintSignature = callee

	if not self.Hint.Visible then
		self.hintPlaced = false
	end

	self.Hint.Visible = true
end

function CodeEditor:dismissArgumentHint()
	self.hintSignature = nil
	self.hintKey = nil

	if UI.isAlive(self.Hint) then
		self.Hint.Visible = false
	end
end

function CodeEditor:renderSuggestions()
	local count = self:visibleRowCount()

	if count == 0 then
		self:dismissSuggestions()

		return
	end

	self:scrollToSelection()

	local details = self.suggestDetailsOpen == true
	local width = SUGGEST_WIDTH + (details and SUGGEST_DETAILS_WIDTH or 0)
	local height = count * SUGGEST_ROW_HEIGHT + SUGGEST_PADDING * 2
	if details then
		height = math.max(height, 5 * SUGGEST_ROW_HEIGHT + SUGGEST_PADDING * 2)
	end

	self.Popup.Size = UDim2.fromOffset(width, height)
	self.popupSize = Vector2.new(width, height)

	if not self.Popup.Visible then
		self.popupPlaced = false
	end

	self.Popup.Visible = true

	if self.suggestPool == nil then
		self.suggestPool = {}
	end

	local first = self.suggestionScroll
	local highlight = colorHex(C("accent"))
	local rowWidth = SUGGEST_WIDTH - SUGGEST_PADDING * 2
	local labelX = SUGGEST_ICON_SIZE + 12

	self.rows = {}

	for offset = 0, count - 1 do
		local index = first + offset + 1
		local suggestion = self.suggestions[index]
		local isSelected = index == self.suggestionIndex

		local slot = self.suggestPool[offset + 1]
		if slot == nil then
			slot = { index = index }
			local row, _, record = UI.button(
				self.PopupRows,
				"",
				UDim2.fromOffset(SUGGEST_PADDING, SUGGEST_PADDING + offset * SUGGEST_ROW_HEIGHT),
				UDim2.fromOffset(rowWidth, SUGGEST_ROW_HEIGHT),
				function()
					self:acceptSuggestion(slot.index)
				end,
				{
					color = C("surface"),
					hoverColor = C("selectionHover"),
					radius = cornerRadius("xs"),
					border = false,
					selectable = false,
				}
			)
			slot.row = row
			slot.record = record
			slot.icon = UI.image(
				row,
				iconRoot .. "codicon-symbol-misc.svg",
				UDim2.fromOffset(5, math.floor((SUGGEST_ROW_HEIGHT - SUGGEST_ICON_SIZE) / 2)),
				UDim2.fromOffset(SUGGEST_ICON_SIZE, SUGGEST_ICON_SIZE)
			)
			slot.label = UI.label(
				row,
				"",
				UDim2.fromOffset(labelX, 2),
				UDim2.fromOffset(rowWidth - labelX - 6, SUGGEST_ROW_HEIGHT - 4),
				fontSize("small"),
				C("text")
			)
			pcall(function()
				slot.label.RichText = true
			end)
			slot.detailLabel = UI.label(
				row,
				"",
				UDim2.fromOffset(rowWidth - SUGGEST_DETAIL_WIDTH - 22, 2),
				UDim2.fromOffset(SUGGEST_DETAIL_WIDTH, SUGGEST_ROW_HEIGHT - 4),
				fontSize("caption"),
				C("muted")
			)
			pcall(function()
				slot.detailLabel.TextXAlignment = Enum.TextXAlignment.Right
				slot.detailLabel.TextTruncate = Enum.TextTruncate.AtEnd
			end)
			slot.detailLabel.Visible = false
			slot.chevron = UI.image(
				row,
				iconRoot .. "codicon-chevron-right.svg",
				UDim2.fromOffset(rowWidth - 18, math.floor((SUGGEST_ROW_HEIGHT - 14) / 2)),
				UDim2.fromOffset(14, 14)
			)
			slot.chevron.ImageColor3 = C("subtext")
			slot.chevron.Visible = false
			table.insert(self.suggestPool, slot)
		end

		slot.index = index
		slot.row.Visible = true
		slot.row.Position = UDim2.fromOffset(SUGGEST_PADDING, SUGGEST_PADDING + offset * SUGGEST_ROW_HEIGHT)
		slot.row.Size = UDim2.fromOffset(rowWidth, SUGGEST_ROW_HEIGHT)
		slot.record.defaultColor = isSelected and C("selection") or C("surface")
		UI.setButtonState(slot.record, isSelected and "selected" or nil)

		slot.icon.Image = iconRoot .. (KIND_ICONS[suggestion.kind] or "codicon-symbol-misc.svg")
		slot.icon.ImageColor3 = kindIconColor(suggestion.kind)

		local showDetail = isSelected and not details
		local reserve = showDetail and (SUGGEST_DETAIL_WIDTH + 24) or 6
		local text = highlightMatches(suggestion.name, suggestion.matches, highlight)
		if suggestion.deprecated then
			text = "<s>" .. text .. "</s>"
		end

		slot.label.Text = text
		slot.label.TextColor3 = suggestion.deprecated and C("muted") or C("text")
		slot.label.Size = UDim2.fromOffset(rowWidth - labelX - reserve, SUGGEST_ROW_HEIGHT - 4)

		slot.detailLabel.Visible = showDetail
		slot.chevron.Visible = showDetail
		if showDetail then
			slot.detailLabel.Text = (suggestion.deprecated and "deprecated " or "")
				.. (suggestion.detail or suggestion.kind or "")
		end

		table.insert(self.rows, slot.row)
	end

	for slotIndex = count + 1, #self.suggestPool do
		self.suggestPool[slotIndex].row.Visible = false
	end

	local total = #self.suggestions

	if total > count then
		if self.suggestThumb == nil then
			self.suggestThumb =
				UI.frame(self.PopupRows, UDim2.new(1, -3, 0, SUGGEST_PADDING), UDim2.fromOffset(2, 18), C("subtext"), 1)
		end
		local track = count * SUGGEST_ROW_HEIGHT
		local thumb = math.max(18, math.floor(track * (count / total)))
		self.suggestThumb.Visible = true
		self.suggestThumb.Position = UDim2.new(1, -3, 0, SUGGEST_PADDING + (track - thumb) * (first / (total - count)))
		self.suggestThumb.Size = UDim2.fromOffset(2, thumb)
	elseif self.suggestThumb ~= nil then
		self.suggestThumb.Visible = false
	end

	self:renderSuggestionDetails()
end

function CodeEditor:renderSuggestionDetails()
	local panel = self.PopupDetails
	if panel == nil then
		return
	end
	local current = self.suggestions[self.suggestionIndex]
	local detailsKey = self.suggestDetailsOpen == true and current or nil
	if detailsKey ~= nil and detailsKey == self._detailsSuggestion and panel.Visible then
		return
	end
	self._detailsSuggestion = detailsKey
	UI.clear(panel)
	local suggestion = self.suggestions[self.suggestionIndex]
	panel.Visible = self.suggestDetailsOpen == true and suggestion ~= nil
	if not panel.Visible then
		return
	end

	UI.separator(panel, UDim2.fromOffset(0, 0), UDim2.new(0, 1, 1, 0), C("border"))

	local heading = suggestion.detail or suggestion.kind or ""
	if suggestion.params ~= nil then
		heading = suggestion.name
			.. "("
			.. table.concat(suggestion.params, ", ")
			.. ")"
			.. (suggestion.detail and (" · " .. suggestion.detail) or "")
	end

	local title = UI.label(
		panel,
		heading,
		UDim2.fromOffset(10, 6),
		UDim2.new(1, -20, 0, SUGGEST_ROW_HEIGHT),
		fontSize("small"),
		C("text")
	)
	pcall(function()
		title.TextTruncate = Enum.TextTruncate.AtEnd
	end)

	local body = suggestion.documentation
	if body == nil and suggestion.snippet ~= nil then
		body = (parseSnippet(suggestion.snippet))
	end
	if body == nil then
		body = (suggestion.deprecated and "Deprecated. " or "") .. suggestion.kind
	end

	local bodyLabel = UI.label(
		panel,
		body,
		UDim2.fromOffset(10, 6 + SUGGEST_ROW_HEIGHT),
		UDim2.new(1, -20, 1, -(12 + SUGGEST_ROW_HEIGHT)),
		fontSize("caption"),
		C("subtext")
	)
	pcall(function()
		bodyLabel.TextWrapped = true
		bodyLabel.TextTruncate = Enum.TextTruncate.None
		bodyLabel.TextYAlignment = Enum.TextYAlignment.Top
	end)
end

function CodeEditor:toggleSuggestionDetails()
	self.suggestDetailsOpen = not self.suggestDetailsOpen
	self:renderSuggestions()
end

function CodeEditor:acceptSuggestion(index)
	local suggestion = self.suggestions[index or self.suggestionIndex]
	local range = self.suggestRange

	if suggestion == nil or range == nil then
		self:dismissSuggestions()

		return
	end

	if suggestion.jumpLine ~= nil then
		self:dismissSuggestions()
		self:GoToLine(suggestion.jumpLine)

		return
	end

	self.usage[suggestion.name] = (self.usage[suggestion.name] or 0) + 1

	self:dismissSuggestions()

	self.applyingSuggestion = true

	local closerPosition = nil

	if suggestion.snippet ~= nil then
		local text = self.TextBox.Text
		local lineStart = lineBounds(text, range.start)
		local indent = string.match(string.sub(text, lineStart, range.start - 1), "^[ \t]*") or ""
		local body = (string.gsub(suggestion.snippet, "\n", "\n" .. indent))
		local clean, stops = parseSnippet(body)

		self.TextBox:ReplaceRange(range.start, range.finish, clean)
		self:startSnippet(range.start, clean, stops)
	else
		local insert = suggestion.insert or suggestion.name

		if suggestion.quote then
			insert = '"' .. insert .. '"'
		elseif suggestion.needsClose ~= nil then
			insert ..= suggestion.needsClose
		end

		local cursorOffset = #insert
		local callable = suggestion.kind == "Method" or suggestion.kind == "Function"

		if callable and string.sub(self.TextBox.Text, range.finish, range.finish) ~= "(" then
			insert ..= "()"

			-- Known zero-argument callables put the cursor after the parens, everything else between them.
			if suggestion.params == nil or #suggestion.params > 0 then
				cursorOffset = #insert - 1
				closerPosition = range.start + cursorOffset
			else
				cursorOffset = #insert
			end
		end

		self.TextBox:ReplaceRange(range.start, range.finish, insert)
		self.TextBox.CursorPosition = range.start + cursorOffset
	end

	self.applyingSuggestion = false
	self.pendingCloser = closerPosition

	self.TextBox:CaptureFocus()

	self:renderArgumentHint()
end

-- Snippet mode: Tab / Shift+Tab walk the placeholders, $0 ends it.
function CodeEditor:startSnippet(origin, clean, stops)
	self.snippetSession = nil
	local list = {}
	for _, stop in ipairs(stops) do
		table.insert(list, {
			first = origin + stop.offset,
			finish = origin + stop.offset + stop.length,
			final = stop.index == 0,
		})
	end
	if #list == 0 or not list[#list].final then
		table.insert(list, { first = origin + #clean, finish = origin + #clean, final = true })
	end
	self.snippetSession = { stops = list, index = 0, textLength = #self.TextBox.Text }
	self:snippetJump(1)
end

function CodeEditor:snippetJump(delta)
	local session = self.snippetSession
	if session == nil then
		return false
	end
	local stops = session.stops
	local current = stops[session.index]
	local length = #self.TextBox.Text
	if current ~= nil then
		-- Edits since the last jump happened inside the current placeholder:
		-- grow it and shift the placeholders after it.
		local change = length - session.textLength
		local oldFinish = current.finish
		current.finish += change
		for _, stop in ipairs(stops) do
			if stop ~= current and stop.first >= oldFinish then
				stop.first += change
				stop.finish += change
			end
		end
		local cursor = self.TextBox.CursorPosition or 0
		if cursor < current.first or cursor > current.finish then
			self.snippetSession = nil
			return false
		end
	end
	session.textLength = length
	local target = stops[math.max(session.index + delta, 1)]
	if target == nil then
		self.snippetSession = nil
		return false
	end
	session.index = math.max(session.index + delta, 1)
	self:setSelection(target.first, target.finish)
	if target.final then
		self.snippetSession = nil
	end
	return true
end

function CodeEditor:forceSuggestions()
	if self:monacoActive() then
		return
	end

	self.forceSuggest = true
	self:refreshSuggestions()
end

local function paintToggle(entry, active)
	if not entry or not UI.isAlive(entry.gui) then
		return
	end

	local color = active and C("selection") or C("panel")

	if entry.record then
		entry.record.color = color
	end

	entry.gui.BackgroundColor3 = color
end

function CodeEditor:buildFindButtons()
	local host = self.findButtonHost

	UI.clear(host)

	self.findButtons = {}
	self.replaceButtons = {}

	local findOrder = { "prev", "next", "case", "word", "close" }
	local findIcons = {
		prev = "builtin://global-icons/chevron-up.svg",
		next = "builtin://global-icons/chevron-down.svg",
		close = "builtin://global-icons/x.svg",
	}
	local findText = { case = "Aa", word = "ab" }
	local findTooltips = {
		prev = "Previous match",
		next = "Next match",
		case = "Match case",
		word = "Match whole word",
		close = "Close find bar",
	}

	local findX = FIND_WIDTH - 8

	for index = #findOrder, 1, -1 do
		local id = findOrder[index]
		findX = findX - 24

		local callback = function()
			self:findAction(id)
		end

		local button, label, record

		if findIcons[id] then
			button, record =
				UI.iconButton(host, findIcons[id], UDim2.fromOffset(findX, 4), UDim2.fromOffset(22, 20), callback, {
					color = C("panel"),
					hoverColor = C("hover"),
					radius = cornerRadius("xs"),
					border = false,
					iconSize = 12,
				})
		else
			button, label, record =
				UI.button(host, findText[id], UDim2.fromOffset(findX, 4), UDim2.fromOffset(22, 20), callback, {
					color = C("panel"),
					hoverColor = C("hover"),
					textColor = C("muted"),
					textSize = fontSize("caption"),
					textY = 3,
					radius = cornerRadius("xs"),
					border = false,
					paddingX = 3,
				})
		end

		UI.tooltip(button, findTooltips[id], { placement = "below" })
		self.findButtons[id] = { gui = button, label = label, record = record, text = findText[id] }
	end

	local toggle, _, toggleRecord = UI.button(
		host,
		self.replaceMode and "v" or ">",
		UDim2.fromOffset(4, 4),
		UDim2.fromOffset(18, 20),
		function()
			self:setReplaceMode(not self.replaceMode)
		end,
		{
			color = C("panel"),
			hoverColor = C("hover"),
			textColor = C("muted"),
			textSize = fontSize("caption"),
			textY = 3,
			radius = cornerRadius("xs"),
			border = false,
			paddingX = 3,
		}
	)

	self.findButtons.expand = { gui = toggle, record = toggleRecord }

	local allX = FIND_WIDTH - 8 - 36
	local oneX = allX - 4 - 56

	local function replaceButton(text, x, width, callback)
		local button, _, record = UI.button(
			host,
			text,
			UDim2.fromOffset(x, FIND_HEIGHT),
			UDim2.fromOffset(width, FIND_HEIGHT - 8),
			callback,
			{
				color = C("surfaceAlt"),
				hoverColor = C("hover"),
				textColor = C("text"),
				textSize = fontSize("caption"),
				textY = 3,
				radius = cornerRadius("xs"),
				border = false,
				paddingX = 3,
			}
		)

		button.Visible = self.replaceMode

		table.insert(self.replaceButtons, { gui = button, record = record })
	end

	replaceButton("Replace", oneX, 56, function()
		self:replaceCurrent()
	end)
	replaceButton("All", allX, 36, function()
		self:replaceAll()
	end)

	paintToggle(self.findButtons.case, self.findCaseSensitive)
	paintToggle(self.findButtons.word, self.findWholeWord)
end

function CodeEditor:setReplaceMode(on)
	self.replaceMode = on == true
	self.replaceInput.Visible = self.replaceMode
	self.Find.Size = UDim2.fromOffset(FIND_WIDTH, self.replaceMode and FIND_HEIGHT_REPLACE or FIND_HEIGHT)

	self:buildFindButtons()
end

function CodeEditor:isWordCharacter(char)
	return char ~= nil and char:match("[%a_0-9]") ~= nil
end

function CodeEditor:scanFindMatches()
	local query = self.findInput.Text
	self.findMatches = {}

	if query == "" then
		self.findIndex = 0

		return
	end

	local haystack = self.TextBox.Text
	local needle = query

	if not self.findCaseSensitive then
		haystack = string.lower(haystack)
		needle = string.lower(needle)
	end

	local cursor = 1
	local pattern = escapePattern(needle)

	while cursor <= #haystack and #self.findMatches < MAX_FIND_MATCHES do
		local start, finish = string.find(haystack, pattern, cursor)

		if not start then
			break
		end

		local boundary = true

		if self.findWholeWord then
			local before = haystack:sub(start - 1, start - 1)
			local after = haystack:sub(finish + 1, finish + 1)

			boundary = not self:isWordCharacter(before) and not self:isWordCharacter(after)
		end

		if boundary then
			table.insert(self.findMatches, { start, finish })
		end

		cursor = finish + 1
	end

	self.findIndex = 0
end

function CodeEditor:selectFindMatch()
	local match = self.findMatches[self.findIndex]

	if not match then
		return
	end

	self:setSelection(match[1], match[2] + 1)

	local line, column = lineColumn(self.TextBox.Text, match[1])
	local moved = pcall(function()
		self.TextBox:GoToLine(line, column, match[2] - match[1] + 1)
	end)

	if not moved then
		self.TextBox.CursorPosition = match[2] + 1
	end
end

function CodeEditor:refreshFoldScan(document, immediate)
	if self:monacoActive() then
		return
	end
	if document ~= self.activeDocument or not UI.isAlive(self.TextBox) then
		return
	end

	local function scan()
		if self.destroyed or document ~= self.activeDocument or not UI.isAlive(self.TextBox) then
			return
		end
		document.foldEntries = scanTableFolds(self.lastText or self.TextBox.Text)
	end

	if immediate then
		scan()
		return
	end

	self.foldScanSerial = (self.foldScanSerial or 0) + 1
	local serial = self.foldScanSerial

	task.delay(#(self.lastText or "") > 500000 and 0.5 or 0.15, function()
		if serial == self.foldScanSerial then
			scan()
		end
	end)
end

function CodeEditor:unfoldAllFolds(document)
	if document == nil or document.folds == nil or #document.folds == 0 then
		return
	end

	local unfolded = document.foldSource
	document.folds = nil
	document.foldSource = nil
	document.lastFoldedText = nil

	if unfolded == nil then
		return
	end

	document.source = unfolded

	if self.activeDocument == document and UI.isAlive(self.TextBox) then
		self.suppressTextSync = true
		self.foldingOperation = true
		pcall(function()
			self.TextBox:ReplaceRange(1, #self.TextBox.Text + 1, unfolded)
		end)
		self.suppressTextSync = false
		self.foldingOperation = false
		self.lastText = unfolded
	end
end

function CodeEditor:restoreFoldedEdit(document)
	local box = self.TextBox
	local foldedBefore = document.lastFoldedText
	local unfolded = document.foldSource

	if foldedBefore == nil or unfolded == nil then
		document.folds = nil
		document.foldSource = nil
		document.lastFoldedText = nil
		return
	end

	local current = box.Text
	local maxPrefix = math.min(#foldedBefore, #current)
	local prefix = 0
	while prefix < maxPrefix do
		local blockEnd = math.min(maxPrefix, prefix + 8192)
		if string.sub(foldedBefore, prefix + 1, blockEnd) ~= string.sub(current, prefix + 1, blockEnd) then
			while prefix < blockEnd and string.byte(foldedBefore, prefix + 1) == string.byte(current, prefix + 1) do
				prefix += 1
			end
			break
		end
		prefix = blockEnd
	end

	local suffix = 0
	local maxSuffix = math.min(#foldedBefore - prefix, #current - prefix)
	while suffix < maxSuffix do
		local chunk = math.min(8192, maxSuffix - suffix)
		local foldedFrom = #foldedBefore - suffix - chunk + 1
		local currentFrom = #current - suffix - chunk + 1
		if
			string.sub(foldedBefore, foldedFrom, #foldedBefore - suffix)
			~= string.sub(current, currentFrom, #current - suffix)
		then
			while
				suffix < maxSuffix
				and string.byte(foldedBefore, #foldedBefore - suffix) == string.byte(current, #current - suffix)
			do
				suffix += 1
			end
			break
		end
		suffix += chunk
	end

	local function mapPos(count)
		local foldedCursor = 0
		local unfoldedCursor = 0

		for _, fold in ipairs(document.folds or {}) do
			local foldStartCount = fold.start - 1

			if count <= foldStartCount then
				return unfoldedCursor + (count - foldedCursor)
			elseif count <= foldStartCount + 5 then
				return unfoldedCursor + math.min(count - foldedCursor, #fold.original)
			end

			foldedCursor += 5
			unfoldedCursor += #fold.original
		end

		return unfoldedCursor + (count - foldedCursor)
	end

	local editStart = mapPos(prefix)
	local editEnd = mapPos(#foldedBefore - suffix)
	local inserted = string.sub(current, prefix + 1, #current - suffix)
	local newUnfolded = string.sub(unfolded, 1, editStart) .. inserted .. string.sub(unfolded, editEnd + 1)
	local caret = math.clamp(editStart + #inserted + 1, 1, #newUnfolded + 1)

	document.folds = nil
	document.foldSource = nil
	document.lastFoldedText = nil
	document.source = newUnfolded

	self.suppressTextSync = true
	self.foldingOperation = true
	pcall(function()
		box:ReplaceRange(1, #current + 1, newUnfolded)
	end)
	self.suppressTextSync = false
	self.foldingOperation = false

	pcall(function()
		box.CursorPosition = caret
	end)
	self.lastText = newUnfolded
end

function CodeEditor:foldTable(document, entry)
	local box = self.TextBox

	if document.foldSource == nil then
		document.foldSource = box.Text
	end

	local segment = string.sub(box.Text, entry.startPos, entry.endPos)
	if segment == "" then
		return
	end

	local delta = 5 - #segment

	self.suppressTextSync = true
	self.foldingOperation = true
	pcall(function()
		box:ReplaceRange(entry.startPos, entry.endPos + 1, "{...}")
	end)
	self.suppressTextSync = false
	self.foldingOperation = false

	document.folds = document.folds or {}
	for _, fold in ipairs(document.folds) do
		if fold.start > entry.startPos then
			fold.start += delta
		end
	end
	table.insert(document.folds, { start = entry.startPos, original = segment })
	table.sort(document.folds, function(a, b)
		return a.start < b.start
	end)

	document.lastFoldedText = box.Text
	self.lastText = box.Text
	self:hideDiagnosticPopup()
	self:refreshFoldScan(document, true)
end

function CodeEditor:unfoldFold(document, fold)
	local box = self.TextBox

	if string.sub(box.Text, fold.start, fold.start + 4) ~= "{...}" then
		self:restoreFoldedEdit(document)
		return
	end

	local delta = #fold.original - 5

	self.suppressTextSync = true
	self.foldingOperation = true
	pcall(function()
		box:ReplaceRange(fold.start, fold.start + 5, fold.original)
	end)
	self.suppressTextSync = false
	self.foldingOperation = false

	document.folds = document.folds or {}

	for _, other in ipairs(document.folds) do
		if other.start > fold.start then
			other.start += delta
		end
	end

	local foldIndex = table.find(document.folds, fold)
	if foldIndex then
		table.remove(document.folds, foldIndex)
	end

	if #document.folds == 0 then
		document.folds = nil
		document.foldSource = nil
		document.lastFoldedText = nil
	else
		document.lastFoldedText = box.Text
	end

	self.lastText = box.Text
	self:hideDiagnosticPopup()
	self:refreshFoldScan(document, true)
end

function CodeEditor:toggleFoldAtLine(line)
	local document = self.activeDocument

	if document == nil or not UI.isAlive(self.TextBox) then
		return
	end

	for _, fold in ipairs(document.folds or {}) do
		if lineColumn(self.TextBox.Text, fold.start) == line then
			self:unfoldFold(document, fold)
			return
		end
	end

	self:refreshFoldScan(document, true)

	for _, entry in ipairs(document.foldEntries or {}) do
		if entry.startLine == line then
			self:foldTable(document, entry)
			return
		end
	end
end

function CodeEditor:updateFoldArrows()
	local document = self.activeDocument
	local box = self.TextBox

	if document == nil or not UI.isAlive(box) or not box.Visible then
		if self.FoldArrows then
			for _, button in ipairs(self.FoldArrows) do
				button.Visible = false
			end
			self._foldShown = {}
		end
		return
	end

	if self.FoldArrows == nil then
		self.FoldArrows = {}
		self.FoldArrowImages = {}
		self.FoldArrowLines = {}
		self._foldShown = {}

		for slot = 1, 40 do
			local slotIndex = slot
			local button, _, image = UI.iconButton(
				self.SuggestionLayer,
				"builtin://icons/ArrowDown.svg",
				UDim2.fromOffset(0, 0),
				UDim2.fromOffset(14, 14),
				function()
					local foldLine = self.FoldArrowLines[slotIndex]
					if foldLine ~= nil then
						self:toggleFoldAtLine(foldLine)
					end
				end,
				{ variant = "ghost", size = "xs", iconSize = 10, paddingX = 0, accessibleLabel = "Toggle fold" }
			)
			button.Visible = false
			self.FoldArrows[slot] = button
			self.FoldArrowImages[slot] = image
		end
	end

	local lineHeight = math.max(box.TextSize * 1.35, box.TextSize + 4)
	local padding = 8
	pcall(function()
		padding = box.EditorPadding or padding
	end)

	local scrollY = 0
	pcall(function()
		scrollY = box.ScrollY or 0
	end)

	local topY = box.AbsolutePosition.Y
	local bottomY = topY + box.AbsoluteSize.Y
	local text = self.lastText or box.Text

	if
		document.foldLinesText ~= text
		or document.foldLinesFolds ~= document.folds
		or document.foldLinesEntries ~= document.foldEntries
	then
		local starts = { 1 }
		local scanPos = 1
		while true do
			local newline = string.find(text, "\n", scanPos, true)
			if newline == nil then
				break
			end
			table.insert(starts, newline + 1)
			scanPos = newline + 1
		end

		local function lineOfPos(position)
			local lo, hi = 1, #starts
			while lo < hi do
				local mid = math.floor((lo + hi + 1) / 2)
				if starts[mid] <= position then
					lo = mid
				else
					hi = mid - 1
				end
			end
			return lo
		end

		local byLine = {}
		for _, fold in ipairs(document.folds or {}) do
			byLine[lineOfPos(fold.start)] = true
		end
		for _, entry in ipairs(document.foldEntries or {}) do
			if byLine[entry.startLine] == nil then
				byLine[entry.startLine] = false
			end
		end

		local lines = {}
		for line in pairs(byLine) do
			table.insert(lines, { line = line, folded = byLine[line] })
		end
		table.sort(lines, function(a, b)
			return a.line < b.line
		end)

		document.foldLines = lines
		document.foldLinesText = text
		document.foldLinesFolds = document.folds
		document.foldLinesEntries = document.foldEntries
	end

	local lines = document.foldLines or {}
	local used = 0

	local firstIndex = 1
	if #lines > 0 then
		local lo, hi = 1, #lines
		while lo < hi do
			local mid = math.floor((lo + hi) / 2)
			local yMid = topY + padding + (lines[mid].line - 1) * lineHeight - scrollY
			if yMid + lineHeight >= topY then
				hi = mid
			else
				lo = mid + 1
			end
		end
		firstIndex = lo
	end

	for index = firstIndex, #lines do
		local item = lines[index]
		local y = topY + padding + (item.line - 1) * lineHeight - scrollY

		if y > bottomY then
			break
		end

		if y + lineHeight >= topY then
			used += 1

			local button = self.FoldArrows[used]
			if button ~= nil then
				local previous = self._foldShown[used]
				if
					previous == nil
					or previous.line ~= item.line
					or previous.folded ~= item.folded
					or previous.y ~= y
				then
					self._foldShown[used] = { line = item.line, folded = item.folded, y = y }
					self.FoldArrowLines[used] = item.line
					button.Visible = true
					button.Position = UDim2.fromOffset(box.AbsolutePosition.X + 2, y + 2)
					self.FoldArrowImages[used].Image = item.folded and "builtin://icons/ArrowRight.svg"
						or "builtin://icons/ArrowDown.svg"
				end
			end
		end
	end

	for slot = used + 1, #self.FoldArrows do
		if self.FoldArrows[slot].Visible then
			self.FoldArrows[slot].Visible = false
		end
		self.FoldArrowLines[slot] = nil
		self._foldShown[slot] = nil
	end
end

function CodeEditor:updateFindCount()
	local total = #self.findMatches

	if total == 0 then
		self.findCount.Text = self.findInput.Text == "" and "" or "No results"

		return
	end

	local index = math.max(self.findIndex, 1)
	local suffix = total >= MAX_FIND_MATCHES and "+" or ""

	self.findCount.Text = ("%d of %d%s"):format(index, total, suffix)
end

function CodeEditor:runFind(direction)
	local currentIndex = self.findIndex
	self:scanFindMatches()

	local total = #self.findMatches

	if total == 0 then
		self:updateFindCount()

		return
	end

	local from = self:getSelection()
	local chosen

	if direction < 0 and currentIndex > 0 then
		chosen = currentIndex - 1

		if chosen < 1 then
			chosen = total
		end
	elseif direction < 0 then
		for index = total, 1, -1 do
			if self.findMatches[index][1] < from then
				chosen = index

				break
			end
		end

		chosen = chosen or total
	else
		local threshold = direction == 0 and from or from + 1

		for index = 1, total do
			if self.findMatches[index][1] >= threshold then
				chosen = index

				break
			end
		end

		chosen = chosen or 1
	end

	self.findIndex = chosen

	self:updateFindCount()
	self:selectFindMatch()
end

function CodeEditor:replaceCurrent()
	if not self:hasDocument() then
		return
	end

	self:scanFindMatches()

	if #self.findMatches == 0 then
		self:updateFindCount()

		return
	end

	local first, finish, hasSelection = self:getSelection()
	local target

	for _, match in ipairs(self.findMatches) do
		if hasSelection and match[1] == first and match[2] + 1 == finish then
			target = match

			break
		end
	end

	if target == nil then
		self:runFind(0)

		return
	end

	local replacement = self.replaceInput.Text

	self.TextBox:ReplaceRange(target[1], target[2] + 1, replacement)
	self.TextBox.CursorPosition = target[1] + #replacement

	self:runFind(0)
end

function CodeEditor:replaceAll()
	if not self:hasDocument() then
		return
	end

	self:scanFindMatches()

	local total = #self.findMatches

	if total == 0 then
		return
	end

	local text = self.TextBox.Text
	local replacement = self.replaceInput.Text
	local pieces = {}
	local cursor = 1

	for _, match in ipairs(self.findMatches) do
		table.insert(pieces, string.sub(text, cursor, match[1] - 1))
		table.insert(pieces, replacement)

		cursor = match[2] + 1
	end

	table.insert(pieces, string.sub(text, cursor))

	self.TextBox:ReplaceRange(1, #text + 1, table.concat(pieces))

	self:scanFindMatches()
	self:updateFindCount()
	self:notify(("Replaced %d occurrence%s"):format(total, total == 1 and "" or "s"))
end

function CodeEditor:openFind(withReplace)
	if self:monacoActive() or not self:hasDocument() then
		return
	end

	self:closeGoTo(true)

	if withReplace and not self.replaceMode then
		self:setReplaceMode(true)
	end

	local box = self.TextBox
	local text = box.Text
	local first, finish, hasSelection = self:getSelection()

	if hasSelection then
		local selected = string.sub(text, first, finish - 1)

		if selected ~= "" and not selected:find("\n") and #selected <= 200 then
			self.findInput.Text = selected
		end
	elseif #self.findInput.Text > 200 then
		self.findInput.Text = ""
	end

	self.findVisible = true
	self.Find.Visible = true
	self:placeFindWidget()
	self.findInput:CaptureFocus()
	selectAllText(self.findInput)
	self:runFind(0)
end

function CodeEditor:viewportRect()
	local box = self.TextBox

	if not UI.isAlive(box) then
		return nil
	end

	local position = box.AbsolutePosition
	local size = box.AbsoluteSize

	if size.X <= 0 or size.Y <= 0 then
		return nil
	end

	return {
		x = position.X,
		y = position.Y,
		right = position.X + size.X,
		bottom = position.Y + size.Y,
		width = size.X,
		height = size.Y,
	}
end

function CodeEditor:placeFindWidget()
	local rect = self:viewportRect()
	local screen = workspace:GetWindowDimensions()
	local right = rect ~= nil and rect.right or screen.X
	local top = rect ~= nil and rect.y or 0
	local y = top + TAB_STRIP_HEIGHT + 12

	if self.findVisible and UI.isAlive(self.Find) then
		self.Find.Position = UDim2.fromOffset(math.max((rect ~= nil and rect.x or 8), right - FIND_WIDTH - 16), y)
	end

	if self.goToVisible and UI.isAlive(self.GoTo) then
		self.GoTo.Position = UDim2.fromOffset(math.max((rect ~= nil and rect.x or 8), right - GOTO_WIDTH - 16), y)
	end
end

function CodeEditor:closeFind(skipFocus)
	if not self.findVisible then
		return
	end

	local cursor = self.TextBox.CursorPosition
	local selectionStart = self.TextBox.SelectionStart
	local selectionEnd = self.TextBox.SelectionEnd
	local hasSelection = type(selectionStart) == "number"
		and type(selectionEnd) == "number"
		and selectionStart >= 0
		and selectionEnd >= 0
		and selectionStart ~= selectionEnd
	local hasMatch = self.findMatches[self.findIndex] ~= nil

	self.findVisible = false
	self.Find.Visible = false

	if not skipFocus then
		self.TextBox:CaptureFocus()

		if hasMatch then
			self:selectFindMatch()
		else
			self.TextBox.CursorPosition = cursor

			if hasSelection then
				self.TextBox.SelectionStart = selectionStart
				self.TextBox.SelectionEnd = selectionEnd
			end

			self:invalidateCursor()
		end
	end

	self.findMatches = {}
	self.findIndex = 0
end

function CodeEditor:findAction(id)
	if id == "close" then
		self:closeFind()

		return
	end

	if id == "case" then
		self.findCaseSensitive = not self.findCaseSensitive
		self:markFindToggle("case", self.findCaseSensitive)
	elseif id == "word" then
		self.findWholeWord = not self.findWholeWord
		self:markFindToggle("word", self.findWholeWord)
	else
		self:runFind(id == "prev" and -1 or 1)

		return
	end

	self:runFind(0)
end

function CodeEditor:markFindToggle(id, on)
	paintToggle(self.findButtons[id], on)
end

function CodeEditor:selectedBlock()
	local text = self.TextBox.Text
	local first, finish, hasSelection = self:getSelection()
	local last = (hasSelection and finish > first) and (finish - 1) or first

	local blockStart = lineBounds(text, first)
	local _, blockEnd = lineBounds(text, last)

	return text, blockStart, blockEnd, first, finish, hasSelection
end

function CodeEditor:duplicateLines()
	if not self:hasDocument() then
		return
	end

	local text, blockStart, blockEnd, first, finish, hasSelection = self:selectedBlock()
	local block = string.sub(text, blockStart, blockEnd - 1)

	self.TextBox:ReplaceRange(blockEnd, blockEnd, "\n" .. block)

	local shift = #block + 1

	if hasSelection then
		self:setSelection(first + shift, finish + shift)
	else
		self.TextBox.CursorPosition = first + shift
	end
end

function CodeEditor:deleteLines()
	if not self:hasDocument() then
		return
	end

	local text, blockStart, blockEnd = self:selectedBlock()
	local removeStart, removeEnd = blockStart, blockEnd

	if blockEnd <= #text then
		removeEnd = blockEnd + 1
	elseif blockStart > 1 then
		removeStart = blockStart - 1
	end

	self.TextBox:ReplaceRange(removeStart, removeEnd, "")
	self.TextBox.CursorPosition = math.min(removeStart, #self.TextBox.Text + 1)
end

function CodeEditor:moveLines(direction)
	if not self:hasDocument() then
		return
	end

	local text, blockStart, blockEnd, first, finish, hasSelection = self:selectedBlock()
	local block = string.sub(text, blockStart, blockEnd - 1)
	local shift

	if direction < 0 then
		if blockStart <= 1 then
			return
		end

		local previousStart = lineBounds(text, blockStart - 1)
		local previous = string.sub(text, previousStart, blockStart - 2)

		self.TextBox:ReplaceRange(previousStart, blockEnd, block .. "\n" .. previous)

		shift = -(#previous + 1)
	else
		if blockEnd > #text then
			return
		end

		local _, nextEnd = lineBounds(text, blockEnd + 1)
		local following = string.sub(text, blockEnd + 1, nextEnd - 1)

		self.TextBox:ReplaceRange(blockStart, nextEnd, following .. "\n" .. block)

		shift = #following + 1
	end

	if hasSelection then
		self:setSelection(first + shift, finish + shift)
	else
		self.TextBox.CursorPosition = first + shift
	end
end

function CodeEditor:toggleComment()
	local marker = self.activeDocument and self.activeDocument.language.lineComment
	if not marker then
		return
	end

	local text, blockStart, blockEnd, first, finish, hasSelection = self:selectedBlock()
	local pattern = escapePattern(marker)
	local block = string.sub(text, blockStart, blockEnd - 1)
	local lines = string.split(block, "\n")

	local anyCode = false
	local allCommented = true

	for _, line in ipairs(lines) do
		if string.match(line, "%S") then
			anyCode = true

			if not string.match(line, "^%s*" .. pattern) then
				allCommented = false

				break
			end
		end
	end

	local uncomment = anyCode and allCommented
	local out = {}

	for index, line in ipairs(lines) do
		if not string.match(line, "%S") then
			out[index] = line
		elseif uncomment then
			out[index] = (string.gsub(line, "^(%s*)" .. pattern .. " ?", "%1", 1))
		else
			local indent = string.match(line, "^%s*")

			out[index] = indent .. marker .. " " .. string.sub(line, #indent + 1)
		end
	end

	local replaced = table.concat(out, "\n")

	self.TextBox:ReplaceRange(blockStart, blockEnd, replaced)

	if hasSelection or #lines > 1 then
		self:setSelection(blockStart, blockStart + #replaced)
	else
		self.TextBox.CursorPosition = math.max(blockStart, first + (#replaced - #block))
	end
end

function CodeEditor:selectLine()
	if not self:hasDocument() then
		return
	end

	local text, blockStart, blockEnd, first, finish, hasSelection = self:selectedBlock()
	local target = math.min(blockEnd + 1, #text + 1)

	if hasSelection and first == blockStart and finish == target and blockEnd <= #text then
		local _, nextEnd = lineBounds(text, target)

		target = math.min(nextEnd + 1, #text + 1)
	end

	self:setSelection(blockStart, target)
end

function CodeEditor:insertLine(above)
	if not self:hasDocument() then
		return
	end

	local text, blockStart, blockEnd = self:selectedBlock()

	if above then
		local indent = string.match(string.sub(text, blockStart, blockEnd - 1), "^[ \t]*") or ""

		self.TextBox:ReplaceRange(blockStart, blockStart, indent .. "\n")
		self.TextBox.CursorPosition = blockStart + #indent
	else
		local lastStart = lineBounds(text, blockEnd)
		local indent = string.match(string.sub(text, lastStart, blockEnd - 1), "^[ \t]*") or ""

		self.TextBox:ReplaceRange(blockEnd, blockEnd, "\n" .. indent)
		self.TextBox.CursorPosition = blockEnd + 1 + #indent
	end
end

function CodeEditor:joinLines()
	if not self:hasDocument() then
		return
	end

	local text, blockStart, blockEnd = self:selectedBlock()
	local rangeEnd = blockEnd

	if string.find(string.sub(text, blockStart, blockEnd - 1), "\n", 1, true) == nil then
		if blockEnd > #text then
			return
		end

		local _, nextEnd = lineBounds(text, blockEnd + 1)

		rangeEnd = nextEnd
	end

	local lines = string.split(string.sub(text, blockStart, rangeEnd - 1), "\n")
	local joined = (string.gsub(lines[1], "%s+$", ""))
	local joinPoint = #joined

	for index = 2, #lines do
		local trimmed = string.match(lines[index], "^%s*(.-)%s*$")

		if trimmed ~= "" then
			joined ..= (joined == "" and "" or " ") .. trimmed
		end
	end

	self.TextBox:ReplaceRange(blockStart, rangeEnd, joined)
	self.TextBox.CursorPosition = blockStart + joinPoint
end

function CodeEditor:shiftIndent(direction)
	if not self:hasDocument() then
		return
	end

	local text, blockStart, blockEnd = self:selectedBlock()
	local lines = string.split(string.sub(text, blockStart, blockEnd - 1), "\n")
	local out = {}

	for index, line in ipairs(lines) do
		if direction > 0 then
			out[index] = string.match(line, "%S") and ("\t" .. line) or line
		elseif string.sub(line, 1, 1) == "\t" then
			out[index] = string.sub(line, 2)
		else
			out[index] = (string.gsub(line, "^ ? ? ? ?", ""))
		end
	end

	local replaced = table.concat(out, "\n")

	self.TextBox:ReplaceRange(blockStart, blockEnd, replaced)
	self:setSelection(blockStart, blockStart + #replaced)
end

function CodeEditor:jumpToMatchingBracket()
	if not self:hasDocument() then
		return
	end

	local box = self.TextBox
	local cursor = math.max(box.CursorPosition or 1, 1)
	local map = bracketPairs(box.Text)

	local index = map[cursor] ~= nil and cursor or (map[cursor - 1] ~= nil and cursor - 1 or nil)

	if index == nil then
		self:notify("No matching bracket")

		return
	end

	local partner = map[index]

	box.CursorPosition = partner > index and (partner + 1) or partner
end

function CodeEditor:autoEnd(text, cursor)
	local box = self.TextBox
	local lineStart = lineBounds(text, cursor - 1)
	local prevLine = string.sub(text, lineStart, cursor - 2)
	local _, lineEnd = lineBounds(text, cursor)

	if string.match(string.sub(text, cursor, lineEnd - 1), "%S") ~= nil then
		return
	end

	local trimmed = string.match(prevLine, "^%s*(.-)%s*$")
	local closer = "end"

	if string.match(trimmed, "%f[%w_]then$") ~= nil then
		if string.match(trimmed, "^elseif%f[^%w_]") ~= nil then
			return
		end
	elseif string.match(trimmed, "%f[%w_]do$") ~= nil then
	elseif string.match(trimmed, "%f[%w_]function%f[^%w_].*%)$") ~= nil then
		local _, openCount = string.gsub(trimmed, "%(", "")
		local _, closeCount = string.gsub(trimmed, "%)", "")

		if openCount > closeCount then
			closer = "end)"
		end
	else
		return
	end

	if blockBalance(text) <= 0 then
		return
	end

	local indent = string.match(prevLine, "^[ \t]*") or ""

	local prevSuppress = self.suppressTextSync
	self.suppressTextSync = true
	box:GroupUndoWithPrevious()
	box:ReplaceRange(cursor, cursor, "\n" .. indent .. closer)
	box.CursorPosition = cursor
	self.suppressTextSync = prevSuppress
	self._cursorCache = cursor
	self._cursorAt = os.clock()
	self._selCacheAt = nil
	self.lastText = box.Text
end

function CodeEditor:autoEdit(newText, oldText, cursorParam)
	local closeBrackets = Preferences.get("autoClosingBrackets")
	local closeQuotes = Preferences.get("autoClosingQuotes")
	local autoEnd = self:isLuauDocument() and Preferences.get("autoIndent") and AUTO_END_BLOCKS
	if self.applyingSuggestion or self:monacoActive() or not (closeBrackets or closeQuotes or autoEnd) then
		return false
	end

	local box = self.TextBox
	local old = oldText or self.lastText or ""
	local text = newText or box.Text
	local cursor = math.max(cursorParam or self:cursorPosition() or 1, 1)
	local _, _, hasSelection = self:getSelection()

	if hasSelection then
		self.pendingCloser = nil

		return
	end

	if #text == #old + 1 and cursor >= 2 then
		local windowFrom = math.max(1, cursor - 66)
		local suffixEnd = math.min(#text, cursor + 63)
		if
			string.sub(text, windowFrom, cursor - 2) ~= string.sub(old, windowFrom, cursor - 2)
			or string.sub(text, cursor, suffixEnd) ~= string.sub(old, cursor - 1, suffixEnd - 1)
		then
			self.pendingCloser = nil

			return
		end

		local typed = string.sub(text, cursor - 1, cursor - 1)
		local before = string.sub(text, cursor - 2, cursor - 2)
		local after = string.sub(text, cursor, cursor)

		if self.pendingCloser == cursor - 1 and after == typed then
			if (closeBrackets and CLOSE_BRACKETS[typed] ~= nil) or (closeQuotes and QUOTES[typed]) then
				self.pendingCloser = nil
				local prevSuppress = self.suppressTextSync
				self.suppressTextSync = true
				box:GroupUndoWithPrevious()
				box:ReplaceRange(cursor, cursor + 1, "")
				box.CursorPosition = cursor
				self.suppressTextSync = prevSuppress
				self._cursorCache = cursor
				self._cursorAt = os.clock()
				self._selCacheAt = nil
				self.lastText = box.Text

				return true
			end
		end

		self.pendingCloser = nil

		if typed == "\n" then
			if autoEnd then
				self:autoEnd(text, cursor)
			end

			return
		end

		if not ((closeBrackets and OPEN_BRACKETS[typed] ~= nil) or (closeQuotes and QUOTES[typed])) then
			return
		end

		local comment = self.activeDocument and self.activeDocument.language.lineComment
		if insideCommentOrString(old, cursor - 1, comment or "") then
			return
		end

		if QUOTES[typed] and (string.match(before, "[%w_]") ~= nil or string.match(after, "[%w_]") ~= nil) then
			return
		end

		if after ~= "" and string.match(after, "[%s%)%]%},;]") == nil then
			return
		end

		local prevSuppress = self.suppressTextSync
		self.suppressTextSync = true
		box:GroupUndoWithPrevious()
		box:ReplaceRange(cursor, cursor, OPEN_BRACKETS[typed] or typed)
		box.CursorPosition = cursor
		self.suppressTextSync = prevSuppress
		self._cursorCache = cursor
		self._cursorAt = os.clock()
		self._selCacheAt = nil
		self.pendingCloser = cursor
		self.lastText = box.Text

		return true
	elseif #text == #old - 1 then
		self.pendingCloser = nil

		if not (closeBrackets or closeQuotes) then
			return
		end

		local windowFrom = math.max(1, cursor - 66)
		local suffixEnd = math.min(#text, cursor + 63)
		if
			string.sub(text, windowFrom, cursor - 1) ~= string.sub(old, windowFrom, cursor - 1)
			or string.sub(text, cursor, suffixEnd) ~= string.sub(old, cursor + 1, suffixEnd + 1)
		then
			return
		end

		local removed = string.sub(old, cursor, cursor)
		local after = string.sub(text, cursor, cursor)

		if
			after ~= ""
			and (
				(closeBrackets and OPEN_BRACKETS[removed] == after)
				or (closeQuotes and QUOTES[removed] and removed == after)
			)
		then
			local prevSuppress = self.suppressTextSync
			self.suppressTextSync = true
			box:GroupUndoWithPrevious()
			box:ReplaceRange(cursor, cursor + 1, "")
			box.CursorPosition = cursor
			self.suppressTextSync = prevSuppress
			self._cursorCache = cursor
			self._cursorAt = os.clock()
			self._selCacheAt = nil
			self.lastText = box.Text

			return true
		end
	else
		self.pendingCloser = nil
	end
end

function CodeEditor:selectEnclosing()
	if not self:hasDocument() then
		return
	end

	local first, finish = self:getSelection()
	local map = bracketPairs(self.TextBox.Text)
	local bestStart, bestFinish, bestSize

	for open, close in pairs(map) do
		if open < close then
			for _, range in ipairs({ { open + 1, close }, { open, close + 1 } }) do
				local rangeStart, rangeFinish = range[1], range[2]

				if
					rangeFinish > rangeStart
					and rangeStart <= first
					and rangeFinish >= finish
					and (rangeStart < first or rangeFinish > finish)
				then
					local size = rangeFinish - rangeStart

					if bestSize == nil or size < bestSize then
						bestStart, bestFinish, bestSize = rangeStart, rangeFinish, size
					end
				end
			end
		end
	end

	if bestStart == nil then
		self:notify("No enclosing brackets")

		return
	end

	self:setSelection(bestStart, bestFinish)
end

function CodeEditor:sortLines(descending)
	if not self:hasDocument() then
		return
	end

	local text, blockStart, blockEnd = self:selectedBlock()
	local lines = string.split(string.sub(text, blockStart, blockEnd - 1), "\n")

	if #lines < 2 then
		self:notify("Select multiple lines to sort")

		return
	end

	table.sort(lines, function(a, b)
		if descending then
			return a > b
		end

		return a < b
	end)

	local replaced = table.concat(lines, "\n")

	self.TextBox:ReplaceRange(blockStart, blockEnd, replaced)
	self:setSelection(blockStart, blockStart + #replaced)
end

function CodeEditor:toggleCase()
	if not self:hasDocument() then
		return
	end

	local text = self.TextBox.Text
	local first, finish, hasSelection = self:getSelection()

	if not hasSelection then
		first, finish = identifierAt(text, first)

		if first == nil then
			return
		end
	end

	local selected = string.sub(text, first, finish - 1)
	local converted = selected == string.upper(selected) and string.lower(selected) or string.upper(selected)

	if converted == selected then
		return
	end

	self.TextBox:ReplaceRange(first, finish, converted)
	self:setSelection(first, finish)
end

function CodeEditor:findWordUnderCursor()
	if not self:hasDocument() then
		return
	end

	local first, _, hasSelection = self:getSelection()

	if not hasSelection then
		local start, finish = identifierAt(self.TextBox.Text, first)

		if start ~= nil then
			self:setSelection(start, finish)
		end
	end

	self:openFind(false)
end

function CodeEditor:showSymbols()
	if not self:hasDocument() then
		return
	end

	local ranked = {}
	local lineNumber = 0

	for line in string.gmatch(self.TextBox.Text .. "\n", "([^\n]*)\n") do
		lineNumber += 1

		local name = string.match(line, "^%s*local%s+function%s+([%w_%.:]+)")
			or string.match(line, "^%s*function%s+([%w_%.:]+)")
			or string.match(line, "^%s*local%s+([%w_]+)%s*=%s*function")
			or string.match(line, "^%s*([%w_%.:]+)%s*=%s*function")

		if name ~= nil then
			table.insert(ranked, {
				name = name,
				kind = "Function",
				detail = "Ln " .. lineNumber,
				score = lineNumber,
				jumpLine = lineNumber,
				quote = false,
			})
		end
	end

	if #ranked == 0 then
		self:notify("No functions found")

		return
	end

	self:showRanked(ranked, "", { start = 1, finish = 1 })
end

function CodeEditor:hideDiagnosticPopup()
	self.diagnosticShown = nil
	self.diagnosticBounds = nil
	self.diagnosticAutomatic = false
	self.diagnosticPinned = false

	if UI.isAlive(self.DiagnosticPopup) then
		self.DiagnosticPopup.Visible = false
	end
end

function CodeEditor:diagnosticAnchor(diagnostic)
	if diagnostic.Hover then
		return self.lastMouse
	end
	local box = self.TextBox
	local caret = box.CaretScreenPosition

	if caret == nil then
		return self.lastMouse
	end

	local caretLine, caretColumn = lineColumn(box.Text, math.max(box.CursorPosition or 1, 1))
	local lineHeight = math.max(box.TextSize * 1.35, box.TextSize + 4)

	return Vector2.new(
		caret.X + (diagnostic.Column - caretColumn) * CODE_CHAR_WIDTH,
		caret.Y + (diagnostic.Line - caretLine) * lineHeight
	)
end

function CodeEditor:placeDiagnosticPopup()
	local diagnostic = self.diagnosticShown

	if diagnostic == nil or diagnostic.Column == nil or not UI.isAlive(self.DiagnosticPopup) then
		return
	end

	local box = self.TextBox
	local anchor = self:diagnosticAnchor(diagnostic)
	local top = box.AbsolutePosition.Y
	local bottom = top + box.AbsoluteSize.Y

	if anchor == nil or anchor.Y < top - SUGGEST_LINE_HEIGHT or anchor.Y > bottom then
		self.diagnosticBounds = nil
		self.DiagnosticPopup.Visible = false

		return
	end

	local rect = self:viewportRect()
	local viewLeft = rect ~= nil and rect.x or 8
	local viewTop = rect ~= nil and rect.y or 8
	local viewRight = rect ~= nil and rect.right or workspace:GetWindowDimensions().X
	local viewBottom = rect ~= nil and rect.bottom or workspace:GetWindowDimensions().Y
	local width = self.diagnosticSize.X
	local reserved = self.Popup.Visible and (self.popupSize.Y + 3) or 0
	local height = math.min(self.diagnosticSize.Y, math.max(1, viewBottom - viewTop - 16 - reserved))
	local x = math.clamp(anchor.X, viewLeft, math.max(viewLeft, viewRight - width - 8))
	local maxY = math.max(viewTop + 8, viewBottom - 8 - height - reserved)
	local y = anchor.Y + SUGGEST_LINE_HEIGHT + 2
	if y > maxY then
		y = math.clamp(anchor.Y - height - 4, viewTop + 8, maxY)
	end
	x, y = math.floor(x), math.floor(math.max(viewTop + 8, y))
	self.diagnosticBounds = { x = x, y = y, bottom = y + height }
	self.DiagnosticPopup.Size = UDim2.fromOffset(width, height)
	self.DiagnosticPopup.Position = UDim2.fromOffset(x, y)
	self.DiagnosticPopup.Visible = true
end

local function diagnosticMessages(diagnostics, selected)
	local messages, seen = {}, {}
	local function add(diagnostic)
		local message = tostring(diagnostic.Message or "Syntax error")
		if not seen[message] then
			seen[message] = true
			table.insert(messages, message)
		end
	end
	add(selected)
	for _, diagnostic in ipairs(diagnostics or {}) do
		if
			diagnostic.Line == selected.Line
			and diagnostic.Column < math.max(selected.EndColumn or 0, selected.Column + 1)
			and selected.Column < math.max(diagnostic.EndColumn or 0, diagnostic.Column + 1)
		then
			add(diagnostic)
		end
	end
	return table.concat(messages, "\n\n")
end

function CodeEditor:updateAutomaticDiagnostic()
	if self.diagnosticPinned or (self.diagnosticShown ~= nil and not self.diagnosticAutomatic) then
		return
	end
	local box = self.TextBox
	local cursor = math.max(self:cursorPosition() or 1, 1)
	local text = self.lastText or box.Text
	if cursor == self.autoDiagCursor and text == self.autoDiagText and self.diagnostics == self.autoDiagList then
		return
	end
	self.autoDiagCursor = cursor
	self.autoDiagText = text
	self.autoDiagList = self.diagnostics
	if UI.isAlive(self.Popup) and self.Popup.Visible and UI.shared().scriptDiagnostics then
		local line = lineColumn(text, cursor)
		for _, diagnostic in ipairs(self.diagnostics or {}) do
			if diagnostic.Line == line and diagnostic.Kind ~= "Lint warning" then
				self:showDiagnosticPopup(diagnostic, true)
				return
			end
		end
	end
	if self.diagnosticAutomatic then
		self:hideDiagnosticPopup()
	end
end

function CodeEditor:showDiagnosticPopup(diagnostic, automatic)
	if not UI.isAlive(self.DiagnosticPopup) then
		return
	end

	self.diagnosticAutomatic = automatic == true
	if self.diagnosticShown == diagnostic and self.DiagnosticPopup.Visible then
		return
	end

	local line = math.max(1, math.floor(tonumber(diagnostic.Line) or 1))
	local message = diagnosticMessages(self.diagnostics, diagnostic)
	self.DiagnosticTitle.Text = (diagnostic.Hover or diagnostic.Shader) and diagnostic.Kind
		or (diagnostic.Kind or "Syntax error") .. " · Ln " .. line .. ", Col " .. diagnostic.Column
	self.DiagnosticText.Text = message

	local screen = workspace:GetWindowDimensions()
	local width = math.max(1, math.min(DIAGNOSTIC_WIDTH, screen.X - 16))
	local measured =
		TextService:GetTextSize(message, fontSize("small"), DIAGNOSTIC_FONT, Vector2.new(math.max(1, width - 24), 2000))
	self.diagnosticSize = Vector2.new(width, math.max(36, math.ceil(measured.Y) + 18) + DIAGNOSTIC_FOOTER_HEIGHT)
	self.diagnosticShown = diagnostic
	self:placeDiagnosticPopup()
end

function CodeEditor:refreshDiagnostics()
	if not UI.isAlive(self.TextBox) then
		return
	end

	local source = self.lastText or self.TextBox.Text
	local document = self.activeDocument
	self.diagnosticSerial += 1

	if not UI.shared().scriptDiagnostics or not self:isLuauDocument() or source == "" then
		self.TextBox:ClearDiagnostics()
		self.currentDiagnostic = nil
		self.diagnostics = nil
		self:hideDiagnosticPopup()

		return
	end

	local serial = self.diagnosticSerial

	task.delay(#source > 300000 and 1.0 or DIAGNOSTIC_DELAY, function()
		local function isCurrent()
			return not self.destroyed
				and serial == self.diagnosticSerial
				and self.activeDocument == document
				and UI.shared().scriptDiagnostics
				and UI.isAlive(self.TextBox)
		end

		if not isCurrent() then
			return
		end

		if source == self.lastDiagnosedSource then
			return
		end

		local useTypeCheck = #source <= 300000
		local ok, results
		if useTypeCheck then
			local status
			ok, status, results = pcall(typeCheck, source, typeCheckResolver(document, source), isCurrent)
			if not isCurrent() then
				return
			end
			if not ok then
				results = status
			elseif status == "Replaced" then
				self:refreshDiagnostics()
				return
			end
		else
			ok, results = false, "source too large for type checking"
		end
		self.typeCheckUnavailable = not ok or type(results) ~= "table"
		if self.typeCheckUnavailable then
			local shared = UI.shared()
			if not shared.typeCheckWarned and useTypeCheck then
				shared.typeCheckWarned = true
				warn(
					"Type checking is unavailable, so scripts are only checked for syntax errors: "
						.. (ok and "the engine API definitions failed to load" or tostring(results))
				)
			end
			local syntaxOk, syntax = pcall(function()
				return LuauService:Diagnose(source)
			end)
			if not syntaxOk or type(syntax) ~= "table" then
				return
			end
			results = syntax.Ok and {} or { syntax }
		end

		local lines = string.split(source, "\n")
		local diagnostics = {}
		for _, result in ipairs(results) do
			local line = math.clamp(math.floor(tonumber(result.Line) or 1), 1, #lines)
			local message = tostring(result.Message or "Syntax error")
			local column, endColumn = result.Column, result.EndColumn
			if column == nil or endColumn == nil then
				column, endColumn = diagnosticSpan(source, line, message)
			else
				local text = lines[line]
				if result.EndLine ~= result.Line then
					endColumn = #text + 1
				end
				column = (utf8.len(string.sub(text, 1, column - 1)) or (column - 1)) + 1
				endColumn = (utf8.len(string.sub(text, 1, endColumn - 1)) or (endColumn - 1)) + 1
			end
			table.insert(diagnostics, {
				Kind = result.Kind,
				Line = line,
				Column = column,
				EndColumn = endColumn,
				Message = message,
			})
		end
		table.sort(diagnostics, function(a, b)
			return a.Line < b.Line or (a.Line == b.Line and a.Column < b.Column)
		end)
		self.diagnostics = diagnostics
		self.currentDiagnostic = diagnostics[1]
		for _, diagnostic in ipairs(diagnostics) do
			if diagnostic.Kind ~= "Lint warning" then
				self.currentDiagnostic = diagnostic
				break
			end
		end
		self.lastDiagnosedSource = source
		self.TextBox:SetDiagnostics(diagnostics)

		self:hideDiagnosticPopup()
		self:updateStatus()
	end)
end

-- Monaco's default keybindings (the Windows/Linux keymap; Ctrl stands for Cmd
-- on macOS). Cursor, selection, clipboard and undo keys are handled by the
-- engine TextBox itself; this table covers everything the editor implements.
-- Returns true when the key was used.
function CodeEditor:handleShortcut(keyCode)
	local K = Enum.KeyCode
	local ctrl, shift, alt = modifierHeld(), shiftHeld(), altHeld()
	local box = self.TextBox

	-- Ctrl+K chords.
	if self.pendingChord == "K" then
		self.pendingChord = nil
		if ctrl and keyCode == K.C then
			self:setLineComment(true)
		elseif ctrl and keyCode == K.U then
			self:setLineComment(false)
		elseif ctrl and keyCode == K.D then
			box:MoveToNextOccurrence()
		elseif ctrl and keyCode == K.X then
			self:trimTrailingWhitespace()
		elseif ctrl and keyCode == K.I then
			self:showHoverAtCursor()
		elseif ctrl and keyCode == K.F then
			self:formatDocument()
		elseif
			keyCode == K.LeftControl
			or keyCode == K.RightControl
			or keyCode == K.LeftShift
			or keyCode == K.RightShift
			or keyCode == K.LeftAlt
			or keyCode == K.RightAlt
			or keyCode == K.LeftSuper
			or keyCode == K.RightSuper
		then
			self.pendingChord = "K"
			return false
		else
			self:notify("The key combination (Ctrl+K, " .. keyCode.Name .. ") is not a command.")
		end
		return true
	end

	if ctrl and not shift and not alt and keyCode == K.K then
		self.pendingChord = "K"
		self:notify("(Ctrl+K) was pressed. Waiting for second key of chord...")
		return true
	end

	-- Function keys.
	if keyCode == K.F1 then
		return self:showCommandPalette()
	elseif keyCode == K.F2 and not ctrl then
		self:renameSymbol()
		return true
	elseif keyCode == K.F3 then
		if self:monacoActive() then
			return false
		end

		if self.findVisible then
			self:runFind(shift and -1 or 1)
		else
			self:openFind(false)
		end
		return true
	elseif keyCode == K.F8 then
		self:goToDiagnostic(shift and -1 or 1)
		return true
	elseif keyCode == K.F12 then
		if shift then
			self:findReferences()
		else
			self:goToDefinition()
		end
		return true
	end

	-- Alt combinations.
	if alt and not ctrl then
		if keyCode == K.Up or keyCode == K.Down then
			self:dismissSuggestions()
			local direction = keyCode == K.Up and -1 or 1
			if shift then
				self:copyLines(direction)
			else
				self:moveLines(direction)
			end
			return true
		elseif shift and keyCode == K.Right then
			self:expandSelection()
			return true
		elseif shift and keyCode == K.Left then
			self:shrinkSelection()
			return true
		elseif shift and keyCode == K.A then
			self:toggleBlockComment()
			return true
		elseif shift and keyCode == K.F then
			self:formatDocument()
			return true
		end
		return false
	end

	if not ctrl then
		return false
	end

	if shift and not alt then
		if keyCode == K.K then
			self:deleteLines()
		elseif keyCode == K.Return or keyCode == K.KeypadEnter then
			self:dismissSuggestions()
			self:insertLine(true)
		elseif keyCode == K.BackSlash then
			self:jumpToMatchingBracket()
		elseif keyCode == K.O then
			self:showSymbols()
		elseif keyCode == K.P then
			return self:showCommandPalette()
		elseif keyCode == K.Space and not self:monacoActive() then
			self:renderArgumentHint()
		elseif keyCode == K.T then
			self:reopenClosed()
		elseif keyCode == K.Tab then
			self:cycleDocument(-1)
		else
			return false
		end
		return true
	end

	if alt then
		return false
	end

	if keyCode == K.F and not self:monacoActive() then
		self:openFind(false)
	elseif keyCode == K.H and not self:monacoActive() then
		self:openFind(true)
	elseif keyCode == K.G and not self:monacoActive() then
		self:openGoTo()
	elseif keyCode == K.Slash then
		self:toggleComment()
	elseif keyCode == K.RightBracket then
		self:shiftIndent(1)
	elseif keyCode == K.LeftBracket then
		self:shiftIndent(-1)
	elseif keyCode == K.Space and #self.suggestions > 0 and not self:monacoActive() then
		self:toggleSuggestionDetails()
	elseif (keyCode == K.Space or keyCode == K.I) and not self:monacoActive() then
		self:forceSuggestions()
	elseif keyCode == K.Return or keyCode == K.KeypadEnter then
		self:dismissSuggestions()
		self:insertLine(false)
	elseif keyCode == K.S then
		self:saveActive()
	elseif keyCode == K.W then
		self:closeDocument(self.activeDocument)
	elseif keyCode == K.Tab then
		self:cycleDocument(1)
	else
		return false
	end

	return true
end

-- Shift+Alt+Up / Shift+Alt+Down: duplicate the selected lines, leaving the
-- cursor on the copy in the direction pressed.
function CodeEditor:copyLines(direction)
	if not self:hasDocument() then
		return
	end
	if direction > 0 then
		self:duplicateLines()
		return
	end
	local text, blockStart, blockEnd, first, finish, hasSelection = self:selectedBlock()
	local block = string.sub(text, blockStart, blockEnd - 1)
	self.TextBox:ReplaceRange(blockEnd, blockEnd, "\n" .. block)
	if hasSelection then
		self:setSelection(first, finish)
	else
		self.TextBox.CursorPosition = first
	end
end

-- Ctrl+K Ctrl+C / Ctrl+K Ctrl+U: add or remove line comments, unlike Ctrl+/
-- which toggles.
function CodeEditor:setLineComment(add)
	local marker = self.activeDocument and self.activeDocument.language.lineComment
	if not marker then
		return
	end
	local text, blockStart, blockEnd, first, finish, hasSelection = self:selectedBlock()
	local pattern = escapePattern(marker)
	local block = string.sub(text, blockStart, blockEnd - 1)
	local lines = string.split(block, "\n")
	for index, line in ipairs(lines) do
		if string.match(line, "%S") then
			if add then
				local indent = string.match(line, "^%s*")
				lines[index] = indent .. marker .. " " .. string.sub(line, #indent + 1)
			else
				lines[index] = (string.gsub(line, "^(%s*)" .. pattern .. " ?", "%1", 1))
			end
		end
	end
	local replaced = table.concat(lines, "\n")
	if replaced == block then
		return
	end
	self.TextBox:ReplaceRange(blockStart, blockEnd, replaced)
	if hasSelection or #lines > 1 then
		self:setSelection(blockStart, blockStart + #replaced)
	else
		self.TextBox.CursorPosition = math.max(blockStart, first + (#replaced - #block))
	end
end

-- Shift+Alt+A: wrap the selection in a block comment, or unwrap it.
function CodeEditor:toggleBlockComment()
	local language = self.activeDocument and self.activeDocument.language
	if not language then
		return
	end
	local open, close = language.blockCommentStart, language.blockCommentEnd
	if not open and language.lineComment == "--" then
		open, close = "--[[", "]]"
	elseif not open and language.lineComment == "//" then
		open, close = "/*", "*/"
	end
	if not open then
		return
	end
	local first, finish = self:getSelection()
	local text = self.TextBox.Text
	local selected = string.sub(text, first, finish - 1)
	local before = string.sub(text, math.max(first - #open, 1), first - 1)
	local after = string.sub(text, finish, finish + #close - 1)
	if before == open and after == close then
		self.TextBox:ReplaceRange(first - #open, finish + #close, selected)
		self:setSelection(first - #open, finish - #open)
	elseif string.sub(selected, 1, #open) == open and string.sub(selected, -#close) == close then
		local inner = string.sub(selected, #open + 1, #selected - #close)
		self.TextBox:ReplaceRange(first, finish, inner)
		self:setSelection(first, first + #inner)
	else
		self.TextBox:ReplaceRange(first, finish, open .. selected .. close)
		self:setSelection(first + #open, finish + #open)
	end
end

-- Shift+Alt+Right / Shift+Alt+Left: smart select, remembering each step so
-- shrinking walks back.
function CodeEditor:expandSelection()
	local first, finish = self:getSelection()
	self.selectionStack = self.selectionStack or {}
	local top = self.selectionStack[#self.selectionStack]
	if not (top and top.first == first and top.finish == finish) then
		self.selectionStack = {}
	end
	table.insert(self.selectionStack, { first = first, finish = finish })
	local text = self.TextBox.Text
	if first == finish then
		local wordStart, wordFinish = first, first
		while wordStart > 1 and string.match(string.sub(text, wordStart - 1, wordStart - 1), "[%w_]") do
			wordStart -= 1
		end
		while wordFinish <= #text and string.match(string.sub(text, wordFinish, wordFinish), "[%w_]") do
			wordFinish += 1
		end
		if wordFinish > wordStart then
			self:setSelection(wordStart, wordFinish)
			table.insert(self.selectionStack, { first = wordStart, finish = wordFinish, mark = true })
			return
		end
	end
	self:selectEnclosing()
	local newFirst, newFinish = self:getSelection()
	table.insert(self.selectionStack, { first = newFirst, finish = newFinish, mark = true })
end

function CodeEditor:shrinkSelection()
	local stack = self.selectionStack
	if not stack or #stack < 2 then
		return
	end
	table.remove(stack) -- current
	local previous = table.remove(stack)
	if previous then
		self:setSelection(previous.first, previous.finish)
		if #stack > 0 then
			table.insert(stack, { first = previous.first, finish = previous.finish, mark = true })
		end
	end
end

function CodeEditor:wordAtCursor()
	local text = self.TextBox.Text
	local cursor = math.max(self.TextBox.CursorPosition or 1, 1)
	local wordStart, wordFinish = cursor, cursor
	while wordStart > 1 and string.match(string.sub(text, wordStart - 1, wordStart - 1), "[%w_]") do
		wordStart -= 1
	end
	while wordFinish <= #text and string.match(string.sub(text, wordFinish, wordFinish), "[%w_]") do
		wordFinish += 1
	end
	if wordFinish <= wordStart then
		return nil
	end
	return string.sub(text, wordStart, wordFinish - 1), wordStart, wordFinish
end

-- F12: jump to where the identifier under the cursor is declared in this
-- document, preferring the nearest declaration above the cursor.
function CodeEditor:goToDefinition()
	local name, wordStart = self:wordAtCursor()
	if not name then
		return
	end
	local text = "\n" .. self.TextBox.Text
	local escaped = escapePattern(name)
	local tail = "%f[^%w_]"
	-- Each pattern captures the position where the name starts.
	local patterns = {
		"local%s+function%s+()" .. escaped .. tail,
		"\n%s*function%s+()" .. escaped .. "%s*%(",
		"function%s+[%w_%.]+[%.:]()" .. escaped .. "%s*%(",
		"local%s+()" .. escaped .. tail,
		"local%s+[%w_]+%s*[:%w_%s<>%?]-,%s*()" .. escaped .. tail,
		"for%s+()" .. escaped .. tail,
		"for%s+[%w_]+%s*,%s*()" .. escaped .. tail,
		"function[^\n%(]*%([^%)]-%f[%w_]()" .. escaped .. tail,
		"type%s+()" .. escaped .. tail,
		"\n[ \t]*()" .. escaped .. "%s*=[^=]",
	}
	local cursor = wordStart + 1 -- account for the leading "\n"
	local best
	for _, pattern in ipairs(patterns) do
		for position in string.gmatch(text, pattern) do
			if position ~= cursor then
				local better = best == nil or (position < cursor and (best > cursor or position > best))
				if better then
					best = position
				end
			end
		end
	end
	if not best then
		self:notify("No definition found for '" .. name .. "'")
		return
	end
	local line, column = lineColumn(self.TextBox.Text, best - 1)
	self.TextBox:GoToLine(line, column, #name)
end

-- Shift+F12: select every reference to the identifier under the cursor.
function CodeEditor:findReferences()
	local name = self:wordAtCursor()
	if not name then
		return
	end
	self.TextBox:SelectAllOccurrences()
	self:notify(tostring(self.TextBox.CursorCount) .. " references to '" .. name .. "'")
end

-- F2: rename the identifier under the cursor by editing every whole-word
-- occurrence at once.
function CodeEditor:renameSymbol()
	local name = self:wordAtCursor()
	if not name then
		self:notify("Rename: place the cursor on an identifier")
		return
	end
	self.TextBox:SelectAllOccurrences()
	self:notify(
		"Renaming " .. tostring(self.TextBox.CursorCount) .. " occurrences of '" .. name .. "' · Esc to finish"
	)
end

-- Ctrl+K Ctrl+X: remove trailing whitespace.
function CodeEditor:trimTrailingWhitespace()
	local box = self.TextBox
	local text = box.Text
	local cleaned = string.gsub(text, "[ \t]+(\r?\n)", "%1")
	cleaned = string.gsub(cleaned, "[ \t]+$", "")
	if cleaned ~= text then
		local cursor = box.CursorPosition
		box:ReplaceRange(1, #text + 1, cleaned)
		box.CursorPosition = math.min(cursor, #cleaned + 1)
	end
end

-- Shift+Alt+F: format the document (whitespace clean-up and re-indent).
function CodeEditor:formatDocument()
	if not self:hasDocument() then
		return
	end
	self:trimTrailingWhitespace()
	self:notify("Formatted document")
end

-- Ctrl+K Ctrl+I: show the diagnostic or hover info at the cursor.
function CodeEditor:showHoverAtCursor()
	if self:monacoActive() then
		return
	end

	local cursor = self.TextBox.CursorPosition
	local ok, diagnostic = pcall(function()
		return self.TextBox:DiagnosticAtCursor()
	end)
	if ok and diagnostic then
		self:showDiagnosticPopup(diagnostic)
		self.diagnosticPinned = true
		self.pinnedCursor = cursor
		return
	end
	local name = self:wordAtCursor()
	if name and self.showHoverFor then
		self:showHoverFor(name)
	end
end

function CodeEditor:showCommandPalette()
	if self.commandPalette and self.commandPalette:IsOpen() then
		self.commandPalette:Close()
		return true
	end

	if not self.commandPalette then
		local editor = self
		self.commandPalette = UI.commandPalette({
			placeholder = "Type a command or search…",
			items = {
				{
					id = "find",
					label = "Find",
					group = "Editor",
					shortcut = "Ctrl+F",
					command = function()
						editor:openFind(false)
					end,
				},
				{
					id = "replace",
					label = "Find and Replace",
					group = "Editor",
					shortcut = "Ctrl+H",
					command = function()
						editor:openFind(true)
					end,
				},
				{
					id = "symbols",
					label = "Go to Symbol",
					group = "Navigation",
					shortcut = "Ctrl+Shift+O",
					command = function()
						editor:showSymbols()
					end,
				},
				{
					id = "rename",
					label = "Rename Symbol",
					group = "Editor",
					shortcut = "F2",
					command = function()
						editor:renameSymbol()
					end,
				},
				{
					id = "format",
					label = "Format Document",
					group = "Editor",
					command = function()
						editor:formatDocument()
					end,
				},
				{
					id = "comment",
					label = "Toggle Line Comment",
					group = "Editor",
					command = function()
						editor:toggleComment()
					end,
				},
				{
					id = "case",
					label = "Cycle Case",
					group = "Editor",
					command = function()
						editor:toggleCase()
					end,
				},
				{
					id = "reopen",
					label = "Reopen Closed Editor",
					group = "Navigation",
					shortcut = "Ctrl+Shift+T",
					command = function()
						editor:reopenClosed()
					end,
				},
			},
		})
	end

	self.commandPalette:Open()
	return true
end

function CodeEditor:handleVim(key)
	if not Preferences.get("vimMode") or modifierHeld() or altHeld() then
		return false
	end
	local K = Enum.KeyCode
	if key == K.Escape then
		self.vimInsert = false
		self.TextBox.TextEditable = false
		self:dismissSuggestions()
		self:notify("-- NORMAL --")
		return true
	end
	if self.vimInsert then
		return false
	end
	local box = self.TextBox
	local cursor = math.max(1, box.CursorPosition)
	local first, last = lineBounds(box.Text, cursor)
	local function moveLine(direction)
		local line, column = lineColumn(box.Text, cursor)
		self:GoToLine(math.clamp(line + direction, 1, box.LineCount), column)
	end
	if key == K.I then
		self.vimInsert = true
		box.TextEditable = true
		self:notify("-- INSERT --")
	elseif key == K.H then
		if cursor > first then
			box.CursorPosition = utf8.offset(box.Text, -1, cursor) or first
		end
	elseif key == K.L then
		if cursor < last then
			box.CursorPosition = utf8.offset(box.Text, 2, cursor) or last
		end
	elseif key == K.J then
		moveLine(1)
	elseif key == K.K then
		moveLine(-1)
	elseif key == K.Zero then
		box.CursorPosition = first
	elseif key == K.Four and shiftHeld() then
		box.CursorPosition = last
	elseif key == K.X and cursor < last then
		box.TextEditable = true
		box:ReplaceRange(cursor, utf8.offset(box.Text, 2, cursor) or last, "")
		box.TextEditable = false
	elseif key == K.O then
		box.TextEditable = true
		self:insertLine(shiftHeld())
		self.vimInsert = true
		self:notify("-- INSERT --")
	end
	return true
end

function CodeEditor:wireEditor()
	self:connect(self.TextBox.TextChanged, function()
		local text = self.TextBox.Text

		if self.suppressTextSync then
			self.lastText = text

			return
		end

		local previousText = self.lastText
		self.lastText = text
		local cursorPos = nil
		local cachedCursor = self._cursorCache
		if cachedCursor ~= nil and previousText ~= nil then
			local windowFrom = math.max(1, cachedCursor - 66)
			if #text == #previousText + 1 then
				local windowEnd = math.min(#text, cachedCursor + 63)
				if
					string.sub(text, windowFrom, cachedCursor - 1)
						== string.sub(previousText, windowFrom, cachedCursor - 1)
					and string.sub(text, cachedCursor + 1, windowEnd)
						== string.sub(previousText, cachedCursor, windowEnd - 1)
				then
					cursorPos = cachedCursor + 1
				end
			elseif #text == #previousText - 1 and cachedCursor >= 2 then
				local windowEnd = math.min(#text, cachedCursor + 62)
				if
					string.sub(text, windowFrom, cachedCursor - 2)
						== string.sub(previousText, windowFrom, cachedCursor - 2)
					and string.sub(text, cachedCursor - 1, windowEnd)
						== string.sub(previousText, cachedCursor, windowEnd + 1)
				then
					cursorPos = cachedCursor - 1
				end
			end
		end
		if cursorPos == nil then
			cursorPos = self.TextBox.CursorPosition
		end
		self._cursorCache = cursorPos
		self._cursorAt = os.clock()
		self._selCacheAt = nil

		if
			self.activeDocument ~= nil
			and self.activeDocument.folds ~= nil
			and #self.activeDocument.folds > 0
			and not self.foldingOperation
		then
			self:restoreFoldedEdit(self.activeDocument)
			text = self.lastText
		end

		local actualCursor = self.TextBox.CursorPosition
		self._cursorCache = actualCursor
		self._cursorAt = os.clock()
		self._selCacheAt = nil
		local autoChanged = self:autoEdit(text, previousText, actualCursor)

		if self.activeDocument ~= nil then
			self.activeDocument.source = text
			self:updateShaderStatus(self.activeDocument)

			self:scheduleCommit(self.activeDocument)
		end

		self:refreshDiagnostics()

		if self.applyingSuggestion then
			self:renderArgumentHint()
		else
			self:refreshSuggestions()
		end

		if self.findVisible then
			self:scanFindMatches()
			self:updateFindCount()
		end

		if self.goToVisible then
			self:updateGoToHint()
		end

		if self.activeDocument ~= nil then
			self:refreshFoldScan(self.activeDocument)
		end

		if autoChanged then
			self.lastText = self.TextBox.Text
			if self.activeDocument ~= nil then
				self.activeDocument.source = self.lastText
			end
		end
	end)

	self:connect(self.findInput.TextChanged, function()
		self:runFind(0)
	end)

	self:connect(self.findInput.KeyDown, function(input)
		local keyCode = input and input.KeyCode

		if keyCode == Enum.KeyCode.Escape then
			self.findInput.KeyHandled = true
			self:closeFind()
		elseif keyCode == Enum.KeyCode.Return or keyCode == Enum.KeyCode.KeypadEnter then
			self:runFind(shiftHeld() and -1 or 1)
			self.findInput.KeyHandled = true
		elseif keyCode == Enum.KeyCode.H and modifierHeld() then
			self:setReplaceMode(true)
			self.replaceInput:CaptureFocus()
			self.findInput.KeyHandled = true
		end
	end)

	self:connect(self.replaceInput.KeyDown, function(input)
		local keyCode = input and input.KeyCode

		if keyCode == Enum.KeyCode.Escape then
			self.replaceInput.KeyHandled = true
			self:closeFind()
		elseif keyCode == Enum.KeyCode.Return or keyCode == Enum.KeyCode.KeypadEnter then
			if modifierHeld() then
				self:replaceAll()
			else
				self:replaceCurrent()
			end

			self.replaceInput.KeyHandled = true
		end
	end)

	self:connect(self.goToInput.TextChanged, function()
		self:updateGoToHint()
	end)

	self:connect(self.goToInput.KeyDown, function(input)
		local keyCode = input and input.KeyCode

		if keyCode == Enum.KeyCode.Escape then
			self:closeGoTo()
			self.goToInput.KeyHandled = true
		elseif keyCode == Enum.KeyCode.Return or keyCode == Enum.KeyCode.KeypadEnter then
			local requested = tonumber(self.goToInput.Text)

			self:closeGoTo(true)

			if requested ~= nil then
				self:GoToLine(requested)
			else
				self.TextBox:CaptureFocus()
			end

			self.goToInput.KeyHandled = true
		end
	end)

	self:connect(self.TextBox.FocusLost, function()
		task.defer(function()
			if not self.destroyed and UI.isAlive(self.TextBox) and not self.TextBox:IsFocused() then
				self:dismissSuggestions()
			end
		end)
	end)

	self:connect(self.TextBox.MouseMoved, function(x, y)
		self:invalidateCursor()
		self.lastMouse = Vector2.new(x, y)

		if self:monacoActive() then
			return
		end

		local absolute = self.TextBox.AbsolutePosition
		local point = Vector2.new(x - absolute.X, y - absolute.Y)

		local positionOk, position = pcall(function()
			return self.TextBox:PositionAtPoint(point.X, point.Y)
		end)
		if not positionOk then
			position = nil
		end
		if position ~= nil then
			if position == self.lastHoverPosition then
				return
			end
			self.lastHoverPosition = position
		end

		local hit = self.TextBox:DiagnosticAtPoint(point.X, point.Y)
		local current = self.currentDiagnostic

		if
			Preferences.get("hoverDocumentation")
			and hit ~= nil
			and current ~= nil
			and UI.shared().scriptDiagnostics
		then
			for _, diagnostic in ipairs(self.diagnostics or {}) do
				if
					diagnostic.Line == hit.Line
					and diagnostic.Column == hit.Column
					and diagnostic.Message == hit.Message
				then
					hit = diagnostic
					break
				end
			end
			self:showDiagnosticPopup(hit)
		elseif not self.diagnosticPinned then
			if not (self:isLuauDocument() and Preferences.get("hoverDocumentation")) or position == nil then
				self:hideDiagnosticPopup()
				return
			end

			local text = self.lastText or self.TextBox.Text
			local first, finish = identifierAt(text, position)
			if not first then
				self.lastHoverKey = nil
				self.lastHoverDiagnostic = nil
				self:hideDiagnosticPopup()
				return
			end

			local word = string.sub(text, first, finish - 1)
			local receiver = string.match(string.sub(text, 1, first - 1), "([%w_%.:]+[%.:])$") or ""
			local hoverKey = receiver .. word .. "\0" .. (self.aliasSource or "")

			if hoverKey == self.lastHoverKey then
				if self.lastHoverDiagnostic ~= nil then
					self:showDiagnosticPopup(self.lastHoverDiagnostic)
				end
				return
			end

			self.lastHoverKey = hoverKey
			self.lastHoverDiagnostic = nil

			local params, returns = lookupSignature(
				receiver .. word,
				self:ensureAliases(),
				self.activeDocument,
				self.lastText or self.TextBox.Text
			)
			if params then
				local diagnostic = {
					Kind = "API documentation",
					Line = 1,
					Column = 1,
					Message = word
						.. "("
						.. table.concat(params, ", ")
						.. ")"
						.. (returns and " → " .. returns or ""),
					Hover = true,
				}
				self.lastHoverDiagnostic = diagnostic
				self:showDiagnosticPopup(diagnostic)
			else
				self:hideDiagnosticPopup()
			end
		end
	end)

	self:connect(self.TextBox.MouseLeave, function()
		if not self.diagnosticPinned then
			self:hideDiagnosticPopup()
		end
	end)

	self:connect(self.TextBox.KeyDown, function(input)
		self:invalidateCursor()
		local keyCode = input and input.KeyCode

		if keyCode == nil then
			return
		end

		if self:handleVim(keyCode) then
			self.TextBox.KeyHandled = true
			return
		end

		local shortcuts = Preferences.get("enableKeyboardShortcuts")
		local enter = keyCode == Enum.KeyCode.Return or keyCode == Enum.KeyCode.KeypadEnter
		if
			shortcuts
			and not (#self.suggestions > 0 and not modifierHeld() and not altHeld())
			and self:handleShortcut(keyCode)
		then
			self.TextBox.KeyHandled = true

			return
		end

		if shortcuts and keyCode == Enum.KeyCode.F9 then
			local currentScript = self:ActiveScript()
			local toggleBreakpoint = UI.shared().toggleDebugBreakpoint
			if currentScript and type(toggleBreakpoint) == "function" then
				local currentLine = lineColumn(self.TextBox.Text, math.max(self.TextBox.CursorPosition or 1, 1))
				if toggleBreakpoint(currentScript, currentLine) then
					self:notify("Breakpoint toggled · line " .. tostring(currentLine))
				else
					self:notify("Could not update breakpoint · see Debugger panel")
				end
				self.TextBox.KeyHandled = true
				return
			end
		end

		if keyCode == Enum.KeyCode.Escape then
			local leftSnippet = self.snippetSession ~= nil
			self.snippetSession = nil

			if self.goToVisible then
				self:closeGoTo()
				self.TextBox.KeyHandled = true

				return
			end

			if self.findVisible then
				self:closeFind()
				self.TextBox.KeyHandled = true

				return
			end

			if #self.suggestions > 0 or self.Hint.Visible or leftSnippet then
				self:dismissSuggestions()
				self.TextBox.KeyHandled = true
			end

			return
		end

		if
			keyCode == Enum.KeyCode.Tab
			and self.snippetSession ~= nil
			and #self.suggestions == 0
			and not self:monacoActive()
			and not modifierHeld()
			and not altHeld()
		then
			if self:snippetJump(shiftHeld() and -1 or 1) then
				self.TextBox.KeyHandled = true

				return
			end
		end

		if enter and self:monacoActive() then
			return
		end
		if enter and Preferences.get("enterNewline") then
			self:dismissSuggestions()
			return
		end
		if enter and #self.suggestions == 0 and not shiftHeld() then
			self.TextBox.KeyHandled = true
			self:saveActive()
			return
		end
		if #self.suggestions == 0 or self:monacoActive() then
			return
		end

		if keyCode == Enum.KeyCode.Up then
			self:moveSuggestion(-1)
			self.TextBox.KeyHandled = true
		elseif keyCode == Enum.KeyCode.Down then
			self:moveSuggestion(1)
			self.TextBox.KeyHandled = true
		elseif keyCode == Enum.KeyCode.Return or keyCode == Enum.KeyCode.Tab or keyCode == Enum.KeyCode.KeypadEnter then
			self:acceptSuggestion()
			self.TextBox.KeyHandled = true
		end
	end)
end

return CodeEditor
