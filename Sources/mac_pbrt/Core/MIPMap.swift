import Foundation
import AppKit

public enum ImageWrapMode {
    case repeatMode, black, clamp
}

public enum ImageTextureChannel: String {
    case red
    case alpha
}

nonisolated(unsafe) fileprivate var mipmapCacheQueue = DispatchQueue(label: "MIPMapCacheQueue")
nonisolated(unsafe) fileprivate var mipmapDataCache: [String: Any] = [:]
nonisolated(unsafe) fileprivate var mipmapResCache: [String: (width: Int, height: Int)] = [:]

/// Clear the global MIPMap CPU texture cache. Call after GPU upload to free CPU-side pixel data.
public func clearMIPMapCache() {
    mipmapCacheQueue.sync {
        let entryCount = mipmapDataCache.count
        mipmapDataCache.removeAll()
        mipmapResCache.removeAll()
        print("[Memory] Cleared MIPMap CPU cache (\(entryCount) entries)")
    }
}

public class MIPMap<T> {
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
    private let convert: (Spectrumf) -> T

    public init(filename: String, wrapMode: ImageWrapMode = .repeatMode, scale: Float = 1.0, cacheTag: String = "", disableFiltering: Bool = false, disableImageTextures: Bool = false, convert: @escaping (Spectrumf) -> T) {
        self.filename = filename
        self.wrapMode = wrapMode
        self.scale = scale
        self.cacheTag = cacheTag
        self.disableFiltering = disableFiltering
        self.disableImageTextures = disableImageTextures
        self.convert = convert
        self.fallback = convert(Spectrumf(constant: 0))
    }

    /// Initialize a MIPMap with pre-loaded pixel data (used by LoomReader).
    public init(data: [T], width: Int, height: Int, wrapMode: ImageWrapMode = .repeatMode, filename: String = "", scale: Float = 1.0, cacheTag: String = "", disableFiltering: Bool = false, disableImageTextures: Bool = false, convert: @escaping (Spectrumf) -> T) {
        self.filename = filename
        self.wrapMode = wrapMode
        self.scale = scale
        self.cacheTag = cacheTag
        self.disableFiltering = disableFiltering
        self.disableImageTextures = disableImageTextures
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

        let cacheKey = "\(filename)_\(scale)_\(cacheTag)_\(disableImageTextures)_\(T.self)"
        var loadedFromCache = false
        mipmapCacheQueue.sync {
            if let cachedData = mipmapDataCache[cacheKey] as? [T], let cachedRes = mipmapResCache[cacheKey] {
                self.data = cachedData
                self.resolution = cachedRes
                loadedFromCache = true
            }
        }

        if loadedFromCache {
            print("MIPMap: Loaded texture from cache: \(filename)")
            return
        }

        let url: URL
        if filename.hasPrefix("file://") || filename.hasPrefix("http") {
            url = URL(string: filename)!
        } else {
            url = URL(fileURLWithPath: filename)
        }

        print("MIPMap: Loading texture from \(url.path)")
        guard let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            print("Warning: Could not load texture at \(filename). Using fallback.")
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

                    let r = Float(ptr[i]) / 255.0
                    let g = (bytesPerPixel > 1) ? Float(ptr[i+1]) / 255.0 : r
                    let b = (bytesPerPixel > 2) ? Float(ptr[i+2]) / 255.0 : r
                    let a = (bytesPerPixel > 3) ? Float(ptr[i+3]) / 255.0 : 1.0

                    sum = sum + Spectrumf(values: [r * scale, g * scale, b * scale, a])
                }
            }
            let invCount = 1.0 / Float(max(1, width * height))
            self.data = [convert(sum * invCount)]
            self.resolution = (1, 1)
            print("MIPMap: Image textures disabled; collapsed \(width)x\(height) texture to 1x1 average.")
        } else {
            var texData = [T]()
            texData.reserveCapacity(width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let i = (y * bitmapRep.bytesPerRow) + (x * bytesPerPixel)

                    let r = Float(ptr[i]) / 255.0
                    let g = (bytesPerPixel > 1) ? Float(ptr[i+1]) / 255.0 : r
                    let b = (bytesPerPixel > 2) ? Float(ptr[i+2]) / 255.0 : r
                    let a = (bytesPerPixel > 3) ? Float(ptr[i+3]) / 255.0 : 1.0

                    let spec = Spectrumf(values: [r * scale, g * scale, b * scale, a])
                    texData.append(convert(spec))
                }
            }
            self.data = texData
            print("MIPMap: Successfully loaded \(width)x\(height) texture.")
        }

        mipmapCacheQueue.sync {
            mipmapDataCache[cacheKey] = self.data
            mipmapResCache[cacheKey] = self.resolution
        }
    }

    public func lookup(s: Float, t: Float) -> T {
        loadIfNeeded()
        if resolution.width == 0 { return fallback }

        var st = (s: s, t: t)

        switch wrapMode {
        case .repeatMode:
            st.s = st.s - floor(st.s)
            st.t = st.t - floor(st.t)
        case .clamp:
            st.s = max(0, min(1, st.s))
            st.t = max(0, min(1, st.t))
        case .black:
            if st.s < 0 || st.s > 1 || st.t < 0 || st.t > 1 { return fallback }
        }

        let tx = max(0, min(resolution.width - 1, Int(st.s * Float(resolution.width))))
        // PBRT textures are usually origin lower-left, NSImage is upper-left
        let ty = max(0, min(resolution.height - 1, Int((1.0 - st.t) * Float(resolution.height))))

        return data[ty * resolution.width + tx]
    }
}

public class ImageTexture<T>: Texture<T> {
    public let filename: String
    public let mapping: TextureMapping2D
    public let mipmap: MIPMap<T>
    public let channelHint: ImageTextureChannel

    public init(mapping: TextureMapping2D, filename: String, wrapMode: ImageWrapMode = .repeatMode, scale: Float = 1.0, channelHint: ImageTextureChannel = .red, disableFiltering: Bool = false, disableImageTextures: Bool = false, convert: @escaping (Spectrumf) -> T) {
        self.filename = filename
        self.mapping = mapping
        self.channelHint = channelHint
        self.mipmap = MIPMap(filename: filename, wrapMode: wrapMode, scale: scale, cacheTag: channelHint.rawValue, disableFiltering: disableFiltering, disableImageTextures: disableImageTextures, convert: convert)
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
