-- Pets of the party members: a frame to the right of each member that copies the player's own pet frame
-- (the vanilla look), clickable to target the pet. Placing them is done by the placement mode of the main file,
-- which reaches this module through the Pets table.
local _, ns = ...
local U = ns.util
local issecret, MedidaPublica, GetMember = U.issecret, U.MedidaPublica, U.GetMember
local Motion = ns.Motion

local db   -- the saved settings of the character, given by the main file once they are loaded
local Pets = {}
ns.Pets = Pets
function Pets.SetDB(settings) db = settings end

---------------------------------------------------------------- party pets
-- The pet of every party member that has one, to the right of the member's frame. Each one is a frame of the
-- addon that copies the art, sizes and anchors of the player's own pet frame (the vanilla look) and
-- can be clicked to target the pet. Shown out of combat only (secure frame); it updates in combat.
local petFrames = {}
local petsPending = false

local function PetSource()
    -- the player's own pet frame: the real one, with its ring, bars and masks
    if PetFrame and PetFrameTexture and PetPortrait and PetFrameHealthBar and PetFrameManaBar then return PetFrame end
end

local BuildPetFrame
do
local PET_ART_ATLAS = "UI-HUD-UnitFrame-TargetofTarget-PortraitOn"
local PET_SPEC_VERSION = 1
local function ValidSize(w, h) return type(w) == "number" and type(h) == "number" and w >= 10 and h >= 10 end

-- anchors as plain data: {point, name of the thing it is anchored to, its point, x, y}
local function PetSpecPoints(region)
    local list = {}
    for k = 1, region:GetNumPoints() do
        local point, rel, relPoint, x, y = region:GetPoint(k)
        local key = "frame"
        if rel == PetPortrait then key = "portrait"
        elseif rel == PetFrameHealthBar then key = "health"
        elseif rel == PetFrameManaBar then key = "power"
        elseif rel == PetFrameTexture then key = "art" end
        list[#list + 1] = { point, key, relPoint, x or 0, y or 0 }
    end
    return list
end

-- the player's own pet frame as plain data (nil when it cannot be read)
local function ReadPetSpec()
    local src = PetSource()
    if not src then return end
    local width, height = src:GetSize()
    if not ValidSize(width, height) then return end
    local spec = { version = PET_SPEC_VERSION, w = width, h = height }
    local function Region(region)
        local rw, rh = region:GetSize()
        local ok, scale = pcall(region.GetScale, region)
        return { w = rw, h = rh, scale = ok and scale or 1, points = PetSpecPoints(region) }
    end
    local okAll, err = pcall(function()
        spec.art = Region(PetFrameTexture)
        spec.art.atlas = PetFrameTexture:GetAtlas()
        spec.art.file = PetFrameTexture:GetTexture()
        local ok, c1, c2, c3, c4, c5, c6, c7, c8 = pcall(PetFrameTexture.GetTexCoord, PetFrameTexture)
        if ok and c8 then spec.art.coords = { c1, c2, c3, c4, c5, c6, c7, c8 } end
        if not spec.art.atlas and not spec.art.file then spec.art.atlas = PET_ART_ATLAS end

        spec.portrait = Region(PetPortrait)
        local mask = src.PortraitMask or PetPortraitMask
        if mask and mask.GetObjectType and mask:GetObjectType() == "MaskTexture" then
            spec.portrait.mask = Region(mask)
            spec.portrait.mask.atlas = mask:GetAtlas()
            spec.portrait.mask.file = mask:GetTexture()
        end

        local function Bar(bar)
            local r = Region(bar)
            local texture = bar:GetStatusBarTexture()
            r.atlas = texture and texture:GetAtlas()
            r.file = texture and texture:GetTexture()
            return r
        end
        spec.health = Bar(PetFrameHealthBar)
        spec.power = Bar(PetFrameManaBar)

        local function Text(text)
            if not text or not text.GetFont then return end
            local r = { points = PetSpecPoints(text) }
            r.font, r.size, r.flags = text:GetFont()
            r.color = { text:GetTextColor() }
            r.shadow = { text:GetShadowColor() }
            r.shadowOffset = { text:GetShadowOffset() }
            r.justify = text:GetJustifyH()
            if text:GetNumPoints() < 2 then
                local w = text:GetWidth()
                if w and w > 0 then r.width = w end
            end
            return r
        end
        spec.name = Text(src.name or PetName)
        spec.healthText = Text(PetFrameHealthBarText or PetFrameHealthBar.TextString)
        spec.powerText = Text(PetFrameManaBarText or PetFrameManaBar.TextString)
    end)
    if not okAll then
        ns.petSpecError = tostring(err)
        return
    end
    return spec
end

-- a spec made up from what is known of the game's frame, for when it was never seen
local function DefaultPetSpec()
    local info = C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(PET_ART_ATLAS)
    local width, height = info and info.width or 93, info and info.height or 45
    if not ValidSize(width, height) then width, height = 93, 45 end
    return {
        version = PET_SPEC_VERSION, w = width, h = height, default = true,
        art = { atlas = PET_ART_ATLAS, w = width, h = height, scale = 1, points = { { "TOPLEFT", "frame", "TOPLEFT", 0, 0 } } },
        portrait = { w = 34, h = 34, scale = 1, points = { { "TOPLEFT", "frame", "TOPLEFT", 3, -6 } },
            mask = { file = "Interface/CharacterFrame/TempPortraitAlphaMask", w = 34, h = 34, scale = 1,
                points = { { "TOPLEFT", "portrait", "TOPLEFT", 0, 0 } } } },
        health = { w = 70, h = 10, scale = 1, atlas = "UI-HUD-UnitFrame-Party-PortraitOn-Bar-Health",
            points = { { "BOTTOMLEFT", "portrait", "RIGHT", 2, -3.5 } } },
        power = { w = 70, h = 8, scale = 1, atlas = "UI-HUD-UnitFrame-Party-PortraitOn-Bar-Mana",
            points = { { "TOPLEFT", "health", "BOTTOMLEFT", 0, -2 } } },
    }
end

-- the spec to build with: live while the game's frame is visible (and then saved), else the saved one, else a default
local function PetSpec()
    local visible = PetFrame and PetFrame:IsShown()
    local live = ReadPetSpec()
    if live and visible then
        if db then db.petSpec = live end
        return live, "live"
    end
    local saved = db and db.petSpec
    if type(saved) == "table" and saved.version == PET_SPEC_VERSION and ValidSize(saved.w, saved.h) and saved.art
        and saved.portrait and saved.health and saved.power then
        return saved, "saved"
    end
    if live then return live, "live (hidden)" end
    return DefaultPetSpec(), "default"
end

function BuildPetFrame(i)
    local frame = CreateFrame("Button", "VanillaPartyBuffsPet" .. i, UIParent, "SecureUnitButtonTemplate")
    frame:SetAttribute("unit", "partypet" .. i)
    frame:SetAttribute("type1", "target")
    frame:SetAttribute("type2", "togglemenu")
    frame:RegisterForClicks("AnyUp")
    frame:SetFrameStrata("LOW")
    frame:Hide()

    local problems = {}
    local function Try(label, fn)
        local good, err = pcall(fn)
        if not good then problems[#problems + 1] = label .. ": " .. tostring(err) end
        return good
    end

    local spec, origin = PetSpec()
    frame:SetSize(spec.w, spec.h)
    frame.vpbScale = 1
    -- a frame over the bars: the art and the texts go there, as in the game's frame (a child frame is drawn
    -- over the regions of its parent, so the art could not be a region of the main frame)
    local top = CreateFrame("Frame", nil, frame)
    top:SetAllPoints(frame)
    top:SetFrameLevel(frame:GetFrameLevel() + 10)
    frame.top = top

    local objects = { frame = frame }
    local function Points(object, list)
        object:ClearAllPoints()
        for _, p in ipairs(list or {}) do
            object:SetPoint(p[1], objects[p[2]] or frame, p[3], p[4], p[5])
        end
        if object:GetNumPoints() == 0 then object:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0) end
    end
    local pointsToSet = {}

    -- the ring portrait, round like the game's
    Try("portrait", function()
        local r = spec.portrait
        local portrait = frame:CreateTexture(nil, "BACKGROUND")
        portrait:SetSize(r.w, r.h)
        pcall(portrait.SetScale, portrait, r.scale or 1)
        objects.portrait = portrait
        frame.portrait = portrait
        pointsToSet[#pointsToSet + 1] = { portrait, r.points }
        if r.mask then
            local mask = frame:CreateMaskTexture()
            if r.mask.atlas then mask:SetAtlas(r.mask.atlas, false)
            elseif r.mask.file then mask:SetTexture(r.mask.file, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE") end
            mask:SetSize(r.mask.w or r.w, r.mask.h or r.h)
            pcall(mask.SetScale, mask, r.mask.scale or 1)
            pointsToSet[#pointsToSet + 1] = { mask, r.mask.points }
            portrait:AddMaskTexture(mask)
        end
    end)

    -- a bar: same size, scale, anchors and fill texture; the colour is the texture's own (white)
    local function CloneBar(key, r, fallbackAtlas)
        local bar = CreateFrame("StatusBar", nil, frame)
        bar:SetFrameLevel(frame:GetFrameLevel() + 1)
        bar:SetScale(r.scale or 1)
        bar:SetSize(r.w, r.h)
        objects[key] = bar
        pointsToSet[#pointsToSet + 1] = { bar, r.points }
        local atlas = r.atlas or (not r.file and fallbackAtlas)
        if atlas then
            bar:SetStatusBarTexture(atlas)
            bar.vpbBaseAtlas = atlas
        else
            bar:SetStatusBarTexture(r.file or "Interface/TargetingFrame/UI-StatusBar")
        end
        bar:SetStatusBarColor(1, 1, 1)
        bar:SetMinMaxValues(0, 1)
        bar:SetValue(1)
        return bar
    end
    Try("health", function() frame.health = CloneBar("health", spec.health, "UI-HUD-UnitFrame-Party-PortraitOn-Bar-Health") end)
    Try("power", function() frame.power = CloneBar("power", spec.power, "UI-HUD-UnitFrame-Party-PortraitOn-Bar-Mana") end)

    -- the plate and the ring over the portrait and the bars
    Try("art", function()
        local r = spec.art
        local art = top:CreateTexture(nil, "ARTWORK", nil, 1)
        if r.atlas then art:SetAtlas(r.atlas, false)
        elseif r.file then art:SetTexture(r.file) end
        if r.coords then pcall(art.SetTexCoord, art, unpack(r.coords)) end
        art:SetSize(ValidSize(r.w, r.h) and r.w or spec.w, ValidSize(r.w, r.h) and r.h or spec.h)
        pcall(art.SetScale, art, r.scale or 1)
        objects.art = art
        pointsToSet[#pointsToSet + 1] = { art, r.points }
    end)

    -- the anchors, once everything they point to exists
    for _, entry in ipairs(pointsToSet) do Try("points", function() Points(entry[1], entry[2]) end) end

    -- the name and the numbers, with the font, colour and place of the game's
    local function CloneText(r)
        if not r then return end
        local text = top:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        if r.font and r.size then text:SetFont(r.font, r.size, r.flags) end
        pcall(function() text:SetTextColor(unpack(r.color)) end)
        pcall(function()
            text:SetShadowColor(unpack(r.shadow))
            text:SetShadowOffset(unpack(r.shadowOffset))
        end)
        pcall(function() text:SetJustifyH(r.justify) end)
        text:SetWordWrap(false)
        Points(text, r.points)
        if r.width then text:SetWidth(r.width) end
        return text
    end
    Try("name", function() frame.name = CloneText(spec.name) end)
    Try("healthText", function() frame.healthText = CloneText(spec.healthText) end)
    Try("powerText", function() frame.powerText = CloneText(spec.powerText) end)
    -- whatever the game had no text for gets a plain one in the usual place
    if not frame.name and frame.health then
        frame.name = top:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        frame.name:SetPoint("BOTTOM", frame.health, "TOP", 0, 3)
    end
    if not frame.healthText and frame.health then
        frame.healthText = top:CreateFontString(nil, "OVERLAY", "TextStatusBarText")
        frame.healthText:SetPoint("CENTER", frame.health, "CENTER", 0, 0)
    end
    if not frame.powerText and frame.power then
        frame.powerText = top:CreateFontString(nil, "OVERLAY", "TextStatusBarText")
        frame.powerText:SetPoint("CENTER", frame.power, "CENTER", 0, 0)
    end

    local cloned = frame.portrait and frame.health and true or false

    -- what was copied, written to the saved variables
    do
        local function Say(value) local ok, text = pcall(tostring, value) return ok and text or "?" end
        local report = { "origin=" .. origin, "built=" .. Say(cloned), "problems=" .. #problems,
            "frame=" .. Say(spec.w) .. "x" .. Say(spec.h), "pet out=" .. Say(UnitExists("pet")) }
        for _, text in ipairs(problems) do report[#report + 1] = "  " .. text end
        if ns.petSpecError then report[#report + 1] = "read error: " .. ns.petSpecError end
        if db then db.diagnosticoClonMascota = report end
    end
    if #problems > 0 then
        ns.petCloneProblems = problems
        print("|cff33ff99Vanilla Party Buffs|r: pet frame copy: " .. table.concat(problems, " | "))
    end

    if not cloned then
        -- nothing could be built: a plain one
        top:Hide()
        frame:SetSize(86, 30)
        frame.back = frame:CreateTexture(nil, "BACKGROUND")
        frame.back:SetAllPoints()
        frame.back:SetColorTexture(0, 0, 0, 0.55)
        frame.portrait = frame:CreateTexture(nil, "ARTWORK")
        frame.portrait:SetSize(26, 26)
        frame.portrait:SetPoint("LEFT", 2, 0)
        frame.name = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        frame.name:SetPoint("TOPLEFT", frame.portrait, "TOPRIGHT", 3, -1)
        frame.name:SetPoint("RIGHT", -3, 0)
        frame.name:SetJustifyH("LEFT")
        frame.name:SetWordWrap(false)
        frame.health = CreateFrame("StatusBar", nil, frame)
        frame.health:SetPoint("BOTTOMLEFT", frame.portrait, "BOTTOMRIGHT", 3, 3)
        frame.health:SetPoint("RIGHT", -3, 0)
        frame.health:SetHeight(7)
        frame.health:SetStatusBarTexture("Interface/TargetingFrame/UI-StatusBar")
        frame.health:SetStatusBarColor(0, 0.85, 0)
        frame.health:SetMinMaxValues(0, 1)
        frame.health:SetValue(1)
    end
    petFrames[i] = frame
    return frame
end

-- the game's frame is read again whenever it is shown with a pet out, so the saved copy stays exact
local specEvents = CreateFrame("Frame")
specEvents:RegisterEvent("PLAYER_ENTERING_WORLD")
specEvents:RegisterUnitEvent("UNIT_PET", "player")
specEvents:SetScript("OnEvent", function()
    C_Timer.After(0.5, function()
        if not db or InCombatLockdown() then return end
        if PetFrame and PetFrame:IsShown() then
            local live = ReadPetSpec()
            if live then db.petSpec = live end
        end
    end)
end)

end

-- portrait, name and health: what the unit shows. Safe in combat (the values may be hidden: they only go to widgets).
-- the portrait the way the game draws it: the game's own UnitFramePortrait_Update, given a stand in with the
-- two things it reads (the texture and the unit); if that is not possible, the plain portrait
local function UpdatePetPortrait(frame, unit)
    local proxy = frame.vpbPortraitProxy
    if not proxy then
        proxy = { portrait = frame.portrait }
        frame.vpbPortraitProxy = proxy
    end
    proxy.unit = unit
    frame.portrait:SetTexCoord(0, 1, 0, 1)
    if UnitFramePortrait_Update and pcall(UnitFramePortrait_Update, proxy) then return end
    pcall(SetPortraitTexture, frame.portrait, unit)
end

-- "current / maximum" with thousands separators; the values may be hidden, they only go to the text
local function PetText(text, cur, max)
    if not text then return end
    if not pcall(function() text:SetFormattedText("%s / %s", BreakUpLargeNumbers(cur), BreakUpLargeNumbers(max)) end) then
        pcall(function() text:SetFormattedText("%d / %d", cur, max) end)
    end
end

-- the fill of the power bar for the kind of power the pet has (mana is blue, focus orange, ...)
local function PetPowerLook(frame, token)
    if frame.vpbPowerToken == token then return end
    frame.vpbPowerToken = token
    local bar = frame.power
    local info = PowerBarColor and PowerBarColor[token]
    if token == "MANA" and bar.vpbBaseAtlas then
        bar:SetStatusBarTexture(bar.vpbBaseAtlas)
        bar:SetStatusBarColor(1, 1, 1)
    elseif info and info.atlas then
        bar:SetStatusBarTexture(info.atlas)
        bar:SetStatusBarColor(1, 1, 1)
    elseif info then
        bar:SetStatusBarColor(info.r or 1, info.g or 1, info.b or 1)
    end
end

-- ghost of a dead pet --------------------------------------------------------------------------------------
local PET_GHOST_SECONDS = 5   -- how long the ghost stays before the frame fades away

-- true when the pet is dead, false when alive, nil when that cannot be known (hidden in combat)
local function PetDead(unit)
    local ok, dead = pcall(UnitIsDead, unit)
    if not ok or issecret(dead) or type(dead) ~= "boolean" then return nil end
    return dead
end

local function GhostTexture()
    local texture
    if C_Spell and C_Spell.GetSpellTexture then
        local ok, value = pcall(C_Spell.GetSpellTexture, 8326)   -- the Ghost spell
        if ok then texture = value end
    end
    return texture or "Interface/Icons/Spell_Shadow_AnimateDead"
end

local function Desaturate(frame, flag)
    for _, bar in ipairs({ frame.health, frame.power }) do
        local texture = bar and bar:GetStatusBarTexture()
        if texture then pcall(texture.SetDesaturated, texture, flag) end
    end
end

local function ShowGhost(frame)
    frame.vpbGhost = true
    frame.portrait:SetTexture(GhostTexture())
    frame.portrait:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    Desaturate(frame, true)
end

-- back to a living pet's frame: full opacity, real portrait, normal colours
local function ResetGhost(frame, stayInvisible)
    if not (frame.vpbDeadSince or frame.vpbFaded or frame.vpbGhost or frame.vpbFading) then return end
    Motion.Stop(frame)
    frame.vpbDeadSince, frame.vpbFaded, frame.vpbFading, frame.vpbGhost = nil, false, false, false
    if not stayInvisible then frame:SetAlpha(1) end   -- (a ghost that already faded stays invisible while it goes away)
    frame.portrait:SetTexCoord(0, 1, 0, 1)
    Desaturate(frame, false)
    frame.vpbPortraitAt = nil   -- the real portrait is asked for again
end

-- the whole frame fades out (alpha is not protected, so this also works in combat)
local function FadeOutPet(frame)
    if frame.vpbFading or frame.vpbFaded then return end
    frame.vpbFading = true
    Motion.FadeOut(frame, function()
        frame.vpbFading = false
        frame.vpbFaded = true
    end)
end

-- a frame that is wanted no more fades out, and is hidden for good (out of combat) once it is invisible
local function LeavePet(frame)
    if frame.vpbLeaving or frame.vpbGone then return end
    frame.vpbLeaving = true
    Motion.FadeOut(frame, function()
        frame.vpbLeaving = nil
        frame.vpbGone = true
    end)
end

-- the owner left the group: its copy fades out with the pet drawn in it, so the real pet frame goes invisible at once
-- (hiding it for good waits, like any pet that leaves, for a moment out of combat)
function ns.SoltarMascota(i)
    local frame = petFrames[i]
    if not frame or not frame:IsShown() then return end
    Motion.Stop(frame)
    frame.vpbLeaving, frame.vpbGone = nil, true
    frame:SetAlpha(0)
end

local function StopLeaving(frame)
    if not (frame.vpbLeaving or frame.vpbGone) then return end
    frame.vpbLeaving, frame.vpbGone = nil, nil
    Motion.Stop(frame)
end

local function RefreshPetContent(i, force)
    local frame = petFrames[i]
    if not frame or not frame:IsShown() then return end
    local unit = "partypet" .. i
    local now = GetTime()
    local dead = PetDead(unit)
    if dead then
        frame.vpbDeadSince = frame.vpbDeadSince or now
        if not frame.vpbGhost then ShowGhost(frame) end
        if now - frame.vpbDeadSince >= PET_GHOST_SECONDS then FadeOutPet(frame) end
    elseif dead == false then
        ResetGhost(frame)
    end
    -- the portrait may not be ready the first time: it is asked again now and then (a ghost keeps its own)
    if force ~= false and not frame.vpbGhost and (not frame.vpbPortraitAt or now - frame.vpbPortraitAt > 1) then
        frame.vpbPortraitAt = now
        UpdatePetPortrait(frame, unit)
    end
    pcall(function() frame.name:SetText(UnitName(unit)) end)
    pcall(function()
        local cur, max = UnitHealth(unit), UnitHealthMax(unit)
        frame.health:SetMinMaxValues(0, max)
        frame.health:SetValue(cur)
        PetText(frame.healthText, cur, max)
    end)
    if frame.power then
        pcall(function()
            local _, token = UnitPowerType(unit)
            if token and not issecret(token) then PetPowerLook(frame, token) end
            local cur, max = UnitPower(unit), UnitPowerMax(unit)
            frame.power:SetMinMaxValues(0, max)
            frame.power:SetValue(cur)
            PetText(frame.powerText, cur, max)
        end)
    end
end

-- how much bigger than the member frame the pet frame is drawn
local function PetFactor(frame)
    return (frame.vpbScale or 1) * (db.petScale or 0.7)
end

function ns.ActualizarMascotas()
    if ns.modoColocacion then return end
    local enabled = db and db.partyPets ~= false
    local fighting = InCombatLockdown()
    for i = 1, 4 do
        local frame = petFrames[i]
        local member = GetMember(i)
        local exists = UnitExists("partypet" .. i)
        local want = enabled and member and member:IsVisible() and exists or false
        if frame then
            if not exists then
                ResetGhost(frame, frame.vpbFaded and frame:IsShown())   -- the pet is gone: the next one starts clean
            elseif frame.vpbFaded then
                -- its time as a ghost is over: the frame stays away until the pet is alive again
                if PetDead("partypet" .. i) == false then ResetGhost(frame) else want = false end
            end
        end
        if want and not frame and not fighting then frame = BuildPetFrame(i) end
        if frame then
            if fighting then
                if want ~= frame:IsShown() then petsPending = true end
                if frame:IsShown() then
                    RefreshPetContent(i)
                    if not want then LeavePet(frame) end   -- the fade works in combat; hiding it waits for the end of it
                end
            else
                if want then
                    local ms, us = MedidaPublica(member, "GetEffectiveScale"), MedidaPublica(UIParent, "GetEffectiveScale")
                    local right, top = MedidaPublica(member, "GetRight"), MedidaPublica(member, "GetTop")
                    if ms and us and ms > 0 and us > 0 and right and top then
                        local dx, dy = db.petX or -0.17, db.petY or -8.5
                        local petScale = db.petScale or 0.7
                        -- anchored to the member's frame, so it moves with it on every frame of the spacing animation
                        -- (positions in screen coordinates were only refreshed every tick and made it jump)
                        local ratio = ms / us
                        if not frame.vpbPlace or frame.vpbRatio ~= ratio or frame.vpbDx ~= dx or frame.vpbDy ~= dy
                            or frame.vpbSize ~= petScale or frame.vpbMember ~= member then
                            if ns.MoveLog then ns.MoveLog.Count("pet-place") end
                            frame.vpbPlace = true   -- (set to nil from outside to place it again)
                            frame.vpbRatio, frame.vpbDx, frame.vpbDy, frame.vpbSize, frame.vpbMember = ratio, dx, dy, petScale, member
                            frame:SetScale(ms / us * (frame.vpbScale or 1) * petScale)
                            frame:ClearAllPoints()
                            local k = PetFactor(frame)
                            frame:SetPoint("TOPLEFT", member, "TOPRIGHT", dx / k, dy / k)
                        end
                        if not frame:IsShown() then
                            -- it appears with a fade in, on the same clock as its owner's entry when the owner is
                            -- appearing too (the hunter and the pet show up together)
                            StopLeaving(frame)
                            Motion.FadeInLike(frame, member)
                            frame:Show()
                        elseif frame.vpbLeaving or frame.vpbGone then
                            -- it was on its way out (or already invisible) and is wanted again
                            local gone = frame.vpbGone
                            StopLeaving(frame)
                            if gone then Motion.FadeInLike(frame, member) end
                        end
                        RefreshPetContent(i)
                    else
                        frame:Hide()
                    end
                elseif frame:IsShown() then
                    if frame.vpbFaded or frame.vpbGone then
                        -- invisible already (a ghost that faded, or one that left): now it can be hidden for good
                        StopLeaving(frame)
                        Motion.Stop(frame)
                        frame:Hide()
                        frame:SetAlpha(1)   -- clean for the next time it shows
                    else
                        LeavePet(frame)
                    end
                end
            end
        end
    end
end

---------------------------------------------------------------- pet frame dump (for fitting the copy)
do
local function DescribePoints(region, owner)
    local parts = {}
    for k = 1, (region.GetNumPoints and region:GetNumPoints() or 0) do
        local point, rel, relPoint, x, y = region:GetPoint(k)
        local relName = "?"
        if rel == owner then relName = "frame"
        elseif rel and owner then
            for key, value in pairs(owner) do if value == rel then relName = tostring(key) break end end
            if relName == "?" and rel.GetName and rel:GetName() then relName = rel:GetName() end
        end
        parts[#parts + 1] = ("%s>%s:%s %s,%s"):format(tostring(point), relName, tostring(relPoint), tostring(x), tostring(y))
    end
    return table.concat(parts, " | ")
end

local function DumpRegion(lines, region, label, owner)
    local kind = region:GetObjectType()
    local w, h = region:GetSize()
    local line = ("%s [%s] size=%sx%s shown=%s points: %s"):format(label, kind, tostring(w), tostring(h), tostring(region:IsShown()), DescribePoints(region, owner))
    if region.GetScale then line = line .. (" scale=%s eff=%s"):format(tostring(region:GetScale()), tostring(region:GetEffectiveScale())) end
    if kind == "Texture" then
        local layer, sub = region:GetDrawLayer()
        line = line .. (" layer=%s/%s atlas=%s file=%s"):format(tostring(layer), tostring(sub), tostring(region:GetAtlas()), tostring(region:GetTexture()))
        pcall(function() line = line .. " coords=" .. table.concat({ region:GetTexCoord() }, ",") end)
    elseif kind == "FontString" then
        line = line .. (" text=%s font=%s"):format(tostring(region:GetText()), tostring(region:GetFont()))
    elseif kind == "StatusBar" then
        local texture = region:GetStatusBarTexture()
        line = line .. (" barAtlas=%s barFile=%s"):format(tostring(texture and texture:GetAtlas()), tostring(texture and texture:GetTexture()))
    end
    lines[#lines + 1] = line
end

local function DumpFrame(lines, frame, label, owner, depth)
    if depth > 4 then return end
    DumpRegion(lines, frame, label, owner)
    for _, region in ipairs({ frame:GetRegions() }) do
        local key = "?"
        for k, value in pairs(frame) do if value == region then key = tostring(k) break end end
        DumpRegion(lines, region, "  region " .. key, frame)
    end
    for _, child in ipairs({ frame:GetChildren() }) do
        local key = "?"
        for k, value in pairs(frame) do if value == child then key = tostring(k) break end end
        DumpFrame(lines, child, "  child " .. key, frame, depth + 1)
    end
end

function ns.VolcarMarcoMascota()
    local lines = {}
    local ok, err = pcall(function()
        local member = GetMember(1)
        local source = member and member.PetFrame
        if not source then lines[1] = "no PetFrame in MemberFrame1" return end
        DumpFrame(lines, source, "PetFrame", member, 0)
        lines[#lines + 1] = "---- the player's own pet frame (the one cloned)"
        if PetFrame then
            DumpFrame(lines, PetFrame, "PetFrame(player)", UIParent, 0)
            for _, name in ipairs({ "PetFrameTexture", "PetPortrait", "PetFrameHealthBar", "PetFrameHealthBarMask", "PetFrameManaBar", "PetFrameManaBarMask", "PetName", "PetFrameHealthBarText", "PetFrameManaBarText" }) do
                if _G[name] then DumpRegion(lines, _G[name], "  global " .. name, PetFrame) end
            end
        end
        lines[#lines + 1] = "---- the member frame itself (the pet art is the same atlas)"
        DumpRegion(lines, member, "MemberFrame1", UIParent)
        if member.Texture then DumpRegion(lines, member.Texture, "  member.Texture", member) end
        if member.ManaBar then DumpRegion(lines, member.ManaBar, "  member.ManaBar", member) end
        local container = member.HealthBarsContainer
        if container then
            DumpRegion(lines, container, "  member.HealthBarsContainer", member)
            if container.HealthBar then DumpRegion(lines, container.HealthBar, "  member.HealthBar", container) end
        end
    end)
    if not ok then lines[#lines + 1] = "error: " .. tostring(err) end
    db.diagnosticoMascota = lines
    print("|cff33ff99Vanilla Party Buffs|r: pet frame dump saved (" .. #lines .. " lines). Type /reload to write it to disk.")
end

end

local petEvents = CreateFrame("Frame")
for _, event in ipairs({ "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_POWER_UPDATE", "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER",
    "UNIT_NAME_UPDATE", "UNIT_PORTRAIT_UPDATE", "UNIT_MODEL_CHANGED" }) do
    petEvents:RegisterUnitEvent(event, "partypet1", "partypet2", "partypet3", "partypet4")
end
petEvents:RegisterUnitEvent("UNIT_PET", "party1", "party2", "party3", "party4")
petEvents:RegisterEvent("PLAYER_REGEN_ENABLED")
petEvents:SetScript("OnEvent", function(_, event, unit)
    if not db then return end
    if event == "PLAYER_REGEN_ENABLED" then
        if petsPending then petsPending = false ns.ActualizarMascotas() end
    elseif event == "UNIT_PET" then
        ns.ActualizarMascotas()
    else
        local index = tonumber(tostring(unit):match("^partypet(%d)$"))
        if index then
            if petFrames[index] then petFrames[index].vpbPortraitAt = nil end
            RefreshPetContent(index)
        end
    end
end)
ns.Envolver(petEvents, "OnEvent", "mascotas evento")

-- what the placement mode needs
Pets.frames = petFrames
Pets.Build = BuildPetFrame
Pets.Refresh = RefreshPetContent
Pets.UpdatePortrait = UpdatePetPortrait
Pets.PowerLook = PetPowerLook
Pets.Factor = PetFactor
-- a frame that leaves for the placement mode: no fade, no ghost, full opacity
function Pets.Reset(frame)
    StopLeaving(frame)
    ResetGhost(frame)
end
