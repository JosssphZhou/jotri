import Accelerate
import AudioToolbox
import Foundation
import Synchronization
import whisper

actor WhisperTranscriber {
    private let modelURL: URL?

    init(modelURL: URL? = nil) {
        self.modelURL = modelURL ?? Bundle.main.url(forResource: "ggml-small-q5_1", withExtension: "bin")
    }

    func transcribe(
        url: URL,
        language: VoiceLanguage,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        let stop = StopSignal()
        return try await withTaskCancellationHandler {
            try transcribeFile(url, language: language, stop: stop, progress: progress)
        } onCancel: {
            stop.cancelled.store(true, ordering: .relaxed)
        }
    }

    private func transcribeFile(
        _ url: URL, language: VoiceLanguage, stop: StopSignal, progress: (Double) -> Void
    ) throws -> String {
        try Task.checkCancellation()
        progress(0)
        let reader = try SpeechReader(url)
        var detector: VoiceDetector?
        var context: OpaquePointer?
        defer { if let context { whisper_free(context) } }
        var parts: [String] = []
        var processed = 0
        while let samples = try reader.next() {
            try Task.checkCancellation()
            if detector == nil, samples.contains(where: { $0 != 0 }) {
                detector = try VoiceDetector(modelURL: modelURL)
            }
            if let speech = try detector?.speech(in: samples) {
                try Task.checkCancellation()
                if context == nil {
                    context = try openModel()
                }
                guard let context else { throw WhisperFailure.model }
                let text = try decode(speech, context: context, language: language, stop: stop)
                if !text.isEmpty { parts.append(text) }
            }
            processed += samples.count
            try Task.checkCancellation()
            progress(min(0.99, Double(processed) / reader.estimatedSamples))
        }
        try Task.checkCancellation()
        guard !parts.isEmpty else { throw WhisperFailure.silence }
        let result = parts.joined(separator: "\n")
        progress(1)
        try Task.checkCancellation()
        return result
    }

    private func openModel() throws -> OpaquePointer {
        guard let modelURL, FileManager.default.isReadableFile(atPath: modelURL.path) else {
            throw WhisperFailure.model
        }
        var options = whisper_context_default_params()
        // The phone may lock during inference. Metal command buffers cannot be submitted in the background.
        options.use_gpu = false
        guard let context = whisper_init_from_file_with_params(modelURL.path, options) else {
            throw WhisperFailure.model
        }
        return context
    }

    private func decode(
        _ samples: [Float], context: OpaquePointer, language: VoiceLanguage, stop: StopSignal
    ) throws -> String {
        try Task.checkCancellation()
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.print_progress = false
        params.print_realtime = false
        params.print_special = false
        params.print_timestamps = false
        params.no_context = true
        params.translate = false
        params.temperature_inc = 0
        params.greedy.best_of = 1
        params.suppress_nst = true
        params.abort_callback = { pointer in
            guard let pointer else { return true }
            return Unmanaged<StopSignal>.fromOpaque(pointer).takeUnretainedValue()
                .cancelled.load(ordering: .relaxed)
        }
        let status = withExtendedLifetime(stop) {
            params.abort_callback_user_data = Unmanaged.passUnretained(stop).toOpaque()
            return language.rawValue.withCString { tag in
                params.language = tag
                return samples.withUnsafeBufferPointer {
                    whisper_full(context, params, $0.baseAddress, Int32($0.count))
                }
            }
        }
        try Task.checkCancellation()
        guard status == 0 else { throw WhisperFailure.inference }
        var result = ""
        for index in 0..<whisper_full_n_segments(context) {
            guard let text = whisper_full_get_segment_text(context, index) else {
                throw WhisperFailure.inference
            }
            result += String(cString: text)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class StopSignal: Sendable {
    let cancelled = Atomic<Bool>(false)
}

final class VoiceDetector {
    private let context: OpaquePointer

    init(modelURL: URL?) throws {
        guard let file = modelURL?.deletingLastPathComponent().appendingPathComponent("ggml-silero-v6.2.0.bin"),
              FileManager.default.isReadableFile(atPath: file.path) else { throw WhisperFailure.model }
        var options = whisper_vad_default_context_params()
        options.use_gpu = false
        options.n_threads = 1
        guard let context = whisper_vad_init_from_file_with_params(file.path, options) else {
            throw WhisperFailure.model
        }
        self.context = context
    }

    deinit { whisper_vad_free(context) }

    func speech(in samples: [Float]) throws -> [Float]? {
        var options = whisper_vad_default_params()
        options.threshold = 0.35
        options.min_speech_duration_ms = 100
        let segments = samples.withUnsafeBufferPointer {
            whisper_vad_segments_from_samples(context, options, $0.baseAddress, Int32($0.count))
        }
        guard let segments else { throw WhisperFailure.inference }
        defer { whisper_vad_free_segments(segments) }
        let regions = (0..<whisper_vad_segments_n_segments(segments)).compactMap { index -> Range<Int>? in
            let start = Int(whisper_vad_segments_get_segment_t0(segments, index)) * SpeechReader.rate / 100
            let end = Int(whisper_vad_segments_get_segment_t1(segments, index)) * SpeechReader.rate / 100
            let limit = min(end, samples.count)
            return start >= 0 && start < limit ? start..<limit : nil
        }
        return Self.shortenPauses(in: samples, speech: regions)
    }

    // Long silences can prompt Whisper to invent subtitles. Keep normal pauses and a full
    // second on either side of longer gaps so quiet first and last syllables are preserved.
    static func shortenPauses(in samples: [Float], speech: [Range<Int>]) -> [Float]? {
        guard let first = speech.first else { return nil }
        let padding = SpeechReader.rate
        let longGap = 4 * padding
        var start = first.lowerBound > longGap ? first.lowerBound - padding : 0
        var end = first.upperBound
        var result = [Float]()
        for region in speech.dropFirst() {
            if region.lowerBound - end > longGap {
                result.append(contentsOf: samples[start..<(end + padding)])
                start = region.lowerBound - padding
            }
            end = max(end, region.upperBound)
        }
        let stop = samples.count - end > longGap ? end + padding : samples.count
        if result.isEmpty && start == 0 && stop == samples.count { return samples }
        result.append(contentsOf: samples[start..<stop])
        return result
    }
}

enum WhisperFailure: LocalizedError {
    case audio, model, silence, inference

    var errorDescription: String? {
        switch self {
        case .audio: "无法读取音频。请检查文件能否正常播放。"
        case .model: "无法载入转写模型。请重新打开早页后重试。"
        case .silence: "未检测到语音。请检查录音，或手动输入文字。"
        case .inference: "录音已保存。请重新转写。"
        }
    }
}

final class SpeechReader {
    static let rate = 16_000
    private let file: ExtAudioFileRef
    private let channels: Int
    let estimatedSamples: Double
    private var pending: [Float] = []
    private var finished = false

    init(_ url: URL) throws {
        var handle: ExtAudioFileRef?
        guard url.isFileURL, ExtAudioFileOpenURL(url as CFURL, &handle) == noErr, let handle else {
            throw WhisperFailure.audio
        }
        var input = AudioStreamBasicDescription()
        var length: Int64 = 0
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var lengthSize = UInt32(MemoryLayout<Int64>.size)
        guard ExtAudioFileGetProperty(handle, kExtAudioFileProperty_FileDataFormat, &formatSize, &input) == noErr,
              input.mSampleRate > 0, input.mSampleRate.isFinite,
              (1...32).contains(input.mChannelsPerFrame),
              ExtAudioFileGetProperty(handle, kExtAudioFileProperty_FileLengthFrames, &lengthSize, &length) == noErr,
              length > 0 else {
            ExtAudioFileDispose(handle)
            throw WhisperFailure.audio
        }
        // A mono ExtAudioFile client can select only the first channel. Resample all channels before mixing.
        let frameBytes = input.mChannelsPerFrame * UInt32(MemoryLayout<Float>.size)
        var output = AudioStreamBasicDescription(
            mSampleRate: Double(Self.rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: frameBytes,
            mFramesPerPacket: 1, mBytesPerFrame: frameBytes, mChannelsPerFrame: input.mChannelsPerFrame,
            mBitsPerChannel: 32, mReserved: 0
        )
        guard ExtAudioFileSetProperty(handle, kExtAudioFileProperty_ClientDataFormat, formatSize, &output) == noErr else {
            ExtAudioFileDispose(handle)
            throw WhisperFailure.audio
        }
        file = handle
        channels = Int(input.mChannelsPerFrame)
        estimatedSamples = Double(length) * Double(Self.rate) / input.mSampleRate
    }

    deinit { ExtAudioFileDispose(file) }

    func next() throws -> [Float]? {
        let capacity = Self.rate * 30 + 1
        while !finished && pending.count < capacity {
            try Task.checkCancellation()
            var count = UInt32(min(Self.rate, capacity - pending.count))
            var samples = [Float](repeating: 0, count: Int(count) * channels)
            let status = samples.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress
                ))
                return ExtAudioFileRead(file, &count, &list)
            }
            guard status == noErr else { throw WhisperFailure.audio }
            finished = count == 0
            let valid = samples.prefix(Int(count) * channels)
            guard valid.allSatisfy(\.isFinite) else { throw WhisperFailure.audio }
            if channels == 1 {
                pending.append(contentsOf: valid)
            } else if !valid.isEmpty {
                downmix(valid)
            }
        }
        if pending.isEmpty { return nil }
        if finished {
            defer { pending = [] }
            return pending
        }

        // Split at a quiet point, keeping both sides of the cut exactly once.
        let radius = Self.rate / 8
        let candidates = stride(from: 28 * Self.rate, through: 20 * Self.rate, by: -Self.rate / 20)
        let cut = candidates.min { a, b in
            vDSP.rootMeanSquare(pending[(a - radius)..<(a + radius)]) <
                vDSP.rootMeanSquare(pending[(b - radius)..<(b + radius)])
        } ?? 28 * Self.rate
        let chunk = Array(pending.prefix(cut))
        pending.removeFirst(cut)
        return chunk
    }

    private func downmix(_ samples: ArraySlice<Float>) {
        let offset = pending.count
        for start in stride(from: 0, to: samples.count, by: channels) {
            let sum = samples[start..<(start + channels)].reduce(0, +)
            pending.append(sum / Float(channels))
        }
        // Some stereo recorders store opposite polarities. Keep one channel if the mix cancels out.
        if vDSP.rootMeanSquare(pending[offset...]) < 0.01 * vDSP.rootMeanSquare(samples),
           let peak = samples.indices.max(by: { abs(samples[$0]) < abs(samples[$1]) }) {
            let channel = peak % channels
            for frame in 0..<(samples.count / channels) {
                pending[offset + frame] = samples[frame * channels + channel]
            }
        }
    }
}
