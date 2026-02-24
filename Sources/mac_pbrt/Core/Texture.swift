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

open class Texture<T> {
    public init() {}
    open func evaluate(si: SurfaceInteraction) -> T {
        fatalError("Must override evaluate(si:)")
    }
}

public class ConstantTexture<T>: Texture<T> {
    private let value: T
    
    public init(value: T) {
        self.value = value
        super.init()
    }
    
    public override func evaluate(si: SurfaceInteraction) -> T {
        return value
    }
}

public class ScaleTexture<T>: Texture<T> {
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

public class CheckerboardTexture<T>: Texture<T> {
    private let mapping: TextureMapping2D
    private let tex1: Texture<T>
    private let tex2: Texture<T>
    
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
