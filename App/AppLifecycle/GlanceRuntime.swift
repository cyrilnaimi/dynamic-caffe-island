import BuiltInProfiles
import Combine
import Foundation
import GlanceKit
import OSLog
import ProfileKit

/// Settings values the glance sources read from background queues. Updated
/// on the main actor from `AppSettings`, read anywhere.
final class GlanceSettingsSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var _usageInterval = RefreshPolicy.defaultMinutes
    private var _usageNudges = true
    private var _claudePath = ""
    private var _inboxInterval = RefreshPolicy.defaultMinutes
    private var _participatingOnly = false
    private var _showWhenEmpty = false
    private var _ghPath = ""

    var usageInterval: Int { lock.withLock { _usageInterval } }
    var usageNudges: Bool { lock.withLock { _usageNudges } }
    var claudePath: String? { lock.withLock { _claudePath.isEmpty ? nil : _claudePath } }
    var inboxInterval: Int { lock.withLock { _inboxInterval } }
    var participatingOnly: Bool { lock.withLock { _participatingOnly } }
    var showWhenEmpty: Bool { lock.withLock { _showWhenEmpty } }
    var ghPath: String? { lock.withLock { _ghPath.isEmpty ? nil : _ghPath } }

    @MainActor
    func update(from s: AppSettings) {
        lock.withLock {
            _usageInterval = s.usageIntervalMinutes
            _usageNudges = s.usageNudges
            _claudePath = s.claudePath
            _inboxInterval = s.inboxIntervalMinutes
            _participatingOnly = s.inboxParticipatingOnly
            _showWhenEmpty = s.inboxShowWhenEmpty
            _ghPath = s.ghPath
        }
    }
}

/// Owns the glance profiles (feature 002) and keeps them in step with
/// Settings: on/off (FR-001, FR-004), refresh interval (FR-005), and the
/// safety switch-off (FR-015c).
@MainActor
final class GlanceRuntime {
    let usage = UsageRingsProfile()
    let inbox = GitHubInboxProfile()
    /// Reachability, for GitHub only (Usage makes no request of its own).
    let network = NetworkGate()
    /// Sleep / lock / Low Power, shared by every glance.
    let activity = SystemActivityMonitor()

    private let state: AppState
    private let settings: AppSettings
    private let snapshot = GlanceSettingsSnapshot()
    private var cancellables = Set<AnyCancellable>()
    private let logger = Logger(subsystem: "ch.dynamic-caffe-island.app", category: "glances")

    /// Opens Settings ▸ Glances (blocked states, FR-039).
    var openSettings: () -> Void = {}
    /// Shows a short island message.
    var notify: (String) -> Void = { _ in }

    init(state: AppState, settings: AppSettings) {
        self.state = state
        self.settings = settings
    }

    func start() async {
        snapshot.update(from: settings)
        let snap = snapshot
        let ledger = UsageRingsConfiguration.userDefaultsLedger()
        usage.configuration = UsageRingsConfiguration(
            intervalMinutes: { snap.usageInterval },
            nudgesEnabled: { snap.usageNudges },
            claudePath: { snap.claudePath },
            onSelfDisable: { [weak self] in
                Task { @MainActor in self?.disableUsageForSafety() }
            },
            loadLedger: ledger.load,
            saveLedger: ledger.save,
            activity: activity
        )
        usage.openSettings = { [weak self] in
            Task { @MainActor in self?.openSettings() }
        }
        await state.registerGlance(usage, enabled: settings.usageGlanceEnabled)

        inbox.configuration = GitHubInboxConfiguration(
            intervalMinutes: { snap.inboxInterval },
            participatingOnly: { snap.participatingOnly },
            showWhenEmpty: { snap.showWhenEmpty },
            ghPath: { snap.ghPath },
            activity: activity,
            network: network
        )
        inbox.openSettings = { [weak self] in
            Task { @MainActor in self?.openSettings() }
        }
        // FR-021: only after the user confirmed using the GitHub CLI's sign-in.
        await state.registerGlance(inbox, enabled: settings.inboxGlanceEnabled && settings.confirmedUseOfGH)

        // Settings → snapshot (read by background sources).
        Publishers.MergeMany(
            settings.$usageIntervalMinutes.map { _ in () }.eraseToAnyPublisher(),
            settings.$usageNudges.map { _ in () }.eraseToAnyPublisher(),
            settings.$claudePath.map { _ in () }.eraseToAnyPublisher(),
            settings.$inboxIntervalMinutes.map { _ in () }.eraseToAnyPublisher(),
            settings.$inboxParticipatingOnly.map { _ in () }.eraseToAnyPublisher(),
            settings.$inboxShowWhenEmpty.map { _ in () }.eraseToAnyPublisher(),
            settings.$ghPath.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main) // @Published emits before the value changes
        .sink { [weak self] in
            guard let self else { return }
            self.snapshot.update(from: self.settings)
        }
        .store(in: &cancellables)

        settings.$usageGlanceEnabled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                Task { await self.state.setGlanceEnabled(UsageRingsProfile.id, enabled) }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$inboxGlanceEnabled, settings.$confirmedUseOfGH)
            .map { $0 && $1 }
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                Task { await self.state.setGlanceEnabled(GitHubInboxProfile.id, enabled) }
            }
            .store(in: &cancellables)

        Publishers.MergeMany(
            settings.$inboxIntervalMinutes.map { _ in () }.eraseToAnyPublisher(),
            settings.$inboxParticipatingOnly.map { _ in () }.eraseToAnyPublisher(),
            settings.$inboxShowWhenEmpty.map { _ in () }.eraseToAnyPublisher(),
            settings.$ghPath.map { _ in () }.eraseToAnyPublisher()
        )
        .dropFirst(4)
        .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
        .sink { [weak self] in self?.restart(GitHubInboxProfile.id) }
        .store(in: &cancellables)

        // A new interval applies by restarting the glance's source.
        Publishers.MergeMany(
            settings.$usageIntervalMinutes.map { _ in () }.eraseToAnyPublisher(),
            settings.$claudePath.map { _ in () }.eraseToAnyPublisher()
        )
        .dropFirst(2)
        .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
        .sink { [weak self] in self?.restart(UsageRingsProfile.id) }
        .store(in: &cancellables)
    }

    /// Restart a running glance so it picks up new settings.
    func restart(_ id: ProfileID) {
        guard state.isGlanceEnabled(id) else { return }
        Task {
            await state.setGlanceEnabled(id, false)
            await state.setGlanceEnabled(id, true)
        }
    }

    /// FR-015c: the usage report spent tokens. Turn the glance off and say why.
    private func disableUsageForSafety() {
        logger.error("Claude usage report started a model turn; glance disabled for safety")
        if !settings.islandShowsKeepAwake, !(settings.inboxGlanceEnabled && settings.confirmedUseOfGH) {
            settings.islandShowsKeepAwake = true // the island always shows at least one item
        }
        settings.usageGlanceEnabled = false
        notify(String(localized: "Claude usage turned off for safety"))
    }
}
