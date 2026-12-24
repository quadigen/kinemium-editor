return [=[
#version 450
layout(local_size_x = 256) in;

layout(std430, set = 0, binding = 0) readonly buffer Vertices { vec4 vertexData[]; };
layout(std430, set = 0, binding = 1) readonly buffer Indices { uint indexData[]; };
layout(std430, set = 0, binding = 2) readonly buffer Order { uint orderData[]; };
layout(std430, set = 0, binding = 3) readonly buffer TriangleMaterials { uint triangleMaterial[]; };
layout(std430, set = 0, binding = 4) readonly buffer MaterialBits { uint materialBits[]; };
layout(std430, set = 0, binding = 5) writeonly buffer Triangles { vec4 triangleData[]; };

layout(push_constant) uniform Params {
	uint count;
	uint groupsX;
} p;

const uint PRIM_SPHERE = 1u << 24u;
const uint SPHERE_MARK = 1u << 31u;

void main() {
	uint slot = gl_GlobalInvocationID.y * p.groupsX * 256u + gl_GlobalInvocationID.x;
	if (slot >= p.count) {
		return;
	}
	uint triangle = orderData[slot];
	uint material = triangleMaterial[triangle];
	bool sphere = (material & SPHERE_MARK) != 0u;
	uint bits = materialBits[material & ~SPHERE_MARK];
	uint first = indexData[triangle * 3u] * 2u;
	uint target = slot * 3u;
	if (sphere) {
		vec4 center = vec4(vertexData[first].w, vertexData[first + 1u].xyz);
		triangleData[target] = vec4(center.xyz, uintBitsToFloat(bits | PRIM_SPHERE));
		triangleData[target + 1u] = vec4(center.w, 0.0, 0.0, uintBitsToFloat(triangle));
		triangleData[target + 2u] = vec4(0.0);
		return;
	}
	vec3 origin = vertexData[first].xyz;
	vec3 edge1 = vertexData[indexData[triangle * 3u + 1u] * 2u].xyz - origin;
	vec3 edge2 = vertexData[indexData[triangle * 3u + 2u] * 2u].xyz - origin;
	triangleData[target] = vec4(origin, uintBitsToFloat(bits));
	triangleData[target + 1u] = vec4(edge1, uintBitsToFloat(triangle));
	triangleData[target + 2u] = vec4(edge2, 0.0);
}
]=]
