import Foundation

public struct Interaction {
    public var p: Point3f
    public var time: Float
    public var wo: Vector3f
    public var n: Normal3f
    public var uv: (u: Float, v: Float)
    // medium omitted

    public init(p: Point3f, n: Normal3f, wo: Vector3f, time: Float, uv: (u: Float, v: Float) = (0, 0)) {
        self.p = p
        self.time = time
        self.wo = wo
        self.n = n
        self.uv = uv
    }

    public init(p: Point3f, time: Float) {
        self.p = p
        self.time = time
        self.wo = Vector3f(0, 0, 0)
        self.n = Normal3f(0, 0, 0)
        self.uv = (0, 0)
    }
}

public class SurfaceInteraction {
    public var base: Interaction
    public var uv: (u: Float, v: Float)
    public var dpdu, dpdv: Vector3f
    public var dndu, dndv: Normal3f
    public var dudx: Float = 0
    public var dudy: Float = 0
    public var dvdx: Float = 0
    public var dvdy: Float = 0
    public var bsdf: BSDF?
    public var areaLight: AreaLight?
    public var insideMedium: String = ""
    public var outsideMedium: String = ""
    // shape, bssrdf omitted for now

    public init(p: Point3f, n: Normal3f, wo: Vector3f, uv: (u: Float, v: Float), 
                dpdu: Vector3f, dpdv: Vector3f, dndu: Normal3f, dndv: Normal3f, 
                time: Float) {
        self.base = Interaction(p: p, n: n, wo: wo, time: time, uv: uv)
        self.uv = uv
        self.dpdu = dpdu
        self.dpdv = dpdv
        self.dndu = dndu
        self.dndv = dndv
    }
}
