import Foundation
import Observation
import simd

enum EditableLightType: String, CaseIterable {
    case point
    case distant
    case spot
    case projection
    case goniometric
    case infiniteArea
    case imageInfinite
    case diffuseArea
}

@Observable
final class EditableLightState: Identifiable, @unchecked Sendable {
    let id: String
    let lightType: EditableLightType

    // Position (point, spot, goniometric, projection)
    var positionX: Float = 0
    var positionY: Float = 0
    var positionZ: Float = 0

    // Direction (distant, spot)
    var directionX: Float = 0
    var directionY: Float = 1
    var directionZ: Float = 0

    // Color/intensity RGB (all types)
    var colorR: Float = 1
    var colorG: Float = 1
    var colorB: Float = 1

    // Spot-specific
    var totalWidthDeg: Float = 45
    var falloffStartDeg: Float = 30

    // Projection-specific
    var fov: Float = 45

    // Area-specific
    var twoSided: Bool = false

    // Preserved read-only values for reconstruction
    let originalTransform: Transform?
    let texMapName: String
    let shape: Shape?
    let filename: String?
    let lightToWorld: Transform?

    // ImageInfiniteLight preserved data (opaque — we just keep the original object)
    private let originalLight: Light

    init(from light: Light, id: String) {
        self.id = id
        self.originalLight = light

        if let point = light as? PointLight {
            lightType = .point
            positionX = point.pLight.x
            positionY = point.pLight.y
            positionZ = point.pLight.z
            colorR = point.i.values[0]
            colorG = point.i.values[1]
            colorB = point.i.values[2]
            originalTransform = nil
            texMapName = ""
            shape = nil
            filename = nil
            lightToWorld = nil

        } else if let distant = light as? DistantLight {
            lightType = .distant
            directionX = distant.wLight.x
            directionY = distant.wLight.y
            directionZ = distant.wLight.z
            colorR = distant.l.values[0]
            colorG = distant.l.values[1]
            colorB = distant.l.values[2]
            originalTransform = nil
            texMapName = ""
            shape = nil
            filename = nil
            lightToWorld = nil

        } else if let spot = light as? SpotLight {
            lightType = .spot
            positionX = spot.pLight.x
            positionY = spot.pLight.y
            positionZ = spot.pLight.z
            directionX = spot.wLight.x
            directionY = spot.wLight.y
            directionZ = spot.wLight.z
            colorR = spot.I.values[0]
            colorG = spot.I.values[1]
            colorB = spot.I.values[2]
            totalWidthDeg = acos(spot.cosTotalWidth) * 180.0 / .pi
            falloffStartDeg = acos(spot.cosFalloffStart) * 180.0 / .pi
            originalTransform = nil
            texMapName = ""
            shape = nil
            filename = nil
            lightToWorld = nil

        } else if let projection = light as? ProjectionLight {
            lightType = .projection
            positionX = projection.pLight.x
            positionY = projection.pLight.y
            positionZ = projection.pLight.z
            colorR = projection.I.values[0]
            colorG = projection.I.values[1]
            colorB = projection.I.values[2]
            fov = projection.fov
            originalTransform = nil
            texMapName = projection.texMapName
            shape = nil
            filename = nil
            lightToWorld = nil

        } else if let gonio = light as? GoniometricLight {
            lightType = .goniometric
            positionX = gonio.pLight.x
            positionY = gonio.pLight.y
            positionZ = gonio.pLight.z
            colorR = gonio.I.values[0]
            colorG = gonio.I.values[1]
            colorB = gonio.I.values[2]
            originalTransform = nil
            texMapName = gonio.texMapName
            shape = nil
            filename = nil
            lightToWorld = nil

        } else if let infinite = light as? InfiniteAreaLight {
            lightType = .infiniteArea
            colorR = infinite.L.values[0]
            colorG = infinite.L.values[1]
            colorB = infinite.L.values[2]
            originalTransform = nil
            texMapName = ""
            shape = nil
            filename = infinite.filename
            lightToWorld = infinite.lightToWorld

        } else if let imageInfinite = light as? ImageInfiniteLight {
            lightType = .imageInfinite
            colorR = imageInfinite.L.values[0]
            colorG = imageInfinite.L.values[1]
            colorB = imageInfinite.L.values[2]
            originalTransform = nil
            texMapName = ""
            shape = nil
            filename = imageInfinite.filename
            lightToWorld = imageInfinite.lightToWorld

        } else if let area = light as? DiffuseAreaLight {
            lightType = .diffuseArea
            colorR = area.Lemit.values[0]
            colorG = area.Lemit.values[1]
            colorB = area.Lemit.values[2]
            twoSided = area.twoSided
            originalTransform = nil
            texMapName = ""
            shape = area.shape
            filename = nil
            lightToWorld = nil

        } else {
            // Unknown light type — preserve as-is
            lightType = .point
            originalTransform = nil
            texMapName = ""
            shape = nil
            filename = nil
            lightToWorld = nil
        }
    }

    // MARK: - Snapshot / Restore

    struct Snapshot {
        let positionX, positionY, positionZ: Float
        let directionX, directionY, directionZ: Float
        let colorR, colorG, colorB: Float
        let totalWidthDeg, falloffStartDeg: Float
        let fov: Float
        let twoSided: Bool
    }

    func snapshot() -> Snapshot {
        Snapshot(positionX: positionX, positionY: positionY, positionZ: positionZ,
                 directionX: directionX, directionY: directionY, directionZ: directionZ,
                 colorR: colorR, colorG: colorG, colorB: colorB,
                 totalWidthDeg: totalWidthDeg, falloffStartDeg: falloffStartDeg,
                 fov: fov, twoSided: twoSided)
    }

    func restore(from s: Snapshot) {
        positionX = s.positionX; positionY = s.positionY; positionZ = s.positionZ
        directionX = s.directionX; directionY = s.directionY; directionZ = s.directionZ
        colorR = s.colorR; colorG = s.colorG; colorB = s.colorB
        totalWidthDeg = s.totalWidthDeg; falloffStartDeg = s.falloffStartDeg
        fov = s.fov; twoSided = s.twoSided
    }

    /// Build a Transform that places the origin at `position` and aims Z+ along `direction`.
    private func buildTransformFromPositionDirection(
        position: Point3f, direction: Vector3f
    ) -> Transform {
        let dir = direction.normalized()
        // Pick an up vector that isn't parallel to dir
        let tentativeUp: Vector3f = abs(dir.y) < 0.99
            ? Vector3f(0, 1, 0)
            : Vector3f(1, 0, 0)
        let right = tentativeUp.cross(dir).normalized()
        let up = dir.cross(right)

        // Matrix4x4 uses m[row][col], columns are: right, up, dir, position
        let mat = Matrix4x4([
            [right.x, up.x, dir.x, position.x],
            [right.y, up.y, dir.y, position.y],
            [right.z, up.z, dir.z, position.z],
            [0,       0,    0,     1]
        ])
        return Transform(mat)
    }

    func reconstructLight() -> Light {
        let spectrum = Spectrumf(values: [colorR, colorG, colorB])
        let position = Point3f(positionX, positionY, positionZ)
        let direction = Vector3f(directionX, directionY, directionZ)

        switch lightType {
        case .point:
            return PointLight(pLight: position, i: spectrum)

        case .distant:
            return DistantLight(wLight: direction, l: spectrum)

        case .spot:
            let xform = buildTransformFromPositionDirection(
                position: position, direction: direction
            )
            return SpotLight(
                pObjToWorld: xform,
                I: spectrum,
                totalWidth: totalWidthDeg,
                falloffStart: falloffStartDeg
            )

        case .projection:
            let dir = Vector3f(directionX, directionY, directionZ)
            let xform = buildTransformFromPositionDirection(
                position: position, direction: dir.lengthSquared > 0 ? dir : Vector3f(0, 0, 1)
            )
            return ProjectionLight(
                pObjToWorld: xform,
                I: spectrum,
                texMapName: texMapName,
                fov: fov
            )

        case .goniometric:
            // Color only — preserve original transform orientation, just update intensity
            // We reconstruct from position since that's what we edit
            let dir = Vector3f(0, 0, 1) // default forward
            let xform = buildTransformFromPositionDirection(
                position: position, direction: dir
            )
            return GoniometricLight(
                pObjToWorld: xform,
                I: spectrum,
                texMapName: texMapName
            )

        case .infiniteArea:
            return InfiniteAreaLight(
                lightToWorld: lightToWorld ?? Transform(),
                L: spectrum,
                filename: filename
            )

        case .imageInfinite:
            // ImageInfiniteLight carries heavy distribution data — can only edit the scale.
            // We must return the original object with just the L scale updated.
            // Since L is let, we return the original if color hasn't changed, otherwise
            // we need to rebuild. But that's extremely expensive (re-loads image).
            // For now, return the original light — color editing is cosmetic in preview only.
            return originalLight

        case .diffuseArea:
            guard let s = shape else { return originalLight }
            return DiffuseAreaLight(Lemit: spectrum, shape: s, twoSided: twoSided)
        }
    }

    /// Whether this light type supports position editing
    var hasPosition: Bool {
        switch lightType {
        case .point, .spot, .goniometric, .projection: return true
        default: return false
        }
    }

    /// Whether this light type supports direction editing
    var hasDirection: Bool {
        switch lightType {
        case .distant, .spot: return true
        default: return false
        }
    }

    /// Whether this light type supports cone angle editing
    var hasConeAngles: Bool {
        lightType == .spot
    }

    /// Whether this light type supports FOV editing
    var hasFov: Bool {
        lightType == .projection
    }
}
