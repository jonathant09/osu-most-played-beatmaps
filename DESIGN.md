# How it works, and why

This is for whoever maintains the scripts. For how to run them, see [README.md](README.md); for what the output columns mean, see [COLUMNS.md](COLUMNS.md).

## Purpose

Export a player's entire "Most Played Beatmaps" list from osu! as a CSV archive: every beatmap they have a play count on, with as much cheap-to-get detail as the API offers, and optionally their scores. The uses are memorabilia and recovery (finding maps again after losing a songs folder or install).

## Files

| File | What it is |
|---|---|
| `mostplayed.ps1` | The Windows script (PowerShell 5.1 or newer) |
| `mostplayed.sh` | The macOS/Linux script (POSIX `sh`, `curl`, `jq`) |
| `README.md` | Instructions for people running the scripts |
| `COLUMNS.md` | Meaning of every output column |
| `tests/mock_osu.py` | A fake osu! API for testing both scripts without the real one |
| `old/` | The original single Bash script this project started from. Its hardcoded credentials belong to a deleted OAuth client |
| `.gitignore` | Keeps credentials, the downloaded `jq` and work files out of version control |

Created while running, never to be shared: `mostplayed.config` (credentials), `.tools/` (downloaded `jq`), `*.work` (an unfinished export's state).

## What a run does

Both scripts follow the same six steps, numbered the same way in their comments.

1. **Get an access token** from `POST /oauth/token` using the client credentials grant with the `public` scope.
2. **Look up the user** with `GET /users/{user}?key=id|username`. This gives the numeric ID, the display name and the profile's most played count.
3. **Check for an unfinished export** to continue (see [Resume](#resume)).
4. **Decide the mode**: from the command line, from the unfinished export, by asking, or `quick` if nobody can be asked.
5. **Fetch the list and beatmap details** in full, and store the finished beatmap columns for every row in the `.work` file.
6. **Write the rows**, fetching scores for each beatmap if the mode asks for them.

## The osu! API, as measured

These were checked against the live API on 2026-11-11. They are not all in the official docs and could change.

| Request | Endpoint | Most per request | Requests for 6,000 beatmaps |
|---|---|---|---|
| Most played list | `GET /users/{id}/beatmapsets/most_played` | 100 (larger `limit` values still return 100) | 60 |
| Beatmap details | `GET /beatmaps?ids[]=...` | 50 | 120 |
| Best score | `GET /beatmaps/{id}/scores/users/{user}` | 1 beatmap | 6,000 |
| All scores | `GET /beatmaps/{id}/scores/users/{user}/all` | 1 beatmap | 6,000 |

- **Rate limit.** The docs ask for no more than 60 requests a minute and warn that exceeding it can get API access revoked. The server's own limit header says 1,200. The scripts wait one second after every request.
- **No bulk score lookup exists.** The only per-user score lists are the top 100 by pp and the last 24 hours. This is why score exports take hours.
- **The list already carries a short description of each beatmap** (artist, title, difficulty name, stars, status). The details request adds dates, BPM, difficulty settings, object counts, mappers, tags and the checksum.
- **The details request returns the mapset's extended data too**, so no per-mapset request is needed. The original script made one, which roughly doubled its run time.
- **Score requests return 404 for beatmaps that can't hold scores.** The details include `is_scoreable`, so the scripts skip those requests.
- **The profile's count can exceed what the list returns** (6,019 against 6,007 for the test account), most likely because of beatmaps deleted from osu!.
- **Web pages can't call the API.** It refuses cross-site browser requests, which rules out a single-HTML-file version of this tool.
- **API version header.** Requests send `x-api-version: 20220705`, which selects the current score format (`ended_at`, `total_score`, `statistics` by name, mods as objects).

Useful sources: the [API docs](https://osu.ppy.sh/docs/) and the server's source, [ppy/osu-web](https://github.com/ppy/osu-web) (controllers in `app/Http/Controllers`, response shapes in `app/Transformers`).

## Design decisions

### Two scripts instead of one program

The aim was nothing to install and source the user can read. No scripting language is pre-installed on Windows, macOS and Linux alike, so there is one script per family: PowerShell for Windows, shell for the rest. Python would have been a single codebase but needs installing on Windows; a compiled program needs no install but isn't readable and triggers "unknown publisher" warnings.

The cost is that every change is made twice. See [Keeping the two scripts the same](#keeping-the-two-scripts-the-same).

### Each user brings their own credentials

A client secret inside a shared script can be read by anyone who has the file, and everyone would share one rate limit. So the scripts contain no credentials. They read them from, in order: environment variables, `mostplayed.config` next to the script, or a prompt that offers to save them.

The authorization-code ("log in with osu!") flow isn't used: everything read here is public, and that flow would still need a secret shipped with the script.

In the shell script the secret and token are passed to `curl` through files in a private temp folder, not on the command line, so they don't show up in the system's process list.

### Three modes

The beatmap data costs about 180 requests for 6,000 beatmaps; the scores cost 6,000. Putting that choice in front of the user lets them have the archive in minutes or the full version in hours.

"All scores" exists because the endpoint that returns every stored score costs the same single request as the one that returns the best. It can't replace "best scores" outright because it doesn't return the leaderboard position.

In both score modes, "best" means highest `total_score`. In "all scores" mode the scripts pick it themselves (first one wins a tie) and don't rely on the order the API returns.

### List first, scores second

Step 5 fetches the whole list and all details before any score. This keeps the cheap, complete part separate from the slow part, makes the progress count exact, and gives resume a fixed list to work through even if the player's play counts change mid-export.

### Resume

State is kept in two places, and the output file is the source of truth for progress.

- **`<output>.work`** is written once, at the end of step 5. Its first line is `#mostplayed-work-1`, the user ID, the mode and the row count, separated by tabs. Every following line is one beatmap: ID, whether it can have scores (`1`/`0`), a label for the progress display, the three name columns for the scores file, and the finished beatmap columns as CSV text, separated by tabs. It is written under a temporary name and renamed, so if it exists it is complete.
- **The output file** gains one complete row per beatmap, in the work file's order. The number of rows in it is the number of beatmaps done.

On start, an export is continued when the work file exists, names the same user, matches the mode (if one was given) and the output file exists. Before continuing:

- Any line in the output that doesn't end in a line ending is removed. That is the trace of a write cut off part-way.
- In "all scores" mode the scores file is written before the main row. So the scores file can hold rows for the beatmap that was in progress. Those rows (matched by beatmap ID, the first column) are removed, and that beatmap is fetched again.

The work file is deleted when the export finishes, so its presence means "unfinished".

Consequence: the beatmap columns in a resumed export are from when it was started, not when it was continued.

### Output format

- **UTF-8 with a byte-order mark**, so Excel reads non-English characters correctly when the file is double-clicked.
- **Windows line endings** on every platform, so both scripts produce the same bytes.
- **Fields are quoted only when they contain a comma or a quote.**
- **Tabs and line breaks inside values become spaces.** They would break both the CSV rows and the tab-separated work file.
- **Dates are `YYYY-MM-DD HH:MM:SS` in UTC**, which spreadsheets recognise as dates.
- **Numbers are written as the API sent them**, always with a `.` decimal point regardless of regional settings.
- **Genre and language** arrive as numeric IDs and are translated with a table in each script. An unknown ID is written as the number.
- **Empty hit counts are `0`.** The API leaves out counts that are zero.

### `jq`

The shell script needs `jq` to read JSON. If it's missing, the script offers the system's package manager first (`brew`, `apt-get`, `dnf`, `yum`, `pacman`, `zypper`, `apk`), then a direct download of the official release into `.tools/`, which is checked against the release's published SHA-256 list before use. The `jq` programs avoid regular expressions so they also work on `jq` builds without regex support.

### Failures

Both scripts retry on HTTP 429, any 5xx and network errors, waiting 15, 30, 45 and 60 seconds, then give up with a message. Because of resume, giving up loses nothing. A 404 is treated as "no data" by the caller. Any other status stops the run and shows the server's reply.

## Known limitations

- **Scores are looked up in the beatmap's own game mode.** A player's mania or taiko plays on converted osu! standard maps are counted in the play count but their scores aren't found. The score endpoints accept a `mode` parameter, so this could be added.
- **"All scores" has no leaderboard position.**
- **Only scores osu! still stores are returned**, not every play.
- **A username made only of digits is treated as a user ID.**
- **Beatmaps deleted from osu! are missing** from the list.
- **Mod settings are dropped.** Lazer mods can carry settings (for example a custom speed); only the mod's acronym is written.
- **No export timestamp is recorded** in the output.

## Keeping the two scripts the same

The rule is that both scripts, given the same API responses, write byte-identical files. When changing one:

- Make the same change in the other, including the column lists near the top of each file, which must match exactly.
- Keep the step comments and their numbering aligned so the two can be read side by side.
- If a column is added, add it to [COLUMNS.md](COLUMNS.md).
- If the work file's layout changes, change `#mostplayed-work-1` to a new value in both, so an old unfinished export isn't misread.
- Run the comparison below.

Things that have differed between the two languages and are handled deliberately:

- PowerShell 5.1 decodes API responses as Latin-1 unless told otherwise, so the script decodes the bytes as UTF-8 itself.
- PowerShell 7 turns date strings in JSON into date objects; 5.1 leaves them as text. `Format-Date` accepts both.
- A JSON list of one or zero items arrives differently in PowerShell 5.1 and 7. `Get-Items` evens that out.
- PowerShell writes `True`/`False` and region-specific decimal separators unless formatted explicitly. `Format-Field` does that.
- `.ps1` files without a byte-order mark are read as the system's legacy encoding by PowerShell 5.1, so `mostplayed.ps1` is kept pure ASCII.
- The shell script sticks to POSIX `sh`. The macOS default Bash is version 3.2, which lacks features the original script relied on.

## Testing

`tests/mock_osu.py` is a small fake osu! API (Python 3, no packages needed). It serves 230 made-up beatmaps that cover the awkward cases: commas, quotes, tabs and Japanese text in names; a beatmap that can't have scores; one missing from the details; ones with no score; ties for best score; a "busy" reply that must be retried; unknown genre IDs; zero, one and several mappers.

Start it, then point either script at it with environment variables:

```
python3 tests/mock_osu.py 8765

OSU_BASE_URL=http://localhost:8765 OSU_REQUEST_DELAY=0 OSU_CLIENT_ID=42 OSU_CLIENT_SECRET='s3cr3t+/=' \
  sh mostplayed.sh -m all -o out_sh.csv 'Test User'
```

In PowerShell, set the same four as `$env:` variables and run `mostplayed.ps1 'Test User' -Mode all -Output out_ps.csv`. The fake user is `Test User`, or ID `77`.

What to check after a change:

1. All three modes in both scripts, and that each output file is byte-identical between the two (`cmp`, or `Get-FileHash`).
2. Resume: kill a run part-way (for example `timeout -s KILL 7 sh mostplayed.sh ...` with `OSU_REQUEST_DELAY=0.03`), append a broken partial line to the output, run again, and compare with an uninterrupted run. They should be identical.
3. A small real run, such as `-n 5` in each mode.

`OSU_BASE_URL` and `OSU_REQUEST_DELAY` exist for this testing. Don't lower the delay against the real API.

State of testing as of 2026-11-11: all of the above passed on Windows 11 (PowerShell 5.1) and Ubuntu under WSL (`dash`, `jq` 1.7), plus real-API runs of 300 beatmaps in quick mode and 6 in each score mode. Not yet tested: a full-length real export, macOS, PowerShell 7, the package-manager install path for `jq`, and the typed prompts in PowerShell.
