import SwiftUI

enum Theme {
    static let corner: CGFloat = 20
    static let gutter: CGFloat = 16
    static let saving = Color(red: 0.13, green: 0.62, blue: 0.40)
    static let spot = Color(red: 0.24, green: 0.48, blue: 0.95)
    static let grid = Color(red: 0.55, green: 0.40, blue: 0.90)
    static let supplier = Color(red: 0.98, green: 0.62, blue: 0.20)
    static let usage = Color.accentColor
}

/// The rounded panel every section sits on.
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

struct CardTitle: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    var symbol: String? = nil
    /// Plain-language explanation behind an ⓘ next to the title.
    var info: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).foregroundStyle(.tint) }
                Text(title).font(.headline)
                if let info { InfoButton(title: title, text: info) }
            }
            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct LevelChip: View {
    let level: Level
    var body: some View {
        Label(level.label, systemImage: level.symbol)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(level.color)
            .background(level.color.opacity(0.14), in: Capsule())
    }
}

/// Small figure with a caption: "18,4 kWh / Used".
struct Stat: View {
    let value: String
    let label: LocalizedStringKey
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Green "Save 12,40 kr" capsule.
struct SavingBadge: View {
    let amount: Double
    var body: some View {
        Text("Save \(Format.kr(amount))", comment: "Badge: money saved by waiting")
            .font(.caption.weight(.bold).monospacedDigit())
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(.white)
            .background(Theme.saving, in: Capsule())
    }
}

/// Explains an empty state with a symbol and an optional action.
struct EmptyNote: View {
    let symbol: String
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    var action: (LocalizedStringKey, () -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.tint)
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let action {
                Button(action.0, action: action.1).buttonStyle(.borderedProminent).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

/// Shows sync progress or a failure under the navigation bar.
struct SyncBanner: View {
    @EnvironmentObject private var store: DataStore

    var body: some View {
        if store.isDemo && !Demo.screenshots {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.tint)
                Text("Sample data. Connect your own meter in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        switch store.state {
        case .idle:
            EmptyView()
        case .working(let text):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .failed(let text):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(text).font(.footnote).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Retry") { Task { await store.sync(force: true) } }.font(.footnote.weight(.semibold))
            }
            .padding(12)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

extension View {
    /// Grouped background and standard page padding.
    func page() -> some View {
        self
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .background(Color(.systemGroupedBackground))
    }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

extension Date {
    /// "today", "tonight", "tomorrow" or a weekday, for a start time.
    var relativeDay: String {
        let cal = Time.calendar
        let hour = cal.component(.hour, from: self)
        if cal.isDateInToday(self) { return hour >= 18 ? String(localized: "tonight") : String(localized: "today") }
        if cal.isDateInTomorrow(self) { return hour < 6 ? String(localized: "tonight") : String(localized: "tomorrow") }
        return Format.shortDay(self)
    }
}

/// In demo mode, scrolls to the card named by `-section` once the page has drawn.
struct DemoScroll: ViewModifier {
    let proxy: ScrollViewProxy
    func body(content: Content) -> some View {
        content.task {
            guard Demo.isOn, let id = Demo.section else { return }
            // Again later too, for pages that work out their content first.
            for wait: UInt64 in [900_000_000, 2_000_000_000, 2_500_000_000] {
                try? await Task.sleep(nanoseconds: wait)
                proxy.scrollTo(id, anchor: .top)
            }
        }
    }
}

/// A small ⓘ that explains a number in plain words.
struct InfoButton: View {
    let title: LocalizedStringKey
    let text: String
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: {
            Image(systemName: "info.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text("Explains this in plain words"))
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .frame(width: 320, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}
