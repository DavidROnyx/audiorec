@preconcurrency import AVFoundation
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

enum OutputFormat: String, CaseIterable, Identifiable {
    case mp3, wav
    var id: Self { self }
    var label: String { self == .mp3 ? "MP3 320 kbps" : "Lossless WAV" }
    var fileExtension: String { rawValue }
    var contentType: UTType { self == .mp3 ? .mp3 : .wav }
}

@MainActor
final class SystemAudioRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var isEditing = false
    @Published private(set) var isBusy = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var levels: [Float] = [0, 0]
    @Published private(set) var waveform: [Float] = []
    @Published private(set) var recordingDuration: TimeInterval = 0
    @Published var trimStart: TimeInterval = 0
    @Published var trimEnd: TimeInterval = 0
    @Published private(set) var status = "Record your Mac's audio directly, without using the microphone."

    private var stream: SCStream?
    private var writer: AudioSampleWriter?
    private var timer: Timer?
    private var startedAt: Date?
    private var temporaryURL: URL?

    func start() async {
        guard !isRecording, !isEditing, !isBusy else { return }
        isBusy = true
        status = "Requesting system audio access…"
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { throw RecorderError.noDisplay }
            let configuration = SCStreamConfiguration()
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2

            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("AudioRec-\(UUID().uuidString).wav")
            let sampleWriter = try AudioSampleWriter(outputURL: tempURL) { [weak self] newLevels in
                Task { @MainActor [weak self] in self?.levels = newLevels }
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let captureStream = SCStream(filter: filter, configuration: configuration, delegate: nil)
            try captureStream.addStreamOutput(sampleWriter, type: .audio, sampleHandlerQueue: sampleWriter.queue)
            try await captureStream.startCapture()

            stream = captureStream
            writer = sampleWriter
            temporaryURL = tempURL
            isRecording = true
            isBusy = false
            startedAt = .now
            elapsed = 0
            levels = [0, 0]
            status = "Recording system audio — AudioRec's own sound is excluded."
            startTimer()
        } catch {
            isBusy = false
            status = Self.message(for: error)
        }
    }

    func stopForEditing() async {
        guard isRecording, !isBusy, let stream, let writer, let temporaryURL else { return }
        isBusy = true
        timer?.invalidate()
        timer = nil
        levels = [0, 0]
        status = "Preparing the waveform…"
        do {
            try await stream.stopCapture()
            try await writer.finish()
            let analysis = try Self.analyzeAudio(at: temporaryURL)
            waveform = analysis.samples
            recordingDuration = analysis.duration
            trimStart = 0
            trimEnd = analysis.duration
            self.stream = nil
            self.writer = nil
            startedAt = nil
            isRecording = false
            isEditing = true
            isBusy = false
            status = "Adjust the start and end, then choose an export format."
        } catch {
            cleanupTemporaryFile()
            resetState()
            status = "Recording failed: \(error.localizedDescription)"
        }
    }

    func export(to destination: URL, format: OutputFormat) async {
        guard isEditing, !isBusy, let source = temporaryURL else { return }
        isBusy = true
        status = "Trimming and exporting as \(format.rawValue.uppercased())…"
        let start = trimStart
        let end = trimEnd
        do {
            let trimmed = FileManager.default.temporaryDirectory
                .appendingPathComponent("AudioRec-export-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: trimmed) }
            try Self.writeTrimmedWAV(source: source, destination: trimmed, start: start, end: end)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            if format == .mp3 {
                try Self.convertToMP3(source: trimmed, destination: destination)
            } else {
                try FileManager.default.copyItem(at: trimmed, to: destination)
            }
            cleanupTemporaryFile()
            resetState()
            status = "Saved \(format.rawValue.uppercased()) to \(destination.deletingLastPathComponent().path)."
        } catch {
            isBusy = false
            status = "Export failed: \(error.localizedDescription)"
        }
    }

    func discardEditing() {
        cleanupTemporaryFile()
        resetState()
        status = "Recording discarded."
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let startedAt = self.startedAt else { return }
                self.elapsed = Date.now.timeIntervalSince(startedAt)
            }
        }
    }

    private func cleanupTemporaryFile() {
        if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        temporaryURL = nil
    }

    private func resetState() {
        stream = nil; writer = nil; startedAt = nil
        isRecording = false; isEditing = false; isBusy = false
        elapsed = 0; levels = [0, 0]; waveform = []
        recordingDuration = 0; trimStart = 0; trimEnd = 0
    }

    nonisolated private static func analyzeAudio(at url: URL) throws -> (samples: [Float], duration: TimeInterval) {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let totalFrames = file.length
        let duration = Double(totalFrames) / file.fileFormat.sampleRate
        let binCount = min(900, max(1, Int(totalFrames / 256)))
        var peaks = Array(repeating: Float(0), count: binCount)
        let framesPerBin = max(1, Double(totalFrames) / Double(binCount))
        let capacity: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else {
            throw RecorderError.cannotReadAudio
        }
        var absoluteFrame: AVAudioFramePosition = 0
        while absoluteFrame < totalFrames {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(capacity), totalFrames - absoluteFrame)))
            guard let channels = buffer.floatChannelData else { throw RecorderError.cannotReadAudio }
            for frame in 0..<Int(buffer.frameLength) {
                let bin = min(binCount - 1, Int(Double(absoluteFrame + AVAudioFramePosition(frame)) / framesPerBin))
                var peak: Float = 0
                for channel in 0..<Int(buffer.format.channelCount) { peak = max(peak, abs(channels[channel][frame])) }
                peaks[bin] = max(peaks[bin], peak)
            }
            absoluteFrame += AVAudioFramePosition(buffer.frameLength)
        }
        let maximum = max(peaks.max() ?? 0, 0.001)
        return (peaks.map { $0 / maximum }, duration)
    }

    nonisolated private static func writeTrimmedWAV(source: URL, destination: URL, start: TimeInterval, end: TimeInterval) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let sampleRate = input.fileFormat.sampleRate
        let startFrame = AVAudioFramePosition(start * sampleRate)
        let endFrame = min(input.length, AVAudioFramePosition(end * sampleRate))
        guard endFrame > startFrame else { throw RecorderError.invalidSelection }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: input.processingFormat.channelCount,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ]
        let output = try AVAudioFile(forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        input.framePosition = startFrame
        var remaining = endFrame - startFrame
        let capacity: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: capacity) else {
            throw RecorderError.cannotReadAudio
        }
        while remaining > 0 {
            let count = AVAudioFrameCount(min(Int64(capacity), remaining))
            try input.read(into: buffer, frameCount: count)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
    }

    nonisolated private static func convertToMP3(source: URL, destination: URL) throws {
        let candidates = ["/opt/homebrew/bin/lame", "/usr/local/bin/lame", "/usr/bin/lame"]
        guard let executable = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw RecorderError.mp3EncoderMissing
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--silent", "-b", "320", source.path, destination.path]
        let errors = Pipe(); process.standardError = errors
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let details = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Unknown error"
            throw RecorderError.conversionFailed(details)
        }
    }

    nonisolated private static func message(for error: Error) -> String {
        if let error = error as? RecorderError { return error.localizedDescription }
        return "Unable to start: \(error.localizedDescription). Check the system audio recording permission."
    }
}

private final class AudioSampleWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "fr.audiorec.samples", qos: .userInitiated)
    private let assetWriter: AVAssetWriter
    private let onLevels: @Sendable ([Float]) -> Void
    private var input: AVAssetWriterInput?
    private var hasStarted = false
    private var storedError: Error?

    init(outputURL: URL, onLevels: @escaping @Sendable ([Float]) -> Void) throws {
        assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .wav)
        self.onLevels = onLevels
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer), storedError == nil else { return }
        updateLevels(from: sampleBuffer)
        if input == nil {
            guard let description = sampleBuffer.formatDescription else { return }
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let newInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: description)
            newInput.expectsMediaDataInRealTime = true
            guard assetWriter.canAdd(newInput) else {
                storedError = RecorderError.writerSetupFailed("PCM conversion was rejected."); return
            }
            assetWriter.add(newInput); input = newInput
        }
        if !hasStarted {
            guard assetWriter.startWriting() else {
                storedError = assetWriter.error ?? RecorderError.writerSetupFailed("AVAssetWriter could not start."); return
            }
            assetWriter.startSession(atSourceTime: sampleBuffer.presentationTimeStamp); hasStarted = true
        }
        if input?.isReadyForMoreMediaData == true, input?.append(sampleBuffer) == false {
            storedError = assetWriter.error ?? RecorderError.cannotAppendAudio
        }
    }

    private func updateLevels(from sampleBuffer: CMSampleBuffer) {
        guard let description = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return }
        do {
            let levels: [Float] = try sampleBuffer.withAudioBufferList { list, _ in
                var result = [Float](repeating: 0, count: max(2, list.count))
                let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
                for (index, buffer) in list.enumerated() {
                    guard let data = buffer.mData else { continue }
                    if isFloat {
                        let values = data.assumingMemoryBound(to: Float.self)
                        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                        for sample in 0..<count { result[min(index, 1)] = max(result[min(index, 1)], abs(values[sample])) }
                    } else {
                        let values = data.assumingMemoryBound(to: Int16.self)
                        let count = Int(buffer.mDataByteSize) / MemoryLayout<Int16>.size
                        for sample in 0..<count { result[min(index, 1)] = max(result[min(index, 1)], abs(Float(values[sample])) / 32768) }
                    }
                }
                if list.count == 1 { result[1] = result[0] }
                return Array(result.prefix(2)).map { min(1, pow($0, 0.4)) }
            }
            onLevels(levels)
        } catch { }
    }

    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                if let storedError { continuation.resume(throwing: storedError); return }
                guard hasStarted else { continuation.resume(throwing: RecorderError.noAudioCaptured); return }
                input?.markAsFinished()
                assetWriter.finishWriting {
                    if self.assetWriter.status == .completed { continuation.resume(returning: ()) }
                    else { continuation.resume(throwing: self.assetWriter.error ?? RecorderError.writerSetupFailed("The WAV file could not be finalized.")) }
                }
            }
        }
    }
}

private enum RecorderError: LocalizedError {
    case noDisplay, cannotAppendAudio, noAudioCaptured, mp3EncoderMissing, cannotReadAudio, invalidSelection
    case writerSetupFailed(String), conversionFailed(String)
    var errorDescription: String? {
        switch self {
        case .noDisplay: "No display is available for capture."
        case .writerSetupFailed(let details): "The temporary file could not be created: \(details)"
        case .cannotAppendAudio: "The audio data could not be written."
        case .noAudioCaptured: "No audio was captured."
        case .mp3EncoderMissing: "The LAME encoder is missing (`brew install lame`)."
        case .cannotReadAudio: "The temporary audio file could not be read."
        case .invalidSelection: "The trim selection is empty."
        case .conversionFailed(let details): "MP3 conversion failed: \(details)"
        }
    }
}
