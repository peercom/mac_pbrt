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
  unsigned int lastSpecularBounce;
  int mediumIndex; // -1: vacuum/none, >=0: medium slot
  simd_float3 prevSurfaceNormal;
  simd_float4 prevRU;
  simd_float4 prevRL;
  GPU_SampledWavelengths lambda;
} GPU_Ray;

typedef struct {
  simd_float3 p;
  simd_float3 n;
  simd_float2 uv;
  simd_float2 barycentrics;
  float distance;
  int primitiveIndex;
  int materialIndex;
} GPU_Intersection;

typedef struct {
  simd_float4x4 cameraToWorld;
  simd_float4x4 rasterToCamera;
  float lensRadius;
  float focalDistance;
  int type; // 0 = Perspective, 1 = Orthographic, 2 = Spherical, 3 = Realistic
  int pad0;
} GPU_Camera;

typedef struct {
  unsigned int vertexOffset;
  unsigned int indexOffset;
  int materialIndex;
  int insideMediumIndex;
  int outsideMediumIndex;
  simd_float4x3 objectToWorld;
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
} GPU_Light;

typedef struct {
  simd_float3 p0;
  simd_float3 p1;
  simd_float3 p2;
  simd_float3 emission;
  float area;
  simd_float3 padding;
} GPU_EmissiveTriangle;

typedef struct {
  simd_float3 albedo;
  int type;           // 0: Matte, 1: Mirror, 2: Glass, 3: Metal, 4: Plastic, 5:
                      // ThinDielectric, 6: Hair, 7: CoatedDiffuse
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
} GPU_Material;

typedef struct {
  simd_float4 color;
  int samplesPerPixel; // Not used on GPU side accumulation really anymore if we
                       // do it per sample
} GPU_FilmPixel;

typedef struct {
  float radius;
  float zMin;
  float zMax;
  float phiMax;
  simd_float4x3 objectToWorld;
  simd_float4x3 worldToObject;
  int type; // 0 = Sphere, 1 = Cylinder, 2 = Disk
  int reverseOrientation;
  int pad0;
  int pad1;
} GPU_AnalyticShape;

typedef struct {
  simd_float3 sigma_a;
  float g;
  simd_float3 sigma_s;
  float pad0;
} GPU_Medium;

typedef struct {
  simd_float3 origin;
  simd_float3 direction;
  float maxDistance;
  unsigned int pixelIndex;
  simd_float3 contribution;
  float pad0;
  simd_float4 r_u;
  simd_float4 r_l;
  GPU_SampledWavelengths lambda;
} GPU_ShadowRay;

#endif /* ShaderTypes_h */
