import Charts
import SwiftUI

extension View {
    /// Remember taps and horizontal scrubs after lift. Use local plot coordinates,
    /// excluding the axis labels. A vertical drag still belongs to the scroll view.
    func inspectDates(_ enabled: Bool = true, select: @escaping (Date) -> Void) -> some View {
        chartOverlay { proxy in
            GeometryReader { geometry in
                if enabled, let plot = proxy.plotFrame {
                    let rect = geometry[plot]
                    let inspect: (CGFloat) -> Void = { x in
                        let position = min(max(0, x), max(0, rect.width - 0.01))
                        if let date: Date = proxy.value(atX: position) { select(date) }
                    }
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .frame(width: rect.width, height: rect.height)
                        .onTapGesture(coordinateSpace: .local) { inspect($0.x) }
                        .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { event in
                            if abs(event.translation.width) > abs(event.translation.height) * 1.5 {
                                inspect(event.location.x)
                            }
                        })
                        .position(x: rect.midX, y: rect.midY)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}
