import Foundation
import AppKit

public enum ImageWrapMode {
    case repeatMode, black, clamp
}

public enum ImageTextureChannel: String {
    case red
    case alpha
    /// Mean of R, G and B: pbrt-v4's float lookup for images without an alpha channel.
    case average
}

public enum ImageTextureEncoding: Equatable, CustomStringConvertible {
    case linear
    case sRGB
    case gamma(Float)

    public var description: String {
        switch self {
        case .linear:
            return "linear"
        case .sRGB:
            return "sRGB"
        case .gamma(let gamma):
            return "gamma \(gamma)"
        }
    }

    public var usesSRGBTextureSampling: Bool {
        if case .sRGB = self { return true }
        return false
    }

    /// File types PBRT v4 reads as floating-point, linear data (util/image.cpp).
    private static let linearFloatExtensions: Set<String> = ["exr", "pfm", "hdr"]

    /// PBRT v4 defaults image textures to sRGB; only float formats are linear.
    public static func `default`(for filename: String) -> ImageTextureEncoding {
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        return linearFloatExtensions.contains(ext) ? .linear : .sRGB
    }

    public static func parse(_ value: Any?, filename: String) -> ImageTextureEncoding {
        // PBRT v4 only honours "encoding" for PNG. Float formats are always
        // linear and every other 8-bit format (JPG, TGA, BMP, ...) is always
        // decoded as sRGB.
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        guard ext == "png", let raw = value as? String else {
            return .default(for: filename)
        }
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered == "srgb" {
            return .sRGB
        }
        if lowered == "linear" {
            return .linear
        }
        if lowered.hasPrefix("gamma") {
            let pieces = lowered.split(separator: " ")
            if pieces.count == 2, let gamma = Float(pieces[1]), gamma > 0 {
                return .gamma(gamma)
            }
        }
        DiagnosticsLogger().log("Warning: Unknown image texture encoding '\(raw)' for \(filename); using PBRT default.")
        return .default(for: filename)
    }
}

@inline(__always)
private func sRGBToLinear(_ x: Float) -> Float {
    let v = max(0, min(1, x))
    if v <= 0.04045 {
        return v / 12.92
    }
    return pow((v + 0.055) / 1.055, 2.4)
}

@inline(__always)
private func encodedToLinear(_ x: Float, encoding: ImageTextureEncoding) -> Float {
    switch encoding {
    case .linear:
        return x
    case .sRGB:
        return sRGBToLinear(x)
    case .gamma(let gamma):
        return pow(max(0, x), gamma)
    }
}

private final class MIPMapCPUCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (data: Any, resolution: (width: Int, height: Int))] = [:]

    func value<T>(for key: String, as type: T.Type) -> (data: [T], resolution: (width: Int, height: Int))? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key], let typedData = entry.data as? [T] else {
            return nil
        }
        return (typedData, entry.resolution)
    }

    func insert<T>(_ data: [T], resolution: (width: Int, height: Int), for key: String) {
        lock.lock()
        entries[key] = (data, resolution)
        lock.unlock()
    }

    func clear() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let entryCount = entries.count
        entries.removeAll()
        return entryCount
    }
}

private let mipmapCPUCache = MIPMapCPUCache()

public protocol MIPMapSample {
    static var textureFallback: Self { get }
    static func interpolated(_ a: Self, _ b: Self, t: Float) -> Self
}

extension Float: MIPMapSample {
    public static var textureFallback: Float { 0 }

    public static func interpolated(_ a: Float, _ b: Float, t: Float) -> Float {
        a * (1.0 - t) + b * t
    }
}

extension Spectrumf: MIPMapSample {
    public static var textureFallback: Spectrumf { Spectrumf(constant: 0) }

    public static func interpolated(_ a: Spectrumf, _ b: Spectrumf, t: Float) -> Spectrumf {
        a * (1.0 - t) + b * t
    }
}

/// Clear the global MIPMap CPU texture cache. Call after GPU upload to free CPU-side pixel data.
public func clearMIPMapCache() {
    let entryCount = mipmapCPUCache.clear()
    DiagnosticsLogger().log("[Memory] Cleared MIPMap CPU cache (\(entryCount) entries)")
}

public class MIPMap<T: MIPMapSample> {
    public private(set) var resolution: (width: Int, height: Int) = (0, 0)
    public private(set) var data: [T] = []
    public let wrapMode: ImageWrapMode
    private let fallback: T
    private var isLoaded = false
    public let filename: String
    public let scale: Float
    public let cacheTag: String
    public let disableFiltering: Bool
    public let disableImageTextures: Bool
    public let encoding: ImageTextureEncoding
    private let convert: (Spectrumf) -> T

    public init(filename: String, wrapMode: ImageWrapMode = .repeatMode, scale: Float = 1.0, cacheTag: String = "", disableFiltering: Bool = false, disableImageTextures: Bool = false, encoding: ImageTextureEncoding? = nil, convert: @escaping (Spectrumf) -> T) {
        self.filename = filename
        self.wrapMode = wrapMode
        self.scale = scale
        self.cacheTag = cacheTag
        self.disableFiltering = disableFiltering
        self.disableImageTextures = disableImageTextures
        self.encoding = encoding ?? .default(for: filename)
        self.convert = convert
        self.fallback = convert(Spectrumf(constant: 0))
    }

    /// Initialize a MIPMap with pre-loaded pixel data (used by LoomReader).
    public init(data: [T], width: Int, height: Int, wrapMode: ImageWrapMode = .repeatMode, filename: String = "", scale: Float = 1.0, cacheTag: String = "", disableFiltering: Bool = false, disableImageTextures: Bool = false, encoding: ImageTextureEncoding? = nil, convert: @escaping (Spectrumf) -> T) {
        self.filename = filename
        self.wrapMode = wrapMode
        self.scale = scale
        self.cacheTag = cacheTag
        self.disableFiltering = disableFiltering
        self.disableImageTextures = disableImageTextures
        self.encoding = encoding ?? .linear
        self.convert = convert
        self.fallback = convert(Spectrumf(constant: 0))
        self.data = data
        self.resolution = (width, height)
        self.isLoaded = true
    }

    private func loadIfNeeded() {
        guard !isLoaded else { return }
        // Set flag first to avoid re-entry
        isLoaded = true

        let cacheKey = "\(filename)_\(scale)_\(cacheTag)_\(disableImageTextures)_\(encoding)_\(T.self)"
        if let cached = mipmapCPUCache.value(for: cacheKey, as: T.self) {
            data = cached.data
            resolution = cached.resolution
            DiagnosticsLogger().log(.debug, "MIPMap: Loaded texture from cache: \(filename)")
            return
        }

        let url: URL
        if filename.hasPrefix("file://") || filename.hasPrefix("http") {
            guard let parsedURL = URL(string: filename) else {
                DiagnosticsLogger().log("Warning: Invalid texture URL '\(filename)'. Using fallback.")
                return
            }
            url = parsedURL
        } else {
            url = URL(fileURLWithPath: filename)
        }

        DiagnosticsLogger().log(.debug, "MIPMap: Loading texture from \(url.path)")
        guard let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            DiagnosticsLogger().log("Warning: Could not load texture at \(filename). Using fallback.")
            return
        }

        let width = cgImage.width
        let height = cgImage.height
        self.resolution = (width, height)

        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        guard let ptr = bitmapRep.bitmapData else { return }

        let bytesPerPixel = bitmapRep.bitsPerPixel / 8

        if disableImageTextures {
            var sum = Spectrumf(values: [0, 0, 0, 0])
            for y in 0..<height {
                for x in 0..<width {
                    let i = (y * bitmapRep.bytesPerRow) + (x * bytesPerPixel)

                    let encodedR = Float(ptr[i]) / 255.0
                    let encodedG = (bytesPerPixel > 1) ? Float(ptr[i+1]) / 255.0 : encodedR
                    let encodedB = (bytesPerPixel > 2) ? Float(ptr[i+2]) / 255.0 : encodedR
                    let r = encodedToLinear(encodedR, encoding: encoding)
                    let g = encodedToLinear(encodedG, encoding: encoding)
                    let b = encodedToLinear(encodedB, encoding: encoding)
                    let a = (bytesPerPixel > 3) ? Float(ptr[i+3]) / 255.0 : 1.0

                    sum = sum + Spectrumf(values: [r * scale, g * scale, b * scale, a])
                }
            }
            let invCount = 1.0 / Float(max(1, width * height))
            self.data = [convert(sum * invCount)]
            self.resolution = (1, 1)
            DiagnosticsLogger().log(.debug, "MIPMap: Image textures disabled; collapsed \(width)x\(height) texture to 1x1 average.")
        } else {
            var texData = [T]()
            texData.reserveCapacity(width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let i = (y * bitmapRep.bytesPerRow) + (x * bytesPerPixel)

                    let encodedR = Float(ptr[i]) / 255.0
                    let encodedG = (bytesPerPixel > 1) ? Float(ptr[i+1]) / 255.0 : encodedR
                    let encodedB = (bytesPerPixel > 2) ? Float(ptr[i+2]) / 255.0 : encodedR
                    let r = encodedToLinear(encodedR, encoding: encoding)
                    let g = encodedToLinear(encodedG, encoding: encoding)
                    let b = encodedToLinear(encodedB, encoding: encoding)
                    let a = (bytesPerPixel > 3) ? Float(ptr[i+3]) / 255.0 : 1.0

                    let spec = Spectrumf(values: [r * scale, g * scale, b * scale, a])
                    texData.append(convert(spec))
                }
            }
            self.data = texData
            DiagnosticsLogger().log(.debug, "MIPMap: Successfully loaded \(width)x\(height) texture.")
        }

        mipmapCPUCache.insert(data, resolution: resolution, for: cacheKey)
    }

    public func lookup(s: Float, t: Float) -> T {
        loadIfNeeded()
        if resolution.width == 0 { return fallback }

        if disableFiltering || resolution.width == 1 || resolution.height == 1 {
            let tx = Int(floor(s * Float(resolution.width)))
            // PBRT textures are usually origin lower-left, NSImage is upper-left
            let ty = Int(floor((1.0 - t) * Float(resolution.height)))
            return texel(x: tx, y: ty)
        }

        let x = s * Float(resolution.width) - 0.5
        let y = (1.0 - t) * Float(resolution.height) - 0.5
        let x0 = Int(floor(x))
        let y0 = Int(floor(y))
        let dx = x - Float(x0)
        let dy = y - Float(y0)

        let p00 = texel(x: x0, y: y0)
        let p10 = texel(x: x0 + 1, y: y0)
        let p01 = texel(x: x0, y: y0 + 1)
        let p11 = texel(x: x0 + 1, y: y0 + 1)

        let row0 = lerp(p00, p10, dx)
        let row1 = lerp(p01, p11, dx)
        return lerp(row0, row1, dy)
    }

    private func texel(x: Int, y: Int) -> T {
        var ix = x
        var iy = y
        switch wrapMode {
        case .repeatMode:
            ix = ((ix % resolution.width) + resolution.width) % resolution.width
            iy = ((iy % resolution.height) + resolution.height) % resolution.height
        case .clamp:
            ix = max(0, min(resolution.width - 1, ix))
            iy = max(0, min(resolution.height - 1, iy))
        case .black:
            if ix < 0 || ix >= resolution.width || iy < 0 || iy >= resolution.height {
                return fallback
            }
        }

        return data[iy * resolution.width + ix]
    }

    private func lerp(_ a: T, _ b: T, _ t: Float) -> T {
        T.interpolated(a, b, t: t)
    }
}

public class ImageTexture<T: MIPMapSample>: Texture<T> {
    public let filename: String
    public let mapping: TextureMapping2D
    public let mipmap: MIPMap<T>
    public let channelHint: ImageTextureChannel

    public init(mapping: TextureMapping2D, filename: String, wrapMode: ImageWrapMode = .repeatMode, scale: Float = 1.0, channelHint: ImageTextureChannel = .red, disableFiltering: Bool = false, disableImageTextures: Bool = false, encoding: ImageTextureEncoding? = nil, convert: @escaping (Spectrumf) -> T) {
        self.filename = filename
        self.mapping = mapping
        self.channelHint = channelHint
        self.mipmap = MIPMap(filename: filename, wrapMode: wrapMode, scale: scale, cacheTag: channelHint.rawValue, disableFiltering: disableFiltering, disableImageTextures: disableImageTextures, encoding: encoding, convert: convert)
        super.init()
    }

    /// Initialize with a pre-loaded MIPMap (used by LoomReader).
    public init(mapping: TextureMapping2D, mipmap: MIPMap<T>, filename: String, channelHint: ImageTextureChannel = .red) {
        self.filename = filename
        self.mapping = mapping
        self.mipmap = mipmap
        self.channelHint = channelHint
        super.init()
    }

    public override func evaluate(si: SurfaceInteraction) -> T {
        let m = mapping.map(si: si)
        return mipmap.lookup(s: m.s, t: m.t)
    }
}
