import Foundation
import simd

public enum GltfBufferError: LocalizedError {
    case invalidBufferIndex(Int)
    case invalidBufferViewIndex(Int)
    case bufferLengthMismatch(expected: Int, actual: Int)
    case missingBufferURI(index: Int)
    case missingGLBBinChunk(index: Int)
    case invalidAccessorIndex(Int)
    case unsupportedAccessorType(String)
    case unsupportedComponentType(Int)
    case sparseAccessorsUnsupported
    case accessorOutOfBounds

    public var errorDescription: String? {
        switch self {
        case .invalidBufferIndex(let i): return "Invalid buffer index: \(i)"
        case .invalidBufferViewIndex(let i): return "Invalid bufferView index: \(i)"
        case .bufferLengthMismatch(let expected, let actual): return "Buffer length mismatch, expected \(expected) bytes, got \(actual)"
        case .missingBufferURI(let index): return "Missing URI for .gltf buffer at index \(index)"
        case .missingGLBBinChunk(let index): return "GLB buffer \(index) references BIN chunk but no BIN chunk exists"
        case .invalidAccessorIndex(let i): return "Invalid accessor index: \(i)"
        case .unsupportedAccessorType(let t): return "Unsupported accessor type: \(t)"
        case .unsupportedComponentType(let c): return "Unsupported component type: \(c)"
        case .sparseAccessorsUnsupported: return "Sparse accessors are not supported in this importer iteration"
        case .accessorOutOfBounds: return "Accessor reads out of bounds"
        }
    }
}

public final class GltfBufferResolver {
    private let document: GltfDocument
    private let baseURL: URL
    private let glbBinChunk: Data?
    private var cachedBuffers: [Int: Data] = [:]

    public init(document: GltfDocument, baseURL: URL, glbBinChunk: Data?) {
        self.document = document
        self.baseURL = baseURL
        self.glbBinChunk = glbBinChunk
    }

    public func loadAllBuffers(report: inout ImportReport, sourceURL: URL?) throws {
        let count = document.buffers?.count ?? 0
        for index in 0..<count {
            do {
                _ = try bufferData(at: index)
            } catch {
                report.error(error.localizedDescription, fileURL: sourceURL, jsonPointer: "/buffers/\(index)")
                throw error
            }
        }
    }

    public func bufferData(at index: Int) throws -> Data {
        if let data = cachedBuffers[index] {
            return data
        }

        guard let buffers = document.buffers, index >= 0, index < buffers.count else {
            throw GltfBufferError.invalidBufferIndex(index)
        }

        let descriptor = buffers[index]
        let data: Data

        if let uri = descriptor.uri {
            if uri.hasPrefix("data:") {
                data = try decodeDataURI(uri)
            } else {
                let absolute = baseURL.appendingPathComponent(uri)
                data = try Data(contentsOf: absolute)
            }
        } else {
            guard let glbBinChunk else {
                throw GltfBufferError.missingGLBBinChunk(index: index)
            }
            data = glbBinChunk
        }

        guard data.count >= descriptor.byteLength else {
            throw GltfBufferError.bufferLengthMismatch(expected: descriptor.byteLength, actual: data.count)
        }

        cachedBuffers[index] = data
        return data
    }

    public func bufferViewData(at index: Int) throws -> Data {
        guard let bufferViews = document.bufferViews, index >= 0, index < bufferViews.count else {
            throw GltfBufferError.invalidBufferViewIndex(index)
        }

        let view = bufferViews[index]
        let raw = try bufferData(at: view.buffer)
        let start = view.byteOffset ?? 0
        let end = start + view.byteLength

        guard start >= 0, end <= raw.count else {
            throw GltfBufferError.accessorOutOfBounds
        }

        return raw.subdata(in: start..<end)
    }

    public func decodeIndices(accessorIndex: Int) throws -> [UInt32] {
        let info = try accessorInfo(index: accessorIndex)
        guard info.type == .scalar else {
            throw GltfBufferError.unsupportedAccessorType("indices must be SCALAR")
        }

        var output: [UInt32] = []
        output.reserveCapacity(info.count)

        for i in 0..<info.count {
            let base = info.byteOffset + i * info.byteStride
            let value = try readUIntComponent(from: info.viewData, offset: base, componentType: info.componentType)
            output.append(value)
        }
        return output
    }

    public func decodeVec2(accessorIndex: Int) throws -> [simd_float2] {
        let info = try accessorInfo(index: accessorIndex)
        guard info.type == .vec2 else {
            throw GltfBufferError.unsupportedAccessorType("expected VEC2")
        }

        var output = [simd_float2](repeating: .zero, count: info.count)
        for i in 0..<info.count {
            let base = info.byteOffset + i * info.byteStride
            output[i] = simd_float2(
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 0, componentType: info.componentType, normalized: info.normalized),
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 1, componentType: info.componentType, normalized: info.normalized)
            )
        }
        return output
    }

    public func decodeVec3(accessorIndex: Int) throws -> [simd_float3] {
        let info = try accessorInfo(index: accessorIndex)
        guard info.type == .vec3 else {
            throw GltfBufferError.unsupportedAccessorType("expected VEC3")
        }

        var output = [simd_float3](repeating: .zero, count: info.count)
        for i in 0..<info.count {
            let base = info.byteOffset + i * info.byteStride
            output[i] = simd_float3(
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 0, componentType: info.componentType, normalized: info.normalized),
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 1, componentType: info.componentType, normalized: info.normalized),
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 2, componentType: info.componentType, normalized: info.normalized)
            )
        }
        return output
    }

    public func decodeVec4(accessorIndex: Int) throws -> [simd_float4] {
        let info = try accessorInfo(index: accessorIndex)
        guard info.type == .vec4 else {
            throw GltfBufferError.unsupportedAccessorType("expected VEC4")
        }

        var output = [simd_float4](repeating: .zero, count: info.count)
        for i in 0..<info.count {
            let base = info.byteOffset + i * info.byteStride
            output[i] = simd_float4(
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 0, componentType: info.componentType, normalized: info.normalized),
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 1, componentType: info.componentType, normalized: info.normalized),
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 2, componentType: info.componentType, normalized: info.normalized),
                try readFloatComponent(from: info.viewData, offset: base + info.componentSize * 3, componentType: info.componentType, normalized: info.normalized)
            )
        }
        return output
    }

    public func decodeMat4(accessorIndex: Int) throws -> [simd_float4x4] {
        let info = try accessorInfo(index: accessorIndex)
        guard info.type == .mat4 else {
            throw GltfBufferError.unsupportedAccessorType("expected MAT4")
        }

        var output = [simd_float4x4](repeating: matrix_identity_float4x4, count: info.count)
        for i in 0..<info.count {
            let base = info.byteOffset + i * info.byteStride
            var scalars = [Float](repeating: 0, count: 16)
            for c in 0..<16 {
                scalars[c] = try readFloatComponent(
                    from: info.viewData,
                    offset: base + info.componentSize * c,
                    componentType: info.componentType,
                    normalized: info.normalized
                )
            }
            output[i] = simd_float4x4(
                simd_float4(scalars[0], scalars[1], scalars[2], scalars[3]),
                simd_float4(scalars[4], scalars[5], scalars[6], scalars[7]),
                simd_float4(scalars[8], scalars[9], scalars[10], scalars[11]),
                simd_float4(scalars[12], scalars[13], scalars[14], scalars[15])
            )
        }

        return output
    }

    private struct AccessorInfo {
        enum ValueType: String {
            case scalar = "SCALAR"
            case vec2 = "VEC2"
            case vec3 = "VEC3"
            case vec4 = "VEC4"
            case mat4 = "MAT4"

            var componentCount: Int {
                switch self {
                case .scalar: return 1
                case .vec2: return 2
                case .vec3: return 3
                case .vec4: return 4
                case .mat4: return 16
                }
            }
        }

        let count: Int
        let componentType: Int
        let componentSize: Int
        let normalized: Bool
        let type: ValueType
        let viewData: Data
        let byteOffset: Int
        let byteStride: Int
    }

    private func accessorInfo(index: Int) throws -> AccessorInfo {
        guard let accessors = document.accessors, index >= 0, index < accessors.count else {
            throw GltfBufferError.invalidAccessorIndex(index)
        }

        let accessor = accessors[index]
        if accessor.sparse != nil {
            throw GltfBufferError.sparseAccessorsUnsupported
        }

        guard let bufferViewIndex = accessor.bufferView else {
            throw GltfBufferError.unsupportedAccessorType("sparse or no-bufferView accessor unsupported")
        }

        let viewData = try bufferViewData(at: bufferViewIndex)
        guard let valueType = AccessorInfo.ValueType(rawValue: accessor.type) else {
            throw GltfBufferError.unsupportedAccessorType(accessor.type)
        }

        let componentSize = try byteSize(componentType: accessor.componentType)
        let elementSize = componentSize * valueType.componentCount

        let view = try validatedBufferView(index: bufferViewIndex)
        let stride = view.byteStride ?? elementSize
        let accessorByteOffset = accessor.byteOffset ?? 0

        let maxOffset = accessorByteOffset + stride * max(0, accessor.count - 1) + elementSize
        guard maxOffset <= viewData.count else {
            throw GltfBufferError.accessorOutOfBounds
        }

        return AccessorInfo(
            count: accessor.count,
            componentType: accessor.componentType,
            componentSize: componentSize,
            normalized: accessor.normalized ?? false,
            type: valueType,
            viewData: viewData,
            byteOffset: accessorByteOffset,
            byteStride: stride
        )
    }

    private func validatedBufferView(index: Int) throws -> GltfBufferView {
        guard let bufferViews = document.bufferViews, index >= 0, index < bufferViews.count else {
            throw GltfBufferError.invalidBufferViewIndex(index)
        }
        return bufferViews[index]
    }

    private func byteSize(componentType: Int) throws -> Int {
        switch componentType {
        case 5120, 5121: return 1
        case 5122, 5123: return 2
        case 5125, 5126: return 4
        default: throw GltfBufferError.unsupportedComponentType(componentType)
        }
    }

    private func readFloatComponent(from data: Data, offset: Int, componentType: Int, normalized: Bool) throws -> Float {
        switch componentType {
        case 5126: // FLOAT
            return readFloat32LE(data, offset: offset)
        case 5120: // BYTE
            let v = Int8(bitPattern: data[offset])
            if normalized { return max(Float(v) / 127.0, -1.0) }
            return Float(v)
        case 5121: // UNSIGNED_BYTE
            let v = data[offset]
            if normalized { return Float(v) / 255.0 }
            return Float(v)
        case 5122: // SHORT
            let raw = readUInt16LE(data, offset: offset)
            let v = Int16(bitPattern: raw)
            if normalized { return max(Float(v) / 32767.0, -1.0) }
            return Float(v)
        case 5123: // UNSIGNED_SHORT
            let v = readUInt16LE(data, offset: offset)
            if normalized { return Float(v) / 65535.0 }
            return Float(v)
        case 5125: // UNSIGNED_INT
            let v = readUInt32LE(data, offset: offset)
            if normalized { return Float(v) / Float(UInt32.max) }
            return Float(v)
        default:
            throw GltfBufferError.unsupportedComponentType(componentType)
        }
    }

    private func readUIntComponent(from data: Data, offset: Int, componentType: Int) throws -> UInt32 {
        switch componentType {
        case 5121:
            return UInt32(data[offset])
        case 5123:
            return UInt32(readUInt16LE(data, offset: offset))
        case 5125:
            return readUInt32LE(data, offset: offset)
        default:
            throw GltfBufferError.unsupportedComponentType(componentType)
        }
    }

    private func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset]) |
        (UInt32(data[offset + 1]) << 8) |
        (UInt32(data[offset + 2]) << 16) |
        (UInt32(data[offset + 3]) << 24)
    }

    private func readFloat32LE(_ data: Data, offset: Int) -> Float {
        Float(bitPattern: readUInt32LE(data, offset: offset))
    }

    private func decodeDataURI(_ uri: String) throws -> Data {
        guard let comma = uri.firstIndex(of: ",") else {
            throw GltfBufferError.missingBufferURI(index: -1)
        }
        let meta = uri[..<comma]
        let payload = String(uri[uri.index(after: comma)...])

        if meta.contains(";base64") {
            guard let decoded = Data(base64Encoded: payload) else {
                throw GltfBufferError.missingBufferURI(index: -1)
            }
            return decoded
        }

        return Data(payload.utf8)
    }
}
