import SwiftUI

// MARK: - RayLoom Design System

enum RayLoomColors {
    static let viewportSurround = Color(hex: 0x1C1C1E)
    static let mainBackground = Color(hex: 0x202124)
    static let panelBackground = Color(hex: 0x2A2A2E)
    static let panelAlt = Color(hex: 0x323238)
    static let accentBlue = Color(hex: 0x4DA3FF)
    static let accentOrange = Color(hex: 0xFFB347)
    static let successGreen = Color(hex: 0x5BD06F)
    static let warningRed = Color(hex: 0xFF5F56)
    static let textPrimary = Color(hex: 0xF2F2F3)
    static let textSecondary = Color(hex: 0xB8BBC2)
    static let divider = Color(hex: 0x3A3A40)
}

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - Section Header

struct InspectorSectionHeader: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(RayLoomColors.textSecondary)
            .textCase(.uppercase)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
    }
}

// MARK: - Property Row

struct PropertyRow<Content: View>: View {
    let label: String
    let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(RayLoomColors.textSecondary)
                .frame(width: 90, alignment: .trailing)
            content
                .font(.system(size: 11))
        }
    }
}

// MARK: - Render State

enum RenderState: Equatable {
    case idle
    case loading
    case previewing
    case rendering(progress: Double)
    case paused
    case finished

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .loading: return "Loading"
        case .previewing: return "Preview"
        case .rendering: return "Rendering"
        case .paused: return "Paused"
        case .finished: return "Finished"
        }
    }

    var color: Color {
        switch self {
        case .idle: return .gray
        case .loading: return RayLoomColors.accentBlue
        case .previewing: return RayLoomColors.accentBlue
        case .rendering: return RayLoomColors.accentOrange
        case .paused: return .yellow
        case .finished: return RayLoomColors.successGreen
        }
    }
}
