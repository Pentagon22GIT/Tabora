import SwiftUI

// Share one time base across the examples on a page. Background time is excluded.
struct DemoClock {
    private var accumulated: TimeInterval = 0
    private var start: Date?
    var running: Bool { start != nil }

    func elapsed(at date: Date) -> TimeInterval {
        accumulated + (start.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    mutating func setRunning(_ active: Bool, at date: Date) {
        guard running != active else { return }
        accumulated = elapsed(at: date)
        start = active ? date : nil
    }
}

// Inactive demos have no timeline in the view tree. A normal layout or
// appearance change can still redraw the frozen frame without scheduling ticks.
struct DemoTimeline<Content: View>: View {
    let playback: DemoClock
    let reduce: Bool
    var minimumInterval: TimeInterval = 1 / 30
    let content: (TimeInterval) -> Content

    var body: some View {
        if playback.running && !reduce {
            TimelineView(.animation(minimumInterval: minimumInterval)) { tick in
                content(playback.elapsed(at: tick.date))
            }
        } else {
            content(reduce ? 0 : playback.elapsed(at: Date()))
        }
    }
}
