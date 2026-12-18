#ifndef ShaderTypes_h
#define ShaderTypes_h

#include <simd/simd.h>

typedef struct {
  simd_float4 lambda;
  simd_float4 pdf;
} GPU_SampledWavelengths;

typedef struct {
  simd_float4 values;
} GPU_SampledSpectrum;

typedef struct {
  simd_float3 origin;
  simd_float3 direction;
  simd_float3 prevSurfacePoint;
  GPU_SampledSpectrum throughput;
  float tMax;
  bool active;
  bool anyNonSpecularBounces;
  unsigned int lastSpecularBounce;
  int mediumIndex; // -1: vacuum/none, >=0: medium slot
  simd_float3 prevSurfaceNormal;
  simd_float4 prevRU;
  simd_float4 prevRL;
  float etaScale;
  GPU_SampledWavelengths lambda;
  unsigned int renderOptions;
  unsigned int rngSeed;
} GPU_Ray;

typedef struct {
  simd_float3 p;
  simd_float3 n;
  simd_float2 uv;
  simd_float2 barycentrics;
  float distance;
  int primitiveIndex;
  int materialIndex;
  int materialOverrideIndex; // -1 = use inst.materialIndex, >= 0 = resolved mix material
} GPU_Intersection;

typedef struct {
  simd_float4x4 cameraToWorld;
  simd_float4x4 rasterToCamera;
  float lensRadius;
  float focalDistance;
  int type; // 0 = Perspective, 1 = Orthographic, 2 = Spherical equirect, 3 = Spherical equal-area, 4 = Realistic (lens data buffer)
  float rayWeight; // weight of every camera ray; 1 except for the perspective stand-in of a realistic camera
  simd_uint2 fullResolution;
  simd_uint2 rasterOffset;
  unsigned int rngSeed;
  unsigned int renderOptions; // bit 0: disable pixel jitter, bit 1: disable wavelength jitter, bit 2: regularize BSDFs, bits 3-4: light sampler mode, bit 5: independent sampler
  unsigned int filterType; // 0 box, 1 triangle, 2 Gaussian, 3 Mitchell, 4 Lanczos-Sinc
  float filterIntegral;
  simd_float4 filterParams; // x/y radius; z/w filter-specific parameters
} GPU_Camera;

// Constants of one render for the surface shading kernels. The camera fields give
// the pixel footprint at a hit (pbrt-v4 SurfaceInteraction::ComputeDifferentials and
// CameraBase::Approximate_dp_dxy), which sizes the bump-map step and filters
// procedural textures under it.
typedef struct {
  unsigned int emissiveNEESamples;
  int footprintMode;       // 0 unknown, 1 perspective, 2 orthographic
  float differentialScale; // pbrt: max(1/8, 1/sqrt(spp)), or 1 without pixel jitter
  float focalDistance;     // > 0 when the camera has a lens
  unsigned int tangentBase; // index of the first per-vertex "S" tangent in the normals buffer; 0 = none
  unsigned int shadeFramePad0;
  unsigned int shadeFramePad1;
  unsigned int shadeFramePad2;
  simd_float3 cameraPosition;
  simd_float3 cameraRight; // camera axes in render space (orthonormal)
  simd_float3 cameraUp;
  simd_float3 cameraForward;
  simd_float3 pixelDx; // render space, per pixel: perspective, the point at depth 1; orthographic, the origin
  simd_float3 pixelDy;
  simd_float3 minPosDifferentialX; // pbrt CameraBase::FindMinimumDifferentials
  simd_float3 minPosDifferentialY;
  simd_float3 minDirDifferentialX;
  simd_float3 minDirDifferentialY;
} GPU_ShadeFrame;

typedef struct {
  unsigned int vertexOffset;
  unsigned int indexOffset;
  int materialIndex;
  int insideMediumIndex;
  int outsideMediumIndex;
  simd_float4x3 objectToWorld;
  simd_float4x3 worldToObject;
} GPU_InstanceData;

typedef struct {
  simd_float4x4 worldToLight;
  simd_float3 color;
  simd_float3 position;
  simd_float3 direction;
  simd_float2 coneAngles; // cosTotalWidth, cosFalloffStart
  int texIndex;
  int type; // 0: Point, 1: Distant, 2: Infinite, 3: Spot, 4: Gonio, 5:
            // Projection, 6: Area
  simd_float3 envMapSizeIntegral; // x: width, y: height, z: integral
  float phi;
  float cosTheta_o;
  float cosTheta_e;
  bool twoSided;
  // Portal fields for infinite environment lights
  simd_float3 portalV0;
  simd_float3 portalV1;
  simd_float3 portalV2;
  simd_float3 portalV3;
  simd_float3 portalNormal;
  float portalArea;
  int hasPortal;
  int portalPad; // RGB color space table: 0=sRGB/D65, 1=ACES2065-1/D60
  unsigned int environmentMapIndex;
} GPU_Light;

typedef struct {
#ifdef __METAL_VERSION__
  metal::texture2d<float> texture;
#else
  uint64_t texture;
#endif
  unsigned int marginalCDFOffset;
  unsigned int conditionalCDFOffset;
} GPU_EnvironmentImage;

typedef struct {
  simd_float3 p0;
  simd_float3 p1;
  simd_float3 p2;
  simd_float3 normal;
  simd_float3 emission;
  float area;
  float twoSidedFlag;
  float emitterSlot;
  int outsideMediumIndex;
  float blackbodyTemperature;
  float blackbodyScale;
  float cumulativeArea;
  // Emission image ("filename" on the area light). The linear RGB texels, already
  // multiplied by the light's scale, are stored as floats in the same buffer after
  // the triangle array; imageOffset is the float index from the buffer start (-1 = none).
  int imageOffset;
  simd_float2 uv0;
  simd_float2 uv1;
  simd_float2 uv2;
  int imageWidth;
  int imageHeight;
  // pbrt-v4 DiffuseAreaLight alpha: the fraction of light sample points that emit (a
  // constant shape alpha). Negative marks an alpha-0 "invisible" emitter, which emits
  // fully but can only be reached by light sampling.
  float lightSampleScale;
} GPU_EmissiveTriangle;

typedef struct {
  simd_float3 albedo;
  int type;           // 0: Matte, 1: Mirror, 2: Glass, 3: Metal, 4: Plastic, 5:
                      // ThinDielectric, 6: Hair, 7: CoatedDiffuse, 8: CoatedConductor, 9: Mix, 10: Subsurface, 11: DiffuseTransmission, 12: Measured
  int albedoTexIndex; // -1 if unused
  simd_float2 roughness;
  simd_float3 eta;
  simd_float3 k;
  simd_float3 emission;
  simd_float3 sigmaA;
  float betaM;
  float betaN;
  float hairEta;
  float alpha;
  int bumpTexIndex;
  float bumpScale;
  int alphaTexIndex; // -1 if unused, index into texture cache for alpha cutout
  int normalTexIndex; // -1 if unused, tangent-space normal map texture
  float texUScale;   // UV scale for albedo texture (default 1.0)
  float texVScale;   // UV scale for albedo texture (default 1.0)
  float texUOffset;  // UV offset from PBRT udelta/vdelta
  float texVOffset;
  simd_float4 bumpTexTransform; // xy: scale, zw: offset
  simd_float4 alphaTexTransform;
  simd_float4 normalTexTransform;
  simd_float4 transmittanceTexTransform;
  // Coated conductor base layer: x, y = conductor roughness (alpha), z = 1 when the
  // conductor is given by a textured `reflectance`.
  simd_float4 conductorParams;
  int texMappingType; // 0 uv, 1 spherical, 2 cylindrical, 3 planar
  // Texture programs (see KernelsCore.metalh). A 16-bit reference is
  // (firstRow << 5) | nodeCount; 0 means "no program".
  int texturePrograms;          // low 16 bits: albedo, high 16 bits: displacement
  int roughnessPrograms;        // low 16 bits: u roughness, high 16 bits: v roughness
  int conductorRoughnessPrograms; // coated conductor base layer, same packing
  simd_float4x4 textureFromRender;
  simd_float4 planarS; // xyz axis, w offset
  simd_float4 planarT;
  float texScaleR;   // RGB multiplier from ScaleTexture wrapper (default 1.0)
  float texScaleG;
  float texScaleB;
  int albedoWrapMode; // bits 0-1: 0 repeat, 1 black, 2 clamp; bit 2: nearest filtering
  int bumpWrapMode;
  int alphaWrapMode;
  int normalWrapMode;
  int transmittanceWrapMode;
  int textureProgramInfo; // bit 0: remap roughness to alpha, bits 8-15: program texture slot, bits 16-31: alpha program
  // Up to eight further parameters given by a texture, each (target << 16) | program,
  // ended by 0. Targets: 1 layer thickness, 2 layer g, 3 layer albedo, 4 conductor eta,
  // 5 conductor k, 6 hair sigma_a, 7 hair colour, 8 eumelanin, 9 pheomelanin,
  // 10 hair beta_m, 11 hair beta_n, 12 hair alpha, 13 hair eta, 14 mix amount (on the mix
  // material itself), 15 diffuse-transmission transmittance.
  simd_int4 paramPrograms0;
  simd_int4 paramPrograms1;
} GPU_Material;

typedef struct {
  simd_float4 color;
  int samplesPerPixel; // Not used on GPU side accumulation really anymore if we
                       // do it per sample
} GPU_FilmPixel;

typedef struct {
  simd_float4 boundsMinAndLeft;  // x,y,z: bboxMin, as_type<uint>(w): leftChild
  simd_float4 boundsMaxAndRight; // x,y,z: bboxMax, as_type<uint>(w): rightChild
  simd_float4 coneAxisAndLeaf;   // x,y,z: coneAxis, as_type<uint>(w): isLeaf
  simd_float4 fluxAndAngles; // x: flux, y: cosTheta, z: cosThetaW, w: unused
} GPU_LightBVHNode;

typedef struct {
  float radius;
  float zMin;
  float zMax;
  float phiMax;
  simd_float4x3 objectToWorld;
  simd_float4x3 worldToObject;
  int type; // 0 = Sphere, 1 = Cylinder, 2 = Disk, 3 = Cubic curve
  int reverseOrientation;
  int pad0;
  int pad1;
} GPU_AnalyticShape;

typedef struct {
  simd_float3 sigma_a;
  float g;
  simd_float3 sigma_s;
  float maxDensity;
  simd_float4x4 worldToMedium;
  int type;            // 0 = homogeneous, 1 = scalar grid, 2 = RGB grid
  int densityTexIndex; // scalar grid texture, or RGB sigma_a texture for type 2
  float scale;
  int majorantGridBufferOffset; // Byte offset into majorant grid buffer (-1 if none)
  simd_int3 majorantRes;        // Coarse majorant grid dimensions (mx, my, mz)
  int pad2; // RGB sigma_s texture index for type 2, otherwise unused
  int leTexIndex; // Le / Lescale texture index; -1 = none, -2 = single-voxel Lescale (centre falloff)
  float leScale;  // RGBGrid Lescale
  simd_float2 pad3;
  simd_float3 le; // Constant homogeneous medium Le
  float pad4;
  int temperatureTexIndex; // Grid/NanoVDB temperature texture, otherwise -1
  float temperatureScale;
  float temperatureOffset;
  float temperatureTexChannel; // 0 = red, 1 = green
  simd_float3 textureCoordOffset;
  float pad6;
  simd_float4x4 mediumToTemperature;
} GPU_Medium;

typedef struct {
  float radiusX;
  float radiusY;
  int gridN;
  int pad0;
} GPU_FilterConfig;

typedef struct {
  simd_float3 origin;
  simd_float3 direction;
  float maxDistance;
  unsigned int pixelIndex;
  // Wavelength packet at `lambda` (converted to RGB when accumulated).
  simd_float4 contribution;
  // Medium the ray starts in.
  int mediumIndex;
  simd_float4 r_u;
  simd_float4 r_l;
  GPU_SampledWavelengths lambda;
} GPU_ShadowRay;

typedef struct {
  unsigned int ndfDataOffset;
  unsigned int sigmaDataOffset;
  unsigned int vndfDataOffset;
  unsigned int vndfCondCDFOffset;
  unsigned int vndfMargCDFOffset;
  unsigned int lumDataOffset;
  unsigned int lumCondCDFOffset;
  unsigned int lumMargCDFOffset;
  unsigned int rgbDataOffset;
  unsigned int spectraDataOffset;
  unsigned int wavelengthsOffset;
  unsigned int thetaParamsOffset;
  unsigned int phiParamsOffset;
  unsigned int ndfXSize;
  unsigned int ndfYSize;
  unsigned int vndfXSize;
  unsigned int vndfYSize;
  unsigned int lumXSize;
  unsigned int lumYSize;
  unsigned int rgbXSize;
  unsigned int rgbYSize;
  unsigned int spectraXSize;
  unsigned int spectraYSize;
  unsigned int nTheta;
  unsigned int nPhi;
  unsigned int nWavelengths;
  unsigned int hasSpectra;
  unsigned int isotropic;
  unsigned int phiStride;
  unsigned int thetaStride;
  unsigned int pad0;
} GPU_MeasuredBRDF;

typedef struct {
    simd_float3 position;
    float searchRadius;
    simd_float3 normal;
    float N;               // accumulated photon count
    simd_float3 geomNormal;
    float geomPad;
    simd_float3 wo;
    float M;               // new photons this iteration
    simd_float4 throughput; // spectral 4-channel camera throughput
    GPU_SampledWavelengths lambda;
    int materialIndex;
    int valid;
    simd_float2 uv;
    simd_float4 tau;        // accumulated output RGB photon flux; w is unused
    float phi_x;            // new output RGB photon flux this iteration (separate floats for atomic addressability)
    float phi_y;
    float phi_z;
    float phi_w;
    int mediumIndex;       // >= 0 for volumetric VP (index into media[]), -1 for surface VP
    float cameraPdfFwd;    // area-density proxy from previous camera-path vertex
    float cameraPdfRev;    // reverse area-density proxy toward previous camera-path vertex
    float cameraMisPrefix; // pbrt MIS ratio sum for earlier camera-path vertices
    unsigned int cameraDepth;
} GPU_SPPMVisiblePoint;

typedef struct {
    int head;               // linked list head (-1 = empty)
} GPU_SPPMHashCell;

typedef struct {
    int vpIndex;            // which visible point this node refers to
    int nextNode;           // next node index in this cell's linked list (-1 = end)
} GPU_SPPMListNode;

#endif /* ShaderTypes_h */
