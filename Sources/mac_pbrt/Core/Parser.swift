import Foundation
import simd

// MARK: - Tokens

public enum PBRTToken: Equatable {
    case string(String)
    case number(Float)
    case leftBracket
    case rightBracket
    case unquotedString(String) // For types, names, etc before parsing semantics
}

// MARK: - Lexer

public class PBRTLexer {
    private let bytes: Data
    private var pos: Int = 0
    private var numberScratch: [CChar] = Array(repeating: 0, count: 64)
    /// Base URL for resolving Include directives with relative paths
    public let baseURL: URL?

    // ASCII byte constants — rbracketByte and quoteByte are public for parser peekByte() checks
    private static let space:    UInt8 = 0x20
    private static let tab:      UInt8 = 0x09
    private static let cr:       UInt8 = 0x0D
    private static let lf:       UInt8 = 0x0A
    private static let hash:     UInt8 = 0x23
    private static let quote:    UInt8 = 0x22
    private static let lbracket: UInt8 = 0x5B
    private static let rbracket: UInt8 = 0x5D
    private static let backslash:UInt8 = 0x5C
    private static let minus:    UInt8 = 0x2D
    private static let plus:     UInt8 = 0x2B
    private static let dot:      UInt8 = 0x2E
    private static let zero:     UInt8 = 0x30
    private static let nine:     UInt8 = 0x39
    private static let eUpper:   UInt8 = 0x45
    private static let eLower:   UInt8 = 0x65
    public  static let rbracketByte: UInt8 = 0x5D
    public  static let lbracketByte: UInt8 = 0x5B
    public  static let quoteByte:    UInt8 = 0x22

    public init(string: String) {
        self.bytes = Data(string.utf8)
        self.baseURL = nil
    }

    public init(contentsOf url: URL) throws {
        self.bytes = try loadDataFromPossiblyGzippedFile(url)
        self.baseURL = url
    }

    public func nextToken() -> PBRTToken? {
        skipWhitespaceAndComments()

        guard pos < bytes.count else { return nil }

        let b = bytes[pos]

        switch b {
        case PBRTLexer.lbracket:
            pos += 1
            return .leftBracket
        case PBRTLexer.rbracket:
            pos += 1
            return .rightBracket
        case PBRTLexer.quote:
            return .string(readString())
        default:
            if isNumberStart(b) {
                let saved = pos
                if let num = readNumber() {
                    return .number(num)
                }
                pos = saved
            }
            let str = readUnquoted()
            if !str.isEmpty {
                return .unquotedString(str)
            }

            // Skip unrecognized byte to avoid infinite loop
            pos += 1
            return nextToken()
        }
    }

    public func peekToken() -> PBRTToken? {
        let saved = pos
        let token = nextToken()
        pos = saved
        return token
    }

    /// Skip whitespace/comments and return the next byte without consuming it.
    /// Returns nil at EOF. Much faster than peekToken() for checking brackets.
    public func peekByte() -> UInt8? {
        let saved = pos
        skipWhitespaceAndComments()
        let result = pos < bytes.count ? bytes[pos] : nil
        pos = saved
        return result
    }

    @inline(__always)
    private func isWhitespace(_ b: UInt8) -> Bool {
        b == PBRTLexer.space || b == PBRTLexer.tab || b == PBRTLexer.cr || b == PBRTLexer.lf
    }

    private func skipWhitespaceAndComments() {
        while pos < bytes.count {
            let b = bytes[pos]
            if isWhitespace(b) {
                pos += 1
            } else if b == PBRTLexer.hash {
                // Skip comment to end of line
                pos += 1
                while pos < bytes.count && bytes[pos] != PBRTLexer.lf && bytes[pos] != PBRTLexer.cr {
                    pos += 1
                }
            } else {
                break
            }
        }
    }

    @inline(__always)
    private func isNumberStart(_ b: UInt8) -> Bool {
        (b >= PBRTLexer.zero && b <= PBRTLexer.nine) || b == PBRTLexer.minus || b == PBRTLexer.plus || b == PBRTLexer.dot
    }

    @inline(__always)
    private func isNumberByte(_ b: UInt8) -> Bool {
        (b >= PBRTLexer.zero && b <= PBRTLexer.nine) || b == PBRTLexer.minus || b == PBRTLexer.plus || b == PBRTLexer.dot || b == PBRTLexer.eLower || b == PBRTLexer.eUpper
    }

    private func readString() -> String {
        pos += 1 // Skip opening quote
        let start = pos
        // Fast path: scan for closing quote without escapes
        while pos < bytes.count {
            let b = bytes[pos]
            if b == PBRTLexer.quote {
                let result = String(bytes: bytes[start..<pos], encoding: .utf8) ?? ""
                pos += 1 // Skip closing quote
                return result
            }
            if b == PBRTLexer.backslash {
                // Slow path: build string with escape handling
                var resultBytes = Array(bytes[start..<pos])
                pos += 1
                if pos < bytes.count {
                    resultBytes.append(bytes[pos])
                    pos += 1
                }
                while pos < bytes.count {
                    let eb = bytes[pos]
                    if eb == PBRTLexer.quote {
                        pos += 1
                        return String(bytes: resultBytes, encoding: .utf8) ?? ""
                    }
                    if eb == PBRTLexer.backslash {
                        pos += 1
                        if pos < bytes.count {
                            resultBytes.append(bytes[pos])
                            pos += 1
                        }
                    } else {
                        resultBytes.append(eb)
                        pos += 1
                    }
                }
                return String(bytes: resultBytes, encoding: .utf8) ?? ""
            }
            pos += 1
        }
        return String(bytes: bytes[start..<pos], encoding: .utf8) ?? ""
    }

    private func readNumber() -> Float? {
        let start = pos
        while pos < bytes.count && isNumberByte(bytes[pos]) {
            pos += 1
        }
        let len = pos - start
        guard len > 0 else { return nil }
        if numberScratch.count < len + 1 {
            numberScratch = Array(repeating: 0, count: max(len + 1, numberScratch.count * 2))
        }
        for i in 0..<len {
            numberScratch[i] = CChar(bitPattern: bytes[start + i])
        }
        numberScratch[len] = 0

        var end: UnsafeMutablePointer<CChar>? = nil
        return numberScratch.withUnsafeMutableBufferPointer { buf -> Float? in
            guard let baseAddress = buf.baseAddress else { return nil }
            let result = strtof(baseAddress, &end)
            guard let endPtr = end, endPtr != baseAddress else { return nil }
            return result
        }
    }

    private func readUnquoted() -> String {
        let start = pos
        while pos < bytes.count {
            let b = bytes[pos]
            if isWhitespace(b) || b == PBRTLexer.lbracket || b == PBRTLexer.rbracket || b == PBRTLexer.quote || b == PBRTLexer.hash {
                break
            }
            pos += 1
        }
        guard pos > start else { return "" }
        return String(bytes: bytes[start..<pos], encoding: .utf8) ?? ""
    }
}

// MARK: - Parser

public class PBRTParser {
    public private(set) var hadParseError = false

    private static let directiveNames: Set<String> = [
        "Accelerator", "ActiveTransform", "AreaLightSource", "Attribute",
        "AttributeBegin", "AttributeEnd", "Camera", "ColorSpace",
        "ConcatTransform", "CoordinateSystem", "CoordSysTransform", "Film",
        "Filter", "Identity", "Import", "Include", "Integrator",
        "LightSource", "LookAt", "MakeNamedMaterial", "MakeNamedMedium",
        "Material", "MediumInterface", "NamedMaterial", "ObjectBegin",
        "ObjectEnd", "ObjectInstance", "Option", "PixelFilter",
        "ReverseOrientation", "Rotate", "Sampler", "Scale", "Shape",
        "SurfaceIntegrator", "Texture", "Transform", "TransformBegin",
        "TransformEnd", "TransformTimes", "Translate", "WorldBegin",
        "WorldEnd"
    ]

    private let lexer: PBRTLexer
    private var state: ParserState
    public private(set) var builder: SceneBuilder
    private let diagnostics = DiagnosticsLogger()
    
    private var inWorldBlock = false
    private let overrideResolution: (x: Int, y: Int)?
    
    /// Primary init — creates fresh state and builder
    public init(lexer: PBRTLexer, overrideResolution: (x: Int, y: Int)? = nil) {
        self.lexer = lexer
        self.overrideResolution = overrideResolution
        let st = ParserState()
        self.state = st
        self.builder = SceneBuilder(state: st)
        self.builder.baseURL = lexer.baseURL
    }
    
    /// Secondary init for Include — reuses existing state and builder
    public init(lexer: PBRTLexer, state: ParserState, builder: SceneBuilder) {
        self.lexer = lexer
        self.overrideResolution = nil
        self.state = state
        self.builder = builder
        self.inWorldBlock = true
    }

    private func spectrumFromNumericValues(_ values: [Float]) -> Spectrumf {
        Spectrumf.fromInterleavedSpectrum(values)
    }

    /// Returns (spectrum, photometricIntegral) where photometricIntegral = InnerProduct(Y_bar, BB_normalized).
    /// The photometric integral is computed for the peak-normalized (scale=1) blackbody, before the user's
    /// scale is applied — matching pbrt-v4's SpectrumToPhotometric(I) used in light normalization.
    private func blackbodySpectrum(temperatureKelvin: Float, scale: Float = 1.0) -> (Spectrumf, Float) {
        let T = max(1.0, temperatureKelvin)
        var samples: [Float] = []
        samples.reserveCapacity(((830 - 360) / 5 + 1) * 2)

        // pbrt-v4 BlackbodySpectrum normalizes by Wien's peak wavelength,
        // which can be outside the visible range for warm emitters.
        let c2: Float = 1.4387769e-2 // m*K
        func relativeBlackbody(lambdaNm: Float) -> Float {
            let lambdaM = lambdaNm * 1e-9
            let l5 = pow(lambdaM, 5)
            let exponent = c2 / max(1e-12, lambdaM * T)
            let denom = max(1e-20, exp(exponent) - 1.0)
            return (1.0 / l5) / denom
        }
        let lambdaMaxNm = (2.8977721e-3 / T) * 1e9
        let invPeakRadiance = 1.0 / max(relativeBlackbody(lambdaNm: lambdaMaxNm), 1e-20)
        for lambdaNm in stride(from: 360, through: 830, by: 5) {
            samples.append(Float(lambdaNm))
            samples.append(relativeBlackbody(lambdaNm: Float(lambdaNm)) * invPeakRadiance)
        }

        // Compute InnerProduct(Y_bar, BB_normalized) = SpectrumToPhotometric
        var photometric: Float = 0
        if let cie = Spectrumf.cieTables {
            let pairs: [(w: Float, v: Float)] = stride(from: 0, to: samples.count, by: 2).map {
                (w: samples[$0], v: samples[$0 + 1])
            }
            for lambdaNm in 360...830 {
                let idx = lambdaNm - 360
                let bb = Spectrumf.interpolatePairs(pairs, wavelength: Float(lambdaNm))
                photometric += bb * cie.y[idx]
            }
        }

        // The RGB stands for a unit-luminance illuminant with the blackbody's chromaticity:
        // pbrt-v4 divides the light's scale by SpectrumToPhotometric(blackbody), so only the
        // chromaticity matters. The optional user scale multiplies the result.
        return (Spectrumf.illuminantFromInterleavedSpectrum(samples) * scale, photometric)
    }
    
    /// Parse all world-block directives inline — used by Include
    public func parseWorld() {
        while let token = lexer.nextToken() {
            guard case let .unquotedString(directive) = token else { continue }
            processDirective(directive)
        }
    }
    
    public func parse() -> (scene: PBRTScene, camera: Camera)? {
        while let token = lexer.nextToken() {
            guard case let .unquotedString(directive) = token else {
                continue
            }
            processDirective(directive)
        }
        
        guard !hadParseError, builder.assetError == nil else { return nil }

        // Finalize Camera with correct aspect-ratio screenWindow
        // The CTM specifies WorldToCamera, but PerspectiveCamera expects CameraToWorld!
        let transform = state.cameraTransform.inverse()
        
        let filmAspectRatio = Float(state.filmResolution.x) / Float(state.filmResolution.y)
        let aspectRatio = state.frameAspectRatio ?? filmAspectRatio
        let defaultScreenWindow: Bounds3f
        if aspectRatio > 1.0 {
            defaultScreenWindow = Bounds3f(Point3f(-aspectRatio, -1, 0), Point3f(aspectRatio, 1, 0))
        } else {
            let invAspect = 1.0 / max(1e-6, aspectRatio)
            defaultScreenWindow = Bounds3f(Point3f(-1, -invAspect, 0), Point3f(1, invAspect, 0))
        }
        let screenWindow = state.screenWindow ?? defaultScreenWindow
        let camera: Camera
        let fov = realisticFallbackFOV() ?? state.fov
        
        diagnostics.log(.debug, "[Parser] cameraType is: '\(state.cameraType)'")
        
        switch state.cameraType {
        case "orthographic":
            camera = OrthographicCamera(
                cameraToWorld: transform,
                screenWindow: screenWindow, usesFilmAspect: state.screenWindow == nil && state.frameAspectRatio == nil,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                lensRadius: state.lensRadius,
                focalDistance: state.focalDistance,
                fullResolution: state.filmResolution,
                mediumName: state.cameraMediumName
            )
        case "spherical":
            camera = SphericalCamera(
                cameraToWorld: transform,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                fullResolution: state.filmResolution,
                mapping: SphericalCamera.Mapping(rawValue: state.sphericalMapping) ?? .equalarea,
                mediumName: state.cameraMediumName
            )
        case "realistic":
            if let lensFileURL = state.realisticLensFileURL,
               let realisticCamera = RealisticCamera(
                    cameraToWorld: transform,
                    shutterOpen: state.shutterOpen,
                    shutterClose: state.shutterClose,
                    fullResolution: state.filmResolution,
                    filmDiagonalMM: state.filmSettings.diagonal,
                    lensFileURL: lensFileURL,
                    focusDistance: state.realisticFocusDistance,
                    apertureDiameterMM: state.realisticApertureDiameterMM,
                    approximateFOV: fov,
                    mediumName: state.cameraMediumName,
                    aperture: state.realisticAperture
               ) {
                camera = realisticCamera
            } else {
                diagnostics.log("Warning: Camera 'realistic' could not load its lens description; using perspective fallback.")
                camera = PerspectiveCamera(
                    cameraToWorld: transform,
                    screenWindow: screenWindow, usesFilmAspect: state.screenWindow == nil && state.frameAspectRatio == nil,
                    shutterOpen: state.shutterOpen,
                    shutterClose: state.shutterClose,
                    lensRadius: state.lensRadius,
                    focalDistance: state.focalDistance,
                    fov: fov,
                    fullResolution: state.filmResolution,
                    mediumName: state.cameraMediumName
                )
            }
        default:
            camera = PerspectiveCamera(
                cameraToWorld: transform,
                screenWindow: screenWindow, usesFilmAspect: state.screenWindow == nil && state.frameAspectRatio == nil,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                lensRadius: state.lensRadius,
                focalDistance: state.focalDistance,
                fov: fov,
                fullResolution: state.filmResolution,
                mediumName: state.cameraMediumName
            )
        }
        
        return (builder.build(), camera)
    }

    // MARK: - Directive Dispatch

    private func processDirective(_ directive: String) {
        switch directive {
        // Options Block
        case "Camera":
            warnIfAnimatedTransform("Camera")
            let type = parseString()
            let cameraParams = parseParamList()
            state.cameraType = type
            state.cameraTransform = state.graphicsState.currentTransform
            // PBRT stores the named "camera" coordinate system as worldFromCamera.
            // cameraTransform is the CTM at the Camera directive (cameraFromWorld).
            state.namedCoordinateSystems["camera"] = state.cameraTransform.inverse()
            if let fov = cameraParams["fov"] as? Float {
                state.fov = fov
            }
            if type == "spherical", let mapping = cameraParams["mapping"] as? String {
                state.sphericalMapping = mapping
            }
            if let medium = cameraParams["medium"] as? String {
                state.cameraMediumName = medium
            } else if !state.graphicsState.currentOutsideMedium.isEmpty {
                // PBRT v4: the camera sits in the outside medium that is current
                // at the Camera directive (MediumInterface "" "name" before it).
                state.cameraMediumName = state.graphicsState.currentOutsideMedium
            }
            if let open = cameraParams["shutteropen"] as? Float {
                state.shutterOpen = open
            }
            if let close = cameraParams["shutterclose"] as? Float {
                state.shutterClose = close
            }
            normalizeShutterRange()
            if let lr = cameraParams["lensradius"] as? Float {
                state.lensRadius = lr
            }
            if type == "realistic", let apertureDiameter = cameraParams["aperturediameter"] as? Float {
                state.realisticApertureDiameterMM = apertureDiameter
                state.lensRadius = max(0.0, apertureDiameter / 2000.0)
            }
            if type == "realistic" {
                state.realisticAperture = nil
                if let apertureName = cameraParams["aperture"] as? String, !apertureName.isEmpty {
                    // pbrt-v4: a built-in shape, else an image file.
                    let aperture = RealisticCamera.ApertureImage.builtin(named: apertureName)
                        ?? RealisticCamera.ApertureImage.fromImage(at: resolveLensFileURL(apertureName))
                    if aperture == nil {
                        print("Warning: Camera \"realistic\": could not read aperture \"\(apertureName)\"; using a round aperture.")
                    }
                    state.realisticAperture = aperture
                }
            }
            if let fd = cameraParams["focaldistance"] as? Float {
                state.focalDistance = fd
            }
            if type == "realistic", let focusDistance = cameraParams["focusdistance"] as? Float {
                state.realisticFocusDistance = focusDistance
                state.focalDistance = focusDistance
            }
            if type == "realistic", let lensFile = cameraParams["lensfile"] as? String {
                let lensFileURL = resolveLensFileURL(lensFile)
                state.realisticLensFileURL = lensFileURL
                state.realisticFallbackFocalLengthMM = realisticLensFocalLengthMM(from: lensFileURL)
            }
            if let frameAspectRatio = cameraParams["frameaspectratio"] as? Float, frameAspectRatio > 0 {
                state.frameAspectRatio = frameAspectRatio
            }
            if let screen = cameraParams["screenwindow"] as? [Float], screen.count >= 4 {
                // pbrt-v4 assigns the four values as given; a reversed pair mirrors the
                // image along that axis, so the corners must not be sorted.
                var window = Bounds3f(Point3f(0, 0, 0))
                window.pMin = Point3f(screen[0], screen[2], 0)
                window.pMax = Point3f(screen[1], screen[3], 0)
                state.screenWindow = window
            }
            
        case "Film":
            let filmType = parseString()
            let params = parseParamList()
            if !filmType.isEmpty {
                state.filmSettings.typeName = filmType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            
            if let override = overrideResolution {
                state.filmResolution = override
            } else {
                if let x = params["xresolution"] as? Int {
                    state.filmResolution.x = x
                }
                if let y = params["yresolution"] as? Int {
                    state.filmResolution.y = y
                }
            }
            if let filename = params["filename"] as? String, !filename.isEmpty {
                state.filmSettings.filename = filename
            }
            if let diagonal = params["diagonal"] as? Float, diagonal > 0 {
                state.filmSettings.diagonal = diagonal
            }
            if let iso = params["iso"] as? Float, iso > 0 {
                state.filmSensorSettings.iso = iso
            }
            if let whiteBalance = params["whitebalance"] as? Float {
                state.filmSensorSettings.whiteBalance = whiteBalance
            }
            if let sensor = params["sensor"] as? String, !sensor.isEmpty {
                state.filmSensorSettings.sensorName = sensor.lowercased()
            }
            // pbrt-v4 Film::Create: the film writes in the colour space that is current
            // (the ColorSpace directive) when the Film directive is read. A "colorspace"
            // parameter, which pbrt does not have, still overrides it here.
            state.filmSensorSettings.outputColorSpaceName = state.graphicsState.colorSpaceName
            if let colorSpace = params["colorspace"] as? String, !colorSpace.isEmpty {
                state.filmSensorSettings.outputColorSpaceName = colorSpace.lowercased()
            }
            if let maxComponent = params["maxcomponentvalue"] as? Float, maxComponent > 0 {
                state.filmSensorSettings.maxComponentValue = maxComponent
            }
            if let pixelBounds = params["pixelbounds"] as? [Int], pixelBounds.count == 4 {
                state.filmCropWindow = FilmCropWindow(pixelBounds: pixelBounds,
                                                      fullResolution: state.filmResolution)
            }
            if let crop = params["cropwindow"] as? [Float], crop.count >= 4 {
                state.filmCropWindow = FilmCropWindow(xMin: crop[0], xMax: crop[1],
                                                      yMin: crop[2], yMax: crop[3])
            }

        case "Option":
            let name = parseString()
            let value = parseOptionValue()
            builder.applyOption(name: name, value: value)
            
        case "LookAt":
            let ex = parseFloat(), ey = parseFloat(), ez = parseFloat()
            let lx = parseFloat(), ly = parseFloat(), lz = parseFloat()
            let ux = parseFloat(), uy = parseFloat(), uz = parseFloat()
            state.lookAt = (Point3f(ex, ey, ez), Point3f(lx, ly, lz), Vector3f(ux, uy, uz))
            let t = Transform.lookAt(eye: Point3f(ex, ey, ez), look: Point3f(lx, ly, lz), up: Vector3f(ux, uy, uz))
            state.concatTransform(t)
            
        case "WorldBegin":
            inWorldBlock = true
            state.setActiveTransform("all")
            state.resetTransform()
            state.namedCoordinateSystems["world"] = Transform()
            
        // World Block
        case "AttributeBegin":
            state.attributeBegin()
        case "AttributeEnd":
            state.attributeEnd()
        case "TransformBegin":
            state.attributeBegin()
        case "TransformEnd":
            state.attributeEnd()
        case "Translate":
            state.translate(dx: parseFloat(), dy: parseFloat(), dz: parseFloat())
        case "Scale":
            state.scale(sx: parseFloat(), sy: parseFloat(), sz: parseFloat())
        case "Rotate":
            state.rotate(angle: parseFloat(), ax: parseFloat(), ay: parseFloat(), az: parseFloat())
        case "LightSource":
            warnIfAnimatedTransform("LightSource")
            let type = parseString()
            let params = state.graphicsState.params(parseParamList(),
                                                    with: state.graphicsState.lightAttributes)
            builder.addLightSource(type: type, params: params)
        case "AreaLightSource":
            let type = parseString()
            var params = state.graphicsState.params(parseParamList(),
                                                    with: state.graphicsState.lightAttributes)
            params["type"] = type
            state.graphicsState.currentAreaLight = params
        case "Material":
            let type = parseString()
            let params = state.graphicsState.params(parseParamList(),
                                                    with: state.graphicsState.materialAttributes)
            state.graphicsState.currentMaterial = type
            // PBRT uses Material "" for a null interface, most commonly as a
            // medium boundary. It should not create a glass-like BSDF.
            if !type.isEmpty && type != "interface" && type != "none" {
                // Each anonymous Material gets its own key. Storing it under the
                // type name let a later `Material "diffuse"` inside an attribute
                // block replace the outer one after AttributeEnd, and collided
                // with MakeNamedMaterial names such as "glass".
                let key = builder.anonymousMaterialKey(type: type)
                builder.defineMaterial(name: key, type: type, params: params)
                state.graphicsState.currentMaterial = key
            }
        case "Texture":
            let name = parseString()
            let type = parseString()
            let texClass = parseString()
            let params = state.graphicsState.params(parseParamList(),
                                                    with: state.graphicsState.textureAttributes)
            builder.addTexture(name: name, type: type, texClass: texClass, params: params)
        case "Shape":
            warnIfAnimatedTransform("Shape")
            let type = parseString()
            let params = state.graphicsState.params(parseParamList(),
                                                    with: state.graphicsState.shapeAttributes)
            builder.addShape(type: type, params: params)

        // Named Materials
        case "MakeNamedMaterial":
            let name = parseString()
            let params = state.graphicsState.params(parseParamList(),
                                                    with: state.graphicsState.materialAttributes)
            let matType = (params["type"] as? String) ?? "matte"
            diagnostics.log(.debug, "[MakeNamedMaterial] '\(name)' type='\(matType)'")
            if builder.isNullMaterialName(matType) {
                builder.nullMaterialNames.insert(name)
                builder.namedMaterials.removeValue(forKey: name)
            } else {
                builder.nullMaterialNames.remove(name)
                builder.defineMaterial(name: name, type: matType, params: params)
            }
        case "NamedMaterial":
            let name = parseString()
            state.graphicsState.currentMaterial = name

        // Transform Directives
        case "ConcatTransform":
            let _ = lexer.nextToken() // consume '['
            var m = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
            for row in 0..<4 { for col in 0..<4 { m[row][col] = parseFloat() } }
            let _ = lexer.nextToken() // consume ']'
            // pbrt file format stores matrices column-major; transpose to row-major
            var mt = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
            for r in 0..<4 { for c in 0..<4 { mt[r][c] = m[c][r] } }
            state.concatTransform(Transform(Matrix4x4(mt)))
        case "Transform":
            let _ = lexer.nextToken() // consume '['
            var m = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
            for row in 0..<4 { for col in 0..<4 { m[row][col] = parseFloat() } }
            let _ = lexer.nextToken() // consume ']'
            // pbrt file format stores matrices column-major; transpose to row-major
            var mt = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
            for r in 0..<4 { for c in 0..<4 { mt[r][c] = m[c][r] } }
            state.setTransform(Transform(Matrix4x4(mt)))

        // File Include / Import
        case "Include", "Import":
            let isImport = directive == "Import"
            let includePath = parseString()
            // pbrt-v4 resolves every relative path, including those in included files,
            // against the directory of the main scene file (SetSearchDirectory is only
            // called for top-level files). A path that is not there is also tried next
            // to the including file, which earlier versions of this parser used.
            var url: URL
            if includePath.hasPrefix("/") {
                url = URL(fileURLWithPath: includePath)
            } else if let rootURL = builder.baseURL ?? lexer.baseURL {
                url = rootURL.deletingLastPathComponent().appendingPathComponent(includePath)
                if !FileManager.default.fileExists(atPath: url.path), let localBase = lexer.baseURL {
                    let local = localBase.deletingLastPathComponent().appendingPathComponent(includePath)
                    if FileManager.default.fileExists(atPath: local.path) { url = local }
                }
            } else {
                url = URL(fileURLWithPath: includePath)
            }
            if let includeLexer = try? PBRTLexer(contentsOf: url) {
                let mediumCountBefore = builder.namedMedia.count
                let mediumNamesBefore = Set(builder.namedMedia.keys)
                let rootBaseURL = builder.baseURL
                let includeParser = PBRTParser(lexer: includeLexer, state: state, builder: builder)
                // The included file must not become the base for later relative paths.
                if rootBaseURL != nil { builder.baseURL = rootBaseURL }
                // pbrt-v4 Import parses the file with a copy of the graphics state
                // (BasicSceneBuilder::CopyForImport): the transform, material, media and
                // other attributes it sets do not carry back into the importing file.
                let attributeDepthBeforeImport = state.graphicsStateStack.count
                if isImport { state.attributeBegin() }
                includeParser.parseWorld()
                if isImport {
                    while state.graphicsStateStack.count > attributeDepthBeforeImport {
                        state.attributeEnd()
                    }
                }
                hadParseError = hadParseError || includeParser.hadParseError
                // PBRT Include is textual insertion: trailing params after Include
                // belong to the last directive in the included file. Handle the common
                // case where MakeNamedMedium in the included file gets extra params
                // (e.g. sigma_a, sigma_s) specified after the Include line.
                if !isImport, builder.namedMedia.count > mediumCountBefore {
                    if let peek = lexer.peekToken(), case .string(let s) = peek,
                       s.contains(" ") {
                        let trailingParams = parseParamList()
                        if !trailingParams.isEmpty {
                            // Find the most recently added medium and re-create it with merged params
                            let addedNames = builder.namedMedia.keys.filter { !mediumNamesBefore.contains($0) }.sorted()
                            let lastKey = addedNames.last ?? builder.namedMedia.keys.sorted().last
                            if let lastKey, let gm = builder.namedMedia[lastKey] as? GridMedium {
                                let sigma_a = (trailingParams["sigma_a"] as? Spectrumf) ?? gm.sigma_a
                                let sigma_s = (trailingParams["sigma_s"] as? Spectrumf) ?? gm.sigma_s
                                let g = (trailingParams["g"] as? Float) ?? gm.g
                                let scale = (trailingParams["scale"] as? Float) ?? gm.scale
                                let le = (trailingParams["Le"] as? Spectrumf) ?? (trailingParams["le"] as? Spectrumf) ?? gm.le
                                let leScale = (trailingParams["Lescale"] as? Float) ?? (trailingParams["lescale"] as? Float) ?? gm.leScale
                                let leScaleGrid = (trailingParams["Lescale"] as? [Float]) ?? (trailingParams["lescale"] as? [Float]) ?? gm.leScaleGrid
                                let temperatureGrid = (trailingParams["temperature"] as? [Float]) ?? gm.temperatureGrid
                                let temperatureScale = (trailingParams["temperaturescale"] as? Float) ?? gm.temperatureScale
                                let temperatureOffset = (trailingParams["temperatureoffset"] as? Float)
                                    ?? (trailingParams["temperaturecutoff"] as? Float)
                                    ?? gm.temperatureOffset
                                let homogeneousMajorantDensity = gm.usesHomogeneousMajorant
                                    ? (gm.scale != 0 ? gm.maxDensity / gm.scale : gm.maxDensity)
                                    : nil
                                let updated = GridMedium(sigma_a: sigma_a, sigma_s: sigma_s,
                                                         le: le, leScale: leScale, leScaleGrid: leScaleGrid,
                                                         temperatureGrid: temperatureGrid,
                                                         temperatureMapping: trailingParams["temperature"] == nil ? gm.temperatureMapping : nil,
                                                         temperatureUsesDensityGrid: gm.temperatureUsesDensityGrid,
                                                         temperatureScale: temperatureScale,
                                                         temperatureOffset: temperatureOffset,
                                                         g: g,
                                                         densityGrid: gm.densityGrid,
                                                         nx: gm.nx, ny: gm.ny, nz: gm.nz,
                                                         mediumToWorld: gm.mediumToWorld,
                                                         worldToMedium: gm.worldToMedium, scale: scale,
                                                         homogeneousMajorantDensity: homogeneousMajorantDensity,
                                                         textureCoordOffset: gm.textureCoordOffset)
                                builder.namedMedia[lastKey] = updated
                                diagnostics.log(.debug, "Merged trailing params into grid medium '\(lastKey)': sigma_a=\(sigma_a), sigma_s=\(sigma_s)")
                            } else if let lastKey, let hm = builder.namedMedia[lastKey] as? HomogeneousMedium {
                                let trailingScale = (trailingParams["scale"] as? Float) ?? 1.0
                                let sigma_a = MediumScatteringPresets.scaled((trailingParams["sigma_a"] as? Spectrumf) ?? hm.sigma_a, by: trailingScale)
                                let sigma_s = MediumScatteringPresets.scaled((trailingParams["sigma_s"] as? Spectrumf) ?? hm.sigma_s, by: trailingScale)
                                let g = (trailingParams["g"] as? Float) ?? hm.g
                                let le = (trailingParams["Le"] as? Spectrumf) ?? (trailingParams["le"] as? Spectrumf) ?? hm.le
                                let leScale = (trailingParams["Lescale"] as? Float) ?? (trailingParams["lescale"] as? Float) ?? hm.leScale
                                let updated = HomogeneousMedium(sigma_a: sigma_a, sigma_s: sigma_s, le: le, leScale: leScale, g: g)
                                builder.namedMedia[lastKey] = updated
                                diagnostics.log(.debug, "Merged trailing params into homogeneous medium '\(lastKey)'")
                            }
                        }
                    }
                }
            } else {
                diagnostics.log("Warning: Could not open \(isImport ? "import" : "include") file: \(includePath)")
            }
            
        // Object Instancing
        case "ObjectBegin":
            let name = parseString()
            state.attributeBegin()
            builder.beginObjectDefinition(named: name)
            
        case "ObjectEnd":
            builder.endObjectDefinition()
            state.attributeEnd()
            
        case "ObjectInstance":
            warnIfAnimatedTransform("ObjectInstance")
            let name = parseString()
            if !builder.addObjectInstance(named: name, instanceToWorld: state.graphicsState.currentTransform) {
                diagnostics.log("Warning: ObjectInstance '\(name)' not found.")
            }

        case "Sampler":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            let params = parseParamList()
            builder.makeSampler(name: name, params: params)
            
        case "Filter", "PixelFilter":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            let params = parseParamList()
            builder.makePixelFilter(name: name, params: params)
            
        case "MakeNamedMedium":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            let params = state.graphicsState.params(parseParamList(),
                                                    with: state.graphicsState.mediumAttributes)
            builder.makeNamedMedium(name: name, params: params)
            
        case "MediumInterface":
            var inside = ""
            var outside = ""
            var hasOutside = false
            if isNextStringArgumentLike() { inside = parseString() }
            if isNextStringArgumentLike() {
                outside = parseString()
                hasOutside = true
            }
            if !hasOutside {
                outside = inside
            }
            builder.makeMediumInterface(inside: inside, outside: outside)
            
        case "Accelerator":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            let params = parseParamList()
            builder.makeAccelerator(name: name, params: params)
            
        case "Integrator", "SurfaceIntegrator":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            let params = parseParamList()
            builder.makeIntegrator(name: name, params: params)
            
        case "ColorSpace":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            builder.setColorSpace(name)

        case "Attribute":
            var target = ""
            if isNextStringLike() {
                target = parseString()
            }
            state.graphicsState.addAttributes(target: target, params: parseParamList())

        case "ActiveTransform":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            state.setActiveTransform(name)

        case "TransformTimes":
            // pbrt-v4: TransformTimes only records when the start and end transforms
            // apply; the shutter comes from the camera's shutteropen/shutterclose.
            state.transformStartTime = parseFloat()
            state.transformEndTime = parseFloat()
            
        case "CoordinateSystem":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            if !name.isEmpty {
                state.namedCoordinateSystems[name] = state.graphicsState.currentTransform
            }

        case "CoordSysTransform":
            var name = ""
            if isNextStringLike() {
                name = parseString()
            }
            if name == "world" {
                state.resetTransform()
            } else if name == "camera" {
                state.setTransform(state.cameraTransform.inverse())
            } else if let transform = state.namedCoordinateSystems[name] {
                state.setTransform(transform)
            } else {
                builder.warnUnimplemented("\(directive) '\(name)'")
            }
            
        case "Identity":
            state.resetTransform()
            
        case "ReverseOrientation":
            state.graphicsState.reverseOrientation.toggle()
            
        case "WorldEnd":
            break

        default:
            if isNextStringLike() {
                _ = parseString()
                _ = parseParamList()
            }
            builder.warnUnimplemented(directive)
        }
    }
    
    // MARK: - Parsers

    /// Motion from animated transforms is not rendered: geometry, lights and the camera
    /// use the start transform. Say so once per directive instead of dropping it silently.
    private func warnIfAnimatedTransform(_ directive: String) {
        guard state.hasAnimatedTransform, state.animatedTransformWarnings.insert(directive).inserted else { return }
        builder.warnUnimplemented("animated transform on \(directive) (motion blur); the start transform is used")
    }

    private func normalizeShutterRange() {
        if state.shutterClose < state.shutterOpen {
            diagnostics.log("Warning: shutterclose \(state.shutterClose) < shutteropen \(state.shutterOpen); swapping to match PBRT.")
            swap(&state.shutterOpen, &state.shutterClose)
        }
    }

    private func realisticFallbackFOV() -> Float? {
        guard state.cameraType == "realistic",
              let focalLengthMM = state.realisticFallbackFocalLengthMM,
              focalLengthMM > 0 else {
            return nil
        }
        let aspect = max(1e-6, Float(state.filmResolution.x) / Float(state.filmResolution.y))
        let diagonal = max(1e-6, state.filmSettings.diagonal)
        let sensorHeightMM = diagonal / sqrt(aspect * aspect + 1)
        return 2.0 * atan(sensorHeightMM / (2.0 * focalLengthMM)) * 180.0 / Float.pi
    }

    private func realisticLensFocalLengthMM(from url: URL) -> Float? {
        let candidates = [url.lastPathComponent, (try? String(contentsOf: url, encoding: .utf8)) ?? ""]
        for text in candidates {
            if let value = focalLengthMM(in: text) {
                return value
            }
        }
        return nil
    }

    private func resolveLensFileURL(_ lensFile: String) -> URL {
        if lensFile.hasPrefix("/") {
            return URL(fileURLWithPath: lensFile)
        }
        if let baseURL = lexer.baseURL {
            let local = baseURL.deletingLastPathComponent().appendingPathComponent(lensFile)
            if FileManager.default.fileExists(atPath: local.path) {
                return local
            }
        }
        let bundled = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("test_scenes/full scenes/lenses")
            .appendingPathComponent(lensFile)
        if FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        return URL(fileURLWithPath: lensFile)
    }

    private func focalLengthMM(in text: String) -> Float? {
        let lower = text.lowercased()
        var index = lower.startIndex
        while let mmRange = lower[index...].range(of: "mm") {
            var start = mmRange.lowerBound
            while start > lower.startIndex {
                let previous = lower.index(before: start)
                let ch = lower[previous]
                if ch.isNumber || ch == "." {
                    start = previous
                } else {
                    break
                }
            }
            if start < mmRange.lowerBound,
               let value = Float(lower[start..<mmRange.lowerBound].drop { $0 == "." }) {
                return value
            }
            index = mmRange.upperBound
        }
        return nil
    }
    
    private func parseString() -> String {
        guard let token = lexer.nextToken() else {
            return ""
        }
        switch token {
        case .string(let str), .unquotedString(let str):
            return str
        default:
            return ""
        }
    }

    private func isNextStringLike() -> Bool {
        guard let token = lexer.peekToken() else { return false }
        switch token {
        case .string, .unquotedString:
            return true
        default:
            return false
        }
    }

    private func isNextStringArgumentLike() -> Bool {
        guard let token = lexer.peekToken() else { return false }
        switch token {
        case .string:
            return true
        case .unquotedString(let str):
            return !Self.directiveNames.contains(str)
        default:
            return false
        }
    }

    private func parseOptionValue() -> String {
        guard let token = lexer.nextToken() else { return "" }
        if case .leftBracket = token {
            let value = parseOptionScalarValue()
            while lexer.peekByte() != PBRTLexer.rbracketByte && lexer.peekByte() != nil {
                _ = lexer.nextToken()
            }
            if lexer.peekByte() == PBRTLexer.rbracketByte {
                _ = lexer.nextToken()
            }
            return value
        }
        return optionValueString(from: token)
    }

    private func parseOptionScalarValue() -> String {
        guard let token = lexer.nextToken() else { return "" }
        return optionValueString(from: token)
    }

    private func optionValueString(from token: PBRTToken) -> String {
        switch token {
        case .string(let str), .unquotedString(let str):
            return str
        case .number(let num):
            return num.rounded() == num ? String(Int(num)) : String(num)
        default:
            return ""
        }
    }

    /// `illuminant` is true for emission parameters (pbrt-v4 SpectrumType::Illuminant:
    /// "L", "I", "Le"). Their colour is absolute, so it goes through XYZ unchanged; the
    /// GPU then multiplies by D65, which reproduces the colour of pbrt's
    /// RGBIlluminantSpectrum. Everything else is a reflectance or a medium coefficient,
    /// relative to the colour space's white.
    private func makeRGBSpectrum(_ r: Float, _ g: Float, _ b: Float, illuminant: Bool) -> Spectrumf {
        let colorSpace = state.graphicsState.colorSpaceName
        let rgb: simd_float3
        if colorSpace == "srgb" {
            rgb = simd_float3(r, g, b)
        } else if illuminant {
            rgb = RGBColorSpaceConversion.convertRGB(simd_float3(r, g, b), from: colorSpace, to: "srgb")
        } else {
            rgb = RGBColorSpaceConversion.convertReflectanceRGB(simd_float3(r, g, b), from: colorSpace, to: "srgb")
        }
        return Spectrumf(values: [rgb.x, rgb.y, rgb.z, 1.0])
    }
    
    private func parseFloat() -> Float {
        guard let token = lexer.nextToken(), case let .number(num) = token else {
            return 0.0
        }
        return num
    }
    
    private func parseParamList() -> [String: Any] {
        var params: [String: Any] = [:]
        
        while lexer.peekByte() == PBRTLexer.quoteByte {
            guard case let .string(paramDecl) = lexer.nextToken() else {
                break // Not a param list item
            }
            
            // Param decl is "type name", e.g. "float radius"
            // pbrt-v4 skips any run of blanks (spaces, tabs, newlines) around the type
            // and the name.
            let parts = paramDecl.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
            if parts.count != 2 { continue }
            
            let type = String(parts[0])
            let name = String(parts[1])
            
            // Could be single value or array (bracketed)
            let isArray = (lexer.peekByte() == PBRTLexer.lbracketByte)
            if isArray {
                _ = lexer.nextToken()
            }
            
            switch type {
            case "integer":
                if isArray {
                    var vals: [Int] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        vals.append(Int(parseFloat()))
                    }
                    // Single-element bracket is still a scalar in pbrt syntax
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    params[name] = Int(parseFloat())
                }
            case "float":
                if isArray {
                    var vals: [Float] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        vals.append(parseFloat())
                    }
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    params[name] = parseFloat()
                }
            case "string":
                if isArray {
                    var vals: [String] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        vals.append(parseString())
                    }
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    params[name] = parseString()
                }
            case "bool":
                func parseBool() -> Bool {
                    parseString().lowercased() == "true"
                }
                if isArray {
                    var vals: [Bool] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        vals.append(parseBool())
                    }
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    params[name] = parseBool()
                }
            case "color", "rgb":
                if isArray {
                    var vals: [Spectrumf] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        let r = parseFloat()
                        let g = parseFloat()
                        let b = parseFloat()
                        vals.append(makeRGBSpectrum(r, g, b, illuminant: name == "L" || name == "I" || name == "Le"))
                    }
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    let r = parseFloat()
                    let g = parseFloat()
                    let b = parseFloat()
                    params[name] = makeRGBSpectrum(r, g, b, illuminant: name == "L" || name == "I" || name == "Le")
                }
            case "point", "point3": // Point3
                if isArray {
                    var vals: [Point3f] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        let x = parseFloat()
                        let y = parseFloat()
                        let z = parseFloat()
                        vals.append(Point3f(x, y, z))
                    }
                    // Single bracketed point -> scalar Point3f; multiple -> [Point3f]
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    let x = parseFloat()
                    let y = parseFloat()
                    let z = parseFloat()
                    params[name] = Point3f(x, y, z)
                }
            case "normal", "normal3": // Normal3f — same structure as point
                if isArray {
                    var vals: [Normal3f] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        let x = parseFloat()
                        let y = parseFloat()
                        let z = parseFloat()
                        vals.append(Normal3f(x, y, z))
                    }
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    let x = parseFloat()
                    let y = parseFloat()
                    let z = parseFloat()
                    params[name] = Normal3f(x, y, z)
                }
            case "vector", "vector3": // Vector3f
                if isArray {
                    var vals: [Vector3f] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        let x = parseFloat()
                        let y = parseFloat()
                        let z = parseFloat()
                        vals.append(Vector3f(x, y, z))
                    }
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    let x = parseFloat()
                    let y = parseFloat()
                    let z = parseFloat()
                    params[name] = Vector3f(x, y, z)
                }
            case "point4":
                if isArray {
                    var vals: [Float] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        vals.append(parseFloat())
                        vals.append(parseFloat())
                        vals.append(parseFloat())
                        vals.append(parseFloat())
                    }
                    params[name] = vals
                } else {
                    params[name] = [parseFloat(), parseFloat(), parseFloat(), parseFloat()]
                }
            case "point2": // UV arrays
                if isArray {
                    var vals: [(u: Float, v: Float)] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        let u = parseFloat()
                        let v = parseFloat()
                        vals.append((u, v))
                    }
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    let u = parseFloat()
                    let v = parseFloat()
                    params[name] = (u, v)
                }
            case "texture":
                // Store as a string reference — SceneBuilder can resolve later
                params[name + "_ref"] = parseString()
            case "spectrum":
                if isArray {
                    if lexer.peekByte() == PBRTLexer.quoteByte {
                        var vals: [String] = []
                        while lexer.peekByte() != PBRTLexer.rbracketByte && lexer.peekByte() != nil {
                            vals.append(parseString())
                        }
                        params[name] = vals.count == 1 ? vals[0] : vals
                    } else {
                        var vals: [Float] = []
                        while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                            vals.append(parseFloat())
                        }
                        params[name] = spectrumFromNumericValues(vals)
                    }
                } else {
                    if lexer.peekByte() == PBRTLexer.quoteByte {
                        params[name] = parseString()
                    } else {
                        params[name] = Spectrumf(constant: parseFloat())
                    }
                }
            case "blackbody":
                let bbResult: (Spectrumf, Float)
                var blackbodyTemperature: Float = 0
                if isArray {
                    var vals: [Float] = []
                    while let byte = lexer.peekByte(), byte != PBRTLexer.rbracketByte {
                        vals.append(parseFloat())
                    }
                    if vals.count == 2 {
                        blackbodyTemperature = vals[0]
                        bbResult = blackbodySpectrum(temperatureKelvin: vals[0], scale: vals[1])
                    } else if vals.count >= 1 {
                        blackbodyTemperature = vals[0]
                        bbResult = blackbodySpectrum(temperatureKelvin: vals[0], scale: 1.0)
                    } else {
                        bbResult = (Spectrumf(constant: 1), 1.0)
                    }
                } else {
                    let temp = parseFloat()
                    blackbodyTemperature = temp
                    bbResult = blackbodySpectrum(temperatureKelvin: temp, scale: 1.0)
                }
                params[name] = bbResult.0
                params["__blackbody_\(name)"] = true
                params["__blackbody_photometric_\(name)"] = bbResult.1
                params["__blackbody_temperature_\(name)"] = blackbodyTemperature
            default:
                // Skip unhandled type values
                if isArray {
                    while lexer.peekByte() != PBRTLexer.rbracketByte && lexer.peekByte() != nil {
                        _ = lexer.nextToken()
                    }
                } else {
                    _ = lexer.nextToken()
                }
            }
            
            if isArray {
                // Ensure right bracket is consumed
                if lexer.peekByte() == PBRTLexer.rbracketByte {
                    _ = lexer.nextToken()
                } else {
                    hadParseError = true
                    diagnostics.log("Error: Unterminated array for parameter '\(name)'")
                    return params
                }
            }
        }
        return params
    }
}
