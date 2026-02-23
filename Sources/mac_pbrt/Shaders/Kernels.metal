#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

kernel void generate_rays(
    device GPU_Ray *rays [[buffer(0)]],
    constant uint2 &resolution [[buffer(1)]],
    constant uint &sampleIndex [[buffer(2)]],
    constant float4x4 &cameraToWorld [[buffer(3)]],
    constant float4x4 &invProjection [[buffer(4)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.y) return;
    
    uint index = id.y * resolution.x + id.x;
    
    // Use rasterToCamera directly with pixel coordinates
    float2 pRaster = float2(id.x, id.y) + 0.5f;
    float4 pCamera = invProjection * float4(pRaster.x, pRaster.y, 0.0f, 1.0f);
    pCamera /= pCamera.w;
    
    float3 origin = (cameraToWorld * float4(0, 0, 0, 1)).xyz;
    float4 target = cameraToWorld * float4(pCamera.x, pCamera.y, pCamera.z, 1.0f);
    float3 direction = normalize(target.xyz - origin);
    
    rays[index].origin = origin;
    rays[index].direction = direction;
    rays[index].throughput = float3(1.0f, 1.0f, 1.0f);
    rays[index].tMax = 1e30f;
    rays[index].active = true;
}

kernel void intersect_rays(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    constant uint2 &resolution [[buffer(2)]],
    raytracing::instance_acceleration_structure accel [[buffer(3)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.y) return;
    uint index = id.y * resolution.x + id.x;
    
    GPU_Ray r = rays[index];
    
    raytracing::ray ray;
    ray.origin = r.origin;
    ray.direction = r.direction;
    ray.min_distance = 0.001f;
    ray.max_distance = r.tMax;
    
    raytracing::intersector<raytracing::triangle_data, raytracing::instancing> inter;
    typename raytracing::intersector<raytracing::triangle_data, raytracing::instancing>::result_type result;
    
    result = inter.intersect(ray, accel);
    
    GPU_Intersection hit;
    if (result.type == raytracing::intersection_type::none) {
        hit.materialIndex = -1;
    } else {
        hit.materialIndex = (int)result.instance_id; // Temporary: we use instance_id to find GPU_InstanceData
        hit.primitiveIndex = result.primitive_id;
        hit.barycentrics = result.triangle_barycentric_coord;
        hit.distance = result.distance;
        hit.p = ray.origin + ray.direction * result.distance;
    }
    hits[index] = hit;
}

kernel void shade_surface(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    constant uint2 &resolution [[buffer(3)]],
    device packed_float3 *vertices [[buffer(4)]],
    device uint *indices [[buffer(5)]],
    constant uint &sampleIndex [[buffer(6)]],
    device GPU_Light *lights [[buffer(7)]],
    constant uint &lightCount [[buffer(8)]],
    device GPU_Material *materials [[buffer(9)]],
    raytracing::instance_acceleration_structure accel [[buffer(10)]],
    device GPU_InstanceData *instanceData [[buffer(11)]],
    device float2 *uvs [[buffer(12)]],
    array<texture2d<float>, 128> textures [[texture(0)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.y) return;
    uint index = id.y * resolution.x + id.x;
    
    GPU_Ray ray = rays[index];
    if (!ray.active) return;
    
    GPU_Intersection hit = hits[index];
    if (hit.materialIndex < 0) {
        float3 color = float3(0.0f);
        bool hasInfinite = false;
        
        for (uint i = 0; i < lightCount; ++i) {
            GPU_Light light = lights[i];
            if (light.type == 2) {
                color += light.color;
                hasInfinite = true;
            }
        }
        
        if (!hasInfinite) {
            // Gradient background fallback
            float3 d = ray.direction;
            float t = 0.5f * (d.y + 1.0f);
            color = (1.0f - t) * float3(1.0f, 1.0f, 1.0f) + t * float3(0.5f, 0.7f, 1.0f);
        }
        
        // Background color should also be affected by throughput from previous mirror bounces
        pixels[index].color += float4(color * ray.throughput, 1.0f);
        
        rays[index].active = false;
        return;
    }
    
    // Link back to geometry and material via instanceData
    GPU_InstanceData inst = instanceData[hit.materialIndex];
    
    // Compute geometric normal using offsets
    uint i0 = indices[inst.indexOffset + hit.primitiveIndex * 3];
    uint i1 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 1];
    uint i2 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 2];
    
    float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
    float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
    float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;
    
    float3 cp = cross(p1 - p0, p2 - p0);
    float3 n = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0, 1, 0);
    
    float2 uv0 = uvs[inst.vertexOffset + i0];
    float2 uv1 = uvs[inst.vertexOffset + i1];
    float2 uv2 = uvs[inst.vertexOffset + i2];
    float b_u = hit.barycentrics.x;
    float b_v = hit.barycentrics.y;
    float b_w = 1.0f - b_u - b_v;
    float2 hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;
    
    // Shading
    GPU_Material mat = materials[inst.materialIndex];
    float3 throughput = ray.throughput;
    
    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0) {
        constexpr sampler textureSampler(mag_filter::linear, min_filter::linear, mip_filter::linear, address::repeat);
        float4 texColor = textures[mat.albedoTexIndex].sample(textureSampler, hit_uv);
        albedo = texColor.rgb;
    }
    
    if (mat.type == 1) { // Mirror
        float3 wo = -ray.direction;
        float3 wi = reflect(-wo, n);
        
        rays[index].origin = hit.p + n * 0.005f;
        rays[index].direction = wi;
        rays[index].throughput *= albedo;
        // Ray stays active
    } else { // Matte (Diffuse)
        float3 radiance = float3(0, 0, 0);
        
        for (uint i = 0; i < lightCount; ++i) {
            GPU_Light light = lights[i];
            float3 L;
            float3 Li;
            float dist;
            
            if (light.type == 2) { // Infinite / Ambient Approximation
                // Scale by 0.25 to approximate an average HDRI environment map irradiance 
                // instead of a uniformly blinding 1.0 white sky
                radiance += albedo * light.color * 0.25f;
                continue;
            } else if (light.type == 0) { // Point
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
            } else { // Distant
                L = normalize(light.direction);
                Li = light.color;
                dist = 1000.0f;
            }
            
            // Shadow Ray
            raytracing::ray shadowRay;
            shadowRay.origin = hit.p + n * 0.005f;
            shadowRay.direction = L;
            shadowRay.min_distance = 0.0f;
            shadowRay.max_distance = dist - 0.002f;
            
            raytracing::intersector<raytracing::triangle_data, raytracing::instancing> inter;
            typename raytracing::intersector<raytracing::triangle_data, raytracing::instancing>::result_type result;
            result = inter.intersect(shadowRay, accel);
            
            if (result.type == raytracing::intersection_type::none) {
                float cosTheta = max(0.0f, dot(n, L));
                radiance += albedo * Li * cosTheta * (1.0f / M_PI_F);
            }
        }
        
        pixels[index].color += float4(radiance * throughput, 1.0f);
        rays[index].active = false;
    }
}
