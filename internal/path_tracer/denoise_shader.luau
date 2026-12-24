return [=[
#version 450
layout(local_size_x = 8, local_size_y = 8) in;

layout(set = 0, binding = 0, std430) readonly buffer Accumulation {
	vec4 values[];
};
layout(set = 0, binding = 1, std430) writeonly buffer OutputPixels {
	uint pixels[];
};
layout(set = 0, binding = 2, std430) buffer Scratch {
	vec4 scratch[];
};
layout(set = 0, binding = 3, std430) buffer Convergence {
	uint convergence[];
};

layout(push_constant) uniform Params {
	uint width;
	uint height;
	uint mode;
	uint stepSize;
	uint source;
	uint look;
	float exposure;
	float pixelAngle;
} p;

float luminance(vec3 c) {
	return dot(c, vec3(0.2126, 0.7152, 0.0722));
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

uint indexOf(ivec2 xy) {
	return uint(xy.y) * p.width + uint(xy.x);
}

vec3 unpackOctNormal(uint packedNormal) {
	vec2 e = unpackSnorm2x16(packedNormal);
	vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
	float t = max(-n.z, 0.0);
	n.x += n.x >= 0.0 ? -t : t;
	n.y += n.y >= 0.0 ? -t : t;
	return normalize(n);
}

vec3 albedoOf(vec4 feature) {
	vec3 root = unpackUnorm4x8(floatBitsToUint(feature.z)).rgb;
	return max(root * root, vec3(0.02));
}

void findConverged(ivec2 size) {
	if (gl_LocalInvocationIndex != 0u) {
		return;
	}
	uint N = p.width * p.height;
	float worst = 0.0;
	for (int dy = -1; dy <= 8; dy++) {
		for (int dx = -1; dx <= 8; dx++) {
			ivec2 q = ivec2(gl_WorkGroupID.xy) * 8 + ivec2(dx, dy);
			if (any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, size))) {
				continue;
			}
			uint other = indexOf(q);
			float n = max(values[other].a, 1.0);
			float mean = luminance(values[other].rgb) / n;
			float error = sqrt(max(values[N + other].w / n - mean * mean, 0.0) / n);
			worst = max(worst, error / sqrt(mean + 0.01));
		}
	}
	uint block = gl_WorkGroupID.y * gl_NumWorkGroups.x + gl_WorkGroupID.x;
	bool resting = worst * sqrt(p.exposure) < p.pixelAngle;
	convergence[1u + block] = resting ? 1u : 0u;
	if (!resting) {
		atomicAdd(convergence[0], 1u);
	}
}

const int GLOW_TAPS = 12;

float glowStride() {
	return max(float(p.height) * 0.045 / float(GLOW_TAPS), 1.0);
}

float glowWeight(int tap) {
	float x = float(tap) / float(GLOW_TAPS);
	return exp(-5.0 * x * x);
}

void main() {
	ivec2 xy = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = ivec2(p.width, p.height);
	if (p.mode == 4u) {
		findConverged(size);
		return;
	}
	if (any(greaterThanEqual(xy, size))) {
		return;
	}
	uint N = p.width * p.height;
	uint idx = indexOf(xy);
	vec4 accum = values[idx];
	float count = max(accum.a, 1.0);
	vec4 feature = values[N + idx];

	if (p.mode == 0u) {
		vec3 mean = accum.rgb / count;
		float ceiling = 0.0;
		float neighbourSum = 0.0;
		float neighbourSquared = 0.0;
		float weight = 0.0;
		for (int dy = -1; dy <= 1; dy++) {
			for (int dx = -1; dx <= 1; dx++) {
				ivec2 q = clamp(xy + ivec2(dx, dy), ivec2(0), size - 1);
				vec4 other = values[indexOf(q)];
				float l = luminance(other.rgb) / max(other.a, 1.0);
				if (dx != 0 || dy != 0) {
					ceiling = max(ceiling, l);
				}
				neighbourSum += l;
				neighbourSquared += l * l;
				weight += 1.0;
			}
		}
		float lum = luminance(mean);
		float variance = max(feature.w / count - lum * lum, 0.0) / count;
		if (count < 16.0) {
			float average = neighbourSum / weight;
			variance = max(variance, max(neighbourSquared / weight - average * average, 0.0));
		}
		if (lum > ceiling && ceiling > 0.0) {
			mean *= ceiling / lum;
		}
		vec3 albedo = albedoOf(feature);
		float albedoLum = luminance(albedo);
		scratch[idx] = vec4(mean / albedo, variance / (albedoLum * albedoLum));
		return;
	}

	uint base = p.source * N;
	vec4 center = scratch[base + idx];
	vec3 normal = unpackOctNormal(floatBitsToUint(feature.x));

	if (p.mode == 1u) {
		const float kernel[3] = float[3](0.375, 0.25, 0.0625);
		float blurredVariance = 0.0;
		for (int dy = -1; dy <= 1; dy++) {
			for (int dx = -1; dx <= 1; dx++) {
				ivec2 q = clamp(xy + ivec2(dx, dy), ivec2(0), size - 1);
				blurredVariance += scratch[base + indexOf(q)].w * (dx == 0 ? 0.5 : 0.25) * (dy == 0 ? 0.5 : 0.25);
			}
		}
		float centerLum = luminance(center.rgb);
		float inverseSigma = 1.0 / (4.5 * sqrt(max(blurredVariance, 0.0)) + 1e-4);
		float depthTolerance = feature.y * (p.pixelAngle * 6.0 * float(p.stepSize) + 0.002);
		vec3 sum = center.rgb * kernel[0] * kernel[0];
		float varianceSum = center.w * kernel[0] * kernel[0] * kernel[0] * kernel[0];
		float weightSum = kernel[0] * kernel[0];
		for (int dy = -2; dy <= 2; dy++) {
			for (int dx = -2; dx <= 2; dx++) {
				ivec2 q = xy + ivec2(dx, dy) * int(p.stepSize);
				if ((dx == 0 && dy == 0) || any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, size))) {
					continue;
				}
				uint other = indexOf(q);
				vec4 otherFeature = values[N + other];
				vec4 value = scratch[base + other];
				float normalWeight = pow(max(dot(normal, unpackOctNormal(floatBitsToUint(otherFeature.x))), 0.0), 64.0);
				float depthWeight = abs(feature.y - otherFeature.y) / (depthTolerance * length(vec2(dx, dy)));
				float lumWeight = abs(centerLum - luminance(value.rgb)) * inverseSigma;
				float albedoWeight = distance(albedoOf(feature), albedoOf(otherFeature)) * 12.0;
				float w = kernel[abs(dx)] * kernel[abs(dy)] * normalWeight * exp(-depthWeight - lumWeight - albedoWeight);
				sum += value.rgb * w;
				varianceSum += value.w * w * w;
				weightSum += w;
			}
		}
		scratch[(1u - p.source) * N + idx] = vec4(sum / weightSum, varianceSum / (weightSum * weightSum));
		return;
	}

	uint glowBase = (1u - p.source) * N;
	if (p.mode == 2u) {
		vec3 glow = vec3(0.0);
		float total = 0.0;
		for (int i = -GLOW_TAPS; i <= GLOW_TAPS; i++) {
			int x = xy.x + int(round(float(i) * glowStride()));
			float w = glowWeight(i);
			total += w;
			if (x < 0 || x >= size.x) {
				continue;
			}
			uint other = indexOf(ivec2(x, xy.y));
			vec3 value = scratch[base + other].rgb * albedoOf(values[N + other]);
			float peak = max(value.r, max(value.g, value.b));
			glow += value * (max(peak - 1.15, 0.0) / max(peak, 1e-4)) * w;
		}
		scratch[glowBase + idx] = vec4(glow / total, 0.0);
		return;
	}

	vec3 color = center.rgb * albedoOf(feature);
	vec3 lowest = color;
	vec3 highest = color;
	float edge = 0.0;
	for (int i = 0; i < 4; i++) {
		ivec2 q = clamp(xy + ivec2[4](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1))[i], ivec2(0), size - 1);
		vec4 otherFeature = values[N + indexOf(q)];
		vec3 neighbour = scratch[base + indexOf(q)].rgb * albedoOf(otherFeature);
		lowest = min(lowest, neighbour);
		highest = max(highest, neighbour);
		float bend = 1.0 - dot(normal, unpackOctNormal(floatBitsToUint(otherFeature.x)));
		float gap = abs(feature.y - otherFeature.y) / max(feature.y, 1e-3);
		edge = max(edge, max(smoothstep(0.05, 0.2, bend), smoothstep(0.02, 0.06, gap)));
		edge = max(edge, smoothstep(0.05, 0.15, distance(albedoOf(feature), albedoOf(otherFeature))));
	}
	vec3 antialiased = clamp(accum.rgb / count, lowest, highest);
	color = mix(color, antialiased, edge * smoothstep(8.0, 48.0, count));
	color = mix(color, accum.rgb / count, smoothstep(512.0, 2048.0, count));

	if ((p.look & 1u) != 0u) {
		vec3 glow = vec3(0.0);
		float total = 0.0;
		for (int i = -GLOW_TAPS; i <= GLOW_TAPS; i++) {
			int y = xy.y + int(round(float(i) * glowStride()));
			float w = glowWeight(i);
			total += w;
			if (y >= 0 && y < size.y) {
				glow += scratch[glowBase + indexOf(ivec2(xy.x, y))].rgb * w;
			}
		}
		color += glow / total * 0.08;
	}
	pixels[idx] = packUnorm4x8(vec4(toneMap(color * p.exposure, p.look >> 1u), 1.0));
}
]=]
