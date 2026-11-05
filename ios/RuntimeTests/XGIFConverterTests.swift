import XCTest
import Foundation
import ImageIO
import CoreGraphics
import Darwin
@testable import DylanDownloader

final class XGIFConverterTests: XCTestCase {
    func testConvertedMovieKeepsEveryFrameLoopsAndLeavesOriginalUntouched() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        let result = try await XGIFConverter.convert(movie)
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(result.fileURL as CFURL, nil))
        XCTAssertEqual(result.frames, 24)
        XCTAssertEqual(CGImageSourceGetCount(image), 24)
        XCTAssertEqual(result.width, 160)
        XCTAssertEqual(result.height, 90)
        let properties = try XCTUnwrap(CGImageSourceCopyProperties(image, nil) as? [CFString: Any])
        let gif = try XCTUnwrap(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
        XCTAssertEqual((gif[kCGImagePropertyGIFLoopCount] as? NSNumber)?.intValue, 0)
        var duration = 0.0
        for index in 0..<CGImageSourceGetCount(image) {
            let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, index, nil))
            XCTAssertEqual(frame.width, 160)
            XCTAssertEqual(frame.height, 90)
            let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, index, nil) as? [CFString: Any])
            let timing = try XCTUnwrap(metadata[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            duration += try XCTUnwrap(timing[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber).doubleValue
        }
        XCTAssertEqual(duration, 2.0, accuracy: 0.01)
        XCTAssertEqual(try Data(contentsOf: movie), original)
        report("x-gif-conversion", ["frames": result.frames, "width": result.width,
            "height": result.height, "duration": duration, "loopCount": 0,
            "originalBytesPreserved": true])
    }

    func testCancelledConversionDoesNotCreateAnOutput() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("original.mp4")
        let bytes = Data("unchanged cancellation fixture".utf8)
        try bytes.write(to: input)
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await XGIFConverter.convert(input)
        }
        do {
            _ = try await operation.value
            XCTFail("A cancelled conversion must stop before opening the movie.")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: input), bytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: input.deletingPathExtension().appendingPathExtension("gif").path))
        }
        report("x-gif-cancellation", ["cancelledBeforeDecode": true, "originalBytesPreserved": true,
            "partialOutputAbsent": true])
    }

    func testCancellationDuringEncodingRemovesPartialGIFAndKeepsMP4() async throws {
        let fixture = try HLSNativeFixture()
        defer { fixture.cleanup() }
        let movie = try await fixture.download()
        let original = try Data(contentsOf: movie)
        do {
            _ = try await XGIFConverter.convert(movie, into: fixture.directory) { done, _ in
                if done == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            XCTFail("Cancellation after real encoded frames must stop conversion.")
        } catch is CancellationError {
            XCTAssertEqual(try Data(contentsOf: movie), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: movie.deletingPathExtension().appendingPathExtension("gif").path))
        }
        report("x-gif-mid-conversion-cancel", ["encodedBeforeCancellation": 3,
            "originalBytesPreserved": true, "partialOutputAbsent": true])
    }

    func testLongPortraitGIFKeepsFramesLocalPalettesAndBoundedMemory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Portrait 180 frames.gif")
        let writer = try GIFFrameWriter(url: file, width: 720, height: 1280)
        var baseline: UInt64 = 0, peak: UInt64 = 0
        for index in 0..<180 {
            try autoreleasepool {
                let context = try XCTUnwrap(CGContext(data: nil, width: 720, height: 1280, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(red: index % 2 == 0 ? 1 : 0, green: 0,
                                            blue: index % 2 == 0 ? 0 : 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 720, height: 1280))
                try writer.add(try XCTUnwrap(context.makeImage()), delayCentiseconds: index % 2 == 0 ? 3 : 4)
            }
            let memory = try footprint()
            if index == 9 { baseline = memory }
            if index >= 9 { peak = max(peak, memory) }
        }
        try writer.finish()
        XCTAssertEqual(writer.frames, 180)
        XCTAssertGreaterThan(baseline, 0)
        let growth = peak > baseline ? peak - baseline : 0
        XCTAssertLessThan(growth, 50 * 1024 * 1024, "Past decoded frames must not accumulate with animation length.")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary))
        XCTAssertEqual(CGImageSourceGetCount(source), 180)
        for index in [0, 1, 90, 179] {
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
            XCTAssertEqual(image.width, 720); XCTAssertEqual(image.height, 1280)
            var pixel = [UInt8](repeating: 0, count: 4)
            try pixel.withUnsafeMutableBytes { pointer in
                let context = try XCTUnwrap(CGContext(data: pointer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(pixel[index % 2 == 0 ? 0 : 2], 240, "Each frame must use its own palette.")
            XCTAssertLessThan(pixel[index % 2 == 0 ? 2 : 0], 15)
        }
        report("x-gif-bounded-memory", ["frames": 180, "width": 720, "height": 1280,
            "peakGrowthAfterWarmupBytes": growth, "pastFramesNotRetained": true, "localPalettesVerified": true])
    }

    private func footprint() throws -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        XCTAssertEqual(status, KERN_SUCCESS)
        return info.phys_footprint
    }

    private func report(_ label: String, _ fields: [String: Any]) {
        var fields = fields
        fields["fixtureOnly"] = true
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print("BROWSER_RUNTIME_REPORT \(label) \(text)")
        }
    }
}
