#ifndef RAYLOOM_DRACO_BRIDGE_H
#define RAYLOOM_DRACO_BRIDGE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RayLoomDracoDecodedMesh {
    int vertexCount;
    int indexCount;
    float *positions;
    uint32_t *indices;
} RayLoomDracoDecodedMesh;

int RayLoomDracoDecodeMesh(const uint8_t *data,
                           size_t length,
                           int positionAttributeID,
                           RayLoomDracoDecodedMesh *outMesh);

void RayLoomDracoReleaseMesh(RayLoomDracoDecodedMesh *mesh);

#ifdef __cplusplus
}
#endif

#endif
