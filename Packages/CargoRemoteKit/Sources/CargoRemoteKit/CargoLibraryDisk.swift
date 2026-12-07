import Foundation

/// Used bytes of the library volume on one day.
/// `day` counts whole UTC days since 1970, so the history needs no calendar.
public struct CargoDiskSample: Codable, Equatable, Sendable {
    public var day: Int
    public var usedBytes: Int64

    public init(day: Int, usedBytes: Int64) {
        self.day = day
        self.usedBytes = usedBytes
    }
}

/// The small daily history behind the forecast.
public enum CargoDiskHistory {
    public static let capDays = 180

    public static func dayNumber(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    /// One sample per day. A second reading on the same day replaces the first.
    /// A sample that is not older than `date` is dropped, so a clock that moved
    /// back cannot leave the history out of order.
    public static func record(
        _ history: [CargoDiskSample], usedBytes: Int64, at date: Date, cap: Int = capDays
    ) -> [CargoDiskSample] {
        let today = dayNumber(date)
        var result = history.filter { $0.day < today }.sorted { $0.day < $1.day }
        result.append(CargoDiskSample(day: today, usedBytes: usedBytes))
        return Array(result.suffix(max(1, cap)))
    }
}

/// When the library volume runs full, from the recent import rate.
public struct CargoDiskForecast: Codable, Equatable, Sendable {
    public enum Outlook: String, Codable, Sendable {
        /// Too little history for a rate.
        case collecting
        /// The import rate is near zero.
        case steady
        case filling
        case full
    }

    public var outlook: Outlook
    /// Bytes added per day over the window. Deletes do not lower it.
    public var bytesPerDay: Int64
    /// Whole days until the volume is full. Nil unless `outlook` is `filling`.
    public var daysToFull: Int?

    public init(outlook: Outlook, bytesPerDay: Int64 = 0, daysToFull: Int? = nil) {
        self.outlook = outlook
        self.bytesPerDay = bytesPerDay
        self.daysToFull = daysToFull
    }

    /// A rate under this many bytes per week counts as "not filling up".
    public static let steadyBytesPerWeek: Int64 = 1_000_000_000
    public static let windowDays = 30

    public var weeksToFull: Int? {
        daysToFull.map { max(1, Int((Double($0) / 7).rounded(.up))) }
    }

    /// Pure. The rate is the sum of the day-to-day increases in used bytes
    /// inside the window, divided by the days the history spans. Falls in used
    /// bytes (deletes) add nothing.
    public static func make(
        history: [CargoDiskSample], freeBytes: Int64, now: Date, windowDays: Int = windowDays,
        steadyBytesPerWeek: Int64 = steadyBytesPerWeek
    ) -> CargoDiskForecast {
        if freeBytes <= 0 { return CargoDiskForecast(outlook: .full) }
        let today = CargoDiskHistory.dayNumber(now)
        let recent = history.filter { $0.day >= today - windowDays && $0.day <= today }.sorted { $0.day < $1.day }
        guard let first = recent.first, let last = recent.last, last.day - first.day >= 2 else {
            return CargoDiskForecast(outlook: .collecting)
        }
        var added: Int64 = 0
        for (before, after) in zip(recent, recent.dropFirst()) where after.usedBytes > before.usedBytes {
            added += after.usedBytes - before.usedBytes
        }
        let perDay = Double(added) / Double(last.day - first.day)
        guard perDay * 7 >= Double(steadyBytesPerWeek) else {
            return CargoDiskForecast(outlook: .steady, bytesPerDay: Int64(perDay))
        }
        let days = Int((Double(freeBytes) / perDay).rounded(.up))
        return CargoDiskForecast(outlook: .filling, bytesPerDay: Int64(perDay), daysToFull: max(1, days))
    }

    /// One short line for the UI. "Full in about 6 weeks".
    public var line: String {
        switch outlook {
        case .collecting: return "Collecting data for a forecast"
        case .steady: return "Not filling up"
        case .full: return "The disk is full"
        case .filling:
            guard let weeks = weeksToFull else { return "Filling up" }
            if weeks > 104 { return "Full in more than 2 years" }
            return weeks == 1 ? "Full in about 1 week" : "Full in about \(weeks) weeks"
        }
    }
}

/// What the library holds on one shelf, or in a built-in folder.
public struct CargoLibraryDiskShelf: Codable, Equatable, Identifiable, Sendable {
    public static let moviesID = "builtin.movies"
    public static let tvID = "builtin.tv"

    /// A shelf ID, or `moviesID` and `tvID` for the built-in folders.
    public let id: String
    public let name: String
    public let titles: Int
    public let bytes: Int64

    public init(id: String, name: String, titles: Int, bytes: Int64) {
        self.id = id
        self.name = name
        self.titles = titles
        self.bytes = bytes
    }
}

/// The library volume, measured at the last library scan. It holds no paths.
public struct CargoLibraryDiskSummary: Codable, Equatable, Sendable {
    public let measuredAt: Date
    public let totalBytes: Int64
    public let freeBytes: Int64
    /// Size of all library titles. Other files on the volume are not in it.
    public let libraryBytes: Int64
    public let shelves: [CargoLibraryDiskShelf]
    public let forecast: CargoDiskForecast

    public init(
        measuredAt: Date, totalBytes: Int64, freeBytes: Int64, libraryBytes: Int64,
        shelves: [CargoLibraryDiskShelf], forecast: CargoDiskForecast
    ) {
        self.measuredAt = measuredAt
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.libraryBytes = libraryBytes
        self.shelves = shelves
        self.forecast = forecast
    }

    public var usedBytes: Int64 { max(0, totalBytes - freeBytes) }
    public var usedFraction: Double { totalBytes > 0 ? min(1, Double(usedBytes) / Double(totalBytes)) : 0 }
    public var freeFraction: Double { totalBytes > 0 ? min(1, Double(max(0, freeBytes)) / Double(totalBytes)) : 0 }

    /// One library title, reduced to what the sizes need.
    public struct Title: Sendable {
        public let shelfID: String?
        public let kind: CargoRemoteLibraryKind
        public let bytes: Int64

        public init(shelfID: String?, kind: CargoRemoteLibraryKind, bytes: Int64) {
            self.shelfID = shelfID
            self.kind = kind
            self.bytes = bytes
        }
    }

    /// Size per shelf. Movies and TV Shows come first, then the shelves in list order.
    /// A title on an unknown shelf counts under its built-in folder.
    public static func shelfSizes(titles: [Title], shelves: [CargoShelf]) -> [CargoLibraryDiskShelf] {
        let known = Set(shelves.map(\.id))
        var totals: [String: (titles: Int, bytes: Int64)] = [:]
        for title in titles {
            let key: String
            if let id = title.shelfID, known.contains(id) {
                key = id
            } else {
                key = title.kind == .movie ? CargoLibraryDiskShelf.moviesID : CargoLibraryDiskShelf.tvID
            }
            let current = totals[key] ?? (0, 0)
            totals[key] = (current.titles + 1, current.bytes + max(0, title.bytes))
        }
        func entry(_ id: String, _ name: String) -> CargoLibraryDiskShelf {
            CargoLibraryDiskShelf(id: id, name: name, titles: totals[id]?.titles ?? 0, bytes: totals[id]?.bytes ?? 0)
        }
        return [entry(CargoLibraryDiskShelf.moviesID, "Movies"), entry(CargoLibraryDiskShelf.tvID, "TV Shows")]
            + shelves.map { entry($0.id, $0.name) }
    }

    public static func make(
        now: Date, totalBytes: Int64, freeBytes: Int64, titles: [Title], shelves: [CargoShelf],
        history: [CargoDiskSample]
    ) -> CargoLibraryDiskSummary {
        CargoLibraryDiskSummary(
            measuredAt: now,
            totalBytes: totalBytes,
            freeBytes: freeBytes,
            libraryBytes: titles.reduce(0) { $0 + max(0, $1.bytes) },
            shelves: shelfSizes(titles: titles, shelves: shelves),
            forecast: CargoDiskForecast.make(history: history, freeBytes: freeBytes, now: now)
        )
    }

    /// "412 GB free of 2 TB".
    public var freeLine: String { CargoDiskText.freeLine(free: freeBytes, total: totalBytes) }

    /// "1.6 TB used of 2 TB".
    public var usedLine: String { CargoDiskText.usedLine(used: usedBytes, total: totalBytes) }

    /// "400 GB free", short.
    public var freeShort: String { CargoDiskText.freeShort(freeBytes) }
}

/// When Cargo warns about disk space.
public enum CargoDiskWarning: String, Codable, Equatable, Sendable {
    case lowSpace
    case fillingSoon

    public static let freeFractionLimit = 0.10
    public static let forecastDaysLimit = 28

    public static func reason(for summary: CargoLibraryDiskSummary) -> CargoDiskWarning? {
        guard summary.totalBytes > 0 else { return nil }
        if summary.freeFraction < freeFractionLimit { return .lowSpace }
        let forecast = summary.forecast
        if forecast.outlook == .full { return .lowSpace }
        if forecast.outlook == .filling, let days = forecast.daysToFull, days < forecastDaysLimit { return .fillingSoon }
        return nil
    }

    /// Warns once per episode. The warning posts when a reason appears and
    /// the last scan had none. It re-arms when the reason goes away.
    public static func step(reason: CargoDiskWarning?, wasActive: Bool) -> (post: CargoDiskWarning?, active: Bool) {
        guard let reason else { return (nil, false) }
        return (wasActive ? nil : reason, true)
    }

    public func message(for summary: CargoLibraryDiskSummary) -> (title: String, body: String) {
        switch self {
        case .lowSpace:
            ("Library disk is almost full", "\(summary.freeLine). \(summary.forecast.line).")
        case .fillingSoon:
            ("Library disk is filling up", "\(summary.forecast.line). \(summary.freeLine).")
        }
    }
}
