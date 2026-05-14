#include "RayLoomDracoBridge.h"

#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>

#include "draco/compression/decode.h"
#include "draco/core/decoder_buffer.h"
#include "draco/mesh/mesh.h"

namespace {

void ClearMesh(RayLoomDracoDecodedMesh *mesh) {
    if (!mesh) {
        return;
    }
    mesh->vertexCount = 0;
    mesh->indexCount = 0;
    mesh->positions = nullptr;
    mesh->indices = nullptr;
}

const draco::PointAttribute *PositionAttribute(const draco::Mesh *mesh,
                                               int attributeID) {
    if (!mesh) {
        return nullptr;
    }
    if (attributeID >= 0 &&
        attributeID < static_cast<int>(mesh->num_attributes())) {
        if (const draco::PointAttribute *attribute = mesh->attribute(attributeID)) {
            return attribute;
        }
    }
    return mesh->GetNamedAttribute(draco::GeometryAttribute::POSITION, 0);
}

}  // namespace

int RayLoomDracoDecodeMesh(const uint8_t *data,
                           size_t length,
                           int positionAttributeID,
                           RayLoomDracoDecodedMesh *outMesh) {
    if (!data || length == 0 || !outMesh) {
        return -1;
    }
    ClearMesh(outMesh);

    draco::DecoderBuffer buffer;
    buffer.Init(reinterpret_cast<const char *>(data), length);

    draco::Decoder decoder;
    auto decoded = decoder.DecodeMeshFromBuffer(&buffer);
    if (!decoded.ok()) {
        return -2;
    }

    std::unique_ptr<draco::Mesh> mesh = std::move(decoded).value();
    const draco::PointAttribute *position =
        PositionAttribute(mesh.get(), positionAttributeID);
    if (!position || position->num_components() < 3) {
        return -3;
    }

    if (mesh->num_points() <= 0 || mesh->num_faces() <= 0) {
        return -4;
    }
    if (mesh->num_points() > std::numeric_limits<int>::max() ||
        mesh->num_faces() > std::numeric_limits<int>::max() / 3) {
        return -7;
    }

    const int vertexCount = static_cast<int>(mesh->num_points());
    const int faceCount = static_cast<int>(mesh->num_faces());
    const int indexCount = faceCount * 3;

    float *positions = static_cast<float *>(
        std::malloc(static_cast<size_t>(vertexCount) * 3 * sizeof(float)));
    uint32_t *indices = static_cast<uint32_t *>(
        std::malloc(static_cast<size_t>(indexCount) * sizeof(uint32_t)));
    if (!positions || !indices) {
        std::free(positions);
        std::free(indices);
        return -5;
    }

    for (draco::PointIndex point(0); point < mesh->num_points(); ++point) {
        float value[3] = {0.0f, 0.0f, 0.0f};
        if (!position->ConvertValue<float, 3>(position->mapped_index(point),
                                              value)) {
            std::free(positions);
            std::free(indices);
            return -6;
        }
        const size_t base = static_cast<size_t>(point.value()) * 3;
        positions[base] = value[0];
        positions[base + 1] = value[1];
        positions[base + 2] = value[2];
    }

    int writeIndex = 0;
    for (draco::FaceIndex face(0); face < mesh->num_faces(); ++face) {
        const draco::Mesh::Face &meshFace = mesh->face(face);
        for (int corner = 0; corner < 3; ++corner) {
            const int pointIndex = meshFace[corner].value();
            if (pointIndex < 0 || pointIndex >= vertexCount) {
                std::free(positions);
                std::free(indices);
                return -8;
            }
            indices[writeIndex++] = static_cast<uint32_t>(pointIndex);
        }
    }

    outMesh->vertexCount = vertexCount;
    outMesh->indexCount = indexCount;
    outMesh->positions = positions;
    outMesh->indices = indices;
    return 0;
}

void RayLoomDracoReleaseMesh(RayLoomDracoDecodedMesh *mesh) {
    if (!mesh) {
        return;
    }
    std::free(mesh->positions);
    std::free(mesh->indices);
    ClearMesh(mesh);
}
