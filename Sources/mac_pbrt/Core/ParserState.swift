import Foundation
import simd

public class GraphicsState {
    public var currentTransform: Transform
    public var currentMaterial: String
    public var currentAreaLight: [String: Any]?
    public var currentInsideMedium: String
    public var currentOutsideMedium: String
    public var reverseOrientation: Bool
    
    public init() {
        self.currentTransform = Transform()
        self.currentMaterial = "matte" // Default
        self.currentAreaLight = nil
        self.currentInsideMedium = ""
        self.currentOutsideMedium = ""
        self.reverseOrientation = false
    }
    
    public init(copy: GraphicsState) {
        self.currentTransform = copy.currentTransform
        self.currentMaterial = copy.currentMaterial
        self.currentAreaLight = copy.currentAreaLight
        self.currentInsideMedium = copy.currentInsideMedium
        self.currentOutsideMedium = copy.currentOutsideMedium
        self.reverseOrientation = copy.reverseOrientation
    }
}

public class ParserState {
    public var graphicsState: GraphicsState
    public var transformStack: [Transform]
    public var graphicsStateStack: [GraphicsState]
    
    // Global rendering settings accumulated during parsing
    public var cameraType: String = "perspective"
    public var cameraTransform: Transform = Transform()
    public var cameraMediumName: String = ""
    public var sphericalMapping: String = "equalarea"
    public var namedCoordinateSystems: [String: Transform] = ["world": Transform()]
    public var shutterOpen: Float = 0.0
    public var shutterClose: Float = 1.0
    public var fov: Float = 90.0
    public var lensRadius: Float = 0.0
    public var focalDistance: Float = 1e6  // essentially infinity = pinhole default
    public var screenWindow: Bounds3f?
    public var filmResolution: (x: Int, y: Int) = (400, 300)
    public var filmSettings: FilmSettings = FilmSettings()
    public var filmSensorSettings: FilmSensorSettings = FilmSensorSettings()
    public var filmCropWindow: FilmCropWindow = .full
    public var lookAt: (eye: Point3f, look: Point3f, up: Vector3f) = (Point3f(0, 0, 0), Point3f(0, 0, 1), Vector3f(0, 1, 0))
    
    public init() {
        self.graphicsState = GraphicsState()
        self.transformStack = []
        self.graphicsStateStack = []
    }
    
    // MARK: - State Management
    
    public func attributeBegin() {
        graphicsStateStack.append(GraphicsState(copy: graphicsState))
    }
    
    public func attributeEnd() {
        if let popped = graphicsStateStack.popLast() {
            graphicsState = popped
        } else {
            print("Warning: Unmatched AttributeEnd")
        }
    }
    
    public func transformBegin() {
        transformStack.append(graphicsState.currentTransform)
    }
    
    public func transformEnd() {
        if let popped = transformStack.popLast() {
            graphicsState.currentTransform = popped
        } else {
            print("Warning: Unmatched TransformEnd")
        }
    }
    
    // MARK: - Transform Operations
    
    public func concatTransform(_ t: Transform) {
        graphicsState.currentTransform = graphicsState.currentTransform * t
    }
    
    public func translate(dx: Float, dy: Float, dz: Float) {
        concatTransform(Transform.translate(Vector3f(dx, dy, dz)))
    }
    
    public func scale(sx: Float, sy: Float, sz: Float) {
        concatTransform(Transform.scale(sx, sy, sz))
    }
    
    public func rotate(angle: Float, ax: Float, ay: Float, az: Float) {
        concatTransform(Transform.rotate(angle, axis: Vector3f(ax, ay, az)))
    }
}
