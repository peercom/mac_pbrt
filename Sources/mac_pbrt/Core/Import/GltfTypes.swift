import Foundation
import simd

public enum JSONValue: Codable, Sendable {
    case string(String)
    case number(Double)
    case object([String: JSONValue])
    case array([JSONValue])
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .object(let o): try container.encode(o)
        case .array(let a): try container.encode(a)
        case .bool(let b): try container.encode(b)
        case .null: try container.encodeNil()
        }
    }

    public var intValue: Int? {
        switch self {
        case .number(let n): return Int(n)
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    public var floatValue: Float? {
        switch self {
        case .number(let n): return Float(n)
        case .string(let s): return Float(s)
        default: return nil
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .string(let s):
            switch s.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        case .number(let n): return n != 0
        default: return nil
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }
}

public enum ImportIssueSeverity: String, Codable, Sendable {
    case warning
    case error
}

public struct ImportIssue: Codable, Sendable {
    public var severity: ImportIssueSeverity
    public var message: String
    public var fileURL: URL?
    public var jsonPointer: String?
    public var offset: Int?

    public init(severity: ImportIssueSeverity,
                message: String,
                fileURL: URL? = nil,
                jsonPointer: String? = nil,
                offset: Int? = nil) {
        self.severity = severity
        self.message = message
        self.fileURL = fileURL
        self.jsonPointer = jsonPointer
        self.offset = offset
    }
}

public struct ImportReport: Codable, Sendable {
    public var warnings: [ImportIssue] = []
    public var errors: [ImportIssue] = []

    public init() {}

    public var hasErrors: Bool { !errors.isEmpty }

    public mutating func warning(_ message: String,
                                 fileURL: URL? = nil,
                                 jsonPointer: String? = nil,
                                 offset: Int? = nil) {
        warnings.append(ImportIssue(severity: .warning,
                                    message: message,
                                    fileURL: fileURL,
                                    jsonPointer: jsonPointer,
                                    offset: offset))
    }

    public mutating func error(_ message: String,
                               fileURL: URL? = nil,
                               jsonPointer: String? = nil,
                               offset: Int? = nil) {
        errors.append(ImportIssue(severity: .error,
                                  message: message,
                                  fileURL: fileURL,
                                  jsonPointer: jsonPointer,
                                  offset: offset))
    }
}

public struct GltfAsset: Codable, Sendable {
    public let version: String
    public let generator: String?
}

public struct GltfDocument: Codable, Sendable {
    public let asset: GltfAsset
    public let scene: Int?
    public let scenes: [GltfSceneDef]?
    public let nodes: [GltfNodeDef]?
    public let meshes: [GltfMeshDef]?
    public let materials: [GltfMaterialDef]?
    public let textures: [GltfTextureDef]?
    public let images: [GltfImageDef]?
    public let samplers: [GltfSamplerDef]?
    public let accessors: [GltfAccessorDef]?
    public let bufferViews: [GltfBufferViewDef]?
    public let buffers: [GltfBufferDef]?
    public let cameras: [GltfCameraDef]?
    public let extensions: [String: JSONValue]?
    public let extensionsUsed: [String]?
    public let extensionsRequired: [String]?
    public let animations: [JSONValue]?
    public let skins: [JSONValue]?

    enum CodingKeys: String, CodingKey {
        case asset, scene, scenes, nodes, meshes, materials, textures, images, samplers, accessors, bufferViews, buffers, cameras, extensions, extensionsUsed, extensionsRequired, animations, skins
    }
}

public struct GltfSceneDef: Codable, Sendable {
    public let name: String?
    public let nodes: [Int]?
}

public struct GltfNodeDef: Codable, Sendable {
    public let name: String?
    public let camera: Int?
    public let mesh: Int?
    public let children: [Int]?
    public let matrix: [Float]?
    public let translation: [Float]?
    public let rotation: [Float]?
    public let scale: [Float]?
    public let extensions: [String: JSONValue]?
}

public struct GltfMeshDef: Codable, Sendable {
    public let name: String?
    public let primitives: [GltfPrimitiveDef]
}

public struct GltfPrimitiveDef: Codable, Sendable {
    public let attributes: [String: Int]
    public let indices: Int?
    public let material: Int?
    public let mode: Int?
    public let targets: [JSONValue]?
}

public struct GltfBufferDef: Codable, Sendable {
    public let byteLength: Int
    public let uri: String?
    public let name: String?
}

public struct GltfBufferViewDef: Codable, Sendable {
    public let buffer: Int
    public let byteOffset: Int?
    public let byteLength: Int
    public let byteStride: Int?
    public let target: Int?
    public let name: String?
}

public struct GltfAccessorDef: Codable, Sendable {
    public let bufferView: Int?
    public let byteOffset: Int?
    public let componentType: Int
    public let normalized: Bool?
    public let count: Int
    public let type: String
    public let max: [Double]?
    public let min: [Double]?
    public let sparse: GltfAccessorSparseDef?
}

public struct GltfAccessorSparseDef: Codable, Sendable {
    public let count: Int
    public let indices: GltfAccessorSparseIndicesDef
    public let values: GltfAccessorSparseValuesDef
}

public struct GltfAccessorSparseIndicesDef: Codable, Sendable {
    public let bufferView: Int
    public let byteOffset: Int?
    public let componentType: Int
}

public struct GltfAccessorSparseValuesDef: Codable, Sendable {
    public let bufferView: Int
    public let byteOffset: Int?
}

public struct GltfSamplerDef: Codable, Sendable {
    public let magFilter: Int?
    public let minFilter: Int?
    public let wrapS: Int?
    public let wrapT: Int?
    public let name: String?
}

public struct GltfImageDef: Codable, Sendable {
    public let uri: String?
    public let mimeType: String?
    public let bufferView: Int?
    public let name: String?
}

public struct GltfTextureDef: Codable, Sendable {
    public let sampler: Int?
    public let source: Int?
    public let name: String?
}

public struct GltfTextureInfo: Codable, Sendable {
    public let index: Int
    public let texCoord: Int?
    public let extensions: [String: JSONValue]?
}

public struct GltfNormalTextureInfo: Codable, Sendable {
    public let index: Int
    public let texCoord: Int?
    public let scale: Float?
    public let extensions: [String: JSONValue]?
}

public struct GltfOcclusionTextureInfo: Codable, Sendable {
    public let index: Int
    public let texCoord: Int?
    public let strength: Float?
    public let extensions: [String: JSONValue]?
}

public struct GltfPbrMetallicRoughness: Codable, Sendable {
    public let baseColorFactor: [Float]?
    public let baseColorTexture: GltfTextureInfo?
    public let metallicFactor: Float?
    public let roughnessFactor: Float?
    public let metallicRoughnessTexture: GltfTextureInfo?
}

public struct GltfMaterialDef: Codable, Sendable {
    public let name: String?
    public let pbrMetallicRoughness: GltfPbrMetallicRoughness?
    public let normalTexture: GltfNormalTextureInfo?
    public let occlusionTexture: GltfOcclusionTextureInfo?
    public let emissiveTexture: GltfTextureInfo?
    public let emissiveFactor: [Float]?
    public let alphaMode: String?
    public let alphaCutoff: Float?
    public let doubleSided: Bool?
    public let extensions: [String: JSONValue]?
}

public struct GltfPerspectiveCameraDef: Codable, Sendable {
    public let aspectRatio: Float?
    public let yfov: Float
    public let zfar: Float?
    public let znear: Float
}

public struct GltfOrthographicCameraDef: Codable, Sendable {
    public let xmag: Float
    public let ymag: Float
    public let zfar: Float
    public let znear: Float
}

public struct GltfCameraDef: Codable, Sendable {
    public let name: String?
    public let type: String
    public let perspective: GltfPerspectiveCameraDef?
    public let orthographic: GltfOrthographicCameraDef?
}

public struct GltfKHRTextureTransform: Sendable {
    public var offset: simd_float2 = .zero
    public var rotation: Float = 0
    public var scale: simd_float2 = simd_float2(1, 1)
    public var texCoord: Int?

    public init() {}

    public init?(json: JSONValue) {
        guard let obj = json.objectValue else { return nil }

        if let offsetArray = obj["offset"]?.arrayValue, offsetArray.count >= 2 {
            offset = simd_float2(offsetArray[0].floatValue ?? 0, offsetArray[1].floatValue ?? 0)
        }
        if let rotationValue = obj["rotation"]?.floatValue {
            rotation = rotationValue
        }
        if let scaleArray = obj["scale"]?.arrayValue, scaleArray.count >= 2 {
            scale = simd_float2(scaleArray[0].floatValue ?? 1, scaleArray[1].floatValue ?? 1)
        }
        texCoord = obj["texCoord"]?.intValue
    }
}

public struct GltfKHRLightsPunctualLight: Sendable {
    public var name: String?
    public var type: String
    public var color: simd_float3
    public var intensity: Float
    public var range: Float?
    public var spotInnerCone: Float?
    public var spotOuterCone: Float?

    public init?(json: JSONValue) {
        guard let obj = json.objectValue,
              let type = obj["type"]?.stringValue else {
            return nil
        }

        self.name = obj["name"]?.stringValue
        self.type = type

        if let arr = obj["color"]?.arrayValue, arr.count >= 3 {
            self.color = simd_float3(arr[0].floatValue ?? 1, arr[1].floatValue ?? 1, arr[2].floatValue ?? 1)
        } else {
            self.color = simd_float3(1, 1, 1)
        }

        self.intensity = obj["intensity"]?.floatValue ?? 1
        self.range = obj["range"]?.floatValue

        if let spot = obj["spot"]?.objectValue {
            self.spotInnerCone = spot["innerConeAngle"]?.floatValue
            self.spotOuterCone = spot["outerConeAngle"]?.floatValue
        }
    }
}
