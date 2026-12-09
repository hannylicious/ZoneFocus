# Contributing to Zone Focus

Thanks for helping out! Bug reports, quest data fixes and ideas are
all welcome, and so are pull requests.

## Reporting bugs and ideas

Open an issue and pick the form that fits:

- **Bug report:** something broken, or a red Lua error.
- **Quest data problem:** a count looks wrong, a quest is missing,
  or a dungeon's quests show up in the wrong zone.
- **Feature idea:** something new.

Whatever it is, the output of `/zf debug` (Ctrl+A, Ctrl+C in its
window) helps more than anything else.

## Setting up

1. Clone the repository straight into your WoW Forever add-ons folder.
   The folder **must** be called `ZoneFocus` (the game only loads
   `ZoneFocus.toc` from a folder of the same name):

   ```
   cd "World of Warcraft/_<forever folder>_/Interface/AddOns"
   git clone https://github.com/hannylicious/ZoneFocus.git
   ```

2. Turn on error display while you work: install BugSack, or type
   `/console scriptErrors 1`.
3. After changing a `.lua` file, type `/reload`. New files (like
   images) need a full game restart.

## Project layout

| Path | What it is |
|---|---|
| `ZoneFocus.toc` | Add-on manifest: version, load order |
| `ZoneFocus.lua` | All of the add-on's code |
| `ZoneFocusData.lua` | Quest database. **Generated, don't edit** |
| `Media/` | Icons (64×64 TGA) |
| `tools/build_quest_db.py` | Builds `ZoneFocusData.lua` from All The Things |
| `tests/` | Tests for the build script |
| `docs/screenshots/` | Images for the README and CurseForge |
| `CURSEFORGE.md` | The CurseForge project description |

## Code guidelines

- **Lua:** 4-space indents, lines up to 79 characters, and make
  everything `local`. The only globals are `ZoneFocusDB`, the slash
  command entries and named frames.
- **Don't touch Blizzard's globals or frames** (for example,
  reassigning `StaticPopupDialogs`, or calling their panel functions).
  Add-on code that does this "taints" the default UI and causes
  "action blocked" errors elsewhere.
- **Nothing in game may ask for donations or advertise**: that's
  Blizzard's add-on policy. Links belong on the CurseForge and GitHub
  pages only.
- **Keep user-facing text consistent:** if behaviour changes, update
  the `/zf` help, `README.md` and `CURSEFORGE.md`.

## Updating the quest data

`ZoneFocusData.lua` is generated from the community-run
[All The Things](https://github.com/ATTWoWAddon/AllTheThings) database.
To refresh it (needs Python 3.11+ and git):

```
python tools/build_quest_db.py
```

If a quest is wrong in the data itself, the fix usually belongs
upstream in All The Things; rebuild here once it's merged there. For
problems in how Zone Focus *reads* the data, change the build script
and add a test in `tests/`.

Python code follows Ruff's default rules with a 79-character line
limit. Before sending a change to `tools/`:

```
pip install -e .[dev]
ruff check . && ruff format --check .
pytest
```

## Pull requests

- Keep each pull request to one change; small ones get reviewed fastest.
- Fill in the template, especially how you tested it in game.
- Pull requests are squash-merged, so don't worry about tidying up
  your commit history.

## Releasing (maintainers)

Releases are automated: pushing a version tag builds the player zip
(see `.pkgmeta`) and uploads it to CurseForge and GitHub Releases.

1. Bump `## Version:` in `ZoneFocus.toc` and `version` in
   `pyproject.toml`.
2. Add a section at the top of `CHANGELOG.md`.
3. Merge to `main`, then tag it: on GitHub, **Releases > Draft a new
   release**, create the tag `vX.Y.Z` on `main`, and publish.
   Tags containing `beta` or `alpha` (e.g. `v1.1.0-beta1`) upload as
   Beta or Alpha files instead of a Release.
4. Watch the **Actions** tab: the *Release* run should finish green,
   and the file appears on CurseForge as "Under Review".

The workflow needs a `CF_API_TOKEN` repository secret; it stops with
an error if that's missing, rather than skipping CurseForge.

## License

Zone Focus is MIT licensed. By contributing, you agree that your
contribution is released under the same license.
