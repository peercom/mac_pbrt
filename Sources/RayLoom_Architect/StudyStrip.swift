import RayLoom_ArchitectKit
import SwiftUI

struct StudyStrip: View {
    let project: ArchitecturalProject
    let solarPosition: SolarPosition
    let environment: EnvironmentLightingDescriptor
    let studySamples: [SunStudySample]
    let renderQueue: ArchitecturalRenderQueue
    @Binding var activeStudyDate: Date

    private var timeFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }

    var body: some View {
        HStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(studySamples) { sample in
                        Button {
                            activeStudyDate = sample.date
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(timeFormatter.string(from: sample.date))
                                    .font(.headline.monospacedDigit())
                                Text("\(sample.solarPosition.altitudeDegrees, specifier: "%.1f") deg alt")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("\(sample.environment.sun?.illuminanceLux ?? 0, specifier: "%.0f") lux")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                if sample.weatherRecord != nil {
                                    Text("EPW")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                            }
                            .frame(width: 112, alignment: .leading)
                            .padding(10)
                            .background(sample.date == activeStudyDate ? .regularMaterial : .thinMaterial,
                                        in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            QueueSummaryView(renderQueue: renderQueue, studyFrameCount: studySamples.count)
                .frame(width: 170, alignment: .leading)
            VStack(alignment: .trailing) {
                Text(environment.mode.rawValue)
                    .font(.caption.weight(.semibold))
                Text("Sun \(environment.sun?.illuminanceLux ?? 0, specifier: "%.0f") lux / sky \(environment.skyLuminanceCandelaPerSquareMeter, specifier: "%.0f") cd/m2")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("\(solarPosition.direction.x, specifier: "%.2f"), \(solarPosition.direction.y, specifier: "%.2f"), \(solarPosition.direction.z, specifier: "%.2f")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

struct QueueSummaryView: View {
    let renderQueue: ArchitecturalRenderQueue
    let studyFrameCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Render Queue")
                .font(.headline)
            Text("\(renderQueue.jobs.count) jobs / \(renderQueue.queuedFrameCount) frames")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("\(renderQueue.renderableFrameCount) ready / \(renderQueue.blockedFrameCount) blocked")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(renderQueue.blockedFrameCount > 0 ? Color.orange : Color.secondary)
            if let next = renderQueue.nextExecutionPacket {
                Text(next.outputBasename)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text("\(studyFrameCount) frame study")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}
