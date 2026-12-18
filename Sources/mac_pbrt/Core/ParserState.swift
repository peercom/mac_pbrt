import Foundation
import simd

public class GraphicsState {
    public enum ActiveTransformBits {
        public static let start: UInt8 = 1
        public static let end: UInt8 = 2
        public static let all: UInt8 = start | end
    }

    public var currentTransform: Transform
    public var startTransform: Transform
    public var endTransform: Transform
    public var activeTransformBits: UInt8
    public var currentMaterial: String
    public var currentAreaLight: [String: Any]?
    public var currentInsideMedium: String
    public var currentOutsideMedium: String
    public var reverseOrientation: Bool
    public var colorSpaceName: String
    public var shapeAttributes: [String: Any]
    public var lightAttributes: [String: Any]
    public var materialAttributes: [String: Any]
    public var mediumAttributes: [String: Any]
    public var textureAttributes: [String: Any]
    
    public init() {
        let identity = Transform()
        self.currentTransform = identity
        self.startTransform = identity
        self.endTransform = identity
        self.activeTransformBits = ActiveTransformBits.all
        self.currentMaterial = "matte" // Default
        self.currentAreaLight = nil
        self.currentInsideMedium = ""
        self.currentOutsideMedium = ""
        self.reverseOrientation = false
        self.colorSpaceName = "srgb"
        self.shapeAttributes = [:]
        self.lightAttributes = [:]
        self.materialAttributes = [:]
        self.mediumAttributes = [:]
        self.textureAttributes = [:]
    }
    
    public init(copy: GraphicsState) {
        self.currentTransform = copy.currentTransform
        self.startTransform = copy.startTransform
        self.endTransform = copy.endTransform
        self.activeTransformBits = copy.activeTransformBits
        self.currentMaterial = copy.currentMaterial
        self.currentAreaLight = copy.currentAreaLight
        self.currentInsideMedium = copy.currentInsideMedium
        self.currentOutsideMedium = copy.currentOutsideMedium
        self.reverseOrientation = copy.reverseOrientation
        self.colorSpaceName = copy.colorSpaceName
        self.shapeAttributes = copy.shapeAttributes
        self.lightAttributes = copy.lightAttributes
        self.materialAttributes = copy.materialAttributes
        self.mediumAttributes = copy.mediumAttributes
        self.textureAttributes = copy.textureAttributes
    }

    public func addAttributes(target: String, params: [String: Any]) {
        switch target.lowercased() {
        case "shape":
            shapeAttributes.merge(params) { _, new in new }
        case "light":
            lightAttributes.merge(params) { _, new in new }
        case "material":
            materialAttributes.merge(params) { _, new in new }
        case "medium":
            mediumAttributes.merge(params) { _, new in new }
        case "texture":
            textureAttributes.merge(params) { _, new in new }
        default:
            DiagnosticsLogger().log("Warning: Unknown Attribute target '\(target)'")
        }
    }

    public func params(_ params: [String: Any], with attributes: [String: Any]) -> [String: Any] {
        guard !attributes.isEmpty else { return params }
        var merged = attributes
        merged.merge(params) { _, directiveValue in directiveValue }
        return merged
    }
}

public class ParserState {
    public var graphicsState: GraphicsState
    public var transformStack: [GraphicsState]
    public var graphicsStateStack: [GraphicsState]
    
    // Global rendering settings accumulated during parsing
    public var cameraType: String = "perspective"
    public var cameraTransform: Transform = Transform()
    public var cameraMediumName: String = ""
    public var sphericalMapping: String = "equalarea"
    public var namedCoordinateSystems: [String: Transform] = ["world": Transform()]
    public var shutterOpen: Float = 0.0
    public var shutterClose: Float = 1.0
    /// pbrt-v4 TransformTimes: the times of the start and end transforms. They do not
    /// change the camera's shutter.
    public var transformStartTime: Float = 0.0
    public var transformEndTime: Float = 1.0
    /// Directives already warned about for using an animated transform.
    public var animatedTransformWarnings: Set<String> = []

    /// True when the start and end transforms differ, i.e. the scene asks for motion.
    public var hasAnimatedTransform: Bool {
        let a = graphicsState.startTransform.m.m
        let b = graphicsState.endTransform.m.m
        for row in 0..<4 {
            for column in 0..<4 where abs(a[row][column] - b[row][column]) > 1e-6 * max(1, abs(a[row][column])) {
                return true
            }
        }
        return false
    }
    public var fov: Float = 90.0
    public var lensRadius: Float = 0.0
    public var focalDistance: Float = 1e6  // essentially infinity = pinhole default
    public var realisticFallbackFocalLengthMM: Float?
    public var realisticLensFileURL: URL?
    public var realisticApertureDiameterMM: Float = 1.0
    /// The realistic camera's diaphragm shape ("aperture"); nil for a round one.
    public var realisticAperture: RealisticCamera.ApertureImage?
    public var realisticFocusDistance: Float = 10.0
    public var screenWindow: Bounds3f?
    public var frameAspectRatio: Float?
    public var filmResolution: (x: Int, y: Int) = (1280, 720)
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
            DiagnosticsLogger().log("Warning: Unmatched AttributeEnd")
        }
    }
    
    public func transformBegin() {
        transformStack.append(GraphicsState(copy: graphicsState))
    }
    
    public func transformEnd() {
        if let popped = transformStack.popLast() {
            graphicsState.currentTransform = popped.currentTransform
            graphicsState.startTransform = popped.startTransform
            graphicsState.endTransform = popped.endTransform
            graphicsState.activeTransformBits = popped.activeTransformBits
        } else {
            DiagnosticsLogger().log("Warning: Unmatched TransformEnd")
        }
    }
    
    // MARK: - Transform Operations

    public func setActiveTransform(_ name: String) {
        switch name.lowercased() {
        case "starttime", "start":
            graphicsState.activeTransformBits = GraphicsState.ActiveTransformBits.start
            graphicsState.currentTransform = graphicsState.startTransform
        case "endtime", "end":
            graphicsState.activeTransformBits = GraphicsState.ActiveTransformBits.end
            graphicsState.currentTransform = graphicsState.endTransform
        case "all":
            graphicsState.activeTransformBits = GraphicsState.ActiveTransformBits.all
            graphicsState.currentTransform = graphicsState.startTransform
        default:
            DiagnosticsLogger().log("Warning: Unknown ActiveTransform '\(name)'")
        }
    }

    public func resetTransform() {
        setTransform(Transform())
    }

    public func setTransform(_ t: Transform) {
        if graphicsState.activeTransformBits & GraphicsState.ActiveTransformBits.start != 0 {
            graphicsState.startTransform = t
            graphicsState.currentTransform = t
        }
        if graphicsState.activeTransformBits & GraphicsState.ActiveTransformBits.end != 0 {
            graphicsState.endTransform = t
            if graphicsState.activeTransformBits & GraphicsState.ActiveTransformBits.start == 0 {
                graphicsState.currentTransform = t
            }
        }
    }
    
    public func concatTransform(_ t: Transform) {
        if graphicsState.activeTransformBits & GraphicsState.ActiveTransformBits.start != 0 {
            graphicsState.startTransform = graphicsState.startTransform * t
            graphicsState.currentTransform = graphicsState.startTransform
        }
        if graphicsState.activeTransformBits & GraphicsState.ActiveTransformBits.end != 0 {
            graphicsState.endTransform = graphicsState.endTransform * t
            if graphicsState.activeTransformBits & GraphicsState.ActiveTransformBits.start == 0 {
                graphicsState.currentTransform = graphicsState.endTransform
            }
        }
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
