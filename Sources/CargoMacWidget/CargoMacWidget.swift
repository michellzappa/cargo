import CargoRemoteKit
import SwiftUI
import WidgetKit

/// The Cargo widget for the Mac desktop and Notification Center (#125). It shows what plays on each screen.
/// It reads `now-playing.json` from the App Group container, which the Mac app writes. It has no token and
/// no network. The rules for the rows are `CargoNowPlayingWidgetSnapshot` in CargoRemoteKit.

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let rows: [CargoNowPlayingWidgetSnapshot.Row]
}

struct NowPlayingProvider: TimelineProvider {
    /// The widget asks again after this long, so a stale file shows as empty without the app.
    private static let refreshSeconds: TimeInterval = 5 * 60

    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: Date(), rows: Self.sample)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (NowPlayingEntry) -> Void) {
        completion(context.isPreview ? NowPlayingEntry(date: Date(), rows: Self.sample) : Self.current())
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<NowPlayingEntry>) -> Void) {
        let entry = Self.current()
        completion(Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(Self.refreshSeconds))))
    }

    private static func current(now: Date = Date()) -> NowPlayingEntry {
        guard let group = Bundle.main.object(forInfoDictionaryKey: CargoNowPlayingWidgetSnapshot.appGroupInfoKey) as? String,
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              let data = try? Data(contentsOf: directory.appendingPathComponent(CargoNowPlayingWidgetSnapshot.fileName))
        else { return NowPlayingEntry(date: now, rows: []) }
        return NowPlayingEntry(date: now, rows: CargoNowPlayingWidgetSnapshot.decoded(from: data).visibleRows(at: now))
    }

    /// What the gallery shows. Not a real title.
    private static let sample = [
        CargoNowPlayingWidgetSnapshot.Row(
            id: UUID(), screenName: "Living Room", title: "Now Playing", episode: nil, status: .playing, progress: 0.4
        ),
    ]
}

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NowPlayingEntry

    var body: some View {
        Group {
            if entry.rows.isEmpty {
                emptyView
            } else if family == .systemSmall {
                RowView(row: entry.rows[0], isLarge: true)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entry.rows.prefix(3)) { row in RowView(row: row, isLarge: false) }
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "cargo://open"))
    }

    private var emptyView: some View {
        let state = CargoEmptyState.make(.nowPlaying)
        return VStack(spacing: 6) {
            Image(systemName: state.symbol).font(.title2).foregroundStyle(.secondary)
            Text(state.title).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct RowView: View {
    let row: CargoNowPlayingWidgetSnapshot.Row
    let isLarge: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: row.isPlaying ? "play.fill" : "pause.fill")
                    .font(.caption2)
                    .foregroundStyle(.tint)
                    .widgetAccentable()
                Text(row.screenName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(row.title ?? row.screenName)
                .font(isLarge ? .headline : .subheadline.weight(.semibold))
                .lineLimit(isLarge ? 3 : 1)
            if let episode = row.episode {
                Text(episode).font(.caption).foregroundStyle(.secondary)
            }
            if let progress = row.progress {
                ProgressView(value: progress).tint(.accentColor).padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

@main
struct CargoNowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.cargo.widget.now-playing", provider: NowPlayingProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("What plays on each Cargo screen.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
