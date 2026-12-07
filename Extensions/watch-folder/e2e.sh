#!/usr/bin/env bash
# End-to-end run of the Watch Folder reference extension against the live Mac resident, through
# cargoctl only (ADR 0004, #397). It registers the extension, reads its catalog, asks for the
# options of the first film, runs the import, follows the job until the film is in the Inbox,
# waits for the library.imported hook, then removes the job and the extension.
#
#   Extensions/watch-folder/e2e.sh --source <folder with "Title (Year).mkv">
#
# The import is real: the film goes into the resident's Inbox, and the Inbox scan organizes it
# when the settings allow. Use a small public-domain film. Needs Cargo running with cargoctl
# extensions catalog|options|run (#397) and python3. Port 41297 (--port to change).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source_dir="" port=41297
while (($#)); do
  case "$1" in
    --source) source_dir="${2:?--source takes a folder}"; shift ;;
    --port) port="${2:?--port takes a number}"; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "e2e: unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
[[ -d "$source_dir" ]] || { echo "e2e: give --source <folder>" >&2; exit 2; }

json() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
step() { echo "e2e: $1"; }

inbox="$(cargoctl settings | json 'd["settings"]["library.folder"] + "/" + d["settings"]["library.inbox-folder"]')"
[[ -d "$inbox" ]] || { echo "e2e: the Inbox $inbox does not exist" >&2; exit 1; }
work="$(mktemp -d)"
hooks="$work/hooks.jsonl"
python3 "$here/cargo_ext_watch_folder.py" --source "$source_dir" --inbox "$inbox" --port "$port" --hook-log "$hooks" &
server=$!
ext="app.cargo.watch-folder"
cleanup() {
  cargoctl extensions remove "$ext" >/dev/null 2>&1 || true
  kill "$server" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
sleep 1

step "GET /manifest: cargoctl extensions add"
cargoctl extensions add "http://127.0.0.1:$port" >/dev/null
cargoctl extensions | json "[e for e in d if e['id'] == '$ext'][0]['online']" | grep -qx True

step "POST /catalogs/folder: cargoctl extensions catalog"
cargoctl extensions catalog "$ext:folder" movie --limit 10 > "$work/catalog.json"
title="$(json 'd["items"][0]["title"]' < "$work/catalog.json")"
year="$(json 'd["items"][0].get("year") or ""' < "$work/catalog.json")"
imdb="$(json 'd["items"][0].get("imdbID") or ""' < "$work/catalog.json")"
flags=(--title "$title")
[[ -n "$year" ]] && flags+=(--year "$year")
[[ -n "$imdb" ]] && flags+=(--imdb "$imdb")
echo "  first film: $title ${year:+($year)}"

step "POST /actions/import/options: cargoctl extensions options"
option="$(cargoctl extensions options "$ext:import" movie "${flags[@]}" | json 'd["options"][0]["id"]')"

step "POST /actions/import/run: cargoctl extensions run"
cargoctl extensions run "$ext:import" movie "${flags[@]}" --option "$option" > "$work/run.json"
outcome="$(json 'd["outcome"]' < "$work/run.json")"
[[ "$outcome" == accepted ]] || { echo "e2e: run answered $outcome: $(cat "$work/run.json")" >&2; exit 1; }
job="$(json 'd["jobID"]' < "$work/run.json")"

step "GET /jobs: cargoctl extensions jobs, until $job completes"
state=""
for _ in $(seq 1 600); do
  state="$(cargoctl extensions jobs | json "next((j['state'] for j in d if j['jobID'] == '$job'), 'missing')")"
  [[ "$state" == completed || "$state" == failed || "$state" == attention ]] && break
  sleep 1
done
[[ "$state" == completed ]] || { echo "e2e: job $job ended as $state" >&2; cargoctl extensions jobs >&2; exit 1; }

step "_Inbox handoff: no .part file left, Inbox scan ran"
if find "$inbox" -name '*.part' -newer "$work/run.json" | grep -q .; then
  echo "e2e: a .part file is still in $inbox" >&2; exit 1
fi
cargoctl inbox --limit 5

step "POST /hooks: wait up to 60 s for library.imported"
for _ in $(seq 1 60); do
  grep -q '"library.imported"' "$hooks" 2>/dev/null && break
  sleep 1
done
if grep -q '"library.imported"' "$hooks" 2>/dev/null; then
  echo "  library.imported arrived"
else
  echo "  no library.imported: the film waits in the Inbox (check cargoctl inbox and the automation settings)"
fi

step "POST /jobs/$job/action: cargoctl extensions job remove"
cargoctl extensions job "$ext:$job" remove >/dev/null
step "OK"
