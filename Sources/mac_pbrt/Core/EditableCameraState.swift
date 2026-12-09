import Foundation
import Observation
import simd

enum CameraType: String, CaseIterable {
    case perspective
    case orthographic
    case spherical
}

@Observable
final class EditableCameraState: @unchecked Sendable {
    var cameraType: CameraType
    var eyeX: Float
    var eyeY: Float
    var eyeZ: Float
    var lookAtX: Float
    var lookAtY: Float
    var lookAtZ: Float
    var upX: Float
    var upY: Float
    var upZ: Float
    var fov: Float
    var lensRadius: Float
    var focalDistance: Float

    // Preserved values for reconstruction
    let shutterOpen: Float
    let shutterClose: Float
    let fullResolution: (x: Int, y: Int)
    let mediumName: String
    let cameraXFlipped: Bool

    init(from camera: Camera) {
        shutterOpen = camera.shutterOpen
        shutterClose = camera.shutterClose
        mediumName = camera.mediumName
        cameraXFlipped = camera.cameraToWorld.swapsHandedness

        // Determine camera type and extract type-specific properties
        if let perspective = camera as? PerspectiveCamera {
            cameraType = .perspective
            fullResolution = perspective.fullResolution
            lensRadius = perspective.lensRadius
            focalDistance = perspective.focalDistance
            // Extract FOV from cameraToScreen: fov = 2 * atan(1 / m[0][0]) * 180 / pi
            let m00 = perspective.cameraToScreen.m.m[0][0]
            fov = m00 > 0 ? 2.0 * atan(1.0 / m00) * 180.0 / .pi : 45.0
        } else if let ortho = camera as? OrthographicCamera {
            cameraType = .orthographic
            fullResolution = ortho.fullResolution
            lensRadius = ortho.lensRadius
            focalDistance = ortho.focalDistance
            fov = 45.0 // Not applicable for orthographic
        } else if let spherical = camera as? SphericalCamera {
            cameraType = .spherical
            fullResolution = spherical.fullResolution
            lensRadius = 0
            focalDistance = 1
            fov = 45.0 // Not applicable for spherical
        } else {
            cameraType = .perspective
            fullResolution = (400, 300)
            lensRadius = 0
            focalDistance = 1
            fov = 45.0
        }

        // Decompose cameraToWorld matrix
        // Column layout from Transform.lookAt:
        //   col 0 = left, col 1 = up, col 2 = forward(dir), col 3 = eye
        let m = camera.cameraToWorld.m
        let ex = m.m[0][3], ey = m.m[1][3], ez = m.m[2][3]
        eyeX = ex
        eyeY = ey
        eyeZ = ez

        lookAtX = ex + m.m[0][2]
        lookAtY = ey + m.m[1][2]
        lookAtZ = ez + m.m[2][2]

        upX = m.m[0][1]
        upY = m.m[1][1]
        upZ = m.m[2][1]
    }

    // MARK: - Snapshot / Restore

    struct Snapshot {
        let cameraType: CameraType
        let eyeX, eyeY, eyeZ: Float
        let lookAtX, lookAtY, lookAtZ: Float
        let upX, upY, upZ: Float
        let fov, lensRadius, focalDistance: Float
    }

    func snapshot() -> Snapshot {
        Snapshot(cameraType: cameraType,
                 eyeX: eyeX, eyeY: eyeY, eyeZ: eyeZ,
                 lookAtX: lookAtX, lookAtY: lookAtY, lookAtZ: lookAtZ,
                 upX: upX, upY: upY, upZ: upZ,
                 fov: fov, lensRadius: lensRadius, focalDistance: focalDistance)
    }

    func updateFromPreview(eye: simd_float3, lookAt: simd_float3, up: simd_float3, fov: Float) {
        eyeX = eye.x; eyeY = eye.y; eyeZ = eye.z
        lookAtX = lookAt.x; lookAtY = lookAt.y; lookAtZ = lookAt.z
        upX = up.x; upY = up.y; upZ = up.z
        self.fov = fov
    }

    func restore(from s: Snapshot) {
        cameraType = s.cameraType
        eyeX = s.eyeX; eyeY = s.eyeY; eyeZ = s.eyeZ
        lookAtX = s.lookAtX; lookAtY = s.lookAtY; lookAtZ = s.lookAtZ
        upX = s.upX; upY = s.upY; upZ = s.upZ
        fov = s.fov; lensRadius = s.lensRadius; focalDistance = s.focalDistance
    }

    func reconstructCamera() -> Camera {
        let eye = Point3f(eyeX, eyeY, eyeZ)
        let look = Point3f(lookAtX, lookAtY, lookAtZ)
        let up = Vector3f(upX, upY, upZ)

        // lookAt returns worldToCamera; we need cameraToWorld = inverse
        var cameraToWorld = Transform.lookAt(eye: eye, look: look, up: up).inverse()
        if cameraXFlipped {
            cameraToWorld = cameraToWorld * Transform.scale(-1, 1, 1)
        }

        let aspect = Float(fullResolution.x) / Float(fullResolution.y)
        let screenWindow: Bounds3f
        if aspect > 1 {
            screenWindow = Bounds3f(Point3f(-aspect, -1, 0), Point3f(aspect, 1, 0))
        } else {
            screenWindow = Bounds3f(Point3f(-1, -1 / aspect, 0), Point3f(1, 1 / aspect, 0))
        }

        switch cameraType {
        case .perspective:
            return PerspectiveCamera(
                cameraToWorld: cameraToWorld,
                screenWindow: screenWindow, usesFilmAspect: true,
                shutterOpen: shutterOpen,
                shutterClose: shutterClose,
                lensRadius: lensRadius,
                focalDistance: focalDistance,
                fov: fov,
                fullResolution: fullResolution,
                mediumName: mediumName
            )
        case .orthographic:
            return OrthographicCamera(
                cameraToWorld: cameraToWorld,
                screenWindow: screenWindow, usesFilmAspect: true,
                shutterOpen: shutterOpen,
                shutterClose: shutterClose,
                lensRadius: lensRadius,
                focalDistance: focalDistance,
                fullResolution: fullResolution,
                mediumName: mediumName
            )
        case .spherical:
            return SphericalCamera(
                cameraToWorld: cameraToWorld,
                shutterOpen: shutterOpen,
                shutterClose: shutterClose,
                fullResolution: fullResolution,
                mapping: .equalarea,
                mediumName: mediumName
            )
        }
    }
}
