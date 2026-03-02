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
    private let text: String
    private var currentIndex: String.Index
    /// Base URL for resolving Include directives with relative paths
    public let baseURL: URL?
    
    public init(string: String) {
        self.text = string
        self.currentIndex = string.startIndex
        self.baseURL = nil
    }
    
    public init(contentsOf url: URL) throws {
        let data = try loadDataFromPossiblyGzippedFile(url)
        
        guard let string = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "PBRTLexer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not decode text as UTF8 from \(url)"])
        }
        
        self.text = string
        self.currentIndex = text.startIndex
        self.baseURL = url
    }
    
    public func nextToken() -> PBRTToken? {
        skipWhitespaceAndComments()
        
        guard currentIndex < text.endIndex else { return nil }
        
        let c = text[currentIndex]
        
        switch c {
        case "[":
            advance()
            return .leftBracket
        case "]":
            advance()
            return .rightBracket
        case "\"":
            return .string(readString())
        default:
            if isNumberStart(c) {
                if let num = readNumber() {
                    return .number(num)
                }
            }
            let str = readUnquoted()
            if !str.isEmpty {
                return .unquotedString(str)
            }
            
            // If we get here and couldn't read something meaningful, just advance to avoid infinite loop
            advance()
            return nextToken()
        }
    }
    
    public func peekToken() -> PBRTToken? {
        let savedIndex = currentIndex
        let token = nextToken()
        currentIndex = savedIndex
        return token
    }
    
    private func advance() {
        if currentIndex < text.endIndex {
            currentIndex = text.index(after: currentIndex)
        }
    }
    
    private func skipWhitespaceAndComments() {
        while currentIndex < text.endIndex {
            let c = text[currentIndex]
            if c.isWhitespace || c.isNewline {
                advance()
            } else if c == "#" {
                // Skip comment to end of line
                while currentIndex < text.endIndex && !text[currentIndex].isNewline {
                    advance()
                }
            } else {
                break
            }
        }
    }
    
    private func isNumberStart(_ c: Character) -> Bool {
        c.isNumber || c == "-" || c == "+" || c == "."
    }
    
    private func readString() -> String {
        advance() // Skip opening quote
        var result = ""
        // Use a fast path for simple strings without escapes
        let start = currentIndex
        while currentIndex < text.endIndex {
            let c = text[currentIndex]
            if c == "\"" {
                result = String(text[start..<currentIndex])
                advance() // Skip closing quote
                return result
            }
            if c == "\\" {
                // Slower path for escaped strings: fallback to append
                result = String(text[start..<currentIndex])
                advance()
                if currentIndex < text.endIndex {
                    result.append(text[currentIndex])
                    advance()
                }
                while currentIndex < text.endIndex {
                    let ec = text[currentIndex]
                    if ec == "\"" {
                        advance()
                        return result
                    }
                    if ec == "\\" {
                        advance()
                        if currentIndex < text.endIndex {
                            result.append(text[currentIndex])
                            advance()
                        }
                    } else {
                        result.append(ec)
                        advance()
                    }
                }
                return result
            }
            advance()
        }
        return String(text[start..<currentIndex])
    }
    
    private func readNumber() -> Float? {
        let start = currentIndex
        while currentIndex < text.endIndex {
            let c = text[currentIndex]
            if c.isNumber || c == "-" || c == "+" || c == "." || c == "e" || c == "E" {
                advance()
            } else {
                break
            }
        }
        return Float(text[start..<currentIndex])
    }
    
    private func readUnquoted() -> String {
        let start = currentIndex
        while currentIndex < text.endIndex {
            let c = text[currentIndex]
            if c.isWhitespace || c.isNewline || c == "[" || c == "]" || c == "\"" || c == "#" {
                break
            }
            advance()
        }
        return String(text[start..<currentIndex])
    }
}

// MARK: - Parser

public class PBRTParser {
    private let lexer: PBRTLexer
    private var state: ParserState
    private var builder: SceneBuilder
    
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

    private func blackbodySpectrum(temperatureKelvin: Float, scale: Float = 1.0) -> Spectrumf {
        let T = max(1.0, temperatureKelvin)
        var samples: [Float] = []
        samples.reserveCapacity(((830 - 360) / 5 + 1) * 2)

        // Planck law in relative units (we normalize later).
        let c2: Float = 1.4387769e-2 // m*K
        var maxRadiance: Float = 0
        for lambdaNm in stride(from: 360, through: 830, by: 5) {
            let lambdaM = Float(lambdaNm) * 1e-9
            let l5 = pow(lambdaM, 5)
            let exponent = c2 / max(1e-12, lambdaM * T)
            let denom = max(1e-20, exp(exponent) - 1.0)
            let radiance = (1.0 / l5) / denom
            if radiance > maxRadiance { maxRadiance = radiance }
            samples.append(Float(lambdaNm))
            samples.append(radiance)
        }

        if maxRadiance > 0 {
            let invMax = scale / maxRadiance
            for i in stride(from: 1, to: samples.count, by: 2) {
                samples[i] *= invMax
            }
        }
        return Spectrumf.fromInterleavedSpectrum(samples)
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
        
        // Finalize Camera with correct aspect-ratio screenWindow
        // The CTM specifies WorldToCamera, but PerspectiveCamera expects CameraToWorld!
        let transform = state.cameraTransform.inverse()
        
        let aspectRatio = Float(state.filmResolution.x) / Float(state.filmResolution.y)
        let screenWindow = Bounds3f(Point3f(-aspectRatio, -1, 0), Point3f(aspectRatio, 1, 0))
        let camera: Camera
        
        print("[Parser] cameraType is: '\(state.cameraType)'")
        
        switch state.cameraType {
        case "orthographic":
            camera = OrthographicCamera(
                cameraToWorld: transform,
                screenWindow: screenWindow,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                lensRadius: 0,
                focalDistance: 10,
                fullResolution: state.filmResolution,
                mediumName: state.cameraMediumName
            )
        case "spherical":
            camera = SphericalCamera(
                cameraToWorld: transform,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                fullResolution: state.filmResolution,
                mediumName: state.cameraMediumName
            )
        default:
            camera = PerspectiveCamera(
                cameraToWorld: transform,
                screenWindow: screenWindow,
                shutterOpen: state.shutterOpen,
                shutterClose: state.shutterClose,
                lensRadius: 0,
                focalDistance: 10,
                fov: state.fov,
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
            let type = parseString()
            let cameraParams = parseParamList()
            state.cameraType = type
            state.cameraTransform = state.graphicsState.currentTransform
            if let fov = cameraParams["fov"] as? Float {
                state.fov = fov
            }
            if let medium = cameraParams["medium"] as? String {
                state.cameraMediumName = medium
            }
            if let open = cameraParams["shutteropen"] as? Float {
                state.shutterOpen = open
            }
            if let close = cameraParams["shutterclose"] as? Float {
                state.shutterClose = close
            }
            
        case "Film":
            let _ = parseString() // e.g., "image"
            let params = parseParamList()
            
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
            if let iso = params["iso"] as? Float, iso > 0 {
                state.filmSensorSettings.iso = iso
            }
            if let whiteBalance = params["whitebalance"] as? Float {
                state.filmSensorSettings.whiteBalance = whiteBalance
            }
            if let sensor = params["sensor"] as? String, !sensor.isEmpty {
                state.filmSensorSettings.sensorName = sensor.lowercased()
            }
            if let colorSpace = params["colorspace"] as? String, !colorSpace.isEmpty {
                state.filmSensorSettings.outputColorSpaceName = colorSpace.lowercased()
            }
            if let maxComponent = params["maxcomponentvalue"] as? Float, maxComponent > 0 {
                state.filmSensorSettings.maxComponentValue = maxComponent
            }
            
        case "LookAt":
            let ex = parseFloat(), ey = parseFloat(), ez = parseFloat()
            let lx = parseFloat(), ly = parseFloat(), lz = parseFloat()
            let ux = parseFloat(), uy = parseFloat(), uz = parseFloat()
            state.lookAt = (Point3f(ex, ey, ez), Point3f(lx, ly, lz), Vector3f(ux, uy, uz))
            let t = Transform.lookAt(eye: Point3f(ex, ey, ez), look: Point3f(lx, ly, lz), up: Vector3f(ux, uy, uz))
            state.concatTransform(t)
            
        case "WorldBegin":
            inWorldBlock = true
            state.graphicsState.currentTransform = Transform()
            
        // World Block
        case "AttributeBegin":
            state.attributeBegin()
        case "AttributeEnd":
            state.attributeEnd()
        case "TransformBegin":
            state.transformBegin()
        case "TransformEnd":
            state.transformEnd()
        case "Translate":
            state.translate(dx: parseFloat(), dy: parseFloat(), dz: parseFloat())
        case "Scale":
            state.scale(sx: parseFloat(), sy: parseFloat(), sz: parseFloat())
        case "Rotate":
            state.rotate(angle: parseFloat(), ax: parseFloat(), ay: parseFloat(), az: parseFloat())
        case "LightSource":
            let type = parseString()
            let params = parseParamList()
            builder.addLightSource(type: type, params: params)
        case "AreaLightSource":
            let type = parseString()
            var params = parseParamList()
            params["type"] = type
            state.graphicsState.currentAreaLight = params
        case "Material":
            let type = parseString()
            let params = parseParamList()
            state.graphicsState.currentMaterial = type
            let mat = builder.makeMaterial(type: type, params: params)
            builder.namedMaterials[type] = mat
        case "Texture":
            let name = parseString()
            let type = parseString()
            let texClass = parseString()
            let params = parseParamList()
            builder.addTexture(name: name, type: type, texClass: texClass, params: params)
        case "Shape":
            let type = parseString()
            let params = parseParamList()
            builder.addShape(type: type, params: params)

        // Named Materials
        case "MakeNamedMaterial":
            let name = parseString()
            let params = parseParamList()
            let matType = (params["type"] as? String) ?? "matte"
            let mat = builder.makeMaterial(type: matType, params: params)
            builder.namedMaterials[name] = mat
        case "NamedMaterial":
            let name = parseString()
            state.graphicsState.currentMaterial = name

        // Transform Directives
        case "ConcatTransform":
            let _ = lexer.nextToken() // consume '['
            var m = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
            for row in 0..<4 { for col in 0..<4 { m[row][col] = parseFloat() } }
            let _ = lexer.nextToken() // consume ']'
            
            // Auto-transpose column-major written matrices from specific exporters
            if m[3][3] == 1 && m[0][3] == 0 && m[1][3] == 0 && m[2][3] == 0 && (m[3][0] != 0 || m[3][1] != 0 || m[3][2] != 0) {
                var mt = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
                for r in 0..<4 { for c in 0..<4 { mt[r][c] = m[c][r] } }
                m = mt
            }
            state.concatTransform(Transform(Matrix4x4(m)))
        case "Transform":
            let _ = lexer.nextToken() // consume '['
            var m = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
            for row in 0..<4 { for col in 0..<4 { m[row][col] = parseFloat() } }
            let _ = lexer.nextToken() // consume ']'
            
            if m[3][3] == 1 && m[0][3] == 0 && m[1][3] == 0 && m[2][3] == 0 && (m[3][0] != 0 || m[3][1] != 0 || m[3][2] != 0) {
                var mt = [[Float]](repeating: [Float](repeating: 0, count: 4), count: 4)
                for r in 0..<4 { for c in 0..<4 { mt[r][c] = m[c][r] } }
                m = mt
            }
            state.graphicsState.currentTransform = Transform(Matrix4x4(m))

        // File Include
        case "Include":
            let includePath = parseString()
            let url: URL
            if includePath.hasPrefix("/") {
                url = URL(fileURLWithPath: includePath)
            } else if let baseURL = lexer.baseURL {
                url = baseURL.deletingLastPathComponent().appendingPathComponent(includePath)
            } else {
                url = URL(fileURLWithPath: includePath)
            }
            if let includeLexer = try? PBRTLexer(contentsOf: url) {
                let mediumCountBefore = builder.namedMedia.count
                let includeParser = PBRTParser(lexer: includeLexer, state: state, builder: builder)
                includeParser.parseWorld()
                // PBRT Include is textual insertion: trailing params after Include
                // belong to the last directive in the included file. Handle the common
                // case where MakeNamedMedium in the included file gets extra params
                // (e.g. sigma_a, sigma_s) specified after the Include line.
                if builder.namedMedia.count > mediumCountBefore {
                    if let peek = lexer.peekToken(), case .string(let s) = peek,
                       s.contains(" ") {
                        let trailingParams = parseParamList()
                        if !trailingParams.isEmpty {
                            // Find the most recently added medium and re-create it with merged params
                            let lastKey = builder.namedMedia.keys.sorted().last!
                            if let gm = builder.namedMedia[lastKey] as? GridMedium {
                                let sigma_a = (trailingParams["sigma_a"] as? Spectrumf) ?? gm.sigma_a
                                let sigma_s = (trailingParams["sigma_s"] as? Spectrumf) ?? gm.sigma_s
                                let g = (trailingParams["g"] as? Float) ?? gm.g
                                let scale = (trailingParams["scale"] as? Float) ?? gm.scale
                                let updated = GridMedium(sigma_a: sigma_a, sigma_s: sigma_s, g: g,
                                                         densityGrid: gm.densityGrid,
                                                         nx: gm.nx, ny: gm.ny, nz: gm.nz,
                                                         mediumToWorld: gm.mediumToWorld,
                                                         worldToMedium: gm.worldToMedium, scale: scale)
                                builder.namedMedia[lastKey] = updated
                                print("Merged trailing params into grid medium '\(lastKey)': sigma_a=\(sigma_a), sigma_s=\(sigma_s)")
                            } else if let hm = builder.namedMedia[lastKey] as? HomogeneousMedium {
                                let sigma_a = (trailingParams["sigma_a"] as? Spectrumf) ?? hm.sigma_a
                                let sigma_s = (trailingParams["sigma_s"] as? Spectrumf) ?? hm.sigma_s
                                let g = (trailingParams["g"] as? Float) ?? hm.g
                                let updated = HomogeneousMedium(sigma_a: sigma_a, sigma_s: sigma_s, g: g)
                                builder.namedMedia[lastKey] = updated
                                print("Merged trailing params into homogeneous medium '\(lastKey)'")
                            }
                        }
                    }
                }
            } else {
                print("Warning: Could not open include file: \(includePath)")
            }
            
        // Object Instancing
        case "ObjectBegin":
            let name = parseString()
            builder.activeInstanceName = name
            
        case "ObjectEnd":
            builder.activeInstanceName = nil
            
        case "ObjectInstance":
            let name = parseString()
            if let primitives = builder.instancedPrimitives[name] {
                // Determine whether it's a single primitive or multiple
                let prototype: Primitive
                if primitives.count == 1 {
                    prototype = primitives[0]
                } else {
                    prototype = BVHAccel(primitives: primitives)
                }
                
                let instance = InstancePrimitive(prototype: prototype, instanceToWorld: state.graphicsState.currentTransform)
                builder.primitives.append(instance)
            } else {
                print("Warning: ObjectInstance '\(name)' not found.")
            }

        case "Sampler":
            var name = ""
            if let next = lexer.peekToken(), case .string = next {
                name = parseString()
            }
            let params = parseParamList()
            builder.makeSampler(name: name, params: params)
            
        case "PixelFilter":
            var name = ""
            if let next = lexer.peekToken(), case .string = next {
                name = parseString()
            }
            let params = parseParamList()
            builder.makePixelFilter(name: name, params: params)
            
        case "MakeNamedMedium":
            var name = ""
            if let next = lexer.peekToken(), case .string = next {
                name = parseString()
            }
            let params = parseParamList()
            builder.makeNamedMedium(name: name, params: params)
            
        case "MediumInterface":
            var inside = ""
            var outside = ""
            if let next = lexer.peekToken(), case .string = next { inside = parseString() }
            if let next = lexer.peekToken(), case .string = next { outside = parseString() }
            builder.makeMediumInterface(inside: inside, outside: outside)
            
        // Gracefully skipped directives with warnings
        case "Option", "Accelerator":
            var name = ""
            if let next = lexer.peekToken(), case .string = next {
                name = parseString()
            }
            _ = parseParamList()
            builder.warnUnimplemented("\(directive) '\(name)'")
            
        case "Integrator":
            var name = ""
            if let next = lexer.peekToken(), case .string = next {
                name = parseString()
            }
            let params = parseParamList()
            builder.makeIntegrator(name: name, params: params)
            
        case "ColorSpace", "ActiveTransform":
            var name = ""
            if let next = lexer.peekToken(), case .string = next {
                name = parseString()
            }
            builder.warnUnimplemented("\(directive) '\(name)'")
            
        case "CoordSysTransform":
            var name = ""
            if let next = lexer.peekToken(), case .string = next {
                name = parseString()
            }
            if name == "camera" {
                state.graphicsState.currentTransform = state.cameraTransform
            } else {
                builder.warnUnimplemented("\(directive) '\(name)'")
            }
            
        case "Identity":
            state.graphicsState.currentTransform = Transform()
            
        case "ReverseOrientation":
            state.graphicsState.reverseOrientation.toggle()
            
        case "WorldEnd":
            builder.warnUnimplemented(directive)

        default:
            if let next = lexer.peekToken(), case .string = next {
                _ = parseString()
                _ = parseParamList()
            }
            builder.warnUnimplemented(directive)
        }
    }
    
    // MARK: - Parsers
    
    private func parseString() -> String {
        guard let token = lexer.nextToken(), case let .string(str) = token else {
            return ""
        }
        return str
    }
    
    private func parseFloat() -> Float {
        guard let token = lexer.nextToken(), case let .number(num) = token else {
            return 0.0
        }
        return num
    }
    
    private func parseParamList() -> [String: Any] {
        var params: [String: Any] = [:]
        
        while let peek = lexer.peekToken() {
            guard case let .string(paramDecl) = peek else {
                break // Not a param list item
            }
            
            _ = lexer.nextToken() // Consume the decl string
            
            // Param decl is "type name", e.g. "float radius"
            let parts = paramDecl.split(separator: " ", maxSplits: 1)
            if parts.count != 2 { continue }
            
            let type = String(parts[0])
            let name = String(parts[1])
            
            // Could be single value or array (bracketed)
            let next = lexer.peekToken()
            let isArray = (next == .leftBracket)
            if isArray {
                _ = lexer.nextToken()
            }
            
            switch type {
            case "integer":
                if isArray {
                    var vals: [Int] = []
                    while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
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
                    while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
                        vals.append(parseFloat())
                    }
                    params[name] = vals.count == 1 ? vals[0] : vals
                } else {
                    params[name] = parseFloat()
                }
            case "string":
                // Could be bracketed or bare
                if isArray {
                    // consume the string inside brackets, store as String
                    params[name] = parseString()
                } else {
                    params[name] = parseString()
                }
            case "bool":
                let boolStr = parseString()
                params[name] = (boolStr == "true")
            case "color", "rgb":
                // Color always reads 3 floats (optionally bracketed)
                let r = parseFloat()
                let g = parseFloat()
                let b = parseFloat()
                params[name] = Spectrumf(values: [r, g, b, 1.0])
            case "point", "point3": // Point3
                if isArray {
                    var vals: [Point3f] = []
                    while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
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
                    while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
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
                    while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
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
            case "point2": // UV arrays
                if isArray {
                    var vals: [(u: Float, v: Float)] = []
                    while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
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
                    if case .string = lexer.peekToken() {
                        var vals: [String] = []
                        while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
                            vals.append(parseString())
                        }
                        params[name] = vals.count == 1 ? vals[0] : vals
                    } else {
                        var vals: [Float] = []
                        while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
                            vals.append(parseFloat())
                        }
                        params[name] = spectrumFromNumericValues(vals)
                    }
                } else {
                    if case .string = lexer.peekToken() {
                        params[name] = parseString()
                    } else {
                        params[name] = Spectrumf(constant: parseFloat())
                    }
                }
            case "blackbody":
                if isArray {
                    var vals: [Float] = []
                    while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
                        vals.append(parseFloat())
                    }
                    if vals.count == 1 {
                        params[name] = blackbodySpectrum(temperatureKelvin: vals[0], scale: 1.0)
                    } else if vals.count == 2 {
                        params[name] = blackbodySpectrum(temperatureKelvin: vals[0], scale: vals[1])
                    }
                } else {
                    let temp = parseFloat()
                    params[name] = blackbodySpectrum(temperatureKelvin: temp, scale: 1.0)
                }
                params["__blackbody_\(name)"] = true
            default:
                // Skip unhandled type values
                if isArray {
                    while lexer.peekToken() != .rightBracket && lexer.peekToken() != nil {
                        _ = lexer.nextToken()
                    }
                } else {
                    _ = lexer.nextToken()
                }
            }
            
            if isArray {
                // Ensure right bracket
                if lexer.peekToken() == .rightBracket {
                    _ = lexer.nextToken()
                }
            }
        }
        return params
    }
}
