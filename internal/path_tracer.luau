local AssetService = game:GetService("AssetService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local UI = require("@internal/editor_ui")

local PRESET_NAME = "Live"

local PRESETS = {
	Live = {
		WIDTH = 400,
		HEIGHT = 225,
		MAX_BOUNCES = 4,
		MAX_SAMPLES = 128,
		TILE_COLS = 1,
		TILE_ROWS = 1,
		MAX_TILE_COLS = 1,
		MAX_TILE_ROWS = 1,
		MAX_DISPLAY_INTERVAL = 8,
		DISPLAY_START_ROUND = 1,
		DUTY_CYCLE = 1,
		SUN_SHADOW_FIRST_ONLY = false,
		ADAPTIVE = true,
	},
	Still = {
		WIDTH = 480,
		HEIGHT = 270,
		MAX_BOUNCES = 8,
		MAX_SAMPLES = 512,
		TILE_COLS = 1,
		TILE_ROWS = 1,
		MAX_TILE_COLS = 1,
		MAX_TILE_ROWS = 1,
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
local MAX_TILE_COLS = PRESET.MAX_TILE_COLS or TILE_COLS
local MAX_TILE_ROWS = PRESET.MAX_TILE_ROWS or TILE_ROWS
local MAX_DISPLAY_INTERVAL = PRESET.MAX_DISPLAY_INTERVAL
local DISPLAY_START_ROUND = PRESET.DISPLAY_START_ROUND
local DUTY_CYCLE = PRESET.DUTY_CYCLE
local SUN_SHADOW_MODE = PRESET.SUN_SHADOW_FIRST_ONLY and 1 or 0
local ADAPTIVE = PRESET.ADAPTIVE
local MIN_BOUNCES = 2
local EXPOSURE = 1.1
local RESOLUTION_SCALE = 0.35
local DENOISE_ENABLED = true
local CONFIGURED_SPP = 4
local DOF_ENABLED = false
local APERTURE = 0.25
local FOCUS_DISTANCE = 32
local ATMOSPHERE_ENABLED = true
local FOG_DENSITY = 0.006
local BLOOM_ENABLED = true
local SUBSURFACE_ENABLED = true
local MAX_TRIANGLES = 450000
local MATERIAL_STRIDE = 16
local LIGHT_STRIDE = 16
local MAX_LIGHTS = 48
local BALL_RINGS = 12
local BALL_SECTORS = 20
local CYLINDER_SECTORS = 20

local active = false
local host = nil
local lastError = nil
local pending = false
local pendingDenoise = false
local paused = false
local samples = 0
local dispatchCounter = 0
local tileIndex = 0
local dispatchEmaMs = 0
local emaReady = false
local cooldownFrames = 0
local currentBounces = MAX_BOUNCES
local currentSpp = 4
local lastDispatchedSpp = 1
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
local sceneLightCount = 0
local sceneLightDataOffset = 0

local compute = nil
local tracePipeline = nil
local denoisePipeline = nil
local accumulation = nil
local display = nil
local verticesBuffer = nil
local indicesBuffer = nil
local triMaterialBuffer = nil
local materialsBuffer = nil
local nodesBuffer = nil
local orderedBuffer = nil
local dummyTextureId = nil
local boundTextures = {}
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

layout(set = 0, binding = 8) uniform sampler2D matTex0;
layout(set = 0, binding = 9) uniform sampler2D matTex1;
layout(set = 0, binding = 10) uniform sampler2D matTex2;
layout(set = 0, binding = 11) uniform sampler2D matTex3;
layout(set = 0, binding = 12) uniform sampler2D matTex4;
layout(set = 0, binding = 13) uniform sampler2D matTex5;
layout(set = 0, binding = 14) uniform sampler2D matTex6;
layout(set = 0, binding = 15) uniform sampler2D matTex7;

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
	uint lightCount;
	uint lightDataOffset;
} p;

const float EPSILON = 0.002;
const float FAR_DISTANCE = 1000000.0;
const float PI = 3.14159265359;
const float SUN_ANGULAR_RADIUS = 0.012;

uint nextRandom(inout uint state) {
	state = state * 747796405u + 2891336453u;
	uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
	return (word >> 22u) ^ word;
}

float nextFloat(inout uint state) {
	return float(nextRandom(state)) * (1.0 / 4294967296.0);
}

float maxComponent(vec3 value) {
	return max(value.r, max(value.g, value.b));
}

vec3 safeInverse(vec3 d) {
	return vec3(
		abs(d.x) > 1e-8 ? 1.0 / d.x : (d.x >= 0.0 ? 1e8 : -1e8),
		abs(d.y) > 1e-8 ? 1.0 / d.y : (d.y >= 0.0 ? 1e8 : -1e8),
		abs(d.z) > 1e-8 ? 1.0 / d.z : (d.z >= 0.0 ? 1e8 : -1e8)
	);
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
	uint triBase = triangle * 3u;
	uint i0 = indexData[triBase];
	uint i1 = indexData[triBase + 1u];
	uint i2 = indexData[triBase + 2u];
	vec3 p0 = vertexPosition(i0);
	vec3 p1 = vertexPosition(i1);
	vec3 p2 = vertexPosition(i2);
	vec3 edge1 = p1 - p0;
	vec3 edge2 = p2 - p0;
	vec3 pvec = cross(direction, edge2);
	float determinant = dot(edge1, pvec);
	if (abs(determinant) < 1e-7) {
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

bool intersectsBoxDist(vec3 origin, vec3 inverseDirection, vec3 boundsMin, vec3 boundsMax, float maxDistance, out float tNearOut) {
	vec3 a = (boundsMin - origin) * inverseDirection;
	vec3 b = (boundsMax - origin) * inverseDirection;
	vec3 lo = min(a, b);
	vec3 hi = max(a, b);
	float tNear = max(lo.x, max(lo.y, lo.z));
	float tFar = min(hi.x, min(hi.y, hi.z));
	tNearOut = max(tNear, 0.0);
	return tFar >= tNearOut && tNear < maxDistance;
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
	vec3 inverseDirection = safeInverse(direction);
	uint stack[64];
	float stackT[64];
	uint sp = 0u;
	float rootT = 0.0;
	{
		vec3 rootMin = vec3(uintBitsToFloat(nodeData[0u]), uintBitsToFloat(nodeData[1u]), uintBitsToFloat(nodeData[2u]));
		vec3 rootMax = vec3(uintBitsToFloat(nodeData[4u]), uintBitsToFloat(nodeData[5u]), uintBitsToFloat(nodeData[6u]));
		if (!intersectsBoxDist(origin, inverseDirection, rootMin, rootMax, hitT, rootT)) {
			return false;
		}
	}
	stack[sp] = 0u;
	stackT[sp] = rootT;
	sp = 1u;
	while (sp > 0u) {
		sp = sp - 1u;
		if (stackT[sp] >= hitT) {
			continue;
		}
		uint node = stack[sp];
		uint base = node * 8u;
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
		} else {
			uint leftNode = first;
			uint rightNode = first + 1u;
			uint leftBase = leftNode * 8u;
			uint rightBase = rightNode * 8u;
			float tLeft = 0.0;
			float tRight = 0.0;
			bool hitLeft = intersectsBoxDist(
				origin, inverseDirection,
				vec3(uintBitsToFloat(nodeData[leftBase]), uintBitsToFloat(nodeData[leftBase + 1u]), uintBitsToFloat(nodeData[leftBase + 2u])),
				vec3(uintBitsToFloat(nodeData[leftBase + 4u]), uintBitsToFloat(nodeData[leftBase + 5u]), uintBitsToFloat(nodeData[leftBase + 6u])),
				hitT, tLeft
			);
			bool hitRight = intersectsBoxDist(
				origin, inverseDirection,
				vec3(uintBitsToFloat(nodeData[rightBase]), uintBitsToFloat(nodeData[rightBase + 1u]), uintBitsToFloat(nodeData[rightBase + 2u])),
				vec3(uintBitsToFloat(nodeData[rightBase + 4u]), uintBitsToFloat(nodeData[rightBase + 5u]), uintBitsToFloat(nodeData[rightBase + 6u])),
				hitT, tRight
			);
			if (hitLeft && hitRight) {
				if (tLeft < tRight) {
					if (sp < 64u) { stack[sp] = rightNode; stackT[sp] = tRight; sp++; }
					if (sp < 64u) { stack[sp] = leftNode; stackT[sp] = tLeft; sp++; }
				} else {
					if (sp < 64u) { stack[sp] = leftNode; stackT[sp] = tLeft; sp++; }
					if (sp < 64u) { stack[sp] = rightNode; stackT[sp] = tRight; sp++; }
				}
			} else if (hitLeft && sp < 64u) {
				stack[sp] = leftNode; stackT[sp] = tLeft; sp++;
			} else if (hitRight && sp < 64u) {
				stack[sp] = rightNode; stackT[sp] = tRight; sp++;
			}
		}
	}
	return found;
}

vec3 traceShadow(vec3 origin, vec3 direction, float maxDistance) {
	vec3 transmittance = vec3(1.0);
	if (p.triangleCount == 0u) {
		return transmittance;
	}
	if (p.useBVH == 0u) {
		for (uint t = 0u; t < p.triangleCount; t++) {
			uint matBase = materialOf[t] * 12u;
			uint flags = uint(materialData[matBase + 11u] + 0.5);
			if ((flags & 1u) == 0u) {
				continue;
			}
			float candidateT = 0.0;
			float candidateU = 0.0;
			float candidateV = 0.0;
			if (intersectTriangle(origin, direction, t, maxDistance, candidateT, candidateU, candidateV)) {
				float opacity = clamp(materialData[matBase + 9u], 0.0, 1.0);
				float transmission = clamp(materialData[matBase + 10u], 0.0, 1.0);
				if (opacity >= 0.999 && transmission <= 0.001) {
					return vec3(0.0);
				}
				vec3 albedo = vec3(materialData[matBase], materialData[matBase + 1u], materialData[matBase + 2u]);
				vec3 tint = mix(vec3(1.0), albedo * 0.88, transmission);
				float passThrough = max(1.0 - opacity, transmission * 0.72);
				transmittance *= tint * passThrough;
				if (maxComponent(transmittance) < 0.01) {
					return vec3(0.0);
				}
			}
		}
		return transmittance;
	}

	vec3 inverseDirection = safeInverse(direction);
	uint stack[64];
	uint sp = 0u;
	{
		float rootT = 0.0;
		vec3 rootMin = vec3(uintBitsToFloat(nodeData[0u]), uintBitsToFloat(nodeData[1u]), uintBitsToFloat(nodeData[2u]));
		vec3 rootMax = vec3(uintBitsToFloat(nodeData[4u]), uintBitsToFloat(nodeData[5u]), uintBitsToFloat(nodeData[6u]));
		if (!intersectsBoxDist(origin, inverseDirection, rootMin, rootMax, maxDistance, rootT)) {
			return transmittance;
		}
	}
	stack[sp++] = 0u;
	while (sp > 0u) {
		uint node = stack[--sp];
		uint base = node * 8u;
		uint first = nodeData[base + 3u];
		uint count = nodeData[base + 7u];
		if (count > 0u) {
			for (uint k = 0u; k < count; k++) {
				uint triangle = orderedData[first + k];
				float candidateT = 0.0;
				float candidateU = 0.0;
				float candidateV = 0.0;
				if (intersectTriangle(origin, direction, triangle, maxDistance, candidateT, candidateU, candidateV)) {
					uint matBase = materialOf[triangle] * 12u;
					uint flags = uint(materialData[matBase + 11u] + 0.5);
					if ((flags & 1u) == 0u) {
						continue;
					}
					float opacity = clamp(materialData[matBase + 9u], 0.0, 1.0);
					float transmission = clamp(materialData[matBase + 10u], 0.0, 1.0);
					if (opacity >= 0.999 && transmission <= 0.001) {
						return vec3(0.0);
					}
					vec3 albedo = vec3(materialData[matBase], materialData[matBase + 1u], materialData[matBase + 2u]);
					vec3 tint = mix(vec3(1.0), albedo * 0.88, transmission);
					float passThrough = max(1.0 - opacity, transmission * 0.72);
					transmittance *= tint * passThrough;
					if (maxComponent(transmittance) < 0.01) {
						return vec3(0.0);
					}
				}
			}
		} else {
			uint leftNode = first;
			uint rightNode = first + 1u;
			uint leftBase = leftNode * 8u;
			uint rightBase = rightNode * 8u;
			float tDummy = 0.0;
			if (intersectsBoxDist(
				origin, inverseDirection,
				vec3(uintBitsToFloat(nodeData[rightBase]), uintBitsToFloat(nodeData[rightBase + 1u]), uintBitsToFloat(nodeData[rightBase + 2u])),
				vec3(uintBitsToFloat(nodeData[rightBase + 4u]), uintBitsToFloat(nodeData[rightBase + 5u]), uintBitsToFloat(nodeData[rightBase + 6u])),
				maxDistance, tDummy
			) && sp < 64u) {
				stack[sp++] = rightNode;
			}
			if (intersectsBoxDist(
				origin, inverseDirection,
				vec3(uintBitsToFloat(nodeData[leftBase]), uintBitsToFloat(nodeData[leftBase + 1u]), uintBitsToFloat(nodeData[leftBase + 2u])),
				vec3(uintBitsToFloat(nodeData[leftBase + 4u]), uintBitsToFloat(nodeData[leftBase + 5u]), uintBitsToFloat(nodeData[leftBase + 6u])),
				maxDistance, tDummy
			) && sp < 64u) {
				stack[sp++] = leftNode;
			}
		}
	}
	return transmittance;
}

void buildOrthonormalBasis(vec3 n, out vec3 t, out vec3 b) {
	vec3 helper = abs(n.y) > 0.99 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
	t = normalize(cross(helper, n));
	b = cross(n, t);
}

vec3 cosineDirection(vec3 normal, inout uint state) {
	vec3 tangent;
	vec3 bitangent;
	buildOrthonormalBasis(normal, tangent, bitangent);
	float z = sqrt(nextFloat(state));
	float phi = 2.0 * PI * nextFloat(state);
	float radius = sqrt(max(0.0, 1.0 - z * z));
	return normalize(tangent * (radius * cos(phi)) + bitangent * (radius * sin(phi)) + normal * z);
}

vec3 sampleConeDirection(vec3 axis, float sinThetaMax, inout uint state) {
	vec3 tangent;
	vec3 bitangent;
	buildOrthonormalBasis(axis, tangent, bitangent);
	float r1 = nextFloat(state);
	float r2 = nextFloat(state);
	float cosThetaMax = sqrt(max(0.0, 1.0 - sinThetaMax * sinThetaMax));
	float cosTheta = mix(1.0, cosThetaMax, r1);
	float sinTheta = sqrt(max(0.0, 1.0 - cosTheta * cosTheta));
	float phi = 2.0 * PI * r2;
	return normalize(tangent * (cos(phi) * sinTheta) + bitangent * (sin(phi) * sinTheta) + axis * cosTheta);
}

float hash31(vec3 p3) {
	p3 = fract(p3 * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float valueNoise3D(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	float n000 = hash31(i + vec3(0.0, 0.0, 0.0));
	float n100 = hash31(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash31(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash31(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash31(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash31(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash31(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash31(i + vec3(1.0, 1.0, 1.0));
	return mix(
		mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
		mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y),
		f.z
	);
}

float fbm3D(vec3 p3) {
	float v = 0.0;
	v += 0.55 * valueNoise3D(p3);
	v += 0.30 * valueNoise3D(p3 * 2.13 + 7.1);
	v += 0.15 * valueNoise3D(p3 * 4.41 + 13.7);
	return v;
}

vec4 sampleTexSlot(uint slot, vec2 uvCoord) {
	if (slot == 1u) return texture(matTex0, uvCoord);
	if (slot == 2u) return texture(matTex1, uvCoord);
	if (slot == 3u) return texture(matTex2, uvCoord);
	if (slot == 4u) return texture(matTex3, uvCoord);
	if (slot == 5u) return texture(matTex4, uvCoord);
	if (slot == 6u) return texture(matTex5, uvCoord);
	if (slot == 7u) return texture(matTex6, uvCoord);
	if (slot == 8u) return texture(matTex7, uvCoord);
	return vec4(1.0);
}

vec2 triplanarUV(vec3 pWorld, vec3 nWorld, float uvScale) {
	vec3 an = abs(nWorld);
	vec2 uvCoord;
	if (an.y >= an.x && an.y >= an.z) {
		uvCoord = pWorld.xz;
	} else if (an.x >= an.z) {
		uvCoord = pWorld.zy;
	} else {
		uvCoord = pWorld.xy;
	}
	return uvCoord * uvScale;
}

void applyProceduralMaterial(uint patternId, vec3 hitPoint, vec3 geoNormal, inout vec3 normal, inout vec3 albedo, inout float roughness, inout float metallic, inout vec3 emission) {
	if (patternId == 0u) {
		return;
	}
	vec3 absN = abs(geoNormal);
	vec2 uv = absN.y > 0.6 ? hitPoint.xz : (absN.x > 0.6 ? hitPoint.zy : hitPoint.xy);

	if (patternId == 1u) {
		// Wood / WoodPlanks
		float grain = sin(uv.x * 18.0 + fbm3D(hitPoint * 2.5) * 6.0) * 0.5 + 0.5;
		float plank = step(0.04, fract(uv.y * 1.25));
		float shade = mix(0.78, 1.08, grain) * mix(0.62, 1.0, plank);
		albedo *= shade;
		roughness = clamp(roughness + (0.5 - grain) * 0.12 + (1.0 - plank) * 0.18, 0.05, 1.0);
	} else if (patternId == 2u) {
		// Brick / Cobblestone / Tiles
		vec2 scaled = uv * vec2(0.8, 1.6);
		float row = floor(scaled.y);
		scaled.x += mod(row, 2.0) * 0.5;
		vec2 cell = fract(scaled);
		float mortar = step(0.06, cell.x) * step(0.08, cell.y);
		float tileVar = mix(0.84, 1.08, hash31(vec3(floor(scaled), row)));
		albedo = mix(albedo * 0.48, albedo * tileVar, mortar);
		roughness = mix(0.95, roughness, mortar);
	} else if (patternId == 3u) {
		// Marble / Granite / Concrete / Slate / Stone
		float n = fbm3D(hitPoint * 1.8);
		float vein = pow(1.0 - abs(sin(hitPoint.x * 2.0 + n * 5.0)), 3.0);
		albedo *= mix(0.82, 1.12, n) * mix(1.0, 0.72, vein * 0.45);
		roughness = clamp(roughness + (n - 0.5) * 0.14, 0.05, 1.0);
	} else if (patternId == 4u) {
		// DiamondPlate
		vec2 cell = fract(uv * 5.0) - 0.5;
		float d1 = smoothstep(0.18, 0.08, abs(cell.x + cell.y)) * step(abs(cell.x - cell.y), 0.32);
		float d2 = smoothstep(0.18, 0.08, abs(cell.x - cell.y)) * step(abs(cell.x + cell.y), 0.32);
		float tread = max(d1, d2);
		albedo *= mix(0.92, 1.12, tread);
		roughness = mix(roughness, max(roughness * 0.55, 0.12), tread);
	} else if (patternId == 5u) {
		// CorrodedMetal
		float rust = smoothstep(0.42, 0.68, fbm3D(hitPoint * 2.2));
		albedo = mix(albedo, vec3(0.28, 0.11, 0.05), rust * 0.75);
		metallic = mix(metallic, 0.12, rust);
		roughness = mix(roughness, 0.92, rust);
	} else if (patternId == 6u) {
		// Fabric / Carpet / Leather
		float weave = sin(uv.x * 45.0) * sin(uv.y * 45.0) * 0.5 + 0.5;
		albedo *= mix(0.90, 1.06, weave);
		roughness = clamp(roughness + (0.5 - weave) * 0.08, 0.2, 1.0);
	} else if (patternId == 7u) {
		// Grass / Sand / Snow / Ground
		float n = fbm3D(hitPoint * 4.5);
		albedo *= mix(0.84, 1.12, n);
		roughness = clamp(roughness + (n - 0.5) * 0.08, 0.3, 1.0);
	} else if (patternId == 8u) {
		// CrackedLava
		float n = fbm3D(hitPoint * 2.4);
		float crack = 1.0 - smoothstep(0.0, 0.12, abs(n - 0.5));
		albedo = mix(albedo * 0.25, albedo, crack);
		emission += albedo * crack * 4.5;
		roughness = mix(0.92, 0.35, crack);
	}
}

vec3 fresnelSchlick(float cosine, vec3 f0) {
	return f0 + (1.0 - f0) * pow(clamp(1.0 - cosine, 0.0, 1.0), 5.0);
}

float distributionGGX(vec3 normal, vec3 halfway, float roughness) {
	float alpha = max(roughness * roughness, 0.0025);
	float alphaSquared = alpha * alpha;
	float nDotH = max(dot(normal, halfway), 0.0);
	float denominator = nDotH * nDotH * (alphaSquared - 1.0) + 1.0;
	return alphaSquared / max(PI * denominator * denominator, 0.000001);
}

float geometrySchlickGGX(float nDotDirection, float roughness) {
	float value = roughness + 1.0;
	float k = value * value * 0.125;
	return nDotDirection / max(nDotDirection * (1.0 - k) + k, 0.000001);
}

float geometrySmithGGX_VNDF(float nDotDirection, float alpha) {
	float alpha2 = alpha * alpha;
	float cos2 = nDotDirection * nDotDirection;
	float tan2 = max(1.0 - cos2, 0.0) / max(cos2, 1e-6);
	return 2.0 / (1.0 + sqrt(1.0 + alpha2 * tan2));
}

vec2 concentricDiskSample(vec2 u) {
	vec2 uOffset = 2.0 * u - 1.0;
	if (uOffset.x == 0.0 && uOffset.y == 0.0) {
		return vec2(0.0);
	}
	float theta, r;
	if (abs(uOffset.x) > abs(uOffset.y)) {
		r = uOffset.x;
		theta = (PI * 0.25) * (uOffset.y / uOffset.x);
	} else {
		r = uOffset.y;
		theta = (PI * 0.5) - (PI * 0.25) * (uOffset.x / uOffset.y);
	}
	return r * vec2(cos(theta), sin(theta));
}

float powerHeuristic(float pdfA, float pdfB) {
	float a2 = pdfA * pdfA;
	float b2 = pdfB * pdfB;
	return a2 / max(a2 + b2, 1e-8);
}

float distributionGGX(float nDotH, float alpha) {
	float a2 = alpha * alpha;
	float denom = nDotH * nDotH * (a2 - 1.0) + 1.0;
	return a2 / max(PI * denom * denom, 1e-6);
}

vec3 evaluateBRDF(vec3 normal, vec3 viewDirection, vec3 lightDirection, vec3 albedo, float metallic, float roughness, float reflectance, float transmission) {
	float nDotL = max(dot(normal, lightDirection), 0.0);
	float nDotV = max(dot(normal, viewDirection), 0.0);
	if (nDotL <= 0.0 || nDotV <= 0.0) {
		return vec3(0.0);
	}

	vec3 halfway = normalize(viewDirection + lightDirection);
	float vDotH = max(dot(viewDirection, halfway), 0.0);
	vec3 f0 = mix(vec3(0.04 + reflectance * 0.96), albedo, metallic);
	vec3 fresnel = fresnelSchlick(vDotH, f0);
	float distribution = distributionGGX(normal, halfway, roughness);
	float geometry = geometrySchlickGGX(nDotV, roughness) * geometrySchlickGGX(nDotL, roughness);
	vec3 specular = distribution * geometry * fresnel / max(4.0 * nDotV * nDotL, 0.0001);
	vec3 diffuseWeight = (1.0 - fresnel) * (1.0 - metallic) * (1.0 - transmission);
	vec3 diffuse = diffuseWeight * albedo / PI;
	return diffuse + specular;
}

vec3 sampleGGXVNDF(vec3 normal, vec3 viewDirection, float roughness, inout uint state) {
	float alpha = max(roughness * roughness, 0.0025);
	vec3 tangent;
	vec3 bitangent;
	buildOrthonormalBasis(normal, tangent, bitangent);

	vec3 Ve = vec3(dot(viewDirection, tangent), dot(viewDirection, bitangent), dot(viewDirection, normal));
	vec3 Vh = normalize(vec3(alpha * Ve.x, alpha * Ve.y, max(Ve.z, 0.001)));

	float lensq = Vh.x * Vh.x + Vh.y * Vh.y;
	vec3 T1 = lensq > 0.0 ? vec3(-Vh.y, Vh.x, 0.0) / sqrt(lensq) : vec3(1.0, 0.0, 0.0);
	vec3 T2 = cross(Vh, T1);

	float r = sqrt(nextFloat(state));
	float phi = 2.0 * PI * nextFloat(state);
	float t1 = r * cos(phi);
	float t2 = r * sin(phi);
	float s = 0.5 * (1.0 + Vh.z);
	t2 = (1.0 - s) * sqrt(max(0.0, 1.0 - t1 * t1)) + s * t2;

	vec3 Nh = t1 * T1 + t2 * T2 + sqrt(max(0.0, 1.0 - t1 * t1 - t2 * t2)) * Vh;
	vec3 Ne = normalize(vec3(alpha * Nh.x, alpha * Nh.y, max(0.0, Nh.z)));
	return normalize(tangent * Ne.x + bitangent * Ne.y + normal * Ne.z);
}

vec2 r2Sequence(uint idx, vec2 seed) {
	const vec2 alpha = vec2(0.7548776662466927, 0.5698402909980532);
	return fract(seed + alpha * float(idx));
}

vec3 skyColor(vec3 direction, vec3 sunDirection) {
	float sunElev = clamp(sunDirection.y, -0.35, 1.0);
	float dayFactor = smoothstep(-0.04, 0.24, sunElev);
	float sunsetFactor = exp(-pow((sunElev - 0.05) * 8.0, 2.0)) * smoothstep(-0.06, 0.02, sunElev);

	vec3 dayHorizon = vec3(0.54, 0.64, 0.78);
	vec3 dayZenith = vec3(0.14, 0.30, 0.64);
	vec3 sunsetHorizon = vec3(0.85, 0.42, 0.20);
	vec3 nightHorizon = vec3(0.0025, 0.0035, 0.0075);
	vec3 nightZenith = vec3(0.0006, 0.0010, 0.0025);

	vec3 horizon = mix(nightHorizon, dayHorizon, dayFactor);
	horizon = mix(horizon, sunsetHorizon, sunsetFactor * 0.75);
	vec3 zenith = mix(nightZenith, dayZenith, dayFactor);

	float horizonMix = pow(clamp(direction.y, 0.0, 1.0), 0.55);
	vec3 color = mix(horizon, zenith, horizonMix);
	if (direction.y < 0.0) {
		vec3 ground = mix(vec3(0.002, 0.002, 0.003), vec3(0.24, 0.22, 0.20), dayFactor);
		color = mix(color, ground, clamp(-direction.y * 3.0, 0.0, 1.0));
	}
	float sunDisk = smoothstep(0.9994, 0.99985, dot(direction, sunDirection));
	float sunGlow = pow(max(dot(direction, sunDirection), 0.0), 64.0);
	vec3 sunTint = mix(vec3(1.0, 0.52, 0.22), vec3(1.0, 0.92, 0.78), smoothstep(0.0, 0.35, sunElev));
	color += sunTint * (sunGlow * 0.42 + sunDisk * 6.0) * smoothstep(-0.03, 0.08, sunElev);
	return color;
}

vec3 getSunRadiance(vec3 sunDirection) {
	float sunElev = sunDirection.y;
	float visibility = smoothstep(-0.02, 0.08, sunElev);
	vec3 warm = vec3(1.0, 0.50, 0.22);
	vec3 noon = vec3(1.0, 0.92, 0.80);
	return mix(warm, noon, smoothstep(0.0, 0.38, sunElev)) * (2.8 * visibility);
}

float henyeyGreenstein(float cosTheta, float g) {
	float g2 = g * g;
	return (1.0 - g2) / (4.0 * PI * pow(max(1.0 + g2 - 2.0 * g * cosTheta, 1e-4), 1.5));
}

vec3 applyAtmosphere(vec3 color, vec3 rayDir, float dist, float originY, vec3 sunDir, float fogDensity, vec3 sunRad) {
	if (fogDensity <= 1e-5) {
		return color;
	}
	float clampedDist = min(dist, 420.0);
	float heightFalloff = exp(-max(originY, 0.0) * 0.012);
	float opticalDepth = clampedDist * fogDensity * heightFalloff;
	float transmittance = exp(-opticalDepth);
	float sunCos = dot(rayDir, sunDir);
	float mie = henyeyGreenstein(sunCos, 0.68);
	vec3 scatterSky = skyColor(rayDir, sunDir) * 0.65;
	vec3 inScatter = scatterSky + sunRad * (mie * 1.4);
	return mix(inScatter, color, transmittance);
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
	uint pixelHash = (xy.x * 1973u + xy.y * 9277u + 1u) * 2654435761u;
	vec2 pixelSeed = vec2(float(pixelHash & 0xffffu), float(pixelHash >> 16u)) / 65536.0;
	uint maxBounces = max(p.maxBounces & 0xffu, 1u);
	float focusDist = float(max(p.maxBounces >> 8u, 4u));
	uint flagsWord = p.sunShadowFirstOnly;
	uint sunShadowFirst = flagsWord & 1u;
	bool dofEnabled = (flagsWord & 2u) != 0u;
	bool atmosphereEnabled = (flagsWord & 4u) != 0u;
	bool subsurfaceEnabled = (flagsWord & 16u) != 0u;
	uint spp = max((flagsWord >> 8u) & 0xffu, 1u);
	float aperture = float((flagsWord >> 16u) & 0xffu) * 0.01;
	float fogDensity = float((flagsWord >> 24u) & 0xffu) * (0.04 / 255.0);

	vec3 cameraPosition = vec3(p.cameraX, p.cameraY, p.cameraZ);
	vec3 cameraRight = normalize(vec3(p.rightX, p.rightY, p.rightZ));
	vec3 cameraUp = normalize(vec3(p.upX, p.upY, p.upZ));
	vec3 cameraForward = normalize(vec3(p.forwardX, p.forwardY, p.forwardZ));
	vec3 sunDirection = normalize(vec3(p.sunX, p.sunY, p.sunZ));
	float aspect = float(p.width) / float(p.height);
	vec3 sunRadCached = getSunRadiance(sunDirection);
	float sunConePdf = 1.0 / (2.0 * PI * (1.0 - sqrt(max(1.0 - SUN_ANGULAR_RADIUS * SUN_ANGULAR_RADIUS, 0.0))));

	vec3 totalRadiance = vec3(0.0);
	for (uint sampleIter = 0u; sampleIter < spp; sampleIter++) {
		uint sampleSeq = p.tileSamples + sampleIter;
		uint state = (pixelIndex + 1u) * 2654435761u ^ (p.sampleIndex + sampleIter * 747796405u + 1u) * 1597334677u;
		nextRandom(state);
		nextRandom(state);

		vec2 jitter = r2Sequence(sampleSeq, pixelSeed) - 0.5;
		vec2 uv = vec2(
			(2.0 * (float(xy.x) + 0.5 + jitter.x) / float(p.width) - 1.0) * aspect * p.tanHalfFov,
			(1.0 - 2.0 * (float(xy.y) + 0.5 + jitter.y) / float(p.height)) * p.tanHalfFov
		);
		vec3 origin = cameraPosition;
		vec3 direction = normalize(cameraForward + cameraRight * uv.x + cameraUp * uv.y);
		if (dofEnabled && aperture > 0.001) {
			vec2 lens = concentricDiskSample(vec2(nextFloat(state), nextFloat(state))) * aperture;
			float ft = focusDist / max(dot(direction, cameraForward), 0.1);
			vec3 focusPoint = origin + direction * ft;
			origin += cameraRight * lens.x + cameraUp * lens.y;
			direction = normalize(focusPoint - origin);
		}

		vec3 throughput = vec3(1.0);
		vec3 radiance = vec3(0.0);
		float primaryDist = p.farPlane;
		float prevBrdfPdf = 1.0;
		bool prevSpecular = true;
		for (uint bounce = 0u; bounce < maxBounces; bounce++) {
		float hitT = 0.0;
		uint hitTriangle = 0u;
		float hitU = 0.0;
		float hitV = 0.0;
		if (!traceScene(origin, direction, p.farPlane, hitT, hitTriangle, hitU, hitV)) {
			vec3 sky = skyColor(direction, sunDirection);
			if (bounce > 0u) {
				float misW = prevSpecular ? 1.0 : powerHeuristic(prevBrdfPdf, sunConePdf);
				float isSun = smoothstep(0.9994, 0.99985, dot(direction, sunDirection));
				sky = mix(sky, sky * misW, isSun);
				sky = min(sky, vec3(8.0));
			}
			radiance += throughput * sky;
			break;
		}
		if (bounce == 0u) {
			primaryDist = hitT;
		}

		uint materialIndex = materialOf[hitTriangle];
		uint materialBase = materialIndex * 16u;
		vec3 albedo = vec3(materialData[materialBase], materialData[materialBase + 1u], materialData[materialBase + 2u]);
		float metallic = clamp(materialData[materialBase + 3u], 0.0, 1.0);
		vec3 emission = vec3(materialData[materialBase + 4u], materialData[materialBase + 5u], materialData[materialBase + 6u]);
		float roughness = clamp(materialData[materialBase + 7u], 0.035, 1.0);
		float reflectance = clamp(materialData[materialBase + 8u], 0.0, 1.0);
		float opacity = clamp(materialData[materialBase + 9u], 0.0, 1.0);
		float transmission = clamp(materialData[materialBase + 10u], 0.0, 1.0);
		uint flags = uint(materialData[materialBase + 11u] + 0.5);
		uint patternId = flags >> 1u;
		float texUvScale = max(materialData[materialBase + 12u], 0.01);
		uint packedTex1 = uint(materialData[materialBase + 13u] + 0.5);
		uint packedTex2 = uint(materialData[materialBase + 14u] + 0.5);

		uint triBase = hitTriangle * 3u;
		uint i0 = indexData[triBase];
		uint i1 = indexData[triBase + 1u];
		uint i2 = indexData[triBase + 2u];
		vec3 p0 = vertexPosition(i0);
		vec3 p1 = vertexPosition(i1);
		vec3 p2 = vertexPosition(i2);
		vec3 geoNormal = cross(p1 - p0, p2 - p0);
		if (dot(geoNormal, geoNormal) > 1e-12) {
			geoNormal = normalize(geoNormal);
		} else {
			geoNormal = -direction;
		}
		bool frontFace = dot(geoNormal, direction) < 0.0;
		if (!frontFace) {
			geoNormal = -geoNormal;
		}

		vec3 normal = vertexNormal(i0) * (1.0 - hitU - hitV) + vertexNormal(i1) * hitU + vertexNormal(i2) * hitV;
		if (dot(normal, normal) > 1e-12) {
			normal = normalize(normal);
			if (dot(normal, geoNormal) < 0.0) {
				normal = -normal;
			}
		} else {
			normal = geoNormal;
		}

		vec3 hitPoint = origin + direction * hitT;
		float rayOffset = max(EPSILON, hitT * 0.00025);

		if (opacity < 0.999 && nextFloat(state) > opacity) {
			origin = hitPoint + direction * rayOffset;
			continue;
		}

		uint albedoSlot = packedTex1 & 15u;
		uint normalSlot = (packedTex1 >> 4u) & 15u;
		uint roughSlot = (packedTex1 >> 8u) & 15u;
		uint metalSlot = (packedTex1 >> 12u) & 15u;
		uint ormSlot = packedTex2 & 15u;
		uint emissiveSlot = (packedTex2 >> 4u) & 15u;
		uint aoSlot = (packedTex2 >> 8u) & 15u;
		if (packedTex1 != 0u || packedTex2 != 0u) {
			vec2 mUv = triplanarUV(hitPoint, geoNormal, texUvScale);
			if (albedoSlot > 0u) {
				vec3 texAlbedo = pow(clamp(sampleTexSlot(albedoSlot, mUv).rgb, 0.0, 1.0), vec3(2.2));
				albedo *= texAlbedo;
			}
			if (ormSlot > 0u) {
				vec3 orm = sampleTexSlot(ormSlot, mUv).rgb;
				albedo *= mix(0.35, 1.0, orm.r);
				roughness = clamp(roughness * orm.g, 0.035, 1.0);
				metallic = clamp(max(metallic, orm.b), 0.0, 1.0);
			} else {
				if (aoSlot > 0u) {
					albedo *= mix(0.35, 1.0, sampleTexSlot(aoSlot, mUv).r);
				}
				if (roughSlot > 0u) {
					roughness = clamp(roughness * sampleTexSlot(roughSlot, mUv).r, 0.035, 1.0);
				}
				if (metalSlot > 0u) {
					metallic = clamp(max(metallic, sampleTexSlot(metalSlot, mUv).r), 0.0, 1.0);
				}
			}
			if (emissiveSlot > 0u) {
				vec3 texEm = pow(clamp(sampleTexSlot(emissiveSlot, mUv).rgb, 0.0, 1.0), vec3(2.2));
				emission += texEm * 2.5;
			}
			if (normalSlot > 0u) {
				vec3 nSample = sampleTexSlot(normalSlot, mUv).xyz * 2.0 - 1.0;
				vec3 tAxis = abs(normal.y) < 0.99 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0);
				vec3 tVec = normalize(cross(normal, tAxis));
				vec3 bVec = cross(normal, tVec);
				normal = normalize(normal + (tVec * nSample.x + bVec * nSample.y) * 0.65);
				if (dot(normal, geoNormal) < 0.0) {
					normal = geoNormal;
				}
			}
		} else {
			applyProceduralMaterial(patternId, hitPoint, geoNormal, normal, albedo, roughness, metallic, emission);
		}

		if (patternId == 9u) {
			// ForceField: Fresnel rim emission
			float rim = pow(1.0 - abs(dot(normal, -direction)), 2.5);
			emission += albedo * (rim * 1.8);
		}

		radiance += throughput * emission;

		vec3 viewDirection = -direction;
		vec3 f0 = mix(vec3(0.04 + reflectance * 0.96), albedo, metallic);
		vec3 surfaceFresnel = fresnelSchlick(max(dot(normal, viewDirection), 0.0), f0);

		if (transmission > 0.001) {
			float nDotV = max(dot(normal, viewDirection), 0.0);
			float glassF = 0.04 + 0.96 * pow(clamp(1.0 - nDotV, 0.0, 1.0), 5.0);
			float reflectProb = clamp(mix(glassF, 1.0, 1.0 - transmission), 0.02, 0.98);
			if (nextFloat(state) < reflectProb) {
				vec3 halfway = sampleGGXVNDF(normal, viewDirection, roughness, state);
				direction = normalize(reflect(direction, halfway));
				if (dot(direction, geoNormal) <= 0.0) {
					direction = normalize(reflect(-viewDirection, geoNormal));
				}
				origin = hitPoint + geoNormal * rayOffset;
			} else {
				float eta = frontFace ? (1.0 / 1.5) : 1.5;
				vec3 refracted = refract(direction, normal, eta);
				if (dot(refracted, refracted) > 1e-6) {
					direction = normalize(refracted);
					if (frontFace) {
						throughput *= mix(vec3(1.0), albedo, 0.85);
					}
					origin = hitPoint - geoNormal * rayOffset;
				} else {
					direction = normalize(reflect(direction, normal));
					origin = hitPoint + geoNormal * rayOffset;
				}
			}
			continue;
		}

		vec3 sunRad = sunRadCached;
		if (maxComponent(sunRad) > 0.0 && (sunShadowFirst == 0u || bounce == 0u)) {
			vec3 jitteredSun = sampleConeDirection(sunDirection, SUN_ANGULAR_RADIUS, state);
			float sunDot = max(dot(normal, jitteredSun), 0.0);
			if (sunDot > 0.0 && dot(geoNormal, jitteredSun) > 0.0) {
				vec3 shadowTransmittance = traceShadow(hitPoint + geoNormal * rayOffset, jitteredSun, FAR_DISTANCE);
				if (maxComponent(shadowTransmittance) > 0.0) {
					vec3 hSun = normalize(viewDirection + jitteredSun);
					float alphaS = max(roughness * roughness, 0.0025);
					float specPdf = distributionGGX(max(dot(normal, hSun), 0.0), alphaS) * max(dot(normal, hSun), 0.0) / max(4.0 * max(dot(viewDirection, hSun), 0.001), 0.001);
					float diffPdf = sunDot / PI;
					float brdfPdf = mix(diffPdf, specPdf, clamp(maxComponent(surfaceFresnel) + (1.0 - roughness) * 0.20, 0.20, 0.85));
					float misW = powerHeuristic(sunConePdf, brdfPdf);
					vec3 direct = throughput * evaluateBRDF(normal, viewDirection, jitteredSun, albedo, metallic, roughness, reflectance, transmission) * sunRad * shadowTransmittance * sunDot * misW;
					radiance += bounce > 0u ? min(direct, vec3(12.0)) : direct;
				}
			} else if (subsurfaceEnabled && metallic < 0.1 && (patternId == 2u || patternId == 3u || patternId == 6u || patternId == 8u)) {
				float wrapDot = clamp((dot(normal, jitteredSun) + 0.45) / 1.45, 0.0, 1.0);
				float backLight = pow(clamp(dot(viewDirection, -jitteredSun), 0.0, 1.0), 3.0);
				radiance += throughput * albedo * sunRad * ((wrapDot * 0.12 + backLight * 0.22) * (1.0 - metallic));
			}
		}

		if (p.lightCount > 0u) {
			uint lightIndex = min(uint(nextFloat(state) * float(p.lightCount)), p.lightCount - 1u);
			uint lightBase = p.lightDataOffset + lightIndex * 16u;
			vec3 lightPosition = vec3(materialData[lightBase], materialData[lightBase + 1u], materialData[lightBase + 2u]);
			float lightRange = max(materialData[lightBase + 3u], 0.001);
			vec3 lightColor = vec3(materialData[lightBase + 4u], materialData[lightBase + 5u], materialData[lightBase + 6u]);
			float lightBrightness = max(materialData[lightBase + 7u], 0.0);
			vec3 lightForward = normalize(vec3(materialData[lightBase + 8u], materialData[lightBase + 9u], materialData[lightBase + 10u]));
			float spotOuterCos = materialData[lightBase + 11u];
			float spotInnerCos = materialData[lightBase + 12u];
			float lightType = materialData[lightBase + 13u];
			float lightCastsShadow = materialData[lightBase + 14u];

			vec3 toLight = lightPosition - hitPoint;
			float distanceSquared = dot(toLight, toLight);
			float lightDistance = sqrt(max(distanceSquared, 0.0001));
			if (lightDistance < lightRange && lightDistance > EPSILON) {
				vec3 lightDirection = toLight / lightDistance;
				float nDotL = max(dot(normal, lightDirection), 0.0);
				float spotFactor = 1.0;
				if (lightType > 0.5) {
					float coneCos = dot(-lightDirection, lightForward);
					spotFactor = smoothstep(spotOuterCos, spotInnerCos, coneCos);
				}
				if (nDotL > 0.0 && spotFactor > 0.0 && dot(geoNormal, lightDirection) > 0.0) {
					vec3 shadowTransmittance = vec3(1.0);
					if (lightCastsShadow > 0.5) {
						float sinRadius = min(0.12 / lightDistance, 0.08);
						vec3 shadowDir = sinRadius > 0.001 ? sampleConeDirection(lightDirection, sinRadius, state) : lightDirection;
						shadowTransmittance = traceShadow(hitPoint + geoNormal * rayOffset, shadowDir, max(lightDistance - rayOffset, EPSILON));
					}
					if (maxComponent(shadowTransmittance) > 0.0) {
						float rangeRatio = lightDistance / lightRange;
						float rangeFalloff = pow(max(1.0 - rangeRatio * rangeRatio * rangeRatio * rangeRatio, 0.0), 2.0);
						float attenuation = rangeFalloff / max(distanceSquared, 0.25);
						vec3 lightRadiance = lightColor * (lightBrightness * 8.0 * attenuation * spotFactor * float(p.lightCount));
						vec3 direct = throughput * evaluateBRDF(normal, viewDirection, lightDirection, albedo, metallic, roughness, reflectance, transmission) * lightRadiance * shadowTransmittance * nDotL;
						radiance += bounce > 0u ? min(direct, vec3(16.0)) : direct;
					}
				}
			}
		}

		float specularProbability = clamp(maxComponent(surfaceFresnel) + (1.0 - roughness) * 0.20, 0.20, 0.85);
		if (nextFloat(state) < specularProbability) {
			vec3 halfway = sampleGGXVNDF(normal, viewDirection, roughness, state);
			direction = normalize(reflect(-viewDirection, halfway));
			if (dot(direction, normal) <= 0.0 || dot(direction, geoNormal) <= 0.0) {
				break;
			}
			float alpha = max(roughness * roughness, 0.0025);
			float vDotH = max(dot(viewDirection, halfway), 0.0);
			float nDotL = max(dot(normal, direction), 0.0);
			float nDotH = max(dot(normal, halfway), 0.0);
			vec3 fresnelH = fresnelSchlick(vDotH, f0);
			float g1L = geometrySmithGGX_VNDF(nDotL, alpha);
			prevBrdfPdf = distributionGGX(nDotH, alpha) * nDotH / max(4.0 * max(vDotH, 0.001), 0.001) * specularProbability;
			prevSpecular = roughness < 0.08;
			throughput *= fresnelH * g1L / specularProbability;
		} else {
			direction = cosineDirection(normal, state);
			if (dot(direction, geoNormal) <= 0.0) {
				direction = cosineDirection(geoNormal, state);
			}
			prevBrdfPdf = max(dot(normal, direction), 0.001) / PI * (1.0 - specularProbability);
			prevSpecular = false;
			throughput *= albedo * (1.0 - metallic) * (1.0 - surfaceFresnel) / (1.0 - specularProbability);
		}
		origin = hitPoint + geoNormal * rayOffset;

		if (bounce > 1u) {
			float survival = clamp(maxComponent(throughput), 0.05, 0.95);
			if (nextFloat(state) > survival) {
				break;
			}
			throughput /= survival;
		}
	}

		if (atmosphereEnabled && fogDensity > 1e-5) {
			vec3 camDir = normalize(cameraForward + cameraRight * uv.x + cameraUp * uv.y);
			float clampedDist = min(primaryDist, 420.0);
			float avgHeight = 0.5 * (cameraPosition.y + (cameraPosition.y + camDir.y * clampedDist));
			float heightFalloff = exp(-max(avgHeight, 0.0) * 0.012);
			float opticalDepth = clampedDist * fogDensity * heightFalloff;
			float transmittance = exp(-opticalDepth);
			vec3 scatterSky = skyColor(camDir, sunDirection) * 0.55;
			vec3 volSun = vec3(0.0);
			if (maxComponent(sunRadCached) > 0.0 && sunDirection.y > -0.15) {
				float marchDist = min(primaryDist, 180.0);
				const uint VOL_STEPS = 8u;
				float stepLen = marchDist / float(VOL_STEPS);
				float sunCos = dot(camDir, sunDirection);
				float mie = henyeyGreenstein(sunCos, 0.72);
				vec3 sunInScatter = vec3(0.0);
				float accumDepth = 0.0;
				for (uint vs = 0u; vs < VOL_STEPS; vs++) {
					float tSample = (float(vs) + nextFloat(state)) * stepLen;
					vec3 samplePos = cameraPosition + camDir * tSample;
					float stepFalloff = exp(-max(samplePos.y, 0.0) * 0.012);
					float stepOpt = stepLen * fogDensity * stepFalloff;
					vec3 sunVis = traceShadow(samplePos, sunDirection, FAR_DISTANCE);
					sunInScatter += sunVis * (exp(-accumDepth) * stepOpt);
					accumDepth += stepOpt;
				}
				volSun = sunRadCached * (sunInScatter * mie * 5.2);
			}
			radiance = mix(scatterSky, radiance, transmittance) + volSun;
		}
		totalRadiance += min(radiance, vec3(24.0));
	}

	values[pixelIndex] += vec4(totalRadiance, float(spp));
	float count = max(values[pixelIndex].a, 1.0);
	pixels[pixelIndex] = packColor(toneMap(values[pixelIndex].rgb / count * p.exposure));
}
]]

local DENOISE_SHADER_SOURCE = [[
#version 450
layout(local_size_x = 8, local_size_y = 8) in;

layout(set = 0, binding = 0, std430) buffer Accumulation {
	vec4 values[];
};

layout(set = 0, binding = 1, std430) buffer OutputPixels {
	uint pixels[];
};

layout(set = 0, binding = 2, std430) buffer Vertices { float vertexData[]; };
layout(set = 0, binding = 3, std430) buffer Indices { uint indexData[]; };
layout(set = 0, binding = 4, std430) buffer TriMaterials { uint materialOf[]; };
layout(set = 0, binding = 5, std430) buffer Materials { float materialData[]; };
layout(set = 0, binding = 6, std430) buffer BVHNodes { vec4 bvhNodes[]; };
layout(set = 0, binding = 7, std430) buffer BVHTris { uint bvhTris[]; };

layout(push_constant) uniform Params {
	uint width;
	uint height;
	uint sampleIndex;
	uint maxBounces;
	uint triangleCount;
	uint useBvh;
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
	uint lightCount;
	uint lightDataOffset;
} p;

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

float luminance(vec3 c) {
	return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

vec3 clampFirefly(vec3 c, float maxLum) {
	float l = luminance(c);
	if (l > maxLum) {
		return c * (maxLum / max(l, 1e-4));
	}
	return c;
}

void main() {
	ivec2 xy = ivec2(gl_GlobalInvocationID.xy);
	if (xy.x >= int(p.width) || xy.y >= int(p.height)) {
		return;
	}
	uint idx = uint(xy.y) * p.width + uint(xy.x);
	vec4 centerAccum = values[idx];
	float centerCount = max(centerAccum.a, 1.0);
	vec3 centerColor = centerAccum.rgb / centerCount;
	float centerLum = luminance(centerColor);

	// Pass 1: 3x3 local statistics with min/max trimming for firefly rejection & guide color
	vec3 sumTm = vec3(0.0);
	vec3 sumTm2 = vec3(0.0);
	float sumLum = 0.0;
	float minLum = 1e9;
	float maxLum = -1.0;
	vec3 minTm = vec3(0.0);
	vec3 maxTm = vec3(0.0);

	for (int dy = -1; dy <= 1; dy++) {
		int ny = clamp(xy.y + dy, 0, int(p.height) - 1);
		for (int dx = -1; dx <= 1; dx++) {
			int nx = clamp(xy.x + dx, 0, int(p.width) - 1);
			vec4 nAcc = values[uint(ny) * p.width + uint(nx)];
			vec3 nc = nAcc.rgb / max(nAcc.a, 1.0);
			float nl = luminance(nc);
			vec3 ntm = toneMap(nc * p.exposure);
			sumTm += ntm;
			sumTm2 += ntm * ntm;
			sumLum += nl;
			if (nl < minLum) { minLum = nl; minTm = ntm; }
			if (nl > maxLum) { maxLum = nl; maxTm = ntm; }
		}
	}

	vec3 trimmedMeanTm = (sumTm - minTm - maxTm) / 7.0;
	vec3 meanTm = sumTm / 9.0;
	vec3 varTm = max(sumTm2 / 9.0 - meanTm * meanTm, vec3(0.0));
	float localStd = sqrt(dot(varTm, vec3(0.333333)));
	float trimmedMeanLum = max((sumLum - minLum - maxLum) / 7.0, 0.0);
	float fireflyCeil = trimmedMeanLum * 2.4 + 0.14;

	vec3 centerClamped = clampFirefly(centerColor, fireflyCeil);
	vec3 centerTm = toneMap(centerClamped * p.exposure);
	vec3 guideTm = mix(trimmedMeanTm, clamp(centerTm, trimmedMeanTm - 0.16, trimmedMeanTm + 0.16), 0.35);

	float sigmaColor = clamp(localStd * 1.45 + 0.16 / sqrt(centerCount), 0.045, 0.36);
	float invTwoSigmaSpace2 = 1.0 / (2.0 * 2.5 * 2.5);
	float invTwoSigmaColor2 = 1.0 / (2.0 * sigmaColor * sigmaColor + 1e-5);

	bool bloomEnabled = (p.sunShadowFirstOnly & 8u) != 0u;
	vec3 sumColor = centerClamped;
	float sumWeight = 1.0;
	vec3 bloomSum = vec3(0.0);
	float bloomWeight = 0.0;

	// Pass 2: 7x7 dense joint-bilateral filter guided by trimmed neighborhood
	for (int dy = -3; dy <= 3; dy++) {
		int ny = clamp(xy.y + dy, 0, int(p.height) - 1);
		for (int dx = -3; dx <= 3; dx++) {
			if (dx == 0 && dy == 0) {
				continue;
			}
			int nx = clamp(xy.x + dx, 0, int(p.width) - 1);
			vec4 nAccum = values[uint(ny) * p.width + uint(nx)];
			vec3 nColor = nAccum.rgb / max(nAccum.a, 1.0);
			float spaceDist2 = float(dx * dx + dy * dy);

			if (bloomEnabled) {
				float nPeak = max(nColor.r, max(nColor.g, nColor.b));
				float bw = exp(-spaceDist2 * 0.18);
				if (nPeak > 1.15) {
					bloomSum += (nColor * ((nPeak - 1.15) / max(nPeak, 1e-4))) * bw;
				}
				bloomWeight += bw;
			}

			vec3 nClamped = clampFirefly(nColor, fireflyCeil * 1.15);
			vec3 diff = toneMap(nClamped * p.exposure) - guideTm;
			float colorDist2 = dot(diff, diff);
			float w = exp(-spaceDist2 * invTwoSigmaSpace2 - colorDist2 * invTwoSigmaColor2);
			sumColor += nClamped * w;
			sumWeight += w;
		}
	}

	// Wide strided taps for smooth low-frequency gradients on flat surfaces
	const ivec2 wideOffsets[8] = ivec2[8](
		ivec2(-5, 0), ivec2(5, 0), ivec2(0, -5), ivec2(0, 5),
		ivec2(-4, -4), ivec2(4, -4), ivec2(-4, 4), ivec2(4, 4)
	);
	for (int i = 0; i < 8; i++) {
		ivec2 ncCoord = clamp(xy + wideOffsets[i], ivec2(0), ivec2(int(p.width) - 1, int(p.height) - 1));
		vec4 nAccum = values[uint(ncCoord.y) * p.width + uint(ncCoord.x)];
		vec3 nColor = clampFirefly(nAccum.rgb / max(nAccum.a, 1.0), fireflyCeil * 1.15);
		vec3 diff = toneMap(nColor * p.exposure) - guideTm;
		float colorDist2 = dot(diff, diff);
		float spaceDist2 = float(wideOffsets[i].x * wideOffsets[i].x + wideOffsets[i].y * wideOffsets[i].y);
		float w = exp(-spaceDist2 * invTwoSigmaSpace2 - colorDist2 * invTwoSigmaColor2) * 0.75;
		sumColor += nColor * w;
		sumWeight += w;
	}

	float detailBlend = smoothstep(128.0, 1024.0, centerCount) * 0.45;
	vec3 denoised = mix(sumColor / max(sumWeight, 1e-4), centerClamped, detailBlend);
	if (bloomEnabled && bloomWeight > 0.0) {
		denoised += (bloomSum / bloomWeight) * 0.22;
	}
	pixels[idx] = packColor(toneMap(denoised * p.exposure));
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
	local size = surface and surface.AbsoluteSize or Vector2.new(1280, 720)
	local valid = size.X >= 16 and size.Y >= 9
	local baseW = valid and size.X or 1280
	local baseH = valid and size.Y or 720
	local width = math.floor(baseW * RESOLUTION_SCALE + 0.5)
	local height = math.floor(baseH * RESOLUTION_SCALE + 0.5)
	return math.clamp(width, 16, 1920), math.clamp(height, 9, 1080)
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

local function growBuffer(buf, neededBytes)
	local currentSize = buffer.len(buf)
	if neededBytes <= currentSize then
		return buf
	end
	local newSize = math.max(currentSize * 2, neededBytes, 256)
	local nextBuf = buffer.create(newSize)
	buffer.copy(nextBuf, 0, buf, 0, currentSize)
	return nextBuf
end

local function newSceneBuilder()
	return {
		VertexBuffer = buffer.create(4096 * 32),
		IndexBuffer = buffer.create(4096 * 12),
		TriMaterialBuffer = buffer.create(4096 * 4),
		VertexCount = 0,
		IndexCount = 0,
		TriangleCount = 0,
	}
end

local function appendVertex(builder, position, normal)
	local byteOffset = builder.VertexCount * 32
	builder.VertexBuffer = growBuffer(builder.VertexBuffer, byteOffset + 32)
	local vb = builder.VertexBuffer
	buffer.writef32(vb, byteOffset, position.X)
	buffer.writef32(vb, byteOffset + 4, position.Y)
	buffer.writef32(vb, byteOffset + 8, position.Z)
	buffer.writef32(vb, byteOffset + 12, normal.X)
	buffer.writef32(vb, byteOffset + 16, normal.Y)
	buffer.writef32(vb, byteOffset + 20, normal.Z)
	buffer.writef32(vb, byteOffset + 24, 0)
	buffer.writef32(vb, byteOffset + 28, 0)
	builder.VertexCount += 1
end

local function emitTriangle(builder, partCFrame, materialIndex, p1, p2, p3, n1, n2, n3)
	local base = builder.VertexCount
	appendVertex(builder, partCFrame:PointToWorldSpace(p1), normalized(partCFrame:VectorToWorldSpace(n1)))
	appendVertex(builder, partCFrame:PointToWorldSpace(p2), normalized(partCFrame:VectorToWorldSpace(n2)))
	appendVertex(builder, partCFrame:PointToWorldSpace(p3), normalized(partCFrame:VectorToWorldSpace(n3)))

	local idxByte = builder.IndexCount * 4
	builder.IndexBuffer = growBuffer(builder.IndexBuffer, idxByte + 12)
	local ib = builder.IndexBuffer
	buffer.writeu32(ib, idxByte, base)
	buffer.writeu32(ib, idxByte + 4, base + 1)
	buffer.writeu32(ib, idxByte + 8, base + 2)
	builder.IndexCount += 3

	local triByte = builder.TriangleCount * 4
	builder.TriMaterialBuffer = growBuffer(builder.TriMaterialBuffer, triByte + 4)
	buffer.writeu32(builder.TriMaterialBuffer, triByte, materialIndex)
	builder.TriangleCount += 1
end

local function emitFlatTriangle(builder, partCFrame, materialIndex, p1, p2, p3)
	local normal = normalized(cross(p2 - p1, p3 - p1))
	emitTriangle(builder, partCFrame, materialIndex, p1, p2, p3, normal, normal, normal)
end

local function emitFlatQuad(builder, partCFrame, materialIndex, a, b, c, d)
	emitFlatTriangle(builder, partCFrame, materialIndex, a, b, c)
	emitFlatTriangle(builder, partCFrame, materialIndex, a, c, d)
end

local function emitBox(builder, part, materialIndex)
	local partCFrame = part.CFrame
	local half = part.Size * 0.5
	local x = half.X
	local y = half.Y
	local z = half.Z
	-- All 6 faces in outward-facing CCW winding
	emitFlatQuad(builder, partCFrame, materialIndex, V(x, -y, z), V(x, -y, -z), V(x, y, -z), V(x, y, z))
	emitFlatQuad(builder, partCFrame, materialIndex, V(-x, -y, -z), V(-x, -y, z), V(-x, y, z), V(-x, y, -z))
	emitFlatQuad(builder, partCFrame, materialIndex, V(-x, y, z), V(x, y, z), V(x, y, -z), V(-x, y, -z))
	emitFlatQuad(builder, partCFrame, materialIndex, V(-x, -y, -z), V(x, -y, -z), V(x, -y, z), V(-x, -y, z))
	emitFlatQuad(builder, partCFrame, materialIndex, V(-x, -y, z), V(x, -y, z), V(x, y, z), V(-x, y, z))
	emitFlatQuad(builder, partCFrame, materialIndex, V(x, -y, -z), V(-x, -y, -z), V(-x, y, -z), V(x, y, -z))
	return 12
end

local function emitWedge(builder, part, materialIndex)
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
	emitFlatTriangle(builder, partCFrame, materialIndex, d, c, f)
	emitFlatTriangle(builder, partCFrame, materialIndex, d, f, e)
	emitFlatTriangle(builder, partCFrame, materialIndex, a, b, c)
	emitFlatTriangle(builder, partCFrame, materialIndex, a, c, d)
	emitFlatTriangle(builder, partCFrame, materialIndex, e, f, b)
	emitFlatTriangle(builder, partCFrame, materialIndex, e, b, a)
	emitFlatTriangle(builder, partCFrame, materialIndex, a, d, e)
	emitFlatTriangle(builder, partCFrame, materialIndex, c, b, f)
	return 8
end

local function emitBall(builder, part, materialIndex)
	local partCFrame = part.CFrame
	local half = part.Size * 0.5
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
			emitTriangle(builder, partCFrame, materialIndex, aPos, cPos, bPos, aNormal, cNormal, bNormal)
			emitTriangle(builder, partCFrame, materialIndex, aPos, dPos, cPos, aNormal, dNormal, cNormal)
		end
	end
	return BALL_RINGS * BALL_SECTORS * 2
end

local function emitCylinder(builder, part, materialIndex)
	local partCFrame = part.CFrame
	local half = part.Size * 0.5
	local hx = half.X
	local ry = half.Y
	local rz = half.Z
	local leftCapNormal = V(-1, 0, 0)
	local rightCapNormal = V(1, 0, 0)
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
		emitTriangle(builder, partCFrame, materialIndex, aPos, cPos, bPos, aNormal, cNormal, bNormal)
		emitTriangle(builder, partCFrame, materialIndex, aPos, dPos, cPos, aNormal, dNormal, cNormal)
		emitTriangle(
			builder,
			partCFrame,
			materialIndex,
			V(-hx, 0, 0),
			aPos,
			dPos,
			leftCapNormal,
			leftCapNormal,
			leftCapNormal
		)
		emitTriangle(
			builder,
			partCFrame,
			materialIndex,
			V(hx, 0, 0),
			cPos,
			bPos,
			rightCapNormal,
			rightCapNormal,
			rightCapNormal
		)
	end
	return CYLINDER_SECTORS * 4
end

local function emitMeshPart(builder, part, materialIndex, maxRemainingTris)
	local mesh, meshError = compute:GetMeshFromInstance(part)
	local fromAsset = false
	if not mesh or not mesh.Vertices or not mesh.Indices then
		local meshIndex = 0
		pcall(function()
			if type(part.MeshIndex) == "number" then
				meshIndex = part.MeshIndex
			end
		end)
		local okContent, meshContent = pcall(function()
			return part.MeshContent
		end)
		if okContent and meshContent then
			local okLoad, loaded = pcall(function()
				return compute:LoadMesh(meshContent, meshIndex)
			end)
			if okLoad and loaded and loaded.Vertices and loaded.Indices then
				mesh = loaded
				fromAsset = true
			end
		end
		if not mesh then
			local okId, meshId = pcall(function()
				return part.MeshId
			end)
			if okId and type(meshId) == "string" and meshId ~= "" then
				local okLoad, loaded = pcall(function()
					return compute:LoadMesh(meshId, meshIndex)
				end)
				if okLoad and loaded and loaded.Vertices and loaded.Indices then
					mesh = loaded
					fromAsset = true
				end
			end
		end
	end
	if not mesh or not mesh.Vertices or not mesh.Indices then
		if meshError then
			warn("Path tracer mesh skipped:", part:GetFullName(), meshError)
		end
		return nil
	end
	local vertexCount = math.floor(mesh.VertexCount or 0)
	local indexCount = math.floor(mesh.IndexCount or 0)
	local triCount = math.floor(indexCount / 3)
	if vertexCount <= 0 or triCount <= 0 then
		return nil
	end
	if triCount > maxRemainingTris then
		return -1
	end

	local sourceVertices = mesh.Vertices
	local sourceIndices = mesh.Indices
	local stride = math.max(math.floor(mesh.VertexStride or 32), 12)
	if buffer.len(sourceVertices) < vertexCount * stride then
		stride = math.floor(buffer.len(sourceVertices) / vertexCount)
		if stride < 12 then
			return nil
		end
	end
	local hasNormals = stride >= 24

	local scale = V(1, 1, 1)
	local centerOffset = V(0, 0, 0)
	local partSize = part.Size
	local minX, minY, minZ = math.huge, math.huge, math.huge
	local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
	for i = 0, vertexCount - 1 do
		local off = i * stride
		local x = buffer.readf32(sourceVertices, off)
		local y = buffer.readf32(sourceVertices, off + 4)
		local z = buffer.readf32(sourceVertices, off + 8)
		if x < minX then minX = x end
		if y < minY then minY = y end
		if z < minZ then minZ = z end
		if x > maxX then maxX = x end
		if y > maxY then maxY = y end
		if z > maxZ then maxZ = z end
	end
	local extX = maxX - minX
	local extY = maxY - minY
	local extZ = maxZ - minZ
	if extX > 1e-4 and extY > 1e-4 and extZ > 1e-4 then
		scale = V(partSize.X / extX, partSize.Y / extY, partSize.Z / extZ)
		if fromAsset or part:IsA("PartOperation") or math.abs(scale.X - 1) > 0.002 or math.abs(scale.Y - 1) > 0.002 or math.abs(scale.Z - 1) > 0.002 then
			centerOffset = V((minX + maxX) * 0.5, (minY + maxY) * 0.5, (minZ + maxZ) * 0.5)
		else
			scale = V(1, 1, 1)
		end
	end

	local partCFrame = part.CFrame
	local vertexBase = builder.VertexCount
	builder.VertexBuffer = growBuffer(builder.VertexBuffer, (vertexBase + vertexCount) * 32)
	local vb = builder.VertexBuffer
	for i = 0, vertexCount - 1 do
		local srcOffset = i * stride
		local dstOffset = (vertexBase + i) * 32
		local lx = (buffer.readf32(sourceVertices, srcOffset) - centerOffset.X) * scale.X
		local ly = (buffer.readf32(sourceVertices, srcOffset + 4) - centerOffset.Y) * scale.Y
		local lz = (buffer.readf32(sourceVertices, srcOffset + 8) - centerOffset.Z) * scale.Z
		local position = partCFrame:PointToWorldSpace(V(lx, ly, lz))
		local normal = V(0, 1, 0)
		if hasNormals then
			local nx = buffer.readf32(sourceVertices, srcOffset + 12) / math.max(scale.X, 1e-4)
			local ny = buffer.readf32(sourceVertices, srcOffset + 16) / math.max(scale.Y, 1e-4)
			local nz = buffer.readf32(sourceVertices, srcOffset + 20) / math.max(scale.Z, 1e-4)
			normal = normalized(partCFrame:VectorToWorldSpace(V(nx, ny, nz)))
		end
		buffer.writef32(vb, dstOffset, position.X)
		buffer.writef32(vb, dstOffset + 4, position.Y)
		buffer.writef32(vb, dstOffset + 8, position.Z)
		buffer.writef32(vb, dstOffset + 12, normal.X)
		buffer.writef32(vb, dstOffset + 16, normal.Y)
		buffer.writef32(vb, dstOffset + 20, normal.Z)
		buffer.writef32(vb, dstOffset + 24, 0)
		buffer.writef32(vb, dstOffset + 28, 0)
	end
	builder.VertexCount += vertexCount

	local indexBase = builder.IndexCount
	local usedIndexCount = triCount * 3
	local indexStride = if buffer.len(sourceIndices) >= usedIndexCount * 4 then 4 else 2
	builder.IndexBuffer = growBuffer(builder.IndexBuffer, (indexBase + usedIndexCount) * 4)
	local ib = builder.IndexBuffer
	for i = 0, usedIndexCount - 1 do
		local rawIdx = if indexStride == 4
			then buffer.readu32(sourceIndices, i * 4)
			else buffer.readu16(sourceIndices, i * 2)
		if rawIdx >= vertexCount then
			rawIdx = 0
		end
		buffer.writeu32(ib, (indexBase + i) * 4, rawIdx + vertexBase)
	end
	builder.IndexCount += usedIndexCount

	local triBase = builder.TriangleCount
	builder.TriMaterialBuffer = growBuffer(builder.TriMaterialBuffer, (triBase + triCount) * 4)
	local tb = builder.TriMaterialBuffer
	for i = 0, triCount - 1 do
		buffer.writeu32(tb, (triBase + i) * 4, materialIndex)
	end
	builder.TriangleCount += triCount
	return triCount
end

local function emitPrimitive(builder, part, materialIndex, maxRemainingTris)
	if not part:IsA("MeshPart") then
		local shape = part.Shape
		if shape == Enum.PartType.Ball then
			local needed = BALL_RINGS * BALL_SECTORS * 2
			if needed > maxRemainingTris then
				return -1
			end
			return emitBall(builder, part, materialIndex)
		elseif shape == Enum.PartType.Cylinder then
			local needed = CYLINDER_SECTORS * 4
			if needed > maxRemainingTris then
				return -1
			end
			return emitCylinder(builder, part, materialIndex)
		elseif shape == Enum.PartType.Wedge then
			if 8 > maxRemainingTris then
				return -1
			end
			return emitWedge(builder, part, materialIndex)
		end
	end
	if 12 > maxRemainingTris then
		return -1
	end
	return emitBox(builder, part, materialIndex)
end

local MATERIAL_ROUGHNESS = {
	Plastic = 0.48,
	SmoothPlastic = 0.24,
	Metal = 0.22,
	CorrodedMetal = 0.78,
	DiamondPlate = 0.32,
	Foil = 0.14,
	Glass = 0.045,
	Ice = 0.09,
	Glacier = 0.14,
	Neon = 0.42,
	Wood = 0.72,
	WoodPlanks = 0.66,
	Fabric = 0.92,
	Carpet = 0.95,
	Leather = 0.62,
	Cardboard = 0.86,
	Rubber = 0.74,
	Marble = 0.24,
	Granite = 0.72,
	Concrete = 0.88,
	Pavement = 0.84,
	Plaster = 0.86,
	Brick = 0.82,
	Cobblestone = 0.80,
	CeramicTiles = 0.22,
	ClayRoofTiles = 0.74,
	RoofShingles = 0.82,
	Slate = 0.82,
	Basalt = 0.88,
	Limestone = 0.84,
	Sandstone = 0.86,
	Rock = 0.90,
	Pebble = 0.84,
	Asphalt = 0.90,
	Grass = 0.95,
	LeafyGrass = 0.94,
	Ground = 0.94,
	Sand = 0.94,
	Salt = 0.78,
	Snow = 0.82,
	Mud = 0.92,
	CrackedLava = 0.76,
	ForceField = 0.15,
	Water = 0.05,
}

local MATERIAL_METALLIC = {
	Metal = 0.96,
	CorrodedMetal = 0.72,
	DiamondPlate = 0.90,
	Foil = 0.98,
}

local MATERIAL_TRANSMISSION = {
	Glass = 0.94,
	Ice = 0.72,
	Glacier = 0.55,
	Water = 0.88,
	ForceField = 0.78,
}

local MATERIAL_PATTERNS = {
	Wood = 1,
	WoodPlanks = 1,
	Brick = 2,
	Cobblestone = 2,
	CeramicTiles = 2,
	ClayRoofTiles = 2,
	RoofShingles = 2,
	Marble = 3,
	Granite = 3,
	Concrete = 3,
	Slate = 3,
	Sandstone = 3,
	Limestone = 3,
	Basalt = 3,
	Rock = 3,
	Asphalt = 3,
	Pavement = 3,
	Plaster = 3,
	DiamondPlate = 4,
	CorrodedMetal = 5,
	Fabric = 6,
	Carpet = 6,
	Leather = 6,
	Grass = 7,
	LeafyGrass = 7,
	Ground = 7,
	Sand = 7,
	Snow = 7,
	Mud = 7,
	Pebble = 7,
	CrackedLava = 8,
	ForceField = 9,
}

local function srgbChannelToLinear(c)
	if c <= 0.04045 then
		return c / 12.92
	end
	return ((c + 0.055) / 1.055) ^ 2.4
end

local function colorToLinear(color)
	return srgbChannelToLinear(color.R), srgbChannelToLinear(color.G), srgbChannelToLinear(color.B)
end

local function collectMaterialVariants()
	local variants = {}
	local function scanRoot(root)
		pcall(function()
			for _, obj in ipairs(root:GetDescendants()) do
				if obj:IsA("MaterialVariant") then
					local ok, enabled = pcall(function()
						return obj.Enabled
					end)
					if not ok or enabled ~= false then
						variants[obj.Name] = obj
					end
				end
			end
		end)
	end
	pcall(function()
		scanRoot(game:GetService("MaterialService"))
	end)
	scanRoot(game)
	return variants
end

local function allocTextureSlot(texId, texPool)
	if type(texId) ~= "number" or texId <= 0 or not texPool then
		return 0
	end
	for idx, existing in ipairs(texPool) do
		if existing == texId then
			return idx
		end
	end
	if #texPool >= 8 then
		return 0
	end
	table.insert(texPool, texId)
	return #texPool
end

local function partMaterialValues(part, materialVariants, texPool)
	local color = part.Color
	local r, g, b = colorToLinear(color)
	local materialName = part.Material.Name
	local metallic = MATERIAL_METALLIC[materialName] or 0
	local roughness = MATERIAL_ROUGHNESS[materialName] or 0.78
	local transmission = MATERIAL_TRANSMISSION[materialName] or 0
	local patternId = MATERIAL_PATTERNS[materialName] or 0
	local opacity = 1 - math.clamp(part.Transparency, 0, 1)
	local reflectance = 0
	local castsShadow = true
	local emissionX, emissionY, emissionZ = 0, 0, 0

	if materialName == "Neon" then
		emissionX, emissionY, emissionZ = r * 3.5, g * 3.5, b * 3.5
	end

	pcall(function()
		local variantName = part.MaterialVariant
		if type(variantName) == "string" and variantName ~= "" and materialVariants[variantName] then
			local variant = materialVariants[variantName]
			if variant.Color then
				r, g, b = colorToLinear(variant.Color)
			end
			if type(variant.Roughness) == "number" then
				roughness = math.clamp(variant.Roughness, 0.035, 1)
			end
			if type(variant.Metalness) == "number" then
				metallic = math.clamp(variant.Metalness, 0, 1)
			end
			if
				variant.EmissiveColor
				and type(variant.EmissiveStrength) == "number"
				and variant.EmissiveStrength > 0
			then
				local er, eg, eb = colorToLinear(variant.EmissiveColor)
				local s = variant.EmissiveStrength
				emissionX += er * s
				emissionY += eg * s
				emissionZ += eb * s
			end
		end
	end)

	pcall(function()
		reflectance = math.clamp(part.Reflectance, 0, 1)
	end)
	pcall(function()
		castsShadow = part.CastShadow
	end)

	local uvScale = 0.2
	local packedTex1 = 0
	local packedTex2 = 0
	if compute and texPool then
		pcall(function()
			local variantName = part.MaterialVariant
			if type(variantName) == "string" and variantName ~= "" and materialVariants[variantName] then
				local variant = materialVariants[variantName]
				local texInfo = compute:GetMaterialTextures(variant)
				if type(texInfo) == "table" then
					if type(texInfo.UVScale) == "number" and texInfo.UVScale > 0 then
						uvScale = texInfo.UVScale
					elseif type(variant.StudsPerTile) == "number" and variant.StudsPerTile > 0 then
						uvScale = 1 / variant.StudsPerTile
					end
					local sAlbedo = allocTextureSlot(texInfo.Albedo, texPool)
					local sNormal = allocTextureSlot(texInfo.Normal, texPool)
					local sRough = allocTextureSlot(texInfo.RoughnessMap, texPool)
					local sMetal = allocTextureSlot(texInfo.MetallicMap, texPool)
					local sOrm = allocTextureSlot(texInfo.ORM, texPool)
					local sEmissive = allocTextureSlot(texInfo.Emissive, texPool)
					local sAo = allocTextureSlot(texInfo.AO, texPool)
					packedTex1 = sAlbedo + sNormal * 16 + sRough * 256 + sMetal * 4096
					packedTex2 = sOrm + sEmissive * 16 + sAo * 256
				end
			end
		end)
	end

	local flags = patternId * 2 + (if castsShadow then 1 else 0)

	return {
		r,
		g,
		b,
		metallic,
		emissionX,
		emissionY,
		emissionZ,
		roughness,
		reflectance,
		opacity,
		transmission,
		flags,
		uvScale,
		packedTex1,
		packedTex2,
		0,
	}
end

local TERRAIN_COLOR_FALLBACK = {
	Grass = Color3.fromRGB(98, 134, 62),
	LeafyGrass = Color3.fromRGB(84, 128, 52),
	Ground = Color3.fromRGB(112, 86, 62),
	Mud = Color3.fromRGB(82, 62, 48),
	Sand = Color3.fromRGB(214, 194, 146),
	Sandstone = Color3.fromRGB(168, 126, 92),
	Rock = Color3.fromRGB(118, 118, 122),
	Basalt = Color3.fromRGB(58, 60, 66),
	Slate = Color3.fromRGB(92, 98, 108),
	Limestone = Color3.fromRGB(192, 186, 168),
	CrackedLava = Color3.fromRGB(72, 34, 24),
	Snow = Color3.fromRGB(238, 242, 248),
	Ice = Color3.fromRGB(166, 214, 240),
	Glacier = Color3.fromRGB(142, 198, 232),
	Salt = Color3.fromRGB(232, 232, 236),
	Concrete = Color3.fromRGB(146, 148, 150),
	Pavement = Color3.fromRGB(136, 134, 130),
	Asphalt = Color3.fromRGB(64, 66, 70),
	Cobblestone = Color3.fromRGB(132, 126, 118),
	Brick = Color3.fromRGB(152, 84, 68),
	WoodPlanks = Color3.fromRGB(146, 108, 70),
	Water = Color3.fromRGB(48, 126, 178),
}

local function terrainMaterialValues(terrain, matEnum)
	local matName = "Ground"
	pcall(function()
		matName = matEnum.Name
	end)
	local color = TERRAIN_COLOR_FALLBACK[matName] or Color3.fromRGB(112, 86, 62)
	pcall(function()
		local c = terrain:GetMaterialColor(matEnum)
		if typeof(c) == "Color3" then
			color = c
		end
	end)
	local spec = MATERIAL_DEFAULTS[matName] or { roughness = 0.85, metallic = 0.0, reflectance = 0.08 }
	local r, g, b = colorToLinear(color)
	local transmission = 0
	local roughness = spec.roughness
	local reflectance = spec.reflectance or 0
	if matName == "Water" then
		transmission = 0.78
		roughness = 0.05
		reflectance = 0.55
	end
	local patternId = MATERIAL_PATTERNS[matName] or 0
	local flags = patternId * 2
	return {
		r,
		g,
		b,
		spec.metallic,
		0,
		0,
		0,
		roughness,
		reflectance,
		1,
		transmission,
		flags,
		0.2,
		0,
		0,
		0,
	}
end

local function emitTerrain(builder, terrain, materials, maxRemainingTris)
	local VOXEL = 4
	local center = V(0, 0, 0)
	local half = V(128, 64, 128)
	local okBounds, tPos, tSize = pcall(function()
		return terrain.Position, terrain.Size
	end)
	if okBounds and typeof(tPos) == "Vector3" and typeof(tSize) == "Vector3" and tSize.Magnitude > 1 then
		center = tPos
		half = V(
			math.clamp(tSize.X * 0.5 + VOXEL * 2, 16, 160),
			math.clamp(tSize.Y * 0.5 + VOXEL * 2, 16, 80),
			math.clamp(tSize.Z * 0.5 + VOXEL * 2, 16, 160)
		)
	else
		pcall(function()
			local cam = Workspace.CurrentCamera
			if cam then
				center = cam.CFrame.Position
			end
		end)
	end

	local region = Region3.new(center - half, center + half):ExpandToGrid(VOXEL)
	local okRead, mats, occs = pcall(function()
		return terrain:ReadVoxels(region, VOXEL)
	end)
	if not okRead or not mats or not occs or not mats.Size then
		warn("Path tracer terrain ReadVoxels failed:", mats)
		return 0
	end
	local minW = region.CFrame.Position - region.Size * 0.5

	local sz = mats.Size
	local sx, sy, szz = math.floor(sz.X), math.floor(sz.Y), math.floor(sz.Z)
	if sx < 2 or sy < 2 or szz < 2 then
		return 0
	end

	local iso = 0.5
	pcall(function()
		if type(terrain.IsoLevel) == "number" and terrain.IsoLevel > 0.01 and terrain.IsoLevel < 0.99 then
			iso = terrain.IsoLevel
		end
	end)

	local origin = minW
	local strideY = sx
	local strideZ = sx * sy
	local cellVert = {}
	local vx = {}
	local vy = {}
	local vz = {}
	local nx = {}
	local ny = {}
	local nz = {}
	local cellMat = {}
	local localVertCount = 0

	local matIndexByName = {}
	local function getTerrainMatIndex(matEnum)
		local key = "Ground"
		pcall(function()
			key = matEnum.Name
		end)
		local existing = matIndexByName[key]
		if existing ~= nil then
			return existing
		end
		local idx = math.floor(#materials / MATERIAL_STRIDE)
		local vals = terrainMaterialValues(terrain, matEnum)
		local off = #materials
		for i = 1, MATERIAL_STRIDE do
			materials[off + i] = vals[i] or 0
		end
		matIndexByName[key] = idx
		return idx
	end

	local edgeA = { 1, 3, 5, 7, 1, 2, 5, 6, 1, 2, 3, 4 }
	local edgeB = { 2, 4, 6, 8, 3, 4, 7, 8, 5, 6, 7, 8 }
	local cxOff = { 0, 1, 0, 1, 0, 1, 0, 1 }
	local cyOff = { 0, 0, 1, 1, 0, 0, 1, 1 }
	local czOff = { 0, 0, 0, 0, 1, 1, 1, 1 }
	local cOcc = { 0, 0, 0, 0, 0, 0, 0, 0 }
	local airMat = nil
	pcall(function()
		airMat = Enum.Material.Air
	end)

	for z = 1, szz - 1 do
		local occZ0 = occs
		for y = 1, sy - 1 do
			for x = 1, sx - 1 do
				local o1 = occZ0[x][y][z] or 0
				local o2 = occZ0[x + 1][y][z] or 0
				local o3 = occZ0[x][y + 1][z] or 0
				local o4 = occZ0[x + 1][y + 1][z] or 0
				local o5 = occZ0[x][y][z + 1] or 0
				local o6 = occZ0[x + 1][y][z + 1] or 0
				local o7 = occZ0[x][y + 1][z + 1] or 0
				local o8 = occZ0[x + 1][y + 1][z + 1] or 0

				local mask = 0
				if o1 >= iso then
					mask += 1
				end
				if o2 >= iso then
					mask += 2
				end
				if o3 >= iso then
					mask += 4
				end
				if o4 >= iso then
					mask += 8
				end
				if o5 >= iso then
					mask += 16
				end
				if o6 >= iso then
					mask += 32
				end
				if o7 >= iso then
					mask += 64
				end
				if o8 >= iso then
					mask += 128
				end

				if mask ~= 0 and mask ~= 255 then
					cOcc[1] = o1
					cOcc[2] = o2
					cOcc[3] = o3
					cOcc[4] = o4
					cOcc[5] = o5
					cOcc[6] = o6
					cOcc[7] = o7
					cOcc[8] = o8

					local sumX, sumY, sumZ, hits = 0, 0, 0, 0
					for e = 1, 12 do
						local ia, ib = edgeA[e], edgeB[e]
						local oa, ob = cOcc[ia], cOcc[ib]
						if (oa >= iso) ~= (ob >= iso) then
							local denom = ob - oa
							local t = if math.abs(denom) > 1e-5 then math.clamp((iso - oa) / denom, 0, 1) else 0.5
							sumX += cxOff[ia] + (cxOff[ib] - cxOff[ia]) * t
							sumY += cyOff[ia] + (cyOff[ib] - cyOff[ia]) * t
							sumZ += czOff[ia] + (czOff[ib] - czOff[ia]) * t
							hits += 1
						end
					end

					if hits > 0 then
						local inv = 1 / hits
						localVertCount += 1
						local cid = (z - 1) * strideZ + (y - 1) * strideY + x
						cellVert[cid] = localVertCount
						vx[localVertCount] = origin.X + (x - 0.5 + sumX * inv) * VOXEL
						vy[localVertCount] = origin.Y + (y - 0.5 + sumY * inv) * VOXEL
						vz[localVertCount] = origin.Z + (z - 0.5 + sumZ * inv) * VOXEL
						nx[localVertCount] = 0
						ny[localVertCount] = 0
						nz[localVertCount] = 0

						local bestOcc = -1
						local bestMat = nil
						for c = 1, 8 do
							if cOcc[c] > bestOcc then
								local m = mats[x + cxOff[c]][y + cyOff[c]][z + czOff[c]]
								if m and m ~= airMat then
									bestOcc = cOcc[c]
									bestMat = m
								end
							end
						end
						cellMat[cid] = getTerrainMatIndex(bestMat or Enum.Material.Ground)
					end
				end
			end
		end
	end

	if localVertCount == 0 then
		return 0
	end

	local qA, qB, qC, qD, qMat = {}, {}, {}, {}, {}
	local quadCount = 0

	local function pushQuad(a, b, c, d, matIdx, flip)
		if not a or not b or not c or not d then
			return
		end
		if (quadCount + 1) * 2 > maxRemainingTris then
			return
		end
		if flip then
			b, d = d, b
		end
		quadCount += 1
		qA[quadCount] = a
		qB[quadCount] = b
		qC[quadCount] = c
		qD[quadCount] = d
		qMat[quadCount] = matIdx

		local abx, aby, abz = vx[b] - vx[a], vy[b] - vy[a], vz[b] - vz[a]
		local acx, acy, acz = vx[c] - vx[a], vy[c] - vy[a], vz[c] - vz[a]
		local fnx = aby * acz - abz * acy
		local fny = abz * acx - abx * acz
		local fnz = abx * acy - aby * acx
		nx[a] += fnx
		ny[a] += fny
		nz[a] += fnz
		nx[b] += fnx
		ny[b] += fny
		nz[b] += fnz
		nx[c] += fnx
		ny[c] += fny
		nz[c] += fnz
		nx[d] += fnx
		ny[d] += fny
		nz[d] += fnz
	end

	for z = 2, szz - 1 do
		for y = 2, sy - 1 do
			for x = 1, sx - 1 do
				local s0 = occs[x][y][z] >= iso
				local s1 = occs[x + 1][y][z] >= iso
				if s0 ~= s1 then
					local c00 = (z - 2) * strideZ + (y - 2) * strideY + x
					local c10 = (z - 2) * strideZ + (y - 1) * strideY + x
					local c11 = (z - 1) * strideZ + (y - 1) * strideY + x
					local c01 = (z - 1) * strideZ + (y - 2) * strideY + x
					pushQuad(cellVert[c00], cellVert[c10], cellVert[c11], cellVert[c01], cellMat[c11] or 0, not s0)
				end
			end
		end
	end

	for z = 2, szz - 1 do
		for y = 1, sy - 1 do
			for x = 2, sx - 1 do
				local s0 = occs[x][y][z] >= iso
				local s1 = occs[x][y + 1][z] >= iso
				if s0 ~= s1 then
					local c00 = (z - 2) * strideZ + (y - 1) * strideY + (x - 1)
					local c01 = (z - 1) * strideZ + (y - 1) * strideY + (x - 1)
					local c11 = (z - 1) * strideZ + (y - 1) * strideY + x
					local c10 = (z - 2) * strideZ + (y - 1) * strideY + x
					pushQuad(cellVert[c00], cellVert[c01], cellVert[c11], cellVert[c10], cellMat[c11] or 0, not s0)
				end
			end
		end
	end

	for z = 1, szz - 1 do
		for y = 2, sy - 1 do
			for x = 2, sx - 1 do
				local s0 = occs[x][y][z] >= iso
				local s1 = occs[x][y][z + 1] >= iso
				if s0 ~= s1 then
					local c00 = (z - 1) * strideZ + (y - 2) * strideY + (x - 1)
					local c10 = (z - 1) * strideZ + (y - 2) * strideY + x
					local c11 = (z - 1) * strideZ + (y - 1) * strideY + x
					local c01 = (z - 1) * strideZ + (y - 1) * strideY + (x - 1)
					pushQuad(cellVert[c00], cellVert[c10], cellVert[c11], cellVert[c01], cellMat[c11] or 0, not s0)
				end
			end
		end
	end

	if quadCount == 0 then
		return 0
	end

	local vertexBase = builder.VertexCount
	builder.VertexBuffer = growBuffer(builder.VertexBuffer, (vertexBase + localVertCount) * 32)
	local vb = builder.VertexBuffer
	for i = 1, localVertCount do
		local gx, gy, gz = nx[i], ny[i], nz[i]
		local len = math.sqrt(gx * gx + gy * gy + gz * gz)
		if len > 1e-5 then
			gx /= len
			gy /= len
			gz /= len
		else
			gx, gy, gz = 0, 1, 0
		end
		local off = (vertexBase + i - 1) * 32
		buffer.writef32(vb, off, vx[i])
		buffer.writef32(vb, off + 4, vy[i])
		buffer.writef32(vb, off + 8, vz[i])
		buffer.writef32(vb, off + 12, gx)
		buffer.writef32(vb, off + 16, gy)
		buffer.writef32(vb, off + 20, gz)
		buffer.writef32(vb, off + 24, 0)
		buffer.writef32(vb, off + 28, 0)
	end
	builder.VertexCount += localVertCount

	local triCount = quadCount * 2
	local indexBase = builder.IndexCount
	builder.IndexBuffer = growBuffer(builder.IndexBuffer, (indexBase + triCount * 3) * 4)
	local ib = builder.IndexBuffer
	local triBase = builder.TriangleCount
	builder.TriMaterialBuffer = growBuffer(builder.TriMaterialBuffer, (triBase + triCount) * 4)
	local tb = builder.TriMaterialBuffer

	for q = 1, quadCount do
		local a = vertexBase + qA[q] - 1
		local b = vertexBase + qB[q] - 1
		local c = vertexBase + qC[q] - 1
		local d = vertexBase + qD[q] - 1
		local ioff = (indexBase + (q - 1) * 6) * 4
		buffer.writeu32(ib, ioff, a)
		buffer.writeu32(ib, ioff + 4, b)
		buffer.writeu32(ib, ioff + 8, c)
		buffer.writeu32(ib, ioff + 12, a)
		buffer.writeu32(ib, ioff + 16, c)
		buffer.writeu32(ib, ioff + 20, d)

		local toff = (triBase + (q - 1) * 2) * 4
		local m = qMat[q]
		buffer.writeu32(tb, toff, m)
		buffer.writeu32(tb, toff + 4, m)
	end
	builder.IndexCount += triCount * 3
	builder.TriangleCount += triCount
	return triCount
end

local function collectScene()
	local builder = newSceneBuilder()
	local materialVariants = collectMaterialVariants()
	local materials = {}
	local sceneTextures = {}
	local lights = {}
	local partCount = 0
	local skipped = 0

	local faceDirections = {
		Top = V(0, 1, 0),
		Bottom = V(0, -1, 0),
		Left = V(-1, 0, 0),
		Right = V(1, 0, 0),
		Front = V(0, 0, -1),
		Back = V(0, 0, 1),
	}

	local seenTerrain = false
	for _, object in ipairs(Workspace:GetDescendants()) do
		if object:IsA("Terrain") then
			seenTerrain = true
			local remaining = MAX_TRIANGLES - builder.TriangleCount
			if remaining > 0 then
				local okTerrain, terrainTris = pcall(emitTerrain, builder, object, materials, remaining)
				if not okTerrain then
					warn("Path tracer terrain error:", terrainTris)
				elseif terrainTris and terrainTris > 0 then
					partCount += 1
				end
			end
		elseif object:IsA("BasePart") and not object:IsA("NegateOperation") and object.Transparency < 0.999 then
			local remaining = MAX_TRIANGLES - builder.TriangleCount
			if remaining <= 0 then
				skipped += 1
			else
				local materialIndex = math.floor(#materials / MATERIAL_STRIDE)
				local emitted = nil
				if object:IsA("MeshPart") then
					emitted = emitMeshPart(builder, object, materialIndex, remaining)
				end
				if emitted == nil then
					emitted = emitPrimitive(builder, object, materialIndex, remaining)
				end
				if emitted and emitted < 0 then
					skipped += 1
				elseif emitted and emitted > 0 then
					local materialValues = partMaterialValues(object, materialVariants, sceneTextures)
					local materialOffset = #materials
					for i = 1, MATERIAL_STRIDE do
						materials[materialOffset + i] = materialValues[i] or 0
					end
					partCount += 1
				end
			end
		elseif
			(object:IsA("PointLight") or object:IsA("SpotLight") or object:IsA("SurfaceLight"))
			and #lights < MAX_LIGHTS
		then
			local light = object
			local ok, enabled, brightness, range, color, shadows = pcall(function()
				return light.Enabled, light.Brightness, light.Range, light.Color, light.Shadows
			end)
			if ok and enabled and brightness > 0 and range > 0 then
				local parent = light.Parent
				local lightFrame
				local localDirection = V(0, 0, -1)
				if parent and parent:IsA("Attachment") then
					lightFrame = parent.WorldCFrame
				elseif parent and parent:IsA("BasePart") then
					lightFrame = parent.CFrame
					if light:IsA("SpotLight") or light:IsA("SurfaceLight") then
						local faceName = "Front"
						pcall(function()
							faceName = light.Face.Name
						end)
						localDirection = faceDirections[faceName] or localDirection
					end
				end

				if lightFrame then
					local lightType = if light:IsA("PointLight") then 0 else 1
					local angle = 180
					if lightType > 0 then
						pcall(function()
							angle = math.clamp(light.Angle, 1, 179)
						end)
					end
					local outerCos = math.cos(math.rad(angle * 0.5))
					local innerCos = math.cos(math.rad(angle * 0.4))
					local direction = normalized(lightFrame:VectorToWorldSpace(localDirection))
					local position = lightFrame.Position
					local intensity = math.max(brightness, 0)
					local lr, lg, lb = colorToLinear(color)
					local lightValues = {
						position.X,
						position.Y,
						position.Z,
						range,
						lr,
						lg,
						lb,
						intensity,
						direction.X,
						direction.Y,
						direction.Z,
						outerCos,
						innerCos,
						lightType,
						if shadows then 1 else 0,
						0,
					}
					lights[#lights + 1] = lightValues
				end
			end
		end
	end

	if not seenTerrain then
		local okSvc, terrainSvc = pcall(function()
			return game:GetService("Terrain")
		end)
		if okSvc and terrainSvc then
			local remaining = MAX_TRIANGLES - builder.TriangleCount
			if remaining > 0 then
				local okTerrain, terrainTris = pcall(emitTerrain, builder, terrainSvc, materials, remaining)
				if not okTerrain then
					warn("Path tracer terrain error:", terrainTris)
				elseif terrainTris and terrainTris > 0 then
					partCount += 1
				end
			end
		end
	end

	local lightDataOffset = #materials
	for _, lightValues in ipairs(lights) do
		for i = 1, LIGHT_STRIDE do
			materials[#materials + 1] = lightValues[i]
		end
	end
	local lightCount = #lights
	local totalTriangles = builder.TriangleCount

	local vertexBuffer = buffer.create(math.max(builder.VertexCount, 1) * 32)
	if builder.VertexCount > 0 then
		buffer.copy(vertexBuffer, 0, builder.VertexBuffer, 0, builder.VertexCount * 32)
	end
	local indexBuffer = buffer.create(math.max(builder.IndexCount, 1) * 4)
	if builder.IndexCount > 0 then
		buffer.copy(indexBuffer, 0, builder.IndexBuffer, 0, builder.IndexCount * 4)
	end
	local triMaterialBuffer = buffer.create(math.max(totalTriangles, 1) * 4)
	if totalTriangles > 0 then
		buffer.copy(triMaterialBuffer, 0, builder.TriMaterialBuffer, 0, totalTriangles * 4)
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
			"Path tracer scene: %d parts, %d triangles, %d lights, %d skipped over limit",
			partCount,
			totalTriangles,
			lightCount,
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
		LightCount = lightCount,
		LightDataOffset = lightDataOffset,
		Textures = sceneTextures,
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
		"Path tracer - %d / %d samples - %d parts, %d lights, %d tris - %s - %.0fms",
		samples,
		MAX_SAMPLES,
		scenePartCount,
		sceneLightCount,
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
		if tracePipeline then
			pcall(function()
				compute:DestroyPipeline(tracePipeline)
			end)
			tracePipeline = nil
		end
		if denoisePipeline then
			pcall(function()
				compute:DestroyPipeline(denoisePipeline)
			end)
			denoisePipeline = nil
		end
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
		if dummyTextureId then
			pcall(function()
				compute:DestroyTexture(dummyTextureId)
			end)
			dummyTextureId = nil
		end
		table.clear(boundTextures)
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
	sceneLightCount = sceneData.LightCount or 0
	sceneLightDataOffset = sceneData.LightDataOffset or 0
	local sceneTexList = sceneData.Textures or {}
	for slot = 1, 8 do
		local texId = sceneTexList[slot] or dummyTextureId
		if texId and boundTextures[slot] ~= texId then
			local okTex = pcall(function()
				compute:BindTexture(7 + slot, texId)
			end)
			if okTex then
				boundTextures[slot] = texId
			end
		end
	end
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
	local dir = nil
	pcall(function()
		local lighting = game:GetService("Lighting")
		local sunDir = lighting:GetSunDirection()
		if typeof(sunDir) == "Vector3" and sunDir.Magnitude > 0.001 then
			dir = normalized(sunDir)
		end
	end)
	if dir then
		return dir
	end
	local clockTime = 14
	pcall(function()
		local value = game:GetService("Lighting").ClockTime
		if type(value) == "number" then
			clockTime = value % 24
		end
	end)
	local angle = math.rad((clockTime - 12) * 15)
	return normalized(Vector3.new(math.sin(angle), math.cos(angle), 0.35))
end

local function writePushConstants(camera)
	buffer.writeu32(pushConstants, 0, WIDTH)
	buffer.writeu32(pushConstants, 4, HEIGHT)
	buffer.writeu32(pushConstants, 8, dispatchCounter)
	local focusQ = math.clamp(math.floor(FOCUS_DISTANCE + 0.5), 1, 1024)
	buffer.writeu32(pushConstants, 12, bit32.bor(bit32.band(currentBounces, 0xff), bit32.lshift(focusQ, 8)))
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
	local flagsWord = SUN_SHADOW_MODE
		+ (DOF_ENABLED and 2 or 0)
		+ (ATMOSPHERE_ENABLED and 4 or 0)
		+ (BLOOM_ENABLED and 8 or 0)
		+ (SUBSURFACE_ENABLED and 16 or 0)
	local apertureQ = math.clamp(math.floor(APERTURE * 100 + 0.5), 0, 255)
	local fogQ = math.clamp(math.floor(FOG_DENSITY * (255 / 0.04) + 0.5), 0, 255)
	local packedFlags = bit32.bor(
		flagsWord,
		bit32.lshift(bit32.band(lastDispatchedSpp, 0xff), 8),
		bit32.lshift(apertureQ, 16),
		bit32.lshift(fogQ, 24)
	)
	buffer.writeu32(pushConstants, 116, packedFlags)
	buffer.writeu32(pushConstants, 120, sceneLightCount)
	buffer.writeu32(pushConstants, 124, sceneLightDataOffset)
	return compute:SetPushConstants(pushConstants)
end

local function resetRuntimeState()
	lastError = nil
	pending = false
	pendingDenoise = false
	paused = false
	samples = 0
	dispatchCounter = 0
	tileIndex = 0
	TILE_COLS = PRESET.TILE_COLS
	TILE_ROWS = PRESET.TILE_ROWS
	TILE_COUNT = TILE_COLS * TILE_ROWS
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
	sceneLightCount = 0
	sceneLightDataOffset = 0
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

	pcall(function()
		local px = buffer.create(4)
		buffer.writeu32(px, 0, 0xFFFFFFFF)
		local tid = compute:CreateTexture(1, 1, px)
		if type(tid) == "number" and tid > 0 then
			dummyTextureId = tid
		end
	end)

	local ptLayout = {
		[0] = "StorageBuffer",
		[1] = "StorageBuffer",
		[2] = "StorageBuffer",
		[3] = "StorageBuffer",
		[4] = "StorageBuffer",
		[5] = "StorageBuffer",
		[6] = "StorageBuffer",
		[7] = "StorageBuffer",
		[8] = "SampledTexture",
		[9] = "SampledTexture",
		[10] = "SampledTexture",
		[11] = "SampledTexture",
		[12] = "SampledTexture",
		[13] = "SampledTexture",
		[14] = "SampledTexture",
		[15] = "SampledTexture",
	}

	local compileOk, compiled, compileError = pcall(function()
		return compute:CreatePipeline(SHADER_SOURCE, ptLayout)
	end)
	if compileOk and compiled then
		tracePipeline = compiled
		local okD, dPipe = pcall(function()
			return compute:CreatePipeline(DENOISE_SHADER_SOURCE, 8)
		end)
		if okD and dPipe then
			denoisePipeline = dPipe
		end
		compute:UsePipeline(tracePipeline)
	else
		local okFallback, compiledFallback, errFallback = pcall(function()
			return compute:CompileShader(SHADER_SOURCE, ptLayout)
		end)
		if not okFallback or not compiledFallback then
			stopRendering(okFallback and errFallback or compiledFallback)
			return false, lastError
		end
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
					if frameEmaMs < 35 then
						frameThrottled = false
					end
				elseif frameEmaMs > 48 then
					frameThrottled = true
				end
			end
			if pendingDenoise then
				local done, pollError = compute:PollShader()
				if pollError then
					stopRendering(pollError)
					return
				end
				if not done then
					return
				end
				pendingDenoise = false
				if tracePipeline then
					compute:UsePipeline(tracePipeline)
				end
				if pushPreview() then
					refreshStatus()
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
					samples = samples + lastDispatchedSpp
					if ADAPTIVE then
						if dispatchEmaMs < 11 and currentSpp < 16 then
							currentSpp = math.min(currentSpp + 2, 16)
						elseif dispatchEmaMs > 18 and currentSpp > 1 then
							currentSpp = math.max(math.floor(currentSpp * 0.5), 1)
						end
					end
				end
				completionsSinceAdapt = completionsSinceAdapt + 1
				if ADAPTIVE and completionsSinceAdapt >= 12 then
					completionsSinceAdapt = 0
					if dispatchEmaMs > 18 and currentBounces > MIN_BOUNCES then
						currentBounces = currentBounces - 1
					elseif dispatchEmaMs < 8 and currentBounces < MAX_BOUNCES then
						currentBounces = currentBounces + 1
					end
				end
				if samples >= nextDisplayAt or samples >= MAX_SAMPLES then
					nextDisplayAt = samples + math.max(4, math.min(MAX_DISPLAY_INTERVAL, samples))
					if DENOISE_ENABLED and denoisePipeline and tracePipeline then
						local cam = readCamera()
						if cam and writePushConstants(cam) then
							compute:UsePipeline(denoisePipeline)
							local okD = compute:DispatchShader(math.ceil(WIDTH / 8), math.ceil(HEIGHT / 8))
							if okD then
								pendingDenoise = true
								return
							end
							compute:UsePipeline(tracePipeline)
						end
					end
					if pushPreview() then
						refreshStatus()
					end
				end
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
				currentSpp = CONFIGURED_SPP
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
			lastDispatchedSpp = math.max(1, math.min(currentSpp, MAX_SAMPLES - samples))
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

function PathTracer.GetSettings()
	return {
		ResolutionScale = RESOLUTION_SCALE,
		MaxSamples = MAX_SAMPLES,
		MaxBounces = MAX_BOUNCES,
		SamplesPerDispatch = CONFIGURED_SPP,
		Denoise = DENOISE_ENABLED,
		Adaptive = ADAPTIVE,
		Exposure = EXPOSURE,
		DepthOfField = DOF_ENABLED,
		Aperture = APERTURE,
		FocusDistance = FOCUS_DISTANCE,
		Atmosphere = ATMOSPHERE_ENABLED,
		FogDensity = FOG_DENSITY,
		Bloom = BLOOM_ENABLED,
		Subsurface = SUBSURFACE_ENABLED,
	}
end

function PathTracer.Configure(options)
	if type(options) ~= "table" then
		return
	end
	local needsRestart = false
	local needsReset = false

	if type(options.ResolutionScale) == "number" then
		local nextScale = math.clamp(options.ResolutionScale, 0.15, 1)
		if math.abs(nextScale - RESOLUTION_SCALE) > 0.001 then
			RESOLUTION_SCALE = nextScale
			needsRestart = true
		end
	end
	if type(options.MaxSamples) == "number" then
		MAX_SAMPLES = math.clamp(math.floor(options.MaxSamples + 0.5), 1, 2048)
	end
	if type(options.MaxBounces) == "number" then
		local nextBounces = math.clamp(math.floor(options.MaxBounces + 0.5), 1, 12)
		if nextBounces ~= MAX_BOUNCES then
			MAX_BOUNCES = nextBounces
			currentBounces = nextBounces
			needsReset = true
		end
	end
	if type(options.SamplesPerDispatch) == "number" then
		CONFIGURED_SPP = math.clamp(math.floor(options.SamplesPerDispatch + 0.5), 1, 32)
		currentSpp = CONFIGURED_SPP
	end
	if type(options.Denoise) == "boolean" then
		DENOISE_ENABLED = options.Denoise
	end
	if type(options.Adaptive) == "boolean" then
		ADAPTIVE = options.Adaptive
		if not ADAPTIVE then
			currentSpp = CONFIGURED_SPP
			currentBounces = MAX_BOUNCES
		end
	end
	if type(options.Exposure) == "number" then
		local nextExp = math.clamp(options.Exposure, 0.1, 5)
		if math.abs(nextExp - EXPOSURE) > 0.001 then
			EXPOSURE = nextExp
			needsReset = true
		end
	end
	if type(options.DepthOfField) == "boolean" then
		DOF_ENABLED = options.DepthOfField
		needsReset = true
	end
	if type(options.Aperture) == "number" then
		APERTURE = math.clamp(options.Aperture, 0, 2.55)
		needsReset = true
	end
	if type(options.FocusDistance) == "number" then
		FOCUS_DISTANCE = math.clamp(options.FocusDistance, 1, 1024)
		needsReset = true
	end
	if type(options.Atmosphere) == "boolean" then
		ATMOSPHERE_ENABLED = options.Atmosphere
		needsReset = true
	end
	if type(options.FogDensity) == "number" then
		FOG_DENSITY = math.clamp(options.FogDensity, 0, 0.04)
		needsReset = true
	end
	if type(options.Bloom) == "boolean" then
		BLOOM_ENABLED = options.Bloom
	end
	if type(options.Subsurface) == "boolean" then
		SUBSURFACE_ENABLED = options.Subsurface
		needsReset = true
	end

	if active then
		if needsRestart and host then
			local targetHost = host
			PathTracer.Stop()
			PathTracer.Start(targetHost)
		elseif needsReset then
			resetRequested = true
		end
	end
end

return PathTracer
