import SwiftUI

/// Says that what is shown was not recorded by the band's own sync with Freeband.
struct ImportedLabel: View {
    /// The band recorded part of it.
    var partly = false

    var body: some View {
        Label {
            Text(partly ? String(localized: "Partly imported from Mi Fitness") : String(localized: "Imported from Mi Fitness"))
        } icon: {
            Image(systemName: "square.and.arrow.down").font(.system(size: 11))
        }
        .textStyle(.subhead)
        .foregroundStyle(.textSecondary)
    }
}
