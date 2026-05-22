import Foundation
import simd

/// A 3D contiguous bounding box. Same as Bounds3f but localized for the Light BVH needs.
public struct LightBounds {
    public var min: simd_float3
    public var max: simd_float3
    
    public init() {
        self.min = simd_float3(Float.infinity, Float.infinity, Float.infinity)
        self.max = simd_float3(-Float.infinity, -Float.infinity, -Float.infinity)
    }
    
    public init(min: simd_float3, max: simd_float3) {
        self.min = min
        self.max = max
    }
    
    public init(p: simd_float3) {
        self.min = p
        self.max = p
    }
    
    public mutating func expand(by p: simd_float3) {
        self.min = simd_min(self.min, p)
        self.max = simd_max(self.max, p)
    }
    
    public mutating func expand(by b: LightBounds) {
        self.min = simd_min(self.min, b.min)
        self.max = simd_max(self.max, b.max)
    }
    
    public var center: simd_float3 {
        return (min + max) * 0.5
    }
    
    public var diagonal: simd_float3 {
        return max - min
    }
    
    public var surfaceArea: Float {
        let d = diagonal
        return 2.0 * (d.x * d.y + d.x * d.z + d.y * d.z)
    }
    
    public var maximumExtent: Int {
        let d = diagonal
        if d.x > d.y && d.x > d.z { return 0 }
        if d.y > d.z { return 1 }
        return 2
    }
}

/// A spatial cone bounding the emission direction of lights inside a LightBVH node.
public struct DirectionCone {
    public var axis: simd_float3
    public var cosTheta: Float
    public var cosThetaW: Float // the falloff or 'width' half-angle
    
    public init() {
        self.axis = simd_float3(0, 0, 1)
        self.cosTheta = 1.0 // 0 degrees
        self.cosThetaW = 0.0 // 90 degrees falloff width
    }
    
    public init(axis: simd_float3, cosTheta: Float, cosThetaW: Float) {
        self.axis = axis
        self.cosTheta = cosTheta
        self.cosThetaW = cosThetaW
    }
    
    // Create an isotropic cone that emits everywhere (for point lights, spheres, etc.)
    public static var entireSphere: DirectionCone {
        return DirectionCone(axis: simd_float3(0, 0, 1), cosTheta: -1.0, cosThetaW: -1.0)
    }
    
    // Bounds two cones together
    public mutating func merge(with other: DirectionCone) {
        // If either is the entire sphere, the result is the entire sphere
        if self.cosTheta < -0.9999 || other.cosTheta < -0.9999 {
            self = .entireSphere
            return
        }
        
        let theta1 = acos(max(-1.0, min(1.0, self.cosTheta)))
        let theta2 = acos(max(-1.0, min(1.0, other.cosTheta)))
        let cosAlpha = simd_clamp(dot(self.axis, other.axis), -1.0, 1.0)
        let alpha = acos(cosAlpha)
        
        if theta1 + alpha <= theta2 {
            self = other // other cone completely bounds this cone
            return
        }
        if theta2 + alpha <= theta1 {
            return // this cone completely bounds other cone
        }
        
        // Otherwise, create a new cone that bounds both
        let theta = (theta1 + theta2 + alpha) * 0.5
        if theta >= .pi - 1e-4 {
            self = .entireSphere
            return
        }
        
        let targetAxis: simd_float3
        if alpha < 1e-4 {
            targetAxis = self.axis
        } else {
            // Slerp to find the bounding axis
            let t = (theta - theta1) / alpha
            let invT = 1.0 - t
            let w1 = invT * sin(invT * alpha)
            let w2 = t * sin(t * alpha)
            targetAxis = normalize(self.axis * w1 + other.axis * w2)
        }
        
        // Take the widest possible falloff (since we aren't rigorously tracking theta_o vs theta_e here)
        let maxCosW = min(self.cosThetaW, other.cosThetaW) 
        
        self.axis = targetAxis
        self.cosTheta = cos(theta)
        self.cosThetaW = maxCosW
    }
}

public class LightBVHNode {
    public var bounds: LightBounds
    public var cone: DirectionCone
    public var flux: Float
    
    public var left: LightBVHNode?
    public var right: LightBVHNode?
    
    // If it's a leaf node, it only contains a single light's index.
    // lightIndex represents the globally flattened light ID spanning both analytic lights and emissive triangles.
    // [0 ... numAnalyticLights - 1] = Analytic Lights
    // [numAnalyticLights ... numAnalytic + numEmissive - 1] = Emissive Triangles
    public var lightIndex: Int?
    
    public init(bounds: LightBounds, cone: DirectionCone, flux: Float, lightIndex: Int) {
        self.bounds = bounds
        self.cone = cone
        self.flux = flux
        self.lightIndex = lightIndex
        self.left = nil
        self.right = nil
    }
    
    public init(bounds: LightBounds, cone: DirectionCone, flux: Float, left: LightBVHNode, right: LightBVHNode) {
        self.bounds = bounds
        self.cone = cone
        self.flux = flux
        self.left = left
        self.right = right
        self.lightIndex = nil
    }
}

public struct LightPrimitive {
    let index: Int
    let bounds: LightBounds
    let cone: DirectionCone
    let flux: Float
    let centroid: simd_float3
}

public class LightBVH {
    public let root: LightBVHNode?
    
    public init(primitives: [LightPrimitive]) {
        var mutablePrimitives = primitives
        self.root = LightBVH.build(primitives: &mutablePrimitives, start: 0, end: mutablePrimitives.count)
    }
    
    private static func build(primitives: inout [LightPrimitive], start: Int, end: Int) -> LightBVHNode? {
        if start >= end { return nil }
        
        let count = end - start
        
        // Compute total bounds and total flux
        var totalBounds = LightBounds()
        var centroidBounds = LightBounds()
        var totalCone: DirectionCone? = nil
        var totalFlux: Float = 0
        
        for i in start..<end {
            let prim = primitives[i]
            totalBounds.expand(by: prim.bounds)
            centroidBounds.expand(by: prim.centroid)
            totalFlux += prim.flux
            
            if let tc = totalCone {
                var newCone = tc
                newCone.merge(with: prim.cone)
                totalCone = newCone
            } else {
                totalCone = prim.cone
            }
        }
        
        let targetCone = totalCone ?? DirectionCone.entireSphere
        
        if count == 1 {
            return LightBVHNode(bounds: totalBounds, cone: targetCone, flux: totalFlux, lightIndex: primitives[start].index)
        }
        
        let dim = centroidBounds.maximumExtent
        
        // Sort by centroid along the max extent
        primitives[start..<end].sort { p1, p2 in
            return p1.centroid[dim] < p2.centroid[dim]
        }
        
        let mid = start + count / 2
        
        guard let left = build(primitives: &primitives, start: start, end: mid),
              let right = build(primitives: &primitives, start: mid, end: end) else {
            return nil
        }
        
        return LightBVHNode(bounds: totalBounds, cone: targetCone, flux: totalFlux, left: left, right: right)
    }

    public func flatten(lightCount: Int) -> (nodes: [GPU_LightBVHNode], lightToNode: [UInt32]) {
        var flatNodes = [GPU_LightBVHNode]()
        var lightToNode = [UInt32](repeating: 0xFFFFFFFF, count: lightCount)
        if let root = root {
            flatten(node: root, into: &flatNodes, parentIndex: 0xFFFFFFFF, lightToNode: &lightToNode)
        }
        return (flatNodes, lightToNode)
    }
    
    @discardableResult
    private func flatten(node: LightBVHNode, into array: inout [GPU_LightBVHNode], parentIndex: UInt32, lightToNode: inout [UInt32]) -> UInt32? {
        if let lightIdx = node.lightIndex {
            guard lightIdx >= 0, lightIdx < lightToNode.count else { return nil }

            let index = UInt32(array.count)
            // placeholder
            array.append(GPU_LightBVHNode())

            let leftChildIndex = UInt32(lightIdx)
            let rightChildIndex: UInt32 = 0
            let isLeaf: UInt32 = 1
            lightToNode[lightIdx] = index

            let minAndLeft = simd_float4(node.bounds.min.x, node.bounds.min.y, node.bounds.min.z, Float(bitPattern: leftChildIndex))
            let maxAndRight = simd_float4(node.bounds.max.x, node.bounds.max.y, node.bounds.max.z, Float(bitPattern: rightChildIndex))
            let coneAndLeaf = simd_float4(node.cone.axis.x, node.cone.axis.y, node.cone.axis.z, Float(bitPattern: isLeaf))
            let fluxAndAngles = simd_float4(node.flux, node.cone.cosTheta, node.cone.cosThetaW, Float(bitPattern: parentIndex))

            array[Int(index)] = GPU_LightBVHNode(boundsMinAndLeft: minAndLeft,
                                                 boundsMaxAndRight: maxAndRight,
                                                 coneAxisAndLeaf: coneAndLeaf,
                                                 fluxAndAngles: fluxAndAngles)

            return index
        }

        guard let left = node.left, let right = node.right else {
            if let child = node.left ?? node.right {
                return flatten(node: child, into: &array, parentIndex: parentIndex, lightToNode: &lightToNode)
            }
            return nil
        }

        let index = UInt32(array.count)
        // placeholder
        array.append(GPU_LightBVHNode())

        guard let leftChildIndex = flatten(node: left, into: &array, parentIndex: index, lightToNode: &lightToNode),
              let rightChildIndex = flatten(node: right, into: &array, parentIndex: index, lightToNode: &lightToNode) else {
            array.removeSubrange(Int(index)..<array.count)
            return nil
        }

        let minAndLeft = simd_float4(node.bounds.min.x, node.bounds.min.y, node.bounds.min.z, Float(bitPattern: leftChildIndex))
        let maxAndRight = simd_float4(node.bounds.max.x, node.bounds.max.y, node.bounds.max.z, Float(bitPattern: rightChildIndex))
        let coneAndLeaf = simd_float4(node.cone.axis.x, node.cone.axis.y, node.cone.axis.z, Float(bitPattern: UInt32(0)))
        let fluxAndAngles = simd_float4(node.flux, node.cone.cosTheta, node.cone.cosThetaW, Float(bitPattern: parentIndex))

        array[Int(index)] = GPU_LightBVHNode(boundsMinAndLeft: minAndLeft,
                                             boundsMaxAndRight: maxAndRight,
                                             coneAxisAndLeaf: coneAndLeaf,
                                             fluxAndAngles: fluxAndAngles)
        
        return index
    }
}
