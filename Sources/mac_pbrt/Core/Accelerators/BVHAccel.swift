import Foundation

public enum SplitMethod {
    case equalCounts
}

private struct BVHPrimitiveInfo {
    var primitiveNumber: Int
    var bounds: Bounds3f
    var centroid: Point3f

    init(primitiveNumber: Int, bounds: Bounds3f) {
        self.primitiveNumber = primitiveNumber
        self.bounds = bounds
        self.centroid = Point3f(
            (bounds.pMin.x + bounds.pMax.x) * 0.5,
            (bounds.pMin.y + bounds.pMax.y) * 0.5,
            (bounds.pMin.z + bounds.pMax.z) * 0.5
        )
    }
}

private class BVHBuildNode {
    var bounds: Bounds3f
    var children: [BVHBuildNode?] = [nil, nil]
    var splitAxis: Int = 0
    var firstPrimOffset: Int = 0
    var nPrimitives: Int = 0
    
    init() {
        self.bounds = Bounds3f()
    }
    
    func initLeaf(first: Int, n: Int, b: Bounds3f) {
        self.firstPrimOffset = first
        self.nPrimitives = n
        self.bounds = b
        self.children = [nil, nil]
    }
    
    func initInterior(axis: Int, c0: BVHBuildNode, c1: BVHBuildNode) {
        self.children = [c0, c1]
        self.bounds = c0.bounds.union(c1.bounds)
        self.splitAxis = axis
        self.nPrimitives = 0
    }
}

private struct LinearBVHNode {
    var bounds: Bounds3f
    var primitivesOffset: Int // Or secondChildOffset if nPrimitives == 0
    var nPrimitives: UInt16
    var axis: UInt8
    var pad: UInt8 = 0
    
    init() {
        self.bounds = Bounds3f()
        self.primitivesOffset = 0
        self.nPrimitives = 0
        self.axis = 0
    }
}

public class BVHAccel: Primitive {
    public var primitives: [Primitive]
    private let maxPrimsInNode: Int
    private let splitMethod: SplitMethod
    private var nodes: [LinearBVHNode] = []
    
    public init(primitives: [Primitive], maxPrimsInNode: Int = 255, splitMethod: SplitMethod = .equalCounts) {
        self.maxPrimsInNode = min(255, maxPrimsInNode)
        self.splitMethod = splitMethod
        self.primitives = []
        
        let tempPrimitives = primitives
        
        if tempPrimitives.isEmpty {
            self.primitives = []
            return
        }
        
        print("BVHAccel initialized with \(tempPrimitives.count) primitives. First type is: \(type(of: tempPrimitives[0]))")
        
        var primitiveInfo = [BVHPrimitiveInfo]()
        primitiveInfo.reserveCapacity(tempPrimitives.count)
        
        for i in 0..<tempPrimitives.count {
            let b = tempPrimitives[i].bounds()
            if b.pMin.x > 1e10 || b.pMin.y > 1e10 || b.pMin.z > 1e10 || b.pMax.x > 1e10 || b.pMax.y > 1e10 || b.pMax.z > 1e10 ||
               b.pMin.x < -1e10 || b.pMin.y < -1e10 || b.pMin.z < -1e10 || b.pMax.x < -1e10 || b.pMax.y < -1e10 || b.pMax.z < -1e10 ||
               b.pMin.x.isNaN || b.pMax.x.isNaN {
                print("WARNING: Primitive \(i) has invalid bounds: \(b)")
            }
            primitiveInfo.append(BVHPrimitiveInfo(primitiveNumber: i, bounds: b))
        }
        
        var orderedPrims = [Primitive]()
        orderedPrims.reserveCapacity(tempPrimitives.count)
        
        var totalNodes = 0
        let root = recursiveBuild(primitiveInfo: &primitiveInfo, start: 0, end: tempPrimitives.count, totalNodes: &totalNodes, orderedPrims: &orderedPrims, primitives: tempPrimitives)
        
        self.primitives = orderedPrims
        
        self.nodes = [LinearBVHNode](repeating: LinearBVHNode(), count: totalNodes)
        var offset = 0
        _ = flattenBVHTree(node: root, offset: &offset)
    }
    
    public func bounds() -> Bounds3f {
        return nodes.isEmpty ? Bounds3f() : nodes[0].bounds
    }
    
    public func intersect(ray: Ray) -> (tHit: Float, si: SurfaceInteraction)? {
        if nodes.isEmpty { return nil }
        
        var interaction: (tHit: Float, si: SurfaceInteraction)? = nil
        var currentRay = ray // Mutable copy to track tMax cull distance
        
        let invDir = Vector3f(1.0 / currentRay.d.x, 1.0 / currentRay.d.y, 1.0 / currentRay.d.z)
        let dirIsNeg = [invDir.x < 0 ? 1 : 0, invDir.y < 0 ? 1 : 0, invDir.z < 0 ? 1 : 0]
        
        var nodesToVisit = [Int](repeating: 0, count: 64)
        var toVisitOffset = 0
        var currentNodeIndex = 0
        
        while true {
            let node = nodes[currentNodeIndex]
            
            // Debug the traversal logic for the center ray
            if Int(currentRay.d.x * 1000) == -250 {
                let hitBounds = node.bounds.intersectP(ray: currentRay, invDir: invDir, dirIsNeg: dirIsNeg)
                print("Visit Node \(currentNodeIndex) [\(node.nPrimitives) prims] - Hit Bounds? \(hitBounds) - Ray tMax=\(currentRay.tMax)")
            }

            if node.bounds.intersectP(ray: currentRay, invDir: invDir, dirIsNeg: dirIsNeg) {
                if node.nPrimitives > 0 {
                    // Intersect ray with primitives in leaf BVH node
                    for i in 0..<Int(node.nPrimitives) {
                        if let isect = primitives[node.primitivesOffset + i].intersect(ray: currentRay) {
                            if Int(currentRay.d.x * 1000) == -250 {
                                print("  -> Leaf triangle hit! tHit=\(isect.tHit), tMax=\(currentRay.tMax)")
                            }
                            if isect.tHit < currentRay.tMax {
                                currentRay.tMax = isect.tHit
                                interaction = isect
                            }
                        }
                    }
                    if toVisitOffset == 0 { break }
                    toVisitOffset -= 1
                    currentNodeIndex = nodesToVisit[toVisitOffset]
                } else {
                    // Put far BVH node on nodesToVisit stack, advance to near node
                    if dirIsNeg[Int(node.axis)] == 1 {
                        nodesToVisit[toVisitOffset] = currentNodeIndex + 1
                        toVisitOffset += 1
                        currentNodeIndex = node.primitivesOffset
                    } else {
                        nodesToVisit[toVisitOffset] = node.primitivesOffset
                        toVisitOffset += 1
                        currentNodeIndex = currentNodeIndex + 1
                    }
                }
            } else {
                if toVisitOffset == 0 { break }
                toVisitOffset -= 1
                currentNodeIndex = nodesToVisit[toVisitOffset]
            }
        }
        
        return interaction
    }
    
    private func recursiveBuild(primitiveInfo: inout [BVHPrimitiveInfo], start: Int, end: Int, totalNodes: inout Int, orderedPrims: inout [Primitive], primitives: [Primitive]) -> BVHBuildNode {
        let node = BVHBuildNode()
        totalNodes += 1
        
        var bounds = Bounds3f()
        for i in start..<end {
            bounds = bounds.union(primitiveInfo[i].bounds)
        }
        
        let nPrimitives = end - start
        if nPrimitives == 1 {
            let firstPrimOffset = orderedPrims.count
            for i in start..<end {
                let primNum = primitiveInfo[i].primitiveNumber
                orderedPrims.append(primitives[primNum])
            }
            node.initLeaf(first: firstPrimOffset, n: nPrimitives, b: bounds)
            return node
        } else {
            var centroidBounds = Bounds3f()
            for i in start..<end {
                centroidBounds = centroidBounds.union(primitiveInfo[i].centroid)
            }
            let dim = centroidBounds.maximumExtent()
            
            var mid = (start + end) / 2
            if centroidBounds.pMax.toSIMD3()[dim] == centroidBounds.pMin.toSIMD3()[dim] {
                // All centroids are the same, create leaf
                let firstPrimOffset = orderedPrims.count
                for i in start..<end {
                    let primNum = primitiveInfo[i].primitiveNumber
                    orderedPrims.append(primitives[primNum])
                }
                node.initLeaf(first: firstPrimOffset, n: nPrimitives, b: bounds)
                return node
            } else {
                // Partition primitives using EqualCounts
                mid = (start + end) / 2
                primitiveInfo[start..<end].sort(by: { (p1: BVHPrimitiveInfo, p2: BVHPrimitiveInfo) -> Bool in
                    p1.centroid.toSIMD3()[dim] < p2.centroid.toSIMD3()[dim]
                })
                
                node.initInterior(axis: dim,
                                  c0: recursiveBuild(primitiveInfo: &primitiveInfo, start: start, end: mid, totalNodes: &totalNodes, orderedPrims: &orderedPrims, primitives: primitives),
                                  c1: recursiveBuild(primitiveInfo: &primitiveInfo, start: mid, end: end, totalNodes: &totalNodes, orderedPrims: &orderedPrims, primitives: primitives))
            }
        }
        return node
    }
    
    private func flattenBVHTree(node: BVHBuildNode?, offset: inout Int) -> Int {
        guard let node = node else { return 0 }
        let myOffset = offset
        offset += 1
        
        nodes[myOffset].bounds = node.bounds
        
        if node.nPrimitives > 0 {
            nodes[myOffset].primitivesOffset = node.firstPrimOffset
            nodes[myOffset].nPrimitives = UInt16(node.nPrimitives)
        } else {
            nodes[myOffset].axis = UInt8(node.splitAxis)
            nodes[myOffset].nPrimitives = 0
            _ = flattenBVHTree(node: node.children[0], offset: &offset)
            nodes[myOffset].primitivesOffset = flattenBVHTree(node: node.children[1], offset: &offset)
        }
        
        return myOffset
    }
}
