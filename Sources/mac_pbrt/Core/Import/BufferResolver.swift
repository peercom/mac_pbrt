import Foundation
import simd

public enum GltfBufferResolverError: LocalizedError {
    case missingBuffer(Int)
    case invalidBufferURI(String)
    case invalidBufferView(Int)
    case invalidAccessor(Int)
    case unsupportedAccessorType(String)
    case unsupportedComponentType(Int)
    case outOfBounds

    public var errorDescription: String? {
        switch self {
        case .missingBuffer(let index): return "Missing buffer at index \(index)"
        case .invalidBufferURI(let uri): return "Invalid buffer URI: \(uri)"
        case .invalidBufferView(let index): return "Invalid bufferView index \(index)"
        case .invalidAccessor(let index): return "Invalid accessor index \(index)"
        case .unsupportedAccessorType(let type): return "Unsupported accessor type \(type)"
        case .unsupportedComponentType(let type): return "Unsupported accessor component type \(type)"
        case .outOfBounds: return "Buffer access out of bounds"
        }
    }
}

public final class GltfBufferResolver {
    private let document: GltfDocument
    private let baseURL: URL
    private let glbBinChunk: Data?
    private let debugLogging: Bool
    private var buffers: [Data] = []

    public init(document: GltfDocument, baseURL: URL, glbBinChunk: Data?, debugLogging: Bool = false) {
        self.document = document
        self.baseURL = baseURL
        self.glbBinChunk = glbBinChunk
        self.debugLogging = debugLogging
    }

    public func loadAllBuffers(report: inout ImportReport, sourceURL: URL?) throws {
        let defs = document.buffers ?? []
        buffers = Array(repeating: Data(), count: defs.count)

        for (index, buffer) in defs.enumerated() {
            if let uri = buffer.uri {
                if uri.hasPrefix("data:") {
                    buffers[index] = try decodeDataURI(uri)
                    debug("buffer[\(index)] loaded from data URI (\(buffers[index].count) bytes)")
                } else {
                    guard let bufferURL = resolveExternalResourceURL(uri: uri) else {
                        report.error("Failed to resolve external buffer URI \(uri).", fileURL: sourceURL)
                        throw GltfBufferResolverError.invalidBufferURI(uri)
                    }
                    debug("buffer[\(index)] resolving \(uri) -> \(bufferURL.path)")
                    guard let data = try? Data(contentsOf: bufferURL, options: .mappedIfSafe) else {
                        report.error("Failed to read external buffer \(uri) at \(bufferURL.path).", fileURL: sourceURL)
                        throw GltfBufferResolverError.invalidBufferURI(uri)
                    }
                    buffers[index] = data
                    debug("buffer[\(index)] loaded (\(data.count) bytes)")
                }
            } else if index == 0, let bin = glbBinChunk {
                buffers[index] = bin
                debug("buffer[\(index)] loaded from GLB BIN chunk (\(bin.count) bytes)")
            } else {
                report.error("Buffer \(index) has no URI and no GLB BIN chunk.", fileURL: sourceURL)
                throw GltfBufferResolverError.missingBuffer(index)
            }

            if buffers[index].count < buffer.byteLength {
                report.warning("Buffer \(index) byteLength exceeds loaded data size (declared \(buffer.byteLength), loaded \(buffers[index].count)).", fileURL: sourceURL)
            }
        }
    }

    public func resolveExternalResourceURL(uri: String) -> URL? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let absolute = URL(string: trimmed), absolute.scheme != nil {
            if absolute.isFileURL {
                return absolute
            }
            // Keep compatibility-first local import behavior; do not fetch remote resources.
            return nil
        }

        if let relative = URL(string: trimmed, relativeTo: baseURL) {
            return relative.standardizedFileURL
        }

        let normalizedSeparators = trimmed.replacingOccurrences(of: "\\", with: "/")
        let decoded = normalizedSeparators.removingPercentEncoding ?? normalizedSeparators
        let withoutFragment = decoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? decoded
        let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? withoutFragment

        return baseURL.appendingPathComponent(withoutQuery).standardizedFileURL
    }

    private func debug(_ message: String) {
        if debugLogging {
            DiagnosticsLogger().log(.debug, "[glTF Resolver] \(message)")
        }
    }

    public func bufferViewData(at index: Int) throws -> Data {
        let views = document.bufferViews ?? []
        guard index >= 0, index < views.count else {
            throw GltfBufferResolverError.invalidBufferView(index)
        }

        let view = views[index]
        guard view.buffer >= 0, view.buffer < buffers.count else {
            throw GltfBufferResolverError.missingBuffer(view.buffer)
        }

        let data = buffers[view.buffer]
        let start = view.byteOffset ?? 0
        guard start >= 0,
              view.byteLength >= 0,
              start <= data.count,
              view.byteLength <= data.count - start else {
            throw GltfBufferResolverError.outOfBounds
        }
        let end = start + view.byteLength
        return data.subdata(in: start..<end)
    }

    public func decodeVec2(accessorIndex: Int) throws -> [simd_float2] {
        let floats = try decodeFloatArray(accessorIndex: accessorIndex, expectedType: "VEC2")
        var out: [simd_float2] = []
        out.reserveCapacity(floats.count / 2)
        var i = 0
        while i + 1 < floats.count {
            out.append(simd_float2(floats[i], floats[i + 1]))
            i += 2
        }
        return out
    }

    public func decodeVec3(accessorIndex: Int) throws -> [simd_float3] {
        let floats = try decodeFloatArray(accessorIndex: accessorIndex, expectedType: "VEC3")
        var out: [simd_float3] = []
        out.reserveCapacity(floats.count / 3)
        var i = 0
        while i + 2 < floats.count {
            out.append(simd_float3(floats[i], floats[i + 1], floats[i + 2]))
            i += 3
        }
        return out
    }

    public func decodeVec4(accessorIndex: Int) throws -> [simd_float4] {
        let floats = try decodeFloatArray(accessorIndex: accessorIndex, expectedType: "VEC4")
        var out: [simd_float4] = []
        out.reserveCapacity(floats.count / 4)
        var i = 0
        while i + 3 < floats.count {
            out.append(simd_float4(floats[i], floats[i + 1], floats[i + 2], floats[i + 3]))
            i += 4
        }
        return out
    }

    public func decodeIndices(accessorIndex: Int) throws -> [UInt32] {
        let accessor = try accessorDef(at: accessorIndex)
        guard accessor.count >= 0 else {
            throw GltfBufferResolverError.outOfBounds
        }
        guard accessor.type == "SCALAR" else {
            throw GltfBufferResolverError.unsupportedAccessorType(accessor.type)
        }

        var output: [UInt32] = []
        if accessor.bufferView == nil {
            guard accessor.sparse != nil else {
                throw GltfBufferResolverError.invalidAccessor(accessorIndex)
            }
            output = [UInt32](repeating: 0, count: accessor.count)
        } else {
            // Accessors can be tightly packed or interleaved; layout is resolved once and reused per element.
            let (baseData, stride, startOffset) = try accessorDataLayout(accessor: accessor)
            output.reserveCapacity(accessor.count)

            for i in 0..<accessor.count {
                let elementOffset = startOffset + i * stride
                let value = try decodeIndexComponent(data: baseData,
                                                     at: elementOffset,
                                                     componentType: accessor.componentType)
                output.append(value)
            }
        }

        if let sparse = accessor.sparse {
            try applySparseScalarValues(&output, accessor: accessor, sparse: sparse)
        }
        return output
    }

    private func decodeFloatArray(accessorIndex: Int, expectedType: String) throws -> [Float] {
        let accessor = try accessorDef(at: accessorIndex)
        guard accessor.count >= 0 else {
            throw GltfBufferResolverError.outOfBounds
        }
        guard accessor.type == expectedType else {
            throw GltfBufferResolverError.unsupportedAccessorType(accessor.type)
        }

        let laneCount = lanes(for: expectedType)
        let componentSize = sizeOfComponent(accessor.componentType)
        var output = [Float](repeating: 0, count: accessor.count * laneCount)

        if accessor.bufferView == nil {
            guard accessor.sparse != nil else {
                throw GltfBufferResolverError.invalidAccessor(accessorIndex)
            }
        } else {
            // Stride comes from bufferView.byteStride when interleaved, otherwise element byte size.
            let (baseData, stride, startOffset) = try accessorDataLayout(accessor: accessor)

            for i in 0..<accessor.count {
                let elementOffset = startOffset + i * stride
                for lane in 0..<laneCount {
                    let compOffset = elementOffset + lane * componentSize
                    output[i * laneCount + lane] = try decodeComponentAsFloat(data: baseData,
                                                                              at: compOffset,
                                                                              componentType: accessor.componentType,
                                                                              normalized: accessor.normalized ?? false)
                }
            }
        }

        if let sparse = accessor.sparse {
            try applySparseFloatValues(&output, accessor: accessor, sparse: sparse, laneCount: laneCount)
        }
        return output
    }

    private func applySparseFloatValues(_ output: inout [Float],
                                        accessor: GltfAccessorDef,
                                        sparse: GltfAccessorSparseDef,
                                        laneCount: Int) throws {
        guard sparse.count >= 0 else {
            throw GltfBufferResolverError.outOfBounds
        }
        let sparseIndices = try decodeSparseIndices(sparse, accessorCount: accessor.count)
        let valuesData = try bufferViewData(at: sparse.values.bufferView)
        let componentSize = sizeOfComponent(accessor.componentType)
        let elementByteSize = laneCount * componentSize
        let startOffset = sparse.values.byteOffset ?? 0
        try validateSparseRange(startOffset: startOffset,
                                count: sparse.count,
                                stride: elementByteSize,
                                elementByteSize: elementByteSize,
                                dataCount: valuesData.count)

        for sparseElement in 0..<sparse.count {
            let targetIndex = sparseIndices[sparseElement]
            let elementOffset = startOffset + sparseElement * elementByteSize
            for lane in 0..<laneCount {
                let compOffset = elementOffset + lane * componentSize
                output[targetIndex * laneCount + lane] = try decodeComponentAsFloat(data: valuesData,
                                                                                    at: compOffset,
                                                                                    componentType: accessor.componentType,
                                                                                    normalized: accessor.normalized ?? false)
            }
        }
    }

    private func applySparseScalarValues(_ output: inout [UInt32],
                                         accessor: GltfAccessorDef,
                                         sparse: GltfAccessorSparseDef) throws {
        guard sparse.count >= 0 else {
            throw GltfBufferResolverError.outOfBounds
        }
        let sparseIndices = try decodeSparseIndices(sparse, accessorCount: accessor.count)
        let valuesData = try bufferViewData(at: sparse.values.bufferView)
        let componentSize = sizeOfComponent(accessor.componentType)
        let startOffset = sparse.values.byteOffset ?? 0
        try validateSparseRange(startOffset: startOffset,
                                count: sparse.count,
                                stride: componentSize,
                                elementByteSize: componentSize,
                                dataCount: valuesData.count)

        for sparseElement in 0..<sparse.count {
            let targetIndex = sparseIndices[sparseElement]
            let elementOffset = startOffset + sparseElement * componentSize
            output[targetIndex] = try decodeIndexComponent(data: valuesData,
                                                           at: elementOffset,
                                                           componentType: accessor.componentType)
        }
    }

    private func decodeSparseIndices(_ sparse: GltfAccessorSparseDef, accessorCount: Int) throws -> [Int] {
        guard let sparseAccessorCount = UInt32(exactly: accessorCount) else {
            throw GltfBufferResolverError.outOfBounds
        }
        let indicesData = try bufferViewData(at: sparse.indices.bufferView)
        let componentSize = sizeOfComponent(sparse.indices.componentType)
        let startOffset = sparse.indices.byteOffset ?? 0
        try validateSparseRange(startOffset: startOffset,
                                count: sparse.count,
                                stride: componentSize,
                                elementByteSize: componentSize,
                                dataCount: indicesData.count)

        var indices: [Int] = []
        indices.reserveCapacity(sparse.count)
        for sparseElement in 0..<sparse.count {
            let offset = startOffset + sparseElement * componentSize
            let indexValue = try decodeIndexComponent(data: indicesData,
                                                      at: offset,
                                                      componentType: sparse.indices.componentType)
            guard indexValue < sparseAccessorCount else {
                throw GltfBufferResolverError.outOfBounds
            }
            indices.append(Int(indexValue))
        }
        return indices
    }

    private func validateSparseRange(startOffset: Int,
                                     count: Int,
                                     stride: Int,
                                     elementByteSize: Int,
                                     dataCount: Int) throws {
        guard startOffset >= 0,
              count >= 0,
              stride >= elementByteSize,
              elementByteSize >= 0 else {
            throw GltfBufferResolverError.outOfBounds
        }
        if count == 0 {
            guard startOffset <= dataCount else {
                throw GltfBufferResolverError.outOfBounds
            }
            return
        }
        let lastIndex = count - 1
        guard lastIndex <= (Int.max - startOffset) / stride else {
            throw GltfBufferResolverError.outOfBounds
        }
        let lastElementOffset = startOffset + lastIndex * stride
        guard elementByteSize <= dataCount - lastElementOffset else {
            throw GltfBufferResolverError.outOfBounds
        }
    }

    private func accessorDataLayout(accessor: GltfAccessorDef) throws -> (data: Data, stride: Int, startOffset: Int) {
        guard let viewIndex = accessor.bufferView else {
            throw GltfBufferResolverError.invalidAccessor(-1)
        }
        let views = document.bufferViews ?? []
        guard viewIndex >= 0, viewIndex < views.count else {
            throw GltfBufferResolverError.invalidBufferView(viewIndex)
        }

        let view = views[viewIndex]
        let data = try bufferViewData(at: viewIndex)

        let laneCount = lanes(for: accessor.type)
        let elementByteSize = laneCount * sizeOfComponent(accessor.componentType)
        let stride = view.byteStride ?? elementByteSize
        let startOffset = accessor.byteOffset ?? 0

        // Validate once here so decode loops can stay branch-light and fast.
        if startOffset < 0 || startOffset > data.count || elementByteSize > data.count - startOffset {
            throw GltfBufferResolverError.outOfBounds
        }
        if stride < elementByteSize {
            throw GltfBufferResolverError.outOfBounds
        }
        if accessor.count > 0 {
            let lastIndex = accessor.count - 1
            guard lastIndex <= (Int.max - startOffset) / stride else {
                throw GltfBufferResolverError.outOfBounds
            }
            let lastElementOffset = startOffset + lastIndex * stride
            guard elementByteSize <= data.count - lastElementOffset else {
                throw GltfBufferResolverError.outOfBounds
            }
        }

        return (data, stride, startOffset)
    }

    private func decodeComponentAsFloat(data: Data,
                                        at offset: Int,
                                        componentType: Int,
                                        normalized: Bool) throws -> Float {
        switch componentType {
        case 5126: // FLOAT
            return try readFloat32(data, at: offset)
        case 5120: // BYTE
            let raw = Int8(bitPattern: try readUInt8(data, at: offset))
            if normalized { return max(-1, Float(raw) / 127.0) }
            return Float(raw)
        case 5121: // UNSIGNED_BYTE
            let raw = try readUInt8(data, at: offset)
            if normalized { return Float(raw) / 255.0 }
            return Float(raw)
        case 5122: // SHORT
            let raw = Int16(bitPattern: try readUInt16(data, at: offset))
            if normalized { return max(-1, Float(raw) / 32767.0) }
            return Float(raw)
        case 5123: // UNSIGNED_SHORT
            let raw = try readUInt16(data, at: offset)
            if normalized { return Float(raw) / 65535.0 }
            return Float(raw)
        case 5125: // UNSIGNED_INT
            let raw = try readUInt32(data, at: offset)
            if normalized { return Float(raw) / Float(UInt32.max) }
            return Float(raw)
        default:
            throw GltfBufferResolverError.unsupportedComponentType(componentType)
        }
    }

    private func decodeIndexComponent(data: Data, at offset: Int, componentType: Int) throws -> UInt32 {
        switch componentType {
        case 5121: // UNSIGNED_BYTE
            return UInt32(try readUInt8(data, at: offset))
        case 5123: // UNSIGNED_SHORT
            return UInt32(try readUInt16(data, at: offset))
        case 5125: // UNSIGNED_INT
            return try readUInt32(data, at: offset)
        default:
            throw GltfBufferResolverError.unsupportedComponentType(componentType)
        }
    }

    private func accessorDef(at index: Int) throws -> GltfAccessorDef {
        let accessors = document.accessors ?? []
        guard index >= 0, index < accessors.count else {
            throw GltfBufferResolverError.invalidAccessor(index)
        }
        return accessors[index]
    }

    private func lanes(for type: String) -> Int {
        switch type {
        case "SCALAR": return 1
        case "VEC2": return 2
        case "VEC3": return 3
        case "VEC4": return 4
        case "MAT2": return 4
        case "MAT3": return 9
        case "MAT4": return 16
        default: return 1
        }
    }

    private func sizeOfComponent(_ componentType: Int) -> Int {
        switch componentType {
        case 5120, 5121: return 1
        case 5122, 5123: return 2
        case 5125, 5126: return 4
        default: return 4
        }
    }

    private func decodeDataURI(_ uri: String) throws -> Data {
        guard let comma = uri.firstIndex(of: ",") else {
            throw GltfBufferResolverError.invalidBufferURI(uri)
        }

        let meta = uri[..<comma]
        let payload = String(uri[uri.index(after: comma)...])

        if meta.contains(";base64"), let data = Data(base64Encoded: payload) {
            return data
        }

        return Data(payload.utf8)
    }

    private func readUInt8(_ data: Data, at offset: Int) throws -> UInt8 {
        guard hasBytes(data, at: offset, count: 1) else {
            throw GltfBufferResolverError.outOfBounds
        }
        return data[data.startIndex + offset]
    }

    private func readUInt16(_ data: Data, at offset: Int) throws -> UInt16 {
        guard hasBytes(data, at: offset, count: 2) else {
            throw GltfBufferResolverError.outOfBounds
        }
        return data.withUnsafeBytes { raw in
            UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        }
    }

    private func readUInt32(_ data: Data, at offset: Int) throws -> UInt32 {
        guard hasBytes(data, at: offset, count: 4) else {
            throw GltfBufferResolverError.outOfBounds
        }
        return data.withUnsafeBytes { raw in
            UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }

    private func readFloat32(_ data: Data, at offset: Int) throws -> Float {
        guard hasBytes(data, at: offset, count: 4) else {
            throw GltfBufferResolverError.outOfBounds
        }
        return data.withUnsafeBytes { raw in
            let bits = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            return Float(bitPattern: bits)
        }
    }

    private func hasBytes(_ data: Data, at offset: Int, count: Int) -> Bool {
        offset >= 0 && count >= 0 && offset <= data.count && count <= data.count - offset
    }
}
