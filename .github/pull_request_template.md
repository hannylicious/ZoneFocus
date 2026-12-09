## What does this change?

<!-- A short summary. Link any issue it fixes, e.g. "Fixes #12". -->

## Why?

<!-- The problem it solves, or what it makes better. -->

## Type of change

- [ ] Bug fix
- [ ] New feature
- [ ] Quest data / zone groups
- [ ] Text, docs or translations
- [ ] Build tools or tests

## How was it tested?

<!-- e.g. "In game on WoW Forever 1.60.1, level 40 Gnome Warlock in
Stranglethorn: tracker, panel and /zf report all correct." -->

## Checklist

- [ ] Tested in game, with no Lua errors (BugSack or
      `/console scriptErrors 1`).
- [ ] Didn't hand-edit `ZoneFocusData.lua` (it's generated: run
      `python tools/build_quest_db.py` instead).
- [ ] No new global variables, and no changes to Blizzard's own UI
      frames or tables (these can cause "blocked action" errors).
- [ ] Nothing in game asks for donations or advertises anything
      (Blizzard's add-on policy).
- [ ] Lines stay within 79 characters.
- [ ] If player-facing behaviour changed: updated `README.md`,
      `CURSEFORGE.md` and the `/zf` help text.
- [ ] If `tools/` changed: `pytest` and `ruff check` pass.

By submitting this pull request, I agree that my contribution is
released under the project's MIT License.
