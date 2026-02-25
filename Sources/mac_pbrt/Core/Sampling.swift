import Foundation
import simd

public struct PiecewiseConstant1D {
    public let funcValues: [Float]
    public let cdf: [Float]
    public let minVal: Float
    public let maxVal: Float
    public let funcInt: Float
    
    public init(funcValues: [Float], minVal: Float = 0.0, maxVal: Float = 1.0) {
        self.minVal = minVal
        self.maxVal = maxVal
        self.funcValues = funcValues.map { abs($0) }
        
        var currentCdf = [Float](repeating: 0.0, count: funcValues.count + 1)
        currentCdf[0] = 0.0
        let n = funcValues.count
        
        for i in 1...n {
            currentCdf[i] = currentCdf[i - 1] + self.funcValues[i - 1] * (maxVal - minVal) / Float(n)
        }
        
        let funcIntVal = currentCdf[n]
        self.funcInt = funcIntVal
        
        if funcIntVal == 0 {
            for i in 1...n {
                currentCdf[i] = Float(i) / Float(n)
            }
        } else {
            for i in 1...n {
                currentCdf[i] /= funcIntVal
            }
        }
        
        self.cdf = currentCdf
    }
    
    public var integral: Float { return funcInt }
    public var count: Int { return funcValues.count }
    
    public func sample(u: Float) -> (value: Float, pdf: Float, offset: Int) {
        // Binary search for interval
        var first = 0
        var len = cdf.count
        while len > 0 {
            let half = len >> 1
            let middle = first + half
            if cdf[middle] <= u {
                first = middle + 1
                len -= half + 1
            } else {
                len = half
            }
        }
        
        var o = max(0, first - 1)
        o = min(o, cdf.count - 2)
        
        var du = u - cdf[o]
        if cdf[o + 1] - cdf[o] > 0 {
            du /= (cdf[o + 1] - cdf[o])
        }
        
        let pdf = funcInt > 0 ? (funcValues[o] / funcInt) : 0
        let t = (Float(o) + du) / Float(count)
        let value = minVal * (1.0 - t) + maxVal * t
        
        return (value, pdf, o)
    }
}

public struct PiecewiseConstant2D {
    public let pConditionalV: [PiecewiseConstant1D]
    public let pMarginal: PiecewiseConstant1D
    public let domainMin: simd_float2
    public let domainMax: simd_float2
    
    // Flat 1D buffer of all conditional CDFs for GPU uploading
    public let flatConditionalCDF: [Float]
    
    public init(data: [Float], nx: Int, ny: Int, domainMin: simd_float2 = simd_float2(0, 0), domainMax: simd_float2 = simd_float2(1, 1)) {
        self.domainMin = domainMin
        self.domainMax = domainMax
        
        var pCond = [PiecewiseConstant1D]()
        pCond.reserveCapacity(ny)
        for v in 0..<ny {
            let start = v * nx
            let end = start + nx
            let rowP = PiecewiseConstant1D(funcValues: Array(data[start..<end]), minVal: domainMin.x, maxVal: domainMax.x)
            pCond.append(rowP)
        }
        self.pConditionalV = pCond
        
        var flatCond = [Float]()
        flatCond.reserveCapacity(ny * (nx + 1))
        for p in pCond {
            flatCond.append(contentsOf: p.cdf)
        }
        self.flatConditionalCDF = flatCond
        
        let marginalFunc = pCond.map { $0.integral }
        self.pMarginal = PiecewiseConstant1D(funcValues: marginalFunc, minVal: domainMin.y, maxVal: domainMax.y)
    }
    
    public var integral: Float { return pMarginal.integral }
    
    public func sample(u: simd_float2) -> (value: simd_float2, pdf: Float, offset: simd_int2) {
        let (d1, pdf1, vOffset) = pMarginal.sample(u: u.y)
        let (d0, pdf0, uOffset) = pConditionalV[vOffset].sample(u: u.x)
        return (simd_float2(d0, d1), pdf0 * pdf1, simd_int2(Int32(uOffset), Int32(vOffset)))
    }
    
    public func pdf(p: simd_float2) -> Float {
        let uo = (p.x - domainMin.x) / (domainMax.x - domainMin.x)
        let vo = (p.y - domainMin.y) / (domainMax.y - domainMin.y)
        
        let iu = min(max(Int(uo * Float(pConditionalV[0].count)), 0), pConditionalV[0].count - 1)
        let iv = min(max(Int(vo * Float(pMarginal.count)), 0), pMarginal.count - 1)
        
        if pMarginal.integral == 0 { return 0 }
        return pConditionalV[iv].funcValues[iu] / pMarginal.integral
    }
}
