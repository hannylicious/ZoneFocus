# Zone Focus

**Your quest tracker, locked on to where you are.**

Forty quests in your log and a tracker stuffed with errands from three
continents away? Zone Focus fixes that. Step into a zone and its quests
snap onto your tracker; everything else gets out of the way. Then it
tells you exactly how much of the zone you've conquered and what's
still out there.

- **Auto-focus tracker.** Zone changes, quest pickups: the tracker
  keeps up on its own. Dungeon quests show up at the dungeon's door.
- **Zone progress panel.** A small, movable bar: done out of total,
  quests you can grab right now, and what unlocks as you level.
- **Every WoW Forever quest.** A built-in quest database counts what
  your faction, race, class and level can actually do.
- **Always / Never rules.** Pin a quest to the tracker everywhere, or
  bench one for good.
- **Class quests never get lost.** They follow you from zone to zone.
- **Quest reports.** Send a zone's quest count to yourself, your party
  or your guild.
- **Minimap button** for one-click settings.

By [hannylicious](https://www.twitch.tv/hannylicious).

![The quest panel](docs/screenshots/panel.png)

## Screenshots

| Settings | Quest rules |
|---|---|
| ![Settings window](docs/screenshots/settings.png) | ![Quest rules window](docs/screenshots/rules.png) |

## Bugs and ideas

Open an issue at <https://github.com/hannylicious/ZoneFocus/issues>. Please include the output of
`/zf debug` (Ctrl+A, Ctrl+C in its window) and, for Lua errors, the
error text (BugSack makes that easy).

Want to help out? See [CONTRIBUTING.md](CONTRIBUTING.md).

## Install

Copy this whole `ZoneFocus` folder into
`World of Warcraft\_<forever folder>_\Interface\AddOns\`. The game only
loads the `.toc` and `.lua` files; `tools/` and `tests/` are ignored.

## Commands

Type `/zf` in game for the full list. The main ones:

- `/zf config` opens settings (zone groups, auto update, reports).
- `/zf sync` updates the tracker now.
- `/zf report` sends this zone's quest counts.
- `/zf minimap` shows or hides the minimap button.
- `/zf panel` shows or hides the quest panel (zone progress).
- `/zf rules` sets quests to always or never be tracked.
- `/zf debug` shows copyable troubleshooting info.

## CurseForge page

`CURSEFORGE.md` is the player-facing project description: paste it
into the CurseForge description editor. Keep it in step with this
README when features change.

## Quest data

`ZoneFocusData.lua` lists every quest in WoW Forever: the map it
starts on, and who can take it (faction, race, class, level, earlier
quests). It is generated from the
[All The Things](https://github.com/ATTWoWAddon/AllTheThings) database
(MIT License), and its header carries that license.

To refresh it when All The Things updates (needs Python 3.11+ and git):

```
python tools/build_quest_db.py
```

This clones only the Forever part of All The Things into `tools/.att`
(reused on later runs), reads the data files as text without running
them, and rewrites `ZoneFocusData.lua`. Use `--att PATH` to point at
an existing checkout instead.

Tests: `pip install -e .[dev]` then `pytest`.

## License

Zone Focus is released under the MIT License (see `LICENSE`).
The quest data in `ZoneFocusData.lua` comes from All The Things and
keeps its own MIT notice.

## Support Zone Focus

Zone Focus is free and always will be. If it's saved you some
tracker-wrangling and you'd like to say thanks:

- ☕ [Buy me a coffee](https://buymeacoffee.com/hannylicious)
- 🎮 Catch me live on [Twitch](https://www.twitch.tv/hannylicious)
