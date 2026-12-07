#!/usr/bin/env python3
"""Contract test of the Watch Folder reference extension against cargo.ext.v1 (ADR 0004).

It starts the extension on a free loopback port with a temporary source folder and Inbox, sends
each request the way the resident's CargoExtensionClient sends it (bearer token,
X-Cargo-Protocol: 1, JSON body), and checks the answers against the rules of the Swift decoders
in CargoRemoteKit/CargoExtension.swift. It also checks the _Inbox handoff: subtitles beside the
film, no .part file left, and one Inbox scan per import. Standard library only.

    python3 Extensions/watch-folder/selftest.py
    python3 Extensions/watch-folder/selftest.py --write-fixture <file>   (refreshes the Kit fixture)
"""
import argparse, json, os, re, shutil, sys, tempfile, threading, time, urllib.error, urllib.request, uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cargo_ext_watch_folder as ext  # noqa: E402

TOKEN = "selftest-token"
IDENTIFIER = re.compile(r"^(?!.*\.\.)[A-Za-z0-9._-]{1,128}$")
ISO_DATE = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")  # Swift's .iso8601 refuses fractions.
TITLE = {"mediaType": "movie", "tmdbID": 10331, "imdbID": "tt0063350", "title": "Night of the Living Dead",
         "year": 1968, "season": None, "episode": None}


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def call(base, method, path, body=None, token=TOKEN, protocol="1"):
    request = urllib.request.Request(base + path, method=method, data=None if body is None else json.dumps(body).encode())
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    if protocol:
        request.add_header("X-Cargo-Protocol", protocol)
    request.add_header("Accept", "application/json")
    if body is not None:
        request.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return response.status, json.loads(response.read())
    except urllib.error.HTTPError as error:
        return error.code, json.loads(error.read())


def check_error(status, body, expected):
    check(status == expected, f"expected HTTP {expected}, got {status}")
    check(isinstance(body.get("error"), dict) and body["error"].get("code") and body["error"].get("message"),
          f"HTTP {status} needs the error envelope, got {body}")


def wait_for(base, job_id, states):
    for _ in range(200):
        jobs = {j["id"]: j for j in call(base, "GET", "/jobs")[1]["jobs"]}
        if jobs.get(job_id, {}).get("state") in states:
            return jobs[job_id]
        time.sleep(0.02)
    raise AssertionError(f"{job_id} did not reach {states}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write-fixture", help="write the answers to this JSON file")
    args = parser.parse_args()
    root = tempfile.mkdtemp(prefix="cargo-ext-selftest-")
    source, inbox = os.path.join(root, "source"), os.path.join(root, "_Inbox")
    os.makedirs(source), os.makedirs(inbox)
    film = "Night of the Living Dead (1968) tt0063350.mkv"
    with open(os.path.join(source, film), "wb") as f:
        f.write(os.urandom(256 * 1024))
    with open(os.path.join(source, "Night of the Living Dead (1968) tt0063350.en.srt"), "w") as f:
        f.write("1\n00:00:01,000 --> 00:00:02,000\nThey're coming to get you, Barbra.\n")
    with open(os.path.join(source, "Plan 9 from Outer Space (1957).mp4"), "wb") as f:
        f.write(os.urandom(64 * 1024))
    with open(os.path.join(source, "notes.txt"), "w") as f:
        f.write("not a film")
    scans, hook_log = os.path.join(root, "scans.txt"), os.path.join(root, "hooks.jsonl")
    scan = [sys.executable, "-c", f"open({scans!r}, 'a').write('scan\\n')"]
    folder = ext.WatchFolder(source, inbox, scan, hook_log, chunk_bytes=16 * 1024)
    server = ext.serve(folder, port=0, token=TOKEN)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}"
    fixture = {}
    try:
        # Headers and the error envelope.
        check_error(*call(base, "GET", "/manifest", token=None), 401)
        check_error(*call(base, "GET", "/manifest", token="wrong"), 401)
        check_error(*call(base, "GET", "/manifest", protocol="2"), 400)
        check_error(*call(base, "GET", "/nothing"), 404)

        # GET /manifest
        status, manifest = call(base, "GET", "/manifest")
        check(status == 200 and manifest["protocolVersion"] == 1, "manifest needs protocolVersion 1")
        check(IDENTIFIER.match(manifest["id"]) and manifest["name"] and manifest["version"], "manifest id, name, version")
        caps = manifest["capabilities"]
        for item in caps["catalogs"] + caps["titleActions"]:
            check(IDENTIFIER.match(item["id"]), f"{item['id']} is not a valid identifier")
            check(set(item["kinds"]) <= {"movie", "tv"}, "kinds are movie or tv")
        check(caps["titleActions"][0]["mode"] in ("picker", "immediate"), "mode is picker or immediate")
        check(caps["jobs"]["pollIntervalSeconds"] >= 5, "poll interval is 5 s or more")
        check(set(caps["hooks"]) <= {"library.imported", "playback.started", "playback.paused", "playback.stopped",
                                     "playback.completed", "watchlist.added", "watchlist.removed"}, "known hooks")
        fixture["manifest"] = manifest

        # POST /catalogs/{id}
        status, catalog = call(base, "POST", "/catalogs/folder", {"kind": "movie", "page": 1, "limit": 40})
        check(status == 200 and catalog["hasMore"] is False, "one page of films")
        check([i["title"] for i in catalog["items"]] == ["Night of the Living Dead", "Plan 9 from Outer Space"],
              f"catalog lists the two films only, got {catalog['items']}")
        check(catalog["items"][0]["imdbID"] == "tt0063350" and catalog["items"][0]["year"] == 1968, "IMDb ID and year")
        check(call(base, "POST", "/catalogs/folder", {"kind": "movie", "page": 1, "limit": 1})[1]["hasMore"], "hasMore")
        check(call(base, "POST", "/catalogs/folder", {"kind": "tv", "page": 1, "limit": 40})[1]["items"] == [], "no tv")
        check_error(*call(base, "POST", "/catalogs/other", {"kind": "movie", "page": 1, "limit": 40}), 404)
        fixture["catalog"] = catalog

        # POST /actions/{id}/options
        status, options = call(base, "POST", "/actions/import/options", {"title": TITLE})
        check(status == 200 and len(options["options"]) == 1, f"one option, got {options}")
        option = options["options"][0]
        check(IDENTIFIER.match(option["id"]) and option["recommended"] is True, "option id and recommended")
        check(option["badges"] == ["MKV", "Subtitles"], f"badges, got {option['badges']}")
        other = dict(TITLE, imdbID=None, tmdbID=None, title="Arrival", year=2016)
        empty = call(base, "POST", "/actions/import/options", {"title": other})[1]
        check(empty["options"] == [] and empty["emptyMessage"], "no match gives emptyMessage")
        fixture["options"] = options

        # POST /actions/{id}/run, the job and the _Inbox handoff.
        request_id = str(uuid.uuid4()).upper()  # Swift encodes a UUID in upper case.
        run_body = {"requestID": request_id, "title": TITLE, "optionID": option["id"]}
        status, run = call(base, "POST", "/actions/import/run", run_body)
        check(status == 200 and run["outcome"] == "accepted" and IDENTIFIER.match(run["jobID"]), f"run, got {run}")
        check(call(base, "POST", "/actions/import/run", run_body)[1] == run, "the request ID is an idempotency key")
        job = wait_for(base, run["jobID"], {"completed"})
        check(job["progress"] == 1.0 and ISO_DATE.match(job["updatedAt"]), f"completed job, got {job}")
        check(job["titleRef"] == TITLE and job["actions"] == ["remove"], "job keeps the title and allows remove")
        names = sorted(os.listdir(inbox))
        check(names == ["Night of the Living Dead (1968) tt0063350.en.srt", film], f"Inbox holds {names}")
        with open(os.path.join(inbox, film), "rb") as a, open(os.path.join(source, film), "rb") as b:
            check(a.read() == b.read(), "the copy is complete")
        check(open(scans).read() == "scan\n", "one Inbox scan after the import")
        again = call(base, "POST", "/actions/import/run", dict(run_body, requestID=str(uuid.uuid4()).upper()))[1]
        check(again["outcome"] == "alreadyAvailable", f"second import, got {again}")
        fixture["run"], fixture["jobs"] = run, call(base, "GET", "/jobs")[1]

        # POST /jobs/{id}/action: cancel, retry, remove.
        plan9 = call(base, "POST", "/actions/import/options", {"title": dict(other, title="Plan 9 from Outer Space", year=1957)})[1]
        folder.chunk_bytes, folder.chunk_delay = 1024, 0.01
        slow = call(base, "POST", "/actions/import/run",
                    {"requestID": str(uuid.uuid4()).upper(), "title": TITLE, "optionID": plan9["options"][0]["id"]})[1]
        wait_for(base, slow["jobID"], {"running"})
        check(call(base, "POST", f"/jobs/{slow['jobID']}/action", {"action": "cancel"}) == (200, {"ok": True}), "cancel")
        failed = wait_for(base, slow["jobID"], {"failed"})
        check(failed["actions"] == ["retry", "remove"] and failed["errorMessage"], f"cancelled job, got {failed}")
        check(not any(n.endswith(".part") for n in os.listdir(inbox)), "cancel removes the .part file")
        check_error(*call(base, "POST", f"/jobs/{slow['jobID']}/action", {"action": "cancel"}), 409)
        folder.chunk_delay = 0
        check(call(base, "POST", f"/jobs/{slow['jobID']}/action", {"action": "retry"})[0] == 200, "retry")
        wait_for(base, slow["jobID"], {"completed"})
        fixture["jobAction"] = call(base, "POST", f"/jobs/{slow['jobID']}/action", {"action": "remove"})[1]
        check(slow["jobID"] not in [j["id"] for j in call(base, "GET", "/jobs")[1]["jobs"]], "remove drops the job")
        check_error(*call(base, "POST", "/jobs/job_99/action", {"action": "remove"}), 404)

        # POST /hooks: the playback hooks (#428) and the older ones, each logged as sent. The
        # last one is an episode, the way the resident sends it for a series.
        episode_title = dict(TITLE, mediaType="tv", season=1, episode=2)
        sent = []
        for event, title, episode, item in [
            ("playback.started", TITLE, None, "movie:Night-of-the-Living-Dead-1968"),
            ("playback.paused", TITLE, None, "movie:Night-of-the-Living-Dead-1968"),
            ("playback.stopped", TITLE, None, "movie:Night-of-the-Living-Dead-1968"),
            ("playback.completed", TITLE, None, "movie:Night-of-the-Living-Dead-1968"),
            ("playback.started", episode_title, {"season": 1, "episode": 2}, "show:Night-Show-1968"),
        ]:
            hook = {"eventID": str(uuid.uuid4()).upper(), "event": event, "occurredAt": "2026-12-03T13:30:00Z",
                    "title": title, "episode": episode, "libraryItemID": item}
            check(call(base, "POST", "/hooks", hook) == (200, {"ok": True}), f"{event} accepted")
            sent.append(hook)
        logged = [json.loads(line) for line in open(hook_log).read().splitlines()]
        check(logged == sent, "every hook logged in order")
        check({h["event"] for h in logged} >= {"playback.started", "playback.paused", "playback.stopped"},
              "the three playback hooks are logged")
        fixture["hooks"] = sent
    finally:
        server.shutdown()
        shutil.rmtree(root, ignore_errors=True)
    if args.write_fixture:
        with open(args.write_fixture, "w") as f:
            json.dump(fixture, f, indent=2, sort_keys=True)
            f.write("\n")
    print("watch-folder extension: cargo.ext.v1 contract OK")


if __name__ == "__main__":
    main()
