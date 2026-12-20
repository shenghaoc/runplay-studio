import CoreGraphics
import CoreVideo
import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

final class WorkoutVideoFrameRendererTests: XCTestCase {
    func testProgressExtremesAndMissingMetrics() throws {
        let map = try blankMap(width: 160, height: 90, color: (0.1, 0.1, 0.1))
        let renderer = WorkoutVideoFrameRenderer()
        // Boundaries: an empty and a full progress bar.
        for progress in [0.0, 1.0] {
            let model = makeModel(
                progress: progress,
                marker: progress == 0 ? CGPoint(x: 10, y: 45) : CGPoint(x: 150, y: 45),
                heartRate: nil,
                elevation: nil
            )
            let image = try renderer.renderImage(
                frame: model,
                staticMap: map,
                width: 160,
                height: 90,
                mapSize: CGSize(width: 160, height: 90)
            )
            XCTAssertEqual(image.width, 160)
            XCTAssertEqual(image.height, 90)
        }
    }

    func testMarkerOmittedWhenNilDoesNotCrash() throws {
        let map = try blankMap(width: 160, height: 90, color: (0.3, 0.3, 0.3))
        let model = makeModel(progress: 0.2, marker: nil, heartRate: nil, elevation: nil)
        let longTitle = String(repeating: "Long Workout Title ", count: 8)
        let withTitle = WorkoutVideoFrameModel(
            frameIndex: model.frameIndex,
            frameCount: model.frameCount,
            sourceElapsedSeconds: model.sourceElapsedSeconds,
            sourceTotalElapsedSeconds: model.sourceTotalElapsedSeconds,
            progress: model.progress,
            workoutTitle: longTitle,
            workoutDateText: model.workoutDateText,
            markerPixel: nil,
            elapsedSeconds: model.elapsedSeconds,
            activeSeconds: model.activeSeconds,
            movingSeconds: model.movingSeconds,
            stoppedSeconds: model.stoppedSeconds,
            distanceMeters: model.distanceMeters,
            activePaceSecondsPerKilometer: model.activePaceSecondsPerKilometer,
            heartRateBPM: nil,
            correctedElevationMeters: nil,
            movementState: .stopped,
            isInRecordingGap: true,
            stateLabel: "Recording Gap",
            appearance: .dark,
            routeColorMode: .solid
        )
        let image = try WorkoutVideoFrameRenderer().renderImage(
            frame: withTitle,
            staticMap: map,
            width: 160,
            height: 90,
            mapSize: CGSize(width: 160, height: 90)
        )
        XCTAssertEqual(image.width, 160)
    }

    /// Frames at the video and poster sizes carry the Apple Maps credit in both
    /// appearances, unchanged as the HUD updates, with the tallest metrics
    /// panel (a state row), the progress bar, and its caption kept clear.
    func testMapAttributionIsDrawnOnEveryFrameClearOfTheHUD() throws {
        // The frame size and the appearance pick the badge and its place, so
        // every pair of the two is a row. Progress does not reach the badge:
        // the empty bar, the middle and the full bar each appear once or more.
        let rows: [(policy: WorkoutVideoExportPolicy, appearance: PNGSummaryExportAppearance,
                    progress: Double)] = [
            (.production, .light, 0),
            (.production, .dark, 0.5),
            (.poster, .light, 1),
            (.poster, .dark, 0.5)
        ]
        let renderer = WorkoutVideoFrameRenderer()
        for row in rows {
            let policy = row.policy
            let size = CGSize(width: policy.width, height: policy.height)
            let map = try blankMap(width: policy.width, height: policy.height, color: (0.2, 0.4, 0.3))
            let model = makeModel(
                progress: row.progress,
                marker: CGPoint(x: size.width / 2, y: size.height / 2),
                heartRate: 150,
                elevation: 42,
                appearance: row.appearance
            )
            XCTAssertNotNil(model.stateLabel)
            let image = try renderer.renderImage(
                frame: model,
                staticMap: map,
                width: policy.width,
                height: policy.height,
                mapSize: size
            )
            try VideoFramePixels.assertCredit(
                try VideoMapAttribution.badge(for: row.appearance),
                isDrawnClearIn: image,
                "\(policy.width)×\(policy.height) \(row.appearance) at progress \(row.progress)"
            )
        }
    }

    /// MapKit's label anti-aliasing varies by one shade between renders, so
    /// repeated frames are compared with RenderComparison's small tolerance
    /// rather than byte equality.
    func testRenderingIsDeterministic() throws {
        let policy = WorkoutVideoExportPolicy.poster
        let map = try blankMap(width: policy.width, height: policy.height, color: (0.2, 0.4, 0.3))
        let renderer = WorkoutVideoFrameRenderer()
        for appearance in PNGSummaryExportAppearance.allCases {
            let model = makeModel(
                progress: 0.5,
                marker: CGPoint(x: 300, y: 200),
                heartRate: 150,
                elevation: 42,
                appearance: appearance
            )
            let renders = try (0..<2).map { _ in
                try VideoFramePixels(renderer.renderImage(
                    frame: model,
                    staticMap: map,
                    width: policy.width,
                    height: policy.height,
                    mapSize: CGSize(width: policy.width, height: policy.height)
                ))
            }
            let bounds = CGRect(x: 0, y: 0, width: policy.width, height: policy.height)
            RenderComparison.assertMatches(
                renders[0].region(bounds),
                renders[1].region(bounds),
                "\(appearance)"
            )
        }
    }

    // MARK: - Helpers

    private func makeModel(
        progress: Double,
        marker: CGPoint?,
        heartRate: Double?,
        elevation: Double?,
        appearance: PNGSummaryExportAppearance = .light
    ) -> WorkoutVideoFrameModel {
        WorkoutVideoFrameModel(
            frameIndex: Int(progress * 9),
            frameCount: 10,
            sourceElapsedSeconds: progress * 100,
            sourceTotalElapsedSeconds: 100,
            progress: progress,
            workoutTitle: "Renderer Test",
            workoutDateText: "January 1, 2024",
            markerPixel: marker,
            elapsedSeconds: progress * 100,
            activeSeconds: progress * 90,
            movingSeconds: progress * 80,
            stoppedSeconds: progress * 10,
            distanceMeters: progress * 1_000,
            activePaceSecondsPerKilometer: 300,
            heartRateBPM: heartRate,
            correctedElevationMeters: elevation,
            movementState: .moving,
            isInRecordingGap: false,
            stateLabel: "Running",
            appearance: appearance,
            routeColorMode: .solid
        )
    }

    private func blankMap(width: Int, height: Int, color: (CGFloat, CGFloat, CGFloat)) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "test", code: 1)
        }
        context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw NSError(domain: "test", code: 2)
        }
        return image
    }
}
