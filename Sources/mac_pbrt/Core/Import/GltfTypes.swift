import Foundation
import simd

public enum ImportIssueSeverity: String, Sendable {
    case warning
    case error
}

public struct ImportIssue: Sendable {
    public let severity: ImportIssueSeverity
    public let message: String
    public let fileURL: URL?
    public let jsonPointer: String?
    public let byteOffset: Int?

    public init(severity: ImportIssueSeverity,
                message: String,
                fileURL: URL? = nil,
                jsonPointer: String? = nil,
                byteOffset: Int? = nil) {
        self.severity = severity
        self.message = message
        self.fileURL = fileURL
        self.jsonPointer = jsonPointer
        self.byteOffset = byteOffset
    }
}

public struct ImportReport: Sendable {
    public private(set) var warnings: [ImportIssue] = []
    public private(set) var errors: [ImportIssue] = []

    public init() {}

    public mutating func warning(_ message: String,
                                 fileURL: URL? = nil,
                                 jsonPointer: String? = nil,
                                 byteOffset: Int? = nil) {
        warnings.append(ImportIssue(severity: .warning, message: message, fileURL: fileURL, jsonPointer: jsonPointer, byteOffset: byteOffset))
    }

    public mutating func error(_ message: String,
                               fileURL: URL? = nil,
                               jsonPointer: String? = nil,
                               byteOffset: Int? = nil) {
        errors.append(ImportIssue(severity: .error, message: message, fileURL: fileURL, jsonPointer: jsonPointer, byteOffset: byteOffset))
    }

    public var hasErrors: Bool { !errors.isEmpty }
}

public enum JSONValue: Codable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let numVal = try? container.decode(Double.self) {
            self = .number(numVal)
        } else if let strVal = try? container.decode(String.self) {
            self = .string(strVal)
        } else if let arrVal = try? container.decode([JSONValue].self) {
            self = .array(arrVal)
        } else if let objVal = try? container.decode([String: JSONValue].self) {
            self = .object(objVal)
        } else {
            throw DecodingError.typeMismatch(
                JSONValue.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

public extension JSONValue {
    var objectValue: [String: JSONValue]? {
        if case .object(let obj) = self { return obj }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let arr) = self { return arr }
        return nil
    }

    var stringValue: String? {
        if case .string(let str) = self { return str }
        return nil
    }

    var intValue: Int? {
        if case .number(let num) = self { return Int(num) }
        return nil
    }

    var floatValue: Float? {
        if case .number(let num) = self { return Float(num) }
        return nil
    }
}

public struct GltfDocument: Codable, Sendable {
    public let asset: GltfAsset
    public let scene: Int?
    public let scenes: [GltfSceneDef]?
    public let nodes: [GltfNodeDef]?
    public let meshes: [GltfMeshDef]?
    public let accessors: [GltfAccessor]?
    public let bufferViews: [GltfBufferView]?
    public let buffers: [GltfBuffer]?
    public let materials: [GltfMaterial]?
    public let textures: [GltfTexture]?
    public let images: [GltfImage]?
    public let samplers: [GltfSampler]?
    public let cameras: [GltfCamera]?
    public let extensionsUsed: [String]?
    public let extensionsRequired: [String]?
    public let extensions: [String: JSONValue]?
}

public struct GltfAsset: Codable, Sendable {
    public let version: String
    public let generator: String?
    public let minVersion: String?
}

public struct GltfSceneDef: Codable, Sendable {
    public let name: String?
    public let nodes: [Int]?
}

public struct GltfNodeDef: Codable, Sendable {
    public let name: String?
    public let mesh: Int?
    public let camera: Int?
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
    public let targets: [[String: Int]]?
}

public struct GltfAccessor: Codable, Sendable {
    public let name: String?
    public let bufferView: Int?
    public let byteOffset: Int?
    public let componentType: Int
    public let normalized: Bool?
    public let count: Int
    public let type: String
    public let max: [Double]?
    public let min: [Double]?
    public let sparse: GltfAccessorSparse?
}

public struct GltfAccessorSparse: Codable, Sendable {
    public let count: Int
    public let indices: GltfAccessorSparseIndices
    public let values: GltfAccessorSparseValues
}

public struct GltfAccessorSparseIndices: Codable, Sendable {
    public let bufferView: Int
    public let byteOffset: Int?
    public let componentType: Int
}

public struct GltfAccessorSparseValues: Codable, Sendable {
    public let bufferView: Int
    public let byteOffset: Int?
}

public struct GltfBufferView: Codable, Sendable {
    public let name: String?
    public let buffer: Int
    public let byteOffset: Int?
    public let byteLength: Int
    public let byteStride: Int?
    public let target: Int?
}

public struct GltfBuffer: Codable, Sendable {
    public let name: String?
    public let uri: String?
    public let byteLength: Int
}

public struct GltfMaterial: Codable, Sendable {
    public let name: String?
    public let pbrMetallicRoughness: GltfPBRMetallicRoughness?
    public let normalTexture: GltfNormalTextureInfo?
    public let occlusionTexture: GltfOcclusionTextureInfo?
    public let emissiveTexture: GltfTextureInfo?
    public let emissiveFactor: [Float]?
    public let alphaMode: String?
    public let alphaCutoff: Float?
    public let doubleSided: Bool?
    public let extensions: [String: JSONValue]?
}

public struct GltfPBRMetallicRoughness: Codable, Sendable {
    public let baseColorFactor: [Float]?
    public let baseColorTexture: GltfTextureInfo?
    public let metallicFactor: Float?
    public let roughnessFactor: Float?
    public let metallicRoughnessTexture: GltfTextureInfo?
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

public struct GltfTexture: Codable, Sendable {
    public let name: String?
    public let sampler: Int?
    public let source: Int?
    public let extensions: [String: JSONValue]?
}

public struct GltfImage: Codable, Sendable {
    public let name: String?
    public let uri: String?
    public let mimeType: String?
    public let bufferView: Int?
}

public struct GltfSampler: Codable, Sendable {
    public let name: String?
    public let magFilter: Int?
    public let minFilter: Int?
    public let wrapS: Int?
    public let wrapT: Int?
}

public struct GltfCamera: Codable, Sendable {
    public let name: String?
    public let type: String
    public let perspective: GltfPerspectiveCamera?
    public let orthographic: GltfOrthographicCamera?
}

public struct GltfPerspectiveCamera: Codable, Sendable {
    public let aspectRatio: Float?
    public let yfov: Float
    public let znear: Float
    public let zfar: Float?
}

public struct GltfOrthographicCamera: Codable, Sendable {
    public let xmag: Float
    public let ymag: Float
    public let znear: Float
    public let zfar: Float
}

public struct GltfKHRTextureTransform: Sendable {
    public var offset: simd_float2 = simd_float2(0, 0)
    public var scale: simd_float2 = simd_float2(1, 1)
    public var rotation: Float = 0
    public var texCoord: Int?

    public init() {}

    public init?(json: JSONValue?) {
        guard let object = json?.objectValue else { return nil }
        if let offsetArr = object["offset"]?.arrayValue, offsetArr.count >= 2,
           let x = offsetArr[0].floatValue,
           let y = offsetArr[1].floatValue {
            offset = simd_float2(x, y)
        }
        if let scaleArr = object["scale"]?.arrayValue, scaleArr.count >= 2,
           let x = scaleArr[0].floatValue,
           let y = scaleArr[1].floatValue {
            scale = simd_float2(x, y)
        }
        if let rot = object["rotation"]?.floatValue {
            rotation = rot
        }
        if let tc = object["texCoord"]?.intValue {
            texCoord = tc
        }
    }
}

public struct GltfKHRLightsPunctualLight: Sendable {
    public let type: String
    public let color: simd_float3
    public let intensity: Float
    public let range: Float?
    public let spotInnerCone: Float?
    public let spotOuterCone: Float?
    public let name: String?

    public init?(json: JSONValue) {
        guard let object = json.objectValue,
              let type = object["type"]?.stringValue else {
            return nil
        }
        self.type = type
        self.name = object["name"]?.stringValue

        if let arr = object["color"]?.arrayValue,
           arr.count >= 3,
           let r = arr[0].floatValue,
           let g = arr[1].floatValue,
           let b = arr[2].floatValue {
            self.color = simd_float3(r, g, b)
        } else {
            self.color = simd_float3(1, 1, 1)
        }

        self.intensity = object["intensity"]?.floatValue ?? 1.0
        self.range = object["range"]?.floatValue

        if let spot = object["spot"]?.objectValue {
            self.spotInnerCone = spot["innerConeAngle"]?.floatValue
            self.spotOuterCone = spot["outerConeAngle"]?.floatValue
        } else {
            self.spotInnerCone = nil
            self.spotOuterCone = nil
        }
    }
}
