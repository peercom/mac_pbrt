#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

inline float sqr(float x) { return x * x; }
inline float cosTheta(float3 w) { return w.z; }
inline float cos2Theta(float3 w) { return w.z * w.z; }
inline float absCosTheta(float3 w) { return abs(w.z); }
inline float sin2Theta(float3 w) { return max(0.0f, 1.0f - cos2Theta(w)); }
inline float sinTheta(float3 w) { return sqrt(sin2Theta(w)); }
inline float tanTheta(float3 w) { return sinTheta(w) / cosTheta(w); }
inline float tan2Theta(float3 w) { return sin2Theta(w) / cos2Theta(w); }
inline float cosPhi(float3 w) {
    float sint = sinTheta(w);
    return (sint == 0.0f) ? 1.0f : clamp(w.x / sint, -1.0f, 1.0f);
}
inline float sinPhi(float3 w) {
    float sint = sinTheta(w);
    return (sint == 0.0f) ? 0.0f : clamp(w.y / sint, -1.0f, 1.0f);
}

inline float3 fresnel_conductor(float cosThetaI, float3 etaI, float3 etaT, float3 k) {
    cosThetaI = clamp(cosThetaI, -1.0f, 1.0f);
    float3 eta = etaT / etaI;
    float3 etak = k / etaI;
    
    float cosThetaI2 = cosThetaI * cosThetaI;
    float sinThetaI2 = max(0.0f, 1.0f - cosThetaI2);
    float sinThetaI4 = sinThetaI2 * sinThetaI2;
    
    float3 eta2 = eta * eta;
    float3 etak2 = etak * etak;
    
    float3 t0 = eta2 - etak2 - sinThetaI2;
    float3 a2plusb2 = sqrt(t0 * t0 + 4.0f * eta2 * etak2);
    float3 t1 = a2plusb2 + cosThetaI2;
    float3 a = sqrt(0.5f * (a2plusb2 + t0));
    float3 t2 = 2.0f * cosThetaI * a;
    float3 rs = (t1 - t2) / (t1 + t2);
    
    float3 t3 = cosThetaI2 * a2plusb2 + sinThetaI4;
    float3 t4 = t2 * sinThetaI2;
    float3 rp = rs * (t3 - t4) / (t3 + t4);
    
    return 0.5f * (rp + rs);
}

inline float fresnel_dielectric(float cosThetaI, float etaI, float etaT) {
    cosThetaI = clamp(cosThetaI, -1.0f, 1.0f);
    bool entering = cosThetaI > 0.0f;
    if (!entering) {
        float tmp = etaI; etaI = etaT; etaT = tmp;
        cosThetaI = abs(cosThetaI);
    }
    float sinThetaI = sqrt(max(0.0f, 1.0f - cosThetaI * cosThetaI));
    float sinThetaT = etaI / etaT * sinThetaI;
    if (sinThetaT >= 1.0f) return 1.0f;
    
    float cosThetaT = sqrt(max(0.0f, 1.0f - sinThetaT * sinThetaT));
    float rParl = ((etaT * cosThetaI) - (etaI * cosThetaT)) / ((etaT * cosThetaI) + (etaI * cosThetaT));
    float rPerp = ((etaI * cosThetaI) - (etaT * cosThetaT)) / ((etaI * cosThetaI) + (etaT * cosThetaT));
    return (rParl * rParl + rPerp * rPerp) / 2.0f;
}

inline float trowbridge_reitz_D(float3 wh, float alphax, float alphay) {
    float tan2T = tan2Theta(wh);
    if (isinf(tan2T) || isnan(tan2T)) return 0.0f;
    float cos4T = sqr(cos2Theta(wh));
    float e = (sqr(cosPhi(wh) / alphax) + sqr(sinPhi(wh) / alphay)) * tan2T;
    return 1.0f / (M_PI_F * alphax * alphay * cos4T * sqr(1.0f + e));
}

inline float trowbridge_reitz_lambda(float3 w, float alphax, float alphay) {
    float absTanT = abs(tanTheta(w));
    if (isinf(absTanT)) return 0.0f;
    float alpha = sqrt(sqr(cosPhi(w) * alphax) + sqr(sinPhi(w) * alphay));
    float alpha2Tan2 = sqr(alpha * absTanT);
    return (-1.0f + sqrt(1.0f + alpha2Tan2)) / 2.0f;
}

inline float trowbridge_reitz_G(float3 wo, float3 wi, float alphax, float alphay) {
    return 1.0f / (1.0f + trowbridge_reitz_lambda(wo, alphax, alphay) + trowbridge_reitz_lambda(wi, alphax, alphay));
}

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
    
    // Use rasterToCamera with pixel coordinates + jitter for anti-aliasing
    float2 jitter = float2(
        fract(sin(dot(float2(id.x, id.y) + sampleIndex, float2(12.9898f, 78.233f))) * 43758.5453f) - 0.5f,
        fract(cos(dot(float2(id.y, id.x) - sampleIndex, float2(4.898f, 7.23f))) * 23421.631f) - 0.5f
    );
    float2 pRaster = float2(id.x, id.y) + 0.5f + jitter;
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
    device packed_float3 *normals [[buffer(13)]],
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
        float3 addedLight = color * ray.throughput;
        if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
            !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
            // Clamp to prevent fireflies / overexposure from exploding throughputs
            addedLight = clamp(addedLight, float3(0.0f), float3(10.0f));
            pixels[index].color += float4(addedLight, 1.0f);
        }
        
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
    float3 geom_n = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0, 1, 0);
    
    float2 uv0 = uvs[inst.vertexOffset + i0];
    float2 uv1 = uvs[inst.vertexOffset + i1];
    float2 uv2 = uvs[inst.vertexOffset + i2];
    float b_u = hit.barycentrics.x;
    float b_v = hit.barycentrics.y;
    float b_w = 1.0f - b_u - b_v;
    float2 hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;
    
    float3 n0 = normals[inst.vertexOffset + i0];
    float3 n1 = normals[inst.vertexOffset + i1];
    float3 n2 = normals[inst.vertexOffset + i2];
    float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
    float len_n_obj = length(n_obj);
    if (len_n_obj > 0.0f) n_obj /= len_n_obj;
    else n_obj = float3(0, 1, 0);
    
    float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
    float3 n = normalize(normalMatrix * n_obj);
    if (length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
    if (dot(n, geom_n) < 0.0f) { n = -n; }
    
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
    } else if (mat.type == 2) { // Glass
        float3 wo = -ray.direction;
        bool entering = dot(wo, n) > 0.0f;
        float etaI = entering ? 1.0f : mat.eta.x;
        float etaT = entering ? mat.eta.x : 1.0f;
        float3 n_face = entering ? n : -n;
        
        float cosThetaIVal = dot(wo, n_face);
        float sin2ThetaI = max(0.0f, 1.0f - cosThetaIVal * cosThetaIVal);
        float eta = etaI / etaT;
        float sin2ThetaT = eta * eta * sin2ThetaI;
        
        float F = fresnel_dielectric(cosThetaIVal, 1.0f, mat.eta.x);
        
        float rnd = fract(sin(dot(hit.p.xy, float2(12.9898f, 78.233f))) * 43758.5453f + (float)sampleIndex * 0.17f);
        
        if (sin2ThetaT >= 1.0f || rnd < F) {
            float3 wi = reflect(-wo, n_face);
            rays[index].origin = hit.p + n_face * 0.005f;
            rays[index].direction = wi;
            // CPU Mirror reflection doesn't tint with Kt, uses Kr (currently Kr is stored in albedo if it's a mirror, but here glass Kt is stored in albedo). 
            // In a full PBRT implementation Glass has Kt and Kr. Here we approximate by leaving throughput unmodified for reflection (or you could multiply by a Kr if passed).
            // Actually, we must multiply by F to conserve energy if we were splitting rays, but since we roulette, the expected value already accounts for it if we divide by the PDF.
            // Since our PDF is exactly F for reflection and 1-F for transmission, the F's cancel out! 
            // So we just keep throughput as is for reflection.
        } else {
            float cosThetaT = sqrt(1.0f - sin2ThetaT);
            float3 wi = eta * -wo + (eta * cosThetaIVal - cosThetaT) * n_face;
            rays[index].origin = hit.p - n_face * 0.005f;
            rays[index].direction = wi;
            // For transmission, we must multiply by the albedo (Kt).
            // In CPU we also divided by abs(wi.z) because of solid angle compression, but here we keep it simple.
            rays[index].throughput *= albedo; 
        }
        return;
    } else if (mat.type == 3) { // Metal
        float3 ss = (abs(n.x) > 0.1f) ? normalize(cross(n, float3(0, 1, 0))) : normalize(cross(n, float3(1, 0, 0)));
        float3 ts = cross(n, ss);
        
        float alphax = max(0.001f, mat.roughness.x);
        float alphay = max(0.001f, mat.roughness.y);
        
        float3 wo = -ray.direction;
        float3 wo_l = float3(dot(wo, ss), dot(wo, ts), dot(wo, n));
        
        // Direct Lighting (Shadow Rays)
        float3 radiance = float3(0, 0, 0);
        for (uint i = 0; i < lightCount; ++i) {
            GPU_Light light = lights[i];
            float3 L;
            float3 Li;
            float dist;
            
            if (light.type == 2) {
                radiance += light.color * 0.25f; // Ambient approximation
                continue;
            } else if (light.type == 0) {
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
            } else {
                L = normalize(light.direction);
                Li = light.color;
                dist = 1000.0f;
            }
            
            raytracing::ray shadowRay;
            shadowRay.origin = hit.p + n * 0.005f;
            shadowRay.direction = L;
            shadowRay.min_distance = 0.0f;
            shadowRay.max_distance = dist - 0.002f;
            
            raytracing::intersector<raytracing::triangle_data, raytracing::instancing> inter;
            typename raytracing::intersector<raytracing::triangle_data, raytracing::instancing>::result_type result;
            result = inter.intersect(shadowRay, accel);
            
            if (result.type == raytracing::intersection_type::none) {
                float3 wi = L;
                float3 wi_l = float3(dot(wi, ss), dot(wi, ts), dot(wi, n));
                if (wo_l.z * wi_l.z > 0.0f) {
                    float3 wh_l = wo_l + wi_l;
                    if (wh_l.x != 0.0f || wh_l.y != 0.0f || wh_l.z != 0.0f) {
                        wh_l = normalize(wh_l);
                        if (wh_l.z < 0.0f) wh_l = -wh_l;
                        
                        float3 F_light = fresnel_conductor(abs(dot(wi_l, wh_l)), float3(1.0f), mat.eta, mat.k);
                        float D_light = trowbridge_reitz_D(wh_l, alphax, alphay);
                        float G_light = trowbridge_reitz_G(wo_l, wi_l, alphax, alphay);
                        float3 f_light = F_light * D_light * G_light / (4.0f * abs(wi_l.z) * abs(wo_l.z));
                        
                        float cosTheta = max(0.0f, dot(n, wi));
                        radiance += Li * f_light * cosTheta;
                    }
                }
            }
        }
        float3 addedLight = radiance * throughput;
        if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
            !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
            addedLight = clamp(addedLight, float3(0.0f), float3(10.0f));
            pixels[index].color += float4(addedLight, 1.0f);
        }
        
        // Indirect Lighting (Bounce)
        float rnd1 = fract(sin(dot(hit.p.xy, float2(12.9898f, 78.233f))) * 43758.5453f + (float)sampleIndex * 0.1f);
        float rnd2 = fract(cos(dot(hit.p.yz, float2(4.898f, 7.23f))) * 23421.631f + (float)sampleIndex * 0.13f);
        
        float phi = 2.0f * M_PI_F * rnd2;
        float tanTheta2 = alphax * alphax * rnd1 / (1.0f - rnd1);
        float ct = 1.0f / sqrt(1.0f + tanTheta2);
        float st = sqrt(max(0.0f, 1.0f - ct * ct));
        
        float3 wh_l = float3(st * cos(phi), st * sin(phi), ct);
        if (wo_l.z * wh_l.z < 0.0f) wh_l = -wh_l;
        
        float3 wi_l = -wo_l + 2.0f * dot(wo_l, wh_l) * wh_l;
        if (wo_l.z * wi_l.z <= 0.0f) {
            rays[index].active = false;
            return;
        }
        
        float3 wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * n);
        
        float3 F_bounce = fresnel_conductor(abs(dot(wi_l, wh_l)), float3(1.0f), mat.eta, mat.k);
        float D_bounce = trowbridge_reitz_D(wh_l, alphax, alphay);
        float G_bounce = trowbridge_reitz_G(wo_l, wi_l, alphax, alphay);
        
        float pdf = D_bounce * abs(wh_l.z) / (4.0f * dot(wo_l, wh_l));
        if (pdf <= 0.0f || isnan(pdf) || isinf(pdf)) {
            rays[index].active = false;
            return;
        }
        
        float3 f_bounce = F_bounce * D_bounce * G_bounce / (4.0f * abs(wi_l.z) * abs(wo_l.z));
        
        rays[index].origin = hit.p + n * 0.005f;
        rays[index].direction = wi;
        rays[index].throughput *= f_bounce * absCosTheta(wi_l) / pdf;
        return;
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
        
        float3 addedLight = radiance * throughput;
        if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
            !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
            addedLight = clamp(addedLight, float3(0.0f), float3(10.0f));
            pixels[index].color += float4(addedLight, 1.0f);
        }
        rays[index].active = false;
    }
}
