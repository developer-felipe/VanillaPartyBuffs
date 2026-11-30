-- Vanilla Party Buffs: settings window with the shared VPBUI look. Open it with /vpb.
-- It reads and writes the same saved options as the Blizzard options panel; only the look differs.
local addonName, ns = ...
local L = ns.L
local lib = _G.VPBUI
if not lib or not lib.SettingsWindow then return end
lib:SetArtPath("Interface\\AddOns\\" .. addonName .. "\\Art\\")

-- Real spells and items of the game: the icon and the tooltip come from the client.
local QUESTION = "Interface/Icons/INV_Misc_QuestionMark"
local BUFFS = {   -- mine = what a priest can give
    { spell = 1243, mine = true },   -- Power Word: Fortitude
    { spell = 139, mine = true },    -- Renew
    { spell = 17, mine = true },     -- Power Word: Shield
    { spell = 1126 },                -- Mark of the Wild
    { spell = 1459 },                -- Arcane Intellect
}
local CONSUMABLE = { item = 13452, spell = 17538 }   -- Elixir of the Mongoose
local GLOBAL = { spell = 24799 }                      -- Well Fed
local DEBUFFS = {   -- mine = what a priest can dispel
    { spell = 122, color = { 0.2, 0.6, 1 }, mine = true },       -- Frost Nova (Magic)
    { spell = 980, color = { 0.62, 0.1, 1 } },                   -- Curse of Agony (Curse)
    { spell = 3409, color = { 0.1, 0.7, 0.2 } },                 -- Crippling Poison (Poison)
    { spell = 3439, color = { 0.75, 0.5, 0.1 }, mine = true },   -- Wandering Plague (Disease)
}

local function IconOf(entry)
    if entry.item and C_Item and C_Item.GetItemIconByID then
        local ok, texture = pcall(C_Item.GetItemIconByID, entry.item)
        if ok and texture then return texture end
    end
    if entry.spell and C_Spell and C_Spell.GetSpellTexture then
        local ok, texture = pcall(C_Spell.GetSpellTexture, entry.spell)
        if ok and texture then return texture end
    end
    return QUESTION
end

local win

local function Version()
    local getter = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    local ok, v = pcall(getter, addonName, "Version")
    return ok and v and ("v" .. v) or ""
end

local function Build()
    local function plain(v) return string.format("%g", v) end

    local pages = {
        { key = "buffs", title = L.SEC_BUFFS,
          sections = { { options = {
            { type = "toggle", key = "mineOnly", label = L.MINE_ONLY, tip = L.MINE_ONLY_TIP },
            { type = "toggle", key = "showConsumables", label = L.CONSUMABLES, tip = L.CONSUMABLES_TIP },
            { type = "toggle", key = "hideGlobal", label = L.HIDE_GLOBAL, tip = L.HIDE_GLOBAL_TIP },
            { type = "slider", key = "maxBuffs", label = L.MAX, min = 0, max = 40, step = 1, fmt = plain },
          } } } },
        { key = "debuffs", title = L.SEC_DEBUFFS,
          sections = {
            { options = {
              { type = "toggle", label = L.DISPEL_MINE, tip = L.DISPEL_MINE_TIP,
                get = function() return ns.db.dispel == "mine" end,
                set = function(v) ns.db.dispel = v and "mine" or "any" end },
              { type = "toggle", key = "blink", label = L.BLINK, tip = L.BLINK_TIP },
              { type = "slider", key = "maxDebuffs", label = L.MAX, min = 0, max = 16, step = 1, fmt = plain },
            } },
            { title = L.SEC_SOUND, gap = 14, options = {
              { type = "toggle", key = "soundOn", label = L.SOUND_ON, tip = L.SOUND_ON_TIP },
              { type = "dropdown", key = "soundChoice", label = L.SOUND_CHOICE, width = 230, tip = L.SOUND_TEST,
                options = function()
                    local list = {}
                    for i = 1, ns.ALERT_COUNT do list[i] = { value = i, label = L["SND_" .. i] } end
                    return list
                end,
                onChange = function() ns.PlayAlert(true) end,
                lead = function(parent)
                    local play = lib:Button(parent, "", "primary", function() ns.TogglePreview() end)
                    play:SetSize(32, 32)
                    play:SetIcon("Play", 15)
                    ns.previewListeners.ui = function(playing) play:SetIcon(playing and "Pause" or "Play", 15) end
                    return play
                end },
              { type = "slider", key = "soundVolume", label = L.SOUND_VOLUME, min = 0, max = 100, step = 5,
                fmt = "%d%%", tip = L.SOUND_VOLUME_TIP },
              { type = "slider", key = "soundInterval", label = L.SOUND_INTERVAL, min = 1, max = 10, step = 0.5, fmt = "%g s" },
            } },
          } },
        { key = "icons", title = L.SEC_ICONS,
          sections = { { options = {
            { type = "slider", key = "buffSize", label = L.BUFF_SIZE, min = 10, max = 40, step = 1, fmt = plain },
            { type = "slider", key = "offsetX", label = L.OFFSET_X, min = -50, max = 100, step = 0.5, fmt = plain, tip = L.OFFSET_TIP },
            { type = "slider", key = "offsetY", label = L.OFFSET_Y, min = -50, max = 50, step = 0.5, fmt = plain, tip = L.OFFSET_TIP },
            { type = "toggle", key = "tooltips", label = L.TOOLTIPS, tip = L.TOOLTIPS_TIP },
            { type = "button", text = L.PLACE_BUTTON, kind = "normal", minW = 340, center = true, height = 56,
              onClick = function() ns.EnterPlacement() end },
            { type = "button", text = L.PLACE_RESET, kind = "normal", minW = 340, center = true,
              onClick = function() ns.ResetPlacement() end },
            { type = "slider", key = "petScale", label = L.PETSIZE, min = 0.3, max = 1.5, step = 0.025, fmt = "%.2f",
              onChange = function() ns.ActualizarMascotas() end },
            { type = "toggle", label = L.PARTYPETS, tip = L.PARTYPETS_TIP,
              get = function() return ns.db.partyPets ~= false end,
              set = function(v) ns.db.partyPets = v ns.ActualizarMascotas() end },
            { type = "toggle", label = L.CASTBARS, tip = L.CASTBARS_TIP,
              get = function() return ns.db.castbars ~= false end,
              set = function(v) ns.db.castbars = v ns.RefrescarDistribucionParty() end },
          } } } },
        { key = "test", title = L.SEC_TEST,
          sections = { { options = {
            { type = "toggle", label = L.TEST_MODE, tip = L.TEST_MODE_TIP,
              get = function() return ns.testMode end, set = function(v) ns.SetTest(v) end },
            { type = "slider", key = "testBuffs", label = L.TEST_BUFFS, min = 0, max = 40, step = 1, fmt = plain },
            { type = "slider", key = "testDebuffs", label = L.TEST_DEBUFFS, min = 0, max = 16, step = 1, fmt = plain },
          } } } },
    }

    ------------------------------------------------------------ preview: a party frame that reacts to the options
    local card, pname, buffPool, debuffPool, soundBadge, portrait
    local previewState = { iconTop = 160 }
    local function MakeIcon(isDebuff)
        local ic = CreateFrame("Frame", nil, card)
        if isDebuff then
            ic.glow = ic:CreateTexture(nil, "BACKGROUND", nil, -7)
            ic.glow:SetTexture(lib.art .. "GlowS.png")
            if ic.glow.SetTextureSliceMargins then
                ic.glow:SetTextureSliceMargins(26, 26, 26, 26)
                if ic.glow.SetTextureSliceMode then ic.glow:SetTextureSliceMode(0) end
            end
            ic.glow:SetPoint("TOPLEFT", -20, 20)
            ic.glow:SetPoint("BOTTOMRIGHT", 20, -20)
        end
        ic.edge = ic:CreateTexture(nil, "BACKGROUND")
        ic.edge:SetPoint("TOPLEFT", isDebuff and -2 or -1, isDebuff and 2 or 1)
        ic.edge:SetPoint("BOTTOMRIGHT", isDebuff and 2 or 1, isDebuff and -2 or -1)
        ic.edge:SetColorTexture(0, 0, 0, 1)
        ic.tex = ic:CreateTexture(nil, "ARTWORK")
        ic.tex:SetAllPoints()
        ic.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        -- the tooltip of the real spell or item, only when the option is on
        ic:EnableMouse(true)
        ic:SetScript("OnEnter", function(self)
            if not (ns.db and ns.db.tooltips) or not self.entry then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if self.entry.item then
                pcall(GameTooltip.SetItemByID, GameTooltip, self.entry.item)
            else
                pcall(GameTooltip.SetSpellByID, GameTooltip, self.entry.spell)
            end
            GameTooltip:Show()
        end)
        ic:SetScript("OnLeave", GameTooltip_Hide)
        if isDebuff then
            ic.ag = ic:CreateAnimationGroup()
            ic.ag:SetLooping("BOUNCE")
            local a = ic.ag:CreateAnimation("Alpha")
            a:SetFromAlpha(1)
            a:SetToAlpha(0.35)
            a:SetDuration(0.8)
        end
        ic:Hide()
        return ic
    end

    local preview = {}
    function preview.build(pane)
        card = lib:Surface(pane, "surface", "border")
        lib:Shadow(card, false, 0.6)
        card:SetPoint("TOPLEFT", 18, -42)

        -- 1) a copy of the real party member frame
        local function CloneRegion(srcRegion, parent, layerFallback)
            local t = parent:CreateTexture(nil, layerFallback or "ARTWORK")
            local atlas = srcRegion:GetAtlas()
            if atlas then
                t:SetAtlas(atlas, false)
            else
                local file = srcRegion:GetTexture()
                if file then t:SetTexture(file) end
                t:SetTexCoord(srcRegion:GetTexCoord())
            end
            local layer, sub = srcRegion:GetDrawLayer()
            t:SetDrawLayer(layer or layerFallback or "ARTWORK", sub or 0)
            t:SetSize(srcRegion:GetSize())
            return t
        end
        local function CopyPoints(src, dst, map, root)
            dst:ClearAllPoints()
            for i = 1, src:GetNumPoints() do
                local point, rel, relPoint, x, y = src:GetPoint(i)
                dst:SetPoint(point, map[rel] or root, relPoint, x or 0, y or 0)
            end
        end
        local iconTop = 160
        local cloneFrame
        local function CloneVanilla()
            local src = PartyFrame and (PartyFrame.MemberFrame1 or PartyFrame.MemberFrame2)
            if not (src and src.Texture and src.Portrait and src.HealthBarsContainer and src.HealthBarsContainer.HealthBar and src.ManaBar) then
                return false
            end
            local width, height = src:GetSize()
            if not width or width < 20 or not height or height < 20 then return false end
            local scale = math.min(2, (268 - 32) / width)
            local frame = CreateFrame("Frame", nil, card)
            frame:SetSize(width, height)
            frame:SetScale(scale)
            frame:SetPoint("TOPLEFT", card, "TOPLEFT", 16 / scale, -16 / scale)
            cloneFrame = frame
            local map = { [src] = frame }

            portrait = frame:CreateTexture(nil, "BACKGROUND")
            portrait:SetSize(src.Portrait:GetSize())
            CopyPoints(src.Portrait, portrait, map, frame)
            local circle = frame:CreateMaskTexture()
            circle:SetTexture(lib.art .. "Circle.png", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            circle:SetAllPoints(portrait)
            portrait:AddMaskTexture(circle)
            map[src.Portrait] = portrait
            pcall(SetPortraitTexture, portrait, "player")

            local function CloneBar(srcBar, color)
                local bar = CreateFrame("StatusBar", nil, frame)
                bar:SetFrameLevel(frame:GetFrameLevel() + 1)
                bar:SetSize(srcBar:GetSize())
                CopyPoints(srcBar, bar, map, frame)
                local texture = srcBar:GetStatusBarTexture()
                local atlas = texture and texture:GetAtlas()
                if atlas then bar:SetStatusBarTexture(atlas)
                else bar:SetStatusBarTexture((texture and texture:GetTexture()) or "Interface/TargetingFrame/UI-StatusBar") end
                bar:SetStatusBarColor(color[1], color[2], color[3])
                bar:SetMinMaxValues(0, 100)
                return bar
            end
            local container = src.HealthBarsContainer
            local hpHolder = CreateFrame("Frame", nil, frame)
            hpHolder:SetFrameLevel(frame:GetFrameLevel() + 1)
            hpHolder:SetSize(container:GetSize())
            CopyPoints(container, hpHolder, map, frame)
            map[container] = hpHolder
            local hp = CloneBar(container.HealthBar, { 0, 0.85, 0 })
            hp:SetParent(hpHolder)
            CopyPoints(container.HealthBar, hp, map, hpHolder)
            hp:SetValue(78)
            local mp = CloneBar(src.ManaBar, { 0.1, 0.25, 1 })
            mp:SetValue(100)
            -- the bars are cut with the same masks the game uses
            local function CopyMask(srcMask, bar)
                if not (srcMask and srcMask.GetAtlas and srcMask:GetAtlas()) then return end
                local mask = bar:CreateMaskTexture()
                mask:SetAtlas(srcMask:GetAtlas(), false)
                mask:SetSize(srcMask:GetSize())
                mask:SetPoint("CENTER", bar, "CENTER", 0, 0)
                bar:GetStatusBarTexture():AddMaskTexture(mask)
            end
            pcall(CopyMask, container.HealthBarMask or container.HealthBar.HealthBarMask, hp)
            pcall(CopyMask, src.ManaBar.ManaBarMask or src.ManaBar.Mask, mp)

            -- the frame art goes over the portrait and the bars
            local art = CloneRegion(src.Texture, frame, "ARTWORK")
            CopyPoints(src.Texture, art, map, frame)
            art:SetDrawLayer("OVERLAY", 1)

            pname = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            if src.Name and src.Name.GetFont then
                local path, size, flags = src.Name:GetFont()
                if path then pcall(pname.SetFont, pname, path, size or 10, flags or "") end
                CopyPoints(src.Name, pname, map, frame)
                local w = src.Name:GetWidth()
                if w and w > 0 then pname:SetWidth(w) end
            else
                pname:SetPoint("TOPLEFT", 46, -5)
            end
            pname:SetJustifyH("LEFT")
            pname:SetWordWrap(false)
            pname:SetText(UnitName("player") or "")
            iconTop = 16 + height * scale + 12
            return true
        end

        -- 2) fallback: a plain frame, in case the game's own is not there
        local function PlainFrame()
            portrait = card:CreateTexture(nil, "ARTWORK")
            portrait:SetSize(44, 44)
            portrait:SetPoint("TOPLEFT", 16, -16)
            local mask = card:CreateMaskTexture()
            mask:SetTexture(lib.art .. "Circle.png", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            mask:SetAllPoints(portrait)
            portrait:AddMaskTexture(mask)
            pcall(SetPortraitTexture, portrait, "player")
            pname = card:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            pname:SetPoint("TOPLEFT", portrait, "TOPRIGHT", 12, -2)
            pname:SetText(UnitName("player") or "")
            local function Bar(y, r, g, bl, value)
                local back = lib:Surface(card, "inset", "border", 4, true)
                back:SetSize(190, 12)
                back:SetPoint("TOPLEFT", portrait, "TOPRIGHT", 12, y)
                local bar = CreateFrame("StatusBar", nil, back)
                bar:SetPoint("TOPLEFT", 2, -2)
                bar:SetPoint("BOTTOMRIGHT", -2, 2)
                bar:SetStatusBarTexture("Interface/TargetingFrame/UI-StatusBar")
                bar:SetStatusBarColor(r, g, bl)
                bar:SetMinMaxValues(0, 100)
                bar:SetValue(value)
            end
            Bar(-22, 0, 0.8, 0, 78)
            Bar(-38, 0.1, 0.25, 0.95, 100)
            iconTop = 16 + 44 + 14
        end

        local okClone, cloned = pcall(CloneVanilla)
        if not (okClone and cloned) then
            if cloneFrame then cloneFrame:Hide() end   -- drop a half built copy
            PlainFrame()
        end
        previewState.iconTop = iconTop
        card:SetSize(268, iconTop + 40 + 16 + 40 + 40)
        soundBadge = lib:Text(card, "faint", 11)
        soundBadge:SetPoint("BOTTOMRIGHT", -12, 10)
        buffPool, debuffPool = {}, {}
        for i = 1, 8 do buffPool[i] = MakeIcon(false) end
        for i = 1, #DEBUFFS do debuffPool[i] = MakeIcon(true) end
        return { anchor = card }
    end

    function preview.refresh(_, d)
        if not card then return end
        pcall(SetPortraitTexture, portrait, "player")
        local isz = math.max(18, math.min(40, math.floor((d.buffSize or 17) * 1.7)))
        local list = {}
        for _, b in ipairs(BUFFS) do
            if (not d.mineOnly) or b.mine then list[#list + 1] = b end
        end
        if d.showConsumables then list[#list + 1] = CONSUMABLE end
        if not d.hideGlobal then list[#list + 1] = GLOBAL end
        local nb = math.min(#list, d.maxBuffs or 32, #buffPool)
        for i, ic in ipairs(buffPool) do
            if i <= nb then
                ic:SetSize(isz, isz)
                ic:ClearAllPoints()
                ic:SetPoint("TOPLEFT", card, "TOPLEFT", 16 + (i - 1) * (isz + 6), -previewState.iconTop)
                ic.entry = list[i]
                ic.tex:SetTexture(IconOf(list[i]))
                ic:Show()
            else
                ic:Hide()
            end
        end
        local dl = {}
        for _, x in ipairs(DEBUFFS) do
            if d.dispel ~= "mine" or x.mine then dl[#dl + 1] = x end
        end
        local nd = math.min(#dl, d.maxDebuffs or 8)
        for i, ic in ipairs(debuffPool) do
            if i <= nd then
                local x = dl[i]
                ic:SetSize(isz, isz)
                ic:ClearAllPoints()
                ic:SetPoint("TOPLEFT", card, "TOPLEFT", 16 + (i - 1) * (isz + 8), -previewState.iconTop - isz - 16)
                ic.entry = x
                ic.tex:SetTexture(IconOf(x))
                ic.edge:SetColorTexture(x.color[1], x.color[2], x.color[3], 1)
                ic.glow:SetVertexColor(x.color[1], x.color[2], x.color[3], 0.85)
                ic:Show()
                if d.blink then
                    if not ic.ag:IsPlaying() then ic.ag:Play() end
                else
                    ic.ag:Stop()
                    ic:SetAlpha(1)
                end
            else
                ic.ag:Stop()
                ic:SetAlpha(1)
                ic:Hide()
            end
        end
        soundBadge:SetLabel(d.soundOn and ((L["SND_" .. (d.soundChoice or 1)]) .. " · " .. (d.soundVolume or 0) .. "%") or "")
    end

    ------------------------------------------------------------ language: automatic or fixed (applied by reloading)
    local langOptions = { { value = "auto", label = L.LANG_AUTO } }
    for _, c in ipairs(ns.LANGS) do langOptions[#langOptions + 1] = { value = c.code, label = c.name } end

    win = lib:SettingsWindow({
        name = "VanillaPartyBuffsWindow", title = L.TITLE, version = Version(),
        db = function() return ns.db end, styleStore = VanillaPartyBuffsDB,
        defaults = { theme = "blizzard", accent = "blizzard" },
        search = true, searchPlaceholder = L.SEARCH, searchTitle = L.RESULTS, previewTitle = L.PREVIEW,
        language = { label = L.LANGUAGE, options = langOptions,
            get = function() return ns.db.lang or "auto" end,
            set = function(v)
                local code = v ~= "auto" and v or nil
                if ns.db.lang == code then return end
                ns.db.lang = code
                print("|cff33ff99Vanilla Party Buffs|r: " .. L.LANG_RELOAD)
                ReloadUI()
            end },
        pages = pages,
        preview = preview,
        onChange = function() ns.SoltarReservaAltura() ns.RefreshAll() end,
        reset = { label = L.RESET, onClick = function() ns.ResetDB() end },
    })
    win.frame:HookScript("OnHide", function() ns.StopPreview() end)
    -- the Blizzard panel also changes the options: keep this window in step
    local previous = ns.RefreshControls
    ns.RefreshControls = function()
        if previous then previous() end
        win:Refresh()
    end
end

---------------------------------------------------------------- placing pets and cast bars
-- The window closes so the whole screen is free, and a small bar with Save and Cancel stays on top.
local bar

local function LeavePlacement(save)
    if not ns.modoColocacion then return end
    ns.EndPlacement(save)
    if bar then bar:Hide() end
    if win then win:Show() end
end

function ns.EnterPlacement()
    if not win then Build() end
    local ok, reason = ns.StartPlacement()
    if not ok then
        print("|cff33ff99Vanilla Party Buffs|r: " .. (reason == "combat" and L.PLACE_COMBAT or L.PLACE_NO_PARTY))
        return
    end
    win:Hide()
    if not bar then
        bar = lib:Surface(UIParent, "win", "line")
        lib:Shadow(bar, true, 0.7)
        bar:SetFrameStrata("TOOLTIP")
        bar:SetFrameLevel(900)
        bar:SetToplevel(true)
        bar:SetSize(700, 72)
        bar:SetPoint("TOP", UIParent, "TOP", 0, -90)
        bar:SetClampedToScreen(true)
        bar:SetMovable(true)
        bar:EnableMouse(true)
        bar:RegisterForDrag("LeftButton")
        bar:SetScript("OnDragStart", bar.StartMoving)
        bar:SetScript("OnDragStop", bar.StopMovingOrSizing)
        local hint = lib:Text(bar, "muted", 13)
        hint:SetPoint("LEFT", 22, 0)
        hint:SetLabel(L.PLACE_HINT)
        local save = lib:Button(bar, L.PLACE_SAVE, "primary", function() LeavePlacement(true) end)
        save:SetHeight(34)
        save.minW = 120
        save:SetLabel(L.PLACE_SAVE)
        save:SetPoint("RIGHT", bar, "RIGHT", -16, 0)
        local cancel = lib:Button(bar, L.PLACE_CANCEL, "normal", function() LeavePlacement(false) end)
        cancel:SetHeight(34)
        cancel.minW = 120
        cancel:SetLabel(L.PLACE_CANCEL)
        cancel:SetPoint("RIGHT", save, "LEFT", -10, 0)
        hint:SetPoint("RIGHT", cancel, "LEFT", -14, 0)
        hint:SetJustifyH("LEFT")
        hint:SetWordWrap(true)
        _G.VanillaPartyBuffsPlaceBar = bar
        tinsert(UISpecialFrames, "VanillaPartyBuffsPlaceBar")   -- Escape cancels
        bar:SetScript("OnHide", function() if ns.modoColocacion then LeavePlacement(false) end end)
    end
    bar:Show()
end

function ns.OpenUI()
    if not ns.db then return end
    if not win then
        local ok = xpcall(Build, geterrorhandler())
        if not ok then return end
    end
    win:Toggle()
end
