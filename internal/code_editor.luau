if (IsServer or IsClient) or IsPlaytest then
	return nil
end

local UI = require("@internal/editor_ui")
local CodeWidgets = require("@internal/code_widgets")

local Languages = require("@internal/code_languages")
local Preferences = require("@internal/preferences")
local CodeTheme = require("@internal/code_theme")
local TextService = game:GetService("TextService")
local UserInputService = game:GetService("UserInputService")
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

local EDITOR_THEME_COLOR_KEYS = {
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

local function themeColorHex(color)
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

local function buildEditorTheme()
	local source = UI.tokens.color
	local colors = {}

	for _, key in ipairs(EDITOR_THEME_COLOR_KEYS) do
		local value = themeColorHex(source[key])
		if value then
			colors[key] = value
		end
	end

	local panel = source.panel or source.canvas or Color3.new(0, 0, 0)
	local luminance = panel.R * 0.2126 + panel.G * 0.7152 + panel.B * 0.0722
	local font = UI.tokens.font or {}
	local chosenFont = CodeTheme.font()
	if chosenFont then
		font = { family = chosenFont }
	end

	return {
		base = luminance > 0.45 and "vs" or "vs-dark",
		colors = colors,
		tokens = CodeTheme.overrides(),
		font = {
			family = font.family or "builtin://fonts/JetBrainsMono-Regular.ttf",
			weight = enumName(font.weight, "Regular"),
			style = enumName(font.style, "Normal"),
		},
	}
end

local CODE_FONT = "builtin://fonts/JetBrainsMono-Regular.ttf"

local function codeFont()
	local family = UI.tokens.font and UI.tokens.font.family
	return type(family) == "string" and family or CODE_FONT
end

local function focusedHighlight()
	local panel = UI.tokens.color.panel or Color3.new(0, 0, 0)
	return panel.R * 0.2126 + panel.G * 0.7152 + panel.B * 0.0722 > 0.45 and "#0066BF" or "#2AAAFF"
end

local TAB_STRIP_HEIGHT = 26
local STATUS_HEIGHT = 20
local GOTO_WIDTH = 600
local GOTO_HEIGHT = 64
local TAB_MIN_WIDTH = 104
local TAB_MAX_WIDTH = 240
local TAB_CLOSE_SIZE = 18
local TAB_FONT = "builtin://fonts/Montserrat-Regular.ttf"

local CODE_TEXT_SIZE = 14

local SUGGEST_WIDTH = 430
local SUGGEST_ROW_HEIGHT = 19
local SUGGEST_MAX_ROWS = 12
local SUGGEST_PADDING = 0
local SUGGEST_ICON_SIZE = 16
local SUGGEST_LABEL_X = 22
local SUGGEST_DETAILS_WIDTH = 330

local DIAGNOSTIC_WIDTH = 500
local DIAGNOSTIC_FOOTER_HEIGHT = 23
local HOVER_DELAY = 0.3
local DIAGNOSTIC_DELAY = 0.18

local COMMIT_DELAY = 0.35
local MAX_CLOSED_TABS = 10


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
	listOf("Global", "game workspace script plugin shared _G"),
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

local function collectBuiltinMembers(path)
	return BUILTIN_MEMBERS[path] or BUILTIN_MEMBERS_LOWER[string.lower(path)]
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
local fittedText = {}
local fittedCount = 0

local function textWidth(text, size)
	return TextService:GetTextSize(text, size, codeFont(), Vector2.new(100000, 100)).X
end

local function fitText(text, size, width)
	text = string.match(text, "^[^\n]*")
	local key = codeFont() .. "\0" .. size .. "\0" .. math.floor(width) .. "\0" .. text
	local cached = fittedText[key]
	if cached ~= nil then
		return cached
	end

	local result = text
	if width <= 0 then
		result = ""
	elseif textWidth(text, size) > width then
		local low, high = 0, utf8.len(text) or #text
		while low < high do
			local middle = math.ceil((low + high) / 2)
			local stop = (utf8.offset(text, middle + 1) or #text + 1) - 1
			if textWidth(string.sub(text, 1, stop) .. "…", size) <= width then
				low = middle
			else
				high = middle - 1
			end
		end
		result = low > 0 and string.sub(text, 1, (utf8.offset(text, low + 1) or #text + 1) - 1) .. "…" or ""
	end

	if fittedCount >= 2000 then
		fittedText, fittedCount = {}, 0
	end
	fittedText[key] = result
	fittedCount += 1
	return result
end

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

local function memberWords(source, names, separator, prefix)
	local words, seen, once = {}, {}, {}
	if names == nil then
		return words
	end
	local pattern = "()%f[%w_]" .. table.concat(names, "[%.:]") .. (separator == ":" and ":" or "[%.:]") .. "([%a_][%w_]*)"
	for start, word in string.gmatch(source, pattern) do
		local before = string.sub(source, start - 1, start - 1)
		if start > 1 and (before == "." or before == ":") then
			continue
		end
		if not seen[word] and (word ~= prefix or once[word]) then
			seen[word] = true
			table.insert(words, { name = word, kind = separator == ":" and "Method" or "Member" })
			if #words >= 1000 then
				break
			end
		end
		once[word] = true
	end
	return words
end

local function collectDocumentWords(source)
	local words = {}
	local seen = {}
	local _, code = bracketPairs(source, true)

	for start, word in string.gmatch(code, "()%f[%w_]([%a_][%w_]*)") do
		local entry = seen[word]
		if entry ~= nil then
			entry.count += 1
			continue
		end

		local before = string.sub(code, start - 1, start - 1)
		if start > 1 and (before == ":" or (before == "." and string.sub(code, start - 2, start - 1) ~= "..")) then
			continue
		end
		if string.match(string.sub(code, math.max(1, start - 4), start - 1), ":[ \t]+$") then
			continue
		end
		if #words < 5000 then
			entry = { name = word, kind = "Local", count = 1 }
			seen[word] = entry
			table.insert(words, entry)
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
	SetTheme = "theme",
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

local function insideFunctionBody(code)
	local blocks = {}
	for start, word in string.gmatch(code, "()%f[%w_]([%a_][%w_]*)") do
		if word == "function" or word == "do" or word == "repeat" then
			table.insert(blocks, word)
		elseif word == "if" then
			local before = string.match(string.sub(code, math.max(1, start - 200), start - 1), "([^\n]*)$")
			before = string.gsub(before, "%s+$", "")
			local last = string.match(before, "[%a_][%w_]*$")
			if
				before == ""
				or last == "then"
				or last == "do"
				or last == "else"
				or last == "repeat"
				or string.match(before, "[;%)]$")
			then
				table.insert(blocks, word)
			end
		elseif word == "end" or word == "until" then
			table.remove(blocks)
		end
	end
	return table.find(blocks, "function") ~= nil
end

local function callContextAt(text, cursor)
	local limit = math.max(cursor - 1, 0)
	local from = math.max(1, limit - 8191)
	if from > 1 then
		from = (string.find(text, "\n", from, true) or from - 1) + 1
	end
	if from > limit then
		return nil
	end
	local _, code = bracketPairs(string.sub(text, from, limit), true)
	local depth = 0
	local open = nil

	for index = #code, 1, -1 do
		local byte = string.byte(code, index)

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

	local callee = string.sub(text, chainStart(text, from + open - 1), from + open - 2)

	if callee == "" or insideFunctionBody(string.sub(code, open + 1)) then
		return nil
	end

	local index = 0
	local nested = 0

	for position = open + 1, #code do
		local byte = string.byte(code, position)

		if byte == 40 or byte == 91 or byte == 123 then
			nested += 1
		elseif byte == 41 or byte == 93 or byte == 125 then
			nested -= 1
		elseif byte == 44 and nested == 0 then
			index += 1
		end
	end

	return callee, index, from + open - 1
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
local customClassBuiltAt = 0
local projectScriptList = nil
local projectScriptsBuiltAt = 0
local scriptClassCache = setmetatable({}, { __mode = "k" })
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

local function parseCustomClasses(source)
	local classes = {}
	if string.find(source, "Classes%s*%.%s*define") == nil then
		return classes
	end

	local brackets, code = bracketPairs(source, true)
	if code == nil then
		return classes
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
			classes[name] = spec
		end
		position = open + 1
	end
	return classes
end

local function projectScripts()
	local now = os.clock()
	if projectScriptList ~= nil and now - projectScriptsBuiltAt < 5 then
		return projectScriptList
	end
	projectScriptList = {}
	projectScriptsBuiltAt = now
	for _, service in ipairs(game:GetChildren()) do
		pcall(function()
			if service:IsA("CoreGui") then
				return
			end
			for _, object in ipairs(service:GetDescendants()) do
				if object:IsA("BaseScript") or object:IsA("ModuleScript") then
					table.insert(projectScriptList, object)
				end
			end
		end)
	end
	return projectScriptList
end

local function scriptCustomClasses(object)
	local ok, source = pcall(function()
		return object.Parent ~= nil and object.Source or nil
	end)
	if not ok or type(source) ~= "string" then
		return nil
	end
	local cached = scriptClassCache[object]
	if cached == nil or cached.source ~= source then
		cached = { source = source, classes = parseCustomClasses(source) }
		scriptClassCache[object] = cached
	end
	return cached.classes
end

local function collectCustomClasses(source)
	source = type(source) == "string" and source or ""
	local now = os.clock()
	if customClassSource == source and now - customClassBuiltAt < 2 then
		return customClassCache
	end
	customClassSource = source
	customClassBuiltAt = now
	customClassCache = {}
	for _, object in ipairs(projectScripts()) do
		for name, spec in pairs(scriptCustomClasses(object) or {}) do
			customClassCache[name] = spec
		end
	end
	for name, spec in pairs(parseCustomClasses(source)) do
		customClassCache[name] = spec
	end
	return customClassCache
end

local function apiDefinitions()
	if apiCache then
		return apiCache
	end
	local data = { classes = {}, globals = {}, types = {}, aliases = {} }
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
						kind = (fieldType == "KinemiumSignal" or fieldType:find("ScriptSignal", 1, true)) and "Event" or "Property",
						detail = fieldType,
					}
				end
			end
		else
			local alias = line:match("^export type ([%w_]+)") or line:match("^type ([%w_]+)")
			if alias then
				data.types[alias] = true
				data.aliases[alias] = line:match("=%s*([%a_][%w_]*)%s*$")
			end
			local static = line:match("^declare ([%w_]+): {%s*$")
			if static then
				global = {}
				data.globals[static] = global
			elseif global then
				local field, fieldType = line:match("^%s+([%w_]+): (.+),$")
				if field then
					local callable = fieldType:match("^[%(<]") ~= nil and fieldType:find("->", 1, true) ~= nil
					local ret = callable and fieldType:match("%-%>%s*([%w_]+%??)%s*%)*%s*$") or nil
					global[field] = {
						name = field,
						kind = callable and "Function" or "Property",
						detail = callable and (ret and "-> " .. ret or "function") or fieldType,
						documentation = callable and (string.gsub(fieldType, "%) & %(", ")\n(")) or nil,
						returns = ret,
					}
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
	local name = annotation:match("^%s*([%w_]+)%??%s*$") or annotation:match("^%s*([%w_]+)%s*<.*>%??%s*$")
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
	if api.classes[current] == nil and classParents[current] == nil then
		current = api.aliases[current] or current
	end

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
	end

	local visible = {}
	for _, entry in ipairs(result.list) do
		if string.sub(entry.name, 1, 2) ~= "__" then
			table.insert(visible, entry)
		end
	end
	result.list = visible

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

		local info = classMembers(typeName, source)
		if #info.list > 0 then
			return methodsOnly and filterMethods(info.list) or info.list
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
			local entry = value ~= nil and classMembers(typeof(value), source).map[name]
			local returned = entry and typeNameOf(entry.returns)
			return returned and virtualOf(returned) or nil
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
		if entry and entry.kind == "Event" then
			return virtualOf("KinemiumSignal")
		end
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
	if entry and entry.kind == "Event" then
		return virtualOf("KinemiumSignal")
	end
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

		if value == nil and first.name == "plugin" and (aliases == nil or aliases.plugin == nil) then
			value = virtualOf("Plugin")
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

	for name, position in string.gmatch(code, "%f[%w_]local[ \t]+([%a_][%w_]*)[ \t]*=()") do
		position = string.match(source, "^[ \t]*()", position)
		local rhs = string.match(source, "^[^\n]+", position) or ""
		local open = string.match(code, "^require%s*()%(", position)
		if open ~= nil and brackets[open] ~= nil then
			rhs = "require(" .. string.sub(source, open + 1, brackets[open] - 1) .. ")"
		else
			rhs = string.gsub(rhs, "%s*%-%-.*$", "")
			rhs = string.gsub(rhs, "[%s;]+$", "")
		end

		if rhs:match('^"[^"]*"$') or rhs:match("^'[^']*'$") or rhs:match("^`[^`]*`$") then
			aliases[name] = { typeName = "string" }
			continue
		end

		local segments, _, endsWithSeparator = parseChain(rhs)
		if segments ~= nil and not endsWithSeparator and #segments > 0 then
			aliases[name] = segments
		else
			aliases[name] = {}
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

	if provider == "theme" then
		local className = isVirtual(receiver) and receiver.typeName or instanceClassName(receiver)
		if className ~= "Plugin" then
			return nil
		end

		local out = {}
		for _, name in ipairs(UI.getThemes()) do
			table.insert(out, { name = name, kind = "Value", detail = "Theme" })
		end
		return out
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

	self:refreshEditorTheme()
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
	self.diagnosticPinned = false
	self.pinnedCursor = nil
	self.lastMouse = Vector2.new(0, 0)
	self.lastText = ""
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
		AutoClose = true,
		TextSize = CODE_TEXT_SIZE,
		Visible = false,
		Active = true,
		AutoIndent = true,
		ShowMinimap = true,
		ShowWhitespace = true,
		BackgroundTransparency = 1,
	}, parent)

	self:bindTheme(editor, "BackgroundColor3", function()
		return CodeTheme.override("background") or C("input")
	end)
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
		C("panelRaised"),
		0
	)

	popup.Name = "SuggestionPopup"
	popup.Visible = false
	popup.Active = true
	popup.ClipsDescendants = true

	self:bindTheme(popup, "BackgroundColor3", "panelRaised")
	self:addStroke(popup, "border", 1, 0)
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
		C("panelRaised"),
		0
	)

	hint.Name = "ArgumentHint"
	hint.Visible = false

	self:bindTheme(hint, "BackgroundColor3", "panelRaised")
	self:addStroke(hint, "border", 1, 0)

	self.HintContent = transparentFrame(hint, "Content")

	local diagnostic = UI.frame(
		suggestionLayer,
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(DIAGNOSTIC_WIDTH, 54),
		C("panelRaised"),
		0
	)

	diagnostic.Name = "DiagnosticPopup"
	diagnostic.Visible = false
	diagnostic.Active = false
	diagnostic.ClipsDescendants = true
	diagnostic.ZIndex = 100

	self:bindTheme(diagnostic, "BackgroundColor3", "panelRaised")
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

	self.DiagnosticContent = transparentFrame(diagnostic, "Content")
	self.DiagnosticContent.ZIndex = 101

	local diagnosticFooter = UI.frame(
		diagnostic,
		UDim2.new(0, 0, 1, -DIAGNOSTIC_FOOTER_HEIGHT),
		UDim2.new(1, 0, 0, DIAGNOSTIC_FOOTER_HEIGHT),
		C("surface"),
		0
	)
	diagnosticFooter.ZIndex = 102
	self:bindTheme(diagnosticFooter, "BackgroundColor3", "surface")
	local footerBorder = UI.separator(diagnosticFooter, UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 1), C("border"))
	self:bindTheme(footerBorder, "BackgroundColor3", "border")

	local diagnosticTitle =
		UI.label(diagnosticFooter, "", UDim2.fromOffset(8, 1), UDim2.new(1, -16, 1, -1), 12, C("text"))
	diagnosticTitle.ZIndex = 103
	self:bindTheme(diagnosticTitle, "TextColor3", "text")

	self.TabStrip = tabStrip
	self.TextBox = editor
	self.SuggestionLayer = suggestionLayer
	self.Popup = popup
	self.Hint = hint
	self.DiagnosticPopup = diagnostic
	self.DiagnosticTitle = diagnosticTitle
	self.DiagnosticFooter = diagnosticFooter
	self.diagnosticSerial = 0
	self.hoverSerial = 0
	self.rows = {}

	local function styleInput(input)
		self:bindTheme(input, "BackgroundColor3", "input")
		self:bindTheme(input, "TextColor3", "text")
		self:bindTheme(input, "PlaceholderColor3", "muted")
	end

	local goTo = UI.frame(
		suggestionLayer,
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(GOTO_WIDTH, GOTO_HEIGHT),
		C("panelRaised"),
		6
	)

	goTo.Name = "GoToLineWidget"
	goTo.Visible = false
	goTo.Active = true
	goTo.ClipsDescendants = true

	self:bindTheme(goTo, "BackgroundColor3", "panelRaised")
	self:addStroke(goTo, "border", 1, 0)

	self.goToInput = UI.create("TextBox", {
		Name = "GoToInput",
		Size = UDim2.new(1, -16, 0, 26),
		Position = UDim2.fromOffset(8, 8),
		BorderSizePixel = 0,
		Text = "",
		TextSize = 13,
		ClearTextOnFocus = false,
	}, goTo)

	styleInput(self.goToInput)
	self:addStroke(self.goToInput, "focus", 1, 0)

	self.goToHint = UI.label(goTo, "", UDim2.fromOffset(14, 38), UDim2.new(1, -28, 0, 22), 13, C("text"))
	self:bindTheme(self.goToHint, "TextColor3", "text")

	self.GoTo = goTo
	self.goToVisible = false

	self.popupTarget = Vector2.new(0, 0)
	self.hintTarget = Vector2.new(0, 0)
	self.popupSize = Vector2.new(SUGGEST_WIDTH, SUGGEST_ROW_HEIGHT)
	self.hintHeight = 29
	self.hintWidth = 0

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
		autoClosingBrackets = "AutoClose",
		autoClosingQuotes = "AutoCloseQuotes",
		editorTextSize = "TextSize",
	}
	local function applyPreference(key)
		local property = editorProperties[key]
		if property then
			local value = Preferences.get(key)
			if key == "tabSize" then
				value = tonumber(value) or 4
			end
			editor[property] = value
			if key == "autoClosingBrackets" then
				editor.AutoCloseQuotes = Preferences.get("autoClosingQuotes")
			end
		elseif key == "smoothCaret" or key == "reduceMotion" then
			editor.SmoothCaret = Preferences.get("smoothCaret") and not Preferences.get("reduceMotion")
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
		elseif CodeTheme.isEditorKey(key) then
			self:applyTheme()
			if self.syncBackground then
				self.syncBackground()
			end
			self:refreshEditorTheme()
		end
	end
	for key in pairs(editorProperties) do
		applyPreference(key)
	end
	applyPreference("vimMode")
	applyPreference("smoothCaret")
	self:connect(Preferences.Changed, applyPreference)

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
		local color = CodeTheme.override("background")
		local imageVisible = source.Visible and color == nil
		background.Visible = true
		image.Visible = imageVisible
		image.Image = source.Image
		image.ImageColor3 = source.ImageColor3
		image.ScaleType = source.ScaleType
		image.ImageTransparency = source.ImageTransparency
		tint.BackgroundColor3 = color or content.BackgroundColor3
		tint.BackgroundTransparency = color and 0 or content.BackgroundTransparency
		self.TabStrip.BackgroundTransparency = imageVisible and 1 or 0.3
		self.StatusBar.BackgroundTransparency = imageVisible and 1 or 0.3
		self.TextBox.BackgroundTransparency = (imageVisible or color) and 1 or 0.3
		UI.setBackdropEnabled(self.TextBox, false)
	end

	for _, property in ipairs({ "Visible", "Image", "ImageColor3", "ScaleType", "ImageTransparency" }) do
		self:connect(source:GetPropertyChangedSignal(property), syncBackground)
	end
	for _, property in ipairs({ "BackgroundColor3", "BackgroundTransparency" }) do
		self:connect(content:GetPropertyChangedSignal(property), syncBackground)
	end
	self.syncBackground = syncBackground
	syncBackground()
end

function CodeEditor:Destroy()
	if self.destroyed then
		return
	end

	self.destroyed = true
	self:closeColorPicker()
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
	if self.diagnosticShown ~= nil then
		if self.diagnosticPinned and self:cursorPosition() ~= self.pinnedCursor then
			self:hideDiagnosticPopup()
		else
			self:placeDiagnosticPopup()
		end
	end

	if self.goToVisible then
		self:placeGoTo()
	end

	self.statusTimer += delta
	if self.statusTimer >= 1 / 30 then
		self.statusTimer %= 1 / 30
		self:updateStatus()
	end

	if not UI.isAlive(self.Popup) or not UI.isAlive(self.Hint) then
		return
	end

	self:followCursorMoves()

	local popupVisible = self.Popup.Visible
	local hintVisible = self.Hint.Visible

	if not popupVisible and not hintVisible then
		return
	end

	self:updateTargets()

	if popupVisible then
		self.Popup.Position = UDim2.fromOffset(math.floor(self.popupTarget.X), math.floor(self.popupTarget.Y))
	end

	if hintVisible then
		self.Hint.Position = UDim2.fromOffset(math.floor(self.hintTarget.X), math.floor(self.hintTarget.Y))
	end
end

function CodeEditor:reloadDocument(document)
	document.cursor = self.TextBox.CursorPosition
	document.scrollX = self.TextBox.ScrollX
	document.scrollY = self.TextBox.ScrollY
	self:loadDocument(document)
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
								self:reloadDocument(document)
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
								self:reloadDocument(document)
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

local wideText = nil
local wideResult = false

local function isWide(text)
	if text ~= wideText then
		wideText = text
		wideResult = string.find(text, "[\128-\255]") ~= nil and utf8.len(text) ~= nil
	end
	return wideResult
end

local function toByte(text, position)
	if not isWide(text) then
		return position
	end
	return utf8.offset(text, math.max(position, 1)) or #text + 1
end

local function toCharacter(text, position)
	if not isWide(text) then
		return position
	end
	local limit = math.min(position, #text + 1)
	while limit > 1 and limit <= #text and bit32.band(string.byte(text, limit), 0xC0) == 0x80 do
		limit -= 1
	end
	return limit <= 1 and 1 or utf8.len(text, 1, limit - 1) + 1
end

function CodeEditor:caret()
	return toByte(self.TextBox.Text, math.max(self.TextBox.CursorPosition or 1, 1))
end

function CodeEditor:setCaret(position)
	self.TextBox.CursorPosition = toCharacter(self.TextBox.Text, position)
	self:invalidateCursor()
end

function CodeEditor:replaceRange(first, finish, value)
	local text = self.TextBox.Text
	self.TextBox:ReplaceRange(toCharacter(text, first), toCharacter(text, finish), value)
end

function CodeEditor:pointAt(position)
	return self.TextBox:PointAtPosition(toCharacter(self.TextBox.Text, position))
end

function CodeEditor:cursorPosition()
	local now = os.clock()
	local raw = self.TextBox.CursorPosition
	if self._cursorCache ~= nil and self._cursorRaw == raw and self._cursorAt ~= nil and now - self._cursorAt < 0.1 then
		return self._cursorCache
	end
	local value = self:caret()
	self._cursorRaw = raw
	self._cursorCache = value
	self._cursorAt = now
	return value
end

function CodeEditor:invalidateCursor()
	self._cursorCache = nil
	self._cursorAt = nil
end

function CodeEditor:getSelection()
	local box = self.TextBox
	local startPos, endPos = box.SelectionStart, box.SelectionEnd

	if
		type(startPos) ~= "number"
		or type(endPos) ~= "number"
		or startPos < 0
		or endPos < 0
		or startPos == endPos
	then
		local cursor = math.max(self:cursorPosition() or 1, 1)
		return cursor, cursor, false
	end

	local text = box.Text
	return toByte(text, math.min(startPos, endPos)),
		toByte(text, math.max(startPos, endPos)),
		true
end

function CodeEditor:setSelection(first, finish)
	local box = self.TextBox

	if first == finish then
		self:setCaret(first)
		self:invalidateCursor()

		return
	end

	local text = box.Text
	box.SelectionStart = toCharacter(text, first)
	box.SelectionEnd = toCharacter(text, finish)
	self:invalidateCursor()
end

function CodeEditor:isScriptInstance(instance)
	return instance ~= nil and Languages.forInstance(instance) ~= nil
end

function CodeEditor:isLuauDocument()
	return self.activeDocument ~= nil and self.activeDocument.language.luau == true
end

function CodeEditor:tabWidthFor(name)
	local textSize = TextService:GetTextSize(name, fontSize("small"), TAB_FONT, Vector2.new(10000, 10000))

	return math.clamp(math.ceil(textSize.X) + 52, TAB_MIN_WIDTH, TAB_MAX_WIDTH)
end

function CodeEditor:commitDocument(document)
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
	if string.find(text, "^[ \t]*\r?\n", byteOffset) or string.find(text, "^[ \t]*$", byteOffset) then
		prefix = string.gsub(prefix, "[ \t]+$", "")
	end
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
		local function mapped(position)
			return mapTidyPosition(text, stageOne, position)
		end
		local anchor = mapped(selectionAnchor)
		local active = mapped(selectionActive)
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

function CodeEditor:refreshEditorTheme()
	if not UI.isAlive(self.TextBox) then
		return
	end

	local theme = buildEditorTheme()
	local family = theme.font.family
	if type(family) ~= "string" then
		family = CODE_FONT
	end
	if self.editorFontSource ~= family then
		self.editorFontSource = family
		if family:sub(1, 10) == "builtin://" then
			self.TextBox.FontFace = Font.new(family)
		else
			task.spawn(function()
				local readOK, fontData = pcall(function()
					return filesystemRequest("ReadFile", family)
				end)
				if self.destroyed or self.editorFontSource ~= family then
					return
				end
				local loaded = false
				if readOK and type(fontData) == "string" and #fontData > 0 and #fontData <= 16 * 1024 * 1024 then
					local ok, result = pcall(function()
						return self.TextBox:SetEditorFont(fontData)
					end)
					loaded = ok and result == true
				end
				if not loaded then
					self.TextBox.FontFace = Font.new(CODE_FONT)
				end
			end)
		end
	end

	local encodedOK, encoded = pcall(function()
		return HttpService:JSONEncode(theme)
	end)
	if not encodedOK or type(encoded) ~= "string" or #encoded > 64 * 1024 then
		return
	end
	if encoded == self.editorThemeJSON then
		return
	end

	local applied = pcall(function()
		self.TextBox:SetEditorTheme(encoded)
	end)
	if applied then
		self.editorThemeJSON = encoded
	end
end

function CodeEditor:loadDocument(document)
	self:closeColorPicker()
	self.activeDocument = document
	if type(self.TextBox.SetEditorLanguage) == "function" then
		self.TextBox:SetEditorLanguage(document.language.monaco or "plaintext")
	end
	self:refreshEditorTheme()

	if self.highlightedLanguage ~= document.language then
		Languages.apply(self.Highlighter, document.language)
		self.highlightedLanguage = document.language
	end
	self.statusText = nil
	self.lastDiagnosedSource = nil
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

	self:rebuildTabs()
	self:updateVisibility()
end

function CodeEditor:focusDocument(document)
	if document == nil or document == self.activeDocument then
		return
	end

	if self.activeDocument ~= nil then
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

			self.TextBox:CloseFind()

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
		self.pinnedCursor = self:caret()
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
	self.pinnedCursor = self:caret()
end

function CodeEditor:openGoTo()
	if not self:hasDocument() then
		return
	end

	self:dismissSuggestions()
	self.goToVisible = true
	self.GoTo.Visible = true
	self.goToInput.Text = ":"
	self:updateGoToHint()
	self:placeGoTo()
	self.goToInput:CaptureFocus()
	self.goToInput.CursorPosition = 2
end

function CodeEditor:goToRequest()
	local line, column = string.match(self.goToInput.Text, "^:?%s*(%-?%d+)%s*[:,#]?%s*(%d*)")
	line = tonumber(line)
	if line == nil then
		return nil
	end

	local total = countLines(self.TextBox.Text)
	if line < 0 then
		line = total + 1 + line
	end
	return math.clamp(line, 1, total), tonumber(column)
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
	local line, column = self:goToRequest()
	if line == nil then
		local currentLine, currentColumn = lineColumn(self.TextBox.Text, self:caret())
		self.goToHint.Text = "Current Line: "
			.. currentLine
			.. ", Character: "
			.. currentColumn
			.. ". Type a line number between 1 and "
			.. countLines(self.TextBox.Text)
			.. " to navigate to."
	elseif column ~= nil then
		self.goToHint.Text = "Go to line " .. line .. " and character " .. column .. "."
	else
		self.goToHint.Text = "Go to line " .. line .. "."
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
		if self.aliasCache ~= nil and self.aliasBuiltAt ~= nil and now - self.aliasBuiltAt < (self.aliasInterval or 0) then
			return self.aliasCache
		end

		self.aliasSource = text
		self.aliasBuiltAt = now
		if #text <= 2000000 then
			self.aliasCache = collectAliases(#text > 250000 and string.sub(text, 1, 250000) or text)
		else
			self.aliasCache = self.aliasCache or {}
		end
		self.aliasInterval = math.clamp((os.clock() - now) * 30, 0, 3)
	end

	return self.aliasCache
end

function CodeEditor:documentWords()
	local source = self:activeSource()

	if self.wordCacheSource ~= source then
		local now = os.clock()
		if self.wordCache ~= nil and self.wordCacheBuiltAt ~= nil and now - self.wordCacheBuiltAt < (self.wordInterval or 0) then
			return self.wordCache
		end

		self.wordCacheSource = source
		self.wordCacheBuiltAt = now
		if #source <= 2000000 then
			self.wordCache = collectDocumentWords(#source > 250000 and string.sub(source, 1, 250000) or source)
		else
			self.wordCache = self.wordCache or {}
		end
		self.wordInterval = math.clamp((os.clock() - now) * 30, 0, 3)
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

		if value ~= nil then
			return {}
		end
		return memberWords(source, names, chain.sep, chain.prefix)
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

local function isNamePosition(text, start)
	local before = string.sub(text, lineBounds(text, start), start - 1)
	if string.match(before, "%f[%w_]function%s+$") then
		return true
	end
	local names = string.match(before, "%f[%w_]local%s+([%w_,%s:]*)$")
		or string.match(before, "%f[%w_]for%s+([%w_,%s]*)$")
		or string.match(before, "%f[%w_]function%s*[%w_%.:]*%s*%(([^()=]*)$")
	return names ~= nil and (string.match(names, "^%s*$") ~= nil or string.match(names, ",%s*$") ~= nil)
end

function CodeEditor:updateSuggestionList()
	if not self:isLuauDocument() or not self.TextBox.TextEditable or not Preferences.get("autocomplete") then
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

	if
		not forced
		and directive == nil
		and not chain.moduleArgument
		and (chain.receiverCount or 0) == 0
		and chain.prefix == ""
	then
		self:dismissSuggestions()
		return
	end

	local naming = not forced
		and directive == nil
		and (chain.receiverCount or 0) == 0
		and not chain.typePosition
		and not chain.moduleArgument
		and isNamePosition(text, chain.range.start)
	if naming then
		local before = string.sub(text, lineBounds(text, chain.range.start), chain.range.start - 1)
		if string.match(before, "%f[%w_]local%s+$") == nil then
			self:dismissSuggestions()
			return
		end
	end

	local ranked = {}
	local ownWord = self:wordAtCursor()

	for _, candidate in ipairs(self:collectCandidates(chain)) do
		local skip = naming and candidate.name ~= "function"
			or candidate.kind == "Local" and candidate.name == ownWord and (candidate.count or 1) < 2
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
				documentation = candidate.documentation,
				matches = matches,
				score = score + (candidate.snippet and 0.5 or 0) + (candidate.deprecated and 0.25 or 0),
				quote = false,
			})
		end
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

	self:hideDiagnosticPopup()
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
	local box = self.TextBox
	local caret, lineHeight = self:pointAt(self:caret())
	local screen = self.SuggestionLayer.AbsoluteSize
	local popupAbove = false
	local rect = self:viewportRect()
	local offscreen = rect == nil or caret.Y + lineHeight <= rect.y or caret.Y >= rect.bottom
	self.popupsOffscreen = offscreen
	if offscreen then
		self.popupTarget = Vector2.new(-10000, -10000)
		self.hintTarget = self.popupTarget
		return
	end

	if self.Popup.Visible then
		local range = self.suggestRange
		local anchor = range and self:pointAt(range.start) or caret
		local size = self.popupSize
		local x = math.clamp(anchor.X - SUGGEST_LABEL_X - 1, 0, math.max(0, screen.X - size.X))
		local y = anchor.Y + lineHeight
		if y + size.Y > screen.Y and anchor.Y - size.Y >= 0 then
			y = anchor.Y - size.Y
			popupAbove = true
		end
		self.popupTarget = Vector2.new(x, y)
	end

	if self.Hint.Visible then
		local x = math.clamp(caret.X, 0, math.max(0, screen.X - self.hintWidth))
		local y = caret.Y - self.hintHeight
		if popupAbove or y < 0 then
			y = caret.Y + lineHeight
		end
		self.hintTarget = Vector2.new(x, y)
	end
end

function CodeEditor:renderArgumentHint()
	if not self:isLuauDocument() or not Preferences.get("parameterHints") then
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

	local active = index + 1
	if params[active] == nil then
		if #params > 0 and params[#params] == "..." then
			active = #params
		elseif #params > 0 then
			self:dismissArgumentHint()
			return
		end
	end

	self.hintKey = hintKey

	local display = string.match(callee, "[%w_]+$") or callee
	local suffix = ")" .. (returns and (": " .. returns) or "")
	local plain = display .. "(" .. table.concat(params, ", ") .. suffix
	local parts = {}
	for position, parameter in ipairs(params) do
		local text = escapeRich(parameter)
		if position == active then
			text = '<font color="' .. focusedHighlight() .. '"><b>' .. text .. "</b></font>"
		end
		table.insert(parts, text)
	end

	local measured = TextService:GetTextSize(plain, CODE_TEXT_SIZE, codeFont(), Vector2.new(10000, 100))
	self.hintWidth = math.ceil(measured.X) + 12
	self.hintHeight = 29
	self.Hint.Size = UDim2.fromOffset(self.hintWidth, self.hintHeight)

	UI.clear(self.HintContent)
	local signature = UI.label(
		self.HintContent,
		"",
		UDim2.fromOffset(5, 5),
		UDim2.new(1, 0, 0, 19),
		CODE_TEXT_SIZE,
		C("text")
	)
	signature.TextTruncate = Enum.TextTruncate.None
	signature.RichText = true
	signature.Text = escapeRich(display) .. "(" .. table.concat(parts, ", ") .. escapeRich(suffix)

	self.hintSignature = callee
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

	self.Popup.Visible = true

	if self.suggestPool == nil then
		self.suggestPool = {}
	end

	local first = self.suggestionScroll
	local rowWidth = SUGGEST_WIDTH - SUGGEST_PADDING * 2
	local labelX = SUGGEST_LABEL_X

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
					color = C("panelRaised"),
					hoverColor = C("surfaceAlt"),
					radius = 0,
					border = false,
					selectable = false,
				}
			)
			slot.row = row
			slot.record = record
			slot.icon = UI.image(
				row,
				iconRoot .. "codicon-symbol-misc.svg",
				UDim2.fromOffset(2, math.floor((SUGGEST_ROW_HEIGHT - SUGGEST_ICON_SIZE) / 2)),
				UDim2.fromOffset(SUGGEST_ICON_SIZE, SUGGEST_ICON_SIZE)
			)
			slot.label = UI.label(
				row,
				"",
				UDim2.fromOffset(labelX, 0),
				UDim2.fromOffset(rowWidth - labelX - 6, SUGGEST_ROW_HEIGHT),
				CODE_TEXT_SIZE,
				C("text")
			)
			pcall(function()
				slot.label.RichText = true
			end)
			slot.detailLabel = UI.label(
				row,
				"",
				UDim2.fromOffset(labelX, 0),
				UDim2.fromOffset(100, SUGGEST_ROW_HEIGHT),
				12,
				C("subtext")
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
		slot.record.defaultColor = isSelected and C("hover") or C("panelRaised")
		slot.row.BackgroundColor3 = slot.record.defaultColor
		UI.setButtonState(slot.record, nil)

		slot.icon.Image = iconRoot .. (KIND_ICONS[suggestion.kind] or "codicon-symbol-misc.svg")
		slot.icon.ImageColor3 = kindIconColor(suggestion.kind)

		local showDetail = isSelected and not details
		local labelSpace = rowWidth - labelX - (showDetail and 24 or 14)
		local name = fitText(suggestion.name, CODE_TEXT_SIZE, labelSpace - 4)
		local nameWidth = math.ceil(textWidth(name, CODE_TEXT_SIZE) * 1.06) + 4
		local text = highlightMatches(name, suggestion.matches, isSelected and focusedHighlight() or colorHex(C("accent")))
		if suggestion.deprecated then
			text = "<s>" .. text .. "</s>"
		end

		slot.label.Text = text
		slot.label.TextColor3 = suggestion.deprecated and C("muted") or C("text")
		slot.label.Size = UDim2.fromOffset(labelSpace, SUGGEST_ROW_HEIGHT)

		slot.detailLabel.Visible = showDetail
		slot.chevron.Visible = showDetail
		if showDetail then
			local space = labelSpace - nameWidth - 12
			slot.detailLabel.Text = fitText(
				(suggestion.deprecated and "deprecated " or "") .. (suggestion.detail or suggestion.kind or ""),
				12,
				space
			)
			slot.detailLabel.Position = UDim2.fromOffset(labelX + nameWidth + 12, 0)
			slot.detailLabel.Size = UDim2.fromOffset(math.max(space, 0), SUGGEST_ROW_HEIGHT)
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
				UI.frame(self.PopupRows, UDim2.new(1, -10, 0, 0), UDim2.fromOffset(10, 20), Color3.fromRGB(121, 121, 121), 0)
			self.suggestThumb.BackgroundTransparency = 0.6
		end
		local track = count * SUGGEST_ROW_HEIGHT
		local thumb = math.max(20, math.floor(track * (count / total)))
		self.suggestThumb.Visible = true
		self.suggestThumb.Position = UDim2.new(1, -10, 0, (track - thumb) * (first / (total - count)))
		self.suggestThumb.Size = UDim2.fromOffset(10, thumb)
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
		fitText(heading, CODE_TEXT_SIZE, SUGGEST_DETAILS_WIDTH - 24),
		UDim2.fromOffset(10, 6),
		UDim2.new(1, -20, 0, SUGGEST_ROW_HEIGHT),
		CODE_TEXT_SIZE,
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
		12,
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

	if suggestion.snippet ~= nil then
		local text = self.TextBox.Text
		local lineStart = lineBounds(text, range.start)
		local indent = string.match(string.sub(text, lineStart, range.start - 1), "^[ \t]*") or ""
		local body = (string.gsub(suggestion.snippet, "\n", "\n" .. indent))
		local clean, stops = parseSnippet(body)

		self:replaceRange(range.start, range.finish, clean)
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

		if callable and string.match(string.sub(self.TextBox.Text, range.finish, range.finish), "[%w_%(]") == nil then
			insert ..= "()"

			-- Known zero-argument callables put the cursor after the parens, everything else between them.
			if suggestion.params == nil or #suggestion.params > 0 then
				cursorOffset = #insert - 1
			else
				cursorOffset = #insert
			end
		end

		self:replaceRange(range.start, range.finish, insert)
		self:setCaret(range.start + cursorOffset)
	end

	self.applyingSuggestion = false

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
		local cursor = self:caret()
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
	self.forceSuggest = true
	self:refreshSuggestions()
end

function CodeEditor:runCommand(id)
	if not self:hasDocument() then
		return false
	end

	self.TextBox:CaptureFocus()
	return self.TextBox:RunCommand(id)
end

function CodeEditor:openFind(withReplace)
	self:closeGoTo(true)
	self:runCommand(withReplace and "editor.action.startFindReplaceAction" or "actions.find")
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

function CodeEditor:placeGoTo()
	local rect = self:viewportRect()
	if rect == nil or not self.goToVisible or not UI.isAlive(self.GoTo) then
		return
	end

	local width = math.floor(math.min(rect.width * 0.62, GOTO_WIDTH))
	self.GoTo.Size = UDim2.fromOffset(width, GOTO_HEIGHT)
	self.GoTo.Position = UDim2.fromOffset(math.floor(rect.x + (rect.width - width) / 2), math.floor(rect.y))
end

function CodeEditor:toggleComment()
	self:runCommand("editor.action.commentLine")
end

function CodeEditor:insertLine(above)
	self:runCommand(above and "editor.action.insertLineBefore" or "editor.action.insertLineAfter")
end

function CodeEditor:toggleCase()
	local first, finish, hasSelection = self:getSelection()
	if not hasSelection then
		return
	end

	local selected = string.sub(self.TextBox.Text, first, finish - 1)
	self:runCommand(
		selected == string.upper(selected) and "editor.action.transformToLowercase"
			or "editor.action.transformToUppercase"
	)
end

function CodeEditor:findWordUnderCursor()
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
	self.diagnosticPinned = false

	if UI.isAlive(self.DiagnosticPopup) then
		self.DiagnosticPopup.Visible = false
	end
end

function CodeEditor:placeDiagnosticPopup()
	local diagnostic = self.diagnosticShown
	if diagnostic == nil or diagnostic.Column == nil or not UI.isAlive(self.DiagnosticPopup) then
		return
	end

	local box = self.TextBox
	local rect = self:viewportRect()
	local text = self.lastText or box.Text
	local position = diagnostic.Position and toCharacter(text, diagnostic.Position)
		or toCharacter(text, positionOfLine(text, math.max(1, math.floor(tonumber(diagnostic.Line) or 1))))
			+ math.max(0, diagnostic.Column - 1)
	local anchor, lineHeight = box:PointAtPosition(position)

	if rect == nil or anchor.Y < rect.y - lineHeight or anchor.Y > rect.bottom then
		self.DiagnosticPopup.Visible = false
		return
	end

	local size = self.diagnosticSize
	local x = math.clamp(anchor.X, rect.x, math.max(rect.x, rect.right - size.X))
	local y = anchor.Y - size.Y
	if y < rect.y then
		y = anchor.Y + lineHeight
	end
	self.DiagnosticPopup.Size = UDim2.fromOffset(size.X, size.Y)
	self.DiagnosticPopup.Position = UDim2.fromOffset(math.floor(x), math.floor(y))
	self.DiagnosticPopup.Visible = true
end

local function diagnosticMessages(diagnostics, selected)
	local messages, seen = {}, {}
	local function add(message)
		if message ~= "" and not seen[message] then
			seen[message] = true
			table.insert(messages, message)
		end
	end
	if selected.Hover then
		add(selected.Title)
		add(selected.Message)
		return messages
	end
	add(tostring(selected.Message or "Syntax error"))
	for _, diagnostic in ipairs(diagnostics or {}) do
		if
			diagnostic.Line == selected.Line
			and diagnostic.Column < math.max(selected.EndColumn or 0, selected.Column + 1)
			and selected.Column < math.max(diagnostic.EndColumn or 0, diagnostic.Column + 1)
		then
			add(tostring(diagnostic.Message or "Syntax error"))
		end
	end
	return messages
end

function CodeEditor:showDiagnosticPopup(diagnostic)
	if not UI.isAlive(self.DiagnosticPopup) then
		return
	end
	if self.diagnosticShown == diagnostic and self.DiagnosticPopup.Visible then
		return
	end

	local rect = self:viewportRect()
	local limit = math.max(120, math.min(DIAGNOSTIC_WIDTH, (rect and rect.width or DIAGNOSTIC_WIDTH) * 0.66))
	local messages = diagnosticMessages(self.diagnostics, diagnostic)
	local footer = diagnostic.Hover and 0 or DIAGNOSTIC_FOOTER_HEIGHT
	local width, y = 0, 0

	UI.clear(self.DiagnosticContent)
	for index, message in ipairs(messages) do
		if index > 1 and not diagnostic.Hover then
			UI.separator(self.DiagnosticContent, UDim2.fromOffset(0, y), UDim2.new(1, 0, 0, 1), C("border"))
			y += 1
		end
		local measured = TextService:GetTextSize(message, CODE_TEXT_SIZE, codeFont(), Vector2.new(limit - 18, 2000))
		local height = math.max(1, math.ceil(measured.Y / 19)) * 19
		local label = UI.label(
			self.DiagnosticContent,
			message,
			UDim2.fromOffset(8, y + 4),
			UDim2.new(1, -16, 0, height),
			CODE_TEXT_SIZE,
			C("text")
		)
		label.TextWrapped = true
		label.TextTruncate = Enum.TextTruncate.None
		label.TextYAlignment = Enum.TextYAlignment.Top
		width = math.max(width, math.ceil(measured.X) + 18)
		y += height + 8
	end

	self.DiagnosticFooter.Visible = footer > 0
	if footer > 0 then
		local title = diagnostic.Shader and diagnostic.Kind
			or (diagnostic.Kind or "Syntax error")
				.. " · Ln "
				.. math.max(1, math.floor(tonumber(diagnostic.Line) or 1))
				.. ", Col "
				.. diagnostic.Column
		self.DiagnosticTitle.Text = title
		width = math.max(width, TextService:GetTextSize(title, 12, codeFont(), Vector2.new(2000, 100)).X + 18)
	end

	self.diagnosticSize = Vector2.new(math.ceil(math.min(width, limit)), math.min(y, 250) + footer)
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

function CodeEditor:handleShortcut(keyCode)
	local K = Enum.KeyCode
	local ctrl, shift, alt = modifierHeld(), shiftHeld(), altHeld()

	if self.pendingChord then
		if
			keyCode == K.LeftControl
			or keyCode == K.RightControl
			or keyCode == K.LeftShift
			or keyCode == K.RightShift
			or keyCode == K.LeftAlt
			or keyCode == K.RightAlt
			or keyCode == K.LeftSuper
			or keyCode == K.RightSuper
		then
			return false
		end
		self.pendingChord = false
		if ctrl and keyCode == K.I then
			self:showHoverAtCursor()
		elseif ctrl and keyCode == K.F then
			self:formatDocument()
		end
		return false
	end

	if ctrl and not shift and not alt and keyCode == K.K then
		self.pendingChord = true
		return false
	end

	if keyCode == K.F1 then
		return self:showCommandPalette()
	elseif keyCode == K.F2 and not ctrl then
		self:renameSymbol()
		return true
	elseif keyCode == K.F8 then
		self:goToDiagnostic(shift and -1 or 1)
		return true
	elseif keyCode == K.F12 and not ctrl and not alt then
		if shift then
			self:findReferences()
		else
			self:goToDefinition()
		end
		return true
	end

	if alt then
		if shift and not ctrl and keyCode == K.F then
			self:formatDocument()
			return true
		end
		return false
	end

	if not ctrl then
		return false
	end

	if keyCode == K.Equals or keyCode == K.Add then
		self:setZoom(1)
		return true
	elseif keyCode == K.Minus or keyCode == K.Subtract then
		self:setZoom(-1)
		return true
	elseif not shift and (keyCode == K.Zero or keyCode == K.ZeroPad) then
		self:setZoom(0)
		return true
	end

	if shift then
		if keyCode == K.O then
			self:showSymbols()
		elseif keyCode == K.P then
			return self:showCommandPalette()
		elseif keyCode == K.I then
			self:formatDocument()
		elseif keyCode == K.Space then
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

	if keyCode == K.G then
		self:openGoTo()
	elseif keyCode == K.Space and #self.suggestions > 0 then
		self:toggleSuggestionDetails()
	elseif keyCode == K.Space or keyCode == K.I then
		self:forceSuggestions()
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

function CodeEditor:wordAtCursor()
	local text = self.TextBox.Text
	local cursor = self:caret()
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
	local source = self.TextBox.Text
	local lineStart = positionOfLine(source, line)
	column = toCharacter(source, lineStart + column - 1) - toCharacter(source, lineStart) + 1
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

function CodeEditor:formatDocument()
	self:runCommand("editor.action.trimTrailingWhitespace")
	self:notify("Formatted document")
end

function CodeEditor:showHoverAtCursor()
	local cursor = self:caret()
	local ok, diagnostic = pcall(function()
		return self.TextBox:DiagnosticAtCursor()
	end)
	local shown = ok and diagnostic or self:hoverAt(cursor)
	if shown then
		self:showDiagnosticPopup(shown)
		self.diagnosticPinned = true
		self.pinnedCursor = cursor
	end
end

local function colorText(kind, color)
	local function unit(value)
		return string.format("%g", math.floor(math.clamp(value, 0, 1) * 1000 + 0.5) / 1000)
	end
	local function byte(value)
		return math.floor(math.clamp(value, 0, 1) * 255 + 0.5)
	end

	if kind == "new" then
		return ("Color3.new(%s, %s, %s)"):format(unit(color.R), unit(color.G), unit(color.B))
	elseif kind == "fromHSV" then
		local h, s, v = color:ToHSV()
		return ("Color3.fromHSV(%s, %s, %s)"):format(unit(h), unit(s), unit(v))
	elseif kind == "fromHex" then
		return ('Color3.fromHex("#%02X%02X%02X")'):format(byte(color.R), byte(color.G), byte(color.B))
	end
	return ("Color3.fromRGB(%d, %d, %d)"):format(byte(color.R), byte(color.G), byte(color.B))
end

local function parseColor(kind, arguments)
	local ok, color = pcall(function()
		if kind == "fromHex" then
			return Color3.fromHex(string.match(arguments, "%x%x%x%x%x%x"))
		end
		local values = {}
		for part in string.gmatch(arguments, "[^,%s]+") do
			table.insert(values, tonumber(part))
		end
		return Color3[kind](values[1] or 0, values[2] or 0, values[3] or 0)
	end)
	return ok and color or Color3.new(0, 0, 0)
end

function CodeEditor:closeColorPicker()
	local popup = self.colorPopup
	if popup == nil then
		return
	end
	self.colorPopup = nil
	popup.connection:Disconnect()
	if UI.isAlive(popup.root) then
		UI.forgetButtons(popup.root)
		popup.root:Destroy()
	end
end

function CodeEditor:openValuePopup(start, finish, width, height, build)
	self:closeColorPicker()
	self:dismissSuggestions()
	self:hideDiagnosticPopup()

	local box = self.TextBox
	local text = box.Text
	local from, to = utf8.offset(text, start), utf8.offset(text, finish)
	if from == nil or to == nil then
		return
	end
	local original = string.sub(text, from, to - 1)

	local popup = { current = original, edited = false, document = self.activeDocument }
	local function replace(value)
		if self.colorPopup ~= popup or self.activeDocument ~= popup.document or not box.TextEditable then
			return
		end
		if value == popup.current then
			return
		end
		local length = utf8.len(popup.current)
		if popup.edited then
			box:GroupUndoWithPrevious()
		end
		box:ReplaceRange(start, start + length, value)
		popup.current = value
		popup.edited = true
	end

	popup.root = UI.create("Frame", {
		Name = "CodeColorPopup",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ZIndex = 99999,
	}, UI.contextMenuOverlay())
	local outside = UI.create("TextButton", {
		Name = "Dismiss",
		Text = "",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = true,
		Selectable = false,
		InputSink = true,
		AutoButtonColor = false,
		ZIndex = 99999,
	}, popup.root)
	outside.Activated:Connect(function()
		self:closeColorPicker()
	end)

	local bounds = self.SuggestionLayer.AbsoluteSize
	local anchor, lineHeight = box:PointAtPosition(start)
	local y = anchor.Y + lineHeight + 2
	if y + height > bounds.Y - 4 then
		y = anchor.Y - height - 2
	end
	local position = UDim2.fromOffset(
		math.floor(math.clamp(anchor.X, 4, math.max(4, bounds.X - width - 4))),
		math.floor(math.clamp(y, 4, math.max(4, bounds.Y - height - 4)))
	)
	local frame, controller = build(popup.root, position, original, replace, function()
		self:closeColorPicker()
		box:CaptureFocus()
	end, function()
		replace(original)
		self:closeColorPicker()
		box:CaptureFocus()
	end)
	if frame == nil then
		popup.root:Destroy()
		return
	end
	frame.Active, frame.InputSink, frame.Visible = true, true, true
	popup.controller = controller
	popup.connection = UserInputService.InputBegan:Connect(function(input)
		if input.KeyCode == Enum.KeyCode.Escape then
			self:closeColorPicker()
		end
	end)
	self.colorPopup = popup
end

function CodeEditor:openColorPicker(start, finish)
	local size = UI.colorPickerSize and UI.colorPickerSize() or UDim2.fromOffset(252, 458)
	self:openValuePopup(
		start,
		finish,
		size.X.Offset,
		size.Y.Offset,
		function(root, position, original, replace, confirm, cancel)
			local kind, arguments = string.match(original, "^Color3%s*%.%s*(%w+)%s*%((.*)%)$")
			if kind == nil then
				return nil
			end
			return UI.colorPicker(root, position, size, parseColor(kind, arguments), function(color)
				replace(colorText(kind, color))
			end, { onConfirm = confirm, onCancel = cancel })
		end
	)
end

function CodeEditor:openValueWidget(start, finish, kind)
	local width, height = CodeWidgets.size(kind)
	local text = self.TextBox.Text
	local from = utf8.offset(text, start)
	if width == nil or from == nil then
		return
	end
	local line = string.match(string.sub(text, math.max(1, from - 200), from - 1), "[^\n]*$")
	self:openValuePopup(start, finish, width, height, function(root, position, original, replace, confirm, cancel)
		return CodeWidgets.open(kind, root, position, original, {
			editable = self.TextBox.TextEditable,
			sizing = string.match(line, "[Ss]ize%s*=%s*$") ~= nil,
			context = line,
			onChanged = replace,
			onConfirm = confirm,
			onCancel = cancel,
		})
	end)
end

function CodeEditor:hoverAt(position)
	if not self:isLuauDocument() then
		return nil
	end

	local text = self.lastText or self.TextBox.Text
	local first, finish = identifierAt(text, position)
	if not first then
		return nil
	end

	local word = string.sub(text, first, finish - 1)
	local receiver = string.match(string.sub(text, 1, first - 1), "([%w_%.:]+[%.:])$") or ""
	local params, returns = lookupSignature(receiver .. word, self:ensureAliases(), self.activeDocument, text)
	if not params then
		return nil
	end

	return {
		Hover = true,
		Position = first,
		Line = 1,
		Column = 1,
		Title = word,
		Message = word .. "(" .. table.concat(params, ", ") .. ")" .. (returns and ": " .. returns or ""),
	}
end

function CodeEditor:setZoom(step)
	local size = step == 0 and CODE_TEXT_SIZE or self.TextBox.TextSize + step
	Preferences.set("editorTextSize", math.clamp(size, CodeTheme.MinTextSize, CodeTheme.MaxTextSize))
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
	local cursor = self:caret()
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
			self:setCaret(utf8.offset(box.Text, -1, cursor) or first)
		end
	elseif key == K.L then
		if cursor < last then
			self:setCaret(utf8.offset(box.Text, 2, cursor) or last)
		end
	elseif key == K.J then
		moveLine(1)
	elseif key == K.K then
		moveLine(-1)
	elseif key == K.Zero then
		self:setCaret(first)
	elseif key == K.Four and shiftHeld() then
		self:setCaret(last)
	elseif key == K.X and cursor < last then
		box.TextEditable = true
		self:replaceRange(cursor, utf8.offset(box.Text, 2, cursor) or last, "")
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
		self:invalidateCursor()
		self.hoverSerial += 1
		self:hideDiagnosticPopup()

		local inserted = #text - #(previousText or "")
		local typed = false
		if previousText ~= nil and inserted > 0 and inserted <= 4 * math.max(self.TextBox.CursorCount or 1, 1) then
			local before = math.max(self:cursorPosition() - 1 - inserted, 0)
			typed = string.sub(text, 1, before) == string.sub(previousText, 1, before)
		end

		if self.activeDocument ~= nil then
			self.activeDocument.source = text
			self:updateShaderStatus(self.activeDocument)

			self:scheduleCommit(self.activeDocument)
		end

		self:refreshDiagnostics()

		if self.applyingSuggestion then
			self:renderArgumentHint()
		elseif typed or self.forceSuggest or #self.suggestions > 0 then
			self:refreshSuggestions()
		else
			self:renderArgumentHint()
		end

		if self.goToVisible then
			self:updateGoToHint()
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
			local requested, column = self:goToRequest()

			self:closeGoTo(true)

			if requested ~= nil then
				self:GoToLine(requested, column)
			else
				self.TextBox:CaptureFocus()
			end

			self.goToInput.KeyHandled = true
		end
	end)

	self:connect(self.TextBox.ColorActivated, function(start, finish)
		task.defer(function()
			if not self.destroyed and UI.isAlive(self.TextBox) then
				self:openColorPicker(start, finish)
			end
		end)
	end)

	local ok, valueActivated = pcall(function()
		return self.TextBox.ValueActivated
	end)
	if ok and valueActivated ~= nil then
		self:connect(valueActivated, function(start, finish, kind)
			task.defer(function()
				if not self.destroyed and UI.isAlive(self.TextBox) then
					self:openValueWidget(start, finish, kind)
				end
			end)
		end)
	end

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

		if self.diagnosticPinned then
			return
		end

		local absolute = self.TextBox.AbsolutePosition
		local point = Vector2.new(x - absolute.X, y - absolute.Y)
		local positionOk, position = pcall(function()
			return self.TextBox:PositionAtPoint(point.X, point.Y)
		end)
		position = positionOk and toByte(self.TextBox.Text, position) or nil

		local hit = UI.shared().scriptDiagnostics and self.TextBox:DiagnosticAtPoint(point.X, point.Y) or nil
		local word = position and identifierAt(self.lastText or self.TextBox.Text, position) or nil
		local key = hit and (hit.Line .. ":" .. hit.Column .. ":" .. hit.Message) or word
		if key ~= nil and key == self.hoverKey then
			return
		end

		self.hoverKey = key
		self.hoverSerial += 1
		self:hideDiagnosticPopup()
		if key == nil or not Preferences.get("hoverDocumentation") then
			return
		end

		local serial = self.hoverSerial
		task.delay(HOVER_DELAY, function()
			if self.destroyed or serial ~= self.hoverSerial or not UI.isAlive(self.TextBox) then
				return
			end
			if #self.suggestions > 0 then
				self.hoverKey = nil
				return
			end
			for _, diagnostic in ipairs(hit and self.diagnostics or {}) do
				if
					diagnostic.Line == hit.Line
					and diagnostic.Column == hit.Column
					and diagnostic.Message == hit.Message
				then
					hit = diagnostic
					break
				end
			end
			local shown = hit or self:hoverAt(position)
			if shown then
				self:showDiagnosticPopup(shown)
			end
		end)
	end)

	self:connect(self.TextBox.MouseLeave, function()
		self.hoverKey = nil
		self.hoverSerial += 1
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
				local currentLine = lineColumn(self.TextBox.Text, self:caret())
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
			and not modifierHeld()
			and not altHeld()
		then
			if self:snippetJump(shiftHeld() and -1 or 1) then
				self.TextBox.KeyHandled = true

				return
			end
		end

		if self.popupsOffscreen and #self.suggestions > 0 then
			self:dismissSuggestions()
		end

		if enter and #self.suggestions == 0 and self.TextBox.FindVisible then
			return
		end
		if enter and #self.suggestions == 0 and not shiftHeld() and not Preferences.get("enterNewline") then
			self.TextBox.KeyHandled = true
			self:saveActive()
			return
		end
		if #self.suggestions == 0 then
			return
		end

		if modifierHeld() or altHeld() then
			return
		end

		if enter then
			local current = self.suggestions[self.suggestionIndex]
			if
				current
				and current.name == self.suggestPrefix
				and current.snippet == nil
				and current.insert == nil
				and current.kind ~= "Function"
				and current.kind ~= "Method"
			then
				self:dismissSuggestions()
				return
			end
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
