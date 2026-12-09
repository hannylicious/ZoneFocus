"""Build ZoneFocusData.lua from the All The Things WoW Forever data.

All The Things (https://github.com/ATTWoWAddon/AllTheThings) keeps its
database as Lua source files. This script reads them as text (it never
runs them), pulls out every quest with the map it starts on and the
rules for who can take it, and writes a compact Lua table that the
Zone Focus add-on uses for its quest counts.

Usage:
    python tools/build_quest_db.py                 # clone ATT, build
    python tools/build_quest_db.py --att PATH      # use a local checkout

The ATT data is MIT licensed; the generated file carries its notice.

Copyright (c) 2026 hannylicious. MIT License; see LICENSE.
"""

from __future__ import annotations

import argparse
import datetime as dt
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

ATT_REPO = "https://github.com/ATTWoWAddon/AllTheThings"
DB_DIR = Path(".contrib/.db")
SPARSE_PATHS = [
    "/LICENSE",
    "/.contrib/.db/forever/",
    "/.contrib/.db/shared/constants/",
    "/.contrib/.db/shared/lib/Constants/Maps.lua",
]
# Folders inside forever/ that hold questable content.
QUEST_FOLDERS = ["zones", "dungeons & raids"]

# Preprocessor settings, from forever/.config/forever.config.
TAGS = {
    "ANYCLASSIC",
    "FOREVER",
    "CAMELOT",
    "CLASSIC",
    "CRIEVE",
    "EXPLORATION",
    "OBJECTIVES",
    "NOSIMPLIFY",
}
PATCH = (1, 60, 1)
EXPANSIONS = {
    "TBC": (2, 0, 1),
    "WRATH": (3, 0, 2),
    "CATA": (4, 0, 1),
    "MOP": (5, 0, 4),
    "WOD": (6, 0, 2),
    "LEGION": (7, 0, 3),
    "BFA": (8, 0, 1),
    "SL": (9, 0, 1),
    "DF": (10, 0, 2),
    "TWW": (11, 0, 2),
    "MID": (12, 0, 0),
}

QUEST_CALLS = {"q", "quest"}
MAP_CALLS = {"m", "map", "maproot", "inst", "instance", "instanceroot"}
QUEST_FIELDS = {
    "coord",
    "coords",
    "lvl",
    "races",
    "classes",
    "timeline",
    "sourceQuest",
    "sourceQuests",
    "sourceQuestNumRequired",
    "altQuests",
    "repeatable",
    "isDaily",
    "isWeekly",
    "isMonthly",
    "isYearly",
    "isBreadcrumb",
    "requireSkill",
    "minReputation",
}
MAP_FIELDS = {"mapID", "maps"}
# Roots whose quests aren't real, pick-up-able quests.
HIDDEN_ROOTS = {
    "ROOTS.HiddenQuestTriggers",
    "ROOTS.NeverImplemented",
    "ROOTS.Unsorted",
}
SKIP_FLAGS = (
    "repeatable",
    "isDaily",
    "isWeekly",
    "isMonthly",
    "isYearly",
    "requireSkill",
)

# ---------------------------------------------------------------------
# Preprocessor:  -- #if FOREVER / -- #else / -- #endif
# ---------------------------------------------------------------------
DIRECTIVE = re.compile(r"^\s*--\s*#(\w+)\s*(.*?)\s*$")


def _version(token: str) -> tuple[int, ...]:
    if token.upper() in EXPANSIONS:
        return EXPANSIONS[token.upper()]
    parts = [int(p) for p in token.split(".") if p.isdigit()]
    return tuple((parts + [0, 0, 0])[:3])


def condition(expr: str) -> bool:
    """Evaluate e.g. 'FOREVER', 'NOT ANYCLASSIC', 'AFTER 2.0.1'."""
    words = expr.split()
    result: bool | None = None
    op = None
    i = 0
    while i < len(words):
        negate = words[i].upper() == "NOT"
        if negate:
            i += 1
        word = words[i].upper()
        if word in ("AFTER", "BEFORE") and i + 1 < len(words):
            target = _version(words[i + 1])
            value = PATCH >= target if word == "AFTER" else PATCH < target
            i += 2
        else:
            value = word in TAGS
            i += 1
        value = not value if negate else value
        if result is None:
            result = value
        elif op == "OR":
            result = result or value
        else:
            result = result and value
        if i < len(words) and words[i].upper() in ("AND", "OR"):
            op = words[i].upper()
            i += 1
    return bool(result)


def preprocess(text: str) -> str:
    """Blank out lines excluded by #if blocks, keeping line numbers."""
    out = []
    stack: list[list[bool]] = []  # [active, branch already taken]

    def parent_active() -> bool:
        return all(active for active, _ in stack[:-1])

    for line in text.split("\n"):
        match = DIRECTIVE.match(line)
        if match:
            keyword, rest = match.group(1).lower(), match.group(2)
            if keyword == "if":
                active = all(a for a, _ in stack) and condition(rest)
                stack.append([active, active])
            elif keyword == "elseif" and stack:
                active = (
                    parent_active() and not stack[-1][1] and condition(rest)
                )
                stack[-1] = [active, stack[-1][1] or active]
            elif keyword == "else" and stack:
                active = parent_active() and not stack[-1][1]
                stack[-1] = [active, True]
            elif keyword == "endif" and stack:
                stack.pop()
            out.append("")
            continue
        out.append(line if all(a for a, _ in stack) else "")
    return "\n".join(out)


# ---------------------------------------------------------------------
# Lua tokenizer (enough of Lua to walk data files safely)
# ---------------------------------------------------------------------
@dataclass
class Token:
    kind: str  # name, number, string, op
    value: str


NAME_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
NUMBER_RE = re.compile(
    r"0[xX][0-9a-fA-F]+|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?"
)
LONG_OPEN_RE = re.compile(r"\[(=*)\[")
OPS = ["...", "..", "==", "~=", "<=", ">=", "::", "//", "<<", ">>"]


def tokenize(src: str) -> list[Token]:
    tokens: list[Token] = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c.isspace():
            i += 1
            continue
        if src.startswith("--", i):
            long = LONG_OPEN_RE.match(src, i + 2)
            if long:
                close = "]" + long.group(1) + "]"
                end = src.find(close, long.end())
                i = n if end < 0 else end + len(close)
            else:
                end = src.find("\n", i)
                i = n if end < 0 else end + 1
            continue
        long = LONG_OPEN_RE.match(src, i)
        if long:
            close = "]" + long.group(1) + "]"
            end = src.find(close, long.end())
            end = n if end < 0 else end
            tokens.append(Token("string", src[long.end() : end]))
            i = end + len(close)
            continue
        if c in "\"'":
            j = i + 1
            while j < n and src[j] != c:
                j += 2 if src[j] == "\\" else 1
            tokens.append(Token("string", src[i + 1 : j]))
            i = j + 1
            continue
        if c.isdigit() or (c == "." and i + 1 < n and src[i + 1].isdigit()):
            match = NUMBER_RE.match(src, i)
            tokens.append(Token("number", match.group()))
            i = match.end()
            continue
        match = NAME_RE.match(src, i)
        if match:
            tokens.append(Token("name", match.group()))
            i = match.end()
            continue
        for op in OPS:
            if src.startswith(op, i):
                tokens.append(Token("op", op))
                i += len(op)
                break
        else:
            tokens.append(Token("op", c))
            i += 1
    return tokens


# ---------------------------------------------------------------------
# Constants (map IDs, race and class lists)
# ---------------------------------------------------------------------
@dataclass
class Constants:
    numbers: dict[str, int] = field(default_factory=dict)
    maps: dict[str, int] = field(default_factory=dict)
    lists: dict[str, list[int]] = field(default_factory=dict)

    def resolve(self, name: str) -> int | None:
        if name.startswith("MAP."):
            key = name[4:]
            return self.maps.get(key, self.numbers.get(key))
        return self.numbers.get(name, self.maps.get(name))


ASSIGN_NUMBER_RE = re.compile(
    r"^\s*(MAP\.)?([A-Z][A-Z0-9_]*)\s*=\s*(\d+)\s*[;,]?", re.MULTILINE
)


def load_constants(db: Path) -> Constants:
    const = Constants()
    shared_maps = db / "shared/lib/Constants/Maps.lua"
    for match in ASSIGN_NUMBER_RE.finditer(read(shared_maps)):
        const.numbers[match.group(2)] = int(match.group(3))
    for name in ("raceIDs.lua", "classIDs.lua"):
        parse_globals(read(db / "shared/constants" / name), const)
    forever = db / "forever/.config/constants"
    parse_globals(read(forever / "races.lua"), const)
    # Forever's own map IDs win over the shared ones.
    for match in ASSIGN_NUMBER_RE.finditer(read(forever / "maps.lua")):
        const.maps[match.group(2)] = int(match.group(3))
    return const


def parse_globals(src: str, const: Constants) -> None:
    """Pick up NAME = 123; and NAME = { A, B, ... }; statements."""
    tokens = tokenize(src)
    i = 0
    while i + 2 < len(tokens):
        name, eq, value = tokens[i], tokens[i + 1], tokens[i + 2]
        if not (name.kind == "name" and eq.value == "="):
            i += 1
            continue
        if value.kind == "number":
            const.numbers[name.value] = int(float(value.value))
            i += 3
        elif value.value == "{":
            items, j = [], i + 3
            while j < len(tokens) and tokens[j].value != "}":
                tok = tokens[j]
                if tok.kind == "name":
                    resolved = const.numbers.get(tok.value)
                    if resolved is not None:
                        items.append(resolved)
                    elif tok.value in const.lists:
                        items.extend(const.lists[tok.value])
                j += 1
            const.lists[name.value] = items
            i = j + 1
        else:
            i += 1


# ---------------------------------------------------------------------
# Walking the data files
# ---------------------------------------------------------------------
@dataclass
class Frame:
    kind: str  # call, table, paren, bracket
    name: str = ""
    map_id: int | None = None
    quest: dict | None = None
    capture: set[str] | None = None
    owner: Frame | None = None
    arg_index: int = 0
    arg_start: int = 0
    key: str | None = None
    value_start: int = 0
    at_entry_start: bool = True
    hidden: bool = False


def parse_value(tokens: list[Token]):
    """Turn a field's tokens into Python values (lists stay nested)."""
    if not tokens:
        return None
    first = tokens[0]
    if first.value == "{":
        items, depth, start = [], 0, 1
        for i, tok in enumerate(tokens):
            if tok.value in ("{", "(", "["):
                depth += 1
            elif tok.value in ("}", ")", "]"):
                depth -= 1
                if depth == 0:
                    if i > start:
                        items.append(parse_value(tokens[start:i]))
                    break
            elif tok.value in (",", ";") and depth == 1:
                items.append(parse_value(tokens[start:i]))
                start = i + 1
        return [item for item in items if item is not None]
    if first.kind == "number" and len(tokens) == 1:
        return (
            float(first.value) if "." in first.value else int(first.value, 0)
        )
    if first.kind == "name":
        if first.value in ("true", "false", "nil"):
            return {"true": True, "false": False}.get(first.value)
        if (
            len(tokens) == 3
            and tokens[1].value == "."
            and tokens[2].kind == "name"
        ):
            return f"{first.value}.{tokens[2].value}"
        if len(tokens) == 1:
            return first.value
    if first.kind == "string" and len(tokens) == 1:
        return first.value
    return ("expr", tokens)


def first_number(tokens: list[Token]) -> int | None:
    for tok in tokens:
        if tok.kind == "number":
            return int(float(tok.value))
    return None


class Walker:
    """Finds q(...) entries and the m(...)/instance they sit in."""

    def __init__(self, const: Constants) -> None:
        self.const = const
        self.quests: dict[int, dict] = {}

    def map_value(self, value) -> int | None:
        if isinstance(value, int):
            return value
        if isinstance(value, str):
            return self.const.resolve(value)
        if isinstance(value, list) and value:
            return self.map_value(value[0])
        return None

    def current_map(self, stack: list[Frame]) -> int | None:
        for frame in reversed(stack):
            if frame.map_id is not None:
                return frame.map_id
        return None

    def walk(self, tokens: list[Token], source: str) -> None:
        stack: list[Frame] = [Frame("table")]
        i = 0
        while i < len(tokens):
            tok = tokens[i]
            top = stack[-1]
            nxt = tokens[i + 1] if i + 1 < len(tokens) else None
            if tok.kind == "name" and nxt is not None and nxt.value == "(":
                stack.append(Frame("call", name=tok.value, arg_start=i + 2))
                i += 2
                continue
            if (
                tok.kind == "name"
                and nxt is not None
                and nxt.value == "="
                and top.kind == "table"
                and top.at_entry_start
            ):
                top.key, top.value_start = tok.value, i + 2
                top.at_entry_start = False
                i += 2
                continue
            if tok.value == "{":
                frame = Frame("table")
                if top.kind == "call":
                    frame.owner = top
                    if top.name in QUEST_CALLS and top.quest is not None:
                        frame.quest = top.quest
                        frame.capture = QUEST_FIELDS
                    elif top.name in MAP_CALLS:
                        frame.capture = MAP_FIELDS
                top.at_entry_start = False
                stack.append(frame)
            elif tok.value == "(":
                top.at_entry_start = False
                stack.append(Frame("paren"))
            elif tok.value == "[":
                top.at_entry_start = False
                stack.append(Frame("bracket"))
            elif tok.value in (",", ";"):
                self.end_entry(stack, tokens, i)
            elif tok.value in (")", "]", "}"):
                self.end_entry(stack, tokens, i)
                if len(stack) > 1:
                    stack.pop()
                if stack:
                    stack[-1].at_entry_start = False
            else:
                top.at_entry_start = False
            i += 1

    def end_entry(
        self, stack: list[Frame], tokens: list[Token], i: int
    ) -> None:
        top = stack[-1]
        if top.kind == "call":
            self.end_arg(stack, tokens[top.arg_start : i])
            top.arg_index += 1
            top.arg_start = i + 1
        elif top.kind == "table":
            if (
                top.key is not None
                and top.capture is not None
                and top.key in top.capture
            ):
                self.end_field(top, top.key, tokens[top.value_start : i])
            top.key = None
            top.at_entry_start = True

    def end_arg(self, stack: list[Frame], arg: list[Token]) -> None:
        call = stack[-1]
        if not arg or arg[0].value == "{":
            return
        value = parse_value(arg)
        if call.name == "root" and call.arg_index == 0:
            call.hidden = value in HIDDEN_ROOTS
        elif call.name in QUEST_CALLS and call.arg_index == 0:
            if isinstance(value, int):
                quest = self.quests.setdefault(value, {"id": value})
                quest.setdefault("parent_map", self.current_map(stack[:-1]))
                if not any(frame.hidden for frame in stack):
                    quest["visible"] = True
                call.quest = quest
        elif call.name in MAP_CALLS:
            map_id = self.map_value(value)
            # m(MAP, {...}) and maproot(CONTINENT, ZONE, {...}): the
            # last map argument is the one the contents belong to.
            if map_id is not None and call.name != "instanceroot":
                call.map_id = map_id

    def end_field(self, table: Frame, key: str, tokens: list[Token]) -> None:
        if table.quest is not None:
            quest = table.quest
            if key == "lvl":
                quest.setdefault("lvl", first_number(tokens))
            else:
                quest.setdefault(key, parse_value(tokens))
        elif table.owner is not None and table.owner.map_id is None:
            map_id = self.map_value(parse_value(tokens))
            if map_id is not None:
                table.owner.map_id = map_id


# ---------------------------------------------------------------------
# Turning raw quests into the add-on's data
# ---------------------------------------------------------------------
TIMELINE_RE = re.compile(
    r"^(CREATED|ADDED|REMOVED|DELETED)_(\d+)_(\d+)"
    r"(?:_(\d+))?$"
)


def in_game(timeline) -> bool:
    """Is the quest in the game at PATCH, going by its timeline?"""
    if not isinstance(timeline, list) or not timeline:
        return True
    events = []
    for order, entry in enumerate(timeline):
        if not isinstance(entry, str):
            continue
        match = TIMELINE_RE.match(entry.removeprefix("TIMELINE."))
        if match:
            version = tuple(int(g or 0) for g in match.groups()[1:])
            events.append((version, order, match.group(1)))
    if not events:
        return True
    events.sort()
    past = [e for e in events if e[0] <= PATCH]
    if not past:
        # Nothing has happened yet at PATCH: in the game unless its
        # first event is being added (in a later patch).
        return events[0][2] in ("REMOVED", "DELETED")
    return past[-1][2] in ("CREATED", "ADDED")


def start_map(quest: dict, walker: Walker) -> int | None:
    coord = quest.get("coord")
    if not coord and quest.get("coords"):
        coords = quest["coords"]
        coord = coords[0] if isinstance(coords, list) else None
    if isinstance(coord, list) and len(coord) >= 3:
        map_id = walker.map_value(coord[2])
        if map_id is not None:
            return map_id
    return quest.get("parent_map")


def id_list(value, const: Constants) -> list[int]:
    if value is None:
        return []
    if not isinstance(value, list):
        value = [value]
    out = []
    for item in value:
        if isinstance(item, int):
            out.append(item)
        elif isinstance(item, str):
            if item in const.lists:
                out.extend(const.lists[item])
            else:
                resolved = const.resolve(item)
                if resolved is not None:
                    out.append(resolved)
    return out


def build(walker: Walker, const: Constants) -> tuple[dict, dict, dict]:
    alliance = set(const.lists.get("ALLIANCE_ONLY", []))
    horde = set(const.lists.get("HORDE_ONLY", []))
    stats = {"found": len(walker.quests), "skipped": {}}

    def skip(reason: str) -> None:
        stats["skipped"][reason] = stats["skipped"].get(reason, 0) + 1

    kept: dict[int, dict] = {}
    breadcrumbs: set[int] = set()
    for qid, raw in walker.quests.items():
        if not raw.get("visible"):
            skip("hidden trigger or never implemented")
            continue
        if not in_game(raw.get("timeline")):
            skip("not in Forever")
            continue
        if raw.get("isBreadcrumb"):
            breadcrumbs.add(qid)
            skip("breadcrumb")
            continue
        if any(raw.get(flag) for flag in SKIP_FLAGS):
            skip("repeatable or profession")
            continue
        map_id = start_map(raw, walker)
        if map_id is None:
            skip("no map")
            continue
        entry: dict = {"map": map_id}
        if raw.get("lvl"):
            entry["l"] = raw["lvl"]
        races = set(id_list(raw.get("races"), const))
        if races and races == alliance:
            entry["f"] = "A"
        elif races and races == horde:
            entry["f"] = "H"
        elif races:
            entry["r"] = sorted(races)
        classes = id_list(raw.get("classes"), const)
        if classes:
            entry["c"] = sorted(set(classes))
        pre = id_list(raw.get("sourceQuests"), const) + id_list(
            raw.get("sourceQuest"), const
        )
        if pre:
            entry["p"] = pre
            needed = raw.get("sourceQuestNumRequired")
            if isinstance(needed, int) and needed < len(set(pre)):
                entry["n"] = needed
        alts = id_list(raw.get("altQuests"), const)
        if alts:
            entry["a"] = sorted(set(alts))
        if raw.get("minReputation"):
            entry["x"] = 1
        kept[qid] = entry

    # Prerequisites we can't track (breadcrumbs, removed quests) would
    # make a quest look unavailable forever, so drop them.
    for entry in kept.values():
        if "p" in entry:
            pre = sorted(
                {p for p in entry["p"] if p in kept and p not in breadcrumbs}
            )
            if pre:
                entry["p"] = pre
                if entry.get("n", 0) >= len(pre):
                    del entry["n"]
            else:
                del entry["p"]
                entry.pop("n", None)

    maps: dict[int, list[int]] = {}
    for qid, entry in sorted(kept.items()):
        maps.setdefault(entry.pop("map"), []).append(qid)
    stats["kept"] = len(kept)
    stats["maps"] = len(maps)
    return kept, maps, stats


# ---------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------
def lua_list(values: list[int]) -> str:
    return "{" + ",".join(str(v) for v in values) + "}"


def lua_entry(entry: dict) -> str:
    parts = []
    for key in ("l", "f", "r", "c", "p", "n", "a", "x"):
        if key not in entry:
            continue
        value = entry[key]
        if isinstance(value, list):
            parts.append(f"{key}={lua_list(value)}")
        elif isinstance(value, str):
            parts.append(f'{key}="{value}"')
        else:
            parts.append(f"{key}={value}")
    return "{" + ",".join(parts) + "}"


def wrap(items: list[str], indent: str, width: int = 79) -> list[str]:
    lines, line = [], indent
    for item in items:
        if len(line) + len(item) + 1 > width and line.strip():
            lines.append(line.rstrip())
            line = indent
        line += item + " "
    if line.strip():
        lines.append(line.rstrip())
    return lines


def render(kept: dict, maps: dict, commit: str, license_text: str) -> str:
    today = dt.datetime.now(dt.UTC).date().isoformat()
    notice = "\n".join(
        "-- " + line if line else "--"
        for line in license_text.strip().splitlines()
    )
    out = [
        "-- Zone Focus quest data. GENERATED FILE: do not edit by hand;",
        "-- rebuild it with tools/build_quest_db.py.",
        "--",
        "-- Quest data derived from All The Things",
        f"-- ({ATT_REPO}),",
        f"-- commit {commit}, built {today}.",
        "-- Used under the MIT License:",
        "--",
        notice,
        "",
        "local _, ns = ...",
        "",
        '-- quests[id] = { l = min level, f = faction ("A"/"H"),',
        "--   r = race IDs, c = class IDs, p = quests that must be done",
        "--   first (n = how many of them, if not all), a = alternative",
        "--   quests (one of them counts as done),",
        "--   x = 1 if it needs reputation we don't check }",
        "-- maps[uiMapID] = quest IDs that start on that map",
        "ns.QuestData = {",
        f'    commit = "{commit[:12]}",',
        f'    built = "{today}",',
        "    maps = {",
    ]
    for map_id in sorted(maps):
        ids = [f"{qid}," for qid in maps[map_id]]
        out.append(f"        [{map_id}] = {{")
        out.extend(wrap(ids, " " * 12))
        out.append("        },")
    out.append("    },")
    out.append("    quests = {")
    entries = [f"[{qid}]={lua_entry(kept[qid])}," for qid in sorted(kept)]
    out.extend(wrap(entries, " " * 8))
    out.append("    },")
    out.append("}")
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------
def read(path: Path) -> str:
    return preprocess(path.read_text(encoding="utf-8-sig"))


def clone_att(dest: Path) -> None:
    if (dest / ".git").exists():
        subprocess.run(
            ["git", "-C", str(dest), "pull", "--depth", "1"], check=True
        )
        return
    subprocess.run(
        [
            "git",
            "clone",
            "--depth",
            "1",
            "--filter=blob:none",
            "--sparse",
            ATT_REPO,
            str(dest),
        ],
        check=True,
    )
    subprocess.run(
        [
            "git",
            "-C",
            str(dest),
            "sparse-checkout",
            "set",
            "--no-cone",
            *SPARSE_PATHS,
        ],
        check=True,
    )


def git_commit(repo: Path) -> str:
    try:
        result = subprocess.run(
            ["git", "-C", str(repo), "rev-parse", "HEAD"],
            check=True,
            capture_output=True,
            text=True,
        )
        return result.stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return "unknown"


def main(argv: list[str] | None = None) -> int:
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument(
        "--att", type=Path, help="existing All The Things checkout"
    )
    parser.add_argument(
        "--cache",
        type=Path,
        default=here / ".att",
        help="where to clone ATT (default tools/.att)",
    )
    parser.add_argument(
        "--out", type=Path, default=here.parent / "ZoneFocusData.lua"
    )
    args = parser.parse_args(argv)

    repo = args.att
    if repo is None:
        repo = args.cache
        clone_att(repo)
    db = repo / DB_DIR

    const = load_constants(db)
    walker = Walker(const)
    for folder in QUEST_FOLDERS:
        for path in sorted((db / "forever" / folder).rglob("*.lua")):
            walker.walk(tokenize(read(path)), str(path))

    kept, maps, stats = build(walker, const)
    license_path = repo / "LICENSE"
    license_text = (
        license_path.read_text(encoding="utf-8")
        if license_path.exists()
        else "MIT License"
    )
    args.out.write_text(
        render(kept, maps, git_commit(repo), license_text),
        encoding="utf-8",
        newline="\n",
    )

    size = args.out.stat().st_size / 1024
    print(
        f"Found {stats['found']} quests, kept {stats['kept']} "
        f"on {stats['maps']} maps -> {args.out} ({size:.0f} KB)"
    )
    for reason, count in sorted(stats["skipped"].items()):
        print(f"  skipped {count}: {reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
