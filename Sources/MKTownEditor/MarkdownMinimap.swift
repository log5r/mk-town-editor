import Combine
import Foundation
import SwiftUI

struct MarkdownMinimapPlan: Equatable, Sendable {
    let lineStarts: [Int]
    let bars: [Double]
    let sourceLength: Int

    var lineCount: Int { lineStarts.count }

    static func make(source: String, maximumBars: Int = 600) -> MarkdownMinimapPlan? {
        let text = source as NSString
        var starts = [0]
        var offset = 0
        while offset < text.length {
            if offset % 4096 == 0 && Task.isCancelled { return nil }
            let unit = text.character(at: offset)
            if unit == 13 && offset + 1 < text.length && text.character(at: offset + 1) == 10 {
                offset += 2
                starts.append(offset)
            } else if unit == 10 || unit == 13 {
                offset += 1
                starts.append(offset)
            } else {
                offset += 1
            }
        }
        let count = max(1, min(maximumBars, starts.count))
        var bars: [Double] = []
        bars.reserveCapacity(count)
        for bin in 0..<count {
            if Task.isCancelled { return nil }
            let first = bin * starts.count / count
            let last = min(starts.count, max(first + 1, (bin + 1) * starts.count / count))
            var longest = 0
            for line in first..<last {
                let end = line + 1 < starts.count ? starts[line + 1] : text.length
                let newlineLength: Int
                if end > starts[line], line + 1 < starts.count {
                    newlineLength = end - starts[line] >= 2 &&
                        text.character(at: end - 2) == 13 && text.character(at: end - 1) == 10 ? 2 : 1
                } else {
                    newlineLength = 0
                }
                longest = max(longest, end - starts[line] - newlineLength)
            }
            bars.append(min(1, Double(longest) / 80))
        }
        return MarkdownMinimapPlan(lineStarts: starts, bars: bars, sourceLength: text.length)
    }

    func location(at fraction: Double) -> Int {
        let clamped = min(1, max(0, fraction))
        let line = min(lineStarts.count - 1, Int(clamped * Double(lineStarts.count)))
        return lineStarts[line]
    }

    func adjustedLocation(from sourceLocation: Int, increment: Bool) -> Int {
        let step = max(1, lineCount / 10)
        let line = lineIndex(containing: sourceLocation) + (increment ? step : -step)
        return lineStarts[min(lineCount - 1, max(0, line))]
    }

    /// 表示中の折り返し行も、移動先と同じ論理行の座標で表す。
    func visibleFractions(for sourceLocations: ClosedRange<Int>) -> ClosedRange<Double> {
        let count = Double(lineStarts.count)
        let first = lineIndex(containing: sourceLocations.lowerBound)
        let last = lineIndex(containing: sourceLocations.upperBound)
        return (Double(first) / count)...(Double(last + 1) / count)
    }

    private func lineIndex(containing location: Int) -> Int {
        var lower = 0
        var upper = lineStarts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if lineStarts[middle] <= location { lower = middle + 1 } else { upper = middle }
        }
        return max(0, lower - 1)
    }
}

@MainActor
final class MarkdownMinimapStore: ObservableObject {
    @Published private(set) var plan: MarkdownMinimapPlan?
    @Published private(set) var isCurrent = false
    private var requestedSource: String?
    private var generation = 0
    private var task: Task<Void, Never>?

    func update(source: String) {
        if MarkdownTextFormat.identicalText(requestedSource, source) { return }
        generation += 1
        let version = generation
        requestedSource = source
        isCurrent = false
        task?.cancel()
        task = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled,
                  let plan = MarkdownMinimapPlan.make(source: source) else { return }
            await self?.publish(plan, generation: version)
        }
    }

    private func publish(_ result: MarkdownMinimapPlan, generation version: Int) {
        guard version == generation else { return }
        plan = result
        isCurrent = true
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        requestedSource = nil
        isCurrent = false
    }
}

struct MarkdownMinimapView: View {
    @StateObject private var store = MarkdownMinimapStore()
    let source: String
    /// スクロール位置はこのビューだけが監視し、ワークスペース全体を再描画しない。
    @ObservedObject var viewportState: EditorViewportState
    let onNavigate: (Int) -> Void

    private var visibleFractions: ClosedRange<Double> {
        let viewport = viewportState.viewport
        if store.isCurrent, let plan = store.plan, let locations = viewport.sourceLocations {
            return plan.visibleFractions(for: locations)
        }
        return viewport.topFraction...min(1, viewport.topFraction + viewport.visibleFraction)
    }

    var body: some View {
        let fractions = visibleFractions
        GeometryReader { geometry in
            Canvas { context, size in
                guard let plan = store.plan else { return }
                let rowHeight = size.height / CGFloat(plan.bars.count)
                for (index, width) in plan.bars.enumerated() where width > 0 {
                    let bar = CGRect(x: 5, y: CGFloat(index) * rowHeight,
                                     width: (size.width - 10) * CGFloat(width),
                                     height: max(1, rowHeight * 0.55))
                    context.fill(Path(bar), with: .color(.secondary.opacity(0.42)))
                }
                let visible = fractions.upperBound - fractions.lowerBound
                let height = min(size.height, max(8, CGFloat(visible) * size.height))
                let top = min(CGFloat(fractions.lowerBound) * size.height, size.height - height)
                let marker = CGRect(x: 1, y: top, width: size.width - 2, height: height)
                context.fill(Path(marker), with: .color(.accentColor.opacity(0.15)))
                context.stroke(Path(marker), with: .color(.accentColor.opacity(0.7)), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard store.isCurrent, let plan = store.plan, geometry.size.height > 0 else { return }
                onNavigate(plan.location(at: Double(value.location.y / geometry.size.height)))
            })
            .accessibilityLabel("文書ミニマップ")
            .accessibilityValue("位置 \(Int(fractions.lowerBound * 100))%")
            .accessibilityAdjustableAction { direction in
                guard store.isCurrent, let plan = store.plan else { return }
                let top = viewportState.viewport.sourceLocations?.lowerBound
                    ?? plan.location(at: fractions.lowerBound)
                onNavigate(plan.adjustedLocation(from: top, increment: direction == .increment))
            }
            .help("クリックまたはドラッグして文書内を移動")
        }
        .frame(width: 76)
        .background(Color.secondary.opacity(0.04))
        .onAppear { store.update(source: source) }
        .onChange(of: MarkdownSourceText(source)) { _, current in store.update(source: current.text) }
        .onDisappear { store.cancel() }
    }
}
