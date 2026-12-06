import AppKit
import BuiltInProfiles
import GlanceKit
import SwiftUI

/// Runs one glance's requirements check and holds its rows (FR-034, T071).
/// Checks run only when asked: Settings opening, "Check again", or an
/// attempt to switch the glance on (FR-035, R-2).
@MainActor
final class RequirementsModel: ObservableObject {
    @Published private(set) var rows: [Requirement] = []
    @Published private(set) var isChecking = false
    let glance: CaffeCommand.GlanceID

    init(glance: CaffeCommand.GlanceID) { self.glance = glance }

    var hasBlocking: Bool { rows.hasBlocking }

    @discardableResult
    func run() async -> [Requirement] {
        let runtime = AppRuntime.shared.glances
        isChecking = true
        rows = runtime.probes(for: glance).map { Requirement(id: $0.id, title: $0.title) }
        let result = await RequirementsChecker.run(runtime.probes(for: glance), timedOutDetail: String(localized: "Timed out"))
        rows = result
        isChecking = false
        if !result.hasBlocking { runtime.requirementsPassed(for: glance) }
        return result
    }
}

/// The rows of one glance, with fix buttons (FR-034).
struct RequirementRowsView: View {
    @ObservedObject var model: RequirementsModel
    @ObservedObject var runtime: GlanceRuntime
    let tool: Tool
    let onPathChosen: (String) -> Void
    @State private var pulsing: RequirementID?
    @State private var copied: RequirementID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ForEach(model.rows) { row in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                glyph(row.status)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.title)
                    if let detail = Self.detail(row.status) {
                        Text(verbatim: detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                Spacer(minLength: 8)
                fixButtons(row)
            }
            .padding(.vertical, 1)
            .listRowBackground(pulsing == row.id ? Color.accentColor.opacity(0.18) : nil)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: Self.spoken(row)))
        }
        .onChange(of: runtime.highlight) { _ in pulseIfNeeded() }
        .onChange(of: model.rows) { _ in pulseIfNeeded() }
    }

    /// FR-039: the row behind a runtime block is highlighted for 2 s.
    private func pulseIfNeeded() {
        guard let id = runtime.highlight, model.rows.contains(where: { $0.id == id }) else { return }
        runtime.highlight = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { pulsing = id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { pulsing = nil }
        }
    }

    @ViewBuilder
    private func glyph(_ status: RequirementStatus) -> some View {
        switch status {
        case .checking:
            ProgressView().controlSize(.small)
        case .met:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .needsAction:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .blocking:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .waiting:
            Image(systemName: "hourglass").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func fixButtons(_ row: Requirement) -> some View {
        let fix: FixAction? = {
            switch row.status {
            case let .needsAction(_, fix): return fix
            case let .blocking(_, fix): return fix
            default: return nil
            }
        }()
        HStack(spacing: 6) {
            switch fix {
            case let .openURL(url)?:
                Button("Install…") { NSWorkspace.shared.open(url) }
                    .help(Text(verbatim: url.absoluteString))
            case let .copyCommand(command)?:
                Button(copied == row.id ? "Copied" : "Copy command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copied = row.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if copied == row.id { copied = nil } }
                }
                .help(Text(verbatim: command))
            case .recheck?:
                Button("Check again") { Task { await model.run() } }
            case .locateExecutable?, nil:
                EmptyView()
            }
            // A missing tool can also be pointed at by hand.
            if row.id.rawValue.hasSuffix(".installed"), row.status.isBlocking {
                Button("Locate…") { locate() }
                    .help(Text("Choose the executable if it's installed somewhere else"))
            }
        }
        .controlSize(.small)
    }

    private func locate() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/usr/local/bin")
        panel.message = tool == .gh
            ? String(localized: "Choose the gh executable")
            : String(localized: "Choose the claude executable")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onPathChosen(url.path)
        Task { await model.run() }
    }

    static func detail(_ s: RequirementStatus) -> String? {
        switch s {
        case .checking: return nil
        case let .met(d), let .waiting(d): return d
        case let .needsAction(d, _), let .blocking(d, _): return d
        }
    }

    /// "GitHub CLI installed, met: gh 2.83.2 · /usr/local/bin/gh".
    static func spoken(_ row: Requirement) -> String {
        let state: String
        switch row.status {
        case .checking: state = String(localized: "checking")
        case .met: state = String(localized: "met")
        case .needsAction: state = String(localized: "needs action")
        case .blocking: state = String(localized: "blocking")
        case .waiting: state = String(localized: "waiting")
        }
        return [row.title + ", " + state, detail(row.status)].compactMap { $0 }.joined(separator: ": ")
    }
}
