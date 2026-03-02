import Foundation
import Observation

enum CameraType: String, CaseIterable {
    case perspective
    case orthographic
    case spherical
}

@Observable
final class EditableCameraState {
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

    init(from camera: Camera) {
        shutterOpen = camera.shutterOpen
        shutterClose = camera.shutterClose
        mediumName = camera.mediumName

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

    func reconstructCamera() -> Camera {
        let eye = Point3f(eyeX, eyeY, eyeZ)
        let look = Point3f(lookAtX, lookAtY, lookAtZ)
        let up = Vector3f(upX, upY, upZ)

        // lookAt returns worldToCamera; we need cameraToWorld = inverse
        let cameraToWorld = Transform.lookAt(eye: eye, look: look, up: up).inverse()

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
                screenWindow: screenWindow,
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
                screenWindow: screenWindow,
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
                mediumName: mediumName
            )
        }
    }
}
