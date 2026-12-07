import AppKit
import CargoRemoteKit

/// The Activity page (ADR 0004, #398): the jobs of the cargo.ext.v1 extensions, active first. The sidebar
/// shows it only while `dashboardShowsActivity`. Words and tones come from CargoRemoteKit.
@MainActor
final class ActivityPageViewController: PageViewController {
    override var emptyState: EmptyState {
        EmptyState(symbol: page.symbolName, title: "No Activity", detail: "Jobs of your extensions show here.")
    }

    override func sections() -> [ListSection] {
        let jobs = coordinator.dashboardExternalJobs
        guard !jobs.isEmpty else { return [] }
        let active = jobs.filter { $0.state.isActive }
        let finished = jobs.filter { !$0.state.isActive }
        return [
            ListSection(title: active.isEmpty ? nil : "Active", rows: active.map(row)),
            ListSection(title: "Finished", rows: finished.map(row))
        ].filter { !$0.rows.isEmpty }
    }

    private func row(_ job: CargoRemoteExternalJob) -> ListRow {
        var details = [job.stageText, job.extensionName]
        if let subtitle = job.subtitle, !subtitle.isEmpty { details.insert(subtitle, at: 0) }
        return ListRow(
            id: job.id,
            title: job.title,
            details: details,
            summary: job.errorMessage,
            badge: Self.badge(for: job.state),
            progress: job.state == .running ? job.progress.map { min(max($0, 0), 1) } : nil,
            menuActions: job.actions.map { action in
                RowAction(title: action.label, isDestructive: action.isDestructive) { [weak self] in
                    self?.coordinator.performExternalJobAction(job, action)
                }
            }
        )
    }

    /// The one map from a job tone to a Mac badge.
    static func badge(for state: CargoExtensionJobState) -> StatusBadge {
        switch state.tone {
        case .neutral: .neutral(state.label)
        case .info: .info(state.label)
        case .success: .success(state.label)
        case .warning: .warning(state.label)
        case .failure: .failure(state.label)
        }
    }
}
