# Distributed Network Rendering — Feasibility Report

## Goal

Autodiscover other Macs running mac\_pbrt on the local network and distribute path tracing work across them, combining results into a single image. All using Apple-native frameworks.

---

## 1. Device Discovery

### Recommended: Network.framework + Bonjour

Register a Bonjour service (e.g. `_macpbrt._tcp`) via `NWListener`. Other instances discover it via `NWBrowser`. Discovery is zero-config over mDNS/DNS-SD — no manual IP entry needed. TXT records can carry metadata (GPU name, VRAM, current load).

```swift
// Advertise
let listener = try NWListener(using: .tcp, on: 9274)
listener.service = NWListener.Service(name: "MyMac", type: "_macpbrt._tcp")
listener.stateUpdateHandler = { state in ... }
listener.newConnectionHandler = { connection in ... }
listener.start(queue: .main)

// Discover
let browser = NWBrowser(for: .bonjour(type: "_macpbrt._tcp", domain: nil), using: .tcp)
browser.browseResultsChangedHandler = { results, changes in
    for result in results {
        // result.endpoint contains the discovered node
    }
}
browser.start(queue: .main)
```

**Requirements:**
- `NSLocalNetworkUsageDescription` in Info.plist
- `NSBonjourServices` array containing `_macpbrt._tcp`
- Entitlements: `com.apple.security.network.client` + `com.apple.security.network.server`

### Why not MultipeerConnectivity?

- Hard limit of 8 peers per session
- Delegate-based API not updated for Swift concurrency
- Less control over connection parameters
- Designed for small ad-hoc groups, not render farms

### Why not NSNetService?

Legacy API, superseded by NWBrowser/NWListener. No reason to use for new code.

---

## 2. Data Transfer

### Recommended: NWConnection (TCP + TLS)

The same `NWConnection` objects from discovery transition directly into data transfer. Supports TCP (reliable, ordered) and built-in TLS.

**Message protocol for mac\_pbrt:**

| Message | Direction | Content |
|---------|-----------|---------|
| `HANDSHAKE` | Both | Version, GPU capabilities, available VRAM |
| `SCENE_DATA` | Coordinator → Worker | Loom binary (chunked) |
| `RENDER_TASK` | Coordinator → Worker | Tile rect, sample range, camera params |
| `TILE_RESULT` | Worker → Coordinator | HDR float4 pixel data for completed tile |
| `HEARTBEAT` | Both | Load status, progress |
| `CANCEL` | Coordinator → Worker | Abort current render |

**Bandwidth estimate:**
- 1920×1080 at float4 (16 bytes/pixel) = ~32 MB total image
- Split into 64×64 tiles = 510 tiles, ~64 KB each
- Over gigabit ethernet (~100 MB/s): full image transfers in < 1 second
- Scene data (Loom format): typically 10–500 MB, one-time transfer per render

**Important:** `NWConnection.send()` can enqueue faster than the network drains. Implement chunked sending with completion-handler flow control for large scene transfers.

### Scene Serialization

The existing `.loom` binary format is ideal for scene transfer — already a compact serialization of the full scene. The coordinator sends the Loom file; workers deserialize and build local Metal acceleration structures.

---

## 3. Work Partitioning

### Metal cannot share GPU work across the network

Each Mac must have its own complete Metal pipeline, acceleration structures, and textures. There is no Metal API for distributing GPU compute across machines.

### Recommended: Tile-Based Distribution

Industry-standard approach (used by Blender Cycles, Arnold, RenderMan):

```
┌────────────────────────────────────────────┐
│           Output Image (1920×1080)          │
│  ┌──┬──┬──┬──┬──┬──┬──┬──┬──┬──┬──┬──┐    │
│  │A │A │A │B │B │B │C │C │C │D │D │D │    │
│  ├──┼──┼──┼──┼──┼──┼──┼──┼──┼──┼──┼──┤    │
│  │A │A │A │B │B │B │C │C │C │D │D │D │    │
│  ├──┼──┼──┼──┼──┼──┼──┼──┼──┼──┼──┼──┤    │
│  │  Each letter = assigned worker node │    │
│  └──┴──┴──┴──┴──┴──┴──┴──┴──┴──┴──┴──┘    │
└────────────────────────────────────────────┘
```

**Dynamic load balancing:**
- Start with equal tile distribution
- Track per-tile render time on each node
- Faster nodes (M4 Max vs M1) get more tiles in subsequent batches
- Adaptive tile sizes: start large (128×128) for GPU efficiency, shrink near the end to avoid stragglers

**What each worker node needs:**
1. Complete scene data (via Loom format) — one-time transfer
2. Metal acceleration structures — rebuilt locally (cannot be serialized)
3. Tile assignment (x, y, width, height, sample range)
4. Camera and film parameters

### Alternative: Sample-Based Partitioning

Each node renders the full image but with different sample ranges. Final image = average of all nodes' contributions. Perfect load balance, but requires transferring full-resolution images from every node. Could be combined with tile-based for best of both.

---

## 4. Distributed Swift Actors

### Overview

Distributed actors (Swift 5.7+) extend the actor model across process/machine boundaries:

```swift
distributed actor RenderWorker {
    typealias ActorSystem = SomeClusterSystem

    distributed func renderTile(sceneID: UUID, tile: TileSpec, samples: Range<Int>) -> TileResult {
        // Runs on the remote machine's GPU
        // Parameters and return values must be Codable
        // Implicitly async throws when called remotely
    }

    distributed func reportStatus() -> NodeStatus { ... }
}
```

**Key properties:**
- `distributed func` params/returns must be `Codable`
- Remote calls are implicitly `async throws`
- Location transparency: caller code is identical for local or remote actors
- The `ActorSystem` handles serialization, networking, and lifecycle

### Transport: `swift-distributed-actors` (DistributedCluster)

Apple's reference implementation, currently at v1.0.0-beta.3:
- Built on SwiftNIO
- SWIM protocol for cluster membership and failure detection
- Peer-to-peer topology
- Receptionist pattern for actor discovery

### Maturity Assessment

| Aspect | Status |
|--------|--------|
| Language feature (`distributed actor`) | **Stable** in Swift 5.7+ / Swift 6 |
| Compiler support | **Production-ready** |
| `DistributedCluster` library | **Beta** — not production-stable |
| API stability guarantee | None until 1.0 |
| Documentation | Work in progress |

### Recommendation

Use distributed actors as an **optional coordination layer** for task assignment and status reporting. Use raw `NWConnection` for bulk data transfer (scene data, tile pixels). Don't depend on `DistributedCluster` as the sole networking layer — it's too immature. A thin custom protocol over Network.framework is more reliable.

---

## 5. Apple Precedents

### Apple Compressor

- Splits video into segments, distributes to networked Macs running Compressor
- Uses Bonjour for discovery
- Requires same-version Compressor on all nodes
- Requires shared filesystem (NFS/SMB) for source media
- Architecturally identical to what mac\_pbrt would do with tiles

### Xcode Distributed Builds (Historical)

- Supported via `distcc` up to Xcode 4.3, then removed
- Never replaced natively
- Third-party tools like DistCode attempted to restore this

### Mac Mini Render Farms (Real-World)

Sketch runs 20 M1 Mac minis for rendering. Key finding: **gigabit ethernet minimum required** — Wi-Fi latency makes distributed rendering slower than single-machine.

---

## 6. Security

### TLS with Network.framework

```swift
let tlsOptions = NWProtocolTLS.Options()
let parameters = NWParameters(tls: tlsOptions)
let listener = try NWListener(using: parameters, on: 9274)
```

### Recommended: PSK-Based Pairing

When a user enables "Network Rendering", generate a random 6-digit code displayed on screen. Other nodes enter this code to join the cluster. Derive a TLS pre-shared key from the code. Simple UX, strong encryption.

### App Sandbox Entitlements

```xml
<key>com.apple.security.network.client</key>
<true/>
<key>com.apple.security.network.server</key>
<true/>
```

Starting with macOS 15, the system prompts the user for local network access permission via `NSLocalNetworkUsageDescription`.

---

## 7. Recommended Architecture

```
┌─────────────────────────────────────────────┐
│           COORDINATOR NODE (User's Mac)      │
│                                              │
│  ┌──────────┐  ┌───────────┐  ┌──────────┐  │
│  │ Scene    │  │ Tile      │  │ Tile     │  │
│  │ Manager  │  │ Scheduler │  │ Composer │  │
│  └────┬─────┘  └─────┬─────┘  └────▲─────┘  │
│       │               │             │         │
│       │          NWListener         │         │
│       │          (Bonjour)          │         │
└───────┼───────────────┼─────────────┼────────┘
        │               │             │
    .loom scene    Tile tasks    Tile results
    (NWConnection) (NWConnection) (NWConnection)
        │               │             │
┌───────▼───────────────▼─────────────┼────────┐
│  ┌──────────┐  ┌───────────┐  ┌─────┴────┐  │
│  │ Scene    │  │ Wavefront │  │ Result   │  │
│  │ Loader   │  │ Integrator│  │ Sender   │  │
│  └──────────┘  └───────────┘  └──────────┘  │
│                                              │
│           WORKER NODE (Remote Mac)           │
└──────────────────────────────────────────────┘
```

### Technology Stack

| Layer | Technology | Rationale |
|-------|-----------|-----------|
| Discovery | NWBrowser + NWListener (Bonjour) | Zero-config, native, async-friendly |
| Control plane | Simple message protocol over NWConnection | Reliable, no external dependencies |
| Data plane | NWConnection (TCP + TLS) | High throughput for scene data and tiles |
| Scene serialization | Existing Loom format | Already implemented, binary-compact |
| Work partitioning | Tile-based + dynamic load balancing | Industry standard for distributed PT |
| Security | TLS with PSK from pairing code | Simple UX, strong encryption |
| Coordination (optional) | Distributed actors | Clean RPC if DistributedCluster matures |

---

## 8. Implementation Phases

### Phase 1 — Networking Foundation (~2–3 weeks)

- `NWListener` advertising `_macpbrt._tcp` Bonjour service
- `NWBrowser` discovering peer nodes
- Basic message protocol: handshake, heartbeat, capabilities
- UI: "Network Rendering" preferences panel showing discovered nodes

### Phase 2 — Scene Distribution (~2–3 weeks)

- Serialize current scene to Loom format in-memory
- Chunked transfer over NWConnection with flow control
- Worker: receive Loom, deserialize, build Metal acceleration structures
- Verify identical single-tile output between coordinator and worker

### Phase 3 — Distributed Rendering (~3–4 weeks)

- Tile scheduler: divide image, maintain work-stealing queue
- Workers request tiles, render via WavefrontIntegrator, return HDR results
- Coordinator composites tiles into Film
- Dynamic load balancing based on per-node GPU speed
- Handle node disconnection (reassign incomplete tiles)

### Phase 4 — Polish (~1–2 weeks)

- TLS encryption with pairing code
- Progress UI showing per-node contribution
- Adaptive tile sizing
- Resume/reconnect on transient network failures

**Total estimated effort: 8–12 weeks**

---

## 9. Risks and Mitigations

| Risk | Impact | Mitigation |
|------|--------|------------|
| Scene too large to transfer | Blocks render start | Stream progressively; cache on workers |
| Accel structure build time on workers | Delays distributed start | Workers pre-build while coordinator renders locally |
| Network bandwidth bottleneck | Slow tile transfer | Half-float compression for intermediate tiles |
| FP non-determinism across GPU generations | Visible tile seams | Non-issue: stochastic noise masks differences |
| DistributedCluster instability | Runtime crashes | Use plain NWConnection protocol instead |
| Wi-Fi latency | Slower than single machine | Require/recommend ethernet; warn in UI |

---

## 10. Verdict

**Entirely feasible using Apple-native technologies.** The recommended stack (Network.framework + Bonjour + Loom + tile distribution) maps cleanly onto the existing WavefrontIntegrator architecture. No third-party dependencies required. The main engineering effort is the tile scheduler, scene distribution, and worker lifecycle management — not the networking itself.

The existing codebase is well-positioned: Loom format handles scene serialization, WavefrontIntegrator already renders to a pixel buffer that can be partitioned into tiles, and Network.framework provides clean Swift APIs for everything from discovery to encrypted data transfer.

### References

- [Network.framework — NWBrowser](https://developer.apple.com/documentation/network/nwbrowser)
- [Network.framework — NWListener](https://developer.apple.com/documentation/network/nwlistener)
- [Network.framework — NWConnection](https://developer.apple.com/documentation/network/nwconnection)
- [WWDC 2018 — Networking with Bonjour](https://developer.apple.com/videos/play/wwdc2018/715/)
- [WWDC 2022 — Meet distributed actors](https://developer.apple.com/videos/play/wwdc2022/110356/)
- [Swift.org — Distributed Actors](https://www.swift.org/blog/distributed-actors/)
- [apple/swift-distributed-actors](https://github.com/apple/swift-distributed-actors)
- [App Sandbox entitlements](https://developer.apple.com/documentation/security/app_sandbox_entitlements)
- [Sketch render farm blog](https://www.sketch.com/blog/improving-our-render-farm-with-m1-macs/)
- [Compressor distributed rendering](https://support.apple.com/guide/compressor/intro-to-distributed-processing-cpsr3f982a8/mac)
