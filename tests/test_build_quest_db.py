import build_quest_db as b

SAMPLE = """
local BOOK = o(1, { description = "not a quest" })
maproot(MAP.EASTERN_KINGDOMS, MAP.STRANGLETHORN_VALE, {
    n(QUESTS, {
        q(595, {    -- The Bloodsail Buccaneers (1/5)
            coord = { 28.1, 76.2, MAP.STRANGLETHORN_VALE },
            lvl = 37,
        }),
        q(597, {
            sourceQuest = 595,
            races = ALLIANCE_ONLY,
            lvl = 37,
            groups = { objective(1, { provider = { "n", 1563 } }) },
        }),
        q(600, {
            coord = { 50, 50, MAP.WESTFALL },
            classes = { WARRIOR },
            -- #if NOT FOREVER
            lvl = 99,
            -- #else
            lvl = 30,
            -- #endif
        }),
        q(700, { repeatable = true }),
        q(701, { timeline = { TIMELINE.REMOVED_1_60_1 } }),
        q(702, { isBreadcrumb = true }),
        q(703, { sourceQuests = { 702, 595 } }),
    }),
});
root(ROOTS.HiddenQuestTriggers, {
    q(900, { coord = { 1, 1, MAP.STRANGLETHORN_VALE } }),
});
"""


def constants():
    const = b.Constants()
    const.maps.update(
        EASTERN_KINGDOMS=1415, STRANGLETHORN_VALE=1434, WESTFALL=1436
    )
    const.numbers.update(HUMAN=1, DWARF=3, ORC=2, WARRIOR=1)
    const.lists.update(ALLIANCE_ONLY=[1, 3], HORDE_ONLY=[2])
    return const


def build_sample():
    const = constants()
    walker = b.Walker(const)
    walker.walk(b.tokenize(b.preprocess(SAMPLE)), "sample")
    return b.build(walker, const)


def test_quests_land_on_their_start_map():
    _, maps, _ = build_sample()
    assert maps[1434] == [595, 597, 703]
    assert maps[1436] == [600]


def test_fields():
    kept, _, _ = build_sample()
    assert kept[595] == {"l": 37}
    assert kept[597] == {"l": 37, "f": "A", "p": [595]}
    assert kept[600] == {"l": 30, "c": [1]}


def test_skips_and_breadcrumb_prereqs():
    kept, _, stats = build_sample()
    for qid in (700, 701, 702, 900):
        assert qid not in kept
    # The breadcrumb is dropped from 703's prerequisites.
    assert kept[703] == {"p": [595]}
    assert stats["skipped"]["breadcrumb"] == 1


def test_condition():
    assert b.condition("FOREVER")
    assert not b.condition("NOT ANYCLASSIC")
    assert not b.condition("AFTER TBC")
    assert b.condition("BEFORE 2.0.1")


def test_in_game():
    assert b.in_game(None)
    assert b.in_game(["TIMELINE.ADDED_1_60_1"])
    assert not b.in_game(["TIMELINE.REMOVED_1_60_1"])
    assert b.in_game(["REMOVED_5_0_4"])
    assert not b.in_game(["ADDED_2_0_1"])


def test_tokenizer_skips_comments_and_long_strings():
    tokens = b.tokenize("--[[ q(1, {}) ]] x = [[q(2)]] -- q(3)\n")
    assert [t.value for t in tokens] == ["x", "=", "q(2)"]
