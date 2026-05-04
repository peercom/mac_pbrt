import SwiftUI

enum SidebarTab: String, CaseIterable {
    case scene = "Scene"
    case cameras = "Cameras"
    case lights = "Lights"
    case assets = "Assets"
}

struct LeftSidebar: View {
    @Binding var selectedTab: SidebarTab
    @Binding var selectedNodeID: String?
    let sceneGraph: SceneGraphSnapshot?
    let sceneStats: SceneStats?
    let hasScene: Bool
    let isSceneGraphLoading: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Tab bar
            HStack(spacing: 0) {
                ForEach(SidebarTab.allCases, id: \.self) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: selectedTab == tab ? .semibold : .regular))
                            .foregroundStyle(selectedTab == tab ? RayLoomColors.accentBlue : RayLoomColors.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                selectedTab == tab ? RayLoomColors.accentBlue.opacity(0.1) : Color.clear
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(RayLoomColors.panelBackground)

            RayLoomColors.divider.frame(height: 1)

            // Tab content
            Group {
                switch selectedTab {
                case .scene:
                    sceneTabContent
                case .cameras:
                    camerasTabContent
                case .lights:
                    lightsTabContent
                case .assets:
                    assetsTabContent
                }
            }
            .frame(maxHeight: .infinity)
        }
        .background(RayLoomColors.panelBackground.opacity(0.5))
    }

    // MARK: - Scene Tab

    @ViewBuilder
    private var sceneTabContent: some View {
        if let snapshot = sceneGraph {
            List(selection: $selectedNodeID) {
                OutlineGroup([snapshot.root], children: \.childNodes) { node in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(node.title)
                                .font(.system(size: 12))
                            if !node.subtitle.isEmpty {
                                Text(node.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(RayLoomColors.textSecondary)
                            }
                        }
                    } icon: {
                        Image(systemName: node.symbolName)
                            .foregroundStyle(iconColor(for: node.symbolName))
                            .font(.system(size: 11))
                    }
                    .tag(node.id)
                }
            }
            .listStyle(.sidebar)
        } else if isSceneGraphLoading {
            loadingTabView("Loading Scene Graph", icon: "cube.transparent")
        } else if hasScene {
            ContentUnavailableView(
                "Scene Graph Deferred",
                systemImage: "cube.transparent",
                description: Text("Open this tab when you need structure details.")
            )
        } else {
            ContentUnavailableView(
                "No Scene",
                systemImage: "cube.transparent",
                description: Text("Import a scene file to begin.")
            )
        }
    }

    // MARK: - Cameras Tab

    @ViewBuilder
    private var camerasTabContent: some View {
        if let snapshot = sceneGraph {
            let cameraNodes = findNodes(in: snapshot.root, matching: "camera")
            if cameraNodes.isEmpty {
                emptyTabView("No Cameras", icon: "camera")
            } else {
                List(selection: $selectedNodeID) {
                    ForEach(cameraNodes, id: \.id) { node in
                        HStack {
                            Image(systemName: "camera")
                                .foregroundStyle(RayLoomColors.accentBlue)
                                .font(.system(size: 11))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(node.title)
                                    .font(.system(size: 12))
                                if !node.subtitle.isEmpty {
                                    Text(node.subtitle)
                                        .font(.system(size: 10))
                                        .foregroundStyle(RayLoomColors.textSecondary)
                                }
                            }
                            Spacer()
                        }
                        .tag(node.id)
                    }
                }
                .listStyle(.sidebar)
            }
        } else if isSceneGraphLoading {
            loadingTabView("Loading Cameras", icon: "camera")
        } else if hasScene {
            emptyTabView("Scene Graph Deferred", icon: "camera")
        } else {
            emptyTabView("No Scene", icon: "camera")
        }
    }

    // MARK: - Lights Tab

    @ViewBuilder
    private var lightsTabContent: some View {
        if let snapshot = sceneGraph {
            let lightNodes = findNodes(in: snapshot.root, matching: "light")
            if lightNodes.isEmpty {
                emptyTabView("No Lights", icon: "light.max")
            } else {
                List(selection: $selectedNodeID) {
                    ForEach(lightNodes, id: \.id) { node in
                        HStack {
                            Image(systemName: node.symbolName)
                                .foregroundStyle(.yellow)
                                .font(.system(size: 11))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(node.title)
                                    .font(.system(size: 12))
                                if !node.subtitle.isEmpty {
                                    Text(node.subtitle)
                                        .font(.system(size: 10))
                                        .foregroundStyle(RayLoomColors.textSecondary)
                                }
                            }
                            Spacer()
                        }
                        .tag(node.id)
                    }
                }
                .listStyle(.sidebar)
            }
        } else if isSceneGraphLoading {
            loadingTabView("Loading Lights", icon: "light.max")
        } else if hasScene {
            emptyTabView("Scene Graph Deferred", icon: "light.max")
        } else {
            emptyTabView("No Scene", icon: "light.max")
        }
    }

    // MARK: - Assets Tab

    @ViewBuilder
    private var assetsTabContent: some View {
        if let stats = sceneStats {
            List {
                Section("Summary") {
                    assetRow("Meshes", count: stats.meshCount, icon: "cube")
                    assetRow("Triangles", count: stats.triangleCount, icon: "triangle")
                    assetRow("Lights", count: stats.lightCount, icon: "light.max")
                    if stats.namedMediumCount > 0 {
                        assetRow("Media", count: stats.namedMediumCount, icon: "cloud")
                    }
                }
            }
            .listStyle(.sidebar)
        } else {
            emptyTabView("No Assets", icon: "square.grid.3x3")
        }
    }

    // MARK: - Helpers

    private func assetRow(_ label: String, count: Int, icon: String) -> some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(RayLoomColors.textSecondary)
                .frame(width: 16)
                .font(.system(size: 11))
            Text(label)
                .font(.system(size: 12))
            Spacer()
            Text("\(count)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(RayLoomColors.textSecondary)
        }
    }

    private func emptyTabView(_ title: String, icon: String) -> some View {
        ContentUnavailableView(title, systemImage: icon)
    }

    private func loadingTabView(_ title: String, icon: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            ContentUnavailableView(title, systemImage: icon)
        }
    }

    private func findNodes(in root: SceneGraphNode, matching keyword: String) -> [SceneGraphNode] {
        var results: [SceneGraphNode] = []
        collectNodes(node: root, keyword: keyword, into: &results)
        return results
    }

    private func collectNodes(node: SceneGraphNode, keyword: String, into results: inout [SceneGraphNode]) {
        let sym = node.symbolName.lowercased()
        let title = node.title.lowercased()
        if sym.contains(keyword) || title.contains(keyword) {
            results.append(node)
        }
        if let children = node.childNodes {
            for child in children {
                collectNodes(node: child, keyword: keyword, into: &results)
            }
        }
    }

    private func iconColor(for symbolName: String) -> Color {
        switch symbolName {
        case "camera": return RayLoomColors.accentBlue
        case "light.max", "sun.max", "light.recessed", "light.panel": return .yellow
        case "cube": return .cyan
        case "paintpalette": return .purple
        case "globe": return .green
        default: return RayLoomColors.textSecondary
        }
    }
}
