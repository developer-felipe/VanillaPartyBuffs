-- Motion of icons, the way Buff Beacon does it, in one file that can be copied to any addon:
--   * an icon that changes place does not jump: it is put at its new place and eased there from where it was,
--     for a quarter of a second, with a cubic ease out (fast at first, soft at the end)
--   * an icon that appears fades in for half a second, smooth at both ends
-- Use:
--   Motion.PlaceTopLeft(frame, parent, x, y, animate)   -- the place is an offset from the TOPLEFT of the parent
--   Motion.FadeIn(frame [, seconds [, toAlpha]])         -- call it before showing the frame
--   Motion.FadeOut(frame, onDone)                        -- fades it away (it stays shown, invisible) and calls onDone
--   Motion.Stop(frame)                                   -- cancels all of it and gives full opacity back
--   Motion.Step()                                        -- once per frame, from the addon's OnUpdate
local _, ns = ...
local util = ns.util

local Motion = {}
ns.Motion = Motion

Motion.SLIDE_SECONDS = 0.25
Motion.FADE_SECONDS = 0.5

local sliding, fading = {}, {}   -- the frames that are moving or fading right now

local function State(frame)
    local state = frame.vpbMotion
    if not state then
        state = {}
        frame.vpbMotion = state
    end
    return state
end

-- how much of the way is left, 1 at the start and 0 at the end (cubic ease out)
local function Left(slide, now)
    local progress = (now - slide.start) / Motion.SLIDE_SECONDS
    if progress >= 1 then return 0 end
    if progress < 0 then progress = 0 end
    return (1 - progress) ^ 3
end

function Motion.PlaceTopLeft(frame, parent, x, y, animate)
    local state = State(frame)
    if state.x == x and state.y == y and state.parent == parent then return end
    local fromX, fromY = state.x, state.y
    if state.slide and fromX then
        -- it was already on its way: the new slide starts from where it is now
        local left = Left(state.slide, GetTime())
        fromX, fromY = fromX + state.slide.dx * left, fromY + state.slide.dy * left
    end
    local sameParent = state.parent == parent
    state.x, state.y, state.parent = x, y, parent
    frame:ClearAllPoints()
    if animate and sameParent and fromX and frame:IsShown() then
        state.slide = { start = GetTime(), dx = fromX - x, dy = fromY - y }
        if ns.MoveLog then ns.MoveLog.Count("icon-slide") end
        sliding[frame] = true
        frame:SetPoint("TOPLEFT", parent, "TOPLEFT", fromX, fromY)
    else
        state.slide = nil
        sliding[frame] = nil
        frame:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    end
end

-- the fade of a frame from one opacity to another (smooth at both ends), then `onDone` is called
local function StartFade(frame, from, to, onDone, seconds)
    if ns.MoveLog then
        ns.MoveLog.Count(to > from and "fade-in" or "fade-out")
        if ns.MoveLog.active then
            local ok, name = pcall(frame.GetName, frame)
            ns.MoveLog.Note(("fade %s: %s"):format(to > from and "in" or "out", frame.vpbLabel or (ok and name) or "frame"))
        end
    end
    local state = State(frame)
    state.fadeStart, state.fadeFrom, state.fadeTo, state.onDone = GetTime(), from, to, onDone
    state.fadeSeconds = seconds or Motion.FADE_SECONDS
    fading[frame] = true
    frame:SetAlpha(from)
end

-- seconds: how long it takes (half a second by default); toAlpha: the opacity it ends at (1 by default)
function Motion.FadeIn(frame, seconds, toAlpha)
    StartFade(frame, 0, toAlpha or 1, nil, seconds)
end

-- fades in on the same clock as `source` while that one is fading in (same start, same length), so both reach full
-- opacity together; when `source` is not fading in, it is a normal fade in
function Motion.FadeInLike(frame, source, toAlpha)
    local s = source and source.vpbMotion
    if not (s and s.fadeStart and s.fadeTo > s.fadeFrom) then
        Motion.FadeIn(frame, nil, toAlpha)
        return
    end
    StartFade(frame, 0, toAlpha or 1, nil, s.fadeSeconds)
    State(frame).fadeStart = s.fadeStart
end

function Motion.IsFading(frame)
    local state = frame.vpbMotion
    return state and state.fadeStart and true or false
end

-- fades from the current opacity to nothing; the frame stays shown and invisible, hiding it is up to the caller
function Motion.FadeOut(frame, onDone)
    StartFade(frame, frame:GetAlpha(), 0, onDone)
end

function Motion.Stop(frame)
    local state = frame.vpbMotion
    if not state or not (state.slide or state.fadeStart) then return end
    if state.slide then
        -- it stays where it was going
        state.slide = nil
        sliding[frame] = nil
        if state.parent then frame:SetPoint("TOPLEFT", state.parent, "TOPLEFT", state.x, state.y) end
    end
    if state.fadeStart then
        state.fadeStart, state.onDone = nil, nil
        fading[frame] = nil
        frame:SetAlpha(1)
    end
end

function Motion.Step()
    if not next(sliding) and not next(fading) then return end
    local now = GetTime()
    for frame in pairs(sliding) do
        local state = frame.vpbMotion
        local slide = state and state.slide
        if not slide then
            sliding[frame] = nil
        else
            local left = Left(slide, now)
            if left == 0 then
                state.slide = nil
                sliding[frame] = nil
            end
            frame:SetPoint("TOPLEFT", state.parent, "TOPLEFT", state.x + slide.dx * left, state.y + slide.dy * left)
        end
    end
    for frame in pairs(fading) do
        local state = frame.vpbMotion
        local progress = state and state.fadeStart and (now - state.fadeStart) / state.fadeSeconds
        if not progress then
            fading[frame] = nil
        elseif progress >= 1 then
            local onDone = state.onDone
            state.fadeStart, state.onDone = nil, nil
            fading[frame] = nil
            frame:SetAlpha(state.fadeTo)
            if onDone then onDone() end
        else
            local from, to = state.fadeFrom, state.fadeTo
            frame:SetAlpha(from + (to - from) * util.SuavizarProgreso(progress < 0 and 0 or progress))
        end
    end
end
