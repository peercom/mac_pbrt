import Foundation
import simd

public class PLYParser {
    public enum PLYFormat {
        case ascii
        case binaryLittleEndian
        case binaryBigEndian
    }
    
    enum PropertyType: String {
        case char, uchar, int8, uint8
        case short, ushort, int16, uint16
        case int, uint, int32, uint32
        case float, float32
        case double, float64
        
        var byteSize: Int {
            switch self {
            case .char, .uchar, .int8, .uint8: return 1
            case .short, .ushort, .int16, .uint16: return 2
            case .int, .uint, .int32, .uint32: return 4
            case .float, .float32: return 4
            case .double, .float64: return 8
            }
        }
    }
    
    struct Property {
        let name: String
        let type: PropertyType
        let isList: Bool
        let listCountType: PropertyType?
    }
    
    struct Element {
        let name: String
        let count: Int
        var properties: [Property] = []
    }

    private struct ASCIIDataScanner {
        let data: Data
        var index: Int
        var scratch: [CChar] = Array(repeating: 0, count: 64)

        mutating func scanInt() -> Int? {
            guard prepareToken() else { return nil }
            var end: UnsafeMutablePointer<CChar>? = nil
            return scratch.withUnsafeMutableBufferPointer { buf -> Int? in
                guard let baseAddress = buf.baseAddress else { return nil }
                let value = Int(strtol(baseAddress, &end, 10))
                guard let end, end != baseAddress else { return nil }
                return value
            }
        }

        mutating func scanFloat() -> Float? {
            guard prepareToken() else { return nil }
            var end: UnsafeMutablePointer<CChar>? = nil
            return scratch.withUnsafeMutableBufferPointer { buf -> Float? in
                guard let baseAddress = buf.baseAddress else { return nil }
                let value = strtof(baseAddress, &end)
                guard let end, end != baseAddress else { return nil }
                return value
            }
        }

        private mutating func prepareToken() -> Bool {
            skipWhitespace()
            guard index < data.count else { return false }
            let start = index
            while index < data.count && !Self.isWhitespace(data[index]) {
                index += 1
            }
            let length = index - start
            guard length > 0 else { return false }
            if scratch.count < length + 1 {
                scratch = Array(repeating: 0, count: max(length + 1, scratch.count * 2))
            }
            for i in 0..<length {
                scratch[i] = CChar(bitPattern: data[start + i])
            }
            scratch[length] = 0
            return true
        }

        private mutating func skipWhitespace() {
            while index < data.count && Self.isWhitespace(data[index]) {
                index += 1
            }
        }

        private static func isWhitespace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
        }
    }
    
    /// `quadsAsPatches`: pbrt-v4 turns four-sided faces into bilinear patches, except
    /// when the mesh is displaced (TriQuadMesh::ConvertToOnlyTriangles).
    public static func parse(url: URL, reverseOrientation: Bool = false, quadsAsPatches: Bool = true) -> TriangleMesh? {
        parseWithFaces(url: url, reverseOrientation: reverseOrientation, quadsAsPatches: quadsAsPatches)?.mesh
    }

    /// Also returns how many of the mesh's triangles, in order, belong to each face of the
    /// file: pbrt-v4 makes every triangle and every quad a shape of its own, which matters
    /// when an area light's "power" is spread over each shape's area.
    public static func parseWithFaces(url: URL, reverseOrientation: Bool = false,
                                      quadsAsPatches: Bool = true) -> (mesh: TriangleMesh, trianglesPerFace: [Int])? {
        let data: Data
        do {
            data = try loadPLYData(url)
        } catch {
            DiagnosticsLogger().log("Error: Could not read PLY file at \(url): \(error)")
            return nil
        }
        
        var format: PLYFormat = .ascii
        var elements: [Element] = []
        var headerEndOffset = 0
        
        // 1. Parse header
        if !parseHeader(data: data, format: &format, elements: &elements, endOffset: &headerEndOffset) {
            return nil
        }
        
        // 2. Parse data
        return parseData(data: data, format: format, elements: elements, startOffset: headerEndOffset,
                         reverseOrientation: reverseOrientation, quadsAsPatches: quadsAsPatches)
    }

    private static func loadPLYData(_ url: URL) throws -> Data {
        return try loadDataFromPossiblyGzippedFile(url)
    }
    
    private static func parseHeader(data: Data, format: inout PLYFormat, elements: inout [Element], endOffset: inout Int) -> Bool {
        let endHeaderStr = "end_header"
        guard let endHeaderData = endHeaderStr.data(using: .ascii),
              let endRange = data.range(of: endHeaderData) else {
            DiagnosticsLogger().log("Error: Could not find end_header in PLY file")
            return false
        }
        
        var headerEndIdx = endRange.upperBound
        if headerEndIdx < data.count && data[headerEndIdx] == 13 { headerEndIdx += 1 } // \r
        if headerEndIdx < data.count && data[headerEndIdx] == 10 { headerEndIdx += 1 } // \n
        
        endOffset = headerEndIdx
        
        let headerData = data[..<headerEndIdx]
        let headerString = String(decoding: headerData, as: UTF8.self)
        let lines = headerString.components(separatedBy: .newlines)
        
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "ply" else {
            DiagnosticsLogger().log("Error: Invalid PLY magic number")
            return false
        }
        
        var currentElement: Element?
        
        for line in lines {
            let ln = line.trimmingCharacters(in: .whitespaces)
            
            if ln.isEmpty || ln.hasPrefix("comment ") || ln.hasPrefix("obj_info ") {
                continue
            }
            
            let tokens = ln.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if tokens.isEmpty { continue }
            
            switch tokens[0] {
            case "format":
                if tokens.count >= 2 {
                    switch tokens[1] {
                    case "ascii": format = .ascii
                    case "binary_little_endian": format = .binaryLittleEndian
                    case "binary_big_endian": format = .binaryBigEndian
                    default: break
                    }
                }
            case "element":
                if tokens.count >= 3 {
                    if let current = currentElement {
                        elements.append(current)
                    }
                    currentElement = Element(name: tokens[1], count: Int(tokens[2]) ?? 0)
                }
            case "property":
                if tokens.count >= 3 {
                    if tokens[1] == "list" && tokens.count >= 5 {
                        if let countType = PropertyType(rawValue: tokens[2]),
                           let type = PropertyType(rawValue: tokens[3]) {
                            currentElement?.properties.append(Property(name: tokens[4], type: type, isList: true, listCountType: countType))
                        }
                    } else {
                        if let type = PropertyType(rawValue: tokens[1]) {
                            currentElement?.properties.append(Property(name: tokens[2], type: type, isList: false, listCountType: nil))
                        }
                    }
                }
            case "end_header":
                if let current = currentElement {
                    elements.append(current)
                }
                return true
            default: break
            }
        }
        
        return false
    }
    
    private static func parseData(data: Data, format: PLYFormat, elements: [Element], startOffset: Int, reverseOrientation: Bool, quadsAsPatches: Bool) -> (mesh: TriangleMesh, trianglesPerFace: [Int])? {
        var vertices: [Point3f] = []
        var normals: [Normal3f]? = nil
        var uvs: [(u: Float, v: Float)]? = nil
        var indices: [Int] = []
        // Four-sided faces in pbrt's patch corner order (p00, p10, p01, p11).
        var quads: [Int] = []
        // pbrt-v4 ignores faces that are neither triangles nor quads.
        var ignoredFaces = 0
        func addFace(_ face: [Int]) {
            switch face.count {
            case 3:
                indices.append(contentsOf: face)
            case 4:
                quads.append(contentsOf: [face[0], face[1], face[3], face[2]])
            default:
                ignoredFaces += 1
            }
        }

        if let vertexElement = elements.first(where: { $0.name == "vertex" }) {
            vertices.reserveCapacity(vertexElement.count)
            let hasNormals = vertexElement.properties.contains { ["nx", "ny", "nz"].contains($0.name) }
            let hasUVs = vertexElement.properties.contains { ["u", "s", "texture_u", "texture_s", "v", "t", "texture_v", "texture_t"].contains($0.name) }
            if hasNormals {
                normals = []
                normals?.reserveCapacity(vertexElement.count)
            }
            if hasUVs {
                uvs = []
                uvs?.reserveCapacity(vertexElement.count)
            }
        }
        if let faceElement = elements.first(where: { $0.name == "face" }) {
            indices.reserveCapacity(faceElement.count * 6)
        }
        
        if format == .ascii {
            var scanner = ASCIIDataScanner(data: data, index: startOffset)
            
            for element in elements {
                if element.name == "vertex" {
                    for _ in 0..<element.count {
                        var x: Float = 0, y: Float = 0, z: Float = 0
                        var nx: Float = 0, ny: Float = 0, nz: Float = 0
                        var u: Float = 0, v: Float = 0
                        
                        var hasNormal = false
                        var hasUV = false
                        
                        for prop in element.properties {
                            var val: Float = 0
                            if let f = scanner.scanFloat() { val = f }
                            
                            switch prop.name {
                            case "x": x = val
                            case "y": y = val
                            case "z": z = val
                            case "nx": nx = val; hasNormal = true
                            case "ny": ny = val
                            case "nz": nz = val
                            case "u", "s", "texture_u", "texture_s": u = val; hasUV = true
                            case "v", "t", "texture_v", "texture_t": v = val
                            default: break
                            }
                        }
                        vertices.append(Point3f(x, y, z))
                        if hasNormal { normals?.append(Normal3f(nx, ny, nz)) }
                        if hasUV { uvs?.append((u, v)) }
                    }
                    if normals?.count == 0 { normals = nil }
                    if uvs?.count == 0 { uvs = nil }
                } else if element.name == "face" {
                    for _ in 0..<element.count {
                        for prop in element.properties {
                            if prop.isList {
                                guard let count = scanner.scanInt(), count >= 0 else { return nil }
                                if prop.name != "vertex_indices" && prop.name != "vertex_index" {
                                    for _ in 0..<count {
                                        guard scanner.scanFloat() != nil else { return nil }
                                    }
                                } else {
                                    var face: [Int] = []
                                    face.reserveCapacity(min(count, 8))
                                    for _ in 0..<count {
                                        guard let index = scanner.scanInt() else { return nil }
                                        if face.count < 5 { face.append(index) }
                                    }
                                    addFace(face)
                                }
                            } else {
                                _ = scanner.scanFloat()
                            }
                        }
                    }
                } else {
                    // Skip other elements
                    for _ in 0..<element.count {
                        for prop in element.properties {
                            if prop.isList {
                                var count = 0
                                if let c = scanner.scanInt() { count = c }
                                for _ in 0..<count { _ = scanner.scanFloat() }
                            } else {
                                _ = scanner.scanFloat()
                            }
                        }
                    }
                }
            }
        } else {
            let decoded = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
                // Read Binary (Little/Big Endian)
                var offset = startOffset
                let isLittle = format == .binaryLittleEndian

                var truncated = false
                func readInt(_ type: PropertyType) -> Int {
                    guard offset <= bytes.count - type.byteSize else { truncated = true; return 0 }
                    var val: Int = 0
                    switch type {
                    case .char, .int8: val = Int(Int8(bitPattern: bytes[offset]))
                    case .uchar, .uint8: val = Int(bytes[offset])
                    case .short, .int16:
                        let v = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                        val = isLittle ? Int(Int16(littleEndian: v)) : Int(Int16(bigEndian: v))
                    case .ushort, .uint16:
                        let v = bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                        val = isLittle ? Int(UInt16(littleEndian: v)) : Int(UInt16(bigEndian: v))
                    case .int, .int32:
                        let v = bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self)
                        val = isLittle ? Int(Int32(littleEndian: v)) : Int(Int32(bigEndian: v))
                    case .uint, .uint32:
                        let v = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                        val = isLittle ? Int(UInt32(littleEndian: v)) : Int(UInt32(bigEndian: v))
                    default: break
                    }
                    offset += type.byteSize
                    return val
                }

                func readFloat(_ type: PropertyType) -> Float {
                    guard offset <= bytes.count - type.byteSize else { truncated = true; return 0 }
                    var val: Float = 0
                    switch type {
                    case .float, .float32:
                        let v = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                        val = Float(bitPattern: isLittle ? UInt32(littleEndian: v) : UInt32(bigEndian: v))
                    case .double, .float64:
                        let v = bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                        val = Float(Double(bitPattern: isLittle ? UInt64(littleEndian: v) : UInt64(bigEndian: v)))
                    case .char, .uchar, .int8, .uint8, .short, .ushort, .int16, .uint16, .int, .uint, .int32, .uint32:
                        val = Float(readInt(type))
                        offset -= type.byteSize // readInt advances offset, revert since readFloat will advance it next
                    }
                    offset += type.byteSize
                    return val
                }

                for element in elements {
                    guard element.count >= 0 else { return false }
                    if element.name == "vertex" {
                        // Packed float positions, normals and UVs are common in binary PLY.
                        // Resolve the layout and bounds once for the entire vertex block.
                        let names = element.properties.map(\.name)
                        let hasNormals = names.dropFirst(3).starts(with: ["nx", "ny", "nz"])
                        let uvIndex = hasNormals ? 6 : 3
                        let uvNames = names.dropFirst(uvIndex)
                        let hasUVs = uvNames.elementsEqual(["u", "v"]) || uvNames.elementsEqual(["s", "t"]) ||
                                     uvNames.elementsEqual(["texture_u", "texture_v"]) ||
                                     uvNames.elementsEqual(["texture_s", "texture_t"])
                        if isLittle, names.starts(with: ["x", "y", "z"]),
                           names.count == uvIndex + (hasUVs ? 2 : 0),
                           element.properties.allSatisfy({ !$0.isList && ($0.type == .float || $0.type == .float32) }) {
                            let stride = names.count * MemoryLayout<Float>.size
                            guard offset <= bytes.count, element.count <= (bytes.count - offset) / stride else { return false }
                            func component(_ index: Int) -> Float {
                                let bits = bytes.loadUnaligned(fromByteOffset: offset + 4 * index, as: UInt32.self)
                                return Float(bitPattern: UInt32(littleEndian: bits))
                            }
                            for _ in 0..<element.count {
                                vertices.append(Point3f(component(0), component(1), component(2)))
                                if hasNormals { normals?.append(Normal3f(component(3), component(4), component(5))) }
                                if hasUVs { uvs?.append((component(uvIndex), component(uvIndex + 1))) }
                                offset += stride
                            }
                            continue
                        }
                        for _ in 0..<element.count {
                            guard !truncated, offset <= bytes.count else { return false }
                            var x: Float = 0, y: Float = 0, z: Float = 0
                            var nx: Float = 0, ny: Float = 0, nz: Float = 0
                            var u: Float = 0, v: Float = 0
                            var hasNormal = false
                            var hasUV = false

                            for prop in element.properties {
                                let val = readFloat(prop.type)
                                switch prop.name {
                                case "x": x = val
                                case "y": y = val
                                case "z": z = val
                                case "nx": nx = val; hasNormal = true
                                case "ny": ny = val
                                case "nz": nz = val
                                case "u", "s", "texture_u", "texture_s": u = val; hasUV = true
                                case "v", "t", "texture_v", "texture_t": v = val
                                default: break
                                }
                            }
                            vertices.append(Point3f(x, y, z))
                            if hasNormal { normals?.append(Normal3f(nx, ny, nz)) }
                            if hasUV { uvs?.append((u, v)) }
                        }
                        if normals?.count == 0 { normals = nil }
                        if uvs?.count == 0 { uvs = nil }
                    } else if element.name == "face" {
                        for _ in 0..<element.count {
                            guard !truncated, offset <= bytes.count else { return false }
                            for prop in element.properties {
                                if prop.isList, let countType = prop.listCountType {
                                    let count = readInt(countType)
                                    guard count >= 0, count <= (bytes.count - offset) / prop.type.byteSize else { return false }
                                    if prop.name != "vertex_indices" && prop.name != "vertex_index" {
                                        offset += count * prop.type.byteSize
                                    } else {
                                        var face: [Int] = []
                                        face.reserveCapacity(min(count, 8))
                                        for _ in 0..<count {
                                            let index = readInt(prop.type)
                                            if face.count < 5 { face.append(index) }
                                        }
                                        addFace(face)
                                    }
                                } else {
                                    offset += prop.type.byteSize
                                }
                            }
                        }
                    } else {
                        for _ in 0..<element.count {
                            guard !truncated, offset <= bytes.count else { return false }
                            for prop in element.properties {
                                if prop.isList, let countType = prop.listCountType {
                                    let count = readInt(countType)
                                    guard count >= 0, count <= (bytes.count - offset) / prop.type.byteSize else { return false }
                                    offset += count * prop.type.byteSize
                                } else {
                                    offset += prop.type.byteSize
                                }
                            }
                        }
                    }
                }
                return !truncated && offset <= bytes.count
            }
            guard decoded else { return nil }
        }
        
        if ignoredFaces > 0 {
            DiagnosticsLogger().log("Warning: PLY file has \(ignoredFaces) face(s) with fewer than 3 or more than 4 vertices; ignored (as in pbrt).")
        }
        guard indices.allSatisfy({ $0 >= 0 && $0 < vertices.count }),
              quads.allSatisfy({ $0 >= 0 && $0 < vertices.count }) else { return nil }
        if normals?.count != vertices.count { normals = nil }
        if uvs?.count != vertices.count { uvs = nil }

        var trianglesPerFace = [Int](repeating: 1, count: indices.count / 3)
        if quadsAsPatches {
            trianglesPerFace += BilinearPatchTessellation.append(quadIndices: quads, p: &vertices, n: &normals, uv: &uvs,
                                                                 triIndices: &indices)
        } else {
            // A displaced mesh is triangles only (TriQuadMesh::ConvertToOnlyTriangles).
            trianglesPerFace += [Int](repeating: 1, count: quads.count / 2)
            for q in stride(from: 0, to: quads.count, by: 4) {
                indices.append(contentsOf: [quads[q], quads[q + 1], quads[q + 3],
                                            quads[q], quads[q + 3], quads[q + 2]])
            }
        }

        let nTriangles = indices.count / 3
        if nTriangles == 0 {
            DiagnosticsLogger().log("Warning: PLY file had no recognizable triangles")
            return nil
        }

        return (TriangleMesh(
            nTriangles: nTriangles,
            nVertices: vertices.count,
            vertexIndices: indices,
            p: vertices,
            n: normals,
            uv: uvs,
            reverseOrientation: reverseOrientation
        ), trianglesPerFace)
    }
}
