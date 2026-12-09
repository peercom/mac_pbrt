import SwiftUI
import UniformTypeIdentifiers
import AppKit
import ImageIO
import simd
import SceneKit

extension ContentView {
    func resetDerivedSceneArtifacts() {
        renderIntegratorDisplayName = nil
        previewBuildTask?.cancel()
        previewBuildTask = nil
        sceneGraphBuildTask?.cancel()
        sceneGraphBuildTask = nil
        sceneGraphSnapshot = nil
        previewScene = nil
        previewCameraNode = nil
        previewSceneBounds = nil
        isPreviewLoading = false
        isSceneGraphLoading = false
    }

    func updateSceneGraphDemand() {
        guard cachedParse != nil else {
            sceneGraphBuildTask?.cancel()
            sceneGraphBuildTask = nil
            sceneGraphSnapshot = nil
            isSceneGraphLoading = false
            return
        }
        guard shouldLoadSceneGraph else {
            sceneGraphBuildTask?.cancel()
            sceneGraphBuildTask = nil
            sceneGraphSnapshot = nil
            isSceneGraphLoading = false
            return
        }
        scheduleSceneGraphBuild(force: sceneGraphSnapshot == nil)
    }

    func updatePreviewDemand() {
        guard cachedParse != nil else {
            previewBuildTask?.cancel()
            previewBuildTask = nil
            previewScene = nil
            previewCameraNode = nil
            isPreviewLoading = false
            return
        }
        guard showPreview else {
            previewBuildTask?.cancel()
            previewBuildTask = nil
            previewScene = nil
            previewCameraNode = nil
            isPreviewLoading = false
            return
        }
        schedulePreviewBuild(force: previewScene == nil)
    }

    func scheduleSceneGraphBuild(force: Bool) {
        guard let cached = cachedParse else { return }
        if !force && sceneGraphSnapshot != nil { return }

        sceneGraphBuildTask?.cancel()
        isSceneGraphLoading = true

        let version = derivedContentVersion
        let sceneBox = SendableSceneBox(scene: cached.scene)
        let cameraBox = SendableCameraBox(camera: currentSceneCamera(from: cached))
        let sceneName = loadedSceneURL?.lastPathComponent ?? activeSceneName

        sceneGraphBuildTask = Task.detached(priority: .utility) { @Sendable in
            let snapshot = buildSceneGraphSnapshot(scene: sceneBox.scene, camera: cameraBox.camera, sceneName: sceneName)
            await MainActor.run {
                guard self.derivedContentVersion == version else { return }
                self.sceneGraphSnapshot = snapshot
                self.isSceneGraphLoading = false
                if self.selectedNodeID == nil {
                    self.selectedNodeID = snapshot.root.id
                }
            }
        }
    }

    func currentSceneCamera(from cached: CachedParseResult) -> Camera {
        if cameraEdited, let cameraState {
            return cameraState.reconstructCamera()
        }
        return cached.camera
    }

    func schedulePreviewBuild(force: Bool) {
        guard let cached = cachedParse else { return }
        if !force && previewScene != nil { return }

        previewBuildTask?.cancel()
        isPreviewLoading = true

        let version = derivedContentVersion
        let sceneBox = SendableSceneBox(scene: cached.scene)
        let cameraBox = SendableCameraBox(camera: currentSceneCamera(from: cached))

        previewBuildTask = Task.detached(priority: .utility) { @Sendable in
            let preview = buildPreviewScene(from: sceneBox.scene, camera: cameraBox.camera)
            await MainActor.run {
                guard self.derivedContentVersion == version else { return }
                self.previewScene = preview.scene
                self.previewCameraNode = preview.cameraNode
                self.isPreviewLoading = false
            }
        }
    }

    // MARK: - Edit Handlers

    func handleCameraChange() {
        guard let _ = cachedParse, let state = cameraState else { return }
        cameraEdited = true
        let beforeSnap = state.snapshot()
        editManager.beginContinuousEdit(name: "Camera Edit") { [weak state] in
            guard let state else { return }
            state.restore(from: beforeSnap)
            self.refreshPreview()
        }
        refreshPreview()
        editManager.continuousEditChanged { [weak state] in
            guard let state else { return {} }
            let afterSnap = state.snapshot()
            return {
                state.restore(from: afterSnap)
                self.refreshPreview()
            }
        }
    }

    func handleLightChange() {
        guard let _ = cachedParse, let states = lightStates else { return }
        let beforeSnaps = states.map { $0.snapshot() }
        editManager.beginContinuousEdit(name: "Light Edit") {
            guard let states = self.lightStates else { return }
            for (i, snap) in beforeSnaps.enumerated() where i < states.count {
                states[i].restore(from: snap)
            }
            self.applyLightsAndRefresh()
        }
        applyLightsAndRefresh()
        editManager.continuousEditChanged {
            guard let states = self.lightStates else { return {} }
            let afterSnaps = states.map { $0.snapshot() }
            return {
                guard let states = self.lightStates else { return }
                for (i, snap) in afterSnaps.enumerated() where i < states.count {
                    states[i].restore(from: snap)
                }
                self.applyLightsAndRefresh()
            }
        }
    }

    func applyLightsAndRefresh() {
        guard let cached = cachedParse, let states = lightStates else { return }
        for state in states {
            guard let rawIndex = state.id.split(separator: ".").last,
                  let idx = Int(rawIndex) else { continue }
            guard cached.scene.lights.indices.contains(idx) else { continue }
            cached.scene.lights[idx] = state.reconstructLight()
        }
        refreshPreview()
    }

    func handleMaterialColorChange(material: Material, key: String, r: Float, g: Float, b: Float) {
        let oldColor = getMaterialColor(material, propertyKey: key)
        _ = setMaterialColor(material, propertyKey: key, r: r, g: g, b: b)
        if let old = oldColor {
            editManager.beginContinuousEdit(name: "Material Color") {
                _ = setMaterialColor(material, propertyKey: key, r: old.r, g: old.g, b: old.b)
                self.refreshPreview()
            }
        }
        refreshPreview()
        editManager.continuousEditChanged {
            let afterColor = getMaterialColor(material, propertyKey: key)
            return {
                if let c = afterColor {
                    _ = setMaterialColor(material, propertyKey: key, r: c.r, g: c.g, b: c.b)
                }
                self.refreshPreview()
            }
        }
    }

    func handleInteractiveCameraSync(eye: simd_float3, lookAt: simd_float3, up: simd_float3, fov: Float) {
        guard let state = cameraState else { return }
        cameraEdited = true
        let beforeSnap = state.snapshot()
        editManager.beginContinuousEdit(name: "Camera Move") { [weak state] in
            guard let state else { return }
            state.restore(from: beforeSnap)
            self.refreshPreview()
        }
        state.updateFromPreview(eye: eye, lookAt: lookAt, up: up, fov: fov)
        editManager.continuousEditChanged { [weak state] in
            guard let state else { return {} }
            let afterSnap = state.snapshot()
            return {
                state.restore(from: afterSnap)
                self.refreshPreview()
            }
        }
    }

    func refreshPreview() {
        guard let cached = cachedParse else { return }
        derivedContentVersion += 1
        let bounds = cached.scene.aggregate.bounds()
        previewSceneBounds = (min: simd_float3(bounds.pMin.x, bounds.pMin.y, bounds.pMin.z),
                              max: simd_float3(bounds.pMax.x, bounds.pMax.y, bounds.pMax.z))
        schedulePreviewBuild(force: true)
        if shouldLoadSceneGraph {
            scheduleSceneGraphBuild(force: true)
        }
    }

    func releasePreviewResourcesForRender() {
        previewBuildTask?.cancel()
        previewBuildTask = nil
        sceneGraphBuildTask?.cancel()
        sceneGraphBuildTask = nil
        previewScene = nil
        previewCameraNode = nil
        isPreviewLoading = false
        isSceneGraphLoading = false
    }

    // MARK: - Render


}
