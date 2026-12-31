import Charts
import HomelabCore
import SwiftUI

/// A line with no axes, sized to sit inside a row. Used where the shape matters
/// and the numbers are already written next to it.
struct Sparkline: View {
    @Environment(\.palette) private var palette

    let points: [MetricPoint]
    var tint: Color?
    var height: CGFloat = 26

    var body: some View {
        if points.count < 2 {
            Color.clear.frame(height: height)
        } else {
            Chart(points) { point in
                LineMark(
                    x: .value("Time", point.date),
                    y: .value("Value", point.value)
                )
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 1.3))
                .foregroundStyle(tint ?? palette.accent)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
            .frame(height: height)
        }
    }
}
