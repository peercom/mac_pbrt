import simd
import Foundation

/// Pure-math orbit camera controller. Holds azimuth/elevation/distance/pivot state
/// and produces SceneKit and PBRT-convention transforms.
final class PreviewCameraController {

    // MARK: - State

    var pivot: simd_float3      // The lookAt / orbit center
    var distance: Float         // Distance from pivot
    var azimuth: Float          // Radians, around Y axis
    var elevation: Float        // Radians, clamped ±89°
    var fov: Float              // Degrees (perspective)

    // MARK: - Constants

    private static let maxElevation: Float = 89.0 * .pi / 180.0
    private static let minDistance: Float = 0.01

    // flipZX is self-inverse: diag(-1, 1, -1, 1)
    static let flipZX = simd_float4x4(columns: (
        simd_float4(-1, 0, 0, 0),
        simd_float4(0, 1, 0, 0),
        simd_float4(0, 0, -1, 0),
        simd_float4(0, 0, 0, 1)
    ))

    // MARK: - Init

    /// Initialize from PBRT camera vectors (eye, lookAt, up).
    init(eye: simd_float3, lookAt: simd_float3, up: simd_float3, fov: Float = 45) {
        self.pivot = lookAt
        self.fov = fov

        let offset = eye - lookAt
        self.distance = max(simd_length(offset), Self.minDistance)

        // Decompose offset into spherical coordinates
        // azimuth = angle around Y, elevation = angle above XZ plane
        let dir = simd_normalize(offset)
        self.elevation = asin(simd_clamp(dir.y, -1, 1))
        self.azimuth = atan2(dir.x, dir.z)
    }

    // MARK: - Computed eye position

    var eye: simd_float3 {
        let cosE = cos(elevation)
        let offset = simd_float3(
            sin(azimuth) * cosE,
            sin(elevation),
            cos(azimuth) * cosE
        )
        return pivot + distance * offset
    }

    // MARK: - Camera basis vectors (PBRT convention)

    /// Forward direction (from eye toward pivot)
    private var forward: simd_float3 {
        simd_normalize(pivot - eye)
    }

    /// Right vector (PBRT convention)
    private var right: simd_float3 {
        simd_normalize(simd_cross(forward, simd_float3(0, 1, 0)))
    }

    /// Up vector (PBRT convention)
    private var up: simd_float3 {
        simd_normalize(simd_cross(right, forward))
    }

    // MARK: - PBRT vectors for writing back to EditableCameraState

    var pbrtEye: simd_float3 { eye }
    var pbrtLookAt: simd_float3 { pivot }
    var pbrtUp: simd_float3 { up }

    // MARK: - SceneKit transform

    /// Build the SceneKit camera transform: pbrtCameraToWorld * flipZX
    var sceneKitTransform: simd_float4x4 {
        // Build PBRT cameraToWorld from eye/lookAt/up
        let f = forward
        let r = right
        let u = up
        let e = eye

        // cameraToWorld columns: [right, up, forward, eye]
        // (matches PBRT Transform::lookAt inverse convention)
        let cameraToWorld = simd_float4x4(columns: (
            simd_float4(r.x, r.y, r.z, 0),
            simd_float4(u.x, u.y, u.z, 0),
            simd_float4(f.x, f.y, f.z, 0),
            simd_float4(e.x, e.y, e.z, 1)
        ))

        return cameraToWorld * Self.flipZX
    }

    // MARK: - Controls

    func orbit(deltaX: Float, deltaY: Float, sensitivity: Float = 0.005) {
        azimuth -= deltaX * sensitivity
        elevation += deltaY * sensitivity
        elevation = simd_clamp(elevation, -Self.maxElevation, Self.maxElevation)
    }

    func pan(deltaX: Float, deltaY: Float, viewportSize: CGSize) {
        // Scale pan by distance so it feels consistent at different zoom levels
        let scale = distance * tan(fov * .pi / 360.0) / Float(max(viewportSize.height, 1)) * 2.0
        let r = right
        let u = up
        pivot -= r * deltaX * scale
        pivot += u * deltaY * scale
    }

    func zoom(delta: Float, sensitivity: Float = 0.003) {
        distance *= (1.0 - delta * sensitivity)
        distance = max(distance, Self.minDistance)
    }

    func frameAll(boundsMin: simd_float3, boundsMax: simd_float3) {
        let center = (boundsMin + boundsMax) * 0.5
        let extent = boundsMax - boundsMin
        let radius = simd_length(extent) * 0.5

        pivot = center
        let halfFovRad = fov * .pi / 360.0
        distance = max(radius / tan(halfFovRad) * 1.5, Self.minDistance)
    }
}
