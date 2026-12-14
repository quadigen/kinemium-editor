local AssetService = game:GetService("AssetService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local UI = require("@internal/editor_ui")

local PRESET_NAME = "Live"

local PRESETS = {
	Live = {
		WIDTH = 320,
		HEIGHT = 180,
		MAX_BOUNCES = 3,
		MAX_SAMPLES = 64,
		TILE_COLS = 2,
		TILE_ROWS = 2,
		MAX_DISPLAY_INTERVAL = 8,
		DISPLAY_START_ROUND = 1,
		DUTY_CYCLE = 0.35,
		SUN_SHADOW_FIRST_ONLY = true,
		ADAPTIVE = true,
	},
	Still = {
		WIDTH = 480,
		HEIGHT = 270,
		MAX_BOUNCES = 8,
		MAX_SAMPLES = 512,
		TILE_COLS = 1,
		TILE_ROWS = 1,
		MAX_DISPLAY_INTERVAL = 2,
		DISPLAY_START_ROUND = 1,
		DUTY_CYCLE = 1,
		SUN_SHADOW_FIRST_ONLY = false,
		ADAPTIVE = false,
	},
}

local PRESET = PRESETS[PRESET_NAME] or PRESETS.Live
local WIDTH = PRESET.WIDTH
local HEIGHT = PRESET.HEIGHT
local MAX_BOUNCES = PRESET.MAX_BOUNCES
local MAX_SAMPLES = PRESET.MAX_SAMPLES
local TILE_COLS = PRESET.TILE_COLS
local TILE_ROWS = PRESET.TILE_ROWS
local TILE_COUNT = TILE_COLS * TILE_ROWS
local MAX_DISPLAY_INTERVAL = PRESET.MAX_DISPLAY_INTERVAL
local DISPLAY_START_ROUND = PRESET.DISPLAY_START_ROUND
local DUTY_CYCLE = PRESET.DUTY_CYCLE
local SUN_SHADOW_MODE = PRESET.SUN_SHADOW_FIRST_ONLY and 1 or 0
local ADAPTIVE = PRESET.ADAPTIVE
local MIN_BOUNCES = 2
local EXPOSURE = 1.1
local MAX_TRIANGLES = 450000
local BALL_RINGS = 12
local BALL_SECTORS = 20
local CYLINDER_SECTORS = 20

local MATERIAL_NEON = nil
local MATERIAL_METAL = nil
do
	local ok, value = pcall(function()
		return Enum.Material.Neon
	end)
	if ok then
		MATERIAL_NEON = value
	end
	ok, value = pcall(function()
		return Enum.Material.Metal
	end)
	if ok then
		MATERIAL_METAL = value
	end
end

local active = false
local host = nil
local lastError = nil
local pending = false
local paused = false
local samples = 0
local dispatchCounter = 0
local tileIndex = 0
local dispatchEmaMs = 0
local emaReady = false
local cooldownFrames = 0
local currentBounces = MAX_BOUNCES
local nextDisplayAt = DISPLAY_START_ROUND
local frameEmaMs = 0
local frameEmaReady = false
local frameThrottled = false
local pendingPolls = 0
local completionsSinceAdapt = 0
local resetRequested = true
local rebuildRequested = false
local destroyed = false
local cameraReady = false
local lastCameraPosition = Vector3.new(0, 0, 0)
local lastCameraRight = Vector3.new(0, 0, 0)
local lastCameraUp = Vector3.new(0, 0, 0)
local lastCameraForward = Vector3.new(0, 0, 0)
local lastCameraFov = -1
local lastLightingClock = nil
local lastLightingExposure = nil
local sceneTriangleCount = 0
local sceneUseBVH = 0
local scenePartCount = 0

local compute = nil
local accumulation = nil
local display = nil
local verticesBuffer = nil
local indicesBuffer = nil
local triMaterialBuffer = nil
local materialsBuffer = nil
local nodesBuffer = nil
local orderedBuffer = nil
local image = nil
local preview = nil
local status = nil
local hint = nil
local destroyingConnection = nil
local connections = {}

local pushConstants = buffer.create(128)

local SHADER_SOURCE = [[
#version 450
layout(local_size_x = 8, local_size_y = 8) in;

layout(set = 0, binding = 0, std430) buffer Accumulation {
	vec4 values[];
};

layout(set = 0, binding = 1, std430) buffer Output {
	uint pixels[];
};

layout(set = 0, binding = 2, std430) readonly buffer Vertices {
	float vertexData[];
};

layout(set = 0, binding = 3, std430) readonly buffer Indices {
	uint indexData[];
};

layout(set = 0, binding = 4, std430) readonly buffer TriangleMaterials {
	uint materialOf[];
};

layout(set = 0, binding = 5, std430) readonly buffer Materials {
	float materialData[];
};

layout(set = 0, binding = 6, std430) readonly buffer BvhNodes {
	uint nodeData[];
};

layout(set = 0, binding = 7, std430) readonly buffer BvhTriangles {
	uint orderedData[];
};

layout(push_constant) uniform Params {
	uint width;
	uint height;
	uint sampleIndex;
	uint maxBounces;
	uint triangleCount;
	uint useBVH;
	float exposure;
	float tanHalfFov;
	float cameraX;
	float cameraY;
	float cameraZ;
	float rightX;
	float rightY;
	float rightZ;
	float upX;
	float upY;
	float upZ;
	float forwardX;
	float forwardY;
	float forwardZ;
	float sunX;
	float sunY;
	float sunZ;
	float farPlane;
	uint tileMinX;
	uint tileMinY;
	uint tileMaxX;
	uint tileMaxY;
	uint tileSamples;
	uint sunShadowFirstOnly;
} p;

const float EPSILON = 0.002;
const float FAR_DISTANCE = 1000000.0;

uint nextRandom(inout uint state) {
	state = state * 747796405u + 2891336453u;
	uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
	return (word >> 22u) ^ word;
}

float nextFloat(inout uint state) {
	return float(nextRandom(state)) * (1.0 / 4294967296.0);
}

vec3 vertexPosition(uint index) {
	uint base = index * 8u;
	return vec3(vertexData[base], vertexData[base + 1u], vertexData[base + 2u]);
}

vec3 vertexNormal(uint index) {
	uint base = index * 8u;
	return vec3(vertexData[base + 3u], vertexData[base + 4u], vertexData[base + 5u]);
}

bool intersectTriangle(vec3 origin, vec3 direction, uint triangle, float maxDistance, inout float hitT, inout float hitU, inout float hitV) {
	uint i0 = indexData[triangle * 3u];
	uint i1 = indexData[triangle * 3u + 1u];
	uint i2 = indexData[triangle * 3u + 2u];
	vec3 p0 = vertexPosition(i0);
	vec3 p1 = vertexPosition(i1);
	vec3 p2 = vertexPosition(i2);
	vec3 edge1 = p1 - p0;
	vec3 edge2 = p2 - p0;
	vec3 pvec = cross(direction, edge2);
	float determinant = dot(edge1, pvec);
	if (abs(determinant) < 0.0000001) {
		return false;
	}
	float invDet = 1.0 / determinant;
	vec3 tvec = origin - p0;
	float u = dot(tvec, pvec) * invDet;
	if (u < 0.0 || u > 1.0) {
		return false;
	}
	vec3 qvec = cross(tvec, edge1);
	float v = dot(direction, qvec) * invDet;
	if (v < 0.0 || u + v > 1.0) {
		return false;
	}
	float t = dot(edge2, qvec) * invDet;
	if (t <= EPSILON || t >= maxDistance) {
		return false;
	}
	hitT = t;
	hitU = u;
	hitV = v;
	return true;
}

bool intersectsBox(vec3 origin, vec3 inverseDirection, vec3 boundsMin, vec3 boundsMax, float maxDistance) {
	vec3 a = (boundsMin - origin) * inverseDirection;
	vec3 b = (boundsMax - origin) * inverseDirection;
	vec3 lo = min(a, b);
	vec3 hi = max(a, b);
	float tNear = max(lo.x, max(lo.y, lo.z));
	float tFar = min(hi.x, min(hi.y, hi.z));
	return tFar >= max(tNear, 0.0) && tNear < maxDistance;
}

bool traceScene(vec3 origin, vec3 direction, float maxDistance, inout float hitT, inout uint hitTriangle, inout float hitU, inout float hitV) {
	hitT = maxDistance;
	if (p.triangleCount == 0u) {
		return false;
	}
	bool found = false;
	if (p.useBVH == 0u) {
		for (uint t = 0u; t < p.triangleCount; t++) {
			float candidateT = 0.0;
			float candidateU = 0.0;
			float candidateV = 0.0;
			if (intersectTriangle(origin, direction, t, hitT, candidateT, candidateU, candidateV)) {
				found = true;
				hitT = candidateT;
				hitTriangle = t;
				hitU = candidateU;
				hitV = candidateV;
			}
		}
		return found;
	}
	vec3 inverseDirection = vec3(1.0) / direction;
	uint stack[64];
	uint sp = 0u;
	stack[sp] = 0u;
	sp = sp + 1u;
	while (sp > 0u) {
		sp = sp - 1u;
		uint node = stack[sp];
		uint base = node * 8u;
		vec3 boundsMin = vec3(
			uintBitsToFloat(nodeData[base]),
			uintBitsToFloat(nodeData[base + 1u]),
			uintBitsToFloat(nodeData[base + 2u])
		);
		vec3 boundsMax = vec3(
			uintBitsToFloat(nodeData[base + 4u]),
			uintBitsToFloat(nodeData[base + 5u]),
			uintBitsToFloat(nodeData[base + 6u])
		);
		if (!intersectsBox(origin, inverseDirection, boundsMin, boundsMax, hitT)) {
			continue;
		}
		uint first = nodeData[base + 3u];
		uint count = nodeData[base + 7u];
		if (count > 0u) {
			for (uint k = 0u; k < count; k++) {
				uint triangle = orderedData[first + k];
				float candidateT = 0.0;
				float candidateU = 0.0;
				float candidateV = 0.0;
				if (intersectTriangle(origin, direction, triangle, hitT, candidateT, candidateU, candidateV)) {
					found = true;
					hitT = candidateT;
					hitTriangle = triangle;
					hitU = candidateU;
					hitV = candidateV;
				}
			}
		} else if (sp + 2u < 64u) {
			stack[sp] = first + 1u;
			sp = sp + 1u;
			stack[sp] = first;
			sp = sp + 1u;
		}
	}
	return found;
}

vec3 cosineDirection(vec3 normal, inout uint state) {
	vec3 helper = abs(normal.y) > 0.99 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
	vec3 tangent = normalize(cross(helper, normal));
	vec3 bitangent = cross(normal, tangent);
	float z = sqrt(nextFloat(state));
	float phi = 6.28318530718 * nextFloat(state);
	float radius = sqrt(max(0.0, 1.0 - z * z));
	return normalize(tangent * (radius * cos(phi)) + bitangent * (radius * sin(phi)) + normal * z);
}

vec3 skyColor(vec3 direction, vec3 sunDirection) {
	float horizonMix = pow(clamp(direction.y, 0.0, 1.0), 0.55);
	vec3 color = mix(vec3(0.52, 0.58, 0.66), vec3(0.16, 0.30, 0.60), horizonMix);
	if (direction.y < 0.0) {
		color = mix(color, vec3(0.30, 0.28, 0.26), clamp(-direction.y * 3.0, 0.0, 1.0));
	}
	float sunAmount = pow(max(dot(direction, sunDirection), 0.0), 90.0);
	color += vec3(1.0, 0.85, 0.62) * sunAmount * 0.45;
	return color;
}

vec3 toneMap(vec3 color) {
	vec3 mapped = (color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14);
	return pow(clamp(mapped, 0.0, 1.0), vec3(0.4545));
}

uint packColor(vec3 color) {
	vec3 clamped = clamp(color * 255.0 + 0.5, 0.0, 255.0);
	uint r = uint(clamped.r);
	uint g = uint(clamped.g);
	uint b = uint(clamped.b);
	return r | (g << 8u) | (b << 16u) | (255u << 24u);
}

void main() {
	uvec2 xy = gl_GlobalInvocationID.xy + uvec2(p.tileMinX, p.tileMinY);
	if (xy.x >= p.tileMaxX || xy.y >= p.tileMaxY) {
		return;
	}
	uint pixelIndex = xy.y * p.width + xy.x;
	uint state = (pixelIndex + 1u) * 2654435761u ^ (p.sampleIndex + 1u) * 1597334677u;
	nextRandom(state);
	nextRandom(state);

	vec3 cameraPosition = vec3(p.cameraX, p.cameraY, p.cameraZ);
	vec3 cameraRight = normalize(vec3(p.rightX, p.rightY, p.rightZ));
	vec3 cameraUp = normalize(vec3(p.upX, p.upY, p.upZ));
	vec3 cameraForward = normalize(vec3(p.forwardX, p.forwardY, p.forwardZ));
	vec3 sunDirection = normalize(vec3(p.sunX, p.sunY, p.sunZ));
	float aspect = float(p.width) / float(p.height);
	vec2 jitter = vec2(nextFloat(state), nextFloat(state)) - 0.5;
	vec2 uv = vec2(
		(2.0 * (float(xy.x) + 0.5 + jitter.x) / float(p.width) - 1.0) * aspect * p.tanHalfFov,
		(1.0 - 2.0 * (float(xy.y) + 0.5 + jitter.y) / float(p.height)) * p.tanHalfFov
	);
	vec3 origin = cameraPosition;
	vec3 direction = normalize(cameraForward + cameraRight * uv.x + cameraUp * uv.y);

	vec3 throughput = vec3(1.0);
	vec3 radiance = vec3(0.0);
	for (uint bounce = 0u; bounce < p.maxBounces; bounce++) {
		float hitT = 0.0;
		uint hitTriangle = 0u;
		float hitU = 0.0;
		float hitV = 0.0;
		if (!traceScene(origin, direction, p.farPlane, hitT, hitTriangle, hitU, hitV)) {
			radiance += throughput * skyColor(direction, sunDirection);
			break;
		}

		uint materialIndex = materialOf[hitTriangle];
		uint materialBase = materialIndex * 8u;
		vec3 albedo = vec3(materialData[materialBase], materialData[materialBase + 1u], materialData[materialBase + 2u]);
		float metallic = materialData[materialBase + 3u];
		vec3 emission = vec3(materialData[materialBase + 4u], materialData[materialBase + 5u], materialData[materialBase + 6u]);

		uint i0 = indexData[hitTriangle * 3u];
		uint i1 = indexData[hitTriangle * 3u + 1u];
		uint i2 = indexData[hitTriangle * 3u + 2u];
		vec3 normal = vertexNormal(i0) * (1.0 - hitU - hitV) + vertexNormal(i1) * hitU + vertexNormal(i2) * hitV;
		if (dot(normal, normal) > 0.000000000001) {
			normal = normalize(normal);
		} else {
			normal = normalize(cross(vertexPosition(i1) - vertexPosition(i0), vertexPosition(i2) - vertexPosition(i0)));
		}
		if (dot(normal, direction) > 0.0) {
			normal = -normal;
		}

		vec3 hitPoint = origin + direction * hitT;
		radiance += throughput * emission;

		if (metallic > 0.5) {
			throughput *= albedo;
			direction = reflect(direction, normal);
			origin = hitPoint + direction * EPSILON;
		} else {
			float sunDot = dot(normal, sunDirection);
			if (sunDot > 0.0 && (p.sunShadowFirstOnly == 0u || bounce == 0u)) {
				float shadowT = 0.0;
				uint shadowTriangle = 0u;
				float shadowU = 0.0;
				float shadowV = 0.0;
				bool shadowed = traceScene(hitPoint + normal * EPSILON, sunDirection, FAR_DISTANCE, shadowT, shadowTriangle, shadowU, shadowV);
				if (!shadowed) {
					radiance += throughput * albedo * vec3(1.0, 0.88, 0.70) * (sunDot * 2.4);
				}
			}
			throughput *= albedo;
			direction = cosineDirection(normal, state);
			origin = hitPoint + normal * EPSILON;
		}

		if (bounce > 2u) {
			float survival = clamp(max(max(throughput.r, throughput.g), throughput.b), 0.05, 0.95);
			if (nextFloat(state) > survival) {
				break;
			}
			throughput /= survival;
		}
	}

	values[pixelIndex] += vec4(radiance, 1.0);
	float count = float(p.tileSamples);
	pixels[pixelIndex] = packColor(toneMap(values[pixelIndex].rgb / count * p.exposure));
}
]]

local function V(x, y, z)
	return Vector3.new(x, y, z)
end

local function cross(a, b)
	return V(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X)
end

local function normalized(vector)
	local magnitude = vector.Magnitude
	if magnitude > 0 then
		return vector / magnitude
	end
	return vector
end

local function chooseResolution(surface)
	local size = surface and surface.AbsoluteSize or Vector2.new(PRESET.WIDTH, PRESET.HEIGHT)
	local valid = size.X >= 16 and size.Y >= 9
	local aspect = valid and (size.X / size.Y) or (PRESET.WIDTH / PRESET.HEIGHT)
	local height = PRESET.HEIGHT
	local width = math.max(16, math.floor(height * aspect + 0.5))
	local maxPixels = 480 * 270
	if width * height > maxPixels then
		local scale = math.sqrt(maxPixels / (width * height))
		width = math.max(16, math.floor(width * scale + 0.5))
		height = math.max(9, math.floor(width / aspect + 0.5))
	end
	return math.clamp(width, 16, 1024), math.clamp(height, 9, 1024)
end

local function createEditableImage()
	local options = { Size = Vector2.new(WIDTH, HEIGHT) }
	local ok, created = pcall(function()
		return AssetService:CreateEditableImage(options)
	end)
	if ok and created then
		return created
	end
	return AssetService:CreateImage(options)
end

local function newChunk()
	return { Values = {}, Indices = {}, VertexCount = 0, TriangleCount = 0 }
end

local function appendVertex(chunk, position, normal)
	table.insert(chunk.Values, position.X)
	table.insert(chunk.Values, position.Y)
	table.insert(chunk.Values, position.Z)
	table.insert(chunk.Values, normal.X)
	table.insert(chunk.Values, normal.Y)
	table.insert(chunk.Values, normal.Z)
	table.insert(chunk.Values, 0)
	table.insert(chunk.Values, 0)
	chunk.VertexCount = chunk.VertexCount + 1
end

local function emitTriangle(chunk, partCFrame, p1, p2, p3, n1, n2, n3)
	local base = chunk.VertexCount
	appendVertex(chunk, partCFrame:PointToWorldSpace(p1), normalized(partCFrame:VectorToWorldSpace(n1)))
	appendVertex(chunk, partCFrame:PointToWorldSpace(p2), normalized(partCFrame:VectorToWorldSpace(n2)))
	appendVertex(chunk, partCFrame:PointToWorldSpace(p3), normalized(partCFrame:VectorToWorldSpace(n3)))
	table.insert(chunk.Indices, base)
	table.insert(chunk.Indices, base + 1)
	table.insert(chunk.Indices, base + 2)
	chunk.TriangleCount = chunk.TriangleCount + 1
end

local function emitFlatTriangle(chunk, partCFrame, p1, p2, p3)
	local normal = normalized(cross(p2 - p1, p3 - p1))
	emitTriangle(chunk, partCFrame, p1, p2, p3, normal, normal, normal)
end

local function emitFlatQuad(chunk, partCFrame, a, b, c, d)
	emitFlatTriangle(chunk, partCFrame, a, b, c)
	emitFlatTriangle(chunk, partCFrame, a, c, d)
end

local function boxChunk(part)
	local partCFrame = part.CFrame
	local half = part.Size * 0.5
	local x = half.X
	local y = half.Y
	local z = half.Z
	local chunk = newChunk()
	emitFlatQuad(chunk, partCFrame, V(x, -y, -z), V(x, -y, z), V(x, y, z), V(x, y, -z))
	emitFlatQuad(chunk, partCFrame, V(-x, -y, z), V(-x, -y, -z), V(-x, y, -z), V(-x, y, z))
	emitFlatQuad(chunk, partCFrame, V(-x, y, -z), V(x, y, -z), V(x, y, z), V(-x, y, z))
	emitFlatQuad(chunk, partCFrame, V(-x, -y, z), V(x, -y, z), V(x, -y, -z), V(-x, -y, -z))
	emitFlatQuad(chunk, partCFrame, V(-x, -y, z), V(x, -y, z), V(x, y, z), V(-x, y, z))
	emitFlatQuad(chunk, partCFrame, V(x, -y, -z), V(-x, -y, -z), V(-x, y, -z), V(x, y, -z))
	return chunk
end

local function wedgeChunk(part)
	local partCFrame = part.CFrame
	local half = part.Size * 0.5
	local x = half.X
	local y = half.Y
	local z = half.Z
	local a = V(-x, -y, -z)
	local b = V(x, -y, -z)
	local c = V(x, -y, z)
	local d = V(-x, -y, z)
	local e = V(-x, y, z)
	local f = V(x, y, z)
	local chunk = newChunk()
	emitFlatTriangle(chunk, partCFrame, d, c, f)
	emitFlatTriangle(chunk, partCFrame, d, f, e)
	emitFlatTriangle(chunk, partCFrame, a, c, b)
	emitFlatTriangle(chunk, partCFrame, a, d, c)
	emitFlatTriangle(chunk, partCFrame, e, f, b)
	emitFlatTriangle(chunk, partCFrame, e, b, a)
	emitFlatTriangle(chunk, partCFrame, a, e, d)
	emitFlatTriangle(chunk, partCFrame, c, f, b)
	return chunk
end

local function ballChunk(part)
	local partCFrame = part.CFrame
	local half = part.Size * 0.5
	local chunk = newChunk()
	local function sphereSample(phi, theta)
		local sinPhi = math.sin(phi)
		local direction = V(sinPhi * math.cos(theta), math.cos(phi), sinPhi * math.sin(theta))
		local position = V(direction.X * half.X, direction.Y * half.Y, direction.Z * half.Z)
		local normal = V(direction.X / half.X, direction.Y / half.Y, direction.Z / half.Z)
		return position, normal
	end
	for ring = 0, BALL_RINGS - 1 do
		local phi1 = math.pi * ring / BALL_RINGS
		local phi2 = math.pi * (ring + 1) / BALL_RINGS
		for sector = 0, BALL_SECTORS - 1 do
			local theta1 = 2 * math.pi * sector / BALL_SECTORS
			local theta2 = 2 * math.pi * (sector + 1) / BALL_SECTORS
			local aPos, aNormal = sphereSample(phi1, theta1)
			local bPos, bNormal = sphereSample(phi2, theta1)
			local cPos, cNormal = sphereSample(phi2, theta2)
			local dPos, dNormal = sphereSample(phi1, theta2)
			emitTriangle(chunk, partCFrame, aPos, bPos, cPos, aNormal, bNormal, cNormal)
			emitTriangle(chunk, partCFrame, aPos, cPos, dPos, aNormal, cNormal, dNormal)
		end
	end
	return chunk
end

local function cylinderChunk(part)
	local partCFrame = part.CFrame
	local half = part.Size * 0.5
	local hx = half.X
	local ry = half.Y
	local rz = half.Z
	local chunk = newChunk()
	local function sideSample(sign, angle)
		local position = V(sign * hx, ry * math.cos(angle), rz * math.sin(angle))
		local normal = V(0, math.cos(angle) / ry, math.sin(angle) / rz)
		return position, normal
	end
	for sector = 0, CYLINDER_SECTORS - 1 do
		local angle1 = 2 * math.pi * sector / CYLINDER_SECTORS
		local angle2 = 2 * math.pi * (sector + 1) / CYLINDER_SECTORS
		local aPos, aNormal = sideSample(-1, angle1)
		local bPos, bNormal = sideSample(1, angle1)
		local cPos, cNormal = sideSample(1, angle2)
		local dPos, dNormal = sideSample(-1, angle2)
		emitTriangle(chunk, partCFrame, aPos, bPos, cPos, aNormal, bNormal, cNormal)
		emitTriangle(chunk, partCFrame, aPos, cPos, dPos, aNormal, cNormal, dNormal)
		emitTriangle(chunk, partCFrame, V(-hx, 0, 0), dPos, aPos, V(-1, 0, 0), dNormal, aNormal)
		emitTriangle(chunk, partCFrame, V(hx, 0, 0), bPos, cPos, V(1, 0, 0), bNormal, cNormal)
	end
	return chunk
end

local function primitiveChunk(part)
	if part:IsA("MeshPart") then
		return boxChunk(part)
	end
	local shape = part.Shape
	if shape == Enum.PartType.Ball then
		return ballChunk(part)
	elseif shape == Enum.PartType.Cylinder then
		return cylinderChunk(part)
	elseif shape == Enum.PartType.Wedge then
		return wedgeChunk(part)
	end
	return boxChunk(part)
end

local function meshChunk(part)
	local mesh, meshError = compute:GetMeshFromInstance(part)
	if not mesh or not mesh.Vertices or not mesh.Indices then
		if meshError then
			warn("Path tracer mesh skipped:", part:GetFullName(), meshError)
		end
		return nil
	end
	local vertexCount = math.floor(mesh.VertexCount or 0)
	local indexCount = math.floor(mesh.IndexCount or 0)
	if vertexCount <= 0 or indexCount < 3 then
		return nil
	end
	local partCFrame = part.CFrame
	local sourceVertices = mesh.Vertices
	local sourceIndices = mesh.Indices
	local chunk = newChunk()
	for i = 0, vertexCount - 1 do
		local offset = i * 32
		local position = partCFrame:PointToWorldSpace(
			V(
				buffer.readf32(sourceVertices, offset),
				buffer.readf32(sourceVertices, offset + 4),
				buffer.readf32(sourceVertices, offset + 8)
			)
		)
		local normal = normalized(
			partCFrame:VectorToWorldSpace(
				V(
					buffer.readf32(sourceVertices, offset + 12),
					buffer.readf32(sourceVertices, offset + 16),
					buffer.readf32(sourceVertices, offset + 20)
				)
			)
		)
		appendVertex(chunk, position, normal)
	end
	for i = 0, indexCount - 1 do
		table.insert(chunk.Indices, buffer.readu32(sourceIndices, i * 4))
	end
	chunk.TriangleCount = math.floor(indexCount / 3)
	return chunk
end

local function partMaterialValues(part)
	local color = part.Color
	local dim = 1 - math.clamp(part.Transparency, 0, 1)
	local metallic = 0
	local emission = V(0, 0, 0)
	if MATERIAL_NEON and part.Material == MATERIAL_NEON then
		emission = V(color.R, color.G, color.B) * 3
	end
	if MATERIAL_METAL and part.Material == MATERIAL_METAL then
		metallic = 1
	end
	for _, child in ipairs(part:GetChildren()) do
		if child:IsA("Light") then
			pcall(function()
				if child.Enabled then
					local lightColor = child.Color
					local intensity = math.max(child.Brightness, 0)
					emission = emission + V(lightColor.R, lightColor.G, lightColor.B) * (intensity * 2)
				end
			end)
		end
	end
	return {
		color.R * dim,
		color.G * dim,
		color.B * dim,
		metallic,
		emission.X,
		emission.Y,
		emission.Z,
		0,
	}
end

local function collectScene()
	local vertices = {}
	local indices = {}
	local triMaterials = {}
	local materials = {}
	local totalTriangles = 0
	local totalVertices = 0
	local partCount = 0
	local skipped = 0
	for _, part in ipairs(Workspace:GetDescendants()) do
		if part:IsA("BasePart") and part.Transparency < 0.999 then
			local chunk = nil
			if part:IsA("MeshPart") then
				chunk = meshChunk(part)
			end
			if not chunk then
				chunk = primitiveChunk(part)
			end
			if chunk and chunk.TriangleCount > 0 then
				if totalTriangles + chunk.TriangleCount > MAX_TRIANGLES then
					skipped = skipped + 1
				else
					local materialIndex = math.floor(#materials / 8)
					for _, value in ipairs(partMaterialValues(part)) do
						table.insert(materials, value)
					end
					local vertexBase = totalVertices
					for _, value in ipairs(chunk.Values) do
						table.insert(vertices, value)
					end
					for _, value in ipairs(chunk.Indices) do
						table.insert(indices, value + vertexBase)
					end
					for _ = 1, chunk.TriangleCount do
						table.insert(triMaterials, materialIndex)
					end
					totalVertices = totalVertices + chunk.VertexCount
					totalTriangles = totalTriangles + chunk.TriangleCount
					partCount = partCount + 1
				end
			end
		end
	end

	local vertexBuffer = buffer.create(math.max(#vertices, 8) * 4)
	for i, value in ipairs(vertices) do
		buffer.writef32(vertexBuffer, (i - 1) * 4, value)
	end
	local indexBuffer = buffer.create(math.max(#indices, 1) * 4)
	for i, value in ipairs(indices) do
		buffer.writeu32(indexBuffer, (i - 1) * 4, value)
	end
	local triMaterialBuffer = buffer.create(math.max(#triMaterials, 1) * 4)
	for i, value in ipairs(triMaterials) do
		buffer.writeu32(triMaterialBuffer, (i - 1) * 4, value)
	end
	local materialBuffer = buffer.create(math.max(#materials, 1) * 4)
	for i, value in ipairs(materials) do
		buffer.writef32(materialBuffer, (i - 1) * 4, value)
	end

	local nodesBuffer = buffer.create(32)
	local orderedBuffer = buffer.create(4)
	local useBVH = 0
	if totalTriangles > 0 then
		local bvh, bvhError = compute:BuildBVH(
			{ Vertices = vertexBuffer, Indices = indexBuffer },
			{ MaxLeafTriangles = 4 }
		)
		if bvh and bvh.Nodes and bvh.Triangles then
			nodesBuffer = bvh.Nodes
			orderedBuffer = bvh.Triangles
			useBVH = 1
		else
			warn("Path tracer BVH build failed, brute force:", bvhError)
		end
	end

	print(
		string.format(
			"Path tracer scene: %d parts, %d triangles, %d skipped over limit",
			partCount,
			totalTriangles,
			skipped
		)
	)
	return {
		Vertices = vertexBuffer,
		Indices = indexBuffer,
		TriMaterials = triMaterialBuffer,
		Materials = materialBuffer,
		Nodes = nodesBuffer,
		Ordered = orderedBuffer,
		TriangleCount = totalTriangles,
		UseBVH = useBVH,
		PartCount = partCount,
	}
end

local function refreshStatus()
	if not status then
		return
	end
	local stateText = "rendering"
	if paused then
		stateText = "paused"
	elseif not cameraReady then
		stateText = "waiting for camera"
	elseif frameThrottled then
		stateText = "throttled"
	elseif samples >= MAX_SAMPLES then
		stateText = "complete"
	end
	status.Text = string.format(
		"Path tracer - %d / %d samples - %d parts, %d tris - %s - %.0fms",
		samples,
		MAX_SAMPLES,
		scenePartCount,
		sceneTriangleCount,
		stateText,
		dispatchEmaMs
	)
end

local function cleanup(destroyInterface)
	if destroyed then
		return
	end
	destroyed = true
	pending = false
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	table.clear(connections)
	if destroyingConnection then
		destroyingConnection:Disconnect()
		destroyingConnection = nil
	end
	if compute then
		local owned = {
			accumulation,
			display,
			verticesBuffer,
			indicesBuffer,
			triMaterialBuffer,
			materialsBuffer,
			nodesBuffer,
			orderedBuffer,
		}
		for _, ownedBuffer in ipairs(owned) do
			if ownedBuffer then
				pcall(function()
					compute:ReleaseBuffer(ownedBuffer)
				end)
			end
		end
		pcall(function()
			compute:Destroy()
		end)
		compute = nil
	end
	if destroyInterface then
		if image then
			image:Destroy()
			image = nil
		end
		if preview then
			preview:Destroy()
			preview = nil
		end
		if status then
			status:Destroy()
			status = nil
		end
		if hint then
			hint:Destroy()
			hint = nil
		end
	end
end

local function stopRendering(message)
	if destroyed then
		return
	end
	lastError = tostring(message)
	warn("Path tracer stopped:", message)
	cleanup(true)
	active = false
end

local function bindBufferChecked(binding, data)
	local ok, err = compute:BindBuffer(binding, data)
	if not ok then
		stopRendering(err)
		return false
	end
	return true
end

local function applyScene(sceneData, releasePrevious)
	local previous = {
		verticesBuffer,
		indicesBuffer,
		triMaterialBuffer,
		materialsBuffer,
		nodesBuffer,
		orderedBuffer,
	}
	if not bindBufferChecked(2, sceneData.Vertices) then
		return
	end
	if not bindBufferChecked(3, sceneData.Indices) then
		return
	end
	if not bindBufferChecked(4, sceneData.TriMaterials) then
		return
	end
	if not bindBufferChecked(5, sceneData.Materials) then
		return
	end
	if not bindBufferChecked(6, sceneData.Nodes) then
		return
	end
	if not bindBufferChecked(7, sceneData.Ordered) then
		return
	end
	verticesBuffer = sceneData.Vertices
	indicesBuffer = sceneData.Indices
	triMaterialBuffer = sceneData.TriMaterials
	materialsBuffer = sceneData.Materials
	nodesBuffer = sceneData.Nodes
	orderedBuffer = sceneData.Ordered
	sceneTriangleCount = sceneData.TriangleCount
	sceneUseBVH = sceneData.UseBVH
	scenePartCount = sceneData.PartCount
	if releasePrevious then
		for _, oldBuffer in ipairs(previous) do
			if oldBuffer then
				pcall(function()
					compute:ReleaseBuffer(oldBuffer)
				end)
			end
		end
	end
end

local function readCamera()
	local camera = Workspace.CurrentCamera
	if not camera then
		return nil
	end
	local frame = camera.CFrame
	return {
		Position = frame.Position,
		Right = frame.RightVector,
		Up = frame.UpVector,
		Forward = frame.LookVector,
		FieldOfView = camera.FieldOfView,
		FarPlane = camera.FarPlane,
	}
end

local function cameraChanged(camera)
	if not cameraReady then
		return true
	end
	local epsilon = 0.0001
	if math.abs(camera.Position.X - lastCameraPosition.X) > epsilon then
		return true
	end
	if math.abs(camera.Position.Y - lastCameraPosition.Y) > epsilon then
		return true
	end
	if math.abs(camera.Position.Z - lastCameraPosition.Z) > epsilon then
		return true
	end
	if math.abs(camera.Right.X - lastCameraRight.X) > epsilon then
		return true
	end
	if math.abs(camera.Right.Y - lastCameraRight.Y) > epsilon then
		return true
	end
	if math.abs(camera.Right.Z - lastCameraRight.Z) > epsilon then
		return true
	end
	if math.abs(camera.Up.X - lastCameraUp.X) > epsilon then
		return true
	end
	if math.abs(camera.Up.Y - lastCameraUp.Y) > epsilon then
		return true
	end
	if math.abs(camera.Up.Z - lastCameraUp.Z) > epsilon then
		return true
	end
	if math.abs(camera.Forward.X - lastCameraForward.X) > epsilon then
		return true
	end
	if math.abs(camera.Forward.Y - lastCameraForward.Y) > epsilon then
		return true
	end
	if math.abs(camera.Forward.Z - lastCameraForward.Z) > epsilon then
		return true
	end
	if math.abs(camera.FieldOfView - lastCameraFov) > 0.01 then
		return true
	end
	return false
end

local function rememberCamera(camera)
	lastCameraPosition = camera.Position
	lastCameraRight = camera.Right
	lastCameraUp = camera.Up
	lastCameraForward = camera.Forward
	lastCameraFov = camera.FieldOfView
	cameraReady = true
end

local function tileRect(index)
	local tileW = math.ceil(WIDTH / TILE_COLS)
	local tileH = math.ceil(HEIGHT / TILE_ROWS)
	local col = index % TILE_COLS
	local row = math.floor(index / TILE_COLS)
	local minX = col * tileW
	local minY = row * tileH
	return minX, minY, math.min(WIDTH, minX + tileW), math.min(HEIGHT, minY + tileH)
end

local function lightingExposure()
	local exposure = EXPOSURE
	pcall(function()
		local value = game:GetService("Lighting").ExposureCompensation
		if type(value) == "number" then
			exposure = EXPOSURE * 2 ^ value
		end
	end)
	return exposure
end

local function currentSunDirection()
	local clockTime = 14
	pcall(function()
		local value = game:GetService("Lighting").ClockTime
		if type(value) == "number" then
			clockTime = value
		end
	end)
	local angle = math.rad((clockTime - 12) * 15)
	return normalized(Vector3.new(math.sin(angle), math.cos(angle), 0.35))
end

local function writePushConstants(camera)
	buffer.writeu32(pushConstants, 0, WIDTH)
	buffer.writeu32(pushConstants, 4, HEIGHT)
	buffer.writeu32(pushConstants, 8, dispatchCounter)
	buffer.writeu32(pushConstants, 12, currentBounces)
	buffer.writeu32(pushConstants, 16, sceneTriangleCount)
	buffer.writeu32(pushConstants, 20, sceneUseBVH)
	buffer.writef32(pushConstants, 24, lightingExposure())
	buffer.writef32(pushConstants, 28, math.tan(math.rad(camera.FieldOfView * 0.5)))
	buffer.writef32(pushConstants, 32, camera.Position.X)
	buffer.writef32(pushConstants, 36, camera.Position.Y)
	buffer.writef32(pushConstants, 40, camera.Position.Z)
	buffer.writef32(pushConstants, 44, camera.Right.X)
	buffer.writef32(pushConstants, 48, camera.Right.Y)
	buffer.writef32(pushConstants, 52, camera.Right.Z)
	buffer.writef32(pushConstants, 56, camera.Up.X)
	buffer.writef32(pushConstants, 60, camera.Up.Y)
	buffer.writef32(pushConstants, 64, camera.Up.Z)
	buffer.writef32(pushConstants, 68, camera.Forward.X)
	buffer.writef32(pushConstants, 72, camera.Forward.Y)
	buffer.writef32(pushConstants, 76, camera.Forward.Z)
	local sunDirection = currentSunDirection()
	buffer.writef32(pushConstants, 80, sunDirection.X)
	buffer.writef32(pushConstants, 84, sunDirection.Y)
	buffer.writef32(pushConstants, 88, sunDirection.Z)
	buffer.writef32(pushConstants, 92, camera.FarPlane)
	local minX, minY, maxX, maxY = tileRect(tileIndex)
	buffer.writeu32(pushConstants, 96, minX)
	buffer.writeu32(pushConstants, 100, minY)
	buffer.writeu32(pushConstants, 104, maxX)
	buffer.writeu32(pushConstants, 108, maxY)
	buffer.writeu32(pushConstants, 112, samples + 1)
	buffer.writeu32(pushConstants, 116, SUN_SHADOW_MODE)
	return compute:SetPushConstants(pushConstants)
end

local function resetRuntimeState()
	lastError = nil
	pending = false
	paused = false
	samples = 0
	dispatchCounter = 0
	tileIndex = 0
	dispatchEmaMs = 0
	emaReady = false
	cooldownFrames = 0
	currentBounces = MAX_BOUNCES
	nextDisplayAt = DISPLAY_START_ROUND
	frameEmaMs = 0
	frameEmaReady = false
	frameThrottled = false
	pendingPolls = 0
	completionsSinceAdapt = 0
	resetRequested = true
	rebuildRequested = false
	destroyed = false
	cameraReady = false
	lastCameraPosition = Vector3.new(0, 0, 0)
	lastCameraRight = Vector3.new(0, 0, 0)
	lastCameraUp = Vector3.new(0, 0, 0)
	lastCameraForward = Vector3.new(0, 0, 0)
	lastCameraFov = -1
	lastLightingClock = nil
	lastLightingExposure = nil
	sceneTriangleCount = 0
	sceneUseBVH = 0
	scenePartCount = 0
	compute = nil
	accumulation = nil
	display = nil
	verticesBuffer = nil
	indicesBuffer = nil
	triMaterialBuffer = nil
	materialsBuffer = nil
	nodesBuffer = nil
	orderedBuffer = nil
	image = nil
	preview = nil
	status = nil
	hint = nil
	destroyingConnection = nil
	table.clear(connections)
end

local function pushPreview()
	local downloaded, downloadError = compute:DownloadBuffer(display)
	if not downloaded then
		stopRendering(downloadError)
		return false
	end
	image:WritePixelsBuffer(Vector2.new(0, 0), image.Size, display)
	return true
end

local PathTracer = {}

function PathTracer.Start(surface)
	if active then
		PathTracer.Stop()
	end
	if not surface then
		return false, "Path tracing needs a viewport surface"
	end

	resetRuntimeState()
	host = surface
	active = true
	WIDTH, HEIGHT = chooseResolution(surface)

	local createdImage, editableImage = pcall(createEditableImage)
	if not createdImage or not editableImage then
		active = false
		return false, "Could not create the path tracer image"
	end
	image = editableImage
	image.Parent = surface

	preview = Instance.new("ImageLabel")
	preview.Name = "PathTracerPreview"
	preview.Size = UDim2.fromScale(1, 1)
	preview.BackgroundTransparency = 1
	preview.Image = image
	preview.ZIndex = 0
	preview.Parent = surface

	status = UI.create("TextLabel", {
		Name = "PathTracerStatus",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 8, 1, -8),
		Size = UDim2.new(1, -16, 0, 18),
		BackgroundColor3 = UI.tokens.color.panel,
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		TextColor3 = UI.tokens.color.text,
		TextSize = UI.tokens.type.caption,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "Path tracer warming up",
		ZIndex = 0,
	}, surface)

	hint = UI.create("TextLabel", {
		Name = "PathTracerHint",
		Position = UDim2.new(0, 8, 0, 8),
		Size = UDim2.new(1, -16, 0, 18),
		BackgroundColor3 = UI.tokens.color.panel,
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		TextColor3 = UI.tokens.color.text,
		TextSize = UI.tokens.type.caption,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "B rebuild scene - R reset - P pause",
		ZIndex = 0,
	}, surface)

	local computeOk, computeInstance = pcall(Instance.new, "GPUCompute")
	if not computeOk or not computeInstance then
		cleanup(true)
		active = false
		return false, "GPUCompute is not available in this build"
	end
	compute = computeInstance

	local supportedOk, supported, supportError = pcall(function()
		return compute:IsSupported()
	end)
	if not supportedOk or not supported then
		compute:Destroy()
		compute = nil
		cleanup(true)
		active = false
		local reason = supportedOk and supportError or supported
		return false, "GPUCompute is not available: " .. tostring(reason)
	end

	local compileOk, compiled, compileError = pcall(function()
		return compute:CompileShader(SHADER_SOURCE, 8)
	end)
	if not compileOk or not compiled then
		stopRendering(compileOk and compileError or compiled)
		return false, lastError
	end

	accumulation = buffer.create(WIDTH * HEIGHT * 16)
	display = buffer.create(WIDTH * HEIGHT * 4)

	if not bindBufferChecked(0, accumulation) then
		return false, lastError
	end
	if not bindBufferChecked(1, display) then
		return false, lastError
	end

	local sceneOk, sceneData = pcall(collectScene)
	if not sceneOk then
		stopRendering(sceneData)
		return false, lastError
	end
	applyScene(sceneData, false)
	if destroyed then
		return false, lastError
	end

	table.insert(
		connections,
		RunService.Heartbeat:Connect(function(frameDt)
			if destroyed then
				return
			end
			if frameDt and frameDt > 0 then
				local frameMs = frameDt * 1000
				if frameEmaReady then
					frameEmaMs = frameEmaMs * 0.9 + frameMs * 0.1
				else
					frameEmaMs = frameMs
					frameEmaReady = true
				end
				if frameThrottled then
					if frameEmaMs < 24 then
						frameThrottled = false
					end
				elseif frameEmaMs > 32 then
					frameThrottled = true
				end
			end
			if pending then
				pendingPolls = pendingPolls + 1
				local done, pollError = compute:PollShader()
				if pollError then
					stopRendering(pollError)
					return
				end
				if not done then
					return
				end
				pending = false
				local pollFrameMs = frameEmaReady and frameEmaMs or 16.7
				local dispatchMs = math.max((pendingPolls - 1) * pollFrameMs + pollFrameMs * 0.5, 0.5)
				pendingPolls = 0
				if emaReady then
					dispatchEmaMs = dispatchEmaMs * 0.8 + dispatchMs * 0.2
				else
					dispatchEmaMs = dispatchMs
					emaReady = true
				end
				tileIndex = tileIndex + 1
				if tileIndex >= TILE_COUNT then
					tileIndex = 0
					samples = samples + 1
				end
				completionsSinceAdapt = completionsSinceAdapt + 1
				if ADAPTIVE and completionsSinceAdapt >= 16 then
					completionsSinceAdapt = 0
					if dispatchEmaMs > 14 and currentBounces > MIN_BOUNCES then
						currentBounces = currentBounces - 1
					elseif dispatchEmaMs < 4 and currentBounces < MAX_BOUNCES then
						currentBounces = currentBounces + 1
					end
				end
				cooldownFrames = 0
				if ADAPTIVE and DUTY_CYCLE < 1 then
					local cooldownFrameMs = math.max(frameEmaMs, 1)
					local cooldownMs = dispatchEmaMs * (1 - DUTY_CYCLE) / DUTY_CYCLE
					cooldownFrames = math.clamp(math.ceil(cooldownMs / cooldownFrameMs), 0, 30)
				end
				if samples >= nextDisplayAt or samples >= MAX_SAMPLES then
					nextDisplayAt = samples + math.max(1, math.min(MAX_DISPLAY_INTERVAL, samples))
					if pushPreview() then
						refreshStatus()
					end
				end
				return
			end
			if rebuildRequested then
				rebuildRequested = false
				local rebuilt, sceneData = pcall(collectScene)
				if not rebuilt then
					stopRendering(sceneData)
					return
				end
				applyScene(sceneData, true)
				if destroyed then
					return
				end
				resetRequested = true
			end
			local lightingOk, lightingClock, lightingExposure = pcall(function()
				local lighting = game:GetService("Lighting")
				return lighting.ClockTime, lighting.ExposureCompensation
			end)
			if lightingOk and (lightingClock ~= lastLightingClock or lightingExposure ~= lastLightingExposure) then
				lastLightingClock = lightingClock
				lastLightingExposure = lightingExposure
				resetRequested = true
			end
			local camera = readCamera()
			if not camera then
				cameraReady = false
				refreshStatus()
				return
			end
			if cameraChanged(camera) then
				resetRequested = true
			end
			if resetRequested then
				buffer.fill(accumulation, 0, 0, buffer.len(accumulation))
				local uploaded, uploadError = compute:UploadBuffer(accumulation)
				if not uploaded then
					stopRendering(uploadError)
					return
				end
				samples = 0
				dispatchCounter = 0
				tileIndex = 0
				cooldownFrames = 0
				currentBounces = MAX_BOUNCES
				nextDisplayAt = DISPLAY_START_ROUND
				completionsSinceAdapt = 0
				resetRequested = false
				rememberCamera(camera)
				refreshStatus()
			end
			if paused or samples >= MAX_SAMPLES then
				return
			end
			if frameThrottled then
				return
			end
			if cooldownFrames > 0 then
				cooldownFrames = cooldownFrames - 1
				return
			end
			local constantsOk, constantsError = writePushConstants(camera)
			if not constantsOk then
				stopRendering(constantsError)
				return
			end
			local tileMinX, tileMinY, tileMaxX, tileMaxY = tileRect(tileIndex)
			local dispatched, dispatchError =
				compute:DispatchShader(math.ceil((tileMaxX - tileMinX) / 8), math.ceil((tileMaxY - tileMinY) / 8))
			if not dispatched then
				stopRendering(dispatchError)
				return
			end
			dispatchCounter = dispatchCounter + 1
			pending = true
			pendingPolls = 0
		end)
	)

	table.insert(
		connections,
		UserInputService.InputBegan:Connect(function(input)
			if destroyed or input.UserInputType ~= Enum.UserInputType.Keyboard then
				return
			end
			if UserInputService:GetFocusedTextBox() ~= nil then
				return
			end
			if input.KeyCode == Enum.KeyCode.R then
				resetRequested = true
			elseif input.KeyCode == Enum.KeyCode.B then
				rebuildRequested = true
			elseif input.KeyCode == Enum.KeyCode.P then
				paused = not paused
				refreshStatus()
			end
		end)
	)

	if host and host.Destroying then
		destroyingConnection = host.Destroying:Connect(function()
			PathTracer.Stop()
		end)
	end

	refreshStatus()
	return true
end

function PathTracer.Stop()
	active = false
	cleanup(true)
	host = nil
end

function PathTracer.IsActive()
	return active
end

function PathTracer.SetPaused(value)
	if not active then
		return
	end
	paused = value == true
	refreshStatus()
end

function PathTracer.Reset()
	if active then
		resetRequested = true
	end
end

function PathTracer.Rebuild()
	if active then
		rebuildRequested = true
	end
end

return PathTracer
