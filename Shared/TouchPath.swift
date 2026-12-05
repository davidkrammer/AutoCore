import Foundation

/// A finger's way across the iPhone's screen: where it was and when, from
/// touching down to lifting off. It plays back as drawn, so a flick keeps
/// its speed at the end and a circle stays a circle.
///
/// Points are fractions of the screen (0…1), like `NormalizedPoint`.
struct TouchPath: Codable, Equatable {
    struct Sample: Codable, Equatable {
        var x: Double
        var y: Double
        /// Seconds after the finger touched down.
        var t: Double
    }

    var samples: [Sample]

    /// Longer paths are cut off here.
    static let longest = 8.0
    /// More samples than this are thinned out, keeping the end as it is.
    static let mostSamples = 240
    /// Samples closer together than this are merged.
    static let smallestGap = 0.008
    /// How many samples at the end are never thinned: they carry the speed
    /// the finger lifts off with.
    static let keptAtEnd = 12

    init(samples: [Sample]) {
        self.samples = samples
    }

    var duration: Double { samples.last.map { $0.t - (samples.first?.t ?? 0) } ?? 0 }

    /// From the first sample to the last, in screen fractions.
    var length: Double {
        zip(samples, samples.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// Ready to play: times start at 0 and only go up, points stay on the
    /// screen, samples are at least 8 ms apart (the last is always kept),
    /// and long paths are cut and thinned.
    func cleaned() -> TouchPath {
        guard let first = samples.first else { return self }
        var result: [Sample] = []
        var lastTime = 0.0
        for (index, sample) in samples.enumerated() {
            let time = min(max(sample.t - first.t, lastTime), Self.longest)
            let point = Sample(x: min(max(sample.x, 0), 1), y: min(max(sample.y, 0), 1), t: time)
            if result.isEmpty || time - lastTime >= Self.smallestGap {
                result.append(point)
                lastTime = time
            } else if index == samples.count - 1 {
                // The finger lifts here: keep the place, merge the time.
                result[result.count - 1] = Sample(x: point.x, y: point.y, t: lastTime)
            }
            if time >= Self.longest { break }
        }
        if result.count > Self.mostSamples {
            let tail = Array(result.suffix(Self.keptAtEnd))
            let head = Array(result.dropLast(Self.keptAtEnd))
            let room = Self.mostSamples - Self.keptAtEnd
            let step = Double(head.count - 1) / Double(max(room - 1, 1))
            var thinned: [Sample] = []
            for index in 0..<room {
                let sample = head[min(Int((Double(index) * step).rounded()), head.count - 1)]
                if thinned.last != sample { thinned.append(sample) }
            }
            result = thinned + tail
        }
        return TouchPath(samples: result)
    }

    /// The same path moved by `dx`, `dy` (screen fractions) and played
    /// `pace` times as long.
    func adjusted(dx: Double, dy: Double, pace: Double = 1) -> TouchPath {
        TouchPath(samples: samples.map {
            Sample(x: min(max($0.x + dx, 0), 1), y: min(max($0.y + dy, 0), 1), t: $0.t * pace)
        })
    }
}

/// Collects a path while a finger or the mouse moves.
struct TouchPathRecorder {
    private var began: Date?
    private(set) var samples: [TouchPath.Sample] = []

    mutating func add(x: Double, y: Double, at date: Date) {
        let start = began ?? date
        began = start
        let time = max(0, date.timeIntervalSince(start))
        let sample = TouchPath.Sample(x: x, y: y, t: time)
        if let last = samples.last, time - last.t < 0.004 {
            samples[samples.count - 1] = TouchPath.Sample(x: x, y: y, t: last.t)
        } else {
            samples.append(sample)
        }
    }

    var path: TouchPath { TouchPath(samples: samples).cleaned() }

    mutating func reset() {
        began = nil
        samples = []
    }
}
