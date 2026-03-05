import AppKit
import SceneKit
import simd

/// NSView subclass that owns an SCNView and provides custom orbit/pan/zoom controls.
final class InteractivePreviewView: NSView {

    // MARK: - Properties

    let scnView: SCNView
    var cameraController: PreviewCameraController?
    var cameraNode: SCNNode?

    /// Called when the user moves the camera: (eye, lookAt, up, fov)
    var onCameraChanged: ((simd_float3, simd_float3, simd_float3, Float) -> Void)?

    /// Scene bounds for frame-all
    var sceneBoundsMin: simd_float3?
    var sceneBoundsMax: simd_float3?

    private var syncWorkItem: DispatchWorkItem?
    private static let syncDelay: TimeInterval = 0.3

    /// Currently highlighted node and its saved original emission values
    private var highlightedNode: SCNNode?
    private var savedEmissions: [(SCNMaterial, Any?)] = []

    // MARK: - Init

    override init(frame frameRect: NSRect) {
        scnView = SCNView(frame: frameRect)
        scnView.allowsCameraControl = false
        scnView.autoenablesDefaultLighting = true
        scnView.backgroundColor = .black
        scnView.antialiasingMode = .multisampling4X

        super.init(frame: frameRect)

        scnView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scnView)
        NSLayoutConstraint.activate([
            scnView.topAnchor.constraint(equalTo: topAnchor),
            scnView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scnView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scnView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - First Responder

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // Don't call super — we handle all mouse events
    }

    // MARK: - Orbit (left-drag)

    override func mouseDragged(with event: NSEvent) {
        guard let controller = cameraController else { return }

        if event.modifierFlags.contains(.option) {
            // Option+left-drag → pan
            controller.pan(
                deltaX: Float(event.deltaX),
                deltaY: Float(event.deltaY),
                viewportSize: bounds.size
            )
        } else {
            controller.orbit(deltaX: Float(event.deltaX), deltaY: Float(event.deltaY))
        }
        applyCameraTransform()
        scheduleCameraSync()
    }

    // MARK: - Pan (right-drag)

    override func rightMouseDragged(with event: NSEvent) {
        guard let controller = cameraController else { return }
        controller.pan(
            deltaX: Float(event.deltaX),
            deltaY: Float(event.deltaY),
            viewportSize: bounds.size
        )
        applyCameraTransform()
        scheduleCameraSync()
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    // MARK: - Zoom (scroll wheel)

    override func scrollWheel(with event: NSEvent) {
        guard let controller = cameraController else { return }

        let delta: Float
        if event.hasPreciseScrollingDeltas {
            // Trackpad — use Y delta directly
            delta = Float(event.scrollingDeltaY)
        } else {
            // Mouse wheel — scale up discrete clicks
            delta = Float(event.scrollingDeltaY) * 10.0
        }

        controller.zoom(delta: delta)
        applyCameraTransform()
        scheduleCameraSync()
    }

    // MARK: - Pinch to zoom (trackpad)

    override func magnify(with event: NSEvent) {
        guard let controller = cameraController else { return }
        // magnification is typically -0.05 to +0.05 per event
        controller.zoom(delta: Float(event.magnification) * 300.0)
        applyCameraTransform()
        scheduleCameraSync()
    }

    // MARK: - Key events

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "f" {
            frameAll(animated: true)
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: - Apply / Sync

    private func applyCameraTransform() {
        guard let controller = cameraController, let node = cameraNode else { return }
        node.simdTransform = controller.sceneKitTransform
    }

    private func scheduleCameraSync() {
        syncWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let controller = self.cameraController else { return }
            self.onCameraChanged?(
                controller.pbrtEye,
                controller.pbrtLookAt,
                controller.pbrtUp,
                controller.fov
            )
        }
        syncWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.syncDelay, execute: work)
    }

    // MARK: - Highlight

    func highlightNode(named id: String?) {
        // Restore previous highlight
        for (material, original) in savedEmissions {
            material.emission.contents = original
        }
        savedEmissions.removeAll()
        highlightedNode = nil

        guard let id, let rootNode = scnView.scene?.rootNode else { return }

        // Try exact match first, then strip .shape/.material/.areaLight suffix for child selections
        let node = rootNode.childNode(withName: id, recursively: true)
            ?? rootNode.childNode(withName: stripChildSuffix(id), recursively: true)

        guard let node else { return }
        highlightedNode = node

        // Collect all geometry nodes (the node itself + descendants)
        let geometryNodes = collectGeometryNodes(from: node)
        for geoNode in geometryNodes {
            guard let geometry = geoNode.geometry else { continue }
            for material in geometry.materials {
                savedEmissions.append((material, material.emission.contents))
                material.emission.contents = NSColor(red: 1.0, green: 0.7, blue: 0.1, alpha: 1.0)
            }
        }
    }

    private func stripChildSuffix(_ path: String) -> String {
        for suffix in [".shape", ".material", ".areaLight"] {
            if path.hasSuffix(suffix) {
                return String(path.dropLast(suffix.count))
            }
        }
        return path
    }

    private func collectGeometryNodes(from node: SCNNode) -> [SCNNode] {
        var result: [SCNNode] = []
        if node.geometry != nil { result.append(node) }
        for child in node.childNodes {
            result.append(contentsOf: collectGeometryNodes(from: child))
        }
        return result
    }

    // MARK: - Frame All

    func frameAll(animated: Bool) {
        guard let controller = cameraController,
              let bMin = sceneBoundsMin,
              let bMax = sceneBoundsMax else { return }

        controller.frameAll(boundsMin: bMin, boundsMax: bMax)

        if animated {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.5
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            applyCameraTransform()
            SCNTransaction.completionBlock = { [weak self] in
                self?.scheduleCameraSync()
            }
            SCNTransaction.commit()
        } else {
            applyCameraTransform()
            scheduleCameraSync()
        }
    }
}
