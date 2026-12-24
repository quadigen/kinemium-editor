return [=[
#version 450
layout(local_size_x = 8, local_size_y = 8) in;

layout(set = 0, binding = 0) uniform sampler2D source;
layout(set = 0, binding = 1, rgba8) uniform image2DArray colorMaps;
layout(set = 0, binding = 2, rgba8) uniform image2DArray surfaceMaps;
layout(set = 0, binding = 3, rgba8) uniform image2DArray detailMaps;

const int MAX_TAPS = 32;

layout(push_constant) uniform Params {
	uint size;
	uint layer;
	uint map;
} p;

vec4 shrink(vec2 corner) {
	ivec2 taps = clamp(ivec2(ceil(vec2(textureSize(source, 0)) / float(p.size) * 0.5)), ivec2(1), ivec2(MAX_TAPS));
	vec4 total = vec4(0.0);
	for (int y = 0; y < taps.y; y++) {
		for (int x = 0; x < taps.x; x++) {
			vec2 offset = (vec2(x, y) + 0.5) / vec2(taps);
			total += textureLod(source, (corner + offset) / float(p.size), 0.0);
		}
	}
	return total / float(taps.x * taps.y);
}

void main() {
	uvec2 xy = gl_GlobalInvocationID.xy;
	if (xy.x >= p.size || xy.y >= p.size) {
		return;
	}
	ivec3 target = ivec3(xy, p.layer);
	if (p.map >= 10u) {
		if (p.map == 10u) {
			imageStore(colorMaps, target, vec4(1.0));
		} else if (p.map == 11u) {
			imageStore(surfaceMaps, target, vec4(0.5, 0.5, 1.0, 0.0));
		} else {
			imageStore(detailMaps, target, vec4(0.0, 0.0, 0.0, 0.5));
		}
		return;
	}
	vec4 value = shrink(vec2(xy));
	if (p.map == 7u) {
		imageStore(colorMaps, target, vec4(sqrt(value.rgb), value.a));
	} else if (p.map == 0u || p.map == 5u) {
		vec4 texel = imageLoad(colorMaps, target);
		imageStore(colorMaps, target, p.map == 0u ? vec4(sqrt(value.rgb), texel.a) : vec4(texel.rgb, value.r));
	} else if (p.map <= 3u || p.map == 8u) {
		vec4 texel = imageLoad(surfaceMaps, target);
		if (p.map == 1u) {
			vec3 normal = value.rgb * 2.0 - 1.0;
			texel.xy = normal.xy / max(length(normal), 1e-4) * 0.5 + 0.5;
		} else if (p.map == 2u) {
			texel.b = value.r;
		} else if (p.map == 8u) {
			texel.ba = value.gb;
		} else {
			texel.a = value.r;
		}
		imageStore(surfaceMaps, target, texel);
	} else {
		vec4 texel = imageLoad(detailMaps, target);
		imageStore(detailMaps, target, p.map == 4u ? vec4(texel.rgb, value.r) : vec4(p.map == 9u ? value.rrr : value.rgb, texel.a));
	}
}
]=]
