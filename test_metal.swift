import Metal

let device = MTLCreateSystemDefaultDevice()!
let commandQueue = device.makeCommandQueue()!

// 1. Create a dummy PAS
let vertices: [Float] = [0, 0, 0, 1, 0, 0, 0, 1, 0]
let vBuf = device.makeBuffer(bytes: vertices, length: vertices.count * 4, options: .storageModeShared)!
let indices: [UInt32] = [0, 1, 2]
let iBuf = device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared)!

let geoDesc = MTLAccelerationStructureTriangleGeometryDescriptor()
geoDesc.vertexBuffer = vBuf
geoDesc.vertexStride = 12
geoDesc.indexBuffer = iBuf
geoDesc.indexType = .uint32
geoDesc.triangleCount = 1

let pasDesc = MTLPrimitiveAccelerationStructureDescriptor()
pasDesc.geometryDescriptors = [geoDesc]
let sizes = device.accelerationStructureSizes(descriptor: pasDesc)
let pas = device.makeAccelerationStructure(size: sizes.accelerationStructureSize)!
let scratch = device.makeBuffer(length: sizes.buildScratchBufferSize, options: .storageModePrivate)!

let cb = commandQueue.makeCommandBuffer()!
let enc = cb.makeAccelerationStructureCommandEncoder()!
enc.build(accelerationStructure: pas, descriptor: pasDesc, scratchBuffer: scratch, scratchBufferOffset: 0)
enc.endEncoding()
cb.commit()
cb.waitUntilCompleted()

// 2. Test UserID Instance Descriptor
var instances: [MTLAccelerationStructureUserIDInstanceDescriptor] = []

var inst1 = MTLAccelerationStructureUserIDInstanceDescriptor()
inst1.accelerationStructureIndex = 0
inst1.options = .opaque
inst1.mask = 0xFF
inst1.userID = 42

var m10 = MTLPackedFloat3(); m10.x = 1; m10.y = 0; m10.z = 0
var m11 = MTLPackedFloat3(); m11.x = 0; m11.y = 1; m11.z = 0
var m12 = MTLPackedFloat3(); m12.x = 0; m12.y = 0; m12.z = 1
var m13 = MTLPackedFloat3(); m13.x = 0; m13.y = 0; m13.z = 0
inst1.transformationMatrix = MTLPackedFloat4x3(columns: (m10, m11, m12, m13))
instances.append(inst1)

var inst2 = MTLAccelerationStructureUserIDInstanceDescriptor()
inst2.accelerationStructureIndex = 0
inst2.options = .opaque
inst2.mask = 0xFF
inst2.userID = 99

var m20 = MTLPackedFloat3(); m20.x = 1; m20.y = 0; m20.z = 0
var m21 = MTLPackedFloat3(); m21.x = 0; m21.y = 1; m21.z = 0
var m22 = MTLPackedFloat3(); m22.x = 0; m22.y = 0; m22.z = 1
var m23 = MTLPackedFloat3(); m23.x = 0; m23.y = 0; m23.z = 0
inst2.transformationMatrix = MTLPackedFloat4x3(columns: (m20, m21, m22, m23))
instances.append(inst2)

let instBuf = device.makeBuffer(bytes: instances, length: instances.count * MemoryLayout<MTLAccelerationStructureUserIDInstanceDescriptor>.stride, options: .storageModeShared)!

let iasDesc = MTLInstanceAccelerationStructureDescriptor()
iasDesc.instancedAccelerationStructures = [pas]
iasDesc.instanceCount = 2
iasDesc.instanceDescriptorBuffer = instBuf
iasDesc.instanceDescriptorType = .userID

let iasSizes = device.accelerationStructureSizes(descriptor: iasDesc)
let ias = device.makeAccelerationStructure(size: iasSizes.accelerationStructureSize)!
let iasScratch = device.makeBuffer(length: iasSizes.buildScratchBufferSize, options: .storageModePrivate)!

let iasCb = commandQueue.makeCommandBuffer()!
let iasEnc = iasCb.makeAccelerationStructureCommandEncoder()!
iasEnc.build(accelerationStructure: ias, descriptor: iasDesc, scratchBuffer: iasScratch, scratchBufferOffset: 0)
iasEnc.endEncoding()
iasCb.commit()
iasCb.waitUntilCompleted()

print("Successfully Built IAS with .userID types.")
