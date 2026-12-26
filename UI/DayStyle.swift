import SwiftUI

struct DayWaveform: View {
    let samples: [Float]
    let progress: Double
    let active: Bool

    init(samples: [Float], progress: Double = 1, active: Bool = true) {
        self.samples = samples
        self.progress = progress.isFinite ? min(1, max(0, progress)) : 0
        self.active = active
    }

    var body: some View {
        Canvas { context, size in
            let compact = size.height <= 64
            let stroke = StrokeStyle(lineWidth: 2, lineCap: .round)
            let count = max(1, Int(size.width / (compact ? 3.5 : 4.5)))
            let step = size.width / CGFloat(count)
            let extent = max(0, size.height - stroke.lineWidth)
            var played = Path()
            var remaining = Path()
            for i in 0..<count {
                let x = step * (CGFloat(i) + 0.5)
                let level = peak(at: i, bars: count, live: !compact)
                let height = min(extent, max(1, level * extent))
                let top = CGPoint(x: x, y: (size.height - height) / 2)
                let bottom = CGPoint(x: x, y: top.y + height)
                if x <= progress * size.width {
                    played.move(to: top)
                    played.addLine(to: bottom)
                } else {
                    remaining.move(to: top)
                    remaining.addLine(to: bottom)
                }
            }
            context.stroke(played, with: .color(active ? .primary : .secondary), style: stroke)
            context.stroke(remaining, with: .color(Color(uiColor: .tertiaryLabel)), style: stroke)
        }
    }

    private func peak(at index: Int, bars: Int, live: Bool) -> CGFloat {
        guard !samples.isEmpty else { return 0 }
        let value: Float
        if live && samples.count < bars {
            let sample = index + samples.count - bars
            guard sample >= 0 else { return 0 }
            value = samples[sample]
        } else {
            let start = index * samples.count / bars
            let end = max(start + 1, (index + 1) * samples.count / bars)
            value = samples[start..<end].max() ?? 0
        }
        return value.isFinite ? CGFloat(min(1, max(0, value))) : 0
    }
}
