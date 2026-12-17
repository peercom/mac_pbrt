import Metal
import Foundation

public class MetalAccelerationStructureBuilder {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    
    public init(device: MTLDevice, commandQueue: MTLCommandQueue) {
        self.device = device
        self.commandQueue = commandQueue
    }
    
    public func buildPrimitiveAccelerationStructure(mesh: TriangleMesh) -> (accel: MTLAccelerationStructure, vBuf: MTLBuffer, iBuf: MTLBuffer)? {
        guard mesh.nTriangles > 0,
              !mesh.p.isEmpty,
              mesh.vertexIndices.count >= mesh.nTriangles * 3,
              mesh.vertexIndices.allSatisfy({ mesh.p.indices.contains($0) }) else {
            return nil
        }

        // 1. Create Vertex and Index Buffers
        let vertexSize = MemoryLayout<Point3f>.stride
        guard let vertexBuffer = device.makeBuffer(bytes: mesh.p,
                                                   length: mesh.p.count * vertexSize,
                                                   options: .storageModeShared) else {
            return nil
        }
        
        let indexSize = MemoryLayout<UInt32>.stride
        let uint32Indices = mesh.vertexIndices.map { UInt32($0) }
        guard let indexBuffer = device.makeBuffer(bytes: uint32Indices,
                                                  length: uint32Indices.count * indexSize,
                                                  options: .storageModeShared) else {
            return nil
        }
        
        // 2. Setup Geometry Descriptor
        let geometryDescriptor = MTLAccelerationStructureTriangleGeometryDescriptor()
        geometryDescriptor.vertexBuffer = vertexBuffer
        geometryDescriptor.vertexStride = vertexSize
        geometryDescriptor.indexBuffer = indexBuffer
        geometryDescriptor.indexType = .uint32
        geometryDescriptor.triangleCount = mesh.nTriangles
        
        // 3. Setup AS Descriptor
        let accelDescriptor = MTLPrimitiveAccelerationStructureDescriptor()
        accelDescriptor.geometryDescriptors = [geometryDescriptor]
        
        // 4. Calculate sizes and allocate
        let sizes = device.accelerationStructureSizes(descriptor: accelDescriptor)
        guard let accelerationStructure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize) else {
            return nil
        }
        
        guard let scratchBuffer = device.makeBuffer(length: sizes.buildScratchBufferSize, options: .storageModePrivate),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let commandEncoder = commandBuffer.makeAccelerationStructureCommandEncoder() else {
            return nil
        }
        
        // 5. Build AS on GPU
        commandEncoder.build(accelerationStructure: accelerationStructure, 
                             descriptor: accelDescriptor, 
                             scratchBuffer: scratchBuffer, 
                             scratchBufferOffset: 0)
        commandEncoder.endEncoding()
        commandBuffer.commit()
        guard commandBuffer.executionFailureAfterWaiting() == nil else { return nil }
        // Metal embeds triangle data in the AS. Callers need not retain these
        // build inputs after completion (WWDC20, Discover ray tracing with Metal).
        return (accelerationStructure, vertexBuffer, indexBuffer)
    }

    public func buildAnalyticAccelerationStructure(bounds: Bounds3f) -> (accel: MTLAccelerationStructure, boundsBuf: MTLBuffer)? {
        buildBoundingBoxAccelerationStructure(bounds: [bounds])
    }

    public func buildBoundingBoxAccelerationStructure(bounds: [Bounds3f]) -> (accel: MTLAccelerationStructure, boundsBuf: MTLBuffer)? {
        guard !bounds.isEmpty else { return nil }

        // 1. Create Bounding Box Buffer
        let boundsArray = bounds.map { b in
            MTLAxisAlignedBoundingBox(min: MTLPackedFloat3Make(b.pMin.x, b.pMin.y, b.pMin.z),
                                      max: MTLPackedFloat3Make(b.pMax.x, b.pMax.y, b.pMax.z))
        }
        
        guard let boundsBuffer = device.makeBuffer(bytes: boundsArray,
                                                   length: boundsArray.count * MemoryLayout<MTLAxisAlignedBoundingBox>.stride,
                                                   options: .storageModeShared) else {
            return nil
        }
        
        // 2. Setup Bounding Box Descriptor
        let geometryDescriptor = MTLAccelerationStructureBoundingBoxGeometryDescriptor()
        geometryDescriptor.boundingBoxBuffer = boundsBuffer
        geometryDescriptor.boundingBoxStride = MemoryLayout<MTLAxisAlignedBoundingBox>.stride
        geometryDescriptor.boundingBoxCount = boundsArray.count
        
        // 3. Setup AS Descriptor
        let accelDescriptor = MTLPrimitiveAccelerationStructureDescriptor()
        accelDescriptor.geometryDescriptors = [geometryDescriptor]
        
        // 4. Calculate sizes and allocate
        let sizes = device.accelerationStructureSizes(descriptor: accelDescriptor)
        guard let accelerationStructure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize) else {
            return nil
        }
        
        guard let scratchBuffer = device.makeBuffer(length: sizes.buildScratchBufferSize, options: .storageModePrivate),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let commandEncoder = commandBuffer.makeAccelerationStructureCommandEncoder() else {
            return nil
        }
        
        // 5. Build AS on GPU
        commandEncoder.build(accelerationStructure: accelerationStructure, 
                             descriptor: accelDescriptor, 
                             scratchBuffer: scratchBuffer, 
                             scratchBufferOffset: 0)
        commandEncoder.endEncoding()
        commandBuffer.commit()
        guard commandBuffer.executionFailureAfterWaiting() == nil else { return nil }
        
        return (accelerationStructure, boundsBuffer)
    }
    
    /// `opaque` is false for instances whose material has an alpha texture: only non-opaque
    /// triangles are offered to the shaders as candidates, where the alpha test runs.
    public func buildInstanceAccelerationStructure(instances: [(accel: MTLAccelerationStructure, transform: Transform, mask: UInt32, opaque: Bool)]) -> (ias: MTLAccelerationStructure, instanceBuffer: MTLBuffer)? {
        guard !instances.isEmpty else { return nil }

        var descriptors: [MTLAccelerationStructureUserIDInstanceDescriptor] = []
        
        for (index, instance) in instances.enumerated() {
            var descriptor = MTLAccelerationStructureUserIDInstanceDescriptor()
            descriptor.accelerationStructureIndex = UInt32(index)
            descriptor.options = instance.opaque ? .opaque : .nonOpaque
            descriptor.intersectionFunctionTableOffset = 0
            descriptor.mask = instance.mask
            descriptor.userID = UInt32(index)
            
            // Convert Transform to Metal matrix (row-major 4x3)
            let mat = instance.transform.m.m
            var col0 = MTLPackedFloat3(); col0.x = mat[0][0]; col0.y = mat[1][0]; col0.z = mat[2][0]
            var col1 = MTLPackedFloat3(); col1.x = mat[0][1]; col1.y = mat[1][1]; col1.z = mat[2][1]
            var col2 = MTLPackedFloat3(); col2.x = mat[0][2]; col2.y = mat[1][2]; col2.z = mat[2][2]
            var col3 = MTLPackedFloat3(); col3.x = mat[0][3]; col3.y = mat[1][3]; col3.z = mat[2][3]
            descriptor.transformationMatrix = MTLPackedFloat4x3(columns: (col0, col1, col2, col3))
            
            descriptors.append(descriptor)
        }
        
        guard let instanceBuffer = device.makeBuffer(bytes: descriptors,
                                                     length: descriptors.count * MemoryLayout<MTLAccelerationStructureUserIDInstanceDescriptor>.size,
                                                     options: .storageModeShared) else {
            return nil
        }
        
        // 2. Setup IAS Descriptor
        let iasDescriptor = MTLInstanceAccelerationStructureDescriptor()
        iasDescriptor.instanceDescriptorType = .userID
        iasDescriptor.instanceDescriptorBuffer = instanceBuffer
        iasDescriptor.instanceCount = descriptors.count
        iasDescriptor.instancedAccelerationStructures = instances.map { $0.accel }
        
        // 3. Calculate sizes and allocate
        let sizes = device.accelerationStructureSizes(descriptor: iasDescriptor)
        
        guard let accelerationStructure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize) else {
            return nil
        }
        
        guard let scratchBuffer = device.makeBuffer(length: sizes.buildScratchBufferSize, options: .storageModePrivate),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let commandEncoder = commandBuffer.makeAccelerationStructureCommandEncoder() else {
            return nil
        }
        
        // 4. Build IAS on GPU
        commandEncoder.build(accelerationStructure: accelerationStructure, 
                             descriptor: iasDescriptor, 
                             scratchBuffer: scratchBuffer, 
                             scratchBufferOffset: 0)
        commandEncoder.endEncoding()
        commandBuffer.commit()
        guard commandBuffer.executionFailureAfterWaiting() == nil else { return nil }
        
        return (accelerationStructure, instanceBuffer)
    }
}
