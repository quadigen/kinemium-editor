return [=[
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

layout(set = 0, binding = 4, std430) readonly buffer Emitters {
	vec4 emitterData[];
};

layout(set = 0, binding = 5, std430) readonly buffer Materials {
	float materialData[];
};

layout(set = 0, binding = 6, std430) readonly buffer BvhNodes {
	vec4 nodeData[];
};

layout(set = 0, binding = 7, std430) readonly buffer BvhTriangles {
	vec4 triangleData[];
};

layout(set = 0, binding = 8) uniform sampler2DArray colorMaps;
layout(set = 0, binding = 9) uniform sampler2DArray surfaceMaps;
layout(set = 0, binding = 10) uniform sampler2DArray detailMaps;

layout(set = 0, binding = 11, std430) readonly buffer Convergence {
	uint convergence[];
};

layout(set = 0, binding = 12, std430) readonly buffer Settings {
	float settings[];
};

layout(set = 0, binding = 13, std430) readonly buffer VertexColors {
	uint vertexColors[];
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
	uint lightCount;
	uint lightDataOffset;
} p;

const float EPSILON = 0.002;
const float FAR_DISTANCE = 1000000.0;
const float PI = 3.14159265359;
const float SUN_ANGULAR_RADIUS = 0.012;

uint gSampleIndex = 0u;
uint gPixelSeed = 0u;

uint hashWord(uint x) {
	x ^= x >> 16u;
	x *= 0x7feb352du;
	x ^= x >> 15u;
	x *= 0x846ca68bu;
	return x ^ (x >> 16u);
}

uint scrambleReversed(uint x, uint seed) {
	x += seed;
	x ^= x * 0x6c50b47cu;
	x ^= x * 0xb82f1e52u;
	x ^= x * 0xc7afe638u;
	x ^= x * 0x8d22f6e6u;
	return x;
}

uint shuffledIndex(uint seed) {
	return bitfieldReverse(scrambleReversed(bitfieldReverse(gSampleIndex), seed));
}

float sobolFirst(uint index, uint seed) {
	return float(bitfieldReverse(scrambleReversed(index, hashWord(seed ^ 0x51633e2du))) >> 8u) * (1.0 / 16777216.0);
}

float nextFloat(inout uint state) {
	uint seed = hashWord(gPixelSeed + state++ * 0x9e3779b9u);
	return sobolFirst(shuffledIndex(seed), seed);
}

vec2 next2D(inout uint state) {
	uint seed = hashWord(gPixelSeed + state++ * 0x9e3779b9u);
	uint index = shuffledIndex(seed);
	uint second = 0u;
	for (uint bits = index, v = 0x80000000u; bits != 0u; bits >>= 1u, v ^= v >> 1u) {
		if ((bits & 1u) != 0u) {
			second ^= v;
		}
	}
	uint y = bitfieldReverse(scrambleReversed(bitfieldReverse(second), hashWord(seed ^ 0x68bc21ebu)));
	return vec2(sobolFirst(index, seed), float(y >> 8u) * (1.0 / 16777216.0));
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

const uint MATERIAL_STRIDE = 48u;
const uint LAYER_COAT = 1u;
const uint LAYER_SHEEN = 2u;
const uint LAYER_ANISOTROPY = 4u;
const uint LAYER_IRIDESCENCE = 8u;
const uint LAYER_SUBSURFACE = 16u;
const uint LAYER_HAIR = 32u;
const uint PRIM_MATERIAL_MASK = 0xffffffu;
const uint PRIM_SPHERE = 1u << 24u;
const uint PRIM_NO_SHADOW = 1u << 25u;
const uint PRIM_TRANSLUCENT = 1u << 26u;
const uint PRIM_CULL = 1u << 27u;
const uint PRIM_DECAL = 1u << 28u;
const uint MAPPING_UV = 1u;
const uint MAPPING_ALPHA = 2u;
const uint MAPPING_VERTEX_COLOR = 4u;
const uint STACK_SIZE = 48u;

vec3 vertexNormal(uint index) {
	uint base = index * 8u;
	return vec3(vertexData[base + 3u], vertexData[base + 4u], vertexData[base + 5u]);
}

vec3 vertexWeights(vec2 bary) {
	return vec3(1.0 - bary.x - bary.y, bary);
}

uvec3 primitiveVertices(uint primitive) {
	uint base = floatBitsToUint(triangleData[primitive * 3u + 1u].w) * 3u;
	return uvec3(indexData[base], indexData[base + 1u], indexData[base + 2u]);
}

vec2 vertexUV(uint index) {
	return vec2(vertexData[index * 8u + 6u], vertexData[index * 8u + 7u]);
}

vec2 hitUV(uint primitive, vec2 bary) {
	uvec3 v = primitiveVertices(primitive);
	vec3 w = vertexWeights(bary);
	return vertexUV(v.x) * w.x + vertexUV(v.y) * w.y + vertexUV(v.z) * w.z;
}

vec4 hitVertexColor(uint primitive, vec2 bary) {
	uvec3 v = primitiveVertices(primitive);
	vec3 w = vertexWeights(bary);
	return unpackUnorm4x8(vertexColors[v.x]) * w.x + unpackUnorm4x8(vertexColors[v.y]) * w.y + unpackUnorm4x8(vertexColors[v.z]) * w.z;
}

float surfaceAlpha(uint materialBase, uint primitive, vec2 bary) {
	float alpha = clamp(materialData[materialBase + 9u], 0.0, 1.0);
	uint mapping = uint(materialData[materialBase + 39u] + 0.5);
	float cutoff = materialData[materialBase + 15u];
	if ((mapping & MAPPING_ALPHA) != 0u) {
		alpha *= textureLod(colorMaps, vec3(hitUV(primitive, bary), materialData[materialBase + 13u]), 0.0).a;
	}
	if (cutoff > 0.0) {
		if ((mapping & MAPPING_VERTEX_COLOR) != 0u) {
			alpha *= hitVertexColor(primitive, bary).a;
		}
		return alpha < cutoff ? 0.0 : 1.0;
	}
	return alpha;
}

float intersectPrimitive(vec3 origin, vec3 direction, vec4 v0, uint base, float minDistance, float maxDistance, float facing, out vec2 bary) {
	vec3 edge1 = triangleData[base + 1u].xyz;
	bary = vec2(0.0);
	vec3 tvec = origin - v0.xyz;
	if ((floatBitsToUint(v0.w) & PRIM_SPHERE) != 0u) {
		float b = dot(tvec, direction);
		vec3 closest = tvec - b * direction;
		float discriminant = edge1.x * edge1.x - dot(closest, closest);
		if (discriminant < 0.0) {
			return -1.0;
		}
		float root = sqrt(discriminant);
		float t = -b - root;
		if (t <= minDistance) {
			t = -b + root;
		}
		return (t > minDistance && t < maxDistance) ? t : -1.0;
	}
	vec3 edge2 = triangleData[base + 2u].xyz;
	vec3 pvec = cross(direction, edge2);
	float determinant = dot(edge1, pvec);
	if (abs(determinant) < 1e-9 || ((floatBitsToUint(v0.w) & PRIM_CULL) != 0u && determinant * facing < 0.0)) {
		return -1.0;
	}
	float invDet = 1.0 / determinant;
	vec3 qvec = cross(tvec, edge1);
	float u = dot(tvec, pvec) * invDet;
	float v = dot(direction, qvec) * invDet;
	float t = dot(edge2, qvec) * invDet;
	if (u < 0.0 || v < 0.0 || u + v > 1.0 || t <= minDistance || t >= maxDistance) {
		return -1.0;
	}
	bary = vec2(u, v);
	return t;
}

float intersectNode(uint node, vec3 origin, vec3 inverseDirection, float maxDistance) {
	vec3 a = (nodeData[node * 2u].xyz - origin) * inverseDirection;
	vec3 b = (nodeData[node * 2u + 1u].xyz - origin) * inverseDirection;
	vec3 lo = min(a, b);
	vec3 hi = max(a, b);
	float tNear = max(max(lo.x, lo.y), max(lo.z, 0.0));
	float tFar = min(min(hi.x, hi.y), min(hi.z, maxDistance));
	return tNear <= tFar ? tNear : FAR_DISTANCE * 2.0;
}

bool traceScene(vec3 origin, vec3 direction, float minDistance, float maxDistance, out float hitT, out uint hitPrimitive, out vec2 hitBary) {
	hitT = maxDistance;
	hitPrimitive = 0u;
	hitBary = vec2(0.0);
	if (p.triangleCount == 0u) {
		return false;
	}
	bool found = false;
	vec3 inverseDirection = safeInverse(direction);
	uint stack[STACK_SIZE];
	float stackT[STACK_SIZE];
	uint sp = 0u;
	uint node = 0u;
	if (intersectNode(0u, origin, inverseDirection, hitT) > FAR_DISTANCE) {
		return false;
	}
	while (true) {
		uint first = floatBitsToUint(nodeData[node * 2u].w);
		uint count = floatBitsToUint(nodeData[node * 2u + 1u].w);
		if (count == 0u) {
			float tLeft = intersectNode(first, origin, inverseDirection, hitT);
			float tRight = intersectNode(first + 1u, origin, inverseDirection, hitT);
			bool leftFirst = tLeft <= tRight;
			float tFar = leftFirst ? tRight : tLeft;
			if (min(tLeft, tRight) < FAR_DISTANCE) {
				node = leftFirst ? first : first + 1u;
				if (tFar < FAR_DISTANCE && sp < STACK_SIZE) {
					stack[sp] = leftFirst ? first + 1u : first;
					stackT[sp] = tFar;
					sp++;
				}
				continue;
			}
		} else {
			for (uint k = first; k < first + count; k++) {
				vec2 bary;
				float t = intersectPrimitive(origin, direction, triangleData[k * 3u], k * 3u, minDistance, hitT, 1.0, bary);
				if (t > 0.0) {
					found = true;
					hitT = t;
					hitPrimitive = k;
					hitBary = bary;
				}
			}
		}
		do {
			if (sp == 0u) {
				return found;
			}
			sp--;
		} while (stackT[sp] >= hitT);
		node = stack[sp];
	}
	return found;
}

vec3 traceShadow(vec3 origin, vec3 direction, float maxDistance) {
	vec3 transmittance = vec3(1.0);
	if (p.triangleCount == 0u) {
		return transmittance;
	}
	vec3 inverseDirection = safeInverse(direction);
	uint stack[STACK_SIZE];
	uint sp = 0u;
	uint node = 0u;
	if (intersectNode(0u, origin, inverseDirection, maxDistance) > FAR_DISTANCE) {
		return transmittance;
	}
	while (true) {
		uint first = floatBitsToUint(nodeData[node * 2u].w);
		uint count = floatBitsToUint(nodeData[node * 2u + 1u].w);
		if (count == 0u) {
			float tLeft = intersectNode(first, origin, inverseDirection, maxDistance);
			float tRight = intersectNode(first + 1u, origin, inverseDirection, maxDistance);
			bool leftFirst = tLeft <= tRight;
			if (min(tLeft, tRight) < FAR_DISTANCE) {
				node = leftFirst ? first : first + 1u;
				if (max(tLeft, tRight) < FAR_DISTANCE && sp < STACK_SIZE) {
					stack[sp++] = leftFirst ? first + 1u : first;
				}
				continue;
			}
		} else {
			for (uint k = first; k < first + count; k++) {
				vec4 v0 = triangleData[k * 3u];
				uint bits = floatBitsToUint(v0.w);
				if ((bits & PRIM_NO_SHADOW) != 0u) {
					continue;
				}
				vec2 bary;
				if (intersectPrimitive(origin, direction, v0, k * 3u, EPSILON, maxDistance, -1.0, bary) <= 0.0) {
					continue;
				}
				if ((bits & PRIM_TRANSLUCENT) == 0u) {
					return vec3(0.0);
				}
				uint matBase = (bits & PRIM_MATERIAL_MASK) * MATERIAL_STRIDE;
				float opacity = surfaceAlpha(matBase, k, bary);
				if (opacity <= 0.0) {
					continue;
				}
				float transmission = clamp(materialData[matBase + 10u], 0.0, 1.0);
				vec3 albedo = vec3(materialData[matBase], materialData[matBase + 1u], materialData[matBase + 2u]);
				vec3 tint = mix(vec3(1.0), albedo * 0.88, transmission);
				transmittance *= tint * max(1.0 - opacity, transmission * 0.72);
				if (maxComponent(transmittance) < 0.01) {
					return vec3(0.0);
				}
			}
		}
		if (sp == 0u) {
			return transmittance;
		}
		node = stack[--sp];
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
	vec2 u = next2D(state);
	float z = sqrt(u.x);
	float phi = 2.0 * PI * u.y;
	float radius = sqrt(max(0.0, 1.0 - z * z));
	return normalize(tangent * (radius * cos(phi)) + bitangent * (radius * sin(phi)) + normal * z);
}

vec3 sampleConeDirection(vec3 axis, float sinThetaMax, inout uint state) {
	vec3 tangent;
	vec3 bitangent;
	buildOrthonormalBasis(axis, tangent, bitangent);
	vec2 u = next2D(state);
	float cosThetaMax = sqrt(max(0.0, 1.0 - sinThetaMax * sinThetaMax));
	float cosTheta = mix(1.0, cosThetaMax, u.x);
	float sinTheta = sqrt(max(0.0, 1.0 - cosTheta * cosTheta));
	float phi = 2.0 * PI * u.y;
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

vec4 sampleMaps(sampler2DArray maps, float layer, vec2 uvX, vec2 uvY, vec2 uvZ, vec3 weights) {
	vec4 result = vec4(0.0);
	if (weights.x > 0.001) result += textureLod(maps, vec3(uvX, layer), 0.0) * weights.x;
	if (weights.y > 0.001) result += textureLod(maps, vec3(uvY, layer), 0.0) * weights.y;
	if (weights.z > 0.001) result += textureLod(maps, vec3(uvZ, layer), 0.0) * weights.z;
	return result;
}

vec3 mapNormal(vec2 uv, float layer, float strength) {
	vec2 xy = (textureLod(surfaceMaps, vec3(uv, layer), 0.0).xy * 2.0 - 1.0);
	return vec3(xy * strength, sqrt(max(1.0 - dot(xy, xy), 0.0)));
}

float mapHeight(vec2 uv, float layer) {
	return textureLod(detailMaps, vec3(uv, layer), 0.0).a;
}

vec2 mapSlope(vec2 uv, float layer, float scale) {
	float texel = 1.0 / float(textureSize(detailMaps, 0).x);
	float center = mapHeight(uv, layer);
	return vec2(mapHeight(uv + vec2(texel, 0.0), layer) - center, mapHeight(uv + vec2(0.0, texel), layer) - center) * (scale / texel);
}

vec2 parallaxUV(vec2 uv, vec3 view, float layer, float depth, float steps) {
	vec2 stepUV = view.xy / max(abs(view.z), 0.08) * (depth / steps);
	float travelled = 0.0;
	float surfaceDepth = 1.0 - mapHeight(uv, layer);
	for (int i = 0; i < 64; i++) {
		if (float(i) >= steps || travelled >= surfaceDepth) {
			break;
		}
		uv -= stepUV;
		travelled += 1.0 / steps;
		surfaceDepth = 1.0 - mapHeight(uv, layer);
	}
	vec2 previous = uv + stepUV;
	float after = surfaceDepth - travelled;
	float before = 1.0 - mapHeight(previous, layer) - travelled + 1.0 / steps;
	float denominator = after - before;
	return mix(uv, previous, abs(denominator) > 1e-6 ? clamp(after / denominator, 0.0, 1.0) : 0.0);
}

vec3 triplanarWeights(vec3 normal) {
	vec3 weights = normal * normal;
	weights *= weights;
	return weights / (weights.x + weights.y + weights.z);
}

void triplanarUV(uint materialBase, vec3 point, vec3 direction, vec3 weights, uint mapBits, out vec2 uvX, out vec2 uvY, out vec2 uvZ) {
	float layer = materialData[materialBase + 44u];
	float uvScale = materialData[materialBase + 12u];
	vec3 mapPoint = point * uvScale;
	uvX = mapPoint.zy;
	uvY = mapPoint.xz;
	uvZ = mapPoint.xy;
	float parallaxDepth = materialData[materialBase + 20u] * uvScale;
	if ((mapBits & 16u) != 0u && parallaxDepth > 0.00001) {
		float steps = materialData[materialBase + 21u];
		if (weights.x > 0.001) uvX = parallaxUV(uvX, -direction.zyx, layer, parallaxDepth, steps);
		if (weights.y > 0.001) uvY = parallaxUV(uvY, -direction.xzy, layer, parallaxDepth, steps);
		if (weights.z > 0.001) uvZ = parallaxUV(uvZ, -direction.xyz, layer, parallaxDepth, steps);
	}
}

vec3 texturedColor(uint materialBase, vec3 color, vec4 texel) {
	uint mode = uint(materialData[materialBase + 38u] + 0.5);
	vec3 picture = texel.rgb * texel.rgb;
	if (mode == 0u) {
		return color * picture;
	}
	vec3 tint = vec3(materialData[materialBase + 40u], materialData[materialBase + 41u], materialData[materialBase + 42u]);
	if (mode == 1u) {
		return mix(color, picture * tint, texel.a);
	}
	return picture * (mode == 2u ? mix(vec3(1.0), tint, texel.a) : tint);
}

vec3 uvMappedNormal(uint primitive, vec3 normal, vec3 bend) {
	uvec3 v = primitiveVertices(primitive);
	vec3 e1 = triangleData[primitive * 3u + 1u].xyz;
	vec3 e2 = triangleData[primitive * 3u + 2u].xyz;
	vec2 origin = vertexUV(v.x);
	vec2 d1 = vertexUV(v.y) - origin;
	vec2 d2 = vertexUV(v.z) - origin;
	float area = d1.x * d2.y - d1.y * d2.x;
	if (abs(area) < 1e-14) {
		return normal;
	}
	vec3 tangent = (e1 * d2.y - e2 * d1.y) * sign(area);
	vec3 up = (e1 * d2.x - e2 * d1.x) * sign(area);
	tangent -= normal * dot(normal, tangent);
	if (dot(tangent, tangent) < 1e-20) {
		return normal;
	}
	tangent = normalize(tangent);
	vec3 bitangent = cross(normal, tangent);
	bitangent *= dot(bitangent, up) < 0.0 ? -1.0 : 1.0;
	return normalize(tangent * bend.x + bitangent * bend.y + normal * bend.z);
}

void applyProceduralMaterial(uint patternId, vec3 hitPoint, vec3 geoNormal, inout vec3 normal, inout vec3 albedo, inout float roughness, inout float metallic, inout vec3 emission) {
	if (patternId == 0u) {
		return;
	}
	vec3 absN = abs(geoNormal);
	vec2 uv = absN.y > 0.6 ? hitPoint.xz : (absN.x > 0.6 ? hitPoint.zy : hitPoint.xy);

	if (patternId == 1u) {
		float grain = sin(uv.x * 18.0 + fbm3D(hitPoint * 2.5) * 6.0) * 0.5 + 0.5;
		float plank = step(0.04, fract(uv.y * 1.25));
		float shade = mix(0.78, 1.08, grain) * mix(0.62, 1.0, plank);
		albedo *= shade;
		roughness = clamp(roughness + (0.5 - grain) * 0.12 + (1.0 - plank) * 0.18, 0.05, 1.0);
	} else if (patternId == 2u) {
		vec2 scaled = uv * vec2(0.8, 1.6);
		float row = floor(scaled.y);
		scaled.x += mod(row, 2.0) * 0.5;
		vec2 cell = fract(scaled);
		float mortar = step(0.06, cell.x) * step(0.08, cell.y);
		float tileVar = mix(0.84, 1.08, hash31(vec3(floor(scaled), row)));
		albedo = mix(albedo * 0.48, albedo * tileVar, mortar);
		roughness = mix(0.95, roughness, mortar);
	} else if (patternId == 3u) {
		float n = fbm3D(hitPoint * 1.8);
		float vein = pow(1.0 - abs(sin(hitPoint.x * 2.0 + n * 5.0)), 3.0);
		albedo *= mix(0.82, 1.12, n) * mix(1.0, 0.72, vein * 0.45);
		roughness = clamp(roughness + (n - 0.5) * 0.14, 0.05, 1.0);
	} else if (patternId == 4u) {
		vec2 cell = fract(uv * 5.0) - 0.5;
		float d1 = smoothstep(0.18, 0.08, abs(cell.x + cell.y)) * step(abs(cell.x - cell.y), 0.32);
		float d2 = smoothstep(0.18, 0.08, abs(cell.x - cell.y)) * step(abs(cell.x + cell.y), 0.32);
		float tread = max(d1, d2);
		albedo *= mix(0.92, 1.12, tread);
		roughness = mix(roughness, max(roughness * 0.55, 0.12), tread);
	} else if (patternId == 5u) {
		float rust = smoothstep(0.42, 0.68, fbm3D(hitPoint * 2.2));
		albedo = mix(albedo, vec3(0.28, 0.11, 0.05), rust * 0.75);
		metallic = mix(metallic, 0.12, rust);
		roughness = mix(roughness, 0.92, rust);
	} else if (patternId == 6u) {
		float weave = sin(uv.x * 45.0) * sin(uv.y * 45.0) * 0.5 + 0.5;
		albedo *= mix(0.90, 1.06, weave);
		roughness = clamp(roughness + (0.5 - weave) * 0.08, 0.2, 1.0);
	} else if (patternId == 7u) {
		float n = fbm3D(hitPoint * 4.5);
		albedo *= mix(0.84, 1.12, n);
		roughness = clamp(roughness + (n - 0.5) * 0.08, 0.3, 1.0);
	} else if (patternId == 8u) {
		float n = fbm3D(hitPoint * 2.4);
		float crack = 1.0 - smoothstep(0.0, 0.12, abs(n - 0.5));
		albedo = mix(albedo * 0.25, albedo, crack);
		emission += albedo * crack * 4.5;
		roughness = mix(0.92, 0.35, crack);
	}
}

vec3 fresnelSchlick(float cosine, vec3 f0) {
	float m = clamp(1.0 - cosine, 0.0, 1.0);
	float m2 = m * m;
	return f0 + (1.0 - f0) * (m2 * m2 * m);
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
	float ratio = pdfB / max(pdfA, 1e-20);
	return 1.0 / (1.0 + ratio * ratio);
}

float luminance(vec3 c) {
	return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

struct Surface {
	vec3 diffuse;
	vec3 f0;
	float specularScale;
	vec3 energy;
	vec2 alpha;
	vec3 tangent;
	vec3 bitangent;
	vec3 sheen;
	float sheenAlpha;
	float baseScale;
	float coat;
	float coatAlpha;
	vec3 coatNormal;
	float specularProbability;
	float coatProbability;
};

float distributionGGX(vec3 h, vec2 alpha) {
	vec3 s = vec3(h.xy / alpha, h.z);
	float k = dot(s, s);
	return 1.0 / max(PI * alpha.x * alpha.y * k * k, 1e-12);
}

float smithG1(vec3 w, vec2 alpha) {
	vec2 s = w.xy * alpha;
	return 2.0 / (1.0 + sqrt(1.0 + dot(s, s) / max(w.z * w.z, 1e-8)));
}

float specularAlbedo(float nDotV, float roughness) {
	vec4 r = vec4(1.0, roughness, roughness * roughness, roughness * roughness * roughness);
	vec4 row = vec4(
		dot(r, vec4(0.9940, -0.7085, 1.5320, -1.2326)),
		dot(r, vec4(0.3867, 0.7984, -6.7107, 5.1398)),
		dot(r, vec4(-1.1624, 4.4660, -0.4675, -2.7718)),
		dot(r, vec4(0.7422, -3.9742, 4.0382, -0.7905))
	);
	return clamp(row.x + nDotV * (row.y + nDotV * (row.z + nDotV * row.w)), 0.25, 1.0);
}

float sheenAlbedo(float nDotV, float roughness) {
	float x = sqrt(nDotV);
	vec4 r = roughness * vec4(1.0, roughness, roughness * roughness, roughness * roughness * roughness);
	vec4 row = vec4(-1.605, 31.359, -113.216, 80.063) + vec4(
		dot(r, vec4(18.456, -51.194, 52.906, -18.915)),
		dot(r, vec4(-238.542, 554.789, -524.263, 175.103)),
		dot(r, vec4(829.749, -1993.950, 1975.490, -697.133)),
		dot(r, vec4(-646.065, 1635.324, -1686.354, 616.214))
	);
	return exp(clamp(row.x + x * (row.y + x * (row.z + x * row.w)), -6.0, 1.0));
}

vec3 filmSensitivity(float opd, vec3 shift) {
	float phase = 2.0 * PI * opd * 1.0e-9;
	const vec3 val = vec3(5.4856e-13, 4.4201e-13, 5.2481e-13);
	const vec3 pos = vec3(1.6810e+06, 1.7953e+06, 2.2084e+06);
	const vec3 var = vec3(4.3278e+09, 9.3046e+09, 6.6121e+09);
	vec3 xyz = val * sqrt(2.0 * PI * var) * cos(pos * phase + shift) * exp(-phase * phase * var);
	xyz.x += 9.7470e-14 * sqrt(2.0 * PI * 4.5282e+09) * cos(2.2399e+06 * phase + shift.x) * exp(-4.5282e+09 * phase * phase);
	xyz /= 1.0685e-7;
	return mat3(3.2404542, -0.9692660, 0.0556434, -1.5371385, 1.8760108, -0.2040259, -0.4985314, 0.0415560, 1.0572252) * xyz;
}

vec3 thinFilmF0(float nDotV, float thickness, vec3 baseF0) {
	const float airIor = 1.0;
	float filmIor = mix(airIor, 1.3, smoothstep(0.0, 0.03, thickness));
	float sin2 = (airIor / filmIor) * (airIor / filmIor) * (1.0 - nDotV * nDotV);
	float cosFilm = sqrt(max(1.0 - sin2, 0.0));
	float r0 = (filmIor - airIor) / (filmIor + airIor);
	float r12 = fresnelSchlick(nDotV, vec3(r0 * r0)).x;
	float t121 = 1.0 - r12;
	vec3 root = sqrt(clamp(baseF0, 0.0, 0.9999));
	vec3 baseIor = (1.0 + root) / (1.0 - root);
	vec3 r1 = (baseIor - filmIor) / (baseIor + filmIor);
	vec3 r23 = fresnelSchlick(cosFilm, r1 * r1);
	vec3 shift = vec3(PI) + PI * (vec3(1.0) - step(vec3(filmIor), baseIor));
	float opd = 2.0 * filmIor * thickness * cosFilm;
	vec3 r123 = clamp(r12 * r23, 1e-5, 0.9999);
	vec3 rs = t121 * t121 * r23 / (1.0 - r123);
	vec3 result = r12 + rs;
	vec3 cm = rs - t121;
	vec3 r123Root = sqrt(r123);
	for (int m = 1; m <= 2; m++) {
		cm *= r123Root;
		result += cm * 2.0 * filmSensitivity(float(m) * opd, float(m) * shift);
	}
	result = clamp(result, 0.0, 1.0);
	float edge = pow(clamp(1.0 - nDotV, 0.0, 0.95), 5.0);
	return clamp((result - edge) / (1.0 - edge), 0.0, 1.0);
}

vec3 toLocal(Surface s, vec3 n, vec3 w) {
	return vec3(dot(w, s.tangent), dot(w, s.bitangent), dot(w, n));
}

vec3 evaluateSurface(Surface s, vec3 n, vec3 v, vec3 l, out float pdf) {
	pdf = 0.0;
	vec3 h = normalize(v + l);
	float vDotH = max(dot(v, h), 0.0);
	vec3 result = vec3(0.0);
	float coatTransmission = 1.0;
	if (s.coat > 0.0) {
		float coatNDotL = dot(s.coatNormal, l);
		float coatFresnel = fresnelSchlick(vDotH, vec3(0.04)).x * s.coat;
		coatTransmission = 1.0 - coatFresnel;
		if (coatNDotL > 0.0) {
			float coatNDotV = max(dot(s.coatNormal, v), 1e-4);
			float hz = clamp(dot(s.coatNormal, h), 0.0, 1.0);
			vec2 a = vec2(s.coatAlpha);
			float d = distributionGGX(vec3(length(cross(s.coatNormal, h)), 0.0, hz), a);
			float core = d * smithG1(vec3(sqrt(max(1.0 - coatNDotV * coatNDotV, 0.0)), 0.0, coatNDotV), a) / (4.0 * coatNDotV);
			result += vec3(coatFresnel * core * smithG1(vec3(sqrt(max(1.0 - coatNDotL * coatNDotL, 0.0)), 0.0, coatNDotL), a));
			pdf += s.coatProbability * core;
		}
	}
	float nDotL = dot(n, l);
	if (nDotL <= 0.0) {
		return result;
	}
	vec3 localV = toLocal(s, n, v);
	localV.z = max(localV.z, 1e-4);
	vec3 localL = toLocal(s, n, l);
	vec3 localH = toLocal(s, n, h);
	localH.z = clamp(localH.z, 0.0, 1.0);
	float core = distributionGGX(localH, s.alpha) * smithG1(localV, s.alpha) / (4.0 * localV.z);
	vec3 fresnel = fresnelSchlick(vDotH, s.f0) * s.specularScale;
	vec3 base = (1.0 - fresnel) * s.diffuse * (nDotL / PI) + fresnel * s.energy * (core * smithG1(localL, s.alpha));
	base *= s.baseScale;
	if (s.sheenAlpha > 0.0) {
		float inverseAlpha = 1.0 / s.sheenAlpha;
		float d = (2.0 + inverseAlpha) * pow(max(1.0 - localH.z * localH.z, 0.0078125), inverseAlpha * 0.5) / (2.0 * PI);
		base += s.sheen * (d * nDotL / (4.0 * (nDotL + localV.z - nDotL * localV.z)));
	}
	pdf += s.specularProbability * core + (1.0 - s.specularProbability - s.coatProbability) * nDotL / PI;
	return result + base * coatTransmission;
}

float fresnelDielectric(float cosine, float eta) {
	float sin2 = eta * eta * (1.0 - cosine * cosine);
	if (sin2 >= 1.0) {
		return 1.0;
	}
	float inner = sqrt(1.0 - sin2);
	float parallel = (cosine - eta * inner) / (cosine + eta * inner);
	float perpendicular = (eta * cosine - inner) / (eta * cosine + inner);
	return 0.5 * (parallel * parallel + perpendicular * perpendicular);
}

bool sampleEmitter(vec3 point, inout uint state, out vec3 direction, out float lightDistance, out vec3 emission, out float pdf) {
	uint count = uint(emitterData[0].x);
	float totalPower = emitterData[0].y;
	float pick = nextFloat(state);
	vec2 u = next2D(state);
	float r1 = u.x;
	float r2 = u.y;
	uint lo = 0u;
	uint hi = count - 1u;
	while (lo < hi) {
		uint mid = (lo + hi) >> 1u;
		if (emitterData[1u + mid * 4u].w > pick) {
			hi = mid;
		} else {
			lo = mid + 1u;
		}
	}
	uint base = 1u + lo * 4u;
	vec4 v0 = emitterData[base];
	vec4 e1 = emitterData[base + 1u];
	vec4 e2 = emitterData[base + 2u];
	emission = emitterData[base + 3u].rgb;
	vec3 position;
	vec3 normal;
	bool isSphere = e1.w > 0.5;
	if (isSphere) {
		float z = 1.0 - 2.0 * r1;
		float ring = sqrt(max(1.0 - z * z, 0.0));
		normal = vec3(ring * cos(2.0 * PI * r2), z, ring * sin(2.0 * PI * r2));
		position = v0.xyz + normal * e1.x;
	} else {
		float s = sqrt(r1);
		position = v0.xyz + e1.xyz * (s * (1.0 - r2)) + e2.xyz * (s * r2);
		normal = normalize(cross(e1.xyz, e2.xyz));
	}
	vec3 toLight = position - point;
	float distanceSquared = dot(toLight, toLight);
	lightDistance = sqrt(distanceSquared);
	if (lightDistance < EPSILON * 4.0) {
		return false;
	}
	direction = toLight / lightDistance;
	float cosine = -dot(normal, direction);
	cosine = isSphere ? cosine : abs(cosine);
	if (cosine < 1e-4) {
		return false;
	}
	pdf = luminance(emission) / totalPower * distanceSquared / cosine;
	emission *= e2.w;
	return true;
}

vec3 sampleGGXVNDF(vec3 normal, vec3 tangent, vec3 bitangent, vec3 viewDirection, vec2 alpha, inout uint state) {
	vec3 Ve = vec3(dot(viewDirection, tangent), dot(viewDirection, bitangent), dot(viewDirection, normal));
	vec3 Vh = normalize(vec3(alpha * Ve.xy, max(Ve.z, 0.001)));

	float lensq = Vh.x * Vh.x + Vh.y * Vh.y;
	vec3 T1 = lensq > 0.0 ? vec3(-Vh.y, Vh.x, 0.0) / sqrt(lensq) : vec3(1.0, 0.0, 0.0);
	vec3 T2 = cross(Vh, T1);

	vec2 u = next2D(state);
	float r = sqrt(u.x);
	float phi = 2.0 * PI * u.y;
	float t1 = r * cos(phi);
	float t2 = r * sin(phi);
	float s = 0.5 * (1.0 + Vh.z);
	t2 = (1.0 - s) * sqrt(max(0.0, 1.0 - t1 * t1)) + s * t2;

	vec3 Nh = t1 * T1 + t2 * T2 + sqrt(max(0.0, 1.0 - t1 * t1 - t2 * t2)) * Vh;
	vec3 Ne = normalize(vec3(alpha * Nh.xy, max(1e-6, Nh.z)));
	return normalize(tangent * Ne.x + bitangent * Ne.y + normal * Ne.z);
}

void primitiveNormals(uint primitive, vec3 point, vec2 bary, out vec3 geoNormal, out vec3 normal) {
	vec4 v0 = triangleData[primitive * 3u];
	vec4 e1 = triangleData[primitive * 3u + 1u];
	if ((floatBitsToUint(v0.w) & PRIM_SPHERE) != 0u) {
		geoNormal = (point - v0.xyz) / e1.x;
		normal = geoNormal;
		return;
	}
	geoNormal = normalize(cross(e1.xyz, triangleData[primitive * 3u + 2u].xyz));
	uvec3 v = primitiveVertices(primitive);
	vec3 w = vertexWeights(bary);
	normal = vertexNormal(v.x) * w.x + vertexNormal(v.y) * w.y + vertexNormal(v.z) * w.z;
	normal = dot(normal, normal) > 1e-12 ? normalize(normal) : geoNormal;
}

const int SUBSURFACE_STEPS = 64;
const float SUBSURFACE_RADIUS = 0.5;

vec3 subsurfaceWalk(vec3 color, vec3 radius, inout vec3 point, inout vec3 geoNormal, inout vec3 normal, inout uint state) {
	color = clamp(color, 0.0, 0.999);
	vec3 scattering = 1.0 - exp(color * (-5.09406 + color * (2.61188 - color * 4.31805)));
	vec3 fit = color - 0.8;
	vec3 sigma = 1.0 / (max(radius * SUBSURFACE_RADIUS, vec3(0.005)) * (1.9 - color + 3.5 * fit * fit));
	vec3 weight = vec3(1.0);
	vec3 position = point - geoNormal * EPSILON * 2.0;
	vec3 direction = cosineDirection(-geoNormal, state);
	for (int i = 0; i < SUBSURFACE_STEPS; i++) {
		vec3 channel = weight / max(weight.r + weight.g + weight.b, 1e-8);
		vec2 u = next2D(state);
		float picked = u.x < channel.r ? sigma.r : (u.x < channel.r + channel.g ? sigma.g : sigma.b);
		float travel = -log(max(1.0 - u.y, 1e-7)) / picked;
		float t;
		uint primitive;
		vec2 bary;
		if (traceScene(position, direction, EPSILON, travel, t, primitive, bary)) {
			vec3 through = exp(-sigma * t);
			weight *= through / max(dot(channel, through), 1e-8);
			point = position + direction * t;
			primitiveNormals(primitive, point, bary, geoNormal, normal);
			if (dot(geoNormal, direction) < 0.0) {
				geoNormal = -geoNormal;
			}
			if (dot(normal, geoNormal) < 0.0) {
				normal = -normal;
			}
			return weight;
		}
		vec3 through = exp(-sigma * travel) * sigma;
		weight *= scattering * through / max(dot(channel, through), 1e-8);
		float survival = clamp(maxComponent(weight), 0.0, 1.0);
		u = next2D(state);
		if (i > 3) {
			if (nextFloat(state) >= survival) {
				return vec3(0.0);
			}
			weight /= survival;
		}
		position += direction * travel;
		float z = 1.0 - 2.0 * u.x;
		float ring = sqrt(max(1.0 - z * z, 0.0));
		direction = vec3(ring * cos(2.0 * PI * u.y), z, ring * sin(2.0 * PI * u.y));
	}
	return weight;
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

uint packOctNormal(vec3 n) {
	n /= abs(n.x) + abs(n.y) + abs(n.z);
	vec2 wrapped = (1.0 - abs(n.yx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
	return packSnorm2x16(n.z >= 0.0 ? n.xy : wrapped);
}

vec3 pixelAlbedo(vec3 origin, vec3 direction, out float depth) {
	vec3 result = vec3(0.0);
	float remaining = 1.0;
	float minDistance = EPSILON;
	depth = -1.0;
	for (int layer = 0; layer < 16 && remaining > 0.01; layer++) {
		float t;
		uint primitive;
		vec2 bary;
		if (!traceScene(origin, direction, minDistance, p.farPlane, t, primitive, bary)) {
			break;
		}
		minDistance = t * 1.000001;
		uint base = (floatBitsToUint(triangleData[primitive * 3u].w) & PRIM_MATERIAL_MASK) * MATERIAL_STRIDE;
		vec3 point = origin + direction * t;
		vec3 geoNormal;
		vec3 normal;
		primitiveNormals(primitive, point, bary, geoNormal, normal);
		uint mapBits = uint(materialData[base + 14u] + 0.5);
		uint mapping = uint(materialData[base + 39u] + 0.5);
		float metallic = clamp(materialData[base + 3u], 0.0, 1.0);
		float roughness = materialData[base + 7u];
		vec3 emission = vec3(materialData[base + 4u], materialData[base + 5u], materialData[base + 6u]);
		vec3 own = vec3(materialData[base], materialData[base + 1u], materialData[base + 2u]);
		vec3 albedo = own;
		float alpha = surfaceAlpha(base, primitive, bary);
		float span = 2.0 * p.tanHalfFov / float(p.height) * t / sqrt(clamp(abs(dot(geoNormal, direction)), 0.1, 1.0));
		if ((mapping & MAPPING_UV) != 0u) {
			vec2 uv = hitUV(primitive, bary);
			if ((mapBits & 1u) != 0u) {
				uvec3 v = primitiveVertices(primitive);
				vec2 d1 = vertexUV(v.y) - vertexUV(v.x);
				vec2 d2 = vertexUV(v.z) - vertexUV(v.x);
				float surfaceArea = length(cross(triangleData[primitive * 3u + 1u].xyz, triangleData[primitive * 3u + 2u].xyz));
				span *= sqrt(abs(d1.x * d2.y - d1.y * d2.x) / max(surfaceArea, 1e-12));
				vec3 sum = vec3(0.0);
				float weight = 0.0;
				for (uint tap = 0u; tap < 16u; tap++) {
					vec4 texel = textureLod(colorMaps, vec3(uv + (r2Sequence(tap, vec2(0.5)) - 0.5) * span, materialData[base + 13u]), 0.0);
					float w = (mapping & MAPPING_ALPHA) != 0u ? texel.a : 1.0;
					sum += texturedColor(base, own, texel) * w;
					weight += w;
				}
				albedo = weight > 0.0 ? sum / weight : own;
				if ((mapping & MAPPING_ALPHA) != 0u && materialData[base + 15u] <= 0.0) {
					alpha = clamp(materialData[base + 9u], 0.0, 1.0) * weight * (1.0 / 16.0);
				}
			}
			if ((mapBits & 8u) != 0u) {
				metallic *= textureLod(surfaceMaps, vec3(uv, materialData[base + 43u]), 0.0).a;
			}
		} else if (mapBits != 0u) {
			vec3 blend = triplanarWeights(normal);
			vec2 uvX;
			vec2 uvY;
			vec2 uvZ;
			triplanarUV(base, point, direction, blend, mapBits, uvX, uvY, uvZ);
			if ((mapBits & 1u) != 0u) {
				span *= materialData[base + 12u];
				vec3 sum = vec3(0.0);
				for (uint tap = 0u; tap < 16u; tap++) {
					vec2 offset = (r2Sequence(tap, vec2(0.5)) - 0.5) * span;
					vec3 root = sampleMaps(colorMaps, materialData[base + 13u], uvX + offset, uvY + offset, uvZ + offset, blend).rgb;
					sum += root * root * (1.0 / 16.0);
				}
				albedo *= sum;
			}
			if ((mapBits & 8u) != 0u) {
				metallic = sampleMaps(surfaceMaps, materialData[base + 43u], uvX, uvY, uvZ, blend).a;
			}
		} else {
			applyProceduralMaterial(uint(materialData[base + 11u] + 0.5) >> 1u, point, geoNormal, normal, albedo, roughness, metallic, emission);
		}
		if ((mapping & MAPPING_VERTEX_COLOR) != 0u) {
			albedo *= hitVertexColor(primitive, bary).rgb;
		}
		if (maxComponent(emission) > 0.0 || (mapBits & 64u) != 0u || materialData[base + 10u] > 0.001 || materialData[base + 16u] > 0.5) {
			albedo = vec3(1.0);
		} else {
			albedo = mix(albedo, vec3(1.0), max(clamp(materialData[base + 8u], 0.0, 1.0), metallic * 0.5));
		}
		result += albedo * (remaining * alpha);
		remaining *= 1.0 - alpha;
		if (depth < 0.0 && alpha > 0.5) {
			depth = t;
		}
	}
	depth = depth < 0.0 ? p.farPlane : depth;
	return result + remaining;
}

vec3 toneMap(vec3 color, uint view) {
	if (view == 1u) {
		vec3 c = clamp(color, 0.0, 1.0);
		return mix(12.92 * c, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c));
	}
	if (view == 2u) {
		vec3 mapped = (color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14);
		return pow(clamp(mapped, 0.0, 1.0), vec3(0.4545));
	}
	const mat3 inset = mat3(
		0.842479062253094, 0.0423282422610123, 0.0423756549057051,
		0.0784335999999992, 0.878468636469772, 0.0784336,
		0.0792237451477643, 0.0791661274605434, 0.879142973793104
	);
	const mat3 outset = mat3(
		1.19687900512017, -0.0528968517574562, -0.0529716355144438,
		-0.0980208811401368, 1.15190312990417, -0.0980434501171241,
		-0.0990297440797205, -0.0989611768448433, 1.15107367264116
	);
	const float lowest = -12.47393;
	const float highest = 4.026069;
	vec3 x = log2(max(inset * max(color, vec3(0.0)), vec3(1e-10)));
	x = (clamp(x, lowest, highest) - lowest) / (highest - lowest);
	vec3 x2 = x * x;
	vec3 x4 = x2 * x2;
	x = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
	return clamp(outset * x, 0.0, 1.0);
}

vec3 limitRadiance(vec3 value, float limit) {
	float peak = maxComponent(value);
	return limit > 0.0 && peak > limit ? value * (limit / peak) : value;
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
	if (convergence[1u + gl_WorkGroupID.y * gl_NumWorkGroups.x + gl_WorkGroupID.x] != 0u) {
		return;
	}
	uint pixelIndex = xy.y * p.width + xy.x;
	gPixelSeed = hashWord(pixelIndex + 1u);
	uint pixelHash = (xy.x * 1973u + xy.y * 9277u + 1u) * 2654435761u;
	vec2 pixelSeed = vec2(float(pixelHash & 0xffffu), float(pixelHash >> 16u)) / 65536.0;
	uint scatterLimit = p.maxBounces & 0xffu;
	uint diffuseLimit = uint(settings[0]);
	uint glossyLimit = uint(settings[1]);
	uint transmissionLimit = uint(settings[2]);
	uint transparentLimit = uint(settings[3]);
	float clampDirect = settings[4];
	float clampIndirect = settings[5];
	float filterGlossy = settings[6];
	uint viewTransform = uint(settings[7]);
	float focusDist = float(max(p.maxBounces >> 8u, 1u));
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
	bool sunVisible = maxComponent(sunRadCached) > 0.0;
	float sunConePdf = 1.0 / (2.0 * PI * (1.0 - sqrt(max(1.0 - SUN_ANGULAR_RADIUS * SUN_ANGULAR_RADIUS, 0.0))));
	float emitterPower = emitterData[0].y;
	bool hasEmitters = emitterData[0].x > 0.5;

	vec3 totalRadiance = vec3(0.0);
	float totalSquared = 0.0;
	for (uint sampleIter = 0u; sampleIter < spp; sampleIter++) {
		uint sampleSeq = p.tileSamples + sampleIter;
		gSampleIndex = sampleSeq - 1u;
		uint state = 0u;

		bool captureFeatures = sampleSeq == 1u;
		vec2 jitter = captureFeatures ? vec2(0.0) : next2D(state) - 0.5;
		vec2 uv = vec2(
			(2.0 * (float(xy.x) + 0.5 + jitter.x) / float(p.width) - 1.0) * aspect * p.tanHalfFov,
			(1.0 - 2.0 * (float(xy.y) + 0.5 + jitter.y) / float(p.height)) * p.tanHalfFov
		);
		vec3 origin = cameraPosition;
		vec3 direction = normalize(cameraForward + cameraRight * uv.x + cameraUp * uv.y);
		vec3 cameraDirection = direction;
		if (dofEnabled && aperture > 0.001) {
			vec2 lens = concentricDiskSample(next2D(state)) * aperture;
			float ft = focusDist / max(dot(direction, cameraForward), 0.1);
			vec3 focusPoint = origin + direction * ft;
			origin += cameraRight * lens.x + cameraUp * lens.y;
			direction = normalize(focusPoint - origin);
		}

		vec3 throughput = vec3(1.0);
		vec3 radiance = vec3(0.0);
		float primaryDist = p.farPlane;
		vec3 featureNormal = -direction;
		float scatterPdf = -1.0;
		float scatterDistance = 0.0;
		bool lightAlreadySampled = false;
		float pendingOcclusion = 1.0;
		float roughnessFloor = 0.035;
		bool lastRay = false;
		uint bounce = 0u;
		uint scatterCount = 0u;
		uint diffuseCount = 0u;
		uint glossyCount = 0u;
		uint transmissionCount = 0u;
		uint transparentCount = 0u;
		float minDistance = EPSILON;
		bool shaded = false;

		for (uint segment = 0u; segment < 160u; segment++) {
			float hitT;
			uint hitPrimitive;
			vec2 hitBary;
			if (!traceScene(origin, direction, minDistance, p.farPlane, hitT, hitPrimitive, hitBary)) {
				vec3 sky = skyColor(direction, sunDirection);
				if (bounce > 0u) {
					float isSun = smoothstep(0.9994, 0.99985, dot(direction, sunDirection));
					float misW = scatterPdf < 0.0 ? 1.0 : powerHeuristic(scatterPdf, sunConePdf);
					sky = min(sky * mix(pendingOcclusion, misW, isSun), vec3(8.0));
				}
				radiance += limitRadiance(throughput * sky, scatterCount > 0u ? clampIndirect : clampDirect);
				break;
			}
			vec4 prim0 = triangleData[hitPrimitive * 3u];
			uint primBits = floatBitsToUint(prim0.w);
			bool isSphere = (primBits & PRIM_SPHERE) != 0u;
			uint materialBase = (primBits & PRIM_MATERIAL_MASK) * MATERIAL_STRIDE;
			vec3 hitPoint = origin + direction * hitT;
			float rayOffset = max(EPSILON, hitT * 0.00025);
			if ((primBits & (PRIM_TRANSLUCENT | PRIM_DECAL)) != 0u) {
				float alpha = surfaceAlpha(materialBase, hitPrimitive, hitBary);
				if ((primBits & PRIM_DECAL) != 0u && bounce > 0u && hitT < 0.05
					&& dot(cross(triangleData[hitPrimitive * 3u + 1u].xyz, triangleData[hitPrimitive * 3u + 2u].xyz), direction) > 0.0) {
					alpha = 0.0;
				}
				if (alpha <= 0.0 || (alpha < 0.999 && nextFloat(state) > alpha)) {
					if (alpha > 0.0 && ++transparentCount > transparentLimit) {
						break;
					}
					minDistance = hitT * 1.000001;
					continue;
				}
			}
			minDistance = EPSILON;
			scatterDistance += hitT;
			if (!shaded) {
				primaryDist = hitT;
			}

			vec3 albedo = vec3(materialData[materialBase], materialData[materialBase + 1u], materialData[materialBase + 2u]);
			float metallic = clamp(materialData[materialBase + 3u], 0.0, 1.0);
			vec3 emission = vec3(materialData[materialBase + 4u], materialData[materialBase + 5u], materialData[materialBase + 6u]);
			float roughness = clamp(materialData[materialBase + 7u], 0.035, 1.0);
			float reflectance = clamp(materialData[materialBase + 8u], 0.0, 1.0);
			float transmission = clamp(materialData[materialBase + 10u], 0.0, 1.0);
			uint patternId = uint(materialData[materialBase + 11u] + 0.5) >> 1u;
			uint layers = uint(materialData[materialBase + 16u] + 0.5);

			vec3 geoNormal;
			vec3 normal;
			primitiveNormals(hitPrimitive, hitPoint, hitBary, geoNormal, normal);
			bool frontFace = dot(geoNormal, direction) < 0.0;
			if (!frontFace) {
				geoNormal = -geoNormal;
			}
			if (dot(normal, geoNormal) < 0.0) {
				normal = -normal;
			}

			if (maxComponent(emission) > 0.0 && hasEmitters) {
				if (lightAlreadySampled) {
					emission = vec3(0.0);
				} else if (scatterPdf >= 0.0 && (frontFace || !isSphere)) {
					float lightPdf = luminance(emission) / emitterPower * scatterDistance * scatterDistance / max(abs(dot(geoNormal, direction)), 1e-4);
					emission *= powerHeuristic(scatterPdf, lightPdf);
				}
			}

			uint mapBits = uint(materialData[materialBase + 14u] + 0.5);
			vec3 smoothNormal = normal;
			float occlusion = 1.0;
			uint mapping = uint(materialData[materialBase + 39u] + 0.5);
			if ((mapping & MAPPING_UV) != 0u) {
				vec2 uv = hitUV(hitPrimitive, hitBary);
				if ((mapBits & 1u) != 0u) {
					albedo = texturedColor(materialBase, albedo, textureLod(colorMaps, vec3(uv, materialData[materialBase + 13u]), 0.0));
				}
				if ((mapBits & 14u) != 0u) {
					vec4 maps = textureLod(surfaceMaps, vec3(uv, materialData[materialBase + 43u]), 0.0);
					if ((mapBits & 4u) != 0u) {
						roughness = clamp(roughness * maps.b, 0.035, 1.0);
					}
					if ((mapBits & 8u) != 0u) {
						metallic *= maps.a;
					}
					if ((mapBits & 2u) != 0u) {
						vec2 bend = maps.xy * 2.0 - 1.0;
						normal = uvMappedNormal(hitPrimitive, normal, vec3(bend, sqrt(max(1.0 - dot(bend, bend), 0.0))));
					}
				}
				if ((mapBits & 64u) != 0u) {
					emission += textureLod(detailMaps, vec3(uv, materialData[materialBase + 44u]), 0.0).rgb
						* vec3(materialData[materialBase + 35u], materialData[materialBase + 36u], materialData[materialBase + 37u]);
				}
			} else if (mapBits != 0u) {
				float layer = materialData[materialBase + 13u];
				float surfaceLayer = materialData[materialBase + 43u];
				float detailLayer = materialData[materialBase + 44u];
				float uvScale = materialData[materialBase + 12u];
				vec3 weights = triplanarWeights(normal);
				if (bounce > 0u) {
					float pick = nextFloat(state);
					weights = pick < weights.x ? vec3(1.0, 0.0, 0.0) : (pick < weights.x + weights.y ? vec3(0.0, 1.0, 0.0) : vec3(0.0, 0.0, 1.0));
				}
				vec2 uvX;
				vec2 uvY;
				vec2 uvZ;
				triplanarUV(materialBase, hitPoint, direction, weights, mapBits, uvX, uvY, uvZ);
				if ((mapBits & 33u) != 0u) {
					vec4 maps = sampleMaps(colorMaps, layer, uvX, uvY, uvZ, weights);
					albedo *= maps.rgb * maps.rgb;
					occlusion = mix(1.0, maps.a, materialData[materialBase + 18u]);
				}
				if ((mapBits & 14u) != 0u) {
					vec4 maps = sampleMaps(surfaceMaps, surfaceLayer, uvX, uvY, uvZ, weights);
					if ((mapBits & 4u) != 0u) {
						roughness = clamp(maps.b, 0.035, 1.0);
					}
					if ((mapBits & 8u) != 0u) {
						metallic = maps.a;
					}
				}
				if ((mapBits & 64u) != 0u) {
					emission += sampleMaps(detailMaps, detailLayer, uvX, uvY, uvZ, weights).rgb
						* vec3(materialData[materialBase + 35u], materialData[materialBase + 36u], materialData[materialBase + 37u]);
				}
				float normalStrength = materialData[materialBase + 17u];
				if ((mapBits & 2u) != 0u && normalStrength > 0.00001) {
					vec3 n = normal;
					vec3 bent = vec3(0.0);
					if (weights.x > 0.001) {
						vec3 m = mapNormal(uvX, surfaceLayer, normalStrength);
						bent += vec3(n.x * abs(m.z), n.y + m.y, n.z + m.x) * weights.x;
					}
					if (weights.y > 0.001) {
						vec3 m = mapNormal(uvY, surfaceLayer, normalStrength);
						bent += vec3(n.x + m.x, n.y * abs(m.z), n.z + m.y) * weights.y;
					}
					if (weights.z > 0.001) {
						vec3 m = mapNormal(uvZ, surfaceLayer, normalStrength);
						bent += vec3(n.x + m.x, n.y + m.y, n.z * abs(m.z)) * weights.z;
					}
					normal = normalize(bent);
				}
				float heightScale = materialData[materialBase + 19u] * uvScale;
				if ((mapBits & 16u) != 0u && abs(heightScale) > 0.00001) {
					vec3 gradient = vec3(0.0);
					if (weights.x > 0.001) gradient.zy += mapSlope(uvX, detailLayer, heightScale) * weights.x;
					if (weights.y > 0.001) gradient.xz += mapSlope(uvY, detailLayer, heightScale) * weights.y;
					if (weights.z > 0.001) gradient.xy += mapSlope(uvZ, detailLayer, heightScale) * weights.z;
					normal = normalize(normal - (gradient - smoothNormal * dot(gradient, smoothNormal)));
				}
			} else {
				applyProceduralMaterial(patternId, hitPoint, geoNormal, normal, albedo, roughness, metallic, emission);
			}
			if ((mapping & MAPPING_VERTEX_COLOR) != 0u) {
				albedo *= hitVertexColor(hitPrimitive, hitBary).rgb;
			}
			if (normal != smoothNormal) {
				for (int i = 0; i < 4 && (dot(normal, -direction) < 0.02 || dot(reflect(direction, normal), geoNormal) < 0.0); i++) {
					normal = normalize(mix(normal, geoNormal, 0.5));
				}
			}
			roughness = max(roughness, roughnessFloor);

			if (patternId == 9u) {
				float rim = pow(1.0 - abs(dot(normal, -direction)), 2.5);
				emission += albedo * (rim * 1.8);
			}
			if (!shaded) {
				shaded = true;
				featureNormal = normal;
			}

			if (maxComponent(emission) > 0.0) {
				radiance += limitRadiance(throughput * emission, scatterCount > 0u ? clampIndirect : clampDirect);
			}
			if (lastRay) {
				break;
			}
			throughput *= pendingOcclusion;
			pendingOcclusion = 1.0;

			vec3 viewDirection = -direction;
			if (transmission > 0.001 && nextFloat(state) < transmission) {
				if (scatterPdf >= 0.0) {
					lightAlreadySampled = true;
				}
				if (++transmissionCount > transmissionLimit) {
					break;
				}
				bounce++;
				const float glassIor = 1.5;
				float eta = frontFace ? 1.0 / glassIor : glassIor;
				vec2 alpha = vec2(roughness * roughness);
				vec3 halfway = normal;
				if (roughness > 0.05) {
					vec3 tangent;
					vec3 bitangent;
					buildOrthonormalBasis(normal, tangent, bitangent);
					halfway = sampleGGXVNDF(normal, tangent, bitangent, viewDirection, alpha, state);
				}
				float cosine = clamp(dot(viewDirection, halfway), 0.0, 1.0);
				if (nextFloat(state) < fresnelDielectric(cosine, eta)) {
					direction = normalize(reflect(-viewDirection, halfway));
					if (dot(direction, geoNormal) <= 0.0) {
						direction = normalize(reflect(-viewDirection, geoNormal));
					}
					origin = hitPoint + geoNormal * rayOffset;
				} else {
					direction = normalize(refract(-viewDirection, halfway, eta));
					if (dot(direction, geoNormal) >= 0.0) {
						break;
					}
					throughput *= sqrt(albedo);
					origin = hitPoint - geoNormal * rayOffset;
				}
				if (roughness > 0.05) {
					float cosineOut = abs(dot(direction, normal));
					throughput *= smithG1(vec3(sqrt(max(1.0 - cosineOut * cosineOut, 0.0)), 0.0, cosineOut), alpha);
				}
				continue;
			}

			Surface surface;
			float nDotV = clamp(dot(normal, viewDirection), 1e-4, 1.0);
			surface.diffuse = albedo * (1.0 - metallic);
			surface.f0 = mix(vec3(0.04 + reflectance * 0.96), albedo, metallic);
			surface.specularScale = 1.0;
			surface.alpha = vec2(max(roughness * roughness, 0.0025));
			surface.sheen = vec3(0.0);
			surface.sheenAlpha = 0.0;
			surface.baseScale = 1.0;
			surface.coat = 0.0;
			surface.coatAlpha = 1.0;
			surface.coatNormal = smoothNormal;
			surface.coatProbability = 0.0;
			buildOrthonormalBasis(normal, surface.tangent, surface.bitangent);
			if ((layers & LAYER_IRIDESCENCE) != 0u) {
				vec3 film = thinFilmF0(nDotV, materialData[materialBase + 30u], surface.f0);
				surface.f0 = mix(surface.f0, film, materialData[materialBase + 29u]);
			}
			if ((layers & LAYER_ANISOTROPY) != 0u) {
				float anisotropy = materialData[materialBase + 28u];
				if ((layers & LAYER_HAIR) != 0u) {
					vec3 swap = surface.tangent;
					surface.tangent = surface.bitangent;
					surface.bitangent = -swap;
				}
				surface.alpha = max(surface.alpha * vec2(1.0 + anisotropy, 1.0 - anisotropy), vec2(0.0025));
			}
			if ((layers & LAYER_SHEEN) != 0u) {
				surface.sheen = vec3(materialData[materialBase + 24u], materialData[materialBase + 25u], materialData[materialBase + 26u]);
				if ((layers & LAYER_HAIR) != 0u && maxComponent(surface.sheen) <= 0.0) {
					surface.sheen = albedo * 0.35;
				}
				float sheenRoughness = max(materialData[materialBase + 27u], 0.07);
				surface.sheenAlpha = sheenRoughness * sheenRoughness;
				float reflected = sheenAlbedo(nDotV, sheenRoughness);
				surface.sheen *= min(0.95 / reflected, 1.0);
				surface.baseScale = 1.0 - min(maxComponent(surface.sheen) * reflected, 1.0);
			}

			vec3 surfaceOrigin = hitPoint + geoNormal * rayOffset;
			float specularWeight = maxComponent(fresnelSchlick(nDotV, surface.f0));
			if ((layers & LAYER_SUBSURFACE) != 0u && subsurfaceEnabled) {
				float specularShare = clamp(specularWeight, 0.1, 0.9);
				if (nextFloat(state) < specularShare) {
					surface.diffuse = vec3(0.0);
					throughput /= specularShare;
				} else {
					throughput *= (1.0 - specularWeight) / (1.0 - specularShare);
					surface.specularScale = 0.0;
					specularWeight = 0.0;
					if (nextFloat(state) < materialData[materialBase + 31u]) {
						vec3 radius = vec3(materialData[materialBase + 32u], materialData[materialBase + 33u], materialData[materialBase + 34u]);
						throughput *= subsurfaceWalk(surface.diffuse, radius, hitPoint, geoNormal, normal, state);
						if (maxComponent(throughput) <= 0.0) {
							break;
						}
						surface.diffuse = vec3(1.0);
						viewDirection = normal;
						nDotV = 1.0;
						buildOrthonormalBasis(normal, surface.tangent, surface.bitangent);
						surfaceOrigin = hitPoint + geoNormal * EPSILON;
					}
				}
			}
			surface.energy = 1.0 + surface.f0 * (1.0 / specularAlbedo(nDotV, roughness) - 1.0);
			float diffuseWeight = maxComponent(surface.diffuse) * (1.0 - specularWeight) + maxComponent(surface.sheen) * 0.5;
			surface.specularProbability = specularWeight / max(specularWeight + diffuseWeight, 1e-4);
			surface.specularProbability = surface.specularScale > 0.0 ? clamp(surface.specularProbability, 0.1, diffuseWeight > 0.0 ? 0.95 : 1.0) : 0.0;
			if ((layers & LAYER_COAT) != 0u) {
				surface.coat = materialData[materialBase + 22u];
				float coatRoughness = max(materialData[materialBase + 23u], roughnessFloor);
				surface.coatAlpha = max(coatRoughness * coatRoughness, 0.0025);
				float coatWeight = fresnelSchlick(max(dot(smoothNormal, viewDirection), 0.0), vec3(0.04)).x * surface.coat;
				surface.coatProbability = clamp(coatWeight / max(coatWeight + specularWeight + diffuseWeight, 1e-4), 0.15, 0.6);
				surface.specularProbability *= 1.0 - surface.coatProbability;
			}

			float directLimit = scatterCount > 0u ? clampIndirect : clampDirect;
			bool canScatter = scatterCount < scatterLimit;

			if (hasEmitters) {
				vec3 lightDirection;
				float lightDistance;
				vec3 lightEmission;
				float lightPdf;
				if (sampleEmitter(surfaceOrigin, state, lightDirection, lightDistance, lightEmission, lightPdf) && dot(geoNormal, lightDirection) > 0.0) {
					float bsdfPdf;
					vec3 direct = throughput * evaluateSurface(surface, normal, viewDirection, lightDirection, bsdfPdf) * lightEmission / lightPdf;
					if (canScatter) {
						direct *= powerHeuristic(lightPdf, bsdfPdf);
					}
					if (maxComponent(direct) > 1e-5) {
						direct *= traceShadow(surfaceOrigin, lightDirection, lightDistance * 0.9995 - EPSILON);
						radiance += limitRadiance(direct, directLimit);
					}
				}
			}

			if (sunVisible && (sunShadowFirst == 0u || bounce == 0u)) {
				vec3 jitteredSun = sampleConeDirection(sunDirection, SUN_ANGULAR_RADIUS, state);
				if (dot(geoNormal, jitteredSun) > 0.0) {
					float bsdfPdf;
					vec3 direct = throughput * evaluateSurface(surface, normal, viewDirection, jitteredSun, bsdfPdf) * sunRadCached;
					if (canScatter) {
						direct *= powerHeuristic(sunConePdf, bsdfPdf);
					}
					if (maxComponent(direct) > 1e-5) {
						direct *= traceShadow(surfaceOrigin, jitteredSun, FAR_DISTANCE);
						radiance += limitRadiance(direct, directLimit);
					}
				}
			}

			if (p.lightCount > 0u) {
				uint lightIndex = min(uint(nextFloat(state) * float(p.lightCount)), p.lightCount - 1u);
				uint lightBase = p.lightDataOffset + lightIndex * 16u;
				vec3 lightPosition = vec3(materialData[lightBase], materialData[lightBase + 1u], materialData[lightBase + 2u]);
				float lightRange = max(materialData[lightBase + 3u], 0.001);
				vec3 toLight = lightPosition - surfaceOrigin;
				float distanceSquared = dot(toLight, toLight);
				float lightDistance = sqrt(max(distanceSquared, 0.0001));
				vec3 lightDirection = toLight / lightDistance;
				if (lightDistance < lightRange && lightDistance > EPSILON && dot(geoNormal, lightDirection) > 0.0) {
					vec3 lightColor = vec3(materialData[lightBase + 4u], materialData[lightBase + 5u], materialData[lightBase + 6u]);
					float lightBrightness = max(materialData[lightBase + 7u], 0.0);
					float spotFactor = 1.0;
					if (materialData[lightBase + 13u] > 0.5) {
						vec3 lightForward = vec3(materialData[lightBase + 8u], materialData[lightBase + 9u], materialData[lightBase + 10u]);
						spotFactor = smoothstep(materialData[lightBase + 11u], materialData[lightBase + 12u], dot(-lightDirection, lightForward));
					}
					float rangeRatio = lightDistance / lightRange;
					float rangeFalloff = pow(max(1.0 - rangeRatio * rangeRatio * rangeRatio * rangeRatio, 0.0), 2.0);
					float attenuation = rangeFalloff / max(distanceSquared, 0.25);
					float unusedPdf;
					vec3 direct = throughput * evaluateSurface(surface, normal, viewDirection, lightDirection, unusedPdf)
						* lightColor * (lightBrightness * 8.0 * attenuation * spotFactor * float(p.lightCount));
					if (maxComponent(direct) > 1e-5) {
						if (materialData[lightBase + 14u] > 0.5) {
							float sinRadius = min(0.12 / lightDistance, 0.08);
							vec3 shadowDir = sinRadius > 0.001 ? sampleConeDirection(lightDirection, sinRadius, state) : lightDirection;
							direct *= traceShadow(surfaceOrigin, shadowDir, max(lightDistance - rayOffset, EPSILON));
						}
						radiance += limitRadiance(direct, directLimit);
					}
				}
			}

			if (!canScatter) {
				break;
			}

			float lobe = nextFloat(state);
			if (lobe < surface.coatProbability) {
				vec3 tangent;
				vec3 bitangent;
				buildOrthonormalBasis(surface.coatNormal, tangent, bitangent);
				direction = reflect(-viewDirection, sampleGGXVNDF(surface.coatNormal, tangent, bitangent, viewDirection, vec2(surface.coatAlpha), state));
				lastRay = ++glossyCount > glossyLimit;
			} else if (lobe < surface.coatProbability + surface.specularProbability) {
				direction = reflect(-viewDirection, sampleGGXVNDF(normal, surface.tangent, surface.bitangent, viewDirection, surface.alpha, state));
				lastRay = ++glossyCount > glossyLimit;
			} else {
				direction = cosineDirection(normal, state);
				lastRay = ++diffuseCount > diffuseLimit;
				roughnessFloor = max(roughnessFloor, filterGlossy);
			}
			if (dot(direction, geoNormal) <= 0.0) {
				break;
			}
			float bsdfPdf;
			vec3 weight = evaluateSurface(surface, normal, viewDirection, direction, bsdfPdf);
			if (bsdfPdf <= 1e-8) {
				break;
			}
			throughput *= weight / bsdfPdf;
			scatterPdf = bsdfPdf;
			scatterDistance = 0.0;
			lightAlreadySampled = false;
			pendingOcclusion = occlusion;
			origin = surfaceOrigin;
			bounce++;
			scatterCount++;

			if (scatterCount > 1u) {
				float survival = clamp(maxComponent(throughput), 0.05, 0.95);
				if (nextFloat(state) > survival) {
					break;
				}
				throughput /= survival;
			}
		}

		if (atmosphereEnabled && fogDensity > 1e-5) {
			float clampedDist = min(primaryDist, 420.0);
			float avgHeight = cameraPosition.y + 0.5 * cameraDirection.y * clampedDist;
			float opticalDepth = clampedDist * fogDensity * exp(-max(avgHeight, 0.0) * 0.012);
			vec3 volSun = vec3(0.0);
			if (sunVisible) {
				float marchDist = min(primaryDist, 180.0);
				float tSample = fract(pixelSeed.x + float(sampleSeq) * 0.6180339887) * marchDist;
				vec3 samplePos = cameraPosition + cameraDirection * tSample;
				float density = fogDensity * exp(-max(samplePos.y, 0.0) * 0.012);
				float mie = henyeyGreenstein(dot(cameraDirection, sunDirection), 0.72);
				volSun = sunRadCached * traceShadow(samplePos, sunDirection, FAR_DISTANCE)
					* (exp(-density * tSample) * density * marchDist * mie * 5.2);
			}
			radiance = mix(skyColor(cameraDirection, sunDirection) * 0.55, radiance, exp(-opticalDepth)) + volSun;
		}

		radiance = min(radiance, vec3(64.0));
		if (!(luminance(radiance) >= 0.0)) {
			radiance = vec3(0.0);
		}
		if (captureFeatures) {
			float featureDepth;
			vec3 featureAlbedo = pixelAlbedo(cameraPosition, cameraDirection, featureDepth);
			values[p.width * p.height + pixelIndex] = vec4(
				uintBitsToFloat(packOctNormal(featureNormal)),
				featureDepth,
				uintBitsToFloat(packUnorm4x8(vec4(sqrt(clamp(featureAlbedo, 0.0, 1.0)), 0.0))),
				0.0
			);
		}
		totalRadiance += radiance;
		float lum = luminance(radiance);
		totalSquared += lum * lum;
	}

	values[pixelIndex] += vec4(totalRadiance, float(spp));
	values[p.width * p.height + pixelIndex].w += totalSquared;
	if ((flagsWord & 32u) != 0u) {
		pixels[pixelIndex] = packColor(toneMap(values[pixelIndex].rgb / max(values[pixelIndex].a, 1.0) * p.exposure, viewTransform));
	}
}
]=]
