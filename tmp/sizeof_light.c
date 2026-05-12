#include <stdio.h>
#include <stddef.h>
#include "Sources/mac_pbrt/Shaders/ShaderTypes.h"
int main(){
  printf("sizeof %zu align %zu\n", sizeof(GPU_Light), _Alignof(GPU_Light));
  printf("offset portalPad %zu hasPortal %zu portalArea %zu twoSided %zu portalV0 %zu\n", offsetof(GPU_Light, portalPad), offsetof(GPU_Light, hasPortal), offsetof(GPU_Light, portalArea), offsetof(GPU_Light, twoSided), offsetof(GPU_Light, portalV0));
}
