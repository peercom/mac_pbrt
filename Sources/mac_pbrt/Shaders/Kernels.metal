#include <metal_stdlib>
#include "ShaderTypes.h"
#include "CIETables.metalh"

using namespace metal;

// Verify struct sizes match between Metal and Swift
static_assert(sizeof(GPU_Intersection) == 64, "GPU_Intersection size mismatch");
static_assert(sizeof(GPU_Material) == 368, "GPU_Material size mismatch");

inline bool instance_swaps_handedness(GPU_InstanceData inst) {
    float3 c0 = inst.objectToWorld[0].xyz;
    float3 c1 = inst.objectToWorld[1].xyz;
    float3 c2 = inst.objectToWorld[2].xyz;
    return dot(c0, cross(c1, c2)) < 0.0f;
}

inline float4 sample_texture_wrap(texture2d<float> tex, float2 uv, int wrapMode) {
    constexpr sampler repeatSampler(coord::normalized, filter::linear, address::repeat);
    constexpr sampler blackSampler(coord::normalized, filter::linear, address::clamp_to_zero);
    constexpr sampler clampSampler(coord::normalized, filter::linear, address::clamp_to_edge);
    constexpr sampler nearestRepeatSampler(coord::normalized, filter::nearest, address::repeat);
    constexpr sampler nearestBlackSampler(coord::normalized, filter::nearest, address::clamp_to_zero);
    constexpr sampler nearestClampSampler(coord::normalized, filter::nearest, address::clamp_to_edge);
    int wrap = wrapMode & 3;
    bool nearest = (wrapMode & 4) != 0;
    if (nearest) {
        if (wrap == 1) {
            return tex.sample(nearestBlackSampler, uv);
        }
        if (wrap == 2) {
            return tex.sample(nearestClampSampler, uv);
        }
        return tex.sample(nearestRepeatSampler, uv);
    }
    if (wrap == 1) {
        return tex.sample(blackSampler, uv);
    }
    if (wrap == 2) {
        return tex.sample(clampSampler, uv);
    }
    return tex.sample(repeatSampler, uv);
}

inline float3 sample_environment_map_nearest(texture2d<float> envMap, float2 uv) {
    constexpr sampler envSampler(coord::normalized, filter::nearest, address::clamp_to_edge);
    return envMap.sample(envSampler, uv).xyz;
}

inline float2 spherical_texture_uv(float3 p) {
    float len2 = dot(p, p);
    if (len2 <= 1e-20f) return float2(0.0f);
    float3 v = normalize(p);
    float theta = acos(clamp(v.z, -1.0f, 1.0f));
    float phi = atan2(v.y, v.x);
    if (phi < 0.0f) phi += 2.0f * M_PI_F;
    return float2(theta / M_PI_F, phi / (2.0f * M_PI_F));
}

inline float2 cylindrical_texture_uv(float3 p) {
    float s = (M_PI_F + atan2(p.y, p.x)) / (2.0f * M_PI_F);
    return float2(s, p.z);
}

inline float2 material_texture_uv(GPU_Material mat, float2 uv, float3 pRender) {
    if (mat.texMappingType == 1) {
        float3 pTex = (mat.textureFromRender * float4(pRender, 1.0f)).xyz;
        return spherical_texture_uv(pTex);
    }
    if (mat.texMappingType == 2) {
        float3 pTex = (mat.textureFromRender * float4(pRender, 1.0f)).xyz;
        return cylindrical_texture_uv(pTex);
    }
    if (mat.texMappingType == 3) {
        float3 pTex = (mat.textureFromRender * float4(pRender, 1.0f)).xyz;
        return float2(dot(pTex, mat.planarS.xyz) + mat.planarS.w,
                      dot(pTex, mat.planarT.xyz) + mat.planarT.w);
    }
    return uv * float2(mat.texUScale, mat.texVScale) + float2(mat.texUOffset, mat.texVOffset);
}

inline float2 material_texture_uv(GPU_Material mat, float2 uv) {
    return uv * float2(mat.texUScale, mat.texVScale) + float2(mat.texUOffset, mat.texVOffset);
}

inline float2 texture_uv_transform(float2 uv, float4 transform) {
    return uv * transform.xy + transform.zw;
}

inline float mix_material_amount(GPU_Material mat, float2 uv,
                                 array<texture2d<float>, 127> textures) {
    float amount = mat.roughness.x;
    int amountTexIndex = as_type<int>(mat.sigmaA.x);
    if (amountTexIndex >= 0 && amountTexIndex < 127) {
        float2 scaledUV = material_texture_uv(mat, uv);
        amount = sample_texture_wrap(textures[amountTexIndex], scaledUV, mat.albedoWrapMode).r * mat.texScaleR;
    }
    return clamp(amount, 0.0f, 1.0f);
}

inline float mix_material_amount_sppm(GPU_Material mat, float2 uv,
                                      array<texture2d<float>, 119> textures) {
    float amount = mat.roughness.x;
    int amountTexIndex = as_type<int>(mat.sigmaA.x);
    if (amountTexIndex >= 0 && amountTexIndex < 119) {
        float2 scaledUV = material_texture_uv(mat, uv);
        amount = sample_texture_wrap(textures[amountTexIndex], scaledUV, mat.albedoWrapMode).r * mat.texScaleR;
    }
    return clamp(amount, 0.0f, 1.0f);
}

// Resolve mix materials (type 9) by deterministic probabilistic selection.
// Uses a hash of (pixelIndex, sampleIndex, materialIndex) to pick sub-material.
// Returns the resolved (non-mix) material index and writes the resolved GPU_Material to outMat.
inline int resolve_mix_material(int startMatIdx, uint pixelIndex, uint sampleIdx,
                                float2 uv, device GPU_Material *materials,
                                array<texture2d<float>, 127> textures,
                                thread GPU_Material &outMat) {
    int resolvedMatIdx = startMatIdx;
    GPU_Material mat = materials[resolvedMatIdx];
    while (mat.type == 9) {
        int sub1 = mat.albedoTexIndex;
        int sub2 = mat.bumpTexIndex;
        float amount = mix_material_amount(mat, uv, textures);
        uint h = (pixelIndex * 2654435761u) ^ (sampleIdx * 2246822519u)
               ^ (uint(resolvedMatIdx) * 3266489917u);
        float r = float(h & 0xFFFFu) / 65535.0f;
        resolvedMatIdx = (r < amount) ? sub2 : sub1;
        mat = materials[resolvedMatIdx];
    }
    outMat = mat;
    return resolvedMatIdx;
}

inline int resolve_mix_material_sppm(int startMatIdx, uint pixelIndex, uint sampleIdx,
                                     float2 uv, device GPU_Material *materials,
                                     array<texture2d<float>, 119> textures,
                                     thread GPU_Material &outMat) {
    int resolvedMatIdx = startMatIdx;
    GPU_Material mat = materials[resolvedMatIdx];
    while (mat.type == 9) {
        int sub1 = mat.albedoTexIndex;
        int sub2 = mat.bumpTexIndex;
        float amount = mix_material_amount_sppm(mat, uv, textures);
        uint h = (pixelIndex * 2654435761u) ^ (sampleIdx * 2246822519u)
               ^ (uint(resolvedMatIdx) * 3266489917u);
        float r = float(h & 0xFFFFu) / 65535.0f;
        resolvedMatIdx = (r < amount) ? sub2 : sub1;
        mat = materials[resolvedMatIdx];
    }
    outMat = mat;
    return resolvedMatIdx;
}

inline float sqr(float x) { return x * x; }
inline float cosTheta(float3 w) { return w.z; }
inline float cos2Theta(float3 w) { return w.z * w.z; }
inline float absCosTheta(float3 w) { return abs(w.z); }
inline float sin2Theta(float3 w) { return max(0.0f, 1.0f - cos2Theta(w)); }
inline float sinTheta(float3 w) { return sqrt(sin2Theta(w)); }
inline float tanTheta(float3 w) { return sinTheta(w) / cosTheta(w); }
inline float tan2Theta(float3 w) { return sin2Theta(w) / cos2Theta(w); }
inline uint FloatToBits(float f) {
    return as_type<uint>(f);
}


inline float cosPhi(float3 w) {
    float sint = sinTheta(w);
    return (sint == 0.0f) ? 1.0f : clamp(w.x / sint, -1.0f, 1.0f);
}
inline float sinPhi(float3 w) {
    float sint = sinTheta(w);
    return (sint == 0.0f) ? 0.0f : clamp(w.y / sint, -1.0f, 1.0f);
}

inline float gaussian_wavelength(float lambda, float mean, float sigma) {
    float d = (lambda - mean) / max(sigma, 1e-3f);
    return exp(-0.5f * d * d);
}

inline float3 wavelength_to_rgb_basis(float lambda) {
    float r = gaussian_wavelength(lambda, 610.0f, 35.0f);
    float g = gaussian_wavelength(lambda, 545.0f, 30.0f);
    float b = gaussian_wavelength(lambda, 460.0f, 25.0f);
    return float3(r, g, b);
}

inline float sample_rgb_spectrum(float3 rgb, float lambda) {
    float3 basis = wavelength_to_rgb_basis(lambda);
    float m = max(1e-6f, max(basis.x, max(basis.y, basis.z)));
    return max(0.0f, dot(rgb, basis / m));
}

inline float rgb2spec_coeff_at(device const float *coeff, int maxc, int z, int y, int x, int i) {
    constexpr int res = 64;
    int idx = (((((maxc * res + z) * res + y) * res + x) * 3) + i);
    return coeff[idx];
}

inline int rgb2spec_find_z_interval(float z, device const float *scale) {
    constexpr int res = 64;
    int lo = 0;
    int hi = res - 1;
    while (hi - lo > 1) {
        int mid = (lo + hi) >> 1;
        if (scale[mid] < z) lo = mid;
        else hi = mid;
    }
    return clamp(lo, 0, res - 2);
}

inline float sigmoid_spectrum_runtime(float x) {
    if (isinf(x)) return x > 0.0f ? 1.0f : 0.0f;
    return 0.5f + x / (2.0f * sqrt(1.0f + x * x));
}

inline float sample_rgb_sigmoid_polynomial_runtime(float3 rgb01,
                                                   float lambda,
                                                   device const float *rgb2specData) {
    device const float *rgb2specScale = rgb2specData;
    device const float *rgb2specCoeff = rgb2specData + 64;
    if (max(rgb01.x, max(rgb01.y, rgb01.z)) <= 0.0f) return 0.0f;

    float c0, c1, c2;
    if (abs(rgb01.x - rgb01.y) < 1e-6f && abs(rgb01.y - rgb01.z) < 1e-6f) {
        float v = clamp(rgb01.x, 0.0f, 1.0f);
        float denom = sqrt(max(0.0f, v * (1.0f - v)));
        c0 = 0.0f;
        c1 = 0.0f;
        c2 = (denom > 0.0f) ? ((v - 0.5f) / denom) : ((v >= 0.5f) ? INFINITY : -INFINITY);
    } else {
        constexpr int res = 64;
        int maxc = (rgb01.x > rgb01.y) ? ((rgb01.x > rgb01.z) ? 0 : 2) : ((rgb01.y > rgb01.z) ? 1 : 2);
        float z = rgb01[maxc];
        float x = rgb01[(maxc + 1) % 3] * float(res - 1) / max(z, 1e-8f);
        float y = rgb01[(maxc + 2) % 3] * float(res - 1) / max(z, 1e-8f);

        int xi = min(int(x), res - 2);
        int yi = min(int(y), res - 2);
        int zi = rgb2spec_find_z_interval(z, rgb2specScale);
        float dx = x - float(xi);
        float dy = y - float(yi);
        float z0 = rgb2specScale[zi];
        float z1 = rgb2specScale[zi + 1];
        float dz = (z - z0) / max(1e-8f, z1 - z0);

        float cc[3];
        for (int i = 0; i < 3; ++i) {
            float c000 = rgb2spec_coeff_at(rgb2specCoeff, maxc, zi + 0, yi + 0, xi + 0, i);
            float c100 = rgb2spec_coeff_at(rgb2specCoeff, maxc, zi + 0, yi + 0, xi + 1, i);
            float c010 = rgb2spec_coeff_at(rgb2specCoeff, maxc, zi + 0, yi + 1, xi + 0, i);
            float c110 = rgb2spec_coeff_at(rgb2specCoeff, maxc, zi + 0, yi + 1, xi + 1, i);
            float c001 = rgb2spec_coeff_at(rgb2specCoeff, maxc, zi + 1, yi + 0, xi + 0, i);
            float c101 = rgb2spec_coeff_at(rgb2specCoeff, maxc, zi + 1, yi + 0, xi + 1, i);
            float c011 = rgb2spec_coeff_at(rgb2specCoeff, maxc, zi + 1, yi + 1, xi + 0, i);
            float c111 = rgb2spec_coeff_at(rgb2specCoeff, maxc, zi + 1, yi + 1, xi + 1, i);

            float c00 = mix(c000, c100, dx);
            float c10 = mix(c010, c110, dx);
            float c01 = mix(c001, c101, dx);
            float c11 = mix(c011, c111, dx);
            float c0i = mix(c00, c10, dy);
            float c1i = mix(c01, c11, dy);
            cc[i] = mix(c0i, c1i, dz);
        }
        c0 = cc[0];
        c1 = cc[1];
        c2 = cc[2];
    }

    float poly = fma(c0, lambda * lambda, fma(c1, lambda, c2));
    return max(0.0f, sigmoid_spectrum_runtime(poly));
}

inline float sample_rgb_albedo_spectrum_runtime(float3 rgbIn,
                                                float lambda,
                                                device const float *rgb2specData) {
    float3 rgb01 = clamp(max(rgbIn, float3(0.0f)), 0.0f, 1.0f);
    return sample_rgb_sigmoid_polynomial_runtime(rgb01, lambda, rgb2specData);
}

inline float sample_rgb_unbounded_spectrum_runtime(float3 rgbIn,
                                                   float lambda,
                                                   device const float *rgb2specData) {
    float3 rgbPos = max(rgbIn, float3(0.0f));
    float m = max(rgbPos.x, max(rgbPos.y, rgbPos.z));
    if (m <= 0.0f) return 0.0f;
    float scale = 2.0f * m; // PBRT RGBUnboundedSpectrum
    float3 rgb01 = rgbPos / max(1e-8f, scale);
    float s = sample_rgb_sigmoid_polynomial_runtime(rgb01, lambda, rgb2specData);
    return scale * s;
}

inline float sample_piecewise_linear_spectrum(
    float lambda,
    constant float *values,
    int sampleCount,
    float lambdaMin,
    float lambdaMax) {
    if (lambda <= lambdaMin) return values[0];
    if (lambda >= lambdaMax) return values[sampleCount - 1];

    float delta = (lambdaMax - lambdaMin) / float(sampleCount - 1);
    float x = (lambda - lambdaMin) / delta;
    int i0 = clamp(int(floor(x)), 0, sampleCount - 2);
    int i1 = i0 + 1;
    float t = x - float(i0);
    return mix(values[i0], values[i1], t);
}

inline float sample_rgb_illuminant_spectrum_runtime(float3 rgbIn,
                                                    float lambda,
                                                    device const float *rgb2specData) {
    float3 rgbPos = max(rgbIn, float3(0.0f));
    float m = max(rgbPos.x, max(rgbPos.y, rgbPos.z));
    if (m <= 0.0f) return 0.0f;
    float scale = 2.0f * m;
    float3 rgb01 = rgbPos / max(1e-8f, scale);
    float s = sample_rgb_sigmoid_polynomial_runtime(rgb01, lambda, rgb2specData);
    float illuminant_s = sample_piecewise_linear_spectrum(
        lambda, CIE_Illum_D6500, kCIEIllumD6500SampleCount, kCIEIllumD6500LambdaMin, kCIEIllumD6500LambdaMax);
    return scale * s * illuminant_s;
}


inline float sample_rgb_spectrum_runtime(float3 rgbIn,
                                         float lambda,
                                         device const float *rgb2specData) {
    // Default behavior remains PBRT-like albedo semantics.
    return sample_rgb_albedo_spectrum_runtime(rgbIn, lambda, rgb2specData);
}

inline float4 sample_rgb_illuminant_spectrum_runtime(float3 rgbIn, float4 lambda, device const float *data) {
    return float4(
        sample_rgb_illuminant_spectrum_runtime(rgbIn, lambda.x, data),
        sample_rgb_illuminant_spectrum_runtime(rgbIn, lambda.y, data),
        sample_rgb_illuminant_spectrum_runtime(rgbIn, lambda.z, data),
        sample_rgb_illuminant_spectrum_runtime(rgbIn, lambda.w, data)
    );
}

inline float4 sample_rgb_unbounded_spectrum_runtime(float3 rgbIn, float4 lambda, device const float *data) {
    return float4(
        sample_rgb_unbounded_spectrum_runtime(rgbIn, lambda.x, data),
        sample_rgb_unbounded_spectrum_runtime(rgbIn, lambda.y, data),
        sample_rgb_unbounded_spectrum_runtime(rgbIn, lambda.z, data),
        sample_rgb_unbounded_spectrum_runtime(rgbIn, lambda.w, data)
    );
}

inline float4 sample_rgb_spectrum_runtime(float3 rgbIn, float4 lambda, device const float *data) {
    return float4(
        sample_rgb_spectrum_runtime(rgbIn, lambda.x, data),
        sample_rgb_spectrum_runtime(rgbIn, lambda.y, data),
        sample_rgb_spectrum_runtime(rgbIn, lambda.z, data),
        sample_rgb_spectrum_runtime(rgbIn, lambda.w, data)
    );
}

#define RGB2SPEC_SCALE_COUNT 64
#define RGB2SPEC_COEFF_COUNT (3 * 64 * 64 * 64 * 3)
#define SENSOR_PARAM_BASE (RGB2SPEC_SCALE_COUNT + RGB2SPEC_COEFF_COUNT)
#define SENSOR_MODE_OFFSET 10
#define SENSOR_LAMBDA_MIN_OFFSET 11
#define SENSOR_LAMBDA_MAX_OFFSET 12
#define SENSOR_SAMPLE_COUNT_OFFSET 13
#define SENSOR_MAX_COMPONENT_OFFSET 14
#define SENSOR_CURVE_BASE_OFFSET 16

inline float cie_table_sample(constant float *table, float lambda) {
    if (lambda <= kCIELambdaMin) return table[0];
    if (lambda >= kCIELambdaMax) return table[kCIESampleCount - 1];

    float x = lambda - kCIELambdaMin; // 1nm table spacing
    int i0 = clamp(int(floor(x)), 0, kCIESampleCount - 2);
    int i1 = i0 + 1;
    float t = x - float(i0);
    return mix(table[i0], table[i1], t);
}

inline float sample_sensor_curve_runtime(device const float *rgb2specData,
                                         int channel,
                                         float lambda) {
    float mode = rgb2specData[SENSOR_PARAM_BASE + SENSOR_MODE_OFFSET];
    if (mode < 0.5f) {
        if (channel == 0) return cie_table_sample(CIE_X, lambda);
        if (channel == 1) return cie_table_sample(CIE_Y, lambda);
        return cie_table_sample(CIE_Z, lambda);
    }

    float lambdaMin = rgb2specData[SENSOR_PARAM_BASE + SENSOR_LAMBDA_MIN_OFFSET];
    float lambdaMax = rgb2specData[SENSOR_PARAM_BASE + SENSOR_LAMBDA_MAX_OFFSET];
    int sampleCount = max(2, (int)rgb2specData[SENSOR_PARAM_BASE + SENSOR_SAMPLE_COUNT_OFFSET]);
    float l = clamp(lambda, lambdaMin, lambdaMax);
    float x = (l - lambdaMin) * (float(sampleCount - 1) / max(1e-6f, lambdaMax - lambdaMin));
    int i0 = clamp((int)floor(x), 0, sampleCount - 2);
    int i1 = i0 + 1;
    float t = x - float(i0);

    int channelBase = SENSOR_PARAM_BASE + SENSOR_CURVE_BASE_OFFSET + channel * sampleCount;
    float v0 = rgb2specData[channelBase + i0];
    float v1 = rgb2specData[channelBase + i1];
    return mix(v0, v1, t);
}

inline float visible_wavelengths_pdf(float lambda) {
    if (lambda < 360.0f || lambda > 830.0f) return 0.0f;
    float x = 0.0072f * (lambda - 538.0f);
    float c = cosh(x);
    return 0.0039398042f / max(1e-8f, c * c);
}

inline float sample_visible_wavelength(float u) {
    float uc = clamp(u, 1e-6f, 1.0f - 1e-6f);
    return 538.0f - 138.888889f * atanh(0.85691062f - 1.82750197f * uc);
}

struct GPU_SceneLaunch {
    float4 bounds;
    uint rngSeed;
    uint renderOptions;
    uint pad1;
    uint pad2;
};

constant uint GPU_RENDER_OPTION_DISABLE_PIXEL_JITTER = 1u;
constant uint GPU_RENDER_OPTION_DISABLE_WAVELENGTH_JITTER = 2u;
constant uint GPU_RENDER_OPTION_REGULARIZE_PATH_BSDFS = 4u;
constant uint GPU_RENDER_OPTION_LIGHT_SAMPLER_SHIFT = 3u;
constant uint GPU_RENDER_OPTION_LIGHT_SAMPLER_MASK = 3u;
constant uint GPU_LIGHT_SAMPLER_UNIFORM = 1u;
constant uint GPU_LIGHT_SAMPLER_POWER = 2u;

inline GPU_SampledWavelengths sample_visible_wavelength_packet(float base) {
    GPU_SampledWavelengths wav;
    wav.lambda = float4(
        sample_visible_wavelength(fract(base + 0.00f)),
        sample_visible_wavelength(fract(base + 0.25f)),
        sample_visible_wavelength(fract(base + 0.50f)),
        sample_visible_wavelength(fract(base + 0.75f))
    );
    wav.pdf = float4(
        max(1e-8f, visible_wavelengths_pdf(wav.lambda.x)),
        max(1e-8f, visible_wavelengths_pdf(wav.lambda.y)),
        max(1e-8f, visible_wavelengths_pdf(wav.lambda.z)),
        max(1e-8f, visible_wavelengths_pdf(wav.lambda.w))
    );
    return wav;
}

inline GPU_SampledWavelengths sample_sppm_iteration_wavelengths(uint iterationIndex, uint rngSeed, uint renderOptions) {
    float seedOffset = fract(float(rngSeed) * 0.61803398875f);
    float base = ((renderOptions & GPU_RENDER_OPTION_DISABLE_WAVELENGTH_JITTER) != 0u)
        ? 0.5f
        : fract((float(iterationIndex) + 0.5f) * 0.7548776662466927f + seedOffset);
    return sample_visible_wavelength_packet(base);
}

inline float3 spectral_packet_to_sensor_rgb(float4 L,
                                            float4 lambda,
                                            float4 lambdaPDF,
                                            device const float *rgb2specData) {
    // PBRT PixelSensor::ToSensorRGB equivalent for default "cie1931" sensor:
    // sensor curves are X/Y/Z and imagingRatio defaults to 1.
    // When secondary wavelengths are terminated (PDF=0), skip them — matches pbrt-v4.
    float X = 0.0f, Y = 0.0f, Z = 0.0f;
    float v0 = (lambdaPDF.x > 0.0f) ? L.x / lambdaPDF.x : 0.0f;
    float v1 = (lambdaPDF.y > 0.0f) ? L.y / lambdaPDF.y : 0.0f;
    float v2 = (lambdaPDF.z > 0.0f) ? L.z / lambdaPDF.z : 0.0f;
    float v3 = (lambdaPDF.w > 0.0f) ? L.w / lambdaPDF.w : 0.0f;
    X += v0 * sample_sensor_curve_runtime(rgb2specData, 0, lambda.x);
    Y += v0 * sample_sensor_curve_runtime(rgb2specData, 1, lambda.x);
    Z += v0 * sample_sensor_curve_runtime(rgb2specData, 2, lambda.x);
    X += v1 * sample_sensor_curve_runtime(rgb2specData, 0, lambda.y);
    Y += v1 * sample_sensor_curve_runtime(rgb2specData, 1, lambda.y);
    Z += v1 * sample_sensor_curve_runtime(rgb2specData, 2, lambda.y);
    X += v2 * sample_sensor_curve_runtime(rgb2specData, 0, lambda.z);
    Y += v2 * sample_sensor_curve_runtime(rgb2specData, 1, lambda.z);
    Z += v2 * sample_sensor_curve_runtime(rgb2specData, 2, lambda.z);
    X += v3 * sample_sensor_curve_runtime(rgb2specData, 0, lambda.w);
    Y += v3 * sample_sensor_curve_runtime(rgb2specData, 1, lambda.w);
    Z += v3 * sample_sensor_curve_runtime(rgb2specData, 2, lambda.w);

    // PBRT PixelSensor::ToSensorRGB: average over sampled wavelengths and apply imagingRatio.
    float imagingRatio = 1.0f;
    if (rgb2specData) imagingRatio = max(1e-6f, rgb2specData[SENSOR_PARAM_BASE + 0]);
    float3 sensorRGB = float3(X, Y, Z) * (imagingRatio * 0.25f);
    // Note: maxComponentValue clamping moved to pixel accumulation sites.
    // Clamping here was incorrect because intermediate spectral estimates (NEE)
    // haven't been divided by MIS weights yet, causing massive energy loss.
    return sensorRGB;
}

/// Clamp per-sample contribution to maxComponentValue before pixel accumulation.
/// This prevents fireflies while preserving energy in the MIS estimator.
inline float3 clamp_max_component(float3 v, device const float *rgb2specData) {
    if (rgb2specData) {
        float maxComponent = rgb2specData[SENSOR_PARAM_BASE + SENSOR_MAX_COMPONENT_OFFSET];
        if (maxComponent > 0.0f) {
            float m = max(v.x, max(v.y, v.z));
            if (m > maxComponent) {
                v *= maxComponent / max(m, 1e-8f);
            }
        }
    }
    return v;
}

inline float3 sensor_rgb_to_output_rgb(float3 sensorRGB,
                                       device const float *rgb2specData) {
    // PBRT RGBFilm: outputRGBFromSensorRGB = RGBFromXYZ * sensor->XYZFromSensorRGB.
    // For default cie1931 sensor with no white balance: XYZFromSensorRGB == identity.
    float m00 = 3.2406f, m01 = -1.5372f, m02 = -0.4986f;
    float m10 = -0.9689f, m11 = 1.8758f, m12 = 0.0415f;
    float m20 = 0.0557f, m21 = -0.2040f, m22 = 1.0570f;
    if (rgb2specData) {
        m00 = rgb2specData[SENSOR_PARAM_BASE + 1];
        m01 = rgb2specData[SENSOR_PARAM_BASE + 2];
        m02 = rgb2specData[SENSOR_PARAM_BASE + 3];
        m10 = rgb2specData[SENSOR_PARAM_BASE + 4];
        m11 = rgb2specData[SENSOR_PARAM_BASE + 5];
        m12 = rgb2specData[SENSOR_PARAM_BASE + 6];
        m20 = rgb2specData[SENSOR_PARAM_BASE + 7];
        m21 = rgb2specData[SENSOR_PARAM_BASE + 8];
        m22 = rgb2specData[SENSOR_PARAM_BASE + 9];
    }
    float3 rgb;
    rgb.x = m00 * sensorRGB.x + m01 * sensorRGB.y + m02 * sensorRGB.z;
    rgb.y = m10 * sensorRGB.x + m11 * sensorRGB.y + m12 * sensorRGB.z;
    rgb.z = m20 * sensorRGB.x + m21 * sensorRGB.y + m22 * sensorRGB.z;
    return rgb;
}

inline float3 spectral_packet_to_rgb(float4 L,
                                     float4 lambda,
                                     float4 lambdaPDF,
                                     device const float *rgb2specData) {
    float3 sensorRGB = spectral_packet_to_sensor_rgb(L, lambda, lambdaPDF, rgb2specData);
    return sensor_rgb_to_output_rgb(sensorRGB, rgb2specData);
}

inline float3 spectral_direct_estimate(float4 throughputLambda,
                                       float4 lambda,
                                       float4 lambdaPDF,
                                       float3 Li,
                                       float3 fCosWeighted,
                                       device const float *rgb2specData) {
    float4 L;
    L.x = throughputLambda.x *
          sample_rgb_spectrum(Li, lambda.x) *
          sample_rgb_spectrum(fCosWeighted, lambda.x);
    L.y = throughputLambda.y *
          sample_rgb_spectrum(Li, lambda.y) *
          sample_rgb_spectrum(fCosWeighted, lambda.y);
    L.z = throughputLambda.z *
          sample_rgb_spectrum(Li, lambda.z) *
          sample_rgb_spectrum(fCosWeighted, lambda.z);
    L.w = throughputLambda.w *
          sample_rgb_spectrum(Li, lambda.w) *
          sample_rgb_spectrum(fCosWeighted, lambda.w);
    return spectral_packet_to_rgb(L, lambda, lambdaPDF, rgb2specData);
}

inline float3 spectral_direct_estimate_runtime(float4 throughputLambda,
                                               float4 lambda,
                                               float4 lambdaPDF,
                                               float3 Li,
                                               float3 fCosWeighted,
                                               device const float *rgb2specData) {
    float4 L;
    L.x = throughputLambda.x *
          sample_rgb_illuminant_spectrum_runtime(Li, lambda.x, rgb2specData) *
          sample_rgb_unbounded_spectrum_runtime(fCosWeighted, lambda.x, rgb2specData);
    L.y = throughputLambda.y *
          sample_rgb_illuminant_spectrum_runtime(Li, lambda.y, rgb2specData) *
          sample_rgb_unbounded_spectrum_runtime(fCosWeighted, lambda.y, rgb2specData);
    L.z = throughputLambda.z *
          sample_rgb_illuminant_spectrum_runtime(Li, lambda.z, rgb2specData) *
          sample_rgb_unbounded_spectrum_runtime(fCosWeighted, lambda.z, rgb2specData);
    L.w = throughputLambda.w *
          sample_rgb_illuminant_spectrum_runtime(Li, lambda.w, rgb2specData) *
          sample_rgb_unbounded_spectrum_runtime(fCosWeighted, lambda.w, rgb2specData);
    return spectral_packet_to_rgb(L, lambda, lambdaPDF, rgb2specData);
}

/// Direct estimate variant where BSDF*cos is already spectral (float4 per-wavelength).
inline float3 spectral_direct_estimate_spectral_f(float4 throughputLambda,
                                                   float4 lambda,
                                                   float4 lambdaPDF,
                                                   float3 Li,
                                                   float4 fCosWeightedSpectral,
                                                   device const float *rgb2specData) {
    float4 L;
    L.x = throughputLambda.x * sample_rgb_illuminant_spectrum_runtime(Li, lambda.x, rgb2specData) * fCosWeightedSpectral.x;
    L.y = throughputLambda.y * sample_rgb_illuminant_spectrum_runtime(Li, lambda.y, rgb2specData) * fCosWeightedSpectral.y;
    L.z = throughputLambda.z * sample_rgb_illuminant_spectrum_runtime(Li, lambda.z, rgb2specData) * fCosWeightedSpectral.z;
    L.w = throughputLambda.w * sample_rgb_illuminant_spectrum_runtime(Li, lambda.w, rgb2specData) * fCosWeightedSpectral.w;
    return spectral_packet_to_rgb(L, lambda, lambdaPDF, rgb2specData);
}

// Standard PCG32 Generator State
struct RNG {
    uint64_t state;
    uint64_t inc;
};

inline uint32_t pcg32_random_r(thread RNG* rng) {
    uint64_t oldstate = rng->state;
    // Advance internal state
    rng->state = oldstate * 6364136223846793005ULL + (rng->inc | 1);
    // Calculate output function (XSH RR), uses old state for max ILP
    uint32_t xorshifted = ((oldstate >> 18u) ^ oldstate) >> 27u;
    uint32_t rot = oldstate >> 59u;
    return (xorshifted >> rot) | (xorshifted << ((-rot) & 31));
}

inline float rand_float(thread RNG* rng) {
    // Generate a uniform random float in [0, 1) using 24 bits of precision
    uint32_t r = pcg32_random_r(rng);
    return (r >> 8) * (1.0f / 16777216.0f); // 2^24
}

inline uint64_t mix_rng_seed(uint64_t v) {
    v += 0x9E3779B97F4A7C15ULL;
    v = (v ^ (v >> 30u)) * 0xBF58476D1CE4E5B9ULL;
    v = (v ^ (v >> 27u)) * 0x94D049BB133111EBULL;
    return v ^ (v >> 31u);
}

inline void init_rng(thread RNG* rng, uint64_t initstate, uint64_t initseq) {
    initstate = mix_rng_seed(initstate ^ (initseq + 0xD1B54A32D192ED03ULL));
    initseq = mix_rng_seed(initseq ^ (initstate + 0x9E3779B97F4A7C15ULL));
    rng->state = 0U;
    rng->inc = (initseq << 1u) | 1u;
    pcg32_random_r(rng);
    rng->state += initstate;
    pcg32_random_r(rng);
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
    float3 a2plusb2 = sqrt(max(float3(0.0f), t0 * t0 + 4.0f * eta2 * etak2));
    float3 t1 = a2plusb2 + cosThetaI2;
    float3 a = sqrt(max(float3(0.0f), 0.5f * (a2plusb2 + t0)));
    float3 t2 = 2.0f * cosThetaI * a;
    float3 rs = (t1 - t2) / (t1 + t2);
    
    float3 t3 = cosThetaI2 * a2plusb2 + sinThetaI4;
    float3 t4 = t2 * sinThetaI2;
    float3 rp = rs * (t3 - t4) / (t3 + t4);
    
    return 0.5f * (rp + rs);
}

/// Scalar Fresnel conductor for a single wavelength (eta and k are scalars).
inline float fresnel_conductor_scalar(float cosThetaI, float eta, float k) {
    cosThetaI = clamp(cosThetaI, -1.0f, 1.0f);
    float ct2 = cosThetaI * cosThetaI;
    float st2 = max(0.0f, 1.0f - ct2);
    float st4 = st2 * st2;
    float eta2 = eta * eta;
    float k2 = k * k;
    float t0 = eta2 - k2 - st2;
    float a2b2 = sqrt(max(0.0f, t0 * t0 + 4.0f * eta2 * k2));
    float t1 = a2b2 + ct2;
    float a = sqrt(max(0.0f, 0.5f * (a2b2 + t0)));
    float t2 = 2.0f * cosThetaI * a;
    float rs = (t1 - t2) / (t1 + t2);
    float t3 = ct2 * a2b2 + st4;
    float t4 = t2 * st2;
    float rp = rs * (t3 - t4) / (t3 + t4);
    return 0.5f * (rp + rs);
}

/// Spectral Fresnel conductor: reconstruct eta(λ) and k(λ) per-wavelength via RGB2Spec,
/// then compute scalar Fresnel for each wavelength channel.
inline float4 fresnel_conductor_spectral(float cosThetaI, float3 etaRGB, float3 kRGB,
                                          float4 lambda, device const float *rgb2specData) {
    float4 etaSpec = sample_rgb_unbounded_spectrum_runtime(etaRGB, lambda, rgb2specData);
    float4 kSpec = sample_rgb_unbounded_spectrum_runtime(kRGB, lambda, rgb2specData);
    return float4(
        fresnel_conductor_scalar(cosThetaI, etaSpec.x, kSpec.x),
        fresnel_conductor_scalar(cosThetaI, etaSpec.y, kSpec.y),
        fresnel_conductor_scalar(cosThetaI, etaSpec.z, kSpec.z),
        fresnel_conductor_scalar(cosThetaI, etaSpec.w, kSpec.w)
    );
}

/// Interpolate a piecewise-linear spectral function stored as [lambda, eta, k] triples.
/// Returns (eta, k) at the given wavelength via linear interpolation.
inline float2 interpolate_spectral_conductor(device const float *data, int offset, int count, float wavelength) {
    if (count <= 0) return float2(1.0f, 0.0f);
    // First sample
    float w0 = data[offset];
    float e0 = data[offset + 1];
    float k0 = data[offset + 2];
    if (wavelength <= w0) return float2(e0, k0);
    // Last sample
    int lastIdx = offset + (count - 1) * 3;
    float wN = data[lastIdx];
    float eN = data[lastIdx + 1];
    float kN = data[lastIdx + 2];
    if (wavelength >= wN) return float2(eN, kN);
    // Binary search for interval
    int lo = 0, hi = count - 1;
    while (lo + 1 < hi) {
        int mid = (lo + hi) / 2;
        float wMid = data[offset + mid * 3];
        if (wavelength < wMid) hi = mid;
        else lo = mid;
    }
    int i0 = offset + lo * 3;
    int i1 = offset + hi * 3;
    float wA = data[i0], eA = data[i0 + 1], kA = data[i0 + 2];
    float wB = data[i1], eB = data[i1 + 1], kB = data[i1 + 2];
    float t = (wavelength - wA) / max(1e-6f, wB - wA);
    return float2(mix(eA, eB, t), mix(kA, kB, t));
}

/// Spectral Fresnel conductor using raw spectral eta/k data (no RGB2Spec round-trip).
/// mat.sigmaA.x = bit-cast offset into spectralData, mat.sigmaA.y = bit-cast count.
inline float4 fresnel_conductor_spectral_raw(float cosThetaI, GPU_Material mat,
                                              float4 lambda, device const float *spectralData,
                                              device const float *rgb2specData) {
    int offset = as_type<int>(mat.sigmaA.x);
    int count = as_type<int>(mat.sigmaA.y);
    if (offset >= 0 && count > 0 && spectralData != nullptr) {
        float4 result;
        for (int ch = 0; ch < 4; ch++) {
            float2 ek = interpolate_spectral_conductor(spectralData, offset, count, lambda[ch]);
            result[ch] = fresnel_conductor_scalar(cosThetaI, ek.x, ek.y);
        }
        return result;
    }
    // Fallback to RGB2Spec reconstruction
    return fresnel_conductor_spectral(cosThetaI, mat.eta, mat.k, lambda, rgb2specData);
}

// HG Phase
inline float hg_p(float3 wo, float3 wi, float g) {
    float cosTheta = dot(wo, wi);
    float denom = 1.0f + g * g + 2.0f * g * cosTheta;
    return (1.0f / (4.0f * M_PI_F)) * (1.0f - g * g) / (denom * sqrt(max(1e-8f, denom)));
}

inline float3 hg_sample_p(float3 wo, float g, float2 u, thread float *pdf) {
    float cosTheta;
    if (abs(g) < 1e-3f) {
        cosTheta = 1.0f - 2.0f * u.x;
    } else {
        float sqrTerm = (1.0f - g * g) / (1.0f + g - 2.0f * g * u.x);
        cosTheta = -(1.0f + g * g - sqrTerm * sqrTerm) / (2.0f * g);
    }
    float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
    float phi = 2.0f * M_PI_F * u.y;
    
    float3 v1, v2;
    if (abs(wo.x) > abs(wo.y)) {
        v1 = normalize(float3(-wo.z, 0.0f, wo.x));
    } else {
        v1 = normalize(float3(0.0f, wo.z, -wo.y));
    }
    v2 = cross(wo, v1);
    
    float3 wi = sinTheta * cos(phi) * v1 + sinTheta * sin(phi) * v2 + cosTheta * wo;
    *pdf = hg_p(wo, wi, g);
    return wi;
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
    if (sinThetaT >= 1.0f) return 1.0f; // Total Internal Reflection
    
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

inline float trowbridge_reitz_G1(float3 w, float alphax, float alphay) {
    return 1.0f / (1.0f + trowbridge_reitz_lambda(w, alphax, alphay));
}

inline float trowbridge_reitz_visible_wm_pdf(float3 wo, float3 wm, float alphax, float alphay) {
    float absCosWo = absCosTheta(wo);
    if (absCosWo <= 1e-6f) return 0.0f;
    return trowbridge_reitz_G1(wo, alphax, alphay) * trowbridge_reitz_D(wm, alphax, alphay) * abs(dot(wo, wm)) / absCosWo;
}

inline float2 sample_uniform_disk_polar(float u1, float u2) {
    float r = sqrt(u1);
    float phi = 2.0f * M_PI_F * u2;
    return float2(r * cos(phi), r * sin(phi));
}

inline float2 sample_concentric_disk(float2 u) {
    float2 uOffset = 2.0f * u - float2(1.0f, 1.0f);
    if (uOffset.x == 0.0f && uOffset.y == 0.0f) return float2(0.0f, 0.0f);
    float theta, r;
    if (abs(uOffset.x) > abs(uOffset.y)) {
        r = uOffset.x;
        theta = (M_PI_F / 4.0f) * (uOffset.y / uOffset.x);
    } else {
        r = uOffset.y;
        theta = (M_PI_F / 2.0f) - (M_PI_F / 4.0f) * (uOffset.x / uOffset.y);
    }
    return r * float2(cos(theta), sin(theta));
}

inline float3 sample_trowbridge_reitz_visible_normal(float3 wo, float alphax, float alphay, float u1, float u2) {
    float3 wh = normalize(float3(alphax * wo.x, alphay * wo.y, wo.z));
    if (wh.z < 0.0f) wh = -wh;
    
    float3 T1 = (wh.z < 0.99999f) ? normalize(cross(float3(0.0f, 0.0f, 1.0f), wh)) : float3(1.0f, 0.0f, 0.0f);
    float3 T2 = cross(wh, T1);
    
    float2 p = sample_uniform_disk_polar(u1, u2);
    float h = sqrt(max(0.0f, 1.0f - p.x * p.x));
    p.y = mix(h, p.y, 0.5f * (1.0f + wh.z));
    
    float pz = sqrt(max(0.0f, 1.0f - dot(p, p)));
    float3 nh = p.x * T1 + p.y * T2 + pz * wh;
    return normalize(float3(alphax * nh.x, alphay * nh.y, max(1e-6f, nh.z)));
}

#define BXDF_REFLECTION_FLAG 1u
#define BXDF_TRANSMISSION_FLAG 2u

inline bool has_spectrum_energy(float3 s) {
    return (s.x > 0.0f) || (s.y > 0.0f) || (s.z > 0.0f);
}

inline bool secondary_wavelengths_terminated(float4 lambdaPDF) {
    return lambdaPDF.y == 0.0f && lambdaPDF.z == 0.0f && lambdaPDF.w == 0.0f;
}

inline float4 terminate_secondary_wavelengths(float4 lambdaPDF) {
    if (secondary_wavelengths_terminated(lambdaPDF))
        return lambdaPDF;
    lambdaPDF.x *= 0.25f; // NSpectrumSamples == 4
    lambdaPDF.y = 0.0f;
    lambdaPDF.z = 0.0f;
    lambdaPDF.w = 0.0f;
    return lambdaPDF;
}

inline bool eval_rough_dielectric_f_pdf(
    float3 wo,
    float3 wi,
    float etaMaterial,
    float alphax,
    float alphay,
    float3 kr,
    float3 kt,
    uint sampleFlags,
    thread float3 &f,
    thread float &pdf
) {
    f = float3(0.0f);
    pdf = 0.0f;
    if (etaMaterial == 1.0f) return false;
    if (wo.z == 0.0f || wi.z == 0.0f) return false;

    bool reflect = (wi.z * wo.z) > 0.0f;
    float etap = 1.0f;
    if (!reflect)
        etap = (wo.z > 0.0f) ? etaMaterial : (1.0f / etaMaterial);

    float3 wm = wi * etap + wo;
    if (wm.x == 0.0f && wm.y == 0.0f && wm.z == 0.0f) return false;
    wm = normalize(wm);
    if (wm.z < 0.0f) wm = -wm;

    if (dot(wm, wi) * wi.z < 0.0f || dot(wm, wo) * wo.z < 0.0f) return false;

    float R = fresnel_dielectric(dot(wo, wm), 1.0f, etaMaterial);
    float T = 1.0f - R;
    float pr = ((sampleFlags & BXDF_REFLECTION_FLAG) != 0u && has_spectrum_energy(kr)) ? R : 0.0f;
    float pt = ((sampleFlags & BXDF_TRANSMISSION_FLAG) != 0u && has_spectrum_energy(kt)) ? T : 0.0f;
    float sum = pr + pt;
    if (sum <= 1e-7f) return false;

    float D = trowbridge_reitz_D(wm, alphax, alphay);
    float G = trowbridge_reitz_G(wo, wi, alphax, alphay);
    float pWm = trowbridge_reitz_visible_wm_pdf(wo, wm, alphax, alphay);

    if (reflect) {
        float denom = max(1e-8f, abs(4.0f * wi.z * wo.z));
        f = kr * float3(D * G * R / denom);
        pdf = pWm / (4.0f * max(abs(dot(wo, wm)), 1e-6f)) * (pr / sum);
    } else {
        float dotWiWm = dot(wi, wm);
        float dotWoWm = dot(wo, wm);
        float denomTerm = dotWiWm + dotWoWm / etap;
        float denom = max(1e-8f, denomTerm * denomTerm);
        float dwm_dwi = abs(dotWiWm) / denom;
        pdf = pWm * dwm_dwi * (pt / sum);

        float cosProd = max(1e-8f, abs(wi.z * wo.z));
        float ft = D * T * G * abs((dotWiWm * dotWoWm) / (cosProd * denom));
        ft /= max(1e-8f, etap * etap); // Radiance transport mode
        f = kt * float3(ft);
    }

    if (pdf <= 0.0f || isnan(pdf) || isinf(pdf)) return false;
    if ((f.x <= 0.0f && f.y <= 0.0f && f.z <= 0.0f) || any(isnan(f)) || any(isinf(f))) return false;
    return true;
}

// Math Helpers for HairBxDF
inline float I0(float x) {
    float val = 0.0f;
    float x2i = 1.0f;
    long ifact = 1;
    long i4 = 1;
    for (int i = 0; i < 10; ++i) {
        if (i > 1) ifact *= i;
        val += x2i / (i4 * ifact * ifact);
        x2i *= x * x;
        i4 *= 4;
    }
    return val;
}

inline float LogI0(float x) {
    if (x > 12) {
        return x + 0.5f * (-1.8378770664f + log(1.0f / x) + 1.0f / (8.0f * x)); // -1.8378... is -log(2*pi)
    } else {
        return log(I0(x));
    }
}

inline float Logistic(float x, float s) {
    x = abs(x);
    return exp(-x / s) / (s * sqr(1.0f + exp(-x / s)));
}

inline float LogisticCDF(float x, float s) {
    return 1.0f / (1.0f + exp(-x / s));
}

inline float TrimmedLogistic(float x, float s, float a, float b) {
    return Logistic(x, s) / (LogisticCDF(b, s) - LogisticCDF(a, s));
}

inline float SampleTrimmedLogistic(float u, float s, float a, float b) {
    float k = LogisticCDF(b, s) - LogisticCDF(a, s);
    float x = -s * log(1.0f / (u * k + LogisticCDF(a, s)) - 1.0f);
    return clamp(x, a, b);
}

// HairBxDF Physics Functions
inline float Mp(float cosTheta_i, float cosTheta_o, float sinTheta_i, float sinTheta_o, float v) {
    float a = cosTheta_i * cosTheta_o / v;
    float b = sinTheta_i * sinTheta_o / v;
    float mp = (v <= 0.1f)
                    ? (exp(LogI0(a) - b - 1.0f / v + 0.6931f + log(1.0f / (2.0f * v))))
                    : (exp(-b) * I0(a)) / (sinh(1.0f / v) * 2.0f * v);
    return mp;
}

struct HairApData {
    float3 ap[4];
};

inline HairApData Ap(float cosTheta_o, float eta, float h, float3 T) {
    HairApData data;
    float cosGamma_o = sqrt(max(0.0f, 1.0f - sqr(h)));
    float cosTheta = cosTheta_o * cosGamma_o;
    float f = fresnel_dielectric(cosTheta, 1.0f, eta);
    
    data.ap[0] = float3(f);
    data.ap[1] = sqr(1.0f - f) * T;
    data.ap[2] = data.ap[1] * T * f;
    
    float3 denom = 1.0f - T * f;
    data.ap[3] = data.ap[2] * f * T / max(float3(1e-5f), denom);
    return data;
}

inline float Phi(int p, float gamma_o, float gamma_t) {
    return 2.0f * p * gamma_t - 2.0f * gamma_o + p * M_PI_F;
}

inline float Np(float phi, int p, float s, float gamma_o, float gamma_t) {
    float dphi = phi - Phi(p, gamma_o, gamma_t);
    while (dphi > M_PI_F) dphi -= 2.0f * M_PI_F;
    while (dphi < -M_PI_F) dphi += 2.0f * M_PI_F;
    return TrimmedLogistic(dphi, s, -M_PI_F, M_PI_F);
}

struct HairApPDF {
    float pdf[4];
};

inline void hair_scattering_params(float beta_m,
                                   float beta_n,
                                   float alpha,
                                   thread float v[4],
                                   thread float& s,
                                   thread float sin2kAlpha[3],
                                   thread float cos2kAlpha[3]) {
    float bm = clamp(beta_m, 0.0f, 1.0f);
    float bn = clamp(beta_n, 0.0f, 1.0f);
    float v0 = sqr(0.726f * bm + 0.812f * sqr(bm) + 3.7f * pow(bm, 20.0f));
    v[0] = v0;
    v[1] = 0.25f * v0;
    v[2] = 4.0f * v0;
    v[3] = v[2];
    constexpr float SqrtPiOver8 = 0.626657069f;
    s = SqrtPiOver8 * (0.265f * bn + 1.194f * sqr(bn) + 5.372f * pow(bn, 22.0f));
    s = max(1e-5f, s);

    sin2kAlpha[0] = sin(alpha);
    cos2kAlpha[0] = sqrt(max(0.0f, 1.0f - sqr(sin2kAlpha[0])));
    for (int i = 1; i < 3; ++i) {
        sin2kAlpha[i] = 2.0f * cos2kAlpha[i - 1] * sin2kAlpha[i - 1];
        cos2kAlpha[i] = sqr(cos2kAlpha[i - 1]) - sqr(sin2kAlpha[i - 1]);
    }
}

inline void hair_scaled_theta_o(int p,
                                float sinTheta_o,
                                float cosTheta_o,
                                const thread float sin2kAlpha[3],
                                const thread float cos2kAlpha[3],
                                thread float& sinThetap_o,
                                thread float& cosThetap_o) {
    if (p == 0) {
        sinThetap_o = sinTheta_o * cos2kAlpha[1] - cosTheta_o * sin2kAlpha[1];
        cosThetap_o = cosTheta_o * cos2kAlpha[1] + sinTheta_o * sin2kAlpha[1];
    } else if (p == 1) {
        sinThetap_o = sinTheta_o * cos2kAlpha[0] + cosTheta_o * sin2kAlpha[0];
        cosThetap_o = cosTheta_o * cos2kAlpha[0] - sinTheta_o * sin2kAlpha[0];
    } else if (p == 2) {
        sinThetap_o = sinTheta_o * cos2kAlpha[2] + cosTheta_o * sin2kAlpha[2];
        cosThetap_o = cosTheta_o * cos2kAlpha[2] - sinTheta_o * sin2kAlpha[2];
    } else {
        sinThetap_o = sinTheta_o;
        cosThetap_o = cosTheta_o;
    }
    cosThetap_o = abs(cosThetap_o);
}

inline float3 hair_f_eval(float3 wo_l,
                          float3 wi_l,
                          float h,
                          float eta,
                          float3 sigma_a,
                          float beta_m,
                          float beta_n,
                          float alpha) {
    float sinTheta_o = clamp(wo_l.x, -1.0f, 1.0f);
    float cosTheta_o = sqrt(max(0.0f, 1.0f - sqr(sinTheta_o)));
    if (cosTheta_o <= 1e-5f) return float3(0.0f);
    float phi_o = atan2(wo_l.z, wo_l.y);
    float gamma_o = asin(clamp(h, -1.0f, 1.0f));

    float sinTheta_i = clamp(wi_l.x, -1.0f, 1.0f);
    float cosTheta_i = sqrt(max(0.0f, 1.0f - sqr(sinTheta_i)));
    float phi_i = atan2(wi_l.z, wi_l.y);

    float sinTheta_t = sinTheta_o / max(eta, 1e-5f);
    float cosTheta_t = sqrt(max(0.0f, 1.0f - sqr(sinTheta_t)));
    float etap = sqrt(max(1e-5f, sqr(eta) - sqr(sinTheta_o))) / cosTheta_o;
    float sinGamma_t = h / max(etap, 1e-5f);
    float cosGamma_t = sqrt(max(0.0f, 1.0f - sqr(sinGamma_t)));
    float gamma_t = asin(clamp(sinGamma_t, -1.0f, 1.0f));
    float3 T = exp(-sigma_a * (2.0f * cosGamma_t / max(1e-5f, cosTheta_t)));
    HairApData ap = Ap(cosTheta_o, eta, h, T);

    float v[4], s;
    float sin2kAlpha[3], cos2kAlpha[3];
    hair_scattering_params(beta_m, beta_n, alpha, v, s, sin2kAlpha, cos2kAlpha);

    float phi = phi_i - phi_o;
    float3 fsum = float3(0.0f);
    for (int p = 0; p < 3; ++p) {
        float sinThetap_o, cosThetap_o;
        hair_scaled_theta_o(p, sinTheta_o, cosTheta_o, sin2kAlpha, cos2kAlpha, sinThetap_o, cosThetap_o);
        fsum += Mp(cosTheta_i, cosThetap_o, sinTheta_i, sinThetap_o, v[p]) *
                ap.ap[p] * Np(phi, p, s, gamma_o, gamma_t);
    }
    fsum += Mp(cosTheta_i, cosTheta_o, sinTheta_i, sinTheta_o, v[3]) * ap.ap[3] * (1.0f / (2.0f * M_PI_F));
    float absCosWi = max(abs(wi_l.z), 1e-6f);
    return fsum / absCosWi;
}

inline HairApPDF CalcApPDF(float cosTheta_o, float eta, float h, float3 sigma_a) {
    HairApPDF pdf;
    float sinTheta_o = sqrt(max(0.0f, 1.0f - sqr(cosTheta_o)));
    float sinTheta_t = sinTheta_o / eta;
    float cosTheta_t = sqrt(max(0.0f, 1.0f - sqr(sinTheta_t)));
    
    float etap = sqrt(max(1e-5f, sqr(eta) - sqr(sinTheta_o))) / cosTheta_o;
    float sinGamma_t = h / etap;
    float cosGamma_t = sqrt(max(0.0f, 1.0f - sqr(sinGamma_t)));
    
    float3 T = exp(-sigma_a * (2.0f * cosGamma_t / max(1e-5f, cosTheta_t)));
    HairApData ap = Ap(cosTheta_o, eta, h, T);
    
    float sumY = 0.0f;
    float maxAp[4];
    for (int i = 0; i <= 3; ++i) {
        float max_val = max(max(ap.ap[i].x, ap.ap[i].y), ap.ap[i].z);
        maxAp[i] = max_val;
        sumY += max_val;
    }
    float invSum = sumY > 0.0f ? 1.0f / sumY : 0.0f;
    for (int i = 0; i <= 3; ++i) {
        pdf.pdf[i] = maxAp[i] * invSum;
    }
    return pdf;
}

inline float hair_bsdf_pdf(float3 wo_l,
                           float3 wi_l,
                           float h,
                           float eta,
                           float3 sigma_a,
                           float beta_m,
                           float beta_n,
                           float alpha) {
    float sinTheta_o = clamp(wo_l.x, -1.0f, 1.0f);
    float cosTheta_o = sqrt(max(0.0f, 1.0f - sqr(sinTheta_o)));
    if (cosTheta_o <= 1e-5f) return 0.0f;
    float phi_o = atan2(wo_l.z, wo_l.y);
    float gamma_o = asin(clamp(h, -1.0f, 1.0f));

    float sinTheta_i = clamp(wi_l.x, -1.0f, 1.0f);
    float cosTheta_i = sqrt(max(0.0f, 1.0f - sqr(sinTheta_i)));
    float phi_i = atan2(wi_l.z, wi_l.y);

    float etap = sqrt(max(1e-5f, sqr(eta) - sqr(sinTheta_o))) / cosTheta_o;
    float sinGamma_t = h / max(etap, 1e-5f);
    float gamma_t = asin(clamp(sinGamma_t, -1.0f, 1.0f));

    HairApPDF apPdf = CalcApPDF(cosTheta_o, eta, h, sigma_a);
    float v[4], s;
    float sin2kAlpha[3], cos2kAlpha[3];
    hair_scattering_params(beta_m, beta_n, alpha, v, s, sin2kAlpha, cos2kAlpha);

    float phi = phi_i - phi_o;
    float pdf = 0.0f;
    for (int p = 0; p < 3; ++p) {
        float sinThetap_o, cosThetap_o;
        hair_scaled_theta_o(p, sinTheta_o, cosTheta_o, sin2kAlpha, cos2kAlpha, sinThetap_o, cosThetap_o);
        pdf += Mp(cosTheta_i, cosThetap_o, sinTheta_i, sinThetap_o, v[p]) *
               apPdf.pdf[p] * Np(phi, p, s, gamma_o, gamma_t);
    }
    pdf += Mp(cosTheta_i, cosTheta_o, sinTheta_i, sinTheta_o, v[3]) *
           apPdf.pdf[3] * (1.0f / (2.0f * M_PI_F));
    if (!isfinite(pdf) || pdf <= 0.0f) return 0.0f;
    return pdf;
}

struct Sample1DResult {
    float value;
    float pdf;
    int offset;
};

inline Sample1DResult samplePiecewiseConstant1D(device float *cdf, int count, float funcInt, float u) {
    int first = 0;
    int len = count + 1;
    while (len > 0) {
        int halfLen = len >> 1;
        int middle = first + halfLen;
        if (cdf[middle] <= u) {
            first = middle + 1;
            len -= halfLen + 1;
        } else {
            len = halfLen;
        }
    }

    int o = max(0, first - 1);
    o = min(o, count - 1);

    float du = u - cdf[o];
    if (cdf[o + 1] - cdf[o] > 0.0f) {
        du /= (cdf[o + 1] - cdf[o]);
    }

    float pdf = (cdf[o + 1] - cdf[o]) * (float)count;

    float t = ((float)o + du) / (float)count;
    Sample1DResult res;
    res.value = t;
    res.pdf = pdf;
    res.offset = o;
    return res;
}

struct Sample2DResult {
    float2 value;
    float pdf;
};

inline Sample2DResult samplePiecewiseConstant2D(
    device float *marginalCDF, int marginalCount,
    device float *conditionalCDF, int conditionalCount,
    float2 u)
{
    Sample1DResult d1 = samplePiecewiseConstant1D(marginalCDF, marginalCount, 1.0f, u.y);
    int condOffset = d1.offset * (conditionalCount + 1);
    Sample1DResult d0 = samplePiecewiseConstant1D(conditionalCDF + condOffset, conditionalCount, 1.0f, u.x);

    Sample2DResult res;
    res.value = float2(d0.value, d1.value);
    res.pdf = d0.pdf * d1.pdf;
    return res;
}

inline float3 camera_equal_area_square_to_sphere(float2 p) {
    if (p.x < 0.0f) {
        p.x = -p.x;
        p.y = 1.0f - p.y;
    } else if (p.x > 1.0f) {
        p.x = 2.0f - p.x;
        p.y = 1.0f - p.y;
    }
    if (p.y < 0.0f) {
        p.x = 1.0f - p.x;
        p.y = -p.y;
    } else if (p.y > 1.0f) {
        p.x = 1.0f - p.x;
        p.y = 2.0f - p.y;
    }

    float u = 2.0f * p.x - 1.0f;
    float v = 2.0f * p.y - 1.0f;
    float up = abs(u);
    float vp = abs(v);
    float signedDistance = 1.0f - (up + vp);
    float d = abs(signedDistance);
    float r = 1.0f - d;
    float phi = (r == 0.0f ? 1.0f : (vp - up) / r + 1.0f) * M_PI_F / 4.0f;
    float z = copysign(1.0f - r * r, signedDistance);
    float radial = r * sqrt(max(0.0f, 2.0f - r * r));
    float cosPhi = copysign(cos(phi), u);
    float sinPhi = copysign(sin(phi), v);
    return float3(cosPhi * radial, sinPhi * radial, z);
}

kernel void generate_rays(
    device GPU_Ray *rays                    [[buffer(0)]],
    constant uint2 &resolution              [[buffer(1)]],
    constant uint &sampleIndex              [[buffer(2)]],
    constant GPU_Camera &camera             [[buffer(3)]],
    constant int &initialMediumIndex        [[buffer(4)]],
    constant GPU_FilterConfig &filterConfig [[buffer(5)]],
    device float *filterMarginalCDF         [[buffer(6)]],
    device float *filterConditionalCDF      [[buffer(7)]],
    uint2 id [[thread_position_in_grid]]
) {
    if (id.x >= resolution.x || id.y >= resolution.y) return;

    uint index = id.y * resolution.x + id.x;

    RNG rng;
    // We want a unique sequence for each pixel. We keep the state per-pixel and advance it based on the sample index.
    init_rng(&rng,
             uint64_t(index) ^ uint64_t(camera.rngSeed),
             uint64_t(sampleIndex) * 3812497ULL + uint64_t(camera.rngSeed) * 1442695040888963407ULL);

    // Sample sub-pixel position using filter importance sampling
    float r1 = rand_float(&rng);
    float r2 = rand_float(&rng);

    float2 jitter = float2(0.0f);
    if ((camera.renderOptions & GPU_RENDER_OPTION_DISABLE_PIXEL_JITTER) == 0u) {
        float2 u = float2(r1, r2);
        Sample2DResult fs = samplePiecewiseConstant2D(
            filterMarginalCDF,   filterConfig.gridN,
            filterConditionalCDF, filterConfig.gridN,
            u);
        // fs.value is in [0,1]²; map to [-radius, radius]²
        jitter = float2(
            filterConfig.radiusX * (2.0f * fs.value.x - 1.0f),
            filterConfig.radiusY * (2.0f * fs.value.y - 1.0f));
    }
    float2 pRaster = float2(id.x + camera.rasterOffset.x,
                            id.y + camera.rasterOffset.y) + 0.5f + jitter;
    
    float3 originCamera = float3(0.0f, 0.0f, 0.0f);
    float3 dirCamera;
    
    if (camera.type == 0) {
        // Perspective
        float4 pCamera = camera.rasterToCamera * float4(pRaster.x, pRaster.y, 0.0f, 1.0f);
        pCamera /= pCamera.w;
        dirCamera = normalize(pCamera.xyz);
        
        if (camera.lensRadius > 0.0f) {
            float2 uLens = float2(rand_float(&rng), rand_float(&rng));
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
    } else {
        // Realistic / Fallback
        dirCamera = float3(0.0f, 0.0f, 1.0f);
    }
    
    float3 origin = (camera.cameraToWorld * float4(originCamera, 1.0f)).xyz;
    float3 direction = normalize((camera.cameraToWorld * float4(dirCamera, 0.0f)).xyz);
    
    // PBRT-like visible wavelength packet sampling.
    float base = ((camera.renderOptions & GPU_RENDER_OPTION_DISABLE_WAVELENGTH_JITTER) != 0u)
        ? 0.5f
        : rand_float(&rng);
    GPU_SampledWavelengths wav = sample_visible_wavelength_packet(base);

    rays[index].origin = origin;
    rays[index].direction = direction;
    rays[index].prevSurfacePoint = origin;
    rays[index].throughput = GPU_SampledSpectrum { float4(1.0f) };
    rays[index].tMax = 1e30f;
    rays[index].active = true;
    rays[index].anyNonSpecularBounces = false;
    rays[index].lastSpecularBounce = 1;
    rays[index].mediumIndex = initialMediumIndex;
    rays[index].prevSurfaceNormal = float3(0.0f);
    rays[index].prevRU = float4(1.0f);
    rays[index].prevRL = float4(1.0f);
    rays[index].etaScale = 1.0f;
    rays[index].lambda = wav;
    rays[index].renderOptions = camera.renderOptions;
}

inline uint sample_light_index_from_pmf(device const float *lightPMF, uint lightCount, float u) {
    if (lightCount == 0u) return 0u;
    if (!lightPMF) return min((uint)(u * float(lightCount)), lightCount - 1u);
    float uu = clamp(u, 0.0f, 0.99999994f);
    float accum = 0.0f;
    for (uint i = 0u; i < lightCount; ++i) {
        accum += max(lightPMF[i], 0.0f);
        if (uu <= accum || i + 1u == lightCount) {
            return i;
        }
    }
    return lightCount - 1u;
}

inline float light_pmf_at(device const float *lightPMF, uint lightCount, uint index) {
    if (lightCount == 0u) return 0.0f;
    if (!lightPMF) return 1.0f / float(lightCount);
    return max(0.0f, lightPMF[min(index, lightCount - 1u)]);
}

inline bool is_infinite_bucket_light(uint lightType) {
    // PBRT treats distant and infinite-area lights as "infinite lights"
    // in LightSampler bucketing.
    return (lightType == 1u || lightType == 2u);
}

inline float light_context_importance(float3 p,
                                      float3 n,
                                      GPU_Light light,
                                      uint emissiveTriangleCount,
                                      float basePMF) {
    float phi = light.phi;
    if (phi <= 0.0f) return 0.0f;
    
    if (is_infinite_bucket_light(light.type)) {
        return phi;
    }

    float3 pc = light.position;
    float boundsRadius = 0.0f;

    if (light.type == 6 && emissiveTriangleCount > 0u) {
        pc = light.direction; // centroid proxy
        boundsRadius = sqrt(max(0.0f, light.coneAngles.x) * M_1_PI_F);
    } else if (light.type == 6) {
        boundsRadius = sqrt(max(0.0f, light.coneAngles.x) * M_1_PI_F);
    } else if (light.type == 3 || light.type == 5) {
        boundsRadius = 0.01f;
    }

    float distSq = max(distance_squared(p, pc), 1e-6f);
    distSq = max(distSq, boundsRadius * boundsRadius);

    float3 wi = normalize(p - pc);
    
    float cosTheta_w = 1.0f;
    if (light.type == 6 && emissiveTriangleCount > 0u) {
        float3 proxyNormal = light.envMapSizeIntegral;
        if (length_squared(proxyNormal) > 1e-4f) {
            cosTheta_w = dot(normalize(proxyNormal), wi);
        } else {
            cosTheta_w = 1.0f; // fallback for uninitialized
        }
        if (light.twoSided) cosTheta_w = abs(cosTheta_w);
    } else if (light.type != 0 && light.type != 4) {
        cosTheta_w = dot(normalize(light.direction), wi);
        if (light.twoSided) cosTheta_w = abs(cosTheta_w);
    }
    
    float cosTheta_b = 1.0f;
    if (distSq > boundsRadius * boundsRadius) {
        float sinTheta_b_sq = (boundsRadius * boundsRadius) / distSq;
        cosTheta_b = sqrt(max(0.0f, 1.0f - sinTheta_b_sq));
    } else {
        cosTheta_b = -1.0f; 
    }
    
    float cosTheta_o = light.cosTheta_o;
    float cosTheta_e = light.cosTheta_e;
    
    if (light.type == 6 && emissiveTriangleCount > 0u && length_squared(light.envMapSizeIntegral) < 1e-4f) {
        // If normals are exactly zero (e.g. malformed or unsampled mesh in slot), fallback to sphere
        cosTheta_o = -1.0f;
        cosTheta_e = -1.0f;
    }

    float sinTheta_w = sqrt(max(0.0f, 1.0f - cosTheta_w * cosTheta_w));
    float sinTheta_o = sqrt(max(0.0f, 1.0f - cosTheta_o * cosTheta_o));
    float sinTheta_b = sqrt(max(0.0f, 1.0f - cosTheta_b * cosTheta_b));
    
    // Equivalent to PBRT lambda functions for clamped sub
    float cosTheta_x = (cosTheta_w > cosTheta_o) ? 1.0f : (cosTheta_w * cosTheta_o + sinTheta_w * sinTheta_o);
    float sinTheta_x = (cosTheta_w > cosTheta_o) ? 0.0f : (sinTheta_w * cosTheta_o - cosTheta_w * sinTheta_o);
    float cosThetap = (cosTheta_x > cosTheta_b) ? 1.0f : (cosTheta_x * cosTheta_b + sinTheta_x * sinTheta_b);
    
    if (cosThetap <= cosTheta_e) return 0.0f;
    
    float importance = phi * cosThetap / distSq;
    
    if (length_squared(n) > 0.0f) {
        float cosTheta_i = abs(dot(-wi, n));
        float sinTheta_i = sqrt(max(0.0f, 1.0f - cosTheta_i * cosTheta_i));
        float cosThetap_i = (cosTheta_i > cosTheta_b) ? 1.0f : (cosTheta_i * cosTheta_b + sinTheta_i * sinTheta_b);
        importance *= cosThetap_i;
    }
    
    return max(0.0f, importance);
}

inline float compute_bucket_probabilities(uint lightCount,
                                          device const GPU_Light *lights,
                                          thread uint &nInfinite,
                                          thread uint &nBounded) {
    nInfinite = 0u;
    nBounded = 0u;
    for (uint i = 0u; i < lightCount; ++i) {
        if (is_infinite_bucket_light(lights[i].type)) {
            nInfinite += 1u;
        } else {
            nBounded += 1u;
        }
    }
    if (nInfinite == 0u) return 0.0f;
    if (nBounded == 0u) return 1.0f;
    // PBRT BVH/Exhaustive-style split: one bucket for all bounded lights.
    float denom = float(nInfinite) + 1.0f;
    if (!(denom > 0.0f)) return 1.0f;
    return float(nInfinite) / denom;
}

inline void sample_light_index_contextual(device const float *lightPMF,
                                          uint lightCount,
                                          device const GPU_Light *lights,
                                          float3 p,
                                          float3 n,
                                          uint emissiveTriangleCount,
                                          float u,
                                          thread uint &sampledIndex,
                                          thread float &sampledPMF) {
    if (lightCount == 0u) {
        sampledIndex = 0u;
        sampledPMF = 1.0f;
        return;
    }

    uint nInfinite = 0u, nBounded = 0u;
    float pInfinite = compute_bucket_probabilities(lightCount, lights, nInfinite, nBounded);
    float pBounded = max(0.0f, 1.0f - pInfinite);

    float sumInfinite = 0.0f;
    float sumBounded = 0.0f;
    for (uint i = 0u; i < lightCount; ++i) {
        float w = light_context_importance(p, n, lights[i], emissiveTriangleCount,
                                           light_pmf_at(lightPMF, lightCount, i));
        if (is_infinite_bucket_light(lights[i].type)) sumInfinite += w;
        else sumBounded += w;
    }

    float total = pInfinite * sumInfinite + pBounded * sumBounded;
    if (!(total > 0.0f) || !isfinite(total)) {
        sampledIndex = 0u;
        sampledPMF = 0.0f;
        return;
    }

    float uu = clamp(u, 0.0f, 0.99999994f);
    bool chooseInfinite = false;
    if (nInfinite > 0u && nBounded > 0u) {
        chooseInfinite = (uu < pInfinite);
        uu = chooseInfinite ? (uu / max(pInfinite, 1e-8f))
                            : ((uu - pInfinite) / max(pBounded, 1e-8f));
    } else if (nInfinite > 0u) {
        chooseInfinite = true;
    } else {
        chooseInfinite = false;
    }

    if (chooseInfinite) {
        uint nth = min((uint)(uu * float(nInfinite)), nInfinite - 1u);
        uint seen = 0u;
        uint idx = 0u;
        bool found = false;
        for (uint i = 0u; i < lightCount; ++i) {
            if (!is_infinite_bucket_light(lights[i].type)) continue;
            if (seen == nth) {
                idx = i;
                found = true;
                break;
            }
            seen += 1u;
        }
        if (!found) {
            for (int i = int(lightCount) - 1; i >= 0; --i) {
                if (is_infinite_bucket_light(lights[uint(i)].type)) {
                    idx = uint(i);
                    break;
                }
            }
        }
        sampledIndex = idx;
        sampledPMF = pInfinite / max(1.0f, float(nInfinite));
        return;
    }

    float bucketSum = sumBounded;
    if (!(bucketSum > 0.0f) || !isfinite(bucketSum)) {
        sampledIndex = 0u;
        sampledPMF = 0.0f;
        return;
    }

    float target = uu * bucketSum;
    float accum = 0.0f;
    uint idx = lightCount - 1u;
    bool found = false;
    for (uint i = 0u; i < lightCount; ++i) {
        bool isInfinite = is_infinite_bucket_light(lights[i].type);
        if (isInfinite != chooseInfinite) continue;
        float w = light_context_importance(p, n, lights[i], emissiveTriangleCount,
                                           light_pmf_at(lightPMF, lightCount, i));
        accum += w;
        if (target <= accum) {
            idx = i;
            found = true;
            break;
        }
    }
    if (!found) {
        for (int i = int(lightCount) - 1; i >= 0; --i) {
            bool isInfinite = is_infinite_bucket_light(lights[uint(i)].type);
            if (isInfinite == chooseInfinite) {
                idx = uint(i);
                break;
            }
        }
    }
    sampledIndex = idx;
    float w = light_context_importance(p, n, lights[idx], emissiveTriangleCount,
                                       light_pmf_at(lightPMF, lightCount, idx));
    float pBucket = is_infinite_bucket_light(lights[idx].type) ? pInfinite : pBounded;
    sampledPMF = max(0.0f, pBucket * (w / bucketSum));
}

inline float light_context_pmf_at(device const float *lightPMF,
                                  uint lightCount,
                                  device const GPU_Light *lights,
                                  float3 p,
                                  float3 n,
                                  uint emissiveTriangleCount,
                                  uint targetIndex) {
    if (lightCount == 0u) return 1.0f;
    targetIndex = min(targetIndex, lightCount - 1u);

    uint nInfinite = 0u, nBounded = 0u;
    float pInfinite = compute_bucket_probabilities(lightCount, lights, nInfinite, nBounded);
    float pBounded = max(0.0f, 1.0f - pInfinite);
    bool targetInfinite = is_infinite_bucket_light(lights[targetIndex].type);

    if (targetInfinite) {
        if (nInfinite == 0u) return 0.0f;
        return pInfinite / max(1.0f, float(nInfinite));
    }

    float bucketSum = 0.0f;
    for (uint i = 0u; i < lightCount; ++i) {
        bool isInfinite = is_infinite_bucket_light(lights[i].type);
        float w = light_context_importance(p, n, lights[i], emissiveTriangleCount,
                                           light_pmf_at(lightPMF, lightCount, i));
        if (isInfinite != targetInfinite) continue;
        bucketSum += w;
    }
    if (!(bucketSum > 0.0f) || !isfinite(bucketSum)) {
        return 0.0f;
    }
    float pBucket = targetInfinite ? pInfinite : pBounded;
    float w = light_context_importance(p, n, lights[targetIndex], emissiveTriangleCount,
                                       light_pmf_at(lightPMF, lightCount, targetIndex));
    return max(0.0f, pBucket * (w / bucketSum));
}

inline uint light_sampler_mode_from_options(uint renderOptions) {
    return (renderOptions >> GPU_RENDER_OPTION_LIGHT_SAMPLER_SHIFT) & GPU_RENDER_OPTION_LIGHT_SAMPLER_MASK;
}

inline void sample_light_index_for_render_options(device const float *lightPMF,
                                                  uint lightCount,
                                                  device const GPU_Light *lights,
                                                  float3 p,
                                                  float3 n,
                                                  uint emissiveTriangleCount,
                                                  float u,
                                                  uint renderOptions,
                                                  thread uint &sampledIndex,
                                                  thread float &sampledPMF) {
    if (lightCount == 0u) {
        sampledIndex = 0u;
        sampledPMF = 1.0f;
        return;
    }

    uint mode = light_sampler_mode_from_options(renderOptions);
    if (mode == GPU_LIGHT_SAMPLER_UNIFORM) {
        sampledIndex = min((uint)(clamp(u, 0.0f, 0.99999994f) * float(lightCount)), lightCount - 1u);
        sampledPMF = 1.0f / float(lightCount);
        return;
    }
    if (mode == GPU_LIGHT_SAMPLER_POWER) {
        sampledIndex = sample_light_index_from_pmf(lightPMF, lightCount, u);
        sampledPMF = light_pmf_at(lightPMF, lightCount, sampledIndex);
        return;
    }

    sample_light_index_contextual(lightPMF, lightCount, lights, p, n,
                                  emissiveTriangleCount, u, sampledIndex, sampledPMF);
}

inline float light_pmf_for_render_options(device const float *lightPMF,
                                          uint lightCount,
                                          device const GPU_Light *lights,
                                          float3 p,
                                          float3 n,
                                          uint emissiveTriangleCount,
                                          uint targetIndex,
                                          uint renderOptions) {
    if (lightCount == 0u) return 1.0f;
    uint mode = light_sampler_mode_from_options(renderOptions);
    if (mode == GPU_LIGHT_SAMPLER_UNIFORM) {
        return 1.0f / float(lightCount);
    }
    if (mode == GPU_LIGHT_SAMPLER_POWER) {
        return light_pmf_at(lightPMF, lightCount, targetIndex);
    }
    return light_context_pmf_at(lightPMF, lightCount, lights, p, n,
                                emissiveTriangleCount, targetIndex);
}

inline float4 sample_medium_texture(int texIndex,
                                    float3 uvw,
                                    array<texture3d<float>, 8> mediumTextures) {
    constexpr sampler linearSampler(coord::normalized, filter::linear, address::clamp_to_zero);
    if (texIndex < 0 || texIndex >= 8) return float4(0.0f);
    return mediumTextures[texIndex].sample(linearSampler, uvw);
}

inline float4 sample_medium_sigma_a_spectral(GPU_Medium medium,
                                             float3 uvw,
                                             float4 lambda,
                                             device const float *rgb2specData,
                                             array<texture3d<float>, 8> mediumTextures) {
    if (medium.type == 2) {
        float3 sigmaA = max(sample_medium_texture(medium.densityTexIndex, uvw, mediumTextures).rgb, float3(0.0f)) * medium.scale;
        return sample_rgb_unbounded_spectrum_runtime(sigmaA, lambda, rgb2specData);
    }
    float density = sample_medium_texture(medium.densityTexIndex, uvw, mediumTextures).r * medium.scale;
    return sample_rgb_unbounded_spectrum_runtime(max(medium.sigma_a, float3(0.0f)), lambda, rgb2specData) * density;
}

inline float4 sample_medium_sigma_s_spectral(GPU_Medium medium,
                                             float3 uvw,
                                             float4 lambda,
                                             device const float *rgb2specData,
                                             array<texture3d<float>, 8> mediumTextures) {
    if (medium.type == 2) {
        float3 sigmaS = max(sample_medium_texture(medium.pad2, uvw, mediumTextures).rgb, float3(0.0f)) * medium.scale;
        return sample_rgb_unbounded_spectrum_runtime(sigmaS, lambda, rgb2specData);
    }
    float density = sample_medium_texture(medium.densityTexIndex, uvw, mediumTextures).r * medium.scale;
    return sample_rgb_unbounded_spectrum_runtime(max(medium.sigma_s, float3(0.0f)), lambda, rgb2specData) * density;
}

inline float blackbody_radiance_nm(float lambdaNm, float temperature) {
    if (temperature <= 0.0f) return 0.0f;
    const float c = 299792458.0f;
    const float h = 6.62606957e-34f;
    const float kb = 1.3806488e-23f;
    float l = max(lambdaNm, 1e-3f) * 1e-9f;
    float exponent = clamp((h * c) / (l * kb * temperature), 0.0f, 80.0f);
    float denom = pow(l, 5.0f) * max(1e-20f, exp(exponent) - 1.0f);
    return (2.0f * h * c * c) / denom;
}

inline float4 sample_blackbody_spectrum_runtime(float temperature, float4 lambda) {
    if (temperature <= 100.0f) return float4(0.0f);
    float lambdaMaxNm = (2.8977721e-3f / temperature) * 1e9f;
    float norm = 1.0f / max(1e-20f, blackbody_radiance_nm(lambdaMaxNm, temperature));
    return float4(blackbody_radiance_nm(lambda.x, temperature),
                  blackbody_radiance_nm(lambda.y, temperature),
                  blackbody_radiance_nm(lambda.z, temperature),
                  blackbody_radiance_nm(lambda.w, temperature)) * norm;
}

inline float4 sample_medium_Le_spectral(GPU_Medium medium,
                                        float3 uvw,
                                        float4 lambda,
                                        device const float *rgb2specData,
                                        array<texture3d<float>, 8> mediumTextures) {
    if (medium.type == 0 && medium.leScale > 0.0f && any(medium.le > float3(0.0f))) {
        return sample_rgb_illuminant_spectrum_runtime(max(medium.le, float3(0.0f)) * medium.leScale, lambda, rgb2specData);
    }
    if (medium.type == 1) {
        float leScale = medium.leScale;
        if (medium.leTexIndex >= 0) {
            leScale *= max(0.0f, sample_medium_texture(medium.leTexIndex, uvw, mediumTextures).r);
        }
        if (medium.temperatureTexIndex >= 0) {
            float temp = sample_medium_texture(medium.temperatureTexIndex, uvw, mediumTextures).r;
            temp = (temp - medium.temperatureOffset) * medium.temperatureScale;
            return sample_blackbody_spectrum_runtime(temp, lambda) * max(0.0f, leScale);
        }
        if (leScale > 0.0f && any(medium.le > float3(0.0f))) {
            return sample_rgb_illuminant_spectrum_runtime(max(medium.le, float3(0.0f)) * leScale, lambda, rgb2specData);
        }
        return float4(0.0f);
    }
    if (medium.type != 2 || medium.leTexIndex < 0 || medium.leScale <= 0.0f) {
        return float4(0.0f);
    }
    float3 Le = max(sample_medium_texture(medium.leTexIndex, uvw, mediumTextures).rgb, float3(0.0f)) * medium.leScale;
    return sample_rgb_illuminant_spectrum_runtime(Le, lambda, rgb2specData);
}

inline float sample_hg_cosine(float g, float u) {
    float gg = clamp(g, -0.99f, 0.99f);
    if (abs(gg) < 1e-3f) return 1.0f - 2.0f * u;
    float term = (1.0f - gg * gg) / max(1e-6f, 1.0f - gg + 2.0f * gg * u);
    float cosTheta = (1.0f + gg * gg - term * term) / (2.0f * gg);
    return clamp(cosTheta, -1.0f, 1.0f);
}

inline float coated_roundtrip_layer_scale(float absCosI,
                                          float absCosO,
                                          float thickness,
                                          float3 coatAlbedo,
                                          float coatG,
                                          int maxDepth,
                                          int nSamples,
                                          thread RNG *rng) {
    (void)coatAlbedo;
    (void)coatG;
    (void)maxDepth;
    (void)nSamples;
    (void)rng;
    absCosI = max(absCosI, 1e-3f);
    absCosO = max(absCosO, 1e-3f);
    // Reference-aligned fallback until full PBRT LayeredBxDF random walk is ported:
    // use deterministic slab transmittance only (no heuristic stochastic boost).
    return exp(-thickness * (1.0f / absCosI + 1.0f / absCosO));
}

inline float coated_layered_uniform_mix(float thickness,
                                        float3 coatAlbedo,
                                        int maxDepth,
                                        int nSamples) {
    (void)thickness;
    (void)coatAlbedo;
    (void)maxDepth;
    (void)nSamples;
    // PBRT LayeredBxDF::PDF returns Lerp(0.9, 1/(4pi), estimatedPDF):
    // constant-term mixture weight is always 0.1.
    return 0.1f;
}

inline float3 equal_area_square_to_sphere(float2 p) {
    if (p.x < 0.0f) {
        p.x = -p.x;
        p.y = 1.0f - p.y;
    } else if (p.x > 1.0f) {
        p.x = 2.0f - p.x;
        p.y = 1.0f - p.y;
    }
    if (p.y < 0.0f) {
        p.x = 1.0f - p.x;
        p.y = -p.y;
    } else if (p.y > 1.0f) {
        p.x = 1.0f - p.x;
        p.y = 2.0f - p.y;
    }

    float u = 2.0f * p.x - 1.0f;
    float v = 2.0f * p.y - 1.0f;
    float up = abs(u), vp = abs(v);

    float signedDistance = 1.0f - (up + vp);
    float d = abs(signedDistance);
    float r = 1.0f - d;

    float phi = ((r == 0.0f ? 1.0f : ((vp - up) / r + 1.0f)) * 0.25f * M_PI_F);
    float z = copysign(1.0f - r * r, signedDistance);
    float xyScale = r * sqrt(max(0.0f, 2.0f - r * r));

    float cosPhi = copysign(cos(phi), u);
    float sinPhi = copysign(sin(phi), v);
    return float3(cosPhi * xyScale, sinPhi * xyScale, z);
}

inline float2 equal_area_sphere_to_square(float3 dIn) {
    float3 d = normalize(dIn);
    float x = abs(d.x), y = abs(d.y), z = abs(d.z);

    float r = sqrt(max(0.0f, 1.0f - z));
    float a = max(x, y), b = min(x, y);
    b = (a == 0.0f) ? 0.0f : (b / a);

    const float t1 = 0.4067585662467884896f * 1e-5f;
    const float t2 = 0.6362265452740161349f;
    const float t3 = 0.6157201789828021349f * 1e-2f;
    const float t4 = -0.2473337332812689441f;
    const float t5 = 0.8817706647753162947f * 1e-1f;
    const float t6 = 0.4190388180291657359f * 1e-1f;
    const float t7 = -0.2513909723434835093f * 1e-1f;
    float phi = b * (t1 + b * (t2 + b * (t3 + b * (t4 + b * (t5 + b * (t6 + b * t7))))));
    if (x < y) phi = 1.0f - phi;

    float v = phi * r;
    float u = r - v;
    if (d.z < 0.0f) {
        float tmp = u;
        u = 1.0f - v;
        v = 1.0f - tmp;
    }

    u = copysign(u, d.x);
    v = copysign(v, d.y);
    return float2(0.5f * (u + 1.0f), 0.5f * (v + 1.0f));
}

inline float3 light_to_world_dir(GPU_Light light, float3 wLight) {
    float3x3 w2l = float3x3(light.worldToLight[0].xyz, light.worldToLight[1].xyz, light.worldToLight[2].xyz);
    return transpose(w2l) * wLight;
}

// Portal sampling helpers for infinite environment lights
// Sample a uniform point on the portal quad (two-triangle decomposition)
inline float3 sample_portal_point(thread RNG* rng, GPU_Light light) {
    float u1 = rand_float(rng);
    float u2 = rand_float(rng);
    // Bilinear interpolation on quad: v0--v1 / v3--v2
    return (1.0f - u1) * ((1.0f - u2) * light.portalV0 + u2 * light.portalV1)
         + u1 * ((1.0f - u2) * light.portalV3 + u2 * light.portalV2);
}

// Compute the solid-angle PDF for a direction through the portal from hitP
inline float portal_direction_pdf(float3 hitP, float3 dir, GPU_Light light) {
    // Ray-plane intersection: t = dot(portalV0 - hitP, portalNormal) / dot(dir, portalNormal)
    float denom = dot(dir, light.portalNormal);
    if (abs(denom) < 1e-8f) return 0.0f;
    float t = dot(light.portalV0 - hitP, light.portalNormal) / denom;
    if (t <= 0.0f) return 0.0f;

    float3 p = hitP + t * dir;

    // Check if p is inside the quad by projecting onto the two edge vectors
    float3 e1 = light.portalV1 - light.portalV0;
    float3 e2 = light.portalV3 - light.portalV0;
    float3 d = p - light.portalV0;
    float u = dot(d, e1) / dot(e1, e1);
    float v = dot(d, e2) / dot(e2, e2);
    if (u < 0.0f || u > 1.0f || v < 0.0f || v > 1.0f) return 0.0f;

    // Convert area PDF to solid-angle PDF: p_sa = d^2 / (cos_theta * area)
    float dist2 = t * t; // |p - hitP|^2 = t^2 since dir is normalized
    float cosTheta = abs(denom);
    return dist2 / (cosTheta * light.portalArea);
}

inline void sample_infinite_light(thread RNG* rng, float3 n, GPU_Light light, texture2d<float> envMap, device float *envMapMarginalCDF, device float *envMapConditionalCDF, float3 hitP, thread float3& L, thread float3& Li, thread float& dist, thread float& p_light) {
    
    if (light.envMapSizeIntegral.z > 0.0f && envMapMarginalCDF && envMapConditionalCDF) {
        int nx = (int)light.envMapSizeIntegral.x;
        int ny = (int)light.envMapSizeIntegral.y;
        if (light.hasPortal && light.portalArea > 0.0f) {
            // One-sample MIS: 50/50 portal vs env map CDF
            float selectU = rand_float(rng);
            if (selectU < 0.5f) {
                // Portal branch: sample uniform point on portal quad
                float3 portalP = sample_portal_point(rng, light);
                float3 dir = normalize(portalP - hitP);
                L = dir;

                // Env map lookup
                float3 wl = normalize((light.worldToLight * float4(dir, 0.0f)).xyz);
                float2 uv = equal_area_sphere_to_square(wl);
                Li = sample_environment_map_nearest(envMap, uv) * light.color;

                // Portal solid-angle PDF
                float portalPdf = portal_direction_pdf(hitP, dir, light);
                // Env map PDF
                int iy = min(max((int)floor(uv.y * ny), 0), ny - 1);
                int ix = min(max((int)floor(uv.x * nx), 0), nx - 1);
                float c0y = envMapMarginalCDF[iy];
                float c1y = envMapMarginalCDF[iy + 1];
                float pdfY = max(0.0f, (c1y - c0y) * ny);
                int rowOffset = iy * (nx + 1);
                float c0x = envMapConditionalCDF[rowOffset + ix];
                float c1x = envMapConditionalCDF[rowOffset + ix + 1];
                float pdfX = max(0.0f, (c1x - c0x) * nx);
                float envPdf = (pdfX * pdfY) / (4.0f * M_PI_F);

                p_light = 0.5f * portalPdf + 0.5f * envPdf;
            } else {
                // Env map CDF branch (existing logic)
                float2 u = float2(rand_float(rng), rand_float(rng));
                Sample2DResult sample2D = samplePiecewiseConstant2D(envMapMarginalCDF, ny, envMapConditionalCDF, nx, u);
                float2 uv = sample2D.value;
                float3 wLight = equal_area_square_to_sphere(uv);
                L = normalize(light_to_world_dir(light, wLight));
                Li = sample_environment_map_nearest(envMap, uv) * light.color;

                float envPdf = sample2D.pdf / (4.0f * M_PI_F);
                float portalPdf = portal_direction_pdf(hitP, L, light);
                p_light = 0.5f * portalPdf + 0.5f * envPdf;
            }

            if (p_light <= 0.0f || isinf(p_light) || isnan(p_light)) {
                Li = float3(0.0f);
                return;
            }
        } else {
            // No portal: standard env map importance sampling
            float2 u = float2(rand_float(rng), rand_float(rng));
            Sample2DResult sample2D = samplePiecewiseConstant2D(envMapMarginalCDF, ny, envMapConditionalCDF, nx, u);
            float2 uv = sample2D.value;
            float3 wLight = equal_area_square_to_sphere(uv);
            L = normalize(light_to_world_dir(light, wLight));
            p_light = sample2D.pdf / (4.0f * M_PI_F);

            if (p_light == 0.0f || isinf(p_light) || isnan(p_light)) {
                Li = float3(0.0f);
                return;
            }

            Li = sample_environment_map_nearest(envMap, uv) * light.color;
        }
    } else {
        // Fallback uniform sphere sampling for infinite lights.
        float u1 = rand_float(rng);
        float u2 = rand_float(rng);
        float z = 1.0f - 2.0f * u1;
        float r = sqrt(max(0.0f, 1.0f - z * z));
        float phi = 2.0f * M_PI_F * u2;
        L = float3(r * cos(phi), r * sin(phi), z);

        p_light = 1.0f / (4.0f * M_PI_F);
        Li = light.color;
        
        if (!is_null_texture(envMap)) {
            float3 d = (light.worldToLight * float4(L, 0.0f)).xyz;
            float2 uv = equal_area_sphere_to_square(d);
            Li = sample_environment_map_nearest(envMap, uv) * light.color;
        }
    }
    dist = 1e30f;
}

inline bool sample_infinite_light_emit(thread RNG* rng,
                                       GPU_Light light,
                                       texture2d<float> envMap,
                                       device float *envMapMarginalCDF,
                                       device float *envMapConditionalCDF,
                                       float3 sceneCenter,
                                       float sceneRadius,
                                       thread float3& origin,
                                       thread float3& dir,
                                       thread float3& power,
                                       thread float& emitPdf) {
    float3 toEnv;
    float dirPdf = 1.0f / (4.0f * M_PI_F);
    if (light.envMapSizeIntegral.z > 0.0f && envMapMarginalCDF && envMapConditionalCDF && !is_null_texture(envMap)) {
        int nx = (int)light.envMapSizeIntegral.x;
        int ny = (int)light.envMapSizeIntegral.y;
        float2 u = float2(rand_float(rng), rand_float(rng));
        Sample2DResult sample2D = samplePiecewiseConstant2D(envMapMarginalCDF, ny, envMapConditionalCDF, nx, u);
        float2 uv = sample2D.value;
        float3 wLight = equal_area_square_to_sphere(uv);
        toEnv = normalize(light_to_world_dir(light, wLight));
        dirPdf = max(sample2D.pdf / (4.0f * M_PI_F), 1e-8f);
        power = sample_environment_map_nearest(envMap, uv) * light.color;
    } else {
        float u1 = rand_float(rng);
        float u2 = rand_float(rng);
        float z = 1.0f - 2.0f * u1;
        float r = sqrt(max(0.0f, 1.0f - z * z));
        float phi = 2.0f * M_PI_F * u2;
        toEnv = normalize(float3(r * cos(phi), r * sin(phi), z));
        power = light.color;
        if (!is_null_texture(envMap)) {
            float3 localD = normalize((light.worldToLight * float4(toEnv, 0.0f)).xyz);
            float2 uv = equal_area_sphere_to_square(localD);
            power = sample_environment_map_nearest(envMap, uv) * light.color;
        }
    }

    dir = normalize(-toEnv);
    float3 tangent = abs(dir.x) > 0.9f ? normalize(cross(float3(0.0f, 1.0f, 0.0f), dir)) : normalize(cross(float3(1.0f, 0.0f, 0.0f), dir));
    float3 bitangent = cross(dir, tangent);
    float2 diskSample = sample_concentric_disk(float2(rand_float(rng), rand_float(rng)));
    float launchRadius = max(sceneRadius, 1e-3f);
    origin = sceneCenter - dir * launchRadius * 2.0f + (diskSample.x * tangent + diskSample.y * bitangent) * launchRadius;
    emitPdf = max(dirPdf / max(M_PI_F * launchRadius * launchRadius, 1e-8f), 1e-8f);
    return !any(isnan(power)) && !any(isinf(power)) && any(power > float3(0.0f));
}

inline bool sample_infinite_light_emit_uniform(thread RNG* rng,
                                               GPU_Light light,
                                               texture2d<float> envMap,
                                               float3 sceneCenter,
                                               float sceneRadius,
                                               thread float3& origin,
                                               thread float3& dir,
                                               thread float3& power,
                                               thread float& emitPdf) {
    float u1 = rand_float(rng);
    float u2 = rand_float(rng);
    float z = 1.0f - 2.0f * u1;
    float r = sqrt(max(0.0f, 1.0f - z * z));
    float phi = 2.0f * M_PI_F * u2;
    float3 toEnv = normalize(float3(r * cos(phi), r * sin(phi), z));

    power = light.color;
    if (!is_null_texture(envMap)) {
        float3 localD = normalize((light.worldToLight * float4(toEnv, 0.0f)).xyz);
        float2 uv = equal_area_sphere_to_square(localD);
        power = sample_environment_map_nearest(envMap, uv) * light.color;
    }

    dir = normalize(-toEnv);
    float3 tangent = abs(dir.x) > 0.9f ? normalize(cross(float3(0.0f, 1.0f, 0.0f), dir)) : normalize(cross(float3(1.0f, 0.0f, 0.0f), dir));
    float3 bitangent = cross(dir, tangent);
    float2 diskSample = sample_concentric_disk(float2(rand_float(rng), rand_float(rng)));
    float launchRadius = max(sceneRadius, 1e-3f);
    origin = sceneCenter - dir * launchRadius * 2.0f + (diskSample.x * tangent + diskSample.y * bitangent) * launchRadius;
    emitPdf = (1.0f / (4.0f * M_PI_F)) / max(M_PI_F * launchRadius * launchRadius, 1e-8f);
    return !any(isnan(power)) && !any(isinf(power)) && any(power > float3(0.0f));
}

inline void sample_area_light(thread RNG* rng,
                              float3 hitP,
                              GPU_Light light,
                              thread float3& L,
                              thread float3& Li,
                              thread float& dist,
                              thread float& p_light,
                              thread float3& pLightOut,
                              thread float3& nLightOut) {
    float area = max(0.0f, light.coneAngles.x);
    int shapeType = (int)round(light.coneAngles.y); // 0: disk approx, 1: sphere approx
    if (area <= 0.0f) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }
    
    float3 pLight;
    float3 nLight;
    if (shapeType == 1) {
        // Sphere fallback: infer radius from area and sample uniformly on sphere.
        float radius = sqrt(max(1e-8f, area) * (1.0f / (4.0f * M_PI_F)));
        float u1 = rand_float(rng);
        float u2 = rand_float(rng);
        float z = 1.0f - 2.0f * u1;
        float r = sqrt(max(0.0f, 1.0f - z * z));
        float phi = 2.0f * M_PI_F * u2;
        float3 d = float3(r * cos(phi), r * sin(phi), z);
        nLight = normalize(d);
        pLight = light.position + radius * d;
    } else {
        // Generic fallback: approximate emitter as a disk with matching area.
        nLight = normalize(light.direction);
        if (length(nLight) < 1e-6f || isnan(nLight.x) || isnan(nLight.y) || isnan(nLight.z)) {
            nLight = float3(0.0f, 1.0f, 0.0f);
        }
        float3 t1 = (abs(nLight.x) > 0.1f) ? normalize(cross(float3(0, 1, 0), nLight))
                                           : normalize(cross(float3(1, 0, 0), nLight));
        float3 t2 = cross(nLight, t1);
        float radius = sqrt(area / M_PI_F);
        float u1 = rand_float(rng);
        float u2 = rand_float(rng);
        float rr = sqrt(u1) * radius;
        float phi = 2.0f * M_PI_F * u2;
        float2 d = float2(rr * cos(phi), rr * sin(phi));
        pLight = light.position + d.x * t1 + d.y * t2;
    }

    nLightOut = nLight;
    pLightOut = pLight;
    float3 toLight = pLight - hitP;
    dist = length(toLight);
    if (dist <= 1e-6f) {
        L = nLight;
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        return;
    }
    
    L = toLight / dist;
    float rawCosThetaLight = dot(nLight, -L);
    float cosThetaLight = light.twoSided ? abs(rawCosThetaLight) : max(0.0f, rawCosThetaLight);
    
    // Uniform area sampling: pA = 1/area, convert through geometry term.
    if (cosThetaLight > 0.0f) {
        Li = light.color;
        p_light = max(0.0f, (dist * dist) / max(cosThetaLight * area, 1e-8f));
    } else {
        Li = float3(0.0f);
        p_light = 0.0f;
    }
}

inline void sample_area_light(thread RNG* rng,
                              float3 hitP,
                              GPU_Light light,
                              thread float3& L,
                              thread float3& Li,
                              thread float& dist,
                              thread float& p_light) {
    float3 pLightDummy, nLightDummy;
    sample_area_light(rng, hitP, light, L, Li, dist, p_light, pLightDummy, nLightDummy);
}

inline float emissive_triangle_cos_theta(GPU_EmissiveTriangle tri, float3 L) {
    float3 nLight = normalize(cross(tri.p1 - tri.p0, tri.p2 - tri.p0));
    bool twoSided = tri.twoSidedFlag > 0.5f;
    float cosTheta = dot(nLight, -L);
    return twoSided ? abs(cosTheta) : max(0.0f, cosTheta);
}

inline void sample_emissive_triangle(thread RNG* rng,
                                     float3 hitP,
                                     device GPU_EmissiveTriangle *emissiveTriangles,
                                     device float *emissiveTriangleCDF,
                                     uint emissiveTriangleCount,
                                     float uPick,
                                     thread float3& L,
                                     thread float3& Li,
                                     thread float& dist,
                                     thread float& p_light,
                                     thread float3& pLightOut,
                                     thread float3& nLightOut) {
    if (emissiveTriangleCount == 0) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }
    
    uPick = clamp(uPick, 0.0f, 0.99999994f);
    uint first = 0;
    uint len = emissiveTriangleCount;
    while (len > 0) {
        uint halfLen = len >> 1;
        uint middle = first + halfLen;
        if (emissiveTriangleCDF[middle] < uPick) {
            first = middle + 1;
            len -= halfLen + 1;
        } else {
            len = halfLen;
        }
    }
    uint triIndex = min(first, emissiveTriangleCount - 1);
    GPU_EmissiveTriangle tri = emissiveTriangles[triIndex];
    if (tri.area <= 1e-8f) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }
    
    float u1 = rand_float(rng);
    float u2 = rand_float(rng);
    float su1 = sqrt(u1);
    float b0 = 1.0f - su1;
    float b1 = su1 * (1.0f - u2);
    float b2 = su1 * u2;
    
    float3 pLight = tri.p0 * b0 + tri.p1 * b1 + tri.p2 * b2;
    pLightOut = pLight;
    float3 toLight = pLight - hitP;
    dist = length(toLight);
    if (dist <= 1e-6f) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }
    L = toLight / dist;
    
    float3 nLight = normalize(cross(tri.p1 - tri.p0, tri.p2 - tri.p0));
    nLightOut = nLight;
    float cosThetaLight = emissive_triangle_cos_theta(tri, L);
    if (cosThetaLight <= 0.0f) {
        Li = float3(0.0f);
        p_light = 0.0f;
        return;
    }
    
    float cdfHi = emissiveTriangleCDF[triIndex];
    float cdfLo = (triIndex > 0) ? emissiveTriangleCDF[triIndex - 1] : 0.0f;
    float triPMF = max(0.0f, cdfHi - cdfLo);
    float pA = triPMF * (1.0f / tri.area);
    p_light = max(0.0f, pA * dist * dist / max(cosThetaLight, 1e-8f));
    Li = tri.emission;
}

inline void sample_emissive_triangle(thread RNG* rng,
                                     float3 hitP,
                                     device GPU_EmissiveTriangle *emissiveTriangles,
                                     device float *emissiveTriangleCDF,
                                     uint emissiveTriangleCount,
                                     float uPick,
                                     thread float3& L,
                                     thread float3& Li,
                                     thread float& dist,
                                     thread float& p_light) {
    float3 pLightDummy, nLightDummy;
    sample_emissive_triangle(rng, hitP, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick,
                             L, Li, dist, p_light, pLightDummy, nLightDummy);
}

inline void sample_emissive_triangle_for_light(thread RNG* rng,
                                               float3 hitP,
                                               device GPU_EmissiveTriangle *emissiveTriangles,
                                               device float *emissiveTriangleCDF,
                                               uint emissiveTriangleCount,
                                               uint start,
                                               uint end,
                                               float uPick,
                                               thread float3& L,
                                               thread float3& Li,
                                               thread float& dist,
                                               thread float& p_light,
                                               thread float3& pLightOut,
                                               thread float3& nLightOut) {
    if (start >= end || end > emissiveTriangleCount) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }

    float cdfStart = (start > 0u) ? emissiveTriangleCDF[start - 1u] : 0.0f;
    float cdfEnd = emissiveTriangleCDF[end - 1u];
    if (!(cdfEnd > cdfStart)) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }

    uPick = clamp(uPick, 0.0f, 0.99999994f);
    float target = mix(cdfStart, cdfEnd, uPick);
    uint first = start;
    uint len = end - start;
    while (len > 0u) {
        uint halfLen = len >> 1;
        uint middle = first + halfLen;
        if (emissiveTriangleCDF[middle] < target) {
            first = middle + 1u;
            len -= halfLen + 1u;
        } else {
            len = halfLen;
        }
    }
    uint selected = min(first, end - 1u);

    GPU_EmissiveTriangle tri = emissiveTriangles[selected];
    if (tri.area <= 1e-8f) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }

    float u1 = rand_float(rng);
    float u2 = rand_float(rng);
    float su1 = sqrt(u1);
    float b0 = 1.0f - su1;
    float b1 = su1 * (1.0f - u2);
    float b2 = su1 * u2;

    float3 pLight = tri.p0 * b0 + tri.p1 * b1 + tri.p2 * b2;
    pLightOut = pLight;
    float3 toLight = pLight - hitP;
    dist = length(toLight);
    if (dist <= 1e-6f) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }
    L = toLight / dist;

    float3 nLight = normalize(cross(tri.p1 - tri.p0, tri.p2 - tri.p0));
    nLightOut = nLight;
    float cosThetaLight = emissive_triangle_cos_theta(tri, L);
    if (cosThetaLight <= 0.0f) {
        Li = float3(0.0f);
        p_light = 0.0f;
        return;
    }

    float cdfHi = emissiveTriangleCDF[selected];
    float cdfLo = (selected > start) ? emissiveTriangleCDF[selected - 1u] : cdfStart;
    float conditionalPMF = max(1e-8f, (cdfHi - cdfLo) / max(cdfEnd - cdfStart, 1e-8f));
    float pA = conditionalPMF / max(tri.area, 1e-8f);
    p_light = max(0.0f, pA * dist * dist / max(cosThetaLight, 1e-8f));
    Li = tri.emission;
}

inline bool sample_emissive_triangle_index_for_light_area(device GPU_EmissiveTriangle *emissiveTriangles,
                                                          uint emissiveTriangleCount,
                                                          uint start,
                                                          uint end,
                                                          float uPick,
                                                          thread uint& selected,
                                                          thread float& conditionalPMF,
                                                          thread float& totalArea) {
    if (emissiveTriangleCount == 0u) return false;
    if (start >= end || end > emissiveTriangleCount) {
        start = 0u;
        end = emissiveTriangleCount;
    }

    totalArea = 0.0f;
    for (uint i = start; i < end; ++i) {
        totalArea += max(0.0f, emissiveTriangles[i].area);
    }
    if (!(totalArea > 1e-8f)) return false;

    uPick = clamp(uPick, 0.0f, 0.99999994f);
    float target = uPick * totalArea;
    float accum = 0.0f;
    selected = end - 1u;
    for (uint i = start; i < end; ++i) {
        accum += max(0.0f, emissiveTriangles[i].area);
        if (target <= accum) {
            selected = i;
            break;
        }
    }

    float area = max(0.0f, emissiveTriangles[selected].area);
    if (!(area > 1e-8f)) return false;
    conditionalPMF = max(1e-8f, area / totalArea);
    return true;
}

inline void sample_emissive_triangle_for_light_area(thread RNG* rng,
                                                    float3 hitP,
                                                    device GPU_EmissiveTriangle *emissiveTriangles,
                                                    uint emissiveTriangleCount,
                                                    uint start,
                                                    uint end,
                                                    float uPick,
                                                    thread float3& L,
                                                    thread float3& Li,
                                                    thread float& dist,
                                                    thread float& p_light,
                                                    thread float3& pLightOut,
                                                    thread float3& nLightOut) {
    uint selected = 0u;
    float triPMF = 0.0f;
    float totalArea = 0.0f;
    if (!sample_emissive_triangle_index_for_light_area(emissiveTriangles, emissiveTriangleCount,
                                                       start, end, uPick,
                                                       selected, triPMF, totalArea)) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }

    GPU_EmissiveTriangle tri = emissiveTriangles[selected];
    float u1 = rand_float(rng);
    float u2 = rand_float(rng);
    float su1 = sqrt(u1);
    float b0 = 1.0f - su1;
    float b1 = su1 * (1.0f - u2);
    float b2 = su1 * u2;

    float3 pLight = tri.p0 * b0 + tri.p1 * b1 + tri.p2 * b2;
    pLightOut = pLight;
    float3 toLight = pLight - hitP;
    dist = length(toLight);
    if (dist <= 1e-6f) {
        L = float3(0.0f, 1.0f, 0.0f);
        Li = float3(0.0f);
        dist = 1e30f;
        p_light = 0.0f;
        pLightOut = hitP;
        nLightOut = float3(0.0f, 1.0f, 0.0f);
        return;
    }
    L = toLight / dist;

    float3 nLight = normalize(cross(tri.p1 - tri.p0, tri.p2 - tri.p0));
    nLightOut = nLight;
    float cosThetaLight = emissive_triangle_cos_theta(tri, L);
    if (cosThetaLight <= 0.0f) {
        Li = float3(0.0f);
        p_light = 0.0f;
        return;
    }

    float pA = 1.0f / max(totalArea, 1e-8f);
    p_light = max(0.0f, pA * dist * dist / max(cosThetaLight, 1e-8f));
    Li = tri.emission;
}

inline bool sample_emissive_triangle_index_for_light(device float *emissiveTriangleCDF,
                                                     uint emissiveTriangleCount,
                                                     uint start,
                                                     uint end,
                                                     float uPick,
                                                     thread uint& selected,
                                                     thread float& conditionalPMF) {
    if (emissiveTriangleCount == 0u) return false;
    if (start >= end || end > emissiveTriangleCount) {
        start = 0u;
        end = emissiveTriangleCount;
    }

    float cdfStart = (start > 0u) ? emissiveTriangleCDF[start - 1u] : 0.0f;
    float cdfEnd = emissiveTriangleCDF[end - 1u];
    if (!(cdfEnd > cdfStart)) return false;

    uPick = clamp(uPick, 0.0f, 0.99999994f);
    float target = mix(cdfStart, cdfEnd, uPick);
    uint first = start;
    uint len = end - start;
    while (len > 0u) {
        uint halfLen = len >> 1;
        uint middle = first + halfLen;
        if (emissiveTriangleCDF[middle] < target) {
            first = middle + 1u;
            len -= halfLen + 1u;
        } else {
            len = halfLen;
        }
    }

    selected = min(first, end - 1u);
    float cdfHi = emissiveTriangleCDF[selected];
    float cdfLo = (selected > start) ? emissiveTriangleCDF[selected - 1u] : cdfStart;
    conditionalPMF = max(1e-8f, (cdfHi - cdfLo) / max(cdfEnd - cdfStart, 1e-8f));
    return true;
}

// PBRT v4 path regularization: roughen delta/near-delta BSDFs after first non-specular bounce.
// TrowbridgeReitzDistribution::Regularize() from pbrt-v4/src/pbrt/util/scattering.h
inline void regularize_distribution(thread float &alpha_x, thread float &alpha_y) {
    if (alpha_x < 0.3f)
        alpha_x = clamp(2.0f * alpha_x, 0.1f, 0.3f);
    if (alpha_y < 0.3f)
        alpha_y = clamp(2.0f * alpha_y, 0.1f, 0.3f);
}

inline bool regularize_path_bsdfs(uint renderOptions) {
    return (renderOptions & GPU_RENDER_OPTION_REGULARIZE_PATH_BSDFS) != 0u;
}

inline float3 clamp_firefly(float3 L, float maxLuminance) {
    float lum = 0.2126f * L.x + 0.7152f * L.y + 0.0722f * L.z;
    if (lum > maxLuminance) {
        return L * (maxLuminance / lum);
    }
    return L;
}

inline float spectrum_average(float4 s) {
    return 0.25f * (s.x + s.y + s.z + s.w);
}

inline float spectrum_max_component(float4 s) {
    return max(max(s.x, s.y), max(s.z, s.w));
}

inline bool apply_russian_roulette(thread RNG* rng,
                                   uint pathDepth,
                                   device GPU_SampledSpectrum* throughput,
                                   float4 r_u,
                                   float etaScale) {
    if (pathDepth < 1u) return true;
    float invRU = 1.0f / max(spectrum_average(max(r_u, float4(0.0f))), 1e-8f);
    float4 rrBeta = throughput->values * etaScale * invRU;
    float maxBeta = spectrum_max_component(rrBeta);
    if (maxBeta < 1.0f) {
        float q = max(0.0f, 1.0f - maxBeta);
        if (rand_float(rng) < q) {
            return false;
        }
        throughput->values /= max(1.0f - q, 1e-8f);
    }
    return true;
}

inline float power_heuristic(float pA, float pB) {
    float a2 = pA * pA;
    float b2 = pB * pB;
    float denom = a2 + b2;
    return (denom > 0.0f) ? (a2 / denom) : 1.0f;
}

inline float infinite_light_direction_pdf(float3 wWorld,
                                          GPU_Light light,
                                          texture2d<float> envMap,
                                          device float *envMapMarginalCDF,
                                          device float *envMapConditionalCDF,
                                          float3 hitP) {
    if (light.type != 2) return 0.0f;
    if (is_null_texture(envMap)) return 0.0f;
    if (!envMapMarginalCDF || !envMapConditionalCDF) return 0.0f;
    if (light.envMapSizeIntegral.z <= 0.0f) return 0.0f;

    int nx = (int)light.envMapSizeIntegral.x;
    int ny = (int)light.envMapSizeIntegral.y;
    if (nx <= 0 || ny <= 0) return 0.0f;

    float3 wl = normalize((light.worldToLight * float4(wWorld, 0.0f)).xyz);
    float2 uv = equal_area_sphere_to_square(wl);
    float u = uv.x;
    float v = uv.y;

    int iy = min(max((int)floor(v * ny), 0), ny - 1);
    int ix = min(max((int)floor(u * nx), 0), nx - 1);

    float c0y = envMapMarginalCDF[iy];
    float c1y = envMapMarginalCDF[iy + 1];
    float pdfY = max(0.0f, (c1y - c0y) * ny);

    int rowOffset = iy * (nx + 1);
    float c0x = envMapConditionalCDF[rowOffset + ix];
    float c1x = envMapConditionalCDF[rowOffset + ix + 1];
    float pdfX = max(0.0f, (c1x - c0x) * nx);

    float envPdf = (pdfX * pdfY) / (4.0f * M_PI_F);

    if (light.hasPortal && light.portalArea > 0.0f) {
        float pPdf = portal_direction_pdf(hitP, normalize(wWorld), light);
        return 0.5f * pPdf + 0.5f * envPdf;
    }
    return envPdf;
}

inline int resolve_transmitted_medium(bool entering, int currentMediumIndex, int insideMediumIndex, int outsideMediumIndex) {
    int target = entering ? insideMediumIndex : outsideMediumIndex;
    if (target >= 0) return target;

    int otherSide = entering ? outsideMediumIndex : insideMediumIndex;
    if (otherSide >= 0) {
        return (currentMediumIndex == otherSide) ? -1 : otherSide;
    }

    return currentMediumIndex;
}

inline float3 spawn_surface_ray_origin(float3 p, float3 geomN, float3 shadingN, float3 w) {
    float3 ng = normalize(geomN);
    if (!all(isfinite(ng)) || length(ng) < 1e-6f) {
        ng = normalize(shadingN);
    }
    if (!all(isfinite(ng)) || length(ng) < 1e-6f) {
        ng = float3(0.0f, 1.0f, 0.0f);
    }
    float side = (dot(w, ng) >= 0.0f) ? 1.0f : -1.0f;
    float max_coord = max(max(abs(p.x), abs(p.y)), abs(p.z));
    float epsilon = max(max_coord * 1e-5f, 5e-5f);
    return p + ng * (epsilon * side);
}

inline void setup_shadow_segment(float3 p,
                                 float3 geomN,
                                 float3 shadingN,
                                 float3 L,
                                 float dist,
                                 bool hasLightEndpoint,
                                 float3 pLight,
                                 float3 nLight,
                                 thread float3& shadowOrigin,
                                 thread float3& shadowDirection,
                                 thread float& shadowMaxDistance) {
    shadowOrigin = spawn_surface_ray_origin(p, geomN, shadingN, L);
    
    if (!hasLightEndpoint) {
        shadowDirection = normalize(L);
        float3 pf = shadowOrigin;
        float3 toLightInitial = p + L * dist;
        float d = length(toLightInitial - pf);
        shadowMaxDistance = max(d, 1e-4f);
        return;
    }

    float3 ln = normalize(nLight);
    if (!all(isfinite(ln)) || length(ln) < 1e-6f) {
        ln = -L;
    }
    
    float3 pLightOffset = spawn_surface_ray_origin(pLight, ln, ln, -L);
    float3 toLight = pLightOffset - shadowOrigin;
    float d = length(toLight);
    
    if (d <= 1e-6f) {
        shadowDirection = normalize(L);
        shadowMaxDistance = 1e-4f;
        return;
    }
    
    shadowDirection = toLight / d;
    shadowMaxDistance = max(d, 1e-4f);
}

// ---------------------------------------------------------------------------------------------------------
// Analytic Intersection Functions
// ---------------------------------------------------------------------------------------------------------

// Solve quadratic equation A*t^2 + B*t + C = 0
inline bool solve_quadratic(float A, float B, float C, thread float& t0, thread float& t1) {
    float discrim = B * B - 4.0f * A * C;
    if (discrim < 0.0f) return false;
    float rootDiscrim = sqrt(discrim);
    float q = (B < 0.0f) ? -0.5f * (B - rootDiscrim) : -0.5f * (B + rootDiscrim);
    t0 = q / A;
    t1 = C / q;
    if (t0 > t1) {
        float temp = t0;
        t0 = t1;
        t1 = temp;
    }
    return true;
}

inline bool analytic_intersection_eval(raytracing::ray ray,
                                       uint userID,
                                       uint primitiveID,
                                       device GPU_InstanceData* instanceData,
                                       device GPU_AnalyticShape* analyticShapes,
                                       uint numAnalyticShapes,
                                       float minDistance,
                                       float maxDistance,
                                       thread float& tHitOut,
                                       thread float2& uvOut,
                                       thread float3& localNOut) {
    GPU_InstanceData inst = instanceData[userID];
    uint vOffset = inst.vertexOffset;
    if ((vOffset & 0x80000000) == 0) return false; // Not an analytic shape
    
    uint shapeIndex = (vOffset & 0x7FFFFFFF) + primitiveID;
    if (shapeIndex >= numAnalyticShapes) return false;
    
    device GPU_AnalyticShape& shape = analyticShapes[shapeIndex];
    float4x4 worldToObject = float4x4(float4(shape.worldToObject[0], 0.0f),
                                      float4(shape.worldToObject[1], 0.0f),
                                      float4(shape.worldToObject[2], 0.0f),
                                      float4(shape.worldToObject[3], 1.0f));
    
    // Transform ray to local space
    float3 localOrigin = (worldToObject * float4(ray.origin, 1.0f)).xyz;
    float3 localDir = (worldToObject * float4(ray.direction, 0.0f)).xyz;
    
    float tHit = -1.0f;
    float3 localP = float3(0.0f);
    float3 localN = float3(0.0f);
    float2 uv = float2(0.0f);
    
    if (shape.type == 0) {
        // --- SPHERE ---
        float radius = shape.radius;
        float zMin = shape.zMin;
        float zMax = shape.zMax;
        float phiMax = shape.phiMax;
        
        float dx = localDir.x, dy = localDir.y, dz = localDir.z;
        float ox = localOrigin.x, oy = localOrigin.y, oz = localOrigin.z;
        float a = dx * dx + dy * dy + dz * dz;
        float b = 2.0f * (dx * ox + dy * oy + dz * oz);
        float c = ox * ox + oy * oy + oz * oz - radius * radius;
        
        float t0, t1;
        if (!solve_quadratic(a, b, c, t0, t1)) return false;
        if (t0 > maxDistance || t1 <= 0.0f) return false;
        float tShape = t0;
        if (tShape <= 0.0f) {
            tShape = t1;
            if (tShape > maxDistance) return false;
        }
        
        // Refine intersection and test clipping
        localP = localOrigin + localDir * tShape;
        localP *= radius / distance(localP, float3(0,0,0));
        if (localP.x == 0.0f && localP.y == 0.0f) localP.x = 1e-5f * radius;
        float phi = atan2(localP.y, localP.x);
        if (phi < 0.0f) phi += 2.0f * M_PI_F;
        
        if ((zMin > -radius && localP.z < zMin) ||
            (zMax < radius && localP.z > zMax) || phi > phiMax) {
            if (tShape == t1 || t1 > maxDistance) return false;
            tShape = t1;
            localP = localOrigin + localDir * tShape;
            localP *= radius / distance(localP, float3(0,0,0));
            if (localP.x == 0.0f && localP.y == 0.0f) localP.x = 1e-5f * radius;
            phi = atan2(localP.y, localP.x);
            if (phi < 0.0f) phi += 2.0f * M_PI_F;
            if ((zMin > -radius && localP.z < zMin) ||
                (zMax < radius && localP.z > zMax) || phi > phiMax) {
                return false;
            }
        }
        tHit = tShape;
        localN = normalize(localP);
        float u = phi / phiMax;
        float theta = acos(clamp(localP.z / radius, -1.0f, 1.0f));
        float v = (theta - acos(clamp(zMin / radius, -1.0f, 1.0f))) /
                  (acos(clamp(zMax / radius, -1.0f, 1.0f)) - acos(clamp(zMin / radius, -1.0f, 1.0f)));
        uv = float2(u, v);
        
    } else if (shape.type == 1) {
        // --- CYLINDER ---
        float radius = shape.radius;
        float zMin = shape.zMin;
        float zMax = shape.zMax;
        float phiMax = shape.phiMax;

        float dx = localDir.x, dy = localDir.y;
        float ox = localOrigin.x, oy = localOrigin.y;
        float a = dx * dx + dy * dy;
        float b = 2.0f * (dx * ox + dy * oy);
        float c = ox * ox + oy * oy - radius * radius;
        
        float t0, t1;
        if (!solve_quadratic(a, b, c, t0, t1)) return false;
        if (t0 > maxDistance || t1 <= 0.0f) return false;
        float tShape = t0;
        if (tShape <= 0.0f) {
            tShape = t1;
            if (tShape > maxDistance) return false;
        }
        
        localP = localOrigin + localDir * tShape;
        float phi = atan2(localP.y, localP.x);
        if (phi < 0.0f) phi += 2.0f * M_PI_F;
        
        if (localP.z < zMin || localP.z > zMax || phi > phiMax) {
            if (tShape == t1 || t1 > maxDistance) return false;
            tShape = t1;
            localP = localOrigin + localDir * tShape;
            phi = atan2(localP.y, localP.x);
            if (phi < 0.0f) phi += 2.0f * M_PI_F;
            if (localP.z < zMin || localP.z > zMax || phi > phiMax) return false;
        }
        tHit = tShape;
        localN = normalize(float3(localP.x, localP.y, 0.0f));
        float u = phi / phiMax;
        float v = (zMax - localP.z) / (zMax - zMin);
        uv = float2(u, v);
        
    } else if (shape.type == 2) {
        // --- DISK ---
        float radius = shape.radius;
        float innerRadius = shape.zMin;
        float height = shape.zMax;
        float phiMax = shape.phiMax;
        
        if (abs(localDir.z) < 1e-7f) return false;
        float tShape = (height - localOrigin.z) / localDir.z;
        if (tShape <= 0.0f || tShape > maxDistance) return false;
        
        localP = localOrigin + localDir * tShape;
        float dist2 = localP.x * localP.x + localP.y * localP.y;
        if (dist2 > radius * radius || dist2 < innerRadius * innerRadius) return false;
        
        float phi = atan2(localP.y, localP.x);
        if (phi < 0.0f) phi += 2.0f * M_PI_F;
        if (phi > phiMax) return false;
        
        tHit = tShape;
        localN = normalize(float3(0.0f, 0.0f, 1.0f));
        
        float u = phi / phiMax;
        float R = sqrt(dist2);
        float v = (radius - R) / (radius - innerRadius);
        uv = float2(u, v);
    } else if (shape.type == 3) {
        // --- CUBIC CURVE ---
        // Native curve records store world-space Bezier control points in
        // objectToWorld[0..3], with width0/width1 in radius/zMin.
        float3 cp0 = shape.objectToWorld[0];
        float3 cp1 = shape.objectToWorld[1];
        float3 cp2 = shape.objectToWorld[2];
        float3 cp3 = shape.objectToWorld[3];
        float width0 = max(shape.radius, 1e-8f);
        float width1 = max(shape.zMin, 1e-8f);

        float bestT = maxDistance;
        float bestU = 0.0f;
        float3 bestCenter = float3(0.0f);
        float3 bestTangent = float3(0.0f, 1.0f, 0.0f);
        constexpr int curveSegments = 12;

        float3 prevP = cp0;
        for (int i = 0; i < curveSegments; ++i) {
            float u0 = float(i) / float(curveSegments);
            float u1 = float(i + 1) / float(curveSegments);
            float omt = 1.0f - u1;
            float3 nextP = omt * omt * omt * cp0 +
                           3.0f * omt * omt * u1 * cp1 +
                           3.0f * omt * u1 * u1 * cp2 +
                           u1 * u1 * u1 * cp3;
            float3 seg = nextP - prevP;
            float segLen2 = dot(seg, seg);
            if (segLen2 <= 1e-14f) {
                prevP = nextP;
                continue;
            }

            float3 d1 = ray.direction;
            float3 r0 = ray.origin - prevP;
            float a = max(dot(d1, d1), 1e-8f);
            float b = dot(d1, seg);
            float c = dot(d1, r0);
            float e = segLen2;
            float f = dot(seg, r0);
            float denom = a * e - b * b;
            float segU = 0.0f;
            if (abs(denom) > 1e-10f) {
                segU = clamp((a * f - b * c) / denom, 0.0f, 1.0f);
            }

            float3 center = prevP + seg * segU;
            float tRay = dot(center - ray.origin, d1) / a;
            if (tRay > minDistance && tRay < bestT) {
                float curveU = mix(u0, u1, segU);
                float radius = 0.5f * mix(width0, width1, curveU);
                float3 pRay = ray.origin + d1 * tRay;
                float3 delta = pRay - center;
                if (dot(delta, delta) <= radius * radius) {
                    bestT = tRay;
                    bestU = curveU;
                    bestCenter = center;
                    bestTangent = normalize(seg);
                }
            }
            prevP = nextP;
        }

        if (bestT >= maxDistance) return false;
        tHit = bestT;
        float3 pHitWorld = ray.origin + ray.direction * bestT;
        float3 radial = pHitWorld - bestCenter;
        if (dot(radial, radial) <= 1e-14f) {
            float3 helper = abs(bestTangent.y) < 0.99f ? float3(0.0f, 1.0f, 0.0f) : float3(1.0f, 0.0f, 0.0f);
            radial = normalize(cross(bestTangent, helper));
        } else {
            radial = normalize(radial);
        }
        float3 helper = abs(bestTangent.y) < 0.99f ? float3(0.0f, 1.0f, 0.0f) : float3(1.0f, 0.0f, 0.0f);
        float3 refNormal = normalize(cross(bestTangent, helper));
        float h = clamp(dot(radial, refNormal), -1.0f, 1.0f);
        localN = radial;
        uv = float2(bestU, 0.5f * (h + 1.0f));
    }
    
    if (tHit > minDistance && tHit < maxDistance) {
        tHitOut = tHit;
        uvOut = uv;
        if (shape.type == 3) {
            localNOut = normalize(localN);
        } else {
            float3x3 w2o3x3 = float3x3(shape.worldToObject[0].xyz, shape.worldToObject[1].xyz, shape.worldToObject[2].xyz);
            localNOut = normalize(transpose(w2o3x3) * localN);
        }
        if (shape.reverseOrientation) localNOut = -localNOut;
        return true;
    }
    
    return false;
}

inline bool shadow_ray_unoccluded_alpha(
    raytracing::ray shadowRay,
    raytracing::instance_acceleration_structure accel,
    device GPU_InstanceData *instanceData,
    device GPU_Material *materials,
    device uint *indices,
    device float2 *uvs,
    array<texture2d<float>, 127> textures,
    uint mask
) {
    raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
    q.reset(shadowRay, accel, mask);

    while (q.next()) {
        if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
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
                    float b_w = 1.0f - bary.x - bary.y;
                    float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                    float alphaVal = sample_texture_wrap(textures[mat.alphaTexIndex], texture_uv_transform(hitUV, mat.alphaTexTransform), mat.alphaWrapMode).x;
                    if (alphaVal < 0.5f) continue;
                }
            }
            q.commit_triangle_intersection();
        } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
            q.commit_bounding_box_intersection(q.get_ray_min_distance());
        }
    }

    return q.get_committed_intersection_type() == raytracing::intersection_type::none;
}

inline bool sppm_shadow_unoccluded_alpha_glass(
    raytracing::ray initialShadowRay,
    raytracing::instance_acceleration_structure accel,
    device GPU_InstanceData *instanceData,
    device GPU_Material *materials,
    device uint *indices,
    device float2 *uvs,
    device GPU_AnalyticShape *analyticShapes,
    uint numAnalyticShapes,
    array<texture2d<float>, 119> textures
) {
    float3 shadowOrig = initialShadowRay.origin;
    float3 shadowDir = initialShadowRay.direction;
    float shadowMaxDist = initialShadowRay.max_distance;

    for (int shadowBounce = 0; shadowBounce < 16; shadowBounce++) {
        raytracing::ray shadowRay;
        shadowRay.origin = shadowOrig;
        shadowRay.direction = shadowDir;
        shadowRay.min_distance = initialShadowRay.min_distance;
        shadowRay.max_distance = shadowMaxDist;

        raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
        q.reset(shadowRay, accel, 0xFF);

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
                        float b_w = 1.0f - bary.x - bary.y;
                        float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                        float alphaVal = sample_texture_wrap(textures[mat.alphaTexIndex], texture_uv_transform(hitUV, mat.alphaTexTransform), mat.alphaWrapMode).x;
                        if (alphaVal < 0.5f) continue;
                    }
                }
                q.commit_triangle_intersection();
            } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
                float tHit;
                float2 uv;
                float3 localN;
                if (analytic_intersection_eval(shadowRay, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes,
                                               q.get_ray_min_distance(), q.get_committed_distance(), tHit, uv, localN)) {
                    q.commit_bounding_box_intersection(tHit);
                }
            }
        }

        if (q.get_committed_intersection_type() == raytracing::intersection_type::none) {
            return true;
        }

        uint instId = q.get_committed_user_instance_id();
        GPU_InstanceData inst = instanceData[instId];
        int matIdx = inst.materialIndex;
        if (matIdx >= 0) {
            GPU_Material mat = materials[matIdx];
            if (mat.type == 2 || mat.type == 5) {
                float t = q.get_committed_distance();
                shadowOrig += shadowDir * (t + 2e-4f);
                shadowMaxDist -= (t + 2e-4f);
                if (shadowMaxDist <= 0.0f) return false;
                continue;
            }
        }

        return false;
    }

    return false;
}

inline float4 bdpt_connection_medium_transmittance(float3 origin,
                                                   float3 direction,
                                                   float distance,
                                                   int mediumIndex,
                                                   device GPU_Medium *media,
                                                   uint mediumSlotCount,
                                                   float4 lambda,
                                                   device const float *rgb2specData,
                                                   device const float *majorantGridData,
                                                   array<texture3d<float>, 8> mediumTextures,
                                                   thread RNG *rng) {
    (void)majorantGridData;
    if (mediumIndex < 0 || uint(mediumIndex) >= mediumSlotCount || distance <= 1e-6f) {
        return float4(1.0f);
    }

    GPU_Medium medium = media[mediumIndex];
    float3 sigma_a = max(medium.sigma_a, float3(0.0f));
    float3 sigma_s = max(medium.sigma_s, float3(0.0f));
    float3 sigma_t = sigma_a + sigma_s;
    float4 sigma_t_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_t, lambda, rgb2specData);

    if (medium.type == 0) {
        return exp(-sigma_t_spectral * distance);
    }

    float sigma_t_rgb_max = max(max(sigma_t.x, sigma_t.y), sigma_t.z);
    float sigma_t_sample_maj = max(0.0f, sigma_t_spectral[0]);
    float majorantSpectralScale = (sigma_t_rgb_max > 1e-8f) ? (sigma_t_sample_maj / sigma_t_rgb_max) : 0.0f;
    float majorant = max(0.0f, medium.maxDensity * majorantSpectralScale);
    if (medium.type == 2) {
        majorant = max(0.0f, medium.maxDensity);
    }
    if (!(majorant > 1e-8f) || !isfinite(majorant)) {
        return float4(1.0f);
    }

    float4 Tr = float4(1.0f);
    float t = 0.0f;
    for (uint i = 0; i < 256; i++) {
        t += -log(max(1e-8f, 1.0f - rand_float(rng))) / majorant;
        if (t >= distance) break;

        float3 pWorld = origin + direction * t;
        float3 uvw = (medium.worldToMedium * float4(pWorld, 1.0f)).xyz;
        float4 sigma_a_local = sample_medium_sigma_a_spectral(medium, uvw, lambda, rgb2specData, mediumTextures);
        float4 sigma_s_local = sample_medium_sigma_s_spectral(medium, uvw, lambda, rgb2specData, mediumTextures);
        float4 sigma_t_local = max(float4(0.0f), sigma_a_local + sigma_s_local);
        Tr *= max(float4(0.0f), 1.0f - sigma_t_local / majorant);
        if (all(Tr < float4(1e-6f))) {
            return float4(0.0f);
        }
    }
    return Tr;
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
    ray.min_distance = 1e-4f;
    ray.max_distance = r.tMax;

    raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
    q.reset(ray, accel, 0xFF);

    float bestAnalyticT = -1.0f;
    float2 bestAnalyticUV = float2(0.0f);
    float3 bestAnalyticN = float3(0.0f);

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
                    float b_w = 1.0f - bary.x - bary.y;
                    float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                    float alphaVal = sample_texture_wrap(textures[mat.alphaTexIndex], texture_uv_transform(hitUV, mat.alphaTexTransform), mat.alphaWrapMode).x;
                    if (alphaVal < 0.5f) {
                        continue; // Skip this intersection — transparent pixel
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
            if (analytic_intersection_eval(ray, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, minD, maxD, tHit, uv, localN)) {
                bestAnalyticT = tHit;
                bestAnalyticUV = uv;
                bestAnalyticN = localN;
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
        } else {
            // Restore payload locally evaluated during commit phase.
            hit.barycentrics = bestAnalyticUV;
            hit.uv = bestAnalyticUV;
            hit.n = bestAnalyticN;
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
    ray.min_distance = 1e-4f;
    ray.max_distance = r.tMax;

    raytracing::intersection_query<raytracing::instancing, raytracing::triangle_data> q;
    q.reset(ray, accel, 0xFF);

    float bestAnalyticT = -1.0f;
    float2 bestAnalyticUV = float2(0.0f);
    float3 bestAnalyticN = float3(0.0f);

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
                    float b_w = 1.0f - bary.x - bary.y;
                    float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                    float alphaVal = sample_texture_wrap(textures[mat.alphaTexIndex], texture_uv_transform(hitUV, mat.alphaTexTransform), mat.alphaWrapMode).x;
                    if (alphaVal < 0.5f) {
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
            if (analytic_intersection_eval(ray, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, minD, maxD, tHit, uv, localN)) {
                bestAnalyticT = tHit;
                bestAnalyticUV = uv;
                bestAnalyticN = localN;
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
        } else {
            hit.barycentrics = bestAnalyticUV;
            hit.uv = bestAnalyticUV;
            hit.n = bestAnalyticN;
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
        if (!is_null_texture(envMap)) {
            float3 d = (light.worldToLight * float4(ray.direction, 0.0f)).xyz;
            float2 uv = equal_area_sphere_to_square(d);
            Le = sample_environment_map_nearest(envMap, uv) * light.color;
        } else {
            Le = light.color;
        }

        if (pathDepth == 0u || ray.lastSpecularBounce != 0u) {
            Le /= max(1e-8f, spectrum_average(r_u));
        } else {
            float p_l = infinite_light_direction_pdf(ray.direction, light, envMap, envMapMarginalCDF, envMapConditionalCDF, ray.prevSurfacePoint);
            float3 ctxN = ray.prevSurfaceNormal;
            float lightChoicePDF = (dot(ctxN, ctxN) > 1e-8f)
                ? light_pmf_for_render_options(lightPMF, lightCount, lights, ray.prevSurfacePoint, normalize(ctxN), 0u, i, ray.renderOptions)
                : light_pmf_at(lightPMF, lightCount, i);
            p_l *= lightChoicePDF;
            float denom = max(1e-8f, spectrum_average(r_u + r_l * p_l));
            Le /= denom;
        }
        missRadianceLambda += ray.throughput.values * sample_rgb_illuminant_spectrum_runtime(Le, ray.lambda.lambda, rgb2specData);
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

    if (length(mat.emission) > 0.0f && mat.type != 8) { // type 8 reuses emission.xy for conductor roughness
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
                    emissionRGB = emissiveTriangles[emissiveIndex].emission;
                }
            }
        }
        if (pathDepth != 0u && ray.lastSpecularBounce == 0 && emissiveTriangleCount > 0) {
            if (emissiveIndex < 0) return;

            GPU_EmissiveTriangle tri = emissiveTriangles[emissiveIndex];
            float3 toLight = hit.p - ray.origin;
            float dist = length(toLight);
            if (dist <= 1e-6f || tri.area <= 1e-8f) return;
            float3 wi = toLight / dist;
            float cosThetaLight = emissive_triangle_cos_theta(tri, wi);
            if (cosThetaLight <= 0.0f) return;

            float cdfHi = emissiveTriangleCDF[emissiveIndex];
            float cdfLo = (emissiveIndex > 0) ? emissiveTriangleCDF[emissiveIndex - 1] : 0.0f;
            float triPMF = max(0.0f, cdfHi - cdfLo);
            float pA = triPMF / max(tri.area, 1e-8f);
            float p_l = max(0.0f, pA * dist * dist / max(cosThetaLight, 1e-8f));
            int areaLightIndexInt = emissiveTriangleToAreaLightIndex[emissiveIndex];
            if (lightCount > 0u && areaLightIndexInt >= 0 && uint(areaLightIndexInt) < lightCount) {
                uint areaLightIndex = uint(areaLightIndexInt);
                float3 ctxN = ray.prevSurfaceNormal;
                float lightChoicePDF = (dot(ctxN, ctxN) > 1e-8f)
                    ? light_pmf_for_render_options(lightPMF, lightCount, lights, ray.prevSurfacePoint, normalize(ctxN), emissiveTriangleCount, areaLightIndex, ray.renderOptions)
                    : light_pmf_at(lightPMF, lightCount, areaLightIndex);
                p_l *= lightChoicePDF;
            }
            float denom = max(1e-8f, spectrum_average(r_u + r_l * p_l));
            weight = 1.0f / denom;
        }

        float4 emitLambda = sample_rgb_illuminant_spectrum_runtime(emissionRGB, ray.lambda.lambda, rgb2specData);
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

    // Resolve mix materials (type 9) by probabilistic selection
    GPU_Material mat;
    int resolvedMatIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hits[index].uv, materials, textures, mat);
    if (resolvedMatIdx != inst.materialIndex) {
        hits[index].materialOverrideIndex = resolvedMatIdx;
    }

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
    uint tid [[thread_position_in_grid]]
) {
    uint count = atomic_load_explicit(&mediumRayCount[0], memory_order_relaxed);
    if (tid >= mediumQueueCapacity || tid >= count) return;
    uint index = mediumRayIndices[tid];
    GPU_Ray ray = rays[index];
    if (!ray.active || ray.mediumIndex < 0) return;

    GPU_Intersection hit = hits[index];
    bool hasSurfaceHit = (hit.materialIndex >= 0 && hit.distance >= 0.0f);
    float distance = hasSurfaceHit ? max(0.0f, hit.distance) : ray.tMax;
    if (!isfinite(distance)) {
        distance = 1e30f;
    }
    distance = min(distance, 1e30f);
    if (distance <= 0.0f) return;

    if (ray.mediumIndex < 0 || uint(ray.mediumIndex) >= mediumSlotCount) {
        atomic_fetch_add_explicit(&mediumDebugCounters[7], 1u, memory_order_relaxed);
        return;
    }

    GPU_Medium medium = media[ray.mediumIndex];
    float3 sigma_a = max(medium.sigma_a, float3(0.0f));
    float3 sigma_s = max(medium.sigma_s, float3(0.0f));
    float3 sigma_t = sigma_a + sigma_s;
    float4 sigma_a_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_a, ray.lambda.lambda, rgb2specData);
    float4 sigma_s_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_s, ray.lambda.lambda, rgb2specData);
    float4 sigma_t_spectral = sigma_a_spectral + sigma_s_spectral;

    // Debug counters: [0] = total processed, [1] = type0, [2] = type1,
    // [3] = grid scatter, [4] = grid passthrough, [5] = grid majorant zero
    atomic_fetch_add_explicit(&mediumDebugCounters[0], 1u, memory_order_relaxed);

    RNG rng_local;
    init_rng(&rng_local,
             uint64_t(index) ^ uint64_t(rngSeedBase),
             uint64_t(sampleIndex) * 3812497ULL + 0x9A4F3ULL);

    float tMax = distance;

    if (medium.type == 1 || medium.type == 2) {
        atomic_fetch_add_explicit(&mediumDebugCounters[2], 1u, memory_order_relaxed);
        // ---- Grid medium: DDA-based delta tracking with local majorants ----
        float3 sigma_t_base = sigma_t;
        float sigma_t_rgb_max = max(sigma_t_base.x, max(sigma_t_base.y, sigma_t_base.z));
        float sigma_t_packet_max = spectrum_max_component(sigma_t_spectral);
        float sigma_t_sample_maj = max(0.0f, sigma_t_spectral[0]);
        float majorantSpectralScale = (sigma_t_rgb_max > 1e-8f) ? (sigma_t_sample_maj / sigma_t_rgb_max) : 0.0f;
        if (medium.type == 2) {
            sigma_t_rgb_max = max(medium.maxDensity, 1e-8f);
            sigma_t_packet_max = max(medium.maxDensity, 1e-8f);
            sigma_t_sample_maj = sigma_t_packet_max;
            majorantSpectralScale = 1.0f;
        }

        // Check for transparent grid using global majorant
        float globalMajorant = (medium.type == 2) ? medium.maxDensity : (medium.maxDensity * sigma_t_sample_maj);
        if (globalMajorant <= 1e-8f) {
            atomic_fetch_add_explicit(&mediumDebugCounters[5], 1u, memory_order_relaxed);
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

                // Look up local majorant for this voxel
                float localMajorant = majorantGridData[majOffset4 + voxel.x + mRes.x * (voxel.y + mRes.y * voxel.z)] * majorantSpectralScale;

                if (localMajorant <= 1e-8f) {
                    // Empty voxel — free flight, no transmittance change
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
                while (true) {
                    t += -log(max(1e-8f, 1.0f - rand_float(&rng_local))) / localMajorant;
                    if (t >= tSegEnd) break;
                    if (t >= tMax) break;

                    float3 pWorld = ray.origin + ray.direction * t;
                    float3 uvw = (medium.worldToMedium * float4(pWorld, 1.0f)).xyz;

                    float4 sigma_a_local_spectral = sample_medium_sigma_a_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                                   mediumTextures);
                    float4 sigma_s_local_spectral = sample_medium_sigma_s_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                                   mediumTextures);
                    float4 sigma_t_local_spectral = sigma_a_local_spectral + sigma_s_local_spectral;
                    float p_real = clamp(sigma_t_local_spectral[0] / max(localMajorant, 1e-8f), 0.0f, 1.0f);

                    if (rand_float(&rng_local) < p_real) {
                        // Real scatter event
                        float4 sigma_t_loc_spectral = sigma_a_local_spectral + sigma_s_local_spectral;

                        float3 p = pWorld;
                        float3 wo = -ray.direction;

                        float4 mediumLe = sample_medium_Le_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                     mediumTextures);
                        if (any(mediumLe > float4(0.0f))) {
                            float4 absorbWeight = select(float4(0.0f), sigma_a_local_spectral / sigma_t_loc_spectral,
                                                         sigma_t_loc_spectral > float4(1e-10f));
                            float4 emissionSpectral = ray.throughput.values * Tr_ratio_spectral * absorbWeight * mediumLe;
                            float3 emissionRGB = clamp_max_component(spectral_packet_to_rgb(emissionSpectral, ray.lambda.lambda, ray.lambda.pdf, rgb2specData), rgb2specData);
                            if (!isnan(emissionRGB.x) && !isnan(emissionRGB.y) && !isnan(emissionRGB.z) &&
                                !isinf(emissionRGB.x) && !isinf(emissionRGB.y) && !isinf(emissionRGB.z)) {
                                pixels[index].color += float4(emissionRGB, 0.0f);
                            }
                        }

                        float4 albedo_local_spectral = select(float4(0.0f), sigma_s_local_spectral / sigma_t_loc_spectral,
                                                              sigma_t_loc_spectral > float4(1e-10f));
                        ray.throughput.values *= Tr_ratio_spectral * albedo_local_spectral;

                        // NEE
                        float uLight = rand_float(&rng_local);
                        uint sampledLightIndex = 0;
                        float lightPMF_val = 1.0f;
                        sample_light_index_for_render_options(lightPMF, lightCount, lights, p,
                            float3(0,1,0), emissiveTriangleCount, uLight, ray.renderOptions,
                            sampledLightIndex, lightPMF_val);

                        if (lightPMF_val > 0.0f) {
                            uint li = sampledLightIndex;
                            GPU_Light l = lights[li];
                            float3 L_dir, Li;
                            float lightDist, p_light = 0.0f;

                            if (l.type == 2) {
                                float p_light_inf = 0.0f;
                                if (!is_null_texture(envMap)) {
                                    sample_infinite_light(&rng_local, float3(0,1,0), l, envMap, envMapMarginalCDF, envMapConditionalCDF, p, L_dir, Li, lightDist, p_light_inf);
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
                                lightDist = 1e30f;
                                p_light = 1.0f;
                            } else if (l.type == 6) {
                                float3 pLightOut, nLightOut;
                                if (emissiveTriangleCount > 0) {
                                    float uPick = rand_float(&rng_local);
                                    uint rangeStart = uint(max(0.0f, floor(l.position.x + 0.5f)));
                                    uint rangeEnd = uint(max(0.0f, floor(l.position.y + 0.5f)));
                                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                                        sample_emissive_triangle_for_light(&rng_local, p, emissiveTriangles,
                                            emissiveTriangleCDF, emissiveTriangleCount,
                                            rangeStart, rangeEnd, uPick,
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
                                    float d = (cosThetaLight - cosTotalWidth) / (cosFalloffStart - cosTotalWidth);
                                    falloff = (d * d) * (d * d);
                                }
                                Li = (l.color * falloff) / (lightDist * lightDist);
                                p_light = 1.0f;
                            } else if (l.type == 4) {
                                float3 toLight = l.position - p;
                                lightDist = length(toLight);
                                L_dir = toLight / lightDist;
                                float3 localDir = normalize((l.worldToLight * float4(-L_dir, 0.0f)).xyz);
                                float theta = acos(clamp(localDir.z, -1.0f, 1.0f));
                                float phi = atan2(localDir.y, localDir.x);
                                if (phi < 0.0f) phi += 2.0f * M_PI_F;
                                float2 uv = float2(phi * (1.0f / (2.0f * M_PI_F)), theta * (1.0f / M_PI_F));
                                float4 texColor = float4(1.0f);
                                if (l.texIndex >= 0 && l.texIndex < 119) {
                                    constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                                    texColor = textures[l.texIndex].sample(bilinearSampler, uv);
                                }
                                Li = (l.color * texColor.xyz) / (lightDist * lightDist);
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
                                    float tanHalfFov = l.coneAngles.x;
                                    if (abs(x) > tanHalfFov || abs(y) > tanHalfFov) {
                                        Li = float3(0.0f);
                                    } else {
                                        float2 uv = float2(x / (2.0f * tanHalfFov) + 0.5f,
                                                           y / (2.0f * tanHalfFov) + 0.5f);
                                        float4 texColor = float4(1.0f);
                                        if (l.texIndex >= 0 && l.texIndex < 119) {
                                            constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                                            texColor = textures[l.texIndex].sample(bilinearSampler, uv);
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
                                float p_phase = hg_p(-wo, L_dir, medium.g);

                                // DDA ratio-tracking for shadow transmittance
                                float4 shadowTr_spectral = float4(1.0f);
                                {
                                    float3 sOmed = (medium.worldToMedium * float4(p, 1.0f)).xyz;
                                    float3 sDmed = (medium.worldToMedium * float4(L_dir, 0.0f)).xyz;
                                    // Clip shadow ray to [0,1]³
                                    float sTmin = 0.0f;
                                    float sTmax = lightDist;
                                    for (int ax = 0; ax < 3; ax++) {
                                        if (abs(sDmed[ax]) > 1e-12f) {
                                            float invD = 1.0f / sDmed[ax];
                                            float t0 = (0.0f - sOmed[ax]) * invD;
                                            float t1 = (1.0f - sOmed[ax]) * invD;
                                            if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
                                            sTmin = max(sTmin, t0);
                                            sTmax = min(sTmax, t1);
                                        } else {
                                            if (sOmed[ax] < 0.0f || sOmed[ax] > 1.0f) {
                                                sTmin = lightDist + 1.0f;
                                                break;
                                            }
                                        }
                                    }
                                    sTmax = min(sTmax, lightDist);
                                    if (sTmin < sTmax) {
                                        float3 sPentry = sOmed + sDmed * sTmin;
                                        int3 sVox = clamp(int3(sPentry * fRes), int3(0), mRes - 1);
                                        int3 sStep = int3(sign(sDmed));
                                        float3 sTdelta, sTnext;
                                        for (int ax = 0; ax < 3; ax++) {
                                            if (abs(sDmed[ax]) > 1e-12f) {
                                                sTdelta[ax] = abs(1.0f / (sDmed[ax] * fRes[ax]));
                                                float boundary = (sStep[ax] > 0) ? float(sVox[ax] + 1) / fRes[ax]
                                                                                  : float(sVox[ax]) / fRes[ax];
                                                sTnext[ax] = (boundary - sOmed[ax]) / sDmed[ax];
                                            } else {
                                                sTdelta[ax] = 1e30f;
                                                sTnext[ax] = 1e30f;
                                            }
                                        }
                                        float sSegStart = sTmin;
                                        for (int si = 0; si < 2048; si++) {
                                            if (any(sVox < int3(0)) || any(sVox >= mRes)) break;
                                            if (all(shadowTr_spectral < float4(1e-6f))) break;
                                            float sSegEnd = min(min(sTnext.x, min(sTnext.y, sTnext.z)), sTmax);
                                            if (sSegEnd <= sSegStart) {
                                                if (sTnext.x <= sTnext.y && sTnext.x <= sTnext.z) {
                                                    sVox.x += sStep.x; sTnext.x += sTdelta.x;
                                                } else if (sTnext.y <= sTnext.z) {
                                                    sVox.y += sStep.y; sTnext.y += sTdelta.y;
                                                } else {
                                                    sVox.z += sStep.z; sTnext.z += sTdelta.z;
                                                }
                                                sSegStart = sSegEnd;
                                                continue;
                                            }
                                            float sLocMaj = majorantGridData[majOffset4 + sVox.x + mRes.x * (sVox.y + mRes.y * sVox.z)] * majorantSpectralScale;
                                            if (sLocMaj > 1e-8f) {
                                                float ts = sSegStart;
                                                while (ts < sSegEnd) {
                                                    ts += -log(max(1e-8f, 1.0f - rand_float(&rng_local))) / sLocMaj;
                                                    if (ts >= sSegEnd || ts >= lightDist) break;
                                                    float3 pShad = p + L_dir * ts;
                                                    float3 sUvw = (medium.worldToMedium * float4(pShad, 1.0f)).xyz;
                                                    float4 sSigA_spectral = sample_medium_sigma_a_spectral(medium, sUvw, ray.lambda.lambda, rgb2specData,
                                                                                                            mediumTextures);
                                                    float4 sSigS_spectral = sample_medium_sigma_s_spectral(medium, sUvw, ray.lambda.lambda, rgb2specData,
                                                                                                            mediumTextures);
                                                    float4 sSigT_spectral = sSigA_spectral + sSigS_spectral;
                                                    shadowTr_spectral *= max(float4(0.0f), 1.0f - sSigT_spectral / sLocMaj);
                                                }
                                            }
                                            // Advance DDA
                                            sSegStart = sSegEnd;
                                            if (sTnext.x <= sTnext.y && sTnext.x <= sTnext.z) {
                                                sVox.x += sStep.x; sTnext.x += sTdelta.x;
                                            } else if (sTnext.y <= sTnext.z) {
                                                sVox.y += sStep.y; sTnext.y += sTdelta.y;
                                            } else {
                                                sVox.z += sStep.z; sTnext.z += sTdelta.z;
                                            }
                                        }
                                    }
                                }

                                GPU_SampledSpectrum Ld;
                                Ld.values = ray.throughput.values *
                                    sample_rgb_illuminant_spectrum_runtime(Li, ray.lambda.lambda, rgb2specData) *
                                    shadowTr_spectral *
                                    p_phase;

                                float pLightTotal = p_light * lightPMF_val;
                                uint sIdx = atomic_fetch_add_explicit(&shadowRayCount[0], 1, memory_order_relaxed);
                                if (sIdx < shadowQueueCapacity) {
                                    GPU_ShadowRay sr;
                                    sr.origin = p;
                                    sr.direction = L_dir;
                                    sr.maxDistance = lightDist * 0.999f;
                                    sr.pixelIndex = index;
                                    sr.contribution = spectral_packet_to_rgb(Ld.values, ray.lambda.lambda, ray.lambda.pdf, rgb2specData);
                                    sr.mediumIndex = -1;
                                    sr.r_u = max(ray.prevRU, float4(0.0f)) * p_phase;
                                    sr.r_l = max(ray.prevRU, float4(0.0f)) * pLightTotal;
                                    shadowRays[sIdx] = sr;
                                }
                            }
                        }

                        // Next bounce via phase function
                        float p_phase_bounce;
                        float3 wi = hg_sample_p(-wo, medium.g,
                            float2(rand_float(&rng_local), rand_float(&rng_local)), &p_phase_bounce);
                        ray.origin = p;
                        ray.direction = wi;
                        ray.prevSurfacePoint = p;
                        ray.anyNonSpecularBounces = true;

                        rays[index] = ray;
                        hits[index].distance = -1.0f;
                        scattered = true;
                        atomic_fetch_add_explicit(&mediumDebugCounters[3], 1u, memory_order_relaxed);
                        break; // break inner loop
                    }
                    // Null collision — update ratio tracking transmittance
                    Tr_ratio_spectral *= max(float4(0.0f), 1.0f - sigma_t_local_spectral / localMajorant);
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
        else if (tMin < tMaxClip && !hasMajorantGrid) {
            float majorant = globalMajorant;
            float t = tMin;
            while (true) {
                t += -log(max(1e-8f, 1.0f - rand_float(&rng_local))) / majorant;
                if (t >= tMax) break;

                float3 pWorld = ray.origin + ray.direction * t;
                float3 uvw = (medium.worldToMedium * float4(pWorld, 1.0f)).xyz;

                float4 sigma_a_local_spectral = sample_medium_sigma_a_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                               mediumTextures);
                float4 sigma_s_local_spectral = sample_medium_sigma_s_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                               mediumTextures);
                float4 sigma_t_local_spectral = sigma_a_local_spectral + sigma_s_local_spectral;
                float p_real = clamp(sigma_t_local_spectral[0] / max(majorant, 1e-8f), 0.0f, 1.0f);

                if (rand_float(&rng_local) < p_real) {
                    float4 sigma_t_loc_spectral = sigma_a_local_spectral + sigma_s_local_spectral;
                    float4 mediumLe = sample_medium_Le_spectral(medium, uvw, ray.lambda.lambda, rgb2specData,
                                                                 mediumTextures);
                    if (any(mediumLe > float4(0.0f))) {
                        float4 absorbWeight = select(float4(0.0f),
                                                     sigma_a_local_spectral / sigma_t_loc_spectral,
                                                     sigma_t_loc_spectral > float4(1e-10f));
                        float4 emissionSpectral = ray.throughput.values * Tr_ratio_spectral * absorbWeight * mediumLe;
                        float3 emissionRGB = clamp_max_component(spectral_packet_to_rgb(emissionSpectral, ray.lambda.lambda, ray.lambda.pdf, rgb2specData), rgb2specData);
                        if (!isnan(emissionRGB.x) && !isnan(emissionRGB.y) && !isnan(emissionRGB.z) &&
                            !isinf(emissionRGB.x) && !isinf(emissionRGB.y) && !isinf(emissionRGB.z)) {
                            pixels[index].color += float4(emissionRGB, 0.0f);
                        }
                    }
                    float4 albedo_local_spectral = select(float4(0.0f),
                                                          sigma_s_local_spectral / sigma_t_loc_spectral,
                                                          sigma_t_loc_spectral > float4(1e-10f));
                    ray.throughput.values *= Tr_ratio_spectral * albedo_local_spectral;

                    float3 p = pWorld;
                    float3 wo = -ray.direction;
                    float p_phase;
                    float3 wi = hg_sample_p(-wo, medium.g,
                        float2(rand_float(&rng_local), rand_float(&rng_local)), &p_phase);
                    ray.origin = p;
                    ray.direction = wi;
                    ray.prevSurfacePoint = p;
                    ray.anyNonSpecularBounces = true;
                    ray.tMax = 1e30f;
                    rays[index] = ray;
                    hits[index].distance = -1.0f;
                    scattered = true;
                    atomic_fetch_add_explicit(&mediumDebugCounters[3], 1u, memory_order_relaxed);
                    break;
                }
                Tr_ratio_spectral *= max(float4(0.0f), 1.0f - sigma_t_local_spectral / majorant);
            }
        }

        if (!scattered) {
            atomic_fetch_add_explicit(&mediumDebugCounters[4], 1u, memory_order_relaxed);
            ray.throughput.values *= Tr_ratio_spectral;
            rays[index] = ray;
        }
        return;
    }

    // ---- Type 0: Homogeneous delta tracking (original path) ----
    atomic_fetch_add_explicit(&mediumDebugCounters[1], 1u, memory_order_relaxed);
    float majorant = spectrum_max_component(sigma_t_spectral);

    // If medium is essentially a vacuum, just stream through
    if (majorant <= 1e-8f) {
        // ... passthrough
        return;
    }

    float sigmaMaj0 = max(0.0f, sigma_t_spectral[0]);
    if (sigmaMaj0 <= 1e-8f) {
        rays[index] = ray;
        atomic_fetch_add_explicit(&mediumDebugCounters[4], 1u, memory_order_relaxed);
        return;
    }

    float tInteract = -log(max(1e-8f, 1.0f - rand_float(&rng_local))) / sigmaMaj0;

    if (tInteract < tMax) {
        float t = tInteract;
        float4 Tr_spectral = exp(-sigma_t_spectral * t);

        float4 mediumLe = sample_medium_Le_spectral(medium, float3(0.0f), ray.lambda.lambda, rgb2specData,
                                                     mediumTextures);
        if (any(mediumLe > float4(0.0f))) {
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
            atomic_fetch_add_explicit(&mediumDebugCounters[6], 1u, memory_order_relaxed);
            return;
        }

        float scatterPdf = max(1e-8f, Tr_spectral[0] * sigma_s_spectral[0]);
        float4 scatterWeight = Tr_spectral * sigma_s_spectral / scatterPdf;
        ray.throughput.values *= scatterWeight;
        ray.prevRU = max(ray.prevRU, float4(0.0f)) * scatterWeight;

        float3 p = ray.origin + ray.direction * t;
        float3 wo = -ray.direction;

        // 1. Direct Illumination (NEE)
        float uLight = rand_float(&rng_local);
        uint sampledLightIndex = 0;
        float lightPMF_val = 1.0f;
        sample_light_index_for_render_options(lightPMF, lightCount, lights, p, float3(0,1,0),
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
                if (!is_null_texture(envMap)) {
                    sample_infinite_light(&rng_local, float3(0,1,0), l, envMap, envMapMarginalCDF, envMapConditionalCDF, p, L_dir, Li, lightDist, p_light_inf);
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
                lightDist = 1e30f;
                p_light = 1.0f;
            } else if (l.type == 6) { // Area
                float3 pLightOut, nLightOut;
                if (emissiveTriangleCount > 0) {
                    float uPick = rand_float(&rng_local);
                    uint rangeStart = uint(max(0.0f, floor(l.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(l.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light(&rng_local, p, emissiveTriangles,
                            emissiveTriangleCDF, emissiveTriangleCount,
                            rangeStart, rangeEnd, uPick,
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
                    float d = (cosThetaLight - cosTotalWidth) / (cosFalloffStart - cosTotalWidth);
                    falloff = (d * d) * (d * d);
                }
                Li = (l.color * falloff) / (lightDist * lightDist);
                p_light = 1.0f;
            } else if (l.type == 4) { // Goniometric
                float3 toLight = l.position - p;
                lightDist = length(toLight);
                L_dir = toLight / lightDist;
                float3 localDir = normalize((l.worldToLight * float4(-L_dir, 0.0f)).xyz);
                float theta = acos(clamp(localDir.z, -1.0f, 1.0f));
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0.0f) phi += 2.0f * M_PI_F;
                float2 uv = float2(phi * (1.0f / (2.0f * M_PI_F)), theta * (1.0f / M_PI_F));
                float4 texColor = float4(1.0f);
                if (l.texIndex >= 0 && l.texIndex < 119) {
                    constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                    texColor = textures[l.texIndex].sample(bilinearSampler, uv);
                }
                Li = (l.color * texColor.xyz) / (lightDist * lightDist);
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
                    float tanHalfFov = l.coneAngles.x;
                    if (abs(x) > tanHalfFov || abs(y) > tanHalfFov) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * tanHalfFov) + 0.5f,
                                           y / (2.0f * tanHalfFov) + 0.5f);
                        float4 texColor = float4(1.0f);
                        if (l.texIndex >= 0 && l.texIndex < 119) {
                            constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                            texColor = textures[l.texIndex].sample(bilinearSampler, uv);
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
                float p_phase = hg_p(-wo, L_dir, medium.g);

                float4 shadowTr_spectral = exp(-sigma_t_spectral * lightDist);

                // Match surface shader pattern: contribution = throughput * Li * phaseVal
                // MIS weighting handled entirely by r_u/r_l in accumulator.
                // NO division by lightPDF here (that would double-divide since r_l has it).
                GPU_SampledSpectrum Ld;
                Ld.values = ray.throughput.values *
                                  sample_rgb_illuminant_spectrum_runtime(Li, ray.lambda.lambda, rgb2specData) *
                                  shadowTr_spectral *
                                   p_phase;

                float pLightTotal = p_light * lightPMF_val;
                uint sIdx = atomic_fetch_add_explicit(&shadowRayCount[0], 1, memory_order_relaxed);
                if (sIdx < shadowQueueCapacity) {
                    GPU_ShadowRay sr;
                    sr.origin = p;
                    sr.direction = L_dir;
                    sr.maxDistance = lightDist * 0.999f;
                    sr.pixelIndex = index;
                    sr.contribution = spectral_packet_to_rgb(Ld.values, ray.lambda.lambda, ray.lambda.pdf, rgb2specData);
                    sr.mediumIndex = -1;
                    sr.r_u = max(ray.prevRU, float4(0.0f)) * p_phase;
                    sr.r_l = max(ray.prevRU, float4(0.0f)) * pLightTotal;
                    shadowRays[sIdx] = sr;
                }
            }
        }

        // 2. Next Bounce
        float p_phase;
        float3 wi = hg_sample_p(-wo, medium.g, float2(rand_float(&rng_local), rand_float(&rng_local)), &p_phase);
        ray.prevRL = ray.prevRU / max(p_phase, 1e-8f);
        ray.origin = p;
        ray.direction = wi;
        ray.prevSurfacePoint = p;
        ray.anyNonSpecularBounces = true;

        // Write scattered ray back to the SAME slot (not a new one).
        // Mark hit as handled so surface/emissive kernels skip this ray.
        rays[index] = ray;
        hits[index].distance = -1.0f;
        atomic_fetch_add_explicit(&mediumDebugCounters[3], 1u, memory_order_relaxed);

    } else {
        // Pass-through
        float4 Tr_spectral = exp(-sigma_t_spectral * tMax);
        float4 passWeight = Tr_spectral / max(Tr_spectral[0], 1e-8f);
        ray.throughput.values *= passWeight;
        ray.prevRU = max(ray.prevRU, float4(0.0f)) * passWeight;
        ray.prevRL = max(ray.prevRL, float4(0.0f)) * passWeight;
        rays[index] = ray;
        atomic_fetch_add_explicit(&mediumDebugCounters[4], 1u, memory_order_relaxed);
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
    // Mask 0xFD = skip glass/transparent instances (mask 0x02) so shadow rays pass through windows
    q.reset(shadowRay, accel, 0xFD);

    bool blocked = false;
    while (q.next()) {
        if (q.get_candidate_intersection_type() == raytracing::intersection_type::triangle) {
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
                    float b_w = 1.0f - bary.x - bary.y;
                    float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                    float alphaVal = sample_texture_wrap(textures[mat.alphaTexIndex], texture_uv_transform(hitUV, mat.alphaTexTransform), mat.alphaWrapMode).x;
                    if (alphaVal < 0.5f) {
                        continue;
                    }
                }
            }

            blocked = true;
            break;
        } else if (q.get_candidate_intersection_type() == raytracing::intersection_type::bounding_box) {
            float minD = q.get_ray_min_distance();
            float maxD = q.get_committed_distance();
            float tHit;
            float2 uv;
            float3 localN;
            if (analytic_intersection_eval(shadowRay, q.get_candidate_instance_id(), q.get_candidate_primitive_id(), instanceData, analyticShapes, numAnalyticShapes, minD, maxD, tHit, uv, localN)) {
                blocked = true;
                break;
            }
        }
    }
    shadowVisibility[tid] = blocked ? 0u : 1u;
}

kernel void accumulate_shadow_contributions_queued(
    device GPU_ShadowRay *shadowRays [[buffer(0)]],
    device uint *shadowVisibility [[buffer(1)]],
    device atomic_uint *shadowRayCount [[buffer(2)]],
    constant uint &shadowQueueCapacity [[buffer(3)]],
    device GPU_FilmPixel *pixels [[buffer(4)]],
    device const float *rgb2specData [[buffer(5)]],
    device GPU_Medium *media [[buffer(6)]],
    constant uint &mediumSlotCount [[buffer(7)]],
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
    
    float3 contribution = s.contribution;
    if (s.mediumIndex >= 0 && uint(s.mediumIndex) < mediumSlotCount && s.maxDistance < 1e20f) {
        GPU_Medium medium = media[s.mediumIndex];
        if (medium.type == 0) {
            float3 sigma_t = max(medium.sigma_a + medium.sigma_s, float3(0.0f));
            contribution *= exp(-sigma_t * max(0.0f, s.maxDistance));
        }
    }

    float3 contrib = clamp_max_component(contribution / denom, rgb2specData);
    if (!isnan(contrib.x) && !isnan(contrib.y) && !isnan(contrib.z) &&
        !isinf(contrib.x) && !isinf(contrib.y) && !isinf(contrib.z)) {
        pixels[s.pixelIndex].color += float4(contrib, 1.0f);
    }
}

// Bump mapping: perturb shading normal using height-map finite differences
inline float3 bump_normal(int bumpTexIndex, float bumpScale, int wrapMode, float4 texTransform,
                          float2 hit_uv,
                          float3 p0, float3 p1, float3 p2,
                          float2 uv0, float2 uv1, float2 uv2,
                          float3 n,
                          array<texture2d<float>, 127> textures) {
    float du = 0.0005f;
    float dv = 0.0005f;

    float2 uv0Mapped = texture_uv_transform(hit_uv, texTransform);
    float h0 = sample_texture_wrap(textures[bumpTexIndex], uv0Mapped, wrapMode).r * bumpScale;
    float hu = sample_texture_wrap(textures[bumpTexIndex], texture_uv_transform(hit_uv + float2(du, 0.0f), texTransform), wrapMode).r * bumpScale;
    float hv = sample_texture_wrap(textures[bumpTexIndex], texture_uv_transform(hit_uv + float2(0.0f, dv), texTransform), wrapMode).r * bumpScale;

    float dhdu = (hu - h0) / du;
    float dhdv = (hv - h0) / dv;

    // Compute dpdu/dpdv from triangle edges and UV deltas
    float2 duv02 = uv0 - uv2;
    float2 duv12 = uv1 - uv2;
    float3 dp02 = p0 - p2;
    float3 dp12 = p1 - p2;
    float det = duv02.x * duv12.y - duv02.y * duv12.x;

    float3 dpdu, dpdv;
    if (abs(det) < 1e-8f) {
        // Degenerate UVs: build an arbitrary tangent frame
        float3 t1, t2;
        if (abs(n.x) > abs(n.y)) {
            float inv = 1.0f / sqrt(n.x * n.x + n.z * n.z);
            t1 = float3(-n.z * inv, 0.0f, n.x * inv);
        } else {
            float inv = 1.0f / sqrt(n.y * n.y + n.z * n.z);
            t1 = float3(0.0f, n.z * inv, -n.y * inv);
        }
        t2 = cross(n, t1);
        dpdu = t1;
        dpdv = t2;
    } else {
        float invDet = 1.0f / det;
        dpdu = ( duv12.y * dp02 - duv02.y * dp12) * invDet;
        dpdv = (-duv12.x * dp02 + duv02.x * dp12) * invDet;
    }

    float3 bumpedDpdu = dpdu + dhdu * n;
    float3 bumpedDpdv = dpdv + dhdv * n;
    float3 bumped = normalize(cross(bumpedDpdu, bumpedDpdv));
    if (length(bumped) < 0.1f || isnan(bumped.x)) return n;
    // Ensure bumped normal is on same side as the original shading normal.
    if (dot(bumped, n) < 0.0f) bumped = -bumped;
    return bumped;
}

inline void tangent_frame_from_triangle(float2 uv0, float2 uv1, float2 uv2,
                                        float3 p0, float3 p1, float3 p2,
                                        float3 n,
                                        thread float3 &tangent,
                                        thread float3 &bitangent) {
    float2 duv02 = uv0 - uv2;
    float2 duv12 = uv1 - uv2;
    float3 dp02 = p0 - p2;
    float3 dp12 = p1 - p2;
    float det = duv02.x * duv12.y - duv02.y * duv12.x;

    if (abs(det) < 1e-8f) {
        if (abs(n.x) > abs(n.y)) {
            float inv = 1.0f / sqrt(max(1e-12f, n.x * n.x + n.z * n.z));
            tangent = float3(-n.z * inv, 0.0f, n.x * inv);
        } else {
            float inv = 1.0f / sqrt(max(1e-12f, n.y * n.y + n.z * n.z));
            tangent = float3(0.0f, n.z * inv, -n.y * inv);
        }
        bitangent = normalize(cross(n, tangent));
    } else {
        float invDet = 1.0f / det;
        float3 dpdu = ( duv12.y * dp02 - duv02.y * dp12) * invDet;
        float3 dpdv = (-duv12.x * dp02 + duv02.x * dp12) * invDet;
        tangent = normalize(dpdu - n * dot(n, dpdu));
        if (length(tangent) < 1e-6f || isnan(tangent.x)) {
            tangent = normalize(cross(abs(n.y) < 0.999f ? float3(0, 1, 0) : float3(1, 0, 0), n));
        }
        bitangent = normalize(dpdv - n * dot(n, dpdv));
        if (length(bitangent) < 1e-6f || isnan(bitangent.x)) {
            bitangent = normalize(cross(n, tangent));
        }
    }
}

inline float3 normal_map_normal(int normalTexIndex,
                                int wrapMode,
                                float4 texTransform,
                                float2 hit_uv,
                                float3 p0, float3 p1, float3 p2,
                                float2 uv0, float2 uv1, float2 uv2,
                                float3 n,
                                float3 geom_n,
                                array<texture2d<float>, 127> textures) {
    float3 encoded = sample_texture_wrap(textures[normalTexIndex], texture_uv_transform(hit_uv, texTransform), wrapMode).rgb;
    float3 local = encoded * 2.0f - 1.0f;
    if (length(local) < 1e-5f || isnan(local.x)) return n;
    local = normalize(local);

    float3 tangent, bitangent;
    tangent_frame_from_triangle(uv0, uv1, uv2, p0, p1, p2, n, tangent, bitangent);
    float3 mapped = normalize(local.x * tangent + local.y * bitangent + local.z * n);
    if (length(mapped) < 0.1f || isnan(mapped.x)) return n;
    if (dot(mapped, geom_n) < 0.0f) mapped = -mapped;
    return mapped;
}

inline float3 material_shading_normal(GPU_Material mat,
                                      float2 hit_uv,
                                      float3 p0, float3 p1, float3 p2,
                                      float2 uv0, float2 uv1, float2 uv2,
                                      float3 n,
                                      float3 geom_n,
                                      array<texture2d<float>, 127> textures) {
    if (mat.normalTexIndex >= 0 && mat.normalTexIndex < 127) {
        n = normal_map_normal(mat.normalTexIndex, mat.normalWrapMode, mat.normalTexTransform, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    if (mat.bumpTexIndex >= 0 && mat.bumpTexIndex < 127) {
        n = bump_normal(mat.bumpTexIndex, mat.bumpScale, mat.bumpWrapMode, mat.bumpTexTransform, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, textures);
    }
    return n;
}

inline float3 bump_normal_sppm(int bumpTexIndex, float bumpScale, int wrapMode, float4 texTransform,
                               float2 hit_uv,
                               float3 p0, float3 p1, float3 p2,
                               float2 uv0, float2 uv1, float2 uv2,
                               float3 n,
                               array<texture2d<float>, 119> textures) {
    float du = 0.0005f;
    float dv = 0.0005f;

    float h0 = sample_texture_wrap(textures[bumpTexIndex], texture_uv_transform(hit_uv, texTransform), wrapMode).r * bumpScale;
    float hu = sample_texture_wrap(textures[bumpTexIndex], texture_uv_transform(hit_uv + float2(du, 0.0f), texTransform), wrapMode).r * bumpScale;
    float hv = sample_texture_wrap(textures[bumpTexIndex], texture_uv_transform(hit_uv + float2(0.0f, dv), texTransform), wrapMode).r * bumpScale;

    float dhdu = (hu - h0) / du;
    float dhdv = (hv - h0) / dv;

    float2 duv02 = uv0 - uv2;
    float2 duv12 = uv1 - uv2;
    float3 dp02 = p0 - p2;
    float3 dp12 = p1 - p2;
    float det = duv02.x * duv12.y - duv02.y * duv12.x;

    float3 dpdu, dpdv;
    if (abs(det) < 1e-8f) {
        float3 t1;
        if (abs(n.x) > abs(n.y)) {
            float inv = 1.0f / sqrt(max(1e-12f, n.x * n.x + n.z * n.z));
            t1 = float3(-n.z * inv, 0.0f, n.x * inv);
        } else {
            float inv = 1.0f / sqrt(max(1e-12f, n.y * n.y + n.z * n.z));
            t1 = float3(0.0f, n.z * inv, -n.y * inv);
        }
        dpdu = t1;
        dpdv = cross(n, t1);
    } else {
        float invDet = 1.0f / det;
        dpdu = ( duv12.y * dp02 - duv02.y * dp12) * invDet;
        dpdv = (-duv12.x * dp02 + duv02.x * dp12) * invDet;
    }

    float3 bumpedDpdu = dpdu + dhdu * n;
    float3 bumpedDpdv = dpdv + dhdv * n;
    float3 bumped = normalize(cross(bumpedDpdu, bumpedDpdv));
    if (length(bumped) < 0.1f || isnan(bumped.x)) return n;
    if (dot(bumped, n) < 0.0f) bumped = -bumped;
    return bumped;
}

inline float3 normal_map_normal_sppm(int normalTexIndex,
                                     int wrapMode,
                                     float4 texTransform,
                                     float2 hit_uv,
                                     float3 p0, float3 p1, float3 p2,
                                     float2 uv0, float2 uv1, float2 uv2,
                                     float3 n,
                                     float3 geom_n,
                                     array<texture2d<float>, 119> textures) {
    float3 encoded = sample_texture_wrap(textures[normalTexIndex], texture_uv_transform(hit_uv, texTransform), wrapMode).rgb;
    float3 local = encoded * 2.0f - 1.0f;
    if (length(local) < 1e-5f || isnan(local.x)) return n;
    local = normalize(local);

    float3 tangent, bitangent;
    tangent_frame_from_triangle(uv0, uv1, uv2, p0, p1, p2, n, tangent, bitangent);
    float3 mapped = normalize(local.x * tangent + local.y * bitangent + local.z * n);
    if (length(mapped) < 0.1f || isnan(mapped.x)) return n;
    if (dot(mapped, geom_n) < 0.0f) mapped = -mapped;
    return mapped;
}

inline float3 material_shading_normal_sppm(GPU_Material mat,
                                           float2 hit_uv,
                                           float3 p0, float3 p1, float3 p2,
                                           float2 uv0, float2 uv1, float2 uv2,
                                           float3 n,
                                           float3 geom_n,
                                           array<texture2d<float>, 119> textures) {
    if (mat.normalTexIndex >= 0 && mat.normalTexIndex < 119) {
        n = normal_map_normal_sppm(mat.normalTexIndex, mat.normalWrapMode, mat.normalTexTransform, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    if (mat.bumpTexIndex >= 0 && mat.bumpTexIndex < 119) {
        n = bump_normal_sppm(mat.bumpTexIndex, mat.bumpScale, mat.bumpWrapMode, mat.bumpTexTransform, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, textures);
    }
    return n;
}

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
    constant uint &emissiveNEESamples [[buffer(19)]],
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
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, materials, textures, resolvedMat);

    float3 geom_n;
    float2 hit_uv;
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        hit_uv = hit.uv;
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
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        else n_obj = float3(0, 1, 0);

        float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
        n = normalize(normalMatrix * n_obj);
        if (length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        if (dot(n, geom_n) < 0.0f) { n = -n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = material_shading_normal(mat_tmp, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = geom_n;

    // Shading
    GPU_Material mat = materials[matIdx];

    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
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
            float3 ss_m = (abs(n.x) > 0.1f) ? normalize(cross(n, float3(0, 1, 0))) : normalize(cross(n, float3(1, 0, 0)));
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
            rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
            rays[index].direction = wi;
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
            rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
            rays[index].direction = wi;
            rays[index].tMax = 1e30f;
            rays[index].throughput.values *= albedo_spectral;
            rays[index].lastSpecularBounce = 1;
            rays[index].prevRU = ray.prevRU;
            rays[index].prevRL = float4(0.0f);
            rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces; // stays specular, propagate unchanged
            rays[index].etaScale = ray.etaScale;
        }

        if (!apply_russian_roulette(&rng_mirror, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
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
    constant uint &emissiveNEESamples [[buffer(19)]],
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
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, materials, textures, resolvedMat);

    float3 geom_n;
    float2 hit_uv;
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        hit_uv = hit.uv;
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
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        else n_obj = float3(0, 1, 0);

        float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
        n = normalize(normalMatrix * n_obj);
        if (length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        if (dot(n, geom_n) < 0.0f) { n = -n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = material_shading_normal(mat_tmp, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = geom_n;

    // Shading
    GPU_Material mat = materials[matIdx];

    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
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

        float3 ss = (abs(n.x) > 0.1f) ? normalize(cross(n, float3(0, 1, 0))) : normalize(cross(n, float3(1, 0, 0)));
        float3 ts = cross(n, ss);
        float3 wo_l = float3(dot(wo, ss), dot(wo, ts), dot(wo, n));

        // Check smoothness against raw roughness before the shader's safety clamp.
        bool effectivelySmooth = (etaMaterial == 1.0f) || (max(mat.roughness.x, mat.roughness.y) < 1e-3f);
        float alphax = max(0.001f, mat.roughness.x);
        float alphay = max(0.001f, mat.roughness.y);
        // PBRT v4 path regularization: roughen after first non-specular bounce
        if (regularize_path_bsdfs(ray.renderOptions) && ray.anyNonSpecularBounces) {
            regularize_distribution(alphax, alphay);
        }
        float3 kt = albedo;
        float3 kr = max(mat.k, float3(0.0f));
        float4 kt_spectral = sample_rgb_unbounded_spectrum_runtime(kt, ray.lambda.lambda, rgb2specData);
        float4 kr_spectral = sample_rgb_unbounded_spectrum_runtime(kr, ray.lambda.lambda, rgb2specData);

        RNG rng;
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
        float uc = rand_float(&rng);
        float u1 = rand_float(&rng);
        float u2 = rand_float(&rng);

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
            float lightChoicePMF = 1.0f;
            uint sampledLightIndex = 0u;
            float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, -wo);
            if (lightCount > 0u) {
                float uLight = rand_float(&rng_dl);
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
                    if (is_null_texture(envMap)) {
                        continue;
                    }
                    sample_infinite_light(&rng_dl, n, light, envMap, envMapMarginalCDF, envMapConditionalCDF, hit.p, L, Li, dist, p_light_infinite);
                } else if (light.type == 0) {
                    float3 toLight = light.position - hit.p;
                    dist = length(toLight);
                    L = toLight / dist;
                    Li = light.color / (dist * dist);
                    lightPoint = light.position;
                    lightNormal = -L;
                    hasLightEndpoint = true;
                } else if (light.type == 6) {
                    if (emissiveTriangleCount > 0) {
                        // Match PBRT's single direct-light strategy: sample one emissive primitive
                        // when the chosen light is area-like, instead of running a second NEE loop.
                        float uPick = rand_float(&rng_dl);
                        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                        if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                            sample_emissive_triangle_for_light(&rng_dl, hit.p, emissiveTriangles,
                                                               emissiveTriangleCDF, emissiveTriangleCount,
                                                               rangeStart, rangeEnd, uPick,
                                                               L, Li, dist, p_light_area, lightPoint, lightNormal);
                        } else {
                            sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                        }
                    } else {
                        sample_area_light(&rng_dl, hit.p, light, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                    hasLightEndpoint = true;
                } else if (light.type == 1) {
                    L = normalize(light.direction);
                    Li = light.color;
                    dist = 1e30f;
                } else if (light.type == 3) {
                    float3 toLight = light.position - hit.p;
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
                        float d = (cosThetaLight - cosTotalWidth) / (cosFalloffStart - cosTotalWidth);
                        falloff = (d * d) * (d * d);
                    }
                    Li = (light.color * falloff) / (dist * dist);
                    lightPoint = light.position;
                    lightNormal = -L;
                    hasLightEndpoint = true;
                } else if (light.type == 4) {
                    float3 toLight = light.position - hit.p;
                    dist = length(toLight);
                    L = toLight / dist;
                    float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                    float theta = acos(clamp(localDir.z, -1.0f, 1.0f));
                    float phi = atan2(localDir.y, localDir.x);
                    if (phi < 0) phi += 2.0f * M_PI_F;
                    float2 uv = float2(phi * (1.0f / (2.0f * M_PI_F)), theta * (1.0f / M_PI_F));
                    float4 texColor = float4(1.0f);
                    if (light.texIndex >= 0 && light.texIndex < 127) {
                        constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                        texColor = textures[light.texIndex].sample(bilinearSampler, uv);
                    }
                    Li = (light.color * texColor.xyz) / (dist * dist);
                    lightPoint = light.position;
                    lightNormal = -L;
                    hasLightEndpoint = true;
                } else if (light.type == 5) {
                    float3 toLight = light.position - hit.p;
                    dist = length(toLight);
                    L = toLight / dist;
                    float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                    if (localDir.z < 0.0f) {
                        Li = float3(0.0f);
                    } else {
                        float x = localDir.x / localDir.z;
                        float y = localDir.y / localDir.z;
                        float tanHalfFov = light.coneAngles.x;
                        if (abs(x) > tanHalfFov || abs(y) > tanHalfFov) {
                            Li = float3(0.0f);
                        } else {
                            float2 uv = float2(x / (2.0f * tanHalfFov) + 0.5f, y / (2.0f * tanHalfFov) + 0.5f);
                            float4 texColor = float4(1.0f);
                            if (light.texIndex >= 0 && light.texIndex < 127) {
                                constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                                texColor = textures[light.texIndex].sample(bilinearSampler, uv);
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
                    dist = 1e30f;
                }
                float3 wi_dl = L;
                float3 wi_l_dl = float3(dot(wi_dl, ss), dot(wi_dl, ts), dot(wi_dl, n));
                float3 f_dl;
                float p_bsdf_dl;
                if (!eval_rough_dielectric_f_pdf(wo_l, wi_l_dl, etaMaterial, alphax, alphay, kr, kt, BXDF_REFLECTION_FLAG | BXDF_TRANSMISSION_FLAG, f_dl, p_bsdf_dl)) {
                    continue;
                }

                bool useMIS = (lights[i].type == 2 || lights[i].type == 6);
                float lightPDF = lightChoicePMF;
                if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
                else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
                float bsdfPDF = useMIS ? p_bsdf_dl : 0.0f;
                float lightPDFForMIS = max(lightPDF, 1e-8f);
                float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
                float4 r_u_shadow = max(ray.prevRU, float4(0.0f)) * bsdfPDFForMIS;
                float4 r_l_shadow = max(ray.prevRU, float4(0.0f)) * lightPDFForMIS;

                float4 f_dl_spectral = sample_rgb_unbounded_spectrum_runtime(f_dl, ray.lambda.lambda, rgb2specData);
                float4 fCosSpectral = f_dl_spectral * absCosTheta(wi_l_dl);
                float3 unoccluded = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, lambdaPDFLocal, Li, fCosSpectral, rgb2specData);
                float3 shadowOrigin;
                float3 shadowDirection;
                float shadowMaxDistance;
                setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                     shadowOrigin, shadowDirection, shadowMaxDistance);

                bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                if (useQueuedShadow) {
                    uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                    if (out < shadowQueueCapacity) {
                        GPU_ShadowRay s;
                        s.origin = shadowOrigin;
                        s.direction = shadowDirection;
                        s.maxDistance = shadowMaxDistance;
                        s.pixelIndex = index;
                        s.contribution = unoccluded;
                        s.mediumIndex = ray.mediumIndex;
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
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                            float denom = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                            radiance += unoccluded / denom;
                        }
                    }
                } else {
                    raytracing::ray shadowRay;
                    shadowRay.origin = shadowOrigin;
                    shadowRay.direction = shadowDirection;
                    shadowRay.min_distance = 0.0f;
                    shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                        float denom = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                        radiance += unoccluded / denom;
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

            rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
            rays[index].direction = wi;
            rays[index].tMax = 1e30f;
            rays[index].lambda.pdf = lambdaPDFLocal;
            rays[index].lastSpecularBounce = lastSpecularBounce;
            rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces; // stays specular
            rays[index].prevRU = ray.prevRU;
            rays[index].prevRL = float4(0.0f); // delta BSDF

            if (isTransmission) {
                int resolvedMedium = resolve_transmitted_medium(entering, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
                rays[index].mediumIndex = resolvedMedium;
                rays[index].etaScale = ray.etaScale * (etap * etap);
            } else {
                rays[index].mediumIndex = ray.mediumIndex;
                rays[index].etaScale = ray.etaScale;
            }

            if (!apply_russian_roulette(&rng, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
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

        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
        rays[index].direction = wi;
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
            int resolvedMedium = resolve_transmitted_medium(entering, ray.mediumIndex, inst.insideMediumIndex, inst.outsideMediumIndex);
            rays[index].mediumIndex = resolvedMedium;
            rays[index].etaScale = ray.etaScale * (etap * etap);
            atomic_fetch_add_explicit(&mediumDebugCounters[0], 1u, memory_order_relaxed);
            int targetMedium = entering ? inst.insideMediumIndex : inst.outsideMediumIndex;
            int otherSideMedium = entering ? inst.outsideMediumIndex : inst.insideMediumIndex;
            if (targetMedium >= 0) {
                if (entering) atomic_fetch_add_explicit(&mediumDebugCounters[1], 1u, memory_order_relaxed);
                else atomic_fetch_add_explicit(&mediumDebugCounters[2], 1u, memory_order_relaxed);
            } else if (otherSideMedium >= 0) {
                atomic_fetch_add_explicit(&mediumDebugCounters[3], 1u, memory_order_relaxed);
            } else {
                atomic_fetch_add_explicit(&mediumDebugCounters[4], 1u, memory_order_relaxed);
            }
            if (resolvedMedium == ray.mediumIndex) {
                atomic_fetch_add_explicit(&mediumDebugCounters[5], 1u, memory_order_relaxed);
            }
        } else {
            rays[index].mediumIndex = ray.mediumIndex;
            rays[index].etaScale = ray.etaScale;
        }

        if (!apply_russian_roulette(&rng, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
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

        float3 ss = (abs(n.x) > 0.1f) ? normalize(cross(n, float3(0, 1, 0))) : normalize(cross(n, float3(1, 0, 0)));
        float3 ts = cross(n, ss);
        float3 wo_l = float3(dot(wo, ss), dot(wo, ts), dot(wo, n));

        RNG rng;
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
        float uc = rand_float(&rng);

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
            rays[index].mediumIndex = ray.mediumIndex;
            rays[index].etaScale = ray.etaScale;
        } else {
            // Thin dielectric transmission keeps direction through the sheet (no refraction).
            wi = -wo;
            wi_l = float3(dot(wi, ss), dot(wi, ts), dot(wi, n));
            // Analytic: T / (pt/sum) = T*sum/pt. Since pt=T: = sum
            deltaWeightSpectral = unit_spectral * (T * sum / pt);
            rays[index].lastSpecularBounce = 1u;
            rays[index].anyNonSpecularBounces = ray.anyNonSpecularBounces;
            rays[index].mediumIndex = ray.mediumIndex;
            rays[index].etaScale = ray.etaScale;
        }

        if (any(isnan(deltaWeightSpectral)) || any(isinf(deltaWeightSpectral))) {
            rays[index].active = false;
            return;
        }

        // Apply delta weight directly (no bounceScale — cos already cancelled analytically)
        rays[index].throughput.values *= deltaWeightSpectral;

        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
        rays[index].direction = wi;
        rays[index].tMax = 1e30f;
        rays[index].lambda.pdf = lambdaPDFLocal;
        rays[index].prevRU = ray.prevRU;
        rays[index].prevRL = float4(0.0f);

        if (!apply_russian_roulette(&rng, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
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
    constant uint &emissiveNEESamples [[buffer(19)]],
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
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, materials, textures, resolvedMat);

    float3 geom_n;
    float2 hit_uv;
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        hit_uv = hit.uv;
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
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        else n_obj = float3(0, 1, 0);

        float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
        n = normalize(normalMatrix * n_obj);
        if (length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        if (dot(n, geom_n) < 0.0f) { n = -n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = material_shading_normal(mat_tmp, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = geom_n;

    // Shading
    GPU_Material mat = materials[matIdx];
    uint emissiveSampleCount = max(emissiveNEESamples, 1u);
    
    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }
    
 // Metal
        float3 wo = -ray.direction;

        // Effectively smooth conductor: use delta reflection with conductor Fresnel
        bool effectivelySmooth = (max(mat.roughness.x, mat.roughness.y) < 1e-3f);
        if (effectivelySmooth && !ray.anyNonSpecularBounces) {
            float3 wi = reflect(-wo, n);
            float cosTheta = abs(dot(wo, n));
            float4 F = fresnel_conductor_spectral_raw(cosTheta, mat, ray.lambda.lambda, spectralConductorData, rgb2specData);
            rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
            rays[index].direction = wi;
            rays[index].tMax = 1e30f;
            rays[index].throughput.values *= F;
            rays[index].lastSpecularBounce = 1;
            rays[index].prevRU = ray.prevRU;
            rays[index].prevRL = float4(0.0f);
            rays[index].anyNonSpecularBounces = false;
            rays[index].etaScale = ray.etaScale;
            RNG rng_smooth;
            init_rng(&rng_smooth, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x));
            if (!apply_russian_roulette(&rng_smooth, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
                rays[index].active = false;
            }
            return;
        }

        float3 ss = (abs(n.x) > 0.1f) ? normalize(cross(n, float3(0, 1, 0))) : normalize(cross(n, float3(1, 0, 0)));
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
        float p_light_infinite = 1.0f;
        float lightChoicePMF = 1.0f;
        uint sampledLightIndex = 0u;
        float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo);
        if (lightCount > 0u) {
            float uLight = rand_float(&rng_dl);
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
                if (is_null_texture(envMap)) {
                    continue;
                }
                sample_infinite_light(&rng_dl, n, light, envMap, envMapMarginalCDF, envMapConditionalCDF, hit.p, L, Li, dist, p_light_infinite);
            } else if (light.type == 0) {
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 6) { // Diffuse area (approximate center+normal model)
                if (emissiveTriangleCount > 0) {
                    float uPick = rand_float(&rng_dl);
                    uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light(&rng_dl, hit.p, emissiveTriangles,
                                                           emissiveTriangleCDF, emissiveTriangleCount,
                                                           rangeStart, rangeEnd, uPick,
                                                           L, Li, dist, p_light_area, lightPoint, lightNormal);
                    } else {
                        sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                } else {
                    sample_area_light(&rng_dl, hit.p, light, L, Li, dist, p_light_area, lightPoint, lightNormal);
                }
                hasLightEndpoint = true;
            } else if (light.type == 1) { // Distant
                L = normalize(light.direction);
                Li = light.color;
                dist = 1e30f;
            } else if (light.type == 3) { // Spot
                float3 toLight = light.position - hit.p;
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
                    float d = (cosThetaLight - cosTotalWidth) / (cosFalloffStart - cosTotalWidth);
                    falloff = (d * d) * (d * d);
                }
                Li = (light.color * falloff) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 4) { // Goniometric
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                float theta = acos(clamp(localDir.z, -1.0f, 1.0f));
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0) phi += 2.0f * M_PI_F;
                float2 uv = float2(phi * (1.0f / (2.0f * M_PI_F)), theta * (1.0f / M_PI_F));
                float4 texColor = float4(1.0f);
                if (light.texIndex >= 0 && light.texIndex < 127) {
                    constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                    texColor = textures[light.texIndex].sample(bilinearSampler, uv);
                }
                Li = (light.color * texColor.xyz) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 5) { // Projection
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float tanHalfFov = light.coneAngles.x;
                    if (abs(x) > tanHalfFov || abs(y) > tanHalfFov) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * tanHalfFov) + 0.5f, y / (2.0f * tanHalfFov) + 0.5f);
                        float4 texColor = float4(1.0f);
                        if (light.texIndex >= 0 && light.texIndex < 127) {
                            constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                            texColor = textures[light.texIndex].sample(bilinearSampler, uv);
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
                dist = 1e30f;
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
                    bool useMIS = (lights[i].type == 2 || lights[i].type == 6);
                    float p_spec = trowbridge_reitz_visible_wm_pdf(wo_l, wh_l, alphax, alphay) / (4.0f * max(abs(dot(wo_l, wh_l)), 1e-6f));
                    float cosTheta = max(0.0f, dot(n, wi));
                    float lightPDF = lightChoicePMF;
                    if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
                    else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
                    float bsdfPDF = useMIS ? p_spec : 0.0f;
                    float lightPDFForMIS = max(lightPDF, 1e-8f);
                    float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
                    float4 r_u_shadow = max(ray.prevRU, float4(0.0f)) * bsdfPDFForMIS;
                    float4 r_l_shadow = max(ray.prevRU, float4(0.0f)) * lightPDFForMIS;
                    float4 fCosWeightedSpectral = f_light * cosTheta;
                    float3 unoccluded = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, ray.lambda.pdf, Li, fCosWeightedSpectral, rgb2specData);

                    float3 shadowOrigin;
                    float3 shadowDirection;
                    float shadowMaxDistance;
                    setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                         shadowOrigin, shadowDirection, shadowMaxDistance);

                    bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                    if (useQueuedShadow) {
                        uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                        if (out < shadowQueueCapacity) {
                            GPU_ShadowRay s;
                            s.origin = shadowOrigin;
                            s.direction = shadowDirection;
                            s.maxDistance = shadowMaxDistance;
                            s.pixelIndex = index;
                            s.contribution = unoccluded;
                            s.mediumIndex = ray.mediumIndex;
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
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                                float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                                radiance += unoccluded / denomMIS;
                            }
                        }
                    } else {
                        raytracing::ray shadowRay;
                        shadowRay.origin = shadowOrigin;
                        shadowRay.direction = shadowDirection;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                            float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                            radiance += unoccluded / denomMIS;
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
                sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L_emit, Li_emit, dist_emit, p_light_emit);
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
                            float3 unoccludedEmit = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, ray.lambda.pdf, Li_emit, fCosWeightedEmit, rgb2specData) * invEmissiveSamples;

                            bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                            if (useQueuedShadow) {
                                uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                                if (out < shadowQueueCapacity) {
                                    GPU_ShadowRay s;
                                    s.origin = hit.p + n * 0.005f;
                                    s.direction = L_emit;
                                    s.maxDistance = dist_emit - 0.002f;
                                    s.pixelIndex = index;
                                    s.contribution = unoccludedEmit;
                                    s.mediumIndex = ray.mediumIndex;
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
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                                        radiance += unoccludedEmit;
                                    }
                                }
                            } else {
                                raytracing::ray shadowRay;
                                shadowRay.origin = hit.p + n * 0.005f;
                                shadowRay.direction = L_emit;
                                shadowRay.min_distance = 0.0f;
                                shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                                    radiance += unoccludedEmit;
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
        float rnd1 = rand_float(&rng);
        float rnd2 = rand_float(&rng);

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

        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
        rays[index].direction = wi;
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
        if (!apply_russian_roulette(&rng, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
            return;
        }
        return;

}


// --- LayeredBxDF Port for CoatedDiffuse ---

inline float tr_layer(float dz, float3 w) {
    if (abs(dz) <= 1e-10f) return 1.0f;
    return exp(-abs(dz / w.z));
}

inline float power_heuristic_layered(float fPdf, float gPdf) {
    float f = fPdf, g = gPdf;
    return (f * f) / max(1e-8f, f * f + g * g);
}



inline float hg_p_layered(float3 wo, float3 wi, float g) {
    float cosT = dot(wo, wi);
    float denom = 1.0f + g * g + 2.0f * g * cosT;
    return (1.0f / (4.0f * M_PI_F)) * (1.0f - g * g) / max(1e-8f, denom * sqrt(abs(denom)));
}

inline float3 hg_sample_p_layered(float3 wo, float g, float2 u, thread float *pdf) {
    float cosT = sample_hg_cosine(g, u.x);
    float sinT = sqrt(max(0.0f, 1.0f - cosT * cosT));
    float phi = 2.0f * M_PI_F * u.y;
    float3 v1 = (abs(wo.x) > 0.1f) ? normalize(cross(wo, float3(0, 1, 0))) : normalize(cross(wo, float3(1, 0, 0)));
    float3 v2 = cross(wo, v1);
    float3 wi = sinT * cos(phi) * v1 + sinT * sin(phi) * v2 + cosT * wo;
    *pdf = hg_p_layered(wo, wi, g);
    return wi;
}

struct BSDFSampleLayered {
    float3 f;
    float3 wi;
    float pdf;
    bool isReflection;
    bool isTransmission;
    bool isSpecular;
    bool valid;
};

// Top Interface (Rough Dielectric)
inline float3 top_f(float3 wo, float3 wi, float eta, float alphax, float alphay) {
    bool reflect = (wo.z * wi.z >= 0.0f);
    if (reflect) {
        float3 wh = wo + wi;
        if (wh.x == 0.0f && wh.y == 0.0f && wh.z == 0.0f) return float3(0.0f);
        wh = normalize(wh);
        if (wh.z < 0.0f) wh = -wh;
        float F = fresnel_dielectric(abs(dot(wi, wh)), 1.0f, eta);
        float D = trowbridge_reitz_D(wh, alphax, alphay);
        float G = trowbridge_reitz_G(wo, wi, alphax, alphay);
        return float3(F * D * G / max(1e-8f, 4.0f * abs(wo.z) * abs(wi.z)));
    } else {
        float eta_it = (wo.z > 0.0f) ? eta : (1.0f / eta);
        float3 wh = normalize(wo + wi * eta_it);
        if (wh.z < 0.0f) wh = -wh;
        float F = fresnel_dielectric(abs(dot(wo, wh)), 1.0f, eta);
        float D = trowbridge_reitz_D(wh, alphax, alphay);
        float G = trowbridge_reitz_G(wo, wi, alphax, alphay);
        float denom = dot(wo, wh) + eta_it * dot(wi, wh);
        denom = denom * denom;
        if (denom == 0.0f) return float3(0.0f);
        // Radiance mode -> eta^2 scaling
        float val = (1.0f - F) * D * G * abs(dot(wi, wh)) * abs(dot(wo, wh)) / max(1e-8f, abs(wo.z) * abs(wi.z) * denom);
        return float3(val * eta_it * eta_it); // TODO check radiance scale vs Importance
    }
}

inline float top_pdf(float3 wo, float3 wi, float eta, float alphax, float alphay) {
    bool reflect = (wo.z * wi.z >= 0.0f);
    if (reflect) {
        float3 wh = wo + wi;
        if (wh.x == 0.0f && wh.y == 0.0f && wh.z == 0.0f) return 0.0f;
        wh = normalize(wh);
        if (wh.z < 0.0f) wh = -wh;
        float pdf_wh = trowbridge_reitz_visible_wm_pdf(wo, wh, alphax, alphay);
        float F = fresnel_dielectric(abs(dot(wo, wh)), 1.0f, eta);
        return F * pdf_wh / max(1e-8f, 4.0f * abs(dot(wo, wh)));
    } else {
        float eta_it = (wo.z > 0.0f) ? eta : (1.0f / eta);
        float3 wh = normalize(wo + wi * eta_it);
        if (wh.z < 0.0f) wh = -wh;
        float pdf_wh = trowbridge_reitz_visible_wm_pdf(wo, wh, alphax, alphay);
        float F = fresnel_dielectric(abs(dot(wo, wh)), 1.0f, eta);
        float denom = dot(wo, wh) + eta_it * dot(wi, wh);
        if (denom == 0.0f) return 0.0f;
        float dwh_dwi = abs(dot(wi, wh)) * eta_it * eta_it / (denom * denom);
        return (1.0f - F) * pdf_wh * dwh_dwi;
    }
}

inline BSDFSampleLayered top_sample_f(float3 wo, float uc, float2 u, float eta, float alphax, float alphay) {
    BSDFSampleLayered s;
    s.valid = false;
    float3 wh = sample_trowbridge_reitz_visible_normal(wo, alphax, alphay, u.x, u.y);
    if (wo.z * wh.z < 0.0f) wh = -wh;
    
    float F = fresnel_dielectric(abs(dot(wo, wh)), 1.0f, eta);
    if (uc < F) {
        s.wi = -wo + 2.0f * dot(wo, wh) * wh;
        if (wo.z * s.wi.z <= 0.0f) return s;
        s.isReflection = true;  s.isTransmission = false; s.isSpecular = false;
        
        float D = trowbridge_reitz_D(wh, alphax, alphay);
        float G = trowbridge_reitz_G(wo, s.wi, alphax, alphay);
        s.f = float3(F * D * G / max(1e-8f, 4.0f * abs(wo.z) * abs(s.wi.z)));
        float pdf_wh = trowbridge_reitz_visible_wm_pdf(wo, wh, alphax, alphay);
        s.pdf = F * pdf_wh / max(1e-8f, 4.0f * abs(dot(wo, wh)));
        s.valid = (s.pdf > 0.0f);
    } else {
        float eta_it = (wo.z > 0.0f) ? (1.0f / eta) : eta;
        float cosTheta_i = dot(wo, wh);
        float sin2Theta_i = max(0.0f, 1.0f - cosTheta_i * cosTheta_i);
        float sin2Theta_t = eta_it * eta_it * sin2Theta_i;
        if (sin2Theta_t >= 1.0f) return s;
        float cosTheta_t = sqrt(1.0f - sin2Theta_t);
        if (cosTheta_i < 0.0f) cosTheta_t = -cosTheta_t;
        s.wi = -eta_it * wo + (eta_it * cosTheta_i - cosTheta_t) * wh;
        
        if (wo.z * s.wi.z >= 0.0f) return s;
        s.isReflection = false; s.isTransmission = true; s.isSpecular = false;
        
        float D = trowbridge_reitz_D(wh, alphax, alphay);
        float G = trowbridge_reitz_G(wo, s.wi, alphax, alphay);
        float eta_val = (wo.z > 0.0f) ? eta : (1.0f / eta);
        float denom = dot(wo, wh) + eta_val * dot(s.wi, wh);
        denom = denom * denom;
        float val = (1.0f - F) * D * G * abs(dot(s.wi, wh)) * abs(dot(wo, wh)) / max(1e-8f, abs(wo.z) * abs(s.wi.z) * denom);
        s.f = float3(val * eta_val * eta_val);
        
        float pdf_wh = trowbridge_reitz_visible_wm_pdf(wo, wh, alphax, alphay);
        float dwh_dwi = abs(dot(s.wi, wh)) * eta_val * eta_val / max(1e-8f, denom);
        s.pdf = (1.0f - F) * pdf_wh * dwh_dwi;
        s.valid = (s.pdf > 0.0f);
    }
    return s;
}

/// Reflection-only variant of top_sample_f for layered BxDF random walk.
/// Always returns a reflection sample (never transmission).
/// BSDF value is weighted by Fresnel F, PDF is for the reflection-only distribution.
inline BSDFSampleLayered top_sample_f_reflect(float3 wo, float2 u, float eta, float alphax, float alphay) {
    BSDFSampleLayered s;
    s.valid = false;
    float3 wh = sample_trowbridge_reitz_visible_normal(wo, alphax, alphay, u.x, u.y);
    if (wo.z * wh.z < 0.0f) wh = -wh;

    s.wi = -wo + 2.0f * dot(wo, wh) * wh;
    if (wo.z * s.wi.z <= 0.0f) return s;
    s.isReflection = true; s.isTransmission = false; s.isSpecular = false;

    float F = fresnel_dielectric(abs(dot(wo, wh)), 1.0f, eta);
    float D = trowbridge_reitz_D(wh, alphax, alphay);
    float G = trowbridge_reitz_G(wo, s.wi, alphax, alphay);
    s.f = float3(F * D * G / max(1e-8f, 4.0f * abs(wo.z) * abs(s.wi.z)));
    float pdf_wh = trowbridge_reitz_visible_wm_pdf(wo, wh, alphax, alphay);
    s.pdf = pdf_wh / max(1e-8f, 4.0f * abs(dot(wo, wh)));
    s.valid = (s.pdf > 0.0f);
    return s;
}

// Bottom Interface (Diffuse)
inline float3 bottom_f(float3 wo, float3 wi, float3 R) {
    if (wo.z * wi.z <= 0.0f) return float3(0.0f);
    return R * (1.0f / M_PI_F);
}

inline float bottom_pdf(float3 wo, float3 wi) {
    if (wo.z * wi.z <= 0.0f) return 0.0f;
    return abs(wi.z) * (1.0f / M_PI_F);
}

inline BSDFSampleLayered bottom_sample_f(float3 wo, float2 u, float3 R) {
    BSDFSampleLayered s;
    s.valid = false;
    float r = sqrt(u.x);
    float theta = 2.0f * M_PI_F * u.y;
    float x = r * cos(theta);
    float y = r * sin(theta);
    float z = sqrt(max(0.0f, 1.0f - x * x - y * y));
    if (wo.z < 0.0f) z = -z;
    s.wi = normalize(float3(x, y, z));
    s.f = R * (1.0f / M_PI_F);
    s.pdf = abs(s.wi.z) * (1.0f / M_PI_F);
    s.isReflection = true; s.isTransmission = false; s.isSpecular = false;
    s.valid = true;
    return s;
}

// ----------------------------------------------------
// Conductor Bottom Interface (for CoatedConductor)
// ----------------------------------------------------

inline float3 bottom_conductor_f(float3 wo, float3 wi, float3 cEta, float3 cK,
                                  float alphax, float alphay) {
    if (wo.z * wi.z <= 0.0f) return float3(0.0f);
    float3 wh = normalize(wo + wi);
    if (wh.z < 0.0f) wh = -wh;
    float3 F = fresnel_conductor(abs(dot(wi, wh)), float3(1.0f), cEta, cK);
    float D = trowbridge_reitz_D(wh, alphax, alphay);
    float G = trowbridge_reitz_G(wo, wi, alphax, alphay);
    return F * D * G / max(1e-8f, 4.0f * abs(wo.z) * abs(wi.z));
}

inline float bottom_conductor_pdf(float3 wo, float3 wi, float alphax, float alphay) {
    if (wo.z * wi.z <= 0.0f) return 0.0f;
    float3 wh = normalize(wo + wi);
    if (wh.z < 0.0f) wh = -wh;
    return trowbridge_reitz_visible_wm_pdf(wo, wh, alphax, alphay)
           / max(1e-6f, 4.0f * abs(dot(wo, wh)));
}

inline BSDFSampleLayered bottom_conductor_sample_f(float3 wo, float2 u,
                                                    float3 cEta, float3 cK,
                                                    float alphax, float alphay) {
    BSDFSampleLayered s;
    s.valid = false;
    s.f = float3(0.0f); s.wi = float3(0.0f); s.pdf = 0.0f;
    s.isReflection = false; s.isTransmission = false; s.isSpecular = false;
    if (abs(wo.z) < 1e-6f) return s;
    float3 wh = sample_trowbridge_reitz_visible_normal(wo, alphax, alphay, u.x, u.y);
    if (dot(wo, wh) < 0.0f) wh = -wh;
    s.wi = -wo + 2.0f * dot(wo, wh) * wh;
    if (wo.z * s.wi.z <= 0.0f) return s;
    float3 F = fresnel_conductor(abs(dot(s.wi, wh)), float3(1.0f), cEta, cK);
    float D = trowbridge_reitz_D(wh, alphax, alphay);
    float G = trowbridge_reitz_G(wo, s.wi, alphax, alphay);
    s.f = F * D * G / max(1e-8f, 4.0f * abs(wo.z) * abs(s.wi.z));
    s.pdf = trowbridge_reitz_visible_wm_pdf(wo, wh, alphax, alphay)
            / max(1e-6f, 4.0f * abs(dot(wo, wh)));
    s.isReflection = true; s.isTransmission = false; s.isSpecular = false;
    s.valid = (s.pdf > 0.0f);
    return s;
}

// ----------------------------------------------------
// LayeredBxDF Main Methods
// ----------------------------------------------------

inline float layered_bxdf_pdf(float3 wo, float3 wi, float thickness, float3 albedo, float g, int maxDepth, int nSamples, float eta, float3 diffuseR, float alphax, float alphay, thread RNG *rng) {
    bool enteredTop = (wo.z > 0.0f);
    float pdfSum = 0.0f;
    bool sameHemisphere = (wo.z * wi.z > 0.0f);
    
    if (sameHemisphere) {
        // Entrance layer reflection
        if (enteredTop) pdfSum += float(nSamples) * top_pdf(wo, wi, eta, alphax, alphay);
        else pdfSum += float(nSamples) * bottom_pdf(wo, wi);
    }
    
    for (int s = 0; s < nSamples; ++s) {
        if (sameHemisphere) {
            // TRT (Transmission - Reflection - Transmission)
            BSDFSampleLayered wos, wis;
            if (enteredTop) {
                wos = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                wis = top_sample_f(wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
            } else {
                wos = bottom_sample_f(wo, float2(rand_float(rng), rand_float(rng)), diffuseR);
                wis = bottom_sample_f(wi, float2(rand_float(rng), rand_float(rng)), diffuseR);
            }
            if (!wos.valid || !wos.isTransmission || !wis.valid || !wis.isTransmission) continue;
            
            // MIS
            BSDFSampleLayered rs;
            float rPDF;
            if (enteredTop) {
                rs = bottom_sample_f(-wos.wi, float2(rand_float(rng), rand_float(rng)), diffuseR);
                rPDF = bottom_pdf(-wos.wi, -wis.wi);
            } else {
                rs = top_sample_f(-wos.wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                rPDF = top_pdf(-wos.wi, -wis.wi, eta, alphax, alphay);
            }
            if (rs.valid && rs.isReflection) {
                float wt1 = power_heuristic_layered(wis.pdf, rPDF);
                pdfSum += wt1 * rPDF;
                float tPDF = enteredTop ? top_pdf(-rs.wi, wi, eta, alphax, alphay) : bottom_pdf(-rs.wi, wi);
                float wt2 = power_heuristic_layered(rs.pdf, tPDF);
                pdfSum += wt2 * tPDF;
            }
        } else {
            // TT (Transmission - Transmission)
            BSDFSampleLayered wos, wis;
            if (enteredTop) {
                wos = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                wis = bottom_sample_f(wi, float2(rand_float(rng), rand_float(rng)), diffuseR);
            } else {
                wos = bottom_sample_f(wo, float2(rand_float(rng), rand_float(rng)), diffuseR);
                wis = top_sample_f(wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
            }
            if (!wos.valid || !wos.isTransmission || !wis.valid || !wis.isTransmission) continue;
            
            float toPDF, tiPDF;
            if (enteredTop) {
                toPDF = bottom_pdf(wo, -wis.wi);
                tiPDF = top_pdf(-wos.wi, wi, eta, alphax, alphay);
            } else {
                toPDF = top_pdf(wo, -wis.wi, eta, alphax, alphay);
                tiPDF = bottom_pdf(-wos.wi, wi);
            }
            pdfSum += (toPDF + tiPDF) * 0.5f;
        }
    }
    float estimatedPdf = pdfSum / float(max(1, nSamples));
    // pbrt-v4 LayeredBxDF::PDF returns Lerp(0.9, 1/(4*pi), estimatedPdf).
    return (0.1f * (1.0f / (4.0f * M_PI_F))) + (0.9f * estimatedPdf);
}

inline float3 layered_bxdf_sample_f(float3 wo, thread float3* wi_out, thread float* pdf_out, float thickness, float3 albedo, float g, int maxDepth, int nSamples, float eta, float3 diffuseR, float alphax, float alphay, thread RNG *rng) {
    bool enteredTop = (wo.z > 0.0f);
    BSDFSampleLayered bs;
    if (enteredTop) bs = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
    else bs = bottom_sample_f(wo, float2(rand_float(rng), rand_float(rng)), diffuseR);
    
    if (!bs.valid || bs.pdf == 0.0f) return float3(0.0f);
    if (bs.isReflection) {
        *wi_out = bs.wi;
        *pdf_out = bs.pdf; // It will be corrected by MIS caller if needed, wait, Layered relies on exact PDF here.
        float3 f_eval = bs.f;
        // PBRT: f = bs.f * AbsCosTheta. Note: BSDFSample returns un-cos-weighted f.
        // But our direct top_sample_f returns standard BSDF format f, NOT cosine-weighted throughput.
        // Actually, PBRT's Sample_f does cos-weighting for random walk tracking only.
        // We will just return the valid reflection.
        return f_eval;
    }
    
    float3 f = bs.f * abs(bs.wi.z);
    float pdf = bs.pdf;
    float z = enteredTop ? thickness : 0.0f;
    float3 w = bs.wi;
    
    bool hasAlbedo = (albedo.x > 0.0f || albedo.y > 0.0f || albedo.z > 0.0f);
    
    for (int depth = 0; depth < maxDepth; ++depth) {
        float maxBeta = max(f.x, max(f.y, f.z)) / max(1e-8f, pdf);
        if (depth > 3 && maxBeta < 0.25f) {
            float q = max(0.0f, 1.0f - maxBeta);
            if (rand_float(rng) < q) return float3(0.0f);
            pdf *= (1.0f - q);
        }
        if (w.z == 0.0f) return float3(0.0f);
        
        if (hasAlbedo) {
            float sigma_t = 1.0f;
            float dz = -log(max(1e-8f, 1.0f - rand_float(rng))) * abs(w.z) / sigma_t;
            float zp = (w.z > 0.0f) ? (z + dz) : (z - dz);
            if (zp == z) return float3(0.0f);
            
            if (0.0f < zp && zp < thickness) {
                // Scatter in medium
                float p_phase;
                float3 wi_phase = hg_sample_p_layered(-w, g, float2(rand_float(rng), rand_float(rng)), &p_phase);
                if (p_phase == 0.0f || wi_phase.z == 0.0f) return float3(0.0f);
                
                f *= albedo * p_phase;
                pdf *= p_phase;
                w = wi_phase;
                z = zp;
                continue;
            }
            z = clamp(zp, 0.0f, thickness);
        } else {
            z = (z == thickness) ? 0.0f : thickness;
            f *= tr_layer(thickness, w);
        }
        
        BSDFSampleLayered intf;
        if (z == 0.0f) intf = bottom_sample_f(-w, float2(rand_float(rng), rand_float(rng)), diffuseR);
        else intf = top_sample_f(-w, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
        
        if (!intf.valid || intf.pdf == 0.0f || intf.wi.z == 0.0f) return float3(0.0f);
        f *= intf.f;
        pdf *= intf.pdf;
        w = intf.wi;
        
        if (intf.isTransmission) {
            *wi_out = w;
            *pdf_out = pdf;
            // PBRT v4 LayeredBxDF::Sample_f returns the accumulated walk throughput
            // directly (without dividing by AbsCosTheta). The caller multiplies by
            // AbsCosTheta(wi) / pdf, which supplies the missing exit cosine.
            return f;
        }

        f *= abs(intf.wi.z);
    }
    return float3(0.0f);
}

inline float3 layered_bxdf_f(float3 wo, float3 wi, float thickness, float3 albedo, float g, int maxDepth, int nSamples, float eta, float3 diffuseR, float alphax, float alphay, thread RNG *rng) {
    float3 f = float3(0.0f);
    bool enteredTop = (wo.z > 0.0f);
    bool sameHemi = (wo.z * wi.z > 0.0f);
    float exitZ = (sameHemi ^ enteredTop) ? 0.0f : thickness;
    
    if (sameHemi) {
        if (enteredTop) f = float(nSamples) * top_f(wo, wi, eta, alphax, alphay);
        else f = float(nSamples) * bottom_f(wo, wi, diffuseR);
    }
    
    bool hasAlbedo = (albedo.x > 0.0f || albedo.y > 0.0f || albedo.z > 0.0f);
    
    for (int s = 0; s < nSamples; ++s) {
        BSDFSampleLayered wos;
        if (enteredTop) wos = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
        else wos = bottom_sample_f(wo, float2(rand_float(rng), rand_float(rng)), diffuseR);
        if (!wos.valid || !wos.isTransmission) continue;
        
        BSDFSampleLayered wis;
        if (!sameHemi ^ enteredTop) wis = top_sample_f(wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
        else wis = bottom_sample_f(wi, float2(rand_float(rng), rand_float(rng)), diffuseR);
        if (!wis.valid || !wis.isTransmission) continue;
        
        float3 beta = wos.f * abs(wos.wi.z) / max(1e-8f, wos.pdf);
        float z = enteredTop ? thickness : 0.0f;
        float3 w = wos.wi;
        
        for (int depth = 0; depth < maxDepth; ++depth) {
            float maxBeta = max(beta.x, max(beta.y, beta.z));
            if (depth > 3 && maxBeta < 0.25f) {
                float q = max(0.0f, 1.0f - maxBeta);
                if (rand_float(rng) < q) break;
                beta /= max(1e-8f, 1.0f - q);
            }
            
            if (!hasAlbedo) {
                z = (z == thickness) ? 0.0f : thickness;
                beta *= tr_layer(thickness, w);
            } else {
                float sigma_t = 1.0f;
                float dz = -log(max(1e-8f, 1.0f - rand_float(rng))) * abs(w.z) / sigma_t;
                float zp = (w.z > 0.0f) ? (z + dz) : (z - dz);
                if (zp == z) continue;
                
                if (0.0f < zp && zp < thickness) {
                    float wt = power_heuristic_layered(wis.pdf, hg_p_layered(-w, -wis.wi, g));
                    f += beta * albedo * hg_p_layered(-w, -wis.wi, g) * wt * tr_layer(zp - exitZ, wis.wi) * wis.f / max(1e-8f, wis.pdf);
                    
                    float p_phase;
                    float3 wi_phase = hg_sample_p_layered(-w, g, float2(rand_float(rng), rand_float(rng)), &p_phase);
                    if (p_phase == 0.0f || wi_phase.z == 0.0f) continue;
                    beta *= albedo * p_phase / p_phase; // Which cancels out basically
                    w = wi_phase;
                    z = zp;
                    // Connect to exit via reflection if needed handling
                    continue;
                }
                z = clamp(zp, 0.0f, thickness);
            }
            
            if (z == exitZ) {
                // Exit via reflection — use reflection-only sampling (pbrt-v4 BxDFReflTransFlags::Reflection)
                BSDFSampleLayered bs;
                if (z == 0.0f) bs = bottom_sample_f(-w, float2(rand_float(rng), rand_float(rng)), diffuseR);
                else bs = top_sample_f_reflect(-w, float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                if (!bs.valid || bs.pdf == 0.0f) break;
                beta *= bs.f * abs(bs.wi.z) / max(1e-8f, bs.pdf);
                w = bs.wi;
            } else {
                // Bounce off non-exit interface and accumulate NEE to exit
                float3 fNonExit = (z == 0.0f) ? bottom_f(-w, -wis.wi, diffuseR) : top_f(-w, -wis.wi, eta, alphax, alphay);
                float pdfNonExit = (z == 0.0f) ? bottom_pdf(-w, -wis.wi) : top_pdf(-w, -wis.wi, eta, alphax, alphay);
                float wt = power_heuristic_layered(wis.pdf, pdfNonExit);
                f += beta * fNonExit * abs(wis.wi.z) * wt * tr_layer(thickness, wis.wi) * wis.f / max(1e-8f, wis.pdf);

                // Reflection-only sampling at non-exit interface (pbrt-v4 BxDFReflTransFlags::Reflection)
                BSDFSampleLayered bs;
                if (z == 0.0f) bs = bottom_sample_f(-w, float2(rand_float(rng), rand_float(rng)), diffuseR);
                else bs = top_sample_f_reflect(-w, float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                if (!bs.valid || bs.pdf == 0.0f) break;
                beta *= bs.f * abs(bs.wi.z) / max(1e-8f, bs.pdf);
                w = bs.wi;

                float3 fExit = (exitZ == 0.0f) ? bottom_f(-w, wi, diffuseR) : top_f(-w, wi, eta, alphax, alphay);
                float exitPDF = (exitZ == 0.0f) ? bottom_pdf(-w, wi) : top_pdf(-w, wi, eta, alphax, alphay);
                wt = power_heuristic_layered(bs.pdf, exitPDF);
                f += beta * tr_layer(thickness, bs.wi) * fExit * wt;
            }
        }
    }
    return f / float(max(1, nSamples));
}

// ----------------------------------------------------
// Spectral LayeredBxDF variants for CoatedDiffuse (types 7/10)
// These operate on float4 (per-wavelength) values for diffuse reflectance
// and coat albedo, avoiding the RGB→spectral round-trip error.
// Top dielectric layer is achromatic (broadcast scalar to float4).
// ----------------------------------------------------

inline float4 layered_bxdf_f_spectral(float3 wo, float3 wi, float thickness, float4 coatAlb_s, float g, int maxDepth, int nSamples, float eta, float4 diffuseR_s, float alphax, float alphay, thread RNG *rng) {
    float4 f = float4(0.0f);
    bool enteredTop = (wo.z > 0.0f);
    bool sameHemi = (wo.z * wi.z > 0.0f);
    float exitZ = (sameHemi ^ enteredTop) ? 0.0f : thickness;

    if (sameHemi) {
        if (enteredTop) f = float(nSamples) * float4(top_f(wo, wi, eta, alphax, alphay).x);
        else f = float(nSamples) * diffuseR_s * (1.0f / M_PI_F);
    }

    bool hasAlbedo = any(coatAlb_s > 0.0f);

    for (int s = 0; s < nSamples; ++s) {
        BSDFSampleLayered wos;
        float4 wos_f_s;
        if (enteredTop) {
            wos = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
            wos_f_s = float4(wos.f.x);
        } else {
            wos = bottom_sample_f(wo, float2(rand_float(rng), rand_float(rng)), float3(1.0f));
            wos_f_s = diffuseR_s * (1.0f / M_PI_F);
        }
        if (!wos.valid || !wos.isTransmission) continue;

        BSDFSampleLayered wis;
        float4 wis_f_s;
        if (!sameHemi ^ enteredTop) {
            wis = top_sample_f(wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
            wis_f_s = float4(wis.f.x);
        } else {
            wis = bottom_sample_f(wi, float2(rand_float(rng), rand_float(rng)), float3(1.0f));
            wis_f_s = diffuseR_s * (1.0f / M_PI_F);
        }
        if (!wis.valid || !wis.isTransmission) continue;

        float4 beta = wos_f_s * abs(wos.wi.z) / max(1e-8f, wos.pdf);
        float z = enteredTop ? thickness : 0.0f;
        float3 w = wos.wi;

        for (int depth = 0; depth < maxDepth; ++depth) {
            float maxBeta = max(max(beta.x, beta.y), max(beta.z, beta.w));
            if (depth > 3 && maxBeta < 0.25f) {
                float q = max(0.0f, 1.0f - maxBeta);
                if (rand_float(rng) < q) break;
                beta /= max(1e-8f, 1.0f - q);
            }

            if (!hasAlbedo) {
                z = (z == thickness) ? 0.0f : thickness;
                beta *= tr_layer(thickness, w);
            } else {
                float sigma_t = 1.0f;
                float dz = -log(max(1e-8f, 1.0f - rand_float(rng))) * abs(w.z) / sigma_t;
                float zp = (w.z > 0.0f) ? (z + dz) : (z - dz);
                if (zp == z) continue;

                if (0.0f < zp && zp < thickness) {
                    float wt = power_heuristic_layered(wis.pdf, hg_p_layered(-w, -wis.wi, g));
                    f += beta * coatAlb_s * hg_p_layered(-w, -wis.wi, g) * wt * tr_layer(zp - exitZ, wis.wi) * wis_f_s / max(1e-8f, wis.pdf);

                    float p_phase;
                    float3 wi_phase = hg_sample_p_layered(-w, g, float2(rand_float(rng), rand_float(rng)), &p_phase);
                    if (p_phase == 0.0f || wi_phase.z == 0.0f) continue;
                    beta *= coatAlb_s;
                    w = wi_phase;
                    z = zp;
                    continue;
                }
                z = clamp(zp, 0.0f, thickness);
            }

            if (z == exitZ) {
                BSDFSampleLayered bs;
                float4 bs_f_s;
                if (z == 0.0f) {
                    bs = bottom_sample_f(-w, float2(rand_float(rng), rand_float(rng)), float3(1.0f));
                    bs_f_s = diffuseR_s * (1.0f / M_PI_F);
                } else {
                    bs = top_sample_f_reflect(-w, float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                    bs_f_s = float4(bs.f.x);
                }
                if (!bs.valid || bs.pdf == 0.0f) break;
                beta *= bs_f_s * abs(bs.wi.z) / max(1e-8f, bs.pdf);
                w = bs.wi;
            } else {
                float4 fNonExit = (z == 0.0f) ? diffuseR_s * (1.0f / M_PI_F) : float4(top_f(-w, -wis.wi, eta, alphax, alphay).x);
                float pdfNonExit = (z == 0.0f) ? bottom_pdf(-w, -wis.wi) : top_pdf(-w, -wis.wi, eta, alphax, alphay);
                float wt = power_heuristic_layered(wis.pdf, pdfNonExit);
                f += beta * fNonExit * abs(wis.wi.z) * wt * tr_layer(thickness, wis.wi) * wis_f_s / max(1e-8f, wis.pdf);

                BSDFSampleLayered bs;
                float4 bs_f_s;
                if (z == 0.0f) {
                    bs = bottom_sample_f(-w, float2(rand_float(rng), rand_float(rng)), float3(1.0f));
                    bs_f_s = diffuseR_s * (1.0f / M_PI_F);
                } else {
                    bs = top_sample_f_reflect(-w, float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                    bs_f_s = float4(bs.f.x);
                }
                if (!bs.valid || bs.pdf == 0.0f) break;
                beta *= bs_f_s * abs(bs.wi.z) / max(1e-8f, bs.pdf);
                w = bs.wi;

                float4 fExit = (exitZ == 0.0f) ? diffuseR_s * (1.0f / M_PI_F) : float4(top_f(-w, wi, eta, alphax, alphay).x);
                wt = power_heuristic_layered(bs.pdf, (exitZ == 0.0f) ? bottom_pdf(-w, wi) : top_pdf(-w, wi, eta, alphax, alphay));
                f += beta * tr_layer(thickness, bs.wi) * fExit * wt;
            }
        }
    }
    return f / float(max(1, nSamples));
}

inline float4 layered_bxdf_sample_f_spectral(float3 wo, thread float3* wi_out, thread float* pdf_out, float thickness, float4 coatAlb_s, float g, int maxDepth, int nSamples, float eta, float4 diffuseR_s, float alphax, float alphay, thread RNG *rng) {
    bool enteredTop = (wo.z > 0.0f);
    BSDFSampleLayered bs;
    float4 bs_f_s;
    if (enteredTop) {
        bs = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
        bs_f_s = float4(bs.f.x);
    } else {
        bs = bottom_sample_f(wo, float2(rand_float(rng), rand_float(rng)), float3(1.0f));
        bs_f_s = diffuseR_s * (1.0f / M_PI_F);
    }

    if (!bs.valid || bs.pdf == 0.0f) return float4(0.0f);
    if (bs.isReflection) {
        *wi_out = bs.wi;
        *pdf_out = bs.pdf;
        return bs_f_s;
    }

    float4 f = bs_f_s * abs(bs.wi.z);
    float pdf = bs.pdf;
    float z = enteredTop ? thickness : 0.0f;
    float3 w = bs.wi;

    bool hasAlbedo = any(coatAlb_s > 0.0f);

    for (int depth = 0; depth < maxDepth; ++depth) {
        float maxF = max(max(f.x, f.y), max(f.z, f.w)) / max(1e-8f, pdf);
        if (depth > 3 && maxF < 0.25f) {
            float q = max(0.0f, 1.0f - maxF);
            if (rand_float(rng) < q) return float4(0.0f);
            pdf *= (1.0f - q);
        }
        if (w.z == 0.0f) return float4(0.0f);

        if (hasAlbedo) {
            float sigma_t = 1.0f;
            float dz = -log(max(1e-8f, 1.0f - rand_float(rng))) * abs(w.z) / sigma_t;
            float zp = (w.z > 0.0f) ? (z + dz) : (z - dz);
            if (zp == z) return float4(0.0f);

            if (0.0f < zp && zp < thickness) {
                float p_phase;
                float3 wi_phase = hg_sample_p_layered(-w, g, float2(rand_float(rng), rand_float(rng)), &p_phase);
                if (p_phase == 0.0f || wi_phase.z == 0.0f) return float4(0.0f);

                f *= coatAlb_s * p_phase;
                pdf *= p_phase;
                w = wi_phase;
                z = zp;
                continue;
            }
            z = clamp(zp, 0.0f, thickness);
        } else {
            z = (z == thickness) ? 0.0f : thickness;
            f *= tr_layer(thickness, w);
        }

        BSDFSampleLayered intf;
        float4 intf_f_s;
        if (z == 0.0f) {
            intf = bottom_sample_f(-w, float2(rand_float(rng), rand_float(rng)), float3(1.0f));
            intf_f_s = diffuseR_s * (1.0f / M_PI_F);
        } else {
            intf = top_sample_f(-w, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
            intf_f_s = float4(intf.f.x);
        }

        if (!intf.valid || intf.pdf == 0.0f || intf.wi.z == 0.0f) return float4(0.0f);
        f *= intf_f_s;
        pdf *= intf.pdf;
        w = intf.wi;

        if (intf.isTransmission) {
            *wi_out = w;
            *pdf_out = pdf;
            return f;
        }

        f *= abs(intf.wi.z);
    }
    return float4(0.0f);
}

// ----------------------------------------------------
// LayeredBxDF Conductor Variants (CoatedConductor type 8)
// These mirror the diffuse layered functions but use conductor bottom interface.
// The conductor bottom is reflection-only, so bottom_sample_f always returns
// isReflection=true (never isTransmission). The random walk naturally handles
// this: rays bounce back up through the coating instead of transmitting out.
// ----------------------------------------------------

inline float layered_bxdf_pdf_conductor(float3 wo, float3 wi, float thickness, float3 albedo, float g, int maxDepth, int nSamples, float eta, float3 cEta, float3 cK, float condAlphax, float condAlphay, float alphax, float alphay, thread RNG *rng) {
    bool enteredTop = (wo.z > 0.0f);
    float pdfSum = 0.0f;
    bool sameHemisphere = (wo.z * wi.z > 0.0f);

    if (sameHemisphere) {
        if (enteredTop) pdfSum += float(nSamples) * top_pdf(wo, wi, eta, alphax, alphay);
        else pdfSum += float(nSamples) * bottom_conductor_pdf(wo, wi, condAlphax, condAlphay);
    }

    for (int s = 0; s < nSamples; ++s) {
        if (sameHemisphere) {
            BSDFSampleLayered wos, wis;
            if (enteredTop) {
                wos = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                wis = top_sample_f(wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
            } else {
                wos = bottom_conductor_sample_f(wo, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
                wis = bottom_conductor_sample_f(wi, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
            }
            if (!wos.valid || !wos.isTransmission || !wis.valid || !wis.isTransmission) continue;

            BSDFSampleLayered rs;
            float rPDF;
            if (enteredTop) {
                rs = bottom_conductor_sample_f(-wos.wi, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
                rPDF = bottom_conductor_pdf(-wos.wi, -wis.wi, condAlphax, condAlphay);
            } else {
                rs = top_sample_f(-wos.wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                rPDF = top_pdf(-wos.wi, -wis.wi, eta, alphax, alphay);
            }
            if (rs.valid && rs.isReflection) {
                float wt1 = power_heuristic_layered(wis.pdf, rPDF);
                pdfSum += wt1 * rPDF;
                float tPDF = enteredTop ? top_pdf(-rs.wi, wi, eta, alphax, alphay) : bottom_conductor_pdf(-rs.wi, wi, condAlphax, condAlphay);
                float wt2 = power_heuristic_layered(rs.pdf, tPDF);
                pdfSum += wt2 * tPDF;
            }
        } else {
            BSDFSampleLayered wos, wis;
            if (enteredTop) {
                wos = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                wis = bottom_conductor_sample_f(wi, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
            } else {
                wos = bottom_conductor_sample_f(wo, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
                wis = top_sample_f(wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
            }
            if (!wos.valid || !wos.isTransmission || !wis.valid || !wis.isTransmission) continue;

            float toPDF, tiPDF;
            if (enteredTop) {
                toPDF = bottom_conductor_pdf(wo, -wis.wi, condAlphax, condAlphay);
                tiPDF = top_pdf(-wos.wi, wi, eta, alphax, alphay);
            } else {
                toPDF = top_pdf(wo, -wis.wi, eta, alphax, alphay);
                tiPDF = bottom_conductor_pdf(-wos.wi, wi, condAlphax, condAlphay);
            }
            pdfSum += (toPDF + tiPDF) * 0.5f;
        }
    }
    float estimatedPdf = pdfSum / float(max(1, nSamples));
    // pbrt-v4 LayeredBxDF::PDF returns Lerp(0.9, 1/(4*pi), estimatedPdf).
    return (0.1f * (1.0f / (4.0f * M_PI_F))) + (0.9f * estimatedPdf);
}

inline float3 layered_bxdf_sample_f_conductor(float3 wo, thread float3* wi_out, thread float* pdf_out, float thickness, float3 albedo, float g, int maxDepth, int nSamples, float eta, float3 cEta, float3 cK, float condAlphax, float condAlphay, float alphax, float alphay, thread RNG *rng) {
    bool enteredTop = (wo.z > 0.0f);
    BSDFSampleLayered bs;
    if (enteredTop) bs = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
    else bs = bottom_conductor_sample_f(wo, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);

    if (!bs.valid || bs.pdf == 0.0f) return float3(0.0f);
    if (bs.isReflection) {
        *wi_out = bs.wi;
        *pdf_out = bs.pdf;
        return bs.f;
    }

    float3 f = bs.f * abs(bs.wi.z);
    float pdf = bs.pdf;
    float z = enteredTop ? thickness : 0.0f;
    float3 w = bs.wi;

    bool hasAlbedo = (albedo.x > 0.0f || albedo.y > 0.0f || albedo.z > 0.0f);

    for (int depth = 0; depth < maxDepth; ++depth) {
        float maxBeta = max(f.x, max(f.y, f.z)) / max(1e-8f, pdf);
        if (depth > 3 && maxBeta < 0.25f) {
            float q = max(0.0f, 1.0f - maxBeta);
            if (rand_float(rng) < q) return float3(0.0f);
            pdf *= (1.0f - q);
        }
        if (w.z == 0.0f) return float3(0.0f);

        if (hasAlbedo) {
            float sigma_t = 1.0f;
            float dz = -log(max(1e-8f, 1.0f - rand_float(rng))) * abs(w.z) / sigma_t;
            float zp = (w.z > 0.0f) ? (z + dz) : (z - dz);
            if (zp == z) return float3(0.0f);

            if (0.0f < zp && zp < thickness) {
                float p_phase;
                float3 wi_phase = hg_sample_p_layered(-w, g, float2(rand_float(rng), rand_float(rng)), &p_phase);
                if (p_phase == 0.0f || wi_phase.z == 0.0f) return float3(0.0f);

                f *= albedo * p_phase;
                pdf *= p_phase;
                w = wi_phase;
                z = zp;
                continue;
            }
            z = clamp(zp, 0.0f, thickness);
        } else {
            z = (z == thickness) ? 0.0f : thickness;
            f *= tr_layer(thickness, w);
        }

        BSDFSampleLayered intf;
        if (z == 0.0f) intf = bottom_conductor_sample_f(-w, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
        else intf = top_sample_f(-w, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);

        if (!intf.valid || intf.pdf == 0.0f || intf.wi.z == 0.0f) return float3(0.0f);
        f *= intf.f;
        pdf *= intf.pdf;
        w = intf.wi;

        if (intf.isTransmission) {
            *wi_out = w;
            *pdf_out = pdf;
            // PBRT v4: return accumulated throughput directly, caller applies exit cosine.
            return f;
        }

        f *= abs(intf.wi.z);
    }
    return float3(0.0f);
}

inline float3 layered_bxdf_f_conductor(float3 wo, float3 wi, float thickness, float3 albedo, float g, int maxDepth, int nSamples, float eta, float3 cEta, float3 cK, float condAlphax, float condAlphay, float alphax, float alphay, thread RNG *rng) {
    float3 f = float3(0.0f);
    bool enteredTop = (wo.z > 0.0f);
    bool sameHemi = (wo.z * wi.z > 0.0f);
    float exitZ = (sameHemi ^ enteredTop) ? 0.0f : thickness;

    if (sameHemi) {
        if (enteredTop) f = float(nSamples) * top_f(wo, wi, eta, alphax, alphay);
        else f = float(nSamples) * bottom_conductor_f(wo, wi, cEta, cK, condAlphax, condAlphay);
    }

    bool hasAlbedo = (albedo.x > 0.0f || albedo.y > 0.0f || albedo.z > 0.0f);

    for (int s = 0; s < nSamples; ++s) {
        BSDFSampleLayered wos;
        if (enteredTop) wos = top_sample_f(wo, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
        else wos = bottom_conductor_sample_f(wo, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
        if (!wos.valid || !wos.isTransmission) continue;

        BSDFSampleLayered wis;
        if (!sameHemi ^ enteredTop) wis = top_sample_f(wi, rand_float(rng), float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
        else wis = bottom_conductor_sample_f(wi, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
        if (!wis.valid || !wis.isTransmission) continue;

        float3 beta = wos.f * abs(wos.wi.z) / max(1e-8f, wos.pdf);
        float z = enteredTop ? thickness : 0.0f;
        float3 w = wos.wi;

        for (int depth = 0; depth < maxDepth; ++depth) {
            float maxBeta = max(beta.x, max(beta.y, beta.z));
            if (depth > 3 && maxBeta < 0.25f) {
                float q = max(0.0f, 1.0f - maxBeta);
                if (rand_float(rng) < q) break;
                beta /= max(1e-8f, 1.0f - q);
            }

            if (!hasAlbedo) {
                z = (z == thickness) ? 0.0f : thickness;
                beta *= tr_layer(thickness, w);
            } else {
                float sigma_t = 1.0f;
                float dz = -log(max(1e-8f, 1.0f - rand_float(rng))) * abs(w.z) / sigma_t;
                float zp = (w.z > 0.0f) ? (z + dz) : (z - dz);
                if (zp == z) continue;

                if (0.0f < zp && zp < thickness) {
                    float wt = power_heuristic_layered(wis.pdf, hg_p_layered(-w, -wis.wi, g));
                    f += beta * albedo * hg_p_layered(-w, -wis.wi, g) * wt * tr_layer(zp - exitZ, wis.wi) * wis.f / max(1e-8f, wis.pdf);

                    float p_phase;
                    float3 wi_phase = hg_sample_p_layered(-w, g, float2(rand_float(rng), rand_float(rng)), &p_phase);
                    if (p_phase == 0.0f || wi_phase.z == 0.0f) continue;
                    beta *= albedo * p_phase / p_phase;
                    w = wi_phase;
                    z = zp;
                    continue;
                }
                z = clamp(zp, 0.0f, thickness);
            }

            if (z == exitZ) {
                // Reflection-only sampling at exit interface (pbrt-v4 BxDFReflTransFlags::Reflection)
                BSDFSampleLayered bs;
                if (z == 0.0f) bs = bottom_conductor_sample_f(-w, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
                else bs = top_sample_f_reflect(-w, float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                if (!bs.valid || bs.pdf == 0.0f) break;
                beta *= bs.f * abs(bs.wi.z) / max(1e-8f, bs.pdf);
                w = bs.wi;
            } else {
                float3 fNonExit = (z == 0.0f) ? bottom_conductor_f(-w, -wis.wi, cEta, cK, condAlphax, condAlphay) : top_f(-w, -wis.wi, eta, alphax, alphay);
                float pdfNonExit = (z == 0.0f) ? bottom_conductor_pdf(-w, -wis.wi, condAlphax, condAlphay) : top_pdf(-w, -wis.wi, eta, alphax, alphay);
                float wt = power_heuristic_layered(wis.pdf, pdfNonExit);
                f += beta * fNonExit * abs(wis.wi.z) * wt * tr_layer(thickness, wis.wi) * wis.f / max(1e-8f, wis.pdf);

                // Reflection-only sampling at non-exit interface (pbrt-v4 BxDFReflTransFlags::Reflection)
                BSDFSampleLayered bs;
                if (z == 0.0f) bs = bottom_conductor_sample_f(-w, float2(rand_float(rng), rand_float(rng)), cEta, cK, condAlphax, condAlphay);
                else bs = top_sample_f_reflect(-w, float2(rand_float(rng), rand_float(rng)), eta, alphax, alphay);
                if (!bs.valid || bs.pdf == 0.0f) break;
                beta *= bs.f * abs(bs.wi.z) / max(1e-8f, bs.pdf);
                w = bs.wi;

                float3 fExit = (exitZ == 0.0f) ? bottom_conductor_f(-w, wi, cEta, cK, condAlphax, condAlphay) : top_f(-w, wi, eta, alphax, alphay);
                float exitPDF = (exitZ == 0.0f) ? bottom_conductor_pdf(-w, wi, condAlphax, condAlphay) : top_pdf(-w, wi, eta, alphax, alphay);
                wt = power_heuristic_layered(bs.pdf, exitPDF);
                f += beta * tr_layer(thickness, bs.wi) * fExit * wt;
            }
        }
    }
    return f / float(max(1, nSamples));
}


kernel void shade_surface_plastic_coated(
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
    constant uint &emissiveNEESamples [[buffer(19)]],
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
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, materials, textures, resolvedMat);

    float3 geom_n;
    float2 hit_uv;
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        hit_uv = hit.uv;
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
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        else n_obj = float3(0, 1, 0);

        float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
        n = normalize(normalMatrix * n_obj);
        if (length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        if (dot(n, geom_n) < 0.0f) { n = -n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = material_shading_normal(mat_tmp, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = geom_n;

    // Shading
    GPU_Material mat = materials[matIdx];
    uint emissiveSampleCount = max(emissiveNEESamples, 1u);
    
    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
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
        float3 ss = (abs(nShade.x) > 0.1f) ? normalize(cross(nShade, float3(0, 1, 0))) : normalize(cross(nShade, float3(1, 0, 0)));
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
        float4 coatAlb_spectral = (mat.type == 7 || mat.type == 10)
            ? sample_rgb_spectrum_runtime(clamp(mat.sigmaA, float3(0.0f), float3(0.999f)), ray.lambda.lambda, rgb2specData) : float4(0.0f);
        float3 specularColor = (mat.type == 7 || mat.type == 8 || mat.type == 10) ? float3(1.0f) : mat.k;
        float4 specularColor_spectral = sample_rgb_unbounded_spectrum_runtime(specularColor, ray.lambda.lambda, rgb2specData);
        // CoatedConductor (type 8) specific: conductor base params
        // albedo field stores conductor eta, k field stores conductor k,
        // emission.xy stores conductor base roughness
        float3 conductorEta = mat.albedo;  // Reused for type 8
        float3 conductorK = mat.k;         // Reused for type 8
        float condAlphax = max(0.001f, mat.emission.x);
        float condAlphay = max(0.001f, mat.emission.y);
        if (mat.type == 8 && regularize_path_bsdfs(ray.renderOptions) && ray.anyNonSpecularBounces) {
            regularize_distribution(condAlphax, condAlphay);
        }
        
        // Direct Lighting
        float3 radiance = float3(0, 0, 0);
        RNG rng_dl;
        init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 12345ULL);
        float lightChoicePMF = 1.0f;
        uint sampledLightIndex = 0u;
        float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo);
        if (lightCount > 0u) {
            float uLight = rand_float(&rng_dl);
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
                if (is_null_texture(envMap)) {
                    continue;
                }
                sample_infinite_light(&rng_dl, n, light, envMap, envMapMarginalCDF, envMapConditionalCDF, hit.p, L, Li, dist, p_light_infinite);
            } else if (light.type == 0) {
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 6) { // Diffuse area (approximate center+normal model)
                if (emissiveTriangleCount > 0) {
                    float uPick = rand_float(&rng_dl);
                    uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light(&rng_dl, hit.p, emissiveTriangles,
                                                           emissiveTriangleCDF, emissiveTriangleCount,
                                                           rangeStart, rangeEnd, uPick,
                                                           L, Li, dist, p_light_area, lightPoint, lightNormal);
                    } else {
                        sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                } else {
                    sample_area_light(&rng_dl, hit.p, light, L, Li, dist, p_light_area, lightPoint, lightNormal);
                }
                hasLightEndpoint = true;
            } else if (light.type == 1) { // Distant
                L = normalize(light.direction);
                Li = light.color;
                dist = 1e30f;
            } else if (light.type == 3) { // Spot
                float3 toLight = light.position - hit.p;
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
                    float d = (cosThetaLight - cosTotalWidth) / (cosFalloffStart - cosTotalWidth);
                    falloff = (d * d) * (d * d);
                }
                Li = (light.color * falloff) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 4) { // Goniometric
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                float theta = acos(clamp(localDir.z, -1.0f, 1.0f));
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0) phi += 2.0f * M_PI_F;
                float2 uv = float2(phi * (1.0f / (2.0f * M_PI_F)), theta * (1.0f / M_PI_F));
                float4 texColor = float4(1.0f);
                if (light.texIndex >= 0 && light.texIndex < 127) {
                    constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                    texColor = textures[light.texIndex].sample(bilinearSampler, uv);
                }
                Li = (light.color * texColor.xyz) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 5) { // Projection
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float tanHalfFov = light.coneAngles.x;
                    if (abs(x) > tanHalfFov || abs(y) > tanHalfFov) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * tanHalfFov) + 0.5f, y / (2.0f * tanHalfFov) + 0.5f);
                        float4 texColor = float4(1.0f);
                        if (light.texIndex >= 0 && light.texIndex < 127) {
                            constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                            texColor = textures[light.texIndex].sample(bilinearSampler, uv);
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
                dist = 1e30f;
            }
            float3 wi = L;
            float3 wi_l = float3(dot(wi, ss), dot(wi, ts), dot(wi, nShade));
            if (isSubsurfaceApprox || wo_l.z * wi_l.z > 0.0f) {
                float coatProbDL = fresnel_dielectric(abs(wo_l.z), 1.0f, etaMaterial);
                float branchProb = clamp(coatProbDL, 0.0f, 1.0f);
                bool useMIS = (lights[i].type == 2 || lights[i].type == 6);
                
                // Diffuse and Specular Lobes
                float3 f_diffuse = float3(0.0f);
                float p_diffuse = 0.0f;
                float p_spec = 0.0f;
                
                float4 f_diffuse_spectral = float4(0.0f);
                float4 f_specular_spectral = float4(0.0f);
                if (mat.type == 8) {
                    f_diffuse = layered_bxdf_f_conductor(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK, condAlphax, condAlphay, alphax, alphay, &rng_dl);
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
                float4 r_u_shadow = max(ray.prevRU, float4(0.0f)) * bsdfPDFForMIS;
                float4 r_l_shadow = max(ray.prevRU, float4(0.0f)) * lightPDFForMIS;
                float3 unoccluded;
                if (mat.type == 8) {
                    float4 f_diffuse_spectral_conductor = sample_rgb_unbounded_spectrum_runtime(f_diffuse, ray.lambda.lambda, rgb2specData);
                    float4 fCosSpectral = f_diffuse_spectral_conductor * cosTheta;
                    unoccluded = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, lambdaPDFLocal, Li, fCosSpectral, rgb2specData);
                } else {
                    float4 fCosSpectral = f_diffuse_spectral * cosTheta;
                    if (mat.type != 7 && mat.type != 10) {
                        fCosSpectral += f_specular_spectral * cosTheta;
                    }
                    unoccluded = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, lambdaPDFLocal, Li, fCosSpectral, rgb2specData);
                }

                float3 shadowOrigin;
                float3 shadowDirection;
                float shadowMaxDistance;
                setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                     shadowOrigin, shadowDirection, shadowMaxDistance);

                bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                if (useQueuedShadow) {
                    uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                            if (out < shadowQueueCapacity) {
                                GPU_ShadowRay s;
                                s.origin = shadowOrigin;
                                s.direction = shadowDirection;
                        s.maxDistance = shadowMaxDistance;
                                s.pixelIndex = index;
                                s.contribution = unoccluded;
                                s.mediumIndex = ray.mediumIndex;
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
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                            float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                            radiance += unoccluded / denomMIS;
                        }
                    }
                } else {
                    raytracing::ray shadowRay;
                    shadowRay.origin = shadowOrigin;
                    shadowRay.direction = shadowDirection;
                    shadowRay.min_distance = 0.0f;
                    shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                        float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                        radiance += unoccluded / denomMIS;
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
                sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L_emit, Li_emit, dist_emit, p_light_emit);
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

                        if (mat.type == 8) {
                            float bsdfPdf = layered_bxdf_pdf_conductor(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK, condAlphax, condAlphay, alphax, alphay, &rng_dl);
                            float w_layered = p_light / max(1e-8f, p_light + bsdfPdf);
                            f_diffuse = layered_bxdf_f_conductor(wo_l, wi_l, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK, condAlphax, condAlphay, alphax, alphay, &rng_dl) * w_layered;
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
                        float3 unoccludedEmit;
                        if (mat.type == 8) {
                            float4 f_diffuse_spectral_emit_conductor = sample_rgb_unbounded_spectrum_runtime(f_diffuse, ray.lambda.lambda, rgb2specData);
                            float4 fCosSpectralEmit = f_diffuse_spectral_emit_conductor * cosTheta;
                            unoccludedEmit = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, lambdaPDFLocal, Li_emit, fCosSpectralEmit, rgb2specData) * invEmissiveSamples;
                        } else {
                            float4 fCosSpectralEmit = f_diffuse_spectral_emit * cosTheta;
                            if (mat.type != 7 && mat.type != 10) {
                                fCosSpectralEmit += f_specular_spectral_emit * cosTheta;
                            }
                            unoccludedEmit = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, lambdaPDFLocal, Li_emit, fCosSpectralEmit, rgb2specData) * invEmissiveSamples;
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
                                s.contribution = unoccludedEmit;
                                s.mediumIndex = ray.mediumIndex;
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
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                                    radiance += unoccludedEmit;
                                }
                            }
                        } else {
                            raytracing::ray shadowRay;
                            float sideE = (dot(L_emit, n) >= 0.0f) ? 1.0f : -1.0f;
                            shadowRay.origin = hit.p + n * (0.005f * sideE);
                            shadowRay.direction = L_emit;
                            shadowRay.min_distance = 0.0f;
                            shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                                radiance += unoccludedEmit;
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
        float rnd0 = rand_float(&rng);
        float rnd1 = rand_float(&rng);
        float rnd2 = rand_float(&rng);
        
        float coatProb = fresnel_dielectric(abs(wo_l.z), 1.0f, etaMaterial);
        float branchProb = clamp(coatProb, 0.0f, 1.0f);
        
        float3 wi;
        float3 wi_l;
        float3 f_bounce = float3(0.0f);
        float4 f_bounce_spectral = float4(0.0f);
        float pdf = 0.0f;
        if (mat.type == 8) {
            f_bounce = layered_bxdf_sample_f_conductor(wo_l, &wi_l, &pdf, coatThickness, coatAlbedo, coatG, coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK, condAlphax, condAlphay, alphax, alphay, &rng);
            if (pdf > 0.0f && wi_l.z != 0.0f) {
                wi = normalize(wi_l.x * ss + wi_l.y * ts + wi_l.z * nShade);
            } else {
                rays[index].active = false; return;
            }
        } else if (mat.type == 7 || mat.type == 10) {
            f_bounce_spectral = layered_bxdf_sample_f_spectral(wo_l, &wi_l, &pdf, coatThickness, coatAlb_spectral, coatG, coatMaxDepth, coatNSamples, etaMaterial, diffuseR_spectral, alphax, alphay, &rng);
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
        
        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
        rays[index].direction = wi;
        rays[index].tMax = 1e30f;
        rays[index].lastSpecularBounce = 0;
        rays[index].anyNonSpecularBounces = true; // Plastic/CoatedDiffuse is always non-specular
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
            float4 f_bounce_spectral_conductor = sample_rgb_unbounded_spectrum_runtime(f_bounce, ray.lambda.lambda, rgb2specData);
            rays[index].throughput.values *= f_bounce_spectral_conductor * bounceScale;
        } else {
            rays[index].throughput.values *= f_bounce_spectral * bounceScale;
        }
        if (isnan(rays[index].throughput.values.x) || isnan(rays[index].throughput.values.y) || isnan(rays[index].throughput.values.z) ||
            isinf(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.y) || isinf(rays[index].throughput.values.z)) {
            rays[index].active = false;
            return;
        }
        if (!apply_russian_roulette(&rng, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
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
    constant uint &emissiveNEESamples [[buffer(19)]],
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
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, materials, textures, resolvedMat);

    float3 geom_n;
    float2 hit_uv;
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        hit_uv = hit.uv;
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
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        else n_obj = float3(0, 1, 0);

        float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
        n = normalize(normalMatrix * n_obj);
        if (length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        if (dot(n, geom_n) < 0.0f) { n = -n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = material_shading_normal(mat_tmp, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = geom_n;

    // Shading
    GPU_Material mat = materials[matIdx];

    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }

 // Hair
        float3 ss = (abs(n.x) > 0.1f) ? normalize(cross(n, float3(0, 1, 0))) : normalize(cross(n, float3(1, 0, 0)));
        float3 ts = cross(n, ss);
        float3 vX = ss;
        float3 vY = ts;
        float3 vZ = n;
        
        float3 wo = -ray.direction;
        float3 wo_l = float3(dot(wo, vX), dot(wo, vY), dot(wo, vZ));
        
        float h = clamp(-1.0f + 2.0f * hit_uv.y, -1.0f, 1.0f);
        float gamma_o = asin(h);
        float sinTheta_o = clamp(wo_l.x, -1.0f, 1.0f);
        float cosTheta_o = sqrt(max(0.0f, 1.0f - sqr(sinTheta_o)));
        float phi_o = atan2(wo_l.z, wo_l.y);
        
        RNG rng;
        init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
        float rnd1 = rand_float(&rng);
        float rnd2 = rand_float(&rng);
        
        float3 sigma_a = mat.sigmaA;
        float eta = mat.hairEta > 0.1f ? mat.hairEta : 1.55f;
        float beta_m = max(0.01f, mat.betaM);
        float beta_n = max(0.01f, mat.betaN);
        float alpha = mat.alpha * (M_PI_F / 180.0f); // Convert alpha to radians

        // PBRT parity step: hair participates in direct-light sampling (non-specular glossy).
        float3 radiance = float3(0.0f);
        RNG rng_dl;
        init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 55711ULL);
        float lightChoicePMF = 1.0f;
        uint sampledLightIndex = 0u;
        float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo);
        if (lightCount > 0u) {
            float uLight = rand_float(&rng_dl);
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
                if (is_null_texture(envMap)) continue;
                sample_infinite_light(&rng_dl, n, light, envMap, envMapMarginalCDF, envMapConditionalCDF, hit.p, L, Li, dist, p_light_infinite);
            } else if (light.type == 0) {
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
            } else if (light.type == 6) {
                if (emissiveTriangleCount > 0) {
                    float uPick = rand_float(&rng_dl);
                    uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light(&rng_dl, hit.p, emissiveTriangles,
                                                           emissiveTriangleCDF, emissiveTriangleCount,
                                                           rangeStart, rangeEnd, uPick,
                                                           L, Li, dist, p_light_area, lightPoint, lightNormal);
                    } else {
                        sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                } else {
                    sample_area_light(&rng_dl, hit.p, light, L, Li, dist, p_light_area, lightPoint, lightNormal);
                }
                hasLightEndpoint = true;
            } else if (light.type == 1) {
                L = normalize(light.direction);
                Li = light.color;
                dist = 1e30f;
            } else if (light.type == 3) {
                float3 toLight = light.position - hit.p;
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
                    float d = (cosThetaLight - cosTotalWidth) / (cosFalloffStart - cosTotalWidth);
                    falloff = (d * d) * (d * d);
                }
                Li = (light.color * falloff) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 4) {
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                float theta = acos(clamp(localDir.z, -1.0f, 1.0f));
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0.0f) phi += 2.0f * M_PI_F;
                float2 uv = float2(phi * (1.0f / (2.0f * M_PI_F)), theta * (1.0f / M_PI_F));
                float4 texColor = float4(1.0f);
                if (light.texIndex >= 0 && light.texIndex < 127) {
                    constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                    texColor = textures[light.texIndex].sample(bilinearSampler, uv);
                }
                Li = (light.color * texColor.xyz) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 5) {
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                float3 localDir = normalize((light.worldToLight * float4(-L, 0.0f)).xyz);
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float tanHalfFov = light.coneAngles.x;
                    if (abs(x) > tanHalfFov || abs(y) > tanHalfFov) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * tanHalfFov) + 0.5f,
                                           y / (2.0f * tanHalfFov) + 0.5f);
                        float4 texColor = float4(1.0f);
                        if (light.texIndex >= 0 && light.texIndex < 127) {
                            constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                            texColor = textures[light.texIndex].sample(bilinearSampler, uv);
                        }
                        Li = (light.color * texColor.xyz) / (dist * dist);
                    }
                }
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else {
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / max(dist, 1e-6f);
                Li = light.color / max(dist * dist, 1e-6f);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            }

            float3 wi_l_dl = float3(dot(L, vX), dot(L, vY), dot(L, vZ));
            float3 f_hair = hair_f_eval(wo_l, wi_l_dl, h, eta, sigma_a, beta_m, beta_n, alpha);
            if (!(f_hair.x > 0.0f || f_hair.y > 0.0f || f_hair.z > 0.0f)) continue;

            bool useMIS = (lights[i].type == 2 || lights[i].type == 6);
            float lightPDF = lightChoicePMF;
            if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
            else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
            float hairPDF = hair_bsdf_pdf(wo_l, wi_l_dl, h, eta, sigma_a, beta_m, beta_n, alpha);
            float bsdfPDF = useMIS ? hairPDF : 0.0f;
            float lightPDFForMIS = max(lightPDF, 1e-8f);
            float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
            float4 r_u_shadow = max(ray.prevRU, float4(0.0f)) * bsdfPDFForMIS;
            float4 r_l_shadow = max(ray.prevRU, float4(0.0f)) * lightPDFForMIS;
            float4 f_hair_spectral = sample_rgb_unbounded_spectrum_runtime(f_hair, ray.lambda.lambda, rgb2specData);
            float4 fCosSpectral = f_hair_spectral * abs(wi_l_dl.z);
            float3 unoccluded = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, ray.lambda.pdf, Li, fCosSpectral, rgb2specData);
            float3 shadowOrigin;
            float3 shadowDirection;
            float shadowMaxDistance;
            setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                                 shadowOrigin, shadowDirection, shadowMaxDistance);

            bool useQueuedShadow = (enableQueuedShadowRays != 0u);
            if (useQueuedShadow) {
                uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                if (out < shadowQueueCapacity) {
                    GPU_ShadowRay s;
                    s.origin = shadowOrigin;
                    s.direction = shadowDirection;
                    s.maxDistance = shadowMaxDistance;
                    s.pixelIndex = index;
                    s.contribution = unoccluded;
                    s.mediumIndex = ray.mediumIndex;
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
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                        float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                        radiance += unoccluded / denomMIS;
                    }
                }
            } else {
                raytracing::ray shadowRay;
                shadowRay.origin = shadowOrigin;
                shadowRay.direction = shadowDirection;
                shadowRay.min_distance = 0.0f;
                shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                    float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                    radiance += unoccluded / denomMIS;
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
        for (int i = 0; i < 4; ++i) {
            cdf += max(0.0f, apPdf.pdf[i]);
            if (rnd1 < cdf) { p = i; break; }
        }

        float v_hair[4], s_hair;
        float sin2kAlpha[3], cos2kAlpha[3];
        hair_scattering_params(beta_m, beta_n, alpha, v_hair, s_hair, sin2kAlpha, cos2kAlpha);

        float sinThetap_o, cosThetap_o;
        hair_scaled_theta_o(p, sinTheta_o, cosTheta_o, sin2kAlpha, cos2kAlpha, sinThetap_o, cosThetap_o);

        float uTheta = rand_float(&rng);
        float uPhi = rand_float(&rng);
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
        
        float dphi = (p < 3) ? (Phi(p, gamma_o, gamma_t) + SampleTrimmedLogistic(rnd2, s_hair, -M_PI_F, M_PI_F))
                             : (2.0f * M_PI_F * rnd2);
        float phi_i = phi_o + dphi;
        wi_l = float3(sinTheta_i, cosTheta_i * cos(phi_i), cosTheta_i * sin(phi_i));
        wi = normalize(wi_l.x * vX + wi_l.y * vY + wi_l.z * vZ);

        float3 f_bounce = hair_f_eval(wo_l, wi_l, h, eta, sigma_a, beta_m, beta_n, alpha);
        float pdf = hair_bsdf_pdf(wo_l, wi_l, h, eta, sigma_a, beta_m, beta_n, alpha);
        if (pdf <= 1e-8f || !(f_bounce.x > 0.0f || f_bounce.y > 0.0f || f_bounce.z > 0.0f)) { rays[index].active = false; return; }
        
        rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi);
        rays[index].direction = wi;
        rays[index].tMax = 1e30f;
        rays[index].lastSpecularBounce = 0;
        rays[index].anyNonSpecularBounces = true; // Hair is always non-specular
        rays[index].prevRU = ray.prevRU;
        rays[index].prevRL = ray.prevRU / max(pdf, 1e-8f);
        rays[index].etaScale = ray.etaScale;

        float bounceScale = abs(wi_l.z) / max(1e-5f, pdf);
        float4 f_bounce_spectral = sample_rgb_unbounded_spectrum_runtime(f_bounce, ray.lambda.lambda, rgb2specData);
        rays[index].throughput.values *= f_bounce_spectral * bounceScale;
        if (isnan(rays[index].throughput.values.x) || isnan(rays[index].throughput.values.y) || isnan(rays[index].throughput.values.z) ||
            isinf(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.y) || isinf(rays[index].throughput.values.z)) {
            rays[index].active = false;
            return;
        }
        if (!apply_russian_roulette(&rng, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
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
    constant uint &emissiveNEESamples [[buffer(19)]],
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
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, materials, textures, resolvedMat);

    float3 geom_n;
    float2 hit_uv;
    float3 n;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n;
        n = hit.n;
        hit_uv = hit.uv;
        // Face-forward for analytic shapes
        if (dot(geom_n, ray.direction) > 0.0f) { geom_n = -geom_n; n = -n; }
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
        float b_u = hit.barycentrics.x;
        float b_v = hit.barycentrics.y;
        float b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n_obj = length(n_obj);
        if (len_n_obj > 0.0f) n_obj /= len_n_obj;
        else n_obj = float3(0, 1, 0);

        float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
        n = normalize(normalMatrix * n_obj);
        if (length(n) < 0.1f || isnan(n.x)) { n = geom_n; }
        if (dot(n, geom_n) < 0.0f) { n = -n; }
        // Face-forward: ensure geometric normal faces the incoming ray
        if (dot(geom_n, ray.direction) > 0.0f) { geom_n = -geom_n; n = -n; }

        // Apply tangent-space normal mapping, then height-map bump perturbation.
        GPU_Material mat_tmp = materials[matIdx];
        n = material_shading_normal(mat_tmp, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = geom_n;

    // Shading
    GPU_Material mat = materials[matIdx];
    uint emissiveSampleCount = max(emissiveNEESamples, 1u);

    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 127) {
        float2 scaled_uv = material_texture_uv(mat, hit_uv, hit.p);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }
    if (mat.type == 0 || mat.type == 7 || mat.type == 10 || mat.type == 11) {
        albedo = clamp(albedo, float3(0.0f), float3(1.0f));
    }
    float4 albedo_spectral = sample_rgb_spectrum_runtime(albedo, ray.lambda.lambda, rgb2specData);
    // DiffuseTransmission: sample transmittance texture into mat.k if present
    if (mat.type == 11) {
        int transTexIdx = as_type<int>(mat.roughness.x);
        if (transTexIdx >= 0 && transTexIdx < 127) {
            float2 trans_uv = texture_uv_transform(hit_uv, mat.transmittanceTexTransform);
            float4 transTexColor = sample_texture_wrap(textures[transTexIdx], trans_uv, mat.transmittanceWrapMode);
            mat.k = clamp(transTexColor.rgb * mat.roughness.y, float3(0.0f), float3(1.0f));
        } else {
            mat.k = clamp(mat.k, float3(0.0f), float3(1.0f));
        }
    }
    float4 transmission_spectral = (mat.type == 11)
        ? sample_rgb_spectrum_runtime(mat.k, ray.lambda.lambda, rgb2specData)
        : float4(0.0f);

 // Matte (Diffuse)
        float3 radiance = float3(0, 0, 0);

        // DEBUG: count threads reaching matte shade body
        atomic_fetch_add_explicit(&mediumDebugCounters[6], 1u, memory_order_relaxed);

        // (struct dump debug removed — counters [8]-[15] now used by spot light debug)

        RNG rng_dl;
        init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 34567ULL);
        float lightChoicePMF = 1.0f;
        uint sampledLightIndex = 0u;
        float3 wo = -ray.direction;
        float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo);
        if (lightCount > 0u) {
            float uLight = rand_float(&rng_dl);
            sample_light_index_for_render_options(lightPMF, lightCount, lights, lightCtxP, n,
                                                  emissiveTriangleCount, uLight, ray.renderOptions,
                                                  sampledLightIndex, lightChoicePMF);
            // DEBUG: count threads entering light loop with PMF > 0
            if (lightChoicePMF > 0.0f) {
                atomic_fetch_add_explicit(&mediumDebugCounters[7], 1u, memory_order_relaxed);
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
                if (is_null_texture(envMap)) {
                    continue;
                }
                sample_infinite_light(&rng_dl, n, light, envMap, envMapMarginalCDF, envMapConditionalCDF, hit.p, L, Li, dist, p_light_infinite);
            } else if (light.type == 0) { // Point
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                Li = light.color / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 6) { // Diffuse area (approximate center+normal model)
                if (emissiveTriangleCount > 0) {
                    float uPick = rand_float(&rng_dl);
                    uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                    uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                    if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                        sample_emissive_triangle_for_light(&rng_dl, hit.p, emissiveTriangles,
                                                           emissiveTriangleCDF, emissiveTriangleCount,
                                                           rangeStart, rangeEnd, uPick,
                                                           L, Li, dist, p_light_area, lightPoint, lightNormal);
                    } else {
                        sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                    }
                } else {
                    sample_area_light(&rng_dl, hit.p, light, L, Li, dist, p_light_area, lightPoint, lightNormal);
                }
                hasLightEndpoint = true;
            } else if (light.type == 1) { // Distant
                L = normalize(light.direction);
                Li = light.color;
                dist = 1e30f;
            } else if (light.type == 3) { // Spot
                float3 toLight = light.position - hit.p;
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
                    float d = (cosThetaLight - cosTotalWidth) / (cosFalloffStart - cosTotalWidth);
                    falloff = (d * d) * (d * d);
                }

                Li = (light.color * falloff) / (dist * dist);
                // DEBUG: count threads
                atomic_fetch_add_explicit(&mediumDebugCounters[9], 1u, memory_order_relaxed);
                if (falloff > 0.0f) {
                    atomic_fetch_add_explicit(&mediumDebugCounters[8], 1u, memory_order_relaxed);
                }
                if (falloff >= 1.0f) {
                    atomic_fetch_add_explicit(&mediumDebugCounters[10], 1u, memory_order_relaxed);
                }
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 4) { // Goniometric
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                
                float theta = acos(clamp(localDir.z, -1.0f, 1.0f));
                float phi = atan2(localDir.y, localDir.x);
                if (phi < 0) phi += 2.0f * M_PI_F;
                
                float2 uv = float2(phi * (1.0f / (2.0f * M_PI_F)), theta * (1.0f / M_PI_F));
                float4 texColor = float4(1.0f);
                if (light.texIndex >= 0 && light.texIndex < 127) {
                    constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                    texColor = textures[light.texIndex].sample(bilinearSampler, uv);
                }
                
                Li = (light.color * texColor.xyz) / (dist * dist);
                lightPoint = light.position;
                lightNormal = -L;
                hasLightEndpoint = true;
            } else if (light.type == 5) { // Projection
                float3 toLight = light.position - hit.p;
                dist = length(toLight);
                L = toLight / dist;
                
                float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
                
                // Frustum Cull
                if (localDir.z < 0.0f) {
                    Li = float3(0.0f);
                } else {
                    float x = localDir.x / localDir.z;
                    float y = localDir.y / localDir.z;
                    float tanHalfFov = light.coneAngles.x;
                    
                    if (abs(x) > tanHalfFov || abs(y) > tanHalfFov) {
                        Li = float3(0.0f);
                    } else {
                        float2 uv = float2(x / (2.0f * tanHalfFov) + 0.5f, y / (2.0f * tanHalfFov) + 0.5f);
                        float4 texColor = float4(1.0f);
                        if (light.texIndex >= 0 && light.texIndex < 127) {
                            constexpr sampler bilinearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                            texColor = textures[light.texIndex].sample(bilinearSampler, uv);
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
                dist = 1e30f;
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
            bool useMIS = (lights[i].type == 2 || lights[i].type == 6);
            float lightPDF = lightChoicePMF;
            if (lights[i].type == 2) lightPDF = p_light_infinite * lightChoicePMF;
            else if (lights[i].type == 6) lightPDF = p_light_area * lightChoicePMF;
            float p_bsdf = cosTheta * (1.0f / M_PI_F);
            float bsdfPDF = useMIS ? p_bsdf : 0.0f;
            float lightPDFForMIS = max(lightPDF, 1e-8f);
            float bsdfPDFForMIS = max(bsdfPDF, 0.0f);
            if (mat.type == 11 && useMIS) {
                float pr = max(albedo.x, max(albedo.y, albedo.z));
                float pt = max(mat.k.x, max(mat.k.y, mat.k.z));
                float total = pr + pt;
                if (total > 1e-7f) {
                    float lobeProbability = (nDotL >= 0.0f) ? (pr / total) : (pt / total);
                    bsdfPDFForMIS = p_bsdf * lobeProbability;
                } else {
                    bsdfPDFForMIS = 0.0f;
                }
            }
            float4 r_u_shadow = max(ray.prevRU, float4(0.0f)) * bsdfPDFForMIS;
            float4 r_l_shadow = max(ray.prevRU, float4(0.0f)) * lightPDFForMIS;
            float4 fCosSpectral = bsdfColorSpectral * (cosTheta * (1.0f / M_PI_F));
            float3 unoccluded = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, ray.lambda.pdf, Li, fCosSpectral, rgb2specData);

            // DEBUG: capture after spectral estimate for spot light
            if (lights[i].type == 3) {
                if (Li.x > 0.0f) {
                    uint expected = 0u;
                    if (atomic_compare_exchange_weak_explicit(&mediumDebugCounters[11], &expected, 1u, memory_order_relaxed, memory_order_relaxed)) {
                        atomic_store_explicit(&mediumDebugCounters[12], as_type<uint>(Li.x), memory_order_relaxed);
                        atomic_store_explicit(&mediumDebugCounters[13], as_type<uint>(unoccluded.x), memory_order_relaxed);
                        atomic_store_explicit(&mediumDebugCounters[14], as_type<uint>(cosTheta), memory_order_relaxed);
                        atomic_store_explicit(&mediumDebugCounters[15], as_type<uint>(fCosSpectral.x), memory_order_relaxed);
                    }
                }
            }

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
                                 shadowOrigin, shadowDirection, shadowMaxDistance);

            bool useQueuedShadow = (enableQueuedShadowRays != 0u);
            if (useQueuedShadow) {
                uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                    if (out < shadowQueueCapacity) {
                        GPU_ShadowRay s;
                        s.origin = shadowOrigin;
                        s.direction = shadowDirection;
                    s.maxDistance = shadowMaxDistance;
                    s.pixelIndex = index;
                        s.contribution = unoccluded;
                        s.mediumIndex = ray.mediumIndex;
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
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                        float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                        radiance += unoccluded / denomMIS;
                    }
                }
            } else {
                // Shadow Ray
                raytracing::ray shadowRay;
                shadowRay.origin = shadowOrigin;
                shadowRay.direction = shadowDirection;
                shadowRay.min_distance = 0.0f;
                shadowRay.max_distance = shadowMaxDistance;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                    float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                    radiance += unoccluded / denomMIS;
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
                sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L_emit, Li_emit, dist_emit, p_light_emit);
                
                if (p_light_emit > 0.0f && (Li_emit.x > 0.0f || Li_emit.y > 0.0f || Li_emit.z > 0.0f)) {
                    float cosTheta = max(0.0f, dot(n, L_emit));
                    float p_bsdf = cosTheta * (1.0f / M_PI_F);
                    float w_light = p_light_emit / max(1e-8f, p_light_emit + p_bsdf);
                    float4 fCosSpectralEmit = albedo_spectral * (cosTheta * (1.0f / M_PI_F) * w_light);
                    float3 unoccludedEmit = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, ray.lambda.pdf, Li_emit, fCosSpectralEmit, rgb2specData) * invEmissiveSamples;

                    bool useQueuedShadow = (enableQueuedShadowRays != 0u);
                    if (useQueuedShadow) {
                        uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
                        if (out < shadowQueueCapacity) {
                            GPU_ShadowRay sray;
                            sray.origin = hit.p + n * 0.005f;
                            sray.direction = L_emit;
                            sray.maxDistance = dist_emit - 0.002f;
                            sray.pixelIndex = index;
                            sray.contribution = unoccludedEmit;
                            sray.mediumIndex = ray.mediumIndex;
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
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                                radiance += unoccludedEmit;
                            }
                        }
                    } else {
                        raytracing::ray shadowRay;
                        shadowRay.origin = hit.p + n * 0.005f;
                        shadowRay.direction = L_emit;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = dist_emit - 0.002f;
                        if (shadow_ray_unoccluded_alpha(shadowRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                            radiance += unoccludedEmit;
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
        float rnd1 = rand_float(&rng);
        float rnd2 = rand_float(&rng);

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
            float rE = max(albedo.x, max(albedo.y, albedo.z));
            float tE = max(mat.k.x, max(mat.k.y, mat.k.z));
            float total = rE + tE;
            if (total < 1e-7f) { rays[index].active = false; return; }
            float rndChoice = rand_float(&rng);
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

        float3 ss = (abs(n.x) > 0.1f) ? normalize(cross(n, float3(0, 1, 0))) : normalize(cross(n, float3(1, 0, 0)));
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
        rays[index].origin = spawn_surface_ray_origin(hit.p, bounce_geom_n, bounce_n, wi);
        rays[index].direction = wi;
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

        // Medium switching on transmission
        if (isTransmission) {
            GPU_InstanceData bounce_inst = instanceData[hit.materialIndex];
            bool entering = dot(ray.direction, geom_n) < 0.0f;
            rays[index].mediumIndex = resolve_transmitted_medium(entering, ray.mediumIndex, bounce_inst.insideMediumIndex, bounce_inst.outsideMediumIndex);
        }

        if (!apply_russian_roulette(&rng, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
            rays[index].active = false;
            return;
        }

}

// MARK: - MetalFX Denoiser AOV Kernels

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
static inline float measured_theta2u(float theta) { return sqrt(theta * (2.0f / M_PI_F)); }
static inline float measured_u2theta(float u) { return u * u * (M_PI_F / 2.0f); }
static inline float measured_phi2u(float phi) { return phi / (2.0f * M_PI_F) + 0.5f; }
static inline float measured_u2phi(float u) { return (2.0f * u - 1.0f) * M_PI_F; }
static inline float measured_safe_sqrt(float x) { return sqrt(max(0.0f, x)); }

// Binary search: find largest i such that data[offset + i] <= value, within [0, size-1)
static inline uint measured_find_interval(uint size, device const float* data, uint offset, float value) {
    if (size <= 2) return 0;
    uint low = 0, high = size;
    while (low + 1 < high) {
        uint mid = (low + high) / 2;
        if (data[offset + mid] <= value) low = mid;
        else high = mid;
    }
    return min(low, size - 2);
}

// Dim=2 parametric lookup: interpolate across phi_i and theta_i parameter slices.
// pw = {phiW0, phiW1, thetaW0, thetaW1}, strides from BRDF header.
static inline float measured_lookup2(device const float* data, uint i0, uint size,
                                     float phiW0, float phiW1, uint phiStride,
                                     float thetaW0, float thetaW1, uint thetaStride) {
    uint ps = phiStride * size;
    uint ts = thetaStride * size;
    float v0 = data[i0] * phiW0 + data[i0 + ps] * phiW1;
    float v1 = data[i0 + ts] * phiW0 + data[i0 + ts + ps] * phiW1;
    return v0 * thetaW0 + v1 * thetaW1;
}

static inline float measured_lookup3(device const float* data, uint i0, uint size,
                                     float phiW0, float phiW1, uint phiStride,
                                     float thetaW0, float thetaW1, uint thetaStride,
                                     float lambdaW0, float lambdaW1, uint lambdaStride) {
    uint ls = lambdaStride * size;
    float l0 = measured_lookup2(data, i0, size, phiW0, phiW1, phiStride, thetaW0, thetaW1, thetaStride);
    float l1 = measured_lookup2(data, i0 + ls, size, phiW0, phiW1, phiStride, thetaW0, thetaW1, thetaStride);
    return l0 * lambdaW0 + l1 * lambdaW1;
}

// Compute parameter weights and slice_offset for a given phi_o, theta_o.
struct MeasuredParamWeights {
    float phiW0, phiW1, thetaW0, thetaW1;
    uint sliceOffset; // = phi_idx * phiStride + theta_idx * thetaStride
};

static inline MeasuredParamWeights measured_compute_param_weights(
    float phi_o, float theta_o,
    device const float* brdfData, GPU_MeasuredBRDF brdf)
{
    MeasuredParamWeights w;
    // Phi parameter
    if (brdf.nPhi <= 1) {
        w.phiW0 = 1.0f; w.phiW1 = 0.0f;
        w.sliceOffset = 0;
    } else {
        uint phi_idx = measured_find_interval(brdf.nPhi, brdfData, brdf.phiParamsOffset, phi_o);
        float p0 = brdfData[brdf.phiParamsOffset + phi_idx];
        float p1 = brdfData[brdf.phiParamsOffset + phi_idx + 1];
        w.phiW1 = clamp((phi_o - p0) / (p1 - p0), 0.0f, 1.0f);
        w.phiW0 = 1.0f - w.phiW1;
        w.sliceOffset = brdf.phiStride * phi_idx;
    }
    // Theta parameter
    if (brdf.nTheta <= 1) {
        w.thetaW0 = 1.0f; w.thetaW1 = 0.0f;
    } else {
        uint theta_idx = measured_find_interval(brdf.nTheta, brdfData, brdf.thetaParamsOffset, theta_o);
        float t0 = brdfData[brdf.thetaParamsOffset + theta_idx];
        float t1 = brdfData[brdf.thetaParamsOffset + theta_idx + 1];
        w.thetaW1 = clamp((theta_o - t0) / (t1 - t0), 0.0f, 1.0f);
        w.thetaW0 = 1.0f - w.thetaW1;
        w.sliceOffset += brdf.thetaStride * theta_idx;
    }
    return w;
}

// PiecewiseLinear2D Evaluate (Dim=0, no params) for ndf/sigma
static inline float measured_eval0(device const float* data, uint offset,
                                   uint xSize, uint ySize, float2 pos) {
    float px = pos.x * float(xSize - 1);
    float py = pos.y * float(ySize - 1);
    int ix = min(int(px), int(xSize) - 2);
    int iy = min(int(py), int(ySize) - 2);
    if (ix < 0) ix = 0;
    if (iy < 0) iy = 0;
    float wx = px - float(ix);
    float wy = py - float(iy);
    uint base = offset + uint(iy) * xSize + uint(ix);
    float v00 = data[base], v10 = data[base + 1];
    float v01 = data[base + xSize], v11 = data[base + xSize + 1];
    return ((1-wy)*((1-wx)*v00 + wx*v10) + wy*((1-wx)*v01 + wx*v11))
           * float(xSize - 1) * float(ySize - 1);
}

// PiecewiseLinear2D Evaluate (Dim=2) for luminance
// Evaluate PiecewiseLinear2D (Dim=2) with explicit strides
static inline float measured_eval_dim2(device const float* data, uint dataOffset,
                                       uint xSize, uint ySize, float2 pos,
                                       MeasuredParamWeights pw,
                                       uint phiStride, uint thetaStride) {
    float px = pos.x * float(xSize - 1);
    float py = pos.y * float(ySize - 1);
    int ix = min(int(px), int(xSize) - 2);
    int iy = min(int(py), int(ySize) - 2);
    if (ix < 0) ix = 0;
    if (iy < 0) iy = 0;
    float wx = px - float(ix);
    float wy = py - float(iy);
    uint size = xSize * ySize;
    uint base = dataOffset + pw.sliceOffset * size + uint(iy) * xSize + uint(ix);
    float v00 = measured_lookup2(data, base, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float v10 = measured_lookup2(data, base + 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float v01 = measured_lookup2(data, base + xSize, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float v11 = measured_lookup2(data, base + xSize + 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    return ((1-wy)*((1-wx)*v00 + wx*v10) + wy*((1-wx)*v01 + wx*v11))
           * float(xSize - 1) * float(ySize - 1);
}

// Evaluate RGB (3 channels) using Dim=2 eval per channel
static inline float3 measured_eval_rgb(device const float* data, GPU_MeasuredBRDF brdf,
                                       float2 pos, MeasuredParamWeights pw) {
    uint xSize = brdf.rgbXSize, ySize = brdf.rgbYSize;
    uint size = xSize * ySize;
    // RGB strides: channel is innermost (stride=1), theta next (*3), phi outermost (*3*nTheta)
    uint rgbThetaStride = brdf.thetaStride * 3;
    uint rgbPhiStride = brdf.phiStride * 3;
    float3 result;
    for (int c = 0; c < 3; c++) {
        // Each channel is offset by c * size from the base
        uint chOffset = brdf.rgbDataOffset + c * size + pw.sliceOffset * 3 * size;
        float px = pos.x * float(xSize - 1);
        float py = pos.y * float(ySize - 1);
        int ix = min(int(px), int(xSize) - 2);
        int iy = min(int(py), int(ySize) - 2);
        if (ix < 0) ix = 0;
        if (iy < 0) iy = 0;
        float wx = px - float(ix);
        float wy = py - float(iy);
        uint base = chOffset + uint(iy) * xSize + uint(ix);
        float v00 = measured_lookup2(data, base, size, pw.phiW0, pw.phiW1, rgbPhiStride, pw.thetaW0, pw.thetaW1, rgbThetaStride);
        float v10 = measured_lookup2(data, base + 1, size, pw.phiW0, pw.phiW1, rgbPhiStride, pw.thetaW0, pw.thetaW1, rgbThetaStride);
        float v01 = measured_lookup2(data, base + xSize, size, pw.phiW0, pw.phiW1, rgbPhiStride, pw.thetaW0, pw.thetaW1, rgbThetaStride);
        float v11 = measured_lookup2(data, base + xSize + 1, size, pw.phiW0, pw.phiW1, rgbPhiStride, pw.thetaW0, pw.thetaW1, rgbThetaStride);
        result[c] = ((1-wy)*((1-wx)*v00 + wx*v10) + wy*((1-wx)*v01 + wx*v11))
                     * float(xSize - 1) * float(ySize - 1);
    }
    return result;
}

static inline float measured_eval_spectrum_channel(device const float* data, GPU_MeasuredBRDF brdf,
                                                   float2 pos, MeasuredParamWeights pw,
                                                   float lambda) {
    uint xSize = brdf.spectraXSize, ySize = brdf.spectraYSize;
    uint size = xSize * ySize;
    uint lambdaIdx = 0;
    float lambdaW0 = 1.0f, lambdaW1 = 0.0f;
    if (brdf.nWavelengths > 1) {
        lambdaIdx = measured_find_interval(brdf.nWavelengths, data, brdf.wavelengthsOffset, lambda);
        float l0 = data[brdf.wavelengthsOffset + lambdaIdx];
        float l1 = data[brdf.wavelengthsOffset + lambdaIdx + 1];
        lambdaW1 = clamp((lambda - l0) / max(1e-8f, l1 - l0), 0.0f, 1.0f);
        lambdaW0 = 1.0f - lambdaW1;
    }

    uint spectralThetaStride = brdf.thetaStride * max(brdf.nWavelengths, 1u);
    uint spectralPhiStride = brdf.phiStride * max(brdf.nWavelengths, 1u);
    uint spectralSliceOffset = pw.sliceOffset * max(brdf.nWavelengths, 1u) + lambdaIdx;

    float px = pos.x * float(xSize - 1);
    float py = pos.y * float(ySize - 1);
    int ix = min(int(px), int(xSize) - 2);
    int iy = min(int(py), int(ySize) - 2);
    if (ix < 0) ix = 0;
    if (iy < 0) iy = 0;
    float wx = px - float(ix);
    float wy = py - float(iy);
    uint base = brdf.spectraDataOffset + spectralSliceOffset * size + uint(iy) * xSize + uint(ix);

    float v00 = measured_lookup3(data, base, size, pw.phiW0, pw.phiW1, spectralPhiStride,
                                 pw.thetaW0, pw.thetaW1, spectralThetaStride, lambdaW0, lambdaW1, 1u);
    float v10 = measured_lookup3(data, base + 1, size, pw.phiW0, pw.phiW1, spectralPhiStride,
                                 pw.thetaW0, pw.thetaW1, spectralThetaStride, lambdaW0, lambdaW1, 1u);
    float v01 = measured_lookup3(data, base + xSize, size, pw.phiW0, pw.phiW1, spectralPhiStride,
                                 pw.thetaW0, pw.thetaW1, spectralThetaStride, lambdaW0, lambdaW1, 1u);
    float v11 = measured_lookup3(data, base + xSize + 1, size, pw.phiW0, pw.phiW1, spectralPhiStride,
                                 pw.thetaW0, pw.thetaW1, spectralThetaStride, lambdaW0, lambdaW1, 1u);
    return ((1-wy)*((1-wx)*v00 + wx*v10) + wy*((1-wx)*v01 + wx*v11))
           * float(xSize - 1) * float(ySize - 1);
}

// PiecewiseLinear2D Sample (Dim=2) - CDF inversion
struct PLSample2D {
    float2 p;
    float pdf;
};

static inline PLSample2D measured_sample_dim2(device const float* allData,
                                              uint dataOffset, uint condCDFOffset, uint margCDFOffset,
                                              uint xSize, uint ySize,
                                              float2 sample, MeasuredParamWeights pw,
                                              uint phiStride, uint thetaStride) {
    uint size = xSize * ySize;
    // Clamp sample to (0,1)
    sample.x = clamp(sample.x, 1e-6f, 1.0f - 1e-6f);
    sample.y = clamp(sample.y, 1e-6f, 1.0f - 1e-6f);

    // Find row via marginal CDF
    uint margBase = margCDFOffset + pw.sliceOffset * ySize;
    // Binary search on marginal CDF
    uint row = 0;
    {
        uint lo = 0, hi = ySize;
        while (lo + 1 < hi) {
            uint mid = (lo + hi) / 2;
            float val = measured_lookup2(allData, margBase + mid, ySize, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
            if (val < sample.y) lo = mid;
            else hi = mid;
        }
        row = lo;
    }

    float margRow = measured_lookup2(allData, margBase + row, ySize, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    sample.y -= margRow;

    // Interpolate row endpoints for conditional normalization
    uint condBase = condCDFOffset + pw.sliceOffset * size;
    uint offset_row = condBase + row * xSize;
    float r0 = measured_lookup2(allData, offset_row + xSize - 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float r1 = measured_lookup2(allData, offset_row + 2 * xSize - 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);

    bool is_const = abs(r0 - r1) < 1e-4f * (r0 + r1);
    if (is_const) {
        sample.y = 2.0f * sample.y;
    } else {
        sample.y = r0 - measured_safe_sqrt(r0 * r0 - 2.0f * sample.y * (r0 - r1));
    }
    sample.y /= is_const ? (r0 + r1) : (r0 - r1);

    sample.x *= (1.0f - sample.y) * r0 + sample.y * r1;

    // Find column via conditional CDF
    uint col = 0;
    {
        uint lo = 0, hi = xSize;
        while (lo + 1 < hi) {
            uint mid = (lo + hi) / 2;
            float v0 = measured_lookup2(allData, offset_row + mid, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
            float v1 = measured_lookup2(allData, offset_row + xSize + mid, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
            float val = (1.0f - sample.y) * v0 + sample.y * v1;
            if (val < sample.x) lo = mid;
            else hi = mid;
        }
        col = lo;
    }

    {
        float v0 = measured_lookup2(allData, offset_row + col, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
        float v1 = measured_lookup2(allData, offset_row + xSize + col, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
        sample.x -= (1.0f - sample.y) * v0 + sample.y * v1;
    }

    // Bilinear interpolation of data values at the 4 cell corners
    uint dataBase = dataOffset + pw.sliceOffset * size;
    uint cell = dataBase + row * xSize + col;
    float d00 = measured_lookup2(allData, cell, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float d10 = measured_lookup2(allData, cell + 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float d01 = measured_lookup2(allData, cell + xSize, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float d11 = measured_lookup2(allData, cell + xSize + 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);

    float c0 = (1.0f - sample.y) * d00 + sample.y * d01;
    float c1 = (1.0f - sample.y) * d10 + sample.y * d11;

    is_const = abs(c0 - c1) < 1e-4f * (c0 + c1);
    if (is_const) {
        sample.x = 2.0f * sample.x;
    } else {
        sample.x = c0 - measured_safe_sqrt(c0 * c0 - 2.0f * sample.x * (c0 - c1));
    }
    sample.x /= is_const ? (c0 + c1) : (c0 - c1);

    float pdf = ((1.0f - sample.x) * c0 + sample.x * c1) * float(xSize - 1) * float(ySize - 1);
    float patchX = 1.0f / float(xSize - 1);
    float patchY = 1.0f / float(ySize - 1);

    PLSample2D result;
    result.p = float2((float(col) + sample.x) * patchX, (float(row) + sample.y) * patchY);
    result.pdf = pdf;
    return result;
}

// PiecewiseLinear2D Invert (Dim=2) - reverse CDF lookup
static inline PLSample2D measured_invert_dim2(device const float* allData,
                                              uint dataOffset, uint condCDFOffset, uint margCDFOffset,
                                              uint xSize, uint ySize,
                                              float2 pos, MeasuredParamWeights pw,
                                              uint phiStride, uint thetaStride) {
    uint size = xSize * ySize;
    float px = pos.x * float(xSize - 1);
    float py = pos.y * float(ySize - 1);
    int ix = min(int(px), int(xSize) - 2);
    int iy = min(int(py), int(ySize) - 2);
    if (ix < 0) ix = 0;
    if (iy < 0) iy = 0;
    float sx = px - float(ix);
    float sy = py - float(iy);

    uint dataBase = dataOffset + pw.sliceOffset * size;
    uint cell = dataBase + uint(iy) * xSize + uint(ix);

    float d00 = measured_lookup2(allData, cell, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float d10 = measured_lookup2(allData, cell + 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float d01 = measured_lookup2(allData, cell + xSize, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float d11 = measured_lookup2(allData, cell + xSize + 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);

    float c0 = (1.0f - sy) * d00 + sy * d01;
    float c1 = (1.0f - sy) * d10 + sy * d11;
    float pdf = (1.0f - sx) * c0 + sx * c1;

    // Invert x
    float sample_x = sx * c0 + 0.5f * sx * sx * (c1 - c0);

    uint condBase = condCDFOffset + pw.sliceOffset * size;
    uint offset_row = condBase + uint(iy) * xSize + uint(ix);
    float cv0 = measured_lookup2(allData, offset_row, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float cv1 = measured_lookup2(allData, offset_row + xSize, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    sample_x += (1.0f - sy) * cv0 + sy * cv1;

    uint row_start = condBase + uint(iy) * xSize;
    float r0 = measured_lookup2(allData, row_start + xSize - 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    float r1 = measured_lookup2(allData, row_start + 2 * xSize - 1, size, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);
    sample_x /= max(1e-10f, (1.0f - sy) * r0 + sy * r1);

    // Invert y
    float sample_y = sy * r0 + 0.5f * sy * sy * (r1 - r0);

    uint margBase = margCDFOffset + pw.sliceOffset * ySize;
    sample_y += measured_lookup2(allData, margBase + uint(iy), ySize, pw.phiW0, pw.phiW1, phiStride, pw.thetaW0, pw.thetaW1, thetaStride);

    PLSample2D result;
    result.p = float2(sample_x, sample_y);
    result.pdf = pdf * float(xSize - 1) * float(ySize - 1);
    return result;
}

// ---- Measured BRDF eval / sample / pdf ----

static inline float3 measured_brdf_eval(float3 wo, float3 wi,
                                        GPU_MeasuredBRDF brdf, device const float* data) {
    if (wo.z * wi.z <= 0) return float3(0);  // different hemispheres
    float3 lo = wo, li = wi;
    if (lo.z < 0) { lo = -lo; li = -li; }

    float3 wm = li + lo;
    if (length_squared(wm) < 1e-10f) return float3(0);
    wm = normalize(wm);

    float theta_o = acos(clamp(lo.z, -1.0f, 1.0f));
    float phi_o = atan2(lo.y, lo.x);
    float theta_m = acos(clamp(wm.z, -1.0f, 1.0f));
    float phi_m = atan2(wm.y, wm.x);

    float2 u_wo = float2(measured_theta2u(theta_o), measured_phi2u(phi_o));
    float2 u_wm = float2(measured_theta2u(theta_m),
                          measured_phi2u(brdf.isotropic ? (phi_m - phi_o) : phi_m));
    u_wm.y = u_wm.y - floor(u_wm.y);

    MeasuredParamWeights pw = measured_compute_param_weights(phi_o, theta_o, data, brdf);

    // Invert VNDF to get sample coordinates
    PLSample2D ui = measured_invert_dim2(data, brdf.vndfDataOffset, brdf.vndfCondCDFOffset, brdf.vndfMargCDFOffset,
                                         brdf.vndfXSize, brdf.vndfYSize, u_wm, pw,
                                         brdf.phiStride, brdf.thetaStride);

    // Evaluate RGB
    float3 fr = max(float3(0), measured_eval_rgb(data, brdf, ui.p, pw));

    // NDF / (4 * sigma * cos_theta_i)
    float ndf_val = measured_eval0(data, brdf.ndfDataOffset, brdf.ndfXSize, brdf.ndfYSize, u_wm);
    float sigma_val = measured_eval0(data, brdf.sigmaDataOffset, brdf.ndfXSize, brdf.ndfYSize, u_wo);
    float cos_theta_i = abs(li.z);

    float denom = 4.0f * sigma_val * cos_theta_i;
    if (denom < 1e-10f) return float3(0);

    return fr * ndf_val / denom;
}

static inline float4 measured_brdf_eval_spectral(float3 wo, float3 wi,
                                                 GPU_MeasuredBRDF brdf,
                                                 device const float* data,
                                                 float4 lambda,
                                                 device const float* rgb2specData) {
    if (brdf.hasSpectra == 0 || brdf.nWavelengths == 0) {
        float3 f_rgb = measured_brdf_eval(wo, wi, brdf, data);
        return sample_rgb_unbounded_spectrum_runtime(max(f_rgb, float3(0.0f)), lambda, rgb2specData);
    }

    if (wo.z * wi.z <= 0) return float4(0);
    float3 lo = wo, li = wi;
    if (lo.z < 0) { lo = -lo; li = -li; }

    float3 wm = li + lo;
    if (length_squared(wm) < 1e-10f) return float4(0);
    wm = normalize(wm);

    float theta_o = acos(clamp(lo.z, -1.0f, 1.0f));
    float phi_o = atan2(lo.y, lo.x);
    float theta_m = acos(clamp(wm.z, -1.0f, 1.0f));
    float phi_m = atan2(wm.y, wm.x);

    float2 u_wo = float2(measured_theta2u(theta_o), measured_phi2u(phi_o));
    float2 u_wm = float2(measured_theta2u(theta_m),
                          measured_phi2u(brdf.isotropic ? (phi_m - phi_o) : phi_m));
    u_wm.y = u_wm.y - floor(u_wm.y);

    MeasuredParamWeights pw = measured_compute_param_weights(phi_o, theta_o, data, brdf);

    PLSample2D ui = measured_invert_dim2(data, brdf.vndfDataOffset, brdf.vndfCondCDFOffset, brdf.vndfMargCDFOffset,
                                         brdf.vndfXSize, brdf.vndfYSize, u_wm, pw,
                                         brdf.phiStride, brdf.thetaStride);

    float4 fr = max(float4(0),
                    float4(measured_eval_spectrum_channel(data, brdf, ui.p, pw, lambda.x),
                           measured_eval_spectrum_channel(data, brdf, ui.p, pw, lambda.y),
                           measured_eval_spectrum_channel(data, brdf, ui.p, pw, lambda.z),
                           measured_eval_spectrum_channel(data, brdf, ui.p, pw, lambda.w)));

    float ndf_val = measured_eval0(data, brdf.ndfDataOffset, brdf.ndfXSize, brdf.ndfYSize, u_wm);
    float sigma_val = measured_eval0(data, brdf.sigmaDataOffset, brdf.ndfXSize, brdf.ndfYSize, u_wo);
    float denom = 4.0f * sigma_val * abs(li.z);
    if (denom < 1e-10f) return float4(0);

    return fr * (ndf_val / denom);
}

struct MeasuredBRDFSample {
    float3 wi;
    float pdf;
    float4 f;
};

static inline MeasuredBRDFSample measured_brdf_sample(float3 wo, float2 u_rand,
                                                      GPU_MeasuredBRDF brdf, device const float* data,
                                                      float4 lambda, device const float* rgb2specData) {
    MeasuredBRDFSample result;
    result.wi = float3(0);
    result.pdf = 0;
    result.f = float4(0);

    bool flip = wo.z <= 0;
    float3 lo = flip ? -wo : wo;

    float theta_o = acos(clamp(lo.z, -1.0f, 1.0f));
    float phi_o = atan2(lo.y, lo.x);

    MeasuredParamWeights pw = measured_compute_param_weights(phi_o, theta_o, data, brdf);

    // Warp sample through luminance
    PLSample2D lum_s = measured_sample_dim2(data, brdf.lumDataOffset, brdf.lumCondCDFOffset, brdf.lumMargCDFOffset,
                                            brdf.lumXSize, brdf.lumYSize, u_rand, pw,
                                            brdf.phiStride, brdf.thetaStride);
    float lum_pdf = lum_s.pdf;
    if (lum_pdf < 1e-10f) return result;

    // Sample VNDF
    PLSample2D vndf_s = measured_sample_dim2(data, brdf.vndfDataOffset, brdf.vndfCondCDFOffset, brdf.vndfMargCDFOffset,
                                             brdf.vndfXSize, brdf.vndfYSize, lum_s.p, pw,
                                             brdf.phiStride, brdf.thetaStride);
    float vndf_pdf = vndf_s.pdf;
    if (vndf_pdf < 1e-10f) return result;

    // Convert to microfacet normal
    float theta_m = measured_u2theta(vndf_s.p.x);
    float phi_m = measured_u2phi(vndf_s.p.y);
    if (brdf.isotropic) phi_m += phi_o;

    float sin_theta_m = sin(theta_m);
    float cos_theta_m = cos(theta_m);
    float3 wm = float3(sin_theta_m * cos(phi_m), sin_theta_m * sin(phi_m), cos_theta_m);

    // Reflect wo about wm to get wi
    float3 li = 2.0f * dot(lo, wm) * wm - lo;
    if (li.z <= 0) return result;

    float4 fr;
    if (brdf.hasSpectra != 0 && brdf.nWavelengths > 0) {
        fr = max(float4(0),
                 float4(measured_eval_spectrum_channel(data, brdf, lum_s.p, pw, lambda.x),
                        measured_eval_spectrum_channel(data, brdf, lum_s.p, pw, lambda.y),
                        measured_eval_spectrum_channel(data, brdf, lum_s.p, pw, lambda.z),
                        measured_eval_spectrum_channel(data, brdf, lum_s.p, pw, lambda.w)));
    } else {
        float3 fr_rgb = max(float3(0), measured_eval_rgb(data, brdf, lum_s.p, pw));
        fr = sample_rgb_unbounded_spectrum_runtime(fr_rgb, lambda, rgb2specData);
    }

    // NDF and sigma
    float2 u_wo = float2(measured_theta2u(theta_o), measured_phi2u(phi_o));
    float2 u_wm = float2(measured_theta2u(theta_m),
                          measured_phi2u(brdf.isotropic ? (phi_m - phi_o) : phi_m));
    u_wm.y = u_wm.y - floor(u_wm.y);

    float ndf_val = measured_eval0(data, brdf.ndfDataOffset, brdf.ndfXSize, brdf.ndfYSize, u_wm);
    float sigma_val = measured_eval0(data, brdf.sigmaDataOffset, brdf.ndfXSize, brdf.ndfYSize, u_wo);

    float denom = 4.0f * sigma_val * abs(li.z);
    if (denom < 1e-10f) return result;
    fr *= ndf_val / denom;

    // PDF: vndf_pdf * lum_pdf / jacobian
    float jacobian = 4.0f * dot(lo, wm) * max(2.0f * M_PI_F * M_PI_F * vndf_s.p.x * sin_theta_m, 1e-6f);
    result.pdf = vndf_pdf * lum_pdf / max(jacobian, 1e-10f);
    result.f = fr;
    result.wi = flip ? -li : li;
    return result;
}

static inline float measured_brdf_pdf(float3 wo, float3 wi,
                                      GPU_MeasuredBRDF brdf, device const float* data) {
    if (wo.z * wi.z <= 0) return 0;
    float3 lo = wo, li = wi;
    if (lo.z < 0) { lo = -lo; li = -li; }

    float3 wm = li + lo;
    if (length_squared(wm) < 1e-10f) return 0;
    wm = normalize(wm);

    float theta_o = acos(clamp(lo.z, -1.0f, 1.0f));
    float phi_o = atan2(lo.y, lo.x);
    float theta_m = acos(clamp(wm.z, -1.0f, 1.0f));
    float phi_m = atan2(wm.y, wm.x);

    float2 u_wm = float2(measured_theta2u(theta_m),
                          measured_phi2u(brdf.isotropic ? (phi_m - phi_o) : phi_m));
    u_wm.y = u_wm.y - floor(u_wm.y);

    MeasuredParamWeights pw = measured_compute_param_weights(phi_o, theta_o, data, brdf);

    PLSample2D ui = measured_invert_dim2(data, brdf.vndfDataOffset, brdf.vndfCondCDFOffset, brdf.vndfMargCDFOffset,
                                         brdf.vndfXSize, brdf.vndfYSize, u_wm, pw,
                                         brdf.phiStride, brdf.thetaStride);

    float lum_eval = measured_eval_dim2(data, brdf.lumDataOffset, brdf.lumXSize, brdf.lumYSize,
                                        ui.p, pw, brdf.phiStride, brdf.thetaStride);

    float sin_theta_m = sqrt(wm.x * wm.x + wm.y * wm.y);
    float jacobian = 4.0f * dot(lo, wm) * max(2.0f * M_PI_F * M_PI_F * u_wm.x * sin_theta_m, 1e-6f);

    return ui.pdf * lum_eval / max(jacobian, 1e-10f);
}

static inline GPU_MeasuredBRDF load_measured_brdf_header(int brdfIdx, device const float *measuredBRDFData) {
    GPU_MeasuredBRDF brdf;
    device const uint* headerPtr = (device const uint*)(measuredBRDFData) + uint(brdfIdx) * (sizeof(GPU_MeasuredBRDF) / sizeof(uint));
    brdf.ndfDataOffset = headerPtr[0];
    brdf.sigmaDataOffset = headerPtr[1];
    brdf.vndfDataOffset = headerPtr[2];
    brdf.vndfCondCDFOffset = headerPtr[3];
    brdf.vndfMargCDFOffset = headerPtr[4];
    brdf.lumDataOffset = headerPtr[5];
    brdf.lumCondCDFOffset = headerPtr[6];
    brdf.lumMargCDFOffset = headerPtr[7];
    brdf.rgbDataOffset = headerPtr[8];
    brdf.spectraDataOffset = headerPtr[9];
    brdf.wavelengthsOffset = headerPtr[10];
    brdf.thetaParamsOffset = headerPtr[11];
    brdf.phiParamsOffset = headerPtr[12];
    brdf.ndfXSize = headerPtr[13];
    brdf.ndfYSize = headerPtr[14];
    brdf.vndfXSize = headerPtr[15];
    brdf.vndfYSize = headerPtr[16];
    brdf.lumXSize = headerPtr[17];
    brdf.lumYSize = headerPtr[18];
    brdf.rgbXSize = headerPtr[19];
    brdf.rgbYSize = headerPtr[20];
    brdf.spectraXSize = headerPtr[21];
    brdf.spectraYSize = headerPtr[22];
    brdf.nTheta = headerPtr[23];
    brdf.nPhi = headerPtr[24];
    brdf.nWavelengths = headerPtr[25];
    brdf.hasSpectra = headerPtr[26];
    brdf.isotropic = headerPtr[27];
    brdf.phiStride = headerPtr[28];
    brdf.thetaStride = headerPtr[29];
    brdf.pad0 = headerPtr[30];
    return brdf;
}

// ============================================================================
// shade_surface_measured kernel
// ============================================================================
kernel void shade_surface_measured(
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
    constant uint &emissiveNEESamples [[buffer(19)]],
    constant uint &pathDepth [[buffer(20)]],
    device uint *surfaceHitIndices [[buffer(21)]],
    device atomic_uint *surfaceHitCount [[buffer(22)]],
    constant uint &surfaceHitQueueCapacity [[buffer(23)]],
    device GPU_ShadowRay *shadowRays [[buffer(24)]],
    device atomic_uint *shadowRayCount [[buffer(25)]],
    constant uint &enableQueuedShadowRays [[buffer(26)]],
    constant uint &shadowQueueCapacity [[buffer(27)]],
    device atomic_uint *shadowQueueOverflowCount [[buffer(28)]],
    device const float *measuredBRDFData [[buffer(29)]],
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

    GPU_InstanceData inst = instanceData[hit.materialIndex];

    // Resolve mix materials
    GPU_Material resolvedMat;
    int matIdx = resolve_mix_material(inst.materialIndex, index, sampleIndex, hit.uv, materials, textures, resolvedMat);

    // Load measured BRDF header from the packed buffer
    int brdfIdx = resolvedMat.albedoTexIndex;
    if (brdfIdx < 0) { rays[index].active = false; return; }
    GPU_MeasuredBRDF brdf = load_measured_brdf_header(brdfIdx, measuredBRDFData);

    // Compute geometry (same as matte kernel)
    float3 geom_n, n;
    float2 hit_uv;

    if ((inst.vertexOffset & 0x80000000) != 0) {
        geom_n = hit.n; n = hit.n; hit_uv = hit.uv;
        // Face-forward for analytic shapes
        if (dot(geom_n, ray.direction) > 0.0f) { geom_n = -geom_n; n = -n; }
    } else {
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
        float b_u = hit.barycentrics.x, b_v = hit.barycentrics.y, b_w = 1.0f - b_u - b_v;
        hit_uv = b_w * uv0 + b_u * uv1 + b_v * uv2;

        float3 n0 = normals[inst.vertexOffset + i0];
        float3 n1 = normals[inst.vertexOffset + i1];
        float3 n2 = normals[inst.vertexOffset + i2];
        float3 n_obj = b_w * n0 + b_u * n1 + b_v * n2;
        float len_n = length(n_obj);
        if (len_n > 0) n_obj /= len_n; else n_obj = float3(0,1,0);
        float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
        n = normalize(normalMatrix * n_obj);
        if (length(n) < 0.1f || isnan(n.x)) n = geom_n;
        if (dot(n, geom_n) < 0) n = -n;
        if (dot(geom_n, ray.direction) > 0) { geom_n = -geom_n; n = -n; }

        GPU_Material mat_tmp = materials[matIdx];
        n = material_shading_normal(mat_tmp, hit_uv, p0, p1, p2, uv0, uv1, uv2, n, geom_n, textures);
    }
    rays[index].prevSurfacePoint = hit.p;
    rays[index].prevSurfaceNormal = geom_n;

    // Build local frame from shading normal
    float3 ss = (abs(n.x) > 0.1f) ? normalize(cross(n, float3(0, 1, 0))) : normalize(cross(n, float3(1, 0, 0)));
    float3 ts = cross(n, ss);

    float3 wo_world = -ray.direction;
    float3 wo_local = float3(dot(wo_world, ss), dot(wo_world, ts), dot(wo_world, n));

    // ---- NEE (Direct Lighting) ----
    float3 radiance = float3(0);
    RNG rng_dl;
    init_rng(&rng_dl, index, sampleIndex * 3812497ULL + 34567ULL);
    float3 lightCtxP = spawn_surface_ray_origin(hit.p, geom_n, n, wo_world);

    float lightChoicePMF = 1.0f;
    uint sampledLightIndex = 0u;
    if (lightCount > 0u) {
        float uLight = rand_float(&rng_dl);
        sample_light_index_for_render_options(lightPMF, lightCount, lights, lightCtxP, n,
                                              emissiveTriangleCount, uLight, ray.renderOptions,
                                              sampledLightIndex, lightChoicePMF);
    }

    for (uint i = 0; i < lightCount; ++i) {
        if (i != sampledLightIndex) continue;
        if (lightChoicePMF <= 0.0f) continue;

        GPU_Light light = lights[i];
        float3 L; float3 Li; float dist;
        float p_light_infinite = 1.0f, p_light_area = 0.0f;
        float3 lightPoint = float3(0); float3 lightNormal = float3(0, 1, 0);
        bool hasLightEndpoint = false;

        if (light.type == 2) {
            if (is_null_texture(envMap)) continue;
            sample_infinite_light(&rng_dl, n, light, envMap, envMapMarginalCDF, envMapConditionalCDF, hit.p, L, Li, dist, p_light_infinite);
        } else if (light.type == 0) {
            float3 toLight = light.position - hit.p; dist = length(toLight); L = toLight / dist;
            Li = light.color / (dist * dist);
            lightPoint = light.position; lightNormal = -L; hasLightEndpoint = true;
        } else if (light.type == 6) {
            if (emissiveTriangleCount > 0) {
                float uPick = rand_float(&rng_dl);
                uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount)
                    sample_emissive_triangle_for_light(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, rangeStart, rangeEnd, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
                else
                    sample_emissive_triangle(&rng_dl, hit.p, emissiveTriangles, emissiveTriangleCDF, emissiveTriangleCount, uPick, L, Li, dist, p_light_area, lightPoint, lightNormal);
            } else {
                sample_area_light(&rng_dl, hit.p, light, L, Li, dist, p_light_area, lightPoint, lightNormal);
            }
            hasLightEndpoint = true;
        } else if (light.type == 1) {
            L = normalize(light.direction); Li = light.color; dist = 1e30f;
        } else if (light.type == 3) {
            float3 toLight = light.position - hit.p; dist = length(toLight); L = toLight / dist;
            float3 wLocal = normalize((light.worldToLight * float4(-L, 0)).xyz);
            float cosThetaLight = wLocal.z;
            float falloff = 0.0f;
            if (cosThetaLight >= light.coneAngles.y) falloff = 1.0f;
            else if (cosThetaLight > light.coneAngles.x && light.coneAngles.x != light.coneAngles.y) {
                float d = (cosThetaLight - light.coneAngles.x) / (light.coneAngles.y - light.coneAngles.x);
                falloff = d * d * d * d;
            }
            Li = (light.color * falloff) / (dist * dist);
            lightPoint = light.position; lightNormal = -L; hasLightEndpoint = true;
        } else if (light.type == 4) {
            float3 toLight = light.position - hit.p; dist = length(toLight); L = toLight / dist;
            float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
            float theta_g = acos(clamp(localDir.z, -1.0f, 1.0f));
            float phi_g = atan2(localDir.y, localDir.x); if (phi_g < 0) phi_g += 2*M_PI_F;
            float2 uv_g = float2(phi_g / (2*M_PI_F), theta_g / M_PI_F);
            float4 texColor = float4(1);
            if (light.texIndex >= 0 && light.texIndex < 127) {
                constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
                texColor = textures[light.texIndex].sample(s, uv_g);
            }
            Li = (light.color * texColor.xyz) / (dist * dist);
            lightPoint = light.position; lightNormal = -L; hasLightEndpoint = true;
        } else if (light.type == 5) {
            float3 toLight = light.position - hit.p; dist = length(toLight); L = toLight / dist;
            float3 localDir = normalize((light.worldToLight * float4(-L, 0)).xyz);
            if (localDir.z < 0.0f) {
                Li = float3(0.0f);
            } else {
                float x = localDir.x / localDir.z;
                float y = localDir.y / localDir.z;
                float tanHalfFov = light.coneAngles.x;
                if (abs(x) > tanHalfFov || abs(y) > tanHalfFov) {
                    Li = float3(0.0f);
                } else {
                    float2 uv_p = float2(x / (2.0f * tanHalfFov) + 0.5f,
                                         y / (2.0f * tanHalfFov) + 0.5f);
                    float4 texColor = float4(1);
                    if (light.texIndex >= 0 && light.texIndex < 127) {
                        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
                        texColor = textures[light.texIndex].sample(s, uv_p);
                    }
                    Li = (light.color * texColor.xyz) / (dist * dist);
                }
            }
            lightPoint = light.position; lightNormal = -L; hasLightEndpoint = true;
        } else {
            L = normalize(light.direction); Li = light.color; dist = 1e30f;
        }

        // Evaluate measured BRDF for this light direction
        float3 wi_local = float3(dot(L, ss), dot(L, ts), dot(L, n));
        float4 f_eval_spectral = measured_brdf_eval_spectral(
            wo_local, wi_local, brdf, measuredBRDFData, ray.lambda.lambda, rgb2specData);
        float cos_theta = max(0.0f, dot(n, L));
        float4 fCosSpectral = f_eval_spectral * cos_theta;

        bool useMIS = (light.type == 2 || light.type == 6);
        float lightPDF_val = lightChoicePMF;
        if (light.type == 2) lightPDF_val = p_light_infinite * lightChoicePMF;
        else if (light.type == 6) lightPDF_val = p_light_area * lightChoicePMF;

        float bsdf_pdf = useMIS ? measured_brdf_pdf(wo_local, wi_local, brdf, measuredBRDFData) : 0.0f;
        float lightPDFForMIS = max(lightPDF_val, 1e-8f);
        float bsdfPDFForMIS = max(bsdf_pdf, 0.0f);
        float4 r_u_shadow = max(ray.prevRU, float4(0)) * bsdfPDFForMIS;
        float4 r_l_shadow = max(ray.prevRU, float4(0)) * lightPDFForMIS;

        float3 unoccluded = spectral_direct_estimate_spectral_f(ray.throughput.values, ray.lambda.lambda, ray.lambda.pdf, Li, fCosSpectral, rgb2specData);

        float3 shadowOrigin, shadowDirection; float shadowMaxDistance;
        setup_shadow_segment(hit.p, geom_n, n, L, dist, hasLightEndpoint, lightPoint, lightNormal,
                             shadowOrigin, shadowDirection, shadowMaxDistance);

        if (enableQueuedShadowRays != 0u) {
            uint out = atomic_fetch_add_explicit(&shadowRayCount[0], 1u, memory_order_relaxed);
            if (out < shadowQueueCapacity) {
                GPU_ShadowRay s;
                s.origin = shadowOrigin; s.direction = shadowDirection;
                s.maxDistance = shadowMaxDistance; s.pixelIndex = index;
                s.contribution = unoccluded; s.mediumIndex = ray.mediumIndex;
                s.r_u = r_u_shadow; s.r_l = r_l_shadow;
                shadowRays[out] = s;
            } else {
                atomic_fetch_add_explicit(&shadowQueueOverflowCount[0], 1u, memory_order_relaxed);
                raytracing::ray sRay;
                sRay.origin = shadowOrigin; sRay.direction = shadowDirection;
                sRay.min_distance = 0; sRay.max_distance = shadowMaxDistance;
                if (shadow_ray_unoccluded_alpha(sRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                    float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                    radiance += unoccluded / denomMIS;
                }
            }
        } else {
            raytracing::ray sRay;
            sRay.origin = shadowOrigin; sRay.direction = shadowDirection;
            sRay.min_distance = 0; sRay.max_distance = shadowMaxDistance;
            if (shadow_ray_unoccluded_alpha(sRay, accel, instanceData, materials, indices, uvs, textures, 0xFD)) {
                float denomMIS = max(1e-8f, spectrum_average(r_u_shadow + r_l_shadow));
                radiance += unoccluded / denomMIS;
            }
        }
    }

    // Accumulate direct lighting
    float3 addedLight = clamp_max_component(radiance, rgb2specData);
    if (!isnan(addedLight.x) && !isnan(addedLight.y) && !isnan(addedLight.z) &&
        !isinf(addedLight.x) && !isinf(addedLight.y) && !isinf(addedLight.z)) {
        pixels[index].color += float4(addedLight, 1.0f);
    }

    // ---- BSDF Sampling (Indirect) ----
    RNG rng;
    init_rng(&rng, index, sampleIndex * 3812497ULL + as_type<uint>(ray.direction.x) + as_type<uint>(ray.direction.y));
    float2 u_bsdf = float2(rand_float(&rng), rand_float(&rng));

    MeasuredBRDFSample bsdf_sample = measured_brdf_sample(
        wo_local, u_bsdf, brdf, measuredBRDFData, ray.lambda.lambda, rgb2specData);
    if (bsdf_sample.pdf < 1e-10f || all(bsdf_sample.f <= float4(0))) {
        rays[index].active = false;
        return;
    }

    // Convert wi from local to world
    float3 wi_world = normalize(bsdf_sample.wi.x * ss + bsdf_sample.wi.y * ts + bsdf_sample.wi.z * n);

    rays[index].origin = spawn_surface_ray_origin(hit.p, geom_n, n, wi_world);
    rays[index].direction = wi_world;
    rays[index].tMax = 1e30f;
    rays[index].lastSpecularBounce = 0;
    rays[index].anyNonSpecularBounces = true;

    rays[index].prevRU = ray.prevRU;
    rays[index].prevRL = ray.prevRU / max(bsdf_sample.pdf, 1e-8f);
    rays[index].etaScale = ray.etaScale;

    float4 f_over_pdf = bsdf_sample.f * (abs(bsdf_sample.wi.z) / bsdf_sample.pdf);
    rays[index].throughput.values *= f_over_pdf;

    if (isnan(rays[index].throughput.values.x) || isinf(rays[index].throughput.values.x)) {
        rays[index].active = false;
        return;
    }

    if (!apply_russian_roulette(&rng, pathDepth, &rays[index].throughput, rays[index].prevRU, rays[index].etaScale)) {
        rays[index].active = false;
        return;
    }
}

// ============================================================================
// SPPM (Stochastic Progressive Photon Mapping) Kernels
// ============================================================================

// Atomic float add via CAS loop
inline void atomicAddFloat(device atomic_uint *addr, float val) {
    uint expected = atomic_load_explicit(addr, memory_order_relaxed);
    while (true) {
        float current = as_type<float>(expected);
        float newVal = current + val;
        uint desired = as_type<uint>(newVal);
        if (atomic_compare_exchange_weak_explicit(addr, &expected, desired,
                                                   memory_order_relaxed,
                                                   memory_order_relaxed)) {
            break;
        }
    }
}

// Hash function for 3D grid position
inline uint sppm_hash(int3 p, uint gridSize) {
    uint h = uint(p.x * 73856093) ^ uint(p.y * 19349663) ^ uint(p.z * 83492791);
    return h % gridSize;
}

// Convert world position to grid cell
inline int3 sppm_to_grid(float3 pos, float3 gridMin, float invCellSize) {
    float3 offset = pos - gridMin;
    return int3(floor(offset * invCellSize));
}

inline float3 sppm_material_albedo_rgb(GPU_Material mat, float2 uv,
                                       array<texture2d<float>, 119> textures) {
    float3 albedo = mat.albedo;
    if (mat.albedoTexIndex >= 0 && mat.albedoTexIndex < 119) {
        float2 scaled_uv = material_texture_uv(mat, uv);
        float4 texColor = sample_texture_wrap(textures[mat.albedoTexIndex], scaled_uv, mat.albedoWrapMode);
        albedo = texColor.rgb * float3(mat.texScaleR, mat.texScaleG, mat.texScaleB);
    }
    if (mat.type == 0 || mat.type == 7 || mat.type == 10 || mat.type == 11) {
        albedo = clamp(albedo, float3(0.0f), float3(1.0f));
    }
    return albedo;
}

inline float3 sppm_material_transmission_rgb(GPU_Material mat, float2 uv,
                                             array<texture2d<float>, 119> textures) {
    float3 transmission = clamp(mat.k, float3(0.0f), float3(1.0f));
    if (mat.type == 11) {
        int transTexIdx = as_type<int>(mat.roughness.x);
        if (transTexIdx >= 0 && transTexIdx < 119) {
            float2 scaled_uv = texture_uv_transform(uv, mat.transmittanceTexTransform);
            float4 texColor = sample_texture_wrap(textures[transTexIdx], scaled_uv, mat.transmittanceWrapMode);
            transmission = clamp(texColor.rgb * mat.roughness.y, float3(0.0f), float3(1.0f));
        }
    }
    return transmission;
}

inline float4 sppm_material_albedo_spectral(GPU_Material mat, float2 uv, float4 lambda,
                                            device const float *rgb2specData,
                                            array<texture2d<float>, 119> textures) {
    return sample_rgb_spectrum_runtime(sppm_material_albedo_rgb(mat, uv, textures), lambda, rgb2specData);
}

// Simplified BSDF evaluation for SPPM photon accumulation.
// Returns spectral reflectance f(wo, wi) on the shared SPPM wavelength packet.
// For NEE, caller must multiply by abs(cos(theta_i)).
// For photon density estimation, no cosine is needed: Σ(β × f) / (π r² N).
inline float4 evaluate_bsdf_for_sppm(GPU_Material mat, float3 wo, float3 wi, float2 uv,
                                      float4 lambda, device const float *rgb2specData,
                                      device const float *measuredBRDFData,
                                      thread RNG *rng,
                                      array<texture2d<float>, 119> textures) {
    float4 albedo = sppm_material_albedo_spectral(mat, uv, lambda, rgb2specData, textures);
    // Pure BSDF f(wo, wi) WITHOUT cosine factor.
    if (abs(wi.z) < 1e-7f) return float4(0.0f);

    switch (mat.type) {
        case 0:  // Matte
            return albedo * M_1_PI_F;

        case 10: { // Subsurface — spectral layered random-walk approximation
            float etaMaterial = max(mat.eta.x, 1e-4f);
            float coatThickness = max(0.02f, mat.betaM);
            float coatG = clamp(mat.betaN, -0.95f, 0.95f);
            int coatMaxDepth = max(4, int(round(mat.hairEta)));
            int coatNSamples = max(2, int(round(mat.alpha)));
            float4 transportAlb = sample_rgb_spectrum_runtime(
                clamp(mat.sigmaA, float3(0.0f), float3(0.999f)), lambda, rgb2specData);
            return layered_bxdf_f_spectral(
                wo, wi, coatThickness, transportAlb, coatG, coatMaxDepth, coatNSamples,
                etaMaterial, albedo, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y), rng);
        }

        case 11: { // DiffuseTransmission
            if (wo.z * wi.z >= 0.0f) {
                return albedo * M_1_PI_F;
            }
            float3 transmissionRGB = sppm_material_transmission_rgb(mat, uv, textures);
            float4 transmission = sample_rgb_spectrum_runtime(transmissionRGB, lambda, rgb2specData);
            return transmission * M_1_PI_F;
        }

        case 4:
        case 7: { // Plastic / CoatedDiffuse — diffuse base + rough dielectric coat
            float etaMaterial = max(mat.eta.x, 1e-4f);
            float F_i = fresnel_dielectric(abs(wi.z), 1.0f, etaMaterial);
            float F_o = fresnel_dielectric(abs(wo.z), 1.0f, etaMaterial);
            float diffuseScale = (1.0f - F_i) * (1.0f - F_o) * M_1_PI_F;
            float4 diffuse = albedo * diffuseScale;

            float4 specular = float4(0.0f);
            float cosWo = abs(wo.z);
            float cosWi = abs(wi.z);
            if (cosWo > 1e-7f && cosWi > 1e-7f) {
                float3 wh = normalize(wo + wi);
                if (all(isfinite(wh)) && length_squared(wh) > 0.0f) {
                    if (wh.z < 0.0f) wh = -wh;
                    float denom = 4.0f * cosWo * cosWi;
                    if (denom > 1e-6f) {
                        float F_spec = fresnel_dielectric(abs(dot(wi, wh)), 1.0f, etaMaterial);
                        float D_spec = trowbridge_reitz_D(wh, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y));
                        float G_spec = trowbridge_reitz_G(wo, wi, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y));
                        float4 specularColor = (mat.type == 7)
                            ? float4(1.0f)
                            : sample_rgb_unbounded_spectrum_runtime(max(mat.k, float3(0.0f)), lambda, rgb2specData);
                        specular = specularColor * (F_spec * D_spec * G_spec / denom);
                    }
                }
            }

            return diffuse + specular;
        }

        case 6: { // Hair
            float h = clamp(-1.0f + 2.0f * uv.y, -1.0f, 1.0f);
            float eta = mat.hairEta > 0.1f ? mat.hairEta : 1.55f;
            float beta_m = max(0.01f, mat.betaM);
            float beta_n = max(0.01f, mat.betaN);
            float alpha = mat.alpha * (M_PI_F / 180.0f);
            float3 f_hair = hair_f_eval(wo, wi, h, eta, mat.sigmaA, beta_m, beta_n, alpha);
            return sample_rgb_unbounded_spectrum_runtime(max(f_hair, float3(0.0f)), lambda, rgb2specData);
        }

        case 12: { // Measured BSDF
            int brdfIdx = mat.albedoTexIndex;
            if (brdfIdx >= 0 && measuredBRDFData != nullptr) {
                GPU_MeasuredBRDF brdf = load_measured_brdf_header(brdfIdx, measuredBRDFData);
                return measured_brdf_eval_spectral(wo, wi, brdf, measuredBRDFData, lambda, rgb2specData);
            }
            return albedo * M_1_PI_F;
        }

        case 3: { // Conductor — rough metal GGX approximation
            float cosWo = abs(wo.z);
            float cosWi = abs(wi.z);
            if (cosWo < 1e-7f || cosWi < 1e-7f) return float4(0.0f);
            float3 wh = normalize(wo + wi);
            if (wh.z < 0.0f) wh = -wh;
            float cosWoH = abs(dot(wo, wh));
            float4 F = fresnel_conductor_spectral(cosWoH, mat.eta, mat.k, lambda, rgb2specData);
            float ax = max(0.001f, mat.roughness.x);
            float ay = max(0.001f, mat.roughness.y);
            float D = trowbridge_reitz_D(wh, ax, ay);
            float G = trowbridge_reitz_G(wo, wi, ax, ay);
            return F * D * G / (4.0f * cosWo * cosWi);
        }

        case 8: { // CoatedConductor
            float coatThickness = max(0.0f, mat.betaM);
            float coatG = clamp(mat.betaN, -1.0f, 1.0f);
            int coatMaxDepth = max(1, int(round(mat.hairEta)));
            int coatNSamples = max(1, int(round(mat.alpha)));
            float etaMaterial = max(mat.eta.x, 1e-4f);
            float3 conductorEta = mat.albedo;
            float3 conductorK = mat.k;
            float condAlphax = max(0.001f, mat.emission.x);
            float condAlphay = max(0.001f, mat.emission.y);
            float3 f_layered = layered_bxdf_f_conductor(
                wo, wi, coatThickness, clamp(mat.sigmaA, float3(0.0f), float3(1.0f)), coatG,
                coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK,
                condAlphax, condAlphay, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y), rng);
            return sample_rgb_unbounded_spectrum_runtime(max(f_layered, float3(0.0f)), lambda, rgb2specData);
        }

        // Specular materials: mirror (1), glass (2), thinDielectric (5)
        // photons should bounce through these, not accumulate
        default:
            return float4(0.0f);
    }
}

inline float sppm_bsdf_pdf(GPU_Material mat, float3 wo, float3 wi, float2 uv,
                           device const float *measuredBRDFData,
                           array<texture2d<float>, 119> textures) {
    float absWiZ = abs(wi.z);
    if (absWiZ <= 1e-7f) return 0.0f;

    switch (mat.type) {
        case 0:  // Matte
            return absWiZ * M_1_PI_F;

        case 10: // Subsurface approximation
            if (!any(sppm_material_albedo_rgb(mat, uv, textures) > 0.0f)) return 0.0f;
            return absWiZ * M_1_PI_F;

        case 11: { // DiffuseTransmission
            float3 reflectance = sppm_material_albedo_rgb(mat, uv, textures);
            float3 transmittance = sppm_material_transmission_rgb(mat, uv, textures);
            float pr = max(reflectance.x, max(reflectance.y, reflectance.z));
            float pt = max(transmittance.x, max(transmittance.y, transmittance.z));
            float total = pr + pt;
            if (total <= 1e-7f) return 0.0f;
            float lobeProbability = (wo.z * wi.z >= 0.0f) ? (pr / total) : (pt / total);
            return lobeProbability * absWiZ * M_1_PI_F;
        }

        case 4:
        case 7:
            // The SPPM evaluator uses a diffuse base plus rough dielectric coat.
            // Use the diffuse directional density as the stable one-sample MIS proxy.
            return absWiZ * M_1_PI_F;

        case 6: { // Hair
            float h = clamp(-1.0f + 2.0f * uv.y, -1.0f, 1.0f);
            float eta = mat.hairEta > 0.1f ? mat.hairEta : 1.55f;
            float beta_m = max(0.01f, mat.betaM);
            float beta_n = max(0.01f, mat.betaN);
            float alpha = mat.alpha * (M_PI_F / 180.0f);
            return hair_bsdf_pdf(wo, wi, h, eta, mat.sigmaA, beta_m, beta_n, alpha);
        }

        case 12: { // Measured BSDF
            int brdfIdx = mat.albedoTexIndex;
            if (brdfIdx >= 0 && measuredBRDFData != nullptr) {
                GPU_MeasuredBRDF brdf = load_measured_brdf_header(brdfIdx, measuredBRDFData);
                return measured_brdf_pdf(wo, wi, brdf, measuredBRDFData);
            }
            return absWiZ * M_1_PI_F;
        }

        case 3:
        case 8: { // Rough conductor / coated conductor proxy
            float3 wh = normalize(wo + wi);
            if (!all(isfinite(wh)) || length_squared(wh) <= 0.0f) return 0.0f;
            if (wh.z < 0.0f) wh = -wh;
            float denom = 4.0f * max(abs(dot(wo, wh)), 1e-6f);
            float ax = max(0.001f, mat.roughness.x);
            float ay = max(0.001f, mat.roughness.y);
            float pdf = trowbridge_reitz_visible_wm_pdf(wo, wh, ax, ay) / denom;
            return (isfinite(pdf) && pdf > 0.0f) ? pdf : 0.0f;
        }

        default:
            return 0.0f;
    }
}

// Returns true if material is specular for SPPM (photons bounce, not accumulate).
// Rough conductors are treated as diffuse-like so they receive photon contributions.
inline bool is_specular_material(int matType) {
    return matType == 1 || matType == 2 || matType == 5;
}
inline bool is_specular_material_sppm(GPU_Material mat) {
    if (mat.type == 1 || mat.type == 2 || mat.type == 5) return true; // mirror, glass, thinDielectric
    if (mat.type == 3 || mat.type == 8) {
        // Conductor/CoatedConductor: specular only if very smooth
        return max(mat.roughness.x, mat.roughness.y) < 0.01f;
    }
    return false;
}

// Returns true if material is diffuse-like (photons should accumulate at visible points)
inline bool is_diffuse_material(int matType) {
    return matType == 0 || matType == 4 || matType == 6 || matType == 7
        || matType == 10 || matType == 11 || matType == 12;
}
inline bool is_diffuse_material_sppm(GPU_Material mat) {
    if (mat.type == 0 || mat.type == 4 || mat.type == 6 || mat.type == 7
        || mat.type == 10 || mat.type == 11 || mat.type == 12) return true;
    return false;
}

inline bool is_connectible_material_sppm(GPU_Material mat) {
    return !is_specular_material_sppm(mat);
}

inline bool should_store_visible_point_sppm(GPU_Material mat, uint depth, uint effectiveMaxDepth) {
    // PBRT SPPM stores visible points at diffuse vertices, or at a glossy/non-specular
    // endpoint only when the camera path reaches maxDepth.
    return is_diffuse_material_sppm(mat) ||
           (is_connectible_material_sppm(mat) && depth + 1u >= effectiveMaxDepth);
}

// Sample a BSDF direction for photon scattering.
// Returns sampled direction in local frame, sets pdf and spectral f*cos/pdf.
// For specular materials, returns exact reflection/refraction.
inline float3 sample_bsdf_for_photon(GPU_Material mat, float3 wo, float2 uv,
                                      float4 lambda, device const float *rgb2specData,
                                      device const float *measuredBRDFData,
                                      thread float4 &f_over_pdf, thread float &pdf,
                                      thread bool &isSpecular,
                                      thread RNG *rng,
                                      array<texture2d<float>, 119> textures) {
    float3 albedoRGB = sppm_material_albedo_rgb(mat, uv, textures);
    float4 albedo = sample_rgb_spectrum_runtime(albedoRGB, lambda, rgb2specData);

    isSpecular = false;

    switch (mat.type) {
        case 0: { // Matte
            // Cosine-weighted hemisphere sampling
            float u1 = rand_float(rng);
            float u2 = rand_float(rng);
            float r = sqrt(u1);
            float phi = 2.0f * M_PI_F * u2;
            float3 wi = float3(r * cos(phi), r * sin(phi), sqrt(max(0.0f, 1.0f - u1)));
            pdf = abs(wi.z) * M_1_PI_F;
            f_over_pdf = albedo; // (albedo/pi * |cos|) / (|cos|/pi) = albedo
            return wi;
        }

        case 10: { // Subsurface — layered random-walk approximation
            float etaMaterial = max(mat.eta.x, 1e-4f);
            float coatThickness = max(0.02f, mat.betaM);
            float coatG = clamp(mat.betaN, -0.95f, 0.95f);
            int coatMaxDepth = max(4, int(round(mat.hairEta)));
            int coatNSamples = max(2, int(round(mat.alpha)));
            float4 transportAlb = sample_rgb_spectrum_runtime(
                clamp(mat.sigmaA, float3(0.0f), float3(0.999f)), lambda, rgb2specData);
            float3 wi = float3(0.0f);
            float4 f_eval = layered_bxdf_sample_f_spectral(
                wo, &wi, &pdf, coatThickness, transportAlb, coatG, coatMaxDepth, coatNSamples,
                etaMaterial, albedo, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y), rng);
            if (pdf <= 1e-8f || wi.z == 0.0f) {
                pdf = 0.0f;
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }
            isSpecular = false;
            f_over_pdf = f_eval * (abs(wi.z) / max(pdf, 1e-8f));
            return normalize(wi);
        }

        case 11: { // DiffuseTransmission
            float3 transmissionRGB = sppm_material_transmission_rgb(mat, uv, textures);
            float4 transmission = sample_rgb_spectrum_runtime(transmissionRGB, lambda, rgb2specData);
            float reflectEnergy = max(albedoRGB.x, max(albedoRGB.y, albedoRGB.z));
            float transmitEnergy = max(transmissionRGB.x, max(transmissionRGB.y, transmissionRGB.z));
            float totalEnergy = reflectEnergy + transmitEnergy;
            if (totalEnergy <= 1e-8f) {
                pdf = 0.0f;
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }

            float reflectProb = reflectEnergy / totalEnergy;
            float u1 = rand_float(rng);
            float u2 = rand_float(rng);
            float r = sqrt(u1);
            float phi = 2.0f * M_PI_F * u2;
            float z = sqrt(max(0.0f, 1.0f - u1));
            float3 wi = float3(r * cos(phi), r * sin(phi), z);

            if (rand_float(rng) >= reflectProb) {
                wi.z = -wi.z;
                pdf = (1.0f - reflectProb) * abs(wi.z) * M_1_PI_F;
                f_over_pdf = transmission / max(1.0f - reflectProb, 1e-8f);
            } else {
                pdf = reflectProb * abs(wi.z) * M_1_PI_F;
                f_over_pdf = albedo / max(reflectProb, 1e-8f);
            }
            return wi;
        }

        case 1: { // Mirror
            isSpecular = true;
            float3 wi = float3(-wo.x, -wo.y, wo.z);
            pdf = 1.0f;
            f_over_pdf = albedo; // perfect mirror
            return wi;
        }

        case 2: { // Glass/Dielectric
            float etaMaterial = max(mat.eta.x, 1e-4f);
            float alphax = max(0.001f, mat.roughness.x);
            float alphay = max(0.001f, mat.roughness.y);
            float3 kr = max(mat.k, float3(0.0f));
            float3 kt = albedoRGB;
            float4 krSpectral = sample_rgb_unbounded_spectrum_runtime(kr, lambda, rgb2specData);
            float4 ktSpectral = sample_rgb_unbounded_spectrum_runtime(kt, lambda, rgb2specData);
            bool effectivelySmooth = (etaMaterial == 1.0f) || (max(mat.roughness.x, mat.roughness.y) < 1e-3f);

            if (effectivelySmooth) {
                isSpecular = true;
                float R = fresnel_dielectric(wo.z, 1.0f, etaMaterial);
                float T = 1.0f - R;
                float pr = has_spectrum_energy(kr) ? R : 0.0f;
                float pt = has_spectrum_energy(kt) ? T : 0.0f;
                float sum = pr + pt;
                if (sum <= 1e-7f) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }

                if (rand_float(rng) < (pr / sum)) {
                    float3 wi = float3(-wo.x, -wo.y, wo.z);
                    pdf = pr / sum;
                    f_over_pdf = krSpectral * (R * sum / max(pr, 1e-8f));
                    return wi;
                }

                float etaRefract = etaMaterial;
                float3 nRefract = float3(0.0f, 0.0f, 1.0f);
                float cosThetaI = dot(nRefract, wo);
                if (cosThetaI < 0.0f) {
                    etaRefract = 1.0f / etaRefract;
                    cosThetaI = -cosThetaI;
                    nRefract = -nRefract;
                }
                float sin2ThetaI = max(0.0f, 1.0f - cosThetaI * cosThetaI);
                float sin2ThetaT = sin2ThetaI / max(1e-8f, etaRefract * etaRefract);
                if (sin2ThetaT >= 1.0f) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }

                float cosThetaT = sqrt(max(0.0f, 1.0f - sin2ThetaT));
                float3 wi = -wo / etaRefract + (cosThetaI / etaRefract - cosThetaT) * nRefract;
                if (wi.x == 0.0f && wi.y == 0.0f && wi.z == 0.0f) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }
                wi = normalize(wi);
                pdf = pt / sum;
                f_over_pdf = ktSpectral * (T * sum / max(pt, 1e-8f)) / max(1e-8f, etaRefract * etaRefract);
                return wi;
            }

            float uc = rand_float(rng);
            float u1 = rand_float(rng);
            float u2 = rand_float(rng);
            float3 wm = sample_trowbridge_reitz_visible_normal(wo, alphax, alphay, u1, u2);
            if (wo.z * wm.z < 0.0f) wm = -wm;
            float R = fresnel_dielectric(dot(wo, wm), 1.0f, etaMaterial);
            float T = 1.0f - R;
            float pr = has_spectrum_energy(kr) ? R : 0.0f;
            float pt = has_spectrum_energy(kt) ? T : 0.0f;
            float sum = pr + pt;
            if (sum <= 1e-7f) {
                pdf = 0.0f;
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }

            float3 wi;
            if (uc < (pr / sum)) {
                wi = -wo + 2.0f * dot(wo, wm) * wm;
                if (wo.z * wi.z <= 0.0f) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }
            } else {
                float etaRefract = etaMaterial;
                float3 nRefract = wm;
                float cosThetaI = dot(nRefract, wo);
                if (cosThetaI < 0.0f) {
                    etaRefract = 1.0f / etaRefract;
                    cosThetaI = -cosThetaI;
                    nRefract = -nRefract;
                }
                float sin2ThetaI = max(0.0f, 1.0f - cosThetaI * cosThetaI);
                float sin2ThetaT = sin2ThetaI / max(1e-8f, etaRefract * etaRefract);
                if (sin2ThetaT >= 1.0f) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }

                float cosThetaT = sqrt(max(0.0f, 1.0f - sin2ThetaT));
                wi = -wo / etaRefract + (cosThetaI / etaRefract - cosThetaT) * nRefract;
                if (wi.x == 0.0f && wi.y == 0.0f && wi.z == 0.0f) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }
                wi = normalize(wi);
                if (wo.z * wi.z >= 0.0f || wi.z == 0.0f) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }
            }

            float3 fEval = float3(0.0f);
            if (!eval_rough_dielectric_f_pdf(
                    wo, wi, etaMaterial, alphax, alphay, kr, kt,
                    BXDF_REFLECTION_FLAG | BXDF_TRANSMISSION_FLAG, fEval, pdf)) {
                pdf = 0.0f;
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }

            isSpecular = false;
            float3 fOverPdfRGB = fEval * (abs(wi.z) / max(pdf, 1e-8f));
            f_over_pdf = sample_rgb_unbounded_spectrum_runtime(max(fOverPdfRGB, float3(0.0f)), lambda, rgb2specData);
            return wi;
        }

        case 5: { // ThinDielectric
            isSpecular = true;
            float etaRatio = mat.eta.x;
            float cosI = abs(wo.z);
            float Rs = ((etaRatio * cosI) - 1.0f) / ((etaRatio * cosI) + 1.0f);
            float Rp = (cosI - etaRatio) / (cosI + etaRatio);
            float Fr = 0.5f * (Rs * Rs + Rp * Rp);
            if (rand_float(rng) < Fr) {
                float3 wi = float3(-wo.x, -wo.y, wo.z);
                pdf = 1.0f;
                f_over_pdf = float4(1.0f);
                return wi;
            } else {
                float3 wi = -wo; // pass through
                pdf = 1.0f;
                f_over_pdf = float4(1.0f);
                return wi;
            }
        }

        case 3: { // Metal/Conductor — specular GGX
            isSpecular = true;
            if (max(mat.roughness.x, mat.roughness.y) < 1e-3f) {
                float3 wi = float3(-wo.x, -wo.y, wo.z);
                pdf = 1.0f;
                f_over_pdf = fresnel_conductor_spectral(abs(wo.z), mat.eta, mat.k, lambda, rgb2specData);
                return wi;
            }
            float ax = max(0.001f, mat.roughness.x);
            float ay = max(0.001f, mat.roughness.y);
            // Sample GGX visible normal (simplified)
            float u1 = rand_float(rng);
            float u2 = rand_float(rng);
            float3 wh = sample_trowbridge_reitz_visible_normal(wo, ax, ay, u1, u2);
            if (dot(wh, wo) < 0.0f) wh = -wh;
            float3 wi = 2.0f * dot(wo, wh) * wh - wo;
            if (wi.z <= 0.0f) {
                pdf = 0.0f;
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }
            float cosWoH = abs(dot(wo, wh));
            float4 F = fresnel_conductor_spectral(cosWoH, mat.eta, mat.k, lambda, rgb2specData);
            float D = trowbridge_reitz_D(wh, ax, ay);
            float G = trowbridge_reitz_G(wo, wi, ax, ay);
            float pdfWm = trowbridge_reitz_visible_wm_pdf(wo, wh, ax, ay);
            pdf = pdfWm / max(4.0f * abs(dot(wo, wh)), 1e-6f);
            if (pdf <= 1e-8f || !isfinite(pdf)) {
                pdf = 0.0f;
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }
            float denom = 4.0f * abs(wi.z) * abs(wo.z);
            if (denom <= 1e-8f) {
                pdf = 0.0f;
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }
            float4 fEval = F * D * G / denom;
            f_over_pdf = fEval * (abs(wi.z) / pdf);
            return wi;
        }

        case 8: { // CoatedConductor
            float coatThickness = max(0.0f, mat.betaM);
            float coatG = clamp(mat.betaN, -1.0f, 1.0f);
            int coatMaxDepth = max(1, int(round(mat.hairEta)));
            int coatNSamples = max(1, int(round(mat.alpha)));
            float etaMaterial = max(mat.eta.x, 1e-4f);
            float3 conductorEta = mat.albedo;
            float3 conductorK = mat.k;
            float condAlphax = max(0.001f, mat.emission.x);
            float condAlphay = max(0.001f, mat.emission.y);
            float3 wi = float3(0.0f);
            float3 f_layered = layered_bxdf_sample_f_conductor(
                wo, &wi, &pdf, coatThickness, clamp(mat.sigmaA, float3(0.0f), float3(1.0f)), coatG,
                coatMaxDepth, coatNSamples, etaMaterial, conductorEta, conductorK,
                condAlphax, condAlphay, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y), rng);
            if (pdf <= 1e-8f || wi.z == 0.0f) {
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }
            isSpecular = false;
            float3 f_over_pdf_rgb = f_layered * (abs(wi.z) / pdf);
            f_over_pdf = sample_rgb_unbounded_spectrum_runtime(max(f_over_pdf_rgb, float3(0.0f)), lambda, rgb2specData);
            return normalize(wi);
        }

        case 4:
        case 7: { // Plastic / CoatedDiffuse — sample diffuse base or rough dielectric coat
            float etaMaterial = max(mat.eta.x, 1e-4f);
            float branchProb = clamp(fresnel_dielectric(abs(wo.z), 1.0f, etaMaterial), 0.0f, 1.0f);
            float uBranch = rand_float(rng);

            if (uBranch < branchProb) {
                isSpecular = true;
                float u1 = rand_float(rng);
                float u2 = rand_float(rng);
                float3 wh = sample_trowbridge_reitz_visible_normal(
                    wo, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y), u1, u2);
                if (wo.z * wh.z < 0.0f) wh = -wh;

                float3 wi = -wo + 2.0f * dot(wo, wh) * wh;
                if (wo.z * wi.z <= 0.0f) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }

                float specPdfWm = trowbridge_reitz_visible_wm_pdf(
                    wo, wh, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y));
                float specPdf = specPdfWm / (4.0f * max(abs(dot(wo, wh)), 1e-6f));
                if (!(specPdf > 1e-8f) || !isfinite(specPdf)) {
                    pdf = 0.0f;
                    f_over_pdf = float4(0.0f);
                    return float3(0.0f, 0.0f, 1.0f);
                }

                float denom = 4.0f * abs(wi.z) * abs(wo.z);
                float4 f_eval = float4(0.0f);
                if (denom > 1e-6f) {
                    float F_spec = fresnel_dielectric(abs(dot(wi, wh)), 1.0f, etaMaterial);
                    float D_spec = trowbridge_reitz_D(wh, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y));
                    float G_spec = trowbridge_reitz_G(wo, wi, max(0.001f, mat.roughness.x), max(0.001f, mat.roughness.y));
                    float4 specularColor = (mat.type == 7)
                        ? float4(1.0f)
                        : sample_rgb_unbounded_spectrum_runtime(max(mat.k, float3(0.0f)), lambda, rgb2specData);
                    f_eval = specularColor * (F_spec * D_spec * G_spec / denom);
                }

                pdf = branchProb * specPdf;
                f_over_pdf = f_eval * (abs(wi.z) / max(pdf, 1e-8f));
                return normalize(wi);
            }

            float u1 = rand_float(rng);
            float u2 = rand_float(rng);
            float r = sqrt(u1);
            float phiAngle = 2.0f * M_PI_F * u2;
            float3 wi = float3(r * cos(phiAngle), r * sin(phiAngle), sqrt(max(0.0f, 1.0f - u1)));
            pdf = (1.0f - branchProb) * abs(wi.z) * M_1_PI_F;
            float F_i = fresnel_dielectric(abs(wi.z), 1.0f, etaMaterial);
            float F_o = fresnel_dielectric(abs(wo.z), 1.0f, etaMaterial);
            float4 f_eval = albedo * ((1.0f - F_i) * (1.0f - F_o) * M_1_PI_F);
            f_over_pdf = f_eval * (abs(wi.z) / max(pdf, 1e-8f));
            return wi;
        }

        case 6: { // Hair
            float h = clamp(-1.0f + 2.0f * uv.y, -1.0f, 1.0f);
            float eta = mat.hairEta > 0.1f ? mat.hairEta : 1.55f;
            float beta_m = max(0.01f, mat.betaM);
            float beta_n = max(0.01f, mat.betaN);
            float alpha = mat.alpha * (M_PI_F / 180.0f);

            float sinTheta_o = clamp(wo.x, -1.0f, 1.0f);
            float cosTheta_o = sqrt(max(0.0f, 1.0f - sqr(sinTheta_o)));
            float phi_o = atan2(wo.z, wo.y);
            float gamma_o = asin(h);

            HairApPDF apPdf = CalcApPDF(cosTheta_o, eta, h, mat.sigmaA);
            float rndLobe = rand_float(rng);
            int p = 3;
            float cdf = 0.0f;
            for (int i = 0; i < 4; ++i) {
                cdf += max(0.0f, apPdf.pdf[i]);
                if (rndLobe < cdf) { p = i; break; }
            }

            float v_hair[4], s_hair;
            float sin2kAlpha[3], cos2kAlpha[3];
            hair_scattering_params(beta_m, beta_n, alpha, v_hair, s_hair, sin2kAlpha, cos2kAlpha);

            float sinThetap_o, cosThetap_o;
            hair_scaled_theta_o(p, sinTheta_o, cosTheta_o, sin2kAlpha, cos2kAlpha, sinThetap_o, cosThetap_o);

            float uTheta = rand_float(rng);
            float uPhi = rand_float(rng);
            float cosTheta = 1.0f + v_hair[p] * log(max(uTheta, 1e-5f) + (1.0f - uTheta) * exp(-2.0f / max(v_hair[p], 1e-5f)));
            cosTheta = clamp(cosTheta, -1.0f, 1.0f);
            float sinTheta = sqrt(max(0.0f, 1.0f - sqr(cosTheta)));
            float cosPhi = cos(2.0f * M_PI_F * uPhi);
            float sinTheta_i = clamp(-cosTheta * sinThetap_o + sinTheta * cosPhi * cosThetap_o, -0.9999f, 0.9999f);
            float cosTheta_i = sqrt(max(0.0f, 1.0f - sqr(sinTheta_i)));

            float etap = sqrt(max(1e-5f, sqr(eta) - sqr(sinTheta_o))) / max(cosTheta_o, 1e-5f);
            float sinGamma_t = h / max(etap, 1e-5f);
            float gamma_t = asin(clamp(sinGamma_t, -1.0f, 1.0f));
            float rndTrim = rand_float(rng);
            float dphi = (p < 3)
                ? (Phi(p, gamma_o, gamma_t) + SampleTrimmedLogistic(rndTrim, s_hair, -M_PI_F, M_PI_F))
                : (2.0f * M_PI_F * rndTrim);
            float phi_i = phi_o + dphi;

            float3 wi = float3(sinTheta_i, cosTheta_i * cos(phi_i), cosTheta_i * sin(phi_i));
            float3 f_hair = hair_f_eval(wo, wi, h, eta, mat.sigmaA, beta_m, beta_n, alpha);
            float pdfHair = hair_bsdf_pdf(wo, wi, h, eta, mat.sigmaA, beta_m, beta_n, alpha);
            pdf = max(pdfHair, 0.0f);
            if (pdf <= 1e-8f || !(f_hair.x > 0.0f || f_hair.y > 0.0f || f_hair.z > 0.0f)) {
                f_over_pdf = float4(0.0f);
                return float3(0.0f, 0.0f, 1.0f);
            }

            float3 f_over_pdf_rgb = f_hair * (abs(wi.z) / pdf);
            f_over_pdf = sample_rgb_unbounded_spectrum_runtime(max(f_over_pdf_rgb, float3(0.0f)), lambda, rgb2specData);
            return wi;
        }

        case 12: { // Measured BRDF
            int brdfIdx = mat.albedoTexIndex;
            if (brdfIdx >= 0 && measuredBRDFData != nullptr) {
                GPU_MeasuredBRDF brdf = load_measured_brdf_header(brdfIdx, measuredBRDFData);
                float2 u_bsdf = float2(rand_float(rng), rand_float(rng));
                MeasuredBRDFSample bsdf_sample = measured_brdf_sample(
                    wo, u_bsdf, brdf, measuredBRDFData, lambda, rgb2specData);
                if (bsdf_sample.pdf > 1e-8f && any(bsdf_sample.f > float4(0.0f))) {
                    pdf = bsdf_sample.pdf;
                    f_over_pdf = max(bsdf_sample.f * (abs(bsdf_sample.wi.z) / pdf), float4(0.0f));
                    return bsdf_sample.wi;
                }
            }
            float u1 = rand_float(rng);
            float u2 = rand_float(rng);
            float r = sqrt(u1);
            float phiAngle = 2.0f * M_PI_F * u2;
            float3 wi = float3(r * cos(phiAngle), r * sin(phiAngle), sqrt(max(0.0f, 1.0f - u1)));
            pdf = abs(wi.z) * M_1_PI_F;
            f_over_pdf = albedo;
            return wi;
        }

        default: { // unknown — diffuse fallback
            float u1 = rand_float(rng);
            float u2 = rand_float(rng);
            float r = sqrt(u1);
            float phiAngle = 2.0f * M_PI_F * u2;
            float3 wi = float3(r * cos(phiAngle), r * sin(phiAngle), sqrt(max(0.0f, 1.0f - u1)));
            pdf = abs(wi.z) * M_1_PI_F;
            f_over_pdf = albedo;
            return wi;
        }
    }
}

inline float sample_grid_medium_density(
    GPU_Medium medium,
    float3 uvw,
    array<texture3d<float>, 8> mediumTextures
) {
    return sample_medium_texture(medium.densityTexIndex, uvw, mediumTextures).r * medium.scale;
}

inline bool sppm_sample_grid_medium_event(
    float3 origin,
    float3 direction,
    float tMax,
    GPU_Medium medium,
    float4 sigma_t_spectral,
    float4 lambda,
    device const float *rgb2specData,
    thread RNG *rng,
    thread float &scatterT,
    thread float4 &Tr_ratio_spectral,
    thread float4 &scatterSigmaS,
    thread float4 &scatterSigmaT,
    device const float *majorantGridData,
    array<texture3d<float>, 8> mediumTextures
) {
    Tr_ratio_spectral = float4(1.0f);
    scatterT = tMax;
    scatterSigmaS = float4(0.0f);
    scatterSigmaT = float4(0.0f);

    float3 sigma_t_base = max(medium.sigma_a + medium.sigma_s, float3(0.0f));
    float sigma_t_rgb_max = max(sigma_t_base.x, max(sigma_t_base.y, sigma_t_base.z));
    float sigma_t_packet_max = spectrum_max_component(sigma_t_spectral);
    float sigma_t_sample_maj = max(0.0f, sigma_t_spectral[0]);
    float majorantSpectralScale = 0.0f;
    float globalMajorant = 0.0f;
    if (medium.type == 2) {
        sigma_t_rgb_max = max(medium.maxDensity, 1e-8f);
        sigma_t_packet_max = sigma_t_rgb_max;
        majorantSpectralScale = 1.0f;
        globalMajorant = medium.maxDensity;
    } else {
        majorantSpectralScale = (sigma_t_rgb_max > 1e-8f) ? (sigma_t_sample_maj / sigma_t_rgb_max) : 0.0f;
        globalMajorant = medium.maxDensity * sigma_t_sample_maj;
    }
    if (max(sigma_t_sample_maj, sigma_t_packet_max) <= 1e-8f || sigma_t_rgb_max <= 1e-8f) {
        return false;
    }

    if (globalMajorant <= 1e-8f) {
        return false;
    }

    float3 oMed = (medium.worldToMedium * float4(origin, 1.0f)).xyz;
    float3 dMed = (medium.worldToMedium * float4(direction, 0.0f)).xyz;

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
        } else if (oMed[ax] < 0.0f || oMed[ax] > 1.0f) {
            return false;
        }
    }
    tMaxClip = min(tMaxClip, tMax);
    if (tMin >= tMaxClip) {
        return false;
    }

    int3 mRes = medium.majorantRes;
    bool hasMajorantGrid = (majorantGridData != nullptr
        && medium.majorantGridBufferOffset >= 0
        && mRes.x > 0 && mRes.y > 0 && mRes.z > 0);
    int majOffset4 = medium.majorantGridBufferOffset / 4;

    if (hasMajorantGrid) {
        float3 fRes = float3(mRes);
        float3 pEntry = oMed + dMed * tMin;
        int3 voxel = clamp(int3(pEntry * fRes), int3(0), mRes - 1);
        int3 step = int3(sign(dMed));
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
        for (int ddaIter = 0; ddaIter < 2048; ddaIter++) {
            if (any(voxel < int3(0)) || any(voxel >= mRes)) break;

            float tSegEnd = min(min(tNext.x, min(tNext.y, tNext.z)), tMaxClip);
            if (tSegEnd <= tSegStart) {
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

            float localMajorant = majorantGridData[majOffset4 + voxel.x + mRes.x * (voxel.y + mRes.y * voxel.z)] * majorantSpectralScale;
            if (localMajorant > 1e-8f) {
                float t = tSegStart;
                while (true) {
                    t += -log(max(1e-8f, 1.0f - rand_float(rng))) / localMajorant;
                    if (t >= tSegEnd || t >= tMax) break;

                    float3 pWorld = origin + direction * t;
                    float3 uvw = (medium.worldToMedium * float4(pWorld, 1.0f)).xyz;
                    float4 sigma_s_local_spectral;
                    float4 sigma_t_local_spectral;
                    if (medium.type == 2) {
                        float4 sigma_a_local_spectral = sample_medium_sigma_a_spectral(medium, uvw, lambda, rgb2specData,
                                                                                       mediumTextures);
                        sigma_s_local_spectral = sample_medium_sigma_s_spectral(medium, uvw, lambda, rgb2specData,
                                                                                mediumTextures);
                        sigma_t_local_spectral = sigma_a_local_spectral + sigma_s_local_spectral;
                    } else {
                        float density = sample_grid_medium_density(medium, uvw, mediumTextures);
                        sigma_t_local_spectral = sigma_t_spectral * density;
                        sigma_s_local_spectral = sample_rgb_unbounded_spectrum_runtime(max(medium.sigma_s, float3(0.0f)), lambda, rgb2specData) * density;
                    }
                    float p_real = clamp(sigma_t_local_spectral[0] / max(localMajorant, 1e-8f), 0.0f, 1.0f);

                    if (rand_float(rng) < p_real) {
                        scatterT = t;
                        scatterSigmaS = sigma_s_local_spectral;
                        scatterSigmaT = sigma_t_local_spectral;
                        return true;
                    }
                    Tr_ratio_spectral *= max(float4(0.0f), 1.0f - sigma_t_local_spectral / localMajorant);
                }
            }

            tSegStart = tSegEnd;
            if (tNext.x <= tNext.y && tNext.x <= tNext.z) {
                voxel.x += step.x; tNext.x += tDelta.x;
            } else if (tNext.y <= tNext.z) {
                voxel.y += step.y; tNext.y += tDelta.y;
            } else {
                voxel.z += step.z; tNext.z += tDelta.z;
            }
        }
        return false;
    }

    float t = tMin;
    while (true) {
        t += -log(max(1e-8f, 1.0f - rand_float(rng))) / globalMajorant;
        if (t >= tMax) break;
        float3 pWorld = origin + direction * t;
        float3 uvw = (medium.worldToMedium * float4(pWorld, 1.0f)).xyz;
        float4 sigma_s_local_spectral;
        float4 sigma_t_local_spectral;
        if (medium.type == 2) {
            float4 sigma_a_local_spectral = sample_medium_sigma_a_spectral(medium, uvw, lambda, rgb2specData,
                                                                           mediumTextures);
            sigma_s_local_spectral = sample_medium_sigma_s_spectral(medium, uvw, lambda, rgb2specData,
                                                                    mediumTextures);
            sigma_t_local_spectral = sigma_a_local_spectral + sigma_s_local_spectral;
        } else {
            float density = sample_grid_medium_density(medium, uvw, mediumTextures);
            sigma_t_local_spectral = sigma_t_spectral * density;
            sigma_s_local_spectral = sample_rgb_unbounded_spectrum_runtime(max(medium.sigma_s, float3(0.0f)), lambda, rgb2specData) * density;
        }
        float p_real = clamp(sigma_t_local_spectral[0] / max(globalMajorant, 1e-8f), 0.0f, 1.0f);
        if (rand_float(rng) < p_real) {
            scatterT = t;
            scatterSigmaS = sigma_s_local_spectral;
            scatterSigmaT = sigma_t_local_spectral;
            return true;
        }
        Tr_ratio_spectral *= max(float4(0.0f), 1.0f - sigma_t_local_spectral / globalMajorant);
    }
    return false;
}

// Kernel 1: Camera pass — trace camera rays, follow specular bounces,
// store visible point at first diffuse hit.
kernel void sppm_generate_visible_points(
    device GPU_SPPMVisiblePoint *visiblePoints  [[buffer(0)]],
    device GPU_FilmPixel *pixels                [[buffer(1)]],
    constant uint2 &resolution                  [[buffer(2)]],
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
    if (id.x >= resolution.x || id.y >= resolution.y) return;
    uint pixelIndex = id.y * resolution.x + id.x;
    bool bdptCameraContinuation = (maxDepth & 0x80000000u) != 0u;
    uint effectiveMaxDepth = maxDepth & 0x7fffffffu;
    uint pixelCount = resolution.x * resolution.y;

    uint vpSlots = bdptCameraContinuation ? max(1u, effectiveMaxDepth) : 1u;
    for (uint slot = 0u; slot < vpSlots; ++slot) {
        uint initIndex = pixelIndex + slot * pixelCount;
        // Initialize visible point as invalid
        visiblePoints[initIndex].valid = 0;
        visiblePoints[initIndex].M = 0.0f;
        visiblePoints[initIndex].phi_x = 0.0f;
        visiblePoints[initIndex].phi_y = 0.0f;
        visiblePoints[initIndex].phi_z = 0.0f;
        visiblePoints[initIndex].phi_w = 0.0f;
        visiblePoints[initIndex].mediumIndex = -1;
        visiblePoints[initIndex].cameraPdfFwd = 0.0f;
        visiblePoints[initIndex].cameraPdfRev = 0.0f;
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
        bdptWavelengthBase = rand_float(&rng);
    }

    // Generate camera ray
    float2 jitter = ((camera.renderOptions & GPU_RENDER_OPTION_DISABLE_PIXEL_JITTER) != 0u)
        ? float2(0.0f)
        : float2(rand_float(&rng) - 0.5f, rand_float(&rng) - 0.5f);
    float2 pRaster = float2(id.x + camera.rasterOffset.x,
                            id.y + camera.rasterOffset.y) + 0.5f + jitter;

    float3 originCamera = float3(0.0f);
    float3 dirCamera;

    if (camera.type == 0) {
        float4 pCamera = camera.rasterToCamera * float4(pRaster.x, pRaster.y, 0.0f, 1.0f);
        pCamera /= pCamera.w;
        dirCamera = normalize(pCamera.xyz);
        if (camera.lensRadius > 0.0f) {
            float2 uLens = float2(rand_float(&rng), rand_float(&rng));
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

    float4 throughput = float4(1.0f);
    float cameraPdfFwd = 0.0f;
    float cameraPdfRev = 0.0f;
    float pendingCameraPdfDir = 0.0f;
    float3 previousCameraVertexP = origin;
    float3 previousCameraVertexN = float3(0.0f);
    bool previousCameraVertexOnSurface = false;
    uint previousCameraVisiblePointIndex = 0xffffffffu;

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
                        float b_w = 1.0f - bary.x - bary.y;
                        float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                        float alphaVal = sample_texture_wrap(textures[mat.alphaTexIndex], texture_uv_transform(hitUV, mat.alphaTexTransform), mat.alphaWrapMode).x;
                        if (alphaVal < 0.5f) continue;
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
            float3 sigma_a = max(medium.sigma_a, float3(0.0f));
            float3 sigma_s = max(medium.sigma_s, float3(0.0f));
            float3 sigma_t = sigma_a + sigma_s;
            float4 sigma_a_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_a, wav.lambda, rgb2specData);
            float4 sigma_s_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_s, wav.lambda, rgb2specData);
            float4 sigma_t_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_t, wav.lambda, rgb2specData);
            if (medium.type == 1 || medium.type == 2) {
                float tMedium = surfaceDist;
                float4 Tr_ratio_spectral;
                float4 scatterSigmaS;
                float4 scatterSigmaT;
                if (sppm_sample_grid_medium_event(
                        origin, direction, surfaceDist, medium, sigma_t_spectral, wav.lambda, rgb2specData, &rng,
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
                        float3 outputRGB = clamp_max_component(sensor_rgb_to_output_rgb(sensorRGB, rgb2specData), rgb2specData);
                        if (!isnan(outputRGB.x) && !isnan(outputRGB.y) && !isnan(outputRGB.z) &&
                            !isinf(outputRGB.x) && !isinf(outputRGB.y) && !isinf(outputRGB.z)) {
                            pixels[pixelIndex].color += float4(outputRGB, 0.0f);
                        }
                    }
                    throughput *= Tr_ratio_spectral * (scatterSigmaS / max(scatterSigmaT, float4(1e-8f)));

                    uint vpIndex = bdptCameraContinuation ? (pixelIndex + depth * pixelCount) : pixelIndex;
                    visiblePoints[vpIndex].position = scatterP;
                    visiblePoints[vpIndex].normal = -direction;
                    visiblePoints[vpIndex].wo = float3(0.0f);
                    visiblePoints[vpIndex].materialIndex = -1;
                    visiblePoints[vpIndex].mediumIndex = currentMediumIndex;
                    visiblePoints[vpIndex].valid = 1;
                    visiblePoints[vpIndex].uv = float2(0.0f);
                    visiblePoints[vpIndex].throughput = throughput;
                    visiblePoints[vpIndex].lambda = wav;
                    float distPrev2 = distance_squared(scatterP, previousCameraVertexP);
                    cameraPdfFwd = (pendingCameraPdfDir > 0.0f) ? (pendingCameraPdfDir / max(distPrev2, 1e-8f)) : 0.0f;
                    cameraPdfRev = 0.0f;
                    visiblePoints[vpIndex].cameraPdfFwd = cameraPdfFwd;
                    visiblePoints[vpIndex].cameraPdfRev = cameraPdfRev;
                    visiblePoints[vpIndex].cameraDepth = depth + 1u;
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
                            float3 outputRGB = clamp_max_component(sensor_rgb_to_output_rgb(sensorRGB, rgb2specData), rgb2specData);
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

                        uint vpIndex = bdptCameraContinuation ? (pixelIndex + depth * pixelCount) : pixelIndex;
                        visiblePoints[vpIndex].position = scatterP;
                        visiblePoints[vpIndex].normal = -direction;
                        visiblePoints[vpIndex].wo = float3(0.0f);
                        visiblePoints[vpIndex].materialIndex = -1;
                        visiblePoints[vpIndex].mediumIndex = currentMediumIndex;
                        visiblePoints[vpIndex].valid = 1;
                        visiblePoints[vpIndex].uv = float2(0.0f);
                        visiblePoints[vpIndex].throughput = throughput;
                        visiblePoints[vpIndex].lambda = wav;
                        float distPrev2 = distance_squared(scatterP, previousCameraVertexP);
                        cameraPdfFwd = (pendingCameraPdfDir > 0.0f) ? (pendingCameraPdfDir / max(distPrev2, 1e-8f)) : 0.0f;
                        cameraPdfRev = 0.0f;
                        visiblePoints[vpIndex].cameraPdfFwd = cameraPdfFwd;
                        visiblePoints[vpIndex].cameraPdfRev = cameraPdfRev;
                        visiblePoints[vpIndex].cameraDepth = depth + 1u;
                        mediumScatterP = scatterP;
                        mediumScatterG = medium.g;
                        scatteredInMedium = true;
                    } else {
                        float4 Tr_spectral = exp(-sigma_t_spectral * surfaceDist);
                        throughput *= Tr_spectral / max(Tr_spectral[0], 1e-8f);
                    }
                }
            }
        }

        if (scatteredInMedium) {
            if (bdptCameraContinuation && depth + 1u < effectiveMaxDepth) {
                float p_phase;
                float3 wi = hg_sample_p(-direction, mediumScatterG,
                                         float2(rand_float(&rng), rand_float(&rng)), &p_phase);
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
                previousCameraVisiblePointIndex = bdptCameraContinuation ? (pixelIndex + depth * pixelCount) : pixelIndex;
                origin = mediumScatterP + wi * 1e-4f;
                direction = normalize(wi);
                continue;
            }
            break;
        }

        if (q.get_committed_intersection_type() == raytracing::intersection_type::none) {
            // Escaped — add environment light contribution to pixel directly
            if (lightCount > 0) {
                for (uint li = 0; li < lightCount; li++) {
                    GPU_Light light = lights[li];
                    if (light.type == 2) { // Infinite/environment light
                        float3 d = direction;
                        float3 localD = (light.worldToLight * float4(d, 0.0f)).xyz;
                        float2 envUV = equal_area_sphere_to_square(localD);
                        float3 envColor = sample_environment_map_nearest(envMap, envUV) * light.color;
                        // Convert spectral throughput × env RGB to output space
                        float4 spectralEnv = sample_rgb_illuminant_spectrum_runtime(envColor, wav.lambda, rgb2specData);
                        float4 L_spectral = throughput * spectralEnv;
                        float3 sensorRGB = spectral_packet_to_sensor_rgb(L_spectral, wav.lambda, wav.pdf, rgb2specData);
                        float3 outputRGB = sensor_rgb_to_output_rgb(sensorRGB, rgb2specData);
                        outputRGB = clamp_max_component(outputRGB, rgb2specData);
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
        if (matIdx < 0) break;

        float hitDist = q.get_committed_distance();
        float3 hitP = origin + direction * hitDist;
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
                uint i0 = indices[inst.indexOffset + primId * 3];
                uint i1 = indices[inst.indexOffset + primId * 3 + 1];
                uint i2 = indices[inst.indexOffset + primId * 3 + 2];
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
                float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
                hitN = normalize(normalMatrix * nObj);
                float2 uv0 = uvs[inst.vertexOffset + i0];
                float2 uv1 = uvs[inst.vertexOffset + i1];
                float2 uv2 = uvs[inst.vertexOffset + i2];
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
        int resolvedMatIdx = resolve_mix_material_sppm(matIdx, pixelIndex, iterationIndex, hitUV, materials, textures, mat);

        // Flip normal to face ray direction — but NOT for dielectrics,
        // where the sign determines entering vs exiting for refraction
        bool isGlassType = (mat.type == 2 || mat.type == 5);
        if (!isGlassType && dot(hitN, -direction) < 0.0f) hitN = -hitN;
        float3 geomN = hitN;
        if (hasNormalFrame) {
            hitN = material_shading_normal_sppm(mat, hitUV, normalP0, normalP1, normalP2,
                                                normalUV0, normalUV1, normalUV2, hitN, geomN, textures);
            if (!isGlassType && dot(hitN, -direction) < 0.0f) hitN = -hitN;
        }

        // Add emissive contribution directly
        if (length(mat.emission) > 0.0f && mat.type != 8) {
            float3 emissionRGB = mat.emission;
            float emissionMIS = 1.0f;
            if (emissiveTriangleCount > 0 &&
                q.get_committed_intersection_type() == raytracing::intersection_type::triangle &&
                (inst.vertexOffset & 0x80000000) == 0) {
                uint primGlobal = (inst.indexOffset / 3u) + q.get_committed_primitive_id();
                int emissiveIndex = emissivePrimitiveToLightIndex[primGlobal];
                if (emissiveIndex >= 0 && uint(emissiveIndex) < emissiveTriangleCount) {
                    GPU_EmissiveTriangle emitTri = emissiveTriangles[emissiveIndex];
                    emissionRGB = emitTri.emission;
                    if (bdptCameraContinuation && depth > 0u && pendingCameraPdfDir > 0.0f) {
                        float pLight = 0.0f;
                        for (uint lightIdx = 0u; lightIdx < lightCount; ++lightIdx) {
                            GPU_Light areaLight = lights[lightIdx];
                            if (areaLight.type != 6) continue;
                            uint rangeStart = uint(max(0.0f, floor(areaLight.position.x + 0.5f)));
                            uint rangeEnd = uint(max(0.0f, floor(areaLight.position.y + 0.5f)));
                            if (uint(emissiveIndex) < rangeStart || uint(emissiveIndex) >= rangeEnd ||
                                rangeStart >= rangeEnd || rangeEnd > emissiveTriangleCount) {
                                continue;
                            }

                            float cosLight = emissive_triangle_cos_theta(emitTri, direction);
                            float totalArea = max(areaLight.coneAngles.x, 1e-8f);
                            if (cosLight > 0.0f && emitTri.area > 1e-8f && totalArea > 1e-8f) {
                                float pArea = 1.0f / totalArea;
                                float pDir = pArea * (q.get_committed_distance() * q.get_committed_distance()) /
                                             max(cosLight, 1e-8f);
                                float pChoice = light_pmf_at(lightPMF, lightCount, lightIdx);
                                pLight = pChoice * pDir;
                            }
                            break;
                        }
                        if (pLight > 0.0f) {
                            emissionMIS = power_heuristic(pendingCameraPdfDir, pLight);
                        }
                    }
                }
            }
            float4 spectralEmit = sample_rgb_unbounded_spectrum_runtime(emissionRGB, wav.lambda, rgb2specData);
            float4 L_emit = throughput * spectralEmit * emissionMIS;
            float3 sensorEmit = spectral_packet_to_sensor_rgb(L_emit, wav.lambda, wav.pdf, rgb2specData);
            float3 outputEmit = sensor_rgb_to_output_rgb(sensorEmit, rgb2specData);
            outputEmit = clamp_max_component(outputEmit, rgb2specData);
            pixels[pixelIndex].color += float4(outputEmit, 0.0f);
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

            uint vpIndex = bdptCameraContinuation ? (pixelIndex + depth * pixelCount) : pixelIndex;
            if (bdptCameraContinuation || visiblePoints[vpIndex].valid == 0) {
                visiblePoints[vpIndex].position = hitP;
                visiblePoints[vpIndex].normal = hitN;
                visiblePoints[vpIndex].wo = wo_local;
                visiblePoints[vpIndex].materialIndex = resolvedMatIdx;
                visiblePoints[vpIndex].valid = 1;
                visiblePoints[vpIndex].uv = hitUV;

                // Store the spectral camera path throughput on the shared SPPM wavelengths.
                visiblePoints[vpIndex].throughput = throughput;
                visiblePoints[vpIndex].lambda = wav;
                float distPrev2 = distance_squared(hitP, previousCameraVertexP);
                float cosAtVertex = abs(dot(hitN, -direction));
                cameraPdfFwd = (pendingCameraPdfDir > 0.0f) ? (pendingCameraPdfDir * cosAtVertex / max(distPrev2, 1e-8f)) : 0.0f;
                cameraPdfRev = 0.0f;
                visiblePoints[vpIndex].cameraPdfFwd = cameraPdfFwd;
                visiblePoints[vpIndex].cameraPdfRev = cameraPdfRev;
                visiblePoints[vpIndex].cameraDepth = depth + 1u;
            }

            // Direct lighting at visible point via next-event estimation.
            // Convert the simplified SPPM BSDF to spectral before combining with
            // the spectral camera throughput and illuminant sample.
            if (lightCount > 0) {
                float uLight = rand_float(&rng);
                uint li = 0u;
                float pChoice = 1.0f;
                if (bdptCameraContinuation) {
                    li = sample_light_index_from_pmf(lightPMF, lightCount, uLight);
                    pChoice = light_pmf_at(lightPMF, lightCount, li);
                } else {
                    sample_light_index_contextual(lightPMF, lightCount, lights, hitP, hitN,
                                                  emissiveTriangleCount, uLight, li, pChoice);
                }
                GPU_Light light = lights[li];

                float3 L_dir = float3(0.0f);
                float3 Li = float3(0.0f);
                float lightDist = 1e30f;
                float p_light = 0.0f;
                float sampledLightToCameraPdfArea = 0.0f;

                if (light.type == 0) { // point
                    float3 toLight = light.position - hitP;
                    lightDist = length(toLight);
                    L_dir = toLight / lightDist;
                    Li = light.color / (lightDist * lightDist);
                    p_light = 1.0f;
                } else if (light.type == 1) { // distant
                    L_dir = normalize(-light.direction);
                    Li = light.color;
                    lightDist = 1e20f;
                    p_light = 1.0f;
                } else if (light.type == 2) { // infinite/env
                    sample_infinite_light(&rng, hitN, light, envMap, envMapMarginalCDF, envMapConditionalCDF, hitP, L_dir, Li, lightDist, p_light);
                } else if (light.type == 3) { // spot
                    float3 toLight = light.position - hitP;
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
                } else if (light.type == 6) { // area (emissive triangles)
                    if (emissiveTriangleCount > 0) {
                        float uPick = rand_float(&rng);
                        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                        float3 lightPoint, lightNormal;
                        if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                            sample_emissive_triangle_for_light(&rng, hitP, emissiveTriangles,
                                                               emissiveTriangleCDF, emissiveTriangleCount,
                                                               rangeStart, rangeEnd, uPick,
                                                               L_dir, Li, lightDist, p_light, lightPoint, lightNormal);
                            float cosLightEndpoint = emissiveTriangleCount > 0 ? dot(lightNormal, -L_dir) : 0.0f;
                            float lightDirPdf = light.twoSided
                                                ? abs(cosLightEndpoint) * (0.5f / M_PI_F)
                                                : max(0.0f, cosLightEndpoint) * (1.0f / M_PI_F);
                            float cameraEndpointCos = (mat.type == 11) ? abs(dot(hitN, L_dir)) : max(0.0f, dot(hitN, L_dir));
                            sampledLightToCameraPdfArea = lightDirPdf * cameraEndpointCos /
                                                          max(lightDist * lightDist, 1e-8f);
                        } else {
                            p_light = 0.0f;
                        }
                    } else {
                        float3 lightPoint, lightNormal;
                        sample_area_light(&rng, hitP, light, L_dir, Li, lightDist, p_light,
                                          lightPoint, lightNormal);
                        float cosLightEndpoint = dot(lightNormal, -L_dir);
                        float lightDirPdf = light.twoSided
                                            ? abs(cosLightEndpoint) * (0.5f / M_PI_F)
                                            : max(0.0f, cosLightEndpoint) * (1.0f / M_PI_F);
                        float cameraEndpointCos = (mat.type == 11) ? abs(dot(hitN, L_dir)) : max(0.0f, dot(hitN, L_dir));
                        sampledLightToCameraPdfArea = lightDirPdf * cameraEndpointCos /
                                                      max(lightDist * lightDist, 1e-8f);
                    }
                }

                if (p_light > 0.0f && pChoice > 0.0f && any(Li > 0.0f)) {
                    float cosTheta = dot(hitN, L_dir);
                    if (cosTheta > 0.0f || (mat.type == 11 && abs(cosTheta) > 1e-7f)) {
                        raytracing::ray shadowRay;
                        shadowRay.origin = hitP + ((cosTheta >= 0.0f) ? hitN : -hitN) * 1e-4f;
                        shadowRay.direction = L_dir;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = lightDist - 2e-4f;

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
                            float3 directRGB = spectral_direct_estimate_spectral_f(
                                throughput, wav.lambda, wav.pdf, Li, fCosWeightedSpectral, rgb2specData);
                            directRGB /= max(p_l, 1e-8f);
                            if (light.type == 2 || light.type == 6) {
                                float p_bsdf = sppm_bsdf_pdf(mat, wo_local, wi_local, hitUV, measuredBRDFData, textures);
                                directRGB *= power_heuristic(p_l, p_bsdf);
                                if (bdptCameraContinuation && cameraPdfFwd > 0.0f && sampledLightToCameraPdfArea > 0.0f) {
                                    float cameraRi = sampledLightToCameraPdfArea / max(cameraPdfFwd, 1e-8f);
                                    directRGB *= 1.0f / (1.0f + max(0.0f, cameraRi));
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
                    f_over_pdf, pdf, isSpec, &rng, textures);
                if (pdf < 1e-8f) break;

                throughput *= f_over_pdf;
                if (any(isnan(throughput)) || any(isinf(throughput))) break;

                float3 wi_world = normalize(wi_local.x * tangent + wi_local.y * bitangent + wi_local.z * hitN);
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
                previousCameraVertexN = hitN;
                previousCameraVertexOnSurface = true;
                previousCameraVisiblePointIndex = vpIndex;

                if (mat.type == 2 || mat.type == 5) {
                    bool transmitted = (wi_local.z * wo_local.z < 0.0f);
                    if (transmitted) {
                        bool entering = (wo_local.z > 0.0f);
                        currentMediumIndex = resolve_transmitted_medium(entering, currentMediumIndex,
                                                                        inst.insideMediumIndex, inst.outsideMediumIndex);
                    }
                }

                origin = hitP + wi_world * 1e-4f;
                direction = wi_world;
                continue;
            }
            break;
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
                sample_light_index_contextual(lightPMF, lightCount, lights, hitP, hitN,
                                              emissiveTriangleCount, uLight, li, pChoice);
                GPU_Light light = lights[li];

                float3 L_dir = float3(0.0f);
                float3 Li = float3(0.0f);
                float lightDist = 1e30f;
                float p_light = 0.0f;

                if (light.type == 0) {
                    float3 toLight = light.position - hitP;
                    lightDist = length(toLight);
                    L_dir = toLight / max(lightDist, 1e-8f);
                    Li = light.color / max(lightDist * lightDist, 1e-8f);
                    p_light = 1.0f;
                } else if (light.type == 1) {
                    L_dir = normalize(-light.direction);
                    Li = light.color;
                    lightDist = 1e20f;
                    p_light = 1.0f;
                } else if (light.type == 2) {
                    sample_infinite_light(&rng, hitN, light, envMap, envMapMarginalCDF, envMapConditionalCDF,
                                          hitP, L_dir, Li, lightDist, p_light);
                } else if (light.type == 3) {
                    float3 toLight = light.position - hitP;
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
                    if (emissiveTriangleCount > 0) {
                        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
                        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
                        float3 lightPoint, lightNormal;
                        if (rangeStart < rangeEnd && rangeEnd <= emissiveTriangleCount) {
                            sample_emissive_triangle_for_light(&rng, hitP, emissiveTriangles,
                                                               emissiveTriangleCDF, emissiveTriangleCount,
                                                               rangeStart, rangeEnd, rand_float(&rng),
                                                               L_dir, Li, lightDist, p_light, lightPoint, lightNormal);
                        }
                    } else {
                        float3 lightPoint, lightNormal;
                        sample_area_light(&rng, hitP, light, L_dir, Li, lightDist, p_light,
                                          lightPoint, lightNormal);
                    }
                }

                if (p_light > 0.0f && pChoice > 0.0f && any(Li > 0.0f)) {
                    float cosTheta = dot(hitN, L_dir);
                    if (cosTheta > 0.0f || (mat.type == 11 && abs(cosTheta) > 1e-7f)) {
                        raytracing::ray shadowRay;
                        shadowRay.origin = hitP + ((cosTheta >= 0.0f) ? hitN : -hitN) * 1e-4f;
                        shadowRay.direction = L_dir;
                        shadowRay.min_distance = 0.0f;
                        shadowRay.max_distance = lightDist - 2e-4f;

                        if (sppm_shadow_unoccluded_alpha_glass(shadowRay, accel, instanceData, materials, indices, uvs,
                                                               analyticShapes, numAnalyticShapes, textures)) {
                            float3 wi_local_light = float3(dot(L_dir, tangent), dot(L_dir, bitangent), dot(L_dir, hitN));
                            float4 fSpectral = evaluate_bsdf_for_sppm(
                                mat, wo_local, wi_local_light, hitUV, wav.lambda, rgb2specData, measuredBRDFData, &rng, textures);
                            float4 fCosWeightedSpectral = fSpectral * abs(wi_local_light.z);
                            float3 directRGB = spectral_direct_estimate_spectral_f(
                                throughput, wav.lambda, wav.pdf, Li, fCosWeightedSpectral, rgb2specData);
                            float p_l = pChoice * p_light;
                            directRGB /= max(p_l, 1e-8f);
                            if (light.type == 2 || light.type == 6) {
                                float p_bsdf = sppm_bsdf_pdf(mat, wo_local, wi_local_light, hitUV, measuredBRDFData, textures);
                                directRGB *= power_heuristic(p_l, p_bsdf);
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
                f_over_pdf, pdf, isSpec, &rng, textures);
            if (pdf < 1e-8f) break;

            throughput *= f_over_pdf;
            if (any(isnan(throughput)) || any(isinf(throughput))) break;

            float3 wi_world = normalize(wi_local.x * tangent + wi_local.y * bitangent + wi_local.z * hitN);
            pendingCameraPdfDir = isSpec ? 0.0f : pdf;
            previousCameraVertexP = hitP;
            previousCameraVertexN = hitN;
            previousCameraVertexOnSurface = true;
            origin = hitP + wi_world * 1e-4f;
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
                mat, wo_local, hitUV, wav.lambda, rgb2specData, measuredBRDFData, f_over_pdf, pdf, isSpec, &rng, textures);
            if (pdf < 1e-8f) break;

            // Transform wi back to world
            float3 wi_world = wi_local.x * tangent + wi_local.y * bitangent + wi_local.z * hitN;
            pendingCameraPdfDir = isSpec ? 0.0f : pdf;
            previousCameraVertexP = hitP;

            // Update medium index at glass/interface boundaries
            if (mat.type == 2 || mat.type == 5) { // glass or thinDielectric
                bool transmitted = (wi_local.z * wo_local.z < 0.0f); // opposite hemispheres
                if (transmitted) {
                    bool entering = (wo_local.z > 0.0f);
                    currentMediumIndex = entering ? inst.insideMediumIndex : inst.outsideMediumIndex;
                }
            }

            // Update spectral path throughput on the shared SPPM wavelength packet.
            throughput *= f_over_pdf;

            origin = hitP + wi_world * 1e-4f;
            direction = normalize(wi_world);
        } else {
            break; // Unknown material type
        }
    }
}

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
    array<texture2d<float>, 119> textures        [[texture(0)]],
    array<texture3d<float>, 8> mediumTextures    [[texture(119)]],
    texture2d<float> envMap                      [[texture(127)]],
    uint tid [[thread_position_in_grid]]
) {
    uint visiblePointCount = nPixels * max(maxDepth, 1u);
    if (tid >= visiblePointCount || lightCount == 0) return;
    uint pixelIndex = tid % nPixels;
    uint outputIndex = tid;
    GPU_SPPMVisiblePoint vp = visiblePoints[tid];
    if (vp.valid == 0) return;
    uint cameraEdges = max(vp.cameraDepth, 1u);
    float3 sceneCenter = sceneLaunch.bounds.xyz;
    float sceneRadius = max(sceneLaunch.bounds.w, 1e-3f);
    float minConnectionDist2 = pow(max(1e-3f, sceneRadius * 1e-5f), 2.0f);
    uint rngSeed = sceneLaunch.rngSeed;

    RNG rng;
    init_rng(&rng,
             uint64_t(tid + nPixels * 17) ^ uint64_t(rngSeed),
             uint64_t(iterationIndex) * 1777777ULL + uint64_t(tid) + uint64_t(rngSeed) * 1442695040888963407ULL);

    float lightSelectU = rand_float(&rng);
    uint selectedLight = sample_light_index_from_pmf(lightPMF, lightCount, lightSelectU);
    float lightPdf = light_pmf_at(lightPMF, lightCount, selectedLight);
    lightPdf = max(lightPdf, 1e-8f);
    GPU_Light light = lights[selectedLight];

    float3 origin;
    float3 dir;
    float3 power;
    float emitPdf = 1.0f;
    float emissionAbsCos = 1.0f;
    int currentLightMediumIndex = -1;
    float u1 = rand_float(&rng);
    float u2 = rand_float(&rng);
    float u3 = rand_float(&rng);
    float u4 = rand_float(&rng);

    if (light.type == 0) {
        origin = light.position;
        float cosTheta = 1.0f - 2.0f * u1;
        float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
        float phi = 2.0f * M_PI_F * u2;
        dir = normalize(float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta));
        power = light.color;
        emitPdf = 1.0f / (4.0f * M_PI_F);
    } else if (light.type == 1) {
        dir = normalize(-light.direction);
        float3 tangent = abs(dir.x) > 0.9f ? normalize(cross(float3(0, 1, 0), dir)) : normalize(cross(float3(1, 0, 0), dir));
        float3 bitangent = cross(dir, tangent);
        float2 diskSample = sample_concentric_disk(float2(u1, u2));
        float launchRadius = sceneRadius;
        origin = sceneCenter - dir * launchRadius * 2.0f + (diskSample.x * tangent + diskSample.y * bitangent) * launchRadius;
        power = light.color;
        emitPdf = 1.0f / (M_PI_F * launchRadius * launchRadius);
    } else if (light.type == 2) {
        if (!sample_infinite_light_emit(&rng, light, envMap, envMapMarginalCDF, envMapConditionalCDF,
                                        sceneCenter, sceneRadius, origin, dir, power, emitPdf)) {
            return;
        }
    } else if (light.type == 3) {
        origin = light.position;
        float cosTotalWidth = light.coneAngles.x;
        float cosTheta = 1.0f - u1 * (1.0f - cosTotalWidth);
        float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
        float phi = 2.0f * M_PI_F * u2;
        float3 localDir = float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
        dir = normalize(light_to_world_dir(light, localDir));
        power = light.color;
        emitPdf = 1.0f / max(2.0f * M_PI_F * (1.0f - cosTotalWidth), 1e-8f);
    } else if (light.type == 6 && emissiveTriangleCount > 0) {
        uint rangeStart = uint(max(0.0f, floor(light.position.x + 0.5f)));
        uint rangeEnd = uint(max(0.0f, floor(light.position.y + 0.5f)));
        uint triIdx = 0u;
        float triPdf = 1.0f;
        if (!sample_emissive_triangle_index_for_light(emissiveTriangleCDF, emissiveTriangleCount,
                                                      rangeStart, rangeEnd, rand_float(&rng),
                                                      triIdx, triPdf)) {
            return;
        }
        GPU_EmissiveTriangle tri = emissiveTriangles[triIdx];
        currentLightMediumIndex = tri.outsideMediumIndex;
        float su1 = sqrt(u1);
        float b0 = 1.0f - su1;
        float b1 = u2 * su1;
        origin = b0 * tri.p0 + b1 * tri.p1 + (1.0f - b0 - b1) * tri.p2;
        float3 triN = normalize(cross(tri.p1 - tri.p0, tri.p2 - tri.p0));
        float sidePdfScale = 1.0f;
        if (tri.twoSidedFlag > 0.5f) {
            sidePdfScale = 0.5f;
            if (rand_float(&rng) < 0.5f) {
                triN = -triN;
            }
        }
        float r = sqrt(u3);
        float phi = 2.0f * M_PI_F * u4;
        float3 localDir = float3(r * cos(phi), r * sin(phi), sqrt(max(0.0f, 1.0f - u3)));
        float3 tangent = abs(triN.x) > 0.9f ? normalize(cross(float3(0, 1, 0), triN)) : normalize(cross(float3(1, 0, 0), triN));
        float3 bitangent = cross(triN, tangent);
        dir = normalize(localDir.x * tangent + localDir.y * bitangent + localDir.z * triN);
        origin += triN * 1e-4f;
        power = tri.emission;
        emissionAbsCos = max(0.0f, dot(triN, dir));
        if (emissionAbsCos <= 1e-8f) return;
        emitPdf = (triPdf / max(tri.area, 1e-8f)) * (sidePdfScale * emissionAbsCos / M_PI_F);
    } else {
        float cosTheta = 1.0f - 2.0f * u1;
        float sinTheta = sqrt(max(0.0f, 1.0f - cosTheta * cosTheta));
        float phi = 2.0f * M_PI_F * u2;
        dir = normalize(float3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta));
        origin = sceneCenter - dir * sceneRadius;
        power = light.color;
        emitPdf = 1.0f / (4.0f * M_PI_F);
    }

    GPU_SampledWavelengths wav = vp.lambda;
    float4 pLambda = wav.lambda;
    float4 spectralL;
    spectralL.x = sample_rgb_illuminant_spectrum_runtime(power, pLambda.x, rgb2specData);
    spectralL.y = sample_rgb_illuminant_spectrum_runtime(power, pLambda.y, rgb2specData);
    spectralL.z = sample_rgb_illuminant_spectrum_runtime(power, pLambda.z, rgb2specData);
    spectralL.w = sample_rgb_illuminant_spectrum_runtime(power, pLambda.w, rgb2specData);
    float4 beta = spectralL * emissionAbsCos / max(lightPdf * emitPdf, 1e-8f);
    for (uint depth = 0; depth < maxDepth; depth++) {
        raytracing::ray ray;
        ray.origin = origin;
        ray.direction = dir;
        ray.min_distance = 1e-4f;
        ray.max_distance = 1e30f;

        float2 bestAnalyticUV = float2(0.0f);
        float3 bestAnalyticN = float3(0.0f);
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
                        float b_w = 1.0f - bary.x - bary.y;
                        float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                        float alphaVal = sample_texture_wrap(textures[mat.alphaTexIndex], texture_uv_transform(hitUV, mat.alphaTexTransform), mat.alphaWrapMode).x;
                        if (alphaVal < 0.5f) continue;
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
            float4 sigma_s_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_s, pLambda, rgb2specData);
            float4 sigma_t_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_t, pLambda, rgb2specData);
            bool scatteredInMedium = false;
            float tMedium = surfaceDist;
            float4 mediumBeta = beta;

            if (medium.type == 1 || medium.type == 2) {
                float4 Tr_ratio_spectral;
                float4 scatterSigmaS;
                float4 scatterSigmaT;
                if (sppm_sample_grid_medium_event(
                        origin, dir, surfaceDist, medium, sigma_t_spectral, pLambda, rgb2specData, &rng,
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
                }
            }

            if (scatteredInMedium) {
                float3 mediumP = origin + dir * tMedium;
                float3 toCamera = vp.position - mediumP;
                float dist2 = dot(toCamera, toCamera);
                uint lightEdges = depth + 1u;
                bool withinBDPTDepth = (lightEdges + cameraEdges <= maxDepth);
                if (withinBDPTDepth && dist2 > minConnectionDist2) {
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
                        float4 connectionTr = bdpt_connection_medium_transmittance(
                            mediumP, wiLightWorld, dist, connectionMediumIndex, media, mediumSlotCount,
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
                        float lightPdfArea = lightPhase / dist2;
                        float connectionMIS = power_heuristic(lightPdfArea, cameraPdfArea);
                        if (vp.cameraPdfFwd > 0.0f && vp.cameraPdfRev > 0.0f &&
                            !isnan(vp.cameraPdfFwd) && !isnan(vp.cameraPdfRev) &&
                            !isinf(vp.cameraPdfFwd) && !isinf(vp.cameraPdfRev)) {
                            float cameraRi = vp.cameraPdfRev / max(vp.cameraPdfFwd, 1e-8f);
                            connectionMIS *= 1.0f / (1.0f + max(0.0f, cameraRi));
                        }
                        float4 spectral = mediumBeta * connectionTr * lightPhase * cameraEval * (geometry * connectionMIS) * vp.throughput;
                        float3 sensorRGB = spectral_packet_to_sensor_rgb(spectral, pLambda, wav.pdf, rgb2specData);
                        float3 outputRGB = clamp_max_component(sensor_rgb_to_output_rgb(sensorRGB, rgb2specData), rgb2specData);
                        if (!any(isnan(outputRGB)) && !any(isinf(outputRGB))) {
                            pixels[outputIndex].color += float4(outputRGB, 0.0f);
                        }
                    }
                }

                float p_phase;
                float3 wi = hg_sample_p(-dir, medium.g, float2(rand_float(&rng), rand_float(&rng)), &p_phase);
                (void)p_phase;
                beta = mediumBeta;
                origin = mediumP + wi * 1e-4f;
                dir = normalize(wi);
                continue;
            }
        }

        if (q.get_committed_intersection_type() == raytracing::intersection_type::none) return;

        uint instId = q.get_committed_user_instance_id();
        GPU_InstanceData inst = instanceData[instId];
        int matIdx = inst.materialIndex;
        if (matIdx < 0) return;
        float hitDist = q.get_committed_distance();
        float3 hitP = origin + dir * hitDist;
        float3 hitN;
        float2 hitUV = float2(0.0f);

        if (q.get_committed_intersection_type() == raytracing::intersection_type::triangle && (inst.vertexOffset & 0x80000000) == 0) {
            float2 bary = q.get_committed_triangle_barycentric_coord();
            uint primId = q.get_committed_primitive_id();
            uint i0 = indices_buf[inst.indexOffset + primId * 3];
            uint i1 = indices_buf[inst.indexOffset + primId * 3 + 1];
            uint i2 = indices_buf[inst.indexOffset + primId * 3 + 2];
            float b_w = 1.0f - bary.x - bary.y;
            float3 n0 = normals[inst.vertexOffset + i0];
            float3 n1 = normals[inst.vertexOffset + i1];
            float3 n2 = normals[inst.vertexOffset + i2];
            float3 nObj = normalize(b_w * n0 + bary.x * n1 + bary.y * n2);
            float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
            hitN = normalize(normalMatrix * nObj);
            float2 uv0 = uvs[inst.vertexOffset + i0];
            float2 uv1 = uvs[inst.vertexOffset + i1];
            float2 uv2 = uvs[inst.vertexOffset + i2];
            hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
        } else {
            hitN = bestAnalyticN;
            hitUV = bestAnalyticUV;
        }

        GPU_Material mat;
        resolve_mix_material_sppm(matIdx, pixelIndex, iterationIndex + depth * 65537, hitUV, materials, textures, mat);
        bool lightVertexConnectible = is_connectible_material_sppm(mat);
        uint lightEdges = depth + 1u;
        bool withinBDPTDepth = (lightEdges + cameraEdges <= maxDepth);
        if (lightVertexConnectible && withinBDPTDepth) {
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
                    shadowRay.origin = hitP + ((cosLight >= 0.0f) ? hitN : -hitN) * 1e-4f;
                    shadowRay.direction = wiLightWorld;
                    shadowRay.min_distance = 0.0f;
                    shadowRay.max_distance = dist - 2e-4f;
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
                        if (cameraMedium) {
                            GPU_Medium vpMedium = media[vp.mediumIndex];
                            cameraPdfDir = hg_p(vp.normal, -wiLightWorld, vpMedium.g);
                            fCamera = float4(cameraPdfDir);
                        } else if (vp.materialIndex >= 0) {
                            GPU_Material vpMat = materials[vp.materialIndex];
                            bool cameraSideOK = cosCamera > 0.0f || (vpMat.type == 11 && abs(cosCamera) > 1e-7f);
                            if (cameraSideOK) {
                                float3 vpTangent = abs(vp.normal.x) > 0.9f ? normalize(cross(float3(0, 1, 0), vp.normal)) : normalize(cross(float3(1, 0, 0), vp.normal));
                                float3 vpBitangent = cross(vp.normal, vpTangent);
                                float3 wiCameraWorld = -wiLightWorld;
                                float3 wiCameraLocal = float3(dot(wiCameraWorld, vpTangent), dot(wiCameraWorld, vpBitangent), dot(wiCameraWorld, vp.normal));
                                fCamera = evaluate_bsdf_for_sppm(vpMat, vp.wo, wiCameraLocal, vp.uv, pLambda, rgb2specData, measuredBRDFData, &rng, textures);
                                cameraPdfDir = sppm_bsdf_pdf(vpMat, vp.wo, wiCameraLocal, vp.uv, measuredBRDFData, textures);
                                cameraCosFactor = (vpMat.type == 11) ? abs(cosCamera) : cosCamera;
                            }
                        }

                        int connectionMediumIndex = cameraMedium ? vp.mediumIndex : currentLightMediumIndex;
                        float4 connectionTr = bdpt_connection_medium_transmittance(
                            hitP, wiLightWorld, dist, connectionMediumIndex, media, mediumSlotCount,
                            pLambda, rgb2specData, majorantGridData, mediumTextures, &rng);
                        float lightPdfDir = sppm_bsdf_pdf(mat, woLightLocal, wiLightLocal, hitUV, measuredBRDFData, textures);
                        float lightCosFactor = (mat.type == 11) ? abs(cosLight) : cosLight;
                        float cameraPdfArea = cameraPdfDir * lightCosFactor / dist2;
                        float lightPdfArea = lightPdfDir * cameraCosFactor / dist2;
                        float connectionMIS = power_heuristic(lightPdfArea, cameraPdfArea);
                        if (vp.cameraPdfFwd > 0.0f && vp.cameraPdfRev > 0.0f &&
                            !isnan(vp.cameraPdfFwd) && !isnan(vp.cameraPdfRev) &&
                            !isinf(vp.cameraPdfFwd) && !isinf(vp.cameraPdfRev)) {
                            float cameraRi = vp.cameraPdfRev / max(vp.cameraPdfFwd, 1e-8f);
                            connectionMIS *= 1.0f / (1.0f + max(0.0f, cameraRi));
                        }
                        float4 spectral = beta * connectionTr * fLight * fCamera * ((lightCosFactor * cameraCosFactor / dist2) * connectionMIS) * vp.throughput;
                        float3 sensorRGB = spectral_packet_to_sensor_rgb(spectral, pLambda, wav.pdf, rgb2specData);
                        float3 outputRGB = clamp_max_component(sensor_rgb_to_output_rgb(sensorRGB, rgb2specData), rgb2specData);
                        if (!any(isnan(outputRGB)) && !any(isinf(outputRGB))) {
                            pixels[outputIndex].color += float4(outputRGB, 0.0f);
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
        float3 wiLocal = sample_bsdf_for_photon(mat, woLocal, hitUV, pLambda, rgb2specData, measuredBRDFData, fOverPdf, pdf, isSpec, &rng, textures);
        if (pdf < 1e-8f) return;
        beta *= fOverPdf;
        if (any(isnan(beta)) || any(isinf(beta))) return;
        float3 wiWorld = normalize(wiLocal.x * tangent + wiLocal.y * bitangent + wiLocal.z * hitN);
        if (mat.type == 2 || mat.type == 5) {
            bool transmitted = (wiLocal.z * woLocal.z < 0.0f);
            if (transmitted) {
                bool entering = (woLocal.z > 0.0f);
                currentLightMediumIndex = resolve_transmitted_medium(entering, currentLightMediumIndex,
                                                                     inst.insideMediumIndex, inst.outsideMediumIndex);
            }
        }
        origin = hitP + wiWorld * 1e-4f;
        dir = wiWorld;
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
kernel void sppm_trace_photons(
    device GPU_SPPMVisiblePoint *visiblePoints  [[buffer(0)]],
    device GPU_SPPMHashCell *hashGrid            [[buffer(1)]],
    constant uint &nPixels                       [[buffer(2)]],
    constant uint &gridSize                      [[buffer(3)]],
    constant float3 &gridMin                     [[buffer(4)]],
    constant float &invCellSize                  [[buffer(5)]],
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
    if (lightCount == 0 && emissiveTriangleCount == 0) return;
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
            if (!sample_infinite_light_emit_uniform(&rng, light, envMap,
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
        case 6: { // Area light — sample from emissive triangles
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
            // Sample point on triangle
            float su1 = sqrt(u1);
            float b0 = 1.0f - su1;
            float b1 = u2 * su1;
            photonOrigin = b0 * tri.p0 + b1 * tri.p1 + (1.0f - b0 - b1) * tri.p2;
            // Normal
            float3 triN = normalize(cross(tri.p1 - tri.p0, tri.p2 - tri.p0));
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
            photonDir = localDir.x * tangent + localDir.y * bitangent + localDir.z * triN;
            photonOrigin += triN * sideSign * 1e-4f;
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
    float4 spectralL;
    spectralL.x = sample_rgb_illuminant_spectrum_runtime(photonPower, pLambda.x, rgb2specData);
    spectralL.y = sample_rgb_illuminant_spectrum_runtime(photonPower, pLambda.y, rgb2specData);
    spectralL.z = sample_rgb_illuminant_spectrum_runtime(photonPower, pLambda.z, rgb2specData);
    spectralL.w = sample_rgb_illuminant_spectrum_runtime(photonPower, pLambda.w, rgb2specData);
    float4 beta = spectralL / max(lightPdf * emitPdf, 1e-8f);
    if (any(isnan(beta)) || any(isinf(beta))) return;
    // Clamp initial photon power to prevent firefly contributions
    float maxBeta0 = max(max(beta.x, beta.y), max(beta.z, beta.w));
    if (maxBeta0 > 1e6f) beta *= 1e6f / maxBeta0;

    // Determine initial medium for photon based on light type
    int photonMediumIndex = -1;
    if (light.type == 6 && emissiveTriangleCount > 0) {
        // Area light — photon starts in the outside medium of the emissive triangle
        float triU2 = rand_float(&rng);
        uint triIdx2 = 0;
        for (uint i = 0; i < emissiveTriangleCount; i++) {
            if (triU2 <= emissiveTriangleCDF[i]) { triIdx2 = i; break; }
        }
        photonMediumIndex = emissiveTriangles[triIdx2].outsideMediumIndex;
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
                        float b_w = 1.0f - bary.x - bary.y;
                        float2 hitUV = b_w * uv0 + bary.x * uv1 + bary.y * uv2;
                        float alphaVal = sample_texture_wrap(textures[mat.alphaTexIndex], texture_uv_transform(hitUV, mat.alphaTexTransform), mat.alphaWrapMode).x;
                        if (alphaVal < 0.5f) continue;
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
            float4 sigma_s_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_s, pLambda, rgb2specData);
            float4 sigma_t_spectral = sample_rgb_unbounded_spectrum_runtime(sigma_t, pLambda, rgb2specData);
            if (medium.type == 1 || medium.type == 2) {
                float tMedium = photonSurfaceDist;
                float4 Tr_ratio_spectral;
                float4 scatterSigmaS;
                float4 scatterSigmaT;
                if (sppm_sample_grid_medium_event(
                        origin, dir, photonSurfaceDist, medium, sigma_t_spectral, pLambda, rgb2specData, &rng,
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
                float3x3 normalMatrix = float3x3(inst.objectToWorld[0].xyz, inst.objectToWorld[1].xyz, inst.objectToWorld[2].xyz);
                hitN = normalize(normalMatrix * nObj);
                float2 uv0 = uvs[inst.vertexOffset + i0];
                float2 uv1 = uvs[inst.vertexOffset + i1];
                float2 uv2 = uvs[inst.vertexOffset + i2];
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
        resolve_mix_material_sppm(matIdx, tid, iterationIndex + depth * 31337, hitUV, materials, textures, mat);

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
            mat, wo_local, hitUV, pLambda, rgb2specData, measuredBRDFData, f_over_pdf, pdf, isSpec, &rng, textures);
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
        origin = hitP + wi_world * 1e-4f;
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
