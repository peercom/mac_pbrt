import Foundation
import AppKit
import Observation

@Observable
@MainActor
final class SceneEditManager {
    let undoManager = UndoManager()

    // Pending edit state for debouncing continuous changes (slider drags)
    private var pendingName: String?
    private var pendingUndo: (() -> Void)?
    private var debounceWork: DispatchWorkItem?

    /// Register a discrete edit (e.g., color picker final selection).
    func registerEdit(name: String, undo: @escaping () -> Void, redo: @escaping () -> Void) {
        flushPending()
        undoManager.registerUndo(withTarget: self) { target in
            undo()
            target.registerEdit(name: name, undo: redo, redo: undo)
        }
        undoManager.setActionName(name)
    }

    /// Begin a continuous edit (call once when drag starts). Captures the undo closure.
    func beginContinuousEdit(name: String, undo: @escaping () -> Void) {
        if pendingUndo == nil {
            pendingName = name
            pendingUndo = undo
        }
        debounceWork?.cancel()
    }

    /// Called on every value change during a continuous edit.
    /// `captureRedo` is called when the debounce fires to snapshot the final state.
    func continuousEditChanged(captureRedo: @escaping () -> (() -> Void), delay: TimeInterval = 0.4) {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.finalizeContinuousEdit(captureRedo: captureRedo)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Force-finalize any pending continuous edit (e.g., on selection change).
    func flushPending() {
        guard let name = pendingName, let undoAction = pendingUndo else {
            debounceWork?.cancel()
            debounceWork = nil
            return
        }
        // Finalize with a no-op redo since we don't have a captureRedo closure
        // This happens when flushing before the debounce fires
        debounceWork?.cancel()
        debounceWork = nil
        pendingName = nil
        pendingUndo = nil
        // We lost the redo capture — register with an identity redo
        undoManager.registerUndo(withTarget: self) { target in
            undoAction()
        }
        undoManager.setActionName(name)
    }

    private func finalizeContinuousEdit(captureRedo: @escaping () -> (() -> Void)) {
        guard let name = pendingName, let undoAction = pendingUndo else { return }
        let redoAction = captureRedo()
        undoManager.registerUndo(withTarget: self) { target in
            undoAction()
            target.registerEdit(name: name, undo: redoAction, redo: undoAction)
        }
        undoManager.setActionName(name)
        pendingName = nil
        pendingUndo = nil
        debounceWork = nil
    }
}

// MARK: - UndoManager Injection into Responder Chain

import SwiftUI

struct UndoManagerInjector: NSViewRepresentable {
    let undoManager: UndoManager

    func makeNSView(context: Context) -> UndoManagerProxyView {
        UndoManagerProxyView(customUndoManager: undoManager)
    }

    func updateNSView(_ nsView: UndoManagerProxyView, context: Context) {}
}

final class UndoManagerProxyView: NSView {
    private let customUndoManager: UndoManager

    init(customUndoManager: UndoManager) {
        self.customUndoManager = customUndoManager
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var undoManager: UndoManager? { customUndoManager }
}
