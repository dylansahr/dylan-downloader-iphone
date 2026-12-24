import XCTest
import Foundation
import ImageIO
import CoreGraphics
import Darwin
import AVFoundation
import CoreVideo
import os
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
        let repeatedMovie = try await makeMovie(in: fixture.directory, frames: 8, fps: 12, sameFrame: true)
        let reused = OSAllocatedUnfairLock(initialState: 0)
        let repeated = try await XGIFConverter.convert(repeatedMovie, diagnostic: { update in
            if case let .step(title) = update, title.hasPrefix("Reused palette encoding"),
               let field = title.split(separator: " ").dropFirst(4).first, let count = Int(field) {
                reused.withLock { $0 = count }
            }
        })
        let repeatedGIF = try XCTUnwrap(CGImageSourceCreateWithURL(repeated.fileURL as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(repeatedGIF), 8)
        var repeatedDuration = 0.0
        for index in 0..<8 {
            let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(repeatedGIF, index, nil) as? [CFString: Any])
            let timing = try XCTUnwrap(metadata[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            repeatedDuration += try XCTUnwrap(timing[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber).doubleValue
        }
        XCTAssertEqual(repeatedDuration, 8.0 / 12, accuracy: 0.01)
        XCTAssertGreaterThan(reused.withLock { $0 }, 4)
        report("x-gif-conversion", ["frames": result.frames, "width": result.width,
            "height": result.height, "duration": duration, "loopCount": 0,
            "originalBytesPreserved": true, "repeatedFramesAndTimingPreserved": true,
            "reusedAcrossEncodingPairs": true])
    }

    func testGIFFitsDecodedPixelsToTheMovieDisplaySize() async throws {
        // Synthetic H.264 with a 768 × 720 raster, a 257:256 pixel aspect
        // ratio, and 771 × 720 display dimensions in the track header.
        let original = try XCTUnwrap(Data(base64Encoded: """
        AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAM/bW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAAfQAAQAAAQAAAAAA
        AAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAmp0cmFr
        AAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAfQAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAA
        AABAAAAAAwMAAALQAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAH0AAAAAAABAAAAAAHibWRpYQAAACBtZGhkAAAAAAAAAAAAAAAA
        AAAwAAAAGABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABjW1pbmYAAAAUdm1oZAAAAAEA
        AAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAU1zdGJsAAAAvXN0c2QAAAAAAAAAAQAAAK1hdmMxAAAA
        AAAAAAEAAAAAAAAAAAAAAAAAAAAAAwAC0ABIAAAASAAAAAAAAAABFUxhdmM2MS4xOS4xMDEgbGlieDI2NAAAAAAAAAAAAAAAGP//AAAA
        M2F2Y0MBQsAf/+EAHGdCwB/aAwBbv/AQEBABAAADAAEAAAMAGI8YMqABAARozgZyAAAAEHBhc3AAAAEBAAABAAAAABRidHJ0AAAAAAAA
        knAAAAAAAAAAGHN0dHMAAAAAAAAAAQAAAAYAAAQAAAAAFHN0c3MAAAAAAAAAAQAAAAEAAAAcc3RzYwAAAAAAAAABAAAAAQAAAAYAAAAB
        AAAALHN0c3oAAAAAAAAAAAAAAAYAAAjLAAAADAAAACwAAAAMAAAADAAAAAwAAAAUc3RjbwAAAAAAAAABAAADbwAAAGF1ZHRhAAAAWW1l
        dGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALGlsc3QAAAAkqXRvbwAAABxkYXRhAAAAAQAAAABMYXZmNjEu
        Ny4xMDMAAAAIZnJlZQAACS9tZGF0AAACVAYF//9Q3EXpvebZSLeWLNgg2SPu73gyNjQgLSBjb3JlIDE2NCByMzEwOCAzMWUxOWY5IC0g
        SC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMtMjAyMyAtIGh0dHA6Ly93d3cudmlkZW9sYW4ub3JnL3gyNjQuaHRt
        bCAtIG9wdGlvbnM6IGNhYmFjPTAgcmVmPTEgZGVibG9jaz0wOjA6MCBhbmFseXNlPTA6MCBtZT1kaWEgc3VibWU9MCBwc3k9MSBwc3lf
        cmQ9MS4wMDowLjAwIG1peGVkX3JlZj0wIG1lX3JhbmdlPTE2IGNocm9tYV9tZT0xIHRyZWxsaXM9MCA4eDhkY3Q9MCBjcW09MCBkZWFk
        em9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hyb21hX3FwX29mZnNldD0wIHRocmVhZHM9MSBsb29rYWhlYWRfdGhyZWFkcz0xIHNsaWNl
        ZF90aHJlYWRzPTAgbnI9MCBkZWNpbWF0ZT0xIGludGVybGFjZWQ9MCBibHVyYXlfY29tcGF0PTAgY29uc3RyYWluZWRfaW50cmE9MCBi
        ZnJhbWVzPTAgd2VpZ2h0cD0wIGtleWludD0yNTAga2V5aW50X21pbj0xMiBzY2VuZWN1dD0wIGludHJhX3JlZnJlc2g9MCByYz1jcmYg
        bWJ0cmVlPTAgY3JmPTMyLjAgcWNvbXA9MC42MCBxcG1pbj0wIHFwbWF4PTY5IHFwc3RlcD00IGlwX3JhdGlvPTEuNDAgYXE9MACAAAAG
        b2WIhDoRigAF44McAAQDZNycnJycnJycnJycnJycnJycnJycnJycnJycnJycnJycnJycnJycnJycnJycnJydbrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrrr
        rrrrrrrrrrrrwAAAAAhBmiAygAQ4wAAAAChBmkA2uAgP///////////////////////////////////////4AIQIAAAACEGaYDaABDjA
        AAAACEGagDaABDjAAAAACEGaoDaABDjA
        """, options: .ignoreUnknownCharacters))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Non-square pixels.mp4")
        try original.write(to: source)

        let resized = OSAllocatedUnfairLock(initialState: false)
        let plain = try await XGIFConverter.convert(source, into: directory, diagnostic: { update in
            if case .step("Adjusting decoded 768 × 720 pixels to 771 × 720 display") = update {
                resized.withLock { $0 = true }
            }
        })
        XCTAssertTrue(resized.withLock { $0 })

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 791, height: 740, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo))
        canvas.clear(CGRect(x: 0, y: 0, width: 791, height: 740))
        let decoration = XGIFConverter.Decoration(overlay: try XCTUnwrap(canvas.makeImage()),
            mediaRect: CGRect(x: 10, y: 10, width: 771, height: 720), fileName: "Non-square pixels with details")
        let decorated = try await XGIFConverter.convert(source, into: directory, decoration: decoration)

        for (result, width, height, edge) in [(plain, 771, 720, 770), (decorated, 791, 740, 780)] {
            XCTAssertEqual(result.width, width)
            XCTAssertEqual(result.height, height)
            XCTAssertEqual(result.frames, 6)
            let gif = try XCTUnwrap(CGImageSourceCreateWithURL(result.fileURL as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetCount(gif), 6)
            let firstFrame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(gif, 0, nil))
            XCTAssertEqual(firstFrame.width, width)
            XCTAssertEqual(firstFrame.height, height)
            let lastColumn = try XCTUnwrap(firstFrame.cropping(to: CGRect(x: edge, y: 360, width: 1, height: 1)))
            var bytes = [UInt8](repeating: 0, count: 4)
            try bytes.withUnsafeMutableBytes { pointer in
                let sample = try XCTUnwrap(CGContext(data: pointer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: colorSpace, bitmapInfo: bitmapInfo))
                sample.draw(lastColumn, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(bytes[1], 100, "The video should fill the display width through the last column.")
            XCTAssertEqual(bytes[3], 255)
        }
        XCTAssertEqual(try Data(contentsOf: source), original)
        report("x-gif-display-size", ["codedWidth": 768, "displayWidth": 771, "height": 720,
            "frames": 6, "displayAdjustmentReported": true, "rightEdgeFilled": true,
            "postDetailsVerified": true, "originalBytesPreserved": true])
    }

    func testLongMovieAndSixtyFPSKeepAllFramesAndCumulativeGIFTiming() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (frames, fps) in [(1601, 25), (120, 60)] {
            let movie = try await makeMovie(in: directory, frames: frames, fps: fps)
            let original = try Data(contentsOf: movie)
            let converted = try await XGIFConverter.convert(movie, throttleProgress: true)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(converted.fileURL as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary))
            XCTAssertEqual(converted.frames, frames)
            XCTAssertEqual(CGImageSourceGetCount(source), frames)
            var total = 0.0
            for index in 0..<frames {
                let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
                XCTAssertEqual((metadata[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, 48)
                XCTAssertEqual((metadata[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, 32)
                let timing = try XCTUnwrap(metadata[kCGImagePropertyGIFDictionary] as? [CFString: Any])
                total += try XCTUnwrap(timing[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber).doubleValue
            }
            XCTAssertEqual(total, Double(frames) / Double(fps), accuracy: 0.011)
            XCTAssertEqual(try Data(contentsOf: movie), original)
        }
        report("x-gif-long-video", ["longFrames": 1601, "longFPS": 25, "longDuration": 64.04,
            "fastFrames": 120, "fastFPS": 60, "sourceDimensionsKept": true,
            "allSourceFramesKept": true, "cumulativeTimingWithinCentisecond": true,
            "originalBytesPreserved": true, "playbackAppTimingGuaranteed": false])
    }

    func testConvertsFullResolutionAboveRemovedFrameLimit() async throws {
        // Four 3400 × 2160 H.264 pictures. The simulator only needs a decoder.
        let original = try XCTUnwrap(Data(base64Encoded: """
        AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAANkbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAAU4AAQAAAQAA
        AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAA
        Ao90cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAU4AAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAA
        AAAAAAAAAAAAAABAAAAADUgAAAhwAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAFOAAAIAAABAAAAAAIHbWRpYQAAACBtZGhk
        AAAAAAAAAAAAAAAAAAAwAAAAEABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABsm1p
        bmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAXJzdGJsAAAAwnN0c2QA
        AAAAAAAAAQAAALJhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAADUgIcABIAAAASAAAAAAAAAABFUxhdmM2MS4xOS4xMDEgbGli
        eDI2NAAAAAAAAAAAAAAAGP//AAAAOGF2Y0MBZAAz/+EAG2dkADOs2UA1QEP5fARAAAADAEAAAAYDxgxlgAEABmjq48siwP34+AAA
        AAAQcGFzcAAAAAEAAAABAAAAFGJ0cnQAAAAAAAC+yAAAAAAAAAAYc3R0cwAAAAAAAAABAAAABAAABAAAAAAUc3RzcwAAAAAAAAAB
        AAAAAQAAAChjdHRzAAAAAAAAAAMAAAABAAAIAAAAAAEAABAAAAAAAgAABAAAAAAcc3RzYwAAAAAAAAABAAAAAQAAAAQAAAABAAAA
        JHN0c3oAAAAAAAAAAAAAAAQAAAV3AAAA1gAAANMAAADTAAAAFHN0Y28AAAAAAAAAAQAAA5QAAABhdWR0YQAAAFltZXRhAAAAAAAA
        ACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAACxpbHN0AAAAJKl0b28AAAAcZGF0YQAAAAEAAAAATGF2ZjYxLjcuMTAz
        AAAACGZyZWUAAAf7bWRhdAAABXNliIQAP//+5nX4FM75kkrglEPtAkxVynnAXdc3gzc3RTPQo38AwAAAAwAAAwAAAwAAAwAAAwAA
        EtehfD24Dwzo6KAAAAMAAAMAAAMAAB9AAAADAAADAAsYAAADAAADAAdoAAADAAADAAg4AAADAAADAAlAAAADAAADAAyQAAADAAAD
        ABXAAAADAAADADYAAAMAAAMAAHiAAAADAAADAQ0AAAMAAAMAA2gAAAMAAAMACWAAAAMAAAMAHYAAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA4oEAAADSQZojbEM/
        /p4QAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAAD
        AAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAAD
        AAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAAADAA6YAAAAz0GeQXiG/wAAAwAAAwAAAwAA
        AwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAA
        AwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAA
        AwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwAAAwABWwAAAM8BnmJEM/8AAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMA
        AAMAAAMAAAMAAAMAAAMAAAMAAAMAAAMAAak=
        """, options: .ignoreUnknownCharacters))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("full-size.mp4")
        try original.write(to: movie)
        let converted = try await XGIFConverter.convert(movie, into: directory)
        XCTAssertEqual(converted.width, 3400)
        XCTAssertEqual(converted.height, 2160)
        XCTAssertEqual(converted.frames, 4)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(converted.fileURL as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary))
        XCTAssertEqual(CGImageSourceGetCount(source), 4)
        for index in 0..<4 {
            try autoreleasepool {
                let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index,
                    [kCGImageSourceShouldCache: false] as CFDictionary))
                XCTAssertEqual(frame.width, 3400)
                XCTAssertEqual(frame.height, 2160)
            }
        }
        XCTAssertEqual(try Data(contentsOf: movie), original)
        report("x-gif-full-size-video", ["width": 3400, "height": 2160, "frames": 4,
            "originalBytesPreserved": true, "decodedAtOriginalSize": true])
    }

    func testLowStorageDoesNotCreateGIFAndInvalidDelayDoesNotSilentlyClamp() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let gif = directory.appendingPathComponent("low-space.gif")
        XCTAssertThrowsError(try GIFFrameWriter(url: gif, width: 48, height: 32, availableBytes: { _ in 0 })) { error in
            guard case XGIFConverter.ConversionError.insufficientSpace = error else { return XCTFail("Unexpected storage error: \(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: gif.path))
        let context = try XCTUnwrap(CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let writer = try GIFFrameWriter(url: directory.appendingPathComponent("timing.gif"), width: 48, height: 32)
        for delay in [0, 65_536] {
            XCTAssertThrowsError(try writer.add(image, delayCentiseconds: delay)) { error in
                guard case XGIFConverter.ConversionError.unsupportedTiming = error else { return XCTFail("Unexpected timing error: \(error)") }
            }
        }
        XCTAssertEqual(writer.frames, 0)
        let wideContext = try XCTUnwrap(CGContext(data: nil, width: 4608, height: 2, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let wideFile = directory.appendingPathComponent("wide.gif")
        let wide = try GIFFrameWriter(url: wideFile, width: 4608, height: 2, availableBytes: { _ in 1_024 * 1_024 })
        let frame = try GIFFrameWriter.compressImage(XCTUnwrap(wideContext.makeImage()))
        try wide.addVideoFrame(frame, delayCentiseconds: 66_000)
        try wide.finish()
        let wideGIF = try XCTUnwrap(CGImageSourceCreateWithURL(wideFile as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(wideGIF), 2)
        var total = 0.0
        for index in 0..<2 {
            let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(wideGIF, index, nil) as? [CFString: Any])
            XCTAssertEqual((metadata[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, 4608)
            let timing = try XCTUnwrap(metadata[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            total += try XCTUnwrap(timing[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber).doubleValue
        }
        XCTAssertEqual(total, 660, accuracy: 0.01)
        report("x-gif-resource-policy", ["lowStorageRejectedBeforeCreation": true,
            "invalidTimingRejectedWithoutClamping": true, "fixedOutputByteCapRemoved": true,
            "over4096PixelsKept": true, "longFrameDelayPreserved": true])
    }

    private func makeMovie(in directory: URL, frames: Int, fps: Int, sameFrame: Bool = false) async throws -> URL {
        let url = directory.appendingPathComponent("frames-\(frames)-\(fps).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 48, AVVideoHeightKey: 32,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 48, kCVPixelBufferHeightKey as String: 32])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? XGIFConverter.ConversionError.encodeFailed }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<frames {
            let deadline = Date().addingTimeInterval(10)
            while !input.isReadyForMoreMediaData, writer.status == .writing, Date() < deadline {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            guard input.isReadyForMoreMediaData else { throw writer.error ?? XGIFConverter.ConversionError.encodeFailed }
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 48, 32, kCVPixelFormatType_32BGRA,
                nil, &pixel), kCVReturnSuccess)
            let buffer = try XCTUnwrap(pixel)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, sameFrame || index.isMultiple(of: 2) ? 40 : 220, CVPixelBufferGetBytesPerRow(buffer) * 32)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: Int32(fps))) else {
                throw writer.error ?? XGIFConverter.ConversionError.encodeFailed
            }
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: Int32(fps)))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? XGIFConverter.ConversionError.encodeFailed }
        return url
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
