import Foundation

// Reads the key frames of a file from the index that the container already
// holds: the `moov` sample tables of MP4 and the `Cues` of Matroska.
//
// `ffprobe -show_entries packet=...` finds the same key frames, but it reads
// every byte of the file. The container index is a few megabytes at most.
//
// MP4 gives the packet number of each key frame. Matroska `Cues` do not: they
// give the cluster of the key frame. `packetCount(from:to:)` counts the video
// blocks of one segment when ffmpeg is about to make it.
//
// `Cues` can list an I frame that is not a safe start, so the reader checks the
// block of each entry that becomes a segment cut. Each check is one small
// random read, and the reads run in parallel: they are the cost of the index.

/// One video keyframe.
struct CargoVODKeyframe: Codable, Equatable, Sendable {
    let pts: Double
    /// The index of the packet in file order. Nil for a Matroska `Cues` entry.
    let packet: Int?
    /// The file offset of the Matroska cluster that holds the key frame.
    var cluster: Int64? = nil
}

/// A file opened for small reads at any offset. One reader serves one thread.
private final class CargoByteReader {
    private let descriptor: Int32
    private let ownsDescriptor: Bool
    let size: Int64
    private var window: [UInt8] = []
    private var windowStart: Int64 = 0
    private static let windowLength = 4096

    init?(url: URL) {
        descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            close(descriptor)
            return nil
        }
        size = info.st_size
        ownsDescriptor = true
    }

    /// A second reader of the same file, with its own buffer. The first one
    /// must outlive it.
    init(sharing other: CargoByteReader) {
        descriptor = other.descriptor
        size = other.size
        ownsDescriptor = false
    }

    /// Readahead turns each scattered read into a large one.
    func setReadAhead(_ on: Bool) { _ = fcntl(descriptor, F_RDAHEAD, on ? 1 : 0) }

    deinit { if ownsDescriptor { close(descriptor) } }

    /// `count` bytes at `offset`. Nil past the end of the file.
    func bytes(at offset: Int64, count: Int) -> [UInt8]? {
        guard offset >= 0, count >= 0, offset <= size - Int64(count) else { return nil }
        if offset >= windowStart, offset + Int64(count) <= windowStart + Int64(window.count) {
            let start = Int(offset - windowStart)
            return Array(window[start..<(start + count)])
        }
        let length = Int(min(Int64(max(count, Self.windowLength)), size - offset))
        var buffer = [UInt8](repeating: 0, count: length)
        var done = 0
        while done < length {
            let read = buffer.withUnsafeMutableBytes { raw in
                pread(descriptor, raw.baseAddress! + done, length - done, offset + Int64(done))
            }
            guard read > 0 else { return nil }
            done += read
        }
        if length <= Self.windowLength {
            window = buffer
            windowStart = offset
        }
        return length == count ? buffer : Array(buffer[0..<count])
    }
}

private func bigEndian<Bytes: Sequence>(_ bytes: Bytes) -> UInt64 where Bytes.Element == UInt8 {
    bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
}

enum CargoContainerIndex {
    struct Result: Equatable, Sendable {
        let keyframes: [CargoVODKeyframe]
        /// All video packets of the file. Zero when the index does not say.
        let packetCount: Int
    }

    /// Nil when the container holds no index that this reads: the caller then
    /// scans the packets with ffprobe.
    ///
    /// `cuts` picks the segment starts from a list of key frame times. For
    /// Matroska the result holds only those key frames, each one checked.
    static func read(_ url: URL, cuts: ([CargoVODKeyframe]) -> [Double]) -> Result? {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v", "mov":
            guard let reader = CargoByteReader(url: url) else { return nil }
            return CargoMP4Index.read(reader)
        case "mkv", "webm":
            guard let file = CargoMatroskaFile(url: url) else { return nil }
            return file.cues(cuts: cuts)
        default:
            return nil
        }
    }

    /// The video packets from the key frame `from` up to the key frame `to`, in
    /// file order. Nil when the blocks do not match the two `Cues` entries.
    static func packetCount(in url: URL, from: CargoVODKeyframe, to: CargoVODKeyframe) -> Int? {
        CargoMatroskaFile(url: url)?.packetCount(from: from, to: to)
    }
}

// MARK: - MP4

private enum CargoMP4Index {
    /// A `moov` larger than this is not a movie index.
    private static let maximumMovieBytes = 256 << 20

    private struct Box {
        let type: String
        let body: Range<Int>
    }

    static func read(_ reader: CargoByteReader) -> CargoContainerIndex.Result? {
        var offset: Int64 = 0
        while let header = reader.bytes(at: offset, count: 8) {
            var length = Int64(bigEndian(header[0..<4]))
            var headerLength: Int64 = 8
            if length == 1 {
                guard let large = reader.bytes(at: offset + 8, count: 8) else { return nil }
                length = Int64(clamping: bigEndian(large))
                headerLength = 16
            } else if length == 0 {
                length = reader.size - offset
            }
            guard length >= headerLength, length <= reader.size - offset else { return nil }
            if String(decoding: header[4..<8], as: UTF8.self) == "moov" {
                let count = length - headerLength
                guard count <= maximumMovieBytes,
                      let movie = reader.bytes(at: offset + headerLength, count: Int(count)) else { return nil }
                return parse(movie: movie)
            }
            offset += length
        }
        return nil
    }

    private static func boxes(_ data: [UInt8], _ range: Range<Int>) -> [Box] {
        var result: [Box] = []
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            var length = Int(bigEndian(data[offset..<(offset + 4)]))
            var header = 8
            if length == 1, offset + 16 <= range.upperBound {
                length = Int(clamping: bigEndian(data[(offset + 8)..<(offset + 16)]))
                header = 16
            } else if length == 0 {
                length = range.upperBound - offset
            }
            guard length >= header, length <= range.upperBound - offset else { break }
            let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            result.append(Box(type: type, body: (offset + header)..<(offset + length)))
            offset += length
        }
        return result
    }

    private static func parse(movie data: [UInt8]) -> CargoContainerIndex.Result? {
        let top = boxes(data, 0..<data.count)
        // A fragmented movie keeps its samples outside `moov`.
        guard !top.contains(where: { $0.type == "mvex" }),
              let header = top.first(where: { $0.type == "mvhd" }) else { return nil }
        guard let movieScale = timescale(data, header) else { return nil }
        for track in top where track.type == "trak" {
            let parts = boxes(data, track.body)
            guard let media = parts.first(where: { $0.type == "mdia" }) else { continue }
            let mediaParts = boxes(data, media.body)
            guard let handler = mediaParts.first(where: { $0.type == "hdlr" }), handler.body.count >= 12,
                  String(decoding: data[(handler.body.lowerBound + 8)..<(handler.body.lowerBound + 12)], as: UTF8.self) == "vide"
            else { continue }
            // The first video track is the one that ffmpeg maps as `0:v:0`.
            guard let mediaHeader = mediaParts.first(where: { $0.type == "mdhd" }),
                  let scale = timescale(data, mediaHeader),
                  let information = mediaParts.first(where: { $0.type == "minf" }),
                  let table = boxes(data, information.body).first(where: { $0.type == "stbl" }) else { return nil }
            var shift = 0.0
            if let edits = parts.first(where: { $0.type == "edts" }),
               let list = boxes(data, edits.body).first(where: { $0.type == "elst" }) {
                guard let offset = editShift(data, list, movieScale: movieScale, mediaScale: scale) else { return nil }
                shift = offset
            }
            return samples(data, boxes(data, table.body), scale: scale, shift: shift)
        }
        return nil
    }

    /// The timescale of `mvhd` and `mdhd`, which share this layout.
    private static func timescale(_ data: [UInt8], _ box: Box) -> Double? {
        guard box.body.count >= 24 else { return nil }
        let start = box.body.lowerBound + (data[box.body.lowerBound] == 1 ? 20 : 12)
        let value = bigEndian(data[start..<(start + 4)])
        return value > 0 ? Double(value) : nil
    }

    /// Seconds to add to `dts + ctts`. Nil for an edit list with more than one
    /// media edit, which ffmpeg applies in a way this does not copy.
    private static func editShift(_ data: [UInt8], _ box: Box, movieScale: Double, mediaScale: Double) -> Double? {
        guard box.body.count >= 8 else { return nil }
        let wide = data[box.body.lowerBound] == 1
        let count = Int(bigEndian(data[(box.body.lowerBound + 4)..<(box.body.lowerBound + 8)]))
        let entry = wide ? 20 : 12
        let first = box.body.lowerBound + 8
        guard count <= (box.body.upperBound - first) / entry else { return nil }
        var empty = 0.0
        var mediaStart: Int64?
        for index in 0..<count {
            let at = first + index * entry
            let field = wide ? 8 : 4
            let duration = bigEndian(data[at..<(at + field)])
            let raw = bigEndian(data[(at + field)..<(at + field * 2)])
            let time = wide ? Int64(bitPattern: raw) : Int64(Int32(bitPattern: UInt32(raw)))
            if time == -1, mediaStart == nil {
                empty += Double(duration) / movieScale
            } else if time >= 0, mediaStart == nil {
                mediaStart = time
            } else {
                return nil
            }
        }
        return empty - Double(mediaStart ?? 0) / mediaScale
    }

    private static func samples(
        _ data: [UInt8], _ table: [Box], scale: Double, shift: Double
    ) -> CargoContainerIndex.Result? {
        /// The entries of a full box that holds a count and rows of `width` 32-bit values.
        func rows(_ type: String, width: Int) -> (count: Int, first: Int)? {
            guard let box = table.first(where: { $0.type == type }), box.body.count >= 8 else { return nil }
            let count = Int(bigEndian(data[(box.body.lowerBound + 4)..<(box.body.lowerBound + 8)]))
            let first = box.body.lowerBound + 8
            guard count <= (box.body.upperBound - first) / (width * 4) else { return nil }
            return (count, first)
        }
        func value(_ at: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        }

        guard let times = rows("stts", width: 2) else { return nil }
        // No `stss` means that every sample is a key frame.
        let sync = rows("stss", width: 1)
        let offsets = rows("ctts", width: 2)
        var keyframes: [CargoVODKeyframe] = []
        keyframes.reserveCapacity(sync?.count ?? 0)
        var sample = 0
        var dts: Int64 = 0
        var nextSync = 0
        var offsetRow = 0
        var offsetLeft = 0
        var offset: Int64 = 0
        for row in 0..<times.count {
            let count = Int(value(times.first + row * 8))
            let delta = Int64(value(times.first + row * 8 + 4))
            // A broken count must not run for minutes. This is over 100 hours of video.
            guard count <= 20_000_000 - sample else { return nil }
            for _ in 0..<count {
                if let offsets {
                    while offsetLeft == 0, offsetRow < offsets.count {
                        offsetLeft = Int(value(offsets.first + offsetRow * 8))
                        offset = Int64(Int32(bitPattern: value(offsets.first + offsetRow * 8 + 4)))
                        offsetRow += 1
                    }
                    if offsetLeft > 0 { offsetLeft -= 1 } else { offset = 0 }
                }
                var isKey = sync == nil
                if let sync, nextSync < sync.count, Int(value(sync.first + nextSync * 4)) == sample + 1 {
                    isKey = true
                    nextSync += 1
                }
                // A sample before the edit start is one that ffmpeg discards.
                if isKey, Double(dts + offset) / scale + shift >= 0 {
                    keyframes.append(CargoVODKeyframe(pts: Double(dts + offset) / scale + shift, packet: sample))
                }
                sample += 1
                dts += delta
            }
        }
        guard !keyframes.isEmpty else { return nil }
        return CargoContainerIndex.Result(keyframes: keyframes, packetCount: sample)
    }
}

// MARK: - Matroska

private struct CargoMatroskaFile: @unchecked Sendable {
    private enum ID {
        static let ebml: UInt64 = 0x1A45_DFA3
        static let segment: UInt64 = 0x1853_8067
        static let seekHead: UInt64 = 0x114D_9B74
        static let seek: UInt64 = 0x4DBB
        static let seekID: UInt64 = 0x53AB
        static let seekPosition: UInt64 = 0x53AC
        static let info: UInt64 = 0x1549_A966
        static let timestampScale: UInt64 = 0x2AD7B1
        static let tracks: UInt64 = 0x1654_AE6B
        static let trackEntry: UInt64 = 0xAE
        static let trackNumber: UInt64 = 0xD7
        static let trackType: UInt64 = 0x83
        static let codecID: UInt64 = 0x86
        static let codecPrivate: UInt64 = 0x63A2
        static let contentEncodings: UInt64 = 0x6D80
        static let cluster: UInt64 = 0x1F43_B675
        static let clusterTimestamp: UInt64 = 0xE7
        static let simpleBlock: UInt64 = 0xA3
        static let blockGroup: UInt64 = 0xA0
        static let block: UInt64 = 0xA1
        static let referenceBlock: UInt64 = 0xFB
        static let cues: UInt64 = 0x1C53_BB6B
        static let cuePoint: UInt64 = 0xBB
        static let cueTime: UInt64 = 0xB3
        static let cueTrackPositions: UInt64 = 0xB7
        static let cueTrack: UInt64 = 0xF7
        static let cueClusterPosition: UInt64 = 0xF1
        static let cueRelativePosition: UInt64 = 0xF0
        /// Elements of four bytes that end a cluster of unknown size.
        static let topLevel: Set<UInt64> = [cluster, cues, seekHead, info, tracks, 0x1254_C367, 0x1043_A770, 0x1941_A469]
    }

    private struct Element {
        let id: UInt64
        let body: Int64
        /// Nil for an element of unknown size.
        let size: Int64?
    }

    /// `Cues` or a header element larger than this is broken.
    private static let maximumHeaderBytes: Int64 = 64 << 20

    private var reader: CargoByteReader
    private let segmentStart: Int64
    private var cuesPosition: Int64?
    private var videoTrack: UInt64 = 0
    /// The video codec and the size of its NAL length field. Nil when the
    /// blocks cannot be checked for a key frame.
    private var nal: (isHEVC: Bool, lengthSize: Int)?
    /// Nanoseconds for each timestamp tick.
    private var scale: Double = 1_000_000

    init?(url: URL) {
        guard let reader = CargoByteReader(url: url) else { return nil }
        self.reader = reader
        guard let head = Self.element(reader, at: 0), head.id == ID.ebml, let headSize = head.size,
              let segment = Self.element(reader, at: head.body + headSize), segment.id == ID.segment
        else { return nil }
        segmentStart = segment.body

        // The headers come before the first cluster.
        var position = segment.body
        var seekHeads: [Int64] = []
        var infoPosition: Int64?
        var tracksPosition: Int64?
        while let element = Self.element(reader, at: position), element.id != ID.cluster, let size = element.size {
            switch element.id {
            case ID.seekHead: seekHeads.append(position)
            case ID.info: infoPosition = position
            case ID.tracks: tracksPosition = position
            case ID.cues: cuesPosition = position
            default: break
            }
            position = element.body + size
        }
        // A `SeekHead` can point at a second one near the end of the file.
        var visited: Set<Int64> = []
        while let next = seekHeads.popLast() {
            guard visited.insert(next).inserted, visited.count <= 4, let head = body(at: next, id: ID.seekHead) else { continue }
            for entry in Self.children(head) where entry.id == ID.seek {
                var target: UInt64 = 0
                var offset: Int64?
                for field in Self.children(entry.data) {
                    if field.id == ID.seekID { target = bigEndian(field.data) }
                    if field.id == ID.seekPosition { offset = Int64(clamping: bigEndian(field.data)) }
                }
                guard let offset, offset >= 0, offset < reader.size - segmentStart else { continue }
                let at = segmentStart + offset
                switch target {
                case ID.seekHead: seekHeads.append(at)
                case ID.info: infoPosition = infoPosition ?? at
                case ID.tracks: tracksPosition = tracksPosition ?? at
                case ID.cues: cuesPosition = cuesPosition ?? at
                default: break
                }
            }
        }
        if let infoPosition, let info = body(at: infoPosition, id: ID.info) {
            for field in Self.children(info) where field.id == ID.timestampScale {
                scale = Double(bigEndian(field.data))
            }
        }
        guard scale > 0, let tracksPosition, let tracks = body(at: tracksPosition, id: ID.tracks) else { return nil }
        // The first video track is the one that ffmpeg maps as `0:v:0`.
        for entry in Self.children(tracks) where entry.id == ID.trackEntry {
            var number: UInt64 = 0
            var type: UInt64 = 0
            var codec = ""
            var configuration: [UInt8] = []
            var isEncoded = false
            for field in Self.children(entry.data) {
                if field.id == ID.trackNumber { number = bigEndian(field.data) }
                if field.id == ID.trackType { type = bigEndian(field.data) }
                if field.id == ID.codecID { codec = String(decoding: field.data, as: UTF8.self) }
                if field.id == ID.codecPrivate { configuration = field.data }
                // Compressed or header-stripped frames do not start with a NAL.
                if field.id == ID.contentEncodings { isEncoded = true }
            }
            if type == 1 {
                videoTrack = number
                if !isEncoded, codec == "V_MPEG4/ISO/AVC", configuration.count > 4 {
                    nal = (false, Int(configuration[4] & 3) + 1)
                } else if !isEncoded, codec == "V_MPEGH/ISO/HEVC", configuration.count > 21 {
                    nal = (true, Int(configuration[21] & 3) + 1)
                }
                break
            }
        }
        guard videoTrack > 0 else { return nil }
    }

    /// One `Cues` entry of the video track.
    private struct Cue {
        let tick: Int64
        let cluster: Int64
        /// The position of the block in the cluster, when `Cues` says.
        let relative: Int64?
    }

    func cues(cuts: ([CargoVODKeyframe]) -> [Double]) -> CargoContainerIndex.Result? {
        guard nal != nil, let cuesPosition, let cues = body(at: cuesPosition, id: ID.cues) else { return nil }
        var entries: [Cue] = []
        for point in Self.children(cues) where point.id == ID.cuePoint {
            var time: UInt64?
            var cluster: Int64?
            var relative: Int64?
            for field in Self.children(point.data) {
                if field.id == ID.cueTime { time = bigEndian(field.data) }
                guard field.id == ID.cueTrackPositions else { continue }
                var track: UInt64 = 0
                var position: Int64?
                var within: Int64?
                for value in Self.children(field.data) {
                    if value.id == ID.cueTrack { track = bigEndian(value.data) }
                    if value.id == ID.cueClusterPosition { position = Int64(clamping: bigEndian(value.data)) }
                    if value.id == ID.cueRelativePosition { within = Int64(clamping: bigEndian(value.data)) }
                }
                if track == videoTrack, let position, position >= 0, position < reader.size - segmentStart {
                    cluster = segmentStart + position
                    relative = within
                }
            }
            if let time, let cluster {
                entries.append(Cue(tick: Int64(clamping: time), cluster: cluster, relative: relative))
            }
        }
        entries.sort { $0.tick < $1.tick }
        var candidates = entries.map {
            CargoVODKeyframe(pts: seconds($0.tick), packet: nil, cluster: $0.cluster)
        }
        let byTime = Dictionary(zip(candidates.map(\.pts), entries), uniquingKeysWith: { first, _ in first })

        // Check the chosen cuts. A cut that is not safe leaves the list, and
        // the next round picks its neighbour.
        var safe: Set<Double> = []
        reader.setReadAhead(false)
        defer { reader.setReadAhead(true) }
        while true {
            let chosen = cuts(candidates)
            let unchecked = chosen.filter { !safe.contains($0) }
            if unchecked.isEmpty {
                let picked = Set(chosen)
                let keyframes = candidates.filter { picked.contains($0.pts) }
                return keyframes.isEmpty ? nil : CargoContainerIndex.Result(keyframes: keyframes, packetCount: 0)
            }
            var unsafe: Set<Double> = []
            for (time, isSafe) in check(unchecked.compactMap { time in byTime[time].map { (time, $0) } }) {
                // An entry that leads to no block means a damaged file or a
                // wrong index. ffprobe reads past both.
                guard let isSafe else { return nil }
                if isSafe { safe.insert(time) } else { unsafe.insert(time) }
            }
            candidates.removeAll { unsafe.contains($0.pts) }
        }
    }

    /// Reads the blocks of the entries, several at a time: a drive answers more
    /// random reads each second when they queue.
    private func check(_ entries: [(Double, Cue)]) -> [(Double, Bool?)] {
        let lanes = min(Self.queueDepth, entries.count)
        guard lanes > 0 else { return [] }
        let results = CheckResults()
        let file = self
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            var own = file
            own.reader = CargoByteReader(sharing: file.reader)
            var found: [(Double, Bool?)] = []
            for index in stride(from: lane, to: entries.count, by: lanes) {
                let (time, cue) = entries[index]
                found.append((time, own.startsDecoding(cluster: cue.cluster, relative: cue.relative, tick: cue.tick)))
            }
            results.add(found)
        }
        return results.all
    }

    private static let queueDepth = 8

    private final class CheckResults: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [(Double, Bool?)] = []
        func add(_ found: [(Double, Bool?)]) { lock.withLock { values += found } }
        var all: [(Double, Bool?)] { lock.withLock { values } }
    }

    /// True when a decoder can start at the block of one `Cues` entry: an
    /// IDR or recovery point (H.264), or a random access picture (HEVC). Nil
    /// when the block is not there or not readable.
    private func startsDecoding(cluster position: Int64, relative: Int64?, tick target: Int64) -> Bool? {
        guard let cluster = Self.element(reader, at: position), cluster.id == ID.cluster else { return nil }
        let end = cluster.size.map { cluster.body + $0 } ?? reader.size
        /// The frame of a video block at `offset`, with its time from the cluster.
        func frame(at offset: Int64) -> (start: Int64, end: Int64, relative: Int64)? {
            guard var element = Self.element(reader, at: offset), var size = element.size else { return nil }
            if element.id == ID.blockGroup {
                var part = element.body
                let groupEnd = element.body + size
                while part < groupEnd, let item = Self.element(reader, at: part), let length = item.size {
                    if item.id == ID.block { break }
                    part = item.body + length
                }
                guard let item = Self.element(reader, at: part), item.id == ID.block, let length = item.size else { return nil }
                element = item
                size = length
            } else if element.id != ID.simpleBlock {
                return nil
            }
            guard let header = blockHeader(at: element.body), header.track == videoTrack, header.frames == 1
            else { return nil }
            return (element.body + header.length, element.body + size, header.relative)
        }
        if let relative {
            guard let block = frame(at: cluster.body + relative) else { return nil }
            return startsDecoding(from: block.start, to: block.end)
        }
        // No position in the cluster: walk it. The block has the time of the entry.
        var time: Int64 = 0
        var child = cluster.body
        while child < end, let element = Self.element(reader, at: child), let size = element.size {
            if element.id == ID.clusterTimestamp, size <= 8,
               let bytes = reader.bytes(at: element.body, count: Int(size)) {
                time = Int64(clamping: bigEndian(bytes))
            } else if let block = frame(at: child), time + block.relative == target {
                return startsDecoding(from: block.start, to: block.end)
            }
            child = element.body + size
        }
        return nil
    }

    /// Reads the NAL units of one frame up to its first slice.
    private func startsDecoding(from start: Int64, to end: Int64) -> Bool? {
        guard let nal else { return nil }
        var offset = start
        while offset + Int64(nal.lengthSize) < end {
            guard let head = reader.bytes(at: offset, count: nal.lengthSize + 1) else { return nil }
            let length = Int64(bigEndian(head[0..<nal.lengthSize]))
            let first = head[nal.lengthSize]
            let body = offset + Int64(nal.lengthSize)
            guard length > 0, length <= end - body else { return nil }
            if nal.isHEVC {
                let type = (first >> 1) & 0x3F
                if type < 32 { return (16...23).contains(type) }
            } else {
                switch first & 0x1F {
                case 5: return true
                case 1...4: return false
                case 6:
                    if length <= 65_536, let message = reader.bytes(at: body + 1, count: Int(length - 1)),
                       Self.hasRecoveryPoint(message) { return true }
                default: break
                }
            }
            offset = body + length
        }
        return nil
    }

    /// True when an H.264 SEI unit holds a recovery point message (type 6).
    private static func hasRecoveryPoint(_ sei: [UInt8]) -> Bool {
        var offset = 0
        func number() -> Int? {
            var value = 0
            while offset < sei.count {
                let byte = sei[offset]
                offset += 1
                value += Int(byte)
                if byte != 0xFF { return value }
            }
            return nil
        }
        // The last byte holds only the stop bit.
        while offset < sei.count - 1, let type = number(), let size = number() {
            if type == 6 { return true }
            offset += size
        }
        return false
    }

    func packetCount(from: CargoVODKeyframe, to: CargoVODKeyframe) -> Int? {
        guard var position = from.cluster, let last = to.cluster else { return nil }
        let startTick = tick(from.pts)
        let endTick = tick(to.pts)
        var count = 0
        var counting = false
        while let cluster = Self.element(reader, at: position) {
            guard cluster.id == ID.cluster else {
                // `Cues`, `Tags` or `Void` between clusters.
                guard let size = cluster.size, position < last else { return nil }
                position = cluster.body + size
                continue
            }
            let end = cluster.size.map { cluster.body + $0 }
            var time: Int64 = 0
            var child = cluster.body
            while child < (end ?? reader.size), let element = Self.element(reader, at: child) {
                if end == nil, ID.topLevel.contains(element.id) { break }
                guard let size = element.size else { return nil }
                var block: (frames: Int, tick: Int64, isKey: Bool)?
                switch element.id {
                case ID.clusterTimestamp:
                    guard size <= 8, let bytes = reader.bytes(at: element.body, count: Int(size)) else { return nil }
                    time = Int64(clamping: bigEndian(bytes))
                case ID.simpleBlock:
                    if let header = blockHeader(at: element.body), header.track == videoTrack {
                        block = (header.frames, time + header.relative, header.flags & 0x80 != 0)
                    }
                case ID.blockGroup:
                    var found: BlockHeader?
                    var referenced = false
                    var part = element.body
                    while part < element.body + size, let item = Self.element(reader, at: part), let length = item.size {
                        if item.id == ID.block { found = blockHeader(at: item.body) }
                        if item.id == ID.referenceBlock { referenced = true }
                        part = item.body + length
                    }
                    if let found, found.track == videoTrack {
                        block = (found.frames, time + found.relative, !referenced)
                    }
                default:
                    break
                }
                if let block {
                    if !counting, block.isKey, block.tick == startTick { counting = true }
                    else if counting, block.isKey, block.tick == endTick { return count }
                    if counting { count += block.frames }
                }
                child = element.body + size
            }
            // The end key frame is in the cluster that its cue names.
            guard position < last else { return nil }
            position = end ?? child
        }
        return nil
    }

    private struct BlockHeader {
        let track: UInt64
        let relative: Int64
        let flags: UInt8
        let frames: Int
        /// Bytes before the frame data.
        let length: Int64
    }

    private func blockHeader(at offset: Int64) -> BlockHeader? {
        guard let track = Self.number(reader, at: offset, keepsMarker: false),
              let rest = reader.bytes(at: offset + Int64(track.length), count: 3) else { return nil }
        var frames = 1
        if rest[2] & 0x06 != 0 {
            guard let lace = reader.bytes(at: offset + Int64(track.length) + 3, count: 1) else { return nil }
            frames += Int(lace[0])
        }
        let relative = Int16(bitPattern: UInt16(rest[0]) << 8 | UInt16(rest[1]))
        return BlockHeader(
            track: track.value, relative: Int64(relative), flags: rest[2], frames: frames,
            length: Int64(track.length) + 3
        )
    }

    private func seconds(_ tick: Int64) -> Double { Double(tick) * scale / 1_000_000_000 }
    private func tick(_ seconds: Double) -> Int64 { Int64((seconds * 1_000_000_000 / scale).rounded()) }

    /// The body of the element at `position`, when it has this ID.
    private func body(at position: Int64, id: UInt64) -> [UInt8]? {
        guard let element = Self.element(reader, at: position), element.id == id,
              let size = element.size, size <= Self.maximumHeaderBytes else { return nil }
        return reader.bytes(at: element.body, count: Int(size))
    }

    /// An EBML variable-size integer. IDs keep the length marker, sizes do not.
    private static func number(_ reader: CargoByteReader, at offset: Int64, keepsMarker: Bool) -> (value: UInt64, length: Int, unknown: Bool)? {
        guard let first = reader.bytes(at: offset, count: 1)?.first, first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard let bytes = reader.bytes(at: offset, count: length) else { return nil }
        var value = bigEndian(bytes)
        let marker = UInt64(1) << (7 * length)
        if !keepsMarker { value &= ~marker }
        return (value, length, !keepsMarker && value == marker - 1)
    }

    private static func element(_ reader: CargoByteReader, at offset: Int64) -> Element? {
        guard let id = number(reader, at: offset, keepsMarker: true), id.length <= 4,
              let size = number(reader, at: offset + Int64(id.length), keepsMarker: false) else { return nil }
        let body = offset + Int64(id.length + size.length)
        if size.unknown { return Element(id: id.value, body: body, size: nil) }
        guard size.value <= UInt64(max(0, reader.size - body)) else { return nil }
        return Element(id: id.value, body: body, size: Int64(size.value))
    }

    /// The elements inside a header element that is in memory.
    private static func children(_ data: [UInt8]) -> [(id: UInt64, data: [UInt8])] {
        var result: [(id: UInt64, data: [UInt8])] = []
        var offset = 0
        func number(keepsMarker: Bool) -> UInt64? {
            guard offset < data.count, data[offset] != 0 else { return nil }
            let length = data[offset].leadingZeroBitCount + 1
            guard offset + length <= data.count else { return nil }
            var value = bigEndian(data[offset..<(offset + length)])
            if !keepsMarker { value &= ~(UInt64(1) << (7 * length)) }
            offset += length
            return value
        }
        while let id = number(keepsMarker: true), let size = number(keepsMarker: false),
              size <= UInt64(data.count - offset) {
            result.append((id, Array(data[offset..<(offset + Int(size))])))
            offset += Int(size)
        }
        return result
    }
}
