import SwiftUI
import SceneKit

struct SceneKitPreviewView: NSViewRepresentable {
    let scene: SCNScene
    let pointOfView: SCNNode?

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling4X
        view.scene = scene
        if let pov = pointOfView {
            view.pointOfView = pov
        }
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        if view.scene !== scene {
            view.scene = scene
        }
        if let pov = pointOfView, view.pointOfView !== pov {
            view.pointOfView = pov
        }
    }
}
