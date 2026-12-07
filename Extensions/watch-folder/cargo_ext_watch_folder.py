#!/usr/bin/env python3
"""Watch Folder: the reference cargo.ext.v1 extension (docs/adr/0004-generalization-and-extensions.md).

It lists the films in a source folder as a Discover catalog, offers them as options for an
Import title action, copies a chosen film into Cargo's _Inbox as a job, and logs the hooks that
Cargo sends. Python 3.9 or later, standard library only.

    python3 cargo_ext_watch_folder.py --source ~/Films --inbox /Volumes/Media/Video/_Inbox
    cargoctl extensions add http://127.0.0.1:41200

A film is a video file named "Title (Year).mkv". An IMDb ID such as tt0063350 in the name is sent
too. Subtitles named "<same name>.en.srt" or "<same name>.srt" go along with the film. The copy
writes "<name>.part", renames it when it is complete, then runs `cargoctl inbox scan`
(--scan-command, "" for none). Set CARGO_EXT_TOKEN to require a bearer token.
"""
import argparse, hashlib, http.server, json, os, re, shlex, shutil, subprocess, threading, time

VIDEO = {".avi", ".m4v", ".mkv", ".mov", ".mp4", ".mpeg", ".mpg", ".ts", ".webm", ".wmv"}
MANIFEST = {
    "protocolVersion": 1, "id": "app.cargo.watch-folder", "name": "Watch Folder", "version": "1.0.0",
    "description": "Films in a folder on this Mac, imported into the Cargo Inbox.",
    "capabilities": {
        "catalogs": [{"id": "folder", "name": "Watch Folder", "kinds": ["movie"]}],
        "titleActions": [{"id": "import", "label": "Import", "symbol": "square.and.arrow.down", "kinds": ["movie"],
                          "mode": "picker", "supportsSeasonScope": False, "supportsEpisodeScope": False}],
        "jobs": {"enabled": True, "pollIntervalSeconds": 5},
        "hooks": ["library.imported", "playback.started", "playback.paused", "playback.stopped",
                  "playback.completed", "watchlist.added", "watchlist.removed"]}}


def now():  # ISO 8601 with no fractional seconds: the form Swift's .iso8601 decoder reads.
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def size(n):
    return f"{n / 1e9:.1f} GB" if n >= 1e9 else f"{max(1, round(n / 1e6))} MB"


def key(text):
    return re.sub(r"[^a-z0-9]", "", (text or "").lower())


class Error(Exception):
    def __init__(self, status, code, message, retryable=False):
        super().__init__(message)
        self.status, self.body = status, {"error": {"code": code, "message": message, "retryable": retryable}}


class WatchFolder:
    def __init__(self, source, inbox, scan_command, hook_log=None, chunk_bytes=1 << 20, chunk_delay=0.0):
        self.source, self.inbox, self.scan_command, self.hook_log = source, inbox, scan_command, hook_log
        self.chunk_bytes, self.chunk_delay = chunk_bytes, chunk_delay
        self.lock, self.jobs, self.runs, self.next_job = threading.Lock(), {}, {}, 1

    def films(self):
        films = []
        for name in sorted(os.listdir(self.source)):
            stem, ext = os.path.splitext(name)
            if ext.lower() not in VIDEO or name.startswith("."):
                continue
            match = re.match(r"^(?P<title>.+?)\s*\((?P<year>\d{4})\)", stem)
            imdb = re.search(r"\b(tt\d{7,9})\b", stem)
            title = match["title"] if match else re.sub(r"[._]+", " ", stem).strip()
            subs = [n for n in os.listdir(self.source) if n.startswith(stem + ".") and n.lower().endswith((".srt", ".vtt"))]
            films.append({"name": name, "title": title, "year": int(match["year"]) if match else None,
                          "imdbID": imdb[1] if imdb else None, "subs": sorted(subs),
                          "id": "f" + hashlib.sha1(name.encode()).hexdigest()[:16],
                          "size": os.path.getsize(os.path.join(self.source, name))})
        return films

    def catalog(self, body):
        page, limit = max(1, int(body.get("page", 1))), min(max(1, int(body.get("limit", 40))), 100)
        films = self.films() if body.get("kind") == "movie" else []
        items = [{"mediaType": "movie", "imdbID": f["imdbID"], "title": f["title"], "year": f["year"],
                  "subtitle": f"{size(f['size'])} in the watch folder"} for f in films]
        return {"items": items[(page - 1) * limit:page * limit], "hasMore": page * limit < len(items), "cacheSeconds": 60}

    def matches(self, ref):
        return [f for f in self.films()
                if (ref.get("imdbID") and ref["imdbID"] == f["imdbID"])
                or (key(ref.get("title")) == key(f["title"]) and ref.get("year") in (None, f["year"]))]

    def options(self, body):
        options = [{"id": f["id"], "title": f["name"], "subtitle": size(f["size"]),
                    "badges": [os.path.splitext(f["name"])[1][1:].upper()] + (["Subtitles"] if f["subs"] else []),
                    "recommended": i == 0} for i, f in enumerate(self.matches(body.get("title") or {}))]
        return {"options": options, "emptyMessage": "No film in the watch folder matches this title."}

    def run(self, body):
        with self.lock:
            if body.get("requestID") in self.runs:  # The request ID is an idempotency key.
                return self.runs[body["requestID"]]
        film = next((f for f in self.films() if f["id"] == body.get("optionID")), None)
        if film is None:
            return {"outcome": "unavailable", "message": "That file is no longer in the watch folder."}
        if os.path.exists(os.path.join(self.inbox, film["name"])):
            return {"outcome": "alreadyAvailable", "message": "The Inbox already has this file."}
        with self.lock:
            job_id, self.next_job = f"job_{self.next_job}", self.next_job + 1
            self.jobs[job_id] = {"id": job_id, "title": film["title"], "film": film, "titleRef": body.get("title")}
            response = {"outcome": "accepted", "message": "Importing into the Inbox.", "jobID": job_id}
            self.runs[body.get("requestID")] = response
        self.start(job_id)
        return response

    def start(self, job_id):
        self.update(job_id, state="queued", progress=0.0, stageLabel="Queued", errorMessage=None, cancel=threading.Event())
        threading.Thread(target=self.copy, args=(job_id,), daemon=True).start()

    def update(self, job_id, **fields):
        with self.lock:
            self.jobs[job_id].update(fields, updatedAt=now())

    def copy(self, job_id):
        job = self.jobs[job_id]
        film, cancel = job["film"], job["cancel"]
        part = os.path.join(self.inbox, film["name"] + ".part")
        try:
            for sub in film["subs"]:  # Sidecars first, so the scan finds them beside the film.
                shutil.copyfile(os.path.join(self.source, sub), os.path.join(self.inbox, sub + ".part"))
                os.replace(os.path.join(self.inbox, sub + ".part"), os.path.join(self.inbox, sub))
            done = 0
            with open(os.path.join(self.source, film["name"]), "rb") as src, open(part, "wb") as dst:
                while chunk := src.read(self.chunk_bytes):
                    if cancel.is_set():
                        raise InterruptedError("Cancelled.")
                    dst.write(chunk)
                    done += len(chunk)
                    progress = done / max(film["size"], 1)
                    self.update(job_id, state="running", progress=progress, stageLabel=f"Importing {int(progress * 100)}%")
                    time.sleep(self.chunk_delay)
            os.replace(part, os.path.join(self.inbox, film["name"]))  # Cargo ignores .part until this rename.
        except (OSError, InterruptedError) as error:
            if os.path.exists(part):
                os.remove(part)
            return self.update(job_id, state="failed", stageLabel="Failed", errorMessage=str(error) or "The copy failed.")
        if self.scan_command:
            try:
                subprocess.run(self.scan_command, check=True, capture_output=True, timeout=60)
            except (OSError, subprocess.SubprocessError):
                return self.update(job_id, state="attention", progress=1.0, stageLabel="In Inbox",
                                   errorMessage="The file is in the Inbox, but the Inbox scan failed.")
        self.update(job_id, state="completed", progress=1.0, stageLabel="In Inbox")

    def job_list(self):
        actions = {"queued": ["cancel"], "running": ["cancel"], "failed": ["retry", "remove"]}
        with self.lock:
            return {"jobs": [{"id": j["id"], "title": j["title"], "subtitle": j["film"]["name"], "state": j["state"],
                              "progress": j["progress"], "stageLabel": j["stageLabel"], "titleRef": j["titleRef"],
                              "actions": actions.get(j["state"], ["remove"]), "updatedAt": j["updatedAt"],
                              "errorMessage": j["errorMessage"]} for j in self.jobs.values()]}

    def job_action(self, job_id, body):
        job, action = self.jobs.get(job_id), body.get("action")
        if job is None:
            raise Error(404, "not_found", "No job has that ID.")
        active = job["state"] in ("queued", "running")
        if action == "cancel" and active:
            job["cancel"].set()
        elif action == "retry" and job["state"] == "failed":
            self.start(job_id)
        elif action == "remove" and not active:
            with self.lock:
                del self.jobs[job_id]
        else:
            raise Error(409, "invalid_action", f"The job cannot {action} now.")
        return {"ok": True}

    def hook(self, body):
        if self.hook_log:
            with self.lock, open(self.hook_log, "a") as log:
                log.write(json.dumps(body) + "\n")
        return {"ok": True}


def handler(ext, token):
    routes = [("GET", r"/manifest", lambda m, b: MANIFEST), ("POST", r"/catalogs/folder", lambda m, b: ext.catalog(b)),
              ("POST", r"/actions/import/options", lambda m, b: ext.options(b)),
              ("POST", r"/actions/import/run", lambda m, b: ext.run(b)), ("GET", r"/jobs", lambda m, b: ext.job_list()),
              ("POST", r"/jobs/([A-Za-z0-9._-]+)/action", lambda m, b: ext.job_action(m[1], b)),
              ("POST", r"/hooks", lambda m, b: ext.hook(b))]

    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def handle_route(self, method):
            try:
                length = int(self.headers.get("Content-Length") or 0)
                if length > 65536:
                    raise Error(413, "too_large", "The request is too large.")
                raw = self.rfile.read(length) if length else b""
                if token and self.headers.get("Authorization") != f"Bearer {token}":
                    raise Error(401, "unauthorized", "The bearer token is missing or wrong.")
                if self.headers.get("X-Cargo-Protocol") != "1":
                    raise Error(400, "unsupported_protocol", "Send X-Cargo-Protocol: 1.")
                for verb, pattern, route in routes:
                    if verb == method and (match := re.fullmatch(pattern, self.path)):
                        body = json.loads(raw) if raw else {}
                        self.reply(200, route(match, body if isinstance(body, dict) else {}))
                        return
                raise Error(404, "not_found", f"No route {method} {self.path}.")
            except Error as error:
                self.reply(error.status, error.body)
            except (ValueError, TypeError) as error:
                self.reply(400, {"error": {"code": "bad_request", "message": str(error), "retryable": False}})

        def reply(self, status, body):
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            self.handle_route("GET")

        def do_POST(self):
            self.handle_route("POST")

        def log_message(self, format, *args):
            pass

    return Handler


def serve(ext, host="127.0.0.1", port=41200, token=None):
    return http.server.ThreadingHTTPServer((host, port), handler(ext, token))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Watch Folder, the reference cargo.ext.v1 extension.")
    parser.add_argument("--source", required=True, help="the folder with the films to offer")
    parser.add_argument("--inbox", required=True, help="Cargo's Inbox folder (library folder + /_Inbox)")
    parser.add_argument("--port", type=int, default=41200)
    parser.add_argument("--hook-log", help="append each hook Cargo sends to this file, one JSON line each")
    parser.add_argument("--scan-command", default="cargoctl inbox scan", help='run after each import; "" for none')
    args = parser.parse_args()
    ext = WatchFolder(os.path.expanduser(args.source), os.path.expanduser(args.inbox),
                      shlex.split(args.scan_command), args.hook_log)
    print(f"Watch Folder on http://127.0.0.1:{args.port}. Add it with: cargoctl extensions add http://127.0.0.1:{args.port}")
    serve(ext, port=args.port, token=os.environ.get("CARGO_EXT_TOKEN")).serve_forever()
