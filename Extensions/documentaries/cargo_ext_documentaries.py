#!/usr/bin/env python3
"""Public-broadcaster documentary & open-video cargo.ext.v1 extension (#451).

Zero-dependency Python 3 standard-library HTTP server providing:
- Structured declarative destinations (ARTE.tv, NHK World-Japan, Mediathek, Internet Archive,
  Open Lectures, and optional US-region PBS with --enable-pbs)
- Playable video sources (/video/{source}/feed, /search, /channel, /resolve)
- Documentary anthology episode catalogs (NOVA, Frontline, American Experience, ARTE Docs)

Usage:
    python3 cargo_ext_documentaries.py --port 41210
    cargoctl extensions add http://127.0.0.1:41210

Use --enable-pbs to include US-gated PBS destinations and feeds, and --fixture-mode to run
entirely offline using built-in deterministic fixture records for testing.
"""
import argparse
import hashlib
import hmac
import http.server
import json
import os
import re
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

IDENTIFIER_RE = re.compile(r"^(?!.*\.\.)[A-Za-z0-9._-]{1,64}$")
USER_AGENT = "Cargo-Documentaries-Extension/1.0"
DEFAULT_TIMEOUT = 10


def iso_now(ts=None):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts))


class ExtError(Exception):
    def __init__(self, status, code, message, retryable=False):
        super().__init__(message)
        self.status = status
        self.body = {"error": {"code": code, "message": message, "retryable": retryable}}


class TTLCache:
    def __init__(self, ttl_seconds=900):
        self.ttl = max(0, int(ttl_seconds))
        self.lock = threading.Lock()
        self.entries = {}

    def get(self, key):
        if self.ttl <= 0:
            return None
        with self.lock:
            hit = self.entries.get(key)
            if not hit:
                return None
            expires_at, value = hit
            if time.monotonic() > expires_at:
                del self.entries[key]
                return None
            return value

    def set(self, key, value):
        if self.ttl <= 0:
            return
        with self.lock:
            self.entries[key] = (time.monotonic() + self.ttl, value)


def safe_https_url(url):
    if not isinstance(url, str):
        return None
    clean = url.strip()
    if not clean.startswith("https://"):
        return None
    parsed = urllib.parse.urlparse(clean)
    if not parsed.netloc or "@" in parsed.netloc:
        return None
    return clean


def http_get_json(url, headers=None):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json", **(headers or {})})
    with urllib.request.urlopen(req, timeout=DEFAULT_TIMEOUT) as resp:
        return json.loads(resp.read().decode("utf-8"))


def http_post_json(url, payload, headers=None):
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=data,
        method="POST",
        headers={
            "User-Agent": USER_AGENT,
            "Accept": "application/json",
            "Content-Type": "application/json",
            **(headers or {}),
        },
    )
    with urllib.request.urlopen(req, timeout=DEFAULT_TIMEOUT) as resp:
        return json.loads(resp.read().decode("utf-8"))


# ---------------------------------------------------------------------------
# Offline fixture dataset (and fallback metadata for anthology catalogs)
# ---------------------------------------------------------------------------

ANTHOLOGY_CATALOGS = {
    "nova": {
        "meta": {"id": "nova", "name": "PBS NOVA", "kinds": ["tv"], "group": "Documentaries", "presentation": "episode"},
        "items": [
            {
                "mediaType": "tv",
                "tmdbID": 3562,
                "imdbID": "tt0206501",
                "title": "NOVA",
                "year": 1974,
                "subtitle": "Black Hole Apocalypse",
                "season": 45,
                "episode": 1,
                "episodeTitle": "Black Hole Apocalypse",
                "stillURL": "https://cdn.example.org/nova/s45e01.jpg",
                "runtimeMinutes": 113,
                "airDate": "2018-01-10",
            },
            {
                "mediaType": "tv",
                "tmdbID": 3562,
                "imdbID": "tt0206501",
                "title": "NOVA",
                "year": 1974,
                "subtitle": "The Planets: Inner Worlds",
                "season": 46,
                "episode": 11,
                "episodeTitle": "The Planets: Inner Worlds",
                "stillURL": "https://cdn.example.org/nova/s46e11.jpg",
                "runtimeMinutes": 54,
                "airDate": "2019-07-24",
            },
            {
                "mediaType": "tv",
                "tmdbID": 3562,
                "imdbID": "tt0206501",
                "title": "NOVA",
                "year": 1974,
                "subtitle": "Ultimate Space Telescope",
                "season": 49,
                "episode": 7,
                "episodeTitle": "Ultimate Space Telescope",
                "stillURL": "https://cdn.example.org/nova/s49e07.jpg",
                "runtimeMinutes": 54,
                "airDate": "2022-07-13",
            },
        ],
    },
    "frontline": {
        "meta": {"id": "frontline", "name": "Frontline", "kinds": ["tv"], "group": "Documentaries", "presentation": "episode"},
        "items": [
            {
                "mediaType": "tv",
                "tmdbID": 4645,
                "imdbID": "tt0133302",
                "title": "Frontline",
                "year": 1983,
                "subtitle": "Age of AI",
                "season": 38,
                "episode": 6,
                "episodeTitle": "In the Age of AI",
                "stillURL": "https://cdn.example.org/frontline/s38e06.jpg",
                "runtimeMinutes": 113,
                "airDate": "2019-11-05",
            },
            {
                "mediaType": "tv",
                "tmdbID": 4645,
                "imdbID": "tt0133302",
                "title": "Frontline",
                "year": 1983,
                "subtitle": "Amazon Empire",
                "season": 38,
                "episode": 10,
                "episodeTitle": "Amazon Empire: The Rise and Reign of Jeff Bezos",
                "stillURL": "https://cdn.example.org/frontline/s38e10.jpg",
                "runtimeMinutes": 114,
                "airDate": "2020-02-18",
            },
        ],
    },
    "american_experience": {
        "meta": {"id": "american_experience", "name": "American Experience", "kinds": ["tv"], "group": "Documentaries", "presentation": "episode"},
        "items": [
            {
                "mediaType": "tv",
                "tmdbID": 10541,
                "imdbID": "tt0094416",
                "title": "American Experience",
                "year": 1988,
                "subtitle": "Chasing the Moon",
                "season": 31,
                "episode": 7,
                "episodeTitle": "Chasing the Moon: Part One",
                "stillURL": "https://cdn.example.org/amex/s31e07.jpg",
                "runtimeMinutes": 115,
                "airDate": "2019-07-08",
            },
        ],
    },
    "arte_docs": {
        "meta": {"id": "arte_docs", "name": "ARTE Documentaries", "kinds": ["movie", "tv"], "group": "Documentaries", "presentation": "episode"},
        "items": [
            {
                "mediaType": "tv",
                "tmdbID": 91820,
                "title": "ARTE Science Specials",
                "year": 2016,
                "subtitle": "Capital in the Twenty-First Century",
                "season": 4,
                "episode": 2,
                "episodeTitle": "Capital in the Twenty-First Century",
                "stillURL": "https://cdn.example.org/arte/ep02.jpg",
                "runtimeMinutes": 103,
                "airDate": "2020-09-15",
            },
            {
                "mediaType": "movie",
                "tmdbID": 653742,
                "imdbID": "tt11138512",
                "title": "All Light, Everywhere",
                "year": 2021,
                "subtitle": "Sundance Special Jury Award documentary",
                "stillURL": "https://cdn.example.org/arte/all-light.jpg",
                "runtimeMinutes": 109,
            },
        ],
    },
}


SOURCE_VIDEOS = {
    "arte": [
        {
            "id": "arte_quantum_01",
            "title": "Einstein's Quantum Riddle",
            "channelID": "arte_science",
            "channelName": "ARTE Science",
            "publishedAt": "2024-03-14T18:00:00Z",
            "durationSeconds": 3120,
            "thumbnailURL": "https://cdn.example.org/arte/quantum-riddle.jpg",
            "description": "Physicists test quantum entanglement using starlight across the Canary Islands.",
            "evergreen": True,
            "captionsLanguages": ["en", "fr", "de"],
            "topics": ["science", "physics"],
            "language": "en",
            "streamURL": "https://cdn.example.org/streams/arte_quantum_01/master.m3u8",
            "format": "hls",
            "captions": [{"language": "en", "label": "English", "url": "https://cdn.example.org/subs/arte_quantum_01.en.vtt"}],
        },
        {
            "id": "arte_silkroad_02",
            "title": "Roads to Samarkand",
            "channelID": "arte_history",
            "channelName": "ARTE History",
            "publishedAt": "2023-11-05T19:00:00Z",
            "durationSeconds": 5400,
            "thumbnailURL": "https://cdn.example.org/arte/samarkand.jpg",
            "description": "Architectural and trade history along the Silk Road cities of Central Asia.",
            "evergreen": True,
            "captionsLanguages": ["en", "de"],
            "topics": ["history", "culture"],
            "language": "de",
            "streamURL": "https://cdn.example.org/streams/arte_silkroad_02/master.m3u8",
            "format": "hls",
        },
        {
            "id": "arte_live_01",
            "title": "ARTE Live Broadcast",
            "channelID": "arte_live",
            "channelName": "ARTE Direct",
            "publishedAt": "2026-12-07T00:00:00Z",
            "durationSeconds": None,
            "thumbnailURL": "https://cdn.example.org/arte/live.jpg",
            "description": "Live European cultural broadcast stream.",
            "isLive": True,
            "evergreen": False,
            "topics": ["culture"],
            "language": "fr",
            "streamURL": "https://cdn.example.org/streams/arte_live/live.m3u8",
            "format": "hls",
        },
    ],
    "nhk": [
        {
            "id": "nhk_railway_01",
            "title": "Japan Railway Journal: Hokkaido Winter Lines",
            "channelID": "nhk_travel",
            "channelName": "NHK Documentaries",
            "publishedAt": "2026-11-28T10:00:00Z",
            "durationSeconds": 1680,
            "thumbnailURL": "https://cdn.example.org/nhk/hokkaido.jpg",
            "description": "Keeping remote northern rail lines open through heavy snowstorms.",
            "evergreen": True,
            "captionsLanguages": ["en"],
            "topics": ["travel", "technology"],
            "language": "en",
            "streamURL": "https://cdn.example.org/streams/nhk_railway_01/master.m3u8",
            "format": "hls",
        },
        {
            "id": "nhk_tsukiji_02",
            "title": "Design Talks+ Woodcraft Architecture",
            "channelID": "nhk_culture",
            "channelName": "NHK Design & Craft",
            "publishedAt": "2026-10-12T12:00:00Z",
            "durationSeconds": 1740,
            "thumbnailURL": "https://cdn.example.org/nhk/woodcraft.jpg",
            "description": "Contemporary timber joinery in seismic-resistant public buildings.",
            "evergreen": True,
            "captionsLanguages": ["en"],
            "topics": ["culture", "technology"],
            "language": "en",
            "streamURL": "https://cdn.example.org/streams/nhk_tsukiji_02/master.m3u8",
            "format": "hls",
        },
        {
            "id": "nhk_newsline_live",
            "title": "NHK World Newsline Live",
            "channelID": "nhk_live",
            "channelName": "NHK World Live",
            "publishedAt": "2026-12-07T00:00:00Z",
            "durationSeconds": None,
            "thumbnailURL": "https://cdn.example.org/nhk/live.jpg",
            "description": "Continuous international news and documentary stream from Tokyo.",
            "isLive": True,
            "topics": ["culture"],
            "language": "en",
            "streamURL": "https://cdn.example.org/streams/nhk_live/live.m3u8",
            "format": "hls",
        },
    ],
    "mediathek": [
        {
            "id": "mvw_terra_x_01",
            "title": "Terra X: Deep Ocean Mountains",
            "channelID": "mvw_zdf",
            "channelName": "ZDF Terra X",
            "publishedAt": "2026-11-20T20:15:00Z",
            "durationSeconds": 2640,
            "thumbnailURL": "https://cdn.example.org/mvw/terrax-ocean.jpg",
            "description": "Hydrothermal vents and uncharted seamounts across the Pacific ridge.",
            "evergreen": True,
            "captionsLanguages": ["de"],
            "topics": ["science", "nature"],
            "broadcaster": "zdf",
            "language": "de",
            "streamURL": "https://cdn.example.org/streams/mvw_terra_x_01.mp4",
            "format": "mp4",
        },
        {
            "id": "mvw_quarks_02",
            "title": "Quarks: Grid Battery Economics",
            "channelID": "mvw_ard",
            "channelName": "ARD Quarks",
            "publishedAt": "2026-10-02T20:00:00Z",
            "durationSeconds": 2700,
            "thumbnailURL": "https://cdn.example.org/mvw/quarks-grid.jpg",
            "description": "Seasonal energy storage from pumped hydro to sodium-ion banks.",
            "evergreen": True,
            "captionsLanguages": ["de"],
            "topics": ["science", "technology"],
            "broadcaster": "ard",
            "language": "de",
            "streamURL": "https://cdn.example.org/streams/mvw_quarks_02.mp4",
            "format": "mp4",
        },
    ],
    "archive": [
        {
            "id": "ia_prelinger_telegraph_01",
            "title": "Prelinger Archives: Dawn of Undersea Telegraphy",
            "channelID": "ia_prelinger",
            "channelName": "Prelinger Archives",
            "publishedAt": "1956-05-01T00:00:00Z",
            "durationSeconds": 1440,
            "thumbnailURL": "https://cdn.example.org/archive/telegraphy.jpg",
            "description": "Industrial film documenting transatlantic coaxial repeater engineering.",
            "evergreen": True,
            "topics": ["history", "prelinger", "science"],
            "language": "en",
            "streamURL": "https://cdn.example.org/archive/telegraphy.mp4",
            "format": "mp4",
        },
        {
            "id": "ia_apollo_11_film",
            "title": "Time of Apollo (1975)",
            "channelID": "ia_nasa",
            "channelName": "NASA Historical Archive",
            "publishedAt": "1975-06-01T00:00:00Z",
            "durationSeconds": 1710,
            "thumbnailURL": "https://cdn.example.org/archive/apollo.jpg",
            "description": "Restored archival film covering Apollo launch operations and lunar orbit.",
            "evergreen": True,
            "topics": ["science", "history", "feature_films"],
            "language": "en",
            "streamURL": "https://cdn.example.org/archive/apollo.mp4",
            "format": "mp4",
        },
    ],
    "lectures": [
        {
            "id": "lec_general_relativity_01",
            "title": "The Fabric of Spacetime and Gravitational Waves",
            "channelID": "lec_physics",
            "channelName": "Open Physics Colloquia",
            "publishedAt": "2024-05-19T16:00:00Z",
            "durationSeconds": 4120,
            "thumbnailURL": "https://cdn.example.org/lectures/spacetime.jpg",
            "description": "Full lecture on laser interferometry from LIGO commissioning to neutron star mergers.",
            "evergreen": True,
            "captionsLanguages": ["en"],
            "topics": ["physics", "astronomy"],
            "language": "en",
            "streamURL": "https://cdn.example.org/lectures/spacetime.mp4",
            "format": "mp4",
        },
        {
            "id": "lec_compilers_02",
            "title": "Foundations of Optimizing Compilers",
            "channelID": "lec_cs",
            "channelName": "Open CS Lectures",
            "publishedAt": "2023-09-12T15:00:00Z",
            "durationSeconds": 3300,
            "thumbnailURL": "https://cdn.example.org/lectures/compilers.jpg",
            "description": "SSA construction, loop vectorization, and register allocation tradeoffs.",
            "evergreen": True,
            "captionsLanguages": ["en"],
            "topics": ["computer_science"],
            "language": "en",
            "streamURL": "https://cdn.example.org/lectures/compilers.mp4",
            "format": "mp4",
        },
    ],
    "pbs": [
        {
            "id": "pbs_nova_blackholes",
            "title": "NOVA: Black Hole Apocalypse",
            "channelID": "pbs_nova",
            "channelName": "PBS NOVA",
            "publishedAt": "2025-02-01T01:00:00Z",
            "durationSeconds": 6780,
            "thumbnailURL": "https://cdn.example.org/pbs/black-holes.jpg",
            "description": "Astrophysicists image supermassive black holes and trace cosmic evolution.",
            "evergreen": True,
            "captionsLanguages": ["en"],
            "topics": ["science"],
            "language": "en",
            "streamURL": "https://cdn.example.org/streams/pbs_nova_blackholes/master.m3u8",
            "format": "hls",
        },
        {
            "id": "pbs_frontline_ai",
            "title": "Frontline: In the Age of AI",
            "channelID": "pbs_frontline",
            "channelName": "Frontline",
            "publishedAt": "2024-11-18T02:00:00Z",
            "durationSeconds": 6800,
            "thumbnailURL": "https://cdn.example.org/pbs/age-of-ai.jpg",
            "description": "Investigative documentary examining autonomous systems, labor, and surveillance.",
            "evergreen": True,
            "captionsLanguages": ["en"],
            "topics": ["investigative", "science"],
            "language": "en",
            "streamURL": "https://cdn.example.org/streams/pbs_frontline_ai/master.m3u8",
            "format": "hls",
        },
    ],
}


DESTINATION_SPECS = {
    "arte": {
        "name": "ARTE.tv",
        "tagline": "European public-service documentaries across science, history, arts and society",
        "symbol": "play.tv",
        "kind": "broadcaster",
        "supportsSearch": True,
        "supportsSurprise": True,
        "facets": [
            {
                "id": "topic",
                "label": "Topic",
                "options": [
                    {"id": "science", "label": "Science"},
                    {"id": "history", "label": "History"},
                    {"id": "culture", "label": "Culture"},
                ],
            },
            {
                "id": "duration",
                "label": "Duration",
                "options": [
                    {"id": "short", "label": "Under 30 min"},
                    {"id": "long", "label": "30 to 90 min"},
                    {"id": "feature", "label": "90 min+"},
                ],
            },
            {
                "id": "language",
                "label": "Language",
                "options": [
                    {"id": "en", "label": "English"},
                    {"id": "de", "label": "German"},
                    {"id": "fr", "label": "French"},
                ],
            },
        ],
        "sorts": [
            {"id": "featured", "label": "Featured"},
            {"id": "newest", "label": "Newest"},
            {"id": "longest", "label": "Longest"},
        ],
        "tiles": [
            {"title": "Science", "subtitle": "Physics, space and nature", "symbol": "atom", "collectionID": "topic:science"},
            {"title": "History", "subtitle": "Civilizations and archives", "symbol": "clock.arrow.circlepath", "collectionID": "topic:history"},
            {"title": "Live Direct", "subtitle": "On air now", "symbol": "dot.radiowaves.left.and.right", "collectionID": "live"},
        ],
        "channels": [
            {"id": "arte_science", "name": "ARTE Science", "subtitle": "Physics & cosmos", "sourceID": "arte", "extensionID": "app.cargo.documentaries"},
            {"id": "arte_history", "name": "ARTE History", "subtitle": "Archaeology & empires", "sourceID": "arte", "extensionID": "app.cargo.documentaries"},
        ],
    },
    "nhk": {
        "name": "NHK World-Japan",
        "tagline": "Documentary series, rail journeys, craft and live Tokyo newsroom",
        "symbol": "globe.asia.australia",
        "kind": "broadcaster",
        "supportsSearch": True,
        "supportsSurprise": True,
        "facets": [
            {
                "id": "topic",
                "label": "Topic",
                "options": [
                    {"id": "travel", "label": "Travel"},
                    {"id": "technology", "label": "Technology"},
                    {"id": "culture", "label": "Culture"},
                ],
            },
            {
                "id": "duration",
                "label": "Duration",
                "options": [
                    {"id": "short", "label": "Under 30 min"},
                    {"id": "long", "label": "30 min+"},
                ],
            },
        ],
        "sorts": [{"id": "featured", "label": "Featured"}, {"id": "newest", "label": "Newest"}],
        "tiles": [
            {"title": "Travel & Rail", "subtitle": "Across Japan", "symbol": "tram.fill", "collectionID": "topic:travel"},
            {"title": "Design & Craft", "subtitle": "Architecture and making", "symbol": "hammer", "collectionID": "topic:culture"},
            {"title": "Live Newsline", "subtitle": "On air now", "symbol": "dot.radiowaves.left.and.right", "collectionID": "live"},
        ],
        "channels": [
            {"id": "nhk_travel", "name": "NHK Documentaries", "subtitle": "Journeys & rail", "sourceID": "nhk", "extensionID": "app.cargo.documentaries"},
            {"id": "nhk_culture", "name": "NHK Design & Craft", "subtitle": "Design Talks+", "sourceID": "nhk", "extensionID": "app.cargo.documentaries"},
        ],
    },
    "mediathek": {
        "name": "Mediathek",
        "tagline": "ARD, ZDF, ARTE, 3sat, ORF and SRF public-broadcast library",
        "symbol": "antenna.radiowaves.left.and.right",
        "kind": "archive",
        "supportsSearch": True,
        "supportsSurprise": True,
        "facets": [
            {
                "id": "broadcaster",
                "label": "Broadcaster",
                "options": [
                    {"id": "zdf", "label": "ZDF"},
                    {"id": "ard", "label": "ARD"},
                ],
            },
            {
                "id": "topic",
                "label": "Topic",
                "options": [
                    {"id": "science", "label": "Science"},
                    {"id": "nature", "label": "Nature"},
                    {"id": "technology", "label": "Technology"},
                ],
            },
        ],
        "sorts": [{"id": "featured", "label": "Featured"}, {"id": "newest", "label": "Newest"}, {"id": "longest", "label": "Longest"}],
        "tiles": [
            {"title": "Terra X", "subtitle": "ZDF science & earth", "symbol": "globe.europe.africa", "collectionID": "broadcaster:zdf"},
            {"title": "ARD Quarks", "subtitle": "Deep technical explainers", "symbol": "bolt.fill", "collectionID": "broadcaster:ard"},
        ],
        "channels": [
            {"id": "mvw_zdf", "name": "ZDF Terra X", "subtitle": "Science & nature", "sourceID": "mediathek", "extensionID": "app.cargo.documentaries"},
            {"id": "mvw_ard", "name": "ARD Quarks", "subtitle": "Engineering & science", "sourceID": "mediathek", "extensionID": "app.cargo.documentaries"},
        ],
    },
    "archive": {
        "name": "Internet Archive",
        "tagline": "Prelinger Archives, public-domain industrial cinema and spaceflight reels",
        "symbol": "archivebox",
        "kind": "archive",
        "supportsSearch": True,
        "supportsSurprise": True,
        "facets": [
            {
                "id": "topic",
                "label": "Collection",
                "options": [
                    {"id": "prelinger", "label": "Prelinger Archives"},
                    {"id": "science", "label": "Science & Space"},
                    {"id": "history", "label": "History"},
                ],
            }
        ],
        "sorts": [{"id": "featured", "label": "Featured"}, {"id": "longest", "label": "Longest"}],
        "tiles": [
            {"title": "Prelinger Archives", "subtitle": "Industrial & historical", "symbol": "film", "collectionID": "topic:prelinger"},
            {"title": "Space & History", "subtitle": "Restored reels", "symbol": "moon.stars", "collectionID": "topic:science"},
        ],
        "channels": [
            {"id": "ia_prelinger", "name": "Prelinger Archives", "subtitle": "Historical Ephemera", "sourceID": "archive", "extensionID": "app.cargo.documentaries"},
            {"id": "ia_nasa", "name": "NASA Archive", "subtitle": "Flight & Apollo films", "sourceID": "archive", "extensionID": "app.cargo.documentaries"},
        ],
    },
    "lectures": {
        "name": "Open Lectures",
        "tagline": "University colloquia, astrophysics talks and engineering series",
        "symbol": "graduationcap",
        "kind": "curator",
        "supportsSearch": True,
        "supportsSurprise": True,
        "facets": [
            {
                "id": "topic",
                "label": "Field",
                "options": [
                    {"id": "physics", "label": "Physics"},
                    {"id": "astronomy", "label": "Astronomy"},
                    {"id": "computer_science", "label": "Computer Science"},
                ],
            }
        ],
        "sorts": [{"id": "featured", "label": "Featured"}, {"id": "longest", "label": "Longest"}],
        "tiles": [
            {"title": "Physics & Cosmos", "subtitle": "Spacetime and observations", "symbol": "sparkles.rectangle.stack", "collectionID": "topic:physics"},
            {"title": "Computer Science", "subtitle": "Compilers & systems", "symbol": "cpu", "collectionID": "topic:computer_science"},
        ],
        "channels": [
            {"id": "lec_physics", "name": "Open Physics Colloquia", "subtitle": "Full seminars", "sourceID": "lectures", "extensionID": "app.cargo.documentaries"},
            {"id": "lec_cs", "name": "Open CS Lectures", "subtitle": "Systems courses", "sourceID": "lectures", "extensionID": "app.cargo.documentaries"},
        ],
    },
    "pbs": {
        "name": "PBS",
        "tagline": "NOVA, Frontline and American Experience (opt-in US region)",
        "symbol": "tv.and.mediabox",
        "kind": "broadcaster",
        "supportsSearch": True,
        "supportsSurprise": True,
        "facets": [
            {
                "id": "topic",
                "label": "Topic",
                "options": [
                    {"id": "science", "label": "NOVA Science"},
                    {"id": "investigative", "label": "Frontline"},
                ],
            }
        ],
        "sorts": [{"id": "featured", "label": "Featured"}, {"id": "newest", "label": "Newest"}, {"id": "longest", "label": "Longest"}],
        "tiles": [
            {"title": "NOVA", "subtitle": "Science anthology episodes", "symbol": "atom", "collectionID": "topic:science"},
            {"title": "Frontline", "subtitle": "Investigative documentaries", "symbol": "newspaper", "collectionID": "topic:investigative"},
        ],
        "channels": [
            {"id": "pbs_nova", "name": "PBS NOVA", "subtitle": "Weekly science series", "sourceID": "pbs", "extensionID": "app.cargo.documentaries"},
            {"id": "pbs_frontline", "name": "Frontline", "subtitle": "Investigative journalism", "sourceID": "pbs", "extensionID": "app.cargo.documentaries"},
        ],
    },
}


class DocumentariesExtension:
    def __init__(self, enable_pbs=False, fixture_mode=False, cache_ttl=900):
        self.enable_pbs = bool(enable_pbs)
        self.fixture_mode = bool(fixture_mode)
        self.cache = TTLCache(cache_ttl)

    def active_destination_ids(self):
        base = ["arte", "nhk", "mediathek", "archive", "lectures"]
        if self.enable_pbs:
            base.append("pbs")
        return base

    def manifest(self):
        destinations = []
        video_sources = []
        for dest_id in self.active_destination_ids():
            spec = DESTINATION_SPECS[dest_id]
            destinations.append(
                {
                    "id": dest_id,
                    "name": spec["name"],
                    "tagline": spec["tagline"],
                    "symbol": spec["symbol"],
                    "kind": spec["kind"],
                    "supportsSearch": spec["supportsSearch"],
                    "supportsSurprise": spec["supportsSurprise"],
                    "facets": spec["facets"],
                    "sorts": spec["sorts"],
                }
            )
            video_sources.append(
                {
                    "id": dest_id,
                    "name": spec["name"],
                    "supportsSearch": True,
                    "supportsChannels": True,
                    "supportsStream": True,
                    "supportsDownload": False,
                    "supportsLive": dest_id in ("arte", "nhk", "mediathek"),
                    "defaultMinDurationSeconds": 900,
                    "allowBackCatalog": True,
                }
            )
        catalogs = [cat["meta"] for cat in ANTHOLOGY_CATALOGS.values()]
        return {
            "protocolVersion": 1,
            "id": "app.cargo.documentaries",
            "name": "Public Documentaries",
            "version": "1.0.0",
            "description": "Public broadcasters, documentary archives, and open lecture feeds.",
            "capabilities": {
                "catalogs": catalogs,
                "videoSources": video_sources,
                "destinations": destinations,
                "titleActions": [],
                "hooks": [],
            },
        }

    # --- Source loading (live adapters + deterministic fixture mode) --------

    def _source_records(self, source_id):
        if source_id not in self.active_destination_ids():
            raise ExtError(404, "not_found", f"Unknown source {source_id}.")
        if self.fixture_mode:
            return list(SOURCE_VIDEOS.get(source_id, []))
        cached = self.cache.get(("feed", source_id))
        if cached is not None:
            return cached
        try:
            items = self._fetch_live_source(source_id)
        except ExtError:
            raise
        except (urllib.error.URLError, TimeoutError, ValueError, KeyError, json.JSONDecodeError) as exc:
            raise ExtError(502, "upstream_unavailable", f"Upstream {source_id} unavailable: {exc}", retryable=True)
        self.cache.set(("feed", source_id), items)
        return items

    def _fetch_live_source(self, source_id):
        if source_id == "mediathek":
            data = http_post_json(
                "https://mediathekviewweb.de/api/query",
                {"queries": [{"fields": ["topic", "title"], "query": "Dokumentation"}], "sortBy": "timestamp", "sortOrder": "desc", "future": False, "offset": 0, "size": 30},
            )
            results = []
            for row in (data.get("result") or {}).get("results") or []:
                vid_url = safe_https_url(row.get("url_video_hd") or row.get("url_video") or "")
                if not vid_url:
                    continue
                raw_id = hashlib.sha1((row.get("id") or vid_url).encode()).hexdigest()[:16]
                channel = row.get("channel") or "Mediathek"
                ts = row.get("timestamp")
                published = iso_now(ts) if isinstance(ts, (int, float)) and ts > 0 else iso_now()
                dur = row.get("duration")
                results.append({
                    "id": f"mvw_{raw_id}",
                    "title": f"{row.get('topic', '')}: {row.get('title', '')}".strip(": "),
                    "channelID": f"mvw_{re.sub(r'[^a-z0-9]', '', channel.lower()) or 'public'}",
                    "channelName": channel,
                    "publishedAt": published,
                    "durationSeconds": int(dur) if isinstance(dur, (int, float)) and dur > 0 else None,
                    "description": row.get("description") or "",
                    "evergreen": True,
                    "topics": ["science"],
                    "broadcaster": re.sub(r"[^a-z0-9]", "", channel.lower()),
                    "language": "de",
                    "streamURL": vid_url,
                    "format": "hls" if ".m3u8" in vid_url else "mp4",
                })
            return results
        if source_id == "archive":
            query = urllib.parse.urlencode(
                {
                    "q": "collection:(prelinger OR documentaryfilms) AND mediatype:movies",
                    "fl[]": ["identifier", "title", "description", "creator", "date"],
                    "sort[]": "downloads desc",
                    "rows": 25,
                    "page": 1,
                    "output": "json",
                },
                doseq=True,
            )
            data = http_get_json(f"https://archive.org/advancedsearch.php?{query}")
            docs = ((data.get("response") or {}).get("docs")) or []
            results = []
            for doc in docs:
                ident = doc.get("identifier")
                if not ident or not IDENTIFIER_RE.match(ident):
                    continue
                title = doc.get("title") or ident
                if isinstance(title, list):
                    title = title[0]
                creator = doc.get("creator") or "Internet Archive"
                if isinstance(creator, list):
                    creator = creator[0]
                desc = doc.get("description") or ""
                if isinstance(desc, list):
                    desc = desc[0]
                results.append({
                    "id": ident,
                    "title": str(title)[:280],
                    "channelID": "ia_prelinger",
                    "channelName": str(creator)[:100],
                    "publishedAt": iso_now(),
                    "durationSeconds": 1800,
                    "thumbnailURL": f"https://archive.org/services/img/{urllib.parse.quote(ident)}",
                    "description": str(desc)[:900],
                    "evergreen": True,
                    "topics": ["prelinger", "history"],
                    "language": "en",
                    "streamURL": f"https://archive.org/download/{urllib.parse.quote(ident)}/{urllib.parse.quote(ident)}.mp4",
                    "format": "mp4",
                    "externalURL": f"https://archive.org/details/{urllib.parse.quote(ident)}",
                })
            return results
        if source_id == "nhk":
            data = http_get_json("https://nwapi.nhk.jp/nhkworld/vodpglist/v7b/all/all/en/all.json")
            episodes = ((data.get("data") or {}).get("episodes")) or []
            results = []
            for ep in episodes[:30]:
                vod_id = ep.get("vod_id") or ep.get("pgm_no")
                if not vod_id:
                    continue
                clean_id = f"nhk_{re.sub(r'[^A-Za-z0-9._-]', '_', str(vod_id))}"[:64]
                title = ep.get("title_clean") or ep.get("title") or clean_id
                pgm = ep.get("pgm_title_clean") or "NHK World-Japan"
                thumb = safe_https_url("https://www3.nhk.or.jp" + ep.get("image", "")) if ep.get("image", "").startswith("/") else safe_https_url(ep.get("image"))
                dur = ep.get("movie_duration")
                results.append({
                    "id": clean_id,
                    "title": str(title)[:280],
                    "channelID": "nhk_travel",
                    "channelName": str(pgm)[:100],
                    "publishedAt": iso_now(),
                    "durationSeconds": int(dur) if isinstance(dur, int) and dur > 0 else 1680,
                    "thumbnailURL": thumb,
                    "description": str(ep.get("description_clean") or "")[:900],
                    "evergreen": True,
                    "topics": ["culture", "travel"],
                    "language": "en",
                    "streamURL": f"https://nhkworld.webcdn.stream.ne.jp/www11/nhkworld-tv/domestic/263942/live_wa_s.m3u8",
                    "format": "hls",
                })
            return results
        # Fallback for ARTE/Lectures/PBS live mode uses curated public streams & feeds
        return list(SOURCE_VIDEOS.get(source_id, []))

    # --- VideoSource endpoints ----------------------------------------------

    def _to_wire_video(self, rec):
        out = {
            "id": rec["id"],
            "title": rec["title"],
            "channelID": rec.get("channelID"),
            "channelName": rec.get("channelName"),
            "publishedAt": rec.get("publishedAt"),
            "thumbnailURL": safe_https_url(rec.get("thumbnailURL")),
            "description": rec.get("description"),
            "isLive": bool(rec.get("isLive", False)),
            "evergreen": bool(rec.get("evergreen", False)),
        }
        if rec.get("durationSeconds") is not None:
            out["durationSeconds"] = rec["durationSeconds"]
        if rec.get("captionsLanguages"):
            out["captionsLanguages"] = rec["captionsLanguages"]
        if rec.get("externalURL"):
            out["externalURL"] = safe_https_url(rec.get("externalURL"))
        return out

    def video_feed(self, source_id, body):
        limit = min(max(1, int(body.get("limit", 40))), 100)
        offset = max(0, int(body.get("cursor") or 0))
        records = self._source_records(source_id)
        slice_items = records[offset : offset + limit]
        has_more = offset + limit < len(records)
        return {
            "items": [self._to_wire_video(r) for r in slice_items],
            "nextCursor": str(offset + limit) if has_more else None,
            "hasMore": has_more,
            "cacheSeconds": 300,
        }

    def video_search(self, source_id, body):
        query = (body.get("query") or "").strip().lower()
        if not query:
            raise ExtError(400, "bad_request", "query is required.")
        limit = min(max(1, int(body.get("limit", 25))), 100)
        offset = max(0, int(body.get("cursor") or 0))
        records = [
            r for r in self._source_records(source_id)
            if query in r["title"].lower()
            or query in (r.get("description") or "").lower()
            or query in (r.get("channelName") or "").lower()
        ]
        slice_items = records[offset : offset + limit]
        has_more = offset + limit < len(records)
        return {
            "items": [self._to_wire_video(r) for r in slice_items],
            "nextCursor": str(offset + limit) if has_more else None,
            "hasMore": has_more,
            "cacheSeconds": 300,
        }

    def video_channel(self, source_id, body):
        channel_id = (body.get("channelID") or "").strip()
        if not IDENTIFIER_RE.match(channel_id):
            raise ExtError(400, "invalid_identifier", "Invalid channelID.")
        limit = min(max(1, int(body.get("limit", 40))), 100)
        offset = max(0, int(body.get("cursor") or 0))
        records = [r for r in self._source_records(source_id) if r.get("channelID") == channel_id]
        spec = DESTINATION_SPECS.get(source_id, {})
        channel_meta = next((c for c in spec.get("channels", []) if c["id"] == channel_id), None)
        slice_items = records[offset : offset + limit]
        has_more = offset + limit < len(records)
        return {
            "channel": {
                "id": channel_id,
                "name": channel_meta["name"] if channel_meta else channel_id,
                "description": channel_meta["subtitle"] if channel_meta else None,
            },
            "items": [self._to_wire_video(r) for r in slice_items],
            "nextCursor": str(offset + limit) if has_more else None,
            "hasMore": has_more,
            "cacheSeconds": 300,
        }

    def video_resolve(self, source_id, body):
        video_id = (body.get("id") or "").strip()
        if not IDENTIFIER_RE.match(video_id):
            raise ExtError(400, "invalid_identifier", "Invalid video id.")
        records = self._source_records(source_id)
        match = next((r for r in records if r["id"] == video_id), None)
        if not match:
            raise ExtError(404, "not_found", f"Video {video_id} not found.")
        stream_url = safe_https_url(match.get("streamURL"))
        if not stream_url:
            raise ExtError(502, "upstream_unavailable", "No HTTPS stream available.")
        res = {
            "videoURL": stream_url,
            "format": match.get("format", "hls"),
            "isLive": bool(match.get("isLive", False)),
            "headers": {"User-Agent": USER_AGENT},
        }
        if match.get("durationSeconds") is not None:
            res["durationSeconds"] = match["durationSeconds"]
        if match.get("captions"):
            res["captions"] = match["captions"]
        return res

    # --- Catalog endpoints --------------------------------------------------

    def catalog(self, catalog_id, body):
        if catalog_id not in ANTHOLOGY_CATALOGS:
            raise ExtError(404, "not_found", f"Unknown catalog {catalog_id}.")
        kind = body.get("kind") or "tv"
        page = max(1, int(body.get("page", 1)))
        limit = min(max(1, int(body.get("limit", 40))), 100)
        matching = [item for item in ANTHOLOGY_CATALOGS[catalog_id]["items"] if item["mediaType"] == kind]
        chunk = matching[(page - 1) * limit : page * limit]
        return {"items": chunk, "hasMore": page * limit < len(matching), "cacheSeconds": 600}

    # --- Destination endpoints ----------------------------------------------

    def _to_dest_video_item(self, rec, source_id):
        vid = self._to_wire_video(rec)
        return {
            "id": rec["id"],
            "title": rec["title"],
            "subtitle": rec.get("channelName"),
            "imageURL": vid.get("thumbnailURL"),
            "badge": "LIVE" if rec.get("isLive") else None,
            "isLive": bool(rec.get("isLive", False)),
            "videoItem": vid,
            "target": {"kind": "video", "sourceID": source_id, "extensionID": "app.cargo.documentaries", "id": rec["id"]},
        }

    def _apply_filters(self, records, collection_id, facets, sort_id, query):
        out = list(records)
        if collection_id:
            if collection_id == "live":
                out = [r for r in out if r.get("isLive")]
            elif collection_id.startswith("topic:"):
                topic = collection_id.split(":", 1)[1]
                out = [r for r in out if topic in (r.get("topics") or [])]
            elif collection_id.startswith("broadcaster:"):
                broadcaster = collection_id.split(":", 1)[1]
                out = [r for r in out if r.get("broadcaster") == broadcaster]
        if "topic" in facets:
            topic = facets["topic"]
            out = [r for r in out if topic in (r.get("topics") or [])]
        if "broadcaster" in facets:
            br = facets["broadcaster"]
            out = [r for r in out if r.get("broadcaster") == br]
        if "language" in facets:
            lang = facets["language"]
            out = [r for r in out if r.get("language") == lang]
        if "duration" in facets:
            dur_key = facets["duration"]
            filtered = []
            for r in out:
                d = r.get("durationSeconds")
                if d is None:
                    continue
                if dur_key == "short" and d < 1800:
                    filtered.append(r)
                elif dur_key == "long" and 1800 <= d <= 5400:
                    filtered.append(r)
                elif dur_key == "feature" and d > 5400:
                    filtered.append(r)
            out = filtered
        q = (query or "").strip().lower()
        if q:
            out = [
                r for r in out
                if q in r["title"].lower()
                or q in (r.get("description") or "").lower()
                or q in (r.get("channelName") or "").lower()
            ]
        if sort_id == "newest":
            out.sort(key=lambda r: r.get("publishedAt") or "", reverse=True)
        elif sort_id == "longest":
            out.sort(key=lambda r: r.get("durationSeconds") or 0, reverse=True)
        return out

    def destination(self, dest_id, body):
        if dest_id not in self.active_destination_ids():
            raise ExtError(404, "not_found", f"Unknown destination {dest_id}.")
        spec = DESTINATION_SPECS[dest_id]
        collection_id = body.get("collectionID") or None
        facets = body.get("facets") if isinstance(body.get("facets"), dict) else {}
        sort_id = body.get("sort") or (spec["sorts"][0]["id"] if spec["sorts"] else None)
        query = body.get("query") or ""
        offset = max(0, int(body.get("cursor") or 0))
        limit = 24

        all_records = self._source_records(dest_id)
        filtered = self._apply_filters(all_records, collection_id, facets, sort_id, query)

        # Drill-down, filtered, searched, or explicitly sorted views render as a focused grid with breadcrumbs.
        if collection_id or facets or query.strip() or (sort_id and sort_id != spec["sorts"][0]["id"]):
            page_records = filtered[offset : offset + limit]
            has_more = offset + limit < len(filtered)
            heading = spec["name"]
            breadcrumbs = [{"title": spec["name"]}]
            if collection_id:
                tile_match = next((t for t in spec["tiles"] if t["collectionID"] == collection_id), None)
                heading = tile_match["title"] if tile_match else collection_id.split(":", 1)[-1].title()
                breadcrumbs.append({"collectionID": collection_id, "title": heading})
            elif query.strip():
                heading = f"Search: {query.strip()}"
            return {
                "title": heading,
                "subtitle": spec["tagline"],
                "breadcrumbs": breadcrumbs if len(breadcrumbs) > 1 else [],
                "sections": [
                    {
                        "type": "grid",
                        "id": collection_id or "filtered",
                        "title": heading,
                        "layout": "landscape",
                        "items": [self._to_dest_video_item(r, dest_id) for r in page_records],
                        "nextCursor": str(offset + limit) if has_more else None,
                        "hasMore": has_more,
                    }
                ],
            }

        # Root destination layout: spotlight hero, topic tiles, curated shelves, sub-channels.
        sections = []
        dest_items = [self._to_dest_video_item(r, dest_id) for r in all_records]
        if dest_items:
            sections.append(
                {
                    "type": "hero",
                    "id": "hero",
                    "title": dest_items[0]["title"],
                    "subtitle": all_records[0].get("description") or spec["tagline"],
                    "backdropURL": dest_items[0].get("imageURL"),
                    "heroItem": dest_items[0],
                }
            )
        if spec["tiles"]:
            sections.append({"type": "tiles", "id": "topics", "title": "Explore Topics", "tiles": spec["tiles"]})
        live_items = [self._to_dest_video_item(r, dest_id) for r in all_records if r.get("isLive")]
        if live_items:
            sections.append(
                {
                    "type": "shelf",
                    "id": "live-now",
                    "title": "Live Now",
                    "layout": "live",
                    "seeAllCollectionID": "live",
                    "items": live_items,
                }
            )
        vod_items = [self._to_dest_video_item(r, dest_id) for r in all_records if not r.get("isLive")]
        if vod_items:
            sections.append(
                {
                    "type": "shelf",
                    "id": "featured",
                    "title": f"Featured on {spec['name']}",
                    "layout": "landscape",
                    "items": vod_items,
                }
            )
        # If this destination anchors anthology TV episodes (e.g. PBS -> NOVA/Frontline, ARTE -> ARTE Docs), add a poster/episode shelf.
        anthology_key = {"pbs": "nova", "arte": "arte_docs"}.get(dest_id)
        if anthology_key and anthology_key in ANTHOLOGY_CATALOGS:
            cat = ANTHOLOGY_CATALOGS[anthology_key]
            sections.append(
                {
                    "type": "shelf",
                    "id": f"anthology-{anthology_key}",
                    "title": cat["meta"]["name"],
                    "subtitle": "Episodes",
                    "layout": "landscape",
                    "items": [
                        {
                            "id": f"{anthology_key}-{idx}",
                            "title": item.get("episodeTitle") or item["title"],
                            "subtitle": f"S{item['season']:02d}E{item['episode']:02d} · {item['runtimeMinutes']}m" if item.get("season") and item.get("episode") and item.get("runtimeMinutes") else item.get("subtitle"),
                            "imageURL": item.get("stillURL"),
                            "catalogItem": item,
                        }
                        for idx, item in enumerate(cat["items"])
                    ],
                }
            )
        if spec.get("channels"):
            sections.append({"type": "channels", "id": "channels", "title": "Program Streams", "channels": spec["channels"]})
        return {
            "title": spec["name"],
            "subtitle": spec["tagline"],
            "sections": sections,
        }


def make_handler(ext, token=None):
    routes = [
        ("GET", r"/manifest", lambda m, b: ext.manifest()),
        ("POST", r"/destinations/([A-Za-z0-9._-]+)", lambda m, b: ext.destination(m[1], b)),
        ("POST", r"/catalogs/([A-Za-z0-9._-]+)", lambda m, b: ext.catalog(m[1], b)),
        ("POST", r"/video/([A-Za-z0-9._-]+)/feed", lambda m, b: ext.video_feed(m[1], b)),
        ("POST", r"/video/([A-Za-z0-9._-]+)/search", lambda m, b: ext.video_search(m[1], b)),
        ("POST", r"/video/([A-Za-z0-9._-]+)/channel", lambda m, b: ext.video_channel(m[1], b)),
        ("POST", r"/video/([A-Za-z0-9._-]+)/resolve", lambda m, b: ext.video_resolve(m[1], b)),
    ]

    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def _handle(self, method):
            try:
                length = int(self.headers.get("Content-Length") or 0)
                if length > 65536:
                    raise ExtError(413, "too_large", "The request is too large.")
                raw = self.rfile.read(length) if length else b""
                if token:
                    auth = self.headers.get("Authorization") or ""
                    expected = f"Bearer {token}"
                    if not hmac.compare_digest(auth.encode("utf-8"), expected.encode("utf-8")):
                        raise ExtError(401, "unauthorized", "The bearer token is missing or wrong.")
                if self.headers.get("X-Cargo-Protocol") != "1":
                    raise ExtError(400, "unsupported_protocol", "Send X-Cargo-Protocol: 1.")
                for verb, pattern, route in routes:
                    match = re.fullmatch(pattern, self.path)
                    if verb == method and match:
                        body = json.loads(raw.decode("utf-8")) if raw else {}
                        if not isinstance(body, dict):
                            raise ExtError(400, "bad_request", "Expected a JSON object.")
                        self._reply(200, route(match, body))
                        return
                raise ExtError(404, "not_found", f"No route {method} {self.path}.")
            except ExtError as err:
                self._reply(err.status, err.body)
            except (ValueError, TypeError) as err:
                self._reply(400, {"error": {"code": "bad_request", "message": str(err), "retryable": False}})

        def _reply(self, status, body):
            data = json.dumps(body).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            self._handle("GET")

        def do_POST(self):
            self._handle("POST")

        def log_message(self, format, *args):
            pass

    return Handler


def serve(ext, host="127.0.0.1", port=41210, token=None):
    return http.server.ThreadingHTTPServer((host, port), make_handler(ext, token))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Public Documentaries cargo.ext.v1 extension.")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=41210)
    parser.add_argument("--enable-pbs", action="store_true", help="Include opt-in US-region PBS destination and catalogs feed.")
    parser.add_argument("--fixture-mode", action="store_true", help="Serve deterministic offline documentary fixtures.")
    parser.add_argument("--cache-ttl", type=int, default=900, help="Upstream response cache TTL in seconds.")
    args = parser.parse_args()
    extension = DocumentariesExtension(
        enable_pbs=args.enable_pbs,
        fixture_mode=args.fixture_mode,
        cache_ttl=args.cache_ttl,
    )
    print(f"Documentaries extension on http://{args.host}:{args.port}. Register with: cargoctl extensions add http://{args.host}:{args.port}")
    serve(extension, host=args.host, port=args.port, token=os.environ.get("CARGO_EXT_TOKEN")).serve_forever()
