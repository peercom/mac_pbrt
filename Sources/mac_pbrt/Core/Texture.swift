import Foundation

public protocol TextureMapping2D {
    func map(si: SurfaceInteraction) -> (s: Float, t: Float, dsdx: Float, dsdy: Float, dtdx: Float, dtdy: Float)
}

public class UVMapping2D: TextureMapping2D {
    public let su, sv, du, dv: Float
    
    public init(su: Float = 1, sv: Float = 1, du: Float = 0, dv: Float = 0) {
        self.su = su
        self.sv = sv
        self.du = du
        self.dv = dv
    }
    
    public func map(si: SurfaceInteraction) -> (s: Float, t: Float, dsdx: Float, dsdy: Float, dtdx: Float, dtdy: Float) {
        let dsdx = su * si.dudx
        let dsdy = su * si.dudy
        let dtdx = sv * si.dvdx
        let dtdy = sv * si.dvdy
        return (su * si.uv.u + du, sv * si.uv.v + dv, dsdx, dsdy, dtdx, dtdy)
    }
}

public class SphericalMapping2D: TextureMapping2D {
    public let textureFromRender: Transform

    public init(textureFromRender: Transform) {
        self.textureFromRender = textureFromRender
    }

    public func map(si: SurfaceInteraction) -> (s: Float, t: Float, dsdx: Float, dsdy: Float, dtdx: Float, dtdy: Float) {
        let pt = textureFromRender.apply(si.base.p)
        let v = (pt - Point3f(0, 0, 0)).normalized()
        let theta = acos(max(-1.0, min(1.0, v.z)))
        var phi = atan2(v.y, v.x)
        if phi < 0 { phi += 2.0 * Pi }
        return (theta * InvPi, phi * Inv2Pi, 0, 0, 0, 0)
    }
}

public class CylindricalMapping2D: TextureMapping2D {
    public let textureFromRender: Transform

    public init(textureFromRender: Transform) {
        self.textureFromRender = textureFromRender
    }

    public func map(si: SurfaceInteraction) -> (s: Float, t: Float, dsdx: Float, dsdy: Float, dtdx: Float, dtdy: Float) {
        let pt = textureFromRender.apply(si.base.p)
        let s = (Pi + atan2(pt.y, pt.x)) * Inv2Pi
        return (s, pt.z, 0, 0, 0, 0)
    }
}

public class PlanarMapping2D: TextureMapping2D {
    public let textureFromRender: Transform
    public let vs: Vector3f
    public let vt: Vector3f
    public let ds: Float
    public let dt: Float

    public init(textureFromRender: Transform, vs: Vector3f = Vector3f(1, 0, 0), vt: Vector3f = Vector3f(0, 1, 0), ds: Float = 0, dt: Float = 0) {
        self.textureFromRender = textureFromRender
        self.vs = vs
        self.vt = vt
        self.ds = ds
        self.dt = dt
    }

    public func map(si: SurfaceInteraction) -> (s: Float, t: Float, dsdx: Float, dsdy: Float, dtdx: Float, dtdy: Float) {
        let pt = textureFromRender.apply(si.base.p)
        let vec = Vector3f(pt.x, pt.y, pt.z)
        let dpdu = textureFromRender.apply(si.dpdu)
        let dpdv = textureFromRender.apply(si.dpdv)
        return (
            ds + vec.dot(vs),
            dt + vec.dot(vt),
            vs.dot(dpdu),
            vs.dot(dpdv),
            vt.dot(dpdu),
            vt.dot(dpdv)
        )
    }
}

open class Texture<T: MIPMapSample> {
    public init() {}
    open func evaluate(si: SurfaceInteraction) -> T {
        DiagnosticsLogger().log(.debug, "Warning: Base Texture<\(T.self)> evaluated; returning fallback value.")
        return T.textureFallback
    }
}

public class ConstantTexture<T: MIPMapSample>: Texture<T> {
    public let value: T
    
    public init(value: T) {
        self.value = value
        super.init()
    }
    
    public override func evaluate(si: SurfaceInteraction) -> T {
        return value
    }
}

public class ScaleTexture<T: MIPMapSample>: Texture<T> {
    public let tex: Texture<T>
    public let scale: Texture<T>
    private let multiply: (T, T) -> T
    
    public init(tex: Texture<T>, scale: Texture<T>, multiply: @escaping (T, T) -> T) {
        self.tex = tex
        self.scale = scale
        self.multiply = multiply
        super.init()
    }
    
    public override func evaluate(si: SurfaceInteraction) -> T {
        return multiply(tex.evaluate(si: si), scale.evaluate(si: si))
    }
}

public class MixTexture<T: MIPMapSample>: Texture<T> {
    public let tex1: Texture<T>
    public let tex2: Texture<T>
    public let amount: Texture<Float>
    private let lerp: (T, T, Float) -> T

    public init(tex1: Texture<T>, tex2: Texture<T>, amount: Texture<Float>, lerp: @escaping (T, T, Float) -> T) {
        self.tex1 = tex1
        self.tex2 = tex2
        self.amount = amount
        self.lerp = lerp
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> T {
        let a = amount.evaluate(si: si)
        let t1 = tex1.evaluate(si: si)
        let t2 = tex2.evaluate(si: si)
        return lerp(t1, t2, a)
    }
}

public class TransformTexture<T: MIPMapSample>: Texture<T> {
    public let tex: Texture<T>
    private let transform: (T) -> T

    public init(tex: Texture<T>, transform: @escaping (T) -> T) {
        self.tex = tex
        self.transform = transform
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> T {
        transform(tex.evaluate(si: si))
    }
}

public class ConductorKFromReflectanceTexture: Texture<Spectrumf> {
    public let reflectance: Texture<Spectrumf>

    public init(reflectance: Texture<Spectrumf>) {
        self.reflectance = reflectance
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> Spectrumf {
        let r = reflectance.evaluate(si: si)
        var kValues = [Float](repeating: 1.0, count: 4)
        for i in 0..<3 {
            let rr = min(max(r.values[i], 0.0), 0.9999)
            kValues[i] = 2.0 * sqrt(rr) / sqrt(max(1.0e-8, 1.0 - rr))
        }
        return Spectrumf(values: kValues)
    }
}

public class InvertFloatTexture: Texture<Float> {
    public let tex: Texture<Float>

    public init(tex: Texture<Float>) {
        self.tex = tex
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> Float {
        max(0.0, 1.0 - tex.evaluate(si: si))
    }
}

public class InvertSpectrumTexture: Texture<Spectrumf> {
    public let tex: Texture<Spectrumf>

    public init(tex: Texture<Spectrumf>) {
        self.tex = tex
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> Spectrumf {
        let value = tex.evaluate(si: si)
        return Spectrumf(values: [
            max(0.0, 1.0 - value.values[0]),
            max(0.0, 1.0 - value.values[1]),
            max(0.0, 1.0 - value.values[2]),
            value.values[3]
        ])
    }
}

public class FloatToSpectrumTexture: Texture<Spectrumf> {
    public let tex: Texture<Float>

    public init(tex: Texture<Float>) {
        self.tex = tex
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> Spectrumf {
        Spectrumf(constant: tex.evaluate(si: si))
    }
}

public class DirectionMixTexture<T: MIPMapSample>: Texture<T> {
    public let tex1: Texture<T>
    public let tex2: Texture<T>
    public let dir: Vector3f
    private let lerp: (T, T, Float) -> T

    public init(tex1: Texture<T>, tex2: Texture<T>, dir: Vector3f, lerp: @escaping (T, T, Float) -> T) {
        self.tex1 = tex1
        self.tex2 = tex2
        self.dir = dir.lengthSquared > 0 ? dir.normalized() : Vector3f(0, 1, 0)
        self.lerp = lerp
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> T {
        let n = si.base.n
        let amount = abs(n.x * dir.x + n.y * dir.y + n.z * dir.z)
        return lerp(tex1.evaluate(si: si), tex2.evaluate(si: si), min(max(amount, 0.0), 1.0))
    }
}

// MARK: - Perlin Noise

private let noisePermSize = 256
private let noisePerm: [Int] = {
    let base: [Int] = [
        151,160,137,91,90,15,131,13,201,95,96,53,194,233,7,225,140,36,103,30,69,142,
        8,99,37,240,21,10,23,190,6,148,247,120,234,75,0,26,197,62,94,252,219,203,117,
        35,11,32,57,177,33,88,237,149,56,87,174,20,125,136,171,168,68,175,74,165,71,
        134,139,48,27,166,77,146,158,231,83,111,229,122,60,211,133,230,220,105,92,41,
        55,46,245,40,244,102,143,54,65,25,63,161,1,216,80,73,209,76,132,187,208,89,
        18,169,200,196,135,130,116,188,159,86,164,100,109,198,173,186,3,64,52,217,226,
        250,124,123,5,202,38,147,118,126,255,82,85,212,207,206,59,227,47,16,58,17,182,
        189,28,42,223,183,170,213,119,248,152,2,44,154,163,70,221,153,101,155,167,43,
        172,9,129,22,39,253,19,98,108,110,79,113,224,232,178,185,112,104,218,246,97,
        228,251,34,242,193,238,210,144,12,191,179,162,241,81,51,145,235,249,14,239,
        107,49,192,214,31,181,199,106,157,184,84,204,176,115,121,50,45,127,4,150,254,
        138,236,205,93,222,114,67,29,24,72,243,141,128,195,78,66,215,61,156,180
    ]
    return base + base
}()

@inline(__always)
private func noiseWeight(_ t: Float) -> Float {
    let t3 = t * t * t
    return t3 * (t * (t * 6.0 - 15.0) + 10.0)
}

@inline(__always)
private func grad(_ x: Int, _ y: Int, _ z: Int, _ dx: Float, _ dy: Float, _ dz: Float) -> Float {
    let h = noisePerm[noisePerm[noisePerm[x] + y] + z] & 15
    let u = (h < 8 || h == 12 || h == 13) ? dx : dy
    let v = (h < 4 || h == 12 || h == 13) ? dy : dz
    return ((h & 1) != 0 ? -u : u) + ((h & 2) != 0 ? -v : v)
}

public func perlinNoise(_ x: Float, _ y: Float, _ z: Float) -> Float {
    let ix = Int(floor(x)), iy = Int(floor(y)), iz = Int(floor(z))
    let dx = x - Float(ix), dy = y - Float(iy), dz = z - Float(iz)
    let iix = ix & (noisePermSize - 1)
    let iiy = iy & (noisePermSize - 1)
    let iiz = iz & (noisePermSize - 1)

    let w000 = grad(iix, iiy, iiz, dx, dy, dz)
    let w100 = grad(iix+1, iiy, iiz, dx-1, dy, dz)
    let w010 = grad(iix, iiy+1, iiz, dx, dy-1, dz)
    let w110 = grad(iix+1, iiy+1, iiz, dx-1, dy-1, dz)
    let w001 = grad(iix, iiy, iiz+1, dx, dy, dz-1)
    let w101 = grad(iix+1, iiy, iiz+1, dx-1, dy, dz-1)
    let w011 = grad(iix, iiy+1, iiz+1, dx, dy-1, dz-1)
    let w111 = grad(iix+1, iiy+1, iiz+1, dx-1, dy-1, dz-1)

    let wx = noiseWeight(dx), wy = noiseWeight(dy), wz = noiseWeight(dz)
    let x00 = wx * w100 + (1-wx) * w000
    let x10 = wx * w110 + (1-wx) * w010
    let x01 = wx * w101 + (1-wx) * w001
    let x11 = wx * w111 + (1-wx) * w011
    let y0 = wy * x10 + (1-wy) * x00
    let y1 = wy * x11 + (1-wy) * x01
    return wz * y1 + (1-wz) * y0
}

public func perlinNoise(_ p: Point3f) -> Float {
    return perlinNoise(p.x, p.y, p.z)
}

private func insidePolkaDot(s: Float, t: Float) -> Bool {
    let sCell = floor(s + 0.5)
    let tCell = floor(t + 0.5)

    // PBRT v4 Noise(x, y) defaults z to 0.5.
    if perlinNoise(sCell + 0.5, tCell + 0.5, 0.5) > 0 {
        let radius: Float = 0.35
        let maxShift = 0.5 - radius
        let sCenter = sCell + maxShift * perlinNoise(sCell + 1.5, tCell + 2.8, 0.5)
        let tCenter = tCell + maxShift * perlinNoise(sCell + 4.5, tCell + 9.8, 0.5)
        let ds = s - sCenter
        let dt = t - tCenter
        return ds * ds + dt * dt < radius * radius
    }

    return false
}

public func fbm(_ p: Point3f, omega: Float, octaves: Int) -> Float {
    var sum: Float = 0, lambda: Float = 1, o: Float = 1
    for _ in 0..<octaves {
        sum += o * perlinNoise(lambda * p.x, lambda * p.y, lambda * p.z)
        lambda *= 1.99
        o *= omega
    }
    return sum
}

public func turbulence(_ p: Point3f, omega: Float, octaves: Int) -> Float {
    var sum: Float = 0, lambda: Float = 1, o: Float = 1
    for _ in 0..<octaves {
        sum += o * abs(perlinNoise(lambda * p.x, lambda * p.y, lambda * p.z))
        lambda *= 1.99
        o *= omega
    }
    // pbrt-v4 Turbulence() always adds one more term; with every octave resolved it is
    // the average value 0.2 at the next octave's weight.
    return sum + o * 0.2
}

// MARK: - Procedural 3D Textures

public class WrinkledTexture: Texture<Float> {
    public let textureToWorld: Transform
    public let octaves: Int
    public let omega: Float

    public init(textureToWorld: Transform, octaves: Int = 8, omega: Float = 0.5) {
        self.textureToWorld = textureToWorld
        self.octaves = octaves
        self.omega = omega
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> Float {
        let pWorld = si.base.p
        let pTex = textureToWorld.inverse().apply(pWorld)
        return turbulence(pTex, omega: omega, octaves: octaves)
    }
}

public class FBmTexture: Texture<Float> {
    public let textureToWorld: Transform
    public let octaves: Int
    public let omega: Float

    public init(textureToWorld: Transform, octaves: Int = 8, omega: Float = 0.5) {
        self.textureToWorld = textureToWorld
        self.octaves = octaves
        self.omega = omega
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> Float {
        let pWorld = si.base.p
        let pTex = textureToWorld.inverse().apply(pWorld)
        return fbm(pTex, omega: omega, octaves: octaves)
    }
}

public class WindyTexture: Texture<Float> {
    public let textureToWorld: Transform

    public init(textureToWorld: Transform) {
        self.textureToWorld = textureToWorld
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> Float {
        let p = textureToWorld.inverse().apply(si.base.p)
        let windStrength = fbm(Point3f(0.1 * p.x, 0.1 * p.y, 0.1 * p.z), omega: 0.5, octaves: 3)
        let waveHeight = fbm(p, omega: 0.5, octaves: 6)
        return abs(windStrength) * waveHeight
    }
}

private func evaluateCubicBezier(_ c0: Spectrumf, _ c1: Spectrumf, _ c2: Spectrumf, _ c3: Spectrumf, _ t: Float) -> Spectrumf {
    let u = 1.0 - t
    let b0 = u * u * u
    let b1 = 3.0 * u * u * t
    let b2 = 3.0 * u * t * t
    let b3 = t * t * t
    return c0 * b0 + c1 * b1 + c2 * b2 + c3 * b3
}

public class MarbleTexture: Texture<Spectrumf> {
    public let textureToWorld: Transform
    public let octaves: Int
    public let omega: Float
    public let scale: Float
    public let variation: Float

    private let colors: [Spectrumf] = [
        Spectrumf(values: [0.58, 0.58, 0.60, 1.0]),
        Spectrumf(values: [0.58, 0.58, 0.60, 1.0]),
        Spectrumf(values: [0.58, 0.58, 0.60, 1.0]),
        Spectrumf(values: [0.50, 0.50, 0.50, 1.0]),
        Spectrumf(values: [0.60, 0.59, 0.58, 1.0]),
        Spectrumf(values: [0.58, 0.58, 0.60, 1.0]),
        Spectrumf(values: [0.58, 0.58, 0.60, 1.0]),
        Spectrumf(values: [0.20, 0.20, 0.33, 1.0]),
        Spectrumf(values: [0.58, 0.58, 0.60, 1.0])
    ]

    public init(textureToWorld: Transform, octaves: Int = 8, omega: Float = 0.5, scale: Float = 1.0, variation: Float = 0.2) {
        self.textureToWorld = textureToWorld
        self.octaves = octaves
        self.omega = omega
        self.scale = scale
        self.variation = variation
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> Spectrumf {
        var p = textureToWorld.inverse().apply(si.base.p)
        p = Point3f(scale * p.x, scale * p.y, scale * p.z)
        let marble = p.y + variation * fbm(p, omega: omega, octaves: octaves)
        var t = 0.5 + 0.5 * sin(marble)
        let segmentCount = colors.count - 3
        let first = min(Int(floor(t * Float(segmentCount))), segmentCount - 1)
        t = t * Float(segmentCount) - Float(first)
        return evaluateCubicBezier(colors[first], colors[first + 1], colors[first + 2], colors[first + 3], t) * 1.5
    }
}

public class CheckerboardTexture<T: MIPMapSample>: Texture<T> {
    public let mapping: TextureMapping2D
    public let tex1: Texture<T>
    public let tex2: Texture<T>
    
    public init(mapping: TextureMapping2D, tex1: Texture<T>, tex2: Texture<T>) {
        self.mapping = mapping
        self.tex1 = tex1
        self.tex2 = tex2
        super.init()
    }
    
    public override func evaluate(si: SurfaceInteraction) -> T {
        let map = mapping.map(si: si)
        if (Int(floor(map.s)) + Int(floor(map.t))) % 2 == 0 {
            return tex1.evaluate(si: si)
        } else {
            return tex2.evaluate(si: si)
        }
    }
}

public class Checkerboard3DTexture<T: MIPMapSample>: Texture<T> {
    public let textureToWorld: Transform
    public let tex1: Texture<T>
    public let tex2: Texture<T>
    
    public init(textureToWorld: Transform, tex1: Texture<T>, tex2: Texture<T>) {
        self.textureToWorld = textureToWorld
        self.tex1 = tex1
        self.tex2 = tex2
        super.init()
    }
    
    public override func evaluate(si: SurfaceInteraction) -> T {
        let p = textureToWorld.inverse().apply(si.base.p)
        let sum = Int(floor(p.x)) + Int(floor(p.y)) + Int(floor(p.z))
        return sum % 2 == 0 ? tex1.evaluate(si: si) : tex2.evaluate(si: si)
    }
}

public class DotsTexture<T: MIPMapSample>: Texture<T> {
    public let mapping: TextureMapping2D
    public let inside: Texture<T>
    public let outside: Texture<T>

    public init(mapping: TextureMapping2D, inside: Texture<T>, outside: Texture<T>) {
        self.mapping = mapping
        self.inside = inside
        self.outside = outside
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> T {
        let st = mapping.map(si: si)
        return insidePolkaDot(s: st.s, t: st.t) ? inside.evaluate(si: si) : outside.evaluate(si: si)
    }
}

public class BilerpTexture<T: MIPMapSample>: Texture<T> {
    public let mapping: TextureMapping2D
    public let v00: T
    public let v01: T
    public let v10: T
    public let v11: T
    private let bilerp: (T, T, T, T, Float, Float) -> T

    public init(mapping: TextureMapping2D,
                v00: T,
                v01: T,
                v10: T,
                v11: T,
                bilerp: @escaping (T, T, T, T, Float, Float) -> T) {
        self.mapping = mapping
        self.v00 = v00
        self.v01 = v01
        self.v10 = v10
        self.v11 = v11
        self.bilerp = bilerp
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> T {
        let st = mapping.map(si: si)
        return bilerp(v00, v01, v10, v11, st.s, st.t)
    }
}
