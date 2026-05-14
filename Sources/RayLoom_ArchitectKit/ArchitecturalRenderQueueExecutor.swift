import Foundation
import RayLoom_Core

public struct ArchitecturalRenderQueueHandoff: Equatable, Sendable {
    public var packet: ArchitecturalRenderExecutionPacket
    public var request: RayLoomCoreRenderRequest
    public var directory: URL

    public init(packet: ArchitecturalRenderExecutionPacket,
                request: RayLoomCoreRenderRequest,
                directory: URL) {
        self.packet = packet
        self.request = request
        self.directory = directory
    }
}

public enum ArchitecturalRenderQueueExecutorError: Error, Equatable, Sendable {
    case noRenderableFrame
    case adapterFailed(ArchitecturalCoreRenderAdapterError)
}

public struct ArchitecturalRenderQueueExecutor: Sendable {
    private let adapter: ArchitecturalCoreRenderAdapter

    public init(adapter: ArchitecturalCoreRenderAdapter = ArchitecturalCoreRenderAdapter()) {
        self.adapter = adapter
    }

    public func prepareNextCoreRequest(queue: inout ArchitecturalRenderQueue,
                                       outputRoot: URL,
                                       fileManager: FileManager = .default) throws -> ArchitecturalRenderQueueHandoff {
        guard let packet = queue.beginNextRenderableJob() else {
            throw ArchitecturalRenderQueueExecutorError.noRenderableFrame
        }

        let directory = outputRoot.appendingPathComponent(sanitizedDirectoryName(packet), isDirectory: true)
        do {
            let request = try adapter.makeRequest(packet: packet, in: directory, fileManager: fileManager)
            return ArchitecturalRenderQueueHandoff(packet: packet, request: request, directory: directory)
        } catch let error as ArchitecturalCoreRenderAdapterError {
            queue.markJob(id: packet.jobID, status: .failed)
            throw ArchitecturalRenderQueueExecutorError.adapterFailed(error)
        } catch {
            queue.markJob(id: packet.jobID, status: .failed)
            throw ArchitecturalRenderQueueExecutorError.adapterFailed(.unreadableDestination(directory.path))
        }
    }

    private func sanitizedDirectoryName(_ packet: ArchitecturalRenderExecutionPacket) -> String {
        let raw = "\(packet.outputBasename)-\(packet.frameID.uuidString)"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = raw.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let collapsed = String(scalars)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? packet.frameID.uuidString : collapsed
    }
}

public extension ArchitecturalRenderQueue {
    mutating func markJob(id: UUID, status: ArchitecturalRenderJobStatus) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else {
            return
        }
        jobs[index].status = status
    }
}
