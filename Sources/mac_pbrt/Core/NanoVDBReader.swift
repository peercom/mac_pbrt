import Foundation
import zlib
import simd

/// Pure Swift binary reader for NanoVDB (.nvdb) files.
/// Densifies sparse VDB grids into flat `[Float]` arrays for GPU 3D texture upload.
struct NanoVDBReader {

    struct DensifyResult {
        let densityGrid: [Float]
        let nx: Int, ny: Int, nz: Int
        /// Maps [0,1]³ texture coords → world space
        let indexToWorld: simd_float4x4
        let voxelToWorld: simd_float4x4
        let maxDensity: Float
    }

    // MARK: - NanoVDB v32 GridData layout (672 bytes)
    // Offsets verified against PNanoVDB.h and binary inspection

    // Map struct at offset 296 within GridData (264 bytes total)
    //   matF[9](36) + invMatF[9](36) + vecF[3](12) + taperF(4) +
    //   matD[9](72) + invMatD[9](72) + vecD[3](24) + taperD(8)
    private static let mapOffset = 296
    private static let mapMatDRelOffset = 88     // matD within Map = matF(36)+invMatF(36)+vecF(12)+taperF(4)
    private static let mapVecDRelOffset = 232    // vecD within Map = mapMatDRelOffset + matD(72) + invMatD(72)

    private static let gridTypeOffset = 636      // uint32
    private static let gridDataSize = 672

    // TreeData at offset 672 (64 bytes)
    // nodeOffset[4]: [leaf, lower, upper, root] from tree start
    // nodeCount[3]: [leaf, lower, upper]
    // tileCount[3]: [leaf, lower, upper]
    // voxelCount: uint64
    private static let treeDataOffset = 672
    private static let treeDataSize = 64

    // Node sizes (NanoVDB v32, float type)
    private static let leafNodeSize = 2144       // bbox(16) + valueMask(64) + stats(16) + values(2048)
    private static let lowerNodeSize = 33856     // bbox(24) + flags(8) + masks(1024) + stats(16) + table(4096×8)

    // Leaf node internal layout
    private static let leafMaskOffset = 16       // 64 bytes (512 bits)
    private static let leafValuesOffset = 96     // 512 × float (2048 bytes)

    // Lower internal node layout for FloatGrid::TreeType::Node1 (LOG2DIM=4).
    // Active value tiles at this level represent constant 8×8×8 leaf blocks.
    private static let lowerNodeValueMaskOffset = 32
    private static let lowerNodeChildMaskOffset = 544
    private static let lowerNodeTableOffset = 1088
    private static let lowerNodeTileCount = 4096
    private static let lowerNodeChildTotalBits: Int32 = 3
    private static let lowerNodeLog2Dim = 4
    private static let lowerNodeOriginMask: Int32 = ~((1 << 7) - 1)
    private static let defaultMaxDenseVoxels = 64 * 1024 * 1024
    private static let maxDenseDimension = 2048

    // MARK: - Public API

    static func readAndDensify(url: URL, gridName: String = "density") -> DensifyResult? {
        readGrids(url: url, names: [gridName])[gridName]
    }

    /// A segment stores a sequence of (metadata, name) pairs, then the payloads.
    /// Index the segment before decoding so an optional grid never inflates its neighbors.
    static func readGrids(url: URL, names: Set<String>) -> [String: DensifyResult] {
        let diagnostics = DiagnosticsLogger()
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [:] }
        var results: [String: DensifyResult] = [:]
        var cursor = 0
        while cursor < data.count && results.count < names.count {
            guard data.count - cursor >= 16,
                  data.read(at: cursor) as UInt64 == 0x304244566f6e614e else { break }
            let count: UInt16 = data.read(at: cursor + 12)
            let codec: UInt16 = data.read(at: cursor + 14)
            cursor += 16
            guard count > 0 else { break }
            var entries: [(name: String, size: Int, stored: Int)] = []
            for _ in 0..<count {
                guard data.count - cursor >= 176,
                      let size = Int(exactly: data.read(at: cursor) as UInt64),
                      let stored = Int(exactly: data.read(at: cursor + 8) as UInt64) else { return results }
                let length = Int(data.read(at: cursor + 136) as UInt32)
                cursor += 176
                guard length > 0, length <= data.count - cursor else { return results }
                let name = data.readCString(at: cursor, maxLen: length)
                entries.append((name, size, stored))
                cursor += length
            }
            for entry in entries {
                guard entry.stored <= data.count - cursor else { return results }
                let start = cursor
                cursor += entry.stored
                let keys = [entry.name, ""].filter { names.contains($0) && results[$0] == nil }
                guard !keys.isEmpty, entry.size >= gridDataSize + treeDataSize else { continue }
                let grid: Data
                switch codec {
                case 0:
                    guard entry.size == entry.stored else { continue }
                    grid = data.subdata(in: start..<cursor)
                case 1:
                    guard entry.stored >= 8,
                          let length = Int(exactly: data.read(at: start) as UInt64),
                          length == entry.stored - 8,
                          let decoded = zlibDecompress(data: data[(start + 8)..<cursor],
                                                       uncompressedSize: entry.size,
                                                       diagnostics: diagnostics) else { continue }
                    grid = decoded
                default:
                    diagnostics.log("NanoVDB: Unsupported codec \(codec)")
                    continue
                }
                guard grid.read(at: gridTypeOffset) as UInt32 == 1,
                      let result = densifyGrid(gridData: grid, indexToWorld: parseMap(from: grid),
                                               diagnostics: diagnostics) else { continue }
                for key in keys { results[key] = result }
            }
        }
        return results
    }

    // MARK: - Map parsing

    private static func parseMap(from data: Data) -> simd_float4x4 {
        let matDOff = mapOffset + mapMatDRelOffset
        let vecDOff = mapOffset + mapVecDRelOffset

        // Read 3x3 matrix (row-major doubles)
        var mat = simd_float3x3()
        for row in 0..<3 {
            for col in 0..<3 {
                let d: Float64 = data.read(at: matDOff + (row * 3 + col) * 8)
                mat[col][row] = Float(d)  // simd uses column-major
            }
        }

        // Read translation
        let tx: Float64 = data.read(at: vecDOff)
        let ty: Float64 = data.read(at: vecDOff + 8)
        let tz: Float64 = data.read(at: vecDOff + 16)

        // Build 4x4 affine
        var m = simd_float4x4(1.0)
        m[0] = simd_float4(mat[0], 0)
        m[1] = simd_float4(mat[1], 0)
        m[2] = simd_float4(mat[2], 0)
        m[3] = simd_float4(Float(tx), Float(ty), Float(tz), 1)
        return m
    }

    // MARK: - Tree parsing & densification

    private static func densifyGrid(gridData: Data, indexToWorld: simd_float4x4, diagnostics: DiagnosticsLogger) -> DensifyResult? {
        let treeBase = treeDataOffset

        guard gridData.count >= treeBase + treeDataSize else {
            diagnostics.log("NanoVDB: Grid data too small for tree")
            return nil
        }

        // TreeData nodeOffset[4]: [leaf, lower, upper, root] from tree start
        let leafOffset: UInt64 = gridData.read(at: treeBase + 0)
        let lowerOffset: UInt64 = gridData.read(at: treeBase + 8)
        let rootOffset: UInt64 = gridData.read(at: treeBase + 24)

        // nodeCount[3]: [leaf, lower, upper]
        let leafCount: UInt32 = gridData.read(at: treeBase + 32)
        let lowerCount: UInt32 = gridData.read(at: treeBase + 36)
        let activeLeafTileCount: UInt32 = gridData.read(at: treeBase + 44)
        let activeLowerTileCount: UInt32 = gridData.read(at: treeBase + 48)
        let activeUpperTileCount: UInt32 = gridData.read(at: treeBase + 52)

        let voxelCount: UInt64 = gridData.read(at: treeBase + 56)

        let treeStart = treeBase
        let leafStart = treeStart + Int(leafOffset)
        let lowerStart = treeStart + Int(lowerOffset)

        diagnostics.log(.debug, "NanoVDB: voxels=\(voxelCount), leaves=\(leafCount), lowerNodes=\(lowerCount), activeLeafTiles=\(activeLeafTileCount)")
        if activeLowerTileCount > 0 || activeUpperTileCount > 0 {
            diagnostics.log("Warning: NanoVDB active tiles above leaf level are not yet densified (lower=\(activeLowerTileCount), upper=\(activeUpperTileCount)); rendered volume may be under-dense versus PBRT v4.")
        }

        // Prefer the root active bbox because PBRT/NanoVDB defines it over both
        // explicit leaf voxels and active internal tiles. NanoVDB integer bbox
        // maxima are inclusive, so convert to an exclusive dense-grid extent.
        var bboxMin = SIMD3<Int32>(repeating: Int32.max)
        var bboxMax = SIMD3<Int32>(repeating: Int32.min)
        let rootStart = treeStart + Int(rootOffset)
        if rootOffset > 0 && rootStart + 24 <= gridData.count {
            bboxMin = SIMD3(
                gridData.read(at: rootStart + 0),
                gridData.read(at: rootStart + 4),
                gridData.read(at: rootStart + 8)
            )
            let rootMax = SIMD3<Int32>(
                gridData.read(at: rootStart + 12),
                gridData.read(at: rootStart + 16),
                gridData.read(at: rootStart + 20)
            )
            bboxMax = rootMax &+ SIMD3<Int32>(repeating: 1)
        }

        if bboxMin.x >= bboxMax.x {
            for i in 0..<Int(leafCount) {
                let leafOff = leafStart + i * leafNodeSize
                guard leafOff + leafNodeSize <= gridData.count else { break }
                let ox = (gridData.read(at: leafOff + 0) as Int32) & ~7
                let oy = (gridData.read(at: leafOff + 4) as Int32) & ~7
                let oz = (gridData.read(at: leafOff + 8) as Int32) & ~7
                bboxMin = min(bboxMin, SIMD3(ox, oy, oz))
                bboxMax = max(bboxMax, SIMD3(ox + 8, oy + 8, oz + 8))
            }
        }

        guard bboxMin.x < bboxMax.x else {
            diagnostics.log("NanoVDB: Empty grid (no active voxels or tiles)")
            return nil
        }

        var nx = Int(bboxMax.x - bboxMin.x)
        var ny = Int(bboxMax.y - bboxMin.y)
        var nz = Int(bboxMax.z - bboxMin.z)
        let sourceNx = nx
        let sourceNy = ny
        let sourceNz = nz
        diagnostics.log(.debug, "NanoVDB: Active bbox [\(bboxMin.x),\(bboxMin.y),\(bboxMin.z)] -> [\(bboxMax.x),\(bboxMax.y),\(bboxMax.z)] = \(nx)x\(ny)x\(nz)")

        // Resolution cap
        var downsample = 1
        let maxDenseVoxels = configuredMaxDenseVoxels()
        while nx / downsample > maxDenseDimension ||
              ny / downsample > maxDenseDimension ||
              nz / downsample > maxDenseDimension ||
              denseVoxelCount(nx: nx, ny: ny, nz: nz, downsample: downsample) > maxDenseVoxels {
            downsample *= 2
        }
        if downsample > 1 {
            diagnostics.log(.debug, "NanoVDB: Downsampling by \(downsample)x (original \(nx)x\(ny)x\(nz), maxDenseVoxels=\(maxDenseVoxels))")
            nx = (nx + downsample - 1) / downsample
            ny = (ny + downsample - 1) / downsample
            nz = (nz + downsample - 1) / downsample
        }

        let totalVoxels = nx * ny * nz
        let sizeMB = totalVoxels * 4 / (1024 * 1024)
        diagnostics.log(.debug, "NanoVDB: Dense grid \(nx)x\(ny)x\(nz) = \(totalVoxels) voxels (\(sizeMB) MB)")

        var grid = [Float](repeating: 0, count: totalVoxels)
        var maxVal: Float = 0
        var activeLeafTileVoxelCount = 0

        // A complete leaf contains all 512 float values. Borrow its source storage
        // once and check the leaf bounds before decoding its voxels.
        let downsampleShift = downsample.trailingZeroBitCount
        gridData.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in 0..<Int(leafCount) {
                let leafOff = leafStart + i * leafNodeSize
                guard leafOff >= 0, leafOff <= bytes.count - leafNodeSize else { break }
                let ox = bytes.loadUnaligned(fromByteOffset: leafOff + 0, as: Int32.self) & ~7
                let oy = bytes.loadUnaligned(fromByteOffset: leafOff + 4, as: Int32.self) & ~7
                let oz = bytes.loadUnaligned(fromByteOffset: leafOff + 8, as: Int32.self) & ~7

                let valuesOff = leafOff + leafValuesOffset

                for voxel in 0..<512 {
                    // PBRT/NanoVDB's getValue()/SampleFromVoxels path returns the
                    // stored leaf value regardless of the active mask bit. Some fog
                    // volumes keep non-background positive values in inactive leaf
                    // entries, so gating by mValueMask erases visible density.
                    let value = bytes.loadUnaligned(fromByteOffset: valuesOff + voxel * 4, as: Float.self)
                    if value <= 0 { continue }

                    let lx = Int32((voxel >> 6) & 7)
                    let ly = Int32((voxel >> 3) & 7)
                    let lz = Int32(voxel & 7)
                    let sx = Int(ox + lx - bboxMin.x)
                    let sy = Int(oy + ly - bboxMin.y)
                    let sz = Int(oz + lz - bboxMin.z)
                    guard sx >= 0 && sx < sourceNx && sy >= 0 && sy < sourceNy && sz >= 0 && sz < sourceNz else { continue }
                    let gx = sx >> downsampleShift
                    let gy = sy >> downsampleShift
                    let gz = sz >> downsampleShift

                    guard gx >= 0 && gx < nx && gy >= 0 && gy < ny && gz >= 0 && gz < nz else { continue }

                    let idx = gx + nx * (gy + ny * gz)
                    if downsample > 1 {
                        grid[idx] = max(grid[idx], value)
                    } else {
                        grid[idx] = value
                    }
                    maxVal = max(maxVal, value)
                }
            }
        }

        // Fill active constant tiles from lower internal nodes. PBRT samples
        // these through NanoVDB's sparse accessor; without this pass RayLoom
        // drops Disney's broad low-density cloud regions.
        for i in 0..<Int(lowerCount) {
            let lowerOff = lowerStart + i * lowerNodeSize
            guard lowerOff + lowerNodeSize <= gridData.count else { break }

            let minX: Int32 = gridData.read(at: lowerOff + 0)
            let minY: Int32 = gridData.read(at: lowerOff + 4)
            let minZ: Int32 = gridData.read(at: lowerOff + 8)
            let origin = SIMD3<Int32>(
                minX & lowerNodeOriginMask,
                minY & lowerNodeOriginMask,
                minZ & lowerNodeOriginMask
            )

            let valueMaskOff = lowerOff + lowerNodeValueMaskOffset
            let childMaskOff = lowerOff + lowerNodeChildMaskOffset
            let tableOff = lowerOff + lowerNodeTableOffset

            for tile in 0..<lowerNodeTileCount {
                guard maskBitIsOn(gridData, offset: valueMaskOff, bit: tile),
                      !maskBitIsOn(gridData, offset: childMaskOff, bit: tile) else { continue }

                let value: Float = gridData.read(at: tableOff + tile * 8)
                if value <= 0 { continue }

                let localX = Int32(tile >> (2 * lowerNodeLog2Dim))
                let localY = Int32((tile >> lowerNodeLog2Dim) & ((1 << lowerNodeLog2Dim) - 1))
                let localZ = Int32(tile & ((1 << lowerNodeLog2Dim) - 1))
                let tileOrigin = origin &+ SIMD3(
                    localX << lowerNodeChildTotalBits,
                    localY << lowerNodeChildTotalBits,
                    localZ << lowerNodeChildTotalBits
                )

                for z in 0..<8 {
                    for y in 0..<8 {
                        for x in 0..<8 {
                            let sx = Int(tileOrigin.x + Int32(x) - bboxMin.x)
                            let sy = Int(tileOrigin.y + Int32(y) - bboxMin.y)
                            let sz = Int(tileOrigin.z + Int32(z) - bboxMin.z)
                            guard sx >= 0 && sx < sourceNx && sy >= 0 && sy < sourceNy && sz >= 0 && sz < sourceNz else { continue }
                            let gx = sx >> downsampleShift
                            let gy = sy >> downsampleShift
                            let gz = sz >> downsampleShift

                            guard gx >= 0 && gx < nx && gy >= 0 && gy < ny && gz >= 0 && gz < nz else { continue }

                            let idx = gx + nx * (gy + ny * gz)
                            if downsample > 1 {
                                grid[idx] = max(grid[idx], value)
                            } else {
                                grid[idx] = value
                            }
                            maxVal = max(maxVal, value)
                            activeLeafTileVoxelCount += 1
                        }
                    }
                }
            }
        }

        if activeLeafTileVoxelCount > 0 {
            diagnostics.log(.debug, "NanoVDB: densified \(activeLeafTileVoxelCount) voxels from active leaf tiles")
        }

        // Build indexToWorld: [0,1]³ → voxel index → world
        let scaleX = Float(bboxMax.x - bboxMin.x)
        let scaleY = Float(bboxMax.y - bboxMin.y)
        let scaleZ = Float(bboxMax.z - bboxMin.z)

        let scaleMat = simd_float4x4(diagonal: simd_float4(scaleX, scaleY, scaleZ, 1))
        var translateMat = simd_float4x4(1.0)
        translateMat[3] = simd_float4(Float(bboxMin.x), Float(bboxMin.y), Float(bboxMin.z), 1)

        let combinedIndexToWorld = indexToWorld * translateMat * scaleMat

        diagnostics.log(.debug, "NanoVDB: maxDensity=\(maxVal)")

        return DensifyResult(
            densityGrid: grid,
            nx: nx, ny: ny, nz: nz,
            indexToWorld: combinedIndexToWorld,
            voxelToWorld: indexToWorld * translateMat * simd_float4x4(diagonal: simd_float4(
                Float(downsample), Float(downsample), Float(downsample), 1)),
            maxDensity: maxVal
        )
    }

    // MARK: - Helpers

    private static func zlibDecompress(data: Data, uncompressedSize: Int, diagnostics: DiagnosticsLogger) -> Data? {
        var destLen = UInt(uncompressedSize)
        var dest = Data(count: uncompressedSize)
        let result = data.withUnsafeBytes { srcBuffer -> Int32 in
            guard let srcPtr = srcBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return Z_DATA_ERROR
            }
            return dest.withUnsafeMutableBytes { output in
                guard let pointer = output.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return Z_DATA_ERROR
                }
                return uncompress(pointer, &destLen, srcPtr, UInt(data.count))
            }
        }
        guard result == Z_OK, destLen == UInt(uncompressedSize) else {
            diagnostics.log("NanoVDB: zlib uncompress failed with code \(result)")
            return nil
        }
        dest.count = Int(destLen)
        return dest
    }

    private static func maskBitIsOn(_ data: Data, offset: Int, bit: Int) -> Bool {
        let byteIdx = offset + bit / 8
        guard byteIdx < data.count else { return false }
        return ((data[byteIdx] >> UInt8(bit % 8)) & 1) == 1
    }

    private static func denseVoxelCount(nx: Int, ny: Int, nz: Int, downsample: Int) -> Int {
        let dx = (nx + downsample - 1) / downsample
        let dy = (ny + downsample - 1) / downsample
        let dz = (nz + downsample - 1) / downsample
        return dx * dy * dz
    }

    private static func configuredMaxDenseVoxels() -> Int {
        guard let raw = ProcessInfo.processInfo.environment["RAYLOOM_NANOVDB_MAX_DENSE_VOXELS"],
              let parsed = Int(raw),
              parsed > 0 else {
            return defaultMaxDenseVoxels
        }
        return parsed
    }
}

// MARK: - Data reading helpers

private extension Data {
    func read<T: FixedWidthInteger>(at offset: Int) -> T {
        let size = MemoryLayout<T>.size
        guard offset + size <= count else { return 0 }
        return withUnsafeBytes { buffer in
            buffer.loadUnaligned(fromByteOffset: offset, as: T.self)
        }
    }

    func read(at offset: Int) -> Float {
        guard offset + 4 <= count else { return 0 }
        return withUnsafeBytes { buffer in
            buffer.loadUnaligned(fromByteOffset: offset, as: Float.self)
        }
    }

    func read(at offset: Int) -> Float64 {
        guard offset + 8 <= count else { return 0 }
        return withUnsafeBytes { buffer in
            buffer.loadUnaligned(fromByteOffset: offset, as: Float64.self)
        }
    }

    func readCString(at offset: Int, maxLen: Int) -> String {
        let end = Swift.min(offset + maxLen, count)
        guard offset < end else { return "" }
        var bytes = [UInt8]()
        for i in offset..<end {
            let b = self[i]
            if b == 0 { break }
            bytes.append(b)
        }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }
}
