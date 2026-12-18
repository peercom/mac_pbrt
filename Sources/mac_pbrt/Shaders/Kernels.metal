#include <metal_stdlib>
#include "ShaderTypes.h"
#include "CIETables.metalh"

using namespace metal;

// Helper blocks live in focused .metalh includes and are included at the same
// points they originally occupied, so declaration order stays compiler-visible:
// - KernelsCore: spectra, samplers, camera math, RNG, BSDF primitives.
// - KernelsLightMediaBDPT: light sampling, medium transport, BDPT MIS helpers.
// - KernelsNormals: bump/normal-map frame helpers for surface shaders.
// - KernelsLayeredBSDF: coated/layered random-walk BSDF helpers.
// - KernelsMeasuredBRDF: measured BRDF lookup/sample helpers.
// - KernelsSPPMBDPTHelpers: SPPM material, BSDF, medium, and visible-point helpers.

// Verify struct sizes match between Metal and Swift
static_assert(sizeof(GPU_Intersection) == 64, "GPU_Intersection size mismatch");
static_assert(sizeof(GPU_Material) == 416, "GPU_Material size mismatch");
static_assert(sizeof(GPU_ShadeFrame) == 192, "GPU_ShadeFrame size mismatch");
static_assert(sizeof(GPU_Ray) == 192, "GPU_Ray size mismatch");
static_assert(sizeof(GPU_ShadowRay) == 144, "GPU_ShadowRay size mismatch");
static_assert(sizeof(GPU_SPPMVisiblePoint) == 256, "GPU_SPPMVisiblePoint size mismatch");

#include "KernelsCore.metalh"

kernel void generate_rays(
    device GPU_Ray *rays                    [[buffer(0)]],
    constant uint2 &resolution              [[buffer(1)]],
    constant uint &sampleIndex              [[buffer(2)]],
    constant GPU_Camera &camera             [[buffer(3)]],
    constant int &initialMediumIndex        [[buffer(4)]],
    constant GPU_FilterConfig &filterConfig [[buffer(5)]],
    device float *filterMarginalCDF         [[buffer(6)]],
    device float *filterConditionalCDF      [[buffer(7)]],
    device const float *filterCellWeights   [[buffer(8)]],
    device float *pixelFilterWeights        [[buffer(9)]],
    device const float *lensData            [[buffer(10)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.y) return;

    uint index = id.y * resolution.x + id.x;
    // PBRT v4 FilterSampler: offsets are drawn from |f| and the sample carries
    // the signed weight f / pdf, which is not 1 for filters with negative lobes.
    float filterWeight = 1.0f;

    RNG rng;
    // We want a unique sequence for each pixel. We keep the state per-pixel and advance it based on the sample index.
    init_rng(&rng,
             uint64_t(index) ^ uint64_t(camera.rngSeed),
             uint64_t(sampleIndex) * 3812497ULL + uint64_t(camera.rngSeed) * 1442695040888963407ULL);

    // PBRT's default zsobol sampler gives the camera dimensions low-discrepancy
    // structure. Use the same deterministic helper as the BDPT path here so
    // wavelength, filter, and lens dimensions follow the selected sampler policy.
    float wavelengthBase = ((camera.renderOptions & GPU_RENDER_OPTION_DISABLE_WAVELENGTH_JITTER) != 0u)
        ? 0.5f
        : bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                          GPU_CAMERA_WAVELENGTH_SAMPLE_DIM, camera.rngSeed);

    float2 jitter = float2(0.0f);
    if ((camera.renderOptions & GPU_RENDER_OPTION_DISABLE_PIXEL_JITTER) == 0u) {
        float2 u = float2(
            bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                            GPU_CAMERA_FILTER_SAMPLE_DIM_X, camera.rngSeed),
            bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                            GPU_CAMERA_FILTER_SAMPLE_DIM_Y, camera.rngSeed));
        Sample2DResult fs = samplePiecewiseConstant2D(
            filterMarginalCDF,   filterConfig.gridN,
            filterConditionalCDF, filterConfig.gridN,
            u);
        // fs.value is in [0,1]²; map to [-radius, radius]²
        jitter = float2(
            filterConfig.radiusX * (2.0f * fs.value.x - 1.0f),
            filterConfig.radiusY * (2.0f * fs.value.y - 1.0f));
        int cellX = clamp(int(fs.value.x * float(filterConfig.gridN)), 0, filterConfig.gridN - 1);
        int cellY = clamp(int(fs.value.y * float(filterConfig.gridN)), 0, filterConfig.gridN - 1);
        filterWeight = filterCellWeights[cellY * filterConfig.gridN + cellX];
    }
    pixelFilterWeights[index] = filterWeight;
    float2 pRaster = float2(id.x + camera.rasterOffset.x,
                            id.y + camera.rasterOffset.y) + 0.5f + jitter;
    
    float3 originCamera = float3(0.0f, 0.0f, 0.0f);
    float3 dirCamera;
    // pbrt-v4 CameraRay::weight. A ray the lens blocks still counts as a (black) sample.
    float cameraRayWeight = 1.0f;
    
    if (camera.type == 0) {
        // Perspective
        float4 pCamera = camera.rasterToCamera * float4(pRaster.x, pRaster.y, 0.0f, 1.0f);
        pCamera /= pCamera.w;
        dirCamera = normalize(pCamera.xyz);
        
        if (camera.lensRadius > 0.0f) {
            float2 uLens = float2(
                bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                                GPU_CAMERA_LENS_SAMPLE_DIM_X, camera.rngSeed),
                bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                                GPU_CAMERA_LENS_SAMPLE_DIM_Y, camera.rngSeed));
            float2 pLens = camera.lensRadius * sample_concentric_disk(uLens);
            float ft = camera.focalDistance / dirCamera.z;
            float3 pFocus = originCamera + dirCamera * ft;
            originCamera = float3(pLens.x, pLens.y, 0.0f);
            dirCamera = normalize(pFocus - originCamera);
        }
    } else if (camera.type == 1) {
        // Orthographic
        float4 pCamera = camera.rasterToCamera * float4(pRaster.x, pRaster.y, 0.0f, 1.0f);
        originCamera = pCamera.xyz;
        dirCamera = float3(0.0f, 0.0f, 1.0f);
        // pbrt-v4 OrthographicCamera::GenerateRay depth of field: the ray starts on the
        // lens and aims at the film point's projection onto the plane of focus.
        if (camera.lensRadius > 0.0f) {
            float2 uLens = float2(
                bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                                GPU_CAMERA_LENS_SAMPLE_DIM_X, camera.rngSeed),
                bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                                GPU_CAMERA_LENS_SAMPLE_DIM_Y, camera.rngSeed));
            float2 pLens = camera.lensRadius * sample_concentric_disk(uLens);
            float3 pFocus = originCamera + dirCamera * camera.focalDistance;
            originCamera = float3(pLens.x, pLens.y, 0.0f);
            dirCamera = normalize(pFocus - originCamera);
        }
    } else if (camera.type == 2) {
        // Spherical
        float theta = M_PI_F * pRaster.y / float(max(1u, camera.fullResolution.y));
        float phi = 2.0f * M_PI_F * pRaster.x / float(max(1u, camera.fullResolution.x));
        float cosTheta, cosPhi;
        float sinTheta = sincos(theta, cosTheta);
        float sinPhi = sincos(phi, cosPhi);
        dirCamera = float3(sinTheta * cosPhi, cosTheta, sinTheta * sinPhi);
    } else if (camera.type == 3) {
        float3 d = camera_equal_area_square_to_sphere(float2(pRaster.x / float(max(1u, camera.fullResolution.x)),
                                                             pRaster.y / float(max(1u, camera.fullResolution.y))));
        dirCamera = float3(d.x, d.z, d.y);
    } else if (camera.type == 4) {
        // Realistic: trace the ray from the film through the lens elements.
        float2 uLens = float2(
            bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                            GPU_CAMERA_LENS_SAMPLE_DIM_X, camera.rngSeed),
            bdpt_sampler_1d(camera.renderOptions, &rng, sampleIndex, index,
                            GPU_CAMERA_LENS_SAMPLE_DIM_Y, camera.rngSeed));
        dirCamera = float3(0.0f, 0.0f, 1.0f);
        cameraRayWeight = realistic_camera_generate_ray(lensData, camera, pRaster, uLens,
                                                        originCamera, dirCamera);
    } else {
        dirCamera = float3(0.0f, 0.0f, 1.0f);
    }
    // A perspective stand-in for a realistic camera carries the lens's on-axis weight.
    if (camera.type != 4) cameraRayWeight *= camera.rayWeight;
    
    float3 origin = (camera.cameraToWorld * float4(originCamera, 1.0f)).xyz;
    float3 direction = normalize((camera.cameraToWorld * float4(dirCamera, 0.0f)).xyz);
    
    // PBRT-like visible wavelength packet sampling.
    GPU_SampledWavelengths wav = sample_visible_wavelength_packet(wavelengthBase);

    rays[index].origin = origin;
    rays[index].direction = direction;
    rays[index].prevSurfacePoint = origin;
    rays[index].throughput = GPU_SampledSpectrum { float4(cameraRayWeight) };
    rays[index].tMax = 1e30f;
    rays[index].active = cameraRayWeight > 0.0f;
    rays[index].anyNonSpecularBounces = false;
    rays[index].lastSpecularBounce = 1;
    rays[index].mediumIndex = initialMediumIndex;
    rays[index].prevSurfaceNormal = float3(0.0f);
    rays[index].prevRU = float4(1.0f);
    rays[index].prevRL = float4(1.0f);
    rays[index].etaScale = 1.0f;
    rays[index].lambda = wav;
    rays[index].renderOptions = camera.renderOptions;
    rays[index].rngSeed = camera.rngSeed;
}

#include "KernelsLightMediaBDPT.metalh"

inline bool is_delta_light_type(int lightType) {
    return lightType == 0 || lightType == 1 || lightType == 3 || lightType == 4 || lightType == 5;
}

kernel void intersect_rays(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    constant uint2 &resolution [[buffer(2)]],
    raytracing::instance_acceleration_structure accel [[buffer(3)]],
    device packed_float3 *vertices [[buffer(4)]],
    device uint *indices [[buffer(5)]],
    device GPU_AnalyticShape *analyticShapes [[buffer(6)]],
    constant uint &numAnalyticShapes [[buffer(7)]],
    device GPU_InstanceData *instanceData [[buffer(8)]],
    device GPU_Material *materials [[buffer(9)]],
    device float2 *uvs [[buffer(12)]],
    array<texture2d<float>, 127> textures [[texture(0)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.y) return;
    uint index = id.y * resolution.x + id.x;

    GPU_Ray r = rays[index];

    raytracing::ray ray;
    ray.origin = r.origin;
    ray.direction = r.direction;
    ray.min_distance = 1e-4f * gpu_ray_epsilon_scale(r.renderOptions);
    ray.max_distance = r.tMax;

    raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
    q.reset(ray, accel, 0xFF);

    float bestAnalyticT = -1.0f;
    float2 bestAnalyticUV = float2(0.0f);
    float3 bestAnalyticN = float3(0.0f);
    float3 bestCurveTangent = float3(0.0f);
    uint bestQuadricFrame = 0u;

    while (q.next()) {
        if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
            // Alpha cutout test
            uint instId = q.get_candidate_instance_id();
            GPU_InstanceData inst = instanceData[instId];
            int matIdx = inst.materialIndex;
            if (matIdx >= 0) {
                GPU_Material mat = materials[matIdx];
                if (mat.alphaTexIndex >= 0 && mat.alphaTexIndex < 127 && (inst.vertexOffset & 0x80000000) == 0) {
                    uint primId = q.get_candidate_primitive_id();
                    float2 bary = q.get_candidate_triangle_barycentric_coord();
                    uint i0 = indices[inst.indexOffset + primId * 3];
                    uint i1 = indices[inst.indexOffset + primId * 3 + 1];
                    uint i2 = indices[inst.indexOffset + primId * 3 + 2];
                    float2 uv0 = uvs[inst.vertexOffset + i0];
                    float2 uv1 = uvs[inst.vertexOffset + i1];
                    float2 uv2 = uvs[inst.vertexOffset + i2];
                    apply_default_triangle_uv(uv0, uv1, uv2);
                    float b_w = 1.0f - bary.x - bary.y;
                    float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                    float alphaVal = material_alpha_value(mat, textures, 127, hitUV, ray.origin + ray.direction * q.get_candidate_triangle_distance());
                    if (alpha_test_rejects(alphaVal, ray.origin, ray.direction)) {
                        continue; // Skip this intersection (stochastic alpha test)
                    }
                }
            }
            q.commit_triangle_intersection();
        } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
            float minD = q.get_ray_min_distance();
            float maxD = q.get_committed_distance();
            float tHit;
            float2 uv;
            float3 localN;
            float3 curveTangent;
            uint quadricFrame;
            if (analytic_intersection_alpha(ray, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, materials, textures, minD, maxD, tHit, uv, localN, curveTangent, quadricFrame)) {
                bestAnalyticT = tHit;
                bestAnalyticUV = uv;
                bestAnalyticN = localN;
                bestCurveTangent = curveTangent;
                bestQuadricFrame = quadricFrame;
                q.commit_bounding_box_intersection(tHit);
            }
        }
    }
    
    GPU_Intersection hit;
    hit.materialOverrideIndex = -1;
    if (q.get_committed_intersection_type() == raytracing::intersection_type::none) {
        hit.materialIndex = -1;
    } else {
        hit.materialIndex = (int)q.get_committed_user_instance_id();
        hit.primitiveIndex = q.get_committed_primitive_id();
        hit.distance = q.get_committed_distance();
        hit.p = ray.origin + ray.direction * hit.distance;

        if (q.get_committed_intersection_type() == raytracing::intersection_type::triangle) {
            hit.barycentrics = q.get_committed_triangle_barycentric_coord();
            // A mix material's textured `amount` is looked up at the hit's uv before the
            // shade kernels interpolate it, so supply it here for those hits.
            hit.uv = float2(0.0f);
            GPU_InstanceData hitInst = instanceData[hit.materialIndex];
            hit.p = triangle_hit_point(hitInst, indices, vertices, uint(hit.primitiveIndex), hit.barycentrics, hit.p);
            if (hitInst.materialIndex >= 0 && materials[hitInst.materialIndex].type == 9) {
                uint mi0 = indices[hitInst.indexOffset + hit.primitiveIndex * 3];
                uint mi1 = indices[hitInst.indexOffset + hit.primitiveIndex * 3 + 1];
                uint mi2 = indices[hitInst.indexOffset + hit.primitiveIndex * 3 + 2];
                float2 muv0 = uvs[hitInst.vertexOffset + mi0];
                float2 muv1 = uvs[hitInst.vertexOffset + mi1];
                float2 muv2 = uvs[hitInst.vertexOffset + mi2];
                apply_default_triangle_uv(muv0, muv1, muv2);
                hit.uv = (1.0f - hit.barycentrics.x - hit.barycentrics.y) * muv0 +
                         hit.barycentrics.x * muv1 + hit.barycentrics.y * muv2;
            }
        } else {
            // Restore payload locally evaluated during commit phase.
            // Curve hits carry their tangent (see encode_unit_vector_oct).
            hit.barycentrics = encode_analytic_hit_tangent(bestCurveTangent, bestAnalyticUV);
            hit.uv = bestAnalyticUV;
            hit.n = bestAnalyticN;
            hit.p = analytic_refined_hit_point(hit.p, uint(hit.materialIndex), uint(hit.primitiveIndex),
                                               instanceData, analyticShapes, numAnalyticShapes);
            // Quadric dpdu/dpdv lengths for bump and normal mapping (see pack_quadric_frame).
            hit.materialOverrideIndex = int(bestQuadricFrame);
        }
    }
    hits[index] = hit;
}

kernel void compact_active_rays(
    device GPU_Ray *rays [[buffer(0)]],
    constant uint2 &resolution [[buffer(1)]],
    device uint *activeRayIndices [[buffer(2)]],
    device atomic_uint *activeRayCount [[buffer(3)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.y) return;
    uint index = id.y * resolution.x + id.x;
    if (rays[index].active) {
        uint outIndex = atomic_fetch_add_explicit(&activeRayCount[0], 1u, memory_order_relaxed);
        activeRayIndices[outIndex] = index;
    }
}

kernel void intersect_rays_queued(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device uint *activeRayIndices [[buffer(2)]],
    device atomic_uint *activeRayCount [[buffer(3)]],
    constant uint &activeRayQueueCapacity [[buffer(4)]],
    raytracing::instance_acceleration_structure accel [[buffer(5)]],
    device GPU_AnalyticShape *analyticShapes [[buffer(6)]],
    constant uint &numAnalyticShapes [[buffer(7)]],
    device GPU_InstanceData *instanceData [[buffer(8)]],
    device GPU_Material *materials [[buffer(9)]],
    device uint *indices [[buffer(10)]],
    device float2 *uvs [[buffer(11)]],
    device packed_float3 *vertices [[buffer(12)]],
    array<texture2d<float>, 127> textures [[texture(0)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&activeRayCount[0], memory_order_relaxed);
    if (tid >= activeRayQueueCapacity) return;
    if (tid >= count) return;
    uint index = activeRayIndices[tid];

    GPU_Ray r = rays[index];

    raytracing::ray ray;
    ray.origin = r.origin;
    ray.direction = r.direction;
    ray.min_distance = 1e-4f * gpu_ray_epsilon_scale(r.renderOptions);
    ray.max_distance = r.tMax;

    raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
    q.reset(ray, accel, 0xFF);

    float bestAnalyticT = -1.0f;
    float2 bestAnalyticUV = float2(0.0f);
    float3 bestAnalyticN = float3(0.0f);
    float3 bestCurveTangent = float3(0.0f);
    uint bestQuadricFrame = 0u;

    while (q.next()) {
        if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
            // Alpha cutout test
            uint instId = q.get_candidate_instance_id();
            GPU_InstanceData inst = instanceData[instId];
            int matIdx = inst.materialIndex;
            if (matIdx >= 0) {
                GPU_Material mat = materials[matIdx];
                if (mat.alphaTexIndex >= 0 && mat.alphaTexIndex < 127 && (inst.vertexOffset & 0x80000000) == 0) {
                    uint primId = q.get_candidate_primitive_id();
                    float2 bary = q.get_candidate_triangle_barycentric_coord();
                    uint i0 = indices[inst.indexOffset + primId * 3];
                    uint i1 = indices[inst.indexOffset + primId * 3 + 1];
                    uint i2 = indices[inst.indexOffset + primId * 3 + 2];
                    float2 uv0 = uvs[inst.vertexOffset + i0];
                    float2 uv1 = uvs[inst.vertexOffset + i1];
                    float2 uv2 = uvs[inst.vertexOffset + i2];
                    apply_default_triangle_uv(uv0, uv1, uv2);
                    float b_w = 1.0f - bary.x - bary.y;
                    float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                    float alphaVal = material_alpha_value(mat, textures, 127, hitUV, ray.origin + ray.direction * q.get_candidate_triangle_distance());
                    if (alpha_test_rejects(alphaVal, ray.origin, ray.direction)) {
                        continue;
                    }
                }
            }
            q.commit_triangle_intersection();
        } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
            float minD = q.get_ray_min_distance();
            float maxD = q.get_committed_distance();
            float tHit;
            float2 uv;
            float3 localN;
            float3 curveTangent;
            uint quadricFrame;
            if (analytic_intersection_alpha(ray, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, materials, textures, minD, maxD, tHit, uv, localN, curveTangent, quadricFrame)) {
                bestAnalyticT = tHit;
                bestAnalyticUV = uv;
                bestAnalyticN = localN;
                bestCurveTangent = curveTangent;
                bestQuadricFrame = quadricFrame;
                q.commit_bounding_box_intersection(tHit);
            }
        }
    }

    GPU_Intersection hit;
    hit.materialOverrideIndex = -1;
    if (q.get_committed_intersection_type() == raytracing::intersection_type::none) {
        hit.materialIndex = -1;
    } else {
        hit.materialIndex = (int)q.get_committed_user_instance_id();
        hit.primitiveIndex = q.get_committed_primitive_id();
        hit.distance = q.get_committed_distance();
        hit.p = ray.origin + ray.direction * hit.distance;

        if (q.get_committed_intersection_type() == raytracing::intersection_type::triangle) {
            hit.barycentrics = q.get_committed_triangle_barycentric_coord();
            // A mix material's textured `amount` is looked up at the hit's uv before the
            // shade kernels interpolate it, so supply it here for those hits.
            hit.uv = float2(0.0f);
            GPU_InstanceData hitInst = instanceData[hit.materialIndex];
            hit.p = triangle_hit_point(hitInst, indices, vertices, uint(hit.primitiveIndex), hit.barycentrics, hit.p);
            if (hitInst.materialIndex >= 0 && materials[hitInst.materialIndex].type == 9) {
                uint mi0 = indices[hitInst.indexOffset + hit.primitiveIndex * 3];
                uint mi1 = indices[hitInst.indexOffset + hit.primitiveIndex * 3 + 1];
                uint mi2 = indices[hitInst.indexOffset + hit.primitiveIndex * 3 + 2];
                float2 muv0 = uvs[hitInst.vertexOffset + mi0];
                float2 muv1 = uvs[hitInst.vertexOffset + mi1];
                float2 muv2 = uvs[hitInst.vertexOffset + mi2];
                apply_default_triangle_uv(muv0, muv1, muv2);
                hit.uv = (1.0f - hit.barycentrics.x - hit.barycentrics.y) * muv0 +
                         hit.barycentrics.x * muv1 + hit.barycentrics.y * muv2;
            }
        } else {
            // Curve hits carry their tangent (see encode_unit_vector_oct).
            hit.barycentrics = encode_analytic_hit_tangent(bestCurveTangent, bestAnalyticUV);
            hit.uv = bestAnalyticUV;
            hit.n = bestAnalyticN;
            hit.p = analytic_refined_hit_point(hit.p, uint(hit.materialIndex), uint(hit.primitiveIndex),
                                               instanceData, analyticShapes, numAnalyticShapes);
            // Quadric dpdu/dpdv lengths for bump and normal mapping (see pack_quadric_frame).
            hit.materialOverrideIndex = int(bestQuadricFrame);
        }
    }
    hits[index] = hit;
}

kernel void handle_escaped_rays_queued(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    device uint *activeRayIndices [[buffer(3)]],
    device atomic_uint *activeRayCount [[buffer(4)]],
    device GPU_Light *lights [[buffer(5)]],
    constant uint &lightCount [[buffer(6)]],
    constant uint &activeRayQueueCapacity [[buffer(7)]],
    device float *envMapMarginalCDF [[buffer(8)]],
    device float *envMapConditionalCDF [[buffer(9)]],
    device const float *rgb2specData [[buffer(10)]],
    constant uint &pathDepth [[buffer(11)]],
    device const float *lightPMF [[buffer(12)]],
    texture2d<float> envMap [[texture(0)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&activeRayCount[0], memory_order_relaxed);
    if (tid >= activeRayQueueCapacity) return;
    if (tid >= count) return;
    uint index = activeRayIndices[tid];
    GPU_Ray ray = rays[index];
    if (!ray.active) return;

    GPU_Intersection hit = hits[index];
    if (hit.distance < 0.0f) return;    // medium scatter already queued continuation
    if (hit.materialIndex >= 0) return;

    float4 missRadianceLambda = float4(0.0f);
    bool hasInfinite = false;
    float4 r_u = max(ray.prevRU, float4(0.0f));
    float4 r_l = max(ray.prevRL, float4(0.0f));

    for (uint i = 0; i < lightCount; ++i) {
        GPU_Light light = lights[i];
        if (light.type != 2) continue;
        hasInfinite = true;

        float3 Le = float3(0.0f);
        if (light.environmentMapIndex != 0u) {
            float3 d = (light.worldToLight * float4(ray.direction, 0.0f)).xyz;
            float2 uv = equal_area_sphere_to_square(d);
            Le = sample_environment_map_nearest(envMap, lights, light, uv) * light.color;
        } else {
            Le = light.color;
        }
        if (!portal_admits_direction(light, ray.origin, ray.direction)) {
            Le = float3(0.0f);
        }

        if (pathDepth == 0u || ray.lastSpecularBounce != 0u) {
            Le /= max(1e-8f, spectrum_average(r_u));
        } else {
            // Uniform lights use BSDF sampling alone with the incomplete light PDF.
            float p_l = light.environmentMapIndex == 0u ? 0.0f :
                infinite_light_direction_pdf(lights, ray.direction, light, envMap, envMapMarginalCDF, envMapConditionalCDF, ray.prevSurfacePoint);
            float3 ctxN = ray.prevSurfaceNormal;
            float lightChoicePDF = light_pmf_for_render_options(lightPMF, lightCount, lights, ray.prevSurfacePoint, (dot(ctxN, ctxN) > 1e-8f) ? normalize(ctxN) : float3(0.0f), 0u, i, ray.renderOptions);
            p_l *= lightChoicePDF;
            float denom = max(1e-8f, spectrum_average(r_u + r_l * p_l));
            Le /= denom;
        }
        float4 leLambda = sample_light_Li_spectrum(light, Le, ray.lambda.lambda, rgb2specData);
        missRadianceLambda += ray.throughput.values * leLambda;
    }

    // PBRT-parity behavior: no infinite light -> black.
    if (!hasInfinite) {
        missRadianceLambda = float4(0.0f);
    }

    float3 addedLight = clamp_max_component(spectral_packet_to_rgb(missRadianceLambda, ray.lambda.lambda, ray.lambda.pdf, rgb2specData), rgb2specData);

    if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
        !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
        pixels[index].color += float4(addedLight, 1.0f);
    }

    rays[index].active = false;
}

kernel void handle_emissive_hits_queued(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    device uint *activeRayIndices [[buffer(3)]],
    device atomic_uint *activeRayCount [[buffer(4)]],
    device GPU_Material *materials [[buffer(5)]],
    device GPU_InstanceData *instanceData [[buffer(6)]],
    constant uint &emissiveTriangleCount [[buffer(7)]],
    constant uint &activeRayQueueCapacity [[buffer(8)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(9)]],
    device float *emissiveTriangleCDF [[buffer(10)]],
    device int *emissivePrimitiveToLightIndex [[buffer(11)]],
    constant uint &emissivePrimitiveCount [[buffer(12)]],
    device const float *rgb2specData [[buffer(13)]],
    constant uint &pathDepth [[buffer(14)]],
    device GPU_Light *lights [[buffer(15)]],
    constant uint &lightCount [[buffer(16)]],
    device const float *lightPMF [[buffer(17)]],
    device int *emissiveTriangleToAreaLightIndex [[buffer(18)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&activeRayCount[0], memory_order_relaxed);
    if (tid >= activeRayQueueCapacity) return;
    if (tid >= count) return;
    uint index = activeRayIndices[tid];
    GPU_Ray ray = rays[index];
    if (!ray.active) return;

    GPU_Intersection hit = hits[index];
    if (hit.materialIndex < 0) return;
    if (hit.distance < 0.0f) return;    // medium scatter already handled

    GPU_InstanceData inst = instanceData[hit.materialIndex];
    GPU_Material mat = materials[inst.materialIndex];

    if (length(mat.emission) > 0.0f) {
        float4 r_u = max(ray.prevRU, float4(0.0f));
        float4 r_l = max(ray.prevRL, float4(0.0f));
        float weight = 1.0f / max(1e-8f, spectrum_average(r_u));
        float3 emissionRGB = mat.emission;
        int emissiveIndex = -1;
        if (emissiveTriangleCount > 0 && (inst.vertexOffset & 0x80000000) == 0) {
            uint primGlobal = (inst.indexOffset / 3u) + hit.primitiveIndex;
            if (primGlobal < emissivePrimitiveCount) {
                emissiveIndex = emissivePrimitiveToLightIndex[primGlobal];
                if (emissiveIndex >= 0 && uint(emissiveIndex) < emissiveTriangleCount) {
                    emissionRGB = emissive_triangle_Le_rgb(emissiveTriangles[emissiveIndex], emissiveTriangles, hit.p);
                }
            }
        }
        bool hasEmissiveTriangle = (emissiveIndex >= 0 && uint(emissiveIndex) < emissiveTriangleCount);

        // Emitters without an emissive-triangle entry are either analytic area
        // lights (sphere / disk GPU_Light with texIndex < 0) or have no
        // light-sampling representation at all. Find the matching analytic
        // light from the hit geometry.
        int analyticLightIndex = -1;
        float3 analyticNormal = float3(0.0f);
        if (!hasEmissiveTriangle) {
            float bestError = 0.05f;
            for (uint li = 0u; li < lightCount; ++li) {
                GPU_Light cand = lights[li];
                if (cand.type != 6 || cand.texIndex >= 0) continue;
                float candArea = cand.coneAngles.x;
                if (candArea <= 0.0f) continue;
                float3 d = hit.p - cand.position;
                float err;
                float3 candNormal;
                if ((int)round(cand.coneAngles.y) == 1) {
                    err = analytic_sphere_light_hit_error(cand, sqrt(candArea * (1.0f / (4.0f * M_PI_F))), hit.p, candNormal);
                    candNormal *= analytic_sphere_light_hit_normal_sign(cand);
                } else {
                    float radius = sqrt(candArea * (1.0f / M_PI_F));
                    candNormal = normalize(cand.direction) * analytic_disk_light_hit_normal_sign(cand);
                    float offPlane = abs(dot(d, candNormal));
                    float inPlane = length(d - dot(d, candNormal) * candNormal);
                    err = (offPlane + max(0.0f, inPlane - radius)) / max(radius, 1e-8f);
                }
                if (err < bestError) {
                    bestError = err;
                    analyticLightIndex = int(li);
                    analyticNormal = candNormal;
                }
            }
        }

        // PBRT v4 DiffuseAreaLight::L: a one-sided emitter emits nothing from
        // its back face, on camera and specular paths too.
        if (hasEmissiveTriangle) {
            if (emissive_triangle_hit_cos_theta(emissiveTriangles[emissiveIndex], ray.direction) <= 0.0f) return;
        } else if (analyticLightIndex >= 0 && !lights[analyticLightIndex].twoSided) {
            if (dot(analyticNormal, -ray.direction) <= 0.0f) return;
        }
        if (analyticLightIndex >= 0) {
            emissionRGB *= analytic_area_light_alpha(lights[analyticLightIndex]);
        }

        if (pathDepth != 0u && ray.lastSpecularBounce == 0 && (hasEmissiveTriangle || analyticLightIndex >= 0)) {
            // Measure from the previous scattering vertex, not the ray origin:
            // the origin moves when the ray crosses a null interface.
            float3 toLight = hit.p - ray.prevSurfacePoint;
            float dist = length(toLight);
            if (dist <= 1e-6f) return;
            float3 wi = toLight / dist;
            float3 ctxN = ray.prevSurfaceNormal;
            bool hasCtxN = dot(ctxN, ctxN) > 1e-8f;

            float p_l = 0.0f;
            if (hasEmissiveTriangle) {
                GPU_EmissiveTriangle tri = emissiveTriangles[emissiveIndex];
                if (tri.area <= 1e-8f) return;
                // PDF_Li is the shape's pdf whichever side emits (pbrt-v4 Shape::PDF).
                float cosThetaLight = abs(dot(emissive_triangle_normal(tri), -wi));
                if (cosThetaLight <= 0.0f) return;

                int areaLightIndexInt = emissiveTriangleToAreaLightIndex[emissiveIndex];
                if (lightCount > 0u && areaLightIndexInt >= 0 && uint(areaLightIndexInt) < lightCount) {
                    uint areaLightIndex = uint(areaLightIndexInt);
                    GPU_Light areaLight = lights[areaLightIndex];
                    uint rangeStart = uint(max(0.0f, floor(areaLight.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(areaLight.position.y + 0.5f)));
                    if (rangeStart <= uint(emissiveIndex) && uint(emissiveIndex) < rangeEnd) {
                        float totalArea = max(areaLight.coneAngles.x, 1e-8f);
                        float triPMF = max(0.0f, tri.area / totalArea);
                        p_l = triPMF * emissive_triangle_shape_pdf_from_context(tri, ray.prevSurfacePoint, ray.prevSurfaceNormal, wi, dist);
                    }
                    float lightChoicePDF = light_pmf_for_render_options(lightPMF, lightCount, lights, ray.prevSurfacePoint, hasCtxN ? normalize(ctxN) : float3(0.0f), emissiveTriangleCount, areaLightIndex, ray.renderOptions);
                    p_l *= lightChoicePDF;
                } else {
                    float cdfHi = emissiveTriangleCDF[emissiveIndex];
                    float cdfLo = (emissiveIndex > 0) ? emissiveTriangleCDF[emissiveIndex - 1] : 0.0f;
                    float triPMF = max(0.0f, cdfHi - cdfLo);
                    float pA = triPMF / max(tri.area, 1e-8f);
                    p_l = max(0.0f, pA * dist * dist / max(cosThetaLight, 1e-8f));
                }
            } else {
                // Solid-angle pdf of sample_area_light_with_uv for this light,
                // evaluated from the previous vertex (PBRT v4 PDF_Li).
                uint areaLightIndex = uint(analyticLightIndex);
                GPU_Light areaLight = lights[areaLightIndex];
                float area = areaLight.coneAngles.x;
                bool isSphere = ((int)round(areaLight.coneAngles.y) == 1);
                float radius2 = area * (1.0f / (4.0f * M_PI_F));
                float3 toCenter = areaLight.position - ray.prevSurfacePoint;
                float distCenter2 = max(dot(toCenter, toCenter), 1e-12f);
                if (isSphere && sphere_light_seen_from_outside(distCenter2, radius2)) {
                    float sin2ThetaMax = radius2 / distCenter2;
                    float cosThetaMax = sqrt(max(0.0f, 1.0f - sin2ThetaMax));
                    float oneMinusCosThetaMax = (sin2ThetaMax < 0.00068523f) ? sin2ThetaMax * 0.5f
                                                                           : 1.0f - cosThetaMax;
                    p_l = 1.0f / max(2.0f * M_PI_F * oneMinusCosThetaMax, 1e-8f);
                } else {
                    float rawCos = dot(analyticNormal, -wi);
                    float cosThetaLight = areaLight.twoSided ? abs(rawCos) : max(0.0f, rawCos);
                    if (cosThetaLight <= 0.0f) return;
                    p_l = max(0.0f, (dist * dist) / max(cosThetaLight * area, 1e-8f));
                }
                float lightChoicePDF = light_pmf_for_render_options(lightPMF, lightCount, lights, ray.prevSurfacePoint, hasCtxN ? normalize(ctxN) : float3(0.0f), emissiveTriangleCount, areaLightIndex, ray.renderOptions);
                p_l *= lightChoicePDF;
            }
            float denom = max(1e-8f, spectrum_average(r_u + r_l * p_l));
            weight = 1.0f / denom;
        }

        float4 emitLambda = hasEmissiveTriangle
            ? sample_emissive_triangle_Le_spectral(emissiveTriangles[emissiveIndex],
                                                   emissionRGB,
                                                   ray.lambda.lambda,
                                                   rgb2specData)
            : (analyticLightIndex >= 0
                // Analytic sphere / disk emitter: use the light's own spectrum so a
                // blackbody emitter looks the same when hit as when sampled.
                ? sample_light_Li_spectrum(lights[analyticLightIndex], emissionRGB, ray.lambda.lambda, rgb2specData)
                : sample_rgb_illuminant_spectrum_runtime(emissionRGB, ray.lambda.lambda, rgb2specData));
        float4 contribLambda = ray.throughput.values * emitLambda * weight;
        float3 addedLight = clamp_max_component(spectral_packet_to_rgb(contribLambda, ray.lambda.lambda, ray.lambda.pdf, rgb2specData), rgb2specData);
        if (!isnan(addedLight.x) && !isinf(addedLight.x) &&
            !isnan(addedLight.y) && !isinf(addedLight.y) &&
            !isnan(addedLight.z) && !isinf(addedLight.z)) {
            pixels[index].color += float4(addedLight, 1.0f);
        }
    }
}

// ARCHITECTURE NOTE: SOA Execution Queues
// To avoid massive warp divergence and register pressure from a monolithic shade_surface kernel,
// this kernel acts as a distributor. It takes the Array of Structures (AOS) ray/hit payloads
// and compacts them into specialized execution sub-queues (SOA indices) based on material type.
// Each material type then gets its own dedicated `shade_surface_*` kernel dispatch.
kernel void compact_surface_hits(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device uint *activeRayIndices [[buffer(2)]],
    device atomic_uint *activeRayCount [[buffer(3)]],
    device GPU_Material *materials [[buffer(4)]],
    array<texture2d<float>, 127> textures [[texture(0)]],
    device GPU_InstanceData *instanceData [[buffer(5)]],
    device uint *matteHitIndices [[buffer(6)]],
    device atomic_uint *matteHitCount [[buffer(7)]],
    device uint *mirrorHitIndices [[buffer(8)]],
    device atomic_uint *mirrorHitCount [[buffer(9)]],
    device uint *glassHitIndices [[buffer(10)]],
    device atomic_uint *glassHitCount [[buffer(11)]],
    device uint *metalHitIndices [[buffer(12)]],
    device atomic_uint *metalHitCount [[buffer(13)]],
    device uint *plasticCoatedHitIndices [[buffer(14)]],
    device atomic_uint *plasticCoatedHitCount [[buffer(15)]],
    device uint *hairHitIndices [[buffer(16)]],
    device atomic_uint *hairHitCount [[buffer(17)]],
    constant uint &activeRayQueueCapacity [[buffer(18)]],
    constant uint &sampleIndex [[buffer(19)]],
    device uint *measuredHitIndices [[buffer(20)]],
    device atomic_uint *measuredHitCount [[buffer(21)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&activeRayCount[0], memory_order_relaxed);
    if (tid >= activeRayQueueCapacity) return;
    if (tid >= count) return;
    uint index = activeRayIndices[tid];
    if (!rays[index].active) return;
    if (hits[index].materialIndex < 0) return;
    if (hits[index].distance < 0.0f) return;    // medium scatter already handled

    GPU_InstanceData inst = instanceData[hits[index].materialIndex];
    if (inst.materialIndex < 0) return;

    // Resolve mix materials (type 9) by probabilistic selection
    GPU_Material mat;
    resolve_mix_material(inst.materialIndex, index, sampleIndex, hits[index].uv, hits[index].p, materials, textures, mat);

    if (mat.type == 1) { // Mirror
        uint outIndex = atomic_fetch_add_explicit(&mirrorHitCount[0], 1u, memory_order_relaxed);
        mirrorHitIndices[outIndex] = index;
    } else if (mat.type == 2 || mat.type == 5) { // Glass / ThinDielectric
        uint outIndex = atomic_fetch_add_explicit(&glassHitCount[0], 1u, memory_order_relaxed);
        glassHitIndices[outIndex] = index;
    } else if (mat.type == 3) { // Metal
        uint outIndex = atomic_fetch_add_explicit(&metalHitCount[0], 1u, memory_order_relaxed);
        metalHitIndices[outIndex] = index;
    } else if (mat.type == 4 || mat.type == 7 || mat.type == 8 || mat.type == 10) { // Plastic / Coated / CoatedConductor / Subsurface
        uint outIndex = atomic_fetch_add_explicit(&plasticCoatedHitCount[0], 1u, memory_order_relaxed);
        plasticCoatedHitIndices[outIndex] = index;
    } else if (mat.type == 6) { // Hair
        uint outIndex = atomic_fetch_add_explicit(&hairHitCount[0], 1u, memory_order_relaxed);
        hairHitIndices[outIndex] = index;
    } else if (mat.type == 12) { // Measured
        uint outIndex = atomic_fetch_add_explicit(&measuredHitCount[0], 1u, memory_order_relaxed);
        measuredHitIndices[outIndex] = index;
    } else { // Matte (or anything else)
        uint outIndex = atomic_fetch_add_explicit(&matteHitCount[0], 1u, memory_order_relaxed);
        matteHitIndices[outIndex] = index;
    }
}

kernel void continue_null_boundary_hits(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device uint *activeRayIndices [[buffer(2)]],
    device atomic_uint *activeRayCount [[buffer(3)]],
    constant uint &activeRayQueueCapacity [[buffer(4)]],
    device GPU_InstanceData *instanceData [[buffer(5)]],
    device packed_float3 *vertices [[buffer(6)]],
    device uint *indices [[buffer(7)]],
    device atomic_uint *nullContinuationCount [[buffer(8)]],
    device uint *continuedRayIndices [[buffer(9)]],
    device atomic_uint *continuedRayCount [[buffer(10)]],
    device packed_float3 *normals [[buffer(11)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&activeRayCount[0], memory_order_relaxed);
    if (tid >= activeRayQueueCapacity || tid >= count) return;
    uint index = activeRayIndices[tid];
    GPU_Ray ray = rays[index];
    if (!ray.active) return;

    GPU_Intersection hit = hits[index];
    if (hit.materialIndex < 0 || hit.distance < 0.0f) return;

    GPU_InstanceData inst = instanceData[hit.materialIndex];
    if (inst.materialIndex >= 0) return;

    float3 n = hit.n;
    if ((inst.vertexOffset & 0x80000000u) == 0u) {
        uint primId = hit.primitiveIndex;
        uint i0 = indices[inst.indexOffset + primId * 3u];
        uint i1 = indices[inst.indexOffset + primId * 3u + 1u];
        uint i2 = indices[inst.indexOffset + primId * 3u + 2u];
        float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
        float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
        float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;
        n = oriented_triangle_geometric_normal(inst, p0, p1, p2,
                                               normals[inst.vertexOffset + i0],
                                               normals[inst.vertexOffset + i1],
                                               normals[inst.vertexOffset + i2],
                                               hit.barycentrics);
    }
    if (!all(isfinite(n)) || length(n) < 1e-6f) {
        n = -ray.direction;
    }

    bool entering = dot(ray.direction, n) < 0.0f;
    ray.mediumIndex = resolve_transmitted_medium(entering, ray.mediumIndex,
                                                 inst.insideMediumIndex,
                                                 inst.outsideMediumIndex);
    ray.origin = hit.p + ray.direction * (1e-4f * gpu_ray_epsilon_scale(ray.renderOptions));
    ray.tMax = 1e30f;
    // PBRT v4 keeps the previous interaction context across a skipped
    // interface (wavefront/intersect.h), so prevSurfacePoint/Normal are left
    // untouched for the MIS light pdf.
    rays[index] = ray;

    hits[index].materialIndex = -1;
    hits[index].distance = -1.0f;
    atomic_fetch_add_explicit(&nullContinuationCount[0], 1u, memory_order_relaxed);
    // Queue the ray so it can be re-traced within the same bounce.
    uint continuedIndex = atomic_fetch_add_explicit(&continuedRayCount[0], 1u, memory_order_relaxed);
    if (continuedIndex < activeRayQueueCapacity) {
        continuedRayIndices[continuedIndex] = index;
    }
}

kernel void compact_medium_rays(
    device GPU_Ray *rays [[buffer(0)]],
    device uint *activeRayIndices [[buffer(1)]],
    device atomic_uint *activeRayCount [[buffer(2)]],
    device uint *mediumRayIndices [[buffer(3)]],
    device atomic_uint *mediumRayCount [[buffer(4)]],
    constant uint &activeRayQueueCapacity [[buffer(5)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&activeRayCount[0], memory_order_relaxed);
    if (tid >= activeRayQueueCapacity) return;
    if (tid >= count) return;
    uint index = activeRayIndices[tid];
    GPU_Ray ray = rays[index];
    if (!ray.active || ray.mediumIndex < 0) return;
    uint outIndex = atomic_fetch_add_explicit(&mediumRayCount[0], 1u, memory_order_relaxed);
    mediumRayIndices[outIndex] = index;
}

kernel void process_medium_rays_queued(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device uint *mediumRayIndices [[buffer(2)]],
    device atomic_uint *mediumRayCount [[buffer(3)]],
    constant uint &mediumQueueCapacity [[buffer(4)]],
    device GPU_Medium *media [[buffer(5)]],
    constant uint &mediumSlotCount [[buffer(6)]],
    device atomic_uint *mediumDebugCounters [[buffer(7)]],
    device const float *rgb2specData [[buffer(8)]],
    device const GPU_Light *lights [[buffer(9)]],
    constant uint &lightCount [[buffer(10)]],
    device const float *lightPMF [[buffer(11)]],
    device GPU_ShadowRay *shadowRays [[buffer(12)]],
    device atomic_uint *shadowRayCount [[buffer(13)]],
    constant uint &shadowQueueCapacity [[buffer(14)]],
    constant uint &pathDepth [[buffer(15)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(16)]],
    device float *emissiveTriangleCDF [[buffer(17)]],
    device uint *emissivePrimitiveToLightIndex [[buffer(18)]],
    constant uint &emissiveTriangleCount [[buffer(19)]],
    constant uint &rngSeedBase [[buffer(20)]],
    constant uint &activeRayQueueCapacity [[buffer(21)]],
    device atomic_uint *activeRayCount [[buffer(22)]],
    array<texture3d<float>, 8> mediumTextures [[texture(0)]],
    texture2d<float> envMap [[texture(8)]],
    array<texture2d<float>, 119> textures [[texture(9)]],
    device float *envMapMarginalCDF [[buffer(24)]],
    device float *envMapConditionalCDF [[buffer(25)]],
    device const float *majorantGridData [[buffer(27)]],
    device GPU_FilmPixel *pixels [[buffer(28)]],
    constant uint &sampleIndex [[buffer(29)]],
    device const float *spectralMediumData [[buffer(30)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&mediumRayCount[0], memory_order_relaxed);
    if (tid >= mediumQueueCapacity || tid >= count) return;
    uint index = mediumRayIndices[tid];
    GPU_Ray ray = rays[index];
    if (!ray.active || ray.mediumIndex < 0) return;
    bool diagnosticsEnabled = gpu_diagnostics_enabled(ray.renderOptions);
    // The high bit marks the final, emission-only segment of a path (depth ==
    // maxdepth). PBRT v4 VolPathIntegrator adds medium emission only while
    // depth < maxDepth.
    uint segmentDepth = pathDepth & 0x7fffffffu;
    bool mediumEmissionAllowed = (pathDepth & 0x80000000u) == 0u;

    GPU_Intersection hit = hits[index];
    bool hasSurfaceHit = (hit.materialIndex >= 0 && hit.distance >= 0.0f);
    float distance = hasSurfaceHit ? max(0.0f, hit.distance) : ray.tMax;
    if (!isfinite(distance)) {
        distance = 1e30f;
    }
    distance = min(distance, 1e30f);
    if (distance <= 0.0f) return;

    if (ray.mediumIndex < 0 || uint(ray.mediumIndex) >= mediumSlotCount) {
        increment_gpu_debug_counter(mediumDebugCounters, 7u, diagnosticsEnabled);
        return;
    }

    GPU_Medium medium = media[ray.mediumIndex];
    float4 sigma_a_spectral = sample_medium_sigma_a_coefficient_spectral(medium, ray.lambda.lambda,
                                                                         rgb2specData, spectralMediumData);
    float4 sigma_s_spectral = sample_medium_sigma_s_coefficient_spectral(medium, ray.lambda.lambda,
                                                                         rgb2specData, spectralMediumData);
    float4 sigma_t_spectral = sigma_a_spectral + sigma_s_spectral;

    // Diagnostics counters: [0] = total processed, [1] = type0, [2] = type1,
    // [3] = grid scatter, [4] = grid passthrough, [5] = grid majorant zero.
    increment_gpu_debug_counter(mediumDebugCounters, 0u, diagnosticsEnabled);

    RNG rng_local;
    init_rng(&rng_local,
             uint64_t(index) ^ uint64_t(rngSeedBase),
             uint64_t(sampleIndex) * 3812497ULL + 0x9A4F3ULL);

    float tMax = distance;

    if (medium.type == 1 || medium.type == 2) {
        increment_gpu_debug_counter(mediumDebugCounters, 2u, diagnosticsEnabled);
        // ---- Grid medium: DDA-based delta tracking with local majorants ----
        bool rgbGridMedium = (medium.type == 2);
        if (rgbGridMedium) {
            sigma_t_spectral = float4(max(medium.maxDensity, 1e-8f));
        }

        // Check for transparent grid using global majorant
        float globalMajorant = rgbGridMedium ? medium.maxDensity : (medium.maxDensity * max(0.0f, sigma_t_spectral[0]));
        // With zero extinction at the first wavelength only, the walk below still
        // attenuates the other wavelengths (pbrt-v4 SampleT_maj, sigma_maj[0] == 0).
        float otherMajorant = rgbGridMedium ? 0.0f
            : medium.maxDensity * spectrum_max_component(max(float4(0.0f), sigma_t_spectral));
        if (globalMajorant <= 1e-8f && otherMajorant <= 1e-8f) {
            increment_gpu_debug_counter(mediumDebugCounters, 5u, diagnosticsEnabled);
            rays[index] = ray;
            return;
        }

        // Transform ray to medium space [0,1]³
        float3 oMed = (medium.worldToMedium * float4(ray.origin, 1.0f)).xyz;
        float3 dMed = (medium.worldToMedium * float4(ray.direction, 0.0f)).xyz;

        // Majorant grid resolution
        int3 mRes = medium.majorantRes;
        bool hasMajorantGrid = (medium.majorantGridBufferOffset >= 0 && mRes.x > 0 && mRes.y > 0 && mRes.z > 0);
        int majOffset4 = medium.majorantGridBufferOffset / 4; // float offset

        // Clip ray to [0,1]³ in medium space → [tMin, tMaxClip] in world space
        float tMin = 0.0f;
        float tMaxClip = tMax;
        for (int ax = 0; ax < 3; ax++) {
            if (abs(dMed[ax]) > 1e-12f) {
                float invD = 1.0f / dMed[ax];
                float t0 = (0.0f - oMed[ax]) * invD;
                float t1 = (1.0f - oMed[ax]) * invD;
                if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
                tMin = max(tMin, t0);
                tMaxClip = min(tMaxClip, t1);
            } else {
                // Ray parallel to slab — check if origin is inside
                if (oMed[ax] < 0.0f || oMed[ax] > 1.0f) {
                    tMin = tMax + 1.0f; // No intersection
                    break;
                }
            }
        }
        tMaxClip = min(tMaxClip, tMax);

        float4 Tr_ratio_spectral = float4(1.0f);
        float4 rL_ratio_spectral = float4(1.0f);
        bool scattered = false;

        if (tMin < tMaxClip && hasMajorantGrid) {
            // DDA traversal through majorant grid
            float3 fRes = float3(mRes);
            // Entry point in grid coordinates
            float3 pEntry = oMed + dMed * tMin;
            int3 voxel = clamp(int3(pEntry * fRes), int3(0), mRes - 1);
            int3 step = int3(sign(dMed));
            // tDelta: world-space t to cross one voxel in each axis
            float3 tDelta;
            float3 tNext;
            for (int ax = 0; ax < 3; ax++) {
                if (abs(dMed[ax]) > 1e-12f) {
                    tDelta[ax] = abs(1.0f / (dMed[ax] * fRes[ax]));
                    float boundary = (step[ax] > 0) ? float(voxel[ax] + 1) / fRes[ax]
                                                     : float(voxel[ax]) / fRes[ax];
                    tNext[ax] = (boundary - oMed[ax]) / dMed[ax];
                } else {
                    tDelta[ax] = 1e30f;
                    tNext[ax] = 1e30f;
                }
            }

            float tSegStart = tMin;
            // Outer DDA loop
            for (int ddaIter = 0; ddaIter < 2048 && !scattered; ddaIter++) {
                // Exit conditions
                if (any(voxel < int3(0)) || any(voxel >= mRes)) break;

                // Segment end = min(tNext across axes, tMaxClip)
                float tSegEnd = min(min(tNext.x, min(tNext.y, tNext.z)), tMaxClip);
                if (tSegEnd <= tSegStart) {
                    // Advance DDA
                    if (tNext.x <= tNext.y && tNext.x <= tNext.z) {
                        voxel.x += step.x; tNext.x += tDelta.x;
                    } else if (tNext.y <= tNext.z) {
                        voxel.y += step.y; tNext.y += tDelta.y;
                    } else {
                        voxel.z += step.z; tNext.z += tDelta.z;
                    }
                    tSegStart = tSegEnd;
                    continue;
                }

                // PBRT's grid majorant stores a density bound; sigma_maj is spectral.
                float densityMajorant = majorantGridData[majOffset4 + voxel.x + mRes.x * (voxel.y + mRes.y * voxel.z)];
                float4 sigmaMajSpectral = rgbGridMedium ? float4(densityMajorant)
                                                         : max(float4(0.0f), float4(densityMajorant) * sigma_t_spectral);
                float localMajorant = max(0.0f, sigmaMajSpectral[0]);

                if (localMajorant <= 1e-8f) {
                    // No event can be sampled at the first wavelength. An empty voxel
                    // changes nothing; otherwise the other wavelengths are attenuated
                    // by the majorant, as in pbrt-v4 SampleT_maj.
                    float4 TmajFree = exp(-max(0.0f, min(tSegEnd, tMax) - tSegStart) * sigmaMajSpectral);
                    Tr_ratio_spectral *= TmajFree;
                    rL_ratio_spectral *= TmajFree;
                    tSegStart = tSegEnd;
                    // Advance DDA
                    if (tNext.x <= tNext.y && tNext.x <= tNext.z) {
                        voxel.x += step.x; tNext.x += tDelta.x;
                    } else if (tNext.y <= tNext.z) {
                        voxel.y += step.y; tNext.y += tDelta.y;
                    } else {
                        voxel.z += step.z; tNext.z += tDelta.z;
                    }
                    continue;
                }

                // Inner loop: delta tracking within this voxel segment
                float t = tSegStart;
                float tMajStart = tSegStart;
                while (true) {
                    t += -log(max(1e-8f, 1.0f - rand_float(&rng_local))) / localMajorant;
                    if (t >= tSegEnd) break;
                    if (t >= tMax) break;
                    float dtMaj = max(0.0f, t - tMajStart);
                    float4 Tmaj = exp(-dtMaj * sigmaMajSpectral);
                    float Tmaj0 = max(exp(-dtMaj * localMajorant), 1e-30f);
                    float4 TmajRatio = Tmaj / Tmaj0;

                    float3 pWorld = ray.origin + ray.direction * t;
                    float3 uvw = (medium.worldToMedium * float4(pWorld, 1.0f)).xyz;

                    float4 sigma_a_local_spectral = sample_medium_sigma_a_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                                   mediumTextures, spectralMediumData);
                    float4 sigma_s_local_spectral = sample_medium_sigma_s_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                                   mediumTextures, spectralMediumData);
                    float4 sigma_t_local_spectral = sigma_a_local_spectral + sigma_s_local_spectral;
                    float p_absorb = clamp(sigma_a_local_spectral[0] / max(localMajorant, 1e-8f), 0.0f, 1.0f);
                    float p_scatter = clamp(sigma_s_local_spectral[0] / max(localMajorant, 1e-8f), 0.0f, 1.0f);
                    float eventSample = rand_float(&rng_local);

                    float4 mediumLe = sample_medium_Le_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                 mediumTextures);
                    if (mediumEmissionAllowed && any(mediumLe > float4(0.0f))) {
                        float4 emissionWeight = Tr_ratio_spectral * TmajRatio * sigma_a_local_spectral /
                                                max(localMajorant, 1e-8f);
                        float4 emissionSpectral = ray.throughput.values * emissionWeight * mediumLe;
                        float3 emissionRGB = clamp_max_component(spectral_packet_to_rgb(emissionSpectral, ray.lambda.lambda, ray.lambda.pdf, rgb2specData), rgb2specData);
                        if (!isnan(emissionRGB.x) && !isnan(emissionRGB.y) && !isnan(emissionRGB.z) &&
                            !isinf(emissionRGB.x) && !isinf(emissionRGB.y) && !isinf(emissionRGB.z)) {
                            pixels[index].color += float4(emissionRGB, 0.0f);
                        }
                    }

                    if (eventSample < p_absorb) {
                        ray.active = false;
                        rays[index] = ray;
                        scattered = true;
                        break;
                    }

                    if (eventSample < p_absorb + p_scatter) {
                        // Real scatter event
                        float3 p = pWorld;
                        float3 wo = -ray.direction;

                        float4 scatterWeight = Tr_ratio_spectral * TmajRatio * sigma_s_local_spectral /
                                               max(sigma_s_local_spectral[0], 1e-8f);
                        float4 eventRU = max(ray.prevRU, float4(0.0f)) * scatterWeight;
                        ray.throughput.values *= scatterWeight;
                        ray.prevRU = eventRU;

                        // NEE
                        uint mediumSampleBase = gpu_compact_path_light_sample_base_dim(segmentDepth);
                        float uLight = bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase, rngSeedBase);
                        uint sampledLightIndex = 0;
                        float lightPMF_val = 1.0f;
                        sample_light_index_for_render_options(lightPMF, lightCount, lights, p,
                            float3(0.0f), emissiveTriangleCount, uLight, ray.renderOptions,
                            sampledLightIndex, lightPMF_val);

                        if (lightPMF_val > 0.0f) {
                            uint li = sampledLightIndex;
                            GPU_Light l = lights[li];
                            float3 L_dir, Li;
                            float lightDist, p_light = 0.0f;

                            if (l.type == 2) {
                                float p_light_inf = 0.0f;
                                if (l.environmentMapIndex != 0u) {
	                                    sample_infinite_light_with_samples(lights,
	                                        float2(bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 1u, rngSeedBase),
	                                               bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 2u, rngSeedBase)),
	                                        float2(bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 3u, rngSeedBase),
	                                               bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 4u, rngSeedBase)),
	                                        float3(0,1,0), l, envMap, envMapMarginalCDF, envMapConditionalCDF,
	                                        p, L_dir, Li, lightDist, p_light_inf);
                                    p_light = p_light_inf;
                                } else {
                                    Li = float3(0.0f);
                                }
                            } else if (l.type == 0) {
                                float3 toLight = l.position - p;
                                lightDist = length(toLight);
                                L_dir = toLight / lightDist;
                                Li = l.color / (lightDist * lightDist);
                                p_light = 1.0f;
                            } else if (l.type == 1) {
                                L_dir = normalize(l.direction);
                                Li = l.color;
                                lightDist = infinite_light_shadow_distance(l);
                                p_light = 1.0f;
                            } else if (l.type == 6) {
                                float3 pLightOut, nLightOut;
                                if (l.texIndex >= 0) {
                                    float uPick = bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 1u, rngSeedBase);
                                    uint rangeStart = uint(max(0.0f, floor(l.position.x + 0.5f)));
                                    uint rangeEnd = uint(max(0.0f, floor(l.position.y + 0.5f)));
                                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                                        sample_emissive_triangle_for_light_area(&rng_local, p, float3(0.0f), emissiveTriangles,
                                            emissiveTriangleCount,
                                            rangeStart, rangeEnd, uPick,
                                            float2(bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 2u, rngSeedBase),
                                                   bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 3u, rngSeedBase)),
                                            L_dir, Li, lightDist, p_light, pLightOut, nLightOut);
                                    } else {
                                        sample_emissive_triangle(&rng_local, p, emissiveTriangles, emissiveTriangleCDF,
                                            emissiveTriangleCount, uPick, L_dir, Li, lightDist, p_light, pLightOut, nLightOut);
                                    }
                                } else {
                                    sample_area_light(&rng_local, p, l, L_dir, Li, lightDist, p_light, pLightOut, nLightOut);
                                }
                            } else if (l.type == 3) {
                                float3 toLight = l.position - p;
                                lightDist = length(toLight);
                                L_dir = toLight / lightDist;
                                float3 wLocal = normalize((l.worldToLight * float4(-L_dir, 0.0f)).xyz);
                                float cosThetaLight = wLocal.z;
                                float falloff = 0.0f;
                                float cosTotalWidth = l.coneAngles.x;
                                float cosFalloffStart = l.coneAngles.y;
                                if (cosThetaLight >= cosFalloffStart) {
                                    falloff = 1.0f;
                                } else if (cosThetaLight > cosTotalWidth && cosTotalWidth != cosFalloffStart) {
                                falloff = pbrt_smooth_step(cosThetaLight, cosTotalWidth, cosFalloffStart);
                                }
                                Li = (l.color * falloff) / (lightDist * lightDist);
                                p_light = 1.0f;
                            } else if (l.type == 4) {
                                float3 toLight = l.position - p;
                                lightDist = length(toLight);
                                L_dir = toLight / lightDist;
                                float3 localDir = normalize((l.worldToLight * float4(-L_dir, 0.0f)).xyz);
                                float phi = atan2(localDir.y, localDir.x);
                                if (phi < 0.0f) phi += 2.0f * M_PI_F;
                                float2 uv = goniometric_light_uv(localDir);
                                float4 texColor = float4(1.0f);
                                if (l.texIndex >= 0 && l.texIndex < 119) {
                                    constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                                    texColor = textures[l.texIndex].sample(lightImageSampler, uv);
                                }
                                Li = (l.color * float3(goniometric_light_scale(texColor))) / (lightDist * lightDist);
                                p_light = 1.0f;
                            } else if (l.type == 5) {
                                float3 toLight = l.position - p;
                                lightDist = length(toLight);
                                L_dir = toLight / lightDist;
                                float3 localDir = normalize((l.worldToLight * float4(-L_dir, 0.0f)).xyz);
                                if (localDir.z < 0.0f) {
                                    Li = float3(0.0f);
                                } else {
                                    float x = localDir.x / localDir.z;
                                    float y = localDir.y / localDir.z;
                                    float2 projExtent = projection_light_half_extent(l);
                                    if (abs(x) > projExtent.x || abs(y) > projExtent.y) {
                                        Li = float3(0.0f);
                                    } else {
                                        float2 uv = float2(x / (2.0f * projExtent.x) + 0.5f,
                                                           0.5f - y / (2.0f * projExtent.y));
                                        float4 texColor = float4(1.0f);
                                        if (l.texIndex >= 0 && l.texIndex < 119) {
                                            constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                                            texColor = textures[l.texIndex].sample(lightImageSampler, uv);
                                        }
                                        Li = (l.color * texColor.xyz) / (lightDist * lightDist);
                                    }
                                }
                                p_light = 1.0f;
                            } else {
                                float3 toLight = l.position - p;
                                lightDist = length(toLight);
                                L_dir = toLight / lightDist;
                                Li = l.color / (lightDist * lightDist);
                                p_light = 1.0f;
                            }

                            if (p_light > 0.0f && any(Li > 0.0f)) {
                                float p_phase = hg_p(wo, L_dir, medium.g);

                                // Transmittance to the light is applied per medium crossed by
                                // apply_shadow_medium_transmittance_queued.
                                GPU_SampledSpectrum Ld;
                                Ld.values = ray.throughput.values *
                                    sample_light_Li_spectrum(l, Li, ray.lambda.lambda, rgb2specData) *
                                    p_phase;

                                float pLightTotal = p_light * lightPMF_val;
                                float phasePdf = is_delta_light_type(l.type) ? 0.0f : p_phase;
                                uint sIdx = atomic_fetch_add_explicit(&shadowRayCount[0], 1, memory_order_relaxed);
                                if (sIdx < shadowQueueCapacity) {
                                    GPU_ShadowRay sr;
                                    sr.origin = p;
                                    sr.direction = L_dir;
                                    sr.maxDistance = lightDist * 0.999f;
                                    sr.pixelIndex = index;
                                    sr.contribution = Ld.values;
                                    sr.lambda = ray.lambda;
                                    sr.mediumIndex = ray.mediumIndex;
                                    sr.r_u = eventRU * phasePdf;
                                    sr.r_l = eventRU * pLightTotal;
                                    shadowRays[sIdx] = sr;
	                                }
                            }
                        }

                        // Next bounce via phase function
                        float p_phase_bounce;
	                        float3 wi = hg_sample_p(wo, medium.g,
	                            float2(rand_float(&rng_local), rand_float(&rng_local)), &p_phase_bounce);
	                        ray.prevRL = eventRU / max(p_phase_bounce, 1e-8f);
	                        ray.origin = p;
                        ray.direction = wi;
                        ray.prevSurfacePoint = p;
                        // Medium vertices have no normal (PBRT v4 LightSampleContext(Interaction)).
                        ray.prevSurfaceNormal = float3(0.0f);
                        ray.anyNonSpecularBounces = true;
                        ray.lastSpecularBounce = 0u;

                        rays[index] = ray;
                        hits[index].distance = -1.0f;
                        scattered = true;
                        increment_gpu_debug_counter(mediumDebugCounters, 3u, diagnosticsEnabled);
                        break; // break inner loop
                    }
                    // Null collision: PBRT updates beta/r_u by sigma_n/sigma_maj
                    // and r_l by sigma_maj/sigma_n[0].
                    float4 sigmaN_spectral = max(float4(0.0f), sigmaMajSpectral - sigma_t_local_spectral);
                    float sigmaN0 = max(sigmaN_spectral[0], 1e-8f);
                    Tr_ratio_spectral *= TmajRatio * sigmaN_spectral / sigmaN0;
                    rL_ratio_spectral *= TmajRatio * sigmaMajSpectral / sigmaN0;
                    tMajStart = t;
                }
                if (!scattered) {
                    float dtMajEnd = max(0.0f, tSegEnd - tMajStart);
                    float4 TmajEnd = exp(-dtMajEnd * sigmaMajSpectral);
                    float TmajEnd0 = max(exp(-dtMajEnd * localMajorant), 1e-30f);
                    float4 TmajRatioEnd = TmajEnd / TmajEnd0;
                    Tr_ratio_spectral *= TmajRatioEnd;
                    rL_ratio_spectral *= TmajRatioEnd;
                }

                // Advance DDA to next voxel
                tSegStart = tSegEnd;
                if (tNext.x <= tNext.y && tNext.x <= tNext.z) {
                    voxel.x += step.x; tNext.x += tDelta.x;
                } else if (tNext.y <= tNext.z) {
                    voxel.y += step.y; tNext.y += tDelta.y;
                } else {
                    voxel.z += step.z; tNext.z += tDelta.z;
                }
            }
        }
        // Fallback: if no majorant grid, use global majorant (original path)
        else if (tMin < tMaxClip && !hasMajorantGrid && globalMajorant > 1e-8f) {
            float majorant = globalMajorant;
            float t = tMin;
            while (true) {
                t += -log(max(1e-8f, 1.0f - rand_float(&rng_local))) / majorant;
                if (t >= tMax) break;

                float3 pWorld = ray.origin + ray.direction * t;
                float3 uvw = (medium.worldToMedium * float4(pWorld, 1.0f)).xyz;

                float4 sigma_a_local_spectral = sample_medium_sigma_a_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                               mediumTextures, spectralMediumData);
                float4 sigma_s_local_spectral = sample_medium_sigma_s_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                               mediumTextures, spectralMediumData);
                float4 sigma_t_local_spectral = sigma_a_local_spectral + sigma_s_local_spectral;
                float p_absorb = clamp(sigma_a_local_spectral[0] / max(majorant, 1e-8f), 0.0f, 1.0f);
                float p_scatter = clamp(sigma_s_local_spectral[0] / max(majorant, 1e-8f), 0.0f, 1.0f);
                float eventSample = rand_float(&rng_local);

                float4 mediumLe = sample_medium_Le_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                             mediumTextures);
                if (mediumEmissionAllowed && any(mediumLe > float4(0.0f))) {
                    float4 emissionWeight = Tr_ratio_spectral * sigma_a_local_spectral / max(majorant, 1e-8f);
                    float4 emissionSpectral = ray.throughput.values * emissionWeight * mediumLe;
                    float3 emissionRGB = clamp_max_component(spectral_packet_to_rgb(emissionSpectral, ray.lambda.lambda, ray.lambda.pdf, rgb2specData), rgb2specData);
                    if (!isnan(emissionRGB.x) && !isnan(emissionRGB.y) && !isnan(emissionRGB.z) &&
                        !isinf(emissionRGB.x) && !isinf(emissionRGB.y) && !isinf(emissionRGB.z)) {
                        pixels[index].color += float4(emissionRGB, 0.0f);
                    }
                }

                if (eventSample < p_absorb) {
                    ray.active = false;
                    rays[index] = ray;
                    scattered = true;
                    break;
                }

                if (eventSample < p_absorb + p_scatter) {
                    float4 scatterWeight = Tr_ratio_spectral * sigma_s_local_spectral /
                                           max(sigma_s_local_spectral[0], 1e-8f);
                    float4 eventRU = max(ray.prevRU, float4(0.0f)) * scatterWeight;
                    ray.throughput.values *= scatterWeight;
                    ray.prevRU = eventRU;

                    float3 p = pWorld;
                    float3 wo = -ray.direction;
                    float p_phase;
                    float3 wi = hg_sample_p(wo, medium.g,
                        float2(rand_float(&rng_local), rand_float(&rng_local)), &p_phase);
                    ray.prevRL = eventRU / max(p_phase, 1e-8f);
                    ray.origin = p;
                    ray.direction = wi;
                    ray.prevSurfacePoint = p;
                    // Medium vertices have no normal (PBRT v4 LightSampleContext(Interaction)).
                    ray.prevSurfaceNormal = float3(0.0f);
                    ray.anyNonSpecularBounces = true;
                    ray.lastSpecularBounce = 0u;
                    ray.tMax = 1e30f;
                    rays[index] = ray;
                    hits[index].distance = -1.0f;
                    scattered = true;
                    increment_gpu_debug_counter(mediumDebugCounters, 3u, diagnosticsEnabled);
                    break;
                }
                float4 sigmaN_spectral = max(float4(0.0f), float4(majorant) - sigma_t_local_spectral);
                float sigmaN0 = max(sigmaN_spectral[0], 1e-8f);
                Tr_ratio_spectral *= sigmaN_spectral / max(majorant, 1e-8f);
                rL_ratio_spectral *= float4(majorant / sigmaN0);
            }
        }

        if (!scattered) {
            increment_gpu_debug_counter(mediumDebugCounters, 4u, diagnosticsEnabled);
            ray.throughput.values *= Tr_ratio_spectral;
            ray.prevRU = max(ray.prevRU, float4(0.0f)) * Tr_ratio_spectral;
            ray.prevRL = max(ray.prevRL, float4(0.0f)) * rL_ratio_spectral;
            rays[index] = ray;
        }
        return;
    }

    // ---- Type 0: Homogeneous delta tracking (original path) ----
    increment_gpu_debug_counter(mediumDebugCounters, 1u, diagnosticsEnabled);
    float majorant = spectrum_max_component(sigma_t_spectral);

    // If medium is essentially a vacuum, just stream through
    if (majorant <= 1e-8f) {
        // ... passthrough
        return;
    }

    float sigmaMaj0 = max(0.0f, sigma_t_spectral[0]);
    if (sigmaMaj0 <= 1e-8f) {
        // pbrt-v4 SampleT_maj with sigma_maj[0] == 0: no event can be sampled at the
        // first wavelength, but the others are still attenuated on the way through.
        float4 passWeight = exp(-sigma_t_spectral * tMax);
        ray.throughput.values *= passWeight;
        ray.prevRU = max(ray.prevRU, float4(0.0f)) * passWeight;
        ray.prevRL = max(ray.prevRL, float4(0.0f)) * passWeight;
        rays[index] = ray;
        increment_gpu_debug_counter(mediumDebugCounters, 4u, diagnosticsEnabled);
        return;
    }

    float tInteract = -log(max(1e-8f, 1.0f - rand_float(&rng_local))) / sigmaMaj0;

    if (tInteract < tMax) {
        float t = tInteract;
        float4 Tr_spectral = exp(-sigma_t_spectral * t);

        float4 mediumLe = sample_medium_Le_spectral(medium, float3(0.0f), ray.lambda.lambda, rgb2specData,
                                                     mediumTextures);
        if (mediumEmissionAllowed && any(mediumLe > float4(0.0f))) {
            float emissionPdf = max(1e-8f, sigmaMaj0 * Tr_spectral[0]);
            float4 betaP = ray.throughput.values * Tr_spectral / emissionPdf;
            float4 re = max(ray.prevRU, float4(0.0f)) * sigma_t_spectral * Tr_spectral / emissionPdf;
            float reAvg = spectrum_average(re);
            float4 emissionSpectral = (reAvg > 1e-8f)
                ? betaP * sigma_a_spectral * mediumLe / reAvg
                : float4(0.0f);
            float3 emissionRGB = clamp_max_component(spectral_packet_to_rgb(emissionSpectral, ray.lambda.lambda, ray.lambda.pdf, rgb2specData), rgb2specData);
            if (!isnan(emissionRGB.x) && !isnan(emissionRGB.y) && !isnan(emissionRGB.z) &&
                !isinf(emissionRGB.x) && !isinf(emissionRGB.y) && !isinf(emissionRGB.z)) {
                pixels[index].color += float4(emissionRGB, 0.0f);
            }
        }

        float pAbsorb = clamp(sigma_a_spectral[0] / sigmaMaj0, 0.0f, 1.0f);
        float pScatter = clamp(sigma_s_spectral[0] / sigmaMaj0, 0.0f, max(0.0f, 1.0f - pAbsorb));
        float uMode = rand_float(&rng_local);
        if (uMode < pAbsorb || pScatter <= 0.0f) {
            ray.active = false;
            ray.throughput.values = float4(0.0f);
            rays[index] = ray;
            hits[index].distance = -1.0f;
            increment_gpu_debug_counter(mediumDebugCounters, 6u, diagnosticsEnabled);
            return;
        }

        float scatterPdf = max(1e-8f, Tr_spectral[0] * sigma_s_spectral[0]);
        float4 scatterWeight = Tr_spectral * sigma_s_spectral / scatterPdf;
        ray.throughput.values *= scatterWeight;
        ray.prevRU = max(ray.prevRU, float4(0.0f)) * scatterWeight;

        float3 p = ray.origin + ray.direction * t;
        float3 wo = -ray.direction;

        // 1. Direct Illumination (NEE)
        uint mediumSampleBase = gpu_compact_path_light_sample_base_dim(segmentDepth);
        float uLight = bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase, rngSeedBase);
        uint sampledLightIndex = 0;
        float lightPMF_val = 1.0f;
        sample_light_index_for_render_options(lightPMF, lightCount, lights, p, float3(0.0f),
                                              emissiveTriangleCount, uLight, ray.renderOptions,
                                              sampledLightIndex, lightPMF_val);

        if (lightPMF_val > 0.0f) {
            uint li = sampledLightIndex;
            GPU_Light l = lights[li];
            float3 L_dir;
            float3 Li;
            float lightDist;
            float p_light = 0.0f;

            if (l.type == 2) { // Infinite env light
                float p_light_inf = 0.0f;
                if (l.environmentMapIndex != 0u) {
	                    sample_infinite_light_with_samples(lights,
	                        float2(bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 1u, rngSeedBase),
	                               bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 2u, rngSeedBase)),
	                        float2(bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 3u, rngSeedBase),
	                               bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 4u, rngSeedBase)),
	                        float3(0,1,0), l, envMap, envMapMarginalCDF, envMapConditionalCDF,
	                        p, L_dir, Li, lightDist, p_light_inf);
                    p_light = p_light_inf;
                } else {
                    Li = float3(0.0f);
                }
            } else if (l.type == 0) { // Point
                float3 toLight = l.position - p;
                lightDist = length(toLight);
                L_dir = toLight / lightDist;
                Li = l.color / (lightDist * lightDist);
                p_light = 1.0f;
            } else if (l.type == 1) { // Distant
                L_dir = normalize(l.direction);
                Li = l.color;
                lightDist = infinite_light_shadow_distance(l);
                p_light = 1.0f;
            } else if (l.type == 6) { // Area
                float3 pLightOut, nLightOut;
                if (l.texIndex >= 0) {
                    float uPick = bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 1u, rngSeedBase);
                    uint rangeStart = uint(max(0.0f, floor(l.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(l.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light_area(&rng_local, p, float3(0.0f), emissiveTriangles,
                            emissiveTriangleCount,
                            rangeStart, rangeEnd, uPick,
                            float2(bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 2u, rngSeedBase),
                                   bdpt_sampler_1d(ray.renderOptions, &rng_local, sampleIndex, index, mediumSampleBase + 3u, rngSeedBase)),
                            L_dir, Li, lightDist, p_light, pLightOut, nLightOut);
                    } else {
                        sample_emissive_triangle(&rng_local, p, emissiveTriangles, emissiveTriangleCDF,
                            emissiveTriangleCount, uPick, L_dir, Li, lightDist, p_light, pLightOut, nLightOut);
                    }
                } else {
                    sample_area_light(&rng_local, p, l, L_dir, Li, lightDist, p_light, pLightOut, nLightOut);
                }
            } else if (l.type == 3) { // Spot
                float3 toLight = l.position - p;
                lightDist = length(toLight);
                L_dir = toLight / lightDist;
                float3 wLocal = normalize((l.worldToLight * float4(-L_dir, 0.0f)).xyz);
                float cosThetaLight = wLocal.z;
                float falloff = 0.0f;
                float cosTotalWidth = l.coneAngles.x;
                float cosFalloffStart = l.coneAngles.y;
                if (cosThetaLight >= cosFalloffStart) {
                    falloff = 1.0f;
                } else if (cosThetaLight > cosTotalWidth && cosTotalWidth != cosFalloffStart) {
                    falloff = pbrt_smooth_step(cosThetaLight, cosTotalWidth, cosFalloffStart);
                }
                Li = (l.color * falloff) / (lightDist * lightDist);
                p_light = 1.0f;
            } else if (l.type == 4) { // Goniometric
                float3 toLight = l.position - p;
                lightDist = length(toLight);
                L_dir = toLight / lightDist;
                float3 localDir = normalize((l.worldToLight * float4(-L_dir, 0.0f)).xyz);
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0.0f) phi += 2.0f * M_PI_F;
                float2 uv = goniometric_light_uv(localDir);
                float4 texColor = float4(1.0f);
                if (l.texIndex >= 0 && l.texIndex < 119) {
                    constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                    texColor = textures[l.texIndex].sample(lightImageSampler, uv);
                }
                Li = (l.color * float3(goniometric_light_scale(texColor))) / (lightDist * lightDist);
                p_light = 1.0f;
            } else if (l.type == 5) { // Projection
                float3 toLight = l.position - p;
                lightDist = length(toLight);
                L_dir = toLight / lightDist;
                float3 localDir = normalize((l.worldToLight * float4(-L_dir, 0.0f)).xyz);
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float2 projExtent = projection_light_half_extent(l);
                    if (abs(x) > projExtent.x || abs(y) > projExtent.y) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * projExtent.x) + 0.5f,
                                           0.5f - y / (2.0f * projExtent.y));
                        float4 texColor = float4(1.0f);
                        if (l.texIndex >= 0 && l.texIndex < 119) {
                            constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                            texColor = textures[l.texIndex].sample(lightImageSampler, uv);
                        }
                        Li = (l.color * texColor.xyz) / (lightDist * lightDist);
                    }
                }
                p_light = 1.0f;
            } else { // Unknown finite light: preserve the previous point-like fallback.
                float3 toLight = l.position - p;
                lightDist = length(toLight);
                L_dir = toLight / lightDist;
                Li = l.color / (lightDist * lightDist);
                p_light = 1.0f;
            }

            if (p_light > 0.0f && any(Li > 0.0f)) {
                float p_phase = hg_p(wo, L_dir, medium.g);

                // Transmittance to the light is applied per medium crossed by
                // apply_shadow_medium_transmittance_queued: this medium only up
                // to its boundary, then whatever lies beyond it.
                // Match surface shader pattern: contribution = throughput * Li * phaseVal
                // MIS weighting handled entirely by r_u/r_l in accumulator.
                // NO division by lightPDF here (that would double-divide since r_l has it).
                GPU_SampledSpectrum Ld;
                Ld.values = ray.throughput.values *
                                  sample_light_Li_spectrum(l, Li, ray.lambda.lambda, rgb2specData) *
                                  p_phase;

                float pLightTotal = p_light * lightPMF_val;
                float phasePdf = is_delta_light_type(l.type) ? 0.0f : p_phase;
                uint sIdx = atomic_fetch_add_explicit(&shadowRayCount[0], 1, memory_order_relaxed);
                if (sIdx < shadowQueueCapacity) {
                    GPU_ShadowRay sr;
                    sr.origin = p;
                    sr.direction = L_dir;
                    sr.maxDistance = lightDist * 0.999f;
                    sr.pixelIndex = index;
                    sr.contribution = Ld.values;
                    sr.lambda = ray.lambda;
                    sr.mediumIndex = ray.mediumIndex;
                    sr.r_u = max(ray.prevRU, float4(0.0f)) * phasePdf;
                    sr.r_l = max(ray.prevRU, float4(0.0f)) * pLightTotal;
                    shadowRays[sIdx] = sr;
                }
            }
        }

        // 2. Next Bounce
        float p_phase;
        float3 wi = hg_sample_p(wo, medium.g, float2(rand_float(&rng_local), rand_float(&rng_local)), &p_phase);
        ray.prevRL = ray.prevRU / max(p_phase, 1e-8f);
        ray.origin = p;
        ray.direction = wi;
        ray.prevSurfacePoint = p;
        // Medium vertices have no normal (PBRT v4 LightSampleContext(Interaction)).
        ray.prevSurfaceNormal = float3(0.0f);
        ray.anyNonSpecularBounces = true;
        ray.lastSpecularBounce = 0u;

        // Write scattered ray back to the SAME slot (not a new one).
        // Mark hit as handled so surface/emissive kernels skip this ray.
        rays[index] = ray;
        hits[index].distance = -1.0f;
        increment_gpu_debug_counter(mediumDebugCounters, 3u, diagnosticsEnabled);

    } else {
        // Pass-through
        float4 Tr_spectral = exp(-sigma_t_spectral * tMax);
        float4 passWeight = Tr_spectral / max(Tr_spectral[0], 1e-8f);
        ray.throughput.values *= passWeight;
        ray.prevRU = max(ray.prevRU, float4(0.0f)) * passWeight;
        ray.prevRL = max(ray.prevRL, float4(0.0f)) * passWeight;
        rays[index] = ray;
        increment_gpu_debug_counter(mediumDebugCounters, 4u, diagnosticsEnabled);
    }
}

kernel void trace_shadow_rays_queued(
    device GPU_ShadowRay *shadowRays [[buffer(0)]],
    device uint *shadowVisibility [[buffer(1)]],
    device atomic_uint *shadowRayCount [[buffer(2)]],
    constant uint &shadowQueueCapacity [[buffer(3)]],
    raytracing::instance_acceleration_structure accel [[buffer(4)]],
    device GPU_AnalyticShape* analyticShapes [[buffer(5)]],
    constant uint& numAnalyticShapes [[buffer(6)]],
    device GPU_InstanceData *instanceData [[buffer(7)]],
    device GPU_Material *materials [[buffer(8)]],
    device uint *indices [[buffer(9)]],
    device float2 *uvs [[buffer(10)]],
    array<texture2d<float>, 127> textures [[texture(0)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&shadowRayCount[0], memory_order_relaxed);
    if (tid >= shadowQueueCapacity) return;
    if (tid >= count) return;
    GPU_ShadowRay s = shadowRays[tid];

    raytracing::ray shadowRay;
    shadowRay.origin = s.origin;
    shadowRay.direction = s.direction;
    shadowRay.min_distance = 0.0f;
    shadowRay.max_distance = max(0.0f, s.maxDistance);

    // Use intersection_query to properly handle both triangle and bounding box geometry.
    // The simple intersector API has undefined behavior with bounding box BLASes.
    raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
    // PBRT visibility tests all geometry for direct-light shadows; alpha cutouts are handled below
    q.reset(shadowRay, accel, 0xFF);

    while (q.next()) {
        if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
            uint instId = q.get_candidate_instance_id();
            GPU_InstanceData inst = instanceData[instId];
            int matIdx = inst.materialIndex;
            if (matIdx < 0) {
                continue;
            }
            if (matIdx >= 0) {
                GPU_Material mat = materials[matIdx];
                if (mat.alphaTexIndex >= 0 && mat.alphaTexIndex < 127 && (inst.vertexOffset & 0x80000000) == 0) {
                    uint primId = q.get_candidate_primitive_id();
                    float2 bary = q.get_candidate_triangle_barycentric_coord();
                    uint i0 = indices[inst.indexOffset + primId * 3];
                    uint i1 = indices[inst.indexOffset + primId * 3 + 1];
                    uint i2 = indices[inst.indexOffset + primId * 3 + 2];
                    float2 uv0 = uvs[inst.vertexOffset + i0];
                    float2 uv1 = uvs[inst.vertexOffset + i1];
                    float2 uv2 = uvs[inst.vertexOffset + i2];
                    apply_default_triangle_uv(uv0, uv1, uv2);
                    float b_w = 1.0f - bary.x - bary.y;
                    float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                    float alphaVal = material_alpha_value(mat, textures, 127, hitUV, shadowRay.origin + shadowRay.direction * q.get_candidate_triangle_distance());
                    if (alpha_test_rejects(alphaVal, shadowRay.origin, shadowRay.direction)) {
                        continue;
                    }
                }
            }

            q.commit_triangle_intersection();
        } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
            GPU_InstanceData inst = instanceData[q.get_candidate_instance_id()];
            if (inst.materialIndex < 0) {
                continue;
            }
            float minD = q.get_ray_min_distance();
            float maxD = q.get_committed_distance();
            float tHit;
            float2 uv;
            float3 localN;
            float3 unusedTangent;
            uint unusedFrame;
            if (analytic_intersection_alpha(shadowRay, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, materials, textures, minD, maxD, tHit, uv, localN, unusedTangent, unusedFrame)) {
                q.commit_bounding_box_intersection(tHit);
            }
        }
    }
    bool blocked = q.get_committed_intersection_type() != raytracing::intersection_type::none;
    shadowVisibility[tid] = blocked ? 0u : 1u;
}

// PBRT v4 TraceTransmittance: a shadow ray is attenuated by each medium it
// passes through, and changes medium at every interface surface it crosses.
// Runs after trace_shadow_rays_queued, on the rays no opaque surface blocks.
kernel void apply_shadow_medium_transmittance_queued(
    device GPU_ShadowRay *shadowRays [[buffer(0)]],
    device uint *shadowVisibility [[buffer(1)]],
    device atomic_uint *shadowRayCount [[buffer(2)]],
    constant uint &shadowQueueCapacity [[buffer(3)]],
    raytracing::instance_acceleration_structure accel [[buffer(4)]],
    device GPU_AnalyticShape* analyticShapes [[buffer(5)]],
    constant uint& numAnalyticShapes [[buffer(6)]],
    device GPU_InstanceData *instanceData [[buffer(7)]],
    device packed_float3 *vertices [[buffer(8)]],
    device uint *indices [[buffer(9)]],
    device GPU_Medium *media [[buffer(10)]],
    constant uint &mediumSlotCount [[buffer(11)]],
    device const float *rgb2specData [[buffer(12)]],
    device const float *majorantGridData [[buffer(13)]],
    device const float *spectralMediumData [[buffer(14)]],
    constant uint &rngSeedBase [[buffer(15)]],
    device packed_float3 *normals [[buffer(16)]],
    array<texture3d<float>, 8> mediumTextures [[texture(0)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&shadowRayCount[0], memory_order_relaxed);
    if (tid >= shadowQueueCapacity) return;
    if (tid >= count) return;
    if (shadowVisibility[tid] == 0u) return;
    GPU_ShadowRay s = shadowRays[tid];

    RNG rng;
    init_rng(&rng,
             (uint64_t(tid) * 0x9E3779B97F4A7C15ULL) ^ uint64_t(rngSeedBase),
             uint64_t(s.pixelIndex) * 2654435761ULL + 0x632BE5ABULL);

    int mediumIndex = s.mediumIndex;
    float tCur = 0.0f;
    float tEnd = max(0.0f, s.maxDistance);
    float4 Tr = float4(1.0f);
    float4 rU = float4(1.0f);
    float4 rL = float4(1.0f);
    bool touched = false;

    for (int crossing = 0; crossing < 64 && tCur < tEnd; crossing++) {
        // Next interface surface along the ray. Everything else was resolved
        // by the visibility test, so non-interface geometry is skipped.
        // The ray restarts at the current position: the analytic shapes pick
        // their far root only when the near one is behind the origin.
        raytracing::ray segment;
        segment.origin = s.origin + s.direction * tCur;
        segment.direction = s.direction;
        segment.min_distance = 0.0f;
        segment.max_distance = tEnd - tCur;
        raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
        q.reset(segment, accel, 0xFF);
        float3 analyticN = float3(0.0f);
        while (q.next()) {
            GPU_InstanceData cand = instanceData[q.get_candidate_instance_id()];
            if (cand.materialIndex >= 0) continue;
            if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
                q.commit_triangle_intersection();
            } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
                float tHitCand;
                float2 uvCand;
                float3 nCand;
                if (analytic_intersection_eval(segment, q.get_candidate_instance_id(), q.get_candidate_primitive_id(),
                                               instanceData, analyticShapes, numAnalyticShapes,
                                               q.get_ray_min_distance(), q.get_committed_distance(),
                                               tHitCand, uvCand, nCand)) {
                    analyticN = nCand;
                    q.commit_bounding_box_intersection(tHitCand);
                }
            }
        }
        bool hitInterface = q.get_committed_intersection_type() != raytracing::intersection_type::none;
        float tHit = hitInterface ? min(tCur + q.get_committed_distance(), tEnd) : tEnd;

        if (mediumIndex >= 0 && uint(mediumIndex) < mediumSlotCount && tHit > tCur) {
            medium_segment_transmittance(media[mediumIndex], s.origin, s.direction, tCur, tHit,
                                         s.lambda.lambda, rgb2specData, mediumTextures, spectralMediumData,
                                         majorantGridData, &rng, Tr, rU, rL);
            touched = true;
            if (all(Tr <= float4(0.0f))) break;
        }
        if (!hitInterface) break;

        // Cross the interface (same convention as continue_null_boundary_hits).
        GPU_InstanceData inst = instanceData[q.get_committed_instance_id()];
        float3 n = analyticN;
        if (q.get_committed_intersection_type() == raytracing::intersection_type::triangle) {
            uint primId = q.get_committed_primitive_id();
            uint i0 = indices[inst.indexOffset + primId * 3u];
            uint i1 = indices[inst.indexOffset + primId * 3u + 1u];
            uint i2 = indices[inst.indexOffset + primId * 3u + 2u];
            float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
            float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
            float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;
            n = oriented_triangle_geometric_normal(inst, p0, p1, p2,
                                                   normals[inst.vertexOffset + i0],
                                                   normals[inst.vertexOffset + i1],
                                                   normals[inst.vertexOffset + i2],
                                                   q.get_committed_triangle_barycentric_coord());
        }
        if (!all(isfinite(n)) || length(n) < 1e-6f) {
            n = -s.direction;
        }
        bool entering = dot(s.direction, n) < 0.0f;
        mediumIndex = resolve_transmitted_medium(entering, mediumIndex,
                                                 inst.insideMediumIndex, inst.outsideMediumIndex);
        tCur = tHit + max(1e-4f, tHit * 1e-5f);
    }

    if (!touched) return;
    if (all(Tr <= float4(0.0f)) || any(isnan(Tr))) {
        shadowVisibility[tid] = 0u;
        return;
    }
    s.contribution *= Tr;
    s.r_u *= rU;
    s.r_l *= rL;
    shadowRays[tid] = s;
}

kernel void accumulate_shadow_contributions_queued(
    device GPU_ShadowRay *shadowRays [[buffer(0)]],
    device uint *shadowVisibility [[buffer(1)]],
    device atomic_uint *shadowRayCount [[buffer(2)]],
    constant uint &shadowQueueCapacity [[buffer(3)]],
    device GPU_FilmPixel *pixels [[buffer(4)]],
    device const float *rgb2specData [[buffer(5)]],
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&shadowRayCount[0], memory_order_relaxed);
    if (tid >= shadowQueueCapacity) return;
    if (tid >= count) return;
    if (shadowVisibility[tid] == 0u) return;
    GPU_ShadowRay s = shadowRays[tid];
    float4 r_u = max(s.r_u, float4(0.0f));
    float4 r_l = max(s.r_l, float4(0.0f));
    float denom = max(1e-8f, spectrum_average(r_u + r_l));

    // The contribution is a wavelength packet; medium transmittance (if any)
    // was applied by apply_shadow_medium_transmittance_queued.
    float3 contribution = spectral_packet_to_rgb(s.contribution, s.lambda.lambda, s.lambda.pdf, rgb2specData);

    float3 contrib = clamp_max_component(contribution / denom, rgb2specData);
    if (!isnan(contrib.x) && !isnan(contrib.y) && !isnan(contrib.z) &&
        !isinf(contrib.x) && !isinf(contrib.y) && !isinf(contrib.z)) {
        pixels[s.pixelIndex].color += float4(contrib, 1.0f);
    }
}

// Bump mapping: perturb shading normal using height-map finite differences
#include "KernelsNormals.metalh"

kernel void shade_surface_mirror(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    device const float *lightPMF [[buffer(3)]],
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
    array<texture2d<float>, 127> textures [[texture(0)]],
    texture2d<float> envMap [[texture(127)]],
    device float *envMapMarginalCDF [[buffer(14)]],
    device float *envMapConditionalCDF [[buffer(15)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(16)]],
    constant uint &emissiveTriangleCount [[buffer(17)]],
    device float *emissiveTriangleCDF [[buffer(18)]],
    constant GPU_ShadeFrame &shadeFrame [[buffer(19)]],
    constant uint &pathDepth [[buffer(20)]],
    device uint *surfaceHitIndices [[buffer(21)]],
    device atomic_uint *surfaceHitCount [[buffer(22)]],
    constant uint &surfaceHitQueueCapacity [[buffer(23)]],
    device GPU_ShadowRay *shadowRays [[buffer(24)]],
    device atomic_uint *shadowRayCount [[buffer(25)]],
    constant uint &enableQueuedShadowRays [[buffer(26)]],
    constant uint &shadowQueueCapacity [[buffer(27)]],
    device atomic_uint *shadowQueueOverflowCount [[buffer(28)]],
    device atomic_uint *mediumDebugCounters [[buffer(29)]],
    device const float *rgb2specData [[buffer(30)]],
    uint3 tid [[thread_position_in_grid]]
) {
    uint hitCount = atomic_load_explicit(&surfaceHitCount[0], memory_order_relaxed);
    if (tid.x >= surfaceHitQueueCapacity) return;
    if (tid.x >= hitCount) return;
    uint index = surfaceHitIndices[tid.x];
    
    GPU_Ray ray = rays[index];
    
    if (!ray.active) return;
    
    GPU_Intersection hit = hits[index];
    
    if (hit.materialIndex < 0) return;
    
    // Link back to geometry and material via instanceData
    GPU_InstanceData inst = instanceData[hit.materialIndex];

    // Resolve mix materials: re-derive the same deterministic choice as compact_surface_hits
    GPU_Material resolvedMat;
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, hit.p, materials, textures, resolvedMat);

    float3 geom_n;
    float3 medium_n = float3(0.0f); // geometric normal before it is turned to face the ray
    float2 hit_uv;
    float3 dpdu_w = float3(0.0f);
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        apply_curve_shading_normal(hit, ray.direction, geom_n, n);
        hit_uv = hit.uv;
        dpdu_w = analytic_hit_dpdu(hit);
        n = analytic_material_shading_normal(materials[matIdx], hit, n, geom_n, textures,
            material_bump_footprint(materials[matIdx], shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    } else {
        // Compute geometric normal using offsets
        uint i0 = indices[inst.indexOffset + hit.primitiveIndex * 3];
        uint i1 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 1];
        uint i2 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 2];

        float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
        float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
        float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;

        float3 cp = cross(p1 - p0, p2 - p0);
        geom_n = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0, 1, 0);
        if (instance_swaps_handedness(inst)) geom_n = -geom_n;

        float2 uv0 = uvs[inst.vertexOffset + i0];
        float2 uv1 = uvs[inst.vertexOffset + i1];
        float2 uv2 = uvs[inst.vertexOffset + i2];
        apply_default_triangle_uv(uv0, uv1, uv2);
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;
        dpdu_w = triangle_dpdu(uv0, uv1, uv2, p0, p1, p2);
        if (shadeFrame.tangentBase != 0u) {
            dpdu_w = triangle_shading_tangent(normals, shadeFrame.tangentBase + inst.vertexOffset, i0, i1, i2,
                                              hit.barycentrics, inst, dpdu_w);
        }

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        n = transform_instance_normal(inst, n_obj);
        if (len_n_obj <= 0.0f || length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        // PBRT v4 Triangle: the stored normal decides which side is "outside";
        // the geometric normal follows it (n = FaceForward(n, ns)).
        if (dot(n, geom_n) < 0.0f) { geom_n = -geom_n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = triangle_material_shading_normal(mat_tmp, hit_uv, hit.p, p0, p1, p2, uv0, uv1, uv2, n, geom_n, medium_n, textures,
            material_bump_footprint(mat_tmp, shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = n;

    // Shading
    GPU_Material mat = materials[matIdx];
    // Per-hit roughness from texture programs (image maps, procedurals).
    apply_material_roughness_programs(mat, textures, 127, hit_uv, hit.p, geom_n);

    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }
    if (material_albedo_program(mat) != 0) {
        // The texture tree is evaluated at the hit point; the baked texture above
        // is only the fallback for kernels without program support.
        albedo = eval_material_albedo_program(textures, 127, mat, shadeFrame, pathDepth, ray.origin, ray.direction, hit_uv, hit.p, geom_n)
            * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
        albedo = max(albedo, float3(0.0f));
    }
    float4 albedo_spectral = sample_rgb_spectrum_runtime(albedo, ray.lambda.lambda, rgb2specData);

 // Mirror
        float3 wo = -ray.direction;
        RNG rng_mirror;
        init_rng(&rng_mirror, index, sampleIndex * 3812497ULL + 9187ULL + uint64_t(pathDepth) * 2971ULL);

        // Path regularization: roughen perfect mirror after a non-specular bounce
        float mirrorAlpha = 0.0f;
        if (regularize_path_bsdfs(ray.renderOptions) && ray.anyNonSpecularBounces) {
            mirrorAlpha = 0.1f; // regularize_distribution maps 0 -> clamp(0, 0.1, 0.3) = 0.1
        }

        if (mirrorAlpha >= 1e-3f) {
            // Roughened mirror: sample GGX microfacet distribution
            float3 ss_m = shading_tangent(n, dpdu_w);
            float3 ts_m = cross(n, ss_m);
            float3 wo_l = float3(dot(wo, ss_m), dot(wo, ts_m), dot(wo, n));
            float3 wm = sample_trowbridge_reitz_visible_normal(wo_l, mirrorAlpha, mirrorAlpha, rand_float(&rng_mirror), rand_float(&rng_mirror));
            float3 wi_l = -wo_l + 2.0f * dot(wo_l, wm) * wm;
            if (wo_l.z * wi_l.z <= 0.0f) { rays[index].active = false; return; }
            float3 wi = normalize(wi_l.x * ss_m + wi_l.y * ts_m + wi_l.z * n);

            float D = trowbridge_reitz_D(wm, mirrorAlpha, mirrorAlpha);
            float G = trowbridge_reitz_G(wo_l, wi_l, mirrorAlpha, mirrorAlpha);
            float denom = 4.0f * abs(wo_l.z) * abs(wi_l.z);
            float bounceScalar = (denom > 1e-6f) ? D * G / denom : 0.0f;
            float4 f_bounce_spectral = albedo_spectral * bounceScalar;
            float pdf = trowbridge_reitz_visible_wm_pdf(wo_l, wm, mirrorAlpha, mirrorAlpha) / (4.0f * max(abs(dot(wo_l, wm)), 1e-6f));
            if (pdf <= 1e-8f) { rays[index].active = false; return; }

            float bounceScale = abs(wi_l.z) / max(pdf, 1e-8f);
            rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
            rays[index].direction = wi;
            rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
            rays[index].tMax = 1e30f;
            rays[index].throughput.values *= f_bounce_spectral * bounceScale;
            rays[index].lastSpecularBounce = 0; // No longer specular after regularization
            rays[index].prevRU = ray.prevRU;
            rays[index].prevRL = ray.prevRU / max(pdf, 1e-8f);
            rays[index].anyNonSpecularBounces = true;
            rays[index].etaScale = ray.etaScale;
        } else {
            // Perfect mirror reflection (delta BSDF)
            float3 wi = reflect(-wo, n);
            rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
            rays[index].direction = wi;
            rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
            rays[index].tMax = 1e30f;
            rays[index].throughput.values *= albedo_spectral;
            rays[index].lastSpecularBounce = 1;
            rays[index].prevRU = ray.prevRU;
            rays[index].prevRL = float4(0.0f);
            rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces; // stays specular, propagate unchanged
            rays[index].etaScale = ray.etaScale;
        }

        float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng_mirror, sampleIndex, index,
                                         gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                         ray.rngSeed);
        if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
        }
        // Ray stays active
    
}

kernel void shade_surface_glass(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    device const float *lightPMF [[buffer(3)]],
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
    array<texture2d<float>, 127> textures [[texture(0)]],
    texture2d<float> envMap [[texture(127)]],
    device float *envMapMarginalCDF [[buffer(14)]],
    device float *envMapConditionalCDF [[buffer(15)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(16)]],
    constant uint &emissiveTriangleCount [[buffer(17)]],
    device float *emissiveTriangleCDF [[buffer(18)]],
    constant GPU_ShadeFrame &shadeFrame [[buffer(19)]],
    constant uint &pathDepth [[buffer(20)]],
    device uint *surfaceHitIndices [[buffer(21)]],
    device atomic_uint *surfaceHitCount [[buffer(22)]],
    constant uint &surfaceHitQueueCapacity [[buffer(23)]],
    device GPU_ShadowRay *shadowRays [[buffer(24)]],
    device atomic_uint *shadowRayCount [[buffer(25)]],
    constant uint &enableQueuedShadowRays [[buffer(26)]],
    constant uint &shadowQueueCapacity [[buffer(27)]],
    device atomic_uint *shadowQueueOverflowCount [[buffer(28)]],
    device atomic_uint *mediumDebugCounters [[buffer(29)]],
    device const float *rgb2specData [[buffer(30)]],
    uint3 tid [[thread_position_in_grid]]
) {
    uint hitCount = atomic_load_explicit(&surfaceHitCount[0], memory_order_relaxed);
    if (tid.x >= surfaceHitQueueCapacity) return;
    if (tid.x >= hitCount) return;
    uint index = surfaceHitIndices[tid.x];
    
    GPU_Ray ray = rays[index];
    
    if (!ray.active) return;
    bool diagnosticsEnabled = gpu_diagnostics_enabled(ray.renderOptions);
    
    GPU_Intersection hit = hits[index];
    
    if (hit.materialIndex < 0) return;
    
    // Link back to geometry and material via instanceData
    GPU_InstanceData inst = instanceData[hit.materialIndex];

    // Resolve mix materials: re-derive the same deterministic choice as compact_surface_hits
    GPU_Material resolvedMat;
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, hit.p, materials, textures, resolvedMat);

    float3 geom_n;
    float3 medium_n = float3(0.0f); // geometric normal before it is turned to face the ray
    float2 hit_uv;
    float3 dpdu_w = float3(0.0f);
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        apply_curve_shading_normal(hit, ray.direction, geom_n, n);
        hit_uv = hit.uv;
        dpdu_w = analytic_hit_dpdu(hit);
        n = analytic_material_shading_normal(materials[matIdx], hit, n, geom_n, textures,
            material_bump_footprint(materials[matIdx], shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    } else {
        // Compute geometric normal using offsets
        uint i0 = indices[inst.indexOffset + hit.primitiveIndex * 3];
        uint i1 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 1];
        uint i2 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 2];

        float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
        float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
        float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;

        float3 cp = cross(p1 - p0, p2 - p0);
        geom_n = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0, 1, 0);
        if (instance_swaps_handedness(inst)) geom_n = -geom_n;

        float2 uv0 = uvs[inst.vertexOffset + i0];
        float2 uv1 = uvs[inst.vertexOffset + i1];
        float2 uv2 = uvs[inst.vertexOffset + i2];
        apply_default_triangle_uv(uv0, uv1, uv2);
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;
        dpdu_w = triangle_dpdu(uv0, uv1, uv2, p0, p1, p2);
        if (shadeFrame.tangentBase != 0u) {
            dpdu_w = triangle_shading_tangent(normals, shadeFrame.tangentBase + inst.vertexOffset, i0, i1, i2,
                                              hit.barycentrics, inst, dpdu_w);
        }

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        n = transform_instance_normal(inst, n_obj);
        if (len_n_obj <= 0.0f || length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        // PBRT v4 Triangle: the stored normal decides which side is "outside";
        // the geometric normal follows it (n = FaceForward(n, ns)).
        if (dot(n, geom_n) < 0.0f) { geom_n = -geom_n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = triangle_material_shading_normal(mat_tmp, hit_uv, hit.p, p0, p1, p2, uv0, uv1, uv2, n, geom_n, medium_n, textures,
            material_bump_footprint(mat_tmp, shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = n;

    // Shading
    GPU_Material mat = materials[matIdx];
    // Per-hit roughness from texture programs (image maps, procedurals).
    apply_material_roughness_programs(mat, textures, 127, hit_uv, hit.p, geom_n);

    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }
    if (material_albedo_program(mat) != 0) {
        // The texture tree is evaluated at the hit point; the baked texture above
        // is only the fallback for kernels without program support.
        albedo = eval_material_albedo_program(textures, 127, mat, shadeFrame, pathDepth, ray.origin, ray.direction, hit_uv, hit.p, geom_n)
            * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
        albedo = max(albedo, float3(0.0f));
    }


    if (mat.type == 2) { // Glass / Dielectric (PBRT-like smooth + rough sampling)
        float3 wo = -ray.direction;
        float4 lambdaPDFLocal = ray.lambda.pdf;
        float etaChromaticDelta = max(abs(mat.eta.x - mat.eta.y), abs(mat.eta.y - mat.eta.z));
        if (etaChromaticDelta > 1e-6f) {
            lambdaPDFLocal = terminate_secondary_wavelengths(lambdaPDFLocal);
        }
        float etaMaterial = sample_rgb_unbounded_spectrum_runtime(mat.eta, ray.lambda.lambda.x, rgb2specData);
        if (!isfinite(etaMaterial) || etaMaterial <= 0.0f)
            etaMaterial = mat.eta.x;
        etaMaterial = max(1e-4f, etaMaterial);
        float cosThetaIWorld = dot(wo, n);
        bool entering = cosThetaIWorld > 0.0f;

        float3 ss = shading_tangent(n, dpdu_w);
        float3 ts = cross(n, ss);
        float3 wo_l = float3(dot(wo, ss), dot(wo, ts), dot(wo, n));

        // Check smoothness against raw roughness before the shader's safety clamp.
        bool effectivelySmooth = (etaMaterial == 1.0f) || (max(mat.roughness.x, mat.roughness.y) < 1e-3f);
        float alphax = max(0.001f, mat.roughness.x);
        float alphay = max(0.001f, mat.roughness.y);
        // PBRT v4 path regularization: roughen after first non-specular bounce.
        // DielectricBxDF tests EffectivelySmooth() on the regularized distribution, so
        // smooth glass becomes rough here too (eta == 1 stays a pass-through).
        if (regularize_path_bsdfs(ray.renderOptions) && ray.anyNonSpecularBounces) {
            regularize_distribution(alphax, alphay);
            effectivelySmooth = (etaMaterial == 1.0f) || (max(alphax, alphay) < 1e-3f);
        }
        float3 kt = albedo;
        float3 kr = max(mat.k, float3(0.0f));
        float4 kt_spectral = sample_rgb_unbounded_spectrum_runtime(kt, ray.lambda.lambda, rgb2specData);
        float4 kr_spectral = sample_rgb_unbounded_spectrum_runtime(kr, ray.lambda.lambda, rgb2specData);

        RNG rng;
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
        uint directLightSelectDim = gpu_compact_path_surface_direct_light_select_dim(pathDepth);
        uint directLightSampleDimX = gpu_compact_path_surface_direct_light_sample_dim_x(pathDepth);
        uint directLightSampleDimY = gpu_compact_path_surface_direct_light_sample_dim_y(pathDepth);
        float uc = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                   gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth),
                                   ray.rngSeed);
        float u1 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                   gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth),
                                   ray.rngSeed);
        float u2 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                   gpu_compact_path_surface_indirect_bsdf_sample_dim_y(pathDepth),
                                   ray.rngSeed);

        float3 wi_l = float3(0.0f);
        float3 wi = float3(0.0f);
        float3 f_bounce = float3(0.0f);
        float4 f_bounce_spectral = float4(0.0f);
        float pdf = 0.0f;
        bool isTransmission = false;
        float etap = 1.0f;
        uint lastSpecularBounce = 0u;

        // PBRT-like direct lighting for rough dielectric (non-delta only), with MIS.
        if (!effectivelySmooth) {
            float3 radiance = float3(0.0f);
            RNG rng_dl;
            init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 12345ULL);
            uint directInfiniteSelectDim = gpu_compact_path_surface_direct_infinite_select_dim(pathDepth);
            float lightChoicePMF = 1.0f;
            uint sampledLightIndex = 0u;
            float directInfiniteSelect = 0.0f;
            float directLightSampleX = 0.0f;
            float directLightSampleY = 0.0f;
            float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, -wo, gpu_ray_epsilon_scale(ray.renderOptions));
            if (lightCount > 0u) {
                float uLight = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                               directLightSelectDim, ray.rngSeed);
                directLightSampleX = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                     directLightSampleDimX, ray.rngSeed);
                directLightSampleY = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                     directLightSampleDimY, ray.rngSeed);
                directInfiniteSelect = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                       directInfiniteSelectDim, ray.rngSeed);
                sample_light_index_for_render_options(lightPMF, lightCount, lights, lightCtxP, n,
                                                      emissiveTriangleCount, uLight, ray.renderOptions,
                                                      sampledLightIndex, lightChoicePMF);
            }

            for (uint i = 0; i < lightCount; ++i) {
                if (i != sampledLightIndex) continue;
                if (lightChoicePMF <= 0.0f) continue;
                GPU_Light light = lights[i];
                float3 L;
                float3 Li;
                float dist;
                float p_light_infinite = 1.0f;
                float p_light_area = 0.0f;
                float3 lightPoint = float3(0.0f);
                float3 lightNormal = float3(0.0f, 1.0f, 0.0f);
                bool hasLightEndpoint = false;

                if (light.type == 2) {
                    if (light.environmentMapIndex == 0u) {
                        continue;
                    }
                    sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX),
                                                       float2(directLightSampleY, 0.0f),
                                                       n, light, envMap, envMapMarginalCDF,
                                                       envMapConditionalCDF, lightCtxP,
                                                       L, Li, dist, p_light_infinite);
                } else if (light.type == 0) {
                    float3 toLight = light.position - lightCtxP;
                    dist = length(toLight);
                    L = toLight / dist;
                    Li = light.color / (dist * dist);
                    lightPoint = light.position;
                    lightNormal = -L;
                    hasLightEndpoint = true;
                } else if (light.type == 6) {
                    if (light.texIndex >= 0) {
                        // Match PBRT's single direct-light strategy: sample one emissive primitive
                        // when the chosen light is area-like, instead of running a second NEE loop.
                        float uPick = directInfiniteSelect;
                        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                        if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                            sample_emissive_triangle_for_light_area(&rng_dl, lightCtxP, n, emissiveTriangles,
                                                               emissiveTriangleCount,
                                                               rangeStart, rangeEnd, uPick,
                                                               float2(directLightSampleX, directLightSampleY),
                                                               L, Li, dist, p_light_area, lightPoint, lightNormal);
                        } else {
                            sample_emissive_triangle(&rng_dl, lightCtxP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                        }
                    } else {
                        sample_area_light_with_uv(&rng_dl, lightCtxP, light,
                                                  float2(directLightSampleX, directLightSampleY),
                                                  true, L, Li, dist, p_light_area,
                                                  lightPoint, lightNormal);
                    }
                    hasLightEndpoint = true;
                } else if (light.type == 1) {
                    L = normalize(light.direction);
                    Li = light.color;
                    dist = infinite_light_shadow_distance(light);
                } else if (light.type == 3) {
                    float3 toLight = light.position - lightCtxP;
                    dist = length(toLight);
                    L = toLight / dist;
                    float3 wLocal = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                float cosThetaLight = wLocal.z;
                    float falloff = 0.0f;
                    float cosTotalWidth = light.coneAngles.x;
                    float cosFalloffStart = light.coneAngles.y;
                    if (cosThetaLight >= cosFalloffStart) {
                        falloff = 1.0f;
                    } else if (cosThetaLight > cosTotalWidth && cosTotalWidth != cosFalloffStart) {
                        falloff = pbrt_smooth_step(cosThetaLight, cosTotalWidth, cosFalloffStart);
                    }
                    Li = (light.color * falloff) / (dist * dist);
                    lightPoint = light.position;
                    lightNormal = -L;
                    hasLightEndpoint = true;
                } else if (light.type == 4) {
                    float3 toLight = light.position - lightCtxP;
                    dist = length(toLight);
                    L = toLight / dist;
                    float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                    float phi = atan2(localDir.y, localDir.x);
                    if (phi < 0) phi += 2.0f * M_PI_F;
                    float2 uv = goniometric_light_uv(localDir);
                    float4 texColor = float4(1.0f);
                    if (light.texIndex >= 0 && light.texIndex < 127) {
                        constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                        texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                    }
                    Li = (light.color * float3(goniometric_light_scale(texColor))) / (dist * dist);
                    lightPoint = light.position;
                    lightNormal = -L;
                    hasLightEndpoint = true;
                } else if (light.type == 5) {
                    float3 toLight = light.position - lightCtxP;
                    dist = length(toLight);
                    L = toLight / dist;
                    float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                    if (localDir.z < 0.0f) {
                        Li = float3(0.0f);
                    } else {
                        float x = localDir.x / localDir.z;
                        float y = localDir.y / localDir.z;
                        float2 projExtent = projection_light_half_extent(light);
                        if (abs(x) > projExtent.x || abs(y) > projExtent.y) {
                            Li = float3(0.0f);
                        } else {
                            float2 uv = float2(x / (2.0f * projExtent.x) + 0.5f, 0.5f - y / (2.0f * projExtent.y));
                            float4 texColor = float4(1.0f);
                            if (light.texIndex >= 0 && light.texIndex < 127) {
                                constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                                texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                            }
                            Li = (light.color * texColor.xyz) / (dist * dist);
                        }
                    }
                    lightPoint = light.position;
                    lightNormal = -L;
                    hasLightEndpoint = true;
                } else {
                    L = normalize(light.direction);
                    Li = light.color;
                    dist = infinite_light_shadow_distance(light);
                }
                float3 wi_dl = L;
                float3 wi_l_dl = float3(dot(wi_dl, ss), dot(wi_dl, ts), dot(wi_dl, n));
                float3 f_dl;
                float p_bsdf_dl;
                if (!eval_rough_dielectric_f_pdf(wo_l, wi_l_dl, etaMaterial, alphax, alphay, kr, kt, BXDF_REFLECTION_FLAG | BXDF_TRANSMISSION_FLAG, f_dl, p_bsdf_dl)) {
                    continue;
                }

                bool useMIS = light_uses_mis(lights[i]);
                float lightPDF = lightChoicePMF;
                if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
                else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
                float bsdfPDF = useMIS ? p_bsdf_dl : 0.0f;
                float lightPDFForMIS = max(lightPDF, 1e-8f);
                float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
                float4 prevRUForShadow = max(ray.prevRU, float4(0.0f));
                float4 r_u_shadow = prevRUForShadow * bsdfPDFForMIS;
                float4 r_l_shadow = prevRUForShadow * lightPDFForMIS;
                float directDenomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));

                float4 f_dl_spectral = sample_rgb_unbounded_spectrum_runtime(f_dl, ray.lambda.lambda, rgb2specData);
                float4 fCosSpectral = f_dl_spectral * absCosTheta(wi_l_dl);
                float4 unoccludedPacket = spectral_direct_packet_light_spectral_f(ray.throughput.values, ray.lambda.lambda, light, Li, fCosSpectral, rgb2specData);
                float3 shadowOrigin;
                float3 shadowDirection;
                float shadowMaxDistance;
                setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                     shadowOrigin, shadowDirection, shadowMaxDistance, gpu_ray_epsilon_scale(ray.renderOptions));

                bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                if (useQueuedShadow) {
                    uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                    if (out < shadowQueueCapacity) {
                        GPU_ShadowRay s;
                        s.origin = shadowOrigin;
                        s.direction = shadowDirection;
                        s.maxDistance = shadowMaxDistance;
                        s.pixelIndex = index;
                        s.contribution = unoccludedPacket;
                        s.lambda.lambda = ray.lambda.lambda;
                        s.lambda.pdf = lambdaPDFLocal;
                        s.mediumIndex = spawned_ray_medium(s.direction, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                        s.r_u = r_u_shadow;
                        s.r_l = r_l_shadow;
                        shadowRays[out] = s;
                    } else {
                        atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                        raytracing::ray shadowRay;
                        shadowRay.origin = shadowOrigin;
                        shadowRay.direction = shadowDirection;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                            float denom = directDenomMIS;
                            radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, lambdaPDFLocal, rgb2specData) / denom;
                        }
                    }
                } else {
                    raytracing::ray shadowRay;
                    shadowRay.origin = shadowOrigin;
                    shadowRay.direction = shadowDirection;
                    shadowRay.min_distance = 0.0f;
                    shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                        float denom = directDenomMIS;
                        radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, lambdaPDFLocal, rgb2specData) / denom;
                    }
                }
            }

            float3 addedLight = clamp_max_component(radiance, rgb2specData);
            if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
                !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
                pixels[index].color += float4(addedLight, 1.0f);
            }
        }

        if (effectivelySmooth) {
            float R = fresnel_dielectric(wo_l.z, 1.0f, etaMaterial);
            float T = 1.0f - R;
            float pr = has_spectrum_energy(kr) ? R : 0.0f;
            float pt = has_spectrum_energy(kt) ? T : 0.0f;
            float sum = pr + pt;
            if (sum <= 1e-7f) { rays[index].active = false; return; }

            // For delta BSDFs, compute f*|cos|/pdf analytically to avoid
            // numerically unstable intermediate division by cos(theta).
            // PBRT v4: weight = f * |cos_i| / pdf, where f = R/|cos_i| and pdf = pr/sum
            //   => weight = R / (pr/sum) = R*sum/pr.  Since pr=R: weight = sum.
            // The material color (kr/kt) is applied via spectral conversion below.
            float4 deltaWeightSpectral;

            if (uc < (pr / sum)) {
                wi_l = float3(-wo_l.x, -wo_l.y, wo_l.z);
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * n);
                pdf = pr / sum;
                // Analytic: kr * R / pdf = kr * R * sum / pr = kr * sum (since pr = R)
                deltaWeightSpectral = kr_spectral * (R * sum / pr);
                lastSpecularBounce = 1u;
            } else {
                float etaRefract = etaMaterial;
                float3 nRefract = float3(0.0f, 0.0f, 1.0f);
                float cosThetaI = dot(nRefract, wo_l);
                if (cosThetaI < 0.0f) {
                    etaRefract = 1.0f / etaRefract;
                    cosThetaI = -cosThetaI;
                    nRefract = -nRefract;
                }
                float sin2ThetaI = max(0.0f, 1.0f - cosThetaI * cosThetaI);
                float sin2ThetaT = sin2ThetaI / max(1e-8f, etaRefract * etaRefract);
                if (sin2ThetaT >= 1.0f) { rays[index].active = false; return; }

                float cosThetaT = sqrt(max(0.0f, 1.0f - sin2ThetaT));
                wi_l = -wo_l / etaRefract + (cosThetaI / etaRefract - cosThetaT) * nRefract;
                if (wi_l.x == 0.0f && wi_l.y == 0.0f && wi_l.z == 0.0f) { rays[index].active = false; return; }
                wi_l = normalize(wi_l);
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * n);

                etap = etaRefract;
                pdf = pt / sum;
                // Analytic: kt * T / (eta² * pdf) = kt * T * sum / (eta² * pt)
                // Since pt = T: deltaWeight = kt * sum / eta²
                deltaWeightSpectral = kt_spectral * (T * sum / pt) / max(1e-8f, etap * etap);
                isTransmission = true;
                lastSpecularBounce = 1u;
            }

            // Apply delta weight directly (no bounceScale needed — cos already cancelled)
            rays[index].throughput.values *= deltaWeightSpectral;
            if (isnan(rays[index].throughput.values.x) || isnan(rays[index].throughput.values.y) || isnan(rays[index].throughput.values.z) ||
                isinf(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.y) || isinf(rays[index].throughput.values.z)) {
                rays[index].active = false;
                return;
            }

            rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
            rays[index].direction = wi;
            rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
            rays[index].tMax = 1e30f;
            rays[index].lambda.pdf = lambdaPDFLocal;
            rays[index].lastSpecularBounce = lastSpecularBounce;
            rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces; // stays specular
            rays[index].prevRU = ray.prevRU;
            rays[index].prevRL = float4(0.0f); // delta BSDF

            rays[index].etaScale = isTransmission ? ray.etaScale * (etap * etap) : ray.etaScale;

            float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                             gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                             ray.rngSeed);
            if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
                rays[index].active = false;
            }
            return;
        } else {
            float3 wm = sample_trowbridge_reitz_visible_normal(wo_l, alphax, alphay, u1, u2);
            float R = fresnel_dielectric(dot(wo_l, wm), 1.0f, etaMaterial);
            float T = 1.0f - R;
            float pr = has_spectrum_energy(kr) ? R : 0.0f;
            float pt = has_spectrum_energy(kt) ? T : 0.0f;
            float sum = pr + pt;
            if (sum <= 1e-7f) { rays[index].active = false; return; }

            if (uc < (pr / sum)) {
                wi_l = -wo_l + 2.0f * dot(wo_l, wm) * wm;
                if (wo_l.z * wi_l.z <= 0.0f) { rays[index].active = false; return; }
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * n);
                float3 f_eval = float3(0.0f);
                float pdf_eval = 0.0f;
                if (!eval_rough_dielectric_f_pdf(wo_l, wi_l, etaMaterial, alphax, alphay, kr, kt, BXDF_REFLECTION_FLAG | BXDF_TRANSMISSION_FLAG, f_eval, pdf_eval)) {
                    rays[index].active = false;
                    return;
                }
                f_bounce = f_eval;
                f_bounce_spectral = sample_rgb_unbounded_spectrum_runtime(f_eval, ray.lambda.lambda, rgb2specData);
                pdf = pdf_eval;
                lastSpecularBounce = 0u;
            } else {
                float etaRefract = etaMaterial;
                float3 nRefract = wm;
                float cosThetaI = dot(nRefract, wo_l);
                if (cosThetaI < 0.0f) {
                    etaRefract = 1.0f / etaRefract;
                    cosThetaI = -cosThetaI;
                    nRefract = -nRefract;
                }
                float sin2ThetaI = max(0.0f, 1.0f - cosThetaI * cosThetaI);
                float sin2ThetaT = sin2ThetaI / max(1e-8f, etaRefract * etaRefract);
                if (sin2ThetaT >= 1.0f) { rays[index].active = false; return; }

                float cosThetaT = sqrt(max(0.0f, 1.0f - sin2ThetaT));
                wi_l = -wo_l / etaRefract + (cosThetaI / etaRefract - cosThetaT) * nRefract;
                if (wi_l.x == 0.0f && wi_l.y == 0.0f && wi_l.z == 0.0f) { rays[index].active = false; return; }
                wi_l = normalize(wi_l);
                if (wo_l.z * wi_l.z > 0.0f || wi_l.z == 0.0f) { rays[index].active = false; return; }
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * n);
                etap = etaRefract;
                float3 f_eval = float3(0.0f);
                float pdf_eval = 0.0f;
                if (!eval_rough_dielectric_f_pdf(wo_l, wi_l, etaMaterial, alphax, alphay, kr, kt, BXDF_REFLECTION_FLAG | BXDF_TRANSMISSION_FLAG, f_eval, pdf_eval)) {
                    rays[index].active = false;
                    return;
                }
                f_bounce = f_eval;
                f_bounce_spectral = sample_rgb_unbounded_spectrum_runtime(f_eval, ray.lambda.lambda, rgb2specData);
                pdf = pdf_eval;
                isTransmission = true;
                lastSpecularBounce = 0u;
            }
        }

        if (pdf <= 1e-8f || isnan(pdf) || isinf(pdf)) { rays[index].active = false; return; }
        float bounceScale = abs(wi_l.z) / max(pdf, 1e-8f);
        rays[index].throughput.values *= f_bounce_spectral * bounceScale;
        if (isnan(rays[index].throughput.values.x) || isnan(rays[index].throughput.values.y) || isnan(rays[index].throughput.values.z) ||
            isinf(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.y) || isinf(rays[index].throughput.values.z)) {
            rays[index].active = false;
            return;
        }

        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
        rays[index].direction = wi;
        rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
        rays[index].tMax = 1e30f;
        rays[index].lambda.pdf = lambdaPDFLocal;
        rays[index].lastSpecularBounce = lastSpecularBounce;
        rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces || (lastSpecularBounce == 0u);
        rays[index].prevRU = ray.prevRU;
        if (lastSpecularBounce != 0u) {
            rays[index].prevRL = float4(0.0f);
        } else {
            // PBRT alignment: use BSDF PDF for MIS denominator state update.
            float3 f_mis_dummy = float3(0.0f);
            float pdf_mis = 0.0f;
            if (!eval_rough_dielectric_f_pdf(wo_l, wi_l, etaMaterial, alphax, alphay, kr, kt,
                                             BXDF_REFLECTION_FLAG | BXDF_TRANSMISSION_FLAG,
                                             f_mis_dummy, pdf_mis)) {
                rays[index].active = false;
                return;
            }
            rays[index].prevRL = ray.prevRU / max(pdf_mis, 1e-8f);
        }

        if (isTransmission) {
            int resolvedMedium = rays[index].mediumIndex;
            rays[index].etaScale = ray.etaScale * (etap * etap);
            increment_gpu_debug_counter(mediumDebugCounters, 0u, diagnosticsEnabled);
            int targetMedium = entering ? inst.insideMediumIndex : inst.outsideMediumIndex;
            int otherSideMedium = entering ? inst.outsideMediumIndex : inst.insideMediumIndex;
            if (targetMedium >= 0) {
                if (entering) increment_gpu_debug_counter(mediumDebugCounters, 1u, diagnosticsEnabled);
                else increment_gpu_debug_counter(mediumDebugCounters, 2u, diagnosticsEnabled);
            } else if (otherSideMedium >= 0) {
                increment_gpu_debug_counter(mediumDebugCounters, 3u, diagnosticsEnabled);
            } else {
                increment_gpu_debug_counter(mediumDebugCounters, 4u, diagnosticsEnabled);
            }
            if (resolvedMedium == ray.mediumIndex) {
                increment_gpu_debug_counter(mediumDebugCounters, 5u, diagnosticsEnabled);
            }
        } else {
            rays[index].etaScale = ray.etaScale;
        }

        float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                         gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                         ray.rngSeed);
        if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
        }
        return;
    
    } else if (mat.type == 5) { // ThinDielectric (PBRT ThinDielectricBxDF)
        float3 wo = -ray.direction;
        float4 lambdaPDFLocal = ray.lambda.pdf;
        float etaChromaticDelta = max(abs(mat.eta.x - mat.eta.y), abs(mat.eta.y - mat.eta.z));
        if (etaChromaticDelta > 1e-6f) {
            lambdaPDFLocal = terminate_secondary_wavelengths(lambdaPDFLocal);
        }
        float etaMaterial = sample_rgb_unbounded_spectrum_runtime(mat.eta, ray.lambda.lambda.x, rgb2specData);
        if (!isfinite(etaMaterial) || etaMaterial <= 0.0f)
            etaMaterial = mat.eta.x;
        etaMaterial = max(1e-4f, etaMaterial);
        float4 unit_spectral = float4(1.0f);

        float3 ss = shading_tangent(n, dpdu_w);
        float3 ts = cross(n, ss);
        float3 wo_l = float3(dot(wo, ss), dot(wo, ts), dot(wo, n));

        RNG rng;
        // Transmission through a thin sheet keeps the ray's direction, so a seed built from
        // the direction alone would repeat at the next sheet and make the same
        // reflect-or-transmit choice there. The path depth keeps the choices independent.
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y)
                              + (ulong)pathDepth * 0x9E3779B97F4A7C15ULL);
        float uc = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                   gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth),
                                   ray.rngSeed);

        float cosWo = max(1e-6f, abs(wo_l.z));
        float R = fresnel_dielectric(cosWo, 1.0f, etaMaterial);
        float T = 1.0f - R;
        if (R < 1.0f) {
            // PBRT thin-interface multiple internal reflections between the two sides.
            R += (T * T) * R / max(1e-8f, 1.0f - R * R);
            T = 1.0f - R;
        }

        float pr = R;
        float pt = T;
        float sum = pr + pt;
        if (sum <= 1e-7f) { rays[index].active = false; return; }

        float3 wi_l;
        float3 wi;
        // Compute delta weight analytically (f*|cos|/pdf) to avoid division by cos
        float4 deltaWeightSpectral;

        if (uc < (pr / sum)) {
            wi_l = float3(-wo_l.x, -wo_l.y, wo_l.z);
            wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * n);
            // Analytic: R / (pr/sum) = R*sum/pr. Since pr=R: = sum
            deltaWeightSpectral = unit_spectral * (R * sum / pr);
            rays[index].lastSpecularBounce = 1u;
            rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces;
            rays[index].etaScale = ray.etaScale;
        } else {
            // Thin dielectric transmission keeps direction through the sheet (no refraction).
            wi = -wo;
            wi_l = float3(dot(wi, ss), dot(wi, ts), dot(wi, n));
            // Analytic: T / (pt/sum) = T*sum/pt. Since pt=T: = sum
            deltaWeightSpectral = unit_spectral * (T * sum / pt);
            rays[index].lastSpecularBounce = 1u;
            rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces;
            rays[index].etaScale = ray.etaScale;
        }

        if (any(isnan(deltaWeightSpectral)) || any(isinf(deltaWeightSpectral))) {
            rays[index].active = false;
            return;
        }

        // Apply delta weight directly (no bounceScale — cos already cancelled analytically)
        rays[index].throughput.values *= deltaWeightSpectral;

        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
        rays[index].direction = wi;
        rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
        rays[index].tMax = 1e30f;
        rays[index].lambda.pdf = lambdaPDFLocal;
        rays[index].prevRU = ray.prevRU;
        rays[index].prevRL = float4(0.0f);

        float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                         gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                         ray.rngSeed);
        if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
        }
        return;
    
    }
}

kernel void shade_surface_metal(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    device const float *lightPMF [[buffer(3)]],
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
    array<texture2d<float>, 127> textures [[texture(0)]],
    texture2d<float> envMap [[texture(127)]],
    device float *envMapMarginalCDF [[buffer(14)]],
    device float *envMapConditionalCDF [[buffer(15)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(16)]],
    constant uint &emissiveTriangleCount [[buffer(17)]],
    device float *emissiveTriangleCDF [[buffer(18)]],
    constant GPU_ShadeFrame &shadeFrame [[buffer(19)]],
    constant uint &pathDepth [[buffer(20)]],
    device uint *surfaceHitIndices [[buffer(21)]],
    device atomic_uint *surfaceHitCount [[buffer(22)]],
    constant uint &surfaceHitQueueCapacity [[buffer(23)]],
    device GPU_ShadowRay *shadowRays [[buffer(24)]],
    device atomic_uint *shadowRayCount [[buffer(25)]],
    constant uint &enableQueuedShadowRays [[buffer(26)]],
    constant uint &shadowQueueCapacity [[buffer(27)]],
    device atomic_uint *shadowQueueOverflowCount [[buffer(28)]],
    device const float *spectralConductorData [[buffer(29)]],
    device const float *rgb2specData [[buffer(30)]],
    uint3 tid [[thread_position_in_grid]]
) {
    uint hitCount = atomic_load_explicit(&surfaceHitCount[0], memory_order_relaxed);
    if (tid.x >= surfaceHitQueueCapacity) return;
    if (tid.x >= hitCount) return;
    uint index = surfaceHitIndices[tid.x];
    
    GPU_Ray ray = rays[index];
    
    if (!ray.active) return;
    
    GPU_Intersection hit = hits[index];
    
    if (hit.materialIndex < 0) return;
    
    // Link back to geometry and material via instanceData
    GPU_InstanceData inst = instanceData[hit.materialIndex];

    // Resolve mix materials: re-derive the same deterministic choice as compact_surface_hits
    GPU_Material resolvedMat;
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, hit.p, materials, textures, resolvedMat);

    float3 geom_n;
    float3 medium_n = float3(0.0f); // geometric normal before it is turned to face the ray
    float2 hit_uv;
    float3 dpdu_w = float3(0.0f);
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        apply_curve_shading_normal(hit, ray.direction, geom_n, n);
        hit_uv = hit.uv;
        dpdu_w = analytic_hit_dpdu(hit);
        n = analytic_material_shading_normal(materials[matIdx], hit, n, geom_n, textures,
            material_bump_footprint(materials[matIdx], shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    } else {
        // Compute geometric normal using offsets
        uint i0 = indices[inst.indexOffset + hit.primitiveIndex * 3];
        uint i1 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 1];
        uint i2 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 2];

        float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
        float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
        float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;

        float3 cp = cross(p1 - p0, p2 - p0);
        geom_n = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0, 1, 0);
        if (instance_swaps_handedness(inst)) geom_n = -geom_n;

        float2 uv0 = uvs[inst.vertexOffset + i0];
        float2 uv1 = uvs[inst.vertexOffset + i1];
        float2 uv2 = uvs[inst.vertexOffset + i2];
        apply_default_triangle_uv(uv0, uv1, uv2);
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;
        dpdu_w = triangle_dpdu(uv0, uv1, uv2, p0, p1, p2);
        if (shadeFrame.tangentBase != 0u) {
            dpdu_w = triangle_shading_tangent(normals, shadeFrame.tangentBase + inst.vertexOffset, i0, i1, i2,
                                              hit.barycentrics, inst, dpdu_w);
        }

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        n = transform_instance_normal(inst, n_obj);
        if (len_n_obj <= 0.0f || length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        // PBRT v4 Triangle: the stored normal decides which side is "outside";
        // the geometric normal follows it (n = FaceForward(n, ns)).
        if (dot(n, geom_n) < 0.0f) { geom_n = -geom_n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = triangle_material_shading_normal(mat_tmp, hit_uv, hit.p, p0, p1, p2, uv0, uv1, uv2, n, geom_n, medium_n, textures,
            material_bump_footprint(mat_tmp, shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    }
    // PBRT v4's conductor BxDF is two-sided: flip the frame to the side the
    // ray arrives from so direct lighting and BSDF sampling agree on
    // back-facing hits.
    medium_n = geom_n;
        if (dot(geom_n, ray.direction) > 0.0f) { geom_n = -geom_n; n = -n; }
    // PBRT v4 evaluates the BSDF in the shading frame (ConductorBxDF::f
    // SameHemisphere): with the view direction below a bumped or interpolated
    // normal, reflection happens on that side.
    if (dot(n, ray.direction) > 0.0f) { n = -n; }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = n;

    // Shading
    GPU_Material mat = materials[matIdx];
    // Per-hit roughness from texture programs (image maps, procedurals).
    apply_material_roughness_programs(mat, textures, 127, hit_uv, hit.p, geom_n);
    uint emissiveSampleCount = max(shadeFrame.emissiveNEESamples, 1u);
    
    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
        apply_conductor_reflectance(mat, albedo);
    }
    if (material_albedo_program(mat) != 0) {
        // The texture tree is evaluated at the hit point; the baked texture above
        // is only the fallback for kernels without program support.
        albedo = eval_material_albedo_program(textures, 127, mat, shadeFrame, pathDepth, ray.origin, ray.direction, hit_uv, hit.p, geom_n)
            * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
        albedo = max(albedo, float3(0.0f));
        apply_conductor_reflectance(mat, albedo);
    }
    
 // Metal
        float3 wo = -ray.direction;

        // Effectively smooth conductor: use delta reflection with conductor Fresnel
        // pbrt-v4 ConductorBxDF: a smooth conductor is a perfect mirror at every depth.
        // Only path regularization (after a non-specular bounce) turns it into a
        // rough lobe.
        bool effectivelySmooth = (max(mat.roughness.x, mat.roughness.y) < 1e-3f);
        bool regularizedHere = regularize_path_bsdfs(ray.renderOptions) && ray.anyNonSpecularBounces;
        if (effectivelySmooth && !regularizedHere) {
            float3 wi = reflect(-wo, n);
            float cosTheta = abs(dot(wo, n));
            float4 F = fresnel_conductor_spectral_raw(cosTheta, mat, ray.lambda.lambda, spectralConductorData, rgb2specData);
            rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
            rays[index].direction = wi;
            rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
            rays[index].tMax = 1e30f;
            rays[index].throughput.values *= F;
            rays[index].lastSpecularBounce = 1;
            rays[index].prevRU = ray.prevRU;
            rays[index].prevRL = float4(0.0f);
            rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces;
            rays[index].etaScale = ray.etaScale;
            RNG rng_smooth;
            init_rng(&rng_smooth, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x));
            float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng_smooth, sampleIndex, index,
                                             gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                             ray.rngSeed);
            if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
                rays[index].active = false;
            }
            return;
        }

        float3 ss = shading_tangent(n, dpdu_w);
        float3 ts = cross(n, ss);

        float alphax = max(0.001f, mat.roughness.x);
        float alphay = max(0.001f, mat.roughness.y);
        // PBRT v4 path regularization
        if (regularize_path_bsdfs(ray.renderOptions) && ray.anyNonSpecularBounces) {
            regularize_distribution(alphax, alphay);
        }

        float3 wo_l = float3(dot(wo, ss), dot(wo, ts), dot(wo, n));
        
        // Direct Lighting (Shadow Rays)
        float3 radiance = float3(0, 0, 0);
        RNG rng_dl;
        init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 12345ULL);
        uint directLightSelectDim = gpu_compact_path_surface_direct_light_select_dim(pathDepth);
        uint directLightSampleDimX = gpu_compact_path_surface_direct_light_sample_dim_x(pathDepth);
        uint directLightSampleDimY = gpu_compact_path_surface_direct_light_sample_dim_y(pathDepth);
        uint directInfiniteSelectDim = gpu_compact_path_surface_direct_infinite_select_dim(pathDepth);
        float p_light_infinite = 1.0f;
        float lightChoicePMF = 1.0f;
        uint sampledLightIndex = 0u;
        float directInfiniteSelect = 0.0f;
        float directLightSampleX = 0.0f;
        float directLightSampleY = 0.0f;
        float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo, gpu_ray_epsilon_scale(ray.renderOptions));
        if (lightCount > 0u) {
            float uLight = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                           directLightSelectDim, ray.rngSeed);
            directLightSampleX = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                 directLightSampleDimX, ray.rngSeed);
            directLightSampleY = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                 directLightSampleDimY, ray.rngSeed);
            directInfiniteSelect = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                   directInfiniteSelectDim, ray.rngSeed);
            sample_light_index_for_render_options(lightPMF, lightCount, lights, lightCtxP, n,
                                                  emissiveTriangleCount, uLight, ray.renderOptions,
                                                  sampledLightIndex, lightChoicePMF);
        }
        for (uint i = 0; i < lightCount; ++i) {
            if (i != sampledLightIndex) continue;
            if (lightChoicePMF <= 0.0f) continue;
            GPU_Light light = lights[i];
            float3 L;
            float3 Li;
            float dist;
            float p_light_area = 0.0f;
            float3 lightPoint = float3(0.0f);
            float3 lightNormal = float3(0.0f, 1.0f, 0.0f);
            bool hasLightEndpoint = false;
            
            if (light.type == 2) {
                // Align with PBRT volpath's allowIncompletePDF behavior for uniform infinite lights.
                // If no environment map is present, escaped-ray contribution handles this path.
                if (light.environmentMapIndex == 0u) {
                    continue;
                }
                sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX),
                                                   float2(directLightSampleY, 0.0f),
                                                   n, light, envMap, envMapMarginalCDF,
                                                   envMapConditionalCDF, lightCtxP,
                                                   L, Li, dist, p_light_infinite);
            } else if (light.type == 0) {
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 6) { // Diffuse area (approximate center+normal model)
                if (light.texIndex >= 0) {
                    float uPick = directInfiniteSelect;
                    uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light_area(&rng_dl, lightCtxP, n, emissiveTriangles,
                                                           emissiveTriangleCount,
                                                           rangeStart, rangeEnd, uPick,
                                                           float2(directLightSampleX, directLightSampleY),
                                                           L, Li, dist, p_light_area, lightPoint, lightNormal);
                    } else {
                        sample_emissive_triangle(&rng_dl, lightCtxP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                } else {
                    sample_area_light_with_uv(&rng_dl, lightCtxP, light,
                                              float2(directLightSampleX, directLightSampleY),
                                              true, L, Li, dist, p_light_area,
                                              lightPoint, lightNormal);
                }
                hasLightEndpoint = true;
            } else if (light.type == 1) { // Distant
                L = normalize(light.direction);
                Li = light.color;
                dist = infinite_light_shadow_distance(light);
            } else if (light.type == 3) { // Spot
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 wLocal = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                float cosThetaLight = wLocal.z;
                float falloff = 0.0f;
                float cosTotalWidth = light.coneAngles.x;
                float cosFalloffStart = light.coneAngles.y;
                if (cosThetaLight >= cosFalloffStart) {
                    falloff = 1.0f;
                } else if (cosThetaLight > cosTotalWidth && cosTotalWidth != cosFalloffStart) {
                    falloff = pbrt_smooth_step(cosThetaLight, cosTotalWidth, cosFalloffStart);
                }
                Li = (light.color * falloff) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 4) { // Goniometric
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0) phi += 2.0f * M_PI_F;
                float2 uv = goniometric_light_uv(localDir);
                float4 texColor = float4(1.0f);
                if (light.texIndex >= 0 && light.texIndex < 127) {
                    constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                    texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                }
                Li = (light.color * float3(goniometric_light_scale(texColor))) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 5) { // Projection
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float2 projExtent = projection_light_half_extent(light);
                    if (abs(x) > projExtent.x || abs(y) > projExtent.y) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * projExtent.x) + 0.5f, 0.5f - y / (2.0f * projExtent.y));
                        float4 texColor = float4(1.0f);
                        if (light.texIndex >= 0 && light.texIndex < 127) {
                            constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                            texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                        }
                        Li = (light.color * texColor.xyz) / (dist * dist);
                    }
                }
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else {
                L = normalize(light.direction);
                Li = light.color;
                dist = infinite_light_shadow_distance(light);
            }
            float3 wi = L;
            float3 wi_l = float3(dot(wi, ss), dot(wi, ts), dot(wi, n));
            float3 wh_l = wo_l + wi_l;
            if (wh_l.x != 0.0f || wh_l.y != 0.0f || wh_l.z != 0.0f) {
                wh_l = normalize(wh_l);
                if (wh_l.z < 0.0f) wh_l = -wh_l;
                
                float denom = 4.0f * abs(wi_l.z) * abs(wo_l.z);
                if (denom > 1e-6f) {
                    float4 F_light = fresnel_conductor_spectral_raw(abs(dot(wi_l, wh_l)), mat, ray.lambda.lambda, spectralConductorData, rgb2specData);
                    float D_light = trowbridge_reitz_D(wh_l, alphax, alphay);
                    float G_light = trowbridge_reitz_G(wo_l, wi_l, alphax, alphay);
                    float4 f_light = F_light * D_light * G_light / denom;

                    // MIS Weight for Direct Light Sample
                    bool useMIS = light_uses_mis(lights[i]);
                    float p_spec = trowbridge_reitz_visible_wm_pdf(wo_l, wh_l, alphax, alphay) / (4.0f * max(abs(dot(wo_l, wh_l)), 1e-6f));
                    float cosTheta = max(0.0f, dot(n, wi));
                    float lightPDF = lightChoicePMF;
                    if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
                    else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
                    float bsdfPDF = useMIS ? p_spec : 0.0f;
                    float lightPDFForMIS = max(lightPDF, 1e-8f);
                    float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
                    float4 prevRUForShadow = max(ray.prevRU, float4(0.0f));
                    float4 r_u_shadow = prevRUForShadow * bsdfPDFForMIS;
                    float4 r_l_shadow = prevRUForShadow * lightPDFForMIS;
                    float directDenomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                    float4 fCosWeightedSpectral = f_light * cosTheta;
                    float4 unoccludedPacket = spectral_direct_packet_light_spectral_f(ray.throughput.values, ray.lambda.lambda, light, Li, fCosWeightedSpectral, rgb2specData);

                    float3 shadowOrigin;
                    float3 shadowDirection;
                    float shadowMaxDistance;
                    setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                         shadowOrigin, shadowDirection, shadowMaxDistance, gpu_ray_epsilon_scale(ray.renderOptions));

                    bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                    if (useQueuedShadow) {
                        uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                        if (out < shadowQueueCapacity) {
                            GPU_ShadowRay s;
                            s.origin = shadowOrigin;
                            s.direction = shadowDirection;
                            s.maxDistance = shadowMaxDistance;
                            s.pixelIndex = index;
                            s.contribution = unoccludedPacket;
                            s.lambda.lambda = ray.lambda.lambda;
                            s.lambda.pdf = ray.lambda.pdf;
                            s.mediumIndex = spawned_ray_medium(s.direction, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                            s.r_u = r_u_shadow;
                            s.r_l = r_l_shadow;
                            shadowRays[out] = s;
                        } else {
                            atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                            raytracing::ray shadowRay;
                            shadowRay.origin = shadowOrigin;
                            shadowRay.direction = shadowDirection;
                            shadowRay.min_distance = 0.0f;
                            shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                                float denomMIS = directDenomMIS;
                                radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData) / denomMIS;
                            }
                        }
                    } else {
                        raytracing::ray shadowRay;
                        shadowRay.origin = shadowOrigin;
                        shadowRay.direction = shadowDirection;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                            float denomMIS = directDenomMIS;
                            radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData) / denomMIS;
                        }
                    }
                }
            }
        }

        // Stratified emissive-triangle NEE with MIS against the metal BSDF PDF.
        if (false && emissiveTriangleCount > 0) {
            float invEmissiveSamples = 1.0f / float(emissiveSampleCount);
            for (uint s = 0; s < emissiveSampleCount; ++s) {
                float uPick = (float(s) + rand_float(&rng_dl)) * invEmissiveSamples;
                float3 L_emit;
                float3 Li_emit;
                float dist_emit;
                float p_light_emit;
                sample_emissive_triangle(&rng_dl, lightCtxP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L_emit, Li_emit, dist_emit, p_light_emit);
                if (p_light_emit > 0.0f && (Li_emit.x > 0.0f || Li_emit.y > 0.0f || Li_emit.z > 0.0f)) {
                    float3 wi = L_emit;
                    float3 wi_l = float3(dot(wi, ss), dot(wi, ts), dot(wi, n));
                    float3 wh_l = wo_l + wi_l;
                    if (wh_l.x != 0.0f || wh_l.y != 0.0f || wh_l.z != 0.0f) {
                        wh_l = normalize(wh_l);
                        if (wh_l.z < 0.0f) wh_l = -wh_l;
                        float denom = 4.0f * abs(wi_l.z) * abs(wo_l.z);
                        if (denom > 1e-6f) {
                            float4 F_light = fresnel_conductor_spectral_raw(abs(dot(wi_l, wh_l)), mat, ray.lambda.lambda, spectralConductorData, rgb2specData);
                            float D_light = trowbridge_reitz_D(wh_l, alphax, alphay);
                            float G_light = trowbridge_reitz_G(wo_l, wi_l, alphax, alphay);
                            float4 f_light = F_light * D_light * G_light / denom;
                            float p_spec = trowbridge_reitz_visible_wm_pdf(wo_l, wh_l, alphax, alphay) / (4.0f * max(abs(dot(wo_l, wh_l)), 1e-6f));
                            float w_light = p_light_emit / max(1e-8f, p_light_emit + p_spec);
                            float cosTheta = max(0.0f, dot(n, wi));
                            float4 fCosWeightedEmit = f_light * w_light * cosTheta;
                            float4 unoccludedEmitPacket = spectral_direct_packet_spectral_f(ray.throughput.values, ray.lambda.lambda, Li_emit, fCosWeightedEmit, rgb2specData) * invEmissiveSamples;

                            bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                            if (useQueuedShadow) {
                                uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                                if (out < shadowQueueCapacity) {
                                    GPU_ShadowRay s;
                                    s.origin = hit.p + n * 0.005f;
                                    s.direction = L_emit;
                                    s.maxDistance = dist_emit - 0.002f;
                                    s.pixelIndex = index;
                                    s.contribution = unoccludedEmitPacket;
                                    s.lambda.lambda = ray.lambda.lambda;
                                    s.lambda.pdf = ray.lambda.pdf;
                                    s.mediumIndex = spawned_ray_medium(s.direction, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                                    s.r_u = max(ray.prevRU, float4(0.0f));
                                    s.r_l = float4(0.0f);
                                    shadowRays[out] = s;
                                } else {
                                    atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                                    raytracing::ray shadowRay;
                                    shadowRay.origin = hit.p + n * 0.005f;
                                    shadowRay.direction = L_emit;
                                    shadowRay.min_distance = 0.0f;
                                    shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                                        radiance += spectral_packet_to_rgb(unoccludedEmitPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData);
                                    }
                                }
                            } else {
                                raytracing::ray shadowRay;
                                shadowRay.origin = hit.p + n * 0.005f;
                                shadowRay.direction = L_emit;
                                shadowRay.min_distance = 0.0f;
                                shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                                    radiance += spectral_packet_to_rgb(unoccludedEmitPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData);
                                }
                            }
                        }
                    }
                }
            }
        }
        float3 addedLight = clamp_max_component(radiance, rgb2specData);
        if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
            !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
            pixels[index].color += float4(addedLight, 1.0f);
        }

        // Indirect Lighting (Bounce)
        RNG rng;
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
        float bsdfSelectSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                                 gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth),
                                                 ray.rngSeed);
        float rnd1 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                     gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth),
                                     ray.rngSeed);
        float rnd2 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                     gpu_compact_path_surface_indirect_bsdf_sample_dim_y(pathDepth),
                                     ray.rngSeed);
        rnd1 = fma(bsdfSelectSample, 0.0f, rnd1);

        float3 wh_l = sample_trowbridge_reitz_visible_normal(wo_l, alphax, alphay, rnd1, rnd2);
        if (wo_l.z * wh_l.z < 0.0f) wh_l = -wh_l;
        
        float3 wi_l = -wo_l + 2.0f * dot(wo_l, wh_l) * wh_l;
        if (wo_l.z * wi_l.z <= 0.0f) {
            rays[index].active = false;
            return;
        }
        
        float3 wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * n);
        
        float4 F_bounce = fresnel_conductor_spectral_raw(abs(dot(wi_l, wh_l)), mat, ray.lambda.lambda, spectralConductorData, rgb2specData);
        float D_bounce = trowbridge_reitz_D(wh_l, alphax, alphay);
        float G_bounce = trowbridge_reitz_G(wo_l, wi_l, alphax, alphay);

        float pdf_wm = trowbridge_reitz_visible_wm_pdf(wo_l, wh_l, alphax, alphay);
        float pdf = pdf_wm / (4.0f * max(abs(dot(wo_l, wh_l)), 1e-6f));
        if (pdf <= 1e-6f || isnan(pdf) || isinf(pdf)) {
            rays[index].active = false;
            return;
        }

        float denom = 4.0f * abs(wi_l.z) * abs(wo_l.z);
        if (denom <= 1e-6f) {
            rays[index].active = false;
            return;
        }

        float4 f_bounce = F_bounce * D_bounce * G_bounce / denom;

        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
        rays[index].direction = wi;
        rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
        rays[index].tMax = 1e30f;
        rays[index].lastSpecularBounce = 0;
        rays[index].anyNonSpecularBounces = true; // Metal is always non-specular (GGX microfacet)
        rays[index].prevRU = ray.prevRU;
        rays[index].prevRL = ray.prevRU / max(pdf, 1e-8f);
        rays[index].etaScale = ray.etaScale;

        float bounceScale = absCosTheta(wi_l) / max(pdf, 1e-8f);
        rays[index].throughput.values *= f_bounce * bounceScale;
        if (isnan(rays[index].throughput.values.x) || isnan(rays[index].throughput.values.y) || isnan(rays[index].throughput.values.z) ||
            isinf(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.y) || isinf(rays[index].throughput.values.z)) {
            rays[index].active = false;
            return;
        }
        float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                         gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                         ray.rngSeed);
        if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
            return;
        }
        return;

}


// --- LayeredBxDF Port for CoatedDiffuse ---

#include "KernelsLayeredBSDF.metalh"
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    device const float *lightPMF [[buffer(3)]],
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
    array<texture2d<float>, 127> textures [[texture(0)]],
    texture2d<float> envMap [[texture(127)]],
    device float *envMapMarginalCDF [[buffer(14)]],
    device float *envMapConditionalCDF [[buffer(15)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(16)]],
    constant uint &emissiveTriangleCount [[buffer(17)]],
    device float *emissiveTriangleCDF [[buffer(18)]],
    constant GPU_ShadeFrame &shadeFrame [[buffer(19)]],
    constant uint &pathDepth [[buffer(20)]],
    device uint *surfaceHitIndices [[buffer(21)]],
    device atomic_uint *surfaceHitCount [[buffer(22)]],
    constant uint &surfaceHitQueueCapacity [[buffer(23)]],
    device GPU_ShadowRay *shadowRays [[buffer(24)]],
    device atomic_uint *shadowRayCount [[buffer(25)]],
    constant uint &enableQueuedShadowRays [[buffer(26)]],
    constant uint &shadowQueueCapacity [[buffer(27)]],
    device atomic_uint *shadowQueueOverflowCount [[buffer(28)]],
    device atomic_uint *mediumDebugCounters [[buffer(29)]],
    device const float *rgb2specData [[buffer(30)]],
    uint3 tid [[thread_position_in_grid]]
) {
    uint hitCount = atomic_load_explicit(&surfaceHitCount[0], memory_order_relaxed);
    if (tid.x >= surfaceHitQueueCapacity) return;
    if (tid.x >= hitCount) return;
    uint index = surfaceHitIndices[tid.x];
    
    GPU_Ray ray = rays[index];
    
    if (!ray.active) return;
    
    GPU_Intersection hit = hits[index];
    
    if (hit.materialIndex < 0) return;
    
    // Link back to geometry and material via instanceData
    GPU_InstanceData inst = instanceData[hit.materialIndex];

    // Resolve mix materials: re-derive the same deterministic choice as compact_surface_hits
    GPU_Material resolvedMat;
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, hit.p, materials, textures, resolvedMat);

    float3 geom_n;
    float3 medium_n = float3(0.0f); // geometric normal before it is turned to face the ray
    float2 hit_uv;
    float3 dpdu_w = float3(0.0f);
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        apply_curve_shading_normal(hit, ray.direction, geom_n, n);
        hit_uv = hit.uv;
        dpdu_w = analytic_hit_dpdu(hit);
        n = analytic_material_shading_normal(materials[matIdx], hit, n, geom_n, textures,
            material_bump_footprint(materials[matIdx], shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    } else {
        // Compute geometric normal using offsets
        uint i0 = indices[inst.indexOffset + hit.primitiveIndex * 3];
        uint i1 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 1];
        uint i2 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 2];

        float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
        float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
        float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;

        float3 cp = cross(p1 - p0, p2 - p0);
        geom_n = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0, 1, 0);
        if (instance_swaps_handedness(inst)) geom_n = -geom_n;

        float2 uv0 = uvs[inst.vertexOffset + i0];
        float2 uv1 = uvs[inst.vertexOffset + i1];
        float2 uv2 = uvs[inst.vertexOffset + i2];
        apply_default_triangle_uv(uv0, uv1, uv2);
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;
        dpdu_w = triangle_dpdu(uv0, uv1, uv2, p0, p1, p2);
        if (shadeFrame.tangentBase != 0u) {
            dpdu_w = triangle_shading_tangent(normals, shadeFrame.tangentBase + inst.vertexOffset, i0, i1, i2,
                                              hit.barycentrics, inst, dpdu_w);
        }

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        n = transform_instance_normal(inst, n_obj);
        if (len_n_obj <= 0.0f || length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        // PBRT v4 Triangle: the stored normal decides which side is "outside";
        // the geometric normal follows it (n = FaceForward(n, ns)).
        if (dot(n, geom_n) < 0.0f) { geom_n = -geom_n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = triangle_material_shading_normal(mat_tmp, hit_uv, hit.p, p0, p1, p2, uv0, uv1, uv2, n, geom_n, medium_n, textures,
            material_bump_footprint(mat_tmp, shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = n;

    // Shading
    GPU_Material mat = materials[matIdx];
    // Per-hit roughness from texture programs (image maps, procedurals).
    apply_material_roughness_programs(mat, textures, 127, hit_uv, hit.p, geom_n);
    uint emissiveSampleCount = max(shadeFrame.emissiveNEESamples, 1u);
    
    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }
    if (material_albedo_program(mat) != 0) {
        // The texture tree is evaluated at the hit point; the baked texture above
        // is only the fallback for kernels without program support.
        albedo = eval_material_albedo_program(textures, 127, mat, shadeFrame, pathDepth, ray.origin, ray.direction, hit_uv, hit.p, geom_n)
            * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
        albedo = max(albedo, float3(0.0f));
    }
    if (mat.type == 7 || mat.type == 10) {
        albedo = clamp(albedo, float3(0.0f), float3(1.0f));
    }
    
 // Plastic / CoatedDiffuse / CoatedConductor (explicit split behavior)
        float3 wo = -ray.direction;
        float4 lambdaPDFLocal = ray.lambda.pdf;
        float etaMaterial = mat.eta.x;
        if (mat.type == 7 || mat.type == 8 || mat.type == 10) {
            float etaChromaticDelta = max(abs(mat.eta.x - mat.eta.y), abs(mat.eta.y - mat.eta.z));
            if (etaChromaticDelta > 1e-6f) {
                lambdaPDFLocal = terminate_secondary_wavelengths(lambdaPDFLocal);
            }
            etaMaterial = sample_rgb_unbounded_spectrum_runtime(mat.eta, ray.lambda.lambda.x, rgb2specData);
            if (!isfinite(etaMaterial) || etaMaterial <= 0.0f)
                etaMaterial = mat.eta.x;
            if (!isfinite(etaMaterial) || etaMaterial <= 0.0f)
                etaMaterial = 1.0f;
        }
        float3 nShade = (dot(wo, n) >= 0.0f) ? n : -n;
        float3 ss = shading_tangent(nShade, dpdu_w);
        float3 ts = cross(nShade, ss);

        float alphax = max(0.001f, mat.roughness.x);
        float alphay = max(0.001f, mat.roughness.y);
        // PBRT v4 path regularization
        if (regularize_path_bsdfs(ray.renderOptions) && ray.anyNonSpecularBounces) {
            regularize_distribution(alphax, alphay);
        }

        float3 wo_l = float3(dot(wo, ss), dot(wo, ts), dot(wo, nShade));
        // CoatedDiffuse/CoatedConductor payload:
        // sigmaA -> layer albedo, betaM -> thickness, betaN -> g.
        bool isSubsurfaceApprox = (mat.type == 10);
        float coatThickness = isSubsurfaceApprox ? max(0.02f, mat.betaM) : max(0.0f, mat.betaM);
        float coatG = isSubsurfaceApprox ? clamp(mat.betaN, -0.95f, 0.95f) : clamp(mat.betaN, -1.0f, 1.0f);
        float3 coatAlbedo = clamp(mat.sigmaA, float3(0.0f), float3(1.0f));
        int coatMaxDepth = isSubsurfaceApprox ? max(4, int(round(mat.hairEta))) : max(1, int(round(mat.hairEta)));
        int coatNSamples = isSubsurfaceApprox ? max(2, int(round(mat.alpha))) : max(1, int(round(mat.alpha)));
        float3 diffuseReflectance = clamp(albedo, float3(0.0f), float3(1.0f));
        float4 diffuseR_spectral = sample_rgb_spectrum_runtime(diffuseReflectance, ray.lambda.lambda, rgb2specData);
        float4 coatAlb_spectral = (mat.type == 7 || mat.type == 8 || mat.type == 10)
            ? sample_rgb_spectrum_runtime(clamp(mat.sigmaA, float3(0.0f), float3(0.999f)), ray.lambda.lambda, rgb2specData) : float4(0.0f);
        float3 specularColor = (mat.type == 7 || mat.type == 8 || mat.type == 10) ? float3(1.0f) : mat.k;
        float4 specularColor_spectral = sample_rgb_unbounded_spectrum_runtime(specularColor, ray.lambda.lambda, rgb2specData);
        // CoatedConductor (type 8) specific: conductor base params
        // albedo field stores conductor eta, k field stores conductor k,
        // emission.xy stores conductor base roughness
        float3 conductorEta = mat.albedo;  // Reused for type 8
        float3 conductorK = mat.k;         // Reused for type 8
        if (mat.type == 8 && mat.conductorParams.z > 0.5f && mat.conductorParams.z < 1.5f) {
            // pbrt-v4 CoatedConductorMaterial with a textured `reflectance`: eta = 1 and
            // k = 2 sqrt(r) / sqrt(1 - r) from the sample at the hit, both relative to
            // the coating's IOR.
            float3 r = clamp(albedo, 0.0f, 0.9999f);
            float coatingEta = mat.eta.x != 0.0f ? mat.eta.x : 1.0f;
            conductorEta = float3(1.0f / coatingEta);
            conductorK = 2.0f * sqrt(r) / sqrt(1.0f - r) / coatingEta;
        }
        // The upload divides the conductor's eta and k by the interface eta's first
        // coefficient. With a dispersive interface pbrt-v4 divides by its value at the
        // path's wavelength, so correct by the ratio.
        float interfaceEtaRescale = 1.0f;
        if (mat.type == 8 && mat.eta.x != 0.0f
            && max(abs(mat.eta.x - mat.eta.y), abs(mat.eta.y - mat.eta.z)) > 1e-6f) {
            interfaceEtaRescale = mat.eta.x / etaMaterial;
        }
        // pbrt-v4 evaluates the layered BSDF per wavelength; the conductor's eta and k
        // are spectra, and with `reflectance` k follows from it at each wavelength.
        float4 conductorEta_s = float4(0.0f), conductorK_s = float4(0.0f);
        if (mat.type == 8) {
            if (mat.conductorParams.z > 0.5f) {
                float coatingEta = mat.eta.x != 0.0f ? mat.eta.x : 1.0f;
                float3 reflectanceRGB = albedo;
                if (mat.conductorParams.z > 1.5f) {
                    // Constant `reflectance`: `k` holds 2 sqrt(r) / sqrt(1 - r) / coatingEta
                    // per RGB channel; invert that to get the reflectance back.
                    float3 kc = mat.k * coatingEta;
                    reflectanceRGB = (kc * kc) / (4.0f + kc * kc);
                }
                float4 r_s = clamp(sample_rgb_spectrum_runtime(clamp(reflectanceRGB, 0.0f, 1.0f), ray.lambda.lambda, rgb2specData),
                                   float4(0.0f), float4(0.9999f));
                conductorEta_s = float4(1.0f / coatingEta);
                conductorK_s = 2.0f * sqrt(r_s) / sqrt(1.0f - r_s) / coatingEta;
            } else {
                conductorEta_s = max(float4(0.0f), sample_rgb_unbounded_spectrum_runtime(conductorEta, ray.lambda.lambda, rgb2specData));
                conductorK_s = max(float4(0.0f), sample_rgb_unbounded_spectrum_runtime(conductorK, ray.lambda.lambda, rgb2specData));
            }
            conductorEta_s *= interfaceEtaRescale;
            conductorK_s *= interfaceEtaRescale;
            conductorEta *= interfaceEtaRescale;
            conductorK *= interfaceEtaRescale;
        }
        float condAlphax = max(0.001f, mat.conductorParams.x);
        float condAlphay = max(0.001f, mat.conductorParams.y);
        if (mat.type == 8 && regularize_path_bsdfs(ray.renderOptions) && ray.anyNonSpecularBounces) {
            regularize_distribution(condAlphax, condAlphay);
        }
        
        // Direct Lighting
        float3 radiance = float3(0, 0, 0);
        RNG rng_dl;
        init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 12345ULL);
        uint directLightSelectDim = gpu_compact_path_surface_direct_light_select_dim(pathDepth);
        uint directLightSampleDimX = gpu_compact_path_surface_direct_light_sample_dim_x(pathDepth);
        uint directLightSampleDimY = gpu_compact_path_surface_direct_light_sample_dim_y(pathDepth);
        uint directInfiniteSelectDim = gpu_compact_path_surface_direct_infinite_select_dim(pathDepth);
        float lightChoicePMF = 1.0f;
        uint sampledLightIndex = 0u;
        float directInfiniteSelect = 0.0f;
        float directLightSampleX = 0.0f;
        float directLightSampleY = 0.0f;
        float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo, gpu_ray_epsilon_scale(ray.renderOptions));
        if (lightCount > 0u) {
            float uLight = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                           directLightSelectDim, ray.rngSeed);
            directLightSampleX = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                 directLightSampleDimX, ray.rngSeed);
            directLightSampleY = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                 directLightSampleDimY, ray.rngSeed);
            directInfiniteSelect = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                   directInfiniteSelectDim, ray.rngSeed);
            sample_light_index_for_render_options(lightPMF, lightCount, lights, lightCtxP, nShade,
                                                  emissiveTriangleCount, uLight, ray.renderOptions,
                                                  sampledLightIndex, lightChoicePMF);
        }
        for (uint i = 0; i < lightCount; ++i) {
            if (i != sampledLightIndex) continue;
            if (lightChoicePMF <= 0.0f) continue;
            GPU_Light light = lights[i];
            float3 L;
            float3 Li;
            float dist;
            float p_light_infinite = 1.0f;
            float p_light_area = 0.0f;
            float3 lightPoint = float3(0.0f);
            float3 lightNormal = float3(0.0f, 1.0f, 0.0f);
            bool hasLightEndpoint = false;
            
            if (light.type == 2) {
                if (light.environmentMapIndex == 0u) {
                    continue;
                }
                sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX),
                                                   float2(directLightSampleY, 0.0f),
                                                   n, light, envMap, envMapMarginalCDF,
                                                   envMapConditionalCDF, lightCtxP,
                                                   L, Li, dist, p_light_infinite);
            } else if (light.type == 0) {
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 6) { // Diffuse area (approximate center+normal model)
                if (light.texIndex >= 0) {
                    float uPick = directInfiniteSelect;
                    uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light_area(&rng_dl, lightCtxP, n, emissiveTriangles,
                                                           emissiveTriangleCount,
                                                           rangeStart, rangeEnd, uPick,
                                                           float2(directLightSampleX, directLightSampleY),
                                                           L, Li, dist, p_light_area, lightPoint, lightNormal);
                    } else {
                        sample_emissive_triangle(&rng_dl, lightCtxP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                } else {
                    sample_area_light_with_uv(&rng_dl, lightCtxP, light,
                                              float2(directLightSampleX, directLightSampleY),
                                              true, L, Li, dist, p_light_area,
                                              lightPoint, lightNormal);
                }
                hasLightEndpoint = true;
            } else if (light.type == 1) { // Distant
                L = normalize(light.direction);
                Li = light.color;
                dist = infinite_light_shadow_distance(light);
            } else if (light.type == 3) { // Spot
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 wLocal = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                float cosThetaLight = wLocal.z;
                float falloff = 0.0f;
                float cosTotalWidth = light.coneAngles.x;
                float cosFalloffStart = light.coneAngles.y;
                if (cosThetaLight >= cosFalloffStart) {
                    falloff = 1.0f;
                } else if (cosThetaLight > cosTotalWidth && cosTotalWidth != cosFalloffStart) {
                    falloff = pbrt_smooth_step(cosThetaLight, cosTotalWidth, cosFalloffStart);
                }
                Li = (light.color * falloff) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 4) { // Goniometric
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0) phi += 2.0f * M_PI_F;
                float2 uv = goniometric_light_uv(localDir);
                float4 texColor = float4(1.0f);
                if (light.texIndex >= 0 && light.texIndex < 127) {
                    constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                    texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                }
                Li = (light.color * float3(goniometric_light_scale(texColor))) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 5) { // Projection
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float2 projExtent = projection_light_half_extent(light);
                    if (abs(x) > projExtent.x || abs(y) > projExtent.y) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * projExtent.x) + 0.5f, 0.5f - y / (2.0f * projExtent.y));
                        float4 texColor = float4(1.0f);
                        if (light.texIndex >= 0 && light.texIndex < 127) {
                            constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                            texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                        }
                        Li = (light.color * texColor.xyz) / (dist * dist);
                    }
                }
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else {
                L = normalize(light.direction);
                Li = light.color;
                dist = infinite_light_shadow_distance(light);
            }
            float3 wi = L;
            float3 wi_l = float3(dot(wi, ss), dot(wi, ts), dot(wi, nShade));
            if (isSubsurfaceApprox || wo_l.z * wi_l.z > 0.0f) {
                float coatProbDL = fresnel_dielectric(abs(wo_l.z), 1.0f, etaMaterial);
                float branchProb = clamp(coatProbDL, 0.0f, 1.0f);
                bool useMIS = light_uses_mis(lights[i]);
                
                // Diffuse and Specular Lobes
                float3 f_diffuse = float3(0.0f);
                float p_diffuse = 0.0f;
                float p_spec = 0.0f;
                
                float4 f_diffuse_spectral = float4(0.0f);
                float4 f_specular_spectral = float4(0.0f);
                float4 f_conductor_spectral = float4(0.0f);
                if (mat.type == 8) {
                    f_conductor_spectral = layered_bxdf_f_conductor(wo_l, wi_l, coatThickness, coatAlb_spectral, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta_s, conductorK_s, condAlphax, condAlphay, alphax, alphay, &rng_dl);
                    f_diffuse = f_conductor_spectral.xyz;
                } else if (mat.type == 7 || mat.type == 10) {
                    f_diffuse_spectral = layered_bxdf_f_spectral(wo_l, wi_l, coatThickness, coatAlb_spectral, coatG, coatMaxDepth, coatNSamples, etaMaterial, diffuseR_spectral, alphax, alphay, &rng_dl);
                    // p_diffuse and p_spec are implicit in the layered_bxdf_pdf
                } else {
                    // Diffuse Lobe
                    float F_i = fresnel_dielectric(abs(wi_l.z), 1.0f, etaMaterial);
                    float F_o = fresnel_dielectric(abs(wo_l.z), 1.0f, etaMaterial);
                    float diffuseScale = (1.0f - F_i) * (1.0f - F_o) * (1.0f / M_PI_F);
                    f_diffuse_spectral = diffuseR_spectral * diffuseScale;
                    p_diffuse = (1.0f - branchProb) * abs(wi_l.z) / M_PI_F;
                    
                    // Specular Lobe
                    float3 wh_l = wo_l + wi_l;
                    if (wh_l.x != 0.0f || wh_l.y != 0.0f || wh_l.z != 0.0f) {
                        wh_l = normalize(wh_l);
                        if (wh_l.z < 0.0f) wh_l = -wh_l;
                        
                        float denom = 4.0f * abs(wi_l.z) * abs(wo_l.z);
                        if (denom > 1e-6f) {
                            float F_spec = fresnel_dielectric(abs(dot(wi_l, wh_l)), 1.0f, etaMaterial);
                            float D_spec = trowbridge_reitz_D(wh_l, alphax, alphay);
                            float G_spec = trowbridge_reitz_G(wo_l, wi_l, alphax, alphay);
                            float specScale = F_spec * D_spec * G_spec / denom;
                            f_specular_spectral = specularColor_spectral * specScale;
                            p_spec = branchProb * trowbridge_reitz_visible_wm_pdf(wo_l, wh_l, alphax, alphay) / (4.0f * max(abs(dot(wo_l, wh_l)), 1e-6f));
                        }
                    }
                }
                float cosTheta = abs(wi_l.z);
                float lightPDF = lightChoicePMF;
                if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
                else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
                float bsdfPDF = 0.0f;
                if (useMIS) {
                    float basePdf = max(0.0f, p_diffuse + p_spec);
                    // PBRT LayeredBxDF PDF estimator blends stochastic estimate with a constant term.
                    // Use the same structural mix for coated-diffuse/conductor NEE PDF evaluation.
                    if (mat.type == 8) {
                        bsdfPDF = layered_bxdf_pdf_conductor(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK, condAlphax, condAlphay, alphax, alphay, &rng_dl);
                    } else if (mat.type == 7 || mat.type == 10) {
                        bsdfPDF = layered_bxdf_pdf(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, diffuseReflectance, alphax, alphay, &rng_dl);
                    } else {
                        bsdfPDF = basePdf;
                    }
                }
                float lightPDFForMIS = max(lightPDF, 1e-8f);
                float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
                float4 prevRUForShadow = max(ray.prevRU, float4(0.0f));
                float4 r_u_shadow = prevRUForShadow * bsdfPDFForMIS;
                float4 r_l_shadow = prevRUForShadow * lightPDFForMIS;
                float directDenomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                float4 unoccludedPacket;
                if (mat.type == 8) {
                    float4 f_diffuse_spectral_conductor = f_conductor_spectral;
                    float4 fCosSpectral = f_diffuse_spectral_conductor * cosTheta;
                    unoccludedPacket = spectral_direct_packet_light_spectral_f(ray.throughput.values, ray.lambda.lambda, light, Li, fCosSpectral, rgb2specData);
                } else {
                    float4 fCosSpectral = f_diffuse_spectral * cosTheta;
                    if (mat.type != 7 && mat.type != 10) {
                        fCosSpectral += f_specular_spectral * cosTheta;
                    }
                    unoccludedPacket = spectral_direct_packet_light_spectral_f(ray.throughput.values, ray.lambda.lambda, light, Li, fCosSpectral, rgb2specData);
                }

                float3 shadowOrigin;
                float3 shadowDirection;
                float shadowMaxDistance;
                setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                     shadowOrigin, shadowDirection, shadowMaxDistance, gpu_ray_epsilon_scale(ray.renderOptions));

                bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                if (useQueuedShadow) {
                    uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                            if (out < shadowQueueCapacity) {
                                GPU_ShadowRay s;
                                s.origin = shadowOrigin;
                                s.direction = shadowDirection;
                        s.maxDistance = shadowMaxDistance;
                                s.pixelIndex = index;
                                s.contribution = unoccludedPacket;
                                s.lambda.lambda = ray.lambda.lambda;
                                s.lambda.pdf = lambdaPDFLocal;
                                s.mediumIndex = spawned_ray_medium(s.direction, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                                s.r_u = r_u_shadow;
                                s.r_l = r_l_shadow;
                                shadowRays[out] = s;
                            } else {
                                atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                                raytracing::ray shadowRay;
                        shadowRay.origin = shadowOrigin;
                        shadowRay.direction = shadowDirection;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                            float denomMIS = directDenomMIS;
                            radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, lambdaPDFLocal, rgb2specData) / denomMIS;
                        }
                    }
                } else {
                    raytracing::ray shadowRay;
                    shadowRay.origin = shadowOrigin;
                    shadowRay.direction = shadowDirection;
                    shadowRay.min_distance = 0.0f;
                    shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                        float denomMIS = directDenomMIS;
                        radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, lambdaPDFLocal, rgb2specData) / denomMIS;
                    }
                }
            }
        }

        // Stratified emissive-triangle NEE with MIS against coated diffuse/spec PDFs.
        if (false && emissiveTriangleCount > 0) {
            float invEmissiveSamples = 1.0f / float(emissiveSampleCount);
            for (uint s = 0; s < emissiveSampleCount; ++s) {
                float uPick = (float(s) + rand_float(&rng_dl)) * invEmissiveSamples;
                float3 L_emit;
                float3 Li_emit;
                float dist_emit;
                float p_light_emit;
                sample_emissive_triangle(&rng_dl, lightCtxP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L_emit, Li_emit, dist_emit, p_light_emit);
                if (p_light_emit > 0.0f && (Li_emit.x > 0.0f || Li_emit.y > 0.0f || Li_emit.z > 0.0f)) {
                    float3 wi = L_emit;
                    float3 wi_l = float3(dot(wi, ss), dot(wi, ts), dot(wi, nShade));
                    if (isSubsurfaceApprox || wo_l.z * wi_l.z > 0.0f) {
                        float coatProbDL = fresnel_dielectric(abs(wo_l.z), 1.0f, etaMaterial);
                        float branchProb = clamp(coatProbDL, 0.0f, 1.0f);
                        float p_light = p_light_emit;
                        
                        float3 f_diffuse = float3(0.0f);
                        float4 f_diffuse_spectral_emit = float4(0.0f);
                        float4 f_specular_spectral_emit = float4(0.0f);
                        float4 f_conductor_spectral_emit = float4(0.0f);

                        if (mat.type == 8) {
                            float bsdfPdf = layered_bxdf_pdf_conductor(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK, condAlphax, condAlphay, alphax, alphay, &rng_dl);
                            float w_layered = p_light / max(1e-8f, p_light + bsdfPdf);
                            f_conductor_spectral_emit = layered_bxdf_f_conductor(wo_l, wi_l, coatThickness, coatAlb_spectral, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta_s, conductorK_s, condAlphax, condAlphay, alphax, alphay, &rng_dl) * w_layered;
                            f_diffuse = f_conductor_spectral_emit.xyz;
                        } else if (mat.type == 7 || mat.type == 10) {
                            float bsdfPdf = layered_bxdf_pdf(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, diffuseReflectance, alphax, alphay, &rng_dl);
                            float w_layered = p_light / max(1e-8f, p_light + bsdfPdf);
                            f_diffuse_spectral_emit = layered_bxdf_f_spectral(wo_l, wi_l, coatThickness, coatAlb_spectral, coatG, coatMaxDepth, coatNSamples, etaMaterial, diffuseR_spectral, alphax, alphay, &rng_dl) * w_layered;
                        } else {
                            float F_i = fresnel_dielectric(abs(wi_l.z), 1.0f, etaMaterial);
                            float F_o = fresnel_dielectric(abs(wo_l.z), 1.0f, etaMaterial);
                            float diffuseScale = (1.0f - F_i) * (1.0f - F_o) * (1.0f / M_PI_F);
                            float p_diffuse = (1.0f - branchProb) * abs(wi_l.z) / M_PI_F;
                            float w_diffuse = p_light / max(1e-8f, p_light + p_diffuse);
                            f_diffuse_spectral_emit = diffuseR_spectral * (diffuseScale * w_diffuse);
                            
                            float3 wh_l = wo_l + wi_l;
                            if (wh_l.x != 0.0f || wh_l.y != 0.0f || wh_l.z != 0.0f) {
                                wh_l = normalize(wh_l);
                                if (wh_l.z < 0.0f) wh_l = -wh_l;
                                float denom = 4.0f * abs(wi_l.z) * abs(wo_l.z);
                                if (denom > 1e-6f) {
                                    float F_spec = fresnel_dielectric(abs(dot(wi_l, wh_l)), 1.0f, etaMaterial);
                                    float D_spec = trowbridge_reitz_D(wh_l, alphax, alphay);
                                    float G_spec = trowbridge_reitz_G(wo_l, wi_l, alphax, alphay);
                                    float specScale = F_spec * D_spec * G_spec / denom;
                                    float p_spec = branchProb * trowbridge_reitz_visible_wm_pdf(wo_l, wh_l, alphax, alphay) / (4.0f * max(abs(dot(wo_l, wh_l)), 1e-6f));
                                    float w_spec = p_light / max(1e-8f, p_light + p_spec);
                                    f_specular_spectral_emit = specularColor_spectral * (specScale * w_spec);
                                }
                            }
                        }
                        float cosTheta = max(0.0f, dot(nShade, wi));
                        float4 unoccludedEmitPacket;
                        if (mat.type == 8) {
                            float4 f_diffuse_spectral_emit_conductor = f_conductor_spectral_emit;
                            float4 fCosSpectralEmit = f_diffuse_spectral_emit_conductor * cosTheta;
                            unoccludedEmitPacket = spectral_direct_packet_spectral_f(ray.throughput.values, ray.lambda.lambda, Li_emit, fCosSpectralEmit, rgb2specData) * invEmissiveSamples;
                        } else {
                            float4 fCosSpectralEmit = f_diffuse_spectral_emit * cosTheta;
                            if (mat.type != 7 && mat.type != 10) {
                                fCosSpectralEmit += f_specular_spectral_emit * cosTheta;
                            }
                            unoccludedEmitPacket = spectral_direct_packet_spectral_f(ray.throughput.values, ray.lambda.lambda, Li_emit, fCosSpectralEmit, rgb2specData) * invEmissiveSamples;
                        }

                        bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                        if (useQueuedShadow) {
                            uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                            if (out < shadowQueueCapacity) {
                                GPU_ShadowRay s;
                                float sideE = (dot(L_emit, n) >= 0.0f) ? 1.0f : -1.0f;
                                s.origin = hit.p + n * (0.005f * sideE);
                                s.direction = L_emit;
                                s.maxDistance = dist_emit - 0.002f;
                                s.pixelIndex = index;
                                s.contribution = unoccludedEmitPacket;
                                s.lambda.lambda = ray.lambda.lambda;
                                s.lambda.pdf = lambdaPDFLocal;
                                s.mediumIndex = spawned_ray_medium(s.direction, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                                s.r_u = max(ray.prevRU, float4(0.0f));
                                s.r_l = float4(0.0f);
                                shadowRays[out] = s;
                            } else {
                                atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                                raytracing::ray shadowRay;
                                float sideE = (dot(L_emit, n) >= 0.0f) ? 1.0f : -1.0f;
                                shadowRay.origin = hit.p + n * (0.005f * sideE);
                                shadowRay.direction = L_emit;
                                shadowRay.min_distance = 0.0f;
                                shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                                    radiance += spectral_packet_to_rgb(unoccludedEmitPacket, ray.lambda.lambda, lambdaPDFLocal, rgb2specData);
                                }
                            }
                        } else {
                            raytracing::ray shadowRay;
                            float sideE = (dot(L_emit, n) >= 0.0f) ? 1.0f : -1.0f;
                            shadowRay.origin = hit.p + n * (0.005f * sideE);
                            shadowRay.direction = L_emit;
                            shadowRay.min_distance = 0.0f;
                            shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                                radiance += spectral_packet_to_rgb(unoccludedEmitPacket, ray.lambda.lambda, lambdaPDFLocal, rgb2specData);
                            }
                        }
                    }
                }
            }
        }
        
        float3 addedLight = clamp_max_component(radiance, rgb2specData);
        if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
            !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
            pixels[index].color += float4(addedLight, 1.0f);
        }

        // Indirect Lighting (Bounce)
        RNG rng;
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
        float rnd0 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                     gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth),
                                     ray.rngSeed);
        float rnd1 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                     gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth),
                                     ray.rngSeed);
        float rnd2 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                     gpu_compact_path_surface_indirect_bsdf_sample_dim_y(pathDepth),
                                     ray.rngSeed);
        
        float coatProb = fresnel_dielectric(abs(wo_l.z), 1.0f, etaMaterial);
        float branchProb = clamp(coatProb, 0.0f, 1.0f);
        
        float3 wi;
        float3 wi_l;
        float4 f_bounce_spectral = float4(0.0f);
        float pdf = 0.0f;
        if (mat.type == 8) {
            f_bounce_spectral = layered_bxdf_sample_f_conductor(wo_l, &wi_l, &pdf, coatThickness, coatAlb_spectral, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta_s, conductorK_s, condAlphax, condAlphay, alphax, alphay, rnd0, float2(rnd1, rnd2), &rng);
            if (pdf > 0.0f && wi_l.z != 0.0f) {
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * nShade);
            } else {
                rays[index].active = false; return;
            }
        } else if (mat.type == 7 || mat.type == 10) {
            f_bounce_spectral = layered_bxdf_sample_f_spectral(wo_l, &wi_l, &pdf, coatThickness, coatAlb_spectral, coatG, coatMaxDepth, coatNSamples, etaMaterial, diffuseR_spectral, alphax, alphay, rnd0, float2(rnd1, rnd2), &rng);
            if (pdf > 0.0f && wi_l.z != 0.0f) {
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * nShade);
            } else {
                rays[index].active = false; return;
            }
        } else {
            if (rnd0 < branchProb) { // Sample Specular Coat
                float3 wh_l = sample_trowbridge_reitz_visible_normal(wo_l, alphax, alphay, rnd1, rnd2);
                if (wo_l.z * wh_l.z < 0.0f) wh_l = -wh_l;
                
                wi_l = -wo_l + 2.0f * dot(wo_l, wh_l) * wh_l;
                if (wo_l.z * wi_l.z <= 0.0f) { rays[index].active = false; return; }
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * nShade);
                
                float F_spec = fresnel_dielectric(abs(dot(wi_l, wh_l)), 1.0f, etaMaterial);
                float D_spec = trowbridge_reitz_D(wh_l, alphax, alphay);
                float G_spec = trowbridge_reitz_G(wo_l, wi_l, alphax, alphay);
                
                float specPdfWm = trowbridge_reitz_visible_wm_pdf(wo_l, wh_l, alphax, alphay);
                float specPdf = specPdfWm / (4.0f * max(abs(dot(wo_l, wh_l)), 1e-6f));
                if (specPdf <= 1e-6f || isnan(specPdf) || isinf(specPdf)) { rays[index].active = false; return; }
                
                float denom = 4.0f * abs(wi_l.z) * abs(wo_l.z);
                if (denom > 1e-6f) {
                    float specScale = F_spec * D_spec * G_spec / denom;
                    f_bounce_spectral = specularColor_spectral * specScale;
                }
                pdf = branchProb * specPdf;
            } else { // Sample Diffuse Base
                float r_diff = sqrt(rnd1);
                float theta_diff = 2.0f * M_PI_F * rnd2;
                float x_diff = r_diff * cos(theta_diff);
                float y_diff = r_diff * sin(theta_diff);
                float z_diff = sqrt(max(0.0f, 1.0f - x_diff * x_diff - y_diff * y_diff));
                if (wo_l.z < 0.0f) z_diff = -z_diff;
                wi_l = normalize(float3(x_diff, y_diff, z_diff));
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * nShade);
                
                float diffPdf = abs(wi_l.z) * (1.0f / M_PI_F);
                if (diffPdf <= 1e-6f) { rays[index].active = false; return; }
                
                pdf = diffPdf * (1.0f - branchProb);
                float F_i = fresnel_dielectric(abs(wi_l.z), 1.0f, etaMaterial);
                float F_o = fresnel_dielectric(abs(wo_l.z), 1.0f, etaMaterial);
                float diffuseScale = (1.0f - F_i) * (1.0f - F_o) * (1.0f / M_PI_F);
                f_bounce_spectral = diffuseR_spectral * diffuseScale;
            }
        }
        if (pdf <= 1e-8f || !isfinite(pdf)) {
            rays[index].active = false;
            return;
        }
        
        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
        rays[index].direction = wi;
        rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
        rays[index].tMax = 1e30f;
        // PBRT v4 LayeredBxDF::Sample_f returns the coat's own sample for the
        // initial reflection; with a smooth coat that is a specular bounce, so
        // emitters it reaches must be counted at full weight.
        bool layeredSpecularBounce = (mat.type == 7 || mat.type == 8 || mat.type == 10) &&
            layered_top_is_specular(etaMaterial, alphax, alphay) &&
            all(abs(wi_l - float3(-wo_l.x, -wo_l.y, wo_l.z)) < float3(1e-5f));
        rays[index].lastSpecularBounce = layeredSpecularBounce ? 1 : 0;
        if (!layeredSpecularBounce) {
            rays[index].anyNonSpecularBounces = true;
        }
        rays[index].lambda.pdf = lambdaPDFLocal;
        rays[index].prevRU = ray.prevRU;
        float pdfForMIS = pdf;
        if (mat.type == 8) {
            pdfForMIS = layered_bxdf_pdf_conductor(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK, condAlphax, condAlphay, alphax, alphay, &rng);
        } else if (mat.type == 7 || mat.type == 10) {
            pdfForMIS = layered_bxdf_pdf(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, diffuseReflectance, alphax, alphay, &rng);
        }
        if (!(pdfForMIS > 0.0f) || !isfinite(pdfForMIS)) {
            rays[index].active = false;
            return;
        }
        rays[index].prevRL = ray.prevRU / pdfForMIS;
        rays[index].etaScale = ray.etaScale;

        float bounceScale = abs(wi_l.z) / max(pdf, 1e-8f);
        if (mat.type == 8) {
            float4 f_bounce_spectral_conductor = f_bounce_spectral;
            rays[index].throughput.values *= f_bounce_spectral_conductor * bounceScale;
        } else {
            rays[index].throughput.values *= f_bounce_spectral * bounceScale;
        }
        if (isnan(rays[index].throughput.values.x) || isnan(rays[index].throughput.values.y) || isnan(rays[index].throughput.values.z) ||
            isinf(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.y) || isinf(rays[index].throughput.values.z)) {
            rays[index].active = false;
            return;
        }
        float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                         gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                         ray.rngSeed);
        if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
            return;
        }
        return;

}

kernel void shade_surface_hair(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    device const float *lightPMF [[buffer(3)]],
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
    array<texture2d<float>, 127> textures [[texture(0)]],
    texture2d<float> envMap [[texture(127)]],
    device float *envMapMarginalCDF [[buffer(14)]],
    device float *envMapConditionalCDF [[buffer(15)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(16)]],
    constant uint &emissiveTriangleCount [[buffer(17)]],
    device float *emissiveTriangleCDF [[buffer(18)]],
    constant GPU_ShadeFrame &shadeFrame [[buffer(19)]],
    constant uint &pathDepth [[buffer(20)]],
    device uint *surfaceHitIndices [[buffer(21)]],
    device atomic_uint *surfaceHitCount [[buffer(22)]],
    constant uint &surfaceHitQueueCapacity [[buffer(23)]],
    device GPU_ShadowRay *shadowRays [[buffer(24)]],
    device atomic_uint *shadowRayCount [[buffer(25)]],
    constant uint &enableQueuedShadowRays [[buffer(26)]],
    constant uint &shadowQueueCapacity [[buffer(27)]],
    device atomic_uint *shadowQueueOverflowCount [[buffer(28)]],
    device atomic_uint *mediumDebugCounters [[buffer(29)]],
    device const float *rgb2specData [[buffer(30)]],
    uint3 tid [[thread_position_in_grid]]
) {
    uint hitCount = atomic_load_explicit(&surfaceHitCount[0], memory_order_relaxed);
    if (tid.x >= surfaceHitQueueCapacity) return;
    if (tid.x >= hitCount) return;
    uint index = surfaceHitIndices[tid.x];
    
    GPU_Ray ray = rays[index];
    
    if (!ray.active) return;
    
    GPU_Intersection hit = hits[index];
    
    if (hit.materialIndex < 0) return;
    
    // Link back to geometry and material via instanceData
    GPU_InstanceData inst = instanceData[hit.materialIndex];

    // Resolve mix materials: re-derive the same deterministic choice as compact_surface_hits
    GPU_Material resolvedMat;
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, hit.p, materials, textures, resolvedMat);

    float3 geom_n;
    float3 medium_n = float3(0.0f); // geometric normal before it is turned to face the ray
    float2 hit_uv;
    float3 dpdu_w = float3(0.0f);
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        apply_curve_shading_normal(hit, ray.direction, geom_n, n);
        hit_uv = hit.uv;
        dpdu_w = analytic_hit_dpdu(hit);
        n = analytic_material_shading_normal(materials[matIdx], hit, n, geom_n, textures,
            material_bump_footprint(materials[matIdx], shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    } else {
        // Compute geometric normal using offsets
        uint i0 = indices[inst.indexOffset + hit.primitiveIndex * 3];
        uint i1 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 1];
        uint i2 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 2];

        float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
        float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
        float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;

        float3 cp = cross(p1 - p0, p2 - p0);
        geom_n = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0, 1, 0);
        if (instance_swaps_handedness(inst)) geom_n = -geom_n;

        float2 uv0 = uvs[inst.vertexOffset + i0];
        float2 uv1 = uvs[inst.vertexOffset + i1];
        float2 uv2 = uvs[inst.vertexOffset + i2];
        apply_default_triangle_uv(uv0, uv1, uv2);
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;
        dpdu_w = triangle_dpdu(uv0, uv1, uv2, p0, p1, p2);
        if (shadeFrame.tangentBase != 0u) {
            dpdu_w = triangle_shading_tangent(normals, shadeFrame.tangentBase + inst.vertexOffset, i0, i1, i2,
                                              hit.barycentrics, inst, dpdu_w);
        }

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        n = transform_instance_normal(inst, n_obj);
        if (len_n_obj <= 0.0f || length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        // PBRT v4 Triangle: the stored normal decides which side is "outside";
        // the geometric normal follows it (n = FaceForward(n, ns)).
        if (dot(n, geom_n) < 0.0f) { geom_n = -geom_n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = triangle_material_shading_normal(mat_tmp, hit_uv, hit.p, p0, p1, p2, uv0, uv1, uv2, n, geom_n, medium_n, textures,
            material_bump_footprint(mat_tmp, shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = n;

    // Shading
    GPU_Material mat = materials[matIdx];
    // Per-hit roughness from texture programs (image maps, procedurals).
    apply_material_roughness_programs(mat, textures, 127, hit_uv, hit.p, geom_n);

    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }
    if (material_albedo_program(mat) != 0) {
        // The texture tree is evaluated at the hit point; the baked texture above
        // is only the fallback for kernels without program support.
        albedo = eval_material_albedo_program(textures, 127, mat, shadeFrame, pathDepth, ray.origin, ray.direction, hit_uv, hit.p, geom_n)
            * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
        albedo = max(albedo, float3(0.0f));
    }

 // Hair
        float3 ss = shading_tangent(n, dpdu_w);
        float3 ts = cross(n, ss);
        float3 vX = ss;
        float3 vY = ts;
        float3 vZ = n;
        // PBRT v4 builds the hair frame from the curve: x is the fibre tangent
        // (dpdu) and z the ribbon normal that faces the ray. Curve hits carry
        // the tangent in hit.barycentrics; other geometry keeps the fallback.
        if ((inst.vertexOffset & 0x80000000) != 0 && analytic_hit_has_curve_tangent(hit)) {
            float3 fibreTangent = analytic_hit_curve_tangent(hit);
            float3 facing = -ray.direction - fibreTangent * dot(-ray.direction, fibreTangent);
            if (dot(facing, facing) > 1e-10f) {
                vX = fibreTangent;
                vZ = normalize(facing);
                vY = cross(vZ, vX);
            }
        }
        
        float3 wo = -ray.direction;
        float3 wo_l = float3(dot(wo, vX), dot(wo, vY), dot(wo, vZ));
        
        float h = clamp(-1.0f + 2.0f * hit_uv.y, -1.0f, 1.0f);
        float gamma_o = asin(h);
        float sinTheta_o = clamp(wo_l.x, -1.0f, 1.0f);
        float cosTheta_o = sqrt(max(0.0f, 1.0f - sqr(sinTheta_o)));
        float phi_o = atan2(wo_l.z, wo_l.y);
        
        RNG rng;
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
        float indirectSelectSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                                     gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth),
                                                     ray.rngSeed);
        float indirectSampleX = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                                gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth),
                                                ray.rngSeed);
        float indirectSampleY = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                                gpu_compact_path_surface_indirect_bsdf_sample_dim_y(pathDepth),
                                                ray.rngSeed);
        
        float eta = mat.hairEta > 0.1f ? mat.hairEta : 1.55f;
        float beta_m = max(0.01f, mat.betaM);
        float beta_n = max(0.01f, mat.betaN);
        // pbrt-v4 HairBxDF works per wavelength.
        float4 sigma_a = hair_sigma_a_spectral(mat, beta_n, ray.lambda.lambda, rgb2specData);
        float alpha = mat.alpha * (M_PI_F / 180.0f); // Convert alpha to radians

        // PBRT parity step: hair participates in direct-light sampling (non-specular glossy).
        float3 radiance = float3(0.0f);
        RNG rng_dl;
        init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 55711ULL);
        uint directLightSelectDim = gpu_compact_path_surface_direct_light_select_dim(pathDepth);
        uint directLightSampleDimX = gpu_compact_path_surface_direct_light_sample_dim_x(pathDepth);
        uint directLightSampleDimY = gpu_compact_path_surface_direct_light_sample_dim_y(pathDepth);
        uint directInfiniteSelectDim = gpu_compact_path_surface_direct_infinite_select_dim(pathDepth);
        float lightChoicePMF = 1.0f;
        uint sampledLightIndex = 0u;
        float directInfiniteSelect = 0.0f;
        float directLightSampleX = 0.0f;
        float directLightSampleY = 0.0f;
        float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo, gpu_ray_epsilon_scale(ray.renderOptions));
        if (lightCount > 0u) {
            float uLight = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                           directLightSelectDim, ray.rngSeed);
            directLightSampleX = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                 directLightSampleDimX, ray.rngSeed);
            directLightSampleY = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                 directLightSampleDimY, ray.rngSeed);
            directInfiniteSelect = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                   directInfiniteSelectDim, ray.rngSeed);
            sample_light_index_for_render_options(lightPMF, lightCount, lights, lightCtxP, n,
                                                  emissiveTriangleCount, uLight, ray.renderOptions,
                                                  sampledLightIndex, lightChoicePMF);
        }

        for (uint i = 0; i < lightCount; ++i) {
            if (i != sampledLightIndex) continue;
            if (lightChoicePMF <= 0.0f) continue;
            GPU_Light light = lights[i];
            float3 L;
            float3 Li;
            float dist;
            float p_light_infinite = 1.0f;
            float p_light_area = 0.0f;
            float3 lightPoint = float3(0.0f);
            float3 lightNormal = float3(0.0f, 1.0f, 0.0f);
            bool hasLightEndpoint = false;

            if (light.type == 2) {
                if (light.environmentMapIndex == 0u) {
                    continue;
                }
                sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX),
                                                   float2(directLightSampleY, 0.0f),
                                                   n, light, envMap, envMapMarginalCDF,
                                                   envMapConditionalCDF, lightCtxP,
                                                   L, Li, dist, p_light_infinite);
            } else if (light.type == 0) {
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
            } else if (light.type == 6) {
                if (light.texIndex >= 0) {
                    float uPick = directInfiniteSelect;
                    uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light_area(&rng_dl, lightCtxP, n, emissiveTriangles,
                                                           emissiveTriangleCount,
                                                           rangeStart, rangeEnd, uPick,
                                                           float2(directLightSampleX, directLightSampleY),
                                                           L, Li, dist, p_light_area, lightPoint, lightNormal);
                    } else {
                        sample_emissive_triangle(&rng_dl, lightCtxP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                } else {
                    sample_area_light_with_uv(&rng_dl, lightCtxP, light,
                                              float2(directLightSampleX, directLightSampleY),
                                              true, L, Li, dist, p_light_area,
                                              lightPoint, lightNormal);
                }
                hasLightEndpoint = true;
            } else if (light.type == 1) {
                L = normalize(light.direction);
                Li = light.color;
                dist = infinite_light_shadow_distance(light);
            } else if (light.type == 3) {
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 wLocal = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                float cosThetaLight = wLocal.z;
                float falloff = 0.0f;
                float cosTotalWidth = light.coneAngles.x;
                float cosFalloffStart = light.coneAngles.y;
                if (cosThetaLight >= cosFalloffStart) {
                    falloff = 1.0f;
                } else if (cosThetaLight > cosTotalWidth && cosTotalWidth != cosFalloffStart) {
                    falloff = pbrt_smooth_step(cosThetaLight, cosTotalWidth, cosFalloffStart);
                }
                Li = (light.color * falloff) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 4) {
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0.0f) phi += 2.0f * M_PI_F;
                float2 uv = goniometric_light_uv(localDir);
                float4 texColor = float4(1.0f);
                if (light.texIndex >= 0 && light.texIndex < 127) {
                    constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                    texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                }
                Li = (light.color * float3(goniometric_light_scale(texColor))) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 5) {
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float2 projExtent = projection_light_half_extent(light);
                    if (abs(x) > projExtent.x || abs(y) > projExtent.y) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * projExtent.x) + 0.5f,
                                           0.5f - y / (2.0f * projExtent.y));
                        float4 texColor = float4(1.0f);
                        if (light.texIndex >= 0 && light.texIndex < 127) {
                            constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                            texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                        }
                        Li = (light.color * texColor.xyz) / (dist * dist);
                    }
                }
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else {
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / max(dist, 1e-6f);
                Li = light.color / max(dist * dist, 1e-6f);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            }

            float3 wi_l_dl = float3(dot(L, vX), dot(L, vY), dot(L, vZ));
            float4 f_hair = hair_f_eval(wo_l, wi_l_dl, h, eta, sigma_a, beta_m, beta_n, alpha);
            if (!any(f_hair > float4(0.0f))) continue;

            bool useMIS = light_uses_mis(lights[i]);
            float lightPDF = lightChoicePMF;
            if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
            else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
            float hairPDF = hair_bsdf_pdf(wo_l, wi_l_dl, h, eta, sigma_a, beta_m, beta_n, alpha);
            float bsdfPDF = useMIS ? hairPDF : 0.0f;
            float lightPDFForMIS = max(lightPDF, 1e-8f);
            float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
            float4 prevRUForShadow = max(ray.prevRU, float4(0.0f));
            float4 r_u_shadow = prevRUForShadow * bsdfPDFForMIS;
            float4 r_l_shadow = prevRUForShadow * lightPDFForMIS;
            float directDenomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
            float4 f_hair_spectral = f_hair;
            float4 fCosSpectral = f_hair_spectral * abs(wi_l_dl.z);
            float4 unoccludedPacket = spectral_direct_packet_light_spectral_f(ray.throughput.values, ray.lambda.lambda, light, Li, fCosSpectral, rgb2specData);
            float3 shadowOrigin;
            float3 shadowDirection;
            float shadowMaxDistance;
            setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                 shadowOrigin, shadowDirection, shadowMaxDistance, gpu_ray_epsilon_scale(ray.renderOptions));

            bool useQueuedShadow = (enableQueuedShadowRays != 0u);
            if (useQueuedShadow) {
                uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                if (out < shadowQueueCapacity) {
                    GPU_ShadowRay s;
                    s.origin = shadowOrigin;
                    s.direction = shadowDirection;
                    s.maxDistance = shadowMaxDistance;
                    s.pixelIndex = index;
                    s.contribution = unoccludedPacket;
                    s.lambda.lambda = ray.lambda.lambda;
                    s.lambda.pdf = ray.lambda.pdf;
                    s.mediumIndex = spawned_ray_medium(s.direction, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                    s.r_u = r_u_shadow;
                    s.r_l = r_l_shadow;
                    shadowRays[out] = s;
                } else {
                    atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                    raytracing::ray shadowRay;
                    shadowRay.origin = shadowOrigin;
                    shadowRay.direction = shadowDirection;
                    shadowRay.min_distance = 0.0f;
                    shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                        float denomMIS = directDenomMIS;
                        radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData) / denomMIS;
                    }
                }
            } else {
                raytracing::ray shadowRay;
                shadowRay.origin = shadowOrigin;
                shadowRay.direction = shadowDirection;
                shadowRay.min_distance = 0.0f;
                shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                    float denomMIS = directDenomMIS;
                    radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData) / denomMIS;
                }
            }
        }

        float3 addedLight = clamp_max_component(radiance, rgb2specData);
        if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
            !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
            pixels[index].color += float4(addedLight, 1.0f);
        }

        HairApPDF apPdf = CalcApPDF(cosTheta_o, eta, h, sigma_a);
        int p = 3;
        float cdf = 0.0f;
        float previousCdf = 0.0f;
        float remappedP = indirectSelectSample;
        for (int i = 0; i < 4; ++i) {
            float pPDF = max(0.0f, apPdf.pdf[i]);
            cdf += pPDF;
            if (indirectSelectSample < cdf || i == 3) {
                p = i;
                remappedP = (pPDF > 1.0e-7f) ? clamp((indirectSelectSample - previousCdf) / pPDF, 1.0e-7f, 0.9999999f) : 0.5f;
                break;
            }
            previousCdf = cdf;
        }

        float v_hair[4], s_hair;
        float sin2kAlpha[3], cos2kAlpha[3];
        hair_scattering_params(beta_m, beta_n, alpha, v_hair, s_hair, sin2kAlpha, cos2kAlpha);

        float sinThetap_o, cosThetap_o;
        hair_scaled_theta_o(p, sinTheta_o, cosTheta_o, sin2kAlpha, cos2kAlpha, sinThetap_o, cosThetap_o);

        float uTheta = indirectSampleX;
        float uPhi = indirectSampleY;
        float cosTheta = 1.0f + v_hair[p] * log(max(uTheta, 1e-5f) + (1.0f - uTheta) * exp(-2.0f / max(v_hair[p], 1e-5f)));
        cosTheta = clamp(cosTheta, -1.0f, 1.0f);
        float sinTheta = sqrt(max(0.0f, 1.0f - sqr(cosTheta)));
        float cosPhi = cos(2.0f * M_PI_F * uPhi);
        float sinTheta_i = clamp(-cosTheta * sinThetap_o + sinTheta * cosPhi * cosThetap_o, -0.9999f, 0.9999f);
        float cosTheta_i = sqrt(max(0.0f, 1.0f - sqr(sinTheta_i)));
        
        float3 wi_l = float3(0.0f);
        float3 wi = float3(0.0f);
        
        float etap = sqrt(max(1e-5f, sqr(eta) - sqr(sinTheta_o))) / cosTheta_o;
        float sinGamma_t = h / etap;
        float gamma_t = asin(clamp(sinGamma_t, -1.0f, 1.0f));
        
        float dphi = (p < 3) ? (Phi(p, gamma_o, gamma_t) + SampleTrimmedLogistic(remappedP, s_hair, -M_PI_F, M_PI_F))
                             : (2.0f * M_PI_F * remappedP);
        float phi_i = phi_o + dphi;
        wi_l = float3(sinTheta_i, cosTheta_i * cos(phi_i), cosTheta_i * sin(phi_i));
        wi = normalize(wi_l.x * vX + wi_l.y * vY + wi_l.z * vZ);

        float4 f_bounce = hair_f_eval(wo_l, wi_l, h, eta, sigma_a, beta_m, beta_n, alpha);
        float pdf = hair_bsdf_pdf(wo_l, wi_l, h, eta, sigma_a, beta_m, beta_n, alpha);
        if (pdf <= 1e-8f || !any(f_bounce > float4(0.0f))) { rays[index].active = false; return; }
        
        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
        rays[index].direction = wi;
        rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
        rays[index].tMax = 1e30f;
        rays[index].lastSpecularBounce = 0;
        rays[index].anyNonSpecularBounces = true; // Hair is always non-specular
        rays[index].prevRU = ray.prevRU;
        rays[index].prevRL = ray.prevRU / max(pdf, 1e-8f);
        rays[index].etaScale = ray.etaScale;

        float bounceScale = abs(wi_l.z) / max(1e-5f, pdf);
        float4 f_bounce_spectral = f_bounce;
        rays[index].throughput.values *= f_bounce_spectral * bounceScale;
        if (isnan(rays[index].throughput.values.x) || isnan(rays[index].throughput.values.y) || isnan(rays[index].throughput.values.z) ||
            isinf(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.y) || isinf(rays[index].throughput.values.z)) {
            rays[index].active = false;
            return;
        }
        float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                         gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                         ray.rngSeed);
        if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
            return;
        }
        return;

}

kernel void shade_surface_matte(
    device GPU_Ray *rays [[buffer(0)]],
    device GPU_Intersection *hits [[buffer(1)]],
    device GPU_FilmPixel *pixels [[buffer(2)]],
    device const float *lightPMF [[buffer(3)]],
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
    array<texture2d<float>, 127> textures [[texture(0)]],
    texture2d<float> envMap [[texture(127)]],
    device float *envMapMarginalCDF [[buffer(14)]],
    device float *envMapConditionalCDF [[buffer(15)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(16)]],
    constant uint &emissiveTriangleCount [[buffer(17)]],
    device float *emissiveTriangleCDF [[buffer(18)]],
    constant GPU_ShadeFrame &shadeFrame [[buffer(19)]],
    constant uint &pathDepth [[buffer(20)]],
    device uint *surfaceHitIndices [[buffer(21)]],
    device atomic_uint *surfaceHitCount [[buffer(22)]],
    constant uint &surfaceHitQueueCapacity [[buffer(23)]],
    device GPU_ShadowRay *shadowRays [[buffer(24)]],
    device atomic_uint *shadowRayCount [[buffer(25)]],
    constant uint &enableQueuedShadowRays [[buffer(26)]],
    constant uint &shadowQueueCapacity [[buffer(27)]],
    device atomic_uint *shadowQueueOverflowCount [[buffer(28)]],
    device atomic_uint *mediumDebugCounters [[buffer(29)]],
    device const float *rgb2specData [[buffer(30)]],
    uint3 tid [[thread_position_in_grid]]
) {
    uint hitCount = atomic_load_explicit(&surfaceHitCount[0], memory_order_relaxed);
    if (tid.x >= surfaceHitQueueCapacity) return;
    if (tid.x >= hitCount) return;
    uint index = surfaceHitIndices[tid.x];
    
    GPU_Ray ray = rays[index];
    
    if (!ray.active) return;
    bool diagnosticsEnabled = gpu_diagnostics_enabled(ray.renderOptions);
    
    GPU_Intersection hit = hits[index];
    
    if (hit.materialIndex < 0) return;
    
    // Link back to geometry and material via instanceData
    GPU_InstanceData inst = instanceData[hit.materialIndex];

    // Resolve mix materials: re-derive the same deterministic choice as compact_surface_hits
    GPU_Material resolvedMat;
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, hit.p, materials, textures, resolvedMat);

    float3 geom_n;
    float3 medium_n = float3(0.0f); // geometric normal before it is turned to face the ray
    bool geomNormalFlipped = false;
    float2 hit_uv;
    float3 dpdu_w = float3(0.0f);
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        apply_curve_shading_normal(hit, ray.direction, geom_n, n);
        hit_uv = hit.uv;
        dpdu_w = analytic_hit_dpdu(hit);
        n = analytic_material_shading_normal(materials[matIdx], hit, n, geom_n, textures,
            material_bump_footprint(materials[matIdx], shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
        // Face-forward for analytic shapes
        medium_n = geom_n;
        if (dot(geom_n, ray.direction) > 0.0f) { geom_n = -geom_n; n = -n; geomNormalFlipped = true; }
    } else {
        // Compute geometric normal using offsets
        uint i0 = indices[inst.indexOffset + hit.primitiveIndex * 3];
        uint i1 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 1];
        uint i2 = indices[inst.indexOffset + hit.primitiveIndex * 3 + 2];

        float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
        float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
        float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;

        float3 cp = cross(p1 - p0, p2 - p0);
        geom_n = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0, 1, 0);
        if (instance_swaps_handedness(inst)) geom_n = -geom_n;

        float2 uv0 = uvs[inst.vertexOffset + i0];
        float2 uv1 = uvs[inst.vertexOffset + i1];
        float2 uv2 = uvs[inst.vertexOffset + i2];
        apply_default_triangle_uv(uv0, uv1, uv2);
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;
        dpdu_w = triangle_dpdu(uv0, uv1, uv2, p0, p1, p2);
        if (shadeFrame.tangentBase != 0u) {
            dpdu_w = triangle_shading_tangent(normals, shadeFrame.tangentBase + inst.vertexOffset, i0, i1, i2,
                                              hit.barycentrics, inst, dpdu_w);
        }

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        n = transform_instance_normal(inst, n_obj);
        if (len_n_obj <= 0.0f || length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        // PBRT v4 Triangle: the stored normal decides which side is "outside";
        // the geometric normal follows it (n = FaceForward(n, ns)).
        if (dot(n, geom_n) < 0.0f) { geom_n = -geom_n; }
        // Face-forward: ensure geometric normal faces the incoming ray
        medium_n = geom_n;
        if (dot(geom_n, ray.direction) > 0.0f) { geom_n = -geom_n; n = -n; geomNormalFlipped = true; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = triangle_material_shading_normal(mat_tmp, hit_uv, hit.p, p0, p1, p2, uv0, uv1, uv2, n, geom_n, medium_n, textures,
            material_bump_footprint(mat_tmp, shadeFrame, pathDepth, ray.origin, ray.direction, hit.p, geom_n));
    }
    // PBRT v4 evaluates the BSDF in the shading frame: when the view direction
    // lies below the shading plane (bumped or interpolated normal at a grazing
    // angle), reflection happens on that side (DiffuseBxDF::f SameHemisphere,
    // Sample_f flips wi.z when wo.z < 0).
    if (dot(n, ray.direction) > 0.0f) { n = -n; }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = n;

    // Shading
    GPU_Material mat = materials[matIdx];
    // Per-hit roughness from texture programs (image maps, procedurals).
    apply_material_roughness_programs(mat, textures, 127, hit_uv, hit.p, geom_n);
    uint emissiveSampleCount = max(shadeFrame.emissiveNEESamples, 1u);

    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }
    if (material_albedo_program(mat) != 0) {
        // The texture tree is evaluated at the hit point; the baked texture above
        // is only the fallback for kernels without program support.
        albedo = eval_material_albedo_program(textures, 127, mat, shadeFrame, pathDepth, ray.origin, ray.direction, hit_uv, hit.p, geom_n)
            * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
        albedo = max(albedo, float3(0.0f));
    }
    if (mat.type == 0 || mat.type == 7 || mat.type == 10 || mat.type == 11) {
        albedo = clamp(albedo, float3(0.0f), float3(1.0f));
    }
    float4 albedo_spectral = sample_rgb_spectrum_runtime(albedo, ray.lambda.lambda, rgb2specData);
    // DiffuseTransmission: pbrt-v4 scales and clamps reflectance and transmittance per
    // wavelength, r = Clamp(scale * reflectance(lambda), 0, 1); mat.roughness.y is "scale".
    if (mat.type == 11) {
        albedo_spectral = clamp(albedo_spectral * mat.roughness.y, float4(0.0f), float4(1.0f));
    }
    // DiffuseTransmission: sample transmittance texture into mat.k if present
    if (mat.type == 11) {
        int transTexIdx = as_type<int>(mat.roughness.x);
        int transProgram = (((mat.paramPrograms0.x >> 16) & 0xFF) == 15) ? (mat.paramPrograms0.x & 0xFFFF) : 0;
        if (transProgram != 0 && ((mat.textureProgramInfo >> 8) & 0xFF) < 127) {
            // The transmittance tree evaluated at the hit; the program holds any scale texture.
            float3 t = eval_texture_program(textures, 127, mat.textureProgramInfo, transProgram, hit_uv, hit.p, geom_n);
            mat.k = clamp(t, float3(0.0f), float3(1.0f));
        } else if (transTexIdx >= 0 && transTexIdx < 127) {
            float2 trans_uv = texture_uv_transform(hit_uv, mat.transmittanceTexTransform);
            float4 transTexColor = sample_texture_wrap(textures[transTexIdx], trans_uv, mat.transmittanceWrapMode);
            mat.k = clamp(transTexColor.rgb * mat.conductorParams.xyz, float3(0.0f), float3(1.0f));
        } else {
            mat.k = clamp(mat.k, float3(0.0f), float3(1.0f));
        }
    }
    float4 transmission_spectral = (mat.type == 11)
        ? clamp(sample_rgb_spectrum_runtime(mat.k, ray.lambda.lambda, rgb2specData) * mat.roughness.y, float4(0.0f), float4(1.0f))
        : float4(0.0f);
    // pbrt-v4 DiffuseTransmissionBxDF picks the lobe by the largest value of the scaled
    // R and T at the path's wavelengths.
    float dtReflectProb = max(max(albedo_spectral.x, albedo_spectral.y), max(albedo_spectral.z, albedo_spectral.w));
    float dtTransmitProb = max(max(transmission_spectral.x, transmission_spectral.y), max(transmission_spectral.z, transmission_spectral.w));

 // Matte (Diffuse)
        float3 radiance = float3(0, 0, 0);

        increment_gpu_debug_counter(mediumDebugCounters, 6u, diagnosticsEnabled);

        // Counters [8]-[15] are reserved for focused light diagnostics.

        RNG rng_dl;
        init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 34567ULL);
        uint directLightSelectDim = gpu_compact_path_surface_direct_light_select_dim(pathDepth);
        uint directLightSampleDimX = gpu_compact_path_surface_direct_light_sample_dim_x(pathDepth);
        uint directLightSampleDimY = gpu_compact_path_surface_direct_light_sample_dim_y(pathDepth);
        uint directInfiniteSelectDim = gpu_compact_path_surface_direct_infinite_select_dim(pathDepth);
        float lightChoicePMF = 1.0f;
        uint sampledLightIndex = 0u;
        float directInfiniteSelect = 0.0f;
        float directLightSampleX = 0.0f;
        float directLightSampleY = 0.0f;
        float3 wo = -ray.direction;
        float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo, gpu_ray_epsilon_scale(ray.renderOptions));
        if (lightCount > 0u) {
            float uLight = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                           directLightSelectDim, ray.rngSeed);
            directLightSampleX = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                 directLightSampleDimX, ray.rngSeed);
            directLightSampleY = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                 directLightSampleDimY, ray.rngSeed);
            directInfiniteSelect = bdpt_sampler_1d(ray.renderOptions, &rng_dl, sampleIndex, index,
                                                   directInfiniteSelectDim, ray.rngSeed);
            sample_light_index_for_render_options(lightPMF, lightCount, lights, lightCtxP, n,
                                                  emissiveTriangleCount, uLight, ray.renderOptions,
                                                  sampledLightIndex, lightChoicePMF);
            if (lightChoicePMF > 0.0f) {
                increment_gpu_debug_counter(mediumDebugCounters, 7u, diagnosticsEnabled);
            }
        }

        for (uint i = 0; i < lightCount; ++i) {
            if (i != sampledLightIndex) continue;
            if (lightChoicePMF <= 0.0f) continue;
            GPU_Light light = lights[i];
            float3 L;
            float3 Li;
            float dist;
            float p_light_infinite = 1.0f;
            float p_light_area = 0.0f;
            float3 lightPoint = float3(0.0f);
            float3 lightNormal = float3(0.0f, 1.0f, 0.0f);
            bool hasLightEndpoint = false;
            
            if (light.type == 2) { // Infinite / Ambient Approximation
                if (light.environmentMapIndex == 0u) {
                    continue;
                }
                sample_infinite_light_with_samples(lights, float2(directInfiniteSelect, directLightSampleX),
                                                   float2(directLightSampleY, 0.0f),
                                                   n, light, envMap, envMapMarginalCDF,
                                                   envMapConditionalCDF, lightCtxP,
                                                   L, Li, dist, p_light_infinite);
            } else if (light.type == 0) { // Point
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 6) { // Diffuse area (approximate center+normal model)
                if (light.texIndex >= 0) {
                    float uPick = directInfiniteSelect;
                    uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light_area(&rng_dl, lightCtxP, n, emissiveTriangles,
                                                           emissiveTriangleCount,
                                                           rangeStart, rangeEnd, uPick,
                                                           float2(directLightSampleX, directLightSampleY),
                                                           L, Li, dist, p_light_area, lightPoint, lightNormal);
                    } else {
                        sample_emissive_triangle(&rng_dl, lightCtxP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                } else {
                    sample_area_light_with_uv(&rng_dl, lightCtxP, light,
                                              float2(directLightSampleX, directLightSampleY),
                                              true, L, Li, dist, p_light_area,
                                              lightPoint, lightNormal);
                }
                hasLightEndpoint = true;
            } else if (light.type == 1) { // Distant
                L = normalize(light.direction);
                Li = light.color;
                dist = infinite_light_shadow_distance(light);
            } else if (light.type == 3) { // Spot
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;

                // PBRT: transform direction-from-light-to-surface into light local space,
                // then cosTheta = localDir.z (spot light emits along +z in local space)
                float3 wLocal = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                float cosThetaLight = wLocal.z;
                float falloff = 0.0f;
                float cosTotalWidth = light.coneAngles.x;
                float cosFalloffStart = light.coneAngles.y;

                if (cosThetaLight >= cosFalloffStart) {
                    falloff = 1.0f;
                } else if (cosThetaLight > cosTotalWidth && cosTotalWidth != cosFalloffStart) {
                    falloff = pbrt_smooth_step(cosThetaLight, cosTotalWidth, cosFalloffStart);
                }

                Li = (light.color * falloff) / (dist * dist);
                increment_gpu_debug_counter(mediumDebugCounters, 9u, diagnosticsEnabled);
                if (falloff > 0.0f) {
                    increment_gpu_debug_counter(mediumDebugCounters, 8u, diagnosticsEnabled);
                }
                if (falloff >= 1.0f) {
                    increment_gpu_debug_counter(mediumDebugCounters, 10u, diagnosticsEnabled);
                }
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 4) { // Goniometric
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0) phi += 2.0f * M_PI_F;
                
                float2 uv = goniometric_light_uv(localDir);
                float4 texColor = float4(1.0f);
                if (light.texIndex >= 0 && light.texIndex < 127) {
                    constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                    texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                }
                
                Li = (light.color * float3(goniometric_light_scale(texColor))) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 5) { // Projection
                float3 toLight = light.position - lightCtxP;
                dist = length(toLight);
                L = toLight / dist;
                
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                
                // Frustum Cull
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float2 projExtent = projection_light_half_extent(light);
                    
                    if (abs(x) > projExtent.x || abs(y) > projExtent.y) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * projExtent.x) + 0.5f, 0.5f - y / (2.0f * projExtent.y));
                        float4 texColor = float4(1.0f);
                        if (light.texIndex >= 0 && light.texIndex < 127) {
                            constexpr sampler lightImageSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
                            texColor = textures[light.texIndex].sample(lightImageSampler, uv);
                        }
                        Li = (light.color * texColor.xyz) / (dist * dist);
                    }
                }
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else {
                L = normalize(light.direction);
                Li = light.color;
                dist = infinite_light_shadow_distance(light);
            }
            float nDotL = dot(n, L);
            float cosTheta;
            float4 bsdfColorSpectral;
            if (mat.type == 11) {
                cosTheta = abs(nDotL);
                bsdfColorSpectral = (nDotL >= 0.0f) ? albedo_spectral : transmission_spectral;
            } else {
                cosTheta = max(0.0f, nDotL);
                bsdfColorSpectral = albedo_spectral;
            }
            bool useMIS = light_uses_mis(lights[i]);
            float lightPDF = lightChoicePMF;
            if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
            else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
            float p_bsdf = cosTheta * (1.0f / M_PI_F);
            float bsdfPDF = useMIS ? p_bsdf : 0.0f;
            float lightPDFForMIS = max(lightPDF, 1e-8f);
            float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
            if (mat.type == 11 && useMIS) {
                float pr = dtReflectProb;
                float pt = dtTransmitProb;
                float total = pr + pt;
                if (total > 1e-7f) {
                    float lobeProbability = (nDotL >= 0.0f) ? (pr / total) : (pt / total);
                    bsdfPDFForMIS = p_bsdf * lobeProbability;
                } else {
                    bsdfPDFForMIS = 0.0f;
                }
            }
            float4 prevRUForShadow = max(ray.prevRU, float4(0.0f));
            float4 r_u_shadow = prevRUForShadow * bsdfPDFForMIS;
            float4 r_l_shadow = prevRUForShadow * lightPDFForMIS;
            float directDenomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
            float4 fCosSpectral = bsdfColorSpectral * (cosTheta * (1.0f / M_PI_F));
            float4 unoccludedPacket = spectral_direct_packet_light_spectral_f(ray.throughput.values, ray.lambda.lambda, light, Li, fCosSpectral, rgb2specData);

            // For DiffuseTransmission (type 11) with light behind surface, flip normals for shadow origin
            float3 shadow_geom_n = geom_n;
            float3 shadow_n = n;
            if (mat.type == 11 && nDotL < 0.0f) {
                shadow_geom_n = -geom_n;
                shadow_n = -n;
            }
            float3 shadowOrigin;
            float3 shadowDirection;
            float shadowMaxDistance;
            setup_shadow_segment(hit.p, shadow_geom_n, shadow_n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                 shadowOrigin, shadowDirection, shadowMaxDistance, gpu_ray_epsilon_scale(ray.renderOptions));

            bool useQueuedShadow = (enableQueuedShadowRays != 0u);
            if (useQueuedShadow) {
                uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                    if (out < shadowQueueCapacity) {
                        GPU_ShadowRay s;
                        s.origin = shadowOrigin;
                        s.direction = shadowDirection;
                    s.maxDistance = shadowMaxDistance;
                    s.pixelIndex = index;
                        s.contribution = unoccludedPacket;
                        s.lambda.lambda = ray.lambda.lambda;
                        s.lambda.pdf = ray.lambda.pdf;
                        s.mediumIndex = spawned_ray_medium(s.direction, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                        s.r_u = r_u_shadow;
                        s.r_l = r_l_shadow;
                        shadowRays[out] = s;
                    } else {
                        atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                        // Queue overflow fallback to inline shadow test to avoid silently dropping direct lighting.
                    raytracing::ray shadowRay;
                    shadowRay.origin = shadowOrigin;
                    shadowRay.direction = shadowDirection;
                    shadowRay.min_distance = 0.0f;
                    shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                        float denomMIS = directDenomMIS;
                        radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData) / denomMIS;
                    }
                }
            } else {
                // Shadow Ray
                raytracing::ray shadowRay;
                shadowRay.origin = shadowOrigin;
                shadowRay.direction = shadowDirection;
                shadowRay.min_distance = 0.0f;
                shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                    float denomMIS = directDenomMIS;
                    radiance += spectral_packet_to_rgb(unoccludedPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData) / denomMIS;
                }
            }
        }
        
        // Stratified emissive-triangle NEE for direct lighting from actual emissive geometry.
        if (false && emissiveTriangleCount > 0) {
            float invEmissiveSamples = 1.0f / float(emissiveSampleCount);
            for (uint s = 0; s < emissiveSampleCount; ++s) {
                float uPick = (float(s) + rand_float(&rng_dl)) * invEmissiveSamples;
                float3 L_emit;
                float3 Li_emit;
                float dist_emit;
                float p_light_emit;
                sample_emissive_triangle(&rng_dl, lightCtxP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L_emit, Li_emit, dist_emit, p_light_emit);
                
                if (p_light_emit > 0.0f && (Li_emit.x > 0.0f || Li_emit.y > 0.0f || Li_emit.z > 0.0f)) {
                    float cosTheta = max(0.0f, dot(n, L_emit));
                    float p_bsdf = cosTheta * (1.0f / M_PI_F);
                    float w_light = p_light_emit / max(1e-8f, p_light_emit + p_bsdf);
                    float4 fCosSpectralEmit = albedo_spectral * (cosTheta * (1.0f / M_PI_F) * w_light);
                    float4 unoccludedEmitPacket = spectral_direct_packet_spectral_f(ray.throughput.values, ray.lambda.lambda, Li_emit, fCosSpectralEmit, rgb2specData) * invEmissiveSamples;

                    bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                    if (useQueuedShadow) {
                        uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                        if (out < shadowQueueCapacity) {
                            GPU_ShadowRay sray;
                            sray.origin = hit.p + n * 0.005f;
                            sray.direction = L_emit;
                            sray.maxDistance = dist_emit - 0.002f;
                            sray.pixelIndex = index;
                            sray.contribution = unoccludedEmitPacket;
                            sray.lambda.lambda = ray.lambda.lambda;
                            sray.lambda.pdf = ray.lambda.pdf;
                            sray.mediumIndex = spawned_ray_medium(sray.direction, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                            sray.r_u = max(ray.prevRU, float4(0.0f));
                            sray.r_l = float4(0.0f);
                            shadowRays[out] = sray;
                        } else {
                            atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                            raytracing::ray shadowRay;
                            shadowRay.origin = hit.p + n * 0.005f;
                            shadowRay.direction = L_emit;
                            shadowRay.min_distance = 0.0f;
                            shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                                radiance += spectral_packet_to_rgb(unoccludedEmitPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData);
                            }
                        }
                    } else {
                        raytracing::ray shadowRay;
                        shadowRay.origin = hit.p + n * 0.005f;
                        shadowRay.direction = L_emit;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFF)) {
                            radiance += spectral_packet_to_rgb(unoccludedEmitPacket, ray.lambda.lambda, ray.lambda.pdf, rgb2specData);
                        }
                    }
                }
            }
        }
        
        
        float3 addedLight = clamp_max_component(radiance, rgb2specData);

        if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
            !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
            pixels[index].color += float4(addedLight, 1.0f);
        }

        // Indirect Lighting (Bounce)
        RNG rng;
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
        float rndChoice = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                          gpu_compact_path_surface_indirect_bsdf_select_dim(pathDepth),
                                          ray.rngSeed);
        float rnd1 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                     gpu_compact_path_surface_indirect_bsdf_sample_dim_x(pathDepth),
                                     ray.rngSeed);
        float rnd2 = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                     gpu_compact_path_surface_indirect_bsdf_sample_dim_y(pathDepth),
                                     ray.rngSeed);

        float r_diff = sqrt(rnd1);
        float theta_diff = 2.0f * M_PI_F * rnd2;
        float x_diff = r_diff * cos(theta_diff);
        float y_diff = r_diff * sin(theta_diff);
        float z_diff = sqrt(max(0.0f, 1.0f - x_diff * x_diff - y_diff * y_diff));

        // DiffuseTransmission (type 11): probabilistically choose reflect vs transmit
        float4 f_bounce_spectral = albedo_spectral * (1.0f / M_PI_F);
        bool isTransmission = false;
        float selectedLobeProbability = 1.0f;
        if (mat.type == 11) {
            float rE = dtReflectProb;
            float tE = dtTransmitProb;
            float total = rE + tE;
            if (total < 1e-7f) { rays[index].active = false; return; }
            isTransmission = (rndChoice < tE / total);
            if (isTransmission) {
                z_diff = -z_diff;
                selectedLobeProbability = tE / total;
                f_bounce_spectral = transmission_spectral * (1.0f / M_PI_F);
            } else {
                selectedLobeProbability = rE / total;
                f_bounce_spectral = albedo_spectral * (1.0f / M_PI_F);
            }
        }

        float3 ss = shading_tangent(n, dpdu_w);
        float3 ts = cross(n, ss);

        float3 wi_l = float3(x_diff, y_diff, z_diff);
        float3 wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * n);

        // For transmission, spawn from back side
        float3 bounce_geom_n = geom_n;
        float3 bounce_n = n;
        if (isTransmission) {
            bounce_geom_n = -geom_n;
            bounce_n = -n;
        }
        rays[index].origin = spawn_surface_ray_origin(hit.p, bounce_geom_n, bounce_n, wi, gpu_ray_epsilon_scale(ray.renderOptions));
        rays[index].direction = wi;
        rays[index].mediumIndex = spawned_ray_medium(wi, medium_n, geom_n, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
        rays[index].tMax = 1e30f;
        rays[index].lastSpecularBounce = 0;
        rays[index].anyNonSpecularBounces = true; // Matte/DiffuseTransmission is always non-specular

        float pdf = (abs(z_diff) / M_PI_F) * selectedLobeProbability; // cos(theta) / pi, with reflection/transmission choice
        if (pdf <= 1e-6f) {
            rays[index].active = false;
            return;
        }
        rays[index].prevRU = ray.prevRU;
        rays[index].prevRL = ray.prevRU / max(pdf, 1e-8f);
        rays[index].etaScale = ray.etaScale;

        // For non-type-11 (regular matte), f/pi * |cos| / (|cos|/pi) = albedo.
        // Convert reflectance via RGBAlbedoSpectrum (not unbounded) for correct spectral shape.
        if (mat.type != 11) {
            rays[index].throughput.values *= albedo_spectral;
        } else {
            rays[index].throughput.values *= f_bounce_spectral * (abs(z_diff) / pdf);
        }

        if (isnan(rays[index].throughput.values.x) || isnan(rays[index].throughput.values.y) || isnan(rays[index].throughput.values.z) ||
            isinf(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.y) || isinf(rays[index].throughput.values.z)) {
            rays[index].active = false;
            return;
        }


        float rrSample = bdpt_sampler_1d(ray.renderOptions, &rng, sampleIndex, index,
                                         gpu_compact_path_surface_indirect_rr_dim(pathDepth),
                                         ray.rngSeed);
        if (!apply_russian_roulette_sample(rrSample, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
            return;
        }

}

// MARK: - MetalFX Denoiser AOV Kernels

// Folds one sample's radiance into the film with its signed filter weight
// (used only for filters with negative lobes), then clears the staging buffer.
//
// pbrt-v4 RGBFilm keeps rgbSum and weightSum per pixel and reports rgbSum / weightSum.
// Dividing by the sample count instead is right only on average: with signed weights
// the per-pixel weight sum scatters around the count, which shows up as extra noise.
// The film buffer is read everywhere as "sum over samples", so it is rewritten here as
// (rgbSum / weightSum) * samplesMerged.
kernel void merge_filter_weighted_sample(
    device GPU_FilmPixel *samplePixels [[buffer(0)]],
    device GPU_FilmPixel *pixels [[buffer(1)]],
    device const float *pixelFilterWeights [[buffer(2)]],
    constant uint &pixelCount [[buffer(3)]],
    device float4 *filterSums [[buffer(4)]],
    constant float &samplesMerged [[buffer(5)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid >= pixelCount) return;
    float4 c = samplePixels[tid].color;
    float w = pixelFilterWeights[tid];
    float4 sums = filterSums[tid] + float4(c.rgb * w, w);
    filterSums[tid] = sums;
    // Every sample carries the same |weight|, so a sum of opposite signs that should
    // cancel leaves only rounding residue; a real weight sum is at least one |weight|.
    float3 mean = (abs(sums.w) > 0.5f * abs(w)) ? sums.rgb / sums.w : float3(0.0f);
    pixels[tid].color = float4(mean * samplesMerged, pixels[tid].color.a + c.a);
    samplePixels[tid].color = float4(0.0f);
}

kernel void capture_primary_aov(
    device GPU_Intersection *hits [[buffer(0)]],
    texture2d<float, access::write> depthTex [[texture(0)]],
    constant uint2 &resolution [[buffer(1)]],
    uint2 tid [[thread_position_in_grid]]
) {
    if (tid.x >= resolution.x || tid.y >= resolution.y) return;
    uint idx = tid.y * resolution.x + tid.x;
    float depth = hits[idx].distance;
    if (depth <= 0 || isinf(depth)) depth = 1e10f;
    depthTex.write(float4(depth, 0, 0, 0), tid);
}

kernel void prepare_denoiser_input(
    device GPU_FilmPixel *pixels [[buffer(0)]],
    texture2d<half, access::write> colorTex [[texture(0)]],
    constant uint2 &resolution [[buffer(1)]],
    constant float &invSampleCount [[buffer(2)]],
    uint2 tid [[thread_position_in_grid]]
) {
    if (tid.x >= resolution.x || tid.y >= resolution.y) return;
    uint idx = tid.y * resolution.x + tid.x;
    float4 c = pixels[idx].color * invSampleCount;
    c = max(c, 0.0f);
    colorTex.write(half4(c), tid);
}

kernel void write_denoiser_output(
    texture2d<half, access::read> colorTex [[texture(0)]],
    device GPU_FilmPixel *pixels [[buffer(0)]],
    constant uint2 &resolution [[buffer(1)]],
    constant float &sampleCount [[buffer(2)]],
    uint2 tid [[thread_position_in_grid]]
) {
    if (tid.x >= resolution.x || tid.y >= resolution.y) return;
    uint idx = tid.y * resolution.x + tid.x;
    half4 c = colorTex.read(tid);
    pixels[idx].color = float4(c) * sampleCount;
}

// ============================================================================
// MARK: - Measured BRDF (Dupuy-Jakob 2018) — PiecewiseLinear2D functions + kernel
// ============================================================================

// Coordinate transforms
#include "KernelsMeasuredBRDF.metalh"
// Atomic float add via CAS loop
#include "KernelsSPPMBDPTHelpers.metalh"
// store visible point at first diffuse hit.
// Keep ray-tracing threadgroups small enough for these multi-bounce kernels.
[[max_total_threads_per_threadgroup(128)]]
kernel void sppm_generate_visible_points(
    device GPU_SPPMVisiblePoint *visiblePoints  [[buffer(0)]],
    device GPU_FilmPixel *pixels                [[buffer(1)]],
    constant uint4 &resolution                  [[buffer(2)]],
    constant uint &iterationIndex               [[buffer(3)]],
    constant GPU_Camera &camera                 [[buffer(4)]],
    constant float &initialRadius               [[buffer(5)]],
    device GPU_Material *materials              [[buffer(6)]],
    raytracing::instance_acceleration_structure accel [[buffer(7)]],
    device GPU_InstanceData *instanceData       [[buffer(8)]],
    device packed_float3 *vertices              [[buffer(9)]],
    device uint *indices                        [[buffer(10)]],
    device packed_float3 *normals               [[buffer(11)]],
    device float2 *uvs                          [[buffer(12)]],
    device GPU_Light *lights                    [[buffer(13)]],
    constant uint &lightCount                   [[buffer(14)]],
    device GPU_AnalyticShape *analyticShapes    [[buffer(15)]],
    constant uint &numAnalyticShapes            [[buffer(16)]],
    constant int &initialMediumIndex            [[buffer(17)]],
    constant uint &maxDepth                     [[buffer(18)]],
    device const float *rgb2specData            [[buffer(19)]],
    device float *envMapMarginalCDF             [[buffer(20)]],
    device float *envMapConditionalCDF          [[buffer(21)]],
    device const float *lightPMF                [[buffer(22)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(23)]],
    constant uint &emissiveTriangleCount        [[buffer(24)]],
    device float *emissiveTriangleCDF           [[buffer(25)]],
    device GPU_Medium *media                    [[buffer(26)]],
    constant uint &mediumSlotCount              [[buffer(27)]],
    device const float *measuredBRDFData        [[buffer(28)]],
    device const float *majorantGridData        [[buffer(29)]],
    device int *emissivePrimitiveToLightIndex   [[buffer(30)]],
    array<texture2d<float>, 119> textures       [[texture(0)]],
    array<texture3d<float>, 8> mediumTextures   [[texture(119)]],
    texture2d<float> envMap                     [[texture(127)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.w) return;
    uint tileIndex = id.y * resolution.x + id.x;
    uint tilePixels = resolution.x * resolution.w;
    id.y += resolution.z;
    uint pixelIndex = id.y * resolution.x + id.x;
    bool bdptCameraContinuation = specializedTransport ? bidirectionalSPPM : (maxDepth & 0x80000000u) != 0u;
    uint effectiveMaxDepth = maxDepth & 0x7fffffffu;
    uint pixelCount = resolution.x * resolution.y;
    float bdptSplatScale = (float(max(1u, camera.fullResolution.x)) *
                            float(max(1u, camera.fullResolution.y))) /
                           max(float(max(1u, pixelCount)), 1.0f);

    uint vpSlots = bdptCameraContinuation
        ? ((effectiveMaxDepth > 1u) ? (effectiveMaxDepth - 1u) : 1u)
        : 1u;
    for (uint slot = 0u; slot < vpSlots; ++slot) {
        uint initIndex = tileIndex + slot * tilePixels;
        // Initialize visible point as invalid
        visiblePoints[initIndex].valid = 0;
        visiblePoints[initIndex].geomNormal = float3(0.0f);
        visiblePoints[initIndex].geomPad = 0.0f;
        visiblePoints[initIndex].M = 0.0f;
        visiblePoints[initIndex].phi_x = 0.0f;
        visiblePoints[initIndex].phi_y = 0.0f;
        visiblePoints[initIndex].phi_z = 0.0f;
        visiblePoints[initIndex].phi_w = 0.0f;
        visiblePoints[initIndex].mediumIndex = -1;
        visiblePoints[initIndex].cameraPdfFwd = 0.0f;
        visiblePoints[initIndex].cameraPdfRev = 0.0f;
        visiblePoints[initIndex].cameraMisPrefix = 0.0f;
        visiblePoints[initIndex].cameraDepth = 0u;

        // Only reset radius/N/tau on first iteration
        if (iterationIndex == 0) {
            visiblePoints[initIndex].searchRadius = initialRadius;
            visiblePoints[initIndex].N = 0.0f;
            visiblePoints[initIndex].tau = float4(0.0f);
        }
    }

    RNG rng;
    init_rng(&rng,
             uint64_t(pixelIndex) ^ uint64_t(camera.rngSeed),
             uint64_t(iterationIndex) * 7654321ULL + uint64_t(camera.rngSeed) * 1442695040888963407ULL);

    // PBRT samples wavelengths once per camera sample. SPPM keeps its shared
    // per-iteration packet so visible-point and photon passes use the same basis.
    float bdptWavelengthBase = 0.5f;
    if (bdptCameraContinuation &&
        (camera.renderOptions & GPU_RENDER_OPTION_DISABLE_WAVELENGTH_JITTER) == 0u) {
        bdptWavelengthBase = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex,
                                             GPU_CAMERA_WAVELENGTH_SAMPLE_DIM, camera.rngSeed);
    }

    // Generate camera ray
    float2 jitter = float2(0.0f);
    if ((camera.renderOptions & GPU_RENDER_OPTION_DISABLE_PIXEL_JITTER) == 0u) {
        float2 u = float2(
            bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex,
                            GPU_CAMERA_FILTER_SAMPLE_DIM_X, camera.rngSeed),
            bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex,
                            GPU_CAMERA_FILTER_SAMPLE_DIM_Y, camera.rngSeed));
        jitter = sample_camera_filter(u, camera);
    }
    float2 pRaster = float2(id.x + camera.rasterOffset.x,
                            id.y + camera.rasterOffset.y) + 0.5f + jitter;

    float3 originCamera = float3(0.0f);
    float3 dirCamera;

    if (camera.type == 0) {
        float4 pCamera = camera.rasterToCamera * float4(pRaster.x, pRaster.y, 0.0f, 1.0f);
        pCamera /= pCamera.w;
        dirCamera = normalize(pCamera.xyz);
        if (camera.lensRadius > 0.0f) {
            float2 uLens = float2(
                bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex,
                                GPU_CAMERA_LENS_SAMPLE_DIM_X, camera.rngSeed),
                bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex,
                                GPU_CAMERA_LENS_SAMPLE_DIM_Y, camera.rngSeed));
            float2 pLens = camera.lensRadius * sample_concentric_disk(uLens);
            float ft = camera.focalDistance / dirCamera.z;
            float3 pFocus = originCamera + dirCamera * ft;
            originCamera = float3(pLens.x, pLens.y, 0.0f);
            dirCamera = normalize(pFocus - originCamera);
        }
    } else if (camera.type == 1) {
        float4 pCamera = camera.rasterToCamera * float4(pRaster.x, pRaster.y, 0.0f, 1.0f);
        originCamera = pCamera.xyz;
        dirCamera = float3(0.0f, 0.0f, 1.0f);
        // pbrt-v4 OrthographicCamera::GenerateRay depth of field: the ray starts on the
        // lens and aims at the film point's projection onto the plane of focus.
        if (camera.lensRadius > 0.0f) {
            float2 uLens = float2(
                bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex,
                                GPU_CAMERA_LENS_SAMPLE_DIM_X, camera.rngSeed),
                bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex,
                                GPU_CAMERA_LENS_SAMPLE_DIM_Y, camera.rngSeed));
            float2 pLens = camera.lensRadius * sample_concentric_disk(uLens);
            float3 pFocus = originCamera + dirCamera * camera.focalDistance;
            originCamera = float3(pLens.x, pLens.y, 0.0f);
            dirCamera = normalize(pFocus - originCamera);
        }
    } else if (camera.type == 2) {
        float theta = M_PI_F * pRaster.y / float(max(1u, camera.fullResolution.y));
        float phi = 2.0f * M_PI_F * pRaster.x / float(max(1u, camera.fullResolution.x));
        float cosTheta, cosPhi;
        float sinTheta = sincos(theta, cosTheta);
        float sinPhi = sincos(phi, cosPhi);
        dirCamera = float3(sinTheta * cosPhi, cosTheta, sinTheta * sinPhi);
    } else if (camera.type == 3) {
        float3 d = camera_equal_area_square_to_sphere(float2(pRaster.x / float(max(1u, camera.fullResolution.x)),
                                                             pRaster.y / float(max(1u, camera.fullResolution.y))));
        dirCamera = float3(d.x, d.z, d.y);
    } else {
        dirCamera = float3(0.0f, 0.0f, 1.0f);
    }

    float3 origin = (camera.cameraToWorld * float4(originCamera, 1.0f)).xyz;
    float3 direction = normalize((camera.cameraToWorld * float4(dirCamera, 0.0f)).xyz);

    GPU_SampledWavelengths wav = bdptCameraContinuation
        ? sample_visible_wavelength_packet(bdptWavelengthBase)
        : sample_sppm_iteration_wavelengths(iterationIndex, camera.rngSeed, camera.renderOptions);

    float4 throughput = float4(camera.rayWeight);
    float cameraPdfFwd = 0.0f;
    float cameraPdfRev = 0.0f;
    float pendingCameraPdfDir = bdptCameraContinuation
        ? perspective_camera_direction_pdf(camera, direction)
        : 0.0f;
    float3 previousCameraVertexP = origin;
    float3 previousCameraVertexN = float3(0.0f);
    bool previousCameraVertexOnSurface = false;
    bool previousCameraVertexDelta = false;
    uint previousCameraVisiblePointIndex = 0xffffffffu;
    bool cameraAnyNonSpecularBounces = false;

    int currentMediumIndex = initialMediumIndex;

    // Trace camera path, following specular bounces
    for (uint depth = 0; depth < effectiveMaxDepth; depth++) {
        raytracing::ray ray;
        ray.origin = origin;
        ray.direction = direction;
        ray.min_distance = 1e-4f;
        ray.max_distance = 1e30f;

        float2 bestAnalyticUV = float2(0.0f);
        float3 bestAnalyticN = float3(0.0f);
        float3 bestCurveTangent = float3(0.0f);

        raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
        q.reset(ray, accel, 0xFF);

        while (q.next()) {
            if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
                uint instId = q.get_candidate_instance_id();
                GPU_InstanceData inst = instanceData[instId];
                int matIdx = inst.materialIndex;
                if (matIdx >= 0) {
                    GPU_Material mat = materials[matIdx];
                    if (mat.alphaTexIndex >= 0 && mat.alphaTexIndex < 119 && (inst.vertexOffset & 0x80000000) == 0) {
                        uint primId = q.get_candidate_primitive_id();
                        float2 bary = q.get_candidate_triangle_barycentric_coord();
                        uint i0 = indices[inst.indexOffset + primId * 3];
                        uint i1 = indices[inst.indexOffset + primId * 3 + 1];
                        uint i2 = indices[inst.indexOffset + primId * 3 + 2];
                        float2 uv0 = uvs[inst.vertexOffset + i0];
                        float2 uv1 = uvs[inst.vertexOffset + i1];
                        float2 uv2 = uvs[inst.vertexOffset + i2];
                        apply_default_triangle_uv(uv0, uv1, uv2);
                        float b_w = 1.0f - bary.x - bary.y;
                        float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                        float alphaVal = material_alpha_value(mat, textures, 119, hitUV, ray.origin + ray.direction * q.get_candidate_triangle_distance());
                        if (alpha_test_rejects(alphaVal, ray.origin, ray.direction)) continue;
                    }
                }
                q.commit_triangle_intersection();
            } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
                float tHit;
                float2 uv;
                float3 localN;
                if (analytic_intersection_eval(ray, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, ray.min_distance, q.get_committed_distance(), tHit, uv, localN)) {
                    bestAnalyticUV = uv;
                    bestAnalyticN = localN;
                    q.commit_bounding_box_intersection(tHit);
                }
            }
        }

        // --- Medium interaction (delta tracking for homogeneous media) ---
        float surfaceDist = (q.get_committed_intersection_type() != raytracing::intersection_type::none)
                            ? q.get_committed_distance() : 1e30f;
        bool scatteredInMedium = false;
        float3 mediumScatterP = float3(0.0f);
        float mediumScatterG = 0.0f;
        if (currentMediumIndex >= 0 && uint(currentMediumIndex) < mediumSlotCount) {
            GPU_Medium medium = media[currentMediumIndex];
            float4 sigma_a_spectral = sample_medium_sigma_a_coefficient_spectral(medium, wav.lambda,
                                                                                 rgb2specData, nullptr);
            float4 sigma_s_spectral = sample_medium_sigma_s_coefficient_spectral(medium, wav.lambda,
                                                                                 rgb2specData, nullptr);
            float4 sigma_t_spectral = sigma_a_spectral + sigma_s_spectral;
            if (medium.type == 1 || medium.type == 2) {
                float tMedium = surfaceDist;
                float4 Tr_ratio_spectral;
                float4 scatterSigmaS;
                float4 scatterSigmaT;
                if (sppm_sample_grid_medium_event(
                        origin, direction, surfaceDist, medium, sigma_t_spectral, wav.lambda, rgb2specData,
                        nullptr, &rng,
                        tMedium, Tr_ratio_spectral, scatterSigmaS, scatterSigmaT, majorantGridData,
                        mediumTextures)) {
                    float3 scatterP = origin + direction * tMedium;
                    float4 scatterSigmaA = max(scatterSigmaT - scatterSigmaS, float4(0.0f));
                    float3 uvw = (medium.worldToMedium * float4(scatterP, 1.0f)).xyz;
                    float4 mediumLe = sample_medium_Le_spectral(medium, uvw, wav.lambda, rgb2specData,
                                                                 mediumTextures);
                    if (any(mediumLe > float4(0.0f))) {
                        float4 absorbWeight = select(float4(0.0f), scatterSigmaA / scatterSigmaT,
                                                     scatterSigmaT > float4(1e-10f));
                        float4 emitted = throughput * Tr_ratio_spectral * absorbWeight * mediumLe;
                        float3 sensorRGB = spectral_packet_to_sensor_rgb(emitted, wav.lambda, wav.pdf, rgb2specData);
                        float3 outputRGB = sensor_rgb_to_output_rgb(sensorRGB, rgb2specData);
                        if (!bdptCameraContinuation) {
                            outputRGB = clamp_max_component(outputRGB, rgb2specData);
                        }
                        if (!isnan(outputRGB.x) && !isnan(outputRGB.y) && !isnan(outputRGB.z) &&
                            !isinf(outputRGB.x) && !isinf(outputRGB.y) && !isinf(outputRGB.z)) {
                            pixels[pixelIndex].color += float4(outputRGB, 0.0f);
                        }
                    }
                    throughput *= Tr_ratio_spectral * (scatterSigmaS / max(scatterSigmaT, float4(1e-8f)));

                    if (!bdptCameraContinuation || depth + 1u < effectiveMaxDepth) {
                        uint vpIndex = bdptCameraContinuation ? (tileIndex + depth * tilePixels) : pixelIndex;
                        visiblePoints[vpIndex].position = scatterP;
                        visiblePoints[vpIndex].normal = -direction;
                        visiblePoints[vpIndex].geomNormal = -direction;
                        visiblePoints[vpIndex].wo = float3(0.0f);
                        visiblePoints[vpIndex].materialIndex = -1;
                        visiblePoints[vpIndex].mediumIndex = currentMediumIndex;
                        visiblePoints[vpIndex].valid = 1;
                        visiblePoints[vpIndex].geomPad = (previousCameraVertexDelta ? 1.0f : 0.0f) +
                                                         ((bdptCameraContinuation && regularize_path_bsdfs(camera.renderOptions) && cameraAnyNonSpecularBounces) ? 4.0f : 0.0f);
                        visiblePoints[vpIndex].uv = float2(0.0f);
                        visiblePoints[vpIndex].throughput = throughput;
                        visiblePoints[vpIndex].lambda = wav;
                        float distPrev2 = distance_squared(scatterP, previousCameraVertexP);
                        cameraPdfFwd = (pendingCameraPdfDir > 0.0f) ? (pendingCameraPdfDir / max(distPrev2, 1e-8f)) : 0.0f;
                        cameraPdfRev = 0.0f;
                        visiblePoints[vpIndex].cameraPdfFwd = cameraPdfFwd;
                        visiblePoints[vpIndex].cameraPdfRev = cameraPdfRev;
                        visiblePoints[vpIndex].cameraMisPrefix =
                            bdptCameraContinuation ? bdpt_camera_mis_prefix(visiblePoints, previousCameraVisiblePointIndex, bdptSplatScale) : 0.0f;
                        visiblePoints[vpIndex].cameraDepth = depth + 1u;
                    }
                    mediumScatterP = scatterP;
                    mediumScatterG = medium.g;
                    scatteredInMedium = true;
                } else {
                    throughput *= Tr_ratio_spectral;
                }
            } else {
                float sigmaMaj0 = max(0.0f, sigma_t_spectral[0]);
                if (sigmaMaj0 > 1e-8f) {
                    float tMedium = -log(max(1e-8f, 1.0f - rand_float(&rng))) / sigmaMaj0;

                    if (tMedium < surfaceDist) {
                        float3 scatterP = origin + direction * tMedium;
                        float4 Tr_spectral = exp(-sigma_t_spectral * tMedium);
                        float4 mediumLe = sample_medium_Le_spectral(medium, float3(0.0f), wav.lambda, rgb2specData,
                                                                     mediumTextures);
                        if (any(mediumLe > float4(0.0f))) {
                            float emissionPdf = max(1e-8f, sigmaMaj0 * Tr_spectral[0]);
                            float4 emitted = throughput * Tr_spectral * sigma_a_spectral * mediumLe / emissionPdf;
                            float3 sensorRGB = spectral_packet_to_sensor_rgb(emitted, wav.lambda, wav.pdf, rgb2specData);
                            float3 outputRGB = sensor_rgb_to_output_rgb(sensorRGB, rgb2specData);
                            if (!bdptCameraContinuation) {
                                outputRGB = clamp_max_component(outputRGB, rgb2specData);
                            }
                            if (!isnan(outputRGB.x) && !isnan(outputRGB.y) && !isnan(outputRGB.z) &&
                                !isinf(outputRGB.x) && !isinf(outputRGB.y) && !isinf(outputRGB.z)) {
                                pixels[pixelIndex].color += float4(outputRGB, 0.0f);
                            }
                        }

                        float pAbsorb = clamp(sigma_a_spectral[0] / sigmaMaj0, 0.0f, 1.0f);
                        float pScatter = clamp(sigma_s_spectral[0] / sigmaMaj0, 0.0f, max(0.0f, 1.0f - pAbsorb));
                        if (rand_float(&rng) < pAbsorb || pScatter <= 0.0f) {
                            throughput = float4(0.0f);
                            break;
                        }
                        float scatterPdf = max(1e-8f, Tr_spectral[0] * sigma_s_spectral[0]);
                        throughput *= Tr_spectral * sigma_s_spectral / scatterPdf;

                        if (!bdptCameraContinuation || depth + 1u < effectiveMaxDepth) {
                            uint vpIndex = bdptCameraContinuation ? (tileIndex + depth * tilePixels) : pixelIndex;
                            visiblePoints[vpIndex].position = scatterP;
                            visiblePoints[vpIndex].normal = -direction;
                            visiblePoints[vpIndex].geomNormal = -direction;
                            visiblePoints[vpIndex].wo = float3(0.0f);
                            visiblePoints[vpIndex].materialIndex = -1;
                            visiblePoints[vpIndex].mediumIndex = currentMediumIndex;
                            visiblePoints[vpIndex].valid = 1;
                            visiblePoints[vpIndex].geomPad = (previousCameraVertexDelta ? 1.0f : 0.0f) +
                                                             ((bdptCameraContinuation && regularize_path_bsdfs(camera.renderOptions) && cameraAnyNonSpecularBounces) ? 4.0f : 0.0f);
                            visiblePoints[vpIndex].uv = float2(0.0f);
                            visiblePoints[vpIndex].throughput = throughput;
                            visiblePoints[vpIndex].lambda = wav;
                            float distPrev2 = distance_squared(scatterP, previousCameraVertexP);
                            cameraPdfFwd = (pendingCameraPdfDir > 0.0f) ? (pendingCameraPdfDir / max(distPrev2, 1e-8f)) : 0.0f;
                            cameraPdfRev = 0.0f;
                            visiblePoints[vpIndex].cameraPdfFwd = cameraPdfFwd;
                            visiblePoints[vpIndex].cameraPdfRev = cameraPdfRev;
                            visiblePoints[vpIndex].cameraMisPrefix =
                                bdptCameraContinuation ? bdpt_camera_mis_prefix(visiblePoints, previousCameraVisiblePointIndex, bdptSplatScale) : 0.0f;
                            visiblePoints[vpIndex].cameraDepth = depth + 1u;
                        }
                        mediumScatterP = scatterP;
                        mediumScatterG = medium.g;
                        scatteredInMedium = true;
                    } else {
                        float4 Tr_spectral = exp(-sigma_t_spectral * surfaceDist);
                        throughput *= Tr_spectral / max(Tr_spectral[0], 1e-8f);
                    }
                } else {
                    // The first wavelength is not attenuated here; the others still are.
                    throughput *= exp(-sigma_t_spectral * surfaceDist);
                }
            }
        }

	        if (scatteredInMedium) {
	            if (bdptCameraContinuation && lightCount > 0) {
	                uint mediumLightSampleDim = gpu_sppm_camera_medium_light_sample_base_dim(depth);
	                float uLight = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim, camera.rngSeed);
	                uint li = sample_light_index_from_pmf(lightPMF, lightCount, uLight);
	                float pChoice = light_pmf_at(lightPMF, lightCount, li);
	                GPU_Light light = lights[li];

	                float3 L_dir = float3(0.0f);
	                float3 Li = float3(0.0f);
	                float lightDist = 1e30f;
	                float p_light = 0.0f;
	                float sampledLightBlackbodyTemperature = 0.0f;
	                float sampledLightBlackbodyScale = 0.0f;
	                float3 lightPoint = float3(0.0f);
	                float3 lightNormal = float3(0.0f, 1.0f, 0.0f);
	                float sampledLightToCameraPdfArea = 0.0f;
	                float sampledCameraToLightPdfAreaFactor = 0.0f;
	                float sampledLightOriginPdfArea = 0.0f;

	                if (light.type == 0) {
	                    float3 toLight = light.position - mediumScatterP;
	                    lightDist = length(toLight);
	                    L_dir = toLight / max(lightDist, 1e-8f);
	                    Li = light.color / max(lightDist * lightDist, 1e-8f);
	                    p_light = 1.0f;
	                    sampledLightToCameraPdfArea = (0.25f * M_1_PI_F) / max(lightDist * lightDist, 1e-8f);
	                    sampledCameraToLightPdfAreaFactor = 1.0f / max(lightDist * lightDist, 1e-8f);
	                } else if (light.type == 1) {
	                    L_dir = normalize(light.direction);
	                    Li = light.color;
	                    lightDist = infinite_light_shadow_distance(light);
		                    p_light = 1.0f;
		                    float worldRadius = max(light.coneAngles.x, 1e-3f);
		                    sampledLightToCameraPdfArea = 1.0f / max(M_PI_F * worldRadius * worldRadius, 1e-8f);
		                    sampledCameraToLightPdfAreaFactor = 1.0f;
		                    sampledLightOriginPdfArea = pChoice / max(M_PI_F * worldRadius * worldRadius, 1e-8f);
		                } else if (environmentMode != 0u && light.type == 2) {
	                    sample_infinite_light_with_samples(lights,
	                        float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 2u, camera.rngSeed),
	                               bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 3u, camera.rngSeed)),
	                        float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 4u, camera.rngSeed),
	                               bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 5u, camera.rngSeed)),
	                        -direction, light, envMap, envMapMarginalCDF, envMapConditionalCDF,
	                        mediumScatterP, L_dir, Li, lightDist, p_light);
	                    float worldRadius = max(light.coneAngles.x, 1e-3f);
	                    sampledLightToCameraPdfArea = 1.0f / max(M_PI_F * worldRadius * worldRadius, 1e-8f);
	                    sampledLightOriginPdfArea = bdpt_infinite_light_origin_pdf(L_dir, lights, lightCount,
	                                                                                lightPMF, envMap,
	                                                                                envMapMarginalCDF,
	                                                                                envMapConditionalCDF,
	                                                                                mediumScatterP);
	                } else if (light.type == 3) {
	                    float3 toLight = light.position - mediumScatterP;
	                    lightDist = length(toLight);
	                    L_dir = toLight / max(lightDist, 1e-8f);
	                    float3 wLocal = normalize((light.worldToLight * float4(-L_dir, 0.0f)).xyz);
	                    float cosA = wLocal.z;
	                    float falloff = 0.0f;
	                    if (cosA >= light.coneAngles.y) {
	                        falloff = 1.0f;
	                    } else if (cosA > light.coneAngles.x && light.coneAngles.x != light.coneAngles.y) {
	                        falloff = pbrt_smooth_step(cosA, light.coneAngles.x, light.coneAngles.y);
	                    }
	                    Li = light.color * falloff / max(lightDist * lightDist, 1e-8f);
	                    p_light = 1.0f;
	                    sampledLightToCameraPdfArea = pbrt_spot_light_sample_le_pdf_dir(cosA,
	                                                                                   light.coneAngles.x,
	                                                                                   light.coneAngles.y) /
	                                                  max(lightDist * lightDist, 1e-8f);
	                    sampledCameraToLightPdfAreaFactor = 1.0f / max(lightDist * lightDist, 1e-8f);
	                } else if (light.type == 6) {
	                    if (light.texIndex < 0) {
	                        float2 areaSample = float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 2u, camera.rngSeed),
	                                                   bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 3u, camera.rngSeed));
	                        sample_area_light_with_uv(&rng, mediumScatterP, light, areaSample, true,
	                                                  L_dir, Li, lightDist, p_light,
	                                                  lightPoint, lightNormal);
	                        sampledLightBlackbodyTemperature = light.portalV0.x;
	                        sampledLightBlackbodyScale = light.portalV0.y;
	                        float cosLightEndpoint = dot(lightNormal, -L_dir);
	                        float lightDirPdf = light.twoSided
	                                            ? abs(cosLightEndpoint) * (0.5f / M_PI_F)
	                                            : max(0.0f, cosLightEndpoint) * (1.0f / M_PI_F);
	                        float lightEndpointCosForPdf = light.twoSided
	                                                       ? abs(cosLightEndpoint)
	                                                       : max(0.0f, cosLightEndpoint);
	                        sampledLightToCameraPdfArea = lightDirPdf / max(lightDist * lightDist, 1e-8f);
	                        sampledCameraToLightPdfAreaFactor = lightEndpointCosForPdf / max(lightDist * lightDist, 1e-8f);
	                        sampledLightOriginPdfArea = pChoice / max(light.coneAngles.x, 1e-8f);
	                    } else if (emissiveTriangleCount > 0) {
	                        float uPick = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 1u, camera.rngSeed);
	                        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
	                        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
	                        if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
	                            sample_emissive_triangle_for_light_area_with_metadata(
	                                &rng, mediumScatterP, -direction, emissiveTriangles, emissiveTriangleCount,
	                                rangeStart, rangeEnd, uPick,
	                                float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 2u, camera.rngSeed),
	                                       bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, mediumLightSampleDim + 3u, camera.rngSeed)),
	                                L_dir, Li, lightDist, p_light, lightPoint, lightNormal,
	                                sampledLightBlackbodyTemperature, sampledLightBlackbodyScale);
	                            float cosLightEndpoint = dot(lightNormal, -L_dir);
	                            float lightDirPdf = light.twoSided
	                                                ? abs(cosLightEndpoint) * (0.5f / M_PI_F)
	                                                : max(0.0f, cosLightEndpoint) * (1.0f / M_PI_F);
	                            float lightEndpointCosForPdf = light.twoSided
	                                                           ? abs(cosLightEndpoint)
	                                                           : max(0.0f, cosLightEndpoint);
	                            sampledLightToCameraPdfArea = lightDirPdf / max(lightDist * lightDist, 1e-8f);
	                            sampledCameraToLightPdfAreaFactor = lightEndpointCosForPdf / max(lightDist * lightDist, 1e-8f);
	                            sampledLightOriginPdfArea = pChoice / max(light.coneAngles.x, 1e-8f);
	                        }
	                    }
	                }

	                float phaseVal = hg_p(-direction, L_dir, mediumScatterG);
	                if (p_light > 0.0f && pChoice > 0.0f && phaseVal > 0.0f && any(Li > 0.0f)) {
	                    raytracing::ray shadowRay;
	                    shadowRay.origin = mediumScatterP + L_dir * 1e-4f;
	                    shadowRay.direction = L_dir;
	                    shadowRay.min_distance = 0.0f;
	                    shadowRay.max_distance = lightDist - 2e-4f;
	                    if (sppm_shadow_unoccluded_alpha_glass(shadowRay, accel, instanceData, materials, indices, uvs,
	                                                           analyticShapes, numAnalyticShapes, textures)) {
	                        float4 connectionTr = bdpt_connection_medium_transmittance(
	                            mediumScatterP, L_dir, lightDist, currentMediumIndex, media, mediumSlotCount,
	                            wav.lambda, rgb2specData, majorantGridData, mediumTextures, &rng);
	                        float4 lightSpectral = emission_spectrum_active(sampledLightBlackbodyTemperature, sampledLightBlackbodyScale)
	                            ? sample_emission_spectrum_runtime(sampledLightBlackbodyTemperature, wav.lambda, rgb2specData) * sampledLightBlackbodyScale
	                            : sample_rgb_illuminant_spectrum_runtime(Li, wav.lambda, rgb2specData);
	                        float4 spectral = throughput * connectionTr * lightSpectral *
	                                          (phaseVal / max(pChoice * p_light, 1e-8f));
	                        float3 directRGB = sensor_rgb_to_output_rgb(
	                            spectral_packet_to_sensor_rgb(spectral, wav.lambda, wav.pdf, rgb2specData),
	                            rgb2specData);

	                        float cameraPrefix = 0.0f;
	                        if (previousCameraVisiblePointIndex != 0xffffffffu) {
	                            float3 toPrevDir = normalize(previousCameraVertexP - mediumScatterP);
	                            cameraPrefix = bdpt_sampled_light_camera_prefix(
	                                visiblePoints, previousCameraVisiblePointIndex,
	                                mediumScatterP, previousCameraVertexP, previousCameraVertexN,
	                                previousCameraVertexOnSurface,
	                                hg_p(L_dir, toPrevDir, mediumScatterG),
	                                bdptSplatScale);
	                        }
	                        float phaseToLightPdfArea = phaseVal * sampledCameraToLightPdfAreaFactor;
	                        float cameraVertexPdfRevForMIS = previousCameraVertexDelta ? -1.0f : sampledLightToCameraPdfArea;
	                        if (environmentMode != 0u && light.type == 2) {
                                bool terminal = depth + 1u == effectiveMaxDepth;
                                float forwardAreaPdf = terminal ? pendingCameraPdfDir /
                                    max(distance_squared(mediumScatterP, previousCameraVertexP), 1e-8f) : cameraPdfFwd;
                                cameraVertexPdfRevForMIS = bdpt_apply_camera_splat_scale(cameraVertexPdfRevForMIS, depth + 1u, bdptSplatScale);
                                directRGB *= bdpt_environment_direct_weight(cameraVertexPdfRevForMIS, forwardAreaPdf,
                                                                            cameraPrefix, phaseVal, sampledLightOriginPdfArea, terminal);
                            } else {
                                directRGB *= bdpt_mis_weight_from_ratios(cameraVertexPdfRevForMIS, cameraPdfFwd, cameraPrefix,
                                                                        phaseToLightPdfArea, sampledLightOriginPdfArea);
                            }
	                        directRGB = clamp_max_component(directRGB, rgb2specData);
	                        if (!any(isnan(directRGB)) && !any(isinf(directRGB))) {
	                            pixels[pixelIndex].color += float4(directRGB, 0.0f);
	                        }
	                    }
	                }
	            }
	            if (bdptCameraContinuation && depth + 1u < effectiveMaxDepth) {
	                float p_phase;
                float2 phaseSample = bdptCameraContinuation
                    ? float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, gpu_sppm_camera_phase_sample_dim_x(depth), camera.rngSeed),
                             bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, gpu_sppm_camera_phase_sample_dim_y(depth), camera.rngSeed))
                    : float2(rand_float(&rng), rand_float(&rng));
                float3 wi = hg_sample_p(-direction, mediumScatterG,
                                         phaseSample, &p_phase);
                if (p_phase <= 1e-8f) break;
                if (previousCameraVisiblePointIndex != 0xffffffffu) {
                    float3 toPrev = previousCameraVertexP - mediumScatterP;
                    float prevDist2 = max(dot(toPrev, toPrev), 1e-8f);
                    float3 toCurrent = -normalize(toPrev);
                    float previousAreaFactor = 1.0f / prevDist2;
                    if (previousCameraVertexOnSurface) {
                        previousAreaFactor *= abs(dot(previousCameraVertexN, toCurrent));
                    }
                    visiblePoints[previousCameraVisiblePointIndex].cameraPdfRev = p_phase * previousAreaFactor;
                }
                pendingCameraPdfDir = p_phase;
                previousCameraVertexP = mediumScatterP;
                previousCameraVertexN = float3(0.0f);
                previousCameraVertexOnSurface = false;
                previousCameraVertexDelta = false;
                previousCameraVisiblePointIndex = bdptCameraContinuation ? (tileIndex + depth * tilePixels) : pixelIndex;
                cameraAnyNonSpecularBounces = true;
                origin = mediumScatterP + wi * 1e-4f;
                direction = normalize(wi);
                continue;
            }
            break;
        }

        if (q.get_committed_intersection_type() == raytracing::intersection_type::none) {
            // Escaped — add environment light contribution to pixel directly
            if (environmentMode != 0u && lightCount > 0) {
                for (uint li = 0; li < lightCount; li++) {
                    GPU_Light light = lights[li];
                    if (environmentMode != 0u && light.type == 2) { // Infinite/environment light
                        float3 d = direction;
                        float3 localD = (light.worldToLight * float4(d, 0.0f)).xyz;
                        float2 envUV = equal_area_sphere_to_square(localD);
                        float3 envColor = sample_environment_map_nearest(envMap, lights, light, envUV) * light.color;
                        if (!portal_admits_direction(light, origin, d)) envColor = float3(0.0f);
                        // Convert spectral throughput × env RGB to output space
                        float4 spectralEnv = sample_rgb_illuminant_spectrum_runtime(envColor, wav.lambda, rgb2specData);
                        float4 L_spectral = throughput * spectralEnv;
                        float3 sensorRGB = spectral_packet_to_sensor_rgb(L_spectral, wav.lambda, wav.pdf, rgb2specData);
                        float3 outputRGB = sensor_rgb_to_output_rgb(sensorRGB, rgb2specData);
                        if (bdptCameraContinuation && depth > 0u && pendingCameraPdfDir > 0.0f) {
                            float pLight = bdpt_infinite_light_origin_pdf(direction, lights, lightCount,
                                                                          lightPMF, envMap,
                                                                          envMapMarginalCDF,
                                                                          envMapConditionalCDF,
                                                                          previousCameraVertexP);
                            if (pLight > 0.0f && !isnan(pLight) && !isinf(pLight)) {
                                // An infinite emitter launches parallel rays from a disk.
                                // Its reverse density at the last vertex is independent of distance.
                                float cameraPrefix = 0.0f;
                                if (previousCameraVisiblePointIndex != 0xffffffffu) {
                                    GPU_SPPMVisiblePoint previous = visiblePoints[previousCameraVisiblePointIndex];
                                    float projectedCos = previous.mediumIndex < 0 ? abs(dot(previous.geomNormal, direction)) : 1.0f;
                                    float radius = max(light.coneAngles.x, 1e-3f);
                                    float reverseAreaPdf = projectedCos / (M_PI_F * radius * radius);
                                    cameraPrefix = bdpt_camera_prefix_from_ri(reverseAreaPdf / bdpt_mis_remap0(previous.cameraPdfFwd),
                                                                              previous, bdptSplatScale);
                                }
                                float cameraRi = pLight / max(pendingCameraPdfDir, 1e-8f);
                                outputRGB *= 1.0f / (1.0f + max(0.0f,
                                                               cameraRi * (1.0f + max(0.0f, cameraPrefix))));
                            }
                        }
                        if (!bdptCameraContinuation) {
                            if (depth > 0u && pendingCameraPdfDir > 0.0f && !previousCameraVertexDelta) {
                                float pChoice = light_context_pmf_at(lightPMF, lightCount, lights, previousCameraVertexP,
                                                                      previousCameraVertexN, emissiveTriangleCount, li);
                                float pLight = pChoice * infinite_light_direction_pdf(lights, direction, light, envMap,
                                    envMapMarginalCDF, envMapConditionalCDF, previousCameraVertexP);
                                outputRGB *= power_heuristic(pendingCameraPdfDir, pLight);
                            }
                            outputRGB = clamp_max_component(outputRGB, rgb2specData);
                        }
                        if (!any(isnan(outputRGB)) && !any(isinf(outputRGB))) {
                            pixels[pixelIndex].color += float4(outputRGB, 0.0f);
                        }
                    }
                }
            }
            break;
        }

        // Get hit info
        uint instId = q.get_committed_user_instance_id();
        GPU_InstanceData inst = instanceData[instId];
        int matIdx = inst.materialIndex;

        float hitDist = q.get_committed_distance();
        float3 hitP = origin + direction * hitDist;
        float3 hitN;
        float3 hitGeomN;
        float2 hitUV = float2(0.0f);
        float3 normalP0 = hitP;
        float3 normalP1 = hitP + float3(1.0f, 0.0f, 0.0f);
        float3 normalP2 = hitP + float3(0.0f, 1.0f, 0.0f);
        float2 normalUV0 = float2(0.0f, 0.0f);
        float2 normalUV1 = float2(1.0f, 0.0f);
        float2 normalUV2 = float2(0.0f, 1.0f);
        bool hasNormalFrame = false;

        if (q.get_committed_intersection_type() == raytracing::intersection_type::triangle) {
            float2 bary = q.get_committed_triangle_barycentric_coord();
            uint primId = q.get_committed_primitive_id();
            if ((inst.vertexOffset & 0x80000000) == 0) {
                uint i0 = indices[inst.indexOffset + primId * 3];
                uint i1 = indices[inst.indexOffset + primId * 3 + 1];
                uint i2 = indices[inst.indexOffset + primId * 3 + 2];
                float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
                float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
                float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;
                normalP0 = p0;
                normalP1 = p1;
                normalP2 = p2;
                float3 cpWorld = cross(p1 - p0, p2 - p0);
                hitGeomN = dot(cpWorld, cpWorld) > 0.0f ? normalize(cpWorld) : float3(0.0f, 1.0f, 0.0f);
                if (instance_swaps_handedness(inst)) hitGeomN = -hitGeomN;
                float b_w = 1.0f - bary.x - bary.y;
                float3 n0 = normals[inst.vertexOffset + i0];
                float3 n1 = normals[inst.vertexOffset + i1];
                float3 n2 = normals[inst.vertexOffset + i2];
                float3 nObj = b_w * n0 + bary.x * n1 + bary.y * n2;
                if (length(nObj) > 1e-6f) {
                    nObj = normalize(nObj);
                } else {
                    float3 lp0 = float3(vertices[inst.vertexOffset + i0]);
                    float3 lp1 = float3(vertices[inst.vertexOffset + i1]);
                    float3 lp2 = float3(vertices[inst.vertexOffset + i2]);
                    float3 cp = cross(lp1 - lp0, lp2 - lp0);
                    nObj = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0.0f, 1.0f, 0.0f);
                }
                hitN = transform_instance_normal(inst, nObj);
                float2 uv0 = uvs[inst.vertexOffset + i0];
                float2 uv1 = uvs[inst.vertexOffset + i1];
                float2 uv2 = uvs[inst.vertexOffset + i2];
                apply_default_triangle_uv(uv0, uv1, uv2);
                normalUV0 = uv0;
                normalUV1 = uv1;
                normalUV2 = uv2;
                hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                hasNormalFrame = true;
            } else {
                hitN = bestAnalyticN;
                hitGeomN = bestAnalyticN;
                hitUV = bestAnalyticUV;
            }
        } else {
            hitN = bestAnalyticN;
            hitGeomN = bestAnalyticN;
            hitUV = bestAnalyticUV;
        }

        float3 unflippedGeomN = hitGeomN;

        // PBRT's null/interface material only marks a medium boundary; it does
        // not terminate the path or create a BSDF event.
        if (matIdx < 0) {
            bool entering = dot(direction, unflippedGeomN) < 0.0f;
            currentMediumIndex = resolve_transmitted_medium(entering, currentMediumIndex,
                                                            inst.insideMediumIndex,
                                                            inst.outsideMediumIndex);
            origin = hitP + direction * 1e-4f;
            continue;
        }

        GPU_Material mat;
        int resolvedMatIdx = resolve_mix_material_sppm(matIdx, pixelIndex, iterationIndex, hitUV, hitP, materials, textures, mat);
        bool bdptRegularizeThisVertex = bdptCameraContinuation &&
                                        regularize_path_bsdfs(camera.renderOptions) &&
                                        cameraAnyNonSpecularBounces;
        if (bdptRegularizeThisVertex) {
            bdpt_regularize_material_for_path(mat);
        }

        // Flip normal to face ray direction — but NOT for dielectrics,
        // where the sign determines entering vs exiting for refraction
        bool isGlassType = (mat.type == 2 || mat.type == 5);
        if (!isGlassType && dot(hitGeomN, -direction) < 0.0f) hitGeomN = -hitGeomN;
        if (!isGlassType && dot(hitN, -direction) < 0.0f) hitN = -hitN;
        float3 geomN = hitGeomN;
        if (hasNormalFrame) {
            hitN = material_shading_normal_sppm(mat, hitUV, normalP0, normalP1, normalP2,
                                                normalUV0, normalUV1, normalUV2, hitN, geomN, textures);
            if (!isGlassType && dot(hitN, -direction) < 0.0f) hitN = -hitN;
        }

        int directEmissiveIndex = -1;
        if (emissiveTriangleCount > 0 &&
            q.get_committed_intersection_type() == raytracing::intersection_type::triangle &&
            (inst.vertexOffset & 0x80000000) == 0) {
            uint primGlobal = (inst.indexOffset / 3u) + q.get_committed_primitive_id();
            directEmissiveIndex = emissivePrimitiveToLightIndex[primGlobal];
            if (directEmissiveIndex < 0 || uint(directEmissiveIndex) >= emissiveTriangleCount) {
                directEmissiveIndex = -1;
            }
        }

        bool hitIsEmitterSurface = (length(mat.emission) > 0.0f) ||
                                   directEmissiveIndex >= 0;

        // Add emissive contribution directly
        if (hitIsEmitterSurface) {
            float3 emissionRGB = mat.emission;
            float emissionMIS = 1.0f;
            bool emissionSideOK = true;
            GPU_EmissiveTriangle emitTriForSpectrum;
            emitTriForSpectrum.blackbodyTemperature = 0.0f;
            emitTriForSpectrum.blackbodyScale = 0.0f;
            if (emissiveTriangleCount > 0 &&
                q.get_committed_intersection_type() == raytracing::intersection_type::triangle &&
                (inst.vertexOffset & 0x80000000) == 0) {
                uint primGlobal = (inst.indexOffset / 3u) + q.get_committed_primitive_id();
                int emissiveIndex = emissivePrimitiveToLightIndex[primGlobal];
                if (emissiveIndex >= 0 && uint(emissiveIndex) < emissiveTriangleCount) {
                    GPU_EmissiveTriangle emitTri = emissiveTriangles[emissiveIndex];
                    emitTriForSpectrum = emitTri;
                    emissionRGB = emitTri.emission;
                    float3 emitNg = emissive_triangle_normal(emitTri) * (emitTri.twoSidedFlag < -0.5f ? -1.0f : 1.0f);
                    emissionSideOK = (emitTri.twoSidedFlag > 0.5f) || (dot(emitNg, -direction) >= 0.0f);
                    if (bdptCameraContinuation && depth > 0u && pendingCameraPdfDir > 0.0f) {
                        float pLight = 0.0f;
                        float cameraPrefix = 0.0f;
                        for (uint lightIdx = 0u; lightIdx < lightCount; ++lightIdx) {
                            GPU_Light areaLight = lights[lightIdx];
                            if (areaLight.type != 6 || areaLight.texIndex < 0) continue;
                            uint rangeStart = uint(max(0.0f, floor(areaLight.position.x + 0.5f)));
                            uint rangeEnd = uint(max(0.0f, floor(areaLight.position.y + 0.5f)));
                            if (uint(emissiveIndex) < rangeStart || uint(emissiveIndex) >= rangeEnd ||
                                rangeStart >= rangeEnd || rangeEnd > emissiveTriangleCount) {
                                continue;
                            }

                            float cosLight = emissive_triangle_cos_theta(emitTri, direction);
	                            float totalArea = max(areaLight.coneAngles.x, 1e-8f);
	                            if (cosLight > 0.0f && emitTri.area > 1e-8f && totalArea > 1e-8f) {
	                                // pbrt's s=0 MIS uses Vertex::PDFLightOrigin(), i.e. the
	                                // light's emission position PDF.  Keep this as area density;
	                                // cameraVertices[t-1].pdfFwd is already a density at the light
	                                // vertex after ConvertDensity().
	                                float pArea = 1.0f / totalArea;
	                                float pChoice = light_pmf_at(lightPMF, lightCount, lightIdx);
	                                pLight = pChoice * pArea;
		                                cameraPrefix = bdpt_s0_light_hit_camera_prefix(visiblePoints,
		                                                                               previousCameraVisiblePointIndex,
		                                                                               hitP, emitNg, -direction,
	                                                                               emitTri.twoSidedFlag > 0.5f,
	                                                                               bdptSplatScale);
                            }
                            break;
                        }
                        if (pLight > 0.0f) {
                            float cameraRi = pLight / max(pendingCameraPdfDir, 1e-8f);
                            emissionMIS = 1.0f / (1.0f + max(0.0f, cameraRi * (1.0f + cameraPrefix)));
                        }
                    }
                } else {
                    emissionSideOK = dot(unflippedGeomN, -direction) >= 0.0f;
                }
            } else if ((inst.vertexOffset & 0x80000000) != 0) {
                bool matchedAnalyticEmitter = false;
                for (uint lightIdx = 0u; lightIdx < lightCount; ++lightIdx) {
                    GPU_Light areaLight = lights[lightIdx];
                    if (areaLight.type != 6 || areaLight.texIndex >= 0) continue;
                    float area = max(areaLight.coneAngles.x, 1e-8f);
                    int shapeType = (int)round(areaLight.coneAngles.y);
                    float radius = (shapeType == 1) ? sqrt(area * (1.0f / (4.0f * M_PI_F)))
                                                    : sqrt(area * M_1_PI_F);
                    float centerDist = length(hitP - areaLight.position);
                    float3 sphereNormal = float3(0.0f);
                    if (shapeType == 1) {
                        float hitError = analytic_sphere_light_hit_error(areaLight, radius, hitP, sphereNormal);
                        if (hitError > max(1e-3f / max(radius, 1e-8f), 0.05f)) {
                            continue;
                        }
                    }

                    matchedAnalyticEmitter = true;
                    emissionRGB = areaLight.color;
                    emitTriForSpectrum.blackbodyTemperature = areaLight.portalV0.x;
                    emitTriForSpectrum.blackbodyScale = areaLight.portalV0.y;
                    float3 emitNg = (shapeType == 1 && centerDist > 1e-8f)
                        ? sphereNormal * analytic_sphere_light_hit_normal_sign(areaLight)
                        : normalize(areaLight.direction) * analytic_disk_light_hit_normal_sign(areaLight);
                    if (!all(isfinite(emitNg)) || length_squared(emitNg) < 1e-8f) {
                        emitNg = unflippedGeomN;
                    }
                    bool twoSidedLight = areaLight.twoSided;
                    float cosLight = twoSidedLight ? abs(dot(emitNg, -direction)) : max(0.0f, dot(emitNg, -direction));
                    emissionSideOK = twoSidedLight || cosLight > 0.0f;
	                    if (bdptCameraContinuation && depth > 0u && pendingCameraPdfDir > 0.0f &&
	                        cosLight > 0.0f) {
	                        float pArea = 1.0f / area;
	                        float pChoice = light_pmf_at(lightPMF, lightCount, lightIdx);
	                        float pLight = pChoice * pArea;
	                        if (pLight > 0.0f) {
		                            float cameraPrefix = bdpt_s0_light_hit_camera_prefix(visiblePoints,
		                                                                                 previousCameraVisiblePointIndex,
	                                                                                 hitP, emitNg, -direction,
	                                                                                 twoSidedLight,
	                                                                                 bdptSplatScale);
                            float cameraRi = pLight / max(pendingCameraPdfDir, 1e-8f);
                            emissionMIS = 1.0f / (1.0f + max(0.0f, cameraRi * (1.0f + cameraPrefix)));
                        }
                    }
                    break;
                }
                if (!matchedAnalyticEmitter) {
                    emissionSideOK = dot(unflippedGeomN, -direction) >= 0.0f;
                }
            }
            if (emissionSideOK) {
                float4 spectralEmit = sample_emissive_triangle_Le_spectral(emitTriForSpectrum, emissionRGB, wav.lambda, rgb2specData);
                float4 L_emit = throughput * spectralEmit * emissionMIS;
                float3 sensorEmit = spectral_packet_to_sensor_rgb(L_emit, wav.lambda, wav.pdf, rgb2specData);
                float3 outputEmit = sensor_rgb_to_output_rgb(sensorEmit, rgb2specData);
                outputEmit = clamp_max_component(outputEmit, rgb2specData);
                pixels[pixelIndex].color += float4(outputEmit, 0.0f);
            }
        }

        // Check if diffuse-like — store visible point
        if (should_store_visible_point_sppm(mat, depth, effectiveMaxDepth)) {
            // Build local frame
            float3 wo_world = -direction;
            float3 tangent, bitangent;
            if (abs(hitN.x) > 0.9f) {
                tangent = normalize(cross(float3(0, 1, 0), hitN));
            } else {
                tangent = normalize(cross(float3(1, 0, 0), hitN));
            }
            bitangent = cross(hitN, tangent);
            float3 wo_local = float3(dot(wo_world, tangent), dot(wo_world, bitangent), dot(wo_world, hitN));

            uint vpIndex = bdptCameraContinuation ? (tileIndex + depth * tilePixels) : pixelIndex;
            bool canStoreCameraVertex = !bdptCameraContinuation || depth + 1u < effectiveMaxDepth;
            if (canStoreCameraVertex && (bdptCameraContinuation || visiblePoints[vpIndex].valid == 0)) {
                visiblePoints[vpIndex].position = hitP;
                visiblePoints[vpIndex].normal = hitN;
                visiblePoints[vpIndex].geomNormal = geomN;
                visiblePoints[vpIndex].wo = wo_local;
                visiblePoints[vpIndex].materialIndex = resolvedMatIdx;
                visiblePoints[vpIndex].geomPad = (previousCameraVertexDelta ? 1.0f : 0.0f) +
                                                 (bdptRegularizeThisVertex ? 4.0f : 0.0f);
                // pbrt BDPT keeps light-surface camera vertices in the path for
                // MIS, but ConnectBDPT returns zero when a non-s=0 strategy tries
                // to use a camera endpoint that is itself a light.  Keep the
                // vertex data for reverse-density propagation, but make it
                // invisible to the connection kernel's endpoint loop.
                bool bdptEmitterEndpoint = bdptCameraContinuation && hitIsEmitterSurface;
                visiblePoints[vpIndex].valid = bdptEmitterEndpoint ? 0 : 1;
                visiblePoints[vpIndex].uv = hitUV;

                // Store the spectral camera path throughput on the shared SPPM wavelengths.
                visiblePoints[vpIndex].throughput = throughput;
                visiblePoints[vpIndex].lambda = wav;
                float distPrev2 = distance_squared(hitP, previousCameraVertexP);
                float cosAtVertex = abs(dot(geomN, -direction));
                cameraPdfFwd = (pendingCameraPdfDir > 0.0f) ? (pendingCameraPdfDir * cosAtVertex / max(distPrev2, 1e-8f)) : 0.0f;
                cameraPdfRev = 0.0f;
                visiblePoints[vpIndex].cameraPdfFwd = cameraPdfFwd;
                visiblePoints[vpIndex].cameraPdfRev = cameraPdfRev;
                visiblePoints[vpIndex].cameraMisPrefix =
                    bdptCameraContinuation ? bdpt_camera_mis_prefix(visiblePoints, previousCameraVisiblePointIndex, bdptSplatScale) : 0.0f;
                visiblePoints[vpIndex].cameraDepth = depth + 1u;
            }

            // Direct lighting at visible point via next-event estimation.
            // Convert the simplified SPPM BSDF to spectral before combining with
            // the spectral camera throughput and illuminant sample.
            bool bdptEmitterEndpoint = bdptCameraContinuation && hitIsEmitterSurface;
            if (!bdptEmitterEndpoint && lightCount > 0) {
                uint lightSampleDim = gpu_sppm_camera_surface_light_sample_base_dim(depth);
                float uLight = bdptCameraContinuation
                    ? bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim, camera.rngSeed)
                    : rand_float(&rng);
                uint li = 0u;
                float pChoice = 1.0f;
                if (bdptCameraContinuation) {
                    li = sample_light_index_from_pmf(lightPMF, lightCount, uLight);
                    pChoice = light_pmf_at(lightPMF, lightCount, li);
                } else {
                    float3 lightCtxPForChoice = spawn_surface_ray_origin(hitP, geomN, hitN, -direction);
                    sample_light_index_contextual(lightPMF, lightCount, lights, lightCtxPForChoice, hitN,
                                                  emissiveTriangleCount, uLight, li, pChoice);
                }
                GPU_Light light = lights[li];
                float3 lightCtxP = spawn_surface_ray_origin(hitP, geomN, hitN, -direction);

                float3 L_dir = float3(0.0f);
                float3 Li = float3(0.0f);
                float lightDist = 1e30f;
                float p_light = 0.0f;
                float sampledLightBlackbodyTemperature = 0.0f;
                float sampledLightBlackbodyScale = 0.0f;
                float3 lightPoint = float3(0.0f);
                float3 lightNormal = float3(0.0f, 1.0f, 0.0f);
                bool hasLightEndpoint = false;
                float sampledLightToCameraPdfArea = 0.0f;
                float sampledCameraToLightPdfAreaFactor = 0.0f;
                float sampledLightOriginPdfArea = 0.0f;

	                if (light.type == 0) { // point
	                    float3 toLight = light.position - lightCtxP;
	                    lightDist = length(toLight);
	                    L_dir = toLight / lightDist;
	                    Li = light.color / (lightDist * lightDist);
	                    p_light = 1.0f;
	                    float cameraEndpointCos = abs(dot(geomN, L_dir));
	                    sampledLightToCameraPdfArea = (0.25f * M_1_PI_F) * cameraEndpointCos /
	                                                  max(lightDist * lightDist, 1e-8f);
	                    sampledCameraToLightPdfAreaFactor = 1.0f / max(lightDist * lightDist, 1e-8f);
	                } else if (light.type == 1) { // distant
	                    L_dir = normalize(light.direction);
	                    Li = light.color;
	                    lightDist = infinite_light_shadow_distance(light);
		                    p_light = 1.0f;
		                    float worldRadius = max(light.coneAngles.x, 1e-3f);
		                    float cameraEndpointCos = abs(dot(geomN, L_dir));
		                    sampledLightToCameraPdfArea = cameraEndpointCos / max(M_PI_F * worldRadius * worldRadius, 1e-8f);
		                    sampledCameraToLightPdfAreaFactor = 1.0f;
		                    sampledLightOriginPdfArea = pChoice / max(M_PI_F * worldRadius * worldRadius, 1e-8f);
		                } else if (environmentMode != 0u && light.type == 2) { // infinite/env
                    if (bdptCameraContinuation) {
                        sample_infinite_light_with_samples(lights,
                            float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 2u, camera.rngSeed),
                                   bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 3u, camera.rngSeed)),
                            float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 4u, camera.rngSeed),
                                   bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 5u, camera.rngSeed)),
                            hitN, light, envMap, envMapMarginalCDF, envMapConditionalCDF,
                            lightCtxP, L_dir, Li, lightDist, p_light);
                    } else {
                        sample_infinite_light(lights, &rng, hitN, light, envMap, envMapMarginalCDF, envMapConditionalCDF, lightCtxP, L_dir, Li, lightDist, p_light);
                    }
                } else if (light.type == 3) { // spot
                    float3 toLight = light.position - lightCtxP;
                    lightDist = length(toLight);
                    L_dir = toLight / lightDist;
                    float3 wLocal = normalize((light.worldToLight * float4(-L_dir, 0.0f)).xyz);
                    float cosA = wLocal.z;
                    float falloff = 0.0f;
                    if (cosA >= light.coneAngles.y) {
                        falloff = 1.0f;
                    } else if (cosA > light.coneAngles.x && light.coneAngles.x != light.coneAngles.y) {
                        float delta = (cosA - light.coneAngles.x) / (light.coneAngles.y - light.coneAngles.x);
                        falloff = delta * delta * delta * delta;
	                    }
	                    Li = light.color * falloff / (lightDist * lightDist);
	                    p_light = 1.0f;
	                    float spotPdfDir = pbrt_spot_light_sample_le_pdf_dir(cosA,
	                                                                         light.coneAngles.x,
	                                                                         light.coneAngles.y);
	                    float cameraEndpointCos = abs(dot(geomN, L_dir));
	                    sampledLightToCameraPdfArea = spotPdfDir * cameraEndpointCos /
	                                                  max(lightDist * lightDist, 1e-8f);
	                    sampledCameraToLightPdfAreaFactor = 1.0f / max(lightDist * lightDist, 1e-8f);
	                } else if (light.type == 6) { // diffuse area
                    if (light.texIndex < 0) {
                        float2 areaSample = bdptCameraContinuation
                            ? float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 2u, camera.rngSeed),
                                     bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 3u, camera.rngSeed))
                            : float2(rand_float(&rng), rand_float(&rng));
                        sample_area_light_with_uv(&rng, lightCtxP, light, areaSample, true,
                                                  L_dir, Li, lightDist, p_light,
                                                  lightPoint, lightNormal);
                        hasLightEndpoint = true;
                        sampledLightBlackbodyTemperature = light.portalV0.x;
                        sampledLightBlackbodyScale = light.portalV0.y;
                        float cosLightEndpoint = dot(lightNormal, -L_dir);
                        float lightDirPdf = light.twoSided
                                            ? abs(cosLightEndpoint) * (0.5f / M_PI_F)
                                            : max(0.0f, cosLightEndpoint) * (1.0f / M_PI_F);
                        float lightEndpointCosForPdf = light.twoSided
                                                       ? abs(cosLightEndpoint)
                                                       : max(0.0f, cosLightEndpoint);
                        float cameraEndpointCos = abs(dot(geomN, L_dir));
	                        sampledLightToCameraPdfArea = lightDirPdf * cameraEndpointCos /
	                                                      max(lightDist * lightDist, 1e-8f);
	                        sampledCameraToLightPdfAreaFactor = lightEndpointCosForPdf /
	                                                            max(lightDist * lightDist, 1e-8f);
	                        sampledLightOriginPdfArea = pChoice / max(light.coneAngles.x, 1e-8f);
	                    } else if (emissiveTriangleCount > 0) {
                        float uPick = bdptCameraContinuation
                            ? bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 1u, camera.rngSeed)
                            : rand_float(&rng);
                        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
	                        if (round(light.coneAngles.y) == 1.0f && rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
	                            GPU_Light sphereLight = light;
	                            sphereLight.position = light.direction;
	                            float2 sphereSample = bdptCameraContinuation
	                                ? float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 2u, camera.rngSeed),
	                                         bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 3u, camera.rngSeed))
	                                : float2(rand_float(&rng), rand_float(&rng));
	                            sample_area_light_with_uv(&rng, lightCtxP, sphereLight, sphereSample, true,
	                                                      L_dir, Li, lightDist, p_light,
	                                                      lightPoint, lightNormal);
                            hasLightEndpoint = true;
                            GPU_EmissiveTriangle firstTri = emissiveTriangles[rangeStart];
                            sampledLightBlackbodyTemperature = firstTri.blackbodyTemperature;
                            sampledLightBlackbodyScale = firstTri.blackbodyScale;
                            float cosLightEndpoint = dot(lightNormal, -L_dir);
                            float lightDirPdf = light.twoSided
                                                ? abs(cosLightEndpoint) * (0.5f / M_PI_F)
                                                : max(0.0f, cosLightEndpoint) * (1.0f / M_PI_F);
                            float lightEndpointCosForPdf = light.twoSided
                                                           ? abs(cosLightEndpoint)
                                                           : max(0.0f, cosLightEndpoint);
                            float cameraEndpointCos = abs(dot(geomN, L_dir));
	                            sampledLightToCameraPdfArea = lightDirPdf * cameraEndpointCos /
	                                                          max(lightDist * lightDist, 1e-8f);
	                            sampledCameraToLightPdfAreaFactor = lightEndpointCosForPdf /
	                                                                max(lightDist * lightDist, 1e-8f);
	                            sampledLightOriginPdfArea = pChoice / max(light.coneAngles.x, 1e-8f);
	                        } else if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                            sample_emissive_triangle_for_light_area_with_metadata(&rng, lightCtxP, hitN, emissiveTriangles,
                                                                                  emissiveTriangleCount,
                                                                                  rangeStart, rangeEnd, uPick,
                                                                                  bdptCameraContinuation
                                                                                      ? float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 2u, camera.rngSeed),
                                                                                               bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 3u, camera.rngSeed))
                                                                                  : float2(rand_float(&rng), rand_float(&rng)),
                                                                                  L_dir, Li, lightDist, p_light, lightPoint, lightNormal,
                                                                                  sampledLightBlackbodyTemperature, sampledLightBlackbodyScale);
                            hasLightEndpoint = true;
                            float cosLightEndpoint = emissiveTriangleCount > 0 ? dot(lightNormal, -L_dir) : 0.0f;
                            float lightDirPdf = light.twoSided
                                                ? abs(cosLightEndpoint) * (0.5f / M_PI_F)
                                                : max(0.0f, cosLightEndpoint) * (1.0f / M_PI_F);
                            float lightEndpointCosForPdf = light.twoSided
                                                           ? abs(cosLightEndpoint)
                                                           : max(0.0f, cosLightEndpoint);
                            float cameraEndpointCos = abs(dot(geomN, L_dir));
	                            sampledLightToCameraPdfArea = lightDirPdf * cameraEndpointCos /
	                                                          max(lightDist * lightDist, 1e-8f);
	                            sampledCameraToLightPdfAreaFactor = lightEndpointCosForPdf /
	                                                                max(lightDist * lightDist, 1e-8f);
	                            sampledLightOriginPdfArea = pChoice / max(light.coneAngles.x, 1e-8f);
		                        } else {
	                            p_light = 0.0f;
	                        }
	                    } else {
	                        float2 areaSample = bdptCameraContinuation
	                            ? float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 2u, camera.rngSeed),
	                                     bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, pixelIndex, lightSampleDim + 3u, camera.rngSeed))
	                            : float2(rand_float(&rng), rand_float(&rng));
	                        sample_area_light_with_uv(&rng, lightCtxP, light, areaSample, true,
	                                                  L_dir, Li, lightDist, p_light,
	                                                  lightPoint, lightNormal);
                            hasLightEndpoint = true;
	                        float cosLightEndpoint = dot(lightNormal, -L_dir);
	                        float lightDirPdf = light.twoSided
	                                            ? abs(cosLightEndpoint) * (0.5f / M_PI_F)
                                            : max(0.0f, cosLightEndpoint) * (1.0f / M_PI_F);
                        float lightEndpointCosForPdf = light.twoSided
                                                       ? abs(cosLightEndpoint)
                                                       : max(0.0f, cosLightEndpoint);
                        float cameraEndpointCos = abs(dot(geomN, L_dir));
	                        sampledLightToCameraPdfArea = lightDirPdf * cameraEndpointCos /
	                                                      max(lightDist * lightDist, 1e-8f);
	                        sampledCameraToLightPdfAreaFactor = lightEndpointCosForPdf /
	                                                            max(lightDist * lightDist, 1e-8f);
	                        sampledLightOriginPdfArea = pChoice / max(light.coneAngles.x, 1e-8f);
	                    }
                }

                if (p_light > 0.0f && pChoice > 0.0f && any(Li > 0.0f)) {
                    float cosTheta = dot(hitN, L_dir);
                    if (cosTheta > 0.0f || (mat.type == 11 && abs(cosTheta) > 1e-7f)) {
                        raytracing::ray shadowRay;
                        float3 shadowOrigin;
                        float3 shadowDirection;
                        float shadowMaxDistance;
                        setup_shadow_segment(hitP, geomN, hitN, L_dir, lightDist,
                                             hasLightEndpoint, lightPoint, lightNormal,
                                             shadowOrigin, shadowDirection, shadowMaxDistance);
                        shadowRay.origin = shadowOrigin;
                        shadowRay.direction = shadowDirection;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = shadowMaxDistance;

                        if (sppm_shadow_unoccluded_alpha_glass(shadowRay, accel, instanceData, materials, indices, uvs,
                                                               analyticShapes, numAnalyticShapes, textures)) {
                            // Evaluate BSDF × cos(theta)
                            float3 wi_local = float3(dot(L_dir, tangent), dot(L_dir, bitangent), dot(L_dir, hitN));
                            float4 fSpectral = evaluate_bsdf_for_sppm(
                                mat, wo_local, wi_local, hitUV, wav.lambda, rgb2specData, measuredBRDFData, &rng, textures);
                            float cosTheta_i = abs(wi_local.z);

                            float p_l = pChoice * p_light;
	                            // Use spectral pipeline: treats Li as illuminant spectrum (compensates
                            // for /10567 normalization) and f*cos as unbounded reflectance spectrum.
                            // throughput is the spectral camera path throughput.
                            float4 fCosWeightedSpectral = fSpectral * cosTheta_i;
	                            float4 lightSpectral = emission_spectrum_active(sampledLightBlackbodyTemperature, sampledLightBlackbodyScale)
	                                ? sample_emission_spectrum_runtime(sampledLightBlackbodyTemperature, wav.lambda, rgb2specData) * sampledLightBlackbodyScale
	                                : sample_rgb_illuminant_spectrum_runtime(Li, wav.lambda, rgb2specData);
                                int connectionMediumIndex = bdpt_surface_ray_medium_index(
                                    L_dir, unflippedGeomN, currentMediumIndex,
                                    inst.insideMediumIndex, inst.outsideMediumIndex);
                                float transmittanceDist = (connectionMediumIndex >= 0)
                                    ? bdpt_first_null_boundary_distance(accel, instanceData, analyticShapes,
                                                                       numAnalyticShapes, hitP, L_dir, lightDist)
                                    : lightDist;
                                float4 connectionTr = bdpt_connection_medium_transmittance(
                                    hitP, L_dir, transmittanceDist, connectionMediumIndex, media, mediumSlotCount,
                                    wav.lambda, rgb2specData, majorantGridData, mediumTextures, &rng);
	                            float3 directRGB = sensor_rgb_to_output_rgb(
	                                spectral_packet_to_sensor_rgb(throughput * connectionTr * lightSpectral * fCosWeightedSpectral,
	                                                              wav.lambda, wav.pdf, rgb2specData),
	                                rgb2specData);
                            directRGB /= max(p_l, 1e-8f);
	                            // SPPM ends the camera path at this gather point. Only BDPT
                                // has another direct-light strategy to weight against here.
                                if (bdptCameraContinuation && (light.type == 0 || light.type == 1 || light.type == 2 || light.type == 3 || light.type == 6)) {
	                                float p_bsdf = sppm_bsdf_pdf(mat, wo_local, wi_local, hitUV, measuredBRDFData, textures);
		                                if (light.type == 0 || light.type == 1 || light.type == 3) {
		                                    float cameraPrefix = 0.0f;
		                                    if (previousCameraVisiblePointIndex != 0xffffffffu) {
		                                        float previousPdfDir = sppm_bsdf_pdf(mat, wi_local, wo_local, hitUV,
		                                                                            measuredBRDFData, textures);
		                                        cameraPrefix = bdpt_sampled_light_camera_prefix(
		                                            visiblePoints, previousCameraVisiblePointIndex,
		                                            hitP, previousCameraVertexP, previousCameraVertexN,
		                                            previousCameraVertexOnSurface,
		                                            previousPdfDir,
		                                            bdptSplatScale);
		                                    }
	                                    float bsdfToLightPdfArea = p_bsdf * sampledCameraToLightPdfAreaFactor;
	                                    float cameraVertexPdfRevForMIS = previousCameraVertexDelta ? -1.0f : sampledLightToCameraPdfArea;
	                                    directRGB *= bdpt_mis_weight_from_ratios(cameraVertexPdfRevForMIS,
	                                                                            cameraPdfFwd,
	                                                                            cameraPrefix,
	                                                                            bsdfToLightPdfArea,
	                                                                            sampledLightOriginPdfArea);
		                                } else if (environmentMode != 0u && light.type == 2) {
		                                    float cameraPrefix = 0.0f;
	                                    if (previousCameraVisiblePointIndex != 0xffffffffu) {
	                                        float previousPdfDir = sppm_bsdf_pdf(mat, wi_local, wo_local, hitUV,
	                                                                            measuredBRDFData, textures);
	                                        cameraPrefix = bdpt_sampled_light_camera_prefix(
	                                            visiblePoints, previousCameraVisiblePointIndex,
	                                            hitP, previousCameraVertexP, previousCameraVertexN,
	                                            previousCameraVertexOnSurface,
	                                            previousPdfDir,
	                                            bdptSplatScale);
	                                    }
                                    float worldRadius = max(light.coneAngles.x, 1e-3f);
                                    float cameraEndpointCos = abs(dot(geomN, L_dir));
                                    float sampledInfiniteToCameraPdfArea = cameraEndpointCos /
                                                                           max(M_PI_F * worldRadius * worldRadius, 1e-8f);
	                                    float cameraVertexPdfRevForMIS = previousCameraVertexDelta ? -1.0f : sampledInfiniteToCameraPdfArea;
                                    float lightOriginPdf = bdpt_infinite_light_origin_pdf(L_dir, lights, lightCount,
                                                                                          lightPMF, envMap,
                                                                                          envMapMarginalCDF,
                                                                                          envMapConditionalCDF,
                                                                                          hitP);
                                    bool terminal = depth + 1u == effectiveMaxDepth;
                                    float forwardAreaPdf = terminal ? pendingCameraPdfDir * abs(dot(geomN, direction)) /
                                        max(distance_squared(hitP, previousCameraVertexP), 1e-8f) : cameraPdfFwd;
                                    cameraVertexPdfRevForMIS = bdpt_apply_camera_splat_scale(cameraVertexPdfRevForMIS, depth + 1u, bdptSplatScale);
                                    directRGB *= bdpt_environment_direct_weight(cameraVertexPdfRevForMIS, forwardAreaPdf,
                                                                                cameraPrefix, p_bsdf, lightOriginPdf, terminal);
                                } else if (light.type == 6) {
	                                    float cameraPrefix = 0.0f;
	                                    if (previousCameraVisiblePointIndex != 0xffffffffu) {
	                                        float previousPdfDir = sppm_bsdf_pdf(mat, wi_local, wo_local, hitUV,
	                                                                            measuredBRDFData, textures);
	                                        cameraPrefix = bdpt_sampled_light_camera_prefix(
	                                            visiblePoints, previousCameraVisiblePointIndex,
	                                            hitP, previousCameraVertexP, previousCameraVertexN,
	                                            previousCameraVertexOnSurface,
	                                            previousPdfDir,
	                                            bdptSplatScale);
	                                    }
                                    float bsdfToLightPdfArea = p_bsdf * sampledCameraToLightPdfAreaFactor;
	                                    float cameraVertexPdfRevForMIS = previousCameraVertexDelta ? -1.0f : sampledLightToCameraPdfArea;
	                                    directRGB *= bdpt_mis_weight_from_ratios(cameraVertexPdfRevForMIS,
	                                                                            cameraPdfFwd,
	                                                                            cameraPrefix,
	                                                                            bsdfToLightPdfArea,
                                                                            sampledLightOriginPdfArea);
                                } else {
                                    directRGB *= balance_heuristic(p_l, p_bsdf);
                                }
                            }
                            directRGB = clamp_max_component(directRGB, rgb2specData);
                            if (!any(isnan(directRGB)) && !any(isinf(directRGB))) {
                                pixels[pixelIndex].color += float4(directRGB, 0.0f);
                            }
                        }
                    }
                }
            }
            if (bdptCameraContinuation && depth + 1u < effectiveMaxDepth) {
                float4 f_over_pdf;
                float pdf;
                bool isSpec;
                float3 wi_local = sample_bsdf_for_photon(
                    mat, wo_local, hitUV, wav.lambda, rgb2specData, measuredBRDFData,
                    f_over_pdf, pdf, isSpec, false, &rng, textures);
                if (pdf < 1e-8f) break;

                throughput *= f_over_pdf;
                if (any(isnan(throughput)) || any(isinf(throughput))) break;

	                float3 wi_world = normalize(wi_local.x * tangent + wi_local.y * bitangent + wi_local.z * hitN);
	                if (isSpec) {
	                    visiblePoints[vpIndex].geomPad += 2.0f;
	                }
	                if (previousCameraVisiblePointIndex != 0xffffffffu) {
                    float reversePdfDir = isSpec ? 0.0f : sppm_bsdf_pdf(mat, wi_local, wo_local, hitUV, measuredBRDFData, textures);
                    if (reversePdfDir > 0.0f) {
                        float3 toPrev = previousCameraVertexP - hitP;
                        float prevDist2 = max(dot(toPrev, toPrev), 1e-8f);
                        float3 toCurrent = -normalize(toPrev);
                        float previousAreaFactor = 1.0f / prevDist2;
                        if (previousCameraVertexOnSurface) {
                            previousAreaFactor *= abs(dot(previousCameraVertexN, toCurrent));
                        }
                        visiblePoints[previousCameraVisiblePointIndex].cameraPdfRev = reversePdfDir * previousAreaFactor;
                    }
                }
                pendingCameraPdfDir = isSpec ? 0.0f : pdf;
                previousCameraVertexP = hitP;
                previousCameraVertexN = geomN;
                previousCameraVertexOnSurface = true;
                previousCameraVertexDelta = isSpec;
                previousCameraVisiblePointIndex = vpIndex;
                if (!isSpec) {
                    cameraAnyNonSpecularBounces = true;
                }

                if (mat.type == 2 || mat.type == 5) {
                    bool transmitted = (wi_local.z * wo_local.z < 0.0f);
                    if (transmitted) {
                        bool entering = (wo_local.z > 0.0f);
                        currentMediumIndex = resolve_transmitted_medium(entering, currentMediumIndex,
                                                                        inst.insideMediumIndex, inst.outsideMediumIndex);
                    }
                }

                origin = spawn_surface_ray_origin(hitP, geomN, hitN, wi_world);
                direction = wi_world;
                continue;
            }
            break;
        }

        // PBRT BDPT still follows delta/specular camera vertices even though
        // they are not connectible vertices. This is essential for paths like
        // camera -> dielectric sphere -> area light in volumetric-caustic.
        if (bdptCameraContinuation && is_specular_material_sppm(mat) &&
            depth + 1u < effectiveMaxDepth) {
            float3 wo_world = -direction;
            float3 tangent, bitangent;
            if (abs(hitN.x) > 0.9f) {
                tangent = normalize(cross(float3(0, 1, 0), hitN));
            } else {
                tangent = normalize(cross(float3(1, 0, 0), hitN));
            }
            bitangent = cross(hitN, tangent);
            float3 wo_local = float3(dot(wo_world, tangent), dot(wo_world, bitangent), dot(wo_world, hitN));

            float4 f_over_pdf;
            float pdf;
            bool isSpec;
            float3 wi_local = sample_bsdf_for_photon(
                mat, wo_local, hitUV, wav.lambda, rgb2specData, measuredBRDFData,
                f_over_pdf, pdf, isSpec, false, &rng, textures);
            if (pdf < 1e-8f) break;

            throughput *= f_over_pdf;
            if (any(isnan(throughput)) || any(isinf(throughput))) break;

            float3 wi_world = normalize(wi_local.x * tangent + wi_local.y * bitangent + wi_local.z * hitN);
            if (mat.type == 2 || mat.type == 5) {
                bool transmitted = (wi_local.z * wo_local.z < 0.0f);
                if (transmitted) {
                    bool entering = (wo_local.z > 0.0f);
                    currentMediumIndex = resolve_transmitted_medium(entering, currentMediumIndex,
                                                                    inst.insideMediumIndex, inst.outsideMediumIndex);
                }
            }

            pendingCameraPdfDir = 0.0f;
            previousCameraVertexP = hitP;
            previousCameraVertexN = geomN;
            previousCameraVertexOnSurface = true;
            previousCameraVertexDelta = true;

            origin = spawn_surface_ray_origin(hitP, geomN, hitN, wi_world);
            direction = wi_world;
            continue;
        }

        // PBRT SPPM continues camera paths through non-diffuse glossy vertices until
        // they either hit a diffuse surface or reach maxDepth, where the endpoint is
        // stored as the visible point. Keep that behavior for regular SPPM; otherwise
        // scenes whose primary hit is rough glossy lose the path entirely.
        if (!bdptCameraContinuation && is_connectible_material_sppm(mat) &&
            !should_store_visible_point_sppm(mat, depth, effectiveMaxDepth) &&
            depth + 1u < effectiveMaxDepth) {
            float3 wo_world = -direction;
            float3 tangent, bitangent;
            if (abs(hitN.x) > 0.9f) {
                tangent = normalize(cross(float3(0, 1, 0), hitN));
            } else {
                tangent = normalize(cross(float3(1, 0, 0), hitN));
            }
            bitangent = cross(hitN, tangent);
            float3 wo_local = float3(dot(wo_world, tangent), dot(wo_world, bitangent), dot(wo_world, hitN));

            // PBRT SPPM evaluates direct lighting before deciding whether the current
            // non-specular vertex becomes a visible point. Keep glossy continuation
            // vertices from contributing black samples to the running Ld average.
            if (lightCount > 0) {
                float uLight = rand_float(&rng);
                uint li = 0u;
                float pChoice = 1.0f;
                float3 lightCtxP = spawn_surface_ray_origin(hitP, geomN, hitN, -direction);
                sample_light_index_contextual(lightPMF, lightCount, lights, lightCtxP, hitN,
                                              emissiveTriangleCount, uLight, li, pChoice);
                GPU_Light light = lights[li];

                float3 L_dir = float3(0.0f);
                float3 Li = float3(0.0f);
                float lightDist = 1e30f;
                float p_light = 0.0f;
                float sampledLightBlackbodyTemperature = 0.0f;
                float sampledLightBlackbodyScale = 0.0f;
                float3 lightPoint = float3(0.0f);
                float3 lightNormal = float3(0.0f, 1.0f, 0.0f);
                bool hasLightEndpoint = false;

                if (light.type == 0) {
                    float3 toLight = light.position - lightCtxP;
                    lightDist = length(toLight);
                    L_dir = toLight / max(lightDist, 1e-8f);
                    Li = light.color / max(lightDist * lightDist, 1e-8f);
                    p_light = 1.0f;
                } else if (light.type == 1) {
                    L_dir = normalize(light.direction);
                    Li = light.color;
                    lightDist = infinite_light_shadow_distance(light);
                    p_light = 1.0f;
                } else if (environmentMode != 0u && light.type == 2) {
                    sample_infinite_light(lights, &rng, hitN, light, envMap, envMapMarginalCDF, envMapConditionalCDF,
                                          lightCtxP, L_dir, Li, lightDist, p_light);
                } else if (light.type == 3) {
                    float3 toLight = light.position - lightCtxP;
                    lightDist = length(toLight);
                    L_dir = toLight / max(lightDist, 1e-8f);
                    float3 wLocal = normalize((light.worldToLight * float4(-L_dir, 0.0f)).xyz);
                    float cosA = wLocal.z;
                    float falloff = 0.0f;
                    if (cosA >= light.coneAngles.y) {
                        falloff = 1.0f;
                    } else if (cosA > light.coneAngles.x && light.coneAngles.x != light.coneAngles.y) {
                        float delta = (cosA - light.coneAngles.x) / (light.coneAngles.y - light.coneAngles.x);
                        falloff = delta * delta * delta * delta;
                    }
                    Li = light.color * falloff / max(lightDist * lightDist, 1e-8f);
                    p_light = 1.0f;
                } else if (light.type == 6) {
                    if (light.texIndex < 0) {
                        sample_area_light_with_uv(&rng, lightCtxP, light,
                                                  float2(rand_float(&rng), rand_float(&rng)), true,
                                                  L_dir, Li, lightDist, p_light,
                                                  lightPoint, lightNormal);
                        hasLightEndpoint = true;
                        sampledLightBlackbodyTemperature = light.portalV0.x;
                        sampledLightBlackbodyScale = light.portalV0.y;
                    } else if (emissiveTriangleCount > 0) {
                        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                        if (round(light.coneAngles.y) == 1.0f && rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                            GPU_Light sphereLight = light;
                            sphereLight.position = light.direction;
                            sample_area_light_with_uv(&rng, lightCtxP, sphereLight,
                                                      float2(rand_float(&rng), rand_float(&rng)), true,
                                                      L_dir, Li, lightDist, p_light,
                                                      lightPoint, lightNormal);
                            hasLightEndpoint = true;
                            GPU_EmissiveTriangle firstTri = emissiveTriangles[rangeStart];
                            sampledLightBlackbodyTemperature = firstTri.blackbodyTemperature;
                            sampledLightBlackbodyScale = firstTri.blackbodyScale;
                        } else if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                            sample_emissive_triangle_for_light_area_with_metadata(&rng, lightCtxP, hitN, emissiveTriangles,
                                                                                  emissiveTriangleCount,
                                                                                  rangeStart, rangeEnd, rand_float(&rng),
                                                                                  float2(rand_float(&rng), rand_float(&rng)),
                                                                                  L_dir, Li, lightDist, p_light, lightPoint, lightNormal,
                                                                                  sampledLightBlackbodyTemperature, sampledLightBlackbodyScale);
                            hasLightEndpoint = true;
                        }
                    } else {
                        sample_area_light(&rng, lightCtxP, light, L_dir, Li, lightDist, p_light,
                                          lightPoint, lightNormal);
                        hasLightEndpoint = true;
                    }
                }

                if (p_light > 0.0f && pChoice > 0.0f && any(Li > 0.0f)) {
                    float cosTheta = dot(hitN, L_dir);
                    if (cosTheta > 0.0f || (mat.type == 11 && abs(cosTheta) > 1e-7f)) {
                        raytracing::ray shadowRay;
                        float3 shadowOrigin;
                        float3 shadowDirection;
                        float shadowMaxDistance;
                        setup_shadow_segment(hitP, geomN, hitN, L_dir, lightDist,
                                             hasLightEndpoint, lightPoint, lightNormal,
                                             shadowOrigin, shadowDirection, shadowMaxDistance);
                        shadowRay.origin = shadowOrigin;
                        shadowRay.direction = shadowDirection;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = shadowMaxDistance;

                        if (sppm_shadow_unoccluded_alpha_glass(shadowRay, accel, instanceData, materials, indices, uvs,
                                                               analyticShapes, numAnalyticShapes, textures)) {
                            float3 wi_local_light = float3(dot(L_dir, tangent), dot(L_dir, bitangent), dot(L_dir, hitN));
                            float4 fSpectral = evaluate_bsdf_for_sppm(
                                mat, wo_local, wi_local_light, hitUV, wav.lambda, rgb2specData, measuredBRDFData, &rng, textures);
                            float4 fCosWeightedSpectral = fSpectral * abs(wi_local_light.z);
	                            float4 lightSpectral = emission_spectrum_active(sampledLightBlackbodyTemperature, sampledLightBlackbodyScale)
	                                ? sample_emission_spectrum_runtime(sampledLightBlackbodyTemperature, wav.lambda, rgb2specData) * sampledLightBlackbodyScale
	                                : sample_rgb_illuminant_spectrum_runtime(Li, wav.lambda, rgb2specData);
                                int connectionMediumIndex = bdpt_surface_ray_medium_index(
                                    L_dir, unflippedGeomN, currentMediumIndex,
                                    inst.insideMediumIndex, inst.outsideMediumIndex);
                                float transmittanceDist = (connectionMediumIndex >= 0)
                                    ? bdpt_first_null_boundary_distance(accel, instanceData, analyticShapes,
                                                                       numAnalyticShapes, hitP, L_dir, lightDist)
                                    : lightDist;
                                float4 connectionTr = bdpt_connection_medium_transmittance(
                                    hitP, L_dir, transmittanceDist, connectionMediumIndex, media, mediumSlotCount,
                                    wav.lambda, rgb2specData, majorantGridData, mediumTextures, &rng);
	                            float3 directRGB = sensor_rgb_to_output_rgb(
	                                spectral_packet_to_sensor_rgb(throughput * connectionTr * lightSpectral * fCosWeightedSpectral,
	                                                              wav.lambda, wav.pdf, rgb2specData),
	                                rgb2specData);
                            float p_l = pChoice * p_light;
                            directRGB /= max(p_l, 1e-8f);
                            if (light.type == 2 || light.type == 6) {
                                float p_bsdf = sppm_bsdf_pdf(mat, wo_local, wi_local_light, hitUV, measuredBRDFData, textures);
                                directRGB *= bdptCameraContinuation
                                    ? balance_heuristic(p_l, p_bsdf)
                                    : power_heuristic(p_l, p_bsdf);
                            }
                            directRGB = clamp_max_component(directRGB, rgb2specData);
                            if (!any(isnan(directRGB)) && !any(isinf(directRGB))) {
                                pixels[pixelIndex].color += float4(directRGB, 0.0f);
                            }
                        }
                    }
                }
            }

            float4 f_over_pdf;
            float pdf;
            bool isSpec;
            float3 wi_local = sample_bsdf_for_photon(
                mat, wo_local, hitUV, wav.lambda, rgb2specData, measuredBRDFData,
                f_over_pdf, pdf, isSpec, false, &rng, textures);
            if (pdf < 1e-8f) break;

            throughput *= f_over_pdf;
            if (any(isnan(throughput)) || any(isinf(throughput))) break;

            float3 wi_world = normalize(wi_local.x * tangent + wi_local.y * bitangent + wi_local.z * hitN);
            pendingCameraPdfDir = isSpec ? 0.0f : pdf;
            previousCameraVertexP = hitP;
            previousCameraVertexN = geomN;
            previousCameraVertexOnSurface = true;
            previousCameraVertexDelta = isSpec;
            origin = spawn_surface_ray_origin(hitP, geomN, hitN, wi_world);
            direction = wi_world;
            continue;
        }

        // Specular — bounce through
        if (is_specular_material_sppm(mat)) {
            float3 wo_world = -direction;
            float3 tangent, bitangent;
            if (abs(hitN.x) > 0.9f) {
                tangent = normalize(cross(float3(0, 1, 0), hitN));
            } else {
                tangent = normalize(cross(float3(1, 0, 0), hitN));
            }
            bitangent = cross(hitN, tangent);
            float3 wo_local = float3(dot(wo_world, tangent), dot(wo_world, bitangent), dot(wo_world, hitN));

            float4 f_over_pdf;
            float pdf;
            bool isSpec;
            float3 wi_local = sample_bsdf_for_photon(
                mat, wo_local, hitUV, wav.lambda, rgb2specData, measuredBRDFData, f_over_pdf, pdf, isSpec, false, &rng, textures);
            if (pdf < 1e-8f) break;

            // Transform wi back to world
            float3 wi_world = wi_local.x * tangent + wi_local.y * bitangent + wi_local.z * hitN;
            // SPPM did not sample direct lighting on this branch.
            pendingCameraPdfDir = bdptCameraContinuation && !isSpec ? pdf : 0.0f;
            previousCameraVertexP = hitP;
            previousCameraVertexN = geomN;
            previousCameraVertexOnSurface = true;
            previousCameraVertexDelta = isSpec;

            // Update medium index at glass/interface boundaries
            if (mat.type == 2 || mat.type == 5) { // glass or thinDielectric
                bool transmitted = (wi_local.z * wo_local.z < 0.0f); // opposite hemispheres
	                if (transmitted) {
	                    bool entering = (wo_local.z > 0.0f);
	                    currentMediumIndex = resolve_transmitted_medium(entering, currentMediumIndex,
	                                                                    inst.insideMediumIndex, inst.outsideMediumIndex);
	                }
	            }

            // Update spectral path throughput on the shared SPPM wavelength packet.
            throughput *= f_over_pdf;

            origin = spawn_surface_ray_origin(hitP, geomN, hitN, wi_world);
            direction = normalize(wi_world);
        } else {
            break; // Unknown material type
        }
    }
}

[[max_total_threads_per_threadgroup(128)]]
kernel void bdpt_connect_visible_points(
    device GPU_SPPMVisiblePoint *visiblePoints   [[buffer(0)]],
    device GPU_FilmPixel *pixels                 [[buffer(1)]],
    constant uint &nPixels                       [[buffer(2)]],
    device GPU_Material *materials               [[buffer(3)]],
    raytracing::instance_acceleration_structure accel [[buffer(4)]],
    device GPU_InstanceData *instanceData        [[buffer(5)]],
    device packed_float3 *vertices               [[buffer(6)]],
    device uint *indices_buf                     [[buffer(7)]],
    device packed_float3 *normals                [[buffer(8)]],
    device float2 *uvs                           [[buffer(9)]],
    device GPU_Light *lights                     [[buffer(10)]],
    constant uint &lightCount                    [[buffer(11)]],
    device const float *lightPMF                 [[buffer(12)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(13)]],
    constant uint &emissiveTriangleCount         [[buffer(14)]],
    device float *emissiveTriangleCDF            [[buffer(15)]],
    constant uint &iterationIndex                [[buffer(16)]],
    constant uint &maxDepth                      [[buffer(17)]],
    device GPU_AnalyticShape *analyticShapes     [[buffer(18)]],
    constant uint &numAnalyticShapes             [[buffer(19)]],
    device const float *rgb2specData             [[buffer(20)]],
    device const float *measuredBRDFData         [[buffer(21)]],
    device GPU_Medium *media                     [[buffer(22)]],
    constant uint &mediumSlotCount               [[buffer(23)]],
    device const float *majorantGridData         [[buffer(24)]],
    constant GPU_SceneLaunch &sceneLaunch       [[buffer(25)]],
    device float *envMapMarginalCDF              [[buffer(26)]],
    device float *envMapConditionalCDF           [[buffer(27)]],
    constant GPU_Camera &camera                  [[buffer(28)]],
    constant uint4 &activeResolution             [[buffer(29)]],
    device const float *spectralMediumData       [[buffer(30)]],
    array<texture2d<float>, 119> textures        [[texture(0)]],
    array<texture3d<float>, 8> mediumTextures    [[texture(119)]],
    texture2d<float> envMap                      [[texture(127)]],
    uint tileIndex [[thread_position_in_grid]]
) {
    uint tilePixels = activeResolution.x * activeResolution.w;
    if (tileIndex >= tilePixels || lightCount == 0) return;
    uint tid = tileIndex + activeResolution.x * activeResolution.z;
    uint pixelIndex = tid;
    uint cameraVertexSlots = (maxDepth > 1u) ? (maxDepth - 1u) : 1u;
    GPU_SPPMVisiblePoint baseVP = visiblePoints[tileIndex];
    bool baseVPValid = baseVP.valid != 0;
    float3 sceneCenter = sceneLaunch.bounds.xyz;
    float sceneRadius = max(sceneLaunch.bounds.w, 1e-3f);
    float minConnectionDist2 = pow(max(1e-3f, sceneRadius * 1e-5f), 2.0f);
    uint rngSeed = sceneLaunch.rngSeed;

    RNG rng;
    init_rng(&rng,
             uint64_t(tid + nPixels * 17) ^ uint64_t(rngSeed),
             uint64_t(iterationIndex) * 1777777ULL + uint64_t(tid) + uint64_t(rngSeed) * 1442695040888963407ULL);

    float lightSelectU = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 0u, rngSeed);
    uint selectedLight = sample_light_index_from_pmf(lightPMF, lightCount, lightSelectU);
    float lightPdf = light_pmf_at(lightPMF, lightCount, selectedLight);
    lightPdf = max(lightPdf, 1e-8f);
    GPU_Light light = lights[selectedLight];

    float3 origin;
    float3 dir;
    float3 power;
    float emitPdf = 1.0f;
    float initialDirPdf = 0.0f;
    float initialAreaPdfAtFirstHit = 0.0f;
    float emissionAbsCos = 1.0f;
    float lightBlackbodyTemperature = 0.0f;
    float lightBlackbodyScale = 0.0f;
    int currentLightMediumIndex = -1;
    float initialLightVertexPdfFwd = 1.0f;
    float3 initialLightVertexN = float3(0.0f, 1.0f, 0.0f);
    bool initialLightVertexOnSurface = false;
    bool initialLightVertexDelta = false;
    float u1 = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 1u, rngSeed);
    float u2 = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 2u, rngSeed);
    float u3 = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 3u, rngSeed);
    float u4 = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 4u, rngSeed);

    if (light.type == 0) {
        initialLightVertexDelta = true;
        origin = light.position;
        float cosTheta = 1.0f - 2.0f * u1;
        float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
        float phi = 2.0f * M_PI_F * u2;
        dir = normalize(float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta));
        power = light.color;
        emitPdf = 1.0f / (4.0f * M_PI_F);
        initialDirPdf = emitPdf;
        initialLightVertexPdfFwd = lightPdf;
    } else if (light.type == 1) {
        initialLightVertexDelta = true;
        dir = normalize(-light.direction);
        float3 tangent = abs(dir.x) > 0.9f ? normalize(cross(float3(0, 1, 0), dir)) : normalize(cross(float3(1, 0, 0), dir));
        float3 bitangent = cross(dir, tangent);
        float2 diskSample = sample_concentric_disk(float2(u1, u2));
        float launchRadius = sceneRadius;
        origin = sceneCenter - dir * launchRadius * 2.0f + (diskSample.x * tangent + diskSample.y * bitangent) * launchRadius;
        power = light.color;
        emitPdf = 1.0f / (M_PI_F * launchRadius * launchRadius);
        initialAreaPdfAtFirstHit = emitPdf;
        initialLightVertexPdfFwd = 1.0f;
    } else if (environmentMode != 0u && light.type == 2) {
        float launchRadius = max(light.coneAngles.x, 1e-3f);
        if (!sample_infinite_light_emit(lights, &rng, light, envMap, envMapMarginalCDF, envMapConditionalCDF,
                                        sceneCenter, launchRadius,
                                        float2(u1, u2), float2(u3, u4),
                                        origin, dir, power, emitPdf)) {
            return;
        }
        initialAreaPdfAtFirstHit = 1.0f / max(M_PI_F * launchRadius * launchRadius, 1e-8f);
        float infiniteOriginPdf = bdpt_infinite_light_origin_pdf(-dir, lights, lightCount,
                                                                 lightPMF, envMap,
                                                                 envMapMarginalCDF,
                                                                 envMapConditionalCDF,
                                                                 sceneCenter);
        initialLightVertexPdfFwd = max(infiniteOriginPdf, 1e-8f);
    } else if (light.type == 3) {
        initialLightVertexDelta = true;
        origin = light.position;
        float cosTotalWidth = light.coneAngles.x;
        float cosFalloffStart = light.coneAngles.y;
        float centerWeight = max(0.0f, 1.0f - cosFalloffStart);
        float falloffWeight = max(0.0f, 0.5f * (cosFalloffStart - cosTotalWidth));
        float sectionSum = centerWeight + falloffWeight;
        float sectionU = bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 5u, rngSeed);
        bool sampleCenter = sectionSum <= 1e-8f || sectionU < (centerWeight / sectionSum);
        float sectionPdf = sampleCenter || sectionSum <= 1e-8f
            ? (sectionSum > 1e-8f ? centerWeight / sectionSum : 1.0f)
            : (falloffWeight / sectionSum);
        float cosTheta;
        float spotFalloff;
        if (sampleCenter) {
            cosTheta = 1.0f - u1 * max(0.0f, 1.0f - cosFalloffStart);
            initialDirPdf = sectionPdf / max(2.0f * M_PI_F * (1.0f - cosFalloffStart), 1e-8f);
            spotFalloff = 1.0f;
        } else {
            cosTheta = pbrt_sample_smooth_step(u1, cosTotalWidth, cosFalloffStart);
            initialDirPdf = pbrt_smooth_step_pdf(cosTheta, cosTotalWidth, cosFalloffStart) *
                            sectionPdf * (0.5f * M_1_PI_F);
            spotFalloff = pbrt_smooth_step(cosTheta, cosTotalWidth, cosFalloffStart);
        }
        float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
        float phi = 2.0f * M_PI_F * u2;
        float3 localDir = float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
        dir = normalize(light_to_world_dir(light, localDir));
        power = light.color * spotFalloff;
        emitPdf = max(initialDirPdf, 1e-8f);
        initialLightVertexPdfFwd = lightPdf;
    } else if (light.type == 6 && light.texIndex < 0) {
        lightBlackbodyTemperature = light.portalV0.x;
        lightBlackbodyScale = light.portalV0.y;
        float area = max(light.coneAngles.x, 1e-8f);
        int shapeType = (int)round(light.coneAngles.y);
        float3 areaNormal = normalize(light.direction);
        if (!all(isfinite(areaNormal)) || length_squared(areaNormal) < 1e-8f) {
            areaNormal = float3(0.0f, 1.0f, 0.0f);
        }

        if (shapeType == 1) {
            float radius = sqrt(area * (1.0f / (4.0f * M_PI_F)));
            float z = 1.0f - 2.0f * u1;
            float rr = sqrt(max(0.0f, 1.0f - z * z));
            float surfacePhi = 2.0f * M_PI_F * u2;
            areaNormal = normalize(float3(rr * cos(surfacePhi), rr * sin(surfacePhi), z));
            origin = light.position + radius * areaNormal;
        } else {
            float radius = sqrt(area * M_1_PI_F);
            float3 tangent = abs(areaNormal.x) > 0.9f ? normalize(cross(float3(0, 1, 0), areaNormal)) : normalize(cross(float3(1, 0, 0), areaNormal));
            float3 bitangent = cross(areaNormal, tangent);
            float2 disk = sample_concentric_disk(float2(u1, u2)) * radius;
            origin = light.position + disk.x * tangent + disk.y * bitangent;
        }

        float sidePdfScale = 1.0f;
        if (light.twoSided) {
            sidePdfScale = 0.5f;
            if (bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 6u, rngSeed) >= 0.5f) {
                areaNormal = -areaNormal;
            }
        }

        float r = sqrt(u3);
        float phi = 2.0f * M_PI_F * u4;
        float3 localDir = float3(r * cos(phi), r * sin(phi), sqrt(max(0.0f, 1.0f - u3)));
        float3 tangent = abs(areaNormal.x) > 0.9f ? normalize(cross(float3(0, 1, 0), areaNormal)) : normalize(cross(float3(1, 0, 0), areaNormal));
        float3 bitangent = cross(areaNormal, tangent);
        dir = normalize(localDir.x * tangent + localDir.y * bitangent + localDir.z * areaNormal);
        power = light.color;
        emissionAbsCos = max(0.0f, dot(areaNormal, dir));
        if (emissionAbsCos <= 1e-8f) return;
        origin = spawn_surface_ray_origin(origin, areaNormal, areaNormal, dir);
        initialDirPdf = sidePdfScale * emissionAbsCos / M_PI_F;
        float initialAreaPdf = 1.0f / area;
        emitPdf = initialAreaPdf * initialDirPdf;
        initialLightVertexPdfFwd = lightPdf * initialAreaPdf;
        initialLightVertexN = areaNormal;
        initialLightVertexOnSurface = true;
    } else if (light.type == 6 && emissiveTriangleCount > 0) {
        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
        bool isSphereAreaLight = false;
        if (isSphereAreaLight) {
            GPU_EmissiveTriangle firstTri = emissiveTriangles[rangeStart];
            lightBlackbodyTemperature = firstTri.blackbodyTemperature;
            lightBlackbodyScale = firstTri.blackbodyScale;
            currentLightMediumIndex = firstTri.outsideMediumIndex;

            float area = max(light.coneAngles.x, 1e-8f);
            float radius = sqrt(area * (1.0f / (4.0f * M_PI_F)));
            float z = 1.0f - 2.0f * u1;
            float rr = sqrt(max(0.0f, 1.0f - z * z));
            float surfacePhi = 2.0f * M_PI_F * u2;
            float3 nLight = normalize(float3(rr * cos(surfacePhi), rr * sin(surfacePhi), z));
            float sidePdfScale = 1.0f;
            if (light.twoSided) {
                sidePdfScale = 0.5f;
                if (bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 6u, rngSeed) < 0.5f) {
                    nLight = -nLight;
                }
            }
            origin = light.direction + radius * nLight;

            float r = sqrt(u3);
            float phi = 2.0f * M_PI_F * u4;
            float3 localDir = float3(r * cos(phi), r * sin(phi), sqrt(max(0.0f, 1.0f - u3)));
            float3 tangent = abs(nLight.x) > 0.9f ? normalize(cross(float3(0, 1, 0), nLight)) : normalize(cross(float3(1, 0, 0), nLight));
            float3 bitangent = cross(nLight, tangent);
            dir = normalize(localDir.x * tangent + localDir.y * bitangent + localDir.z * nLight);
            power = firstTri.emission;
            emissionAbsCos = max(0.0f, dot(nLight, dir));
            if (emissionAbsCos <= 1e-8f) return;
            origin = spawn_surface_ray_origin(origin, nLight, nLight, dir);
            initialDirPdf = sidePdfScale * emissionAbsCos / M_PI_F;
            float initialAreaPdf = 1.0f / area;
            emitPdf = initialAreaPdf * initialDirPdf;
            initialLightVertexPdfFwd = lightPdf * initialAreaPdf;
            initialLightVertexN = nLight;
            initialLightVertexOnSurface = true;
        } else {
        uint triIdx = 0u;
        float triPdf = 1.0f;
        float totalLightArea = 0.0f;
        if (!sample_emissive_triangle_index_for_light_area(emissiveTriangles, emissiveTriangleCount,
                                                           rangeStart, rangeEnd,
                                                           bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 5u, rngSeed),
                                                           triIdx, triPdf, totalLightArea)) {
            return;
        }
        GPU_EmissiveTriangle tri = emissiveTriangles[triIdx];
        lightBlackbodyTemperature = tri.blackbodyTemperature;
        lightBlackbodyScale = tri.blackbodyScale;
        currentLightMediumIndex = tri.outsideMediumIndex;
        float su1 = sqrt(u1);
        float b0 = 1.0f - su1;
        float b1 = u2 * su1;
        origin = b0 * tri.p0 + b1 * tri.p1 + (1.0f - b0 - b1) * tri.p2;
        float3 triN = emissive_triangle_normal(tri);
        float sidePdfScale = 1.0f;
        if (tri.twoSidedFlag > 0.5f) {
            sidePdfScale = 0.5f;
            if (bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, 6u, rngSeed) < 0.5f) {
                triN = -triN;
            }
        }
        float r = sqrt(u3);
        float phi = 2.0f * M_PI_F * u4;
        float3 localDir = float3(r * cos(phi), r * sin(phi), sqrt(max(0.0f, 1.0f - u3)));
        float3 tangent = abs(triN.x) > 0.9f ? normalize(cross(float3(0, 1, 0), triN)) : normalize(cross(float3(1, 0, 0), triN));
        float3 bitangent = cross(triN, tangent);
        dir = normalize(localDir.x * tangent + localDir.y * bitangent + localDir.z * triN);
        power = tri.emission;
        emissionAbsCos = max(0.0f, dot(triN, dir));
        if (emissionAbsCos <= 1e-8f) return;
        origin = spawn_surface_ray_origin(origin, triN, triN, dir);
        initialDirPdf = sidePdfScale * emissionAbsCos / M_PI_F;
        float initialAreaPdf = 1.0f / max(totalLightArea, 1e-8f);
        emitPdf = initialAreaPdf * initialDirPdf;
        initialLightVertexPdfFwd = lightPdf * initialAreaPdf;
        initialLightVertexN = triN;
        initialLightVertexOnSurface = true;
        }
    } else {
        float cosTheta = 1.0f - 2.0f * u1;
        float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
        float phi = 2.0f * M_PI_F * u2;
        dir = normalize(float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta));
        origin = sceneCenter - dir * sceneRadius;
        power = light.color;
        emitPdf = 1.0f / (4.0f * M_PI_F);
        initialDirPdf = emitPdf;
    }

    GPU_SampledWavelengths wav = baseVPValid
        ? baseVP.lambda
        : sample_sppm_iteration_wavelengths(iterationIndex, camera.rngSeed, camera.renderOptions);
    float4 pLambda = wav.lambda;
    float4 spectralL = emission_spectrum_active(lightBlackbodyTemperature, lightBlackbodyScale)
        ? sample_emission_spectrum_runtime(lightBlackbodyTemperature, pLambda, rgb2specData) * lightBlackbodyScale
        : sample_rgb_illuminant_spectrum_runtime(power, pLambda, rgb2specData);
    float4 beta = spectralL * emissionAbsCos / max(lightPdf * emitPdf, 1e-8f);
    float3 previousLightVertexP = origin;
    float3 previousLightVertexN = initialLightVertexOnSurface ? initialLightVertexN : -dir;
    float3 previousLightVertexNg = previousLightVertexN;
    bool previousLightVertexOnSurface = initialLightVertexOnSurface;
    bool previousLightVertexDelta = initialLightVertexDelta;
    float pendingLightPdfDir = initialDirPdf;
    float pendingLightPdfAreaAtFirstHit = initialAreaPdfAtFirstHit;
    float lightPdfFwdAreaAtHit = 0.0f;
    float previousLightVertexPdfFwd = initialLightVertexPdfFwd;
    float fixedLightPrefixBeforePrevious = 0.0f;
    bool lightAnyNonSpecularBounces = false;
    for (uint depth = 0; depth < maxDepth; depth++) {
        // The infinite endpoint is measured in solid angle, even though its
        // sampled ray has a finite launch point for intersection testing.
        bool previousIsEnvironment = environmentMode != 0u && light.type == 2 && pendingLightPdfAreaAtFirstHit > 0.0f;
        raytracing::ray ray;
        ray.origin = origin;
        ray.direction = dir;
        ray.min_distance = 1e-4f;
        ray.max_distance = 1e30f;

        float2 bestAnalyticUV = float2(0.0f);
        float3 bestAnalyticN = float3(0.0f);
        float3 bestCurveTangent = float3(0.0f);
        raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
        q.reset(ray, accel, 0xFF);
        while (q.next()) {
            if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
                uint instId = q.get_candidate_instance_id();
                GPU_InstanceData inst = instanceData[instId];
                int matIdx = inst.materialIndex;
                if (matIdx >= 0) {
                    GPU_Material mat = materials[matIdx];
                    if (mat.alphaTexIndex >= 0 && mat.alphaTexIndex < 119 && (inst.vertexOffset & 0x80000000) == 0) {
                        uint primId = q.get_candidate_primitive_id();
                        float2 bary = q.get_candidate_triangle_barycentric_coord();
                        uint i0 = indices_buf[inst.indexOffset + primId * 3];
                        uint i1 = indices_buf[inst.indexOffset + primId * 3 + 1];
                        uint i2 = indices_buf[inst.indexOffset + primId * 3 + 2];
                        float2 uv0 = uvs[inst.vertexOffset + i0];
                        float2 uv1 = uvs[inst.vertexOffset + i1];
                        float2 uv2 = uvs[inst.vertexOffset + i2];
                        apply_default_triangle_uv(uv0, uv1, uv2);
                        float b_w = 1.0f - bary.x - bary.y;
                        float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                        float alphaVal = material_alpha_value(mat, textures, 119, hitUV, ray.origin + ray.direction * q.get_candidate_triangle_distance());
                        if (alpha_test_rejects(alphaVal, ray.origin, ray.direction)) continue;
                    }
                }
                q.commit_triangle_intersection();
            } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
                float tHit;
                float2 uv;
                float3 localN;
                if (analytic_intersection_eval(ray, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, ray.min_distance, q.get_committed_distance(), tHit, uv, localN)) {
                    bestAnalyticUV = uv;
                    bestAnalyticN = localN;
                    q.commit_bounding_box_intersection(tHit);
                }
            }
        }

        float surfaceDist = (q.get_committed_intersection_type() != raytracing::intersection_type::none)
                            ? q.get_committed_distance() : 1e30f;
        if (currentLightMediumIndex >= 0 && uint(currentLightMediumIndex) < mediumSlotCount) {
            GPU_Medium medium = media[currentLightMediumIndex];
            float3 sigma_a = max(medium.sigma_a, float3(0.0f));
            float3 sigma_s = max(medium.sigma_s, float3(0.0f));
            float3 sigma_t = sigma_a + sigma_s;
            float4 sigma_a_spectral = sample_medium_sigma_a_coefficient_spectral(medium, pLambda,
                                                                                 rgb2specData, spectralMediumData);
            float4 sigma_s_spectral = sample_medium_sigma_s_coefficient_spectral(medium, pLambda,
                                                                                 rgb2specData, spectralMediumData);
            float4 sigma_t_spectral = sigma_a_spectral + sigma_s_spectral;
            bool scatteredInMedium = false;
            float tMedium = surfaceDist;
            float4 mediumBeta = beta;

            if (medium.type == 1 || medium.type == 2) {
                float4 Tr_ratio_spectral;
                float4 scatterSigmaS;
                float4 scatterSigmaT;
                if (sppm_sample_grid_medium_event(
                        origin, dir, surfaceDist, medium, sigma_t_spectral, pLambda, rgb2specData,
                        spectralMediumData, &rng,
                        tMedium, Tr_ratio_spectral, scatterSigmaS, scatterSigmaT, majorantGridData,
                        mediumTextures)) {
                    mediumBeta *= Tr_ratio_spectral * (scatterSigmaS / max(scatterSigmaT, float4(1e-8f)));
                    scatteredInMedium = true;
                } else {
                    beta *= Tr_ratio_spectral;
                }
            } else {
                float sigmaMaj0 = max(0.0f, sigma_t_spectral[0]);
                if (sigmaMaj0 > 1e-8f) {
                    tMedium = -log(max(1e-8f, 1.0f - rand_float(&rng))) / sigmaMaj0;
                    if (tMedium < surfaceDist) {
                        float4 Tr_spectral = exp(-sigma_t_spectral * tMedium);
                        float pAbsorb = clamp(sigma_a[0] / max(sigma_t[0], 1e-8f), 0.0f, 1.0f);
                        float pScatter = clamp(sigma_s[0] / max(sigma_t[0], 1e-8f), 0.0f, max(0.0f, 1.0f - pAbsorb));
                        if (rand_float(&rng) < pAbsorb || pScatter <= 0.0f) {
                            beta = float4(0.0f);
                            break;
                        }
                        float scatterPdf = max(1e-8f, Tr_spectral[0] * sigma_s_spectral[0]);
                        mediumBeta *= Tr_spectral * sigma_s_spectral / scatterPdf;
                        scatteredInMedium = true;
                    } else {
                        float4 Tr_spectral = exp(-sigma_t_spectral * surfaceDist);
                        beta *= Tr_spectral / max(Tr_spectral[0], 1e-8f);
                    }
                } else {
                    // The first wavelength is not attenuated here; the others still are.
                    beta *= exp(-sigma_t_spectral * surfaceDist);
                }
            }

            if (scatteredInMedium) {
                float3 mediumP = origin + dir * tMedium;
                float lightScatterPrevDist2 = max(distance_squared(mediumP, previousLightVertexP), 1e-8f);
                float lightPdfFwdAreaAtMedium = (pendingLightPdfAreaAtFirstHit > 0.0f)
                    ? pendingLightPdfAreaAtFirstHit
                    : ((pendingLightPdfDir > 0.0f) ? (pendingLightPdfDir / lightScatterPrevDist2) : 0.0f);
                uint lightEdges = depth + 1u;
                for (uint cameraSlot = 0u; cameraSlot < cameraVertexSlots; ++cameraSlot) {
                    GPU_SPPMVisiblePoint vp = visiblePoints[tileIndex + cameraSlot * tilePixels];
                    if (vp.valid == 0) continue;
                    uint cameraEdges = max(vp.cameraDepth, 1u);
                    if (lightEdges + cameraEdges > maxDepth) continue;

                    float3 toCamera = vp.position - mediumP;
                    float dist2 = dot(toCamera, toCamera);
                    if (dist2 > minConnectionDist2) {
                        float dist = sqrt(dist2);
                        float3 wiLightWorld = toCamera / dist;
                        raytracing::ray shadowRay;
                        shadowRay.origin = mediumP + wiLightWorld * 1e-4f;
                        shadowRay.direction = wiLightWorld;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = dist - 2e-4f;
                        if (sppm_shadow_unoccluded_alpha_glass(shadowRay, accel, instanceData, materials, indices_buf, uvs,
                                                               analyticShapes, numAnalyticShapes, textures)) {
                            float lightPhase = hg_p(-dir, wiLightWorld, medium.g);
                            bool cameraMedium = (vp.mediumIndex >= 0 && uint(vp.mediumIndex) < mediumSlotCount);
                            int connectionMediumIndex = cameraMedium ? vp.mediumIndex : currentLightMediumIndex;
                            float transmittanceDist = connectionMediumIndex >= 0
                                ? bdpt_first_null_boundary_distance(accel, instanceData, analyticShapes,
                                                                    numAnalyticShapes, mediumP,
                                                                    wiLightWorld, dist)
                                : dist;
                            float4 connectionTr = bdpt_connection_medium_transmittance(
                                mediumP, wiLightWorld, transmittanceDist, connectionMediumIndex, media, mediumSlotCount,
                                pLambda, rgb2specData, majorantGridData, mediumTextures, &rng);
                            float4 cameraEval = float4(0.0f);
                            float cameraPdfDir = 0.0f;
                            float geometry = 1.0f / dist2;
                            if (cameraMedium) {
                                GPU_Medium vpMedium = media[vp.mediumIndex];
                                cameraPdfDir = hg_p(vp.normal, -wiLightWorld, vpMedium.g);
                                cameraEval = float4(cameraPdfDir);
                            } else if (vp.materialIndex >= 0) {
                                float cosCamera = dot(vp.normal, -wiLightWorld);
                                GPU_Material vpMat = materials[vp.materialIndex];

                                if (bdpt_camera_vertex_regularized(vp)) {
                                    bdpt_regularize_material_for_path(vpMat);
                                }
                                if (cosCamera > 0.0f || (vpMat.type == 11 && abs(cosCamera) > 1e-7f)) {
                                    float3 vpTangent = abs(vp.normal.x) > 0.9f ? normalize(cross(float3(0, 1, 0), vp.normal)) : normalize(cross(float3(1, 0, 0), vp.normal));
                                    float3 vpBitangent = cross(vp.normal, vpTangent);
                                    float3 wiCameraWorld = -wiLightWorld;
                                    float3 wiCameraLocal = float3(dot(wiCameraWorld, vpTangent), dot(wiCameraWorld, vpBitangent), dot(wiCameraWorld, vp.normal));
                                    cameraEval = evaluate_bsdf_for_sppm(vpMat, vp.wo, wiCameraLocal, vp.uv, pLambda, rgb2specData, measuredBRDFData, &rng, textures);
                                    cameraPdfDir = sppm_bsdf_pdf(vpMat, vp.wo, wiCameraLocal, vp.uv, measuredBRDFData, textures);
                                    geometry *= (vpMat.type == 11) ? abs(cosCamera) : cosCamera;
                                }
                            }

                            float cameraPdfArea = cameraPdfDir / dist2;
                            float lightPdfCosFactor = cameraMedium ? 1.0f : abs(dot(vp.geomNormal, -wiLightWorld));
                            float lightPdfArea = lightPhase * lightPdfCosFactor / dist2;
                            float lightVertexPdfRevForMIS = previousLightVertexDelta ? -1.0f : cameraPdfArea;
                            float cameraVertexPdfRevForMIS = bdpt_camera_vertex_predecessor_delta(vp) ? -1.0f : lightPdfArea;
                            float lightPrefix = previousIsEnvironment ? lightPhase / previousLightVertexPdfFwd : fixedLightPrefixBeforePrevious;
                            float connectionMIS = bdpt_mis_weight_from_ratios_with_light_prefix(cameraVertexPdfRevForMIS,
                                                                                                vp.cameraPdfFwd,
                                                                                                vp.cameraMisPrefix,
                                                                                                lightVertexPdfRevForMIS,
                                                                                                lightPdfFwdAreaAtMedium,
                                                                                                lightPrefix);
                            float4 spectral = mediumBeta * connectionTr * lightPhase * cameraEval * (geometry * connectionMIS) * vp.throughput;
                            float3 sensorRGB = spectral_packet_to_sensor_rgb(spectral, pLambda, wav.pdf, rgb2specData);
                            float3 outputRGB = clamp_max_component(sensor_rgb_to_output_rgb(sensorRGB, rgb2specData),
                                                                   rgb2specData);
                            if (!any(isnan(outputRGB)) && !any(isinf(outputRGB))) {
                                atomicAddFilmPixelColor(pixels, pixelIndex, outputRGB);
                            }
                        }
                    }
                }

                if (lightEdges + 1u <= maxDepth) {
                    float2 splatRaster;
                    float3 cameraOrigin = (camera.cameraToWorld * float4(0.0f, 0.0f, 0.0f, 1.0f)).xyz;
                    float3 cameraX = normalize((camera.cameraToWorld * float4(1.0f, 0.0f, 0.0f, 0.0f)).xyz);
                    float3 cameraY = normalize((camera.cameraToWorld * float4(0.0f, 1.0f, 0.0f, 0.0f)).xyz);
                    float2 lensDisk = float2(0.0f);
                    if (camera.lensRadius > 0.0f) {
                        lensDisk = sample_concentric_disk(float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, gpu_sppm_light_medium_camera_lens_sample_dim_x(depth), rngSeed),
                                                                 bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, gpu_sppm_light_medium_camera_lens_sample_dim_y(depth), rngSeed)));
                    }
                    float3 lensWorld = cameraOrigin + camera.lensRadius * (lensDisk.x * cameraX + lensDisk.y * cameraY);
                    float3 toLens = lensWorld - mediumP;
                    float lensDist2 = dot(toLens, toLens);
                    if (lensDist2 > minConnectionDist2) {
                        float lensDist = sqrt(lensDist2);
                        float3 wiLensWorld = toLens / lensDist;
                        float cameraImportance = 0.0f;
                        if (project_perspective_camera_raster_from_lens(camera, lensWorld, mediumP - lensWorld, splatRaster) &&
                            perspective_camera_importance_factor(camera, -wiLensWorld, lensDist2, cameraImportance)) {
                            raytracing::ray cameraRay;
                            cameraRay.origin = mediumP + wiLensWorld * 1e-4f;
                            cameraRay.direction = wiLensWorld;
                            cameraRay.min_distance = 0.0f;
                            cameraRay.max_distance = lensDist - 2e-4f;
                            if (sppm_shadow_unoccluded_alpha_glass(cameraRay, accel, instanceData, materials, indices_buf, uvs,
                                                                   analyticShapes, numAnalyticShapes, textures)) {
                                float transmittanceLensDist = currentLightMediumIndex >= 0
                                    ? bdpt_first_null_boundary_distance(accel, instanceData, analyticShapes,
                                                                        numAnalyticShapes, mediumP,
                                                                        wiLensWorld, lensDist)
                                    : lensDist;
                                float4 connectionTr = bdpt_connection_medium_transmittance(
                                    mediumP, wiLensWorld, transmittanceLensDist, currentLightMediumIndex, media, mediumSlotCount,
                                    pLambda, rgb2specData, majorantGridData, mediumTextures, &rng);
                                uint activeWidth = max(1u, activeResolution.x);
                                uint activeHeight = max(1u, activeResolution.y);
                                float2 croppedRaster = splatRaster - float2(camera.rasterOffset);
                                float fullPixelCount = float(max(1u, camera.fullResolution.x)) *
                                                       float(max(1u, camera.fullResolution.y));
                                float activePixelCount = max(float(activeWidth) * float(activeHeight), 1.0f);
                                float splatScale = fullPixelCount / activePixelCount;
                                float lightPhase = hg_p(-dir, wiLensWorld, medium.g);
                                float cameraPdfArea = cameraImportance;
                                float remappedLightPdf = (lightPdfFwdAreaAtMedium > 0.0f) ? lightPdfFwdAreaAtMedium : 1.0f;
                                float cameraRi = previousLightVertexDelta
                                    ? 0.0f
                                    : (bdpt_mis_remap0(cameraPdfArea) /
                                       max(bdpt_mis_remap0(remappedLightPdf), 1e-8f));
                                float lightPrefix = previousIsEnvironment ? lightPhase / previousLightVertexPdfFwd : fixedLightPrefixBeforePrevious;
                                float t1MISSum = cameraRi * (1.0f + max(0.0f, lightPrefix));
                                t1MISSum /= max(splatScale, 1e-8f);
                                float t1MIS = 1.0f / (1.0f + max(0.0f, t1MISSum));
                                float4 spectral = mediumBeta * connectionTr * lightPhase *
                                                  (cameraImportance * splatScale * t1MIS);
                                float3 sensorRGB = spectral_packet_to_sensor_rgb(spectral, pLambda, wav.pdf, rgb2specData);
                                float3 outputRGB = clamp_max_component(sensor_rgb_to_output_rgb(sensorRGB, rgb2specData),
                                                                       rgb2specData);
                                if (!any(isnan(outputRGB)) && !any(isinf(outputRGB))) {
                                    atomicAddFilmPixelColorFiltered(pixels,
                                                                   activeWidth,
                                                                   activeHeight,
                                                                   croppedRaster,
                                                                   outputRGB,
                                                                   camera);
                                }
                            }
                        }
                    }
                }

                float p_phase;
                float2 lightPhaseSample = float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, gpu_sppm_light_medium_phase_sample_dim_x(depth), rngSeed),
                                                 bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, gpu_sppm_light_medium_phase_sample_dim_y(depth), rngSeed));
                float3 wi = hg_sample_p(-dir, medium.g, lightPhaseSample, &p_phase);
                if (previousIsEnvironment) fixedLightPrefixBeforePrevious = p_phase / previousLightVertexPdfFwd;
                beta = mediumBeta;
                previousLightVertexP = mediumP;
                previousLightVertexN = -dir;
                previousLightVertexNg = previousLightVertexN;
                previousLightVertexOnSurface = false;
                previousLightVertexDelta = false;
                previousLightVertexPdfFwd = (lightPdfFwdAreaAtMedium > 0.0f) ? lightPdfFwdAreaAtMedium : 1.0f;
                lightAnyNonSpecularBounces = true;
                pendingLightPdfDir = (p_phase > 0.0f) ? p_phase : 0.0f;
                pendingLightPdfAreaAtFirstHit = 0.0f;
                origin = mediumP + wi * 1e-4f;
                dir = normalize(wi);
                continue;
            }
        }

        if (q.get_committed_intersection_type() == raytracing::intersection_type::none) return;

        uint instId = q.get_committed_user_instance_id();
        GPU_InstanceData inst = instanceData[instId];
        int matIdx = inst.materialIndex;
        float hitDist = q.get_committed_distance();
        float3 hitP = origin + dir * hitDist;
        float3 hitN;
        float3 hitNg;
        float2 hitUV = float2(0.0f);

        if (q.get_committed_intersection_type() == raytracing::intersection_type::triangle && (inst.vertexOffset & 0x80000000) == 0) {
            float2 bary = q.get_committed_triangle_barycentric_coord();
            uint primId = q.get_committed_primitive_id();
            uint i0 = indices_buf[inst.indexOffset + primId * 3];
            uint i1 = indices_buf[inst.indexOffset + primId * 3 + 1];
            uint i2 = indices_buf[inst.indexOffset + primId * 3 + 2];
            float b_w = 1.0f - bary.x - bary.y;
            float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
            float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
            float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;
            float3 cp = cross(p1 - p0, p2 - p0);
            hitNg = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0.0f, 1.0f, 0.0f);
            if (instance_swaps_handedness(inst)) hitNg = -hitNg;
            float3 n0 = normals[inst.vertexOffset + i0];
            float3 n1 = normals[inst.vertexOffset + i1];
            float3 n2 = normals[inst.vertexOffset + i2];
            float3 nObj = b_w * n0 + bary.x * n1 + bary.y * n2;
            if (dot(nObj, nObj) > 1e-12f) {
                nObj = normalize(nObj);
            } else {
                float3 lp0 = float3(vertices[inst.vertexOffset + i0]);
                float3 lp1 = float3(vertices[inst.vertexOffset + i1]);
                float3 lp2 = float3(vertices[inst.vertexOffset + i2]);
                float3 cpObj = cross(lp1 - lp0, lp2 - lp0);
                nObj = dot(cpObj, cpObj) > 0.0f ? normalize(cpObj) : float3(0.0f, 1.0f, 0.0f);
            }
            hitN = transform_instance_normal(inst, nObj);
            if (length(hitN) < 0.1f || isnan(hitN.x)) hitN = hitNg;
            if (dot(hitN, hitNg) < 0.0f) hitN = -hitN;
            float2 uv0 = uvs[inst.vertexOffset + i0];
            float2 uv1 = uvs[inst.vertexOffset + i1];
            float2 uv2 = uvs[inst.vertexOffset + i2];
            apply_default_triangle_uv(uv0, uv1, uv2);
            hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
        } else {
            hitN = bestAnalyticN;
            hitNg = bestAnalyticN;
            hitUV = bestAnalyticUV;
        }

        if (matIdx < 0) {
            bool entering = dot(dir, hitNg) < 0.0f;
            currentLightMediumIndex = resolve_transmitted_medium(entering, currentLightMediumIndex,
                                                                  inst.insideMediumIndex,
                                                                  inst.outsideMediumIndex);
            origin = hitP + dir * 1e-4f;
            continue;
        }

        float lightSegmentDist2 = max(distance_squared(hitP, previousLightVertexP), 1e-8f);
        float lightHitCos = abs(dot(hitNg, -dir));
        lightPdfFwdAreaAtHit = (pendingLightPdfAreaAtFirstHit > 0.0f)
            ? (pendingLightPdfAreaAtFirstHit * lightHitCos)
            : ((pendingLightPdfDir > 0.0f)
            ? (pendingLightPdfDir * lightHitCos / lightSegmentDist2)
            : 0.0f);

        GPU_Material mat;
        resolve_mix_material_sppm(matIdx, pixelIndex, iterationIndex + depth * 65537, hitUV, hitP, materials, textures, mat);
        if (regularize_path_bsdfs(camera.renderOptions) && lightAnyNonSpecularBounces) {
            bdpt_regularize_material_for_path(mat);
        }
        bool lightVertexConnectible = is_connectible_material_sppm(mat);
        uint lightEdges = depth + 1u;
        if (lightVertexConnectible) {
            for (uint cameraSlot = 0u; cameraSlot < cameraVertexSlots; ++cameraSlot) {
                GPU_SPPMVisiblePoint vp = visiblePoints[tileIndex + cameraSlot * tilePixels];
                if (vp.valid == 0) continue;
                uint cameraEdges = max(vp.cameraDepth, 1u);
                if (lightEdges + cameraEdges > maxDepth) continue;

                float3 toCamera = vp.position - hitP;
                float dist2 = dot(toCamera, toCamera);
                if (dist2 > minConnectionDist2) {
                    float dist = sqrt(dist2);
                    float3 wiLightWorld = toCamera / dist;
                    float cosLight = dot(hitN, wiLightWorld);
                    bool cameraMedium = (vp.mediumIndex >= 0 && uint(vp.mediumIndex) < mediumSlotCount);
                    float cosCamera = cameraMedium ? 1.0f : dot(vp.normal, -wiLightWorld);
                    bool lightSideOK = cosLight > 0.0f || (mat.type == 11 && abs(cosLight) > 1e-7f);
                    if (lightSideOK && (cameraMedium || abs(cosCamera) > 1e-7f)) {
                        raytracing::ray shadowRay;
                        float3 shadowOrigin;
                        float3 shadowDirection;
                        float shadowMaxDistance;
                        setup_shadow_segment(hitP, hitNg, hitN, wiLightWorld, dist,
                                             !cameraMedium, vp.position, vp.geomNormal,
                                             shadowOrigin, shadowDirection, shadowMaxDistance);
                        shadowRay.origin = shadowOrigin;
                        shadowRay.direction = shadowDirection;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = shadowMaxDistance;
                        if (sppm_shadow_unoccluded_alpha_glass(shadowRay, accel, instanceData, materials, indices_buf, uvs,
                                                               analyticShapes, numAnalyticShapes, textures)) {
                            float3 lightTangent = abs(hitN.x) > 0.9f ? normalize(cross(float3(0, 1, 0), hitN)) : normalize(cross(float3(1, 0, 0), hitN));
                            float3 lightBitangent = cross(hitN, lightTangent);
                            float3 woLightLocal = float3(dot(-dir, lightTangent), dot(-dir, lightBitangent), dot(-dir, hitN));
                            float3 wiLightLocal = float3(dot(wiLightWorld, lightTangent), dot(wiLightWorld, lightBitangent), dot(wiLightWorld, hitN));
                            float4 fLight = evaluate_bsdf_for_sppm(mat, woLightLocal, wiLightLocal, hitUV, pLambda, rgb2specData, measuredBRDFData, &rng, textures);

                            float4 fCamera = float4(0.0f);
                            float cameraPdfDir = 0.0f;
                            float cameraCosFactor = cameraMedium ? 1.0f : 0.0f;
                            float cameraPdfCosFactor = cameraMedium ? 1.0f : 0.0f;
                            if (cameraMedium) {
                                GPU_Medium vpMedium = media[vp.mediumIndex];
                                cameraPdfDir = hg_p(vp.normal, -wiLightWorld, vpMedium.g);
                                fCamera = float4(cameraPdfDir);
                            } else if (vp.materialIndex >= 0) {
                                GPU_Material vpMat = materials[vp.materialIndex];

                                if (bdpt_camera_vertex_regularized(vp)) {
                                    bdpt_regularize_material_for_path(vpMat);
                                }
                                bool cameraSideOK = cosCamera > 0.0f || (vpMat.type == 11 && abs(cosCamera) > 1e-7f);
                                if (cameraSideOK) {
                                    float3 vpTangent = abs(vp.normal.x) > 0.9f ? normalize(cross(float3(0, 1, 0), vp.normal)) : normalize(cross(float3(1, 0, 0), vp.normal));
                                    float3 vpBitangent = cross(vp.normal, vpTangent);
                                    float3 wiCameraWorld = -wiLightWorld;
                                    float3 wiCameraLocal = float3(dot(wiCameraWorld, vpTangent), dot(wiCameraWorld, vpBitangent), dot(wiCameraWorld, vp.normal));
                                    fCamera = evaluate_bsdf_for_sppm(vpMat, vp.wo, wiCameraLocal, vp.uv, pLambda, rgb2specData, measuredBRDFData, &rng, textures);
                                    cameraPdfDir = sppm_bsdf_pdf(vpMat, vp.wo, wiCameraLocal, vp.uv, measuredBRDFData, textures);
                                    cameraCosFactor = (vpMat.type == 11) ? abs(cosCamera) : cosCamera;
                                    cameraPdfCosFactor = abs(dot(vp.geomNormal, -wiLightWorld));
                                }
                            }

                            int connectionMediumIndex = cameraMedium ? vp.mediumIndex : currentLightMediumIndex;
                            float transmittanceDist = connectionMediumIndex >= 0
                                ? bdpt_first_null_boundary_distance(accel, instanceData, analyticShapes,
                                                                    numAnalyticShapes, hitP,
                                                                    wiLightWorld, dist)
                                : dist;
                            float4 connectionTr = bdpt_connection_medium_transmittance(
                                hitP, wiLightWorld, transmittanceDist, connectionMediumIndex, media, mediumSlotCount,
                                pLambda, rgb2specData, majorantGridData, mediumTextures, &rng);
                            float lightPdfDir = sppm_bsdf_pdf(mat, woLightLocal, wiLightLocal, hitUV, measuredBRDFData, textures);
                            float lightCosFactor = (mat.type == 11) ? abs(cosLight) : cosLight;
                            float lightPdfCosFactor = abs(dot(hitNg, wiLightWorld));
                            float cameraPdfArea = cameraPdfDir * lightPdfCosFactor / dist2;
                            float lightPdfArea = lightPdfDir * cameraPdfCosFactor / dist2;
                            float previousConnectionPrefix = 0.0f;
                            if (previousLightVertexPdfFwd > 0.0f) {
                                float3 toPrevLight = previousLightVertexP - hitP;
                                float prevLightDist2 = max(dot(toPrevLight, toPrevLight), 1e-8f);
                                float3 wiPrevLightWorld = toPrevLight / sqrt(prevLightDist2);
                                float3 wiPrevLightLocal = float3(dot(wiPrevLightWorld, lightTangent),
                                                                 dot(wiPrevLightWorld, lightBitangent),
                                                                 dot(wiPrevLightWorld, hitN));
                                float previousPdfDir = sppm_bsdf_pdf(mat, wiLightLocal, wiPrevLightLocal, hitUV,
                                                                     measuredBRDFData, textures);
                                float previousAreaFactor = previousIsEnvironment ? 1.0f : 1.0f / prevLightDist2;
                                if (previousLightVertexOnSurface) {
                                    previousAreaFactor *= abs(dot(previousLightVertexNg, wiPrevLightWorld));
                                }
                                float previousRi = bdpt_mis_remap0(previousPdfDir * previousAreaFactor) /
                                                   max(bdpt_mis_remap0(previousLightVertexPdfFwd), 1e-8f);
                                previousConnectionPrefix = bdpt_light_prefix_from_ri(previousRi,
                                                                                    fixedLightPrefixBeforePrevious,
                                                                                    previousLightVertexDelta);
                            }
                            float lightVertexPdfRevForMIS = previousLightVertexDelta ? -1.0f : cameraPdfArea;
                            float cameraVertexPdfRevForMIS = bdpt_camera_vertex_predecessor_delta(vp) ? -1.0f : lightPdfArea;
                            float connectionMIS = bdpt_mis_weight_from_ratios_with_light_prefix(cameraVertexPdfRevForMIS,
                                                                                                vp.cameraPdfFwd,
                                                                                                vp.cameraMisPrefix,
                                                                                                lightVertexPdfRevForMIS,
                                                                                                lightPdfFwdAreaAtHit,
                                                                                                previousConnectionPrefix);
                            float4 spectral = beta * connectionTr * fLight * fCamera * ((lightCosFactor * cameraCosFactor / dist2) * connectionMIS) * vp.throughput;
                            float3 sensorRGB = spectral_packet_to_sensor_rgb(spectral, pLambda, wav.pdf, rgb2specData);
                            float3 outputRGB = clamp_max_component(sensor_rgb_to_output_rgb(sensorRGB, rgb2specData),
                                                                   rgb2specData);
                            if (!any(isnan(outputRGB)) && !any(isinf(outputRGB))) {
                                atomicAddFilmPixelColor(pixels, pixelIndex, outputRGB);
                            }
                        }
                    }
                }
            }
        }

        if (tid < nPixels && lightVertexConnectible) {
            float2 splatRaster;
            float3 cameraOrigin = (camera.cameraToWorld * float4(0.0f, 0.0f, 0.0f, 1.0f)).xyz;
            float3 cameraX = normalize((camera.cameraToWorld * float4(1.0f, 0.0f, 0.0f, 0.0f)).xyz);
            float3 cameraY = normalize((camera.cameraToWorld * float4(0.0f, 1.0f, 0.0f, 0.0f)).xyz);
            float2 lensDisk = float2(0.0f);
            if (camera.lensRadius > 0.0f) {
                lensDisk = sample_concentric_disk(float2(bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, gpu_sppm_light_surface_camera_lens_sample_dim_x(depth), rngSeed),
                                                         bdpt_sampler_1d(camera.renderOptions, &rng, iterationIndex, tid, gpu_sppm_light_surface_camera_lens_sample_dim_y(depth), rngSeed)));
            }
            float3 lensWorld = cameraOrigin + camera.lensRadius * (lensDisk.x * cameraX + lensDisk.y * cameraY);
            float3 lensToPointWorld = hitP - lensWorld;
            if (project_perspective_camera_raster_from_lens(camera, lensWorld, lensToPointWorld, splatRaster)) {
                uint activeWidth = max(1u, activeResolution.x);
                uint activeHeight = max(1u, activeResolution.y);
                float2 croppedRaster = splatRaster - float2(camera.rasterOffset);
                if (croppedRaster.x >= -2.0f && croppedRaster.y >= -2.0f &&
                    croppedRaster.x <= float(activeWidth) + 2.0f &&
                    croppedRaster.y <= float(activeHeight) + 2.0f) {
                    float3 toLens = lensWorld - hitP;
                    float lensDist2 = dot(toLens, toLens);
                    if (lensDist2 > minConnectionDist2) {
                        float lensDist = sqrt(lensDist2);
                        float3 wiLensWorld = toLens / lensDist;
                        float cameraImportance = 0.0f;
                        float cosLens = dot(hitN, wiLensWorld);
                        bool lensSideOK = cosLens > 0.0f || (mat.type == 11 && abs(cosLens) > 1e-7f);
                        if (lensSideOK && perspective_camera_importance_factor(camera, -wiLensWorld, lensDist2, cameraImportance)) {
                            raytracing::ray cameraRay;
                            cameraRay.origin = spawn_surface_ray_origin(hitP, hitNg, hitN, wiLensWorld);
                            cameraRay.direction = wiLensWorld;
                            cameraRay.min_distance = 0.0f;
                            cameraRay.max_distance = lensDist - 2e-4f;
                            if (sppm_shadow_unoccluded_alpha_glass(cameraRay, accel, instanceData, materials, indices_buf, uvs,
                                                                   analyticShapes, numAnalyticShapes, textures)) {
                                float3 lightTangent = abs(hitN.x) > 0.9f ? normalize(cross(float3(0, 1, 0), hitN)) : normalize(cross(float3(1, 0, 0), hitN));
                                float3 lightBitangent = cross(hitN, lightTangent);
                                float3 woLightLocal = float3(dot(-dir, lightTangent), dot(-dir, lightBitangent), dot(-dir, hitN));
                                float3 wiLensLocal = float3(dot(wiLensWorld, lightTangent), dot(wiLensWorld, lightBitangent), dot(wiLensWorld, hitN));
                                float4 fLight = evaluate_bsdf_for_sppm(mat, woLightLocal, wiLensLocal, hitUV, pLambda, rgb2specData, measuredBRDFData, &rng, textures);
                                float lensCosFactor = (mat.type == 11) ? abs(cosLens) : cosLens;
                                float lensPdfCosFactor = abs(dot(hitNg, wiLensWorld));
                                float transmittanceLensDist = currentLightMediumIndex >= 0
                                    ? bdpt_first_null_boundary_distance(accel, instanceData, analyticShapes,
                                                                        numAnalyticShapes, hitP,
                                                                        wiLensWorld, lensDist)
                                    : lensDist;
                                float4 connectionTr = bdpt_connection_medium_transmittance(
                                    hitP, wiLensWorld, transmittanceLensDist, currentLightMediumIndex, media, mediumSlotCount,
                                    pLambda, rgb2specData, majorantGridData, mediumTextures, &rng);
                                float fullPixelCount = float(max(1u, camera.fullResolution.x)) *
                                                       float(max(1u, camera.fullResolution.y));
                                float activePixelCount = max(float(activeWidth) * float(activeHeight), 1.0f);
                                float splatScale = fullPixelCount / activePixelCount;
                                float4 spectral = beta * connectionTr * fLight *
                                                  (lensCosFactor * cameraImportance * splatScale);
                                float3 sensorRGB = spectral_packet_to_sensor_rgb(spectral, pLambda, wav.pdf, rgb2specData);
                                float cameraPdfArea = cameraImportance * lensPdfCosFactor;
                                float remappedLightPdf = (lightPdfFwdAreaAtHit > 0.0f) ? lightPdfFwdAreaAtHit : 1.0f;
                                float cameraRi = previousLightVertexDelta
                                    ? 0.0f
                                    : (bdpt_mis_remap0(cameraPdfArea) /
                                       max(bdpt_mis_remap0(remappedLightPdf), 1e-8f));
                                float previousConnectionPrefix = 0.0f;
                                if (previousLightVertexPdfFwd > 0.0f) {
                                    float3 toPrevLight = previousLightVertexP - hitP;
                                    float prevLightDist2 = max(dot(toPrevLight, toPrevLight), 1e-8f);
                                    float3 wiPrevLightWorld = toPrevLight / sqrt(prevLightDist2);
                                    float3 wiPrevLightLocal = float3(dot(wiPrevLightWorld, lightTangent),
                                                                     dot(wiPrevLightWorld, lightBitangent),
                                                                     dot(wiPrevLightWorld, hitN));
                                    float previousPdfDir = sppm_bsdf_pdf(mat, wiLensLocal, wiPrevLightLocal, hitUV,
                                                                         measuredBRDFData, textures);
                                    float previousAreaFactor = previousIsEnvironment ? 1.0f : 1.0f / prevLightDist2;
                                    if (previousLightVertexOnSurface) {
                                        previousAreaFactor *= abs(dot(previousLightVertexNg, wiPrevLightWorld));
                                    }
                                    float previousRi = bdpt_mis_remap0(previousPdfDir * previousAreaFactor) /
                                                       max(bdpt_mis_remap0(previousLightVertexPdfFwd), 1e-8f);
                                    previousConnectionPrefix = bdpt_light_prefix_from_ri(previousRi,
                                                                                        fixedLightPrefixBeforePrevious,
                                                                                        previousLightVertexDelta);
                                }
                                float t1MISSum = cameraRi * (1.0f + max(0.0f, previousConnectionPrefix));
                                t1MISSum /= max(splatScale, 1e-8f);
                                float t1MIS = 1.0f / (1.0f + max(0.0f, t1MISSum));
                                float3 outputRGB = clamp_max_component(sensor_rgb_to_output_rgb(sensorRGB * t1MIS,
                                                                                                rgb2specData),
                                                                       rgb2specData);
                                if (!any(isnan(outputRGB)) && !any(isinf(outputRGB))) {
                                    atomicAddFilmPixelColorFiltered(pixels,
                                                                   activeWidth,
                                                                   activeHeight,
                                                                   croppedRaster,
                                                                   outputRGB,
                                                                   camera);
                                }
                            }
                        }
                    }
                }
            }
        }

        float3 tangent = abs(hitN.x) > 0.9f ? normalize(cross(float3(0, 1, 0), hitN)) : normalize(cross(float3(1, 0, 0), hitN));
        float3 bitangent = cross(hitN, tangent);
        float3 woLocal = float3(dot(-dir, tangent), dot(-dir, bitangent), dot(-dir, hitN));
        float4 fOverPdf;
        float pdf;
        bool isSpec;
        float3 wiLocal = sample_bsdf_for_photon(mat, woLocal, hitUV, pLambda, rgb2specData, measuredBRDFData, fOverPdf, pdf, isSpec, true, &rng, textures);
        if (pdf < 1e-8f) return;
        beta *= fOverPdf;
        if (any(isnan(beta)) || any(isinf(beta))) return;
        float3 wiWorld = normalize(wiLocal.x * tangent + wiLocal.y * bitangent + wiLocal.z * hitN);
        if (!isSpec && lightPdfFwdAreaAtHit > 0.0f) {
            float reversePdfDir = sppm_bsdf_pdf(mat, wiLocal, woLocal, hitUV, measuredBRDFData, textures);
            float3 toPrev = previousLightVertexP - hitP;
            float prevDist2 = max(dot(toPrev, toPrev), 1e-8f);
            float3 toPrevDir = toPrev / sqrt(prevDist2);
            float reverseAreaFactor = previousIsEnvironment ? 1.0f : 1.0f / prevDist2;
            if (previousLightVertexOnSurface) {
                reverseAreaFactor *= abs(dot(previousLightVertexNg, toPrevDir));
            }
            float lightRi = bdpt_mis_remap0(reversePdfDir * reverseAreaFactor) /
                            max(bdpt_mis_remap0(previousLightVertexPdfFwd), 1e-8f);
            fixedLightPrefixBeforePrevious = bdpt_light_prefix_from_ri(lightRi,
                                                                       fixedLightPrefixBeforePrevious,
                                                                       previousLightVertexDelta);
        }
        previousLightVertexP = hitP;
        previousLightVertexN = hitN;
        previousLightVertexNg = hitNg;
        previousLightVertexOnSurface = true;
        previousLightVertexDelta = isSpec;
        if (!isSpec) {
            lightAnyNonSpecularBounces = true;
        }
        previousLightVertexPdfFwd = (lightPdfFwdAreaAtHit > 0.0f) ? lightPdfFwdAreaAtHit : 1.0f;
        pendingLightPdfDir = isSpec ? 0.0f : pdf;
        pendingLightPdfAreaAtFirstHit = 0.0f;
        if (mat.type == 2 || mat.type == 5) {
            bool transmitted = (wiLocal.z * woLocal.z < 0.0f);
            if (transmitted) {
                bool entering = (woLocal.z > 0.0f);
                currentLightMediumIndex = resolve_transmitted_medium(entering, currentLightMediumIndex,
                                                                     inst.insideMediumIndex, inst.outsideMediumIndex);
            }
        }
        origin = spawn_surface_ray_origin(hitP, hitNg, hitN, wiWorld);
        dir = wiWorld;
    }
}

// Each threadgroup consists of one SIMD group. Empty blocks keep a zero
// radius and a neutral minimum, including the last partially occupied block.
kernel void sppm_reduce_bounds(device const GPU_SPPMVisiblePoint *points [[buffer(0)]],
                             device float4 *partials [[buffer(1)]],
                             constant uint &count [[buffer(2)]],
                             uint block [[threadgroup_position_in_grid]],
                             uint lane [[thread_index_in_simdgroup]],
                             uint width [[threads_per_simdgroup]]) {
    float3 lo = FLT_MAX;
    float radius = 0;
    uint end = min(count, (block + 1) * 256u);
    for (uint i = block * 256u + lane; i < end; i += width) {
        if (points[i].valid) {
            lo = min(lo, points[i].position);
            radius = max(radius, points[i].searchRadius);
        }
    }
    float4 bounds = float4(simd_min(lo), simd_max(radius));
    if (lane == 0) partials[block] = bounds;
}

kernel void sppm_finalize_bounds(device const float4 *partials [[buffer(0)]],
                               device float *grid [[buffer(1)]],
                               constant uint &count [[buffer(2)]],
                               uint lane [[thread_index_in_simdgroup]],
                               uint width [[threads_per_simdgroup]]) {
    float3 lo = FLT_MAX;
    float radius = 0;
    for (uint i = lane; i < count; i += width) {
        lo = min(lo, partials[i].xyz);
        radius = max(radius, partials[i].w);
    }
    lo = simd_min(lo);
    radius = simd_max(radius);
    if (lane == 0) grid[5] = any(lo != FLT_MAX) ? 1.0f : 0.0f;
    if (lane == 0 && radius > 1e-8f) {
        float3 origin = lo - radius;
        grid[0] = origin.x;
        grid[1] = origin.y;
        grid[2] = origin.z;
        grid[4] = 1.0f / radius;
    }
}

// Kernel 2: Build hash grid from visible points
// Each VP is inserted into ALL grid cells overlapping its search radius.
// This allows photons to do a single-cell lookup instead of searching 27 neighbors.
kernel void sppm_build_hash_grid(
    device GPU_SPPMVisiblePoint *visiblePoints  [[buffer(0)]],
    device GPU_SPPMHashCell *hashGrid            [[buffer(1)]],
    constant uint &nPixels                       [[buffer(2)]],
    constant uint &gridSize                      [[buffer(3)]],
    constant float3 &gridMin                     [[buffer(4)]],
    constant float &invCellSize                  [[buffer(5)]],
    device GPU_SPPMListNode *listNodes           [[buffer(6)]],
    device atomic_uint &nodeCounter              [[buffer(7)]],
    constant uint &maxNodes                      [[buffer(8)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid >= nPixels) return;
    if (visiblePoints[tid].valid == 0) return;

    float3 pos = visiblePoints[tid].position;
    float r = visiblePoints[tid].searchRadius;

    // Compute the range of grid cells overlapping this VP's search sphere
    int3 pMin = sppm_to_grid(pos - float3(r), gridMin, invCellSize);
    int3 pMax = sppm_to_grid(pos + float3(r), gridMin, invCellSize);

    for (int z = pMin.z; z <= pMax.z; z++) {
    for (int y = pMin.y; y <= pMax.y; y++) {
    for (int x = pMin.x; x <= pMax.x; x++) {
        // Allocate a node from the pool
        uint nodeIdx = atomic_fetch_add_explicit(&nodeCounter, 1, memory_order_relaxed);
        if (nodeIdx >= maxNodes) return; // pool exhausted

        listNodes[nodeIdx].vpIndex = (int)tid;

        // Insert node at head of this cell's linked list
        int3 gridPos = int3(x, y, z);
        uint cell = sppm_hash(gridPos, gridSize);
        int prev = atomic_exchange_explicit(
            (device atomic_int*)&hashGrid[cell].head,
            (int)nodeIdx, memory_order_relaxed);
        listNodes[nodeIdx].nextNode = prev;
    }
    }
    }
}

// Kernel 3: Photon tracing megakernel
[[max_total_threads_per_threadgroup(128)]]
kernel void sppm_trace_photons(
    device GPU_SPPMVisiblePoint *visiblePoints  [[buffer(0)]],
    device GPU_SPPMHashCell *hashGrid            [[buffer(1)]],
    constant uint &nPixels                       [[buffer(2)]],
    constant uint &gridSize                      [[buffer(3)]],
    constant float3 &gridMin                     [[buffer(4)]],
    constant float2 &gridScaleAndVisibility                  [[buffer(5)]],
    device GPU_SPPMListNode *listNodes           [[buffer(6)]],
    constant uint &maxNodes                      [[buffer(7)]],
    device GPU_Material *materials               [[buffer(8)]],
    raytracing::instance_acceleration_structure accel [[buffer(9)]],
    device GPU_InstanceData *instanceData        [[buffer(10)]],
    device packed_float3 *vertices               [[buffer(11)]],
    device uint *indices_buf                     [[buffer(12)]],
    device packed_float3 *normals                [[buffer(13)]],
    device float2 *uvs                           [[buffer(14)]],
    device GPU_Light *lights                     [[buffer(15)]],
    constant uint &lightCount                    [[buffer(16)]],
    device const float *lightPMF                 [[buffer(17)]],
    device GPU_EmissiveTriangle *emissiveTriangles [[buffer(18)]],
    constant uint &emissiveTriangleCount         [[buffer(19)]],
    device float *emissiveTriangleCDF            [[buffer(20)]],
    constant uint &iterationIndex                [[buffer(21)]],
    constant uint &maxDepth                      [[buffer(22)]],
    device GPU_AnalyticShape *analyticShapes     [[buffer(23)]],
    constant uint &numAnalyticShapes             [[buffer(24)]],
    constant GPU_SceneLaunch &sceneLaunch       [[buffer(25)]],
    device const float *rgb2specData             [[buffer(26)]],
    device GPU_Medium *media                     [[buffer(27)]],
    constant uint &mediumSlotCount               [[buffer(28)]],
    device const float *measuredBRDFData         [[buffer(29)]],
    device const float *majorantGridData         [[buffer(30)]],
    array<texture2d<float>, 119> textures        [[texture(0)]],
    array<texture3d<float>, 8> mediumTextures    [[texture(119)]],
    texture2d<float> envMap                      [[texture(127)]],
    uint tid [[thread_position_in_grid]]
) {
    // Photons only deposit flux onto valid visible points. An empty camera
    // pass has no receivers, regardless of the lights or media in the scene.
    if (gridScaleAndVisibility.y == 0 || (lightCount == 0 && emissiveTriangleCount == 0)) return;
    float invCellSize = gridScaleAndVisibility.x;
    float3 sceneCenter = sceneLaunch.bounds.xyz;
    float sceneRadius = max(sceneLaunch.bounds.w, 1e-3f);
    uint rngSeed = sceneLaunch.rngSeed;

    RNG rng;
    init_rng(&rng,
             uint64_t(tid + nPixels * 2) ^ uint64_t(rngSeed),
             uint64_t(iterationIndex) * 9876543ULL + uint64_t(tid) + uint64_t(rngSeed) * 1442695040888963407ULL);

    // Sample a light source
    float lightSelectU = rand_float(&rng);
    uint selectedLight = sample_light_index_from_pmf(lightPMF, lightCount, lightSelectU);
    float lightPdf = lightPMF ? max(lightPMF[selectedLight], 1e-8f) : (1.0f / max(float(lightCount), 1.0f));

    GPU_Light light = lights[selectedLight];

    // Generate photon origin and direction based on light type
    float3 photonOrigin;
    float3 photonDir;
    float3 photonPower;
    float emitPdf = 1.0f;

    float u1 = rand_float(&rng);
    float u2 = rand_float(&rng);
    float u3 = rand_float(&rng);
    float u4 = rand_float(&rng);
    GPU_EmissiveTriangle photonTriangle;
    bool photonFromTriangle = false;

    switch (light.type) {
        case 0: { // Point light
            photonOrigin = light.position;
            // Uniform sphere direction
            float cosTheta = 1.0f - 2.0f * u1;
            float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
            float phi = 2.0f * M_PI_F * u2;
            photonDir = float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
            // Le = intensity (raw), pdfDir = 1/(4π), pdfPos = 1
            // beta = I / (pChoice * 1/(4π)) = I * 4π / pChoice
            photonPower = light.color;
            emitPdf = 1.0f / (4.0f * M_PI_F);
            break;
        }
        case 1: { // Distant light — emit from disk perpendicular to direction
            photonDir = -light.direction;
            float3 tangent, bitangent;
            if (abs(photonDir.x) > 0.9f) {
                tangent = normalize(cross(float3(0, 1, 0), photonDir));
            } else {
                tangent = normalize(cross(float3(1, 0, 0), photonDir));
            }
            bitangent = cross(photonDir, tangent);
            float2 diskSample = sample_concentric_disk(float2(u1, u2));
            float launchRadius = sceneRadius;
            photonOrigin = sceneCenter - photonDir * launchRadius * 2.0f + (diskSample.x * tangent + diskSample.y * bitangent) * launchRadius;
            // Le = radiance, pdfPos = 1/(π*r²), pdfDir = 1
            // beta = L / (pChoice * 1/(π*r²)) = L * π*r² / pChoice
            photonPower = light.color;
            emitPdf = 1.0f / (M_PI_F * launchRadius * launchRadius);
            break;
        }
        case 2: { // Infinite/environment map light
            if (!sample_infinite_light_emit_uniform(lights, &rng, light, envMap,
                                                    sceneCenter, sceneRadius, photonOrigin, photonDir, photonPower, emitPdf)) {
                return;
            }
            break;
        }
        case 3: { // Spot light
            photonOrigin = light.position;
            // Sample within cone
            float cosTotalWidth = light.coneAngles.x;
            float cosTheta = 1.0f - u1 * (1.0f - cosTotalWidth);
            float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
            float phi = 2.0f * M_PI_F * u2;
            float3 localDir = float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
            photonDir = normalize(light_to_world_dir(light, localDir));
            // Le = intensity, pdfDir = 1/(2π*(1-cos)), pdfPos = 1
            // beta = I / (pChoice * 1/(2π*(1-cos))) = I * 2π*(1-cos) / pChoice
            photonPower = light.color;
            emitPdf = 1.0f / (2.0f * M_PI_F * (1.0f - cosTotalWidth));
            break;
        }
        case 6: { // Area light — an analytic sphere/disk or a range of emissive triangles
            if (light.texIndex < 0) {
                // pbrt-v4 DiffuseAreaLight::SampleLe: a point uniform over the shape's
                // area and a cosine-weighted direction about its normal there.
                float area = max(light.coneAngles.x, 1e-8f);
                float3 areaNormal = normalize(light.direction);
                if (!all(isfinite(areaNormal)) || length_squared(areaNormal) < 1e-8f) {
                    areaNormal = float3(0.0f, 1.0f, 0.0f);
                }
                if ((int)round(light.coneAngles.y) == 1) {
                    float radius = sqrt(area * (1.0f / (4.0f * M_PI_F)));
                    float z = 1.0f - 2.0f * u1;
                    float rr = sqrt(max(0.0f, 1.0f - z * z));
                    float surfacePhi = 2.0f * M_PI_F * u2;
                    float3 outward = float3(rr * cos(surfacePhi), rr * sin(surfacePhi), z);
                    photonOrigin = light.position + radius * outward;
                    areaNormal = outward * analytic_sphere_light_normal_sign(light);
                } else {
                    float radius = sqrt(area * M_1_PI_F);
                    float3 diskT = abs(areaNormal.x) > 0.9f ? normalize(cross(float3(0, 1, 0), areaNormal))
                                                            : normalize(cross(float3(1, 0, 0), areaNormal));
                    float3 diskB = cross(areaNormal, diskT);
                    float2 disk = sample_concentric_disk(float2(u1, u2)) * radius;
                    photonOrigin = light.position + disk.x * diskT + disk.y * diskB;
                }
                float uDir = u3;
                if (light.twoSided) {
                    if (uDir < 0.5f) {
                        uDir = min(uDir * 2.0f, 0.99999994f);
                    } else {
                        uDir = min((uDir - 0.5f) * 2.0f, 0.99999994f);
                        areaNormal = -areaNormal;
                    }
                }
                float r = sqrt(uDir);
                float phiAngle = 2.0f * M_PI_F * u4;
                float3 tangent = abs(areaNormal.x) > 0.9f ? normalize(cross(float3(0, 1, 0), areaNormal))
                                                          : normalize(cross(float3(1, 0, 0), areaNormal));
                float3 bitangent = cross(areaNormal, tangent);
                photonDir = normalize(r * cos(phiAngle) * tangent + r * sin(phiAngle) * bitangent +
                                      sqrt(max(0.0f, 1.0f - uDir)) * areaNormal);
                photonOrigin = spawn_surface_ray_origin(photonOrigin, areaNormal, areaNormal, photonDir);
                // beta = L * area * pi (* 2 when two-sided) / pChoice, as for triangles.
                photonPower = light.color * analytic_area_light_alpha(light);
                emitPdf = 1.0f / (area * M_PI_F * (light.twoSided ? 2.0f : 1.0f));
                break;
            }
            if (emissiveTriangleCount == 0) return;
            float triU = rand_float(&rng);
            uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
            uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
            uint triIdx = 0u;
            float triPdf = 1.0f;
            if (!sample_emissive_triangle_index_for_light(emissiveTriangleCDF, emissiveTriangleCount,
                                                          rangeStart, rangeEnd, triU, triIdx, triPdf)) {
                return;
            }
            GPU_EmissiveTriangle tri = emissiveTriangles[triIdx];
            photonTriangle = tri;
            photonFromTriangle = true;
            // Sample point on triangle
            float su1 = sqrt(u1);
            float b0 = 1.0f - su1;
            float b1 = u2 * su1;
            photonOrigin = b0 * tri.p0 + b1 * tri.p1 + (1.0f - b0 - b1) * tri.p2;
            // Normal
            float3 triN = emissive_triangle_normal(tri);
            // PBRT DiffuseAreaLight::SampleLe samples both hemispheres for two-sided
            // emitters and halves pdfDir. Mirror that here so SPPM photon power is not
            // biased to the geometric front side.
            bool twoSided = (tri.twoSidedFlag > 0.5f) || light.twoSided;
            float sideSign = 1.0f;
            float uDir = u3;
            if (twoSided) {
                if (uDir < 0.5f) {
                    uDir = min(uDir * 2.0f, 0.99999994f);
                } else {
                    uDir = min((uDir - 0.5f) * 2.0f, 0.99999994f);
                    sideSign = -1.0f;
                }
            }
            // Cosine-weighted hemisphere direction
            float r = sqrt(uDir);
            float phiAngle = 2.0f * M_PI_F * u4;
            float3 localDir = float3(r * cos(phiAngle), r * sin(phiAngle),
                                      sideSign * sqrt(max(0.0f, 1.0f - uDir)));
            float3 tangent, bitangent;
            if (abs(triN.x) > 0.9f) {
                tangent = normalize(cross(float3(0, 1, 0), triN));
            } else {
                tangent = normalize(cross(float3(1, 0, 0), triN));
            }
            bitangent = cross(triN, tangent);
            photonDir = normalize(localDir.x * tangent + localDir.y * bitangent + localDir.z * triN);
            photonOrigin = spawn_surface_ray_origin(photonOrigin, triN, triN, photonDir);
            // Le = emission (raw radiance). Cosine-weighted sampling: pdfDir = cosθ/π,
            // AbsCosTheta = cosθ → these cancel. pdfPos = triPdf / area.
            // beta = emission / (pChoice * triPdf/area * cosθ/π) * cosθ
            //      = emission * area * π / (pChoice * triPdf)
            photonPower = tri.emission;
            emitPdf = triPdf / (tri.area * M_PI_F * (twoSided ? 2.0f : 1.0f));
            break;
        }
        default: {
            // Infinite/other — uniform sphere sampling from scene center
            float cosTheta = 1.0f - 2.0f * u1;
            float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
            float phi = 2.0f * M_PI_F * u2;
            photonDir = float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
            photonOrigin = sceneCenter - photonDir * sceneRadius;
            photonPower = light.color;
            emitPdf = 1.0f / (4.0f * M_PI_F);
            break;
        }
    }

    // Convert photon power through spectral illuminant pipeline.
    // Light values in GPU buffers are divided by ~10567 (SpectrumToPhotometric).
    // The illuminant spectrum conversion compensates for this normalization,
    // matching how the wavefront PT handles light values.
    GPU_SampledWavelengths photonWav = sample_sppm_iteration_wavelengths(iterationIndex, rngSeed, sceneLaunch.renderOptions);
    float4 pLambda = photonWav.lambda;
    // Blackbody and tabulated-spectrum lights emit their own spectrum here as well.
    float4 spectralL = photonFromTriangle
        ? sample_emissive_triangle_Le_spectral(photonTriangle, photonPower, pLambda, rgb2specData)
        : sample_light_Li_spectrum(light, photonPower, pLambda, rgb2specData);
    float4 beta = spectralL / max(lightPdf * emitPdf, 1e-8f);
    if (any(isnan(beta)) || any(isinf(beta))) return;
    // Clamp initial photon power to prevent firefly contributions
    float maxBeta0 = max(max(beta.x, beta.y), max(beta.z, beta.w));
    if (maxBeta0 > 1e6f) beta *= 1e6f / maxBeta0;

    // Determine initial medium for photon based on light type
    int photonMediumIndex = -1;
    if (photonFromTriangle) {
        // Area light — photon starts in the outside medium of the triangle it left
        photonMediumIndex = photonTriangle.outsideMediumIndex;
    }

    // Trace photon through scene
    float3 origin = photonOrigin;
    float3 dir = photonDir;
    float photonEtaScale = 1.0f;

    for (uint depth = 0; depth < maxDepth; depth++) {
        raytracing::ray ray;
        ray.origin = origin;
        ray.direction = dir;
        ray.min_distance = 1e-4f;
        ray.max_distance = 1e30f;

        float2 bestAnalyticUV = float2(0.0f);
        float3 bestAnalyticN = float3(0.0f);
        float3 bestCurveTangent = float3(0.0f);

        raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
        q.reset(ray, accel, 0xFF);

        while (q.next()) {
            if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
                uint instId = q.get_candidate_instance_id();
                GPU_InstanceData inst = instanceData[instId];
                int matIdx = inst.materialIndex;
                if (matIdx >= 0) {
                    GPU_Material mat = materials[matIdx];
                    if (mat.alphaTexIndex >= 0 && mat.alphaTexIndex < 119 && (inst.vertexOffset & 0x80000000) == 0) {
                        uint primId = q.get_candidate_primitive_id();
                        float2 bary = q.get_candidate_triangle_barycentric_coord();
                        uint i0 = indices_buf[inst.indexOffset + primId * 3];
                        uint i1 = indices_buf[inst.indexOffset + primId * 3 + 1];
                        uint i2 = indices_buf[inst.indexOffset + primId * 3 + 2];
                        float2 uv0 = uvs[inst.vertexOffset + i0];
                        float2 uv1 = uvs[inst.vertexOffset + i1];
                        float2 uv2 = uvs[inst.vertexOffset + i2];
                        apply_default_triangle_uv(uv0, uv1, uv2);
                        float b_w = 1.0f - bary.x - bary.y;
                        float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                        float alphaVal = material_alpha_value(mat, textures, 119, hitUV, ray.origin + ray.direction * q.get_candidate_triangle_distance());
                        if (alpha_test_rejects(alphaVal, ray.origin, ray.direction)) continue;
                    }
                }
                q.commit_triangle_intersection();
            } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
                float tHit;
                float2 uv;
                float3 localN;
                if (analytic_intersection_eval(ray, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, ray.min_distance, q.get_committed_distance(), tHit, uv, localN)) {
                    bestAnalyticUV = uv;
                    bestAnalyticN = localN;
                    q.commit_bounding_box_intersection(tHit);
                }
            }
        }

        // --- Medium interaction for photons ---
        float photonSurfaceDist = (q.get_committed_intersection_type() != raytracing::intersection_type::none)
                                  ? q.get_committed_distance() : 1e30f;
        bool photonScatteredInMedium = false;
        if (photonMediumIndex >= 0 && uint(photonMediumIndex) < mediumSlotCount) {
            GPU_Medium medium = media[photonMediumIndex];
            float3 sigma_a = max(medium.sigma_a, float3(0.0f));
            float3 sigma_s = max(medium.sigma_s, float3(0.0f));
            float3 sigma_t = sigma_a + sigma_s;
            float4 sigma_a_spectral = sample_medium_sigma_a_coefficient_spectral(medium, pLambda,
                                                                                 rgb2specData, nullptr);
            float4 sigma_s_spectral = sample_medium_sigma_s_coefficient_spectral(medium, pLambda,
                                                                                 rgb2specData, nullptr);
            float4 sigma_t_spectral = sigma_a_spectral + sigma_s_spectral;
            if (medium.type == 1 || medium.type == 2) {
                float tMedium = photonSurfaceDist;
                float4 Tr_ratio_spectral;
                float4 scatterSigmaS;
                float4 scatterSigmaT;
                if (sppm_sample_grid_medium_event(
                        origin, dir, photonSurfaceDist, medium, sigma_t_spectral, pLambda, rgb2specData,
                        nullptr, &rng,
                        tMedium, Tr_ratio_spectral, scatterSigmaS, scatterSigmaT, majorantGridData,
                        mediumTextures)) {
                    float3 scatterP = origin + dir * tMedium;
                    float4 albedoSpectral = scatterSigmaS / max(scatterSigmaT, float4(1e-8f));
                    beta *= Tr_ratio_spectral * albedoSpectral;

                    int3 gridPos = sppm_to_grid(scatterP, gridMin, invCellSize);
                    uint cell = sppm_hash(gridPos, gridSize);
                    int nodeIdx = atomic_load_explicit((device atomic_int*)&hashGrid[cell].head, memory_order_relaxed);
                    while (nodeIdx >= 0 && nodeIdx < (int)maxNodes) {
                        int vpIdx = listNodes[nodeIdx].vpIndex;
                        GPU_SPPMVisiblePoint vp = visiblePoints[vpIdx];
                        if (vp.valid != 0) {
                            float3 diff = scatterP - vp.position;
                            float dist2 = dot(diff, diff);
                            float r2 = vp.searchRadius * vp.searchRadius;
                            if (dist2 <= r2) {
                                float4 contribSpectral;
                                if (vp.mediumIndex >= 0) {
                                    contribSpectral = beta * (1.0f / (4.0f * M_PI_F));
                                } else {
                                    GPU_Material vpMat = materials[vp.materialIndex];

                                    float3 wi_world = -dir;
                                    float3 vpTangent, vpBitangent;
                                    if (abs(vp.normal.x) > 0.9f) {
                                        vpTangent = normalize(cross(float3(0, 1, 0), vp.normal));
                                    } else {
                                        vpTangent = normalize(cross(float3(1, 0, 0), vp.normal));
                                    }
                                    vpBitangent = cross(vp.normal, vpTangent);
                                    float3 vpWiLocal = float3(
                                        dot(wi_world, vpTangent),
                                        dot(wi_world, vpBitangent),
                                        dot(wi_world, vp.normal)
                                    );
                                    float4 bsdfSpectral = evaluate_bsdf_for_sppm(
                                        vpMat, vp.wo, vpWiLocal, vp.uv, pLambda, rgb2specData, measuredBRDFData, &rng, textures);
                                    contribSpectral = beta * bsdfSpectral;
                                }
                                // PBRT SPPM stores Phi_i/tau as output RGB, not spectral lanes.
                                // Convert this pass's spectral photon contribution immediately so
                                // accumulated flux is never reinterpreted with a later wavelength packet.
                                float3 phiRGB = spectral_packet_to_rgb(vp.throughput * contribSpectral,
                                                                       vp.lambda.lambda, vp.lambda.pdf,
                                                                       rgb2specData);
                                phiRGB = clamp_max_component(phiRGB, rgb2specData);
                                atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_x, phiRGB.x);
                                atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_y, phiRGB.y);
                                atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_z, phiRGB.z);
                                atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_w, 0.0f);
                                atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].M, 1.0f);
                            }
                        }
                        nodeIdx = listNodes[nodeIdx].nextNode;
                    }

                    float cosTheta = 1.0f - 2.0f * rand_float(&rng);
                    float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
                    float phi = 2.0f * M_PI_F * rand_float(&rng);
                    origin = scatterP;
                    dir = normalize(float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta));
                    photonScatteredInMedium = true;
                } else {
                    beta *= Tr_ratio_spectral;
                }
            } else {
                float sigmaMaj0 = max(0.0f, sigma_t_spectral[0]);
                if (sigmaMaj0 > 1e-8f) {
                    float tMedium = -log(max(1e-8f, 1.0f - rand_float(&rng))) / sigmaMaj0;

                    if (tMedium < photonSurfaceDist) {
                        float3 scatterP = origin + dir * tMedium;
                        float4 Tr_spectral = exp(-sigma_t_spectral * tMedium);
                        float pAbsorb = clamp(sigma_a[0] / max(sigma_t[0], 1e-8f), 0.0f, 1.0f);
                        float pScatter = clamp(sigma_s[0] / max(sigma_t[0], 1e-8f), 0.0f, max(0.0f, 1.0f - pAbsorb));
                        if (rand_float(&rng) < pAbsorb || pScatter <= 0.0f) {
                            beta = float4(0.0f);
                            break;
                        }
                        float scatterPdf = max(1e-8f, Tr_spectral[0] * sigma_s_spectral[0]);
                        beta *= Tr_spectral * sigma_s_spectral / scatterPdf;

                        int3 gridPos = sppm_to_grid(scatterP, gridMin, invCellSize);
                        uint cell = sppm_hash(gridPos, gridSize);
                        int nodeIdx = atomic_load_explicit((device atomic_int*)&hashGrid[cell].head, memory_order_relaxed);
                        while (nodeIdx >= 0 && nodeIdx < (int)maxNodes) {
                            int vpIdx = listNodes[nodeIdx].vpIndex;
                            GPU_SPPMVisiblePoint vp = visiblePoints[vpIdx];
                            if (vp.valid != 0) {
                                float3 diff = scatterP - vp.position;
                                float dist2 = dot(diff, diff);
                                float r2 = vp.searchRadius * vp.searchRadius;
                                if (dist2 <= r2) {
                                    float4 contribSpectral;
                                    if (vp.mediumIndex >= 0) {
                                        contribSpectral = beta * (1.0f / (4.0f * M_PI_F));
                                    } else {
                                        GPU_Material vpMat = materials[vp.materialIndex];

                                        float3 wi_world = -dir;
                                        float3 vpTangent, vpBitangent;
                                        if (abs(vp.normal.x) > 0.9f) {
                                            vpTangent = normalize(cross(float3(0, 1, 0), vp.normal));
                                        } else {
                                            vpTangent = normalize(cross(float3(1, 0, 0), vp.normal));
                                        }
                                        vpBitangent = cross(vp.normal, vpTangent);
                                        float3 vpWiLocal = float3(
                                            dot(wi_world, vpTangent),
                                            dot(wi_world, vpBitangent),
                                            dot(wi_world, vp.normal)
                                        );
                                        float4 bsdfSpectral = evaluate_bsdf_for_sppm(
                                            vpMat, vp.wo, vpWiLocal, vp.uv, pLambda, rgb2specData, measuredBRDFData, &rng, textures);
                                        contribSpectral = beta * bsdfSpectral;
                                    }
                                    // Match PBRT SPPM: film.ToOutputRGB(pixel.vp.beta * Phi, lambda)
                                    // feeds RGB Phi_i, and RGB tau persists across passes.
                                    float3 phiRGB = spectral_packet_to_rgb(vp.throughput * contribSpectral,
                                                                           vp.lambda.lambda, vp.lambda.pdf,
                                                                           rgb2specData);
                                    phiRGB = clamp_max_component(phiRGB, rgb2specData);
                                    atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_x, phiRGB.x);
                                    atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_y, phiRGB.y);
                                    atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_z, phiRGB.z);
                                    atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_w, 0.0f);
                                    atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].M, 1.0f);
                                }
                            }
                            nodeIdx = listNodes[nodeIdx].nextNode;
                        }

                        float cosTheta = 1.0f - 2.0f * rand_float(&rng);
                        float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
                        float phi = 2.0f * M_PI_F * rand_float(&rng);
                        origin = scatterP;
                        dir = normalize(float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta));
                        photonScatteredInMedium = true;
                    } else {
                        float4 TrSpectral = exp(-sigma_t_spectral * photonSurfaceDist);
                        beta *= TrSpectral / max(TrSpectral[0], 1e-8f);
                    }
                } else {
                    // The first wavelength is not attenuated here; the others still are.
                    beta *= exp(-sigma_t_spectral * photonSurfaceDist);
                }
            }
        }

        if (photonScatteredInMedium) {
            // Russian roulette after medium scatter
            if (depth >= 3) {
                float maxBeta = max(max(beta.x, beta.y), max(beta.z, beta.w));
                float pSurvive = clamp(maxBeta * photonEtaScale, 0.05f, 1.0f);
                if (rand_float(&rng) > pSurvive) break;
                beta /= pSurvive;
            }
            if (any(isnan(beta)) || any(isinf(beta)) || max(max(beta.x, beta.y), max(beta.z, beta.w)) > 1e10f) break;
            continue; // next bounce iteration
        }

        if (q.get_committed_intersection_type() == raytracing::intersection_type::none) break;

        uint instId = q.get_committed_user_instance_id();
        GPU_InstanceData inst = instanceData[instId];
        int matIdx = inst.materialIndex;
        if (matIdx < 0) break;

        float hitDist = q.get_committed_distance();
        float3 hitP = origin + dir * hitDist;
        float3 hitN;
        float2 hitUV = float2(0.0f);
        float3 normalP0 = hitP;
        float3 normalP1 = hitP + float3(1.0f, 0.0f, 0.0f);
        float3 normalP2 = hitP + float3(0.0f, 1.0f, 0.0f);
        float2 normalUV0 = float2(0.0f, 0.0f);
        float2 normalUV1 = float2(1.0f, 0.0f);
        float2 normalUV2 = float2(0.0f, 1.0f);
        bool hasNormalFrame = false;

        if (q.get_committed_intersection_type() == raytracing::intersection_type::triangle) {
            float2 bary = q.get_committed_triangle_barycentric_coord();
            uint primId = q.get_committed_primitive_id();
            if ((inst.vertexOffset & 0x80000000) == 0) {
                uint i0 = indices_buf[inst.indexOffset + primId * 3];
                uint i1 = indices_buf[inst.indexOffset + primId * 3 + 1];
                uint i2 = indices_buf[inst.indexOffset + primId * 3 + 2];
                float3 p0 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i0], 1.0f)).xyz;
                float3 p1 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i1], 1.0f)).xyz;
                float3 p2 = (inst.objectToWorld * float4(vertices[inst.vertexOffset + i2], 1.0f)).xyz;
                normalP0 = p0;
                normalP1 = p1;
                normalP2 = p2;
                float b_w = 1.0f - bary.x - bary.y;
                float3 n0 = normals[inst.vertexOffset + i0];
                float3 n1 = normals[inst.vertexOffset + i1];
                float3 n2 = normals[inst.vertexOffset + i2];
                float3 nObj = b_w * n0 + bary.x * n1 + bary.y * n2;
                if (length(nObj) > 1e-6f) {
                    nObj = normalize(nObj);
                } else {
                    float3 lp0 = float3(vertices[inst.vertexOffset + i0]);
                    float3 lp1 = float3(vertices[inst.vertexOffset + i1]);
                    float3 lp2 = float3(vertices[inst.vertexOffset + i2]);
                    float3 cp = cross(lp1 - lp0, lp2 - lp0);
                    nObj = dot(cp, cp) > 0.0f ? normalize(cp) : float3(0.0f, 1.0f, 0.0f);
                }
                hitN = transform_instance_normal(inst, nObj);
                float2 uv0 = uvs[inst.vertexOffset + i0];
                float2 uv1 = uvs[inst.vertexOffset + i1];
                float2 uv2 = uvs[inst.vertexOffset + i2];
                apply_default_triangle_uv(uv0, uv1, uv2);
                normalUV0 = uv0;
                normalUV1 = uv1;
                normalUV2 = uv2;
                hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                hasNormalFrame = true;
            } else {
                hitN = bestAnalyticN;
                hitUV = bestAnalyticUV;
            }
        } else {
            hitN = bestAnalyticN;
            hitUV = bestAnalyticUV;
        }

        GPU_Material mat;
        resolve_mix_material_sppm(matIdx, tid, iterationIndex + depth * 31337, hitUV, hitP, materials, textures, mat);

        // Flip normal to face ray — but NOT for dielectrics (need entering/exiting info)
        bool isGlassPhoton = (mat.type == 2 || mat.type == 5);
        if (!isGlassPhoton && dot(hitN, -dir) < 0.0f) hitN = -hitN;
        float3 geomN = hitN;
        if (hasNormalFrame) {
            hitN = material_shading_normal_sppm(mat, hitUV, normalP0, normalP1, normalP2,
                                                normalUV0, normalUV1, normalUV2, hitN, geomN, textures);
            if (!isGlassPhoton && dot(hitN, -dir) < 0.0f) hitN = -hitN;
        }

        // Build local frame at hit point
        float3 tangent, bitangent;
        if (abs(hitN.x) > 0.9f) {
            tangent = normalize(cross(float3(0, 1, 0), hitN));
        } else {
            tangent = normalize(cross(float3(1, 0, 0), hitN));
        }
        bitangent = cross(hitN, tangent);

        // At non-specular surfaces, contribute to nearby visible points
        // Skip depth 0 (direct lighting) — handled by camera pass NEE to avoid double-counting
        // Single cell lookup — VPs already inserted into all relevant cells by build kernel
        if (depth > 0) {
            int3 gridPos = sppm_to_grid(hitP, gridMin, invCellSize);
            uint cell = sppm_hash(gridPos, gridSize);
            int nodeIdx = atomic_load_explicit((device atomic_int*)&hashGrid[cell].head, memory_order_relaxed);

            while (nodeIdx >= 0 && nodeIdx < (int)maxNodes) {
                int vpIdx = listNodes[nodeIdx].vpIndex;
                GPU_SPPMVisiblePoint vp = visiblePoints[vpIdx];
                if (vp.valid != 0) {
                    float3 diff = hitP - vp.position;
                    float dist2 = dot(diff, diff);
                    float r2 = vp.searchRadius * vp.searchRadius;
                    if (dist2 <= r2) {
                        float4 contribSpectral;
                        if (vp.mediumIndex >= 0) {
                            // Volumetric VP: isotropic phase function = 1/(4pi)
                            contribSpectral = beta * (1.0f / (4.0f * M_PI_F));
                        } else {
                            // Evaluate BSDF at visible point for this photon direction
                            GPU_Material vpMat = materials[vp.materialIndex];

                            float3 wi_world = -dir;
                            // Use the visible point's own local frame
                            float3 vpTangent, vpBitangent;
                            if (abs(vp.normal.x) > 0.9f) {
                                vpTangent = normalize(cross(float3(0, 1, 0), vp.normal));
                            } else {
                                vpTangent = normalize(cross(float3(1, 0, 0), vp.normal));
                            }
                            vpBitangent = cross(vp.normal, vpTangent);
                            float3 vpWiLocal = float3(
                                dot(wi_world, vpTangent),
                                dot(wi_world, vpBitangent),
                                dot(wi_world, vp.normal)
                            );
                            float4 bsdfSpectral = evaluate_bsdf_for_sppm(
                                vpMat, vp.wo, vpWiLocal, vp.uv, pLambda, rgb2specData, measuredBRDFData, &rng, textures);
                            contribSpectral = beta * bsdfSpectral;
                        }
                        // Atomically accumulate RGB Phi_i, matching PBRT's SPPMIntegrator.
                        float3 phiRGB = spectral_packet_to_rgb(vp.throughput * contribSpectral,
                                                               vp.lambda.lambda, vp.lambda.pdf,
                                                               rgb2specData);
                        phiRGB = clamp_max_component(phiRGB, rgb2specData);
                        atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_x, phiRGB.x);
                        atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_y, phiRGB.y);
                        atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_z, phiRGB.z);
                        atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].phi_w, 0.0f);
                        atomicAddFloat((device atomic_uint*)&visiblePoints[vpIdx].M, 1.0f);
                    }
                }
                nodeIdx = listNodes[nodeIdx].nextNode;
            }
        }

        // Scatter photon — sample BSDF for new direction
        float3 wo_local = float3(dot(-dir, tangent), dot(-dir, bitangent), dot(-dir, hitN));
        float4 f_over_pdf;
        float pdf;
        bool isSpec;
        float3 wi_local = sample_bsdf_for_photon(
            mat, wo_local, hitUV, pLambda, rgb2specData, measuredBRDFData, f_over_pdf, pdf, isSpec, true, &rng, textures);
        if (pdf < 1e-8f) break;

        float4 betaBeforeScatter = beta;

        // Update photon power
        beta *= f_over_pdf;

        // Track etaScale for glass refraction (compensate 1/eta^2 in RR)
        if (isSpec && mat.type == 2) {
            // f_over_pdf.x is 1.0 for reflection/TIR, 1/(eta^2) for refraction
            float fop = max(1e-8f, f_over_pdf.x);
            photonEtaScale /= fop; // *= eta^2 for refraction, *= 1 for reflection
        }

        // Update medium index at glass/interface boundaries
        if (mat.type == 2 || mat.type == 5) {
            bool transmitted = (wi_local.z * wo_local.z < 0.0f);
            if (transmitted) {
                bool entering = (wo_local.z > 0.0f);
                photonMediumIndex = entering ? inst.insideMediumIndex : inst.outsideMediumIndex;
            }
        }

        // Match PBRT SPPM photon roulette: compare the new throughput to the
        // previous one and only rescale when the sampled BSDF reduced it.
        float oldMaxBeta = max(max(betaBeforeScatter.x, betaBeforeScatter.y),
                               max(betaBeforeScatter.z, betaBeforeScatter.w));
        float newMaxBeta = max(max(beta.x, beta.y), max(beta.z, beta.w));
        if (oldMaxBeta > 1e-8f) {
            float qTerminate = max(0.0f, 1.0f - newMaxBeta / oldMaxBeta);
            if (rand_float(&rng) < qTerminate) break;
            beta /= max(1.0f - qTerminate, 1e-8f);
        }

        // Sanity check
        if (any(isnan(beta)) || any(isinf(beta)) || max(max(beta.x, beta.y), max(beta.z, beta.w)) > 1e10f) break;

        // Transform wi back to world
        float3 wi_world = wi_local.x * tangent + wi_local.y * bitangent + wi_local.z * hitN;
        origin = spawn_surface_ray_origin(hitP, geomN, hitN, wi_world);
        dir = normalize(wi_world);
    }
}

// Kernel 4: Update statistics — progressive radius shrinkage
kernel void sppm_update_statistics(
    device GPU_SPPMVisiblePoint *visiblePoints  [[buffer(0)]],
    constant uint &nPixels                       [[buffer(1)]],
    constant float &alpha                        [[buffer(2)]],
    uint tid [[thread_position_in_grid]]
) {
    if (tid >= nPixels) return;
    if (visiblePoints[tid].valid == 0) return;

    float M = visiblePoints[tid].M;
    if (M <= 0.0f) return;

    float N = visiblePoints[tid].N;
    float r = visiblePoints[tid].searchRadius;
    float4 tau = visiblePoints[tid].tau;
    float4 phi = float4(
        visiblePoints[tid].phi_x,
        visiblePoints[tid].phi_y,
        visiblePoints[tid].phi_z,
        visiblePoints[tid].phi_w
    );

    // Progressive photon mapping radius reduction
    float newN = N + alpha * M;
    float ratio = newN / (N + M);
    float newR = r * sqrt(ratio);

    // Rescale accumulated flux
    float4 newTau = (tau + phi) * ratio;

    visiblePoints[tid].N = newN;
    visiblePoints[tid].searchRadius = newR;
    visiblePoints[tid].tau = newTau;

    // M and phi are reset at the start of each iteration by the camera pass kernel,
    // so no need to reset here. Leaving them allows CPU-side diagnostics to read M.
}

// Kernel 5: Write to film — convert accumulated flux to pixel colors
kernel void sppm_write_film(
    device GPU_SPPMVisiblePoint *visiblePoints  [[buffer(0)]],
    device GPU_FilmPixel *pixels                [[buffer(1)]],
    constant uint2 &resolution                  [[buffer(2)]],
    constant uint &totalPhotonsEmitted          [[buffer(3)]],
    device const float *rgb2specData            [[buffer(4)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.y) return;
    uint pixelIndex = id.y * resolution.x + id.x;

    float r = visiblePoints[pixelIndex].searchRadius;
    float4 tau = visiblePoints[pixelIndex].tau;
    bool isVolumetric = visiblePoints[pixelIndex].mediumIndex >= 0;

    float kernelMeasure = isVolumetric ? ((4.0f / 3.0f) * M_PI_F * r * r * r) : (M_PI_F * r * r);
    float denom = kernelMeasure * max(float(totalPhotonsEmitted), 1.0f);

    float3 pixel = tau.xyz / denom;

    // Accumulate (not replace) — direct lighting from camera pass is already in pixels
    pixels[pixelIndex].color += float4(pixel, 0.0f);
}
