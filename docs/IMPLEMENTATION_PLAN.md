# mac_pbrt Editor Implementation Plan

A phased roadmap for turning mac_pbrt from a load-and-render tool into a full-featured scene editor with camera, lights, and materials editing.

---

## 1. Current Status

### What works today (Milestone 1 complete)
- **Scene loading**: PBRT v4 files parsed via `SceneBuilder`, glTF import, binary `.loom` format
- **GPU wavefront rendering**: 15-kernel Metal path tracer with all major materials, lights, media
- **SceneKit 3D preview**: Interactive preview built from the parsed scene (`SceneKitPreviewBuilder.swift`), toggled via Preview/Render segmented control
- **Integrated 3-column layout**: `NavigationSplitView` with sidebar (scene hierarchy), full-width viewport, and `.inspector()` panel for node properties
- **Scene Stats dialog**: Moved from inline stats pane to a menu-triggered sheet (File → Scene Stats... / Cmd+Shift+S), freeing the viewport to use full width
- **Material color editing**: `ColorPicker` on editable spectrum properties, routed through `setMaterialColor()` → SceneKit preview rebuild (`handleMaterialColorChange` in `ContentView`)
- **Material deduplication**: Fingerprint-based dedup assigns auto-names to anonymous materials, making them addressable for editing

### What's missing for a full editor
- No camera property editing (camera is an immutable `struct` with all `let` properties)
- No light property editing (lights are `class` instances with all `let` core properties)
- No scalar material property editing (roughness, IOR, etc. — only spectrum colors today)
- No transform editing (position, rotation, scale of objects)
- No scene export (edits are lost on quit)

---

## 2. Architecture Overview

### Current data flow
```
PBRT File → SceneBuilder → PBRTScene + Camera
                                ↓
                    ContentView (CachedParseResult)
                    ├── SceneKit preview (buildPreviewScene)
                    ├── Scene Graph snapshot (buildSceneGraphSnapshot)
                    └── GPU render (WavefrontIntegrator)
```

### Edit flow (materials — already working)
```
ColorPicker change
  → setMaterialColor(material, key, r, g, b)    [mutates Material class in-place]
  → buildSceneGraphSnapshot(...)                 [rebuilds snapshot for UI]
  → buildPreviewScene(...)                       [rebuilds SceneKit scene]
  → (user clicks Render) → WavefrontIntegrator   [GPU buffers rebuilt from PBRTScene]
```

### Edit flow (proposed — camera, lights, transforms)
```
Inspector field change
  → mutate CPU model (see per-milestone strategy below)
  → rebuild SceneKit preview
  → rebuild scene graph snapshot
  → mark GPU buffers dirty (rebuilt on next render)
```

**Key principle**: Edits mutate the in-memory `PBRTScene`/`Camera` model. The SceneKit preview is rebuilt cheaply. GPU buffers are only rebuilt when the user clicks Render — no live GPU re-rendering on every edit.

---

## 3. UI Architecture

### Current layout (Milestone 1 — implemented)

Integrated 3-column editor layout using `NavigationSplitView` + `.inspector()`:

```
┌─────────────────────────────────────────────────────────────┐
│  Toolbar: [Open] [Render] [Preview/Render toggle] [Export]  │
├──────────┬──────────────────────────────┬───────────────────┤
│ Sidebar  │         Viewport (full-width)│    Inspector      │
│          │                              │   (toggle via     │
│ Scene    │   SceneKit preview           │    toolbar btn)   │
│ hierarchy│   or rendered image          │                   │
│          │                              │  [Node props]     │
│ ▼ Camera │                              │  kd: [ColorPicker]│
│ ▼ Lights │                              │  ...              │
│   • Point│                              │                   │
│   • Spot │                              │                   │
│ ▼ Objects│                              │                   │
│ ▼ Mats   │  Scene Stats: dialog via     │                   │
│   • Gold │  menu (Cmd+Shift+S)          │                   │
│   • Glass│                              │                   │
└──────────┴──────────────────────────────┴───────────────────┘
```

### Target layout (future milestones)

### SwiftUI components

| Component | API | Notes |
|-----------|-----|-------|
| 3-column layout | `NavigationSplitView` | Sidebar + detail + inspector columns |
| Inspector panel | `.inspector(isPresented:)` modifier | Native macOS inspector, toggled via toolbar |
| Property editors | `Form { Section { } }` with `.formStyle(.grouped)` | Consistent Apple look |
| Color editing | `ColorPicker("", selection:, supportsOpacity: false)` | Already implemented |
| Scalar editing | `TextField` with `.textFieldStyle(.roundedBorder)` + `Stepper` | For Float values |
| Vector editing | `HStack` of 3 `TextField` (x, y, z) | For positions, directions |
| Toolbar | `.toolbar { }` with `ToolbarItemGroup` | Render, export, inspector toggle |
| Scene hierarchy | `List` with `OutlineGroup` | Reuses existing `SceneGraphNode` tree |

---

## 4. Implementation Milestones

### Milestone 1: Inspector Panel for Materials ✅ COMPLETE

**Goal**: Replace the modal Scene Graph Explorer sheet with an integrated inspector sidebar. Material color editing continues to work.

#### Changes

**`ContentView.swift`**:
- Replace `ZStack { VStack { headerView; renderAreaView; controlsView } }` with `NavigationSplitView`
- Sidebar: scene hierarchy `List` with `OutlineGroup` (extracted from `SceneGraphExplorerView`)
- Detail: viewport (SceneKit preview / rendered image) + controls
- Add `.inspector(isPresented: $showInspector)` to detail column
- Inspector content: selected node's properties via `Form` with `Section`
- Move `showSceneGraphExplorer` sheet to inspector toggle
- Keep `handleMaterialColorChange` callback wiring

**`SceneGraphExplorerView.swift`**:
- Extract sidebar tree into a reusable `SceneHierarchyList` view
- Extract property display into a reusable `NodeInspectorView` view
- Keep `SceneGraphExplorerSheetView` as legacy fallback (can remove later)

**No model changes needed** — material editing already works via `setMaterialColor()`.

#### Files to modify
- `Sources/mac_pbrt/Views/ContentView.swift` — Layout restructure
- `Sources/mac_pbrt/Views/SceneGraphExplorerView.swift` — Extract reusable components

#### Acceptance criteria
- App launches with 3-column layout (sidebar collapses when no scene loaded)
- Selecting a material in sidebar shows its properties in inspector
- ColorPicker editing still works, SceneKit preview updates live
- Render button still works, image displays in viewport

---

### Milestone 2: Camera Editing

**Goal**: Edit camera FOV, position, look-at direction, lens radius, and focal distance in the inspector. SceneKit preview updates live.

#### Technical challenge
`PerspectiveCamera` is a `struct` with all `let` properties. All derived transforms (`cameraToScreen`, `rasterToCamera`, etc.) are computed in `init` from `fov`, `fullResolution`, `screenWindow`, `cameraToWorld`.

**Strategy**: Recreate the camera struct on each edit. Store editable parameters separately and reconstruct.

#### Changes

**New file `Sources/mac_pbrt/Core/EditableCameraState.swift`**:
```swift
@Observable class EditableCameraState {
    var position: SIMD3<Float>      // extracted from cameraToWorld
    var lookAt: SIMD3<Float>        // derived from cameraToWorld forward direction
    var up: SIMD3<Float>            // derived from cameraToWorld up direction
    var fov: Float                  // stored in SceneBuilder, not on camera — extract during parse
    var lensRadius: Float
    var focalDistance: Float
    var fullResolution: (x: Int, y: Int)

    func buildCamera() -> PerspectiveCamera { ... }
}
```

**`ContentView.swift`**:
- Add `@State private var editableCameraState: EditableCameraState?`
- Initialize from parsed camera after scene load
- Inspector shows camera properties when camera node selected
- On edit: `editableCameraState.fov = newValue` → rebuild camera → rebuild preview

**`SceneGraphExplorerView.swift`** (or new `CameraInspectorView.swift`):
- `Form` with sections for Position (3 fields), Look-At (3 fields), FOV (slider 1-179), Lens Radius, Focal Distance
- Bindings to `EditableCameraState` properties

**`SceneKitPreviewBuilder.swift`**:
- Update `buildPreviewScene` to accept `EditableCameraState` for camera sync

#### Files to modify
- `Sources/mac_pbrt/Core/EditableCameraState.swift` — **New file**
- `Sources/mac_pbrt/Views/ContentView.swift` — Wire editable camera state
- `Sources/mac_pbrt/Views/CameraInspectorView.swift` — **New file** (or section in inspector)
- `Sources/mac_pbrt/Core/SceneKitPreviewBuilder.swift` — Camera sync

#### Acceptance criteria
- Selecting camera in sidebar shows editable FOV, position, look-at, lens radius, focal distance
- Editing FOV slider updates SceneKit preview camera in real time
- Editing position/look-at updates SceneKit preview camera
- Clicking Render uses the edited camera parameters
- Original camera preserved if no edits made

---

### Milestone 3: Light Editing

**Goal**: Edit light properties (position, color, intensity, cone angles) in the inspector. SceneKit preview updates live.

#### Technical challenge
All light classes (`PointLight`, `SpotLight`, `DistantLight`, etc.) have `let` core properties. Unlike materials (which are classes with `var` spectrum textures), lights must be **recreated** on edit.

**Strategy**: Create `EditableLightState` wrappers that store mutable copies of light parameters and can reconstruct the light object.

#### Changes

**New file `Sources/mac_pbrt/Core/EditableLightState.swift`**:
```swift
@Observable class EditableLightState: Identifiable {
    let id: String              // matches scene graph node ID
    var lightType: LightType    // enum: point, distant, spot, goniometric, projection, infinite, ...
    var position: SIMD3<Float>
    var direction: SIMD3<Float>
    var color: SIMD3<Float>     // RGB intensity
    var intensity: Float        // scalar multiplier
    var cosTotalWidth: Float    // spot only
    var cosFalloffStart: Float  // spot only
    var fov: Float              // projection only

    func buildLight() -> Light { ... }
}
```

**`ContentView.swift`**:
- Add `@State private var editableLights: [EditableLightState]`
- Initialize from `PBRTScene.lights` after parse
- On edit: rebuild light → replace in `PBRTScene.lights` array → rebuild preview

**New file `Sources/mac_pbrt/Views/LightInspectorView.swift`**:
- Conditional sections based on `lightType`:
  - Point: position (3 fields), color picker, intensity
  - Spot: position, direction, color, intensity, total width angle, falloff angle
  - Distant: direction, color, intensity
  - Infinite/ImageInfinite: color scale, environment map path (read-only)
  - Area: emission color (read-only — tied to geometry)

**`PBRTScene` modification**:
- `lights` array may need to become `var` if it's currently `let`

**`SceneKitPreviewBuilder.swift`**:
- `addLights()` already translates PBRT lights to SceneKit — rebuilding preview handles sync

#### Files to modify
- `Sources/mac_pbrt/Core/EditableLightState.swift` — **New file**
- `Sources/mac_pbrt/Views/LightInspectorView.swift` — **New file**
- `Sources/mac_pbrt/Views/ContentView.swift` — Wire editable lights
- `Sources/mac_pbrt/Core/SceneKitPreviewBuilder.swift` — Verify light rebuild works
- Light source files (`PointLight.swift`, `SpotLight.swift`, etc.) — May need public initializers or factory methods

#### Acceptance criteria
- Selecting a light in sidebar shows editable properties appropriate to its type
- Editing color/intensity updates SceneKit preview
- Editing position (point/spot) updates SceneKit preview
- Clicking Render uses edited light parameters
- Adding/removing lights is NOT in scope (edit existing only)

---

### Milestone 4: Scalar Material Properties

**Goal**: Extend material editing beyond spectrum colors to `Float` texture properties (roughness, IOR, thickness, etc.).

#### Changes

**`MaterialDeduplication.swift`**:
- Add `setMaterialFloat(_ material: Material, propertyKey: String, value: Float) -> Bool`
- Handles: roughness, uRoughness, vRoughness, index (IOR), thickness, eta, g, sigma, betaM, betaN, alpha
- Creates `ConstantTexture<Float>(value:)` and assigns to the material's `var` property
- Note: many Float properties are currently `let` — need to change to `var`

**Material files** (`Material.swift`, `AdvancedMaterials.swift`):
- Change `let` to `var` for editable Float texture properties:
  - `MatteMaterial.sigma`: `let` → `var`
  - `PlasticMaterial.roughness`: `let` → `var`
  - `MetalMaterial.uRoughness`, `vRoughness`: `let` → `var`
  - `GlassMaterial.uRoughness`, `vRoughness`, `index`: `let` → `var`
  - `ThinDielectricMaterial.index`: `let` → `var`
  - `CoatedDiffuseMaterial.uRoughness`, `vRoughness`, `thickness`, `eta`, `g`: `let` → `var`
  - `CoatedConductorMaterial` — similar pattern
  - `HairMaterial.eta`, `betaM`, `betaN`, `alpha`: `let` → `var`

**Inspector UI**:
- `SceneGraphProperty` gains an `isScalarEditable` flag (when `materialName != nil` and property is a known Float key)
- Inspector shows `TextField` + `Stepper` for scalar properties, with reasonable min/max ranges:
  - Roughness: 0.0–1.0, step 0.01
  - IOR (index/eta): 1.0–3.0, step 0.01
  - Thickness: 0.0–10.0, step 0.1
  - Sigma: 0.0–90.0, step 1.0

**`ContentView.swift`**:
- Wire `onScalarChange` callback similar to `onColorChange`

#### Files to modify
- `Sources/mac_pbrt/Core/Material.swift` — `let` → `var` for Float textures
- `Sources/mac_pbrt/Core/AdvancedMaterials.swift` — `let` → `var` for Float textures
- `Sources/mac_pbrt/Core/MaterialDeduplication.swift` — Add `setMaterialFloat()`
- `Sources/mac_pbrt/Views/SceneGraphExplorerView.swift` — Scalar editor UI
- `Sources/mac_pbrt/Views/ContentView.swift` — Wire scalar change callback

#### Acceptance criteria
- Selecting a material shows scalar properties with editable fields
- Editing roughness/IOR updates the CPU model
- SceneKit preview reflects changes (to extent SceneKit materials map)
- Clicking Render uses edited scalar values
- Color editing still works as before

---

### Milestone 5: Transform Editing

**Goal**: Edit object transforms (translate, rotate, scale) for primitives in the scene hierarchy.

#### Technical challenge
Transforms are baked into `Shape.objectToWorld` and primitive tree structure. Changing them requires rebuilding the shape or primitive with new transforms. BVH acceleration structures also need rebuilding.

**Strategy**: Store transform overrides in a dictionary keyed by scene graph node ID. Apply overrides when rebuilding SceneKit preview. On render, apply overrides to the PBRTScene by reconstructing affected primitives.

#### Changes

**New file `Sources/mac_pbrt/Core/TransformOverrides.swift`**:
```swift
@Observable class TransformOverrides {
    var overrides: [String: (translate: SIMD3<Float>, rotate: SIMD3<Float>, scale: SIMD3<Float>)] = [:]

    func effectiveTransform(for nodeID: String, base: Transform) -> Transform { ... }
}
```

**New file `Sources/mac_pbrt/Views/TransformInspectorView.swift`**:
- 3 sections: Translate (x, y, z), Rotate (x, y, z degrees), Scale (x, y, z)
- Numeric text fields with steppers

**`SceneKitPreviewBuilder.swift`**:
- Accept `TransformOverrides` parameter
- Apply overrides to SceneKit node transforms during preview build

**`ContentView.swift`**:
- `@State private var transformOverrides = TransformOverrides()`
- Pass to preview builder

#### Files to modify
- `Sources/mac_pbrt/Core/TransformOverrides.swift` — **New file**
- `Sources/mac_pbrt/Views/TransformInspectorView.swift` — **New file**
- `Sources/mac_pbrt/Views/ContentView.swift` — Wire overrides
- `Sources/mac_pbrt/Core/SceneKitPreviewBuilder.swift` — Apply overrides

#### Acceptance criteria
- Selecting a geometric primitive shows translate/rotate/scale fields
- Editing values updates SceneKit preview in real time
- Object moves/rotates/scales visually in preview
- Render applies transform overrides (primitives reconstructed with new transforms)

---

### Milestone 6: Scene Export

**Goal**: Export the edited scene back to PBRT v4 format, preserving all edits.

#### Changes

**New file `Sources/mac_pbrt/Core/PBRTSceneWriter.swift`**:
- Traverses `PBRTScene` + camera + editable states
- Emits valid PBRT v4 syntax:
  - `Camera "perspective" "float fov" [65] ...`
  - `LightSource "point" "rgb I" [1 1 1] "point3 from" [0 5 0]`
  - `Material "matte" "rgb Kd" [0.5 0.1 0.1]`
  - `Shape "trianglemesh" ...` (references original PLY files)
- Handles `Include` directives for geometry files
- Texture references preserved (image textures write filename, constants write value)

**Menu/toolbar integration**:
- File → Export as PBRT... (`.pbrt` file save dialog)
- Export as Loom already exists — verify it picks up edits

#### Files to modify
- `Sources/mac_pbrt/Core/PBRTSceneWriter.swift` — **New file**
- `Sources/mac_pbrt/Views/ContentView.swift` — Wire export action
- `Sources/mac_pbrt/mac_pbrtApp.swift` — Add menu item

#### Acceptance criteria
- Export produces a valid `.pbrt` file that can be re-loaded
- Edited material colors/scalars, camera params, light params all reflected in export
- Geometry references (PLY files, mesh data) preserved correctly
- Round-trip test: load → edit → export → reload → verify edits preserved

---

## 5. Key Technical Challenges

### Camera immutability
`PerspectiveCamera` is a `struct` with all `let` properties and derived transforms computed in `init`. **Solution**: `EditableCameraState` stores mutable parameters and calls `PerspectiveCamera.init(...)` to reconstruct. This is safe because camera reconstruction is cheap (just matrix math).

### Light immutability
Light classes have `let` core properties (position, intensity, direction). **Solution**: `EditableLightState` stores mutable copies and reconstructs via the light's initializer. Need to verify all light types have accessible `public init(...)`.

### GPU buffer synchronization
GPU buffers (material buffer, light buffer, camera uniforms) are built by `WavefrontIntegrator` from the CPU model at render time. **No special sync needed** — edits mutate the CPU model, and GPU buffers are rebuilt fresh on each render. This is already the pattern for material color edits.

### BVH rebuild for transform changes
Transform edits invalidate the BVH acceleration structure. **Solution for MVP**: Rebuild BVH on render (already happens). For large scenes this may be slow — could optimize later with incremental BVH updates.

### Undo support (future)
Not in scope for initial milestones. Could be added later using `UndoManager` by recording inverse operations for each edit.

### SceneKit preview fidelity
SceneKit materials are approximate (no spectral rendering, simplified BSDFs). Material edits may look different in preview vs. final render. This is acceptable — the preview is for spatial orientation, not color accuracy.

---

## 6. File Index

### Existing files to modify

| File | Milestones | Changes |
|------|-----------|---------|
| `Sources/mac_pbrt/Views/ContentView.swift` | 1-6 | Layout restructure, wire all editing state |
| `Sources/mac_pbrt/Views/SceneGraphExplorerView.swift` | 1, 4 | Extract components, add scalar editors |
| `Sources/mac_pbrt/Core/Material.swift` | 4 | `let` → `var` for Float texture properties |
| `Sources/mac_pbrt/Core/AdvancedMaterials.swift` | 4 | `let` → `var` for Float texture properties |
| `Sources/mac_pbrt/Core/MaterialDeduplication.swift` | 4 | Add `setMaterialFloat()` |
| `Sources/mac_pbrt/Core/SceneKitPreviewBuilder.swift` | 2, 3, 5 | Accept editable states, apply overrides |
| `Sources/mac_pbrt/mac_pbrtApp.swift` | 6 | Export menu item; Scene Stats menu item (done) |

### New files created

| File | Milestone | Purpose |
|------|----------|---------|
| `Sources/mac_pbrt/Views/SceneStatsDialogView.swift` | 1 | Scene stats modal dialog (moved from inline pane) |
| `Sources/mac_pbrt/Views/NodeInspectorView.swift` | 1 | Inspector panel for selected scene graph nodes |

### New files to create

| File | Milestone | Purpose |
|------|----------|---------|
| `Sources/mac_pbrt/Core/EditableCameraState.swift` | 2 | Mutable camera parameter wrapper |
| `Sources/mac_pbrt/Views/CameraInspectorView.swift` | 2 | Camera property editor |
| `Sources/mac_pbrt/Core/EditableLightState.swift` | 3 | Mutable light parameter wrapper |
| `Sources/mac_pbrt/Views/LightInspectorView.swift` | 3 | Light property editor |
| `Sources/mac_pbrt/Core/TransformOverrides.swift` | 5 | Transform edit storage |
| `Sources/mac_pbrt/Views/TransformInspectorView.swift` | 5 | Transform property editor |
| `Sources/mac_pbrt/Core/PBRTSceneWriter.swift` | 6 | PBRT v4 scene exporter |
