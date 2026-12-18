import XCTest
@testable import mac_pbrt

final class BSDFLoaderTests: XCTestCase {
    private struct TensorTestField {
        var name: String
        var shape: [UInt64]
        var dtype: UInt8 = 10  // Float32 in pbrt-v4 Tensor::Type
        var values: [Float] = [1.0]
        var offsetOverride: UInt64?
    }

    func testBSDFLoaderReadsMinimalRGBTensorFile() throws {
        let url = try writeTensorFile(fields: Self.minimalFields())
        defer { try? FileManager.default.removeItem(at: url) }

        let data = BSDFLoader.load(path: url.path)

        XCTAssertEqual(data?.phiI, [0.0])
        XCTAssertEqual(data?.thetaI, [0.0])
        XCTAssertEqual(data?.ndf, [1.0])
        XCTAssertEqual(data?.rgb, [0.5])
    }

    /// Real measured files carry integer fields next to the float tables.
    func testBSDFLoaderAcceptsNonFloatSideFields() throws {
        var fields = Self.minimalFields()
        fields.append(TensorTestField(name: "version", shape: [3], dtype: 5, values: [1, 0, 0]))
        fields.append(TensorTestField(name: "jacobian", shape: [1], dtype: 1, values: [0]))
        let url = try writeTensorFile(fields: fields)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(BSDFLoader.load(path: url.path)?.rgb, [0.5])
    }

    /// Float16 payloads are not float tables: a required field of that type is refused.
    func testBSDFLoaderRejectsHalfFloatTables() throws {
        var fields = Self.minimalFields()
        fields[0].dtype = 9
        let url = try writeTensorFile(fields: fields)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertNil(BSDFLoader.load(path: url.path))
    }

    func testBSDFLoaderRejectsTruncatedDirectoryInsteadOfTerminating() throws {
        var data = Data()
        data.append("tensor_file".data(using: .ascii)!)
        data.append(0)
        data.append(contentsOf: [1, 0])
        appendLE(UInt32(1), to: &data)
        let url = try writeRaw(data)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertNil(BSDFLoader.load(path: url.path))
    }

    func testBSDFLoaderRejectsUnsupportedDTypeInsteadOfTerminating() throws {
        var fields = Self.minimalFields()
        fields[0].dtype = 7
        let url = try writeTensorFile(fields: fields)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertNil(BSDFLoader.load(path: url.path))
    }

    func testBSDFLoaderRejectsOutOfBoundsFieldOffsetInsteadOfTerminating() throws {
        var fields = Self.minimalFields()
        fields[2].offsetOverride = 999_999
        let url = try writeTensorFile(fields: fields)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertNil(BSDFLoader.load(path: url.path))
    }

    func testBSDFLoaderRejectsHugeShapeInsteadOfTerminating() throws {
        var fields = Self.minimalFields()
        fields[2].shape = [UInt64(Int.max), 2]
        fields[2].values = []
        let url = try writeTensorFile(fields: fields)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertNil(BSDFLoader.load(path: url.path))
    }

    private static func minimalFields() -> [TensorTestField] {
        [
            TensorTestField(name: "phi_i", shape: [1], values: [0.0]),
            TensorTestField(name: "theta_i", shape: [1], values: [0.0]),
            TensorTestField(name: "ndf", shape: [1, 1], values: [1.0]),
            TensorTestField(name: "sigma", shape: [1, 1], values: [1.0]),
            TensorTestField(name: "vndf", shape: [1, 1, 1, 1], values: [1.0]),
            TensorTestField(name: "luminance", shape: [1, 1, 1, 1], values: [1.0]),
            TensorTestField(name: "rgb", shape: [1, 1, 1, 1], values: [0.5])
        ]
    }

    private func writeTensorFile(fields: [TensorTestField]) throws -> URL {
        var directorySize = 12 + 2 + 4
        for field in fields {
            directorySize += 2 + field.name.utf8.count + 2 + 1 + 8 + field.shape.count * 8
        }

        var payloadOffset = UInt64(directorySize)
        let offsets = fields.map { field -> UInt64 in
            if let override = field.offsetOverride { return override }
            defer { payloadOffset += UInt64(field.values.count * MemoryLayout<Float>.size) }
            return payloadOffset
        }

        var data = Data()
        data.append("tensor_file".data(using: .ascii)!)
        data.append(0)
        data.append(contentsOf: [1, 0])
        appendLE(UInt32(fields.count), to: &data)

        for (index, field) in fields.enumerated() {
            appendLE(UInt16(field.name.utf8.count), to: &data)
            data.append(field.name.data(using: .ascii)!)
            appendLE(UInt16(field.shape.count), to: &data)
            data.append(field.dtype)
            appendLE(offsets[index], to: &data)
            for dim in field.shape {
                appendLE(dim, to: &data)
            }
        }

        for field in fields {
            for value in field.values {
                appendLE(value.bitPattern, to: &data)
            }
        }

        return try writeRaw(data)
    }

    private func writeRaw(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac_pbrt_bsdf_loader_\(UUID().uuidString).bsdf")
        try data.write(to: url)
        return url
    }

    private func appendLE(_ value: UInt16, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private func appendLE(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private func appendLE(_ value: UInt64, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
