import CoreGraphics

/* Builds the labels shown in the display picker so each one identifies exactly one display. */
enum DisplayLabels {
    struct Display: Equatable {
        let id: CGDirectDisplayID
        // System name such as "Built-in Retina Display"; nil when no matching screen is found.
        let name: String?
    }

    /* Displays sharing a name (two identical monitors) get their display ID as a
       prefix. The picker truncates long labels at the tail, so the ID has to come
       first to stay visible in the closed picker. */
    static func labels(for displays: [Display]) -> [CGDirectDisplayID: String] {
        let nameCounts = Dictionary(grouping: displays.compactMap(\.name), by: { $0 }).mapValues(\.count)

        var labels: [CGDirectDisplayID: String] = [:]
        for display in displays {
            labels[display.id] = label(for: display, nameCounts: nameCounts)
        }
        return labels
    }

    private static func label(for display: Display, nameCounts: [String: Int]) -> String {
        guard let name = display.name else {
            return "Display \(display.id)"
        }
        guard nameCounts[name, default: 0] > 1 else {
            return name
        }
        return "ID \(display.id) · \(name)"
    }
}
