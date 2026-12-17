import CoreGraphics
import XCTest
@testable import Tabora

final class WindowPreviewCaptureTests: XCTestCase {
    func testStalledGroupAndTransientWorkLeavePickerCapacityAndRecoverOnCompletion() throws {
        for stalledGroup in [true, false] {
            let lanes = PreviewCaptureLanes()
            let first = try XCTUnwrap(lanes.acquire(group: stalledGroup, transient: false, wait: 0))
            let second = try XCTUnwrap(lanes.acquire(group: stalledGroup, transient: false, wait: 0))
            let transient = try XCTUnwrap(lanes.acquire(group: true, transient: true, wait: 0))
            XCTAssertNil(lanes.acquire(group: stalledGroup, transient: false, wait: 0))
            XCTAssertNil(lanes.acquire(group: true, transient: true, wait: 0))
            let independent = try XCTUnwrap(lanes.acquire(group: !stalledGroup, transient: false, wait: 0))
            for slot in [first, second, transient, independent] { slot.signal() }
            try XCTUnwrap(lanes.acquire(group: stalledGroup, transient: false, wait: 0)).signal()
        }
    }

    private let request = PreviewFullSizeRequest(
        ownerPID: 42,
        windowSize: CGSize(width: 800, height: 500),
        targetPixelSize: CGSize(width: 1600, height: 1000)
    )

    private func image(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testTransientSourceRetriesAnEmptyResultButStopsAtSuccess() throws {
        let source = try image(160, 100)
        for emptyAttempts in 0...1 {
            var calls = 0
            let result = MissionControlPreviewSourceRetryPolicy.capture(
                shouldContinue: { true },
                provider: {
                    calls += 1
                    return calls > emptyAttempts ? source : nil
                }
            )
            XCTAssertTrue(result === source)
            XCTAssertEqual(calls, emptyAttempts + 1)
        }
    }

    func testTransientEmptySourceRetryIsBounded() {
        var calls = 0
        let result = MissionControlPreviewSourceRetryPolicy.capture(
            shouldContinue: { true },
            provider: { calls += 1; return nil }
        )
        XCTAssertNil(result)
        XCTAssertEqual(calls, 2)
    }

    func testTransientRetryNeverContinuesOrPublishesAfterCancellation() throws {
        let source = try image(160, 100)
        for returnedImage in [nil, source] as [CGImage?] {
            var authorized = true
            var calls = 0
            let result = MissionControlPreviewSourceRetryPolicy.capture(
                shouldContinue: { authorized },
                provider: {
                    calls += 1
                    authorized = false
                    return returnedImage
                }
            )
            XCTAssertNil(result)
            XCTAssertEqual(calls, 1)
        }
        var calls = 0
        XCTAssertNil(MissionControlPreviewSourceRetryPolicy.capture(
            shouldContinue: { false },
            provider: { calls += 1; return source }
        ))
        XCTAssertEqual(calls, 0)
    }

    func testSingleSourceRejectsCancelledTransparentAndIncompatibleFrames() throws {
        let visible = try image(160, 100)
        let wrong = try image(100, 160)
        let context = try XCTUnwrap(CGContext(data: nil, width: 800, height: 500,
            bitsPerComponent: 8, bytesPerRow: 3200, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for candidate in [try XCTUnwrap(context.makeImage()), wrong] {
            XCTAssertNil(PreviewCaptureValidation.image(candidate, request: request, expectedSize: request.windowSize, isGroupPreview: true, shouldCapture: { true }))
        }
        for cancelAt in [1, 2, 3] {
            var checks = 0
            let result = PreviewCaptureValidation.image(visible, request: request, expectedSize: request.windowSize, isGroupPreview: true) {
                checks += 1
                return checks < cancelAt
            }
            XCTAssertEqual(result != nil, cancelAt == 3)
        }
    }

    func testGroupCapturesRejectFaintFramesAndSmallOpaqueRemnants() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 960, height: 600,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bounds = CGRect(x: 0, y: 0, width: 960, height: 600)
        func frame(alpha: CGFloat, rect: CGRect) throws -> CGImage {
            context.clear(bounds)
            context.setFillColor(CGColor(gray: 0, alpha: alpha))
            context.fill(rect)
            return try XCTUnwrap(context.makeImage())
        }
        let faint = try frame(alpha: 0.04, rect: bounds)
        let remnant = try frame(alpha: 1, rect: CGRect(x: 120, y: 120, width: 20, height: 12))
        let translucent = try frame(alpha: 0.35, rect: bounds)
        let black = try frame(alpha: 1, rect: bounds)
        XCTAssertNotNil(PreviewCaptureValidation.image(faint, request: nil, expectedSize: bounds.size,
            isGroupPreview: false, shouldCapture: { true }))
        for plan in [nil, request] {
            for rejected in [faint, remnant] {
                XCTAssertNil(PreviewCaptureValidation.image(rejected, request: plan,
                    expectedSize: request.windowSize, isGroupPreview: plan == nil, shouldCapture: { true }))
            }
            for usable in [translucent, black] {
                XCTAssertNotNil(PreviewCaptureValidation.image(usable, request: plan,
                    expectedSize: request.windowSize, isGroupPreview: plan == nil, shouldCapture: { true }))
            }
        }
    }

    func testOutputSizeHonorsSourceScaleCacheTargetAndMemoryBounds() {
        XCTAssertEqual(WindowPreviewCaptureService.pixelSize(size: request.windowSize, scale: 2, target: request.targetPixelSize), request.targetPixelSize)
        XCTAssertEqual(WindowPreviewCaptureService.pixelSize(size: request.windowSize, scale: 1, target: nil), request.windowSize)
        XCTAssertEqual(WindowPreviewCaptureService.pixelSize(size: request.windowSize, scale: 2, target: CGSize(width: 400, height: 300)), CGSize(width: 400, height: 250))
        XCTAssertNil(WindowPreviewCaptureService.pixelSize(size: .zero, scale: 2, target: nil))
        XCTAssertEqual(WindowPreviewCaptureService.pixelSize(size: CGSize(width: 100000, height: 100000), scale: 2, target: nil), CGSize(width: 4096, height: 4096))
    }

    func testReducedTileOnNominalCanvasCannotReplaceUsableSource() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 800, height: 500,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 17, y: 112, width: 551, height: 366))
        let tile = try XCTUnwrap(ctx.makeImage())
        let recovered = try XCTUnwrap(PreviewCaptureValidation.image(tile, request: request, expectedSize: request.windowSize, isGroupPreview: true, shouldCapture: { true }))
        XCTAssertEqual(Double(recovered.width), 551, accuracy: 17)
        XCTAssertEqual(Double(recovered.height), 366, accuracy: 11)
        var alpha = [UInt8](repeating: 0, count: 32 * 32 * 4)
        try alpha.withUnsafeMutableBytes { buffer in
            let check = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 32, height: 32,
                bitsPerComponent: 8, bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            check.draw(recovered, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        XCTAssertGreaterThan(stride(from: 3, to: alpha.count, by: 4).filter { alpha[$0] > 200 }.count, 950)
    }

}
