#!/bin/sh
#
# mostplayed.sh - export an osu! user's "most played" beatmaps to a CSV file.
# For macOS and Linux. The Windows version is mostplayed.ps1; both produce
# the same files.
#
# Run it with:  sh mostplayed.sh [-m MODE] [-n MAX] [-o FILE] [USER]
# and see usage() just below for what each option means.
#
# Needs: curl and jq. If jq is missing the script offers to install it.
#
# Credentials: the osu! API needs an OAuth application, which is free and
# takes a minute to create in your osu! account settings. The script asks for
# its client ID and secret on first run and can save them next to itself in
# mostplayed.config. You can also set OSU_CLIENT_ID, OSU_CLIENT_SECRET and
# OSU_USER as environment variables, which take priority over the file.
#
# Speed: osu! asks for no more than one request per second. The list of
# beatmaps comes 100 at a time and their details 50 at a time, so the quick
# export takes minutes. Scores can only be fetched one beatmap per request,
# so the full exports take about a second per beatmap.
#
# Stopping and continuing: a full export can be stopped with Ctrl+C, or cut
# off by a crash or a closed window. Run the same command again and it picks
# up where it stopped. It keeps its place in a ".work" file next to the
# output, which it removes when the export finishes.

set -eu

usage() {
  cat <<'EOF'
Usage: sh mostplayed.sh [-m MODE] [-n MAX] [-o FILE] [USER]

  USER      osu! username or numeric user ID
  -m MODE   quick  play counts and beatmap details only (minutes)
            best   also the user's best score on each beatmap (hours)
            all    as "best", plus a second file with every score the user
                   has on each beatmap (hours)
            Without -m the script asks.
  -n MAX    stop after MAX beatmaps (handy for a quick test)
  -o FILE   output file (default: most_played.csv in the current folder)
  -h        show this help
EOF
}

BASE_URL="${OSU_BASE_URL:-https://osu.ppy.sh}"   # only overridden for testing
API="$BASE_URL/api/v2"
API_VERSION=20220705                             # the current score format
LIST_PAGE_SIZE=100                               # most the API returns per page of the list
DETAIL_BATCH_SIZE=50                             # most beatmaps the API describes per request
REQUEST_DELAY="${OSU_REQUEST_DELAY:-1}"          # seconds to wait after every request
MAX_RETRIES=5

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
CONFIG_FILE="$SCRIPT_DIR/mostplayed.config"
TOOLS_DIR="$SCRIPT_DIR/.tools"
TAB=$(printf '\t')
WORK_MAGIC="#mostplayed-work-1"

BEATMAP_COLUMNS="count,artist,title,version,mode,status,difficulty_rating,bpm,total_length,hit_length,cs,ar,od,hp,beatmap_max_combo,count_circles,count_sliders,count_spinners,mapper,mapper_id,creator,creator_id,artist_unicode,title_unicode,source,genre,language,tags,submitted_date,ranked_date,last_updated,favourite_count,beatmap_playcount,beatmap_passcount,beatmapset_id,beatmap_id,checksum,url"
SCORE_COLUMNS="ended_at,mods,rank,accuracy,pp,max_combo,is_perfect_combo,total_score,legacy_total_score,perfect,great,good,ok,meh,miss"
SCORE_TAIL_COLUMNS="has_replay,score_id,score_url"
# In the main file the score columns are: SCORE_COLUMNS, position, SCORE_TAIL_COLUMNS.
# This is what they look like when there is no score: just the commas.
EMPTY_SCORE=$(printf '%s' "$SCORE_COLUMNS,position,$SCORE_TAIL_COLUMNS" | tr -cd ',')

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

log() { printf '%s\n' "$*" >&2; }
die() { log "Error: $*"; exit 1; }

# ask_yes_no QUESTION DEFAULT(y or n)
ask_yes_no() {
  if [ "$2" = y ]; then printf '%s [Y/n] ' "$1" >&2; else printf '%s [y/N] ' "$1" >&2; fi
  read -r reply || reply=
  case $reply in
    [Yy]*) return 0 ;;
    [Nn]*) return 1 ;;
    *) [ "$2" = y ] ;;
  esac
}

# Read one KEY=value setting from the config file (empty if not there).
cfg_get() {
  [ -f "$CONFIG_FILE" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CONFIG_FILE" |
    tail -n 1 | tr -d '\r' | sed 's/[[:space:]]*$//'
}

# Turn a number of requests into a rough duration, e.g. "about 4 minutes".
estimate() {
  minutes=$((($1 * 13 / 10 + 59) / 60))
  if [ "$minutes" -le 1 ]; then echo "about a minute"
  elif [ "$minutes" -lt 90 ]; then echo "about $minutes minutes"
  else echo "about $((minutes / 60)).$((minutes % 60 * 10 / 60)) hours"
  fi
}

# Every row is written with a Windows line ending. If the script was cut off
# mid-write, the last line of a file can be incomplete; this removes it.
keep_complete_lines() {
  awk '/\r$/' "$1" >"$TMP/complete"
  cat "$TMP/complete" >"$1"
}

IN_PROGRESS=0
cleanup() {
  if [ -t 0 ]; then stty echo 2>/dev/null || true; fi
  rm -rf "$TMP"
  rm -f "$WORK.rows" "$WORK.tmp"
  if [ "$IN_PROGRESS" -eq 1 ]; then
    log ""
    log "Stopped before the export finished. Run the same command again to continue where it left off."
  fi
}

# ---------------------------------------------------------------------------
# jq: check for it, and offer to install it if it's missing
# ---------------------------------------------------------------------------

# Print the install command for this system's package manager, if there is one.
jq_package_command() {
  if command -v brew >/dev/null 2>&1; then echo "brew install jq"; return 0; fi
  if [ "$(id -u)" -eq 0 ]; then sudo=""
  elif command -v sudo >/dev/null 2>&1; then sudo="sudo "
  else return 0; fi
  if command -v apt-get >/dev/null 2>&1; then echo "${sudo}apt-get install -y jq"
  elif command -v dnf >/dev/null 2>&1; then echo "${sudo}dnf install -y jq"
  elif command -v yum >/dev/null 2>&1; then echo "${sudo}yum install -y jq"
  elif command -v pacman >/dev/null 2>&1; then echo "${sudo}pacman -S --noconfirm jq"
  elif command -v zypper >/dev/null 2>&1; then echo "${sudo}zypper install -y jq"
  elif command -v apk >/dev/null 2>&1; then echo "${sudo}apk add jq"
  fi
}

# Download the official jq program into .tools/ next to this script, and
# check it against the checksum list published with the release.
download_jq() {
  case $(uname -s) in
    Linux) os=linux ;;
    Darwin) os=macos ;;
    *) log "No jq download is available for this system."; return 1 ;;
  esac
  case $(uname -m) in
    x86_64 | amd64) arch=amd64 ;;
    aarch64 | arm64) arch=arm64 ;;
    *) log "No jq download is available for this processor type."; return 1 ;;
  esac
  asset="jq-$os-$arch"
  release="https://github.com/jqlang/jq/releases/latest/download"

  log "Downloading $asset..."
  curl -fsSL -o "$TMP/$asset" "$release/$asset" &&
    curl -fsSL -o "$TMP/sha256sum.txt" "$release/sha256sum.txt" ||
    { log "The download failed."; return 1; }

  expected=$(awk -v f="$asset" '$2 == f { print $1 }' "$TMP/sha256sum.txt" | head -n 1)
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$TMP/$asset" | awk '{ print $1 }')
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 "$TMP/$asset" | awk '{ print $1 }')
  else
    log "Can't verify the download (no sha256sum or shasum), so not using it."
    return 1
  fi
  if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
    log "The download didn't match its published checksum, so not using it."
    return 1
  fi

  mkdir -p "$TOOLS_DIR"
  mv "$TMP/$asset" "$TOOLS_DIR/jq"
  chmod +x "$TOOLS_DIR/jq"
  PATH="$TOOLS_DIR:$PATH"
  jq --version >/dev/null 2>&1 || { log "The downloaded jq doesn't run on this system."; return 1; }
  log "jq is ready in $TOOLS_DIR."
}

ensure_jq() {
  if command -v jq >/dev/null 2>&1; then return 0; fi
  if [ -x "$TOOLS_DIR/jq" ]; then PATH="$TOOLS_DIR:$PATH"; return 0; fi

  log "This script needs 'jq' (a small tool for reading JSON), and it isn't installed."
  [ -t 0 ] || die "install jq (https://jqlang.org/download/) and run this again."

  pm_cmd=$(jq_package_command)
  if [ -n "$pm_cmd" ]; then
    if ask_yes_no "Install it now by running '$pm_cmd'?" n; then
      if sh -c "$pm_cmd" >&2 && command -v jq >/dev/null 2>&1; then return 0; fi
      log "That install didn't work."
    fi
  fi
  if ask_yes_no "Download jq from github.com/jqlang/jq into $TOOLS_DIR? (No admin rights needed.)" n; then
    if download_jq; then return 0; fi
  fi
  die "jq is required. Install it from https://jqlang.org/download/ and run this again."
}

# ---------------------------------------------------------------------------
# Talking to the osu! API
# ---------------------------------------------------------------------------

# api_get OUTFILE URL
# Saves the response body to OUTFILE and sets HTTP_STATUS. Waits after every
# request to respect the rate limit, retries when the server is busy, and
# stops the script on any error other than 404 (which the caller handles).
api_get() {
  attempt=1
  while :; do
    HTTP_STATUS=$(curl -sS -o "$1" -w '%{http_code}' -K "$TMP/auth.cfg" \
      -H "Accept: application/json" -H "x-api-version: $API_VERSION" "$2") || HTTP_STATUS=000
    sleep "$REQUEST_DELAY"
    case $HTTP_STATUS in
      2??) return 0 ;;
      404) return 0 ;;
      429 | 5?? | 000)
        [ "$attempt" -lt "$MAX_RETRIES" ] || die "the osu! API kept failing (HTTP $HTTP_STATUS) for $2"
        wait_seconds=$((attempt * 15))
        log "  osu! API is busy or unreachable (HTTP $HTTP_STATUS). Trying again in ${wait_seconds}s..."
        sleep "$wait_seconds"
        attempt=$((attempt + 1))
        ;;
      *) die "the osu! API returned HTTP $HTTP_STATUS for $2: $(head -c 300 "$1")" ;;
    esac
  done
}

# jq functions shared by every place that builds CSV text.
#   clean:      replace tabs and line breaks, which would break the file layout
#   csv:        turn one value into a CSV field, quoting it only if it needs it
#   dt:         "2014-07-31T19:02:23Z" -> "2014-07-31 19:02:23" (UTC), which Excel reads as a date
#   genre, language: osu! sends these as numbers; turn them into names
#   score_cols, score_tail: the columns describing one score
JQ_DEFS='
  def clean: tostring | split("\t") | join(" ") | split("\n") | join(" ") | split("\r") | join(" ");
  def csv:
    if . == null then ""
    else clean | if contains(",") or contains("\"") then "\"" + (split("\"") | join("\"\"")) + "\"" else . end
    end;
  def dt: if . == null then null else .[0:10] + " " + .[11:19] end;
  def genre:
    if . == null then null
    else ({"1":"Unspecified","2":"Video Game","3":"Anime","4":"Rock","5":"Pop","6":"Other","7":"Novelty",
           "9":"Hip Hop","10":"Electronic","11":"Metal","12":"Classical","13":"Folk","14":"Jazz"}[tostring] // .)
    end;
  def language:
    if . == null then null
    else ({"1":"Unspecified","2":"English","3":"Japanese","4":"Chinese","5":"Instrumental","6":"Korean",
           "7":"French","8":"German","9":"Swedish","10":"Spanish","11":"Italian","12":"Russian",
           "13":"Polish","14":"Other"}[tostring] // .)
    end;
  def stat($name): (.statistics[$name] // 0);
  def mods: [.mods[]?.acronym] | if length == 0 then "NM" else join("") end;
  def score_cols:
    [ ((.ended_at // .created_at) | dt), mods, .rank, .accuracy, .pp, .max_combo, .is_perfect_combo,
      .total_score, .legacy_total_score,
      stat("perfect"), stat("great"), stat("good"), stat("ok"), stat("meh"), stat("miss") ];
  def score_tail:
    [ .has_replay, .id, (if .id == null then null else "https://osu.ppy.sh/scores/\(.id)" end) ];
'

# ---------------------------------------------------------------------------
# Options
# ---------------------------------------------------------------------------

MODE=""
MAX_RESULTS=0
OUTPUT="most_played.csv"
while getopts "m:n:o:h" opt; do
  case $opt in
    m) MODE=$OPTARG ;;
    n) MAX_RESULTS=$OPTARG ;;
    o) OUTPUT=$OPTARG ;;
    h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
case $MAX_RESULTS in '' | *[!0-9]*) die "-n needs a whole number" ;; esac
case $MODE in '' | quick | best | all) ;; *) die "-m must be quick, best or all" ;; esac

case $OUTPUT in
  *.csv) SCORES_OUTPUT="${OUTPUT%.csv}_scores.csv" ;;
  *) SCORES_OUTPUT="${OUTPUT}_scores.csv" ;;
esac
WORK="$OUTPUT.work"

command -v curl >/dev/null 2>&1 || die "curl is required but not installed."

TMP=$(mktemp -d)
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

ensure_jq

# ---------------------------------------------------------------------------
# Settings: command line, then environment variables, then the config file,
# then ask.
# ---------------------------------------------------------------------------

CLIENT_ID=${OSU_CLIENT_ID:-$(cfg_get OSU_CLIENT_ID)}
CLIENT_SECRET=${OSU_CLIENT_SECRET:-$(cfg_get OSU_CLIENT_SECRET)}
OSU_USER_INPUT=${1:-${OSU_USER:-$(cfg_get OSU_USER)}}
asked=0

if [ -z "$CLIENT_ID" ] || [ -z "$CLIENT_SECRET" ]; then
  [ -t 0 ] || die "no osu! API credentials found. Set OSU_CLIENT_ID and OSU_CLIENT_SECRET, or create $CONFIG_FILE."
  log "To read from the osu! API you need your own OAuth application (free, takes a minute):"
  log "  1. Open https://osu.ppy.sh/home/account/edit#oauth"
  log "  2. Click 'New OAuth Application', give it any name, leave the callback URL empty"
  log "  3. Copy the Client ID and Client Secret it shows you"
  log ""
  printf 'Client ID: ' >&2
  read -r CLIENT_ID
  printf 'Client Secret (hidden as you type or paste): ' >&2
  stty -echo 2>/dev/null || true
  read -r CLIENT_SECRET
  stty echo 2>/dev/null || true
  log ""
  asked=1
fi

if [ -z "$OSU_USER_INPUT" ]; then
  [ -t 0 ] || die "no user given. Pass a username or user ID, or set OSU_USER."
  printf 'osu! username or user ID to export: ' >&2
  read -r OSU_USER_INPUT
  asked=1
fi

[ -n "$CLIENT_ID" ] && [ -n "$CLIENT_SECRET" ] && [ -n "$OSU_USER_INPUT" ] ||
  die "client ID, client secret and user are all required."

if [ "$asked" -eq 1 ] &&
  ask_yes_no "Save these to $CONFIG_FILE so you aren't asked again? (The secret is stored as plain text, so keep that file private.)" n; then
  (
    umask 077
    {
      printf 'OSU_CLIENT_ID=%s\n' "$CLIENT_ID"
      printf 'OSU_CLIENT_SECRET=%s\n' "$CLIENT_SECRET"
      printf 'OSU_USER=%s\n' "$OSU_USER_INPUT"
    } >"$CONFIG_FILE"
  )
  log "Saved."
fi

# ---------------------------------------------------------------------------
# 1. Get an access token (OAuth "client credentials": public data only)
# ---------------------------------------------------------------------------

log "Requesting access token..."
# The secret and token go to curl through files in a private temp folder so
# they never appear in the system's list of running commands.
printf '%s' "$CLIENT_SECRET" >"$TMP/secret"
HTTP_STATUS=$(curl -sS -o "$TMP/token.json" -w '%{http_code}' -X POST "$BASE_URL/oauth/token" \
  -H "Accept: application/json" \
  --data-urlencode "client_id=$CLIENT_ID" \
  --data-urlencode "client_secret@$TMP/secret" \
  --data-urlencode "grant_type=client_credentials" \
  --data-urlencode "scope=public") || HTTP_STATUS=000
rm -f "$TMP/secret"
sleep "$REQUEST_DELAY"

[ "$HTTP_STATUS" != 000 ] || die "couldn't reach $BASE_URL. Check your internet connection."
TOKEN=$(jq -r '.access_token // empty' "$TMP/token.json" 2>/dev/null || true)
[ -n "$TOKEN" ] ||
  die "couldn't get an access token (HTTP $HTTP_STATUS). Check the client ID and secret. The osu! server said: $(head -c 300 "$TMP/token.json" 2>/dev/null)"
printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" >"$TMP/auth.cfg"

# ---------------------------------------------------------------------------
# 2. Look up the user
# ---------------------------------------------------------------------------

case $OSU_USER_INPUT in
  *[!0-9]*) user_key=username ;;
  *) user_key=id ;;
esac
user_encoded=$(jq -rn --arg u "$OSU_USER_INPUT" '$u | @uri')
api_get "$TMP/user.json" "$API/users/$user_encoded?key=$user_key"
[ "$HTTP_STATUS" != 404 ] || die "no osu! user found for '$OSU_USER_INPUT'."

USER_ID=$(jq -r '.id' "$TMP/user.json")
USERNAME=$(jq -r '.username' "$TMP/user.json")
TOTAL=$(jq -r '.beatmap_playcounts_count // 0' "$TMP/user.json")
if [ "$MAX_RESULTS" -gt 0 ] && { [ "$TOTAL" -eq 0 ] || [ "$MAX_RESULTS" -lt "$TOTAL" ]; }; then
  TOTAL=$MAX_RESULTS
fi
log "User: $USERNAME (ID $USER_ID), $TOTAL most played beatmaps to export."

# ---------------------------------------------------------------------------
# 3. Is there an unfinished export to continue?
# ---------------------------------------------------------------------------
# The .work file's first line says who and what it was for. It only exists
# while an export is unfinished.

RESUMING=0
done_rows=0
if [ -f "$WORK" ] && [ -f "$OUTPUT" ]; then
  w_magic="" w_user="" w_mode="" w_total=""
  IFS="$TAB" read -r w_magic w_user w_mode w_total <"$WORK" || true
  if [ "$w_magic" = "$WORK_MAGIC" ] && [ "$w_user" = "$USER_ID" ] &&
    { [ -z "$MODE" ] || [ "$MODE" = "$w_mode" ]; } &&
    { [ "$w_mode" != all ] || [ -f "$SCORES_OUTPUT" ]; }; then
    keep_complete_lines "$OUTPUT"
    done_rows=$(($(wc -l <"$OUTPUT") - 1))
    if [ "$done_rows" -ge 0 ]; then
      if [ ! -t 0 ] || ask_yes_no "Found an unfinished '$w_mode' export for $USERNAME in $OUTPUT ($done_rows of $w_total beatmaps done). Continue it?" y; then
        RESUMING=1
        MODE=$w_mode
        TOTAL=$w_total
      fi
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 4. Which export?
# ---------------------------------------------------------------------------

if [ -z "$MODE" ]; then
  if [ -t 0 ]; then
    quick_requests=$(((TOTAL + LIST_PAGE_SIZE - 1) / LIST_PAGE_SIZE + (TOTAL + DETAIL_BATCH_SIZE - 1) / DETAIL_BATCH_SIZE))
    log ""
    log "What would you like to export?"
    log "  1) Quick: play counts and beatmap details only ($(estimate "$quick_requests"))"
    log "  2) Best scores: as 1, plus $USERNAME's best score on each beatmap ($(estimate $((quick_requests + TOTAL))))"
    log "  3) All scores: as 2, plus a second file listing every score $USERNAME has on each"
    log "     beatmap. Same time as 2, but without the leaderboard position column."
    log "Options 2 and 3 can be stopped with Ctrl+C and continued later."
    printf 'Choice [1]: ' >&2
    read -r choice || choice=
    case $choice in
      2) MODE=best ;;
      3) MODE=all ;;
      *) MODE=quick ;;
    esac
  else
    MODE=quick
  fi
fi

if [ "$MODE" = quick ]; then
  HEADER=$BEATMAP_COLUMNS
else
  HEADER="$BEATMAP_COLUMNS,$SCORE_COLUMNS,position,$SCORE_TAIL_COLUMNS"
fi
SCORES_HEADER="beatmap_id,artist,title,version,$SCORE_COLUMNS,$SCORE_TAIL_COLUMNS"

# ---------------------------------------------------------------------------
# 5. Fresh start: fetch the whole list and every beatmap's details
# ---------------------------------------------------------------------------
# This is the cheap part, so it is done in full before any scores. The result
# goes into the .work file, one line per beatmap: its ID, whether it can have
# scores, a label for the progress display, the name columns for the scores
# file, and the finished beatmap columns, separated by tabs.

if [ "$RESUMING" -eq 0 ]; then
  if [ -f "$OUTPUT" ] && [ -t 0 ]; then
    ask_yes_no "$OUTPUT already exists. Replace it?" n || die "stopped so that $OUTPUT is kept. Use -o to write somewhere else."
  fi
  rm -f "$WORK" "$WORK.rows"
  : >"$WORK.rows"

  log "Reading the most played list and beatmap details..."
  fetched=0
  offset=0
  while :; do
    limit=$LIST_PAGE_SIZE
    if [ "$MAX_RESULTS" -gt 0 ] && [ $((MAX_RESULTS - fetched)) -lt "$limit" ]; then
      limit=$((MAX_RESULTS - fetched))
    fi

    # One request for a page of (beatmap, play count) pairs...
    api_get "$TMP/page.json" "$API/users/$USER_ID/beatmapsets/most_played?limit=$limit&offset=$offset"
    [ "$HTTP_STATUS" != 404 ] || die "couldn't read the most played list for user $USER_ID."
    page_count=$(jq 'length' "$TMP/page.json")
    [ "$page_count" -gt 0 ] || break

    # ...then the full details of those beatmaps, 50 per request.
    rm -f "$TMP"/details_*.json
    start=0
    while [ "$start" -lt "$page_count" ]; do
      ids_query=$(jq -r --argjson s "$start" --argjson n "$DETAIL_BATCH_SIZE" \
        '[.[$s:$s + $n][] | "ids%5B%5D=\(.beatmap_id)"] | join("&")' "$TMP/page.json")
      api_get "$TMP/details_$start.json" "$API/beatmaps?$ids_query"
      [ "$HTTP_STATUS" != 404 ] || echo '{"beatmaps":[]}' >"$TMP/details_$start.json"
      start=$((start + DETAIL_BATCH_SIZE))
    done
    jq -s '{ beatmaps: (map(.beatmaps // []) | add) }' "$TMP"/details_*.json >"$TMP/details.json"

    # Build the beatmap columns for every row on this page. If a beatmap is
    # missing from the details, fall back to the shorter description that
    # came with the most played list.
    jq -r --slurpfile details "$TMP/details.json" "$JQ_DEFS"'
      ($details[0].beatmaps // [] | map({ key: (.id | tostring), value: . }) | from_entries) as $by_id
      | .[]
      | . as $entry
      | ($by_id[$entry.beatmap_id | tostring] // (($entry.beatmap // {}) + { beatmapset: $entry.beatmapset })) as $map
      | ($map.beatmapset // {}) as $set
      | ($map.owners // []) as $owners
      | [ $entry.count, $set.artist, $set.title, $map.version, $map.mode, $map.status,
          $map.difficulty_rating, ($map.bpm // $set.bpm), $map.total_length, $map.hit_length,
          $map.cs, $map.ar, $map.accuracy, $map.drain, $map.max_combo,
          $map.count_circles, $map.count_sliders, $map.count_spinners,
          (if ($owners | length) > 0 then ($owners | map(.username) | join(", ")) else $set.creator end),
          (if ($owners | length) > 0 then ($owners | map(.id | tostring) | join(", ")) else ($map.user_id // $set.user_id) end),
          $set.creator, $set.user_id, $set.artist_unicode, $set.title_unicode, $set.source,
          ($set.genre_id | genre), ($set.language_id | language), $set.tags,
          ($set.submitted_date | dt), ($set.ranked_date | dt), ($set.last_updated | dt), $set.favourite_count,
          $map.playcount, $map.passcount, ($map.beatmapset_id // $set.id), $entry.beatmap_id, $map.checksum,
          ($map.url // "https://osu.ppy.sh/beatmaps/\($entry.beatmap_id)")
        ] as $columns
      | [ $entry.beatmap_id,
          (if $map.is_scoreable == false then 0 else 1 end),
          ("\($set.artist // "") - \($set.title // "") [\($map.version // "")]" | clean),
          ([$set.artist, $set.title, $map.version] | map(csv) | join(",")),
          ($columns | map(csv) | join(","))
        ] | map(tostring) | join("\t")
    ' "$TMP/page.json" >>"$WORK.rows"

    fetched=$((fetched + page_count))
    log "  $fetched of $TOTAL"

    if [ "$MAX_RESULTS" -gt 0 ] && [ "$fetched" -ge "$MAX_RESULTS" ]; then break; fi
    [ "$page_count" -ge "$limit" ] || break
    offset=$((offset + page_count))
  done

  if [ "$fetched" -ne "$TOTAL" ]; then
    log "The API returned $fetched beatmaps, not $TOTAL. The profile's count can include beatmaps that no longer exist."
  fi
  TOTAL=$fetched

  # Start the output files, then put the .work file in place. From here on
  # an interrupted run can be continued. Each file starts with a UTF-8 marker
  # and uses Windows line endings so that Excel opens it correctly, and so it
  # matches mostplayed.ps1 exactly.
  printf '\357\273\277%s\r\n' "$HEADER" >"$OUTPUT"
  if [ "$MODE" = all ]; then printf '\357\273\277%s\r\n' "$SCORES_HEADER" >"$SCORES_OUTPUT"; fi
  {
    printf '%s\t%s\t%s\t%s\n' "$WORK_MAGIC" "$USER_ID" "$MODE" "$TOTAL"
    cat "$WORK.rows"
  } >"$WORK.tmp"
  mv "$WORK.tmp" "$WORK"
  rm -f "$WORK.rows"
elif [ "$MODE" = all ]; then
  # Continuing an "all scores" export: the scores file may hold some rows for
  # the beatmap that was being written when the run stopped. Remove them, as
  # that beatmap is about to be done again.
  keep_complete_lines "$SCORES_OUTPUT"
  next_id=$(sed -n "$((done_rows + 2))p" "$WORK" | cut -f1)
  if [ -n "$next_id" ]; then
    grep -v "^$next_id," "$SCORES_OUTPUT" >"$TMP/scores_kept" || true
    cat "$TMP/scores_kept" >"$SCORES_OUTPUT"
  fi
fi

# ---------------------------------------------------------------------------
# 6. Write the rows, fetching scores if asked to
# ---------------------------------------------------------------------------

IN_PROGRESS=1
if [ "$MODE" != quick ]; then
  log "Fetching scores, one beatmap per request ($(estimate $((TOTAL - done_rows)))). Ctrl+C stops; running again continues."
fi

written=$done_rows
tail -n "+$((done_rows + 2))" "$WORK" >"$TMP/todo.tsv"
while IFS="$TAB" read -r beatmap_id scoreable label names row <&3; do
  written=$((written + 1))
  if [ "$MODE" = quick ]; then
    printf '%s\r\n' "$row" >>"$OUTPUT"
    continue
  fi
  log "[$written/$TOTAL] $label"

  # Beatmaps that can't have scores (graveyard, pending) are skipped, and
  # "not found" means the user has no score there. Either way the score
  # columns stay empty.
  score_columns=""
  if [ "$scoreable" -eq 1 ] && [ "$MODE" = best ]; then
    # The user's best score, with its position on the beatmap's leaderboard.
    api_get "$TMP/score.json" "$API/beatmaps/$beatmap_id/scores/users/$USER_ID"
    if [ "$HTTP_STATUS" != 404 ]; then
      score_columns=$(jq -r "$JQ_DEFS"'
        .position as $position
        | (.score // empty)
        | score_cols + [$position] + score_tail | map(csv) | join(",")
      ' "$TMP/score.json")
    fi
  elif [ "$scoreable" -eq 1 ]; then
    # Every score the user has on this beatmap, in one request. They all go
    # into the scores file, and the highest-scoring one into the main file.
    api_get "$TMP/score.json" "$API/beatmaps/$beatmap_id/scores/users/$USER_ID/all"
    if [ "$HTTP_STATUS" != 404 ]; then
      jq -r --arg id "$beatmap_id" --arg names "$names" "$JQ_DEFS"'
        (.scores // [])[]
        | "\($id),\($names)," + (score_cols + score_tail | map(csv) | join(",")) + "\r"
      ' "$TMP/score.json" >>"$SCORES_OUTPUT"
      score_columns=$(jq -r "$JQ_DEFS"'
        reduce (.scores // [])[] as $s (null; if . == null or $s.total_score > .total_score then $s else . end)
        | if . == null then empty else (score_cols + [null] + score_tail | map(csv) | join(",")) end
      ' "$TMP/score.json")
    fi
  fi

  printf '%s,%s\r\n' "$row" "${score_columns:-$EMPTY_SCORE}" >>"$OUTPUT"
done 3<"$TMP/todo.tsv"

rm -f "$WORK"
IN_PROGRESS=0
log "Done. Wrote $written beatmaps to $OUTPUT"
if [ "$MODE" = all ]; then log "Every score is listed in $SCORES_OUTPUT"; fi
