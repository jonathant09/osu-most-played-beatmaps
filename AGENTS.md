# osu! most played beatmaps export

Two scripts that save an osu! player's whole "Most Played Beatmaps" list to CSV, as a long-term
archive: `mostplayed.ps1` (Windows) and `mostplayed.sh` (macOS/Linux). See README.md for use,
COLUMNS.md for every output column and DESIGN.md for why it works the way it does.

- The two scripts ask the same questions and must produce identical files. Change both together,
  and compare their output against the fake API in `tests/mock_osu.py`.
- `mostplayed.config` holds the user's osu! API client secret. Never commit it, print it or
  paste it anywhere.
- The per-player folders (`tangy/`, `lee jung hyun/`, `chushberry/`) are personal exports and
  stay out of git.
- `osu-profile-analyzer.html` is a single self-contained page that reads the exported CSVs.

## Attribution

When the commit author, PR author or acting GitHub account is jonathant09 or an agent which acts for jonathant09:

- Don't add a "Co-Authored-By:" trailer naming any AI agent.
- Don't add "Generated with …" or similar agent attribution to commits, PRs or comments.

For anyone else, follow their own settings and leave attribution as it is.
