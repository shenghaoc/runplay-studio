import Foundation
import RunPlayCore
import Observation


/// Controls playback of a running workout replay.
///
/// Thin Timer wrapper around `PlaybackEngine` (RunPlayCore).
/// A timer ticks 30 times a second, and each tick advances playback by the
/// time since the tick before it, so a slightly late tick does not slow the
/// replay.
@Observable
final class ReplayController {

    // MARK: - Observable State (mirrors PlaybackEngine)

    var state = ReplayState()
    var isPlaying = false
    /// Goes up by one each time the user moves the position. Playback changes
    /// only `state`, so a view can tell a short seek from a tick.
    private(set) var seekCount = 0

    // MARK: - Engine

    let engine = PlaybackEngine()

    // MARK: - Private State

    @ObservationIgnored
    private var timer: Timer?
    private let updateInterval: TimeInterval = 1.0 / 30.0 // 30fps
    @ObservationIgnored
    private var lastTick = SuspendingClock.now

    // MARK: - Configuration

    /// Available playback speeds.
    static let speedOptions: [Double] = PlaybackEngine.speedOptions

    /// Called after a logical replay state change.
    var onStateChange: (@MainActor () -> Void)?

    /// Called when replay transitions from playing to paused/stopped or reaches
    /// its end.
    var onPause: (@MainActor () -> Void)?

    // MARK: - Public Interface

    /// Load a workout for replay.
    func load(_ workout: RunWorkout) {
        stopTimer()
        engine.load(workout)
        // A newly loaded workout is not a playback change, so nobody is notified.
        syncFromEngine(notifyState: false, notifyPause: false)
    }

    /// Load a workout at a given replay position, for example the same run
    /// after an elevation change. The engine clamps the time to the workout,
    /// an unsupported speed becomes 1×, and playback is paused.
    func restore(
        workout: RunWorkout,
        elapsedSeconds: Double,
        playbackSpeed: Double
    ) {
        stopTimer()
        engine.load(workout)
        let speed = Self.speedOptions.contains(playbackSpeed) ? playbackSpeed : 1
        engine.setSpeed(speed)
        engine.seekToTime(elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0)
        engine.pause()
        syncFromEngine(notifyState: false, notifyPause: false)
        stopTimer()
    }

    /// Start or resume playback.
    func play() {
        engine.play()
        syncFromEngine()
        if engine.isPlaying {
            startTimer()
        }
    }

    /// Pause playback.
    func pause() {
        engine.pause()
        syncFromEngine()
        stopTimer()
    }

    /// Stop playback and reset to beginning.
    func stop() {
        engine.stop()
        syncAfterSeek()
        stopTimer()
    }

    /// Toggle between play and pause.
    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    /// Seek to a specific time (0...totalDuration).
    func seekToTime(_ time: Double) {
        engine.seekToTime(time)
        syncAfterSeek()
    }

    /// Seek to a fraction of total duration (0...1).
    func seekToProgress(_ progress: Double) {
        engine.seekToProgress(progress)
        syncAfterSeek()
    }

    /// Seek to a specific distance.
    func seekToDistance(_ distance: Double) {
        engine.seekToDistance(distance)
        syncAfterSeek()
    }

    /// Set playback speed.
    func setSpeed(_ speed: Double) {
        engine.setSpeed(speed)
        syncAfterSpeedChange()
    }

    /// Seek by a signed elapsed-time delta (clamped by the engine).
    func seekBySeconds(_ delta: Double) {
        engine.seekBySeconds(delta)
        syncAfterSeek()
    }

    /// Choose the previous slower supported speed.
    @discardableResult
    func slower() -> Double {
        let speed = engine.slower()
        syncAfterSpeedChange()
        return speed
    }

    /// Choose the next faster supported speed.
    @discardableResult
    func faster() -> Double {
        let speed = engine.faster()
        syncAfterSpeedChange()
        return speed
    }

    /// Restart from the beginning and remain paused.
    func restart() {
        stop()
    }

    /// Step forward one route point.
    func stepForward() {
        engine.stepForward()
        syncAfterSeek()
    }

    /// Step backward one route point.
    func stepBackward() {
        engine.stepBackward()
        syncAfterSeek()
    }

    /// Get the current route point.
    var currentRoutePoint: RoutePoint? {
        engine.currentRoutePoint
    }

    var canStepBackward: Bool { engine.canStepBackward }
    var canStepForward: Bool { engine.canStepForward }
    var hasPlayableTimeline: Bool {
        state.totalDuration.isFinite
            && state.totalDuration > 0
            && currentRoutePoint != nil
    }

    /// Selected metrics at the current position. The engine is not observable,
    /// so reading `state` is what refreshes a view that shows only these.
    var selectedMetrics: SelectedMetrics {
        _ = state
        return engine.selectedMetrics
    }

    // MARK: - Internal (testable)

    var hasActiveTimer: Bool {
        timer != nil
    }

    /// Advance playback by a time interval. The timer gives the measured time
    /// since its last tick; tests give an interval of their own.
    func advancePlayback(by interval: TimeInterval) {
        engine.advancePlayback(by: interval)
        syncFromEngine()
        if !engine.isPlaying {
            stopTimer()
        }
    }

    /// Advance playback by the time since the last tick, at most a quarter of a
    /// second. The timer does not fire while a slider is dragged or a menu is
    /// open, and playback must not jump past the chosen position afterwards.
    func tick(at now: SuspendingClock.Instant) {
        advancePlayback(by: min((now - lastTick) / .seconds(1), 0.25))
        lastTick = now
    }

    // MARK: - Private

    private func syncAfterSeek() {
        seekCount += 1
        // The next tick must not add time from before the seek.
        lastTick = .now
        syncFromEngine()
    }

    private func syncAfterSpeedChange() {
        // The next tick must not play time from before the change at the new speed.
        lastTick = .now
        syncFromEngine()
    }

    private func syncFromEngine() {
        syncFromEngine(notifyState: true, notifyPause: true)
    }

    private func syncFromEngine(notifyState: Bool, notifyPause: Bool) {
        let wasPlaying = isPlaying
        state = engine.state
        isPlaying = engine.isPlaying
        if notifyState {
            onStateChange?()
        }
        if notifyPause, wasPlaying, !isPlaying {
            onPause?()
        }
    }

    private func startTimer() {
        stopTimer()
        lastTick = .now
        timer = Timer.scheduledTimer(withTimeInterval: updateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, timer != nil else { return }
                tick(at: .now)
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
