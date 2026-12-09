import Metal
import Foundation

public final class MetalContext: Sendable {
    private final class SharedStorage: @unchecked Sendable {
        private let lock = NSLock()
        private var context: MetalContext?

        func get(makeContext: () throws -> MetalContext) throws -> MetalContext {
            lock.lock()
            defer { lock.unlock() }

            if let context {
                return context
            }

            let context = try makeContext()
            self.context = context
            return context
        }
    }

    public enum Error: LocalizedError {
        case unsupportedGPU
        case commandQueueUnavailable
        case libraryUnavailable
        case functionNotFound(name: String, available: String)
        case pipelineCompileFailed(name: String, underlying: Swift.Error)

        public var errorDescription: String? {
            switch self {
            case .unsupportedGPU:
                return "A compatible GPU is required."
            case .commandQueueUnavailable:
                return "Failed to create Metal command queue."
            case .libraryUnavailable:
                return "Failed to load Metal shader library."
            case .functionNotFound(let name, _):
                return "Missing required GPU shader function: \(name)."
            case .pipelineCompileFailed(let name, let underlying):
                return "Failed to compile GPU shader pipeline (\(name)): \(underlying.localizedDescription)"
            }
        }
    }

    private static let sharedStorage = SharedStorage()

    public static func shared() throws -> MetalContext {
        try sharedStorage.get {
            try MetalContext()
        }
    }

    public static func makeForTesting() throws -> MetalContext {
        try MetalContext()
    }
    
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let library: MTLLibrary
    
    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw Error.unsupportedGPU
        }
        self.device = device
        guard let queue = device.makeCommandQueue() else {
            throw Error.commandQueueUnavailable
        }
        self.commandQueue = queue
        
        // Try to load the default library. The explicit override is used by
        // parity/fixture harnesses that compile a fresh temporary metallib.
        let loadedLibrary: MTLLibrary?
        if let overridePath = ProcessInfo.processInfo.environment["RAYLOOM_METALLIB_PATH"],
           !overridePath.isEmpty,
           let lib = try? device.makeLibrary(URL: URL(fileURLWithPath: overridePath)) {
            loadedLibrary = lib
        } else {
        #if SWIFT_PACKAGE
            if let lib = try? device.makeDefaultLibrary(bundle: Bundle.module) {
                loadedLibrary = lib
            } else if let url = Bundle.module.url(forResource: "default", withExtension: "metallib"),
                      let lib = try? device.makeLibrary(URL: url) {
                loadedLibrary = lib
            } else if let lib = try? device.makeLibrary(URL: URL(fileURLWithPath: "default.metallib")) {
                loadedLibrary = lib
            } else {
                loadedLibrary = device.makeDefaultLibrary()
            }
        #else
            if let lib = device.makeDefaultLibrary() {
                loadedLibrary = lib
            } else if let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
                      let lib = try? device.makeLibrary(URL: url) {
                loadedLibrary = lib
            } else if let lib = try? device.makeLibrary(URL: URL(fileURLWithPath: "default.metallib")) {
                loadedLibrary = lib
            } else {
                loadedLibrary = nil
            }
        #endif
        }

        guard let loadedLibrary else {
            throw Error.libraryUnavailable
        }
        self.library = loadedLibrary
    }
    
    public func makeComputePipelineState(functionName: String, constants: MTLFunctionConstantValues? = nil) throws -> MTLComputePipelineState {
        do {
            // Kernels using optional function constants must be specialized even
            // when the caller uses all shader defaults.
            let function = try library.makeFunction(name: functionName,
                                                    constantValues: constants ?? MTLFunctionConstantValues())
            return try device.makeComputePipelineState(function: function)
        } catch {
            if !library.functionNames.contains(functionName) {
                let available = library.functionNames.sorted().joined(separator: ", ")
                throw Error.functionNotFound(name: functionName, available: available)
            }
            throw Error.pipelineCompileFailed(name: functionName, underlying: error)
        }
    }
}

extension MTLCommandBuffer {
    func executionFailureAfterWaiting() -> WavefrontIntegrator.RenderSetupFailure? {
        waitUntilCompleted()
        return MetalContext.executionFailure(status: status, error: error)
    }
}

extension MetalContext {
    static func executionFailure(status: MTLCommandBufferStatus, error: Swift.Error?) -> WavefrontIntegrator.RenderSetupFailure? {
        guard status != .completed else { return nil }
        return .gpuExecution(error?.localizedDescription ?? "Command ended with status \(status.rawValue)")
    }
}
