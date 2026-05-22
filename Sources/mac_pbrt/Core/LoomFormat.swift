import Foundation
import simd

// MARK: - Loom Binary Scene File Format (.loom)
// Serializes SceneBuilder state for fast loading.

private let loomMagic: UInt32 = 0x4D4F4F4C // "LOOM" in little-endian
private let loomVersion: UInt32 = 22
private let nilSentinel: UInt32 = 0xFFFF_FFFF
private let radiansToDegrees: Float = 180.0 / .pi

// Section IDs
private let sectionSettings: UInt32         = 0
private let sectionCamera: UInt32           = 1
private let sectionSampler: UInt32          = 2
private let sectionFilter: UInt32           = 3
private let sectionMedia: UInt32            = 4
private let sectionImageBlobs: UInt32       = 5
private let sectionFloatTextures: UInt32    = 6
private let sectionSpectrumTextures: UInt32 = 7
private let sectionMaterials: UInt32        = 8
private let sectionLights: UInt32           = 9
private let sectionInstances: UInt32        = 10
private let sectionPrimitives: UInt32       = 11

// MARK: - Binary Writer

public class LoomBinaryWriter {
    public private(set) var data = Data()

    @inline(__always)
    public func writeUInt8(_ v: UInt8) { data.append(v) }

    @inline(__always)
    public func writeUInt32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

    @inline(__always)
    public func writeUInt64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

    @inline(__always)
    public func writeInt32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

    @inline(__always)
    public func writeFloat(_ v: Float) { withUnsafeBytes(of: v.bitPattern.littleEndian) { data.append(contentsOf: $0) } }

    @inline(__always)
    public func writeBool(_ v: Bool) { writeUInt8(v ? 1 : 0) }

    public func writeString(_ s: String) {
        let utf8 = Array(s.utf8)
        writeUInt32(UInt32(utf8.count))
        data.append(contentsOf: utf8)
    }

    public func writeSpectrumf(_ s: Spectrumf) {
        for i in 0..<4 { writeFloat(s.values[i]) }
    }

    public func writeSpectrumfArray(_ arr: [Spectrumf]) {
        writeUInt32(UInt32(arr.count))
        for s in arr { writeSpectrumf(s) }
    }

    public func writeTransform(_ t: Transform) {
        for r in 0..<4 { for c in 0..<4 { writeFloat(t.m.m[r][c]) } }
    }

    public func writeFloatArray(_ arr: [Float]) {
        writeUInt32(UInt32(arr.count))
        for v in arr { writeFloat(v) }
    }

    public func writePoint3f(_ p: Point3f) {
        writeFloat(p.x); writeFloat(p.y); writeFloat(p.z)
    }

    public func writeNormal3f(_ n: Normal3f) {
        writeFloat(n.x); writeFloat(n.y); writeFloat(n.z)
    }

    public func writeVector3f(_ v: Vector3f) {
        writeFloat(v.x); writeFloat(v.y); writeFloat(v.z)
    }

    public func writeSIMD3(_ v: simd_float3) {
        writeFloat(v.x); writeFloat(v.y); writeFloat(v.z)
    }

    public func writeSIMD4x4(_ m: simd_float4x4) {
        // Column-major as stored in simd
        for col in 0..<4 { for row in 0..<4 { writeFloat(m[col][row]) } }
    }

    public func writeOptionalUInt32(_ idx: UInt32?) {
        writeUInt32(idx ?? nilSentinel)
    }

    public func appendRaw(_ other: Data) { data.append(other) }

    public var count: Int { data.count }
}

// MARK: - Binary Reader

public class LoomBinaryReader {
    private let data: Data
    public private(set) var offset: Int = 0

    public init(data: Data) { self.data = data }

    public var remaining: Int { data.count - offset }

    @inline(__always)
    public func readUInt8() -> UInt8 {
        let v = data[data.startIndex + offset]
        offset += 1
        return v
    }

    @inline(__always)
    public func readUInt32() -> UInt32 {
        var v: UInt32 = 0
        let start = data.startIndex + offset
        _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: start..<start+4) }
        offset += 4
        return UInt32(littleEndian: v)
    }

    @inline(__always)
    public func readUInt64() -> UInt64 {
        var v: UInt64 = 0
        let start = data.startIndex + offset
        _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: start..<start+8) }
        offset += 8
        return UInt64(littleEndian: v)
    }

    @inline(__always)
    public func readInt32() -> Int32 {
        var v: Int32 = 0
        let start = data.startIndex + offset
        _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: start..<start+4) }
        offset += 4
        return Int32(littleEndian: v)
    }

    @inline(__always)
    public func readFloat() -> Float {
        let bits = readUInt32()
        return Float(bitPattern: bits)
    }

    @inline(__always)
    public func readBool() -> Bool { readUInt8() != 0 }

    public func readString() -> String {
        let len = Int(readUInt32())
        if len == 0 { return "" }
        let start = data.startIndex + offset
        let bytes = data[start..<start+len]
        offset += len
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    public func readSpectrumf() -> Spectrumf {
        let c0 = readFloat(), c1 = readFloat(), c2 = readFloat(), c3 = readFloat()
        return Spectrumf(values: [c0, c1, c2, c3])
    }

    public func readSpectrumfArray() -> [Spectrumf] {
        let count = Int(readUInt32())
        var arr: [Spectrumf] = []
        arr.reserveCapacity(count)
        for _ in 0..<count { arr.append(readSpectrumf()) }
        return arr
    }

    public func readTransform() -> Transform {
        var mat = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
        for r in 0..<4 { for c in 0..<4 { mat[r][c] = readFloat() } }
        let m = Matrix4x4(mat)
        return Transform(m, m.inverse())
    }

    public func readFloatArray() -> [Float] {
        let count = Int(readUInt32())
        var arr = [Float]()
        arr.reserveCapacity(count)
        for _ in 0..<count { arr.append(readFloat()) }
        return arr
    }

    public func readPoint3f() -> Point3f {
        return Point3f(readFloat(), readFloat(), readFloat())
    }

    public func readNormal3f() -> Normal3f {
        return Normal3f(readFloat(), readFloat(), readFloat())
    }

    public func readVector3f() -> Vector3f {
        return Vector3f(readFloat(), readFloat(), readFloat())
    }

    public func readSIMD3() -> simd_float3 {
        return simd_float3(readFloat(), readFloat(), readFloat())
    }

    public func readSIMD4x4() -> simd_float4x4 {
        var m = simd_float4x4()
        for col in 0..<4 { for row in 0..<4 { m[col][row] = readFloat() } }
        return m
    }

    public func readOptionalUInt32() -> UInt32? {
        let v = readUInt32()
        return v == nilSentinel ? nil : v
    }

    public func seek(to position: Int) { offset = position }
}

// MARK: - Section TOC Entry

private struct TOCEntry {
    let type: UInt32
    let offset: UInt64
    let size: UInt64
}

// MARK: - LoomWriter

public class LoomWriter {
    private let builder: SceneBuilder
    private let state: ParserState

    // Index maps built during writing
    private var floatTextureIndex: [ObjectIdentifier: UInt32] = [:]
    private var spectrumTextureIndex: [ObjectIdentifier: UInt32] = [:]
    private var materialIndex: [ObjectIdentifier: UInt32] = [:]
    private var prototypeToName: [ObjectIdentifier: String] = [:]

    // Image blob deduplication
    private struct BlobKey: Hashable { let filename: String }
    private var blobIndex: [BlobKey: UInt32] = [:]
    private var blobs: [(filename: String, data: [Float], width: Int, height: Int, channels: Int)] = []

    // Ordered textures/materials after topo sort
    private var orderedFloatTextures: [(String, Texture<Float>)] = []
    private var orderedSpectrumTextures: [(String, Texture<Spectrumf>)] = []
    private var orderedMaterials: [(String, Material)] = []

    public init(builder: SceneBuilder, state: ParserState) {
        self.builder = builder
        self.state = state
    }

    public func write() -> Data {
        // Phase 0: Build prototype→name mapping for instances
        // Scan primitives for InstancePrimitive and map prototype identity to name
        buildPrototypeNameMap()

        // Phase 1: Build index maps
        buildTextureIndices()
        buildMaterialIndices()

        // Phase 2: Write each section
        var sections: [(UInt32, Data)] = []
        sections.append((sectionSettings, writeSettings()))
        sections.append((sectionCamera, writeCamera()))
        sections.append((sectionSampler, writeSampler()))
        sections.append((sectionFilter, writeFilter()))
        sections.append((sectionMedia, writeMedia()))
        sections.append((sectionImageBlobs, writeImageBlobs()))
        sections.append((sectionFloatTextures, writeFloatTextures()))
        sections.append((sectionSpectrumTextures, writeSpectrumTextures()))
        sections.append((sectionMaterials, writeMaterials()))
        sections.append((sectionLights, writeLights()))
        sections.append((sectionInstances, writeInstances()))
        sections.append((sectionPrimitives, writePrimitives()))

        // Phase 3: Assemble with header + TOC
        let headerSize = 16 // magic + version + flags + sectionCount
        let tocEntrySize = 20 // type(4) + offset(8) + size(8)
        let tocSize = sections.count * tocEntrySize
        let dataStart = headerSize + tocSize

        // Compute offsets
        var currentOffset = UInt64(dataStart)
        var tocEntries: [TOCEntry] = []
        for (type, sectionData) in sections {
            tocEntries.append(TOCEntry(type: type, offset: currentOffset, size: UInt64(sectionData.count)))
            currentOffset += UInt64(sectionData.count)
        }

        // Write final file
        let w = LoomBinaryWriter()
        w.writeUInt32(loomMagic)
        w.writeUInt32(loomVersion)
        w.writeUInt32(0) // flags
        w.writeUInt32(UInt32(sections.count))

        for entry in tocEntries {
            w.writeUInt32(entry.type)
            w.writeUInt64(entry.offset)
            w.writeUInt64(entry.size)
        }

        for (_, sectionData) in sections {
            w.appendRaw(sectionData)
        }

        return w.data
    }

    // MARK: - Index Building

    private func buildPrototypeNameMap() {
        // The parser builds a BVHAccel/SimpleAggregate from instancedPrimitives[name] and stores it
        // as InstancePrimitive.prototype. We rebuild the same prototypes here to get ObjectIdentifier matches.
        // But that won't work since they're different objects. Instead, we search for InstancePrimitives
        // and try to match their prototype's content. The simplest approach: scan InstancePrimitives and
        // for each one, check which named group's primitive count matches the prototype.

        for prim in builder.primitives {
            if let inst = prim as? InstancePrimitive {
                // We need to figure out which name this belongs to. We'll scan all primitives
                // and use a heuristic: if the prototype is a BVHAccel, its primitives array
                // should match the count in instancedPrimitives[name].
                let protoId = ObjectIdentifier(inst.prototype as AnyObject)
                if prototypeToName[protoId] == nil {
                    // Try to match by finding which name created this prototype
                    for (name, prims) in builder.instancedPrimitives {
                        // Rebuild prototype the same way the parser does
                        let testProto: Primitive
                        if prims.count == 1 {
                            testProto = prims[0]
                        } else {
                            // Can't rebuild BVH and match by identity. Check if prototype IS one of the prims.
                            // Actually, just check if any other InstancePrimitive with this name's prototype matches.
                            continue
                        }
                        if ObjectIdentifier(testProto as AnyObject) == protoId {
                            prototypeToName[protoId] = name
                            break
                        }
                    }
                }
            }
        }

        // For multi-primitive instances (BVHAccel prototypes), we use a different approach:
        // the prototype BVHAccel object was created once and shared among all InstancePrimitive
        // with the same name. We group InstancePrimitives by prototype identity and match
        // to instance names by elimination.
        var protoGroups: [ObjectIdentifier: [InstancePrimitive]] = [:]
        for prim in builder.primitives {
            if let inst = prim as? InstancePrimitive {
                let protoId = ObjectIdentifier(inst.prototype as AnyObject)
                protoGroups[protoId, default: []].append(inst)
            }
        }

        // For any unresolved prototypes, try matching by primitive count
        let unmatchedNames = Set(builder.instancedPrimitives.keys).subtracting(Set(prototypeToName.values))
        let unmatchedProtos = protoGroups.keys.filter { prototypeToName[$0] == nil }

        if unmatchedNames.count == 1 && unmatchedProtos.count == 1,
           let protoId = unmatchedProtos.first,
           let name = unmatchedNames.first {
            prototypeToName[protoId] = name
        } else if !unmatchedNames.isEmpty && !unmatchedProtos.isEmpty {
            // Match by primitive count heuristic
            for protoId in unmatchedProtos {
                if let bvh = protoGroups[protoId]?.first?.prototype as? BVHAccel {
                    let count = bvh.primitives.count
                    for name in unmatchedNames where prototypeToName.values.contains(name) == false {
                        if builder.instancedPrimitives[name]?.count == count {
                            prototypeToName[protoId] = name
                            break
                        }
                    }
                }
            }
        }
    }

    private func buildTextureIndices() {
        // Topological sort: process textures in dependency order (leaves first)
        var visitedFloat = Set<ObjectIdentifier>()
        var visitedSpectrum = Set<ObjectIdentifier>()

        func visitFloat(_ name: String, _ tex: Texture<Float>) {
            let id = ObjectIdentifier(tex)
            guard !visitedFloat.contains(id) else { return }
            // Visit children first
            if let scale = tex as? ScaleTexture<Float> {
                visitFloatChild(scale.tex)
                visitFloatChild(scale.scale)
            } else if let mix = tex as? MixTexture<Float> {
                visitFloatChild(mix.tex1)
                visitFloatChild(mix.tex2)
                visitFloatChild(mix.amount)
            } else if let invert = tex as? InvertFloatTexture {
                visitFloatChild(invert.tex)
            } else if let checker = tex as? CheckerboardTexture<Float> {
                visitFloatChild(checker.tex1)
                visitFloatChild(checker.tex2)
            } else if let checker = tex as? Checkerboard3DTexture<Float> {
                visitFloatChild(checker.tex1)
                visitFloatChild(checker.tex2)
            } else if let dots = tex as? DotsTexture<Float> {
                visitFloatChild(dots.inside)
                visitFloatChild(dots.outside)
            } else if let directionMix = tex as? DirectionMixTexture<Float> {
                visitFloatChild(directionMix.tex1)
                visitFloatChild(directionMix.tex2)
            }
            visitedFloat.insert(id)
            floatTextureIndex[id] = UInt32(orderedFloatTextures.count)
            orderedFloatTextures.append((name, tex))
            collectImageBlob(tex)
        }

        func visitFloatChild(_ tex: Texture<Float>) {
            let id = ObjectIdentifier(tex)
            guard !visitedFloat.contains(id) else { return }
            // Anonymous child texture - give it a generated name
            let name = "__anon_float_\(orderedFloatTextures.count)"
            visitFloat(name, tex)
        }

        func visitSpectrum(_ name: String, _ tex: Texture<Spectrumf>) {
            let id = ObjectIdentifier(tex)
            guard !visitedSpectrum.contains(id) else { return }
            if let scale = tex as? ScaleTexture<Spectrumf> {
                visitSpectrumChild(scale.tex)
                visitSpectrumChild(scale.scale)
            } else if let mix = tex as? MixTexture<Spectrumf> {
                visitSpectrumChild(mix.tex1)
                visitSpectrumChild(mix.tex2)
                visitFloatChild(mix.amount)
            } else if let invert = tex as? InvertSpectrumTexture {
                visitSpectrumChild(invert.tex)
            } else if let checker = tex as? CheckerboardTexture<Spectrumf> {
                visitSpectrumChild(checker.tex1)
                visitSpectrumChild(checker.tex2)
            } else if let checker = tex as? Checkerboard3DTexture<Spectrumf> {
                visitSpectrumChild(checker.tex1)
                visitSpectrumChild(checker.tex2)
            } else if let dots = tex as? DotsTexture<Spectrumf> {
                visitSpectrumChild(dots.inside)
                visitSpectrumChild(dots.outside)
            } else if let bilerp = tex as? FloatToSpectrumTexture {
                visitFloatChild(bilerp.tex)
            } else if let directionMix = tex as? DirectionMixTexture<Spectrumf> {
                visitSpectrumChild(directionMix.tex1)
                visitSpectrumChild(directionMix.tex2)
            } else if let conductorK = tex as? ConductorKFromReflectanceTexture {
                visitSpectrumChild(conductorK.reflectance)
            }
            visitedSpectrum.insert(id)
            spectrumTextureIndex[id] = UInt32(orderedSpectrumTextures.count)
            orderedSpectrumTextures.append((name, tex))
            collectImageBlob(tex)
        }

        func visitSpectrumChild(_ tex: Texture<Spectrumf>) {
            let id = ObjectIdentifier(tex)
            guard !visitedSpectrum.contains(id) else { return }
            let name = "__anon_spectrum_\(orderedSpectrumTextures.count)"
            visitSpectrum(name, tex)
        }

        // Also collect textures referenced by materials but not in namedTextures
        func collectMaterialTextures(_ mat: Material) {
            if let n = MaterialNormalMapStore.texture(for: mat) {
                visitSpectrumChild(n)
            }
            if let m = mat as? MatteMaterial {
                visitSpectrumChild(m.kd); visitFloatChild(m.sigma)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? MirrorMaterial {
                visitSpectrumChild(m.kr)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? PlasticMaterial {
                visitSpectrumChild(m.kd); visitSpectrumChild(m.ks); visitFloatChild(m.roughness)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? MetalMaterial {
                visitSpectrumChild(m.eta); visitSpectrumChild(m.k)
                visitFloatChild(m.uRoughness); visitFloatChild(m.vRoughness)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? GlassMaterial {
                visitSpectrumChild(m.kr); visitSpectrumChild(m.kt)
                visitFloatChild(m.uRoughness); visitFloatChild(m.vRoughness)
                visitFloatChild(m.index)
                if let e = m.etaSpectrum { visitSpectrumChild(e) }
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? ThinDielectricMaterial {
                visitFloatChild(m.index)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? CoatedDiffuseMaterial {
                visitSpectrumChild(m.reflectance); visitSpectrumChild(m.albedo)
                visitFloatChild(m.uRoughness); visitFloatChild(m.vRoughness)
                visitFloatChild(m.thickness); visitFloatChild(m.eta); visitFloatChild(m.g)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? CoatedConductorMaterial {
                visitSpectrumChild(m.conductorEta); visitSpectrumChild(m.conductorK); visitSpectrumChild(m.albedo)
                visitFloatChild(m.conductorURoughness); visitFloatChild(m.conductorVRoughness)
                visitFloatChild(m.interfaceURoughness); visitFloatChild(m.interfaceVRoughness)
                visitFloatChild(m.thickness); visitFloatChild(m.interfaceEta); visitFloatChild(m.g)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? HairMaterial {
                if let s = m.sigmaA { visitSpectrumChild(s) }
                if let c = m.color { visitSpectrumChild(c) }
                if let e = m.eumelanin { visitFloatChild(e) }
                if let p = m.pheomelanin { visitFloatChild(p) }
                visitFloatChild(m.eta); visitFloatChild(m.betaM); visitFloatChild(m.betaN); visitFloatChild(m.alpha)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? SubsurfaceMaterial {
                visitSpectrumChild(m.reflectance); visitSpectrumChild(m.mfp)
                visitFloatChild(m.eta); visitFloatChild(m.uRoughness); visitFloatChild(m.vRoughness)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? DiffuseTransmissionMaterial {
                visitSpectrumChild(m.reflectance); visitSpectrumChild(m.transmittance)
                visitFloatChild(m.scale)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            } else if let m = mat as? MixMaterial {
                collectMaterialTextures(m.m1)
                collectMaterialTextures(m.m2)
                visitFloatChild(m.amount)
                if let d = m.displacement { visitFloatChild(d) }
                if let a = m.alphaTexture { visitFloatChild(a) }
            }
        }

        // Visit named textures first
        for (name, tex) in builder.namedFloatTextures { visitFloat(name, tex) }
        for (name, tex) in builder.namedSpectrumTextures { visitSpectrum(name, tex) }

        // Then collect anonymous textures from materials
        for (_, mat) in builder.namedMaterials { collectMaterialTextures(mat) }

        // And from primitives
        func collectPrimitiveTextures(_ prim: Primitive) {
            if let geo = prim as? GeometricPrimitive, let mat = geo.material {
                collectMaterialTextures(mat)
            } else if let mesh = prim as? MeshPrimitive, let mat = mesh.material {
                collectMaterialTextures(mat)
            }
        }
        for p in builder.primitives { collectPrimitiveTextures(p) }
        for (_, prims) in builder.instancedPrimitives { for p in prims { collectPrimitiveTextures(p) } }
    }

    private func collectImageBlob<T: MIPMapSample>(_ tex: Texture<T>) {
        if let img = tex as? ImageTexture<Spectrumf> {
            let key = BlobKey(filename: img.filename)
            if blobIndex[key] == nil {
                // Force load the mipmap data
                _ = img.mipmap.lookup(s: 0, t: 0)
                let data = img.mipmap.data
                var floats = [Float]()
                floats.reserveCapacity(data.count * 4)
                for s in data {
                    floats.append(s.values[0]); floats.append(s.values[1])
                    floats.append(s.values[2]); floats.append(s.values[3])
                }
                blobIndex[key] = UInt32(blobs.count)
                blobs.append((img.filename, floats, img.mipmap.resolution.width, img.mipmap.resolution.height, 4))
            }
        } else if let img = tex as? ImageTexture<Float> {
            let key = BlobKey(filename: img.filename)
            if blobIndex[key] == nil {
                _ = img.mipmap.lookup(s: 0, t: 0)
                let data = img.mipmap.data
                blobIndex[key] = UInt32(blobs.count)
                blobs.append((img.filename, data, img.mipmap.resolution.width, img.mipmap.resolution.height, 1))
            }
        }
    }

    private func buildMaterialIndices() {
        var visited = Set<ObjectIdentifier>()

        func visit(_ name: String, _ mat: Material) {
            let id = ObjectIdentifier(mat)
            guard !visited.contains(id) else { return }
            // Visit children first (MixMaterial)
            if let mix = mat as? MixMaterial {
                visitChild(mix.m1)
                visitChild(mix.m2)
            }
            visited.insert(id)
            materialIndex[id] = UInt32(orderedMaterials.count)
            orderedMaterials.append((name, mat))
        }

        func visitChild(_ mat: Material) {
            let id = ObjectIdentifier(mat)
            guard !visited.contains(id) else { return }
            let name = "__anon_mat_\(orderedMaterials.count)"
            visit(name, mat)
        }

        // Named materials
        for (name, mat) in builder.namedMaterials { visit(name, mat) }

        // Anonymous materials on primitives
        func collectPrimMat(_ prim: Primitive) {
            if let geo = prim as? GeometricPrimitive, let mat = geo.material { visitChild(mat) }
            else if let mesh = prim as? MeshPrimitive, let mat = mesh.material { visitChild(mat) }
        }
        for p in builder.primitives { collectPrimMat(p) }
        for (_, prims) in builder.instancedPrimitives { for p in prims { collectPrimMat(p) } }
    }

    // MARK: - Section Writers

    private func writeSettings() -> Data {
        let w = LoomBinaryWriter()
        w.writeString(builder.integratorName)
        w.writeUInt32(UInt32(builder.maxDepth))
        // Film resolution
        w.writeUInt32(UInt32(state.filmResolution.x))
        w.writeUInt32(UInt32(state.filmResolution.y))
        // FilmSensorSettings
        let fs = state.filmSensorSettings
        w.writeFloat(fs.iso)
        w.writeFloat(fs.whiteBalance)
        w.writeString(fs.sensorName)
        w.writeString(fs.outputColorSpaceName)
        w.writeFloat(fs.maxComponentValue)
        w.writeBool(builder.simplePathSettings.sampleLights)
        w.writeBool(builder.simplePathSettings.sampleBSDF)
        w.writeBool(builder.aoSettings.cosSample)
        w.writeFloat(builder.aoSettings.maxDistance)
        w.writeString(state.filmSettings.typeName)
        w.writeString(state.filmSettings.filename)
        w.writeFloat(state.filmSettings.diagonal)
        w.writeUInt32(UInt32(truncatingIfNeeded: builder.globalSeed))
        w.writeBool(builder.disablePixelJitter)
        w.writeBool(builder.disableTextureFiltering)
        w.writeBool(builder.disableImageTextures)
        w.writeBool(builder.disableWavelengthJitter)
        w.writeString(builder.renderCoordinateSystem)
        w.writeBool(builder.regularizePathBSDFs)
        w.writeString(builder.lightSamplerStrategy)
        w.writeFloat(state.filmCropWindow.xMin)
        w.writeFloat(state.filmCropWindow.xMax)
        w.writeFloat(state.filmCropWindow.yMin)
        w.writeFloat(state.filmCropWindow.yMax)
        w.writeInt32(Int32(truncatingIfNeeded: builder.sppmSettings.photonsPerIteration))
        w.writeFloat(builder.sppmSettings.initialRadius)
        w.writeFloat(builder.sppmSettings.alpha)
        w.writeInt32(Int32(truncatingIfNeeded: builder.sppmSettings.seed))
        w.writeString(builder.functionSettings.functionName)
        w.writeString(builder.functionSettings.filename)
        w.writeString(builder.functionSettings.imageFilename)
        w.writeBool(builder.functionSettings.skipBad)
        return w.data
    }

    private func writeCamera() -> Data {
        let w = LoomBinaryWriter()
        w.writeString(state.cameraType)
        w.writeTransform(state.cameraTransform)
        w.writeFloat(state.fov)
        w.writeFloat(state.shutterOpen)
        w.writeFloat(state.shutterClose)
        w.writeFloat(state.lensRadius)
        w.writeFloat(state.focalDistance)
        w.writeString(state.cameraMediumName)
        // LookAt
        w.writePoint3f(state.lookAt.eye)
        w.writePoint3f(state.lookAt.look)
        w.writeVector3f(state.lookAt.up)
        w.writeString(state.sphericalMapping)
        w.writeBool(state.frameAspectRatio != nil)
        if let frameAspectRatio = state.frameAspectRatio {
            w.writeFloat(frameAspectRatio)
        }
        w.writeBool(state.realisticLensFileURL != nil)
        if let lensFileURL = state.realisticLensFileURL {
            w.writeString(lensFileURL.path)
        }
        w.writeFloat(state.realisticApertureDiameterMM)
        w.writeFloat(state.realisticFocusDistance)
        w.writeBool(state.realisticFallbackFocalLengthMM != nil)
        if let focalLengthMM = state.realisticFallbackFocalLengthMM {
            w.writeFloat(focalLengthMM)
        }
        w.writeBool(state.screenWindow != nil)
        if let screenWindow = state.screenWindow {
            w.writeFloat(screenWindow.pMin.x)
            w.writeFloat(screenWindow.pMax.x)
            w.writeFloat(screenWindow.pMin.y)
            w.writeFloat(screenWindow.pMax.y)
        }
        return w.data
    }

    private func writeSampler() -> Data {
        let w = LoomBinaryWriter()
        if let sampler = builder.sampler {
            if let sampler = sampler as? HaltonSampler {
                w.writeUInt32(1) // halton
                w.writeUInt32(UInt32(sampler.samplesPerPixel))
                w.writeString(sampler.randomization.rawValue)
                w.writeUInt32(sampler.seed)
            } else if let sampler = sampler as? SobolSampler {
                w.writeUInt32(2) // sobol
                w.writeUInt32(UInt32(sampler.samplesPerPixel))
                w.writeString(sampler.randomization.rawValue)
                w.writeUInt32(sampler.seed)
            } else if let sampler = sampler as? PaddedSobolSampler {
                w.writeUInt32(3) // paddedsobol
                w.writeUInt32(UInt32(sampler.samplesPerPixel))
                w.writeString(sampler.randomization.rawValue)
                w.writeUInt32(sampler.seed)
            } else if let sampler = sampler as? ZSobolSampler {
                w.writeUInt32(4) // zsobol
                w.writeUInt32(UInt32(sampler.samplesPerPixel))
                w.writeString(sampler.randomization.rawValue)
                w.writeUInt32(sampler.seed)
            } else if let sampler = sampler as? PMJ02BNSampler {
                w.writeUInt32(5) // pmj02bn
                w.writeUInt32(UInt32(sampler.samplesPerPixel))
                w.writeUInt32(sampler.seed)
            } else if let sampler = sampler as? StratifiedSampler {
                w.writeUInt32(6) // stratified
                w.writeUInt32(UInt32(sampler.samplesPerPixel))
                w.writeUInt32(UInt32(sampler.xSamples))
                w.writeUInt32(UInt32(sampler.ySamples))
                w.writeBool(sampler.jitter)
                w.writeUInt32(sampler.seed)
            } else if let sampler = sampler as? IndependentSampler {
                w.writeUInt32(0) // independent
                w.writeUInt32(UInt32(sampler.samplesPerPixel))
                w.writeUInt32(sampler.seed)
            } else {
                w.writeUInt32(0) // independent
                w.writeUInt32(UInt32(sampler.samplesPerPixel))
            }
        } else {
            w.writeUInt32(0) // independent
            w.writeUInt32(16) // default spp
        }
        return w.data
    }

    private func writeFilter() -> Data {
        let w = LoomBinaryWriter()
        if let f = builder.pixelFilter {
            if let g = f as? GaussianFilter {
                w.writeUInt32(0) // gaussian
                w.writeFloat(g.radius.x); w.writeFloat(g.radius.y)
                w.writeFloat(g.sigma)
            } else if f is TriangleFilter {
                w.writeUInt32(1)
                w.writeFloat(f.radius.x); w.writeFloat(f.radius.y)
            } else if f is BoxFilter {
                w.writeUInt32(2)
                w.writeFloat(f.radius.x); w.writeFloat(f.radius.y)
            } else if let m = f as? MitchellFilter {
                w.writeUInt32(3)
                w.writeFloat(f.radius.x); w.writeFloat(f.radius.y)
                w.writeFloat(m.B); w.writeFloat(m.C)
            } else if let l = f as? LanczosSincFilter {
                w.writeUInt32(4)
                w.writeFloat(f.radius.x); w.writeFloat(f.radius.y)
                w.writeFloat(l.tau)
            } else {
                w.writeUInt32(0xFF as UInt32) // none
            }
        } else {
            w.writeUInt32(0xFF as UInt32) // none
        }
        return w.data
    }

    private func writeMedia() -> Data {
        let w = LoomBinaryWriter()
        w.writeUInt32(UInt32(builder.namedMedia.count))
        for (name, medium) in builder.namedMedia {
            w.writeString(name)
            if let h = medium as? HomogeneousMedium {
                w.writeUInt32(0)
                w.writeSpectrumf(h.sigma_a)
                w.writeSpectrumf(h.sigma_s)
                w.writeSpectrumf(h.le)
                w.writeFloat(h.leScale)
                w.writeFloat(h.g)
            } else if let g = medium as? GridMedium {
                w.writeUInt32(1)
                w.writeSpectrumf(g.sigma_a)
                w.writeSpectrumf(g.sigma_s)
                w.writeSpectrumf(g.le)
                w.writeFloat(g.leScale)
                w.writeFloatArray(g.leScaleGrid)
                w.writeFloatArray(g.temperatureGrid)
                w.writeFloat(g.temperatureScale)
                w.writeFloat(g.temperatureOffset)
                w.writeFloat(g.g)
                w.writeFloat(g.scale)
                w.writeBool(g.usesHomogeneousMajorant)
                if g.usesHomogeneousMajorant {
                    w.writeFloat(g.scale != 0 ? g.maxDensity / g.scale : g.maxDensity)
                }
                w.writeUInt32(UInt32(g.nx))
                w.writeUInt32(UInt32(g.ny))
                w.writeUInt32(UInt32(g.nz))
                w.writeFloatArray(g.densityGrid)
                w.writeSIMD4x4(g.mediumToWorld)
                w.writeSIMD4x4(g.worldToMedium)
                w.writeSIMD3(g.textureCoordOffset)
            } else if let g = medium as? RGBGridMedium {
                w.writeUInt32(2)
                w.writeSpectrumfArray(g.sigmaAGrid)
                w.writeSpectrumfArray(g.sigmaSGrid)
                w.writeSpectrumfArray(g.leGrid)
                w.writeFloat(g.leScale)
                w.writeFloat(g.g)
                w.writeFloat(g.scale)
                w.writeUInt32(UInt32(g.nx))
                w.writeUInt32(UInt32(g.ny))
                w.writeUInt32(UInt32(g.nz))
                w.writeSIMD4x4(g.mediumToWorld)
                w.writeSIMD4x4(g.worldToMedium)
            }
        }
        return w.data
    }

    private func writeImageBlobs() -> Data {
        let w = LoomBinaryWriter()
        w.writeUInt32(UInt32(blobs.count))
        for blob in blobs {
            w.writeString(blob.filename)
            w.writeUInt32(UInt32(blob.width))
            w.writeUInt32(UInt32(blob.height))
            w.writeUInt8(blob.channels == 1 ? 0 : 1)
            w.writeUInt8(0) // reserved
            // Raw float data
            for v in blob.data { w.writeFloat(v) }
        }
        return w.data
    }

    // MARK: - Texture Writing

    private func writeFloatTextureRef(_ tex: Texture<Float>) -> UInt32 {
        let id = ObjectIdentifier(tex)
        return floatTextureIndex[id] ?? nilSentinel
    }

    private func writeSpectrumTextureRef(_ tex: Texture<Spectrumf>) -> UInt32 {
        let id = ObjectIdentifier(tex)
        return spectrumTextureIndex[id] ?? nilSentinel
    }

    private func writeMaterialRef(_ mat: Material?) -> UInt32 {
        guard let mat = mat else { return nilSentinel }
        return materialIndex[ObjectIdentifier(mat)] ?? nilSentinel
    }

    private func writeUVMapping(_ w: LoomBinaryWriter, _ mapping: TextureMapping2D) {
        if let uv = mapping as? UVMapping2D {
            w.writeFloat(uv.su); w.writeFloat(uv.sv); w.writeFloat(uv.du); w.writeFloat(uv.dv)
        } else {
            w.writeFloat(1); w.writeFloat(1); w.writeFloat(0); w.writeFloat(0) // default UV
        }
    }

    private func writeFloatTexture(_ w: LoomBinaryWriter, _ tex: Texture<Float>) {
        if let ct = tex as? ConstantTexture<Float> {
            w.writeUInt32(0) // constant
            w.writeFloat(ct.value)
        } else if let img = tex as? ImageTexture<Float> {
            w.writeUInt32(1) // image
            let key = BlobKey(filename: img.filename)
            w.writeUInt32(blobIndex[key] ?? nilSentinel)
            w.writeString(img.filename)
            writeUVMapping(w, img.mapping)
            w.writeUInt8(wrapModeToUInt8(img.mipmap.wrapMode))
            w.writeFloat(img.mipmap.scale)
        } else if let sc = tex as? ScaleTexture<Float> {
            w.writeUInt32(2) // scale
            w.writeUInt32(writeFloatTextureRef(sc.tex))
            w.writeUInt32(writeFloatTextureRef(sc.scale))
        } else if let mix = tex as? MixTexture<Float> {
            w.writeUInt32(3) // mix
            w.writeUInt32(writeFloatTextureRef(mix.tex1))
            w.writeUInt32(writeFloatTextureRef(mix.tex2))
            w.writeUInt32(writeFloatTextureRef(mix.amount))
        } else if let cb = tex as? CheckerboardTexture<Float> {
            w.writeUInt32(4) // checkerboard
            w.writeUInt32(writeFloatTextureRef(cb.tex1))
            w.writeUInt32(writeFloatTextureRef(cb.tex2))
            writeUVMapping(w, cb.mapping)
        } else if let wr = tex as? WrinkledTexture {
            w.writeUInt32(5) // wrinkled
            w.writeTransform(wr.textureToWorld)
            w.writeUInt32(UInt32(wr.octaves))
            w.writeFloat(wr.omega)
        } else if let fb = tex as? FBmTexture {
            w.writeUInt32(6) // fbm
            w.writeTransform(fb.textureToWorld)
            w.writeUInt32(UInt32(fb.octaves))
            w.writeFloat(fb.omega)
        } else if let inv = tex as? InvertFloatTexture {
            w.writeUInt32(7) // invert
            w.writeUInt32(writeFloatTextureRef(inv.tex))
        } else if let cb = tex as? Checkerboard3DTexture<Float> {
            w.writeUInt32(8) // checkerboard3D
            w.writeUInt32(writeFloatTextureRef(cb.tex1))
            w.writeUInt32(writeFloatTextureRef(cb.tex2))
            w.writeTransform(cb.textureToWorld)
        } else if let dots = tex as? DotsTexture<Float> {
            w.writeUInt32(9) // dots
            w.writeUInt32(writeFloatTextureRef(dots.inside))
            w.writeUInt32(writeFloatTextureRef(dots.outside))
            writeUVMapping(w, dots.mapping)
        } else if let bilerp = tex as? BilerpTexture<Float> {
            w.writeUInt32(10) // bilerp
            writeUVMapping(w, bilerp.mapping)
            w.writeFloat(bilerp.v00)
            w.writeFloat(bilerp.v01)
            w.writeFloat(bilerp.v10)
            w.writeFloat(bilerp.v11)
        } else if let directionMix = tex as? DirectionMixTexture<Float> {
            w.writeUInt32(11) // directionmix
            w.writeUInt32(writeFloatTextureRef(directionMix.tex1))
            w.writeUInt32(writeFloatTextureRef(directionMix.tex2))
            w.writeVector3f(directionMix.dir)
        } else if let windy = tex as? WindyTexture {
            w.writeUInt32(12) // windy
            w.writeTransform(windy.textureToWorld)
        } else {
            // Unknown → constant 0
            w.writeUInt32(0)
            w.writeFloat(0)
        }
    }

    private func writeSpectrumTexture(_ w: LoomBinaryWriter, _ tex: Texture<Spectrumf>) {
        if let ct = tex as? ConstantTexture<Spectrumf> {
            w.writeUInt32(0)
            w.writeSpectrumf(ct.value)
        } else if let img = tex as? ImageTexture<Spectrumf> {
            w.writeUInt32(1)
            let key = BlobKey(filename: img.filename)
            w.writeUInt32(blobIndex[key] ?? nilSentinel)
            w.writeString(img.filename)
            writeUVMapping(w, img.mapping)
            w.writeUInt8(wrapModeToUInt8(img.mipmap.wrapMode))
            w.writeFloat(img.mipmap.scale)
        } else if let sc = tex as? ScaleTexture<Spectrumf> {
            w.writeUInt32(2)
            w.writeUInt32(writeSpectrumTextureRef(sc.tex))
            w.writeUInt32(writeSpectrumTextureRef(sc.scale))
        } else if let mix = tex as? MixTexture<Spectrumf> {
            w.writeUInt32(3)
            w.writeUInt32(writeSpectrumTextureRef(mix.tex1))
            w.writeUInt32(writeSpectrumTextureRef(mix.tex2))
            w.writeUInt32(writeFloatTextureRef(mix.amount))
        } else if let cb = tex as? CheckerboardTexture<Spectrumf> {
            w.writeUInt32(4)
            w.writeUInt32(writeSpectrumTextureRef(cb.tex1))
            w.writeUInt32(writeSpectrumTextureRef(cb.tex2))
            writeUVMapping(w, cb.mapping)
        } else if let inv = tex as? InvertSpectrumTexture {
            w.writeUInt32(5)
            w.writeUInt32(writeSpectrumTextureRef(inv.tex))
        } else if let cb = tex as? Checkerboard3DTexture<Spectrumf> {
            w.writeUInt32(6) // checkerboard3D
            w.writeUInt32(writeSpectrumTextureRef(cb.tex1))
            w.writeUInt32(writeSpectrumTextureRef(cb.tex2))
            w.writeTransform(cb.textureToWorld)
        } else if let dots = tex as? DotsTexture<Spectrumf> {
            w.writeUInt32(7) // dots
            w.writeUInt32(writeSpectrumTextureRef(dots.inside))
            w.writeUInt32(writeSpectrumTextureRef(dots.outside))
            writeUVMapping(w, dots.mapping)
        } else if let bilerp = tex as? BilerpTexture<Spectrumf> {
            w.writeUInt32(8) // bilerp
            writeUVMapping(w, bilerp.mapping)
            w.writeSpectrumf(bilerp.v00)
            w.writeSpectrumf(bilerp.v01)
            w.writeSpectrumf(bilerp.v10)
            w.writeSpectrumf(bilerp.v11)
        } else if let directionMix = tex as? DirectionMixTexture<Spectrumf> {
            w.writeUInt32(9) // directionmix
            w.writeUInt32(writeSpectrumTextureRef(directionMix.tex1))
            w.writeUInt32(writeSpectrumTextureRef(directionMix.tex2))
            w.writeVector3f(directionMix.dir)
        } else if let marble = tex as? MarbleTexture {
            w.writeUInt32(10) // marble
            w.writeTransform(marble.textureToWorld)
            w.writeUInt32(UInt32(marble.octaves))
            w.writeFloat(marble.omega)
            w.writeFloat(marble.scale)
            w.writeFloat(marble.variation)
        } else if let floatToSpectrum = tex as? FloatToSpectrumTexture {
            w.writeUInt32(11) // floatToSpectrum
            w.writeUInt32(writeFloatTextureRef(floatToSpectrum.tex))
        } else if let conductorK = tex as? ConductorKFromReflectanceTexture {
            w.writeUInt32(12) // conductorKFromReflectance
            w.writeUInt32(writeSpectrumTextureRef(conductorK.reflectance))
        } else {
            w.writeUInt32(0)
            w.writeSpectrumf(Spectrumf(constant: 0))
        }
    }

    private func writeFloatTextures() -> Data {
        let w = LoomBinaryWriter()
        w.writeUInt32(UInt32(orderedFloatTextures.count))
        for (name, tex) in orderedFloatTextures {
            w.writeString(name)
            writeFloatTexture(w, tex)
        }
        return w.data
    }

    private func writeSpectrumTextures() -> Data {
        let w = LoomBinaryWriter()
        w.writeUInt32(UInt32(orderedSpectrumTextures.count))
        for (name, tex) in orderedSpectrumTextures {
            w.writeString(name)
            writeSpectrumTexture(w, tex)
        }
        return w.data
    }

    // MARK: - Material Writing

    private func writeMaterials() -> Data {
        let w = LoomBinaryWriter()
        w.writeUInt32(UInt32(orderedMaterials.count))
        for (name, mat) in orderedMaterials {
            w.writeString(name)
            writeMaterial(w, mat)
        }
        return w.data
    }

    private func writeMaterial(_ w: LoomBinaryWriter, _ mat: Material) {
        // Common: displacement + alpha + normal map
        w.writeOptionalUInt32(mat.displacement.map { writeFloatTextureRef($0) })
        w.writeOptionalUInt32(mat.alphaTexture.map { writeFloatTextureRef($0) })
        w.writeOptionalUInt32(MaterialNormalMapStore.texture(for: mat).map { writeSpectrumTextureRef($0) })

        if let m = mat as? MatteMaterial {
            w.writeUInt32(0)
            w.writeUInt32(writeSpectrumTextureRef(m.kd))
            w.writeUInt32(writeFloatTextureRef(m.sigma))
        } else if let m = mat as? MirrorMaterial {
            w.writeUInt32(1)
            w.writeUInt32(writeSpectrumTextureRef(m.kr))
        } else if let m = mat as? MetalMaterial {
            w.writeUInt32(2)
            w.writeUInt32(writeSpectrumTextureRef(m.eta))
            w.writeUInt32(writeSpectrumTextureRef(m.k))
            w.writeUInt32(writeFloatTextureRef(m.uRoughness))
            w.writeUInt32(writeFloatTextureRef(m.vRoughness))
            w.writeBool(m.remapRoughness)
        } else if let m = mat as? GlassMaterial {
            w.writeUInt32(3)
            w.writeUInt32(writeSpectrumTextureRef(m.kr))
            w.writeUInt32(writeSpectrumTextureRef(m.kt))
            w.writeUInt32(writeFloatTextureRef(m.uRoughness))
            w.writeUInt32(writeFloatTextureRef(m.vRoughness))
            w.writeUInt32(writeFloatTextureRef(m.index))
            if let es = m.etaSpectrum {
                w.writeBool(true)
                w.writeUInt32(writeSpectrumTextureRef(es))
            } else {
                w.writeBool(false)
            }
            w.writeBool(m.remapRoughness)
        } else if let m = mat as? PlasticMaterial {
            w.writeUInt32(4)
            w.writeUInt32(writeSpectrumTextureRef(m.kd))
            w.writeUInt32(writeSpectrumTextureRef(m.ks))
            w.writeUInt32(writeFloatTextureRef(m.roughness))
            w.writeBool(m.remapRoughness)
        } else if let m = mat as? ThinDielectricMaterial {
            w.writeUInt32(5)
            w.writeUInt32(writeFloatTextureRef(m.index))
        } else if let m = mat as? CoatedDiffuseMaterial {
            w.writeUInt32(6)
            w.writeUInt32(writeSpectrumTextureRef(m.reflectance))
            w.writeUInt32(writeFloatTextureRef(m.uRoughness))
            w.writeUInt32(writeFloatTextureRef(m.vRoughness))
            w.writeUInt32(writeFloatTextureRef(m.thickness))
            w.writeUInt32(writeFloatTextureRef(m.eta))
            w.writeUInt32(writeSpectrumTextureRef(m.albedo))
            w.writeUInt32(writeFloatTextureRef(m.g))
            w.writeUInt32(UInt32(m.maxDepth))
            w.writeUInt32(UInt32(m.nSamples))
            w.writeBool(m.remapRoughness)
        } else if let m = mat as? CoatedConductorMaterial {
            w.writeUInt32(7)
            w.writeUInt32(writeSpectrumTextureRef(m.conductorEta))
            w.writeUInt32(writeSpectrumTextureRef(m.conductorK))
            w.writeUInt32(writeFloatTextureRef(m.conductorURoughness))
            w.writeUInt32(writeFloatTextureRef(m.conductorVRoughness))
            w.writeUInt32(writeFloatTextureRef(m.interfaceURoughness))
            w.writeUInt32(writeFloatTextureRef(m.interfaceVRoughness))
            w.writeUInt32(writeFloatTextureRef(m.thickness))
            w.writeUInt32(writeFloatTextureRef(m.interfaceEta))
            w.writeUInt32(writeSpectrumTextureRef(m.albedo))
            w.writeUInt32(writeFloatTextureRef(m.g))
            w.writeUInt32(UInt32(m.maxDepth))
            w.writeUInt32(UInt32(m.nSamples))
            w.writeBool(m.remapRoughness)
        } else if let m = mat as? MixMaterial {
            w.writeUInt32(8)
            w.writeUInt32(writeMaterialRef(m.m1))
            w.writeUInt32(writeMaterialRef(m.m2))
            w.writeUInt32(writeFloatTextureRef(m.amount))
        } else if let m = mat as? HairMaterial {
            w.writeUInt32(9)
            if let s = m.sigmaA { w.writeBool(true); w.writeUInt32(writeSpectrumTextureRef(s)) } else { w.writeBool(false) }
            if let c = m.color { w.writeBool(true); w.writeUInt32(writeSpectrumTextureRef(c)) } else { w.writeBool(false) }
            if let e = m.eumelanin { w.writeBool(true); w.writeUInt32(writeFloatTextureRef(e)) } else { w.writeBool(false) }
            if let p = m.pheomelanin { w.writeBool(true); w.writeUInt32(writeFloatTextureRef(p)) } else { w.writeBool(false) }
            w.writeUInt32(writeFloatTextureRef(m.eta))
            w.writeUInt32(writeFloatTextureRef(m.betaM))
            w.writeUInt32(writeFloatTextureRef(m.betaN))
            w.writeUInt32(writeFloatTextureRef(m.alpha))
        } else if let m = mat as? SubsurfaceMaterial {
            w.writeUInt32(10)
            w.writeUInt32(writeSpectrumTextureRef(m.reflectance))
            w.writeUInt32(writeSpectrumTextureRef(m.mfp))
            w.writeUInt32(writeFloatTextureRef(m.eta))
            w.writeUInt32(writeFloatTextureRef(m.uRoughness))
            w.writeUInt32(writeFloatTextureRef(m.vRoughness))
            w.writeBool(m.remapRoughness)
            w.writeFloat(m.scale)
        } else if let m = mat as? DiffuseTransmissionMaterial {
            w.writeUInt32(11)
            w.writeUInt32(writeSpectrumTextureRef(m.reflectance))
            w.writeUInt32(writeSpectrumTextureRef(m.transmittance))
            w.writeUInt32(writeFloatTextureRef(m.scale))
        } else if let m = mat as? MeasuredMaterial {
            w.writeUInt32(12)
            w.writeString(m.filename)
            writeBSDFData(w, m.brdfData)
        } else {
            // Unknown material → matte fallback
            w.writeUInt32(0)
            let fallbackKd = ConstantTexture<Spectrumf>(value: Spectrumf(values: [0.5, 0.5, 0.5, 1.0]))
            let fallbackSigma = ConstantTexture<Float>(value: 0)
            w.writeUInt32(writeSpectrumTextureRef(fallbackKd))
            w.writeUInt32(writeFloatTextureRef(fallbackSigma))
        }
    }

    private func writeBSDFData(_ w: LoomBinaryWriter, _ data: BSDFData) {
        w.writeFloatArray(data.phiI)
        w.writeFloatArray(data.thetaI)
        w.writeFloatArray(data.wavelengths)
        w.writeFloatArray(data.ndf)
        w.writeFloatArray(data.sigma)
        w.writeUInt32(UInt32(data.ndfXSize))
        w.writeUInt32(UInt32(data.ndfYSize))
        w.writeFloatArray(data.vndf)
        w.writeUInt32(UInt32(data.vndfXSize))
        w.writeUInt32(UInt32(data.vndfYSize))
        w.writeFloatArray(data.luminance)
        w.writeUInt32(UInt32(data.lumXSize))
        w.writeUInt32(UInt32(data.lumYSize))
        w.writeFloatArray(data.rgb)
        w.writeUInt32(UInt32(data.rgbXSize))
        w.writeUInt32(UInt32(data.rgbYSize))
        w.writeFloatArray(data.spectra)
        w.writeUInt32(UInt32(data.spectraXSize))
        w.writeUInt32(UInt32(data.spectraYSize))
    }

    // MARK: - Lights

    private func writeLights() -> Data {
        let w = LoomBinaryWriter()
        // Only standalone lights (not DiffuseAreaLight — those are stored on primitives)
        let standaloneLights = builder.lights.filter { !($0 is DiffuseAreaLight) }
        w.writeUInt32(UInt32(standaloneLights.count))
        for light in standaloneLights {
            writeLight(w, light)
        }
        return w.data
    }

    private func writeLight(_ w: LoomBinaryWriter, _ light: Light) {
        if let pl = light as? PointLight {
            w.writeUInt32(0)
            w.writePoint3f(pl.pLight)
            w.writeSpectrumf(pl.i)
            w.writeFloat(pl.blackbodyTemperature)
            w.writeFloat(pl.blackbodyScale)
        } else if let dl = light as? DistantLight {
            w.writeUInt32(1)
            w.writeVector3f(dl.wLight)
            w.writeSpectrumf(dl.l)
            w.writeFloat(dl.blackbodyTemperature)
            w.writeFloat(dl.blackbodyScale)
        } else if let sl = light as? SpotLight {
            w.writeUInt32(2)
            w.writeSpectrumf(sl.I)
            w.writePoint3f(sl.pLight)
            w.writeVector3f(sl.wLight)
            w.writeFloat(sl.cosTotalWidth)
            w.writeFloat(sl.cosFalloffStart)
            w.writeTransform(sl.pWorldToObj.inverse()) // store objToWorld
            w.writeFloat(sl.blackbodyTemperature)
            w.writeFloat(sl.blackbodyScale)
        } else if let gl = light as? GoniometricLight {
            w.writeUInt32(3)
            w.writeSpectrumf(gl.I)
            w.writePoint3f(gl.pLight)
            w.writeString(gl.texMapName)
            w.writeTransform(gl.pWorldToObj.inverse())
        } else if let pl = light as? ProjectionLight {
            w.writeUInt32(4)
            w.writeSpectrumf(pl.I)
            w.writePoint3f(pl.pLight)
            w.writeString(pl.texMapName)
            w.writeFloat(pl.fov)
            w.writeTransform(pl.pWorldToObj.inverse())
        } else if let il = light as? ImageInfiniteLight {
            w.writeUInt32(6) // imageInfinite
            w.writeSpectrumf(il.L)
            w.writeString(il.filename)
            w.writeTransform(il.lightToWorld)
            let portalVertices = il.portalVertices
            let hasPortal = portalVertices?.count == 4
            w.writeBool(hasPortal)
            if let portalVertices, hasPortal {
                for v in portalVertices {
                    w.writePoint3f(v)
                }
            }
        } else if let il = light as? InfiniteAreaLight {
            w.writeUInt32(5) // infiniteArea
            w.writeSpectrumf(il.L)
            w.writeTransform(il.lightToWorld)
            w.writeString(il.filename ?? "")
            w.writeFloat(il.blackbodyTemperature)
            w.writeFloat(il.blackbodyScale)
        }
    }

    // MARK: - Instances

    private func writeInstances() -> Data {
        let w = LoomBinaryWriter()
        w.writeUInt32(UInt32(builder.instancedPrimitives.count))
        for (name, prims) in builder.instancedPrimitives {
            w.writeString(name)
            w.writeUInt32(UInt32(prims.count))
            for prim in prims {
                writePrimitive(w, prim)
            }
        }
        return w.data
    }

    // MARK: - Primitives

    private func writePrimitives() -> Data {
        let w = LoomBinaryWriter()
        w.writeUInt32(UInt32(builder.primitives.count))
        for prim in builder.primitives {
            writePrimitive(w, prim)
        }
        return w.data
    }

    private func writePrimitive(_ w: LoomBinaryWriter, _ prim: Primitive) {
        if let geo = prim as? GeometricPrimitive {
            w.writeUInt32(0) // geometric
            writeShape(w, geo.shape)
            w.writeUInt32(writeMaterialRef(geo.material))
            w.writeString(geo.insideMedium)
            w.writeString(geo.outsideMedium)
            // Area light emission
            if let areaLight = geo.areaLight as? DiffuseAreaLight {
                w.writeBool(true)
                w.writeSpectrumf(areaLight.Lemit)
                w.writeBool(areaLight.twoSided)
                writeDiffuseAreaLightImage(w, image: areaLight.emissionImage, imageScale: areaLight.imageScale)
                w.writeFloat(areaLight.blackbodyTemperature)
                w.writeFloat(areaLight.blackbodyScale)
            } else {
                w.writeBool(false)
            }
        } else if let mesh = prim as? MeshPrimitive {
            w.writeUInt32(1) // mesh
            writeTriangleMesh(w, mesh.mesh)
            w.writeUInt32(writeMaterialRef(mesh.material))
            w.writeTransform(mesh.objectToWorld)
            w.writeString(mesh.insideMedium)
            w.writeString(mesh.outsideMedium)
            // Area light emission
            if let emission = mesh.areaLightEmission {
                w.writeBool(true)
                w.writeSpectrumf(emission)
                w.writeBool(mesh.areaLightTwoSided)
                writeDiffuseAreaLightImage(w, image: mesh.areaLightEmissionImage, imageScale: mesh.areaLightImageScale)
                w.writeFloat(mesh.areaLightBlackbodyTemperature)
                w.writeFloat(mesh.areaLightBlackbodyScale)
            } else {
                w.writeBool(false)
            }
        } else if let inst = prim as? InstancePrimitive {
            w.writeUInt32(2) // instance
            let protoId = ObjectIdentifier(inst.prototype as AnyObject)
            let name = prototypeToName[protoId] ?? ""
            w.writeString(name)
            w.writeTransform(inst.instanceToWorld)
        }
    }

    private func writeDiffuseAreaLightImage(_ w: LoomBinaryWriter, image: DiffuseAreaLightImage?, imageScale: Spectrumf?) {
        guard let image, let imageScale else {
            w.writeBool(false)
            return
        }
        w.writeBool(true)
        w.writeUInt32(UInt32(image.width))
        w.writeUInt32(UInt32(image.height))
        w.writeSpectrumf(imageScale)
        for pixel in image.pixels {
            w.writeSIMD3(pixel)
        }
    }

    // MARK: - Shapes

    private func writeShape(_ w: LoomBinaryWriter, _ shape: Shape) {
        if let s = shape as? Sphere {
            w.writeUInt32(0)
            w.writeTransform(s.objectToWorld)
            w.writeBool(s.reverseOrientation)
            w.writeFloat(s.radius)
            w.writeFloat(s.zMin); w.writeFloat(s.zMax)
            w.writeFloat(s.phiMax * radiansToDegrees)
        } else if let s = shape as? Cylinder {
            w.writeUInt32(1)
            w.writeTransform(s.objectToWorld)
            w.writeBool(s.reverseOrientation)
            w.writeFloat(s.radius)
            w.writeFloat(s.zMin); w.writeFloat(s.zMax)
            w.writeFloat(s.phiMax * radiansToDegrees)
        } else if let s = shape as? Disk {
            w.writeUInt32(2)
            w.writeTransform(s.objectToWorld)
            w.writeBool(s.reverseOrientation)
            w.writeFloat(s.height)
            w.writeFloat(s.radius)
            w.writeFloat(s.innerRadius)
            w.writeFloat(s.phiMax * radiansToDegrees)
        } else if let s = shape as? Cone {
            w.writeUInt32(3)
            w.writeTransform(s.objectToWorld)
            w.writeBool(s.reverseOrientation)
            w.writeFloat(s.radius)
            w.writeFloat(s.height)
            w.writeFloat(s.phiMax * radiansToDegrees)
        } else if let s = shape as? Curve {
            w.writeUInt32(4)
            w.writeTransform(s.objectToWorld)
            w.writeBool(s.reverseOrientation)
            w.writeString(s.type)
            w.writeString(s.basis)
            w.writeUInt32(UInt32(s.p.count))
            for p in s.p {
                w.writePoint3f(p)
            }
            w.writeFloatArray(s.width)
        } else if let s = shape as? Paraboloid {
            w.writeUInt32(5)
            w.writeTransform(s.objectToWorld)
            w.writeBool(s.reverseOrientation)
            w.writeFloat(s.radius)
            w.writeFloat(s.zMin)
            w.writeFloat(s.zMax)
            w.writeFloat(s.phiMax * radiansToDegrees)
        } else if let s = shape as? Hyperboloid {
            w.writeUInt32(6)
            w.writeTransform(s.objectToWorld)
            w.writeBool(s.reverseOrientation)
            w.writePoint3f(s.p1)
            w.writePoint3f(s.p2)
            w.writeFloat(s.phiMax * radiansToDegrees)
        } else {
            // Unknown shape — write sphere placeholder
            w.writeUInt32(0)
            w.writeTransform(Transform())
            w.writeBool(false)
            w.writeFloat(1); w.writeFloat(-1); w.writeFloat(1); w.writeFloat(360)
        }
    }

    private func writeTriangleMesh(_ w: LoomBinaryWriter, _ mesh: TriangleMesh) {
        w.writeUInt32(UInt32(mesh.nTriangles))
        w.writeUInt32(UInt32(mesh.nVertices))
        // Vertex indices
        w.writeUInt32(UInt32(mesh.vertexIndices.count))
        for idx in mesh.vertexIndices { w.writeUInt32(UInt32(idx)) }
        // Positions
        for p in mesh.p { w.writePoint3f(p) }
        // Normals
        if let normals = mesh.n {
            w.writeBool(true)
            for n in normals { w.writeNormal3f(n) }
        } else {
            w.writeBool(false)
        }
        // UVs
        if let uvs = mesh.uv {
            w.writeBool(true)
            for uv in uvs { w.writeFloat(uv.u); w.writeFloat(uv.v) }
        } else {
            w.writeBool(false)
        }
    }

    // MARK: - Helpers

    private func wrapModeToUInt8(_ mode: ImageWrapMode) -> UInt8 {
        switch mode {
        case .repeatMode: return 0
        case .black: return 1
        case .clamp: return 2
        }
    }
}

// MARK: - LoomReader

public class LoomReader {
    private let data: Data

    // Reconstructed objects
    private var floatTextures: [Texture<Float>] = []
    private var spectrumTextures: [Texture<Spectrumf>] = []
    private var materials: [Material] = []
    private var floatTextureNames: [String] = []
    private var spectrumTextureNames: [String] = []
    private var materialNames: [String] = []
    private var fileVersion: UInt32 = loomVersion

    // Image blobs
    private var imageBlobs: [(filename: String, data: [Float], width: Int, height: Int, channels: Int)] = []

    public init(data: Data) {
        self.data = data
    }

    public init(url: URL) throws {
        // Memory-map large files to avoid peak memory spike from full-file load
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if fileSize > 10 * 1024 * 1024 {
            self.data = try Data(contentsOf: url, options: .mappedIfSafe)
        } else {
            self.data = try Data(contentsOf: url)
        }
    }

    public func read() throws -> (builder: SceneBuilder, state: ParserState, camera: Camera, resolution: (x: Int, y: Int)) {
        let r = LoomBinaryReader(data: data)

        // Header
        let magic = r.readUInt32()
        guard magic == loomMagic else {
            throw NSError(domain: "LoomFormat", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not a valid .loom file (bad magic)"])
        }
        let version = r.readUInt32()
        guard version >= 1 && version <= loomVersion else {
            throw NSError(domain: "LoomFormat", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unsupported .loom version \(version)"])
        }
        fileVersion = version
        let _ = r.readUInt32() // flags
        let sectionCount = Int(r.readUInt32())

        // Read TOC
        var toc: [UInt32: (offset: Int, size: Int)] = [:]
        for _ in 0..<sectionCount {
            let type = r.readUInt32()
            let offset = r.readUInt64()
            let size = r.readUInt64()
            toc[type] = (Int(offset), Int(size))
        }

        let state = ParserState()
        let builder = SceneBuilder(state: state)

        // Read sections in dependency order
        var filmResolution = (x: 400, y: 300)

        if let entry = toc[sectionSettings] {
            r.seek(to: entry.offset)
            readSettings(r, builder: builder, state: state, resolution: &filmResolution)
        }

        if let entry = toc[sectionCamera] {
            r.seek(to: entry.offset)
            readCamera(r, state: state)
        }

        if let entry = toc[sectionSampler] {
            r.seek(to: entry.offset)
            readSampler(r, builder: builder)
        }

        if let entry = toc[sectionFilter] {
            r.seek(to: entry.offset)
            readFilter(r, builder: builder)
        }

        if let entry = toc[sectionMedia] {
            r.seek(to: entry.offset)
            readMedia(r, builder: builder)
        }

        if let entry = toc[sectionImageBlobs] {
            r.seek(to: entry.offset)
            readImageBlobs(r)
        }

        if let entry = toc[sectionFloatTextures] {
            r.seek(to: entry.offset)
            readFloatTextures(r)
        }

        if let entry = toc[sectionSpectrumTextures] {
            r.seek(to: entry.offset)
            readSpectrumTextures(r)
        }

        if let entry = toc[sectionMaterials] {
            r.seek(to: entry.offset)
            readMaterials(r)
        }

        // Populate named dictionaries
        for (i, name) in floatTextureNames.enumerated() {
            if !name.hasPrefix("__anon_") { builder.namedFloatTextures[name] = floatTextures[i] }
        }
        for (i, name) in spectrumTextureNames.enumerated() {
            if !name.hasPrefix("__anon_") { builder.namedSpectrumTextures[name] = spectrumTextures[i] }
        }
        for (i, name) in materialNames.enumerated() {
            if !name.hasPrefix("__anon_") { builder.namedMaterials[name] = materials[i] }
        }

        if let entry = toc[sectionInstances] {
            r.seek(to: entry.offset)
            readInstances(r, builder: builder)
        }

        if let entry = toc[sectionPrimitives] {
            r.seek(to: entry.offset)
            readPrimitives(r, builder: builder)
        }

        if let entry = toc[sectionLights] {
            r.seek(to: entry.offset)
            readLights(r, builder: builder)
        }

        state.filmResolution = filmResolution

        // Build camera from state
        let camera = buildCamera(state: state, resolution: filmResolution)

        return (builder, state, camera, filmResolution)
    }

    // MARK: - Section Readers

    private func readSettings(_ r: LoomBinaryReader, builder: SceneBuilder, state: ParserState, resolution: inout (x: Int, y: Int)) {
        builder.integratorName = r.readString()
        builder.maxDepth = Int(r.readUInt32())
        resolution.x = Int(r.readUInt32())
        resolution.y = Int(r.readUInt32())
        var fs = FilmSensorSettings()
        fs.iso = r.readFloat()
        fs.whiteBalance = r.readFloat()
        fs.sensorName = r.readString()
        fs.outputColorSpaceName = r.readString()
        fs.maxComponentValue = r.readFloat()
        state.filmSensorSettings = fs
        if r.remaining >= 2 {
            builder.simplePathSettings.sampleLights = r.readBool()
            builder.simplePathSettings.sampleBSDF = r.readBool()
        }
        if r.remaining >= 5 {
            builder.aoSettings.cosSample = r.readBool()
            builder.aoSettings.maxDistance = r.readFloat()
        }
        if r.remaining >= 12 {
            state.filmSettings.typeName = r.readString()
            state.filmSettings.filename = r.readString()
            state.filmSettings.diagonal = r.readFloat()
        }
        if r.remaining >= 4 {
            builder.globalSeed = Int(r.readUInt32())
        }
        if r.remaining >= 1 {
            builder.disablePixelJitter = r.readBool()
        }
        if r.remaining >= 1 {
            builder.disableTextureFiltering = r.readBool()
        }
        if r.remaining >= 1 {
            builder.disableImageTextures = r.readBool()
        }
        if r.remaining >= 1 {
            builder.disableWavelengthJitter = r.readBool()
        }
        if r.remaining >= 4 {
            builder.renderCoordinateSystem = r.readString()
        }
        if r.remaining >= 1 {
            builder.regularizePathBSDFs = r.readBool()
        }
        if fileVersion >= 8 && r.remaining >= 4 {
            let strategy = r.readString().lowercased()
            switch strategy {
            case "uniform", "power", "bvh", "exhaustive":
                builder.lightSamplerStrategy = strategy
            default:
                builder.lightSamplerStrategy = "bvh"
            }
        }
        if r.remaining >= 16 {
            state.filmCropWindow = FilmCropWindow(xMin: r.readFloat(),
                                                  xMax: r.readFloat(),
                                                  yMin: r.readFloat(),
                                                  yMax: r.readFloat())
        }
        if fileVersion >= 14 && r.remaining >= 16 {
            builder.sppmSettings.photonsPerIteration = Int(r.readInt32())
            builder.sppmSettings.initialRadius = r.readFloat()
            builder.sppmSettings.alpha = r.readFloat()
            builder.sppmSettings.seed = Int(r.readInt32())
        }
        if fileVersion >= 14 && r.remaining >= 13 {
            let functionName = r.readString().lowercased()
            builder.functionSettings.functionName = FunctionIntegratorSettings.supportedFunctionNames.contains(functionName) ? functionName : "step"
            builder.functionSettings.filename = r.readString()
            builder.functionSettings.imageFilename = r.readString()
            builder.functionSettings.skipBad = r.readBool()
        }
    }

    private func readCamera(_ r: LoomBinaryReader, state: ParserState) {
        state.cameraType = r.readString()
        state.cameraTransform = r.readTransform()
        state.fov = r.readFloat()
        state.shutterOpen = r.readFloat()
        state.shutterClose = r.readFloat()
        state.lensRadius = r.readFloat()
        state.focalDistance = r.readFloat()
        state.cameraMediumName = r.readString()
        let eye = r.readPoint3f()
        let look = r.readPoint3f()
        let up = r.readVector3f()
        state.lookAt = (eye, look, up)
        if r.remaining >= 4 {
            state.sphericalMapping = r.readString()
        }
        if r.remaining >= 1 {
            let hasFrameAspectRatio = r.readBool()
            if hasFrameAspectRatio, r.remaining >= 4 {
                state.frameAspectRatio = r.readFloat()
            }
        }
        if fileVersion >= 15, r.remaining >= 1 {
            if r.readBool(), r.remaining >= 4 {
                state.realisticLensFileURL = URL(fileURLWithPath: r.readString())
            }
            if r.remaining >= 8 {
                state.realisticApertureDiameterMM = r.readFloat()
                state.realisticFocusDistance = r.readFloat()
            }
            if r.remaining >= 1 {
                let hasFocalLength = r.readBool()
                if hasFocalLength, r.remaining >= 4 {
                    state.realisticFallbackFocalLengthMM = r.readFloat()
                }
            }
        }
        if fileVersion >= 16, r.remaining >= 1 {
            if r.readBool(), r.remaining >= 16 {
                let xMin = r.readFloat()
                let xMax = r.readFloat()
                let yMin = r.readFloat()
                let yMax = r.readFloat()
                state.screenWindow = Bounds3f(Point3f(xMin, yMin, 0), Point3f(xMax, yMax, 0))
            }
        }
    }

    private func readSampler(_ r: LoomBinaryReader, builder: SceneBuilder) {
        let type = r.readUInt32()
        let spp = Int(r.readUInt32())
        switch type {
        case 1:
            let randomization = fileVersion >= 7 && r.remaining >= 4 ? SobolRandomization(sceneValue: r.readString()) : .permuteDigits
            let seed = fileVersion >= 7 && r.remaining >= 4 ? Int(r.readUInt32()) : 0
            builder.sampler = HaltonSampler(samplesPerPixel: spp,
                                            fullResolution: simd_int2(1, 1),
                                            randomization: randomization,
                                            seed: seed)
        case 2:
            let randomization = fileVersion >= 7 && r.remaining >= 4 ? SobolRandomization(sceneValue: r.readString()) : .fastOwen
            let seed = fileVersion >= 7 && r.remaining >= 4 ? Int(r.readUInt32()) : 0
            builder.sampler = SobolSampler(samplesPerPixel: spp,
                                           fullResolution: (1, 1),
                                           randomization: randomization,
                                           seed: seed)
        case 3:
            let randomization = r.remaining >= 4 ? SobolRandomization(sceneValue: r.readString()) : .fastOwen
            let seed = r.remaining >= 4 ? Int(r.readUInt32()) : 0
            builder.sampler = PaddedSobolSampler(samplesPerPixel: spp, randomization: randomization, seed: seed)
        case 4:
            let randomization = r.remaining >= 4 ? SobolRandomization(sceneValue: r.readString()) : .fastOwen
            let seed = r.remaining >= 4 ? Int(r.readUInt32()) : 0
            builder.sampler = ZSobolSampler(samplesPerPixel: spp, fullResolution: (1, 1), randomization: randomization, seed: seed)
        case 5:
            let seed = r.remaining >= 4 ? Int(r.readUInt32()) : 0
            builder.sampler = PMJ02BNSampler(samplesPerPixel: spp, seed: seed)
        case 6:
            let xSamples = r.remaining >= 4 ? Int(r.readUInt32()) : max(1, Int(Float(spp).squareRoot()))
            let ySamples = r.remaining >= 4 ? Int(r.readUInt32()) : max(1, spp / max(1, xSamples))
            let jitter = r.remaining >= 1 ? r.readBool() : true
            let seed = r.remaining >= 4 ? Int(r.readUInt32()) : 0
            builder.sampler = StratifiedSampler(xSamples: xSamples, ySamples: ySamples, jitter: jitter, seed: seed)
        default:
            let seed = r.remaining >= 4 ? Int(r.readUInt32()) : 0
            builder.sampler = IndependentSampler(samplesPerPixel: spp, seed: seed)
        }
    }

    private func readFilter(_ r: LoomBinaryReader, builder: SceneBuilder) {
        let type = r.readUInt32()
        switch type {
        case 0: // gaussian
            let rx = r.readFloat(), ry = r.readFloat()
            let value = r.readFloat()
            if fileVersion >= 6 {
                builder.pixelFilter = GaussianFilter(radius: simd_float2(rx, ry), sigma: value)
            } else {
                builder.pixelFilter = GaussianFilter(radius: simd_float2(rx, ry), alpha: value)
            }
        case 1: // triangle
            let rx = r.readFloat(), ry = r.readFloat()
            builder.pixelFilter = TriangleFilter(radius: simd_float2(rx, ry))
        case 2: // box
            let rx = r.readFloat(), ry = r.readFloat()
            builder.pixelFilter = BoxFilter(radius: simd_float2(rx, ry))
        case 3: // mitchell
            let rx = r.readFloat(), ry = r.readFloat()
            let B = r.readFloat(), C = r.readFloat()
            builder.pixelFilter = MitchellFilter(radius: simd_float2(rx, ry), B: B, C: C)
        case 4: // lanczos
            let rx = r.readFloat(), ry = r.readFloat()
            let tau = r.readFloat()
            builder.pixelFilter = LanczosSincFilter(radius: simd_float2(rx, ry), tau: tau)
        default:
            break
        }
    }

    private func readMedia(_ r: LoomBinaryReader, builder: SceneBuilder) {
        let count = Int(r.readUInt32())
        for _ in 0..<count {
            let name = r.readString()
            let type = r.readUInt32()
            if type == 0 {
                let sigma_a = r.readSpectrumf()
                let sigma_s = r.readSpectrumf()
                let le: Spectrumf
                let leScale: Float
                if fileVersion >= 2 {
                    le = r.readSpectrumf()
                    leScale = r.readFloat()
                } else {
                    le = Spectrumf(constant: 0)
                    leScale = 0
                }
                let g = r.readFloat()
                builder.namedMedia[name] = HomogeneousMedium(sigma_a: sigma_a, sigma_s: sigma_s,
                                                             le: le, leScale: leScale, g: g)
            } else if type == 1 {
                let sigma_a = r.readSpectrumf()
                let sigma_s = r.readSpectrumf()
                let le: Spectrumf
                let leScale: Float
                let leScaleGrid: [Float]
                let temperatureGrid: [Float]
                let temperatureScale: Float
                let temperatureOffset: Float
                if fileVersion >= 2 {
                    le = r.readSpectrumf()
                    leScale = r.readFloat()
                    leScaleGrid = r.readFloatArray()
                    temperatureGrid = r.readFloatArray()
                    temperatureScale = r.readFloat()
                    temperatureOffset = r.readFloat()
                } else {
                    le = Spectrumf(constant: 0)
                    leScale = 0
                    leScaleGrid = []
                    temperatureGrid = []
                    temperatureScale = 1
                    temperatureOffset = 0
                }
                let g = r.readFloat()
                let scale = r.readFloat()
                let homogeneousMajorantDensity: Float?
                if fileVersion >= 20 {
                    let hasHomogeneousMajorant = r.readBool()
                    homogeneousMajorantDensity = hasHomogeneousMajorant ? r.readFloat() : nil
                } else {
                    homogeneousMajorantDensity = nil
                }
                let nx = Int(r.readUInt32())
                let ny = Int(r.readUInt32())
                let nz = Int(r.readUInt32())
                let density = r.readFloatArray()
                let m2w = r.readSIMD4x4()
                let w2m = r.readSIMD4x4()
                let textureCoordOffset = fileVersion >= 22 ? r.readSIMD3() : .zero
                builder.namedMedia[name] = GridMedium(sigma_a: sigma_a, sigma_s: sigma_s,
                    le: le, leScale: leScale, leScaleGrid: leScaleGrid,
                    temperatureGrid: temperatureGrid, temperatureScale: temperatureScale, temperatureOffset: temperatureOffset,
                    g: g,
                    densityGrid: density, nx: nx, ny: ny, nz: nz,
                    mediumToWorld: m2w, worldToMedium: w2m, scale: scale,
                    homogeneousMajorantDensity: homogeneousMajorantDensity,
                    textureCoordOffset: textureCoordOffset)
            } else if type == 2 {
                let sigmaA = r.readSpectrumfArray()
                let sigmaS = r.readSpectrumfArray()
                let leGrid: [Spectrumf]
                let leScale: Float
                if fileVersion >= 2 {
                    leGrid = r.readSpectrumfArray()
                    leScale = r.readFloat()
                } else {
                    leGrid = []
                    leScale = 0
                }
                let g = r.readFloat()
                let scale = r.readFloat()
                let nx = Int(r.readUInt32())
                let ny = Int(r.readUInt32())
                let nz = Int(r.readUInt32())
                let m2w = r.readSIMD4x4()
                let w2m = r.readSIMD4x4()
                builder.namedMedia[name] = RGBGridMedium(sigmaAGrid: sigmaA, sigmaSGrid: sigmaS,
                    leGrid: leGrid, leScale: leScale, g: g,
                    nx: nx, ny: ny, nz: nz, mediumToWorld: m2w, worldToMedium: w2m, scale: scale)
            }
        }
    }

    private func readImageBlobs(_ r: LoomBinaryReader) {
        let count = Int(r.readUInt32())
        for _ in 0..<count {
            let filename = r.readString()
            let width = Int(r.readUInt32())
            let height = Int(r.readUInt32())
            let format = r.readUInt8()
            let _ = r.readUInt8() // reserved
            let channels = format == 0 ? 1 : 4
            let floatCount = width * height * channels
            var data = [Float]()
            data.reserveCapacity(floatCount)
            for _ in 0..<floatCount { data.append(r.readFloat()) }
            imageBlobs.append((filename, data, width, height, channels))
        }
    }

    // MARK: - Texture Reading

    private func readUVMapping(_ r: LoomBinaryReader) -> UVMapping2D {
        let su = r.readFloat(), sv = r.readFloat(), du = r.readFloat(), dv = r.readFloat()
        return UVMapping2D(su: su, sv: sv, du: du, dv: dv)
    }

    private func uint8ToWrapMode(_ v: UInt8) -> ImageWrapMode {
        switch v {
        case 1: return .black
        case 2: return .clamp
        default: return .repeatMode
        }
    }

    private func readFloatTextures(_ r: LoomBinaryReader) {
        let count = Int(r.readUInt32())
        for _ in 0..<count {
            let name = r.readString()
            let tex = readFloatTexture(r)
            floatTextures.append(tex)
            floatTextureNames.append(name)
        }
    }

    private func readFloatTexture(_ r: LoomBinaryReader) -> Texture<Float> {
        let type = r.readUInt32()
        switch type {
        case 0: // constant
            return ConstantTexture<Float>(value: r.readFloat())
        case 1: // image
            let blobIdx = Int(r.readUInt32())
            let filename = r.readString()
            let mapping = readUVMapping(r)
            let wrapMode = uint8ToWrapMode(r.readUInt8())
            let scale = r.readFloat()
            if blobIdx < imageBlobs.count {
                let blob = imageBlobs[blobIdx]
                let mipmap = MIPMap<Float>(data: blob.data, width: blob.width, height: blob.height, wrapMode: wrapMode, filename: filename, scale: scale) { s in s.values[0] }
                return ImageTexture<Float>(mapping: mapping, mipmap: mipmap, filename: filename)
            }
            return ConstantTexture<Float>(value: 0)
        case 2: // scale
            let texIdx = Int(r.readUInt32()), scaleIdx = Int(r.readUInt32())
            return ScaleTexture<Float>(tex: getFloatTex(texIdx), scale: getFloatTex(scaleIdx)) { $0 * $1 }
        case 3: // mix
            let t1 = Int(r.readUInt32()), t2 = Int(r.readUInt32()), amt = Int(r.readUInt32())
            return MixTexture<Float>(tex1: getFloatTex(t1), tex2: getFloatTex(t2), amount: getFloatTex(amt)) { a, b, t in a * (1-t) + b * t }
        case 4: // checkerboard
            let t1 = Int(r.readUInt32()), t2 = Int(r.readUInt32())
            let mapping = readUVMapping(r)
            return CheckerboardTexture<Float>(mapping: mapping, tex1: getFloatTex(t1), tex2: getFloatTex(t2))
        case 5: // wrinkled
            let transform = r.readTransform()
            let octaves = Int(r.readUInt32())
            let omega = r.readFloat()
            return WrinkledTexture(textureToWorld: transform, octaves: octaves, omega: omega)
        case 6: // fbm
            let transform = r.readTransform()
            let octaves = Int(r.readUInt32())
            let omega = r.readFloat()
            return FBmTexture(textureToWorld: transform, octaves: octaves, omega: omega)
        case 7: // invert
            let texIdx = Int(r.readUInt32())
            return InvertFloatTexture(tex: getFloatTex(texIdx))
        case 8: // checkerboard3D
            let t1 = Int(r.readUInt32()), t2 = Int(r.readUInt32())
            let transform = r.readTransform()
            return Checkerboard3DTexture<Float>(textureToWorld: transform, tex1: getFloatTex(t1), tex2: getFloatTex(t2))
        case 9: // dots
            let inside = Int(r.readUInt32()), outside = Int(r.readUInt32())
            let mapping = readUVMapping(r)
            return DotsTexture<Float>(mapping: mapping, inside: getFloatTex(inside), outside: getFloatTex(outside))
        case 10: // bilerp
            let mapping = readUVMapping(r)
            let v00 = r.readFloat()
            let v01 = r.readFloat()
            let v10 = r.readFloat()
            let v11 = r.readFloat()
            return BilerpTexture<Float>(mapping: mapping, v00: v00, v01: v01, v10: v10, v11: v11) { v00, v01, v10, v11, s, t in
                let sClamped = min(max(s, 0.0), 1.0)
                let tClamped = min(max(t, 0.0), 1.0)
                return (1.0 - sClamped) * (1.0 - tClamped) * v00
                    + sClamped * (1.0 - tClamped) * v10
                    + (1.0 - sClamped) * tClamped * v01
                    + sClamped * tClamped * v11
            }
        case 11: // directionmix
            let t1 = Int(r.readUInt32()), t2 = Int(r.readUInt32())
            let dir = r.readVector3f()
            return DirectionMixTexture<Float>(tex1: getFloatTex(t1), tex2: getFloatTex(t2), dir: dir) { t1, t2, a in
                t1 * (1.0 - a) + t2 * a
            }
        case 12: // windy
            let transform = r.readTransform()
            return WindyTexture(textureToWorld: transform)
        default:
            return ConstantTexture<Float>(value: 0)
        }
    }

    private func readSpectrumTextures(_ r: LoomBinaryReader) {
        let count = Int(r.readUInt32())
        for _ in 0..<count {
            let name = r.readString()
            let tex = readSpectrumTexture(r)
            spectrumTextures.append(tex)
            spectrumTextureNames.append(name)
        }
    }

    private func readSpectrumTexture(_ r: LoomBinaryReader) -> Texture<Spectrumf> {
        let type = r.readUInt32()
        switch type {
        case 0: // constant
            return ConstantTexture<Spectrumf>(value: r.readSpectrumf())
        case 1: // image
            let blobIdx = Int(r.readUInt32())
            let filename = r.readString()
            let mapping = readUVMapping(r)
            let wrapMode = uint8ToWrapMode(r.readUInt8())
            let scale = r.readFloat()
            if blobIdx < imageBlobs.count {
                let blob = imageBlobs[blobIdx]
                // Reconstruct Spectrumf array from float data
                var specData = [Spectrumf]()
                let pixelCount = blob.width * blob.height
                specData.reserveCapacity(pixelCount)
                if blob.channels == 4 {
                    for i in 0..<pixelCount {
                        let base = i * 4
                        specData.append(Spectrumf(values: [blob.data[base], blob.data[base+1], blob.data[base+2], blob.data[base+3]]))
                    }
                } else {
                    for i in 0..<pixelCount {
                        let v = blob.data[i]
                        specData.append(Spectrumf(values: [v, v, v, 1.0]))
                    }
                }
                let mipmap = MIPMap<Spectrumf>(data: specData, width: blob.width, height: blob.height, wrapMode: wrapMode, filename: filename, scale: scale) { $0 }
                return ImageTexture<Spectrumf>(mapping: mapping, mipmap: mipmap, filename: filename)
            }
            return ConstantTexture<Spectrumf>(value: Spectrumf(constant: 0))
        case 2: // scale
            let texIdx = Int(r.readUInt32()), scaleIdx = Int(r.readUInt32())
            return ScaleTexture<Spectrumf>(tex: getSpecTex(texIdx), scale: getSpecTex(scaleIdx)) { $0 * $1 }
        case 3: // mix
            let t1 = Int(r.readUInt32()), t2 = Int(r.readUInt32()), amt = Int(r.readUInt32())
            return MixTexture<Spectrumf>(tex1: getSpecTex(t1), tex2: getSpecTex(t2), amount: getFloatTex(amt)) { a, b, t in
                a * (1-t) + b * t
            }
        case 4: // checkerboard
            let t1 = Int(r.readUInt32()), t2 = Int(r.readUInt32())
            let mapping = readUVMapping(r)
            return CheckerboardTexture<Spectrumf>(mapping: mapping, tex1: getSpecTex(t1), tex2: getSpecTex(t2))
        case 5: // invert
            let texIdx = Int(r.readUInt32())
            return InvertSpectrumTexture(tex: getSpecTex(texIdx))
        case 6: // checkerboard3D
            let t1 = Int(r.readUInt32()), t2 = Int(r.readUInt32())
            let transform = r.readTransform()
            return Checkerboard3DTexture<Spectrumf>(textureToWorld: transform, tex1: getSpecTex(t1), tex2: getSpecTex(t2))
        case 7: // dots
            let inside = Int(r.readUInt32()), outside = Int(r.readUInt32())
            let mapping = readUVMapping(r)
            return DotsTexture<Spectrumf>(mapping: mapping, inside: getSpecTex(inside), outside: getSpecTex(outside))
        case 8: // bilerp
            let mapping = readUVMapping(r)
            let v00 = r.readSpectrumf()
            let v01 = r.readSpectrumf()
            let v10 = r.readSpectrumf()
            let v11 = r.readSpectrumf()
            return BilerpTexture<Spectrumf>(mapping: mapping, v00: v00, v01: v01, v10: v10, v11: v11) { v00, v01, v10, v11, s, t in
                let sClamped = min(max(s, 0.0), 1.0)
                let tClamped = min(max(t, 0.0), 1.0)
                return v00 * ((1.0 - sClamped) * (1.0 - tClamped))
                    + v10 * (sClamped * (1.0 - tClamped))
                    + v01 * ((1.0 - sClamped) * tClamped)
                    + v11 * (sClamped * tClamped)
            }
        case 9: // directionmix
            let t1 = Int(r.readUInt32()), t2 = Int(r.readUInt32())
            let dir = r.readVector3f()
            return DirectionMixTexture<Spectrumf>(tex1: getSpecTex(t1), tex2: getSpecTex(t2), dir: dir) { t1, t2, a in
                t1 * (1.0 - a) + t2 * a
            }
        case 10: // marble
            let transform = r.readTransform()
            let octaves = Int(r.readUInt32())
            let omega = r.readFloat()
            let scale = r.readFloat()
            let variation = r.readFloat()
            return MarbleTexture(textureToWorld: transform, octaves: octaves, omega: omega, scale: scale, variation: variation)
        case 11: // floatToSpectrum
            let texIdx = Int(r.readUInt32())
            return FloatToSpectrumTexture(tex: getFloatTex(texIdx))
        case 12: // conductorKFromReflectance
            let texIdx = Int(r.readUInt32())
            return ConductorKFromReflectanceTexture(reflectance: getSpecTex(texIdx))
        default:
            return ConstantTexture<Spectrumf>(value: Spectrumf(constant: 0))
        }
    }

    private func getFloatTex(_ idx: Int) -> Texture<Float> {
        if idx >= 0 && idx < floatTextures.count { return floatTextures[idx] }
        return ConstantTexture<Float>(value: 0)
    }

    private func getSpecTex(_ idx: Int) -> Texture<Spectrumf> {
        if idx >= 0 && idx < spectrumTextures.count { return spectrumTextures[idx] }
        return ConstantTexture<Spectrumf>(value: Spectrumf(constant: 0))
    }

    private func getMaterial(_ idx: Int) -> Material? {
        if idx >= 0 && idx < materials.count { return materials[idx] }
        return nil
    }

    private func readBSDFData(_ r: LoomBinaryReader) -> BSDFData {
        let phiI = r.readFloatArray()
        let thetaI = r.readFloatArray()
        let wavelengths = r.readFloatArray()
        let ndf = r.readFloatArray()
        let sigma = r.readFloatArray()
        let ndfXSize = Int(r.readUInt32())
        let ndfYSize = Int(r.readUInt32())
        let vndf = r.readFloatArray()
        let vndfXSize = Int(r.readUInt32())
        let vndfYSize = Int(r.readUInt32())
        let luminance = r.readFloatArray()
        let lumXSize = Int(r.readUInt32())
        let lumYSize = Int(r.readUInt32())
        let rgb = r.readFloatArray()
        let rgbXSize = Int(r.readUInt32())
        let rgbYSize = Int(r.readUInt32())
        let spectra = r.readFloatArray()
        let spectraXSize = Int(r.readUInt32())
        let spectraYSize = Int(r.readUInt32())

        return BSDFData(phiI: phiI,
                        thetaI: thetaI,
                        wavelengths: wavelengths,
                        ndf: ndf,
                        sigma: sigma,
                        ndfXSize: ndfXSize,
                        ndfYSize: ndfYSize,
                        vndf: vndf,
                        vndfXSize: vndfXSize,
                        vndfYSize: vndfYSize,
                        luminance: luminance,
                        lumXSize: lumXSize,
                        lumYSize: lumYSize,
                        rgb: rgb,
                        rgbXSize: rgbXSize,
                        rgbYSize: rgbYSize,
                        spectra: spectra,
                        spectraXSize: spectraXSize,
                        spectraYSize: spectraYSize)
    }

    // MARK: - Material Reading

    private func readMaterials(_ r: LoomBinaryReader) {
        let count = Int(r.readUInt32())
        for _ in 0..<count {
            let name = r.readString()
            let mat = readMaterial(r)
            materials.append(mat)
            materialNames.append(name)
        }
    }

    private func readMaterial(_ r: LoomBinaryReader) -> Material {
        let dispIdx = r.readOptionalUInt32()
        let alphaIdx = r.readOptionalUInt32()
        let normalIdx = fileVersion >= 11 ? r.readOptionalUInt32() : nil

        let type = r.readUInt32()
        let mat: Material

        switch type {
        case 0: // matte
            let kdIdx = Int(r.readUInt32()), sigmaIdx = Int(r.readUInt32())
            mat = MatteMaterial(kd: getSpecTex(kdIdx), sigma: getFloatTex(sigmaIdx))
        case 1: // mirror
            let krIdx = Int(r.readUInt32())
            mat = MirrorMaterial(kr: getSpecTex(krIdx))
        case 2: // metal
            let etaIdx = Int(r.readUInt32()), kIdx = Int(r.readUInt32())
            let urIdx = Int(r.readUInt32()), vrIdx = Int(r.readUInt32())
            let remap = r.readBool()
            mat = MetalMaterial(eta: getSpecTex(etaIdx), k: getSpecTex(kIdx), uRoughness: getFloatTex(urIdx), vRoughness: getFloatTex(vrIdx), remapRoughness: remap)
        case 3: // glass
            let krIdx = Int(r.readUInt32()), ktIdx = Int(r.readUInt32())
            let urIdx = Int(r.readUInt32()), vrIdx = Int(r.readUInt32())
            let indexIdx = Int(r.readUInt32())
            let hasEtaSpec = r.readBool()
            let etaSpec: Texture<Spectrumf>? = hasEtaSpec ? getSpecTex(Int(r.readUInt32())) : nil
            let remap = r.readBool()
            mat = GlassMaterial(kr: getSpecTex(krIdx), kt: getSpecTex(ktIdx), uRoughness: getFloatTex(urIdx), vRoughness: getFloatTex(vrIdx), index: getFloatTex(indexIdx), etaSpectrum: etaSpec, remapRoughness: remap)
        case 4: // plastic
            let kdIdx = Int(r.readUInt32()), ksIdx = Int(r.readUInt32())
            let roughIdx = Int(r.readUInt32())
            let remap = fileVersion >= 10 ? r.readBool() : true
            mat = PlasticMaterial(kd: getSpecTex(kdIdx), ks: getSpecTex(ksIdx), roughness: getFloatTex(roughIdx), remapRoughness: remap)
        case 5: // thinDielectric
            let indexIdx = Int(r.readUInt32())
            mat = ThinDielectricMaterial(index: getFloatTex(indexIdx))
        case 6: // coatedDiffuse
            let refIdx = Int(r.readUInt32())
            let urIdx = Int(r.readUInt32()), vrIdx = Int(r.readUInt32())
            let thickIdx = Int(r.readUInt32()), etaIdx = Int(r.readUInt32())
            let albIdx = Int(r.readUInt32()), gIdx = Int(r.readUInt32())
            let maxD = Int(r.readUInt32()), nS = Int(r.readUInt32())
            let remap = r.readBool()
            mat = CoatedDiffuseMaterial(reflectance: getSpecTex(refIdx), uRoughness: getFloatTex(urIdx), vRoughness: getFloatTex(vrIdx), thickness: getFloatTex(thickIdx), eta: getFloatTex(etaIdx), albedo: getSpecTex(albIdx), g: getFloatTex(gIdx), maxDepth: maxD, nSamples: nS, remapRoughness: remap)
        case 7: // coatedConductor
            let cEtaIdx = Int(r.readUInt32()), cKIdx = Int(r.readUInt32())
            let curIdx = Int(r.readUInt32()), cvrIdx = Int(r.readUInt32())
            let iurIdx = Int(r.readUInt32()), ivrIdx = Int(r.readUInt32())
            let thickIdx = Int(r.readUInt32()), iEtaIdx = Int(r.readUInt32())
            let albIdx = Int(r.readUInt32()), gIdx = Int(r.readUInt32())
            let maxD = Int(r.readUInt32()), nS = Int(r.readUInt32())
            let remap = r.readBool()
            mat = CoatedConductorMaterial(conductorEta: getSpecTex(cEtaIdx), conductorK: getSpecTex(cKIdx), conductorURoughness: getFloatTex(curIdx), conductorVRoughness: getFloatTex(cvrIdx), interfaceURoughness: getFloatTex(iurIdx), interfaceVRoughness: getFloatTex(ivrIdx), thickness: getFloatTex(thickIdx), interfaceEta: getFloatTex(iEtaIdx), albedo: getSpecTex(albIdx), g: getFloatTex(gIdx), maxDepth: maxD, nSamples: nS, remapRoughness: remap)
        case 8: // mix
            let m1Idx = Int(r.readUInt32()), m2Idx = Int(r.readUInt32())
            let amtIdx = Int(r.readUInt32())
            mat = MixMaterial(m1: getMaterial(m1Idx) ?? MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)), sigma: ConstantTexture(value: 0)), m2: getMaterial(m2Idx) ?? MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)), sigma: ConstantTexture(value: 0)), amount: getFloatTex(amtIdx))
        case 10: // subsurface
            let refIdx = Int(r.readUInt32())
            let mfpIdx = Int(r.readUInt32())
            let etaIdx = Int(r.readUInt32())
            let urIdx = Int(r.readUInt32())
            let vrIdx = Int(r.readUInt32())
            let remap = r.readBool()
            let scale = r.readFloat()
            mat = SubsurfaceMaterial(reflectance: getSpecTex(refIdx), mfp: getSpecTex(mfpIdx), eta: getFloatTex(etaIdx), uRoughness: getFloatTex(urIdx), vRoughness: getFloatTex(vrIdx), remapRoughness: remap, scale: scale)
        case 11: // diffuseTransmission
            let refIdx = Int(r.readUInt32())
            let transIdx = Int(r.readUInt32())
            let scaleIdx = Int(r.readUInt32())
            mat = DiffuseTransmissionMaterial(reflectance: getSpecTex(refIdx), transmittance: getSpecTex(transIdx), scale: getFloatTex(scaleIdx))
        case 12: // measured
            let filename = r.readString()
            mat = MeasuredMaterial(filename: filename, brdfData: readBSDFData(r))
        case 9: // hair
            let hasSigmaA = r.readBool()
            let sigmaA: Texture<Spectrumf>? = hasSigmaA ? getSpecTex(Int(r.readUInt32())) : nil
            let hasColor = r.readBool()
            let color: Texture<Spectrumf>? = hasColor ? getSpecTex(Int(r.readUInt32())) : nil
            let hasEumelanin = r.readBool()
            let eumelanin: Texture<Float>? = hasEumelanin ? getFloatTex(Int(r.readUInt32())) : nil
            let hasPheomelanin = r.readBool()
            let pheomelanin: Texture<Float>? = hasPheomelanin ? getFloatTex(Int(r.readUInt32())) : nil
            let etaIdx = Int(r.readUInt32())
            let betaMIdx = Int(r.readUInt32()), betaNIdx = Int(r.readUInt32())
            let alphaIdx2 = Int(r.readUInt32())
            mat = HairMaterial(sigmaA: sigmaA, color: color, eumelanin: eumelanin, pheomelanin: pheomelanin, eta: getFloatTex(etaIdx), betaM: getFloatTex(betaMIdx), betaN: getFloatTex(betaNIdx), alpha: getFloatTex(alphaIdx2))
        default:
            mat = MatteMaterial(kd: ConstantTexture(value: Spectrumf(constant: 0.5)), sigma: ConstantTexture(value: 0))
        }

        if let dIdx = dispIdx { mat.displacement = getFloatTex(Int(dIdx)) }
        if let aIdx = alphaIdx { mat.alphaTexture = getFloatTex(Int(aIdx)) }
        if let nIdx = normalIdx { MaterialNormalMapStore.set(getSpecTex(Int(nIdx)), for: mat) }

        return mat
    }

    // MARK: - Lights Reading

    private func readLights(_ r: LoomBinaryReader, builder: SceneBuilder) {
        let count = Int(r.readUInt32())
        for _ in 0..<count {
            if let light = readLight(r) {
                builder.lights.append(light)
            }
        }
    }

    private func readLight(_ r: LoomBinaryReader) -> Light? {
        let type = r.readUInt32()
        switch type {
        case 0: // point
            let p = r.readPoint3f()
            let i = r.readSpectrumf()
            let blackbodyTemperature = fileVersion >= 12 ? r.readFloat() : 0
            let blackbodyScale = fileVersion >= 12 ? r.readFloat() : 0
            return PointLight(pLight: p, i: i, blackbodyTemperature: blackbodyTemperature, blackbodyScale: blackbodyScale)
        case 1: // distant
            let w = r.readVector3f()
            let l = r.readSpectrumf()
            let blackbodyTemperature = fileVersion >= 12 ? r.readFloat() : 0
            let blackbodyScale = fileVersion >= 12 ? r.readFloat() : 0
            return DistantLight(wLight: w, l: l, blackbodyTemperature: blackbodyTemperature, blackbodyScale: blackbodyScale)
        case 2: // spot
            let I = r.readSpectrumf()
            let _ = r.readPoint3f() // pLight (reconstructed from transform)
            let _ = r.readVector3f() // wLight
            let cosTotalWidth = r.readFloat()
            let cosFalloffStart = r.readFloat()
            let objToWorld = r.readTransform()
            // Reconstruct angles from cos values
            let totalWidth = acos(cosTotalWidth) * 180.0 / Float.pi
            let falloffStart = acos(cosFalloffStart) * 180.0 / Float.pi
            let blackbodyTemperature = fileVersion >= 12 ? r.readFloat() : 0
            let blackbodyScale = fileVersion >= 12 ? r.readFloat() : 0
            return SpotLight(pObjToWorld: objToWorld, I: I, totalWidth: totalWidth, falloffStart: falloffStart, blackbodyTemperature: blackbodyTemperature, blackbodyScale: blackbodyScale)
        case 3: // goniometric
            let I = r.readSpectrumf()
            let _ = r.readPoint3f() // pLight
            let texMapName = r.readString()
            let objToWorld = r.readTransform()
            return GoniometricLight(pObjToWorld: objToWorld, I: I, texMapName: texMapName)
        case 4: // projection
            let I = r.readSpectrumf()
            let _ = r.readPoint3f() // pLight
            let texMapName = r.readString()
            let fov = r.readFloat()
            let objToWorld = fileVersion >= 3 ? r.readTransform() : Transform()
            return ProjectionLight(pObjToWorld: objToWorld, I: I, texMapName: texMapName, fov: fov)
        case 5: // infiniteArea
            let L = r.readSpectrumf()
            let lightToWorld = r.readTransform()
            let filename = r.readString()
            let blackbodyTemperature = fileVersion >= 12 ? r.readFloat() : 0
            let blackbodyScale = fileVersion >= 12 ? r.readFloat() : 0
            return InfiniteAreaLight(lightToWorld: lightToWorld, L: L, filename: filename.isEmpty ? nil : filename, blackbodyTemperature: blackbodyTemperature, blackbodyScale: blackbodyScale)
        case 6: // imageInfinite
            let L = r.readSpectrumf()
            let filename = r.readString()
            let lightToWorld = r.readTransform()
            let light = ImageInfiniteLight(lightToWorld: lightToWorld, L: L, filename: filename)
            if fileVersion >= 13, r.readBool() {
                let vertices = (0..<4).map { _ in r.readPoint3f() }
                light.setPortal(vertices: vertices)
            }
            return light
        default:
            return nil
        }
    }

    // MARK: - Instances Reading

    private func readInstances(_ r: LoomBinaryReader, builder: SceneBuilder) {
        let count = Int(r.readUInt32())
        for _ in 0..<count {
            let name = r.readString()
            let primCount = Int(r.readUInt32())
            var prims: [Primitive] = []
            for _ in 0..<primCount {
                if let prim = readPrimitive(r, builder: builder, registerAreaLights: false) {
                    prims.append(prim)
                }
            }
            builder.instancedPrimitives[name] = prims
        }
    }

    // MARK: - Primitives Reading

    private func readPrimitives(_ r: LoomBinaryReader, builder: SceneBuilder) {
        let count = Int(r.readUInt32())
        for _ in 0..<count {
            if let prim = readPrimitive(r, builder: builder, registerAreaLights: true) {
                builder.primitives.append(prim)
            }
        }
    }

    private func readPrimitive(_ r: LoomBinaryReader, builder: SceneBuilder, registerAreaLights: Bool = true) -> Primitive? {
        let type = r.readUInt32()
        switch type {
        case 0: // geometric
            let shape = readShape(r)
            let matIdx = Int(r.readUInt32())
            let insideMedium = r.readString()
            let outsideMedium = r.readString()
            let hasAreaLight = r.readBool()
            var areaLight: AreaLight? = nil
            if hasAreaLight {
                let emission = r.readSpectrumf()
                let twoSided = r.readBool()
                let imagePayload = readDiffuseAreaLightImage(r)
                let blackbodyTemperature = fileVersion >= 12 ? r.readFloat() : 0
                let blackbodyScale = fileVersion >= 12 ? r.readFloat() : 0
                areaLight = DiffuseAreaLight(Lemit: emission,
                                             shape: shape,
                                             twoSided: twoSided,
                                             emissionImage: imagePayload.image,
                                             imageScale: imagePayload.imageScale,
                                             blackbodyTemperature: blackbodyTemperature,
                                             blackbodyScale: blackbodyScale)
                if registerAreaLights, let areaLight {
                    builder.lights.append(areaLight)
                }
            }
            return GeometricPrimitive(shape: shape, material: getMaterial(matIdx), areaLight: areaLight, insideMedium: insideMedium, outsideMedium: outsideMedium)
        case 1: // mesh
            let mesh = readTriangleMesh(r)
            let matIdx = Int(r.readUInt32())
            let objectToWorld = r.readTransform()
            let insideMedium = r.readString()
            let outsideMedium = r.readString()
            let hasEmission = r.readBool()
            var emission: Spectrumf? = nil
            var twoSided = false
            var emissionImage: DiffuseAreaLightImage? = nil
            var imageScale: Spectrumf? = nil
            var blackbodyTemperature: Float = 0
            var blackbodyScale: Float = 0
            if hasEmission {
                emission = r.readSpectrumf()
                twoSided = r.readBool()
                let imagePayload = readDiffuseAreaLightImage(r)
                emissionImage = imagePayload.image
                imageScale = imagePayload.imageScale
                if fileVersion >= 12 {
                    blackbodyTemperature = r.readFloat()
                    blackbodyScale = r.readFloat()
                }
            }
            if registerAreaLights, let emission, !emission.isBlack() {
                for triangleIndex in 0..<mesh.nTriangles {
                    let triangle = Triangle(objectToWorld: objectToWorld,
                                            worldToObject: objectToWorld.inverse(),
                                            reverseOrientation: false,
                                            mesh: mesh,
                                            triangleIndex: triangleIndex)
                    builder.lights.append(DiffuseAreaLight(Lemit: emission,
                                                           shape: triangle,
                                                           twoSided: twoSided,
                                                           emissionImage: emissionImage,
                                                           imageScale: imageScale,
                                                           blackbodyTemperature: blackbodyTemperature,
                                                           blackbodyScale: blackbodyScale))
                }
            }
            return MeshPrimitive(mesh: mesh,
                                 material: getMaterial(matIdx),
                                 objectToWorld: objectToWorld,
                                 worldToObject: objectToWorld.inverse(),
                                 insideMedium: insideMedium,
                                 outsideMedium: outsideMedium,
                                 areaLightEmission: emission,
                                 areaLightTwoSided: twoSided,
                                 areaLightEmissionImage: emissionImage,
                                 areaLightImageScale: imageScale,
                                 areaLightBlackbodyTemperature: blackbodyTemperature,
                                 areaLightBlackbodyScale: blackbodyScale)
        case 2: // instance
            let name = r.readString()
            let instanceToWorld = r.readTransform()
            if let prims = builder.instancedPrimitives[name] {
                let prototype: Primitive
                if prims.count > 1 {
                    prototype = BVHAccel(primitives: prims)
                } else {
                    prototype = SimpleAggregate(primitives: prims)
                }
                if registerAreaLights {
                    builder.appendInstancedAreaLights(for: prototype, instanceToWorld: instanceToWorld)
                }
                return InstancePrimitive(prototype: prototype, instanceToWorld: instanceToWorld)
            }
            return nil
        default:
            return nil
        }
    }

    private func readDiffuseAreaLightImage(_ r: LoomBinaryReader) -> (image: DiffuseAreaLightImage?, imageScale: Spectrumf?) {
        guard fileVersion >= 5 else { return (nil, nil) }
        guard r.readBool() else { return (nil, nil) }
        let width = Int(r.readUInt32())
        let height = Int(r.readUInt32())
        let imageScale = r.readSpectrumf()
        let count = max(0, width * height)
        var pixels: [simd_float3] = []
        pixels.reserveCapacity(count)
        for _ in 0..<count {
            pixels.append(r.readSIMD3())
        }
        return (DiffuseAreaLightImage(width: width, height: height, pixels: pixels), imageScale)
    }

    // MARK: - Shape Reading

    private func readShape(_ r: LoomBinaryReader) -> Shape {
        let type = r.readUInt32()
        switch type {
        case 0: // sphere
            let transform = r.readTransform()
            let rev = r.readBool()
            let radius = r.readFloat()
            let zMin = r.readFloat(), zMax = r.readFloat()
            let phiMax = r.readFloat()
            return Sphere(objectToWorld: transform, worldToObject: transform.inverse(), reverseOrientation: rev, radius: radius, zMin: zMin, zMax: zMax, phiMax: phiMax)
        case 1: // cylinder
            let transform = r.readTransform()
            let rev = r.readBool()
            let radius = r.readFloat()
            let zMin = r.readFloat(), zMax = r.readFloat()
            let phiMax = readShapePhiMaxDegrees(r)
            return Cylinder(objectToWorld: transform, worldToObject: transform.inverse(), reverseOrientation: rev, radius: radius, zMin: zMin, zMax: zMax, phiMax: phiMax)
        case 2: // disk
            let transform = r.readTransform()
            let rev = r.readBool()
            let height = r.readFloat()
            let radius = r.readFloat()
            let innerRadius = r.readFloat()
            let phiMax = readShapePhiMaxDegrees(r)
            return Disk(objectToWorld: transform, worldToObject: transform.inverse(), reverseOrientation: rev, height: height, radius: radius, innerRadius: innerRadius, phiMax: phiMax)
        case 3: // cone
            let transform = r.readTransform()
            let rev = r.readBool()
            let radius = r.readFloat()
            let height = r.readFloat()
            let phiMax = readShapePhiMaxDegrees(r)
            return Cone(objectToWorld: transform, worldToObject: transform.inverse(), reverseOrientation: rev, radius: radius, height: height, phiMax: phiMax)
        case 4: // curve
            let transform = r.readTransform()
            let rev = r.readBool()
            let type = r.readString()
            let basis = r.readString()
            let pointCount = Int(r.readUInt32())
            var points: [Point3f] = []
            points.reserveCapacity(pointCount)
            for _ in 0..<pointCount {
                points.append(r.readPoint3f())
            }
            let width = r.readFloatArray()
            return Curve(objectToWorld: transform,
                         worldToObject: transform.inverse(),
                         reverseOrientation: rev,
                         type: type,
                         basis: basis,
                         p: points,
                         width: width)
        case 5: // paraboloid
            let transform = r.readTransform()
            let rev = r.readBool()
            let radius = r.readFloat()
            let zMin = r.readFloat()
            let zMax = r.readFloat()
            let phiMax = r.readFloat()
            return Paraboloid(objectToWorld: transform,
                              worldToObject: transform.inverse(),
                              reverseOrientation: rev,
                              radius: radius,
                              zMin: zMin,
                              zMax: zMax,
                              phiMax: phiMax)
        case 6: // hyperboloid
            let transform = r.readTransform()
            let rev = r.readBool()
            let p1 = r.readPoint3f()
            let p2 = r.readPoint3f()
            let phiMax = r.readFloat()
            return Hyperboloid(objectToWorld: transform,
                               worldToObject: transform.inverse(),
                               reverseOrientation: rev,
                               p1: p1,
                               p2: p2,
                               phiMax: phiMax)
        default:
            return Sphere(objectToWorld: Transform(), worldToObject: Transform(), reverseOrientation: false, radius: 1, zMin: -1, zMax: 1, phiMax: 360)
        }
    }

    private func readShapePhiMaxDegrees(_ r: LoomBinaryReader) -> Float {
        let stored = r.readFloat()
        return fileVersion < 4 ? stored * radiansToDegrees : stored
    }

    private func readTriangleMesh(_ r: LoomBinaryReader) -> TriangleMesh {
        let nTriangles = Int(r.readUInt32())
        let nVertices = Int(r.readUInt32())
        let indexCount = Int(r.readUInt32())
        var indices = [Int]()
        indices.reserveCapacity(indexCount)
        for _ in 0..<indexCount { indices.append(Int(r.readUInt32())) }
        var positions = [Point3f]()
        positions.reserveCapacity(nVertices)
        for _ in 0..<nVertices { positions.append(r.readPoint3f()) }
        let hasNormals = r.readBool()
        var normals: [Normal3f]? = nil
        if hasNormals {
            var n = [Normal3f]()
            n.reserveCapacity(nVertices)
            for _ in 0..<nVertices { n.append(r.readNormal3f()) }
            normals = n
        }
        let hasUVs = r.readBool()
        var uvs: [(u: Float, v: Float)]? = nil
        if hasUVs {
            var uv = [(u: Float, v: Float)]()
            uv.reserveCapacity(nVertices)
            for _ in 0..<nVertices { uv.append((r.readFloat(), r.readFloat())) }
            uvs = uv
        }
        return TriangleMesh(nTriangles: nTriangles, nVertices: nVertices, vertexIndices: indices, p: positions, n: normals, uv: uvs)
    }

    // MARK: - Camera Building

    private func buildCamera(state: ParserState, resolution: (x: Int, y: Int)) -> Camera {
        // cameraTransform is stored as WorldToCamera; PerspectiveCamera expects CameraToWorld
        let cameraToWorld = state.cameraTransform.inverse()
        let filmAspectRatio = Float(resolution.x) / Float(resolution.y)
        let aspectRatio = state.frameAspectRatio ?? filmAspectRatio
        let defaultScreenWindow: Bounds3f
        if aspectRatio > 1.0 {
            defaultScreenWindow = Bounds3f(Point3f(-aspectRatio, -1, 0), Point3f(aspectRatio, 1, 0))
        } else {
            let invAspect = 1.0 / max(1e-6, aspectRatio)
            defaultScreenWindow = Bounds3f(Point3f(-1, -invAspect, 0), Point3f(1, invAspect, 0))
        }
        let screenWindow = state.screenWindow ?? defaultScreenWindow

        switch state.cameraType {
        case "orthographic":
            return OrthographicCamera(
                cameraToWorld: cameraToWorld,
                screenWindow: screenWindow,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                lensRadius: state.lensRadius,
                focalDistance: state.focalDistance,
                fullResolution: resolution,
                mediumName: state.cameraMediumName
            )
        case "spherical":
            return SphericalCamera(
                cameraToWorld: cameraToWorld,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                fullResolution: resolution,
                mapping: SphericalCamera.Mapping(rawValue: state.sphericalMapping) ?? .equalarea,
                mediumName: state.cameraMediumName
            )
        case "realistic":
            let fov: Float
            if let focalLengthMM = state.realisticFallbackFocalLengthMM, focalLengthMM > 0 {
                let sensorHeightMM = state.filmSettings.diagonal / sqrt(aspectRatio * aspectRatio + 1)
                fov = 2.0 * atan(sensorHeightMM / (2.0 * focalLengthMM)) * 180.0 / Float.pi
            } else {
                fov = state.fov
            }
            if let lensFileURL = state.realisticLensFileURL,
               let camera = RealisticCamera(cameraToWorld: cameraToWorld,
                                            shutterOpen: state.shutterOpen,
                                            shutterClose: state.shutterClose,
                                            fullResolution: resolution,
                                            filmDiagonalMM: state.filmSettings.diagonal,
                                            lensFileURL: lensFileURL,
                                            focusDistance: state.realisticFocusDistance,
                                            apertureDiameterMM: state.realisticApertureDiameterMM,
                                            approximateFOV: fov,
                                            mediumName: state.cameraMediumName) {
                return camera
            }
            return PerspectiveCamera(
                cameraToWorld: cameraToWorld,
                screenWindow: screenWindow,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                lensRadius: state.lensRadius,
                focalDistance: state.focalDistance,
                fov: fov,
                fullResolution: resolution,
                mediumName: state.cameraMediumName
            )
        default: // perspective
            return PerspectiveCamera(
                cameraToWorld: cameraToWorld,
                screenWindow: screenWindow,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                lensRadius: state.lensRadius,
                focalDistance: state.focalDistance,
                fov: state.fov,
                fullResolution: resolution,
                mediumName: state.cameraMediumName
            )
        }
    }
}

// MARK: - Public API

/// Write a SceneBuilder + ParserState to a .loom binary file.
public func writeLoomFile(builder: SceneBuilder, state: ParserState, to url: URL) throws {
    let writer = LoomWriter(builder: builder, state: state)
    let data = writer.write()
    try data.write(to: url)
    DiagnosticsLogger().log(.debug, "[Loom] Wrote \(data.count) bytes to \(url.lastPathComponent)")
}

/// Read a .loom binary file and return a populated SceneBuilder, ParserState, Camera, and resolution.
public func readLoomFile(from url: URL) throws -> (scene: PBRTScene, camera: Camera, resolution: (x: Int, y: Int)) {
    let reader = try LoomReader(url: url)
    let result = try reader.read()
    let scene = result.builder.build()
    DiagnosticsLogger().log(.debug, "[Loom] Loaded scene: \(result.builder.primitives.count) primitives, \(result.builder.lights.count) lights")
    return (scene, result.camera, result.resolution)
}
