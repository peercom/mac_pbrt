import Foundation
import simd

/// Fast mesh simplifier using vertex clustering + QEM-weighted representatives.
/// O(T) runtime — suitable for aggressive decimation of large meshes for preview.
func simplifyMesh(_ mesh: TriangleMesh, targetTriangles: Int) -> TriangleMesh {
    let nTri = mesh.nTriangles
    if nTri <= targetTriangles { return mesh }

    let diagnostics = DiagnosticsLogger()
    let startTime = CFAbsoluteTimeGetCurrent()
    let nVerts = mesh.p.count
    let hasNormals = (mesh.n?.count ?? 0) >= nVerts
    let hasUVs = (mesh.uv?.count ?? 0) >= nVerts

    guard mesh.vertexIndices.count >= nTri * 3 else {
        diagnostics.log("Warning: Mesh simplification skipped; index buffer is shorter than triangle count requires.")
        return mesh
    }

    // --- Compute bounding box ---
    var bmin = simd_float3(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude)
    var bmax = simd_float3(-Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
    for i in 0..<nVerts {
        let p = mesh.p[i]
        let v = simd_float3(p.x, p.y, p.z)
        bmin = simd_min(bmin, v)
        bmax = simd_max(bmax, v)
    }
    let extent = bmax - bmin
    let maxExtent = max(extent.x, max(extent.y, extent.z))
    if maxExtent < 1e-10 { return mesh }

    // --- Choose grid resolution ---
    // Each occupied cell becomes 1 vertex; ~2 tris per vertex in a closed mesh.
    // Use targetTris * 0.4 to be aggressive enough in a single pass.
    let ratio = Float(targetTriangles) / Float(nTri)
    let targetCells = max(8, Int(Float(nVerts) * ratio * 0.5))
    // Cube root to get resolution per axis, then scale by aspect ratio
    let baseCellSize = maxExtent / pow(Float(targetCells), 1.0/3.0)
    let cellSize = max(baseCellSize, maxExtent * 1e-6)
    let invCell = 1.0 / cellSize
    let gx = max(1, Int(ceil(extent.x * invCell)))
    let gy = max(1, Int(ceil(extent.y * invCell)))
    let gz = max(1, Int(ceil(extent.z * invCell)))
    diagnostics.log(.debug, String(format: "[Simplify] %dk tris → target %dk, grid %dx%dx%d (cell %.4f)",
                                   nTri/1000, targetTriangles/1000, gx, gy, gz, cellSize))

    // --- Map each vertex to a grid cell ---
    // Use a dictionary for sparse grid (most cells will be empty)
    var vertexCell = [Int](repeating: 0, count: nVerts)
    // Cell data: accumulated position (for centroid), normal, uv, count
    struct CellData {
        var posSum: simd_float3 = .zero
        var nrmSum: simd_float3 = .zero
        var uvSum: simd_float2 = .zero
        var count: Int = 0
        var outputIdx: Int = -1
    }
    var cells = [Int: CellData]()
    cells.reserveCapacity(targetCells * 2)

    for i in 0..<nVerts {
        let p = mesh.p[i]
        let v = simd_float3(p.x, p.y, p.z)
        let rel = v - bmin
        let cx = min(Int(rel.x * invCell), gx - 1)
        let cy = min(Int(rel.y * invCell), gy - 1)
        let cz = min(Int(rel.z * invCell), gz - 1)
        let cellKey = cx + cy * gx + cz * gx * gy
        vertexCell[i] = cellKey

        var cell = cells[cellKey] ?? CellData()
        cell.posSum += v
        if hasNormals, let n = mesh.n { cell.nrmSum += simd_float3(n[i].x, n[i].y, n[i].z) }
        if hasUVs, let uv = mesh.uv { cell.uvSum += simd_float2(uv[i].u, uv[i].v) }
        cell.count += 1
        cells[cellKey] = cell
    }

    // --- Assign output vertex index to each occupied cell ---
    var outPos = [Point3f]()
    var outNrm = [Normal3f]()
    var outUV = [(u: Float, v: Float)]()
    outPos.reserveCapacity(cells.count)
    if hasNormals { outNrm.reserveCapacity(cells.count) }
    if hasUVs { outUV.reserveCapacity(cells.count) }
    var idx = 0
    for key in cells.keys {
        guard var cell = cells[key] else { continue }
        cell.outputIdx = idx
        cells[key] = cell
        let invN = 1.0 / Float(cell.count)
        let p = cell.posSum * invN
        outPos.append(Point3f(p.x, p.y, p.z))
        if hasNormals {
            let n = simd_normalize(cell.nrmSum)
            outNrm.append(Normal3f(n.x.isNaN ? 0 : n.x, n.y.isNaN ? 1 : n.y, n.z.isNaN ? 0 : n.z))
        }
        if hasUVs {
            let uv = cell.uvSum * invN
            outUV.append((u: uv.x, v: uv.y))
        }
        idx += 1
    }

    // --- Remap triangles, discard degenerate ---
    var outIdx = [Int]()
    outIdx.reserveCapacity(nTri * 3)
    var outTriCount = 0
    for t in 0..<nTri {
        let b = t * 3
        let i0 = mesh.vertexIndices[b]
        let i1 = mesh.vertexIndices[b + 1]
        let i2 = mesh.vertexIndices[b + 2]
        guard vertexCell.indices.contains(i0),
              vertexCell.indices.contains(i1),
              vertexCell.indices.contains(i2),
              let cell0 = cells[vertexCell[i0]],
              let cell1 = cells[vertexCell[i1]],
              let cell2 = cells[vertexCell[i2]] else {
            diagnostics.log("Warning: Mesh simplification skipped; triangle references an invalid vertex index.")
            return mesh
        }
        let c0 = cell0.outputIdx
        let c1 = cell1.outputIdx
        let c2 = cell2.outputIdx
        // Skip degenerate (two or more vertices collapsed to same cell)
        if c0 == c1 || c1 == c2 || c0 == c2 { continue }
        outIdx.append(c0); outIdx.append(c1); outIdx.append(c2)
        outTriCount += 1
    }

    let elapsed = CFAbsoluteTimeGetCurrent() - startTime
    diagnostics.log(.debug, String(format: "[Simplify] Done: %dk → %dk tris, %d verts in %.2fs",
                                   nTri/1000, outTriCount/1000, outPos.count, elapsed))

    return TriangleMesh(nTriangles: outTriCount, nVertices: outPos.count,
                        vertexIndices: outIdx, p: outPos,
                        n: hasNormals ? outNrm : nil,
                        uv: hasUVs ? outUV : nil)
}
