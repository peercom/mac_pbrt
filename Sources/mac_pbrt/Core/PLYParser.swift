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
    
    public static func parse(url: URL, reverseOrientation: Bool = false) -> TriangleMesh? {
        let isGZipped = url.pathExtension.lowercased() == "gz"
        
        let data: Data
        if isGZipped {
            print("Decompressing GZ: \(url.lastPathComponent)")
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
            task.arguments = ["-c", url.path]
            
            let pipe = Pipe()
            task.standardOutput = pipe
            
            do {
                try task.run()
                let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                
                guard task.terminationStatus == 0 else {
                    print("Error: gunzip failed with status \(task.terminationStatus) on \(url)")
                    return nil
                }
                data = outputData
            } catch {
                print("Error: Could not decompress \(url): \(error)")
                return nil
            }
        } else {
            guard let fileData = try? Data(contentsOf: url) else {
                print("Error: Could not read PLY file at \(url)")
                return nil
            }
            data = fileData
        }
        
        var format: PLYFormat = .ascii
        var elements: [Element] = []
        var headerEndOffset = 0
        
        // 1. Parse header
        if !parseHeader(data: data, format: &format, elements: &elements, endOffset: &headerEndOffset) {
            return nil
        }
        
        // 2. Parse data
        return parseData(data: data, format: format, elements: elements, startOffset: headerEndOffset, reverseOrientation: reverseOrientation)
    }
    
    private static func parseHeader(data: Data, format: inout PLYFormat, elements: inout [Element], endOffset: inout Int) -> Bool {
        let endHeaderStr = "end_header"
        guard let endHeaderData = endHeaderStr.data(using: .ascii),
              let endRange = data.range(of: endHeaderData) else {
            print("Error: Could not find end_header in PLY file")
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
            print("Error: Invalid PLY magic number")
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
    
    private static func parseData(data: Data, format: PLYFormat, elements: [Element], startOffset: Int, reverseOrientation: Bool) -> TriangleMesh? {
        var vertices: [Point3f] = []
        var normals: [Normal3f]? = nil
        var uvs: [(u: Float, v: Float)]? = nil
        var indices: [Int] = []
        
        if format == .ascii {
            // Read ASCII
            guard let text = String(data: data[startOffset...], encoding: .ascii) else { return nil }
            let scanner = Scanner(string: text)
            scanner.charactersToBeSkipped = .whitespacesAndNewlines
            
            for element in elements {
                if element.name == "vertex" {
                    normals = []
                    uvs = []
                    for _ in 0..<element.count {
                        var x: Float = 0, y: Float = 0, z: Float = 0
                        var nx: Float = 0, ny: Float = 0, nz: Float = 0
                        var u: Float = 0, v: Float = 0
                        
                        var hasNormal = false
                        var hasUV = false
                        
                        for prop in element.properties {
                            var val: Float = 0
                            if let d = scanner.scanDouble() { val = Float(d) }
                            
                            switch prop.name {
                            case "x": x = val
                            case "y": y = val
                            case "z": z = val
                            case "nx": nx = val; hasNormal = true
                            case "ny": ny = val
                            case "nz": nz = val
                            case "u", "s": u = val; hasUV = true
                            case "v", "t": v = val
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
                                var count = 0
                                if let c = scanner.scanInt() { count = c }
                                var faceIndices: [Int] = []
                                for _ in 0..<count {
                                    if let idx = scanner.scanInt() { faceIndices.append(idx) }
                                }
                                
                                // Triangulate generic polygon into fans
                                if faceIndices.count >= 3 {
                                    let v0 = faceIndices[0]
                                    for i in 1..<(faceIndices.count - 1) {
                                        indices.append(v0)
                                        indices.append(faceIndices[i])
                                        indices.append(faceIndices[i+1])
                                    }
                                }
                            } else {
                                _ = scanner.scanDouble()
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
                                for _ in 0..<count { _ = scanner.scanDouble() }
                            } else {
                                _ = scanner.scanDouble()
                            }
                        }
                    }
                }
            }
        } else {
            // Read Binary (Little/Big Endian)
            var offset = startOffset
            let isLittle = format == .binaryLittleEndian
            
            // Define a closure to read arbitrary types
            func readInt(_ type: PropertyType) -> Int {
                if offset + type.byteSize > data.count { return 0 }
                var val: Int = 0
                switch type {
                case .char, .int8: val = Int(Int8(bitPattern: data[offset]))
                case .uchar, .uint8: val = Int(data[offset])
                case .short, .int16:
                    var v: Int16 = 0
                    _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: offset..<offset+2) }
                    val = isLittle ? Int(Int16(littleEndian: v)) : Int(Int16(bigEndian: v))
                case .ushort, .uint16:
                    var v: UInt16 = 0
                    _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: offset..<offset+2) }
                    val = isLittle ? Int(UInt16(littleEndian: v)) : Int(UInt16(bigEndian: v))
                case .int, .int32:
                    var v: Int32 = 0
                    _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: offset..<offset+4) }
                    val = isLittle ? Int(Int32(littleEndian: v)) : Int(Int32(bigEndian: v))
                case .uint, .uint32:
                    var v: UInt32 = 0
                    _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: offset..<offset+4) }
                    val = isLittle ? Int(UInt32(littleEndian: v)) : Int(UInt32(bigEndian: v))
                default: break
                }
                offset += type.byteSize
                return val
            }
            
            func readFloat(_ type: PropertyType) -> Float {
                if offset + type.byteSize > data.count { return 0 }
                var val: Float = 0
                switch type {
                case .float, .float32:
                    var v: UInt32 = 0
                    _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: offset..<offset+4) }
                    v = isLittle ? UInt32(littleEndian: v) : UInt32(bigEndian: v)
                    val = Float(bitPattern: v)
                case .double, .float64:
                    var v: UInt64 = 0
                    _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: offset..<offset+8) }
                    v = isLittle ? UInt64(littleEndian: v) : UInt64(bigEndian: v)
                    val = Float(Double(bitPattern: v))
                case .char, .uchar, .int8, .uint8, .short, .ushort, .int16, .uint16, .int, .uint, .int32, .uint32:
                    val = Float(readInt(type))
                    offset -= type.byteSize // readInt advances offset, revert since readFloat will advance it next
                }
                offset += type.byteSize
                return val
            }
            
            for element in elements {
                if element.name == "vertex" {
                    normals = []
                    uvs = []
                    for _ in 0..<element.count {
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
                            case "u", "s": u = val; hasUV = true
                            case "v", "t": v = val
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
                            if prop.isList, let countType = prop.listCountType {
                                let count = readInt(countType)
                                var faceIndices: [Int] = []
                                for _ in 0..<count {
                                    faceIndices.append(readInt(prop.type))
                                }
                                
                                if faceIndices.count >= 3 {
                                    let v0 = faceIndices[0]
                                    for i in 1..<(faceIndices.count - 1) {
                                        indices.append(v0)
                                        indices.append(faceIndices[i])
                                        indices.append(faceIndices[i+1])
                                    }
                                }
                            } else {
                                offset += prop.type.byteSize
                            }
                        }
                    }
                } else {
                    for _ in 0..<element.count {
                        for prop in element.properties {
                            if prop.isList, let countType = prop.listCountType {
                                let count = readInt(countType)
                                offset += count * prop.type.byteSize
                            } else {
                                offset += prop.type.byteSize
                            }
                        }
                    }
                }
            }
        }
        
        let nTriangles = indices.count / 3
        if nTriangles == 0 {
            print("Warning: PLY file had no recognizable triangles")
            return nil
        }
        
        let vMB = Double(vertices.count * MemoryLayout<Point3f>.stride) / 1_048_576.0
        let iMB = Double(indices.count * MemoryLayout<Int>.stride) / 1_048_576.0
        
        print("[Memory Tracker] PLY Mesh Loaded: \(nTriangles) Triangles, \(vertices.count) Vertices (V: \(String(format: "%.2f", vMB)) MB, I: \(String(format: "%.2f", iMB)) MB)")
        
        return TriangleMesh(
            nTriangles: nTriangles,
            nVertices: vertices.count,
            vertexIndices: indices,
            p: vertices,
            n: normals,
            uv: uvs
        )
    }
}
