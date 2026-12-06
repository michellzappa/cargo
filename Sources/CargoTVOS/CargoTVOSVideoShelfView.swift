import CargoRemoteKit
import SwiftUI

/// The Library channel page of a video shelf: the videos of one channel (or folder) on one shelf.
struct CargoTVOSVideoChannelRoute: Hashable {
    let shelfID: String?
    let channel: String
}

/// The videos of a video shelf. `CargoVideoShelfLayout` (CargoRemoteKit) decides the sections: one grid for a
/// small shelf, else Continue Watching, New, a row per channel, Other Channels and All Videos. This view only
/// draws them. Rows and grids are lazy, and each row remembers its last focused video.
struct CargoTVOSVideoShelf: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let items: [CargoRemoteLibraryItem]
    @AppStorage("videoShelfSort") private var sortValue = CargoVideoShelfSort.newest.rawValue

    var body: some View {
        let sort = CargoVideoShelfSort(stored: sortValue)
        let describe = model.snapshot?.videoShelfDescriber()
        let sections = CargoVideoShelfLayout.sections(items, sort: sort) { item in
            describe?(item) ?? CargoVideoShelfVideo(id: item.id, title: item.title, channel: item.channel, addedAt: item.addedAt)
        }
        let shelfID = items.first?.shelfID
        VStack(alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
            ForEach(sections) { section in
                if section.isRow {
                    row(section, shelfID: shelfID, describe: describe)
                } else {
                    VStack(alignment: .leading, spacing: 28) {
                        HStack(spacing: 40) {
                            if let title = section.title { Text(title).font(.cargoSection) }
                            Spacer()
                            CargoTVOSVideoSortPicker(value: $sortValue)
                        }
                        .focusSection()
                        CargoTVOSVideoGrid(items: section.items, describe: describe)
                    }
                }
            }
        }
    }

    private func row(
        _ section: CargoVideoShelfSection<CargoRemoteLibraryItem>, shelfID: String?,
        describe: ((CargoRemoteLibraryItem) -> CargoVideoShelfVideo)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            if let channel = section.channel {
                // The row header opens the channel: See All.
                NavigationLink(value: CargoTVOSVideoChannelRoute(shelfID: shelfID, channel: channel)) {
                    HStack(spacing: 16) {
                        Text(channel).font(.cargoSection)
                        Text("See All \(section.totalCount)")
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(channel), see all \(CargoVideoShelfLayout.countText(section.totalCount))")
            } else if let title = section.title {
                Text(title).font(.cargoSection)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CargoTVOSTheme.itemSpacing) {
                    ForEach(section.items) { item in
                        CargoTVOSVideoCard(item: item, video: describe?(item))
                    }
                }
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .cargoFocusMemory(firstID: section.items.first?.id)
        }
        .focusSection()
    }
}

/// Newest, Oldest, Unwatched, Longest. The choice stays on this Apple TV.
struct CargoTVOSVideoSortPicker: View {
    @Binding var value: String

    var body: some View {
        Picker("Sort By", selection: $value) {
            ForEach(CargoVideoShelfSort.allCases) { Text($0.label).tag($0.rawValue) }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 760)
    }
}

/// A lazy grid of 16:9 video cards. The grid remembers its last focused video.
struct CargoTVOSVideoGrid: View {
    let items: [CargoRemoteLibraryItem]
    let describe: ((CargoRemoteLibraryItem) -> CargoVideoShelfVideo)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: CargoTVOSTheme.itemSpacing, alignment: .top),
            count: CargoTVOSTheme.columns(.card, for: typeSize)
        )
        if items.isEmpty {
            Text("No videos.").font(.cargoMetadata).foregroundStyle(.secondary)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: CargoTVOSTheme.rowSpacing) {
                ForEach(items) { item in
                    CargoTVOSVideoCard(item: item, video: describe?(item))
                }
            }
            .focusSection()
            .cargoFocusMemory(firstID: items.first?.id)
        }
    }
}

/// The Library channel page: the channel name and its video count, Follow for a YouTube channel, a link to
/// the YouTube channel page, the sort bar and a grid of the downloaded videos.
struct CargoTVOSVideoChannelPage: View {
    @Environment(CargoTVOSClientModel.self) private var model
    let route: CargoTVOSVideoChannelRoute
    @AppStorage("videoShelfSort") private var sortValue = CargoVideoShelfSort.newest.rawValue

    private var shelfVideos: [CargoRemoteLibraryItem] {
        model.libraryItems.filter { $0.kind == .video && $0.shelfID == route.shelfID }
    }

    var body: some View {
        let describe = model.snapshot?.videoShelfDescriber()
        let all = shelfVideos.filter { $0.channel == route.channel }
        let videos = CargoVideoShelfLayout.videos(
            shelfVideos, inChannel: route.channel, sort: CargoVideoShelfSort(stored: sortValue)
        ) { item in
            describe?(item) ?? CargoVideoShelfVideo(id: item.id, title: item.title, channel: item.channel, addedAt: item.addedAt)
        }
        let channelID = all.lazy.compactMap(\.channelID).first
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                HStack(alignment: .center, spacing: 32) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(route.channel).font(.cargoHero).lineLimit(2)
                        Text(CargoVideoShelfLayout.countText(all.count))
                            .font(.cargoMetadata)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let channelID, model.isYouTubeReady {
                        let following = model.snapshot?.isFollowingYouTube(channelID: channelID) == true
                        Button(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus") {
                            Task { await model.setYouTubeFollow(channelID: channelID, follow: !following) }
                        }
                        .cargoSecondaryButtonStyle()
                        NavigationLink(value: CargoTVOSYouTubeChannelRoute(channel: channelID)) {
                            Label("All Uploads", systemImage: "person.crop.circle")
                        }
                        .cargoSecondaryButtonStyle()
                    }
                }
                .focusSection()
                HStack {
                    Text("Downloaded").font(.cargoSection)
                    Spacer()
                    CargoTVOSVideoSortPicker(value: $sortValue)
                }
                .focusSection()
                CargoTVOSVideoGrid(items: videos, describe: describe)
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .cargoScreenBackground()
    }
}
