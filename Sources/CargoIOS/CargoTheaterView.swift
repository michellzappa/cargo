import CargoRemoteKit
import SwiftUI
import UIKit

struct CargoTheaterView: View {
    @Environment(CargoClientModel.self) private var model
    @State private var filter: Filter = .all
    @State private var copiedToken: String?
    @State private var confirmation: CargoRowConfirmation?

    private enum Filter: String, CaseIterable, Identifiable {
        case all
        case active

        var id: Self { self }

        var title: String {
            switch self {
            case .all: "All"
            case .active: "Active"
            }
        }
    }

    private var shares: [CargoRemoteTheaterShare] {
        let all = (model.snapshot?.theaterShares ?? [])
            .filter { !model.undoQueue.hides(.theaterRecord($0.token)) }
            .sorted { $0.createdAt > $1.createdAt }
        switch filter {
        case .all: return all
        case .active: return all.filter { $0.status == .active }
        }
    }

    var body: some View {
        List {
            if model.snapshot?.theaterSharingEnabled == false {
                Section {
                    Label(
                        "Theater sharing is off on the resident Mac. Enable it in Mac Settings to serve links.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            if shares.isEmpty {
                ContentUnavailableView(
                    filter == .active ? "No active links" : "No Theater links",
                    systemImage: "popcorn",
                    description: Text(
                        filter == .active
                            ? "Active screening links appear here."
                            : "Create a Theater link from any movie or series in Library."
                    )
                )
            } else {
                ForEach(shares) { share in
                    shareRow(share)
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.undoQueue.hidden)
        .refreshable { await model.refresh() }
        .navigationTitle("Theater")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Filter", selection: $filter) {
                        ForEach(Filter.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    Divider()
                    Button("Refresh Exposure", systemImage: "arrow.clockwise") {
                        Task { await model.execute(.refreshTheaterExposure) }
                    }
                    .disabled(!model.isConnected)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
                .accessibilityLabel("Filter")
                .accessibilityValue(filter.title)
            }
        }
        .cargoConfirm($confirmation)
    }

    private func shareRow(_ share: CargoRemoteTheaterShare) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CargoMediaLine(
                title: share.title,
                subtitle: subtitle(for: share),
                posterURL: share.posterURL,
                badge: share.status.badge
            )

            HStack(spacing: 10) {
                if let url = URL(string: share.shareURL) {
                    ShareLink(item: url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    UIPasteboard.general.string = share.shareURL
                    copiedToken = share.token
                } label: {
                    Label(
                        copiedToken == share.token ? "Copied" : "Copy Link",
                        systemImage: copiedToken == share.token ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.leading, 68)
        }
        .padding(.vertical, 4)
        .contextMenu { shareMenu(share) }
    }

    @ViewBuilder
    private func shareMenu(_ share: CargoRemoteTheaterShare) -> some View {
        Button("Copy Link", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = share.shareURL
            copiedToken = share.token
        }

        if let url = URL(string: share.shareURL) {
            ShareLink(item: url) {
                Label("Share Link", systemImage: "square.and.arrow.up")
            }
        }

        Button("Match on TMDB", systemImage: "film") {
            Task { await model.execute(.matchTheaterShare(idOrToken: share.token, title: nil, year: nil)) }
        }
        .disabled(!model.isConnected)

        if share.status == .active {
            Button(
                share.allowDownload ? "Disable Download" : "Allow Download",
                systemImage: share.allowDownload ? "arrow.down.circle.dotted" : "arrow.down.circle"
            ) {
                Task {
                    await model.execute(.updateTheaterShare(
                        idOrToken: share.token,
                        expiresAfterDays: nil,
                        maxFullViews: nil,
                        maxUniqueViewers: nil,
                        allowDownload: !share.allowDownload
                    ))
                }
            }
            .disabled(!model.isConnected)

            Button("Extend (+7 days, +3 views)", systemImage: "calendar.badge.plus") {
                let nextViews = share.maxFullViews.map { $0 + 3 }
                Task {
                    await model.execute(.updateTheaterShare(
                        idOrToken: share.token,
                        expiresAfterDays: 7,
                        maxFullViews: nextViews,
                        maxUniqueViewers: nil,
                        allowDownload: nil
                    ))
                }
            }
            .disabled(!model.isConnected)

            Button("Revoke Link", systemImage: "hand.raised", role: .destructive) {
                confirmation = CargoRowConfirmation(
                    title: "Revoke \"\(share.title)\"?",
                    detail: "Anyone with this link loses access immediately.",
                    button: "Revoke"
                ) {
                    Task { await model.execute(.revokeTheaterShare(idOrToken: share.token)) }
                }
            }
            .disabled(!model.isConnected)
        }

        Button("Delete Record", systemImage: "trash", role: .destructive) {
            model.executeWithUndo(.theaterRecord(share.token), command: .deleteTheaterShare(idOrToken: share.token))
        }
        .disabled(!model.isConnected)
    }

    private func subtitle(for share: CargoRemoteTheaterShare) -> String {
        var parts: [String] = []
        if let subtitle = share.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if let maxViews = share.maxFullViews {
            parts.append("\(share.fullViews)/\(maxViews) views")
        } else {
            parts.append("\(share.fullViews) views")
        }
        if share.allowDownload {
            parts.append(share.downloads > 0 ? "\(share.downloads) downloads" : "Downloads on")
        }
        if let expiresAt = share.expiresAt {
            parts.append("Expires \(expiresAt.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: " · ")
    }
}
