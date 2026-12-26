import AVFoundation
import XCTest
@testable import DayPage

@MainActor
final class WhisperTests: XCTestCase {
    func testSilentAudioIsNotPassedToTheModel() async throws {
        let file = try recording(seconds: 32, activeChannel: nil)
        defer { try? FileManager.default.removeItem(at: file) }
        await expect(.silence, url: file)
    }

    func testBothStereoChannelsAreReadAndResampled() throws {
        for channel in 0...1 {
            let file = try recording(seconds: 1, activeChannel: channel)
            defer { try? FileManager.default.removeItem(at: file) }
            let reader = try SpeechReader(file)
            let samples = try XCTUnwrap(reader.next())
            XCTAssertEqual(samples.count, 16_000, accuracy: 1)
            XCTAssertTrue(samples.contains { $0 > 0.1 })
            XCTAssertNil(try reader.next())
        }
    }

    func testOppositeChannelPolarityDoesNotCancelTheRecording() throws {
        let file = try recording(seconds: 1, activeChannel: 0, invertRight: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try SpeechReader(file)
        let samples = try XCTUnwrap(reader.next())
        XCTAssertTrue(samples.contains { $0 > 0.1 })
    }

    func testLongInputKeepsEveryFrameAcrossCuts() throws {
        let file = try recording(seconds: 32, activeChannel: 1)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = try SpeechReader(file)
        var frameCounts: [Int] = []
        while let chunk = try reader.next() { frameCounts.append(chunk.count) }
        XCTAssertEqual(frameCounts.count, 2)
        XCTAssertEqual(frameCounts.reduce(0, +), 32 * 16_000, accuracy: 1)
    }

    func testSteadyToneCannotProduceATranscript() async throws {
        let file = try recording(seconds: 4, activeChannel: 1)
        defer { try? FileManager.default.removeItem(at: file) }
        await expect(.silence, url: file)
    }

    func testLongPausesKeepSpeechEdgesAndNormalBreaks() throws {
        let rate = SpeechReader.rate
        let samples = (0..<(22 * rate)).map { Float($0) }
        let speech = [5 * rate..<6 * rate, 8 * rate..<9 * rate, 15 * rate..<16 * rate]
        let result = try XCTUnwrap(VoiceDetector.shortenPauses(in: samples, speech: speech))
        let expected = samples[4 * rate..<10 * rate] + samples[14 * rate..<17 * rate]
        XCTAssertTrue(result.elementsEqual(expected))
        XCTAssertNil(VoiceDetector.shortenPauses(in: samples, speech: []))
    }

    func testInvalidRecordingCannotProduceATranscript() async throws {
        for data in [Data(), Data("invalid".utf8)] {
            let url = temporaryFile()
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            await expect(.audio, url: url)
        }
    }

    func testPreCancelledJobDoesNotOpenFilesOrReportProgress() async {
        let url = temporaryFile()
        let service = WhisperTranscriber()
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.transcribe(url: url, language: .automatic) { _ in
                XCTFail("取消后不应回报进度")
            }
        }
        do {
            _ = try await job.value
            XCTFail("取消后不应返回转写结果")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    private func expect(_ expected: WhisperFailure, url: URL) async {
        let service = WhisperTranscriber()
        do {
            _ = try await service.transcribe(url: url, language: .chinese) { fraction in
                XCTAssertLessThan(fraction, 1)
            }
            XCTFail("无效输入不应产生转写结果")
        } catch {
            XCTAssertEqual(error as? WhisperFailure, expected)
        }
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
    }

    private func recording(seconds: Int, activeChannel: Int?, invertRight: Bool = false) throws -> URL {
        let output = temporaryFile()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        let samples = try XCTUnwrap(buffer.floatChannelData)
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            let tone = 0.3 * sin(Float(index) / 20)
            samples[0][index] = activeChannel == 0 ? tone : 0
            samples[1][index] = invertRight ? -tone : (activeChannel == 1 ? tone : 0)
        }
        let file = try AVAudioFile(forWriting: output, settings: format.settings)
        for _ in 0..<seconds { try file.write(from: buffer) }
        file.close()
        return output
    }
}
