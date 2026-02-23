#ifndef ShaderTypes_h
#define ShaderTypes_h

#include <simd/simd.h>

typedef struct {
  simd_float3 origin;
  simd_float3 direction;
  simd_float3 throughput;
  float tMax;
  bool active;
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
  unsigned int vertexOffset;
  unsigned int indexOffset;
  int materialIndex;
  simd_float4x3 objectToWorld;
} GPU_InstanceData;

typedef struct {
  simd_float3 color;
  simd_float3 position;
  simd_float3 direction;
  int type; // 0: Point, 1: Distant
} GPU_Light;

typedef struct {
  simd_float3 albedo;
  int type;           // 0: Matte, 1: Mirror
  int albedoTexIndex; // -1 if unused
  int _pad1,
      _pad2; // explicit padding to reach 32 bytes matching Swift alignment
} GPU_Material;

typedef struct {
  simd_float4 color;
  int samplesPerPixel; // Not used on GPU side accumulation really anymore if we
                       // do it per sample
} GPU_FilmPixel;

#endif /* ShaderTypes_h */
