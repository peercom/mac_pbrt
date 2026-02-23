import Foundation

/// Mathematical constants
public let Pi: Float = 3.14159265358979323846
public let InvPi: Float = 0.31830988618379067154
public let Inv2Pi: Float = 0.15915494309189533577
public let Inv4Pi: Float = 0.07957747154594766788
public let PiOver2: Float = 1.57079632679489661923
public let PiOver4: Float = 0.78539816339744830961
public let Sqrt2: Float = 1.41421356237309504880

/// Fused Multiply-Add (FMA) mathematically evaluates `a * b + c` precisely, utilizing 
/// hardware acceleration to circumvent intermediate rounding errors that occur in `(a * b) + c`.
@inlinable
public func FMA<T: PBRTFloat>(_ a: T, _ b: T, _ c: T) -> T {
    return c.addingProduct(a, b)
}

/// Evaluates exactly `a + b` returning the sum `s` alongside the exact floating point precision 
/// rounding error truncated during single-precision scaling.
@inlinable
public func TwoSum<T: PBRTFloat>(_ a: T, _ b: T) -> (s: T, err: T) {
    let s = a + b
    let delta = s - a
    let err = (a - (s - delta)) + (b - delta)
    return (s, err)
}

/// Evaluates exactly `a * b` returning the sum `ab` alongside the exact floating point precision 
/// rounding error truncated during single-precision scaling using FMA.
@inlinable
public func TwoProd<T: PBRTFloat>(_ a: T, _ b: T) -> (ab: T, err: T) {
    let ab = a * b
    let err = FMA(a, b, -ab)
    return (ab, err)
}

/// Evaluates `a * b - c * d` with mathematical stability protecting against catastrophic cancellation 
/// using Fused Multiply-Add (FMA).
@inlinable
public func DifferenceOfProducts<T: PBRTFloat>(_ a: T, _ b: T, _ c: T, _ d: T) -> T {
    let cd = c * d
    let differenceOfProducts = FMA(a, b, -cd)
    let error = FMA(-c, d, cd)
    return differenceOfProducts + error
}

/// Evaluates `a * b + c * d` with mathematical stability using FMA.
@inlinable
public func SumOfProducts<T: PBRTFloat>(_ a: T, _ b: T, _ c: T, _ d: T) -> T {
    let cd = c * d
    let sumOfProducts = FMA(a, b, cd)
    let error = FMA(c, d, -cd)
    return sumOfProducts + error
}

@inlinable
public func Sqr<T: Numeric>(_ v: T) -> T {
    return v * v
}

@inlinable
public func Lerp(_ t: Float, _ v1: Float, _ v2: Float) -> Float {
    return (1 - t) * v1 + t * v2
}
