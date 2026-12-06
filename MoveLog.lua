-- MoveLog: a log of everything that moves, to find out WHO moves a frame and WHEN. Off by default and free while off.
--   /vpb movelog          starts / stops the recording
--   /vpb movelog chat     also prints every line to the chat as it happens (on / off)
--   /vpb movelog show [n] prints the last n lines (30 by default)
--   /vpb movelog stats    prints what moved in the last seconds, by cause
--   /vpb movelog clear    empties the log
-- The lines are saved with the character's settings (diagnosticoMovimiento): after /reload they can be read from the saved
-- variables file with tools/read-movelog.js.
--
-- What it watches, every frame, for each member frame of the party: shown or hidden, number of anchors, anchor frame, x, y and
-- height. When one of those changes it writes a line with the cause: our own code tags the writes it makes (Tag), so a change
-- that nobody tagged is marked "game?" (the game, or another addon, wrote it). The rest of the addon counts what it does
-- (Count) and notes the decisions that matter (Note); every second the counters are written as one summary line.
local _, ns = ...
local U = ns.util
local issecret, GetMember = U.issecret, U.GetMember

local Log = { active = false }
ns.MoveLog = Log

local MAX_LINES = 600
local lines = {}                 -- the text lines, the newest last
local seen = {}                  -- per slot: what was seen the last time
local tags = {}                  -- per slot: { who, when } of the last write made by this addon
local counters = {}              -- what the addon did since the last summary: name -> times
local recent = {}                -- the last summaries, for /vpb movelog stats
local startTime, lastCheck, lastSecond = 0, 0, 0
local echo = false               -- print every line to the chat too

local function Stamp()
    return ("%8.3f"):format(GetTime() - startTime)
end

local function Add(text)
    lines[#lines + 1] = text
    if #lines > MAX_LINES + 100 then
        for _ = 1, 100 do table.remove(lines, 1) end
    end
    if echo then print("|cff66ccffmove|r " .. text) end
end

-- a decision or an event worth a line
function Log.Note(text)
    if not Log.active then return end
    Add(Stamp() .. "  " .. text)
end

-- the addon did something (a move, a call...): counted, and written in the summary of the second
function Log.Count(name)
    if not Log.active then return end
    counters[name] = (counters[name] or 0) + 1
end

-- the addon is about to write the position of the member frame in this slot
function Log.Tag(slot, who)
    if not Log.active then return end
    tags[slot] = { who = who, time = GetTime() }
end

local function Round(value)
    if type(value) ~= "number" or issecret(value) then return value end
    return math.floor(value * 100 + 0.5) / 100
end

local function AnchorName(frame)
    if not frame then return "none" end
    if frame == PartyFrame then return "PartyFrame" end
    if frame == UIParent then return "UIParent" end
    local ok, name = pcall(frame.GetName, frame)
    return (ok and name) or "frame"
end

-- what is written about one member frame when it changes
local function Describe(slot, now)
    local m = GetMember(slot)
    if not m then return end
    local shown = m:IsShown() and true or false
    local points = m:GetNumPoints()
    local point, rel, relPoint, x, y
    if points >= 1 then point, rel, relPoint, x, y = m:GetPoint(1) end
    local height = m:GetHeight()
    if issecret(x) or issecret(y) or issecret(height) then return end
    local info = { shown = shown, points = points, rel = AnchorName(rel), x = Round(x), y = Round(y), height = Round(height) }
    local before = seen[slot]
    seen[slot] = info
    if not before then
        local okProtected, protected = pcall(m.IsProtected, m)
        Add(("%s  slot%d first seen: shown=%s points=%d rel=%s x=%s y=%s h=%s protected=%s"):format(Stamp(), slot, tostring(shown), points,
            info.rel, tostring(info.x), tostring(info.y), tostring(info.height), tostring(okProtected and protected)))
        return
    end
    local changes = {}
    if before.shown ~= shown then changes[#changes + 1] = "shown " .. tostring(before.shown) .. "->" .. tostring(shown) end
    if before.points ~= points then changes[#changes + 1] = "points " .. before.points .. "->" .. points end
    if before.rel ~= info.rel then changes[#changes + 1] = "rel " .. before.rel .. "->" .. info.rel end
    if type(info.x) == "number" and type(before.x) == "number" and math.abs(info.x - before.x) > 0.05 then
        changes[#changes + 1] = ("x %s->%s"):format(before.x, info.x)
    end
    local moved = type(info.y) == "number" and type(before.y) == "number" and math.abs(info.y - before.y) > 0.05
    if moved then changes[#changes + 1] = ("y %s->%s (d %+.1f)"):format(before.y, info.y, info.y - before.y) end
    if type(info.height) == "number" and type(before.height) == "number" and math.abs(info.height - before.height) > 0.05 then
        changes[#changes + 1] = ("h %s->%s"):format(before.height, info.height)
    end
    if #changes == 0 then return end
    -- who: this addon tagged a write since the last check, or nobody did (the game, or another addon)
    local tag = tags[slot]
    local who = (tag and tag.time >= lastCheck) and tag.who or "game?"
    counters["moved:" .. who] = (counters["moved:" .. who] or 0) + 1
    -- a slide moves a frame on every frame for a second: it is counted, its start and end are written elsewhere
    if who == "slide" and moved and #changes == 1 then
        counters["slide-frames"] = (counters["slide-frames"] or 0) + 1
        info.sliding = true
        return
    end
    -- ping pong: the frame goes back to where it was two changes ago, within a second
    local trail = before.trail or {}
    local text = table.concat(changes, ", ")
    if moved then
        if trail[2] and math.abs(trail[2].y - info.y) < 0.05 and now - trail[2].time < 1 then text = text .. "  <== PING-PONG" end
        table.insert(trail, 1, { y = info.y, time = now })
        trail[3] = nil
    end
    info.trail = trail
    Add(("%s  slot%d %s  | by %s%s"):format(Stamp(), slot, text, who, InCombatLockdown() and " [IN COMBAT]" or ""))
end

local function Summary(now)
    local parts = {}
    for name, times in pairs(counters) do parts[#parts + 1] = name .. "=" .. times end
    if #parts > 0 then
        table.sort(parts)
        local text = table.concat(parts, " ")
        Add(Stamp() .. "  1s: " .. text)
        recent[#recent + 1] = text
        if #recent > 10 then table.remove(recent, 1) end
        wipe(counters)
    end
end

-- what was happening around a movement: combat, group changes, loading screens
local watcher = CreateFrame("Frame")
local EVENT_NOTES = {
    PLAYER_REGEN_DISABLED = "combat starts",
    PLAYER_REGEN_ENABLED = "combat ends",
    GROUP_ROSTER_UPDATE = "group changed",
    PLAYER_ENTERING_WORLD = "loading screen ended",
}
for event in pairs(EVENT_NOTES) do watcher:RegisterEvent(event) end
watcher:SetScript("OnEvent", function(_, event)
    Log.Note("-- " .. EVENT_NOTES[event] .. (InCombatLockdown() and " (in combat)" or ""))
end)
watcher:SetScript("OnUpdate", function()
    if not Log.active then return end
    local now = GetTime()
    for slot = 1, 4 do Describe(slot, now) end
    lastCheck = now
    if now - lastSecond >= 1 then
        lastSecond = now
        Summary(now)
    end
end)
ns.Envolver(watcher, "OnUpdate", "movelog")

function Log.On()
    if Log.active then return end
    Log.active = true
    startTime, lastCheck, lastSecond = GetTime(), GetTime(), GetTime()
    wipe(seen)
    wipe(counters)
    if ns.db then ns.db.diagnosticoMovimiento = lines end
    Add(Stamp() .. "  ---- recording started")
end

function Log.Off()
    if not Log.active then return end
    Summary(GetTime())
    Add(Stamp() .. "  ---- recording stopped")
    Log.active = false
end

function Log.Clear()
    wipe(lines)
    wipe(recent)
end

-- toggles the echo to the chat and returns the new state
function Log.ToggleEcho()
    echo = not echo
    return echo
end

function Log.Show(count)
    local first = math.max(1, #lines - (count or 30) + 1)
    for k = first, #lines do print("|cff66ccffmove|r " .. lines[k]) end
    if #lines == 0 then print("|cff66ccffmove|r the log is empty") end
end

function Log.Stats()
    if #recent == 0 then print("|cff66ccffmove|r nothing moved yet") return end
    for _, text in ipairs(recent) do print("|cff66ccffmove|r " .. text) end
end
