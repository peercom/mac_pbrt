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
        if let lib = try? device.makeDefaultLibrary(bundle: Bundle.module) {
            self.library = lib
        } else if let url = Bundle.module.url(forResource: "default", withExtension: "metallib"),
                  let lib = try? device.makeLibrary(URL: url) {
            self.library = lib
        } else if let lib = try? device.makeLibrary(filepath: "default.metallib") {
            self.library = lib
        } else {
            self.library = device.makeDefaultLibrary()
        }
        #else
        if let lib = device.makeDefaultLibrary() {
            self.library = lib
        } else if let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
                  let lib = try? device.makeLibrary(URL: url) {
            self.library = lib
        } else if let lib = try? device.makeLibrary(filepath: "default.metallib") {
            self.library = lib
        } else {
            self.library = nil
        }
        #endif
    }
    
    public func makeComputePipelineState(functionName: String) -> MTLComputePipelineState? {
        guard let library = library else {
            fatalError("Metal Error: Library is nil.")
        }
        guard let function = library.makeFunction(name: functionName) else {
            let available = library.functionNames.sorted().joined(separator: ", ")
            fatalError("Metal Error: Function \(functionName) not found in library. Available: [\(available)]")
        }
        do {
            return try device.makeComputePipelineState(function: function)
        } catch {
            fatalError("Metal Error compiling pipeline \(functionName): \(error)")
        }
    }
}
