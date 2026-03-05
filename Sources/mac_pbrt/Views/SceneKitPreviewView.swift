import SwiftUI
import SceneKit
import simd

struct SceneKitPreviewView: NSViewRepresentable {
    let scene: SCNScene
    let pointOfView: SCNNode?
    let sceneBounds: (min: simd_float3, max: simd_float3)?
    let initialEye: simd_float3?
    let initialLookAt: simd_float3?
    let initialUp: simd_float3?
    let fov: Float?
    var onCameraChanged: ((simd_float3, simd_float3, simd_float3, Float) -> Void)?
    var frameAllTrigger: UUID?
    var selectedNodeID: String?

    func makeNSView(context: Context) -> InteractivePreviewView {
        let view = InteractivePreviewView(frame: .zero)
        view.scnView.scene = scene
        view.onCameraChanged = onCameraChanged

        if let bounds = sceneBounds {
            view.sceneBoundsMin = bounds.min
            view.sceneBoundsMax = bounds.max
        }

        setupCamera(on: view)
        return view
    }

    func updateNSView(_ view: InteractivePreviewView, context: Context) {
        // Update scene only when identity changes
        if view.scnView.scene !== scene {
            view.scnView.scene = scene
        }

        // Update bounds
        if let bounds = sceneBounds {
            view.sceneBoundsMin = bounds.min
            view.sceneBoundsMax = bounds.max
        }

        // Re-init controller when camera node identity changes
        if let pov = pointOfView, view.cameraNode !== pov {
            setupCamera(on: view)
        }

        // Update callback (closures can't be compared, always update)
        view.onCameraChanged = onCameraChanged

        // Highlight selected node
        if selectedNodeID != context.coordinator.lastSelectedNodeID {
            context.coordinator.lastSelectedNodeID = selectedNodeID
            view.highlightNode(named: selectedNodeID)
        }

        // Frame-all trigger
        let previous = context.coordinator.lastFrameAllTrigger
        if let trigger = frameAllTrigger, trigger != previous {
            context.coordinator.lastFrameAllTrigger = trigger
            view.frameAll(animated: true)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastFrameAllTrigger: UUID?
        var lastSelectedNodeID: String?
    }

    // MARK: - Private

    private func setupCamera(on view: InteractivePreviewView) {
        guard let pov = pointOfView else { return }

        // Add camera node to scene if not already there
        if pov.parent == nil {
            view.scnView.scene?.rootNode.addChildNode(pov)
        }
        view.scnView.pointOfView = pov
        view.cameraNode = pov

        // Initialize controller from provided vectors or decompose from camera node transform
        let eye: simd_float3
        let lookAt: simd_float3
        let up: simd_float3
        let fovDeg: Float

        if let iEye = initialEye, let iLookAt = initialLookAt, let iUp = initialUp {
            eye = iEye
            lookAt = iLookAt
            up = iUp
            fovDeg = fov ?? 45
        } else {
            // Decompose from SceneKit transform: pbrtCameraToWorld = scnTransform * flipZX
            let scnT = pov.simdTransform
            let pbrtT = scnT * PreviewCameraController.flipZX
            eye = simd_float3(pbrtT.columns.3.x, pbrtT.columns.3.y, pbrtT.columns.3.z)
            let forward = simd_float3(pbrtT.columns.2.x, pbrtT.columns.2.y, pbrtT.columns.2.z)
            lookAt = eye + forward
            up = simd_float3(pbrtT.columns.1.x, pbrtT.columns.1.y, pbrtT.columns.1.z)
            fovDeg = fov ?? Float(pov.camera?.fieldOfView ?? 45)
        }

        view.cameraController = PreviewCameraController(
            eye: eye, lookAt: lookAt, up: up, fov: fovDeg
        )
    }
}
