# Column reference

Column names follow the osu! API's own field names where one exists. All dates and times are in UTC. An empty cell means osu! had no value.

## most_played.csv

One row per beatmap (a single difficulty), ordered from most to least played.

### The player's plays

| Column | Meaning |
|---|---|
| `count` | How many times the player has played this difficulty |

### The beatmap

| Column | Meaning |
|---|---|
| `artist`, `title` | Song artist and title in Latin letters |
| `version` | Difficulty name, e.g. "Insane" |
| `mode` | Game mode the difficulty was made for: `osu`, `taiko`, `fruits` (catch) or `mania` |
| `status` | `ranked`, `approved`, `qualified`, `loved`, `pending`, `wip` or `graveyard` |
| `difficulty_rating` | Star rating without mods |
| `bpm` | Beats per minute |
| `total_length` | Length in seconds, including breaks |
| `hit_length` | Length in seconds from the first to the last object, without breaks (drain time) |
| `cs`, `ar`, `od`, `hp` | Circle size, approach rate, overall difficulty, HP drain |
| `beatmap_max_combo` | Highest combo possible on the difficulty |
| `count_circles`, `count_sliders`, `count_spinners` | Number of each object |
| `mapper` | Who made this difficulty. Collab difficulties list everyone, separated by commas |
| `mapper_id` | The mapper's user ID (or IDs) |
| `creator` | The mapset's host, who uploaded it. Differs from `mapper` on guest difficulties |
| `creator_id` | The host's user ID |
| `artist_unicode`, `title_unicode` | Artist and title in their original script, e.g. Japanese |
| `source` | Where the song is from (game, anime, etc.), as entered by the mapper |
| `genre`, `language` | As set on the mapset |
| `tags` | The mapset's search tags |
| `submitted_date` | When the mapset was first uploaded |
| `ranked_date` | When it was ranked, loved or approved. Empty if it never was |
| `last_updated` | When the mapset was last changed |
| `favourite_count` | How many players have favourited the mapset |
| `beatmap_playcount` | Plays of this difficulty by everyone |
| `beatmap_passcount` | Passes of this difficulty by everyone |
| `beatmapset_id` | The mapset's ID. `https://osu.ppy.sh/beatmapsets/<id>` is its download page |
| `beatmap_id` | This difficulty's ID |
| `checksum` | MD5 fingerprint of the difficulty's `.osu` file. The osu! client identifies maps by this, so it can be matched against local files and collections |
| `url` | Link to the difficulty on the osu! website |

The exact time of the export isn't stored in the file; the play counts and global counts are as they were when the export started.

### The player's best score

These 19 columns are present in the "best scores" and "all scores" exports. "Best" means the score with the highest `total_score`.

They are empty when the player has no stored score on the beatmap. That is common: the play count goes up for every play, including fails and quits, while only passes leave a score. They are also empty for beatmaps that can't hold scores, such as graveyard and pending maps.

| Column | Meaning |
|---|---|
| `ended_at` | When the score was set |
| `mods` | Mods used, written together, e.g. `HDDT`. `NM` means none. `CL` ("Classic") marks a play from the original osu! client rather than lazer |
| `rank` | Grade: `XH` (silver SS), `X` (SS), `SH` (silver S), `S`, `A`, `B`, `C`, `D` |
| `accuracy` | From 0 to 1; `0.9967` is 99.67% |
| `pp` | Performance points. Empty if the score earns none |
| `max_combo` | Highest combo reached in the play |
| `is_perfect_combo` | `true` if it was a full combo |
| `total_score` | Score in osu!'s current scoring system |
| `legacy_total_score` | Score as shown in the original osu! client. `0` for plays set in lazer |
| `perfect`, `great`, `good`, `ok`, `meh`, `miss` | Hit counts. In osu! standard, `great`/`ok`/`meh` are 300/100/50; `perfect` and `good` are used by mania |
| `position` | Place on the beatmap's global leaderboard at the time of the export. "Best scores" export only; empty in "all scores" |
| `has_replay` | `true` if the replay can be downloaded from the website |
| `score_id` | The score's ID |
| `score_url` | Link to the score on the osu! website |

## most_played_scores.csv

Written by the "all scores" export only. One row per stored score, grouped by beatmap in the same order as the main file, each beatmap's scores from highest `total_score` down.

osu! doesn't keep every play. For the original client it generally keeps the best score for each combination of mods, so this file is "every score osu! still has", not a log of every play.

| Column | Meaning |
|---|---|
| `beatmap_id` | Matches `beatmap_id` in the main file |
| `artist`, `title`, `version` | Repeated from the main file so the rows can be read on their own |
| `ended_at` ... `miss` | The same 15 score columns as above |
| `has_replay`, `score_id`, `score_url` | As above |

There is no `position` column in this file.
