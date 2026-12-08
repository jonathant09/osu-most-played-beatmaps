# osu! most played beatmaps export

Saves an osu! player's whole "Most Played Beatmaps" list (the one on their profile page) to a spreadsheet file, with details of every beatmap and, if you want, the player's scores on them.

It's meant as a long-term archive: a record of everything you've played, and a way to find a map again if you lose your songs folder or your osu! install.

There are two versions of the same script. They ask the same questions and produce identical files.

| Your computer | Use this file |
|---|---|
| Windows | `mostplayed.ps1` |
| macOS or Linux | `mostplayed.sh` |

Tested on Windows 11 and on Ubuntu. The macOS/Linux script is written to work on a Mac but hasn't been tried on one yet.

## Before you start: get an osu! API key

The script reads from osu!'s official API, which needs a free key from your own osu! account. You only do this once, and it takes about a minute.

1. Log in to osu! and open <https://osu.ppy.sh/home/account/edit#oauth>.
2. Under **OAuth**, click **New OAuth Application**.
3. Type any name (for example "most played export"). Leave the callback URL empty. Click **Register application**.
4. Keep the page open. You'll need the **Client ID** (a number) and the **Client Secret** (a long string of letters and numbers).

Treat the Client Secret like a password: don't post it or send it to anyone. It only allows reading public osu! data, not logging in as you, but anyone who has it can use up your API allowance. If it ever gets out, press **Reset client secret** on the same page.

You can export any player's list with your key, not only your own.

## Windows

1. Put `mostplayed.ps1` in a folder of its own, for example `Documents\osu export`.
2. Open that folder in File Explorer, right-click an empty area and choose **Open in Terminal**. (On Windows 10: hold Shift, right-click, and choose **Open PowerShell window here**.)
3. Paste this and press Enter:

   ```
   powershell -ExecutionPolicy Bypass -File .\mostplayed.ps1
   ```

4. Answer the questions (see [What it asks](#what-it-asks)).

Nothing needs installing. The `-ExecutionPolicy Bypass` part is there because Windows refuses to run downloaded scripts by default; it applies to this one command only and changes no settings.

## macOS and Linux

1. Put `mostplayed.sh` in a folder of its own.
2. Open Terminal and go to that folder, for example:

   ```
   cd ~/Documents/osu-export
   ```

3. Run:

   ```
   sh mostplayed.sh
   ```

4. Answer the questions (see [What it asks](#what-it-asks)).

The script needs two small tools, `curl` and `jq`. `curl` is already on nearly every Mac and Linux system. If `jq` is missing, the script says so and offers to install it for you, either through your system's package manager or by downloading it into a `.tools` folder next to the script (no administrator rights needed).

## What it asks

1. **Client ID and Client Secret**, the first time only. Paste them from the osu! page. The secret stays hidden as you paste it. You're then asked whether to save them so you aren't asked again.
2. **Which player**, by username or user ID, unless you gave one on the command line.
3. **Which export:**

   | Choice | What you get | Time for 6,000 beatmaps |
   |---|---|---|
   | 1. Quick | Play counts and beatmap details | about 4 minutes |
   | 2. Best scores | The above, plus the player's best score on each beatmap | about 2 hours |
   | 3. All scores | The above, plus a second file with every score the player has on each beatmap | about 2 hours |

The score exports are slow because osu! asks for no more than one request per second, and scores can only be fetched one beatmap at a time.

In "All scores" the `position` column (place on the beatmap's leaderboard) is left empty. Filling it would need a second request per beatmap and double the time.

## Stopping and continuing

A score export can be stopped at any point with **Ctrl+C**. It also survives a crash, a closed window or the computer going to sleep.

Run the same command again and the script finds the unfinished export and asks whether to continue it. It carries on from the beatmap it had reached.

While an export is unfinished there is a file ending in `.work` next to the output. Leave it alone; the script deletes it when the export finishes.

## What you get

| File | Contents |
|---|---|
| `most_played.csv` | One row per beatmap, most played first |
| `most_played_scores.csv` | "All scores" only: one row per score |

Both open directly in Excel, LibreOffice or Google Sheets. [COLUMNS.md](COLUMNS.md) explains every column.

If `most_played.csv` already exists, the script asks before replacing it.

## Options

Everything the script asks can also be given up front.

| What | Windows | macOS / Linux |
|---|---|---|
| Player | `.\mostplayed.ps1 Tangy` | `sh mostplayed.sh Tangy` |
| Export type | `-Mode quick`, `-Mode best`, `-Mode all` | `-m quick`, `-m best`, `-m all` |
| Only the first N beatmaps (to try it out) | `-MaxResults 20` | `-n 20` |
| A different output file | `-Output tangy.csv` | `-o tangy.csv` |
| Help | `Get-Help .\mostplayed.ps1 -Full` | `sh mostplayed.sh -h` |

On Windows the options go after the file name, for example:

```
powershell -ExecutionPolicy Bypass -File .\mostplayed.ps1 Tangy -Mode quick -Output tangy.csv
```

A username made only of digits is read as a user ID. For such a player, use their real user ID (the number in their profile's web address).

## Saved settings

If you answer yes to saving, the script writes a file called `mostplayed.config` next to itself:

```
OSU_CLIENT_ID=12345
OSU_CLIENT_SECRET=your-secret-here
OSU_USER=Tangy
```

You can also create or edit this file by hand. The `OSU_USER` line is optional; it's the player exported when you don't name one.

**Never send this file to anyone.** If you share the script, share only `mostplayed.ps1` or `mostplayed.sh`. Each person uses their own key.

The same three names also work as environment variables, which take priority over the file.

## If something goes wrong

| Message or problem | What to do |
|---|---|
| "running scripts is disabled on this system" (Windows) | Run it with the full command shown under [Windows](#windows), including `-ExecutionPolicy Bypass`. |
| "couldn't get an access token" | The Client ID or Client Secret is wrong. Check them on the osu! page, then delete `mostplayed.config` and run again to re-enter them. |
| "no osu! user found" | Check the spelling of the username, or use the user ID. |
| "osu! API is busy or unreachable... Trying again" | Nothing; the script waits and retries by itself. If it gives up, run it again later and it continues. |
| The script can't write the output file | Close the file in Excel and run the script again. |
| The count is a little lower than on the profile page | The profile's number can include beatmaps that have since been deleted from osu!, which the API no longer returns. |

How the scripts work and why they are built this way is described in [DESIGN.md](DESIGN.md).
