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
        let maxDensity: Float
    }

    // MARK: - NanoVDB v32 GridData layout (672 bytes)
    // Offsets verified against PNanoVDB.h and binary inspection

    private static let gridNameOffset = 40       // char[256]
    private static let gridNameLen = 256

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
    private static let leafNodeSize = 2144       // bbox(16) + valueMask(64) + values(2048) + stats(16)

    // Leaf node internal layout
    private static let leafMaskOffset = 16       // 64 bytes (512 bits)
    private static let leafValuesOffset = 80     // 512 × float (2048 bytes)

    // MARK: - Public API

    static func readAndDensify(url: URL, gridName: String = "density") -> DensifyResult? {
        let diagnostics = DiagnosticsLogger()
        guard let rawData = try? Data(contentsOf: url) else {
            diagnostics.log("NanoVDB: Cannot read file \(url.path)")
            return nil
        }

        guard rawData.count >= 16 else {
            diagnostics.log("NanoVDB: File too small")
            return nil
        }

        // File header: 16 bytes (magic(8) + version(4) + gridCount(2) + codec(2))
        let magic: UInt64 = rawData.read(at: 0)
        let expectedMagic: UInt64 = 0x304244566f6e614e  // "NanoVDB0"
        guard magic == expectedMagic else {
            diagnostics.log("NanoVDB: Bad magic 0x\(String(magic, radix: 16))")
            return nil
        }

        let version: UInt32 = rawData.read(at: 8)
        let gridCount: UInt16 = rawData.read(at: 12)
        let codec: UInt16 = rawData.read(at: 14)
        diagnostics.log(.debug, "NanoVDB: version=\(version >> 21).\(version >> 10 & 0x7ff).\(version & 0x3ff), grids=\(gridCount), codec=\(codec)")

        guard gridCount >= 1 else {
            diagnostics.log("NanoVDB: No grids in file")
            return nil
        }

        // Per-grid MetaData: 176 bytes each, starting at offset 16
        // Layout: gridSize(8) + fileSize(8) + nameKey(8) + voxelCount(8) + gridType(4) + gridClass(4)
        //         + indexBBox(24) + worldBBox(48) + voxelSize(24) + nameSize(4) + nodeCount[4](16)
        //         + tileCount[3](12) + codec(2) + padding(2) + version(4) = 176 bytes
        // Followed by grid name (nameSize bytes)
        let metaDataSize = 176
        var gridDataFileOffset = 16  // will advance past all metadata + names

        // First pass: compute where grid data starts
        var metaEntries: [(gridSize: UInt64, fileSize: UInt64, nameSize: UInt32)] = []
        for gridIdx in 0..<Int(gridCount) {
            let metaOff = 16 + gridIdx * metaDataSize
            let gs: UInt64 = rawData.read(at: metaOff)
            let fs: UInt64 = rawData.read(at: metaOff + 8)
            let ns: UInt32 = rawData.read(at: metaOff + 136)  // nameSize offset within MetaData
            metaEntries.append((gs, fs, ns))
        }

        // Grid data starts after all MetaData + all grid names
        gridDataFileOffset = 16 + Int(gridCount) * metaDataSize
        for entry in metaEntries {
            gridDataFileOffset += Int(entry.nameSize)
        }

        // Process each grid
        var currentGridOffset = gridDataFileOffset
        for gridIdx in 0..<Int(gridCount) {
            let entry = metaEntries[gridIdx]
            let uncompressedSize = Int(entry.gridSize)
            let fileSize = Int(entry.fileSize)

            guard currentGridOffset + fileSize <= rawData.count else {
                diagnostics.log("NanoVDB: Grid \(gridIdx) extends past EOF")
                currentGridOffset += fileSize
                continue
            }

            // Decompress grid data
            let gridData: Data
            if codec == 0 {
                gridData = rawData.subdata(in: currentGridOffset..<(currentGridOffset + fileSize))
            } else if codec == 1 {
                // ZIP codec: uint64 compressed_chunk_size + zlib data
                let chunkCompressedSize: UInt64 = rawData.read(at: currentGridOffset)
                let zlibStart = currentGridOffset + 8
                let zlibSize = Int(chunkCompressedSize)
                guard zlibStart + zlibSize <= rawData.count else {
                    diagnostics.log("NanoVDB: Compressed data extends past EOF")
                    currentGridOffset += fileSize
                    continue
                }
                let compressed = rawData.subdata(in: zlibStart..<(zlibStart + zlibSize))
                guard let decompressed = zlibDecompress(data: compressed, uncompressedSize: uncompressedSize, diagnostics: diagnostics) else {
                    diagnostics.log("NanoVDB: ZIP decompression failed for grid \(gridIdx)")
                    currentGridOffset += fileSize
                    continue
                }
                gridData = decompressed
            } else {
                diagnostics.log("NanoVDB: Unsupported codec \(codec)")
                return nil
            }

            // Check grid name (at offset 40, 256 chars in GridData)
            let name = gridData.readCString(at: gridNameOffset, maxLen: gridNameLen)
            if !gridName.isEmpty && name != gridName {
                diagnostics.log(.debug, "NanoVDB: Skipping grid '\(name)' (looking for '\(gridName)')")
                currentGridOffset += fileSize
                continue
            }
            diagnostics.log(.debug, "NanoVDB: Found grid '\(name)'")

            // Check grid type (must be float = 1)
            let gridType: UInt32 = gridData.read(at: gridTypeOffset)
            guard gridType == 1 else {
                diagnostics.log("NanoVDB: Grid type \(gridType) not supported (only float=1)")
                currentGridOffset += fileSize
                continue
            }

            // Parse index-to-world map
            let indexToWorld = parseMap(from: gridData)

            // Parse tree and densify
            guard let result = densifyGrid(gridData: gridData, indexToWorld: indexToWorld, diagnostics: diagnostics) else {
                currentGridOffset += fileSize
                continue
            }
            return result
        }

        diagnostics.log("NanoVDB: Grid '\(gridName)' not found")
        return nil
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

        // nodeCount[3]: [leaf, lower, upper]
        let leafCount: UInt32 = gridData.read(at: treeBase + 32)

        let voxelCount: UInt64 = gridData.read(at: treeBase + 56)

        let treeStart = treeBase
        let leafStart = treeStart + Int(leafOffset)

        diagnostics.log(.debug, "NanoVDB: voxels=\(voxelCount), leaves=\(leafCount)")

        // Find bounding box from leaf origins
        // (Internal node active tiles are skipped — for fog volumes, all density data is in leaves.
        //  Correctly positioning internal tiles requires root-down tree traversal which we skip.)
        var bboxMin = SIMD3<Int32>(repeating: Int32.max)
        var bboxMax = SIMD3<Int32>(repeating: Int32.min)

        for i in 0..<Int(leafCount) {
            let leafOff = leafStart + i * leafNodeSize
            guard leafOff + leafNodeSize <= gridData.count else { break }
            let ox: Int32 = gridData.read(at: leafOff + 0)
            let oy: Int32 = gridData.read(at: leafOff + 4)
            let oz: Int32 = gridData.read(at: leafOff + 8)
            bboxMin = min(bboxMin, SIMD3(ox, oy, oz))
            bboxMax = max(bboxMax, SIMD3(ox + 8, oy + 8, oz + 8))
        }

        guard bboxMin.x < bboxMax.x else {
            diagnostics.log("NanoVDB: Empty grid (no active voxels or tiles)")
            return nil
        }

        var nx = Int(bboxMax.x - bboxMin.x)
        var ny = Int(bboxMax.y - bboxMin.y)
        var nz = Int(bboxMax.z - bboxMin.z)
        diagnostics.log(.debug, "NanoVDB: Active bbox [\(bboxMin.x),\(bboxMin.y),\(bboxMin.z)] -> [\(bboxMax.x),\(bboxMax.y),\(bboxMax.z)] = \(nx)x\(ny)x\(nz)")

        // Resolution cap
        var downsample = 1
        while nx / downsample > 512 || ny / downsample > 512 || nz / downsample > 512 {
            downsample *= 2
        }
        if downsample > 1 {
            diagnostics.log(.debug, "NanoVDB: Downsampling by \(downsample)x (original \(nx)x\(ny)x\(nz))")
            nx = (nx + downsample - 1) / downsample
            ny = (ny + downsample - 1) / downsample
            nz = (nz + downsample - 1) / downsample
        }

        let totalVoxels = nx * ny * nz
        let sizeMB = totalVoxels * 4 / (1024 * 1024)
        diagnostics.log(.debug, "NanoVDB: Dense grid \(nx)x\(ny)x\(nz) = \(totalVoxels) voxels (\(sizeMB) MB)")

        var grid = [Float](repeating: 0, count: totalVoxels)
        var maxVal: Float = 0

        // Fill from leaf nodes
        for i in 0..<Int(leafCount) {
            let leafOff = leafStart + i * leafNodeSize
            guard leafOff + leafNodeSize <= gridData.count else { break }
            let ox: Int32 = gridData.read(at: leafOff + 0)
            let oy: Int32 = gridData.read(at: leafOff + 4)
            let oz: Int32 = gridData.read(at: leafOff + 8)

            let maskOff = leafOff + leafMaskOffset
            let valuesOff = leafOff + leafValuesOffset

            for voxel in 0..<512 {
                let byteIdx = voxel / 8
                let bitIdx = voxel % 8
                guard (gridData[maskOff + byteIdx] >> bitIdx) & 1 == 1 else { continue }

                let value: Float = gridData.read(at: valuesOff + voxel * 4)
                if value <= 0 { continue }

                let lx = Int32(voxel & 7)
                let ly = Int32((voxel >> 3) & 7)
                let lz = Int32((voxel >> 6) & 7)
                let gx = Int(ox + lx - bboxMin.x) / downsample
                let gy = Int(oy + ly - bboxMin.y) / downsample
                let gz = Int(oz + lz - bboxMin.z) / downsample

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
            maxDensity: maxVal
        )
    }

    // MARK: - Helpers

    private static func zlibDecompress(data: Data, uncompressedSize: Int, diagnostics: DiagnosticsLogger) -> Data? {
        var destLen = UInt(uncompressedSize)
        var dest = [UInt8](repeating: 0, count: uncompressedSize)
        let result = data.withUnsafeBytes { srcBuffer -> Int32 in
            guard let srcPtr = srcBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return Z_DATA_ERROR
            }
            return uncompress(&dest, &destLen, srcPtr, UInt(data.count))
        }
        guard result == Z_OK else {
            diagnostics.log("NanoVDB: zlib uncompress failed with code \(result)")
            return nil
        }
        return Data(dest[0..<Int(destLen)])
    }
}

// MARK: - Data reading helpers

private extension Data {
    func read<T: FixedWidthInteger>(at offset: Int) -> T {
        let size = MemoryLayout<T>.size
        guard offset + size <= count else { return 0 }
        return withUnsafeBytes { buffer in
            buffer.load(fromByteOffset: offset, as: T.self)
        }
    }

    func read(at offset: Int) -> Float {
        guard offset + 4 <= count else { return 0 }
        return withUnsafeBytes { buffer in
            buffer.load(fromByteOffset: offset, as: Float.self)
        }
    }

    func read(at offset: Int) -> Float64 {
        guard offset + 8 <= count else { return 0 }
        return withUnsafeBytes { buffer in
            buffer.load(fromByteOffset: offset, as: Float64.self)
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
