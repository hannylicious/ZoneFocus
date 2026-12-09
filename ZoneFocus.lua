-- Zone Focus: keep the quest tracker in sync with the zone you're in.
-- Copyright (c) 2026 hannylicious. MIT License; see LICENSE.
-- Supports both the modern C_QuestLog API and the older Classic-style
-- globals, since WoW Forever mixes Classic and modern systems.

local ADDON_NAME, ns = ...
local frame = CreateFrame("Frame")
local pending = false
local syncAfterCombat = nil  -- nil, "auto" or "manual"

local MODERN = C_QuestLog and C_QuestLog.GetInfo ~= nil

-- ---------------------------------------------------------------------
-- Default zone groups
--
-- Key:   the zone you're standing in (what /zf debug shows as
--        "Zone (real)").
-- Value: extra quest log headers to track while you're there. Quests
--        under the zone's own header are always tracked.
--
-- These are only the starting point. They're copied into your saved
-- settings the first time the add-on loads; after that, edit them in
-- game with /zf config (or /zf add, /zf remove). /zf reset restores
-- this list.
-- ---------------------------------------------------------------------
local DEFAULT_GROUPS = {
    -- Eastern Kingdoms dungeons and raids, by entrance zone
    ["Dun Morogh"] = {"Gnomeregan"},
    ["Westfall"] = {"The Deadmines"},
    ["Stormwind City"] = {"The Stockade", "Stormwind Stockade"},
    ["Silverpine Forest"] = {"Shadowfang Keep"},
    ["Tirisfal Glades"] = {"Scarlet Monastery", "Ruins of Lordaeron"},
    ["Badlands"] = {"Uldaman"},
    ["Swamp of Sorrows"] = {"Sunken Temple",
        "The Temple of Atal'Hakkar"},
    ["Stranglethorn Vale"] = {"Zul'Gurub", "The Drowned City"},
    ["Western Plaguelands"] = {"Scholomance"},
    ["Eastern Plaguelands"] = {"Stratholme", "Stratholme: Living",
        "Stratholme: Undead"},
    ["Searing Gorge"] = {"Blackrock Mountain", "Blackrock Depths",
        "Blackrock Spire", "Molten Core"},
    ["Burning Steppes"] = {"Blackrock Mountain", "Blackrock Depths",
        "Blackrock Spire", "Molten Core", "Blackwing Lair"},
    ["Blackrock Mountain"] = {"Blackrock Depths", "Blackrock Spire",
        "Molten Core", "Blackwing Lair"},

    -- Kalimdor dungeons and raids, by entrance zone
    ["Orgrimmar"] = {"Ragefire Chasm"},
    ["The Barrens"] = {"Wailing Caverns", "Razorfen Kraul",
        "Razorfen Downs"},
    ["Ashenvale"] = {"Blackfathom Deeps"},
    ["Desolace"] = {"Maraudon"},
    ["Tanaris"] = {"Zul'Farrak"},
    ["Feralas"] = {"Dire Maul", "Dire Maul: East", "Dire Maul: West",
        "Dire Maul: North"},
    ["Dustwallow Marsh"] = {"Onyxia's Lair", "Alcaz Prison"},
    ["Silithus"] = {"Ruins of Ahn'Qiraj", "Temple of Ahn'Qiraj",
        "Ahn'Qiraj"},
    ["Azshara"] = {"Blackmaw Hold"},
    ["Un'Goro Crater"] = {"The Shaper's Terrace", "Shaper's Terrace"},

    -- WoW Forever dungeons in other zones. Entrances from the All The
    -- Things data; Krol'dok, Alcaz and Blackmaw are marked unverified
    -- there.
    ["Alterac Mountains"] = {"City of Dalaran"},
    ["City of Dalaran"] = {"Alterac Mountains"},
    ["Riverglades"] = {"Krol'dok Stronghold"},

    -- Tracked in every zone. Add e.g. a profession or "Seasonal".
    ["Everywhere"] = {},
}

-- Bump this when DEFAULT_GROUPS gains entries: saved settings from an
-- older version get the new ones merged in (nothing is removed).
local DEFAULTS_VERSION = 3

-- ---------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------
local function Trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function Say(...)
    print("|cff33ccffZone Focus:|r", ...)
end

local function CopyGroups(src)
    local out = {}
    for zone, headers in pairs(src) do
        local list = {}
        for i, header in ipairs(headers) do
            list[i] = header
        end
        out[zone] = list
    end
    return out
end

local function Groups()
    return ZoneFocusDB.groups
end

-- Zone and header names are matched without caring about capitals,
-- so "dun morogh" finds "Dun Morogh".
local function FindZoneKey(zone)
    if Groups()[zone] then
        return zone
    end
    local lower = zone:lower()
    for key in pairs(Groups()) do
        if key:lower() == lower then
            return key
        end
    end
    return nil
end

local function SortedZones()
    local zones = {}
    for zone in pairs(Groups()) do
        zones[#zones + 1] = zone
    end
    table.sort(zones)
    return zones
end

-- Set of lowercased quest log headers to track in a given zone.
-- The "Everywhere" group: headers tracked in every zone (e.g. a
-- profession or "Seasonal"). Not a real zone name, so it can't clash.
local EVERYWHERE = "Everywhere"

-- With everywhere = true (the tracker), this also includes the
-- Everywhere group and your class's header, since the game files
-- class quests under "Warrior", "Mage" and so on instead of a zone.
local function HeadersFor(zone, everywhere)
    local set = {[zone:lower()] = true}
    local key = FindZoneKey(zone)
    for _, header in ipairs(key and Groups()[key] or {}) do
        set[header:lower()] = true
    end
    if everywhere then
        for _, header in ipairs(Groups()[EVERYWHERE] or {}) do
            set[header:lower()] = true
        end
        if ZoneFocusDB.classQuests then
            local className = UnitClass("player")
            if className then
                set[className:lower()] = true
            end
        end
    end
    return set
end

-- Replace a zone's list, dropping blanks, duplicates and the zone
-- itself (its own quests are always tracked anyway).
local function SetGroup(zone, headers)
    local clean, seen = {}, {[zone:lower()] = true}
    for _, header in ipairs(headers) do
        header = Trim(header)
        if header ~= "" and not seen[header:lower()] then
            seen[header:lower()] = true
            clean[#clean + 1] = header
        end
    end
    Groups()[zone] = clean
end

-- ---------------------------------------------------------------------
-- API shims
-- ---------------------------------------------------------------------
local function NumEntries()
    if MODERN then
        -- Returns (rows, quests); we only want rows.
        return (C_QuestLog.GetNumQuestLogEntries())
    end
    return GetNumQuestLogEntries()
end

-- Returns title, isHeader, questID, isHidden for a quest log row.
local function EntryInfo(index)
    if MODERN then
        local info = C_QuestLog.GetInfo(index)
        if not info then
            return nil
        end
        return info.title, info.isHeader, info.questID, info.isHidden
    end
    local title, _, _, isHeader, _, _, _, questID = GetQuestLogTitle(index)
    return title, isHeader, questID, false
end

local function IsWatched(q)
    if MODERN then
        return C_QuestLog.GetQuestWatchType(q.questID) ~= nil
    end
    return IsQuestWatched(q.index)
end

local function Watch(q)
    if MODERN then
        C_QuestLog.AddQuestWatch(q.questID)
    else
        AddQuestWatch(q.index)
    end
end

local function Unwatch(q)
    if MODERN then
        C_QuestLog.RemoveQuestWatch(q.questID)
    else
        RemoveQuestWatch(q.index)
    end
end

local function LogHeaders()
    local list = {}
    for i = 1, NumEntries() do
        local title, isHeader = EntryInfo(i)
        if isHeader and title then
            list[#list + 1] = title
        end
    end
    return list
end

-- ---------------------------------------------------------------------
-- Core logic
-- ---------------------------------------------------------------------
local function GetQuests()
    local quests, header = {}, nil
    for i = 1, NumEntries() do
        local title, isHeader, questID, isHidden = EntryInfo(i)
        if isHeader then
            header = title
        elseif title and not isHidden then
            quests[#quests + 1] = {
                index = i,
                questID = questID,
                title = title,
                header = header,
            }
        end
    end
    return quests
end

-- The quest log holds at most 40 quests, so the tracker never needs
-- more than that. Use the game's own limit if it has one.
local function MaxWatch()
    local consts = Constants and Constants.QuestWatchConsts
    return MAX_WATCHABLE_QUESTS
        or (consts and consts.MAX_QUEST_WATCHES)
        or MAX_QUESTS
        or 40
end

-- manual = true when the player asked for it (/zf sync or the button);
-- automatic syncs are skipped when auto update is turned off.
local function Sync(manual)
    pending = false
    if not manual and not ZoneFocusDB.auto then
        return
    end
    if InCombatLockdown() then
        if manual then
            Say("in combat; will sync when combat ends.")
            syncAfterCombat = "manual"
        elseif syncAfterCombat == nil then
            syncAfterCombat = "auto"
        end
        frame:RegisterEvent("PLAYER_REGEN_ENABLED")
        return
    end

    local zone = GetRealZoneText()
    if not zone or zone == "" then
        return
    end

    local headers = HeadersFor(zone, true)
    local quests = GetQuests()
    local maxWatch = MaxWatch()
    local toAdd = {}

    -- Untrack first so there's room under the watch limit. Per-quest
    -- rules win over the zone: "always" tracks it everywhere (and goes
    -- first if the limit is tight), "never" keeps it off the tracker.
    for _, q in ipairs(quests) do
        local rule = ZoneFocusDB.rules[q.questID]
        local want
        if rule == "always" then
            want = true
        elseif rule == "never" then
            want = false
        else
            want = q.header ~= nil and headers[q.header:lower()] == true
        end
        local watched = IsWatched(q)
        if watched and not want then
            Unwatch(q)
        elseif want and not watched then
            if rule == "always" then
                table.insert(toAdd, 1, q)
            else
                toAdd[#toAdd + 1] = q
            end
        end
    end

    local watchedCount = 0
    for _, q in ipairs(quests) do
        if IsWatched(q) then
            watchedCount = watchedCount + 1
        end
    end

    for _, q in ipairs(toAdd) do
        if watchedCount >= maxWatch then
            break
        end
        Watch(q)
        watchedCount = watchedCount + 1
    end

    if manual then
        Say("synced to", zone)
    end
end

-- Debounce: many events fire in bursts, so wait a beat and sync once.
local function QueueSync()
    if pending or not ZoneFocusDB.auto then
        return
    end
    pending = true
    C_Timer.After(0.5, function() Sync(false) end)
end

-- ---------------------------------------------------------------------
-- Quest count reports (/zf report, or automatically on zone change)
-- ---------------------------------------------------------------------
local CHANNELS = {
    {key = "self", label = "Whisper me"},
    {key = "print", label = "My chat window only"},
    {key = "group", label = "Party / raid"},
    {key = "guild", label = "Guild"},
    {key = "say", label = "Say"},
}

local CHANNEL_ALIASES = {
    me = "self", self = "self", whisper = "self",
    chat = "print", print = "print",
    party = "group", raid = "group", group = "group",
    guild = "guild",
    say = "say",
}

local function ChannelLabel(key)
    for _, c in ipairs(CHANNELS) do
        if c.key == key then
            return c.label
        end
    end
    return tostring(key)
end

local function NextChannel(key)
    for i, c in ipairs(CHANNELS) do
        if c.key == key then
            return CHANNELS[i % #CHANNELS + 1].key
        end
    end
    return CHANNELS[1].key
end

local function PlayerMapID()
    if C_Map and C_Map.GetBestMapForUnit then
        return C_Map.GetBestMapForUnit("player")
    end
    return nil
end

-- Ask the game to load the map's quest markers so they're ready
-- by the time we count them.
local function RequestMapQuests()
    local mapID = PlayerMapID()
    if mapID and C_QuestLine and C_QuestLine.RequestQuestLinesForMap then
        C_QuestLine.RequestQuestLinesForMap(mapID)
    end
end

-- Quests the world map shows as available to pick up (the "!"
-- markers). Returns nil if this client can't tell us.
local function CountAvailable()
    local mapID = PlayerMapID()
    if not (mapID and C_QuestLine
            and C_QuestLine.GetAvailableQuestLines) then
        return nil
    end
    local lines = C_QuestLine.GetAvailableQuestLines(mapID)
    if type(lines) ~= "table" then
        return nil
    end
    local seen, count = {}, 0
    for _, info in ipairs(lines) do
        local id = info.questID
        if id and not info.isHidden and not seen[id] then
            seen[id] = true
            count = count + 1
        end
    end
    return count
end

-- Quests in the log for this zone (its group included), and how many
-- of those are ready to turn in.
local function CountInLog(zone)
    local headers = HeadersFor(zone)
    local have, done = 0, 0
    for _, q in ipairs(GetQuests()) do
        if q.header and headers[q.header:lower()] then
            have = have + 1
            if MODERN and C_QuestLog.IsComplete
                    and C_QuestLog.IsComplete(q.questID) then
                done = done + 1
            end
        end
    end
    return have, done
end

-- ---------------------------------------------------------------------
-- Quest database (ZoneFocusData.lua, built from All The Things)
-- ---------------------------------------------------------------------
local function QuestDB()
    return ns and ns.QuestData
end

local function IsFlaggedDone(id)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        return C_QuestLog.IsQuestFlaggedCompleted(id)
    end
    if IsQuestFlaggedCompleted then
        return IsQuestFlaggedCompleted(id)
    end
    return false
end

-- Done, or one of its alternatives is (e.g. the other faction's
-- version of a shared quest chain step).
local function QuestDone(id, q)
    if IsFlaggedDone(id) then
        return true
    end
    for _, alt in ipairs(q.a or {}) do
        if IsFlaggedDone(alt) then
            return true
        end
    end
    return false
end

local function Contains(list, value)
    for _, v in ipairs(list) do
        if v == value then
            return true
        end
    end
    return false
end

local function Me()
    local _, _, raceID = UnitRace("player")
    local _, _, classID = UnitClass("player")
    local faction = UnitFactionGroup("player")
    return {
        faction = faction == "Alliance" and "A"
            or faction == "Horde" and "H" or nil,
        race = raceID,
        class = classID,
        level = UnitLevel("player") or 1,
    }
end

-- Can this character ever take the quest (faction, race, class)?
local function ForMe(q, me)
    if q.f and q.f ~= me.faction then
        return false
    end
    if q.r and not Contains(q.r, me.race) then
        return false
    end
    if q.c and not Contains(q.c, me.class) then
        return false
    end
    return true
end

local function PrereqsDone(q)
    if not q.p then
        return true
    end
    local needed, done = q.n or #q.p, 0
    for _, id in ipairs(q.p) do
        local pre = QuestDB().quests[id]
        if IsFlaggedDone(id) or (pre and QuestDone(id, pre)) then
            done = done + 1
            if done >= needed then
                return true
            end
        end
    end
    return false
end

local function MapInfo(mapID)
    return C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
end

-- Is mapID inside ancestorID (e.g. Northshire inside Elwynn)?
local function MapIsInside(mapID, ancestorID)
    for _ = 1, 6 do
        local info = MapInfo(mapID)
        if not info or not info.parentMapID or info.parentMapID == 0 then
            return false
        end
        mapID = info.parentMapID
        if mapID == ancestorID then
            return true
        end
    end
    return false
end

-- The database maps that make up the zone you're in: the map itself
-- plus any smaller maps inside it. If your map has none (a cave, say),
-- use the closest bigger map that does, stopping short of continents.
local zoneMapsCache = {}

local function ZoneMaps(mapID, depth)
    local db = QuestDB()
    depth = depth or 0
    if not (db and mapID and mapID ~= 0) or depth > 4 then
        return {}
    end
    if zoneMapsCache[mapID] then
        return zoneMapsCache[mapID]
    end
    local list = {}
    for dbMap in pairs(db.maps) do
        if dbMap == mapID or MapIsInside(dbMap, mapID) then
            list[#list + 1] = dbMap
        end
    end
    if #list == 0 then
        local info = MapInfo(mapID)
        local parent = info and info.parentMapID
        local parentInfo = parent and MapInfo(parent)
        -- Enum.UIMapType: 0 cosmic, 1 world, 2 continent, 3 zone.
        if parent and parent ~= 0 and parent ~= mapID and parentInfo
                and (parentInfo.mapType or 0) > 2 then
            list = ZoneMaps(parent, depth + 1)
        end
    end
    zoneMapsCache[mapID] = list
    return list
end

-- Counts for the quests that start in this zone and suit this
-- character. nil if the database has nothing for the zone.
-- With ids = true, also lists the quest IDs behind each count (for
-- /zf debug).
local function ZoneStats(mapID, ids)
    local maps = ZoneMaps(mapID)
    if #maps == 0 then
        return nil
    end
    local db, me = QuestDB(), Me()
    local inLog = {}
    for _, q in ipairs(GetQuests()) do
        if q.questID then
            inLog[q.questID] = true
        end
    end
    local stats = {total = 0, done = 0, available = 0, later = 0,
        availableIDs = {}, laterIDs = {}}
    for _, dbMap in ipairs(maps) do
        for _, id in ipairs(db.maps[dbMap]) do
            local q = db.quests[id]
            if q and ForMe(q, me) then
                stats.total = stats.total + 1
                if QuestDone(id, q) then
                    stats.done = stats.done + 1
                elseif not inLog[id] and not q.x and PrereqsDone(q) then
                    if (q.l or 0) <= me.level then
                        stats.available = stats.available + 1
                        if ids then
                            table.insert(stats.availableIDs, id)
                        end
                    else
                        stats.later = stats.later + 1
                        if ids then
                            table.insert(stats.laterIDs,
                                ("%d(L%d)"):format(id, q.l))
                        end
                    end
                end
            end
        end
    end
    return stats
end

-- Plain text only: chat messages can't carry colour codes.
local function BuildReport(zone)
    local have, ready = CountInLog(zone)
    local text = ("[Zone Focus] %s: %d in my log"):format(zone, have)
    if ready > 0 then
        text = text .. (" (%d ready to turn in)"):format(ready)
    end
    local stats = ZoneStats(PlayerMapID())
    if stats then
        text = text .. ("; %d of %d done, %d more I can pick up"):format(
            stats.done, stats.total, stats.available)
        if stats.later > 0 then
            text = text .. (" (+%d at a higher level)"):format(
                stats.later)
        end
    else
        -- No database entry for this zone: fall back to map markers.
        local available = CountAvailable()
        if available then
            text = text .. ("; %d more available on the map"):format(
                available)
        end
    end
    return text .. "."
end

-- WoW Forever characters have a first and last name, and whispers
-- need the full one. Collect every name the game will give us so we
-- can pick the right one (and show them all in /zf debug).
local function NameCandidates()
    local list = {}
    local function add(label, value)
        if type(value) == "string" and value ~= "" then
            list[#list + 1] = {label = label, value = value}
        end
    end
    add("UnitName", (UnitName("player")))
    if UnitFullName then
        add("UnitFullName", (UnitFullName("player")))
    end
    if GetUnitName then
        add("GetUnitName", GetUnitName("player", true))
    end
    if UnitNameUnmodified then
        add("UnitNameUnmodified", (UnitNameUnmodified("player")))
    end
    if GetPlayerInfoByGUID and UnitGUID then
        local guid = UnitGUID("player")
        if guid then
            local _, _, _, _, _, name = GetPlayerInfoByGUID(guid)
            add("GetPlayerInfoByGUID", name)
        end
    end
    return list
end

-- Prefer a name with a space in it ("First Last") over a bare first
-- name.
local function DetectedName()
    local best
    for _, c in ipairs(NameCandidates()) do
        if not best or (c.value:find(" ") and not best:find(" ")) then
            best = c.value
        end
    end
    return best
end

local function WhisperTarget()
    local saved = ZoneFocusDB.whisperName
    if saved and saved ~= "" then
        return saved
    end
    return DetectedName()
end

-- The last whisper we sent ourselves, so a "no player named" error
-- can be caught and the report shown in the chat window instead.
local lastWhisper

local function SendChat(text, chatType, target)
    local send = SendChatMessage
        or (C_ChatInfo and C_ChatInfo.SendChatMessage)
    send(text, chatType, nil, target)
end

-- typed = true when the player ran /zf report or clicked Report now.
-- Say needs that: the game only allows it in response to a key press
-- or click. Anything that can't be sent goes to your chat window.
local function Report(typed)
    local zone = GetRealZoneText()
    if not zone or zone == "" then
        return
    end
    local text = BuildReport(zone)
    local channel = ZoneFocusDB.channel
    local target = channel == "self" and WhisperTarget()
    if target then
        lastWhisper = {target = target, text = text, time = GetTime()}
        SendChat(text, "WHISPER", target)
    elseif channel == "group" and IsInGroup() then
        SendChat(text, IsInRaid() and "RAID" or "PARTY")
    elseif channel == "guild" and IsInGuild() then
        SendChat(text, "GUILD")
    elseif channel == "say" and typed then
        SendChat(text, "SAY")
    else
        print(text)
    end
end

-- Report once per new zone, after giving the quest log and map
-- markers a moment to load.
local lastAnnounced

local function MaybeAnnounce()
    if not ZoneFocusDB.announce then
        return
    end
    local zone = GetRealZoneText()
    if not zone or zone == "" or zone == lastAnnounced then
        return
    end
    lastAnnounced = zone
    C_Timer.After(2, function()
        if GetRealZoneText() == zone then
            Report(false)
        end
    end)
end

-- ---------------------------------------------------------------------
-- Settings window (/zf config)
-- ---------------------------------------------------------------------
local config
local selectedZone
local RefreshConfig, ResetGroups, UpdateMinimapButton
local ApplyPanelSettings, OpenRules, InitSettings, PlacePanel

-- Write the editor's text back to the selected zone.
local function SaveEditor()
    if not (config and selectedZone and Groups()[selectedZone]) then
        return
    end
    local lines = {}
    for line in (config.editor:GetText() .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line
    end
    SetGroup(selectedZone, lines)
end

local function SelectZone(zone)
    SaveEditor()
    selectedZone = zone
    RefreshConfig()
end

local function AddZone(zone)
    zone = Trim(zone or "")
    if zone == "" then
        return
    end
    local key = FindZoneKey(zone)
    if not key then
        Groups()[zone] = {}
        key = zone
    end
    SelectZone(key)
end

local function ListButton(i)
    local b = config.buttons[i]
    if b then
        return b
    end
    b = CreateFrame("Button", nil, config.listChild)
    b:SetSize(176, 18)
    b:SetPoint("TOPLEFT", 0, -(i - 1) * 18)
    b:SetHighlightTexture(
        "Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

    local sel = b:CreateTexture(nil, "BACKGROUND")
    sel:SetAllPoints()
    sel:SetColorTexture(1, 0.82, 0, 0.25)
    b.sel = sel

    local text = b:CreateFontString(nil, "OVERLAY",
        "GameFontHighlightSmall")
    text:SetPoint("LEFT", 4, 0)
    text:SetPoint("RIGHT", -4, 0)
    text:SetJustifyH("LEFT")
    b.text = text

    b:SetScript("OnClick", function(self)
        SelectZone(self.zone)
    end)
    config.buttons[i] = b
    return b
end

RefreshConfig = function()
    if not config then
        return
    end
    config.auto:SetChecked(ZoneFocusDB.auto)
    config.classQuests:SetChecked(ZoneFocusDB.classQuests)
    config.minimap:SetChecked(not ZoneFocusDB.minimap.hide)
    config.showPanel:SetChecked(ZoneFocusDB.panel.shown)
    config.lockPanel:SetChecked(ZoneFocusDB.panel.locked)
    config.announce:SetChecked(ZoneFocusDB.announce)
    local label = ChannelLabel(ZoneFocusDB.channel)
    if ZoneFocusDB.channel == "say" then
        label = label .. " (manual only)"
    end
    config.channel:SetText(label)
    if not config.whisperName:HasFocus() then
        config.whisperName:SetText(ZoneFocusDB.whisperName or "")
    end
    config.whisperHint:SetText(("Leave blank to use: %s"):format(
        tostring(DetectedName())))

    if selectedZone and not Groups()[selectedZone] then
        selectedZone = nil
    end

    local zones = SortedZones()
    for i, zone in ipairs(zones) do
        local b = ListButton(i)
        b.zone = zone
        local count = #Groups()[zone]
        b.text:SetText(("%s |cff999999(%d)|r"):format(zone, count))
        b.sel:SetShown(zone == selectedZone)
        b:Show()
    end
    for i = #zones + 1, #config.buttons do
        config.buttons[i]:Hide()
    end
    config.listChild:SetHeight(math.max(1, #zones * 18))

    if selectedZone then
        if selectedZone == EVERYWHERE then
            config.editorLabel:SetText("In |cffffd100every|r zone, "
                .. "also track quests under these quest log headers "
                .. "(one per line), e.g. a profession:")
        else
            config.editorLabel:SetText(("While in |cffffd100%s|r, "
                .. "also track quests under these quest log headers "
                .. "(one per line):"):format(selectedZone))
        end
        config.editor:SetText(
            table.concat(Groups()[selectedZone], "\n"))
        config.editor:Enable()
        config.save:Enable()
        config.delete:Enable()
    else
        config.editorLabel:SetText("Pick a zone on the left, or add "
            .. "one below the list.")
        config.editor:SetText("")
        config.editor:Disable()
        config.save:Disable()
        config.delete:Disable()
    end

    local headers = LogHeaders()
    config.logHeaders:SetText("Headers in your quest log right now: "
        .. (#headers > 0 and table.concat(headers, ", ") or "none"))
end

local function MakeButton(parent, label, width)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(label)
    return b
end

local function DarkBackground(parent, anchor)
    local bg = parent:CreateTexture(nil, "BACKGROUND")
    bg:SetPoint("TOPLEFT", anchor, -4, 4)
    bg:SetPoint("BOTTOMRIGHT", anchor, 4, -4)
    bg:SetColorTexture(0, 0, 0, 0.35)
end

local function BuildConfig()
    local f = CreateFrame("Frame", "ZoneFocusConfigFrame", UIParent,
        "BasicFrameTemplateWithInset")
    f:SetSize(600, 580)
    f:SetPoint("CENTER")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetFrameStrata("DIALOG")
    f:Hide()
    tinsert(UISpecialFrames, "ZoneFocusConfigFrame")  -- Esc closes
    f.buttons = {}
    config = f

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -6)
    title:SetText("Zone Focus settings")

    -- Auto update toggle
    local auto = CreateFrame("CheckButton", nil, f,
        "UICheckButtonTemplate")
    auto:SetPoint("TOPLEFT", 12, -30)
    auto:SetScript("OnClick", function(self)
        ZoneFocusDB.auto = self:GetChecked() and true or false
        if ZoneFocusDB.auto then
            Sync(false)
        end
    end)
    f.auto = auto
    local autoLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontHighlight")
    autoLabel:SetPoint("LEFT", auto, "RIGHT", 2, 1)
    autoLabel:SetText("Auto update on zone change")

    local classQuests = CreateFrame("CheckButton", nil, f,
        "UICheckButtonTemplate")
    classQuests:SetPoint("TOPLEFT", 250, -30)
    classQuests:SetScript("OnClick", function(self)
        ZoneFocusDB.classQuests = self:GetChecked() and true or false
        Sync(false)
    end)
    f.classQuests = classQuests
    local classLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontHighlight")
    classLabel:SetPoint("LEFT", classQuests, "RIGHT", 2, 1)
    classLabel:SetText("Always track class quests")

    local syncNow = MakeButton(f, "Sync now", 90)
    syncNow:SetPoint("TOPRIGHT", -16, -34)
    syncNow:SetScript("OnClick", function()
        SaveEditor()
        Sync(true)
    end)

    -- Zone list
    local zonesLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontNormal")
    zonesLabel:SetPoint("TOPLEFT", 16, -68)
    zonesLabel:SetText("Zones")

    local list = CreateFrame("ScrollFrame", nil, f,
        "UIPanelScrollFrameTemplate")
    list:SetPoint("TOPLEFT", 16, -88)
    list:SetSize(176, 262)
    DarkBackground(f, list)
    local listChild = CreateFrame("Frame", nil, list)
    listChild:SetSize(176, 1)
    list:SetScrollChild(listChild)
    f.listChild = listChild

    local newZone = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    newZone:SetSize(124, 20)
    newZone:SetPoint("TOPLEFT", 22, -366)
    newZone:SetAutoFocus(false)
    newZone:SetScript("OnEnterPressed", function(self)
        AddZone(self:GetText())
        self:SetText("")
        self:ClearFocus()
    end)

    local add = MakeButton(f, "Add", 54)
    add:SetPoint("LEFT", newZone, "RIGHT", 6, 0)
    add:SetScript("OnClick", function()
        AddZone(newZone:GetText())
        newZone:SetText("")
        newZone:ClearFocus()
    end)

    local addHere = MakeButton(f, "Add current zone", 186)
    addHere:SetPoint("TOPLEFT", 14, -394)
    addHere:SetScript("OnClick", function()
        AddZone(GetRealZoneText())
    end)

    -- Header editor
    local editorLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontHighlight")
    editorLabel:SetPoint("TOPLEFT", 230, -68)
    editorLabel:SetWidth(344)
    editorLabel:SetJustifyH("LEFT")
    f.editorLabel = editorLabel

    local editScroll = CreateFrame("ScrollFrame", nil, f,
        "UIPanelScrollFrameTemplate")
    editScroll:SetPoint("TOPLEFT", 230, -104)
    editScroll:SetSize(320, 170)
    DarkBackground(f, editScroll)
    local editor = CreateFrame("EditBox", nil, editScroll)
    editor:SetMultiLine(true)
    editor:SetAutoFocus(false)
    editor:SetFontObject(ChatFontNormal)
    editor:SetWidth(316)
    editor:SetScript("OnEscapePressed", editor.ClearFocus)
    editScroll:SetScrollChild(editor)
    -- Clicking anywhere in the box focuses the editor.
    editScroll:SetScript("OnMouseDown", function()
        editor:SetFocus()
    end)
    f.editor = editor

    local save = MakeButton(f, "Save", 80)
    save:SetPoint("TOPLEFT", 226, -284)
    save:SetScript("OnClick", function()
        SaveEditor()
        editor:ClearFocus()
        RefreshConfig()
        Say("saved", selectedZone)
        Sync(false)
    end)
    f.save = save

    local delete = MakeButton(f, "Delete zone", 110)
    delete:SetPoint("LEFT", save, "RIGHT", 8, 0)
    delete:SetScript("OnClick", function()
        Groups()[selectedZone] = nil
        selectedZone = nil
        RefreshConfig()
        Sync(false)
    end)
    f.delete = delete

    local logHeaders = f:CreateFontString(nil, "OVERLAY",
        "GameFontDisableSmall")
    logHeaders:SetPoint("TOPLEFT", 230, -318)
    logHeaders:SetWidth(344)
    logHeaders:SetJustifyH("LEFT")
    logHeaders:SetJustifyV("TOP")
    f.logHeaders = logHeaders

    -- Quest count reports
    local announce = CreateFrame("CheckButton", nil, f,
        "UICheckButtonTemplate")
    announce:SetPoint("TOPLEFT", 12, -434)
    announce:SetScript("OnClick", function(self)
        ZoneFocusDB.announce = self:GetChecked() and true or false
    end)
    f.announce = announce
    local announceLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontHighlight")
    announceLabel:SetPoint("LEFT", announce, "RIGHT", 2, 1)
    announceLabel:SetText("Report quest counts when I change zones")

    local sendTo = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    sendTo:SetPoint("TOPLEFT", 326, -442)
    sendTo:SetText("Send to:")

    -- Click to cycle through the channels.
    local channel = MakeButton(f, "", 190)
    channel:SetPoint("LEFT", sendTo, "RIGHT", 8, 0)
    channel:SetScript("OnClick", function()
        ZoneFocusDB.channel = NextChannel(ZoneFocusDB.channel)
        RefreshConfig()
    end)
    f.channel = channel

    -- Full character name for "Whisper me" (blank = auto-detect).
    local nameLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontNormal")
    nameLabel:SetPoint("TOPLEFT", 16, -476)
    nameLabel:SetText("Whisper name:")

    local whisperName = CreateFrame("EditBox", nil, f,
        "InputBoxTemplate")
    whisperName:SetSize(170, 20)
    whisperName:SetPoint("LEFT", nameLabel, "RIGHT", 12, 0)
    whisperName:SetAutoFocus(false)
    local function SaveName(self)
        local name = Trim(self:GetText())
        ZoneFocusDB.whisperName = name ~= "" and name or nil
        self:ClearFocus()
        RefreshConfig()
    end
    whisperName:SetScript("OnEnterPressed", SaveName)
    whisperName:SetScript("OnEditFocusLost", function(self)
        local name = Trim(self:GetText())
        ZoneFocusDB.whisperName = name ~= "" and name or nil
    end)
    f.whisperName = whisperName

    local whisperHint = f:CreateFontString(nil, "OVERLAY",
        "GameFontDisableSmall")
    whisperHint:SetPoint("LEFT", whisperName, "RIGHT", 10, 0)
    whisperHint:SetWidth(240)
    whisperHint:SetJustifyH("LEFT")
    f.whisperHint = whisperHint

    -- Quest panel and per-quest rules
    local showPanel = CreateFrame("CheckButton", nil, f,
        "UICheckButtonTemplate")
    showPanel:SetPoint("TOPLEFT", 12, -504)
    showPanel:SetScript("OnClick", function(self)
        ZoneFocusDB.panel.shown = self:GetChecked() and true or false
        ApplyPanelSettings()
    end)
    f.showPanel = showPanel
    local showPanelLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontHighlight")
    showPanelLabel:SetPoint("LEFT", showPanel, "RIGHT", 2, 1)
    showPanelLabel:SetText("Show quest panel")

    local lockPanel = CreateFrame("CheckButton", nil, f,
        "UICheckButtonTemplate")
    lockPanel:SetPoint("TOPLEFT", 200, -504)
    lockPanel:SetScript("OnClick", function(self)
        ZoneFocusDB.panel.locked = self:GetChecked() and true or false
    end)
    f.lockPanel = lockPanel
    local lockPanelLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontHighlight")
    lockPanelLabel:SetPoint("LEFT", lockPanel, "RIGHT", 2, 1)
    lockPanelLabel:SetText("Lock panel")

    local rules = MakeButton(f, "Quest rules...", 130)
    rules:SetPoint("TOPRIGHT", -16, -508)
    rules:SetScript("OnClick", function()
        OpenRules()
    end)

    local report = MakeButton(f, "Report now", 110)
    report:SetPoint("BOTTOMLEFT", 14, 16)
    report:SetScript("OnClick", function()
        Report(true)
    end)

    local minimap = CreateFrame("CheckButton", nil, f,
        "UICheckButtonTemplate")
    minimap:SetPoint("LEFT", report, "RIGHT", 14, 0)
    minimap:SetScript("OnClick", function(self)
        ZoneFocusDB.minimap.hide = not self:GetChecked()
        UpdateMinimapButton()
    end)
    f.minimap = minimap
    local minimapLabel = f:CreateFontString(nil, "OVERLAY",
        "GameFontHighlight")
    minimapLabel:SetPoint("LEFT", minimap, "RIGHT", 2, 1)
    minimapLabel:SetText("Show minimap button")

    -- Two-click confirm: the first click arms it for a few seconds.
    local reset = MakeButton(f, "Reset to defaults", 150)
    reset:SetPoint("BOTTOMRIGHT", -16, 16)
    reset:SetScript("OnClick", function(self)
        if self.armed then
            self.armed = nil
            self:SetText("Reset to defaults")
            ResetGroups()
            return
        end
        self.armed = true
        self:SetText("Click again: reset ALL")
        C_Timer.After(4, function()
            if self.armed then
                self.armed = nil
                self:SetText("Reset to defaults")
            end
        end)
    end)

    f:SetScript("OnShow", RefreshConfig)
    f:SetScript("OnHide", function()
        SaveEditor()
        Sync(false)
    end)
end

local function OpenConfig()
    if not config then
        BuildConfig()
    end
    if not selectedZone then
        selectedZone = FindZoneKey(GetRealZoneText() or "")
    end
    config:Show()
    RefreshConfig()
end

-- No Blizzard popups here on purpose: touching their globals (like
-- StaticPopupDialogs) can "taint" the default UI and get actions
-- blocked elsewhere, such as closing the character window.
-- Back to a fresh install: every setting, zone group, rule, the
-- panel's position and the minimap button.
ResetGroups = function()
    wipe(ZoneFocusDB)
    InitSettings()
    selectedZone = nil
    PlacePanel()
    RefreshConfig()
    Say("all settings reset to defaults.")
    Sync(false)
end

-- A small page under Esc > Options > AddOns that opens the window.
local function RegisterOptionsPage()
    if not (Settings and Settings.RegisterCanvasLayoutCategory) then
        return
    end
    local panel = CreateFrame("Frame")
    local title = panel:CreateFontString(nil, "OVERLAY",
        "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("Zone Focus")
    local open = MakeButton(panel, "Open Zone Focus settings", 220)
    open:SetPoint("TOPLEFT", 16, -50)
    -- Just open on top; closing Blizzard's settings panel from here
    -- would taint the default UI.
    open:SetScript("OnClick", OpenConfig)
    local category = Settings.RegisterCanvasLayoutCategory(panel,
        "Zone Focus")
    Settings.RegisterAddOnCategory(category)
end

-- ---------------------------------------------------------------------
-- Minimap button: left-click settings, right-click sync, drag to move
-- ---------------------------------------------------------------------
local minimapButton
local atan2 = math.atan2 or math.atan

local function ToggleConfig()
    if config and config:IsShown() then
        config:Hide()
    else
        OpenConfig()
    end
end

local function PlaceMinimapButton()
    local angle = math.rad(ZoneFocusDB.minimap.angle or 200)
    local radius = Minimap:GetWidth() / 2 + 10
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER",
        math.cos(angle) * radius, math.sin(angle) * radius)
end

-- While dragging, follow the cursor around the minimap's edge.
local function DragMinimapButton()
    local mx, my = Minimap:GetCenter()
    local scale = Minimap:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    cx, cy = cx / scale, cy / scale
    ZoneFocusDB.minimap.angle = math.deg(atan2(cy - my, cx - mx))
    PlaceMinimapButton()
end

local function BuildMinimapButton()
    -- Named so minimap button collector add-ons can find it.
    local b = CreateFrame("Button", "ZoneFocusMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture(
        "Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", 7, -5)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("TOPLEFT", 7, -5)
    icon:SetTexture("Interface\\AddOns\\ZoneFocus\\Media\\MinimapIcon")

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    b:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            Sync(true)
        elseif IsShiftKeyDown() then
            ZoneFocusDB.panel.shown = not ZoneFocusDB.panel.shown
            ApplyPanelSettings()
            RefreshConfig()
        else
            ToggleConfig()
        end
    end)
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", DragMinimapButton)
    end)
    b:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Zone Focus")
        GameTooltip:AddLine("Your quests, locked on to where you are.",
            0.95, 0.75, 0.25)
        GameTooltip:AddLine("Left-click: settings", 1, 1, 1)
        GameTooltip:AddLine("Shift-click: show/hide quest panel", 1, 1, 1)
        GameTooltip:AddLine("Right-click: sync tracker now", 1, 1, 1)
        GameTooltip:AddLine("Drag: move button", 1, 1, 1)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)
    minimapButton = b
end

UpdateMinimapButton = function()
    if ZoneFocusDB.minimap.hide then
        if minimapButton then
            minimapButton:Hide()
        end
        return
    end
    if not minimapButton then
        BuildMinimapButton()
    end
    PlaceMinimapButton()
    minimapButton:Show()
end

-- ---------------------------------------------------------------------
-- Quest panel: small movable box with this zone's progress
-- ---------------------------------------------------------------------
local panel
local panelPending = false
local TOOLTIP_GAP = 8       -- pixels between the panel and its tooltip
local TOOLTIP_SECONDS = 3   -- how long the tooltip stays before fading
local tooltipToken = 0      -- bumps each hover, so stale fades skip
local RefreshRules

local function SavePanelPosition(self)
    local point, _, relativePoint, x, y = self:GetPoint()
    ZoneFocusDB.panel.point = {point, relativePoint, x, y}
end

local function BuildPanel()
    local p = CreateFrame("Frame", "ZoneFocusPanel", UIParent)
    p:SetSize(190, 52)
    p:SetFrameStrata("LOW")
    p:SetClampedToScreen(true)
    p:SetMovable(true)
    p:EnableMouse(true)
    p:RegisterForDrag("LeftButton")
    p:SetScript("OnDragStart", function(self)
        if not ZoneFocusDB.panel.locked then
            self:StartMoving()
        end
    end)
    p:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePanelPosition(self)
    end)
    p:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" then
            OpenConfig()
        end
    end)
    p:SetScript("OnEnter", function(self)
        -- A little gap below the panel, and fade out after a few
        -- seconds so it doesn't sit on top of things while hovering.
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM", 0, -TOOLTIP_GAP)
        tooltipToken = tooltipToken + 1
        local token = tooltipToken
        C_Timer.After(TOOLTIP_SECONDS, function()
            if token == tooltipToken and GameTooltip:IsOwned(self) then
                GameTooltip:FadeOut()
            end
        end)
        GameTooltip:AddLine("Zone Focus")
        GameTooltip:AddLine("Everything this zone has for you: what "
            .. "you've conquered, what's up for grabs, and what's "
            .. "coming once you level.", 1, 1, 1, true)
        if not ZoneFocusDB.panel.locked then
            GameTooltip:AddLine("Drag: move", 0.7, 0.7, 0.7)
        end
        GameTooltip:AddLine("Right-click: settings", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    p:SetScript("OnLeave", function()
        tooltipToken = tooltipToken + 1  -- cancel a pending fade
        GameTooltip:Hide()
    end)

    local bg = p:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.55)

    local title = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    title:SetPoint("TOPLEFT", 6, -5)
    title:SetPoint("TOPRIGHT", -6, -5)
    title:SetJustifyH("LEFT")
    p.title = title

    local bar = CreateFrame("StatusBar", nil, p)
    bar:SetPoint("TOPLEFT", 6, -19)
    bar:SetPoint("TOPRIGHT", -6, -19)
    bar:SetHeight(12)
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    bar:SetStatusBarColor(0.95, 0.75, 0.25)
    local barBg = bar:CreateTexture(nil, "BACKGROUND")
    barBg:SetAllPoints()
    barBg:SetColorTexture(0.15, 0.15, 0.15, 0.9)
    local barText = bar:CreateFontString(nil, "OVERLAY",
        "GameFontHighlightSmall")
    barText:SetPoint("CENTER", 0, 0)
    p.bar, p.barText = bar, barText

    local info = p:CreateFontString(nil, "OVERLAY",
        "GameFontHighlightSmall")
    info:SetPoint("TOPLEFT", 6, -35)
    info:SetPoint("TOPRIGHT", -6, -35)
    info:SetJustifyH("LEFT")
    p.info = info

    panel = p
    PlacePanel()
end

PlacePanel = function()
    if not panel then
        return
    end
    panel:ClearAllPoints()
    local pos = ZoneFocusDB.panel.point
    if pos then
        panel:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        panel:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -250, -20)
    end
end

local function UpdatePanel()
    panelPending = false
    if not (panel and panel:IsShown()) then
        return
    end
    local zone = GetRealZoneText() or ""
    local have = CountInLog(zone)
    local stats = ZoneStats(PlayerMapID())
    panel.title:SetText(zone)
    if stats then
        panel.bar:SetMinMaxValues(0, math.max(stats.total, 1))
        panel.bar:SetValue(stats.done)
        panel.barText:SetText(("%d / %d done"):format(stats.done,
            stats.total))
        local text = ("%d available"):format(stats.available)
        if stats.later > 0 then
            text = text .. (" (+%d later)"):format(stats.later)
        end
        panel.info:SetText(("%s, %d in log"):format(text, have))
    else
        panel.bar:SetMinMaxValues(0, 1)
        panel.bar:SetValue(0)
        panel.barText:SetText("No quest data here")
        panel.info:SetText(("%d in log"):format(have))
    end
end

-- Quest log events come in bursts; refresh once they settle. The
-- delay also lets "completed" flags catch up after a turn-in.
local function QueuePanelUpdate()
    if panelPending then
        return
    end
    panelPending = true
    C_Timer.After(1, function()
        UpdatePanel()
        if RefreshRules then
            RefreshRules()
        end
    end)
end

ApplyPanelSettings = function()
    if ZoneFocusDB.panel.shown then
        if not panel then
            BuildPanel()
        end
        panel:Show()
        UpdatePanel()
    elseif panel then
        panel:Hide()
    end
end

-- ---------------------------------------------------------------------
-- Quest rules: always / never track individual quests
-- ---------------------------------------------------------------------
local rulesFrame

local function FindLogQuest(text)
    local id = tonumber(text)
    local lower = text:lower()
    local partial
    for _, q in ipairs(GetQuests()) do
        local title = q.title:lower()
        if q.questID == id or title == lower then
            return q
        end
        if not partial and title:find(lower, 1, true) then
            partial = q
        end
    end
    return partial
end

-- rule: "always", "never" or nil (follow the zone). Applied straight
-- away, even with auto update off, since you just asked for it.
local function SetRule(q, rule)
    ZoneFocusDB.rules[q.questID] = rule
    if InCombatLockdown() then
        return
    end
    if rule == "always" and not IsWatched(q) then
        Watch(q)
    elseif rule == "never" and IsWatched(q) then
        Unwatch(q)
    elseif rule == nil then
        Sync(false)
    end
end

local RULE_TEXT = {
    always = "|cff40ff40Always|r",
    never = "|cffff6060Never|r",
}
local NEXT_RULE = {always = "never", never = false}

local function RulesRow(i)
    local row = rulesFrame.rows[i]
    if row then
        return row
    end
    row = CreateFrame("Frame", nil, rulesFrame.child)
    row:SetSize(300, 20)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * 20)
    local text = row:CreateFontString(nil, "OVERLAY",
        "GameFontHighlightSmall")
    text:SetPoint("LEFT", 4, 0)
    text:SetPoint("RIGHT", -80, 0)
    text:SetJustifyH("LEFT")
    row.text = text
    local button = MakeButton(row, "", 74)
    button:SetHeight(18)
    button:SetPoint("RIGHT", 0, 0)
    button:SetScript("OnClick", function(self)
        local q = self:GetParent().quest
        local current = ZoneFocusDB.rules[q.questID]
        local nextRule = current == nil and "always" or NEXT_RULE[current]
        SetRule(q, nextRule or nil)
        RefreshRules()
    end)
    row.button = button
    rulesFrame.rows[i] = row
    return row
end

RefreshRules = function()
    if not (rulesFrame and rulesFrame:IsShown()) then
        return
    end
    local n, lastHeader = 0, nil
    for _, q in ipairs(GetQuests()) do
        if q.header ~= lastHeader then
            lastHeader = q.header
            n = n + 1
            local row = RulesRow(n)
            row.text:SetFontObject("GameFontNormalSmall")
            row.text:SetText(q.header or "Other")
            row.button:Hide()
            row:Show()
        end
        n = n + 1
        local row = RulesRow(n)
        row.quest = q
        row.text:SetFontObject("GameFontHighlightSmall")
        row.text:SetText("   " .. q.title)
        row.button:SetText(RULE_TEXT[ZoneFocusDB.rules[q.questID]]
            or "Auto")
        row.button:Show()
        row:Show()
    end
    for i = n + 1, #rulesFrame.rows do
        rulesFrame.rows[i]:Hide()
    end
    rulesFrame.child:SetHeight(math.max(1, n * 20))
    rulesFrame.empty:SetShown(n == 0)
end

local function BuildRules()
    local f = CreateFrame("Frame", "ZoneFocusRulesFrame", UIParent,
        "BasicFrameTemplateWithInset")
    f:SetSize(360, 460)
    f:SetPoint("CENTER", 320, 0)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetFrameStrata("DIALOG")
    f:Hide()
    tinsert(UISpecialFrames, "ZoneFocusRulesFrame")  -- Esc closes
    f.rows = {}
    rulesFrame = f

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -6)
    title:SetText("Zone Focus quest rules")

    local help = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    help:SetPoint("TOPLEFT", 14, -32)
    help:SetWidth(330)
    help:SetJustifyH("LEFT")
    help:SetText("Pin the quests you always want in view, bench the "
        .. "ones you don't. |cff40ff40Always|r: tracked in every "
        .. "zone. |cffff6060Never|r: never tracked. "
        .. "Auto: follows your zone.")

    local scroll = CreateFrame("ScrollFrame", nil, f,
        "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 12, -66)
    scroll:SetSize(304, 340)
    DarkBackground(f, scroll)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(300, 1)
    scroll:SetScrollChild(child)
    f.child = child

    local empty = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    empty:SetPoint("CENTER", scroll, "CENTER")
    empty:SetText("Your quest log is empty.")
    f.empty = empty

    local clear = MakeButton(f, "Set all to Auto", 130)
    clear:SetPoint("BOTTOMRIGHT", -16, 14)
    clear:SetScript("OnClick", function()
        wipe(ZoneFocusDB.rules)
        Sync(false)
        RefreshRules()
    end)

    f:SetScript("OnShow", RefreshRules)
end

OpenRules = function()
    if not rulesFrame then
        BuildRules()
    end
    rulesFrame:Show()
    RefreshRules()
end

-- ---------------------------------------------------------------------
-- Debug window: a box you can Ctrl+A / Ctrl+C from. The same text is
-- also saved to SavedVariables (written to disk on /reload or logout).
-- ---------------------------------------------------------------------
local debugFrame

local MAP_TYPES = {
    [0] = "cosmic", [1] = "world", [2] = "continent", [3] = "zone",
    [4] = "dungeon", [5] = "micro", [6] = "orphan",
}

local function AddOnVersion()
    local get = (C_AddOns and C_AddOns.GetAddOnMetadata)
        or GetAddOnMetadata
    return get and get(ADDON_NAME or "ZoneFocus", "Version") or "?"
end

-- "1434 Stranglethorn Vale (zone) > 1415 Eastern Kingdoms (...)"
local function MapChain(mapID)
    local parts = {}
    for _ = 1, 6 do
        local info = mapID and mapID ~= 0 and MapInfo(mapID)
        if not info then
            break
        end
        parts[#parts + 1] = ("%d %s (%s)"):format(mapID,
            tostring(info.name), MAP_TYPES[info.mapType]
            or tostring(info.mapType))
        mapID = info.parentMapID
    end
    return #parts > 0 and table.concat(parts, " > ") or "unknown"
end

-- Every loaded add-on's folder name, for spotting conflicts.
local function LoadedAddOns()
    local api = C_AddOns or {}
    local count = (api.GetNumAddOns or GetNumAddOns or function()
        return 0 end)()
    local info = api.GetAddOnInfo or GetAddOnInfo
    local loaded = api.IsAddOnLoaded or IsAddOnLoaded
    local names = {}
    for i = 1, count do
        local name = info and info(i)
        if name and loaded and loaded(i) then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

local function BuildDebugText()
    local lines = {}
    local function add(...)
        lines[#lines + 1] = strjoin(" ", tostringall(...))
    end
    local function section(title)
        lines[#lines + 1] = ""
        lines[#lines + 1] = "== " .. title
    end
    local name, build, date, toc = GetBuildInfo()
    local zone = GetRealZoneText() or ""
    local mapID = PlayerMapID()
    local db = QuestDB()

    add("Zone Focus", AddOnVersion(), "debug,",
        _G.date and _G.date("%Y-%m-%d %H:%M") or "")
    add("Client:", name, build, date, "toc", toc, "| locale:",
        GetLocale and GetLocale() or "?")
    add("API:", MODERN and "modern" or "classic", "| in combat:",
        InCombatLockdown() and "yes" or "no")

    section("Settings")
    add("Auto update:", ZoneFocusDB.auto and "on" or "off",
        "| class quests:", ZoneFocusDB.classQuests and "on" or "off")
    add("Reports:", ZoneFocusDB.announce and "on" or "off",
        "| to:", ChannelLabel(ZoneFocusDB.channel))
    add("Panel:", ZoneFocusDB.panel.shown and "shown" or "hidden",
        ZoneFocusDB.panel.locked and "(locked)" or "",
        "| minimap button:",
        ZoneFocusDB.minimap.hide and "hidden" or "shown")
    local zoneCount = 0
    for _ in pairs(Groups()) do
        zoneCount = zoneCount + 1
    end
    add("Zone groups:", zoneCount, "zones | defaults version:",
        ZoneFocusDB.defaultsVersion)
    local rules = {}
    for id, rule in pairs(ZoneFocusDB.rules) do
        rules[#rules + 1] = ("%s=%s"):format(tostring(id), rule)
    end
    table.sort(rules)
    add("Quest rules:", #rules > 0 and table.concat(rules, ", ")
        or "none")

    section("Character")
    local me = Me()
    add("Faction", me.faction, "| race", me.race, "| class", me.class,
        (UnitClass("player")), "| level", me.level)
    add("Whisper target:", WhisperTarget(), "| saved:",
        ZoneFocusDB.whisperName or "(none)")
    for _, c in ipairs(NameCandidates()) do
        add("  name from " .. c.label .. ":", c.value)
    end

    section("Location")
    add("Zone (real):", zone)
    add("Zone:", GetZoneText(), "| subzone:", GetSubZoneText())
    add("Map:", MapChain(mapID))
    if IsInInstance and IsInInstance() then
        local iName, iType, _, iDifficulty, _, _, _, iID =
            GetInstanceInfo()
        add("Instance:", iName, "| type:", iType, "| difficulty:",
            iDifficulty, "| id:", iID)
    else
        add("Instance: no")
    end

    section("Tracker")
    local watchedCount = 0
    for _, q in ipairs(GetQuests()) do
        if IsWatched(q) then
            watchedCount = watchedCount + 1
        end
    end
    add("Tracked:", watchedCount, "of limit", MaxWatch(),
        "| MAX_WATCHABLE_QUESTS:", MAX_WATCHABLE_QUESTS)
    local tracked = {}
    for header in pairs(HeadersFor(zone, true)) do
        tracked[#tracked + 1] = header
    end
    table.sort(tracked)
    add("Tracking headers:", table.concat(tracked, ", "))

    section("Quest data")
    if db then
        local total = 0
        for _ in pairs(db.quests) do
            total = total + 1
        end
        add("ATT", db.commit, "built", db.built, "|", total, "quests")
        add("Zone maps:", table.concat(ZoneMaps(mapID), ", "))
        local stats = ZoneStats(mapID, true)
        if stats then
            add(("For me here: %d, done %d, can pick up %d, higher "
                .. "level %d"):format(stats.total, stats.done,
                stats.available, stats.later))
            add("Can pick up:", table.concat(stats.availableIDs, ", "))
            add("Higher level:", table.concat(stats.laterIDs, ", "))
        else
            add("Nothing in the database for this map")
        end
    else
        add("Not loaded (is ZoneFocusData.lua in the .toc?)")
    end
    add("Map markers (fallback):", CountAvailable() or "not supported")

    section("Loaded add-ons")
    add(table.concat(LoadedAddOns(), ", "))

    section("Quest log")
    add(NumEntries(), "rows. db = start map in the quest data")
    for i = 1, NumEntries() do
        local title, isHeader, questID, isHidden = EntryInfo(i)
        if isHeader then
            local info = MODERN and C_QuestLog.GetInfo(i)
            add(("HEADER %d: %s%s"):format(i, tostring(title),
                info and info.isCollapsed and " [collapsed]" or ""))
        else
            local watched = IsWatched({index = i, questID = questID})
            local rule = ZoneFocusDB.rules[questID]
            local where = "not in db"
            if db and questID and db.quests[questID] then
                where = "db"
                for dbMap, ids in pairs(db.maps) do
                    if Contains(ids, questID) then
                        where = "db " .. dbMap
                        break
                    end
                end
            end
            add(("  %d: %s (id %s, %s)%s%s%s"):format(
                i, tostring(title), tostring(questID), where,
                watched and " [watched]" or "",
                isHidden and " [hidden]" or "",
                rule and (" [" .. rule .. "]") or ""))
        end
    end
    return table.concat(lines, "\n")
end

local function ShowDebug()
    local text = BuildDebugText()
    ZoneFocusDB.lastDebug = text

    if not debugFrame then
        local f = CreateFrame("Frame", "ZoneFocusDebugFrame", UIParent,
            "BasicFrameTemplateWithInset")
        f:SetSize(520, 400)
        f:SetPoint("CENTER")
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f:SetFrameStrata("DIALOG")
        tinsert(UISpecialFrames, "ZoneFocusDebugFrame")  -- Esc closes

        local title = f:CreateFontString(nil, "OVERLAY",
            "GameFontHighlight")
        title:SetPoint("TOP", 0, -6)
        title:SetText("Zone Focus debug - Ctrl+A then Ctrl+C")

        local scroll = CreateFrame("ScrollFrame", nil, f,
            "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 12, -32)
        scroll:SetPoint("BOTTOMRIGHT", -32, 12)

        local edit = CreateFrame("EditBox", nil, scroll)
        edit:SetMultiLine(true)
        edit:SetAutoFocus(false)
        edit:SetFontObject(ChatFontNormal)
        edit:SetWidth(460)
        edit:SetScript("OnEscapePressed", function() f:Hide() end)
        scroll:SetScrollChild(edit)

        f.edit = edit
        debugFrame = f
    end

    debugFrame.edit:SetText(text)
    debugFrame:Show()
    debugFrame.edit:SetFocus()
    debugFrame.edit:HighlightText()
end

-- ---------------------------------------------------------------------
-- Settings: fill in anything missing with its default. Runs at load
-- (keeping what you've set) and after a reset (on an empty table).
-- ---------------------------------------------------------------------
InitSettings = function()
    local db = ZoneFocusDB
    -- Older versions had an on/off "enabled" switch instead.
    if db.auto == nil then
        db.auto = db.enabled ~= false
    end
    db.enabled = nil
    if db.groups == nil then
        db.groups = CopyGroups(DEFAULT_GROUPS)
    elseif (db.defaultsVersion or 1) < DEFAULTS_VERSION then
        -- Add new default headers without touching your edits.
        for zone, headers in pairs(DEFAULT_GROUPS) do
            local key = FindZoneKey(zone) or zone
            local merged = Groups()[key] or {}
            for _, header in ipairs(headers) do
                merged[#merged + 1] = header
            end
            SetGroup(key, merged)  -- drops duplicates
        end
    end
    db.defaultsVersion = DEFAULTS_VERSION
    db.minimap = db.minimap or {hide = false, angle = 200}
    db.rules = db.rules or {}
    db.panel = db.panel or {shown = true, locked = false}
    if db.classQuests == nil then
        db.classQuests = true
    end
    if db.announce == nil then
        db.announce = true
    end
    if not CHANNEL_ALIASES[db.channel or ""] then
        db.channel = "print"  -- My chat window only
    end
    UpdateMinimapButton()
    ApplyPanelSettings()
end

-- ---------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------
frame:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then
            return
        end
        ZoneFocusDB = ZoneFocusDB or {}
        InitSettings()
        RegisterOptionsPage()
        self:UnregisterEvent("ADDON_LOADED")
        return
    end
    if event == "CHAT_MSG_SYSTEM" then
        -- "No player named '...' is currently playing." after one of
        -- our self-whispers: show the report here instead.
        local w = lastWhisper
        if w and GetTime() - w.time < 3 and type(arg1) == "string"
                and arg1:find(w.target, 1, true) then
            lastWhisper = nil
            print(w.text)
            Say(("couldn't whisper you as \"%s\". Set your full "
                .. "character name with /zf name First Last, or in "
                .. "/zf config."):format(w.target))
        end
        return
    end
    if event == "PLAYER_REGEN_ENABLED" then
        self:UnregisterEvent("PLAYER_REGEN_ENABLED")
        local why = syncAfterCombat
        syncAfterCombat = nil
        if why then
            Sync(why == "manual")
        end
        return
    end
    if event == "QUEST_TURNED_IN" then
        -- A rule for a finished quest has nothing left to do.
        if arg1 then
            ZoneFocusDB.rules[arg1] = nil
        end
        QueuePanelUpdate()
        return
    end
    if event == "QUEST_LOG_UPDATE" or event == "QUEST_REMOVED"
            or event == "PLAYER_LEVEL_UP" then
        QueuePanelUpdate()
        return
    end
    if event ~= "QUEST_ACCEPTED" then
        RequestMapQuests()
        MaybeAnnounce()
    end
    QueueSync()
    QueuePanelUpdate()
end)

frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("QUEST_ACCEPTED")
frame:RegisterEvent("CHAT_MSG_SYSTEM")
frame:RegisterEvent("QUEST_TURNED_IN")
frame:RegisterEvent("QUEST_REMOVED")
frame:RegisterEvent("QUEST_LOG_UPDATE")
frame:RegisterEvent("PLAYER_LEVEL_UP")

-- ---------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------
local HELP = {
    "/zf sync - update the tracker for this zone now",
    "/zf auto - turn automatic updates on or off",
    "/zf config - open the settings window",
    "/zf report - send this zone's quest counts",
    "/zf announce - turn zone change reports on or off",
    "/zf channel me|chat|party|guild|say - where reports go",
    "/zf name First Last - your full name for whispers "
        .. "(blank = auto)",
    "/zf class - always track class quests, on or off",
    "/zf add Everywhere = <header> - track <header> in every zone",
    "/zf minimap - show or hide the minimap button",
    "/zf panel - show or hide the quest panel",
    "/zf lock - lock or unlock the quest panel",
    "/zf rules - open the quest rules window",
    "/zf always <quest> - track that quest in every zone",
    "/zf never <quest> - never track that quest",
    "/zf normal <quest> - that quest follows the zone again",
    "/zf list - show all zone groups",
    "/zf add <zone> = <header> - track <header> while in <zone>",
    "/zf remove <zone> = <header> - stop tracking it there",
    "/zf remove <zone> - delete that zone's group",
    "/zf reset confirm - reset ALL settings to defaults",
    "/zf debug - copyable info for troubleshooting",
    "Use 'here' as the zone name for the zone you're in.",
}

-- "Dun Morogh = Gnomeregan" -> "Dun Morogh", "Gnomeregan"
local function ParseZoneHeader(rest)
    local zone, header = rest:match("^(.-)%s*=%s*(.-)$")
    zone = Trim(zone or rest)
    if zone:lower() == "here" then
        zone = GetRealZoneText() or ""
    end
    if header then
        header = Trim(header)
        if header == "" then
            header = nil
        end
    end
    return zone, header
end

SLASH_ZONEFOCUS1 = "/zf"
SLASH_ZONEFOCUS2 = "/zonefocus"
SlashCmdList.ZONEFOCUS = function(msg)
    local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()

    if cmd == "sync" then
        Sync(true)

    elseif cmd == "auto" then
        ZoneFocusDB.auto = not ZoneFocusDB.auto
        Say("automatic updates", ZoneFocusDB.auto and "on"
            or "off (use /zf sync to update)")
        RefreshConfig()
        Sync(false)

    elseif cmd == "report" then
        Report(true)

    elseif cmd == "announce" then
        ZoneFocusDB.announce = not ZoneFocusDB.announce
        Say("zone change reports", ZoneFocusDB.announce and "on"
            or "off (use /zf report)")
        RefreshConfig()

    elseif cmd == "channel" then
        local key = CHANNEL_ALIASES[rest:lower()]
        if not key then
            Say("usage: /zf channel me|chat|party|guild|say")
            return
        end
        ZoneFocusDB.channel = key
        Say("reports go to:", ChannelLabel(key))
        RefreshConfig()

    elseif cmd == "name" then
        ZoneFocusDB.whisperName = rest ~= "" and rest or nil
        if ZoneFocusDB.whisperName then
            Say("whispers go to", rest)
        else
            Say("whisper name cleared; using", tostring(DetectedName()))
        end
        RefreshConfig()

    elseif cmd == "panel" then
        ZoneFocusDB.panel.shown = not ZoneFocusDB.panel.shown
        ApplyPanelSettings()
        RefreshConfig()

    elseif cmd == "lock" then
        ZoneFocusDB.panel.locked = not ZoneFocusDB.panel.locked
        Say("quest panel", ZoneFocusDB.panel.locked and "locked"
            or "unlocked (drag to move)")
        RefreshConfig()

    elseif cmd == "rules" then
        OpenRules()

    elseif cmd == "always" or cmd == "never" or cmd == "normal" then
        if rest == "" then
            Say(("usage: /zf %s <quest name or ID>"):format(cmd))
            return
        end
        local q = FindLogQuest(rest)
        if not q then
            Say("no quest in your log matches", rest)
            return
        end
        SetRule(q, cmd ~= "normal" and cmd or nil)
        Say(("%s: %s"):format(q.title, cmd == "always"
            and "always tracked" or cmd == "never" and "never tracked"
            or "follows the zone"))
        if RefreshRules then
            RefreshRules()
        end

    elseif cmd == "class" then
        ZoneFocusDB.classQuests = not ZoneFocusDB.classQuests
        Say("class quests", ZoneFocusDB.classQuests
            and "tracked in every zone" or "follow the zone like others")
        RefreshConfig()
        Sync(false)

    elseif cmd == "minimap" then
        ZoneFocusDB.minimap.hide = not ZoneFocusDB.minimap.hide
        UpdateMinimapButton()
        if ZoneFocusDB.minimap.hide then
            Say("minimap button hidden. /zf minimap or /zf config "
                .. "brings it back.")
        else
            Say("minimap button shown.")
        end
        RefreshConfig()

    elseif cmd == "config" or cmd == "options" then
        OpenConfig()

    elseif cmd == "debug" then
        ShowDebug()

    elseif cmd == "list" then
        local zones = SortedZones()
        if #zones == 0 then
            Say("no zone groups.")
        end
        for _, zone in ipairs(zones) do
            local headers = Groups()[zone]
            Say(zone, "->", #headers > 0
                and table.concat(headers, ", ") or "(nothing)")
        end

    elseif cmd == "add" then
        local zone, header = ParseZoneHeader(rest)
        if zone == "" or not header then
            Say("usage: /zf add <zone> = <header>")
            return
        end
        local key = FindZoneKey(zone) or zone
        local headers = Groups()[key] or {}
        headers[#headers + 1] = header
        SetGroup(key, headers)
        Say(("%s now also tracks %s"):format(key, header))
        RefreshConfig()
        Sync(false)

    elseif cmd == "remove" then
        local zone, header = ParseZoneHeader(rest)
        local key = zone ~= "" and FindZoneKey(zone)
        if not key then
            Say("no zone group named", zone)
            return
        end
        if header then
            local keep = {}
            for _, h in ipairs(Groups()[key]) do
                if h:lower() ~= header:lower() then
                    keep[#keep + 1] = h
                end
            end
            SetGroup(key, keep)
            Say(("%s no longer tracks %s"):format(key, header))
        else
            Groups()[key] = nil
            Say("deleted zone group", key)
        end
        RefreshConfig()
        Sync(false)

    elseif cmd == "reset" then
        if rest:lower() == "confirm" then
            ResetGroups()
        else
            Say("this resets ALL settings (zone groups, rules, "
                .. "reports, panel, minimap button) to defaults. Type "
                .. "/zf reset confirm to do it.")
        end

    else
        Say("your quest tracker, locked on to where you are.")
        for _, line in ipairs(HELP) do
            print(line)
        end
    end
end
