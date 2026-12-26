import CoreGraphics
import Foundation

/// What a Quick Look preview shows for one workout file: a run with its
/// numbers and route, or the reason why the file cannot be shown as a run.
///
/// The preview is made with the importers that the app uses, so a file that
/// the app cannot import has no run preview either.
public struct WorkoutFilePreview: Sendable, Equatable {
    /// One number of the run with its label ("Distance", "5.0 km").
    public struct Fact: Sendable, Equatable {
        public let label: String
        public let value: String
    }

    /// The run's name, or the file's name when there is no run.
    public let title: String
    /// The run's start date and time; `nil` when the file gives none.
    public let subtitle: String?
    /// Distance, time and average pace; empty when there is no run.
    public let facts: [Fact]
    /// Why there is no run; `nil` for a run.
    public let message: String?
    /// The route's shape; `nil` for a run without a route.
    public let route: WorkoutFilePreviewRoute?

    /// The longest time `load` waits for an importer.
    public static let defaultTimeLimit: Duration = .seconds(10)

    /// The preview of a run.
    public init(workout: RunWorkout, locale: Locale? = nil) {
        let summary = workout.summary
        title = workout.displayName
        subtitle = (workout.metadata.startDate ?? workout.routePoints.first?.timestamp).map {
            $0.formatted(
                Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale ?? .autoupdatingCurrent)
            )
        }
        facts = [
            Fact(
                label: coreLocalized("Distance", locale: locale),
                value: DisplayFormatter.formatDistance(summary.totalDistanceMeters, locale: locale)
            ),
            Fact(
                label: coreLocalized("Time", locale: locale),
                value: DisplayFormatter.formatDuration(summary.totalElapsedSeconds)
            ),
            Fact(
                label: coreLocalized("Average pace", locale: locale),
                value: DisplayFormatter.formatPace(summary.averagePaceSecondsPerKilometer, locale: locale)
            ),
        ]
        message = nil
        route = WorkoutFilePreviewRoute(points: workout.routePoints)
    }

    /// The preview of a file that gives no run.
    public init(fileName: String, message: String) {
        title = fileName
        subtitle = nil
        facts = []
        self.message = message
        route = nil
    }

    /// The preview of the file at `url`, made off the caller's actor.
    ///
    /// A file that an importer refuses (damaged, too large, not a run) gives
    /// the importer's message. The importers block and cannot be cancelled, so
    /// the import has a thread of its own, outside Swift's task pool. A file
    /// that takes longer than `timeLimit` gives a message too, and its import
    /// ends unseen.
    public static func load(
        fileAt url: URL,
        timeLimit: Duration = defaultTimeLimit,
        locale: Locale? = nil,
        importer: @escaping @Sendable (URL) throws -> RunWorkout = WorkoutImporterFactory.importWorkout(from:)
    ) async -> WorkoutFilePreview {
        let fileName = url.lastPathComponent
        let (answers, answer) = AsyncStream.makeStream(
            of: WorkoutFilePreview.self,
            bufferingPolicy: .bufferingOldest(1)
        )
        Thread.detachNewThread {
            answer.yield(make(fileAt: url, locale: locale, importer: importer))
        }
        let timer = Task.detached(name: "previewTimeLimit") {
            guard (try? await Task.sleep(for: timeLimit)) != nil else { return }
            answer.yield(WorkoutFilePreview(
                fileName: fileName,
                message: coreLocalized("This file takes too long to read, so it has no preview.", locale: locale)
            ))
        }
        defer { timer.cancel() }
        for await first in answers {
            return first
        }
        return WorkoutFilePreview(fileName: fileName, message: unreadableMessage(locale: locale))
    }

    /// The preview of the file at `url`, made on the caller's thread.
    static func make(
        fileAt url: URL,
        locale: Locale? = nil,
        importer: (URL) throws -> RunWorkout = WorkoutImporterFactory.importWorkout(from:)
    ) -> WorkoutFilePreview {
        do {
            return WorkoutFilePreview(workout: try importer(url), locale: locale)
        } catch let error as any LocalizedError {
            return WorkoutFilePreview(
                fileName: url.lastPathComponent,
                message: error.errorDescription ?? unreadableMessage(locale: locale)
            )
        } catch {
            return WorkoutFilePreview(fileName: url.lastPathComponent, message: unreadableMessage(locale: locale))
        }
    }

    private static func unreadableMessage(locale: Locale?) -> String {
        coreLocalized("RunPlay Studio cannot read this file as a run.", locale: locale)
    }
}
