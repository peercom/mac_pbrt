import Metal
import Foundation

public final class MetalContext: Sendable {
    public static let shared = MetalContext()
    
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let library: MTLLibrary?
    
    private init() {
        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalError("Metal is not supported on this device")
        }
        self.device = device
        self.commandQueue = device.makeCommandQueue()!
        
        // Try to load the default library
        #if SWIFT_PACKAGE
        self.library = try? device.makeDefaultLibrary(bundle: Bundle.module)
        #else
        self.library = device.makeDefaultLibrary()
        #endif
    }
    
    public func makeComputePipelineState(functionName: String) -> MTLComputePipelineState? {
        guard let library = library else {
            fatalError("Metal Error: Library is nil.")
        }
        guard let function = library.makeFunction(name: functionName) else {
            fatalError("Metal Error: Function \(functionName) not found in library.")
        }
        do {
            return try device.makeComputePipelineState(function: function)
        } catch {
            fatalError("Metal Error compiling pipeline \(functionName): \(error)")
        }
    }
}
