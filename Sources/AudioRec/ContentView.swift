import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var recorder = SystemAudioRecorder()
    @State private var outputFormat: OutputFormat = .mp3

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: recorder.isRecording ? "waveform.circle.fill" : "waveform.circle")
                .font(.system(size: recorder.isEditing ? 48 : 72))
                .foregroundStyle(recorder.isRecording ? Color.red : Color.accentColor)
            VStack(spacing: 7) {
                Text(title).font(.title2.bold())
                Text(recorder.status)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 600)
            }
            if recorder.isRecording { recordingControls }
            else if recorder.isEditing { editor }
            else {
                Button { Task { await recorder.start() } } label: {
                    Label("Start Recording", systemImage: "record.circle").frame(minWidth: 220)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(recorder.isBusy)
            }
        }
        .padding(30)
    }

    private var title: String {
        recorder.isRecording ? "Recording" : recorder.isEditing ? "Trim and Export" : "AudioRec"
    }

    private var recordingControls: some View {
        VStack(spacing: 16) {
            Text(recorder.elapsed.formattedDuration)
                .font(.system(.title3, design: .monospaced).monospacedDigit())
            LevelMeter(levels: recorder.levels).frame(width: 390, height: 38)
            Button { Task { await recorder.stopForEditing() } } label: {
                Label("Stop", systemImage: "stop.fill").frame(minWidth: 220)
            }
            .buttonStyle(.borderedProminent).tint(.red).controlSize(.large).disabled(recorder.isBusy)
        }
    }

    private var editor: some View {
        VStack(spacing: 16) {
            WaveformView(
                samples: recorder.waveform,
                startFraction: recorder.trimStart / max(recorder.recordingDuration, 0.001),
                endFraction: recorder.trimEnd / max(recorder.recordingDuration, 0.001)
            )
            .frame(width: 600, height: 130)

            VStack(spacing: 6) {
                HStack {
                    Text("Start: \(recorder.trimStart.formattedDurationPrecise)").frame(width: 110, alignment: .leading)
                    Slider(value: $recorder.trimStart, in: 0...max(0, recorder.trimEnd - 0.1))
                }
                HStack {
                    Text("End: \(recorder.trimEnd.formattedDurationPrecise)").frame(width: 110, alignment: .leading)
                    Slider(value: $recorder.trimEnd, in: min(recorder.recordingDuration, recorder.trimStart + 0.1)...recorder.recordingDuration)
                }
            }
            .font(.caption.monospacedDigit())

            HStack(spacing: 14) {
                Picker("Format", selection: $outputFormat) {
                    ForEach(OutputFormat.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).frame(width: 210)
                Button("Cancel") { recorder.discardEditing() }.disabled(recorder.isBusy)
                Button("Export…") {
                    guard let destination = chooseDestination(format: outputFormat) else { return }
                    Task { await recorder.export(to: destination, format: outputFormat) }
                }
                .buttonStyle(.borderedProminent).disabled(recorder.isBusy)
            }
        }
    }

    private func chooseDestination(format: OutputFormat) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Recording-\(Date.now.fileNameTimestamp).\(format.fileExtension)"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

private struct LevelMeter: View {
    let levels: [Float]
    var body: some View {
        VStack(spacing: 5) {
            meter(label: "L", level: levels.first ?? 0)
            meter(label: "R", level: levels.count > 1 ? levels[1] : levels.first ?? 0)
        }
    }
    private func meter(label: String, level: Float) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption.monospaced()).frame(width: 12)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(level > 0.88 ? Color.red : level > 0.68 ? Color.orange : Color.green)
                        .frame(width: geometry.size.width * CGFloat(max(0.015, min(level, 1))))
                        .animation(.linear(duration: 0.06), value: level)
                }
            }
        }
    }
}

private struct WaveformView: View {
    let samples: [Float]
    let startFraction: Double
    let endFraction: Double
    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
            let step = size.width / CGFloat(max(samples.count, 1))
            var waveform = Path()
            for (index, sample) in samples.enumerated() {
                let x = CGFloat(index) * step
                let amplitude = max(1, CGFloat(sample) * middle * 0.92)
                waveform.move(to: CGPoint(x: x, y: middle - amplitude))
                waveform.addLine(to: CGPoint(x: x, y: middle + amplitude))
            }
            context.stroke(waveform, with: .color(.accentColor), lineWidth: max(1, step * 0.7))
            let startX = size.width * CGFloat(startFraction)
            let endX = size.width * CGFloat(endFraction)
            context.fill(Path(CGRect(x: 0, y: 0, width: startX, height: size.height)), with: .color(.black.opacity(0.42)))
            context.fill(Path(CGRect(x: endX, y: 0, width: size.width - endX, height: size.height)), with: .color(.black.opacity(0.42)))
            context.fill(Path(CGRect(x: startX - 1, y: 0, width: 2, height: size.height)), with: .color(.orange))
            context.fill(Path(CGRect(x: endX - 1, y: 0, width: 2, height: size.height)), with: .color(.orange))
        }
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
}

private extension TimeInterval {
    var formattedDuration: String {
        let seconds = Int(self)
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
    var formattedDurationPrecise: String {
        String(format: "%02d:%05.2f", Int(self) / 60, self.truncatingRemainder(dividingBy: 60))
    }
}

private extension Date {
    var fileNameTimestamp: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: self)
    }
}
