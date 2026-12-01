import Foundation

/// Renders the self-contained dark-mode cinema web player and status pages for Cargo Theater.
///
/// Design goals:
/// - Always dark mode (`color-scheme: dark`, deep obsidian cinema canvas).
/// - Minimal tracking: no cookies, no analytics, no localStorage fingerprinting.
/// - Works for both single files (movies) and multi-file folders/series with season/episode navigation.
/// - Displays compact TMDB poster and metadata (year, rating, short overview) when available.
/// - Native HTML5 playback with Safari HLS and on-demand hls.js for MKV/HLS streams.
/// - Built-in subtitles (sidecar + embedded), live timing nudge, size toggle, and drag-and-drop `.srt`/`.vtt`.
enum TheaterWebPlayer {
    struct PageContext: Sendable {
        let token: String
        let publicOrigin: String?
        let title: String
        let subtitle: String?
        let year: Int?
        let overview: String?
        let rating: Double?
        let posterURL: String?
        let activeItem: TheaterPlayableItem
        let allItems: [TheaterPlayableItem]
        let fileSizeBytes: Int64
        let durationSeconds: Double?
        let resolutionLabel: String?
        let useHLS: Bool
        let directPlayWarning: String?
        let allowDownload: Bool
        let expiresAt: Date?
        let remainingViews: Int?
        let maxFullViews: Int?
        let subtitles: [TheaterSubtitleTrack]
    }

    static func renderPlayerPage(_ context: PageContext) -> String {
        let safeTitle = escapeHTML(context.title)
        let isCollection = context.allItems.count > 1
        let itemIndex = context.activeItem.index
        let itemQuery = isCollection ? "?item=\(itemIndex)" : ""

        let episodeHeading: String?
        if isCollection {
            if let code = context.activeItem.episodeCode {
                episodeHeading = "\(code) · \(context.activeItem.title)"
            } else {
                episodeHeading = context.activeItem.title
            }
        } else {
            episodeHeading = context.subtitle
        }
        let safeSubtitle = episodeHeading.map(escapeHTML)
        let sizeText = formatRoundedSize(context.fileSizeBytes)

        var metaParts: [String] = []
        if let year = context.year { metaParts.append(String(year)) }
        if let rating = context.rating, rating > 0 { metaParts.append(String(format: "%.1f ★", rating)) }
        if let res = context.resolutionLabel { metaParts.append(res) }
        metaParts.append(sizeText)
        if let duration = context.durationSeconds, duration > 0 {
            metaParts.append(formatDuration(duration))
        }
        if let expiresAt = context.expiresAt {
            let days = max(1, Int(ceil(expiresAt.timeIntervalSinceNow / 86_400)))
            metaParts.append(days == 1 ? "Expires in 1 day" : "Expires in \(days) days")
        }
        if let remaining = context.remainingViews, let maxViews = context.maxFullViews {
            let label = isCollection ? "passes" : "views"
            metaParts.append("\(remaining) of \(maxViews) \(label) left")
        }
        let metaLine = escapeHTML(metaParts.joined(separator: " · "))

        let posterGlowStyle: String
        if let poster = context.posterURL, !poster.isEmpty {
            posterGlowStyle = "background-image: url('\(escapeHTML(poster))');"
        } else {
            posterGlowStyle = ""
        }

        let trackElements = context.subtitles.enumerated().map { index, track -> String in
            let defaultAttr = index == 0 ? " default" : ""
            return """
            <track kind="subtitles" src="/watch/\(context.token)/subtitles/\(escapeHTML(track.id)).vtt\(itemQuery)" srclang="\(escapeHTML(track.language))" label="\(escapeHTML(track.label))"\(defaultAttr)>
            """
        }.joined(separator: "\n        ")

        let subtitleButtons = context.subtitles.enumerated().map { index, track -> String in
            let activeClass = index == 0 ? " active" : ""
            return """
            <button type="button" class="pill sub-choice\(activeClass)" data-track-index="\(index)">\(escapeHTML(track.label))</button>
            """
        }.joined(separator: "\n          ")

        let nextItem: TheaterPlayableItem? = (itemIndex + 1 < context.allItems.count) ? context.allItems[itemIndex + 1] : nil
        let nextButtonHTML: String
        if let nextItem {
            let nextLabel = nextItem.episodeCode.map { "Next · \($0)" } ?? "Next File"
            nextButtonHTML = """
            <a class="btn btn-ghost" href="/watch/\(context.token)?item=\(nextItem.index)">\(escapeHTML(nextLabel)) →</a>
            """
        } else {
            nextButtonHTML = ""
        }

        let downloadSection: String
        if context.allowDownload {
            let subDownloads = context.subtitles.filter { $0.source == .sidecar }.map { track -> String in
                """
                <a class="btn btn-ghost" href="/watch/\(context.token)/subtitles/\(escapeHTML(track.id))/download\(itemQuery)">Download \(escapeHTML(track.label)) (.\(escapeHTML(track.originalExtension)))</a>
                """
            }.joined(separator: "\n          ")
            downloadSection = """
            <div class="download-group">
              \(nextButtonHTML)
              <a class="btn btn-primary" href="/watch/\(context.token)/download\(itemQuery)" download="\(escapeHTML(context.activeItem.fileName))">
                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/></svg>
                Download (\(escapeHTML(sizeText)))
              </a>
              \(subDownloads)
            </div>
            """
        } else if !nextButtonHTML.isEmpty {
            downloadSection = """
            <div class="download-group">\(nextButtonHTML)</div>
            """
        } else {
            downloadSection = ""
        }

        let warningBanner: String
        if let warning = context.directPlayWarning {
            warningBanner = """
            <div class="banner">\(escapeHTML(warning))</div>
            """
        } else {
            warningBanner = ""
        }

        let playlistSection = renderPlaylistSection(context: context)
        let metadataCard = renderMetadataCard(context: context)

        let nextURLValue = nextItem.map { "/watch/\(escapeJS(context.token))?item=\($0.index)" } ?? ""
        let configJSON = """
        {"token":"\(escapeJS(context.token))","itemIndex":\(itemIndex),"useHLS":\(context.useHLS ? "true" : "false"),"hlsURL":"/watch/\(escapeJS(context.token))/hls/\(itemIndex)/playlist.m3u8","streamURL":"/watch/\(escapeJS(context.token))/stream\(itemQuery)","beaconURL":"/watch/\(escapeJS(context.token))/beacon","nextURL":"\(nextURLValue)"}
        """

        let hlsScriptTag = context.useHLS
            ? #"<script src="https://cdn.jsdelivr.net/npm/hls.js@1.5.18/dist/hls.min.js" crossorigin="anonymous" referrerpolicy="no-referrer"></script>"#
            : ""

        let eyebrowText = isCollection
            ? "Private Screening · \(context.allItems.count) Files"
            : "Private Screening"

        let ogMetaTags = renderOpenGraphTags(context: context, isCollection: isCollection, metaLine: metaParts.joined(separator: " · "))

        return """
        <!doctype html>
        <html lang="en" class="dark">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta name="color-scheme" content="dark">
          <meta name="theme-color" content="#08090c">
          <meta name="robots" content="noindex, nofollow, noarchive">
          <meta name="referrer" content="no-referrer">
          <title>\(safeTitle) · Theater</title>
          \(ogMetaTags)
          <style>
            :root {
              color-scheme: dark;
              --bg: #08090c;
              --surface: rgba(20, 22, 28, 0.88);
              --surface-2: rgba(34, 37, 46, 0.78);
              --border: rgba(255, 255, 255, 0.09);
              --text: #f4f4f6;
              --muted: #9ea2b0;
              --accent: #f5b942;
              --accent-ink: #121216;
              --cue-size: 1.25rem;
            }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              min-height: 100%;
              background: var(--bg);
              color: var(--text);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", system-ui, sans-serif;
              -webkit-font-smoothing: antialiased;
            }
            .backdrop {
              position: fixed;
              inset: -40px;
              background-size: cover;
              background-position: center;
              filter: blur(68px) saturate(1.2);
              opacity: 0.22;
              pointer-events: none;
              z-index: 0;
            }
            .vignette {
              position: fixed;
              inset: 0;
              background: radial-gradient(circle at 50% 22%, rgba(8,9,12,0.38), rgba(8,9,12,0.97) 75%);
              pointer-events: none;
              z-index: 0;
            }
            .shell {
              position: relative;
              z-index: 1;
              max-width: 1180px;
              margin: 0 auto;
              padding: 28px 24px 56px;
              display: flex;
              flex-direction: column;
              gap: 18px;
            }
            .topbar {
              display: flex;
              align-items: flex-end;
              justify-content: space-between;
              gap: 16px;
              flex-wrap: wrap;
            }
            .eyebrow {
              font-size: 11px;
              letter-spacing: 0.14em;
              text-transform: uppercase;
              color: var(--accent);
              font-weight: 600;
              margin-bottom: 6px;
            }
            h1 {
              margin: 0;
              font-size: clamp(22px, 3vw, 32px);
              font-weight: 650;
              letter-spacing: -0.02em;
              line-height: 1.15;
            }
            .subline {
              margin-top: 4px;
              color: var(--muted);
              font-size: 14px;
            }
            .meta {
              color: var(--muted);
              font-size: 13px;
              white-space: nowrap;
            }
            .stage {
              position: relative;
              width: 100%;
              aspect-ratio: 16 / 9;
              background: #000;
              border-radius: 14px;
              overflow: hidden;
              border: 1px solid var(--border);
              box-shadow: 0 28px 80px rgba(0, 0, 0, 0.78);
            }
            .stage.drag-over {
              outline: 2px dashed var(--accent);
              outline-offset: 4px;
            }
            video {
              width: 100%;
              height: 100%;
              display: block;
              background: #000;
            }
            video::cue {
              font-size: var(--cue-size);
              line-height: 1.35;
              color: #fff;
              background: rgba(0, 0, 0, 0.72);
              text-shadow: 0 1px 3px rgba(0, 0, 0, 0.9);
            }
            .loading-overlay {
              position: absolute;
              inset: 0;
              display: flex;
              flex-direction: column;
              align-items: center;
              justify-content: center;
              gap: 12px;
              background: rgba(8, 9, 12, 0.74);
              backdrop-filter: blur(8px);
              transition: opacity 0.25s ease;
              pointer-events: none;
              opacity: 0;
            }
            .loading-overlay.visible {
              opacity: 1;
            }
            .spinner {
              width: 34px;
              height: 34px;
              border-radius: 50%;
              border: 3px solid rgba(255, 255, 255, 0.18);
              border-top-color: var(--accent);
              animation: spin 0.8s linear infinite;
            }
            @keyframes spin { to { transform: rotate(360deg); } }
            .controls-bar, .panel {
              padding: 14px 16px;
              border-radius: 12px;
              background: var(--surface);
              border: 1px solid var(--border);
              backdrop-filter: blur(18px);
            }
            .controls-bar {
              display: flex;
              align-items: center;
              justify-content: space-between;
              gap: 16px;
              flex-wrap: wrap;
            }
            .sub-controls {
              display: flex;
              align-items: center;
              gap: 8px;
              flex-wrap: wrap;
            }
            .label {
              font-size: 12px;
              font-weight: 600;
              color: var(--muted);
              margin-right: 4px;
            }
            .pill, .btn {
              appearance: none;
              border: 1px solid var(--border);
              background: var(--surface-2);
              color: var(--text);
              border-radius: 999px;
              padding: 7px 13px;
              font-size: 13px;
              font-weight: 500;
              cursor: pointer;
              text-decoration: none;
              display: inline-flex;
              align-items: center;
              gap: 7px;
              transition: background 0.15s ease, border-color 0.15s ease;
            }
            .pill:hover, .btn:hover {
              background: rgba(255, 255, 255, 0.12);
              border-color: rgba(255, 255, 255, 0.2);
            }
            .pill.active {
              background: rgba(245, 185, 66, 0.18);
              border-color: rgba(245, 185, 66, 0.55);
              color: var(--accent);
            }
            .btn-primary {
              background: var(--accent);
              border-color: var(--accent);
              color: var(--accent-ink);
              font-weight: 600;
            }
            .btn-primary:hover {
              background: #ffc75a;
              border-color: #ffc75a;
            }
            .btn-ghost {
              background: transparent;
            }
            .download-group {
              display: flex;
              align-items: center;
              gap: 8px;
              flex-wrap: wrap;
            }
            .divider {
              width: 1px;
              height: 20px;
              background: var(--border);
              margin: 0 2px;
            }
            .banner {
              padding: 12px 14px;
              border-radius: 10px;
              background: rgba(245, 185, 66, 0.12);
              border: 1px solid rgba(245, 185, 66, 0.32);
              color: #f9d98c;
              font-size: 13px;
            }
            .playlist-header {
              display: flex;
              align-items: center;
              justify-content: space-between;
              gap: 12px;
              flex-wrap: wrap;
              margin-bottom: 12px;
            }
            .playlist-title {
              font-size: 13px;
              font-weight: 650;
              letter-spacing: 0.04em;
              text-transform: uppercase;
              color: var(--muted);
            }
            .season-tabs {
              display: flex;
              gap: 6px;
              flex-wrap: wrap;
            }
            .episode-grid {
              display: grid;
              grid-template-columns: repeat(auto-fill, minmax(230px, 1fr));
              gap: 8px;
            }
            .episode-item {
              display: flex;
              align-items: center;
              justify-content: space-between;
              gap: 10px;
              padding: 10px 12px;
              border-radius: 10px;
              border: 1px solid var(--border);
              background: rgba(255, 255, 255, 0.03);
              color: var(--text);
              text-decoration: none;
              font-size: 13px;
              transition: background 0.15s ease, border-color 0.15s ease;
            }
            .episode-item:hover {
              background: rgba(255, 255, 255, 0.08);
              border-color: rgba(255, 255, 255, 0.18);
            }
            .episode-item.active {
              background: rgba(245, 185, 66, 0.14);
              border-color: rgba(245, 185, 66, 0.55);
            }
            .episode-item.hidden {
              display: none;
            }
            .ep-main {
              min-width: 0;
              display: flex;
              flex-direction: column;
              gap: 2px;
            }
            .ep-code {
              font-size: 11px;
              font-weight: 650;
              color: var(--accent);
              letter-spacing: 0.05em;
            }
            .ep-name {
              white-space: nowrap;
              overflow: hidden;
              text-overflow: ellipsis;
              font-weight: 500;
            }
            .ep-size {
              font-size: 11px;
              color: var(--muted);
              white-space: nowrap;
            }
            .meta-card {
              display: flex;
              align-items: flex-start;
              gap: 16px;
            }
            .meta-poster {
              width: 82px;
              height: 123px;
              border-radius: 8px;
              object-fit: cover;
              border: 1px solid var(--border);
              flex-shrink: 0;
              background: rgba(255, 255, 255, 0.04);
            }
            .meta-body {
              display: flex;
              flex-direction: column;
              gap: 6px;
              min-width: 0;
            }
            .meta-heading {
              font-size: 15px;
              font-weight: 600;
            }
            .meta-overview {
              margin: 0;
              color: var(--muted);
              font-size: 13.5px;
              line-height: 1.55;
            }
            .footer-note {
              display: flex;
              justify-content: space-between;
              gap: 12px;
              flex-wrap: wrap;
              color: var(--muted);
              font-size: 12px;
              opacity: 0.78;
            }
            .offset-readout {
              font-variant-numeric: tabular-nums;
              font-size: 12px;
              color: var(--muted);
              min-width: 44px;
              text-align: center;
            }
            input[type="file"] { display: none; }
            @media (max-width: 720px) {
              .shell { padding: 18px 14px 36px; }
              .meta { white-space: normal; }
              .meta-poster { width: 64px; height: 96px; }
            }
          </style>
          \(hlsScriptTag)
        </head>
        <body>
          <div class="backdrop" style="\(posterGlowStyle)"></div>
          <div class="vignette"></div>
          <main class="shell">
            <header class="topbar">
              <div>
                <div class="eyebrow">\(eyebrowText)</div>
                <h1>\(safeTitle)</h1>
                \(safeSubtitle.map { "<div class=\"subline\">\($0)</div>" } ?? "")
              </div>
              <div class="meta">\(metaLine)</div>
            </header>

            \(warningBanner)

            <section class="stage" id="stage">
              <video id="player" controls playsinline preload="metadata" crossorigin="anonymous">
                \(trackElements)
              </video>
              <div class="loading-overlay" id="loading">
                <div class="spinner"></div>
                <div id="loadingText">Preparing stream…</div>
              </div>
            </section>

            <section class="controls-bar">
              <div class="sub-controls" id="subControls">
                <span class="label">Subtitles</span>
                <button type="button" class="pill sub-choice\(context.subtitles.isEmpty ? " active" : "")" data-track-index="-1">Off</button>
                \(subtitleButtons)
                <label class="pill" for="subUpload">+ Add .srt / .vtt</label>
                <input id="subUpload" type="file" accept=".srt,.vtt,text/vtt,application/x-subrip">
                <span class="divider"></span>
                <button type="button" class="pill" id="subSlower" title="Delay subtitles by 0.5s (-0.5s)">-0.5s</button>
                <span class="offset-readout" id="subOffset">0.0s</span>
                <button type="button" class="pill" id="subFaster" title="Advance subtitles by 0.5s (+0.5s)">+0.5s</button>
                <button type="button" class="pill" id="subSize" title="Cycle subtitle text size">Size: M</button>
              </div>
              \(downloadSection)
            </section>

            \(playlistSection)
            \(metadataCard)

            <footer class="footer-note">
              <span>Shortcuts: Space play/pause · F fullscreen · C captions · ←/→ seek · Drop an .srt file onto the player</span>
              <span id="statusText">Private link · minimal tracking</span>
            </footer>
          </main>

          <script>
          (() => {
            const cfg = \(configJSON);
            const video = document.getElementById('player');
            const stage = document.getElementById('stage');
            const loading = document.getElementById('loading');
            const loadingText = document.getElementById('loadingText');
            const statusText = document.getElementById('statusText');
            const subControls = document.getElementById('subControls');
            const subUpload = document.getElementById('subUpload');
            const subOffsetEl = document.getElementById('subOffset');
            const subSizeBtn = document.getElementById('subSize');

            const sessionID = (crypto.randomUUID ? crypto.randomUUID() : String(Math.random()).slice(2) + Date.now());

            function showLoading(text) {
              loadingText.textContent = text || 'Preparing stream…';
              loading.classList.add('visible');
            }
            function hideLoading() {
              loading.classList.remove('visible');
            }

            function startPlayback() {
              if (!cfg.useHLS) {
                video.src = cfg.streamURL;
                return;
              }
              showLoading('Preparing stream…');
              if (video.canPlayType('application/vnd.apple.mpegurl')) {
                video.src = cfg.hlsURL;
              } else if (window.Hls && window.Hls.isSupported()) {
                const hls = new Hls({ maxBufferLength: 120, maxMaxBufferLength: 240, maxBufferSize: 150 * 1000 * 1000, backBufferLength: 30, startFragPrefetch: true, fragLoadPolicy: { default: { maxTimeToFirstByteMs: 20000, maxLoadTimeMs: 120000, timeoutRetry: { maxNumRetry: 6, retryDelayMs: 500, maxRetryDelayMs: 4000 }, errorRetry: { maxNumRetry: 6, retryDelayMs: 500, maxRetryDelayMs: 4000 } } } });
                hls.loadSource(cfg.hlsURL);
                hls.attachMedia(video);
                hls.on(Hls.Events.MANIFEST_PARSED, () => hideLoading());
                hls.on(Hls.Events.ERROR, (_, data) => {
                  if (data.fatal) {
                    statusText.textContent = 'Stream error: try refreshing or downloading the file.';
                    hideLoading();
                  }
                });
              } else {
                video.src = cfg.streamURL;
                statusText.textContent = 'Browser lacks HLS support; attempting direct playback.';
              }
            }

            video.addEventListener('loadedmetadata', hideLoading);
            video.addEventListener('canplay', hideLoading);
            video.addEventListener('waiting', () => showLoading('Buffering…'));
            video.addEventListener('playing', hideLoading);

            // Full-view beacon: fires once per session when >= 80% of the item has been watched.
            let watchedSeconds = 0;
            let lastTime = null;
            let viewReported = false;

            function maybeReportFullView() {
              if (viewReported) return;
              const duration = video.duration;
              if (!duration || !isFinite(duration) || duration <= 0) return;
              const ratio = watchedSeconds / duration;
              const nearEnd = video.currentTime / duration >= 0.85 && watchedSeconds >= Math.min(60, duration * 0.5);
              if (ratio >= 0.80 || nearEnd) {
                viewReported = true;
                const payload = JSON.stringify({ event: 'complete', sessionID, itemIndex: cfg.itemIndex });
                if (navigator.sendBeacon) {
                  navigator.sendBeacon(cfg.beaconURL, new Blob([payload], { type: 'application/json' }));
                } else {
                  fetch(cfg.beaconURL, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: payload, keepalive: true }).catch(() => {});
                }
              }
            }

            video.addEventListener('timeupdate', () => {
              if (!video.paused && lastTime !== null) {
                const delta = video.currentTime - lastTime;
                if (delta > 0 && delta < 5) {
                  watchedSeconds += delta;
                }
              }
              lastTime = video.currentTime;
              maybeReportFullView();
            });
            video.addEventListener('ended', () => {
              if (!viewReported) {
                watchedSeconds = Math.max(watchedSeconds, video.duration || 0);
                maybeReportFullView();
              }
            });

            // Subtitle track selection.
            let activeTrackIndex = video.textTracks.length > 0 ? 0 : -1;
            let currentOffset = 0;

            function applyTrackSelection(index) {
              activeTrackIndex = index;
              for (let i = 0; i < video.textTracks.length; i++) {
                video.textTracks[i].mode = (i === index) ? 'showing' : 'disabled';
              }
              document.querySelectorAll('.sub-choice').forEach(btn => {
                btn.classList.toggle('active', Number(btn.dataset.trackIndex) === index);
              });
            }

            subControls.addEventListener('click', (e) => {
              const btn = e.target.closest('.sub-choice');
              if (!btn) return;
              applyTrackSelection(Number(btn.dataset.trackIndex));
            });

            function shiftActiveSubtitles(deltaSeconds) {
              currentOffset = Math.round((currentOffset + deltaSeconds) * 100) / 100;
              subOffsetEl.textContent = (currentOffset >= 0 ? '+' : '') + currentOffset.toFixed(1) + 's';
              for (let i = 0; i < video.textTracks.length; i++) {
                const cues = video.textTracks[i].cues;
                if (!cues) continue;
                for (let j = 0; j < cues.length; j++) {
                  cues[j].startTime = Math.max(0, cues[j].startTime + deltaSeconds);
                  cues[j].endTime = Math.max(0.05, cues[j].endTime + deltaSeconds);
                }
              }
            }
            document.getElementById('subSlower').addEventListener('click', () => shiftActiveSubtitles(-0.5));
            document.getElementById('subFaster').addEventListener('click', () => shiftActiveSubtitles(0.5));

            const sizes = [['S', '1.0rem'], ['M', '1.25rem'], ['L', '1.6rem']];
            let sizeIdx = 1;
            subSizeBtn.addEventListener('click', () => {
              sizeIdx = (sizeIdx + 1) % sizes.length;
              document.documentElement.style.setProperty('--cue-size', sizes[sizeIdx][1]);
              subSizeBtn.textContent = 'Size: ' + sizes[sizeIdx][0];
            });

            function srtToVtt(text) {
              const cleaned = text.replace(/^\\uFEFF/, '').replace(/\\r\\n/g, '\\n').replace(/\\r/g, '\\n');
              if (cleaned.trimStart().startsWith('WEBVTT')) return cleaned;
              const converted = cleaned.replace(/(\\d{2}:\\d{2}:\\d{2}),(\\d{3})/g, '$1.$2');
              return 'WEBVTT\\n\\n' + converted;
            }

            async function loadLocalSubtitleFile(file) {
              const text = await file.text();
              const vtt = srtToVtt(text);
              const blobURL = URL.createObjectURL(new Blob([vtt], { type: 'text/vtt' }));
              const track = document.createElement('track');
              track.kind = 'subtitles';
              track.label = file.name.replace(/\\.(srt|vtt)$/i, '');
              track.srclang = 'en';
              track.src = blobURL;
              video.appendChild(track);
              const newIndex = video.textTracks.length - 1;
              const btn = document.createElement('button');
              btn.type = 'button';
              btn.className = 'pill sub-choice';
              btn.dataset.trackIndex = String(newIndex);
              btn.textContent = track.label;
              subUpload.parentElement.insertBefore(btn, subUpload.previousElementSibling);
              applyTrackSelection(newIndex);
              statusText.textContent = 'Loaded local subtitles: ' + file.name;
            }

            subUpload.addEventListener('change', () => {
              if (subUpload.files && subUpload.files[0]) loadLocalSubtitleFile(subUpload.files[0]);
            });

            stage.addEventListener('dragover', (e) => { e.preventDefault(); stage.classList.add('drag-over'); });
            stage.addEventListener('dragleave', () => stage.classList.remove('drag-over'));
            stage.addEventListener('drop', (e) => {
              e.preventDefault();
              stage.classList.remove('drag-over');
              const file = e.dataTransfer?.files?.[0];
              if (file && /\\.(srt|vtt)$/i.test(file.name)) loadLocalSubtitleFile(file);
            });

            // Season filter tabs for series/folder shares.
            const seasonTabs = document.getElementById('seasonTabs');
            if (seasonTabs) {
              seasonTabs.addEventListener('click', (e) => {
                const tab = e.target.closest('[data-season]');
                if (!tab) return;
                const selected = tab.dataset.season;
                seasonTabs.querySelectorAll('[data-season]').forEach(btn => {
                  btn.classList.toggle('active', btn.dataset.season === selected);
                });
                document.querySelectorAll('.episode-item').forEach(el => {
                  const match = selected === 'all' || el.dataset.season === selected;
                  el.classList.toggle('hidden', !match);
                });
              });
            }

            document.addEventListener('keydown', (e) => {
              if (['INPUT', 'TEXTAREA'].includes(document.activeElement?.tagName)) return;
              switch (e.key.toLowerCase()) {
                case ' ':
                case 'k':
                  e.preventDefault();
                  video.paused ? video.play() : video.pause();
                  break;
                case 'f':
                  if (document.fullscreenElement) document.exitFullscreen();
                  else stage.requestFullscreen?.();
                  break;
                case 'm':
                  video.muted = !video.muted;
                  break;
                case 'c':
                  if (activeTrackIndex >= 0) applyTrackSelection(-1);
                  else if (video.textTracks.length > 0) applyTrackSelection(0);
                  break;
                case 'arrowright':
                  video.currentTime = Math.min(video.duration || Infinity, video.currentTime + 10);
                  break;
                case 'arrowleft':
                  video.currentTime = Math.max(0, video.currentTime - 10);
                  break;
                case '[':
                  shiftActiveSubtitles(-0.25);
                  break;
                case ']':
                  shiftActiveSubtitles(0.25);
                  break;
              }
            });

            startPlayback();
            if (video.textTracks.length > 0) {
              applyTrackSelection(0);
            }
          })();
          </script>
        </body>
        </html>
        """
    }

    private static func renderOpenGraphTags(context: PageContext, isCollection: Bool, metaLine: String) -> String {
        let ogTitle = escapeHTML(context.title)
        var descParts: [String] = []
        if let year = context.year, !context.title.contains("(\(year))") {
            descParts.append(String(year))
        }
        if let rating = context.rating, rating > 0 {
            descParts.append(String(format: "%.1f ★", rating))
        }
        if isCollection {
            descParts.append("\(context.allItems.count) files")
        }
        let prefix = descParts.isEmpty ? "" : descParts.joined(separator: " · ") + " · "
        let rawDesc = context.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ogDescription: String
        if let rawDesc, !rawDesc.isEmpty {
            let truncated = rawDesc.count > 180 ? String(rawDesc.prefix(177)) + "…" : rawDesc
            ogDescription = escapeHTML(prefix + truncated)
        } else {
            ogDescription = escapeHTML(metaLine.isEmpty ? "Private screening on Cargo Theater" : metaLine)
        }

        let origin = context.publicOrigin?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let pageURL = origin.isEmpty ? "/watch/\(context.token)" : "\(origin)/watch/\(context.token)"
        let imageURL = origin.isEmpty ? "/watch/\(context.token)/og.png" : "\(origin)/watch/\(context.token)/og.png"

        return """
          <meta property="og:type" content="video.other">
          <meta property="og:site_name" content="Cargo Theater">
          <meta property="og:title" content="\(ogTitle)">
          <meta property="og:description" content="\(ogDescription)">
          <meta property="og:url" content="\(escapeHTML(pageURL))">
          <meta property="og:image" content="\(escapeHTML(imageURL))">
          <meta property="og:image:type" content="image/png">
          <meta property="og:image:width" content="\(TheaterOGImage.width)">
          <meta property="og:image:height" content="\(TheaterOGImage.height)">
          <meta name="twitter:card" content="summary_large_image">
          <meta name="twitter:title" content="\(ogTitle)">
          <meta name="twitter:description" content="\(ogDescription)">
          <meta name="twitter:image" content="\(escapeHTML(imageURL))">
        """
    }

    private static func renderPlaylistSection(context: PageContext) -> String {
        guard context.allItems.count > 1 else { return "" }

        let seasons = Array(Set(context.allItems.compactMap(\.season))).sorted()
        let activeSeason = context.activeItem.season

        let seasonTabsHTML: String
        if seasons.count > 1 {
            let tabs = seasons.map { season -> String in
                let activeClass = season == activeSeason ? " active" : ""
                return #"<button type="button" class="pill\#(activeClass)" data-season="\#(season)">Season \#(season)</button>"#
            }.joined(separator: "\n            ")
            seasonTabsHTML = """
            <div class="season-tabs" id="seasonTabs">
              \(tabs)
              <button type="button" class="pill\(activeSeason == nil ? " active" : "")" data-season="all">All (\(context.allItems.count))</button>
            </div>
            """
        } else {
            seasonTabsHTML = ""
        }

        let cards = context.allItems.map { item -> String in
            let isActive = item.index == context.activeItem.index
            let isHidden = seasons.count > 1 && activeSeason != nil && item.season != activeSeason
            let classes = ["episode-item", isActive ? "active" : nil, isHidden ? "hidden" : nil]
                .compactMap { $0 }
                .joined(separator: " ")
            let sizeText = formatRoundedSize(item.fileSizeBytes)
            let codeHTML = item.episodeCode.map { "<span class=\"ep-code\">\(escapeHTML($0))</span>" } ?? ""
            let seasonAttr = item.season.map(String.init) ?? "other"
            return """
            <a class="\(classes)" data-season="\(seasonAttr)" href="/watch/\(context.token)?item=\(item.index)">
              <span class="ep-main">
                \(codeHTML)
                <span class="ep-name">\(escapeHTML(item.title))</span>
              </span>
              <span class="ep-size">\(isActive ? "Playing" : escapeHTML(sizeText))</span>
            </a>
            """
        }.joined(separator: "\n          ")

        let heading = seasons.isEmpty ? "Files (\(context.allItems.count))" : "Episodes (\(context.allItems.count))"
        return """
        <section class="panel">
          <div class="playlist-header">
            <div class="playlist-title">\(heading)</div>
            \(seasonTabsHTML)
          </div>
          <div class="episode-grid">
            \(cards)
          </div>
        </section>
        """
    }

    private static func renderMetadataCard(context: PageContext) -> String {
        let hasPoster = context.posterURL?.isEmpty == false
        let hasOverview = context.overview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        guard hasPoster || hasOverview else { return "" }

        let posterHTML: String
        if let poster = context.posterURL, !poster.isEmpty {
            posterHTML = #"<img class="meta-poster" src="\#(escapeHTML(poster))" alt="\#(escapeHTML(context.title)) poster" referrerpolicy="no-referrer" loading="lazy">"#
        } else {
            posterHTML = ""
        }

        var headingParts: [String] = [context.title]
        if let year = context.year, !context.title.contains("(\(year))") {
            headingParts.append("(\(year))")
        }
        if let rating = context.rating, rating > 0 {
            headingParts.append(String(format: "· %.1f ★", rating))
        }
        let heading = escapeHTML(headingParts.joined(separator: " "))
        let overviewHTML = context.overview.map { "<p class=\"meta-overview\">\(escapeHTML($0))</p>" } ?? ""

        return """
        <section class="panel meta-card">
          \(posterHTML)
          <div class="meta-body">
            <div class="meta-heading">\(heading)</div>
            \(overviewHTML)
          </div>
        </section>
        """
    }

    static func renderStatusPage(title: String, message: String) -> String {
        """
        <!doctype html>
        <html lang="en" class="dark">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta name="color-scheme" content="dark">
          <meta name="theme-color" content="#08090c">
          <meta name="robots" content="noindex, nofollow, noarchive">
          <meta name="referrer" content="no-referrer">
          <title>\(escapeHTML(title)) · Theater</title>
          <style>
            :root { color-scheme: dark; }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              min-height: 100%;
              background: #08090c;
              color: #f4f4f6;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
              display: grid;
              place-items: center;
              padding: 24px;
            }
            .card {
              max-width: 440px;
              width: 100%;
              padding: 28px;
              border-radius: 16px;
              background: rgba(20, 22, 28, 0.92);
              border: 1px solid rgba(255, 255, 255, 0.09);
              text-align: center;
            }
            .eyebrow {
              font-size: 11px;
              letter-spacing: 0.14em;
              text-transform: uppercase;
              color: #f5b942;
              font-weight: 600;
              margin-bottom: 10px;
            }
            h1 { margin: 0 0 10px; font-size: 22px; font-weight: 650; }
            p { margin: 0; color: #9ea2b0; font-size: 14px; line-height: 1.5; }
          </style>
        </head>
        <body>
          <div class="card">
            <div class="eyebrow">Private Screening</div>
            <h1>\(escapeHTML(title))</h1>
            <p>\(escapeHTML(message))</p>
          </div>
        </body>
        </html>
        """
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func escapeJS(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
    }

    private static func formatRoundedSize(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1 {
            return "\(Int(gb.rounded())) GB"
        }
        let mb = Double(bytes) / 1_000_000
        if mb >= 1 {
            return "\(Int(mb.rounded())) MB"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(max(1, minutes))m"
    }
}
