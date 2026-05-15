import Foundation
import simd

public protocol PBRTFloat: FloatingPoint, ExpressibleByFloatLiteral {
    func sqrt() -> Self
    func addingProduct(_ lhs: Self, _ rhs: Self) -> Self
}

extension Float: PBRTFloat {
    public func sqrt() -> Float { Foundation.sqrt(self) }
}

extension Double: PBRTFloat {
    public func sqrt() -> Double { Foundation.sqrt(self) }
}

public struct Vector3<T: PBRTFloat> {
    public var x, y, z: T

    public init(_ x: T, _ y: T, _ z: T) {
        self.x = x
        self.y = y
        self.z = z
    }

    public static func + (lhs: Vector3, rhs: Vector3) -> Vector3 {
        Vector3(lhs.x + rhs.x, lhs.y + rhs.y, lhs.z + rhs.z)
    }

    public static func - (lhs: Vector3, rhs: Vector3) -> Vector3 {
        Vector3(lhs.x - rhs.x, lhs.y - rhs.y, lhs.z - rhs.z)
    }

    public static func * (lhs: Vector3, rhs: T) -> Vector3 {
        Vector3(lhs.x * rhs, lhs.y * rhs, lhs.z * rhs)
    }

    public static func / (lhs: Vector3, rhs: T) -> Vector3 {
        let inv = 1 / rhs
        return lhs * inv
    }

    public static prefix func - (v: Vector3) -> Vector3 {
        Vector3(-v.x, -v.y, -v.z)
    }

    public func dot(_ v: Vector3) -> T {
        x * v.x + y * v.y + z * v.z
    }

    public func cross(_ v: Vector3) -> Vector3 {
        Vector3(DifferenceOfProducts(y, v.z, z, v.y),
                DifferenceOfProducts(z, v.x, x, v.z),
                DifferenceOfProducts(x, v.y, y, v.x))
    }

    public var lengthSquared: T {
        dot(self)
    }

    public var length: T {
        lengthSquared.sqrt()
    }

    public func normalized() -> Vector3 {
        self / length
    }

    public subscript(i: Int) -> T {
        switch i {
        case 0: return x
        case 1: return y
        case 2: return z
        default:
            DiagnosticsLogger().log(.debug, "Warning: Vector3 subscript index \(i) is out of range; clamping to valid component.")
            return i < 0 ? x : z
        }
    }
}

// Specializations for convenience
public typealias Vector3f = Vector3<Float>

public struct Point3<T: PBRTFloat> {
    public var x, y, z: T

    public init(_ x: T, _ y: T, _ z: T) {
        self.x = x
        self.y = y
        self.z = z
    }

    public static func + (lhs: Point3, rhs: Vector3<T>) -> Point3 {
        Point3(lhs.x + rhs.x, lhs.y + rhs.y, lhs.z + rhs.z)
    }

    public static func - (lhs: Point3, rhs: Point3) -> Vector3<T> {
        Vector3(lhs.x - rhs.x, lhs.y - rhs.y, lhs.z - rhs.z)
    }

    public static func - (lhs: Point3, rhs: Vector3<T>) -> Point3 {
        Point3(lhs.x - rhs.x, lhs.y - rhs.y, lhs.z - rhs.z)
    }
}

public typealias Point3f = Point3<Float>

public struct Normal3<T: PBRTFloat> {
    public var x, y, z: T

    public init(_ x: T, _ y: T, _ z: T) {
        self.x = x
        self.y = y
        self.z = z
    }

    public var lengthSquared: T {
        x * x + y * y + z * z
    }

    public var length: T {
        lengthSquared.sqrt()
    }

    public func normalized() -> Normal3 {
        let len = length
        return Normal3(x / len, y / len, z / len)
    }

    public static prefix func - (n: Normal3) -> Normal3 {
        Normal3(-n.x, -n.y, -n.z)
    }
}

public typealias Normal3f = Normal3<Float>

extension Vector3 where T == Float {
    public func toSIMD3() -> simd_float3 {
        simd_float3(x, y, z)
    }
}

extension Point3 where T == Float {
    public func toSIMD3() -> simd_float3 {
        simd_float3(x, y, z)
    }
}

extension Normal3 where T == Float {
    public func toSIMD3() -> simd_float3 {
        simd_float3(x, y, z)
    }
}
