# RayLoom Architect

RayLoom Architect is the first architecture-specific product layer over the RayLoom renderer. The intent is to keep physically based rendering, scene loading, BSDFs, cameras, lights, acceleration structures, Metal execution, image output, and cache formats reusable while adding architecture-specific workflow modules beside the renderer rather than inside it.

## Current Target Slice

- `RayLoom_Core` now exists as the first importable, domain-agnostic renderer boundary module. Its initial surface is a typed render-request contract for scene assets, camera, environment, and render settings; it does not contain architecture workflow assumptions.
- `RayLoom_ArchitectKit` contains architecture-domain models and renderer-facing extension protocols.
- `RayLoom_Architect` is a standalone macOS app target with its own bundle identifier, display name, document type, and workspace shell.
- `.rla` is the RayLoom Architect project document extension.
- Architect documents are package-style `FileDocument`s with a versioned `project.json` manifest.
- The first implemented domain systems are project metadata, units normalized to meters, architectural cameras and camera presets, workspace modes, render presets, material descriptors, analysis modes/probes, CAD/BIM import cleanup policy, site compositing context, a geo solar engine, a physical sky/environment descriptor, a sun-study planner, an architectural render queue model, an architectural material library, and an architectural lighting plan.

## Module Boundary

`RayLoom_ArchitectKit` may describe architectural intent, but it must not assume ownership of renderer internals. Renderer integration should happen through bridge protocols:

- `RenderSceneProvider`
- `EnvironmentLightingProvider`
- `AnalysisOverlayRenderer`

This keeps future product layers such as ProductViz, Cinematic, SpectralLab, and Research free to reuse the same renderer core without inheriting architecture workflow assumptions.

## Implemented Solar Baseline

`SolarEngine` computes:

- sun altitude
- true azimuth
- project-north-adjusted azimuth
- renderer-facing sun direction
- sunrise
- sunset
- solar noon
- daylight duration

The current implementation uses a deterministic NOAA-style apparent solar position approximation. It is suitable for workflow scaffolding and render-direction parity tests. Before certification-grade daylight simulation, it should be validated against a reference ephemeris over latitudes, seasons, daylight-saving transitions, and polar day/night cases.

## UI Baseline

The standalone Architect app currently establishes the professional layout contract:

- left project/sidebar navigation
- large central preview surface
- right inspector
- bottom study/render preset strip
- workspace modes for review, materials, daylight, lighting analysis, presentation rendering, and site compositing

The preview is intentionally dominant so future Metal viewport integration can replace the current SwiftUI preview surface without changing the app-level information architecture. The preview now shows a daylight-aware architectural massing scene by default, and switches to an imported-scene preview when CAD/BIM data is present. OBJ and glTF/GLB imports provide bounded triangle preview meshes, so the Architect preview can draw the actual imported scene silhouette with material colors before the full renderer bridge is connected. Specialist controls are progressively disclosed through inspector modes for project, imports, camera, daylight, materials, lighting, analysis, site, and render settings. The sidebar stays focused on project navigation, workspace context, and compact scene outline; specialist editing belongs in the inspector to keep the default view clean.

## Document Baseline

`ArchitecturalProjectPackage` is the persistence envelope for `.rla` files. Version 1 stores:

- project metadata
- geo-location and project orientation
- unit settings
- architectural cameras
- selected camera
- render presets
- active workspace mode
- selected render preset
- active sun-study date
- physical sky settings
- sun-study preset/range settings
- render queue jobs
- architectural material library and selected material
- architectural lighting fixtures, groups, and selected fixture
- analysis probes, active analysis metric, and selected probe
- site compositing backgrounds, camera match settings, and shadow catcher settings
- CAD/BIM import cleanup policy

The app is now document-based with `DocumentGroup`, so autosave/versioning can evolve through the native macOS document stack.

## Environment Baseline

`PhysicalSkyEngine` converts a `SolarPosition` and `PhysicalSkySettings` into a renderer-facing `EnvironmentLightingDescriptor`.

It currently supports:

- clear sky
- overcast sky
- HDRI environment placeholder
- physical atmosphere placeholder
- turbidity
- atmospheric haze
- ground albedo
- exposure offset
- directional sun illuminance in lux
- sky luminance in cd/m2
- sun color temperature estimate

The numerical model is intentionally simple and deterministic for the product-layer bridge. It should be replaced or calibrated against the eventual renderer sky implementation before using it for compliance-grade daylight analysis.

## Camera Baseline

`ArchitecturalCameraDescriptor` is the persisted product-layer camera model for architectural workflows. It currently supports:

- perspective
- two-point perspective
- orthographic
- axonometric
- isometric
- section perspective
- focal length
- horizontal and vertical lens shift

`ArchitecturalCameraFactory` provides architecture-oriented presets for interior/exterior two-point views, site axonometric, isometric overview, section perspective, and camera matching. `ArchitecturalCameraBridgeSettings` converts descriptors into clamped renderer-facing intent, including vertical-correction and parallel-view flags. The Architect inspector exposes camera selection, add/remove, projection, focal length, lens shift, and preset creation in a dedicated Camera mode while preserving at least one editable camera.

`CameraScheduleReportGenerator` exports the camera set as Markdown or CSV, including projection, clamped focal length, lens shift, vertical-correction state, and perspective/parallel viewport mode. The toolbar Export action is contextual: when the Camera inspector is active it exports the camera schedule, Materials exports the material schedule, Lighting exports the lighting schedule, Lighting Analysis exports the probe report, and Daylight exports the sun-study report.

## Sun Study Baseline

`SunStudyConfiguration` describes an hourly study sweep independently from the currently selected preview date. It supports:

- custom date
- spring equinox
- summer solstice
- autumn equinox
- winter solstice
- start hour
- end hour
- hour step

`SunStudyPlanner` combines project location, north orientation, sky settings, and solar calculation into per-frame `SunStudySample` values. The Architect bottom strip now shows these generated frames and lets the user select the active preview time.

When an EPW weather file is present, the planner attaches the matching EPW ending-hour record to each sun-study sample and asks `PhysicalSkyEngine` for a weather-adjusted environment. Direct normal radiation drives direct-sun illuminance, diffuse horizontal radiation drives sky luminance, and high overcast sky cover can suppress direct sun for that study hour. The deterministic clear-sky model remains the fallback whenever no matching EPW record or weather field is available.

## Render Queue Baseline

`ArchitecturalRenderQueue` is the product-layer queue model for architecture workflows. It stores:

- render jobs
- single-frame or sun-study contact-sheet job kind
- render preset snapshot
- per-frame date, sun, and environment descriptors
- queued/rendering/completed/failed/cancelled status

`ArchitecturalRenderQueueBuilder` can create both a single-frame render job from the active preview state and a contact-sheet job from the current sun-study samples. Queued frames now snapshot an optional `ArchitecturalRendererSceneIntent`, so a future shared renderer queue can execute the exact camera, import source, preset, and per-frame sun/sky environment that were active when the job was queued. The queue also reports renderable and blocked queued-frame counts, which lets the UI distinguish execution-ready frames from inspection-only imports or missing camera/geometry states. `ArchitecturalRenderExecutionPacket` now provides the renderer handoff unit for each renderable queued frame: job id, frame id, job kind, preset name, sanitized output basename, frame label, and the full scene intent. `beginNextRenderableJob()` marks the selected job as rendering and returns the packet that the RayLoom_Core adapter consumes. `ArchitecturalRenderQueueExecutor` now prepares the next core request by creating a deterministic per-frame handoff directory, invoking the adapter, and returning an `ArchitecturalRenderQueueHandoff` with the packet, core request, and artifact directory. It marks adapter write failures as failed jobs while keeping successful jobs in rendering state until a real renderer completes them. The Architect toolbar now queues the active frame through Render, queues the current study through Queue, and the bottom strip reports queued jobs, total frames, ready frames, blocked frames, and the next output basename. The queue still does not path trace renderer work yet; it now owns the validated file-based bridge point for the future shared render queue.

`ArchitecturalRendererSceneExporter` is the first concrete renderer handoff artifact writer. Given a renderable `ArchitecturalRenderExecutionPacket`, it exports the exact imported preview mesh set as OBJ, emits a matching MTL file from imported material previews, and writes a stable JSON render-intent manifest beside the geometry. Exported OBJ handoff now preserves per-vertex UVs from glTF `TEXCOORD_0` as `vt` records, preserves imported vertex normals as `vn` records when present, and emits `map_Kd` for imported base-color texture references when the material points at an external image. Proxy, partial, and metadata-only imports are rejected before export. This gives decoded OBJ/glTF/Draco imports a deterministic interchange artifact for the next RayLoom_Core rendering adapter rather than only a UI preview.

`ArchitecturalCoreRenderAdapter` is now the first Architect-to-core adapter boundary. It consumes an `ArchitecturalRenderExecutionPacket`, rejects missing cameras, missing import sources, proxy previews, partial previews, metadata-only imports, and empty geometry, then writes the OBJ/MTL/render-intent artifacts plus a domain-agnostic `RayLoomCoreRenderRequest` JSON file. The core request includes absolute geometry/material/manifest paths, typed imported material requests, texture search paths, copied texture paths, imported and architectural fixture light requests, project scale/north, camera settings, sky/sun quantities, render settings, and stable job/frame identifiers. Imported material previews are mapped into `RayLoomCoreMaterialRequest` values with linear RGB base color, roughness, metallic, opacity, semantic texture references such as base color, normal, and metallic-roughness maps, plus real-world texture scale, texture rotation, and physical glass parameters when a project material descriptor is explicitly assigned or matches the imported CAD/BIM material name. This lets the future renderer adapter build BSDFs without scraping MTL files for PBR state or reaching back into Architect UI models. The adapter also copies available file-backed OBJ/glTF texture/image references into the handoff directory, preserving relative material paths where possible and normalizing semantic texture prefixes such as `baseColor:` for file lookup. Imported punctual light previews are mapped into `RayLoomCoreLightRequest` values with type, RGB color, intensity, range, spot cone angles, and glTF node-derived position/direction when available. Active Architect lighting fixtures are now mapped into the same domain-agnostic light request contract with fixture type, lighting group, Kelvin-derived RGB, input intensity unit, effective lumens, dimming, fixture position, normalized direction, physical range, beam angle, IES profile name/path metadata, and manufacturer metadata. File-backed `TILT=NONE` LM-63 IES profiles are parsed into vertical angles, horizontal angles, candela tables, maximum candela, fixture dimensions, lamp count, lumens-per-lamp, and photometric/unit type metadata, then attached to the core light request as a renderer-ready photometric distribution. `RayLoomCorePhotometricDistribution` validates table shape, exposes bilinear candela lookup over horizontal/vertical angles, and builds normalized candela weights/CDF sample bins, so renderer-side lights can consume and sample the distribution without understanding LM-63 parsing. Tilt tables and solid-angle-correct importance sampling are still future work, but IES fixtures are no longer metadata-only. The bridge is still file-based rather than direct in-memory renderer scene construction, but it gives the render queue a single validated input contract for the future shared RayLoom_Core executor.

`ArchitecturalRendererBridge` now builds a renderer-facing `ArchitecturalRendererSceneIntent` from the project, selected camera, active import, environment descriptor, and render preset. This intent is deliberately plain `Codable` product-layer data rather than renderer core objects. It captures the camera bridge settings, environment/sun quantities, imported scene summary, source assets, bounded preview meshes, and preset values that a future `RayLoom_Core` adapter can consume. The Architect preview surfaces the same intent as a compact renderer-readiness badge so missing camera/import/geometry states are visible without crowding the workspace.

## Render Preset Baseline

`ArchitecturalRenderPreset` stores architecture-oriented render intent independently from renderer execution. It currently covers:

- quality class
- analysis mode
- samples per pixel
- maximum path depth
- denoising
- glass quality
- exposure compensation
- output format
- tone mapping
- caustics
- transparent background

Default presets now distinguish fast preview, daylight study, interior draft, presentation exterior, and white model workflows. The Architect inspector exposes preset selection, add/remove, and preset editing in a dedicated Render mode while preserving at least one editable preset. Older preset JSON remains readable and receives conservative defaults for output format, tone mapping, caustics, and transparency.

`RenderPresetScheduleReportGenerator` exports render presets as Markdown or CSV, including quality, analysis mode, samples, depth, denoising, glass quality, exposure, output format, tone mapping, caustics, and transparency. The toolbar Export action is contextual: Render exports the preset schedule, Camera exports the camera schedule, Materials exports the material schedule, Lighting exports the lighting schedule, Lighting Analysis exports the probe report, and Daylight exports the sun-study report.

## CAD/BIM Import Cleanup Baseline

`CADBIMImportCleanupPolicy` describes architecture-specific import cleanup intent without owning loader internals. It supports:

- preferred source units
- unit detection
- meter normalization
- normal repair
- duplicate material merging
- repeated-geometry instancing
- hidden-object cleanup
- glass detection
- layer organization
- material merge similarity threshold
- instance tolerance
- glass and hidden-layer name hints

`CADBIMImportPlanner` converts importer summaries into a deterministic cleanup plan with selected actions, normalized unit choice, estimated material reduction, estimated instancing opportunity, and warnings. This gives OBJ/glTF/USD/FBX/Blender importers a stable place to report architecture-specific cleanup opportunities without coupling those decisions into renderer geometry loading. The Architect inspector exposes the policy in a dedicated Imports mode.

`ArchitecturalSceneImportService` is now the first real-data import entry point for the Architect product layer. It accepts OBJ, glTF, GLB, USD-family, FBX, and Blender paths, then produces an `ImportedArchitecturalScene` record that is persisted inside the `.rla` package. The initial implementation extracts useful summaries for OBJ and glTF/GLB:

- mesh/object counts
- object previews for OBJ objects/groups and glTF nodes/meshes/lights, used by the Architect scene outline
- bounded OBJ and glTF/GLB preview meshes with triangulated geometry for the SwiftUI viewport handoff
- OBJ face triangulation counts
- glTF/GLB triangle counts from accessor counts and primitive modes
- glTF/GLB embedded, external, and BIN-buffer preview geometry for float position accessors and unsigned integer index accessors
- glTF/GLB `TEXCOORD_0` extraction for exact preview triangles, preserving UVs through node transforms for renderer handoff and future material inspection
- glTF/GLB `NORMAL` extraction for exact preview triangles, preserving transformed normals for renderer handoff so imported CAD/BIM facades can keep authored smoothing and shading intent
- glTF/GLB punctual light node transforms, preserving imported light position and spot/directional light direction for renderer handoff
- glTF/GLB quantized preview geometry for `KHR_mesh_quantization`-style integer `POSITION` accessors, including normalized signed/unsigned component decoding
- glTF/GLB sparse accessor preview geometry, including sparse-only position accessors with no base buffer view, so CAD/BIM exporters that patch compact deltas into otherwise empty accessors still produce real viewport and renderer-handoff geometry
- glTF/GLB node placement for preview geometry, including matrix transforms, TRS transforms, and parent/child transform inheritance
- glTF/GLB `EXT_mesh_gpu_instancing` preview expansion for repeated architecture modules, applying per-instance translation/rotation/scale on top of the node hierarchy
- glTF/GLB Draco compressed geometry through `KHR_draco_mesh_compression`, decoded through the RayLoom Draco bridge using glTF Draco attribute IDs, with transformed exact preview meshes when the compressed stream is readable
- glTF/GLB compressed-geometry preview fallback: when compressed primitives advertise bounds but the stream is unreadable, Architect shows transformed bounding massing instead of an empty viewport
- glTF/GLB full-scene bounds from transformed accessor bounds, independent of preview triangle budgets, so large imported buildings and campuses frame correctly even when only a lightweight preview subset is drawn
- glTF/GLB selected-scene filtering for summaries, object previews, bounds, repeated-geometry candidates, and active KHR punctual lights; dormant alternate scenes no longer pollute the imported building view
- glTF/GLB hidden node handling now recognizes common visibility metadata in node/extras fields and excludes hidden subtrees from visible geometry, materials, bounds, and texture warnings while still counting hidden objects
- glTF/GLB material previews, material counts, texture references, and glass/transparency candidates are now scoped to materials used by the selected scene rather than all materials stored in the file
- glTF/GLB preview geometry now preserves original material-index bindings after selected-scene filtering, so imported scenes keep their active material colors even when dormant materials occupy earlier material slots
- glTF/GLB asset references and missing-asset warnings are scoped to texture images used by active-scene materials, reducing false missing-texture noise from inactive scene alternatives
- glTF/GLB material texture discovery includes common architectural material extensions: clearcoat, sheen, specular color, volume thickness, iridescence, and anisotropy
- renderer core handoff now carries typed imported PBR material requests with base color, roughness, metallic, opacity, semantic texture roles, project material scale, texture rotation, and glass optics instead of relying only on OBJ/MTL compatibility data
- import summaries and renderer intents now classify geometry fidelity as Exact Preview, Partial Preview, Proxy Preview, or Metadata Only; the Architect preview badge and Imports inspector surface this so compressed, proxy, and budget-clipped imports are not mistaken for complete renderable geometry
- renderer readiness now requires complete Exact Preview geometry, not just triangle metadata; partial and proxy previews stay available for inspection but the Render action is disabled until complete decoded mesh geometry is available
- import warnings call out proxy massing, metadata-only geometry, and missing referenced assets so CAD/BIM problems are visible before render queue handoff
- OBJ material counts from both `usemtl` and referenced `.mtl` libraries
- glTF/GLB material counts
- basic imported material previews from OBJ MTL and glTF PBR metadata, including base color, roughness, metallic, opacity, resolved texture image references, embedded/WebP texture sources, and texture-reference presence
- glTF architectural transparency detection from names, alpha modes, `KHR_materials_transmission`, and `KHR_materials_volume` so glazing/translucent materials are easier to find even when exporters use generic material names
- glTF/GLB meter units, with conservative OBJ unit hints from source comments
- external asset references for OBJ material libraries/textures and glTF images, including found/missing/embedded status
- OBJ bounds from parsed vertex positions
- glTF/GLB bounds from POSITION accessor min/max metadata
- KHR punctual light counts for glTF/GLB
- KHR punctual light previews for glTF/GLB, including type, color, intensity, range, and spot cone angles
- hidden/construction node candidates
- repeated mesh references suitable for instancing
- glass/glazing material candidates
- cleanup-plan warnings

The Architect toolbar and Architect menu expose “Import CAD/BIM Scene...” and switch the workspace into Modeling Review so the Imports inspector shows the imported source, import status, source state, geometry/material/light counts, object previews, basic material previews, material assignment readouts, warnings, and cleanup estimates. USD, FBX, and Blender are currently accepted as format summaries only; Blender still needs the renderer-side headless conversion bridge, and USD/FBX need dedicated loader bridges before they can populate renderable geometry.

Architect project packages now persist both the active `importedScene` and a bounded `importedScenes` history. This keeps the single-scene workflow simple while giving real-data testing a remembered import trail. The Imports inspector shows recent imports with status and headline geometry counts, and selecting an item restores it as the active import summary. Legacy packages that only contain `importedScene` are promoted into a one-item history during decode.

Imported scenes also store optional source metadata captured at import time: file size and content modification date. The Imports inspector shows these fields when present so real-data regressions can distinguish “same filename, changed source” cases without requiring immediate deep geometry diffing. Older package JSON without `sourceMetadata` remains readable.

The import service can now classify each remembered source as current, modified, missing, or unknown by comparing the stored metadata with the current file on disk. The Imports inspector surfaces this source state for both the active import and recent imports. Current or modified active sources can be reimported directly from the inspector, which refreshes the summary, cleanup plan, source metadata, active import, and bounded history entry.

External real-data fixtures live under `test_scenes/cad_bim_import` on local development machines. The current set includes Kenney CC0 furniture/interior OBJ+MTL/GLB assets, official Khronos GLB reference assets, and a modest NASA Vehicle Assembly Building GLB for building-scale import checks. Because `test_scenes/` is intentionally ignored, tests that use this folder quietly no-op when the assets are not present, but validate the summaries when the local fixture set has been downloaded.

## Report Baseline

`SunStudyReportGenerator` converts project metadata, sky settings, and generated sun-study samples into a stable report model. It currently exports:

- project/client metadata
- geo-location and time zone
- true north and project north offset
- sky mode, turbidity, and ground albedo
- per-sample local time, altitude, azimuth, project azimuth, direct-sun state, sun illuminance, and sky luminance
- optional matched EPW hour plus GHI, DNI, and DHI for weather-backed sun-study samples
- Markdown and CSV text representations

The Architect toolbar exposes a single report export action that writes the current sun study as Markdown. PDF generation should build on the same report model so visual report rendering remains separate from solar calculation and document persistence.

## Analysis Probe Baseline

`AnalysisProbeSet` stores architecture-oriented daylight probes independently from renderer geometry. A probe has:

- name
- position in normalized meters
- sampling normal
- target illuminance
- workflow tags

It also now stores lightweight rectangular `AnalysisSensorGrid` authoring metadata. A grid has:

- origin in meters
- U/V axes and sampling normal
- row and column counts
- point spacing in meters
- target illuminance

Grids expand into ordinary tagged `AnalysisProbe` records, so existing reports, summaries, provisional UI overlays, and future renderer-backed probe passes can consume the same probe list without a parallel analysis path.

`AnalysisProbeEvaluator` produces deterministic provisional readings from the current environment descriptor and active architectural lighting plan:

- direct illuminance
- sky illuminance
- fixture illuminance from active fixture position, direction, range, beam angle, dimming, and effective lumens
- total illuminance
- estimated luminance
- daylight factor
- target ratio

The Architect inspector exposes probes in a separate Analysis tab, keeping them accessible without crowding the default daylight controls. It now supports adding and removing probes, editing target lux, editing probe position and normal components directly, and authoring regular sensor grids that can regenerate tagged workplane probe points. Lighting-analysis setup no longer requires hand-editing project JSON. The preview draws sensor-grid footprints, internal grid lines, sample points, labels, and a stronger outline for the selected grid so grid authoring is spatially inspectable before the shared Metal viewport lands. Probe readouts show direct, sky, fixture, total, luminance, daylight-factor, sunlight-hour, and target-ratio estimates, which makes artificial lighting edits visible in the analysis workflow before renderer-integrated lux probes are available.

`AnalysisProbeSummary` reduces probe readings into architecture-facing quality indicators: probe count, target pass count, pass ratio, minimum/average/maximum illuminance, average direct/sky/fixture components, and fixture contribution share. The Lighting Analysis badge and inspector surface this summary so designers can quickly see whether a setup is underlit, overlit, daylight-dominant, or fixture-dominant without opening an exported report.

`AnalysisProbeReportGenerator` turns the active project, probe set, environment, and readings into a stable lighting-analysis report model with Markdown and CSV export, including summary quality indicators, sensor-grid counts, generated grid probe counts, manual/grid source labels, and the fixture-lux component separately from sun and sky. The toolbar Export action is contextual: Lighting Analysis exports the probe schedule/report, while other workspaces export the sun-study report.

These readings are intentionally product-layer estimates for workflow and UI scaffolding. Renderer-integrated lux/luminance probes should replace the estimator once the shared Metal viewport and path-traced analysis passes are wired.

## Weather Baseline

`ArchitecturalWeatherFile` stores imported climate context independently from renderer internals and project-authored location defaults. The initial importer supports EnergyPlus Weather files through `EPWWeatherParser`:

- station metadata: city, region, country, source, station id, latitude, longitude, UTC offset, and elevation
- hourly records for dry bulb, dew point, relative humidity, GHI, DNI, DHI, illuminance fields, wind, and sky cover
- conservative EPW missing-value handling, preserving unavailable fields as `nil`
- annual summaries for record count, dry-bulb min/average/max, total GHI/DNI/DHI, average wind speed, and missing-field warnings
- optional persistence in `.rla` packages through `ArchitecturalProjectPackage.weatherFile`
- Markdown and CSV weather summary reports

The Architect inspector includes a Weather tab that imports/replaces EPW files, shows station and annual climate summaries, reports whether the source file still exists, shows the matched EPW record for the active study hour, and offers an explicit “Use Station Location” action. Project latitude, longitude, elevation, and time zone remain the active defaults until the user chooses that action; when the project defaults differ from the weather station they are tinted so precedence is visible instead of implicit. The sun-study strip marks weather-backed frames with an EPW badge, and sun-study reports include matched EPW hour, GHI, DNI, and DHI columns beside the derived sun/sky values.

## Site Compositing Baseline

`SiteCompositingContext` stores backplate and context imagery independently from renderer internals. It supports:

- backplate images
- HDRIs
- panoramas
- drone photos
- site photos
- licensed map imagery placeholders
- planar, equirectangular, and vertical-perspective projections
- camera-match focal length, horizon, lens shift, and vertical correction settings
- shadow catcher plane height, opacity, and ground tint

The Architect inspector exposes site controls in a dedicated Site mode. It now supports adding and removing backgrounds while preserving at least one editable background, plus editing type, projection, exposure, rotation, opacity, camera-match settings, and shadow-catcher controls. The model stores security bookmark placeholders only; it does not assume Google Earth, a map provider, or any specific capture workflow. Renderer integration should use this context to configure backplates, environment maps, camera matching, and shadow-catcher materials.

`SiteCompositingScheduleReportGenerator` exports site compositing setup as Markdown or CSV, including active background, background type/projection, exposure, rotation, opacity, bookmark presence, camera-match settings, and shadow-catcher settings. The toolbar Export action is contextual: Site exports the compositing schedule, Render exports the preset schedule, Camera exports the camera schedule, Materials exports the material schedule, Lighting exports the lighting schedule, Lighting Analysis exports the probe report, and Daylight exports the sun-study report.

## Material Library Baseline

`ArchitecturalMaterialLibrary` stores architecture-oriented materials independently from the renderer BSDF layer. It supports:

- material categories such as concrete, plaster, brick, wood, terrazzo, glass, metals, roofing, fabrics, and translucent materials
- real-world texture width and height in meters
- texture rotation
- manufacturer tags
- favorites
- recent material tracking
- glass presets for low iron, frosted, tinted, laminated, architectural glazing, and translucent polycarbonate

`ArchitecturalMaterialLibrary` now supports adding and removing materials while preserving at least one editable material in the library. The Material inspector exposes material creation/removal alongside category, name, manufacturer, real-world scale, texture rotation, favorite, recent-use, and glass preset editing.

Glass presets expose IOR, transmission, absorption, roughness, tint, thickness, and shadow transparency. The Architect inspector can edit the selected material and switch glass presets without coupling these UI concepts directly into the renderer core.

`ArchitecturalMaterialAssignmentSet` now persists explicit links from imported material names or imported object names to curated `ArchitecturalMaterialDescriptor` values. Renderer intent applies these links before the core handoff: imported material assignments rename/enrich matching material previews and update object/triangle material bindings, while object assignments can override all triangles in a named imported object. Name matching remains a fallback for simple imports, but explicit assignments are now available for real CAD/BIM scenes where source materials are generic names like `Material_004`. The Material inspector exposes compact assignment controls for the active import, grouped into Imported Materials and Imported Objects so users can bind source names without leaving the architecture workflow. The Imports inspector mirrors assignment state in object and material previews so Modeling Review shows which source items are already mapped, reports source and triangle-weighted assignment coverage, flags stale assignments whose source names disappeared from the active import or whose curated target material was deleted, and can clear only those invalid assignments.

`MaterialScheduleReportGenerator` exports the material library as Markdown or CSV, including real-world dimensions, texture rotation, manufacturer, favorite/recent flags, glass optical summary fields, explicit CAD/BIM imported material/object assignment rows, and active-import coverage rows that make unmapped source materials and objects visible during cleanup. Architect report exports now use shared escaping for real CAD/BIM source names: CSV handles commas, quotes, and line breaks, while Markdown tables escape pipes and normalize line breaks. This is applied across project, material, lighting, camera, render preset, analysis, site compositing, and sun-study reports. The toolbar Export action is contextual: when the Material inspector is active it exports the material schedule, Lighting exports the lighting schedule, Lighting Analysis exports the probe report, and the daylight workflow exports the sun-study report.

## Lighting Baseline

`ArchitecturalLightingPlan` stores architecture-oriented fixture intent independently from core renderer light objects. It supports:

- point, spot, area, linear, emissive panel, and IES fixture types
- daylight, facade, interior, emergency, nighttime, and presentation mood lighting groups
- lumen, candela, and watt-style intensity inputs
- Kelvin color temperature
- dimming
- group isolation
- IES profile references with display name, bookmark placeholder, and manufacturer tag
- editable fixture position, aim direction, physical range, and beam angle

`ArchitecturalLightingPlan` now supports adding and removing fixtures while preserving at least one editable fixture in the plan. The Lighting inspector exposes fixture creation/removal alongside fixture type, group, units, intensity, dimming, Kelvin, fixture placement, aim vector, beam/range controls, and IES metadata editing. The SwiftUI preview uses those same values for selected-fixture highlighting, beam cones, aim lines, light pools, surface tinting, and lighting-analysis estimates, so lighting edits produce visible feedback before the final Metal viewport and renderer execution path are connected.

`ArchitecturalLightFixture.effectiveLumens` gives the product layer a normalized value for queue previews and renderer bridging. The current conversion is intentionally simple for non-IES fixtures: candela assumes an omnidirectional 4pi steradian distribution until the renderer consumes a real distribution. `IESPhotometricParser` now parses common LM-63 `TILT=NONE` photometric files into angle and candela tables for renderer handoff, and the core distribution object can interpolate candela values for renderer light evaluation.

`LightingScheduleReportGenerator` exports the active lighting plan as Markdown or CSV, including isolated group, effective lumens, fixture type, lighting group, position, normalized direction, range, beam angle, intensity input, dimming, Kelvin, IES profile, and manufacturer. The toolbar Export action is contextual: when the Lighting inspector is active it exports the lighting schedule, Lighting Analysis exports the probe report, and the daylight workflow exports the sun-study report.

## Ladybug/Honeybee Interoperability Plan

Ladybug Tools is a useful reference ecosystem for architecture-grade environmental analysis, but it should not become a hard runtime dependency of the native RayLoom Architect product layer. Treat it as an interoperability, validation, and workflow-alignment track:

- use EPW weather files as the first shared environmental data format
- support HBJSON import/export as a future daylight-analysis interchange format
- align RayLoom analysis vocabulary with common daylight metrics: daylight autonomy, continuous daylight autonomy, useful daylight illuminance, annual sunlight exposure, daylight factor, illuminance, luminance, sun hours, and shadow accumulation
- use Honeybee/Radiance outputs as optional validation references for RayLoom daylight studies
- keep all native Swift models and renderer adapters license-clean; do not copy AGPL implementation code into RayLoom

### EPW Weather Baseline

The first implementation step should be an `ArchitecturalWeather` model in `RayLoom_ArchitectKit`:

- weather station metadata: city, region, country, source id, latitude, longitude, elevation, and time zone
- hourly records: dry bulb, dew point, relative humidity, direct normal radiation, diffuse horizontal radiation, global horizontal radiation, wind speed/direction, and sky cover
- annual summary: record count, temperature range, average dry bulb, total GHI/DNI/DHI, average wind speed, and missing-field warnings
- document persistence in `.rla` packages as optional project weather context
- a clean Weather inspector panel with import, station summary, annual climate summary, and source-state reporting

EPW import should update project location only through an explicit user action. Weather-file defaults may inform daylight studies, but project-authored location, north orientation, and time-zone settings keep precedence and should remain visually distinguishable in the UI.

### HBJSON and Sensor Grid Track

HBJSON is the most useful future bridge into Honeybee-style daylight workflows. RayLoom should initially export a constrained architecture scene package rather than attempt full Honeybee parity:

- meters-normalized geometry references from the existing CAD/BIM import handoff
- assigned architectural materials with visible/transmissive/glass categories
- apertures and glazing candidates inferred from material assignments
- analysis grids from `AnalysisProbeSet` and future rectangular/mesh sensor grids
- project location, north orientation, sky/weather reference, and study period metadata

`ArchitecturalHBJSONInterchangeExporter` now creates a first constrained JSON interchange document from RayLoom-owned models. It is intentionally labeled `RayLoomArchitectHBJSONInterchange`, not official Honeybee HBJSON. The document includes project location/orientation, imported CAD/BIM scene references and bounds, material library and imported material summaries, aperture classifications inferred from glass assignments or glazing names, sensor grids, expanded analysis probes, optional EPW weather reference metadata, and warnings when geometry or sensor grids are missing. The Architect menu exposes “Export HBJSON Interchange...” as a deliberate interchange export separate from contextual reports.

Import should start narrower than export: read project location, sensor grids, apertures, and material categories first. Full construction assemblies, schedules, HVAC, and energy simulation semantics should remain out of scope until a dedicated building-physics module exists.

### Daylight Metrics Roadmap

The current analysis probes are deterministic product-layer estimates. The Ladybug/Honeybee alignment track should graduate them into renderer-backed and weather-backed metrics in this order:

1. Point-in-time illuminance and luminance passes from the renderer.
2. Annual daylight metric aggregation: DA, cDA, UDI, ASE, sunlight hours, and shadow accumulation.
3. False-color legends, threshold overlays, schedules, contact sheets, and PDF reports.
4. Optional external validation exports that can be compared against Honeybee/Radiance results on shared scenes.

This keeps the product direction compatible with established daylight-analysis workflows while preserving RayLoom's core design: native macOS UX, domain-agnostic renderer internals, and architecture-specific behavior isolated in `RayLoom_ArchitectKit`.

## Next Milestones

1. Continue extracting reusable renderer code into `RayLoom_Core` and move the existing app onto that library target.
2. Replace the current file-based `RayLoomCoreRenderRequest` bridge with direct construction of concrete renderer scene/environment/camera/material/light objects.
3. Replace the SwiftUI massing preview with the shared Metal viewport.
4. Connect `ArchitecturalRenderQueueExecutor` to the shared renderer queue and output pipeline, then add frame-level completion records once real render jobs return.
5. Add richer assignment affordances in the scene hierarchy and preview selection model, building on the current Material inspector assignment controls.
6. Convert parsed IES photometric distributions into renderer-side light evaluation and importance sampling.
7. Add HBJSON import for constrained project location, material categories, aperture hints, and sensor grids.
8. Add renderer-backed point-in-time illuminance/luminance passes for probe and sensor-grid points.
9. Add annual weather-backed daylight metric aggregation on top of EPW records and sensor grids.
10. Add PDF layout rendering and contact-sheet images on top of the report model.
