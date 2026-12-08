#!/usr/bin/env python3
"""Contract test for the Documentaries reference cargo.ext.v1 extension (#451).

Runs cargo_ext_documentaries in offline fixture mode on a free loopback port,
verifies every manifest capability, destination page, drill-down collection,
facet filter, search query, video source (feed/search/channel/resolve), anthology
catalog, auth check, and invalid identifier error, using Python stdlib only.

    python3 Extensions/documentaries/selftest.py
    python3 Extensions/documentaries/selftest.py --write-fixture <path>
"""
import argparse
import json
import os
import re
import sys
import threading
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cargo_ext_documentaries as doc_ext  # noqa: E402

TOKEN = "doc-selftest-token"
IDENTIFIER = re.compile(r"^(?!.*\.\.)[A-Za-z0-9._-]{1,64}$")


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def call(base, method, path, body=None, token=TOKEN, protocol="1"):
    data = None if body is None else json.dumps(body).encode("utf-8")
    req = urllib.request.Request(base + path, method=method, data=data)
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    if protocol:
        req.add_header("X-Cargo-Protocol", protocol)
    req.add_header("Accept", "application/json")
    if body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as err:
        return err.code, json.loads(err.read().decode("utf-8"))


def check_error(status, body, expected):
    check(status == expected, f"expected HTTP {expected}, got {status}: {body}")
    check(isinstance(body.get("error"), dict) and body["error"].get("code") and body["error"].get("message"), f"missing error envelope: {body}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write-fixture", help="Write verified wire responses to this JSON file.")
    args = parser.parse_args()

    # Check PBS is excluded unless opt-in flag is set.
    default_ext = doc_ext.DocumentariesExtension(enable_pbs=False, fixture_mode=True)
    default_ids = [d["id"] for d in default_ext.manifest()["capabilities"]["destinations"]]
    check("pbs" not in default_ids and "arte" in default_ids, f"unexpected default destinations: {default_ids}")

    # Run full server with PBS enabled in offline fixture mode.
    ext = doc_ext.DocumentariesExtension(enable_pbs=True, fixture_mode=True)
    server = doc_ext.serve(ext, host="127.0.0.1", port=0, token=TOKEN)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    fixture = {}

    try:
        check_error(*call(base, "GET", "/manifest", token=None), 401)
        check_error(*call(base, "GET", "/manifest", token="wrong"), 401)
        check_error(*call(base, "GET", "/manifest", protocol="2"), 400)
        check_error(*call(base, "GET", "/unknown"), 404)

        status, manifest = call(base, "GET", "/manifest")
        check(status == 200 and manifest["protocolVersion"] == 1, f"bad manifest: {manifest}")
        caps = manifest["capabilities"]
        dest_ids = [d["id"] for d in caps["destinations"]]
        check(dest_ids == ["arte", "nhk", "mediathek", "archive", "lectures", "pbs"], f"destinations mismatch: {dest_ids}")
        for dest in caps["destinations"]:
            check(IDENTIFIER.match(dest["id"]), f"bad dest id {dest['id']}")
        fixture["manifest"] = manifest

        # Root destination page (ARTE)
        status, arte_root = call(base, "POST", "/destinations/arte", {})
        check(status == 200 and arte_root["title"] == "ARTE.tv", f"arte root failed: {arte_root}")
        section_types = [s["type"] for s in arte_root["sections"]]
        check("hero" in section_types and "tiles" in section_types and "shelf" in section_types and "channels" in section_types, f"missing sections: {section_types}")
        fixture["destinationRoot"] = arte_root

        # Collection drill-down + breadcrumbs
        status, arte_science = call(base, "POST", "/destinations/arte", {"collectionID": "topic:science"})
        check(status == 200 and len(arte_science["breadcrumbs"]) == 2, f"breadcrumbs missing: {arte_science}")
        check(arte_science["sections"][0]["type"] == "grid" and len(arte_science["sections"][0]["items"]) >= 1, "science grid empty")
        fixture["destinationCollection"] = arte_science

        # Facet + sort + scoped query
        status, filtered = call(base, "POST", "/destinations/arte", {"facets": {"language": "de"}, "sort": "longest", "query": "Samarkand"})
        check(status == 200 and len(filtered["sections"][0]["items"]) == 1, f"filtered query mismatch: {filtered}")
        check(filtered["sections"][0]["items"][0]["id"] == "arte_silkroad_02", "wrong filtered item")

        # Opt-in PBS destination
        status, pbs_root = call(base, "POST", "/destinations/pbs", {})
        check(status == 200 and pbs_root["title"] == "PBS", f"pbs destination failed: {pbs_root}")

        # Unknown / invalid identifiers
        check_error(*call(base, "POST", "/destinations/missing", {}), 404)
        check_error(*call(base, "POST", "/video/arte/channel", {"channelID": "../bad"}), 400)

        # Video feed / search / channel / resolve
        status, feed = call(base, "POST", "/video/arte/feed", {"limit": 10})
        check(status == 200 and len(feed["items"]) >= 3, f"feed failed: {feed}")
        fixture["videoFeed"] = feed

        status, search = call(base, "POST", "/video/arte/search", {"query": "quantum"})
        check(status == 200 and [i["id"] for i in search["items"]] == ["arte_quantum_01"], f"search failed: {search}")
        fixture["videoSearch"] = search

        status, channel = call(base, "POST", "/video/arte/channel", {"channelID": "arte_science"})
        check(status == 200 and channel["channel"]["name"] == "ARTE Science", f"channel failed: {channel}")
        fixture["videoChannel"] = channel

        status, resolved = call(base, "POST", "/video/arte/resolve", {"id": "arte_quantum_01"})
        check(status == 200 and resolved["videoURL"].startswith("https://") and resolved["format"] == "hls", f"resolve failed: {resolved}")
        fixture["videoResolve"] = resolved

        # Anthology episode catalog (PBS NOVA)
        status, nova = call(base, "POST", "/catalogs/nova", {"kind": "tv", "page": 1, "limit": 20})
        check(status == 200 and len(nova["items"]) == 3 and nova["items"][0]["episodeTitle"] == "Black Hole Apocalypse", f"nova catalog failed: {nova}")
        fixture["anthologyCatalog"] = nova
    finally:
        server.shutdown()

    if args.write_fixture:
        with open(args.write_fixture, "w", encoding="utf-8") as f:
            json.dump(fixture, f, indent=2, sort_keys=True)
            f.write("\n")

    print("documentaries extension: cargo.ext.v1 contract OK")


if __name__ == "__main__":
    main()
