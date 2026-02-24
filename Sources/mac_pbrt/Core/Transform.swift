import Foundation
import simd

public struct Matrix4x4 {
    public var m: [[Float]] = Array(repeating: Array(repeating: 0.0, count: 4), count: 4)

    public init() {
        for i in 0..<4 { m[i][i] = 1.0 }
    }

    public init(_ mat: [[Float]]) {
        self.m = mat
    }

    public static func * (lhs: Matrix4x4, rhs: Matrix4x4) -> Matrix4x4 {
        var res = Matrix4x4()
        for i in 0..<4 {
            for j in 0..<4 {
                res.m[i][j] = lhs.m[i][0] * rhs.m[0][j] +
                              lhs.m[i][1] * rhs.m[1][j] +
                              lhs.m[i][2] * rhs.m[2][j] +
                              lhs.m[i][3] * rhs.m[3][j]
            }
        }
        return res
    }

    public func inverse() -> Matrix4x4 {
        var inv = Array(repeating: Array(repeating: Float(0), count: 4), count: 4)
        let mat = m
        
        let s0 = mat[0][0] * mat[1][1] - mat[0][1] * mat[1][0]
        let s1 = mat[0][0] * mat[1][2] - mat[0][2] * mat[1][0]
        let s2 = mat[0][0] * mat[1][3] - mat[0][3] * mat[1][0]
        let s3 = mat[0][1] * mat[1][2] - mat[0][2] * mat[1][1]
        let s4 = mat[0][1] * mat[1][3] - mat[0][3] * mat[1][1]
        let s5 = mat[0][2] * mat[1][3] - mat[0][3] * mat[1][2]

        let c5 = mat[2][2] * mat[3][3] - mat[2][3] * mat[3][2]
        let c4 = mat[2][1] * mat[3][3] - mat[2][3] * mat[3][1]
        let c3 = mat[2][1] * mat[3][2] - mat[2][2] * mat[3][1]
        let c2 = mat[2][0] * mat[3][3] - mat[2][3] * mat[3][0]
        let c1 = mat[2][0] * mat[3][2] - mat[2][2] * mat[3][0]
        let c0 = mat[2][0] * mat[3][1] - mat[2][1] * mat[3][0]

        let det = s0 * c5 - s1 * c4 + s2 * c3 + s3 * c2 - s4 * c1 + s5 * c0
        if det == 0 { return Matrix4x4() }
        let invDet = 1.0 / det

        inv[0][0] = ( mat[1][1] * c5 - mat[1][2] * c4 + mat[1][3] * c3) * invDet
        inv[0][1] = (-mat[0][1] * c5 + mat[0][2] * c4 - mat[0][3] * c3) * invDet
        inv[0][2] = ( mat[3][1] * s5 - mat[3][2] * s4 + mat[3][3] * s3) * invDet
        inv[0][3] = (-mat[2][1] * s5 + mat[2][2] * s4 - mat[2][3] * s3) * invDet

        inv[1][0] = (-mat[1][0] * c5 + mat[1][2] * c2 - mat[1][3] * c1) * invDet
        inv[1][1] = ( mat[0][0] * c5 - mat[0][2] * c2 + mat[0][3] * c1) * invDet
        inv[1][2] = (-mat[3][0] * s5 + mat[3][2] * s2 - mat[3][3] * s1) * invDet
        inv[1][3] = ( mat[2][0] * s5 - mat[2][2] * s2 + mat[2][3] * s1) * invDet

        inv[2][0] = ( mat[1][0] * c4 - mat[1][1] * c2 + mat[1][3] * c0) * invDet
        inv[2][1] = (-mat[0][0] * c4 + mat[0][1] * c2 - mat[0][3] * c0) * invDet
        inv[2][2] = ( mat[3][0] * s4 - mat[3][1] * s2 + mat[3][3] * s0) * invDet
        inv[2][3] = (-mat[2][0] * s4 + mat[2][1] * s2 - mat[2][3] * s0) * invDet

        inv[3][0] = (-mat[1][0] * c3 + mat[1][1] * c1 - mat[1][2] * c0) * invDet
        inv[3][1] = ( mat[0][0] * c3 - mat[0][1] * c1 + mat[0][2] * c0) * invDet
        inv[3][2] = (-mat[3][0] * s3 + mat[3][1] * s1 - mat[3][2] * s0) * invDet
        inv[3][3] = ( mat[2][0] * s3 - mat[2][1] * s1 + mat[2][2] * s0) * invDet

        return Matrix4x4(inv)
    }

    public func transpose() -> Matrix4x4 {
        var res = Matrix4x4()
        for i in 0..<4 {
            for j in 0..<4 {
                res.m[i][j] = m[j][i]
            }
        }
        return res
    }

    public func toSIMD4x4() -> simd_float4x4 {
        return simd_float4x4(
            simd_float4(m[0][0], m[1][0], m[2][0], m[3][0]),
            simd_float4(m[0][1], m[1][1], m[2][1], m[3][1]),
            simd_float4(m[0][2], m[1][2], m[2][2], m[3][2]),
            simd_float4(m[0][3], m[1][3], m[2][3], m[3][3])
        )
    }
}

public struct Transform {
    public let m: Matrix4x4
    public let mInv: Matrix4x4

    public init() {
        m = Matrix4x4()
        mInv = Matrix4x4()
    }

    public var swapsHandedness: Bool {
        let det = m.m[0][0] * (m.m[1][1] * m.m[2][2] - m.m[1][2] * m.m[2][1]) -
                  m.m[0][1] * (m.m[1][0] * m.m[2][2] - m.m[1][2] * m.m[2][0]) +
                  m.m[0][2] * (m.m[1][0] * m.m[2][1] - m.m[1][1] * m.m[2][0])
        return det < 0
    }
    
    public static func lookAt(eye: Point3f, look: Point3f, up: Vector3f) -> Transform {
        var dir = (look - eye).normalized()
        if dir.lengthSquared < 1e-6 {
            dir = Vector3f(0, 0, 1)
        }
        
        let upSimd = simd_float3(up.x, up.y, up.z)
        let dirSimd = simd_float3(dir.x, dir.y, dir.z)
        
        var left = simd_cross(upSimd, dirSimd)
        if simd_length_squared(left) == 0 {
            left = simd_cross(simd_float3(1, 0, 0), dirSimd)
            if simd_length_squared(left) == 0 {
                left = simd_cross(simd_float3(0, 1, 0), dirSimd)
            }
        }
        left = simd_normalize(left)
        let leftV = Vector3f(left.x, left.y, left.z)
        
        let newUpSimd = simd_cross(dirSimd, left)
        let newUp = Vector3f(newUpSimd.x, newUpSimd.y, newUpSimd.z)
        
        let cameraToWorld = Matrix4x4([
            [leftV.x, newUp.x, dir.x, eye.x],
            [leftV.y, newUp.y, dir.y, eye.y],
            [leftV.z, newUp.z, dir.z, eye.z],
            [0, 0, 0, 1]
        ])
        
        return Transform(cameraToWorld).inverse()
    }

    public static func translate(_ delta: Vector3f) -> Transform {
        let m = Matrix4x4([
            [1, 0, 0, delta.x],
            [0, 1, 0, delta.y],
            [0, 0, 1, delta.z],
            [0, 0, 0, 1]
        ])
        let minv = Matrix4x4([
            [1, 0, 0, -delta.x],
            [0, 1, 0, -delta.y],
            [0, 0, 1, -delta.z],
            [0, 0, 0, 1]
        ])
        return Transform(m, minv)
    }

    public static func scale(_ x: Float, _ y: Float, _ z: Float) -> Transform {
        let m = Matrix4x4([
            [x, 0, 0, 0],
            [0, y, 0, 0],
            [0, 0, z, 0],
            [0, 0, 0, 1]
        ])
        let minv = Matrix4x4([
            [1/x, 0, 0, 0],
            [0, 1/y, 0, 0],
            [0, 0, 1/z, 0],
            [0, 0, 0, 1]
        ])
        return Transform(m, minv)
    }

    public static func rotate(_ angle: Float, axis: Vector3f) -> Transform {
        let a = axis.normalized()
        let sinTheta = sin(angle * .pi / 180.0)
        let cosTheta = cos(angle * .pi / 180.0)
        var m = Matrix4x4()
        
        m.m[0][0] = a.x * a.x + (1 - a.x * a.x) * cosTheta
        m.m[0][1] = a.x * a.y * (1 - cosTheta) - a.z * sinTheta
        m.m[0][2] = a.x * a.z * (1 - cosTheta) + a.y * sinTheta
        m.m[0][3] = 0

        m.m[1][0] = a.x * a.y * (1 - cosTheta) + a.z * sinTheta
        m.m[1][1] = a.y * a.y + (1 - a.y * a.y) * cosTheta
        m.m[1][2] = a.y * a.z * (1 - cosTheta) - a.x * sinTheta
        m.m[1][3] = 0

        m.m[2][0] = a.x * a.z * (1 - cosTheta) - a.y * sinTheta
        m.m[2][1] = a.y * a.z * (1 - cosTheta) + a.x * sinTheta
        m.m[2][2] = a.z * a.z + (1 - a.z * a.z) * cosTheta
        m.m[2][3] = 0

        return Transform(m, m.transpose())
    }

    public init(_ mat: Matrix4x4) {
        m = mat
        mInv = mat.inverse()
    }

    public init(_ mat: Matrix4x4, _ inv: Matrix4x4) {
        m = mat
        mInv = inv
    }

    public func inverse() -> Transform {
        Transform(mInv, m)
    }

    public static func * (t1: Transform, t2: Transform) -> Transform {
        Transform(t1.m * t2.m, t2.mInv * t1.mInv)
    }

    // Transform Point
    public func apply(_ p: Point3f) -> Point3f {
        let x = p.x, y = p.y, z = p.z
        let xp = m.m[0][0]*x + m.m[0][1]*y + m.m[0][2]*z + m.m[0][3]
        let yp = m.m[1][0]*x + m.m[1][1]*y + m.m[1][2]*z + m.m[1][3]
        let zp = m.m[2][0]*x + m.m[2][1]*y + m.m[2][2]*z + m.m[2][3]
        let wp = m.m[3][0]*x + m.m[3][1]*y + m.m[3][2]*z + m.m[3][3]
        if wp == 1 { return Point3f(xp, yp, zp) }
        return Point3f(xp/wp, yp/wp, zp/wp)
    }

    // Transform Vector
    public func apply(_ v: Vector3f) -> Vector3f {
        let x = v.x, y = v.y, z = v.z
        return Vector3f(m.m[0][0]*x + m.m[0][1]*y + m.m[0][2]*z,
                        m.m[1][0]*x + m.m[1][1]*y + m.m[1][2]*z,
                        m.m[2][0]*x + m.m[2][1]*y + m.m[2][2]*z)
    }

    // Transform Normal (Inverse Transpose)
    public func apply(_ n: Normal3f) -> Normal3f {
        let x = n.x, y = n.y, z = n.z
        return Normal3f(mInv.m[0][0]*x + mInv.m[1][0]*y + mInv.m[2][0]*z,
                        mInv.m[0][1]*x + mInv.m[1][1]*y + mInv.m[2][1]*z,
                        mInv.m[0][2]*x + mInv.m[1][2]*y + mInv.m[2][2]*z)
    }

    public func apply(si: SurfaceInteraction) -> SurfaceInteraction {
        let ret = si
        ret.base.p = apply(si.base.p)
        ret.base.n = apply(si.base.n).normalized()
        ret.base.wo = apply(si.base.wo).normalized()
        ret.dpdu = apply(si.dpdu)
        ret.dpdv = apply(si.dpdv)
        ret.dndu = apply(si.dndu)
        ret.dndv = apply(si.dndv)
        return ret
    }
    
    // Transform Ray
    public func apply(ray r: Ray) -> Ray {
        let origin = apply(r.o)
        let dir = apply(r.d)
        let ray = Ray(o: origin, d: dir, tMax: r.tMax, time: r.time)
        return ray
    }
    
    // Transform Bounds
    public func apply(bounds b: Bounds3f) -> Bounds3f {
        var ret = Bounds3f(apply(Point3f(b.pMin.x, b.pMin.y, b.pMin.z)))
        ret = ret.union(apply(Point3f(b.pMax.x, b.pMin.y, b.pMin.z)))
        ret = ret.union(apply(Point3f(b.pMin.x, b.pMax.y, b.pMin.z)))
        ret = ret.union(apply(Point3f(b.pMin.x, b.pMin.y, b.pMax.z)))
        ret = ret.union(apply(Point3f(b.pMin.x, b.pMax.y, b.pMax.z)))
        ret = ret.union(apply(Point3f(b.pMax.x, b.pMax.y, b.pMin.z)))
        ret = ret.union(apply(Point3f(b.pMax.x, b.pMin.y, b.pMax.z)))
        ret = ret.union(apply(Point3f(b.pMax.x, b.pMax.y, b.pMax.z)))
        return ret
    }
}
