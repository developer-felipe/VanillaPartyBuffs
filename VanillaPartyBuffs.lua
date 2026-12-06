local _, ns = ...
local L = ns.L

-- Midnight-era client: aura fields can be "secret" in combat. We never compare or
-- do math on them; they are only handed to SetTexture / SetText / cooldown APIs,
-- and dispel filtering is done with the engine's own filter strings.
local U = ns.util
local issecret, MedidaPublica, GetMember, UnitFor, SuavizarProgreso =
    U.issecret, U.MedidaPublica, U.GetMember, U.UnitFor, U.SuavizarProgreso
local Pets = ns.Pets   -- the party pets module (Pets.lua)
local Motion = ns.Motion   -- how icons slide and fade in (Motion.lua)
local ML = ns.MoveLog   -- the movement log (MoveLog.lua), off unless /vpb movelog is on

local DEFAULTS = {
    showConsumables = true,  -- show buffs from consumables (elixirs, flasks, potions, scrolls, beer...)
    mineOnly    = false,  -- only buffs cast by me (my class) and nothing else
    blink       = true,   -- dispellable debuffs pulse so they stand out
    soundOn     = false,  -- keep playing a sound while a party member has a debuff I can dispel
    soundVolume = 10,     -- that sound's own volume, 0-100
    soundChoice = 1,      -- which alert sound (index in ALERT_SOUNDS)
    soundInterval = 6,    -- seconds between repeats while a dispellable debuff is up
    testBuffs   = 14,     -- test mode: how many fake buffs to show
    testDebuffs = 4,      -- test mode: how many fake dispellable debuffs to show
    hideGlobal  = true,   -- hide world/zone/city buffs: Well Fed, Rested, Might of Stormwind...
    tooltips    = true,
    dispel      = "any",  -- "any" = every dispellable debuff, "mine" = only what I can dispel
    buffSize    = 17,
    maxBuffs    = 32,
    maxDebuffs  = 8,
    offsetX     = 5,
    offsetY     = 2.5,
    casteoX     = 5,
    casteoY     = 1,
    castbars    = true,   -- cast bars of the party members
    mostrarEnEditor = true, -- show the pet frame and the cast bar for placing in WoW's Edit Mode
    partyPets   = true,   -- show the pets of the party members
    petScale    = 0.7,    -- size of the pet frame, on top of the size the game gives it
    petX        = -0.17,  -- where the pet frame goes, from the top right corner of the member's frame
    petY        = -8.5,
    castbarWidth = 107,
    castbarHeight = 11,
    castbarScale = 1.02,
    castbarIcon = true,
    castbarIconX = 6,
    castbarIconY = 1,
}

local db
local containers = {}
local dirty = {}

local DISPEL_COLORS = {
    Magic   = { 0.20, 0.60, 1.00 },
    Curse   = { 0.60, 0.00, 1.00 },
    Disease = { 0.60, 0.40, 0.00 },
    Poison  = { 0.00, 0.60, 0.00 },
}
local FALLBACK_COLOR = { 0.80, 0.00, 0.00 }

local FILTER_HELPFUL = "HELPFUL"
local FILTER_HARMFUL = "HARMFUL"
local FILTER_MINE = "HARMFUL|RAID_PLAYER_DISPELLABLE"
local FILTER_MY_BUFFS = "HELPFUL|PLAYER"

---------------------------------------------------------------- helpers
-- Color curve so the border color of a (possibly secret) dispel type can be
-- resolved by the engine. Falls back silently if the API is not there.
local colorCurve
local function BuildColorCurve()
    if colorCurve ~= nil then return colorCurve or nil end
    colorCurve = false
    pcall(function()
        local E = Enum and Enum.SpellDispelType
        if not (C_CurveUtil and C_CurveUtil.CreateColorCurve and E and Enum.LuaCurveType) then return end
        local c = C_CurveUtil.CreateColorCurve()
        c:SetType(Enum.LuaCurveType.Step)
        local function pt(v, rgb) if v ~= nil then c:AddPoint(v, CreateColor(rgb[1], rgb[2], rgb[3], 1)) end end
        pt(E.None or 0, FALLBACK_COLOR)
        pt(E.Magic, DISPEL_COLORS.Magic)
        pt(E.Curse, DISPEL_COLORS.Curse)
        pt(E.Disease, DISPEL_COLORS.Disease)
        pt(E.Poison, DISPEL_COLORS.Poison)
        colorCurve = c
    end)
    return colorCurve or nil
end

---------------------------------------------------------------- icons
-- Tooltip. The engine's own aura tooltip is tried first (by instance ID, then by
-- spell). If it gives nothing for an aura, a tooltip is built by hand from the aura
-- data, so every icon always shows its own tooltip. (Never by aura index: its order
-- differs from the icons and showed the wrong aura.)
-- Did the call fill the tooltip? Lines may be moved elsewhere by a tooltip
-- restyler (PrettyTooltip draws its own panel), so lines are not the only proof:
-- tooltip data or the tooltip being shown count too.
local function TipFilled()
    if (GameTooltip:NumLines() or 0) > 0 then return true end
    if GameTooltip.GetTooltipData then
        local ok, data = pcall(GameTooltip.GetTooltipData, GameTooltip)
        if ok and data then return true end
    end
    return GameTooltip:IsShown() and true or false
end

local function TryTip(fn, ...)
    if not fn then return false end
    if not pcall(fn, GameTooltip, ...) then return false end
    return TipFilled()
end

local function SafeLine(text, r, g, b, wrap)
    if text == nil or (not issecret(text) and text == "") then return end
    pcall(GameTooltip.AddLine, GameTooltip, text, r or 1, g or 1, b or 1, wrap)
end

local function ManualTip(self)
    local d = self.fakeData
    if not d and self.index then
        pcall(function() d = C_UnitAuras.GetAuraDataByIndex(self.unit, self.index, self.filter) end)
    end
    if not d then
        pcall(function() d = C_UnitAuras.GetAuraDataByAuraInstanceID(self.unit, self.auraID) end)
    end
    if not d then return false end
    GameTooltip:ClearLines()
    SafeLine(d.name, 1, 1, 1)
    local kind = self.isDebuff and L.DEBUFF or L.BUFF
    local dn = d.dispelName
    if self.isDebuff and dn and not issecret(dn) and dn ~= "" then kind = kind .. " - " .. dn end
    SafeLine(kind, 0.6, 0.8, 1)
    local sid = d.spellId
    if sid and not issecret(sid) and C_Spell and C_Spell.GetSpellDescription then
        local ok, desc = pcall(C_Spell.GetSpellDescription, sid)
        if ok then SafeLine(desc, 1, 0.82, 0, true) end
    end
    local dur, exp = d.duration, d.expirationTime
    if dur and exp and not issecret(dur) and not issecret(exp) then
        if dur > 0 then
            local left = exp - GetTime()
            if left > 0 then SafeLine(SecondsToTime and SecondsToTime(left) or (math.floor(left) .. "s"), 0.7, 0.7, 0.7) end
        else
            SafeLine(L.NO_LIMIT, 0.7, 0.7, 0.7)
        end
    end
    return (GameTooltip:NumLines() or 0) > 0
end

local function TipLog(...)
    if ns.tipDebug or ns.testMode then print("|cff33ff99VPB tip|r", ("%.2f"):format(GetTime()), ...) end
end

-- The tooltip. The aura instance IDs this client hands out do not always resolve
-- (some give an EMPTY tooltip, and the call leaves the previous content in place:
-- that is how another buff's tooltip showed up). So: the tooltip is cleared before
-- every try, a try only counts if it left lines, and the aura is looked up by its
-- position first (same order as the icons' own aura list), then by instance ID,
-- then by spell, and finally built by hand.
local function Icon_OnEnter(self)
    if not db.tooltips or not self.auraID then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    local unit, id, index, filter = self.unit, self.auraID, self.index, self.filter
    local shown, how = false, "none"
    local function try(name, fn, ...)
        if shown or not fn then return end
        GameTooltip:ClearLines()
        if pcall(fn, GameTooltip, ...) and (GameTooltip:NumLines() or 0) > 0 then
            shown, how = true, name
        end
    end
    if self.fakeData then
        if self.fakeData.realSpell then
            try("spell", GameTooltip.SetSpellByID, self.fakeData.spellId)
        end
        if not shown then shown, how = ManualTip(self), "fake" end
    else
        if index then try("index", GameTooltip.SetUnitAura, unit, index, filter) end
        try("instance", self.isDebuff and GameTooltip.SetUnitDebuffByAuraInstanceID or GameTooltip.SetUnitBuffByAuraInstanceID, unit, id)
        try("instance2", GameTooltip.SetUnitAuraByAuraInstanceID, unit, id, filter)
        if self.spellId and not issecret(self.spellId) then try("spell", GameTooltip.SetSpellByID, self.spellId) end
        if not shown then shown, how = ManualTip(self), "manual" end
    end
    TipLog("enter", "aura=" .. tostring(id), "idx=" .. tostring(index), "via=" .. how, "lines=" .. tostring(GameTooltip:NumLines()))
    if shown then GameTooltip:Show() else GameTooltip:Hide() end
end

local function Icon_OnLeave(self)
    TipLog("leave", "aura=" .. tostring(self.auraID), "owned=" .. tostring(GameTooltip:IsOwned(self)))
    if GameTooltip:IsOwned(self) then GameTooltip:Hide() end
end

local function NewPulse(region, fromA, toA, duration, repetir)
    local ag = region:CreateAnimationGroup()
    ag:SetLooping(repetir == false and "NONE" or "BOUNCE")
    local a = ag:CreateAnimation("Alpha")
    a:SetFromAlpha(fromA)
    a:SetToAlpha(toA)
    a:SetDuration(duration)
    a:SetSmoothing("IN_OUT")
    return ag
end

local function NewIcon(parent)
    local b = CreateFrame("Button", nil, parent)
    b.border = b:CreateTexture(nil, "BACKGROUND")
    b.border:SetAllPoints()
    b.border:SetColorTexture(1, 1, 1, 1)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetPoint("TOPLEFT", 1, -1)
    b.icon:SetPoint("BOTTOMRIGHT", -1, 1)
    b.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    b.cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
    b.cd:SetAllPoints(b.icon)
    b.cd:SetDrawEdge(false)
    b.cd:SetReverse(true)
    b.cd:SetHideCountdownNumbers(true)
    b.over = CreateFrame("Frame", nil, b)
    b.over:SetAllPoints()
    b.over:SetFrameLevel(b.cd:GetFrameLevel() + 2)
    -- Blinking aura for dispellable debuffs: the colored frame pulses and a tinted
    -- additive flash breathes over the icon.
    b.glow = b.over:CreateTexture(nil, "OVERLAY")
    b.glow:SetAllPoints(b.icon)
    b.glow:SetTexture("Interface/Buttons/WHITE8x8")
    b.glow:SetBlendMode("ADD")
    b.glow:Hide()
    b.borderPulse = NewPulse(b.border, 0.5, 0.125, 0.7)
    b.glowPulse = NewPulse(b.glow, 0.25, 0, 0.7)
    b.count = b.over:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    b.count:SetPoint("BOTTOMRIGHT", 1, 0)
    -- only the button itself takes the mouse, so hover always maps to this icon
    b.cd:EnableMouse(false)
    b.over:EnableMouse(false)
    if b.cd.SetMouseClickEnabled then b.cd:SetMouseClickEnabled(false) end
    if b.cd.SetMouseMotionEnabled then b.cd:SetMouseMotionEnabled(false) end
    b:SetScript("OnEnter", Icon_OnEnter)
    b:SetScript("OnLeave", Icon_OnLeave)
    return b
end

local function SetCooldown(b, unit, data)
    local done = false
    if not data.fake and C_UnitAuras.GetAuraDuration and b.cd.SetCooldownFromDurationObject then
        pcall(function()
            local d = C_UnitAuras.GetAuraDuration(unit, data.auraInstanceID)
            if d then
                b.cd:SetCooldownFromDurationObject(d)
                done = true
            end
        end)
    end
    if not done then
        local dur, exp = data.duration, data.expirationTime
        if dur and exp and not issecret(dur) and not issecret(exp) and dur > 0 then
            b.cd:SetCooldown(exp - dur, dur)
        else
            b.cd:Clear()
        end
    end
end

local function SetCount(b, unit, data)
    local text = ""
    if data.fake then
        if data.applications and data.applications > 1 then text = data.applications end
    elseif C_UnitAuras.GetAuraApplicationDisplayCount then
        local ok, res = pcall(C_UnitAuras.GetAuraApplicationDisplayCount, unit, data.auraInstanceID, 2)
        if ok and res ~= nil then text = res end
    else
        local a = data.applications
        if a and not issecret(a) and a > 1 then text = a end
    end
    b.count:SetText(text)
end

local function Tint(b, r, g, bl, a)
    b.border:SetColorTexture(r, g, bl, a or 1)
    b.glow:SetVertexColor(r, g, bl, 1)
end

local function SetBorder(b, unit, data, dispelName)
    local done = false
    local curve = (not data.fake) and BuildColorCurve()
    if curve and C_UnitAuras.GetAuraDispelTypeColor then
        pcall(function()
            local color = C_UnitAuras.GetAuraDispelTypeColor(unit, data.auraInstanceID, curve)
            if color then
                Tint(b, color:GetRGBA())
                done = true
            end
        end)
    end
    if not done then
        local c = (not issecret(dispelName) and DISPEL_COLORS[dispelName]) or FALLBACK_COLOR
        Tint(b, c[1], c[2], c[3], 1)
    end
end

local function SetPulse(b, on)
    if on then
        b.glow:Show()
        if not b.borderPulse:IsPlaying() then b.borderPulse:Play() end
        if not b.glowPulse:IsPlaying() then b.glowPulse:Play() end
    else
        b.borderPulse:Stop()
        b.glowPulse:Stop()
        b.glow:Hide()
        b.border:SetAlpha(1)
    end
end


local function ShowAura(b, unit, data, isDebuff, size, dispelName, index, filter)
    local prev = b.auraID
    b.unit, b.auraID, b.isDebuff = unit, data.auraInstanceID, isDebuff
    b.index, b.filter, b.spellId = index, filter, data.spellId
    b.fakeData = data.fake and data or nil
    if b.vpbSize ~= size then
        b.vpbSize = size
        b:SetSize(size, size)
    end
    b.icon:SetTexture(data.icon)
    SetCooldown(b, unit, data)
    SetCount(b, unit, data)
    local inset = isDebuff and 2 or 1   -- debuffs get a thicker colored frame, same outer size
    if b.vpbInset ~= inset then
        b.vpbInset = inset
        b.icon:ClearAllPoints()
        b.icon:SetPoint("TOPLEFT", inset, -inset)
        b.icon:SetPoint("BOTTOMRIGHT", -inset, inset)
    end
    if isDebuff then
        SetBorder(b, unit, data, dispelName or "")
        SetPulse(b, db.blink)
    else
        b.border:SetColorTexture(0, 0, 0, 1)
        SetPulse(b, false)
    end
    b:Show()
    if prev ~= b.auraID and db.tooltips and GameTooltip:IsOwned(b) then Icon_OnEnter(b) end
end

---------------------------------------------------------------- containers
local distribucionEditor

local function GetContainer(i)
    local c = containers[i]
    if c then return c end
    local member = GetMember(i)
    if not member then return nil end
    -- Parented to UIParent (never to a Blizzard frame) and no hooks on Blizzard
    -- frames or methods: anything that makes Blizzard's secure unit frame code
    -- run tainted breaks the party frames (secret health values cannot be compared).
    c = CreateFrame("Frame", nil, UIParent)
    c:SetSize(1, 1)
    c:SetFrameStrata("LOW")
    c.buffs, c.debuffs = {}, {}
    containers[i] = c
    return c
end

-- The aura block hangs under the member's art and is as wide as that art
local function ArtRef(member)
    local t = member.Texture
    if t and t.GetObjectType then return t end
    return member
end

local function BlockWidth(member, contenedor)
    local w = MedidaPublica(ArtRef(member), "GetWidth")
    if w == nil and contenedor.anchoAuras then return contenedor.anchoAuras end
    if not w or w < 40 then w = MedidaPublica(member, "GetWidth") end
    if not w or w < 40 then return contenedor.anchoAuras or 136 end
    contenedor.anchoAuras = w
    return w
end

local function PlaceContainer(c, member, indice)
    local ms, us = MedidaPublica(member, "GetEffectiveScale"), MedidaPublica(UIParent, "GetEffectiveScale")
    local izquierda, inferior = MedidaPublica(member, "GetLeft"), MedidaPublica(member, "GetBottom")
    if not ms or not us or ms <= 0 or us <= 0 or not izquierda or not inferior then
        return c.miembroAnclado == member
    end
    local scale = ms / us
    local ref = ArtRef(member)
    local geometriaCongelada = ns.editorWoWActivo and distribucionEditor
    if not geometriaCongelada and (c.miembroAnclado ~= member or c.referenciaArte ~= ref) then
        c.margenArteX, c.margenArteY = 0, 0
    end
    if not geometriaCongelada then
        local escalaArte = MedidaPublica(ref, "GetEffectiveScale")
        local izquierdaArte, inferiorArte = MedidaPublica(ref, "GetLeft"), MedidaPublica(ref, "GetBottom")
        local ancho, alto = MedidaPublica(member, "GetWidth"), MedidaPublica(member, "GetHeight")
        if escalaArte and izquierdaArte and inferiorArte and ancho and alto then
            local margenX = izquierdaArte * escalaArte / ms - izquierda
            local margenY = inferiorArte * escalaArte / ms - inferior
            -- Ignorar texturas desplazadas fuera de su placa durante una reconstrucción.
            if math.abs(margenX) <= ancho / 2 and math.abs(margenY) <= alto / 2 then
                c.margenArteX, c.margenArteY = margenX, margenY
            end
        end
    end
    local x, y = izquierda + (c.margenArteX or 0) + db.offsetX, inferior + (c.margenArteY or 0) + db.offsetY
    -- The icons always hang under their own member frame, never to the side (not even in combat, when the game may have
    -- packed the frames together: they then overlap the next frame until the spacing is restored).
    local key = ("%.4f|%.3f|%.3f|%s"):format(scale, x, y, tostring(member))
    c.miembroAnclado, c.referenciaArte = member, ref
    if c.vpbPlace == key then return true end
    c.vpbPlace = key
    c:SetScale(scale)
    c:ClearAllPoints()
    c:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
    return true
end

local function SincronizarContenedores()
    for indice = 1, 4 do
        local contenedor, miembro = containers[indice], GetMember(indice)
        if contenedor and contenedor:IsShown() then
            if not miembro or not miembro:IsVisible() or not PlaceContainer(contenedor, miembro, indice) then contenedor:Hide() end
        end
    end
end

-- Reserva espacio para las auras sin enganchar funciones ni modificar tablas de Blizzard.
-- Los anclajes se desplazan suavemente y solo fuera de combate.
local pendingSpacing
local espaciadoInmediato = false
local applied = {}   -- extra pixels currently applied to each member frame
local lastY = {}     -- the y we last set on each member frame
local rafagaReposicion = { inicio = 0, cuenta = 0, pausaHasta = 0 }
-- false when the party frames have been put back far too often (the game and the addon fighting over a frame): the
-- addon steps back for two seconds instead of moving it on every frame
local function ReposicionPermitida()
    local ahora = GetTime()
    if ahora < rafagaReposicion.pausaHasta then return false end
    if ahora - rafagaReposicion.inicio > 1 then rafagaReposicion.inicio, rafagaReposicion.cuenta = ahora, 0 end
    rafagaReposicion.cuenta = rafagaReposicion.cuenta + 1
    if rafagaReposicion.cuenta > 30 then
        rafagaReposicion.pausaHasta = ahora + 2
        return false
    end
    return true
end
local ultimoIntentoColocar = {}   -- when a frame that was never placed was last tried (so a failure is not retried on every frame)
local anclajesEspaciado = {}
local distribucionEspaciado = {}
local transicionesEspaciado = {}
local DURACION_TRANSICION_ESPACIADO = 1
local DURACION_RESERVA_ALTURA = 2   -- once it may settle, how long it waits before it does
local VENTANA_ASENTAR = 8   -- how long after a change of occupant (or of options) the reserved space may go down
local reservasAltura = {}
local espaciosCasteo = {}
local geometriasCasteo = setmetatable({}, { __mode = "k" })
local COMPONENTES_CASTEO = { "Icon", "Text" }

---------------------------------------------------------------- cast bars (the addon's own)
-- Classic style cast bars, one per party member, drawn and driven here. Copied from the cast bar code the
-- party used to borrow from another addon, so they look and behave the same. They live on UIParent, never
-- on a Blizzard frame, and spell names and icons are only handed to the widgets, never compared.
local castBars = {}
local CAST_TEXTURE, CAST_BORDER, CAST_SHIELD, CAST_SPARK = 137012, 130873, 311862, 130877
local CastStopEvents = {
    UNIT_SPELLCAST_STOP = true, UNIT_SPELLCAST_CHANNEL_STOP = true,
    UNIT_SPELLCAST_INTERRUPTED = true, UNIT_SPELLCAST_EMPOWER_STOP = true,
}
local CastStartEvents = {
    UNIT_SPELLCAST_START = true, UNIT_SPELLCAST_CHANNEL_START = true, UNIT_SPELLCAST_EMPOWER_START = true,
}
local CastUpdateEvents = {
    UNIT_SPELLCAST_DELAYED = true, UNIT_SPELLCAST_CHANNEL_UPDATE = true, UNIT_SPELLCAST_EMPOWER_UPDATE = true,
}

-- size of the border art follows the size of the bar (same proportions as the classic cast bar)
local function StyleCastBar(bar)
    local width, height = db.castbarWidth or 107, db.castbarHeight or 11
    local widthScale, heightScale = width / 150, height / 10
    bar:SetWidth(width)
    bar:SetHeight(height)
    bar.Border:SetSize(200 * widthScale, 54.5 * heightScale)
    bar.Border:ClearAllPoints()
    bar.Border:SetPoint("CENTER", bar, "CENTER", 0, 0)
    bar.BorderShield:SetSize(196 * widthScale, 54.5 * heightScale)
    bar.BorderShield:ClearAllPoints()
    bar.BorderShield:SetPoint("TOPLEFT", bar, "TOPLEFT", -28 * widthScale, 23 * heightScale)
    bar.Text:SetWidth(width)
    bar.Icon:ClearAllPoints()
    bar.Icon:SetPoint("RIGHT", bar, "LEFT", -5 + (db.castbarIconX or 6), -0.5 + (db.castbarIconY or 1))
    bar.Icon:SetAlpha(db.castbarIcon ~= false and 1 or 0)
end

local function SpellBarCastDurationUpdate(spellbar, channeling)
    local unit, empowering = spellbar.unit, spellbar.empowering
    local duration
    if empowering and UnitEmpoweredChannelDuration then
        duration = UnitEmpoweredChannelDuration(unit)
    elseif channeling then
        duration = UnitChannelDuration(unit)
    else
        duration = UnitCastingDuration(unit)
    end
    if duration then
        local direction = (channeling and not empowering) and 1 or 0
        spellbar:SetTimerDuration(duration, 0, direction)
    end
end

local ClearSpellBar

local function SpellBarStillCasting(spellbar)
    local unit = spellbar.unit
    if not unit then return false end
    if spellbar.channeling then return UnitChannelInfo(unit) ~= nil end
    return UnitCastingInfo(unit) ~= nil
end

local function WatchSpellBarEnd(spellbar)
    if spellbar.endTicker then return end
    spellbar.endTicker = C_Timer.NewTicker(0.25, function()
        if not spellbar.casting or not SpellBarStillCasting(spellbar) then ClearSpellBar(spellbar) end
    end)
end

local function SpellBarStart(spellbar, unit, channeling)
    local name, _, texture, castID, notInterruptible, isEmpowered
    if channeling then
        name, _, texture, _, _, _, notInterruptible, _, isEmpowered = UnitChannelInfo(unit)
        if not name then return false end
    else
        name, _, texture, _, _, _, castID, notInterruptible = UnitCastingInfo(unit)
        if not name then return false end
    end
    spellbar.empowering = channeling and not issecret(isEmpowered) and isEmpowered == true or nil
    SpellBarCastDurationUpdate(spellbar, channeling)
    WatchSpellBarEnd(spellbar)
    spellbar.casting = true
    spellbar.channeling = channeling or false
    spellbar.castID = castID
    spellbar.notInterruptible = notInterruptible
    spellbar.Text:SetText(name)
    if db.castbarIcon ~= false then spellbar.Icon:SetTexture(texture) end
    spellbar:SetStatusBarTexture(CAST_TEXTURE)
    if channeling then spellbar:SetStatusBarColor(0, 1, 0, 1) else spellbar:SetStatusBarColor(1, 0.7, 0, 1) end
    local barTex = spellbar:GetStatusBarTexture()
    if barTex then
        spellbar.Spark:ClearAllPoints()
        spellbar.Spark:SetPoint("CENTER", barTex, "RIGHT", 0, 0)
    end
    spellbar.Spark:Show()
    -- the shield border replaces the normal one while the cast cannot be interrupted
    if notInterruptible ~= nil then
        spellbar.BorderShield:SetAlphaFromBoolean(notInterruptible)
        spellbar.Border:SetAlphaFromBoolean(notInterruptible, 0, 1)
    else
        spellbar.BorderShield:SetAlpha(0)
        spellbar.Border:SetAlpha(1)
    end
    spellbar:Show()
end

function ClearSpellBar(spellbar)
    if spellbar.endTicker then
        spellbar.endTicker:Cancel()
        spellbar.endTicker = nil
    end
    spellbar.casting = nil
    spellbar.channeling = nil
    spellbar.empowering = nil
    spellbar.castID = nil
    spellbar.notInterruptible = nil
    spellbar:Hide()
end

local function SameCast(a, b)
    if a == nil or b == nil or issecret(a) or issecret(b) then return false end
    return a == b
end

local function CastBarOnEvent(self, event, unit, castGUID)
    if not self.unit or unit ~= self.unit then return end
    self.event = event
    if CastStartEvents[event] then
        SpellBarStart(self, unit, event ~= "UNIT_SPELLCAST_START")
    elseif CastUpdateEvents[event] then
        SpellBarCastDurationUpdate(self, self.channeling)
    elseif event == "UNIT_SPELLCAST_FAILED" then
        if not self.casting or self.channeling or not SameCast(self.castID, castGUID) then return end
        ClearSpellBar(self)
    else
        ClearSpellBar(self)
    end
end

local function CreateCastBar(i)
    local bar = castBars[i]
    if bar then return bar end
    bar = CreateFrame("StatusBar", "VanillaPartyBuffsCastBar" .. i, UIParent)
    bar:SetSize(107, 11)
    bar:SetStatusBarTexture(CAST_TEXTURE)
    bar:SetFrameStrata("MEDIUM")
    bar:SetFrameLevel(9900)
    bar:SetIgnoreParentAlpha(true)
    bar:Hide()

    bar.Background = bar:CreateTexture(nil, "BACKGROUND", nil, 0)
    bar.Background:SetTexture(CAST_TEXTURE)
    bar.Background:SetAllPoints(bar)
    bar.Background:SetVertexColor(0, 0, 0, 0.6)

    bar.Border = bar:CreateTexture(nil, "OVERLAY")
    bar.Border:SetTexture(CAST_BORDER)
    bar.Border:SetVertexColor(0.28, 0.28, 0.28)   -- the dark border the bars had

    bar.BorderShield = bar:CreateTexture(nil, "OVERLAY")
    bar.BorderShield:SetTexture(CAST_SHIELD)
    bar.BorderShield:SetVertexColor(0.28, 0.28, 0.28)
    bar.BorderShield:SetAlpha(0)

    bar.Spark = bar:CreateTexture(nil, "OVERLAY", nil, 2)
    bar.Spark:SetTexture(CAST_SPARK)
    bar.Spark:SetSize(36, 36)
    bar.Spark:SetBlendMode("ADD")
    bar.Spark:Hide()

    bar.Icon = bar:CreateTexture(nil, "OVERLAY", nil, 2)
    bar.Icon:SetSize(18, 18)
    bar.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    bar.Text = bar:CreateFontString(nil, "OVERLAY", "SystemFont_Shadow_Med1_Outline")
    bar.Text:SetHeight(16)
    bar.Text:SetPoint("CENTER", bar, "CENTER", 0, 0.5)
    bar.Text:SetScale(0.9)

    StyleCastBar(bar)
    bar.unit = nil
    bar:SetScript("OnEvent", CastBarOnEvent)
    ns.Envolver(bar, "OnEvent", "castbar")
    for event in pairs(CastStopEvents) do bar:RegisterEvent(event) end
    for event in pairs(CastStartEvents) do bar:RegisterEvent(event) end
    bar:RegisterEvent("UNIT_SPELLCAST_FAILED")
    for event in pairs(CastUpdateEvents) do bar:RegisterEvent(event) end
    castBars[i] = bar
    return bar
end

-- called when a setting of the bars changes
function ns.EstiloBarrasCasteo()
    for _, bar in pairs(castBars) do StyleCastBar(bar) end
end

do
-- the fade in of a member that just joined: one second, started the very frame the member shows up, and driven by
-- Motion frame by frame (the same player is not started twice, another one in the same place starts again)
function ns.IniciarEntradaParty(indice, miembro)
    ns.animacionesEntradaParty = ns.animacionesEntradaParty or setmetatable({}, { __mode = "k" })
    local id
    local correcto, valor = pcall(UnitGUID, UnitFor(indice))
    if correcto and not issecret(valor) and type(valor) == "string" then id = valor end
    local function Animar(region)
        if not region then return end
        local entrada = ns.animacionesEntradaParty[region]
        if not entrada then
            entrada = {}
            ns.animacionesEntradaParty[region] = entrada
        end
        local ahora = GetTime()
        if entrada.inicio and ahora - entrada.inicio < DURACION_TRANSICION_ESPACIADO and entrada.id == id then return end
        -- it ends at the opacity the frame had (the game dims the members out of range), not always at full
        if not Motion.IsFading(region) then entrada.alfaBase = region:GetAlpha() end
        entrada.inicio, entrada.id = ahora, id
        region.vpbLabel = ("entry of slot %d"):format(indice)
        Motion.FadeIn(region, DURACION_TRANSICION_ESPACIADO, (entrada.alfaBase or 0) > 0 and entrada.alfaBase or 1)
    end
    Animar(miembro)
    Animar(containers[indice])
    -- the pet comes in with its owner, on the same clock (a pet already gone invisible, a faded ghost, stays away)
    local mascota = Pets.frames[indice]
    if mascota and mascota:IsShown() and mascota:GetAlpha() > 0 then Animar(mascota) end
    local barra = db.castbars ~= false and castBars[indice]
    if barra and barra.unit == UnitFor(indice) then Animar(barra) end
end

-- every frame: a member that shows up (or a player that was not in the group) starts its fade in at once
-- two sets of four records, swapped every frame, so nothing is allocated while watching
local entradaPrevia, entradaActual, entradaVistos, entradaPoda = {}, {}, {}, 0
local entradaUltimaVez, entradaUltimoGuid = {}, {}   -- per slot: when it was last visible, and the player it showed
for i = 1, 4 do
    entradaPrevia[i] = { valido = false, visible = false }
    entradaActual[i] = { valido = false, visible = false }
end
function ns.VigilarEntradas()
    if not db then return end
    local ahora = GetTime()
    if ns.editorWoWActivo or ns.testMode then return end
    local actuales = entradaActual
    for i = 1, 4 do
        local m = GetMember(i)
        local visible = m and m:IsVisible() and true or false
        local guid
        if visible then
            local correcto, valor = pcall(UnitGUID, UnitFor(i))
            if correcto and not issecret(valor) and type(valor) == "string" then guid = valor end
        end
        local registro = actuales[i]
        registro.valido, registro.visible, registro.guid, registro.marco = true, visible, guid, m
    end
    for i = 1, 4 do
        local actual, previa = actuales[i], entradaPrevia[i]
        if actual.visible then
            local nuevo, motivo = false, nil
            if not previa.valido then
                nuevo, motivo = true, "first scan"
            elseif not previa.visible then
                -- the frame was hidden: new only if it stayed hidden for a while, or it shows another player now
                -- (the game hides the frames for a moment while it rebuilds them: that is not a new member)
                local ausente = ahora - (entradaUltimaVez[i] or -100)
                if ausente > 2 then nuevo, motivo = true, ("was hidden %.1fs"):format(math.min(ausente, 99))
                elseif actual.guid and entradaUltimoGuid[i] and actual.guid ~= entradaUltimoGuid[i] then nuevo, motivo = true, "another player" end
            elseif actual.guid and previa.guid and actual.guid ~= previa.guid then
                nuevo, motivo = true, "another player in the slot"
            end
            -- a player that only changed place (the group was reordered) or that is back does not fade in again
            if nuevo then
                local visto = actual.guid and entradaVistos[actual.guid]
                if visto and ahora - visto < 3 then nuevo = false end
            end
            if nuevo then
                if ML.active then ML.Note(("entry of slot %d starts: %s"):format(i, motivo)) end
                ns.IniciarEntradaParty(i, actual.marco)
            elseif ML.active and not previa.visible and previa.valido then
                ML.Note(("slot %d is back after a moment hidden: no entry"):format(i))
            end
            entradaUltimaVez[i] = ahora
            if actual.guid then entradaUltimoGuid[i] = actual.guid end
        end
    end
    for i = 1, 4 do
        if actuales[i].guid then entradaVistos[actuales[i].guid] = ahora end
    end
    entradaPrevia, entradaActual = entradaActual, entradaPrevia
    if ahora - entradaPoda > 5 then
        entradaPoda = ahora
        for guid, visto in pairs(entradaVistos) do
            if ahora - visto > 10 then entradaVistos[guid] = nil end
        end
    end
end

end

local function ClaveGeometriaCasteo(region, incluirAnclaje, referencias)
    if not region then return "" end
    local datos = { tostring(MedidaPublica(region, "GetHeight")),
        tostring(MedidaPublica(region, "GetEffectiveScale")) }
    if not referencias then table.insert(datos, 1, tostring(region)) end
    if incluirAnclaje and region.GetPoint then
        local cantidadAnclajes = MedidaPublica(region, "GetNumPoints") or 0
        for indice = 1, cantidadAnclajes do
            local valores = { region:GetPoint(indice) }
            for campo = 1, 5 do
                local valor = valores[campo]
                if issecret(valor) then
                    datos[#datos + 1] = ""
                else
                    if referencias and campo == 2 and valor and type(valor) ~= "string" then
                        local tipo = valor.GetObjectType and valor:GetObjectType()
                        valor = referencias[valor] or (not issecret(tipo) and tipo) or "region"
                    end
                    datos[#datos + 1] = tostring(valor)
                end
            end
        end
    end
    return table.concat(datos, ":")
end

local AnclarCasteoPantalla, UbicarBarraCasteo
do
local function ClaveDistribucionCasteo(miembro, nombre, barra, persistente)
    local referencias = persistente and { [miembro] = "miembro", [nombre] = "nombre", [barra] = "barra", [UIParent] = "pantalla" } or nil
    local claves = { ClaveGeometriaCasteo(miembro, false, referencias), ClaveGeometriaCasteo(nombre, true, referencias),
        ClaveGeometriaCasteo(barra, false, referencias), tostring(db.castbarIcon) }
    for _, campo in ipairs(COMPONENTES_CASTEO) do
        claves[#claves + 1] = ClaveGeometriaCasteo(barra[campo], true, referencias)
    end
    local ancestro = nombre.GetParent and nombre:GetParent()
    for _ = 1, 3 do
        if not ancestro or ancestro == miembro or ancestro == UIParent then break end
        claves[#claves + 1] = ClaveGeometriaCasteo(ancestro, true, referencias)
        ancestro = ancestro.GetParent and ancestro:GetParent()
    end
    return table.concat(claves, "|")
end

local function CacheGeometriasCasteo()
    local cache = db.cacheGeometriasCasteo
    if type(cache) ~= "table" or cache.version ~= 1 or type(cache.entradas) ~= "table" or type(cache.orden) ~= "table" then
        cache = { version = 1, entradas = {}, orden = {} }
        db.cacheGeometriasCasteo = cache
    end
    return cache
end

local function RecuperarGeometriaCasteo(clave, escalaBarra)
    local entrada = CacheGeometriasCasteo().entradas[clave]
    if type(entrada) ~= "table" then return end
    for _, valor in ipairs({ entrada.reserva, entrada.saliente }) do
        if type(valor) ~= "number" or valor ~= valor or valor < 0 or valor == math.huge then return end
    end
    if entrada.reserva == nil or entrada.saliente == nil then return end
    return { reserva = entrada.reserva, salienteInferior = entrada.saliente * escalaBarra }
end

local function GuardarGeometriaCasteo(clave, geometria, escalaBarra)
    local cache = CacheGeometriasCasteo()
    if not cache.entradas[clave] then cache.orden[#cache.orden + 1] = clave end
    cache.entradas[clave] = { reserva = geometria.reserva, saliente = geometria.salienteInferior / escalaBarra }
    while #cache.orden > 16 do cache.entradas[table.remove(cache.orden, 1)] = nil end
end

AnclarCasteoPantalla = function(barra, miembro, nombre, salienteInferior)
    if InCombatLockdown() and barra:IsProtected() then return end
    local escalaMiembro = MedidaPublica(miembro, "GetEffectiveScale")
    local escalaBarra = MedidaPublica(barra, "GetEffectiveScale")
    local escalaNombre = MedidaPublica(nombre, "GetEffectiveScale") or escalaMiembro
    local izquierda, superior = MedidaPublica(nombre, "GetLeft"), MedidaPublica(nombre, "GetTop")
    if not escalaMiembro or not escalaBarra or escalaBarra <= 0 or not izquierda or not superior then return end
    local desplazamientoX = (izquierda * escalaNombre + (db.casteoX or DEFAULTS.casteoX) * escalaMiembro) / escalaBarra
    local desplazamientoY = (superior * escalaNombre + (db.casteoY or DEFAULTS.casteoY) * escalaMiembro + salienteInferior) / escalaBarra
    local punto, relativo, puntoRelativo, x, y = barra:GetPoint(1)
    if barra:GetNumPoints() ~= 1 or punto ~= "BOTTOMLEFT" or relativo ~= UIParent or puntoRelativo ~= "BOTTOMLEFT"
        or issecret(x) or type(x) ~= "number" or math.abs(x - desplazamientoX) > 0.01
        or issecret(y) or type(y) ~= "number" or math.abs(y - desplazamientoY) > 0.01 then
        barra:ClearAllPoints()
        barra:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", desplazamientoX, desplazamientoY)
    end
end

UbicarBarraCasteo = function(barra, miembro, revisarGeometria)
    local nombre = miembro.Name or ArtRef(miembro)
    local geometria = geometriasCasteo[barra]
    if geometria and revisarGeometria == false then
        AnclarCasteoPantalla(barra, miembro, nombre, geometria.salienteInferior)
        return geometria.reserva
    end
    -- El anclaje a UIParent impide que las medidas del casteo hereden valores protegidos del jugador.
    AnclarCasteoPantalla(barra, miembro, nombre, geometria and geometria.salienteInferior or 0)
    local escalaMiembro = MedidaPublica(miembro, "GetEffectiveScale")
    local escalaBarra = MedidaPublica(barra, "GetEffectiveScale")
    local escalaNombre = MedidaPublica(nombre, "GetEffectiveScale") or escalaMiembro
    if not escalaMiembro or escalaMiembro <= 0 or not escalaBarra or escalaBarra <= 0 then return nil end
    local clave = ClaveDistribucionCasteo(miembro, nombre, barra)
    local clavePersistente
    if not geometria or geometria.clave ~= clave then
        clavePersistente = ClaveDistribucionCasteo(miembro, nombre, barra, true)
        geometria = RecuperarGeometriaCasteo(clavePersistente, escalaBarra)
        if geometria then
            geometria.clave = clave
            geometriasCasteo[barra] = geometria
        end
    end
    if not geometria or geometria.clave ~= clave then
        local techoNombre, techoMiembro = MedidaPublica(nombre, "GetTop"), MedidaPublica(miembro, "GetTop")
        local pisoBarra, techoBarra = MedidaPublica(barra, "GetBottom"), MedidaPublica(barra, "GetTop")
        if not techoNombre or not techoMiembro or not pisoBarra or not techoBarra then return nil end
        local piso, techo = (pisoBarra - 2) * escalaBarra, (techoBarra + 2) * escalaBarra
        -- Medir solo al cambiar la geometría evita realimentar el movimiento del grupo.
        for _, campo in ipairs(COMPONENTES_CASTEO) do
            local region = barra[campo]
            local escala = MedidaPublica(region, "GetEffectiveScale") or escalaBarra
            if campo ~= "Icon" or db.castbarIcon ~= false then
                local inferior, superior = MedidaPublica(region, "GetBottom"), MedidaPublica(region, "GetTop")
                if inferior then piso = math.min(piso, inferior * escala) end
                if superior then techo = math.max(techo, superior * escala) end
            end
        end
        geometria = { clave = clave, salienteInferior = pisoBarra * escalaBarra - piso,
            reserva = math.max(0, math.ceil((techoNombre * escalaNombre - techoMiembro * escalaMiembro
                + 3 * escalaMiembro + techo - piso) / escalaMiembro)) }
        geometriasCasteo[barra] = geometria
        GuardarGeometriaCasteo(clavePersistente, geometria, escalaBarra)
    end
    local salienteInferior = geometria.salienteInferior
    AnclarCasteoPantalla(barra, miembro, nombre, salienteInferior)
    -- La posición manual se ajusta aparte de la altura reservada para evitar que ambas se contrarresten.
    return geometria.reserva
end

end

local function ActualizarBarrasCasteo(revisarGeometria)
    if ns.editorWoWActivo and distribucionEditor then return end
    if ns.modoColocacion then return end
    local habilitadas = db.castbars ~= false
    if not habilitadas then
        for indice, barra in pairs(castBars) do
            if barra.unit then barra.unit = nil ClearSpellBar(barra) end
            barra:Hide()
            espaciosCasteo[indice] = 0
        end
    end
    local reservaConocida = 0
    for indice = 1, 4 do reservaConocida = math.max(reservaConocida, espaciosCasteo[indice] or 0) end
    for indice = 1, 4 do
        local miembro = GetMember(indice)
        local barra = habilitadas and CreateCastBar(indice)
        local espacio = 0
        local unidad = UnitFor(indice)
        local puedeModificar = barra and (not InCombatLockdown() or not barra:IsProtected())
        local recuperarUnidad = puedeModificar and miembro and miembro:IsVisible()
            and not issecret(barra.unit) and barra.unit == nil
            and unidad:match("^party[1-4]$")
        if recuperarUnidad then barra.unit = unidad end
        if puedeModificar then
            if barra.Timer then barra.Timer:Hide() end
            if barra.FakeTimer then barra.FakeTimer:Hide() end
        end
        if barra and miembro and miembro:IsVisible()
            and (ns.editorWoWActivo or (not issecret(barra.unit) and barra.unit == unidad)) then
            local revisar = revisarGeometria
            local escalaBase = tonumber(db.castbarScale)
            if escalaBase and escalaBase > 0 and puedeModificar then
                local escalaObjetivo = escalaBase * 0.95
                local escalaActual = MedidaPublica(barra, "GetScale")
                if escalaActual and math.abs(escalaActual - escalaObjetivo) > 0.0001 then
                    barra:SetScale(escalaObjetivo)
                    revisar = true
                end
            end
            local reserva = UbicarBarraCasteo(barra, miembro, revisar)
            espacio = reserva or espaciosCasteo[indice] or 0
            -- the space for the cast bar only grows while the member stays, like the one for the icons (ReservarAltura):
            -- a cast that changes the bar's measures must not make the frames move
            local previo = espaciosCasteo[indice] or 0
            if espacio < previo and not (ns.reservaSueltaHasta and GetTime() < ns.reservaSueltaHasta) then espacio = previo end
            if reserva and reserva > 0 then reservaConocida = reserva end
            if recuperarUnidad then
                local alEvento = barra:GetScript("OnEvent")
                if alEvento then
                    local canalizando = UnitChannelInfo and UnitChannelInfo(unidad)
                    alEvento(barra, canalizando and "UNIT_SPELLCAST_CHANNEL_START" or "UNIT_SPELLCAST_START", unidad)
                end
            end
        elseif barra then
            -- the member is gone (or its frame is hidden): its bar goes with it
            if barra.unit then barra.unit = nil ClearSpellBar(barra) end
            barra:Hide()
        end
        if espacio ~= (espaciosCasteo[indice] or 0) then pendingSpacing = true end
        espaciosCasteo[indice] = espacio
    end
end

local function ReservarAltura(indice, altura, inmediato)
    local contenedor = containers[indice]
    if not contenedor then return altura end
    local reserva = reservasAltura[indice]
    if inmediato or not reserva or reserva.contenedor ~= contenedor then
        reserva = { contenedor = contenedor, altura = altura, objetivo = altura }
        reservasAltura[indice] = reserva
    elseif altura >= reserva.altura then
        reserva.altura, reserva.objetivo, reserva.reducirEn = altura, altura, nil
    else
        -- A member with no icon at all (a disconnected one, for example) keeps no space for icons that are not there
        if altura <= 0 then
            reserva.altura, reserva.objetivo, reserva.reducirEn, reserva.asentar = 0, 0, nil, nil
            return 0
        end
        -- Going down is held: the frames stay where they are while buffs come and go. Only a slot that changed occupant,
        -- or an option that changes the icons, lets the space settle on its real height (once, after a short wait).
        if not (reserva.asentar and GetTime() < reserva.asentar) then return reserva.altura end
        if altura ~= reserva.objetivo then
            reserva.objetivo = altura
            reserva.reducirEn = GetTime() + DURACION_RESERVA_ALTURA
        end
        -- Las revisiones periódicas no reinician la espera.
        if reserva.reducirEn and GetTime() >= reserva.reducirEn then
            reserva.altura, reserva.reducirEn, reserva.asentar = altura, nil, nil
        end
    end
    return reserva.altura
end

-- the space of every member may settle on its real height now (an option that changes the icons was touched)
function ns.SoltarReservaAltura()
    ns.reservaSueltaHasta = GetTime() + VENTANA_ASENTAR   -- (the space for the cast bars too)
    for _, reserva in pairs(reservasAltura) do reserva.asentar = GetTime() + VENTANA_ASENTAR end
end

local function PadFor(i, inmediato)
    local c = containers[i]
    local h = (c and c.auraHeight) or 0   -- (kept while the member's frame is only being rebuilt; it is 0 when the member is gone)
    if ns.editorWoWActivo then
        -- the editor shows made up members and their auras are hidden, but the space stays as it was outside it,
        -- so the distances between the frames are the same in both (a frame with none borrows the biggest one)
        h = (c and c.auraHeightGuardada) or 0
        if h <= 0 then
            for k = 1, 4 do
                local other = containers[k]
                if other and (other.auraHeightGuardada or 0) > h then h = other.auraHeightGuardada end
            end
        end
    end
    h = ReservarAltura(i, h, inmediato)
    local espacioCasteo = espaciosCasteo[i + 1] or 0
    if h <= 0 and espacioCasteo == 0 then return 0 end
    local spacing = (PartyFrame and PartyFrame.spacing) or 10
    local gap = db.offsetY < 0 and -db.offsetY or 0
    return math.max(0, h + gap + 4.5 + espacioCasteo - spacing)
end

local function AnimarEspaciado()
    if ns.editorWoWActivo and distribucionEditor then return end
    if not next(transicionesEspaciado) then return end
    if InCombatLockdown() then
        wipe(transicionesEspaciado)
        pendingSpacing = true
        return
    end
    local ahora = GetTime()
    for indice, movimiento in pairs(transicionesEspaciado) do
        local marco = GetMember(indice)
        local valido = marco == movimiento.marco and marco:GetNumPoints() == 1
        if valido then
            local punto, relativo, puntoRelativo, x, y = marco:GetPoint(1)
            valido = punto == movimiento.punto and relativo == movimiento.relativo and puntoRelativo == movimiento.puntoRelativo
                and x == movimiento.x and not issecret(y) and type(y) == "number"
                and lastY[indice] and math.abs(y - lastY[indice]) < 0.01
        end
        if valido and marco:IsShown() then
            local progreso = math.max(0, math.min(1, (ahora - movimiento.inicio) / movimiento.duracion))
            local y = movimiento.origenY + (movimiento.destinoY - movimiento.origenY) * SuavizarProgreso(progreso)
            ML.Tag(indice, "slide")
            marco:SetPoint(movimiento.punto, movimiento.relativo, movimiento.puntoRelativo, movimiento.x, y)
            applied[indice], lastY[indice] = movimiento.baseY - y, y
            if progreso == 1 then transicionesEspaciado[indice] = nil end
        else
            transicionesEspaciado[indice] = nil
            if not valido then
                local anclaje = anclajesEspaciado[indice]
                if not marco or not anclaje or anclaje.marco ~= marco then
                    lastY[indice], applied[indice], anclajesEspaciado[indice] = nil, 0, nil
                end
            end
            pendingSpacing = true
        end
    end
    SincronizarContenedores()
    ActualizarBarrasCasteo(false)
end

local function RevisarEspaciosObjetivo()
    local espacios, nuevos = {}, {}
    local cambios = pendingSpacing or espaciadoInmediato or ns.editorWoWActivo
    for indice = 1, 4 do
        local miembro = GetMember(indice)
        local visible = miembro and miembro:IsVisible() and true or false
        -- a frame the game has hidden for a moment (it is rebuilding them) still counts while its member is there
        local presente = visible or (not ns.editorWoWActivo and miembro and UnitExists(UnitFor(indice)) and true or false)
        local espacio = presente and PadFor(indice, espaciadoInmediato or ns.editorWoWActivo) or 0
        espacios[indice] = espacio
        local anterior = distribucionEspaciado[indice]
        nuevos[indice] = visible and (not anterior or not anterior.visible or anterior.marco ~= miembro)
        if not anterior or anterior.marco ~= miembro or anterior.visible ~= visible or anterior.espacio ~= espacio then cambios = true end
        if visible and indice > 1 then
            local anclaje = anclajesEspaciado[indice]
            if not anclaje or MedidaPublica(miembro, "GetNumPoints") ~= 1 then
                cambios = true
            else
                local punto, relativo, ancla, x, y = miembro:GetPoint(1)
                if issecret(x) or type(x) ~= "number" or issecret(y) or type(y) ~= "number"
                    or anclaje.marco ~= miembro or anclaje.punto ~= punto or anclaje.relativo ~= relativo
                    or anclaje.puntoRelativo ~= ancla or anclaje.x ~= x or not lastY[indice]
                    or math.abs(y - lastY[indice]) > 0.01 then cambios = true end
            end
        end
        anterior = anterior or {}
        anterior.marco, anterior.visible, anterior.espacio = miembro, visible, espacio
        distribucionEspaciado[indice] = anterior
    end
    return espacios, cambios, nuevos
end

local function ApplySpacing(revisarGeometria, origen)
    if ML.active then ML.Count("apply:" .. (origen or "?")) end
    if ns.editorWoWActivo and distribucionEditor then return end
    ActualizarBarrasCasteo(revisarGeometria)
    if InCombatLockdown() then pendingSpacing = true return end
    local espacios, cambios, nuevos = RevisarEspaciosObjetivo()
    if not cambios then return end
    pendingSpacing = false
    if not PartyFrame then return end
    local inmediato = espaciadoInmediato or ns.editorWoWActivo
    espaciadoInmediato = false
    local cum = 0
    local ahora = GetTime()
    local desplazamientos = {}
    for i = 1, 4 do
        local m = GetMember(i)
        if m and m:IsVisible() and (i == 1 or m:GetNumPoints() == 1) then
            if i > 1 then
                local p, rel, rp, x, y = m:GetPoint(1)
                if p and not issecret(x) and type(x) == "number" and not issecret(y) and type(y) == "number" then
                    local movimiento = transicionesEspaciado[i]
                    local anclaje = anclajesEspaciado[i]
                    local mismoAnclaje = anclaje and anclaje.marco == m and anclaje.punto == p
                        and anclaje.relativo == rel and anclaje.puntoRelativo == rp and anclaje.x == x
                    local base, restaurarY
                    if mismoAnclaje and lastY[i] and math.abs(y - lastY[i]) < 0.01 then
                        base = y + (applied[i] or 0)
                    else
                        base = y
                        if mismoAnclaje then
                            restaurarY = lastY[i]
                            if movimiento then
                                -- the game rewrote the frame in the middle of a slide: the slide goes on from where it was
                                -- (a new one of a full second would make the frame look placed again and again)
                                local progreso = math.max(0, math.min(1, (ahora - movimiento.inicio) / movimiento.duracion))
                                restaurarY = movimiento.origenY + (movimiento.destinoY - movimiento.origenY) * SuavizarProgreso(progreso)
                                movimiento.baseY = base
                            end
                        end
                        applied[i] = 0
                        if not (mismoAnclaje and movimiento) then
                            transicionesEspaciado[i], movimiento = nil, nil
                        end
                    end
                    local escala = MedidaPublica(m, "GetEffectiveScale") or 1
                    local referencia = rel
                    local desplazamientoRelativo = 0
                    for _ = 1, 16 do
                        if not referencia then break end
                        if desplazamientos[referencia] then desplazamientoRelativo = desplazamientos[referencia] / escala break end
                        referencia = referencia.GetParent and referencia:GetParent()
                    end
                    -- Un anclaje al jugador anterior ya hereda su desplazamiento.
                    local destino = base - cum + desplazamientoRelativo
                    desplazamientos[m] = cum * escala
                    -- Recuperar la posición ya visible si el juego volvió a compactar el mismo marco.
                    if restaurarY and not inmediato then
                        ML.Tag(i, "apply-restore")
                        m:SetPoint(p, rel, rp, x, restaurarY)
                        y = restaurarY
                    end
                    if inmediato or nuevos[i] or not anclaje or anclaje.marco ~= m then
                        -- (a frame this addon never placed goes to its place at once, it has no previous place to slide from)
                        ML.Tag(i, "apply-instant")
                        m:SetPoint(p, rel, rp, x, destino)
                        y = destino
                        transicionesEspaciado[i] = nil
                    elseif math.abs(destino - y) > 0.01 then
                        if not movimiento or math.abs(movimiento.destinoY - destino) > 0.01 then
                            local duracion = movimiento and math.max(0.001, movimiento.inicio + movimiento.duracion - ahora)
                                or DURACION_TRANSICION_ESPACIADO
                            transicionesEspaciado[i] = { marco = m, punto = p, relativo = rel, puntoRelativo = rp,
                                x = x, origenY = y, destinoY = destino, baseY = base, inicio = ahora, duracion = duracion }
                            if ML.active then
                                ML.Count("slide-start")
                                ML.Note(("slot%d slide start %.1f -> %.1f over %.2fs (pad %.1f, cum %.1f)"):format(i, y, destino, duracion, espacios[i], cum))
                            end
                        end
                    else
                        transicionesEspaciado[i] = nil
                    end
                    applied[i], lastY[i] = base - y, y
                    anclajesEspaciado[i] = { marco = m, punto = p, relativo = rel, puntoRelativo = rp, x = x }
                end
            end
            cum = cum + espacios[i]
        else
            if m and (m:IsVisible() or (not ns.editorWoWActivo and UnitExists(UnitFor(i)))) then
                -- the game is rebuilding this frame (hidden, or its anchors in between): the frames under it keep counting its space
                cum = cum + espacios[i]
            else
                reservasAltura[i] = nil
            end
            transicionesEspaciado[i] = nil
            -- Un marco oculto puede volver con el mismo anclaje: conservar su corrección evita duplicarla.
            if not m or not anclajesEspaciado[i] or anclajesEspaciado[i].marco ~= m then
                applied[i], lastY[i], anclajesEspaciado[i] = 0, nil, nil
            end
        end
    end
    ActualizarBarrasCasteo(false)
end

local function GuardarDistribucionEditor()
    local vista = {}
    for indice = 1, 4 do
        local miembro = GetMember(indice)
        if miembro and miembro:IsShown() and miembro:GetNumPoints() == 1 then
            local punto, relativo, puntoRelativo, x, y = miembro:GetPoint(1)
            if punto and not issecret(x) and not issecret(y) and type(x) == "number" and type(y) == "number" then
                vista[indice] = { marco = miembro, punto = punto, relativo = relativo,
                    puntoRelativo = puntoRelativo, x = x, y = y }
            end
        end
    end
    distribucionEditor = next(vista) and vista or nil
end

local function RestaurarDistribucionEditor()
    if not ns.editorWoWActivo or not distribucionEditor then return false end
    if InCombatLockdown() then pendingSpacing = true return true end
    for indice, posicion in pairs(distribucionEditor) do
        local miembro = GetMember(indice)
        if miembro == posicion.marco and miembro:IsShown() then
            local punto, relativo, puntoRelativo, x, y = miembro:GetPoint(1)
            if miembro:GetNumPoints() ~= 1 or punto ~= posicion.punto or relativo ~= posicion.relativo
                or puntoRelativo ~= posicion.puntoRelativo or issecret(x) or issecret(y)
                or type(x) ~= "number" or type(y) ~= "number"
                or math.abs(x - posicion.x) > 0.01 or math.abs(y - posicion.y) > 0.01 then
                miembro:ClearAllPoints()
                miembro:SetPoint(posicion.punto, posicion.relativo, posicion.puntoRelativo, posicion.x, posicion.y)
            end
            local barra = db.castbars ~= false and castBars[indice]
            local geometria = barra and geometriasCasteo[barra]
            if geometria then
                AnclarCasteoPantalla(barra, miembro, miembro.Name or ArtRef(miembro), geometria.salienteInferior)
            end
        end
    end
    SincronizarContenedores()
    return true
end

local function Hide(list, from)
    for k = from, #list do
        Motion.Stop(list[k])
        list[k]:Hide()
    end
end

-- Buffs that are never class buffs: profession tracking and mounts.
local BLOCKED_SPELLS = {
    [2580] = true,  -- Find Minerals
    [2383] = true,  -- Find Herbs
    [43308] = true, -- Find Fish
    [2481] = true,  -- Find Treasure
    [1494] = true,  -- Track Beasts
    [5225] = true,  -- Track Humanoids (Druid)
    [19878] = true, -- Track Demons
    [19879] = true, -- Track Dragonkin
    [19880] = true, -- Track Elementals
    [19882] = true, -- Track Giants
    [19883] = true, -- Track Humanoids
    [19884] = true, -- Track Undead
    [19885] = true, -- Track Hidden
    [5500] = true,  -- Sense Demons
    [5502] = true,  -- Sense Undead
}

-- Eating / drinking buffs: matched by spell id and by (lowercase) name in the
-- languages the addon ships with, since the ids vary a lot between ranks/items.
local FOOD_SPELLS = {
    [433] = true, [434] = true, [435] = true, [1127] = true, [1129] = true, [1131] = true, -- Food
    [430] = true, [431] = true, [432] = true, [1133] = true, [1135] = true, [1137] = true, -- Drink
    [10250] = true, [22734] = true, [25690] = true, [25691] = true, [25692] = true,
}
local FOOD_NAMES = {}
for _, n in ipairs({
    "food", "drink", "eating", "drinking", "food & drink", "refreshment", "conjured food", "conjured drink",
    "comida", "bebida", "comer", "beber", "comiendo", "bebiendo", "comida y bebida", "refrigerio",
}) do FOOD_NAMES[n] = true end
local FOOD_ICON = 133950 -- InterfaceIconsINV_Misc_Fork&Knife

local function IsFood(d)
    local sid = d.spellId
    if sid ~= nil and not issecret(sid) and FOOD_SPELLS[sid] then return true end
    local name = d.name
    if type(name) == "string" and not issecret(name) and FOOD_NAMES[name:lower()] then return true end
    local icon = d.icon
    if icon ~= nil and not issecret(icon) and icon == FOOD_ICON then return true end
    return false
end

-- Global buffs (Well Fed, Rested, city and world buffs), matched ONLY by name
-- (lowercase, enUS/esES/esMX). Never by caster: class buffs must never be hidden.
local GLOBAL_NAMES = {}
for _, n in ipairs({
    "well fed", "rested", "might of stormwind", "fortitude of ironforge", "strength of orgrimmar",
    "spirit of zandalar", "rallying cry of the dragonslayer", "warchief's blessing", "songflower serenade",
    "dire maul tribute", "slip'kik's savvy", "mol'dar's moxie", "fengus' ferocity", "sayge's dark fortune",
    "bien alimentado", "bien descansado", "poderío de ventormenta", "fortaleza de forjaz",
    "fuerza de orgrimmar", "espíritu de zandalar", "grito de guerra del cazadragones",
    "bendición del jefe de guerra", "serenata de flor de canto", "beneficio de campamento",
}) do GLOBAL_NAMES[n] = true end

local function ReadableName(d)
    local name = d.name
    if type(name) == "string" and not issecret(name) then return name end
    local sid = d.spellId
    if sid ~= nil and not issecret(sid) and C_Spell and C_Spell.GetSpellName then
        local ok, n = pcall(C_Spell.GetSpellName, sid)
        if ok and type(n) == "string" and not issecret(n) then return n end
    end
    return nil
end

-- Camp-related buffs, matched by a piece of the name ("Beneficio de campamento",
-- campfire / cozy fire...).
local GLOBAL_PARTS = { "campamento", "campfire", "cozy fire", "fogata", "fuego acogedor", "camp bonus", "camp benefit",
    "hoguera", "llamas violetas", "violet flame", "purple flame" }

local function IsGlobalBuff(d)
    local name = ReadableName(d)
    if not name then return false end
    local lower = name:lower()
    if GLOBAL_NAMES[lower] then return true end
    for _, part in ipairs(GLOBAL_PARTS) do
        if lower:find(part, 1, true) then return true end
    end
    return false
end

-- Consumable buffs: elixirs, flasks, potions, stat scrolls, booze. There is no flag for
-- them in the aura data, so they are recognised by name (enUS/esES/esMX): a piece of
-- the name, or the exact name of the stat scroll auras ("Agility", "Intellect"...).
local CONSUMABLE_PARTS = {
    "elixir", "flask", "potion", "scroll", "grog", "stout", "rumsey", "dark iron ale", "brew", "ale ",
    "frasco", "poción", "pocion", "pergamino", "cerveza", "cervezota", "ron ",
}
local CONSUMABLE_NAMES = {}
for _, n in ipairs({
    "agility", "intellect", "spirit", "stamina", "strength", "protection", "armor",
    "agilidad", "intelecto", "espíritu", "aguante", "fuerza", "protección", "armadura",
}) do CONSUMABLE_NAMES[n] = true end

local function IsConsumable(d)
    local name = ReadableName(d)
    if not name then return false end
    local lower = name:lower()
    if CONSUMABLE_NAMES[lower] then return true end
    for _, part in ipairs(CONSUMABLE_PARTS) do
        if lower:find(part, 1, true) then return true end
    end
    return false
end

-- Banned debuffs: never shown, never counted, never make the alert sound.
-- "Descanso mejorado" (enhanced rest) is flagged as a debuff but is not one.
local BANNED_DEBUFF_PARTS = { "descanso mejorado", "enhanced rest", "improved rest", "rest bonus", "rested bonus" }

local function IsBannedDebuff(d)
    local name = ReadableName(d)
    if not name then return false end
    local lower = name:lower()
    for _, part in ipairs(BANNED_DEBUFF_PARTS) do
        if lower:find(part, 1, true) then return true end
    end
    return false
end

local function WithoutBanned(list)
    local out = {}
    for _, d in ipairs(list) do
        if not IsBannedDebuff(d) then out[#out + 1] = d end
    end
    return out
end

-- What the character being played can actually dispel, from the dispel spells it knows
-- (by spell id, so it works in any language). A class that cannot dispel (or has not
-- learned the spell yet) gets an empty set: then no debuff counts as "mine".
local DISPEL_SPELLS = {
    Magic   = { 527, 988, 4987, 32375, 77130, 88423, 115450 },   -- Dispel Magic, Cleanse, Mass Dispel, Purify Spirit, Nature's Cure, Detox
    Curse   = { 475, 2782, 51886, 77130, 88423 },                -- Remove (Lesser) Curse, Cleanse Spirit...
    Poison  = { 8946, 2893, 526, 1152, 4987, 88423, 115450 },    -- Cure/Abolish Poison, Purify, Cleanse...
    Disease = { 528, 552, 2870, 1152, 4987, 77130, 115450 },     -- Cure/Abolish Disease, Purify, Cleanse...
}
local myDispels, dispelsDirty = {}, true

local function KnowsSpell(id)
    if C_SpellBook and C_SpellBook.IsSpellKnown then return C_SpellBook.IsSpellKnown(id) end
    if IsPlayerSpell then return IsPlayerSpell(id) end
    if IsSpellKnown then return IsSpellKnown(id) end
    return false
end

local function MyDispelTypes()
    if dispelsDirty then
        dispelsDirty = false
        wipe(myDispels)
        for dispelType, ids in pairs(DISPEL_SPELLS) do
            for _, id in ipairs(ids) do
                local ok, known = pcall(KnowsSpell, id)
                if ok and known then
                    myDispels[dispelType] = true
                    break
                end
            end
        end
    end
    return myDispels
end

-- Can this character remove this debuff? By its type when the type is readable;
-- when it is hidden, the engine's own "dispellable by me" flag is the only clue.
local function CanDispelAura(d, engineSet)
    local types = MyDispelTypes()
    if next(types) == nil then return false end
    local dn = d.dispelName
    if dn ~= nil and not issecret(dn) and dn ~= "" then return types[dn] == true end
    return engineSet ~= nil and engineSet[d.auraInstanceID] == true
end

local function IsMountSpell(spellId)
    if C_MountJournal and C_MountJournal.GetMountFromSpell then
        local ok, id = pcall(C_MountJournal.GetMountFromSpell, spellId)
        return ok and type(id) == "number" and id > 0
    end
    return false
end

-- Class buffs are never hidden, except when "only my class" is on. Always removed:
-- tracking, mounts, eating/drinking; and global buffs if that option is on.
-- "Only buffs my class can give": the buff must be one of MY spells (any rank), no
-- matter who cast it. E.g. as a mage: Arcane Intellect; as a paladin: the blessings.
-- Camp/food/city buffs are not in my spellbook, so they never match. The spellbook is
-- scanned lazily and again whenever the game says spells changed.
local mySpellNames, mySpellIDs = {}, {}
local spellsDirty = true

local function AddSpell(id, name)
    if id and id > 0 then
        mySpellIDs[id] = true
        if not name and C_Spell and C_Spell.GetSpellName then
            local ok, n = pcall(C_Spell.GetSpellName, id)
            if ok then name = n end
        end
    end
    if type(name) == "string" and name ~= "" then mySpellNames[name:lower()] = true end
end

local function ScanSpellbook()
    spellsDirty = false
    wipe(mySpellNames)
    wipe(mySpellIDs)
    pcall(function()
        if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines and C_SpellBook.GetSpellBookItemInfo then
            local bank = (Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
            local future = Enum.SpellBookItemType and Enum.SpellBookItemType.FutureSpell
            for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
                local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
                if info then
                    local first, count = info.itemIndexOffset or 0, info.numSpellBookItems or 0
                    for idx = first + 1, first + count do
                        local item = C_SpellBook.GetSpellBookItemInfo(idx, bank)
                        if item and (future == nil or item.itemType ~= future) then
                            AddSpell(item.spellID, item.name)
                            AddSpell(item.actionID)
                        end
                    end
                end
            end
        elseif GetNumSpellTabs and GetSpellBookItemName then
            for tab = 1, GetNumSpellTabs() do
                local _, _, offset, num = GetSpellTabInfo(tab)
                for idx = (offset or 0) + 1, (offset or 0) + (num or 0) do
                    local name = GetSpellBookItemName(idx, "spell")
                    AddSpell(nil, name)
                end
            end
        end
    end)
end

local function CastableByMe(d, mineSet)
    if spellsDirty then ScanSpellbook() end
    if next(mySpellNames) == nil and next(mySpellIDs) == nil then
        -- the spellbook could not be read: fall back to "cast by me"
        return mineSet ~= nil and mineSet[d.auraInstanceID] == true
    end
    local sid = d.spellId
    local readableSid = sid ~= nil and not issecret(sid)
    if readableSid and mySpellIDs[sid] then return true end
    local name = ReadableName(d)
    if name then return mySpellNames[name:lower()] == true end
    if readableSid then return false end
    -- neither name nor spell readable: the engine's own "cast by me" is all we have
    return mineSet ~= nil and mineSet[d.auraInstanceID] == true
end
function ns.SpellsChanged() spellsDirty = true dispelsDirty = true end

-- mineSet: auraInstanceIDs of the buffs I cast (engine filter HELPFUL|PLAYER, secret-safe)
local function AcceptBuff(unit, d, mineSet)
    if IsFood(d) then return false end
    local sid = d.spellId
    if sid ~= nil and not issecret(sid) then
        if BLOCKED_SPELLS[sid] or IsMountSpell(sid) then return false end
    end
    if db.hideGlobal and IsGlobalBuff(d) then return false end
    if IsConsumable(d) then return db.showConsumables == true end
    if db.mineOnly then
        if d.fake then return mineSet ~= nil and mineSet[d.auraInstanceID] == true end
        return CastableByMe(d, mineSet)
    end
    return true
end

-- Set of auraInstanceIDs of the buffs I cast on a unit (nil if not needed/readable)
local MyBuffSet
local function MyBuffSetFor(unit)
    if not db.mineOnly then return nil end
    return MyBuffSet(unit)
end

-- Reads the auras of a unit with a filter. Addon code is always tainted, and
-- GetAuraDataByIndex errors for tainted callers while the aura data is secret,
-- so every read is protected: first by index, then by auraInstanceID. Returns
-- nil when neither works (the caller keeps what is on screen).
local function EnumAuras(unit, filter)
    local list = {}
    local ok = pcall(function()
        for idx = 1, 40 do
            local d = C_UnitAuras.GetAuraDataByIndex(unit, idx, filter)
            if not d then break end
            list[#list + 1] = d
        end
    end)
    if ok then return list end
    list = {}
    if C_UnitAuras.GetUnitAuraInstanceIDs and C_UnitAuras.GetAuraDataByAuraInstanceID then
        ok = pcall(function()
            local ids = C_UnitAuras.GetUnitAuraInstanceIDs(unit, filter) or {}
            for _, id in ipairs(ids) do
                local d = C_UnitAuras.GetAuraDataByAuraInstanceID(unit, id)
                if d then list[#list + 1] = d end
            end
        end)
        if ok then return list end
    end
    return nil
end

-- Alert sound. The game has no per-sound volume, so the alert plays on the Dialog
-- channel (NPC voices) and that channel's volume is set to the chosen level just
-- for the moment the sound plays, then restored. The original value is also kept
-- in the saved variables so a crash or logout in that window cannot leave it changed.
-- Alert sounds to choose from: SOUNDKIT name (when the client has it) and a numeric id.
-- The names shown in the options are L.SND_<number>.
local ALERT_SOUNDS = {
    -- Voice files, played by FileDataID. Zug zug is always the first option.
    { "ZUGZUG", 557827, "file" },       -- "Zug zug" (the one Questie offers; OrcMaleShadyNPCGreeting05)
    { "PEON_DONE", 558132, "file" },    -- "Job's done!"
    { "PEON_READY", 558137, "file" },   -- "Ready!"
    { "PEON_YES", 558147, "file" },     -- "Yes?"
}
ns.ALERT_COUNT = #ALERT_SOUNDS
-- Returns the id and whether it is a FileDataID (PlaySoundFile) or a SoundKit (PlaySound)
local function AlertSoundID(choice)
    local entry = ALERT_SOUNDS[choice or db.soundChoice or 1] or ALERT_SOUNDS[1]
    if entry[3] == "file" then return entry[2], true end
    return (SOUNDKIT and SOUNDKIT[entry[1]]) or entry[2], false
end

local function PlayAlertSound(channel, choice)
    local id, isFile = AlertSoundID(choice)
    local _, handle
    if isFile then _, handle = PlaySoundFile(id, channel) else _, handle = PlaySound(id, channel) end
    return handle
end
local volumeToken = 0
local alertHandle
local lastAlert = 0

local function RestoreVolume()
    if db and db.dialogVolumeBackup ~= nil then
        pcall(SetCVar, "Sound_DialogVolume", db.dialogVolumeBackup)
        db.dialogVolumeBackup = nil
    end
end

local function PlayAlert(force, choice)
    if not db then return end
    local now = GetTime()
    if not force and now - lastAlert < 1 then return end
    lastAlert = now
    if ns.tipDebug or ns.testMode then
        print("|cff33ff99VPB sound|r", ("%.2f"):format(now), "alert", "choice=" .. tostring(choice or db.soundChoice),
            "volume=" .. tostring(db.soundVolume), "force=" .. tostring(force and true or false))
    end
    local dialogOn = GetCVar("Sound_EnableDialog") ~= "0"
    if dialogOn then
        local level = math.max(0, math.min(100, db.soundVolume or 80)) / 100
        if db.dialogVolumeBackup == nil then db.dialogVolumeBackup = tonumber(GetCVar("Sound_DialogVolume")) or 1 end
        pcall(SetCVar, "Sound_DialogVolume", level)
        alertHandle = PlayAlertSound("Dialog", choice)
        volumeToken = volumeToken + 1
        local token = volumeToken
        C_Timer.After(2, function() if token == volumeToken then RestoreVolume() end end)
    else
        alertHandle = PlayAlertSound("SFX", choice)   -- Dialog is off: plays at the normal effects volume
    end
end
ns.PlayAlert = PlayAlert

-- Preview: plays the alert the way it will sound (repeating) until stopped.
local previewTicker
local previewListeners = {}   -- the play/pause buttons (options panel, VPBUI window), to flip their icon
ns.previewListeners = previewListeners
local function StopPreview()
    if previewTicker then
        previewTicker:Cancel()
        previewTicker = nil
    end
    if alertHandle then
        StopSound(alertHandle)
        alertHandle = nil
    end
    for _, fn in pairs(previewListeners) do fn(false) end
end
local function StartPreview()
    StopPreview()
    PlayAlert(true)
    previewTicker = C_Timer.NewTicker(math.max(1, db.soundInterval or 2), function() PlayAlert(true) end)
    for _, fn in pairs(previewListeners) do fn(true) end
end
local function TogglePreview()
    if previewTicker then StopPreview() else StartPreview() end
end
ns.StopPreview = StopPreview
ns.TogglePreview = TogglePreview
ns.RestoreVolume = RestoreVolume

-- Per party member: how many debuffs I can dispel they have right now. While any
-- member has one, the alert repeats every db.soundInterval seconds (see the driver).
local dispelCount = {}

-- Test mode: fake auras, so every option can be tried on a member with no buffs.
-- Runtime only (ns.testMode is never saved).
-- The simulated auras are REAL spells (name, icon and tooltip come from the game),
-- so the tooltips can be checked too. If a spell id is unknown to this client, an
-- icon-only placeholder is used instead.
local TEST_BUFF_SPELLS = {
    1243,  -- Power Word: Fortitude
    1126,  -- Mark of the Wild
    1459,  -- Arcane Intellect
    19740, -- Blessing of Might
    19742, -- Blessing of Wisdom
    20217, -- Blessing of Kings
    467,   -- Thorns
    139,   -- Renew
    17,    -- Power Word: Shield
    774,   -- Rejuvenation
    14752, -- Divine Spirit
    976,   -- Shadow Protection
    6673,  -- Battle Shout
    168,   -- Frost Armor
    588,   -- Inner Fire
}
local TEST_BUFF_FALLBACK = {
    "Interface/Icons/Spell_Holy_WordFortitude", "Interface/Icons/Spell_Nature_Regeneration",
    "Interface/Icons/Spell_Holy_MagicalSentry", "Interface/Icons/Spell_Holy_PowerWordShield",
}
local TEST_DEBUFF_SPELLS = {
    { "Magic",   122,  "Interface/Icons/Spell_Frost_FrostNova" },        -- Frost Nova
    { "Curse",   980,  "Interface/Icons/Spell_Shadow_CurseOfSargeras" }, -- Curse of Agony
    { "Poison",  3409, "Interface/Icons/Ability_PoisonSting" },          -- Crippling Poison
    { "Disease", 3439, "Interface/Icons/Spell_Shadow_CallofBone" },      -- Wandering Plague
}
-- Camp buffs that must vanish when the filters are on (named in the client language)
local ES = GetLocale() == "esES" or GetLocale() == "esMX"
local TEST_FILTERED = {
    { ES and "Bien alimentado" or "Well Fed", "Interface/Icons/INV_Misc_Food_15" },
    { ES and "Bien descansado" or "Rested", "Interface/Icons/Spell_Nature_Sleep" },
    { ES and "Comida" or "Food", "Interface/Icons/INV_Misc_Fork&Knife" },
}

-- Consumable buffs (real spells): shown only with "Consumables" on
local TEST_CONSUMABLES = {
    { 17538, "Elixir of the Mongoose", "Interface/Icons/INV_Potion_32" },
    { 17628, "Flask of Supreme Power", "Interface/Icons/INV_Potion_41" },
}

local function SpellData(sid)
    local name, icon
    if C_Spell then
        if C_Spell.GetSpellName then local ok, n = pcall(C_Spell.GetSpellName, sid) if ok then name = n end end
        if C_Spell.GetSpellTexture then local ok, t = pcall(C_Spell.GetSpellTexture, sid) if ok then icon = t end end
    end
    if type(name) == "string" and name ~= "" and icon then return name, icon end
end

local function TestData()
    local now = GetTime()
    local helpful, harmful, mineOrder, myBuffs = {}, {}, {}, {}
    local id = 0
    for k = 1, db.testBuffs do
        id = id - 1
        local sid = TEST_BUFF_SPELLS[(k - 1) % #TEST_BUFF_SPELLS + 1]
        local name, icon = SpellData(sid)
        local d = { fake = true, auraInstanceID = id, realSpell = name ~= nil,
            icon = icon or TEST_BUFF_FALLBACK[(k - 1) % #TEST_BUFF_FALLBACK + 1],
            name = name or ("Test buff " .. k), spellId = name and sid or (900000 + k),
            applications = (k % 5 == 0) and 3 or 1, duration = (k % 4 == 0) and 0 or 600, expirationTime = now + 300 + k * 20 }
        helpful[#helpful + 1] = d
        if k % 2 == 1 then myBuffs[id] = true end   -- odd ones count as "my class can give it"
    end
    for _, f in ipairs(TEST_FILTERED) do
        id = id - 1
        helpful[#helpful + 1] = { fake = true, auraInstanceID = id, icon = f[2], name = f[1], spellId = 910000,
            applications = 1, duration = 0, expirationTime = 0 }
    end
    for _, c in ipairs(TEST_CONSUMABLES) do
        id = id - 1
        local name, icon = SpellData(c[1])
        helpful[#helpful + 1] = { fake = true, auraInstanceID = id, realSpell = name ~= nil,
            icon = icon or c[3], name = name or c[2], spellId = name and c[1] or 930000,
            applications = 1, duration = 3600, expirationTime = now + 3000 }
    end
    for k = 1, db.testDebuffs do
        id = id - 1
        local t = TEST_DEBUFF_SPELLS[(k - 1) % #TEST_DEBUFF_SPELLS + 1]
        local name, icon = SpellData(t[2])
        local d = { fake = true, auraInstanceID = id, realSpell = name ~= nil, icon = icon or t[3],
            name = name or ("Test debuff " .. k), spellId = name and t[2] or (920000 + k),
            dispelName = t[1], applications = (k % 3 == 0) and 2 or 1, duration = 30, expirationTime = now + 10 + k * 5 }
        harmful[#harmful + 1] = d
        if k % 2 == 1 then mineOrder[#mineOrder + 1] = d end  -- odd ones are "dispellable by me"
    end
    if db.dispel == "mine" then harmful = {} end
    return mineOrder, harmful, helpful, myBuffs
end

MyBuffSet = function(unit)
    local list = EnumAuras(unit, FILTER_MY_BUFFS)
    if not list then return nil end
    local set = {}
    for _, d in ipairs(list) do set[d.auraInstanceID] = true end
    return set
end

-- Icons follow their auras. An icon that already shows an aura keeps it and slides to the aura's new place, the free
-- ones take the new auras (and fade in), and the pool stays in the order of display (shown icons first). The order is
-- stable: the auras already shown keep the order they have and the new ones go at the end, in the game's order.
--   items: the auras to show, each { d = aura data, ... }   place(n): x, y of the n-th one   show(b, item)
local function ArrangeIcons(c, key, items, place, show)
    local pool = c[key]
    local byAura, poolIndex = {}, {}
    for k = 1, #pool do
        local b = pool[k]
        poolIndex[b] = k
        if b:IsShown() and b.auraID ~= nil then byAura[b.auraID] = b end
    end
    local claimed, kept, fresh = {}, {}, {}
    for _, item in ipairs(items) do
        local id = item.d.auraInstanceID
        local b = id ~= nil and byAura[id]
        if b and not claimed[b] then
            claimed[b] = true
            item.icon = b
            kept[#kept + 1] = item
        else
            fresh[#fresh + 1] = item
        end
    end
    if ML.active and #fresh > 0 then
        local ids = {}
        for _, item in ipairs(fresh) do ids[#ids + 1] = tostring(item.d.auraInstanceID) end
        ML.Note(("icons %s of %s: %d kept, %d new [%s]"):format(key, tostring(c.unidadActual), #kept, #fresh, table.concat(ids, ",")))
    end
    table.sort(kept, function(x, y) return poolIndex[x.icon] < poolIndex[y.icon] end)
    local free = {}
    for k = 1, #pool do
        if not claimed[pool[k]] then free[#free + 1] = pool[k] end
    end
    local nextFree = 1
    local ordered = {}
    local n = 0
    -- the auras shown a moment ago (the game rebuilt the frames and everything was set up again) do not fade in again
    local recent = c.vpbRecent
    if not recent then
        recent = {}
        c.vpbRecent = recent
    end
    local now = GetTime()
    for id, when in pairs(recent) do
        if now - when > 10 then recent[id] = nil end
    end
    for _, item in ipairs(kept) do
        n = n + 1
        local b = item.icon
        local x, y = place(n)
        Motion.PlaceTopLeft(b, c, x, y, true)
        ordered[n] = b
        show(b, item)
    end
    for _, item in ipairs(fresh) do
        n = n + 1
        local b = free[nextFree]
        nextFree = nextFree + 1
        if not b then b = NewIcon(c) end
        Motion.Stop(b)
        local x, y = place(n)
        Motion.PlaceTopLeft(b, c, x, y)
        local id = item.d.auraInstanceID
        if id ~= nil and recent[id] and now - recent[id] < 3 then
            if ML.active then ML.Note(("icon %s of %s is back without a fade (seen %.1fs ago)"):format(tostring(id), tostring(c.unidadActual), now - recent[id])) end
        else
            if ML.active then b.vpbLabel = ("icon %s of %s"):format(tostring(id), tostring(c.unidadActual)) end
            Motion.FadeIn(b)
        end
        ordered[n] = b
        show(b, item)
    end
    for _, item in ipairs(items) do
        local id = item.d.auraInstanceID
        if id ~= nil then recent[id] = now end
    end
    for k = nextFree, #free do ordered[#ordered + 1] = free[k] end
    c[key] = ordered
end

local function Update(i)
    local c = GetContainer(i)
    if not c then return end
    -- Edit Mode shows made up members: no buffs or cast bars on them (only the placement samples stay)
    if ns.editorWoWActivo then
        c:Hide()
        if castBars[i] and not ns.modoColocacion then castBars[i]:Hide() end
        return
    end
    local member = GetMember(i)
    local unit = UnitFor(i)
    if not member or not member:IsVisible() or (not ns.testMode and not UnitExists(unit)) then
        c:Hide()
        -- the space is forgotten only when the member is gone, not while the game rebuilds the member's frame
        if not member or (not ns.testMode and not UnitExists(unit)) then
            c.auraHeight = 0
            reservasAltura[i] = nil
        end
        dispelCount[i] = 0
        pendingSpacing = true
        return
    end
    local identificador
    if UnitGUID then
        local correcto, valor = pcall(UnitGUID, unit)
        if correcto and not issecret(valor) and type(valor) == "string" then identificador = valor end
    end
    if c.unidadActual and (c.unidadActual ~= unit or (identificador and c.identificadorActual and identificador ~= c.identificadorActual)) then
        if ML.active then
            ML.Note(("slot%d changes occupant: %s / %s -> %s / %s"):format(i, tostring(c.unidadActual), tostring(c.identificadorActual), tostring(unit), tostring(identificador)))
        end
        Hide(c.buffs, 1)
        Hide(c.debuffs, 1)
        dispelCount[i] = 0
        -- the space reserved for the old occupant's icons stays until the new one's auras are known, so the frames
        -- under it do not shrink and grow back; then it settles on the new occupant's height, once
        if reservasAltura[i] then reservasAltura[i].asentar = GetTime() + VENTANA_ASENTAR end
        pendingSpacing = true
    end
    if c.unidadActual ~= unit then c.identificadorActual = nil end
    c.unidadActual = unit
    c.identificadorActual = identificador or c.identificadorActual
    if not PlaceContainer(c, member, i) then c:Hide() dispelCount[i] = 0 return end
    c:Show()
    -- If the game cannot give the auras yet (it is still remapping the units after a roster change),
    -- try again on the next ticks instead of leaving the icons and their reserved space gone.
    local function TryAgain()
        c.primerIntento = c.primerIntento or GetTime()
        if GetTime() - c.primerIntento < 10 then dirty[i] = true end
    end

    local bsize = db.buffSize
    local dsize = bsize   -- debuff icons are the same size as buff icons
    local width = BlockWidth(member, c)
    local dPerRow = math.max(1, math.floor((width + 1) / (dsize + 1)))
    local bPerRow = math.max(1, math.floor((width + 1) / (bsize + 1)))

    -- Read everything first; if the client refuses (secret auras), keep what is shown
    local mineOrder, harmful, helpful, myBuffs
    local engineSet = {}
    local idxOf = {}   -- position of each harmful aura in the game's list (for its tooltip)
    if ns.testMode then
        mineOrder, harmful, helpful, myBuffs = TestData()
        for _, d in ipairs(mineOrder) do engineSet[d.auraInstanceID] = true end
    else
        local engineMine = EnumAuras(unit, FILTER_MINE)
        harmful = EnumAuras(unit, FILTER_HARMFUL)
        helpful = EnumAuras(unit, FILTER_HELPFUL)
        myBuffs = MyBuffSetFor(unit)
        if not (engineMine and harmful) then TryAgain() return end
        for _, d in ipairs(engineMine) do engineSet[d.auraInstanceID] = true end
        for k, d in ipairs(harmful) do idxOf[d] = k end
    end
    if not (harmful and helpful) or (db.mineOnly and not myBuffs) then TryAgain() return end
    c.primerIntento = nil
    harmful = WithoutBanned(harmful)   -- banned debuffs never count, show or make noise
    if not ns.testMode then
        -- "mine" = what THIS character can really remove (class/spells), not just what the
        -- engine flags: a class that cannot dispel gets nothing here
        mineOrder = {}
        for _, d in ipairs(harmful) do
            if CanDispelAura(d, engineSet) then mineOrder[#mineOrder + 1] = d end
        end
    else
        mineOrder = WithoutBanned(mineOrder)
    end
    dispelCount[i] = #mineOrder   -- also in test mode, so the sound can be tried there
    local mine = {}
    for _, d in ipairs(mineOrder) do mine[d.auraInstanceID] = true end

    -- Dispellable debuffs (first rows)
    local debuffItems = {}
    local function AddDebuff(d, dispelName, index, filter)
        if #debuffItems >= db.maxDebuffs then return end
        debuffItems[#debuffItems + 1] = { d = d, dispelName = dispelName, index = index, filter = filter }
    end
    if db.dispel == "mine" then
        for _, d in ipairs(mineOrder) do AddDebuff(d, d.dispelName, idxOf[d], FILTER_HARMFUL) end
    else
        for _, d in ipairs(harmful) do
            local dn = d.dispelName
            if (dn ~= nil and not issecret(dn) and dn ~= "") or engineSet[d.auraInstanceID] then
                AddDebuff(d, dn, idxOf[d], FILTER_HARMFUL)
            end
        end
    end
    -- in combat the frames cannot move, so the icons keep to the room already reserved for them
    local roomLeft
    if InCombatLockdown() and reservasAltura[i] then roomLeft = reservasAltura[i].altura end
    if roomLeft then
        local fit = math.floor(roomLeft / (dsize + 1)) * dPerRow
        for k = #debuffItems, fit + 1, -1 do debuffItems[k] = nil end
    end
    local nd = #debuffItems
    ArrangeIcons(c, "debuffs", debuffItems, function(n)
        return ((n - 1) % dPerRow) * (dsize + 1), -math.floor((n - 1) / dPerRow) * (dsize + 1)
    end, function(b, item) ShowAura(b, unit, item.d, true, dsize, item.dispelName, item.index, item.filter) end)
    Hide(c.debuffs, nd + 1)
    local debuffRows = math.ceil(nd / dPerRow)
    local rowY = -debuffRows * (dsize + 1)

    -- Buffs (every helpful aura), wrapped in rows below the debuffs
    local buffItems = {}
    for k, d in ipairs(helpful) do
        if #buffItems >= db.maxBuffs then break end
        if AcceptBuff(unit, d, myBuffs) then buffItems[#buffItems + 1] = { d = d, index = k } end
    end
    if roomLeft then
        local fit = math.floor(math.max(0, roomLeft - debuffRows * (dsize + 1)) / (bsize + 1)) * bPerRow
        for k = #buffItems, fit + 1, -1 do buffItems[k] = nil end
    end
    local nb = #buffItems
    ArrangeIcons(c, "buffs", buffItems, function(n)
        return ((n - 1) % bPerRow) * (bsize + 1), rowY - math.floor((n - 1) / bPerRow) * (bsize + 1)
    end, function(b, item) ShowAura(b, unit, item.d, false, bsize, nil, item.index, FILTER_HELPFUL) end)
    Hide(c.buffs, nb + 1)

    local newHeight = debuffRows * (dsize + 1) + math.ceil(nb / bPerRow) * (bsize + 1)
    ReservarAltura(i, newHeight, ns.editorWoWActivo)
    c.auraHeightGuardada = newHeight   -- remembered for Edit Mode
    if c.auraHeight ~= newHeight then
        if ML.active then ML.Note(("slot%d aura height %s -> %s (reserved %s)"):format(i, tostring(c.auraHeight), tostring(newHeight), tostring(reservasAltura[i] and reservasAltura[i].altura))) end
        c.auraHeight = newHeight
        pendingSpacing = true
    end
end

---------------------------------------------------------------- refresh
function ns.SetTest(on)
    ns.testMode = on and true or false
    ns.SoltarReservaAltura()
    ns.RefreshAll()
end

local revisionDistribucionParty = 0
local function InvalidarDistribucionParty()
    wipe(transicionesEspaciado)
    wipe(geometriasCasteo)
    for indice = 1, 4 do
        dirty[indice] = true
        if containers[indice] then containers[indice].vpbPlace = nil end
    end
    pendingSpacing, espaciadoInmediato = true, true
end

function ns.RefrescarDistribucionParty()
    if not db then return end
    if ns.editorWoWActivo and distribucionEditor then return end
    if not ns.editorWoWActivo then distribucionEditor = nil end
    revisionDistribucionParty = revisionDistribucionParty + 1
    local revision = revisionDistribucionParty
    InvalidarDistribucionParty()
    -- El editor reconstruye los marcos después de emitir sus eventos.
    C_Timer.After(0, function()
        if db and revision == revisionDistribucionParty and not (ns.editorWoWActivo and distribucionEditor) then
            InvalidarDistribucionParty()
        end
    end)
end

function ns.RefreshAll()
    for i = 1, 4 do dirty[i] = true end
    ActualizarBarrasCasteo()
end

function ns.ActualizarAurasParty()
    for indice = 1, 4 do
        if dirty[indice] then
            dirty[indice] = nil
            Update(indice)
        end
    end
end

local ActualizarSalidasParty
do
    local vistas, disponibles = {}, {}
    local acumulado = 0
    local presentes, datosMiembro = {}, {}   -- reused every frame (no new tables)
    for indice = 1, 4 do datosMiembro[indice] = { indice = indice } end

    -- The copy of a member is taken again only when something on it may have changed: the game told about a change
    -- to that unit (or to the whole group), the frame moved, was resized or faded, its cast bar is running, or a second
    -- went by. After an event the copy is retaken for a short while, so the animations it starts are followed too.
    local VENTANA_CAMBIO = 0.6
    local COPIA_MINIMA = 0.3   -- seconds between two copies of the same member asked by the game's events
    local sucioHasta = {}   -- [slot] = until when the copy of that slot has to be retaken on every check
    local SLOT_DE_UNIDAD = {
        party1 = 1, party2 = 2, party3 = 3, party4 = 4,
        partypet1 = 1, partypet2 = 2, partypet3 = 3, partypet4 = 4,
    }
    local function MarcarTodos()
        local hasta = GetTime() + VENTANA_CAMBIO
        for indice = 1, 4 do sucioHasta[indice] = hasta end
    end
    -- a new value (health, power, threat...) only needs ONE new copy; what starts an animation (an aura appearing, a pet,
    -- a portrait) is followed for VENTANA_CAMBIO. (Power changes all the time in a group: a window on each one kept the
    -- copies running almost non stop.)
    local SOLO_VALOR = {
        UNIT_HEALTH = true, UNIT_MAXHEALTH = true, UNIT_POWER_UPDATE = true, UNIT_MAXPOWER = true,
        UNIT_THREAT_SITUATION_UPDATE = true, UNIT_HEAL_PREDICTION = true, UNIT_ABSORB_AMOUNT_CHANGED = true,
    }
    local vigilanteUnidades, vigilantePets, vigilanteGrupo = CreateFrame("Frame"), CreateFrame("Frame"), CreateFrame("Frame")
    local function MarcarUnidad(_, evento, unidad)
        local indice = SLOT_DE_UNIDAD[unidad]
        if not indice then MarcarTodos() return end
        local hasta = GetTime() + (SOLO_VALOR[evento] and 0 or VENTANA_CAMBIO)
        if hasta > (sucioHasta[indice] or 0) then sucioHasta[indice] = hasta end
    end
    vigilanteUnidades:SetScript("OnEvent", MarcarUnidad)
    vigilantePets:SetScript("OnEvent", MarcarUnidad)
    vigilanteGrupo:SetScript("OnEvent", MarcarTodos)
    -- (pcall: an event this client does not have is skipped)
    for _, evento in ipairs({ "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_POWER_UPDATE", "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER",
        "UNIT_AURA", "UNIT_PORTRAIT_UPDATE", "UNIT_MODEL_CHANGED", "UNIT_NAME_UPDATE", "UNIT_LEVEL", "UNIT_FLAGS",
        "UNIT_CONNECTION", "UNIT_PHASE", "UNIT_OTHER_PARTY_CHANGED", "UNIT_THREAT_SITUATION_UPDATE", "UNIT_PET",
        "UNIT_HEAL_PREDICTION", "UNIT_ABSORB_AMOUNT_CHANGED", "INCOMING_RESURRECT_CHANGED", "UNIT_SPELLCAST_START",
        "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_CHANNEL_START",
        "UNIT_SPELLCAST_CHANNEL_STOP" }) do
        pcall(vigilanteUnidades.RegisterUnitEvent, vigilanteUnidades, evento, "party1", "party2", "party3", "party4")
    end
    for _, evento in ipairs({ "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_POWER_UPDATE", "UNIT_MAXPOWER", "UNIT_AURA",
        "UNIT_PORTRAIT_UPDATE", "UNIT_MODEL_CHANGED", "UNIT_NAME_UPDATE", "UNIT_FLAGS" }) do
        pcall(vigilantePets.RegisterUnitEvent, vigilantePets, evento, "partypet1", "partypet2", "partypet3", "partypet4")
    end
    for _, evento in ipairs({ "GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED", "RAID_TARGET_UPDATE", "PLAYER_TARGET_CHANGED",
        "READY_CHECK", "READY_CHECK_CONFIRM", "READY_CHECK_FINISHED", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED",
        "PLAYER_ENTERING_WORLD", "UI_SCALE_CHANGED", "DISPLAY_SIZE_CHANGED" }) do
        pcall(vigilanteGrupo.RegisterEvent, vigilanteGrupo, evento)
    end

    local function RegistrarSalida(evento, vista)
        if not db then return end
        if type(db.diagnosticoSalidasParty) ~= "table" then db.diagnosticoSalidasParty = {} end
        local registros = db.diagnosticoSalidasParty
        local capas = 0
        for _ in pairs(vista.capas) do capas = capas + 1 end
        registros[#registros + 1] = { evento = evento, tiempo = GetTime(), combate = InCombatLockdown(),
            indice = vista.indice, regiones = vista.usadas, capas = capas,
            ancho = vista.marco:GetWidth(), alto = vista.marco:GetHeight() }
        if #registros > 20 then table.remove(registros, 1) end
    end

    local function Leer(region, metodo)
        if not region or type(region[metodo]) ~= "function" then return nil end
        local correcto, valor = pcall(region[metodo], region)
        if correcto and not issecret(valor) then return valor end
    end

    local function Medir(region, metodo)
        local correcto, valor = pcall(MedidaPublica, region, metodo)
        if correcto then return valor end
    end

    -- (no closure per call: this runs for every region of every member while a copy is taken)
    local function Aplicar(origen, consulta, destino, ajuste)
        destino[ajuste](destino, origen[consulta](origen))
    end

    local function Transferir(origen, consulta, destino, ajuste)
        if type(origen[consulta]) == "function" and type(destino[ajuste]) == "function" then
            pcall(Aplicar, origen, consulta, destino, ajuste)
        end
    end

    local function Colocar(region, copia, vista)
        local izquierda, inferior = Medir(region, "GetLeft"), Medir(region, "GetBottom")
        local ancho, alto = Medir(region, "GetWidth"), Medir(region, "GetHeight")
        local escala = Medir(region, "GetEffectiveScale")
        if not izquierda or not inferior or not ancho or not alto or not escala or escala <= 0 then return false end
        escala = escala / vista.escala
        copia:ClearAllPoints()
        copia:SetPoint("BOTTOMLEFT", vista.marco, "BOTTOMLEFT", izquierda * escala - vista.x, inferior * escala - vista.y)
        copia:SetSize(ancho * escala, alto * escala)
        return true, escala
    end

    local function CopiarRegion(region, vista, nivel, unidad, retrato)
        if Leer(region, "IsShown") ~= true then return end
        local tipo = Leer(region, "GetObjectType")
        if tipo ~= "Texture" and tipo ~= "FontString" then return end
        vista.usadas = vista.usadas + 1
        local indice = vista.usadas
        local casilla = vista.regiones[indice] or {}
        vista.regiones[indice] = casilla
        local capa = vista.capas[nivel]
        if not capa then
            capa = CreateFrame("Frame", nil, vista.marco)
            capa:EnableMouse(false)
            capa:SetAllPoints(vista.marco)
            capa:SetFrameLevel(vista.marco:GetFrameLevel() + nivel)
            capa:Show()
            vista.capas[nivel] = capa
        end
        local copia = casilla[tipo]
        if not copia then
            copia = tipo == "Texture" and capa:CreateTexture(nil, "ARTWORK") or capa:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
            casilla[tipo] = copia
        end
        copia:SetParent(capa)
        local mismaRegion = casilla.origen == region and casilla.tipo == tipo
        local colocado, escala = Colocar(region, copia, vista)
        if not colocado then
            copia:SetShown(mismaRegion)
            return
        end
        if not mismaRegion then
            if tipo == "Texture" then copia:SetTexture(nil) else copia:SetText("") end
        end
        casilla.origen, casilla.tipo = region, tipo
        Transferir(region, "GetDrawLayer", copia, "SetDrawLayer")
        Transferir(region, "GetEffectiveAlpha", copia, "SetAlpha")
        if tipo == "Texture" then
            local atlas = Leer(region, "GetAtlas")
            if type(atlas) == "string" and atlas ~= "" then copia:SetAtlas(atlas)
            else Transferir(region, "GetTexture", copia, "SetTexture") end
            if region == retrato and SetPortraitTexture then pcall(SetPortraitTexture, copia, unidad) end
            Transferir(region, "GetTexCoord", copia, "SetTexCoord")
            Transferir(region, "GetVertexColor", copia, "SetVertexColor")
            Transferir(region, "GetBlendMode", copia, "SetBlendMode")
            Transferir(region, "GetDesaturation", copia, "SetDesaturation")
            local cantidad = Medir(region, "GetNumMaskTextures") or 0
            casilla.mascaras = casilla.mascaras or {}
            for _, mascara in ipairs(casilla.mascaras) do copia:RemoveMaskTexture(mascara) end
            for numero = 1, math.min(4, cantidad) do
                local mascara = region:GetMaskTexture(numero)
                local duplicada = casilla.mascaras[numero]
                if not duplicada then
                    duplicada = capa:CreateMaskTexture()
                    casilla.mascaras[numero] = duplicada
                end
                duplicada:SetParent(capa)
                if Colocar(mascara, duplicada, vista) then
                    Transferir(mascara, "GetTexture", duplicada, "SetTexture")
                    Transferir(mascara, "GetTexCoord", duplicada, "SetTexCoord")
                    copia:AddMaskTexture(duplicada)
                end
            end
        else
            local fuente = Leer(region, "GetFontObject")
            if fuente then pcall(copia.SetFontObject, copia, fuente) end
            local correcto, archivo, tamano, opciones = pcall(region.GetFont, region)
            if correcto and not issecret(archivo) and type(archivo) == "string"
                and not issecret(tamano) and type(tamano) == "number" and not issecret(opciones) then
                copia:SetFont(archivo, tamano * escala, opciones)
            end
            Transferir(region, "GetText", copia, "SetText")
            Transferir(region, "GetTextColor", copia, "SetTextColor")
            Transferir(region, "GetJustifyH", copia, "SetJustifyH")
            Transferir(region, "GetJustifyV", copia, "SetJustifyV")
            Transferir(region, "GetShadowColor", copia, "SetShadowColor")
            Transferir(region, "GetShadowOffset", copia, "SetShadowOffset")
        end
        copia:Show()
    end

    -- The regions and children are walked straight from the game's own return values (no table, no closure per
    -- frame): these copies used to make most of the addon's garbage. Returns whether `barra` was one of the regions.
    local CopiarMarco
    local function CopiarRegiones(vista, nivel, unidad, retrato, barra, ...)
        local encontrada = false
        for indice = 1, select("#", ...) do
            local region = select(indice, ...)
            if region == barra then encontrada = true end
            CopiarRegion(region, vista, nivel, unidad, retrato)
        end
        return encontrada
    end
    local function RegionesDe(origen, vista, nivel, unidad, retrato, barra)
        return CopiarRegiones(vista, nivel, unidad, retrato, barra, origen:GetRegions())
    end
    local function CopiarHijos(vista, nivelBase, unidad, retrato, profundidad, ...)
        for indice = 1, select("#", ...) do
            CopiarMarco(select(indice, ...), vista, nivelBase, unidad, retrato, profundidad)
        end
    end
    local function HijosDe(origen, vista, nivelBase, unidad, retrato, profundidad)
        CopiarHijos(vista, nivelBase, unidad, retrato, profundidad, origen:GetChildren())
    end

    CopiarMarco = function(origen, vista, nivelBase, unidad, retrato, profundidad)
        if not origen or profundidad > 10 or vista.usadas >= 256 or Leer(origen, "IsShown") ~= true
            or Leer(origen, "IsForbidden") == true then return end
        local nivel = math.max(0, math.min(64, (Medir(origen, "GetFrameLevel") or nivelBase) - nivelBase))
        local texturaBarra = Leer(origen, "GetStatusBarTexture")
        local barraCopiada = false
        if type(origen.GetRegions) == "function" then
            local correcto, resultado = pcall(RegionesDe, origen, vista, nivel, unidad, retrato, texturaBarra)
            barraCopiada = correcto and resultado
        end
        if texturaBarra and not barraCopiada then CopiarRegion(texturaBarra, vista, nivel, unidad, retrato) end
        if type(origen.GetChildren) == "function" then
            pcall(HijosDe, origen, vista, nivelBase, unidad, retrato, profundidad + 1)
        end
    end

    local function Liberar(identificador, vista, motivo)
        RegistrarSalida(motivo, vista)
        vista.marco:Hide()
        vista.inicio = nil
        vistas[identificador] = nil
        disponibles[#disponibles + 1] = vista
    end

    ActualizarSalidasParty = function(elapsed)
        if not UnitGUID then return end
        if ns.editorWoWActivo or ns.testMode then
            for identificador, vista in pairs(vistas) do Liberar(identificador, vista, "editor") end
            return
        end
        local ahora = GetTime()
        for identificador, vista in pairs(vistas) do
            if vista.inicio then
                local progreso = math.min(1, (ahora - vista.inicio) / DURACION_TRANSICION_ESPACIADO)
                vista.marco:SetAlpha(1 - SuavizarProgreso(progreso))
                if progreso == 1 then Liberar(identificador, vista, "terminado") end
            end
        end
        wipe(presentes)
        local publicos = true
        local enGrupo = true
        if IsInGroup then
            local correcto, valor = pcall(IsInGroup)
            if correcto and not issecret(valor) and type(valor) == "boolean" then enGrupo = valor end
        end
        for indice = 1, 4 do
            -- El GUID de player sigue existiendo después de abandonar la party.
            if not enGrupo then break end
            local unidad = UnitFor(indice)
            local miembro = GetMember(indice)
            local mostrado = Leer(miembro, "IsShown")
            local correcto, identificador = pcall(UnitGUID, unidad)
            if not correcto or issecret(identificador) then
                publicos = false
            elseif type(identificador) == "string" then
                if miembro and mostrado == nil then publicos = false
                elseif not miembro or mostrado then
                    local datos = datosMiembro[indice]
                    datos.unidad = unidad
                    presentes[identificador] = datos
                end
            end
        end
        for identificador, vista in pairs(vistas) do
            if presentes[identificador] then
                if vista.inicio then vista.inicio = nil; vista.marco:Hide() end
            elseif publicos and not vista.inicio then
                vista.inicio = ahora
                vista.marco:SetAlpha(1)
                vista.marco:Show()
                -- the copy carries the pet too: the real pet frame goes away now, so both fade out as one
                if ns.SoltarMascota and vista.indice then ns.SoltarMascota(vista.indice) end
                RegistrarSalida("salida", vista)
            end
        end
        local anteriores, actuales = 0, 0
        for _, vista in pairs(vistas) do if not vista.inicio then anteriores = anteriores + 1 end end
        for _ in pairs(presentes) do actuales = actuales + 1 end
        -- Reubicar supervivientes al salir alguien; una entrada conserva la distribución de los slots.
        for identificador, datos in pairs(presentes) do
            local vista, miembro = vistas[identificador], GetMember(datos.indice)
            if actuales <= anteriores and vista and miembro and datos.indice > 1 and vista.indice ~= datos.indice
                and not InCombatLockdown() and miembro:GetNumPoints() == 1 then
                local punto, relativo, ancla, x, y = miembro:GetPoint(1)
                local inferior, alto = Medir(miembro, "GetBottom"), Medir(miembro, "GetHeight")
                local escala = Medir(miembro, "GetEffectiveScale")
                if not issecret(y) and type(y) == "number" and inferior and alto and escala and escala > 0 then
                    local indice = datos.indice
                    local base = y
                    local anclaje = anclajesEspaciado[indice]
                    if anclaje and anclaje.marco == miembro and anclaje.punto == punto and anclaje.relativo == relativo
                        and anclaje.puntoRelativo == ancla and anclaje.x == x and lastY[indice]
                        and math.abs(y - lastY[indice]) < 0.01 then base = y + (applied[indice] or 0) end
                    local destino = y + vista.centroY * vista.escala / escala - inferior - alto / 2
                    miembro:SetPoint(punto, relativo, ancla, x, destino)
                    applied[indice], lastY[indice] = base - destino, destino
                    anclajesEspaciado[indice] = { marco = miembro, punto = punto, relativo = relativo, puntoRelativo = ancla, x = x }
                    transicionesEspaciado[indice] = nil
                    pendingSpacing = true
                    vista.indice = indice
                end
            end
        end
        acumulado = acumulado + elapsed
        if acumulado < 0.1 then return end
        acumulado = 0
        for identificador, datos in pairs(presentes) do
            local miembro = GetMember(datos.indice)
            if miembro and Leer(miembro, "IsVisible") == true then
                local escala = Medir(UIParent, "GetEffectiveScale")
                local escalaMiembro = Medir(miembro, "GetEffectiveScale")
                local x, y = Medir(miembro, "GetLeft"), Medir(miembro, "GetBottom")
                local alto = Medir(miembro, "GetHeight")
                local ancho = Medir(miembro, "GetWidth")
                local alfa = Medir(miembro, "GetEffectiveAlpha")
                local previa, indice = vistas[identificador], datos.indice
                local barra = castBars[indice]
                -- the copy is still good: same member in the same slot, nothing told about a change since it was taken
                -- (or it was, but the copy is less than COPIA_MINIMA old: what the game tells about comes at most that often
                -- into the copy, it is taken again right after), the frame has not moved, been resized or faded, no cast bar
                -- running, and taken less than a second ago
                local ultimaCopia = previa and previa.ultimaCopia or 0
                local cambioAvisado = ultimaCopia < (sucioHasta[indice] or 0)
                local vigente = previa and previa.identificador == identificador and previa.indice == indice
                    and ahora - ultimaCopia < 1 and (not cambioAvisado or ahora - ultimaCopia < COPIA_MINIMA)
                    and not (barra and barra:IsShown())
                    and previa.firmaX == x and previa.firmaY == y and previa.firmaAncho == ancho and previa.firmaAlto == alto
                    and previa.firmaEscala == escalaMiembro and previa.firmaUI == escala and previa.firmaAlfa == alfa
                if not vigente and escala and escala > 0 and escalaMiembro and x and y and alto and ancho then
                    if ns.perfFases then
                        -- (only while /vpb perf measures: why the copy is taken again)
                        local motivo = not previa and "new"
                            or (previa.identificador ~= identificador or previa.indice ~= indice) and "other member"
                            or (barra and barra:IsShown()) and "cast bar"
                            or (previa.ultimaCopia or 0) < (sucioHasta[indice] or 0) and "game event"
                            or (previa.firmaX ~= x or previa.firmaY ~= y) and "moved"
                            or (previa.firmaAncho ~= ancho or previa.firmaAlto ~= alto) and "resized"
                            or (previa.firmaEscala ~= escalaMiembro or previa.firmaUI ~= escala) and "scale"
                            or previa.firmaAlfa ~= alfa and "alpha" or "a second went by"
                        ns.Contar("salidas copy because: " .. motivo)
                    end
                    local vista = previa or table.remove(disponibles)
                    if not vista then
                        vista = { marco = CreateFrame("Frame", nil, UIParent), regiones = {}, capas = {} }
                        vista.marco:EnableMouse(false)
                    end
                    vista.ultimaCopia = ahora
                    vista.firmaX, vista.firmaY, vista.firmaAncho, vista.firmaAlto = x, y, ancho, alto
                    vista.firmaEscala, vista.firmaUI, vista.firmaAlfa = escalaMiembro, escala, alfa
                    vista.marco:Hide()
                    vista.marco.identificadorSalida = identificador
                    local nuevaIdentidad = vista.identificador ~= identificador
                    vista.identificador = identificador
                    vista.x, vista.y, vista.escala, vista.usadas = x * escalaMiembro / escala, y * escalaMiembro / escala, escala, 0
                    vista.centroY, vista.indice = (y + alto / 2) * escalaMiembro / escala, datos.indice
                    vista.marco:ClearAllPoints()
                    vista.marco:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", vista.x, vista.y)
                    vista.marco:SetSize(ancho * escalaMiembro / escala, alto * escalaMiembro / escala)
                    vista.marco:SetFrameStrata(Leer(miembro, "GetFrameStrata") or "LOW")
                    vista.marco:SetFrameLevel((Medir(miembro, "GetFrameLevel") or 1) + 1)
                    for _, casilla in ipairs(vista.regiones) do
                        if nuevaIdentidad then casilla.origen = nil end
                        if casilla.Texture then casilla.Texture:Hide() end
                        if casilla.FontString then casilla.FontString:Hide() end
                    end
                    local nivel = Medir(miembro, "GetFrameLevel") or 1
                    ns.Medir("salidas copy: member frame", CopiarMarco, miembro, vista, nivel, datos.unidad, miembro.Portrait, 0)
                    ns.Medir("salidas copy: buff icons", CopiarMarco, containers[datos.indice], vista, nivel, datos.unidad, nil, 0)
                    if db.castbars ~= false then
                        ns.Medir("salidas copy: cast bar", CopiarMarco, castBars[datos.indice], vista, nivel, datos.unidad, nil, 0)
                    end
                    -- the pet is drawn in the copy too, so when its owner leaves both fade out together
                    local mascota = Pets.frames[datos.indice]
                    if mascota and Leer(mascota, "GetAlpha") ~= 0 then
                        ns.Medir("salidas copy: pet", CopiarMarco, mascota, vista, nivel, "partypet" .. datos.indice, mascota.portrait, 0)
                    end
                    vistas[identificador] = vista
                    if nuevaIdentidad then RegistrarSalida("copia", vista) end
                end
            end
        end
    end
end

---------------------------------------------------------------- placing pets and cast bars
-- A sample pet frame and a sample cast bar appear on the first party member. They are dragged, and the
-- distance they end up from the member is the base for every player. Out of combat only.
do
local placement

-- The handles look like the game's own Edit Mode: the same nine-slice frame and the same art. Copied from WoW Forever's
-- interface (Blizzard_EditMode/Shared/EditModeSystemTemplates.lua: EditModeSystemSelectionLayout, local there, and the
-- texture kits of EditModeSystemSelectionBaseTemplate): blue "highlight" on everything that can be moved, gold "selected" on
-- the one picked.
local SELECTION_LAYOUT = {
    ["TopRightCorner"] = { atlas = "%s-NineSlice-Corner", mirrorLayout = true, x = 8, y = 8 },
    ["TopLeftCorner"] = { atlas = "%s-NineSlice-Corner", mirrorLayout = true, x = -8, y = 8 },
    ["BottomLeftCorner"] = { atlas = "%s-NineSlice-Corner", mirrorLayout = true, x = -8, y = -8 },
    ["BottomRightCorner"] = { atlas = "%s-NineSlice-Corner", mirrorLayout = true, x = 8, y = -8 },
    ["TopEdge"] = { atlas = "_%s-NineSlice-EdgeTop" },
    ["BottomEdge"] = { atlas = "_%s-NineSlice-EdgeBottom" },
    ["LeftEdge"] = { atlas = "!%s-NineSlice-EdgeLeft" },
    ["RightEdge"] = { atlas = "!%s-NineSlice-EdgeRight" },
    ["Center"] = { atlas = "%s-NineSlice-Center", x = -8, y = 8, x1 = 8, y1 = -8 },
}

local function PaintHandle(handle, selected)
    local kit = selected and "editmode-actionbar-selected" or "editmode-actionbar-highlight"
    if handle.vpbKit == kit then return end
    handle.vpbKit = kit
    if NineSliceUtil and pcall(NineSliceUtil.ApplyLayout, handle, SELECTION_LAYOUT, kit) then
        handle.tex:Hide()
    else
        -- (only if the nine-slice could not be built: a plain tint in the same two roles)
        handle.tex:SetColorTexture(selected and 1 or 0.25, selected and 0.8 or 0.65, selected and 0.2 or 1, 0.3)
        handle.tex:Show()
    end
end

local function SampleHandle(target, label)
    local handle = target.vpbHandle
    if not handle then
        handle = CreateFrame("Frame", nil, target)
        handle:SetAllPoints(target)   -- (like the Edit Mode selection: the frame's own bounds, the corners stand out of it)
        handle:SetFrameLevel(target:GetFrameLevel() + 20)
        handle.tex = handle:CreateTexture(nil, "OVERLAY")
        handle.tex:SetAllPoints()
        PaintHandle(handle, false)
        handle.label = handle:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        handle.label:SetPoint("BOTTOM", handle, "TOP", 0, 2)
        handle:EnableMouse(true)
        handle:RegisterForDrag("LeftButton")
        target.vpbHandle = handle
    end
    handle.label:SetText(label)
    handle:Show()
    return handle
end

-- after a drag, the cast bar offset that gives exactly the position the bar was dropped at
-- (the inverse of what AnclarCasteoPantalla does)
local function CastOffsetFromBar(bar, member)
    local name = member.Name or ArtRef(member)
    local scaleMember, scaleBar = MedidaPublica(member, "GetEffectiveScale"), MedidaPublica(bar, "GetEffectiveScale")
    local scaleName = MedidaPublica(name, "GetEffectiveScale") or scaleMember
    local left, top = MedidaPublica(name, "GetLeft"), MedidaPublica(name, "GetTop")
    local barLeft, barBottom = MedidaPublica(bar, "GetLeft"), MedidaPublica(bar, "GetBottom")
    local overhang = geometriasCasteo[bar] and geometriasCasteo[bar].salienteInferior or 0
    if not (scaleMember and scaleBar and left and top and barLeft and barBottom) then return end
    return (barLeft * scaleBar - left * scaleName) / scaleMember,
        (barBottom * scaleBar - top * scaleName - overhang) / scaleMember
end

local placementKeys

-- the selected kind of sample is the gold one, on every member
local function SelectSample(which)
    if not placement then return end
    placement.selected = which
    for _, j in ipairs(placement.all or {}) do
        local targets = { cast = castBars[j], pet = Pets.frames[j] }
        for key, target in pairs(targets) do
            local handle = target and target.vpbHandle
            if handle then PaintHandle(handle, key == which) end
        end
    end
end

-- what a sample cast bar shows
local function FillCastSample(bar)
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0.6)
    bar:SetStatusBarColor(1, 0.7, 0, 1)
    bar.Text:SetText(L.CASTBAR)
    pcall(function() bar.Icon:SetTexture(C_Spell.GetSpellTexture(133)) end)
    bar.Spark:Show()
    bar:Show()
end

-- what a sample pet frame shows: the real pet of that member if there is one, else the player's own, else a wolf
local function FillPetSample(pet, index)
    if UnitExists("partypet" .. index) then
        Pets.Refresh(index)
        return
    end
    if UnitExists("pet") then
        Pets.UpdatePortrait(pet, "pet")
    else
        pet.portrait:SetTexture("Interface/Icons/Ability_Hunter_Pet_Wolf")
        pet.portrait:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end
    pcall(function() pet.name:SetText(UnitExists("pet") and UnitName("pet") or L.PET_SAMPLE) end)
    pet.health:SetMinMaxValues(0, 1)
    pet.health:SetValue(1)
    if pet.healthText then pet.healthText:SetText("100 / 100") end
    if pet.power then
        pet.power:SetMinMaxValues(0, 1)
        pet.power:SetValue(1)
        Pets.PowerLook(pet, "MANA")
        if pet.powerText then pet.powerText:SetText("100 / 100") end
    end
end

local BuildSamples

-- every sample goes where the saved offsets say, except the one being dragged
local function PlaceSamples()
    if not placement or not placement.all or InCombatLockdown() then return end
    -- a member frame that appeared after the start (Edit Mode builds its frames little by little) gets its samples
    for j = 1, 4 do
        if not placement.has[j] then
            local late = GetMember(j)
            if late and late:IsVisible() then
                placement.has[j] = true
                placement.all[#placement.all + 1] = j
                BuildSamples(j, late)
                if placement.selected then SelectSample(placement.selected) end
            end
        end
    end
    local drag = placement.drag
    for _, j in ipairs(placement.all) do
        local member = GetMember(j)
        if member and member:IsVisible() then
            local bar = castBars[j]
            if bar and not (drag and drag.kind == "cast" and drag.index == j) then UbicarBarraCasteo(bar, member, false) end
            local pet = Pets.frames[j]
            if pet and not (drag and drag.kind == "pet" and drag.index == j) then
                local dx, dy, size = db.petX or -0.17, db.petY or -8.5, db.petScale or 0.7
                if not pet.vpbOtherKey or pet.vpbOtherX ~= dx or pet.vpbOtherY ~= dy or pet.vpbOtherSize ~= size
                    or pet.vpbOtherMember ~= member then
                    pet.vpbOtherKey, pet.vpbOtherX, pet.vpbOtherY, pet.vpbOtherSize, pet.vpbOtherMember = true, dx, dy, size, member
                    local ms, us = MedidaPublica(member, "GetEffectiveScale"), MedidaPublica(UIParent, "GetEffectiveScale")
                    pet:SetScale((ms and us and ms > 0 and us > 0 and ms / us or 1) * (pet.vpbScale or 1) * (db.petScale or 0.7))
                    local k = Pets.Factor(pet)
                    pet:ClearAllPoints()
                    pet:SetPoint("TOPLEFT", member, "TOPRIGHT", (db.petX or -0.17) / k, (db.petY or -8.5) / k)
                end
            end
        end
    end
end

-- while a sample is dragged, its position becomes the offset for everybody, and the others follow on every frame
local function UpdateDrag()
    local drag = placement and placement.drag
    if not drag then return end
    local member = GetMember(drag.index)
    if not member then return end
    if drag.kind == "cast" then
        local bar = castBars[drag.index]
        local x, y = bar and CastOffsetFromBar(bar, member)
        if x then db.casteoX, db.casteoY = x, y end
    else
        local pet = Pets.frames[drag.index]
        local l, t = pet and MedidaPublica(pet, "GetLeft"), pet and MedidaPublica(pet, "GetTop")
        local r2, t2 = MedidaPublica(member, "GetRight"), MedidaPublica(member, "GetTop")
        if l and t and r2 and t2 then
            local k = Pets.Factor(pet)
            db.petX, db.petY = l * k - r2, t * k - t2
        end
    end
    PlaceSamples()
end

local function EndDrag(frame, kind, index)
    frame:StopMovingOrSizing()
    UpdateDrag()
    placement.drag = nil
    if kind == "pet" then frame.vpbOtherKey = nil end
    PlaceSamples()   -- the dragged one snaps to the saved offset too
end

-- moves the selected kind of sample by a small step on every member
local function NudgeSample(dx, dy)
    if not placement then return end
    if placement.selected == "pet" then
        db.petX, db.petY = (db.petX or -0.17) + dx, (db.petY or -8.5) + dy
    else
        db.casteoX, db.casteoY = (db.casteoX or 5) + dx, (db.casteoY or 1) + dy
    end
    PlaceSamples()
end

-- the samples of one member: a cast bar and a pet frame, both draggable
function BuildSamples(j, member)
    local bar = CreateCastBar(j)
    bar.unit = nil
    ClearSpellBar(bar)
    UbicarBarraCasteo(bar, member, true)
    bar:SetMovable(true)
    FillCastSample(bar)
    local handle = SampleHandle(bar, "")   -- the bar already says what it is
    handle:SetScript("OnMouseDown", function() SelectSample("cast") end)
    handle:SetScript("OnDragStart", function()
        SelectSample("cast")
        placement.drag = { kind = "cast", index = j }
        bar:StartMoving()
    end)
    handle:SetScript("OnDragStop", function() EndDrag(bar, "cast", j) end)

    -- the pet frame: always shown here, with a wolf if there is no real pet (any class can place it)
    local okPet, errPet = pcall(function()
        local pet = Pets.frames[j] or Pets.Build(j)
        pet.vpbPlace, pet.vpbOtherKey = nil, nil
        Pets.Reset(pet)
        pet:SetFrameStrata("MEDIUM")
        pet:SetFrameLevel(9900)
        pet:SetMovable(true)
        pet:SetAlpha(1)
        pet:Show()
        FillPetSample(pet, j)
        local petHandle = SampleHandle(pet, "")
        -- tight around what is drawn: no label, and no spare margin to grab by mistake
        petHandle:ClearAllPoints()
        petHandle:SetPoint("TOPLEFT", pet, "TOPLEFT", 0, 0)
        petHandle:SetPoint("BOTTOMRIGHT", pet, "BOTTOMRIGHT", -5, 1)
        petHandle:SetFrameLevel(pet:GetFrameLevel() + 20)
        petHandle:SetScript("OnMouseDown", function() SelectSample("pet") end)
        petHandle:SetScript("OnDragStart", function()
            SelectSample("pet")
            placement.drag = { kind = "pet", index = j }
            pet:StartMoving()
        end)
        petHandle:SetScript("OnDragStop", function() EndDrag(pet, "pet", j) end)
    end)
    if not okPet then print("|cff33ff99Vanilla Party Buffs|r: pet sample error: " .. tostring(errPet)) end
end

function ns.StartPlacement()
    if not db or ns.modoColocacion or InCombatLockdown() then return false, "combat" end
    local index
    for i = 1, 4 do
        local member = GetMember(i)
        if member and member:IsVisible() then index = i break end
    end
    if not index then return false, "member" end
    ns.modoColocacion = true
    placement = { index = index, saved = { petX = db.petX, petY = db.petY, casteoX = db.casteoX, casteoY = db.casteoY } }

    -- a sample cast bar and pet frame on every visible member; any of them moves all
    placement.all, placement.has = {}, {}
    for j = 1, 4 do
        local other = GetMember(j)
        if other and other:IsVisible() then
            placement.has[j] = true
            placement.all[#placement.all + 1] = j
            BuildSamples(j, other)
        end
    end
    PlaceSamples()
    -- the arrow keys move the selected sample (Shift: bigger steps); every other key goes on to the game
    SelectSample("cast")
    if not placementKeys then
        placementKeys = CreateFrame("Frame", nil, UIParent)
        placementKeys:SetPropagateKeyboardInput(true)
        placementKeys:SetScript("OnUpdate", function() if placement and placement.drag then UpdateDrag() end end)
        placementKeys:SetScript("OnKeyDown", function(self, key)
            local dx, dy = 0, 0
            if key == "LEFT" then dx = -1 elseif key == "RIGHT" then dx = 1
            elseif key == "UP" then dy = 1 elseif key == "DOWN" then dy = -1 end
            if dx == 0 and dy == 0 then
                self:SetPropagateKeyboardInput(true)
                return
            end
            self:SetPropagateKeyboardInput(false)
            local step = IsShiftKeyDown() and 5 or 1
            NudgeSample(dx * step, dy * step)
        end)
    end
    placementKeys:EnableKeyboard(true)
    return true
end

-- save = false puts the positions back as they were when the mode started
function ns.EndPlacement(save)
    if not ns.modoColocacion then return end
    ns.modoColocacion = false
    if placementKeys then placementKeys:EnableKeyboard(false) end
    if not save and placement then
        for key, value in pairs(placement.saved) do db[key] = value end
    end
    local all = placement and placement.all
    placement = nil
    for _, j in ipairs(all or {}) do
        local bar, pet = castBars[j], Pets.frames[j]
        if bar then
            if bar.vpbHandle then bar.vpbHandle:Hide() end
            bar:SetMovable(false)
            bar.Text:SetText("")
            ClearSpellBar(bar)
        end
        if pet then
            if pet.vpbHandle then pet.vpbHandle:Hide() end
            pet:SetMovable(false)
            pet:SetFrameStrata("LOW")
            pet:SetFrameLevel(1)
            pet.vpbPlace, pet.vpbOtherKey = nil, nil
            pet.portrait:SetTexCoord(0, 1, 0, 1)
        end
    end
    ns.RefrescarDistribucionParty()
    ns.ActualizarMascotas()
end

ns.PlaceSamples = PlaceSamples
end

function ns.ResetPlacement()
    db.petX, db.petY = DEFAULTS.petX, DEFAULTS.petY
    db.casteoX, db.casteoY = DEFAULTS.casteoX, DEFAULTS.casteoY
    for _, frame in pairs(Pets.frames) do frame.vpbPlace = nil end
    ns.RefrescarDistribucionParty()
    ns.ActualizarMascotas()
end

local driver = CreateFrame("Frame")
local acc, slow = 0, 0
local wasFighting = false
-- the game packed a member frame together again (its own layout undid our spacing): put the space back on
-- this very frame, not on the next periodic check, so the frames never show up together
local function Detector()
    if not ns.editorWoWActivo and not InCombatLockdown() then
        local now = GetTime()
        for i = 2, 4 do
            local m = GetMember(i)
            if m and m:IsShown() and m:GetNumPoints() == 1 then
                local _, _, _, _, y = m:GetPoint(1)
                if type(y) == "number" and not issecret(y) then
                    local lastSet = lastY[i]
                    -- packed together again by the game, or a frame never placed (a member just joined)
                    if ((lastSet and math.abs(y - lastSet) > 0.01) or (not lastSet and now - (ultimoIntentoColocar[i] or 0) > 0.1))
                        and ReposicionPermitida() then
                        ultimoIntentoColocar[i] = now
                        pendingSpacing = true
                        ApplySpacing(false, "detector")
                        break
                    end
                end
            end
        end
    end
end

local Medir = ns.Medir
driver:SetScript("OnUpdate", function(_, elapsed)
    Medir("salidas", ActualizarSalidasParty, elapsed)
    Medir("espaciado animado", AnimarEspaciado)
    Medir("entradas", ns.VigilarEntradas)
    Medir("Motion.Step", Motion.Step)
    if ns.modoColocacion then ns.PlaceSamples() end
    Medir("detector", Detector)
    -- (the hooks on the party frame and the check above replace what used to run here for three seconds after a change of group)
    local fighting = InCombatLockdown()
    if wasFighting and not fighting then ns.RefreshAll() end   -- the icons that waited for the end of the fight
    wasFighting = fighting
    acc = acc + elapsed
    if acc < 0.1 then return end
    slow = slow + acc
    acc = 0
    if Medir("restaurar editor", RestaurarDistribucionEditor) then return end
    local revisarEspaciado = slow >= 0.25 or (pendingSpacing and not InCombatLockdown())
    if revisarEspaciado then
        slow = 0
        for i = 1, 4 do
            local m, c = GetMember(i), containers[i]
            local shown = m and m:IsVisible() and true or false
            if (c and c:IsShown() or false) ~= shown then dirty[i] = true end
            -- the group was reshuffled: this member frame now shows another player, read its auras again
            if shown and c and c.identificadorActual and UnitGUID then
                local ok, id = pcall(UnitGUID, UnitFor(i))
                if ok and not issecret(id) and type(id) == "string" and id ~= c.identificadorActual then dirty[i] = true end
            end
        end
    end
    Medir("auras", ns.ActualizarAurasParty)
    -- Calcular con las auras actuales, sin animar primero una altura que ya quedó obsoleta.
    if revisarEspaciado or (pendingSpacing and not InCombatLockdown()) then Medir("espaciado", ApplySpacing, nil, "tick") end
    Medir("contenedores", SincronizarContenedores)
    Medir("mascotas", ns.ActualizarMascotas)
    if ns.editorWoWActivo and not InCombatLockdown() then Medir("guardar editor", GuardarDistribucionEditor) end
    -- Constant alert: repeats while someone has a debuff I can dispel
    if db.soundOn then
        local active = false
        for i = 1, 4 do
            if (dispelCount[i] or 0) > 0 then
                local m = GetMember(i)
                if m and m:IsVisible() then active = true break end
            end
        end
        if active and GetTime() - lastAlert >= math.max(1, db.soundInterval or 2) then PlayAlert() end
    end
end)

---------------------------------------------------------------- options panel
local panel, categoryID, controls = nil, nil, {}

-- Short option names; the longer explanation is a tooltip on hover.
local function AddTip(frame, label, tip)
    if not tip then return end
    frame:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(label, 1, 1, 1)
        GameTooltip:AddLine(tip, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    frame:HookScript("OnLeave", GameTooltip_Hide)
end

local function NewCheck(parent, label, get, set, tip)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(26, 26)
    cb.text = cb:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    cb.text:SetPoint("LEFT", cb, "RIGHT", 4, 1)
    cb.text:SetText(label)
    cb:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
    cb.refresh = function() cb:SetChecked(get()) end
    AddTip(cb, label, tip)
    controls[#controls + 1] = cb
    return cb
end

-- Number options use Blizzard's own slider with arrow steppers (the one in the game's
-- settings): arrows on both sides, the value on the right.
local function NewSlider(parent, label, key, min, max, step, fmt, tip, fuente, alCambiar)
    local function Datos() return fuente and fuente() or db end
    local function Valor()
        local valor = Datos()[key]
        if valor == nil then valor = db[key] end
        return valor == nil and min or valor
    end
    local f = CreateFrame("Frame", nil, parent)
    local ancho = fuente and parent:GetWidth() or 440
    f:SetSize(ancho, 30)
    f.label = f:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    f.label:SetPoint("LEFT", 4, 0)
    f.label:SetWidth(fuente and 176 or 130)
    f.label:SetJustifyH("LEFT")
    f.label:SetText(label)

    -- a saved value outside the usual range widens it instead of being clipped
    local v0 = Valor()
    local lo, hi = math.min(min, v0), math.max(max, v0)
    local options = Settings.CreateSliderOptions(lo, hi, step)
    options:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, function(v)
        return fmt(v)
    end)
    local sl = CreateFrame("Frame", nil, f, "MinimalSliderWithSteppersTemplate")
    sl:SetSize(fuente and ancho - 200 or 280, 20)
    sl:SetPoint("LEFT", f, "LEFT", fuente and 190 or 140, 0)
    f.slider = sl
    sl:Init(v0, options.minValue, options.maxValue, options.steps, options.formatters)

    local loading = false
    sl:RegisterCallback(MinimalSliderWithSteppersMixin.Event.OnValueChanged, function(_, v)
        if loading then return end
        v = math.floor(v / step + 0.5) * step
        v = math.floor(v * 100 + 0.5) / 100   -- clean decimals (2.5, not 2.4999999)
        Datos()[key] = v
        if alCambiar then alCambiar(v) end
        ns.RefreshAll()
    end, sl)

    f.refresh = function()
        if fuente then
            f:SetWidth(parent:GetWidth())
            sl:SetWidth(parent:GetWidth() - 200)
        end
        loading = true
        sl:SetValue(Valor())
        loading = false
    end
    f:EnableMouse(true)
    if tip then AddTip(f, label, tip) end
    controls[#controls + 1] = f
    return f
end
local function pct(v) return string.format("%g%%", v) end
local function plain(v) return string.format("%g", v) end
local function secs(v) return string.format("%g s", v) end
-- counts and sizes are sliders too
local function NewStepper(parent, label, key, min, max, step, tip)
    return NewSlider(parent, label, key, min, max, step, plain, tip)
end

-- Select box with the game's own dropdown: the button shows the selection in gold and
-- the menu is the radio list Blizzard uses in its settings.
local function NewChoice(parent, label, key, count, nameOf, onChange, dropX, fuente)
    local function Datos() return fuente and fuente() or db end
    local f = CreateFrame("Frame", nil, parent)
    local ancho = fuente and parent:GetWidth() or 440
    local inicioControl = dropX or (fuente and 190 or 140)
    f:SetSize(ancho, 32)
    f.label = f:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    f.label:SetPoint("LEFT", 4, 0)
    f.label:SetWidth(fuente and 176 or 120)
    f.label:SetJustifyH("LEFT")
    f.label:SetText(label)
    local dd = CreateFrame("DropdownButton", nil, f, "WowStyle1DropdownTemplate")
    dd:SetWidth(fuente and ancho - inicioControl - 10 or 190)
    dd:SetPoint("LEFT", f, "LEFT", inicioControl, 0)
    dd:SetupMenu(function(_, root)
        if root.SetScrollMode then root:SetScrollMode(20 * 12) end
        for i = 1, count do
            root:CreateRadio(nameOf(i),
                function() return (Datos()[key] or db[key] or 1) == i end,
                function()
                    Datos()[key] = i
                    if onChange then onChange() end
                end)
        end
    end)
    f.refresh = function()
        if fuente then
            f:SetWidth(parent:GetWidth())
            dd:SetWidth(parent:GetWidth() - inicioControl - 10)
        end
        if dd.GenerateMenu then pcall(dd.GenerateMenu, dd) end
    end
    controls[#controls + 1] = f
    return f
end

-- One square button that flips between play and stop. The art is the red button
-- Blizzard ships (the same one Questie uses for its sound preview): its down arrow
-- turned sideways is the play symbol; pause is the same red face with two gold bars.
local function ArrowTexture(button, atlas, degrees, flipVertically, flipHorizontally)
    local texture = button:CreateTexture(nil, "ARTWORK")
    texture:SetAllPoints(button)
    texture:SetAtlas(atlas, nil, "TRILINEAR")
    if flipVertically then
        texture:SetTexCoord(0, 1, 1, 0)
    elseif flipHorizontally then
        texture:SetTexCoord(1, 0, 0, 1)
    end
    texture:SetRotation(math.rad(degrees or 0))
    return texture
end

local function NewPlayPauseButton(parent, tip)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(32, 32)
    local playSet = {
        normal = ArrowTexture(btn, "128-RedButton-ArrowDown", 90, false, true),
        pushed = ArrowTexture(btn, "128-RedButton-ArrowDown-Pressed", -90, true),
        highlight = ArrowTexture(btn, "128-RedButton-ArrowDown-Highlight", 90),
    }
    -- Pause state: a plain red button face with the classic two gold bars on it
    local base = CreateFrame("Button", nil, btn, "UIPanelButtonTemplate")
    base:SetAllPoints(btn)
    base:SetFrameLevel(btn:GetFrameLevel() + 1)
    base:EnableMouse(false)   -- clicks go to the toggle itself
    local bars = CreateFrame("Frame", nil, btn)
    bars:SetAllPoints(btn)
    bars:SetFrameLevel(btn:GetFrameLevel() + 3)
    for k = 0, 1 do
        local bar = bars:CreateTexture(nil, "OVERLAY")
        bar:SetColorTexture(1, 0.82, 0, 1)
        bar:SetSize(4, 14)
        bar:SetPoint("CENTER", bars, "CENTER", k == 0 and -4 or 4, 0)
    end
    btn:SetNormalTexture(playSet.normal)
    btn:SetPushedTexture(playSet.pushed)
    btn:SetHighlightTexture(playSet.highlight)
    function btn.setPlaying(playing)
        base:SetShown(playing and true or false)
        bars:SetShown(playing and true or false)
    end
    btn.setPlaying(false)
    AddTip(btn, tip)
    return btn
end

-- Options panel in the same style as MutePets: collapsible category bands you click
-- anywhere to open, striped rows inside, language selector at the top right.
local ROW_PAD, BAND_W, HEADER_H = 2, 540, 34

-- Expand/collapse chevron: Blizzard atlas when available, classic +/- buttons otherwise
local function SetArrow(tex, open)
    tex:Show()
    local atlas = open and "Options_ListExpand_Right_Expanded" or "Options_ListExpand_Right"
    if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) then
        tex:SetAtlas(atlas, true)
        tex:SetSize(16, 16)
    else
        tex:SetTexture(open and "Interface/Buttons/UI-MinusButton-Up" or "Interface/Buttons/UI-PlusButton-Up")
        tex:SetTexCoord(0, 1, 0, 1)
        tex:SetSize(14, 14)
    end
end

local function BuildPanel()
    panel = CreateFrame("Frame")
    panel.name = "Vanilla Party Buffs"
    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalHuge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText(L.TITLE)
    local sub = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -12)
    sub:SetPoint("RIGHT", panel, "RIGHT", -24, 0)
    sub:SetJustifyH("LEFT")
    sub:SetWordWrap(true)
    sub:SetText(L.SUBTITLE)

    -- Language: automatic (client language) or a fixed one. Applied by reloading the UI.
    local langLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    langLabel:SetText(L.LANGUAGE)
    local ldd = CreateFrame("DropdownButton", nil, panel, "WowStyle1DropdownTemplate")
    ldd:SetWidth(130)
    ldd:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -16, -14)
    langLabel:ClearAllPoints()
    langLabel:SetPoint("RIGHT", ldd, "LEFT", -8, 0)
    local langChoices = { { code = false, name = L.LANG_AUTO } }
    for _, c in ipairs(ns.LANGS) do langChoices[#langChoices + 1] = c end
    ldd:SetupMenu(function(_, root)
        for _, c in ipairs(langChoices) do
            root:CreateRadio(c.name,
                function() return (db.lang or false) == c.code end,
                function()
                    if (db.lang or false) == c.code then return end
                    db.lang = c.code or nil
                    print("|cff33ff99Vanilla Party Buffs|r: " .. L.LANG_RELOAD)
                    ReloadUI()
                end)
        end
    end)

    local scroll = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 16, -72)
    scroll:SetPoint("BOTTOMRIGHT", -36, 58)   -- room left for the reset button
    local body = CreateFrame("Frame", nil, scroll)
    body:SetSize(560, 600)
    scroll:SetScrollChild(body)
    -- Scrollbar only when there is something to scroll
    local bar = scroll.ScrollBar or _G[scroll:GetName() and (scroll:GetName() .. "ScrollBar") or ""]
    local function UpdateBar()
        if not bar then return end
        bar:SetShown((scroll:GetVerticalScrollRange() or 0) > 0.5)
    end
    scroll:HookScript("OnScrollRangeChanged", UpdateBar)
    scroll:HookScript("OnShow", UpdateBar)
    scroll:HookScript("OnSizeChanged", function(_, w)
        if w and w > 0 then body:SetWidth(w) end
    end)

    local sections, open = {}, {}   -- categories start open
    local Refresh

    local function addSection(key, label)
        local sec = { key = key, rows = {} }
        open[key] = true
        sec.band = CreateFrame("Button", nil, body)
        sec.band:SetSize(BAND_W, HEADER_H)
        local bg = sec.band:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.35, 0.35, 0.35, 0.35)
        sec.band:SetHighlightTexture("Interface/QuestFrame/UI-QuestTitleHighlight", "ADD")
        sec.band:SetScript("OnClick", function()
            open[key] = not open[key]
            Refresh()
        end)
        sec.label = sec.band:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
        sec.label:SetPoint("LEFT", 14, 0)
        sec.label:SetText(label)
        sec.arrow = sec.band:CreateTexture(nil, "ARTWORK")
        sec.arrow:SetPoint("RIGHT", -10, 0)
        sections[#sections + 1] = sec
        return sec
    end

    -- A row holding one control (no background: only the category bands are gray)
    local function add(sec, widget, height)
        local row = { widget = widget, h = height or 30 }
        sec.rows[#sec.rows + 1] = row
        return widget
    end

    -- Fixed at the bottom right of the window (it does not scroll), taller than a normal button
    local reset = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    reset:SetSize(240, 34)
    reset:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -16, 14)
    reset:SetText(L.RESET)
    reset:SetScript("OnClick", function() ns.ResetDB() end)

    function Refresh()
        local y = -8
        for _, sec in ipairs(sections) do
            y = y - 4
            sec.band:ClearAllPoints()
            sec.band:SetPoint("TOPLEFT", 8, y)
            SetArrow(sec.arrow, open[sec.key])
            y = y - HEADER_H - 2
            for i, row in ipairs(sec.rows) do
                if open[sec.key] then
                    row.widget:ClearAllPoints()
                    row.widget:SetPoint("TOPLEFT", 24, y - ROW_PAD)
                    row.widget:Show()
                    y = y - row.h
                else
                    row.widget:Hide()
                end
            end
        end
        y = y - 10
        body:SetHeight(-y + 10)
    end

    ---- Buffs
    local buffs = addSection("buffs", L.SEC_BUFFS)
    add(buffs, NewCheck(body, L.MINE_ONLY,
        function() return db.mineOnly end,
        function(v) db.mineOnly = v ns.RefreshAll() end, L.MINE_ONLY_TIP))
    add(buffs, NewCheck(body, L.CONSUMABLES,
        function() return db.showConsumables end,
        function(v) db.showConsumables = v ns.RefreshAll() end, L.CONSUMABLES_TIP))
    add(buffs, NewCheck(body, L.HIDE_GLOBAL,
        function() return db.hideGlobal end,
        function(v) db.hideGlobal = v ns.RefreshAll() end, L.HIDE_GLOBAL_TIP))
    add(buffs, NewStepper(body, L.MAX, "maxBuffs", 0, 40, 1))

    ---- Debuffs (the sound alert belongs here: it reacts to debuffs)
    local debuffs = addSection("debuffs", L.SEC_DEBUFFS)
    add(debuffs, NewCheck(body, L.DISPEL_MINE,
        function() return db.dispel == "mine" end,
        function(v) db.dispel = v and "mine" or "any" ns.RefreshAll() end, L.DISPEL_MINE_TIP))
    add(debuffs, NewCheck(body, L.BLINK,
        function() return db.blink end,
        function(v) db.blink = v ns.RefreshAll() end, L.BLINK_TIP))
    add(debuffs, NewStepper(body, L.MAX, "maxDebuffs", 0, 16, 1))
    add(debuffs, NewCheck(body, L.SOUND_ON,
        function() return db.soundOn end,
        function(v) db.soundOn = v end, L.SOUND_ON_TIP))
    local choice = NewChoice(body, L.SOUND_CHOICE, "soundChoice", ns.ALERT_COUNT,
        function(i) return L["SND_" .. i] end, function() PlayAlert(true) end, 160)
    local toggle = NewPlayPauseButton(choice, L.SOUND_TEST)
    toggle:SetPoint("LEFT", choice, "LEFT", 122, 0)
    toggle:SetScript("OnClick", TogglePreview)
    previewListeners.panel = toggle.setPlaying
    add(debuffs, choice, 34)
    add(debuffs, NewSlider(body, L.SOUND_VOLUME, "soundVolume", 0, 100, 5, pct, L.SOUND_VOLUME_TIP))
    add(debuffs, NewSlider(body, L.SOUND_INTERVAL, "soundInterval", 1, 10, 0.5, secs))


    ---- Icons
    local icons = addSection("icons", L.SEC_ICONS)
    add(icons, NewStepper(body, L.BUFF_SIZE, "buffSize", 10, 40, 1))
    add(icons, NewSlider(body, L.OFFSET_X, "offsetX", -50, 100, 0.5, plain, L.OFFSET_TIP))
    add(icons, NewSlider(body, L.OFFSET_Y, "offsetY", -50, 50, 0.5, plain, L.OFFSET_TIP))
    add(icons, NewCheck(body, L.TOOLTIPS,
        function() return db.tooltips end,
        function(v) db.tooltips = v end, L.TOOLTIPS_TIP))
    add(icons, NewSlider(body, L.PETSIZE, "petScale", 0.3, 1.5, 0.025, function(v) return string.format("%.2f", v) end, nil, nil, function() ns.ActualizarMascotas() end))
    add(icons, NewCheck(body, L.PARTYPETS,
        function() return db.partyPets ~= false end,
        function(v) db.partyPets = v ns.ActualizarMascotas() end, L.PARTYPETS_TIP))
    add(icons, NewCheck(body, L.CASTBARS,
        function() return db.castbars ~= false end,
        function(v) db.castbars = v ns.RefrescarDistribucionParty() end, L.CASTBARS_TIP))


    ---- Test
    local test = addSection("test", L.SEC_TEST)
    open.test = false   -- collapsed by default
    add(test, NewCheck(body, L.TEST_MODE,
        function() return ns.testMode end,
        function(v) ns.SetTest(v) end, L.TEST_MODE_TIP))
    add(test, NewStepper(body, L.TEST_BUFFS, "testBuffs", 0, 40, 1))
    add(test, NewStepper(body, L.TEST_DEBUFFS, "testDebuffs", 0, 16, 1))

    panel:SetScript("OnShow", function()
        for _, c in ipairs(controls) do c.refresh() end
        Refresh()
    end)
    panel:SetScript("OnHide", function()
        StopPreview()
    end)
    ns.RefreshControls = function()
        for _, c in ipairs(controls) do c.refresh() end
        Refresh()
    end
    Refresh()

    local category = Settings.RegisterCanvasLayoutCategory(panel, "Vanilla Party Buffs")
    Settings.RegisterAddOnCategory(category)
    categoryID = category:GetID()
end

---------------------------------------------------------------- modo de edición de WoW
-- In WoW's Edit Mode a check box turns the cast bar and pet samples on and off. The box lives in the panel shared with
-- the other addons of the same author (Libs/VPBEditPanel): one panel with a row for each one installed, or a panel of
-- its own when it is alone. Here the addon only says what its row does.
do
local registrado = false

-- the samples are shown while the box is on; they save themselves as they are moved
local function AplicarVistaEditor(mostrar)
    if mostrar then
        if not ns.modoColocacion and ns.StartPlacement and ns.StartPlacement() then ns.colocacionEditor = true end
    elseif ns.modoColocacion and ns.colocacionEditor then
        ns.colocacionEditor = nil
        ns.EndPlacement(true)
    end
end

local function Entrar()
    if not db or ns.editorWoWActivo or InCombatLockdown() then return end
    ns.editorWoWActivo = true
    if ns.RefrescarDistribucionParty then ns.RefrescarDistribucionParty() end
end

local function Salir()
    if not ns.editorWoWActivo then return end
    if ns.modoColocacion and ns.colocacionEditor then
        ns.colocacionEditor = nil
        ns.EndPlacement(true)
    end
    ns.editorWoWActivo = nil
    if ns.RefrescarDistribucionParty then ns.RefrescarDistribucionParty() end
end

function ns.InicializarModoEdicion()
    if registrado or not VPBEditPanel then return end
    registrado = true
    VPBEditPanel:Register("VanillaPartyBuffs", {
        title = "Vanilla Party Buffs", tip = L.EDIT_MODE_TIP, order = 2,
        get = function() return db.mostrarEnEditor ~= false end,
        set = function(valor) db.mostrarEnEditor = valor end,
        apply = AplicarVistaEditor,
        onEnter = Entrar, onExit = Salir,
    })
end
end

---------------------------------------------------------------- the game's party layout
-- Whenever the game lays out the party frames (a member joins or leaves, the group is reordered...) it writes the positions
-- of the member frames and undoes our spacing. These post hooks put our spacing back right after each of those writes, in
-- the same call, so the frames never get drawn packed together. The check on every frame stays as a second net.
do
local applying, hooked = false, false

local function PutSpacingBack(name)
    -- (a layout the game runs in combat cannot be undone until the fight ends: counted, so the log can tell)
    if ML.active and InCombatLockdown() then ML.Count("game:" .. name .. " IN COMBAT") end
    if applying or InCombatLockdown() or ns.editorWoWActivo or not db or not ReposicionPermitida() then return end
    applying = true   -- (what we move could make the game call these again)
    pendingSpacing = true
    if ML.active then ML.Count("game:" .. name) end
    pcall(ApplySpacing, false, "hook:" .. name)
    pcall(SincronizarContenedores)
    applying = false
end

function ns.EngancharPartyFrame()
    if hooked or not PartyFrame then return end
    hooked = true
    for _, name in ipairs({ "Layout", "InitializePartyMemberFrames", "UpdatePartyFrames" }) do
        if type(PartyFrame[name]) == "function" then pcall(hooksecurefunc, PartyFrame, name, function() PutSpacingBack(name) end) end
    end
end
end

---------------------------------------------------------------- init
function ns.ResetDB()
    if InCombatLockdown() then
        print("|cff33ff99Vanilla Party Buffs|r: " .. L.RESET_COMBAT)
        return
    end
    StopPreview()
    RestoreVolume()
    for clave, predeterminado in pairs(DEFAULTS) do db[clave] = predeterminado end
    if ns.RefreshControls then ns.RefreshControls() end
    if ns.RefrescarDistribucionParty then ns.RefrescarDistribucionParty() end
    ns.RefreshAll()
end

local function CargarConfiguracionPersonaje()
    local anterior = type(VanillaPartyBuffsDB) == "table" and VanillaPartyBuffsDB or nil
    if type(VanillaPartyBuffsPersonajeDB) ~= "table" then
        -- La configuración compartida se conserva como respaldo y solo se importa una vez.
        if anterior and not anterior.migracionPersonajeRealizada then
            VanillaPartyBuffsPersonajeDB = CopyTable(anterior)
        else
            VanillaPartyBuffsPersonajeDB = {}
        end
    end
    if anterior then anterior.migracionPersonajeRealizada = true end
    return VanillaPartyBuffsPersonajeDB
end

local function Init()
    db = CargarConfiguracionPersonaje()
    ns.db = db
    Pets.SetDB(db)
    ns.EngancharPartyFrame()
    for k, v in pairs(DEFAULTS) do
        if db[k] == nil then db[k] = v end
    end
    -- the pet frame is a copy of the player's own one now: its size starts again from the new default, once
    if (db.petScaleVersion or 0) < 2 then
        db.petScale, db.petX, db.petY = DEFAULTS.petScale, DEFAULTS.petX, DEFAULTS.petY
        db.petScaleVersion = 2
    end
    -- layout v3: new default offsets (5, 2), so older saved offsets are reset once
    if (db.layoutVersion or 1) < 3 then
        db.offsetX, db.offsetY = DEFAULTS.offsetX, DEFAULTS.offsetY
        db.perRow = nil
        db.layoutVersion = 3
    end
    -- layout v4: default vertical offset is 3; only that value is reset, once
    if (db.layoutVersion or 1) < 4 then
        db.offsetY = DEFAULTS.offsetY
        db.layoutVersion = 4
    end
    -- layout v5: default icon size is 17; only that value is reset, once
    if (db.layoutVersion or 1) < 5 then
        db.buffSize = DEFAULTS.buffSize
        db.layoutVersion = 5
    end
    -- layout v6: default vertical offset is 2.5; only that value is reset, once
    if (db.layoutVersion or 1) < 6 then
        db.offsetY = DEFAULTS.offsetY
        db.layoutVersion = 6
    end
    -- layout v7: default alert volume is 20; only that value is reset, once
    if (db.layoutVersion or 1) < 7 then
        db.soundVolume = DEFAULTS.soundVolume
        db.layoutVersion = 7
    end
    -- layout v8: consumables are shown by default; the saved value is reset once
    if (db.layoutVersion or 1) < 8 then
        db.showConsumables = DEFAULTS.showConsumables
        db.layoutVersion = 8
    end
    -- layout v9: alert sound defaults are volume 10 and repeat every 6 s; reset once
    if (db.layoutVersion or 1) < 9 then
        db.soundVolume = DEFAULTS.soundVolume
        db.soundInterval = DEFAULTS.soundInterval
        db.layoutVersion = 9
    end
    -- layout v10: the sound list was cut down to Zug zug + peon lines; start from the first
    if (db.layoutVersion or 1) < 10 then
        db.soundChoice = 1
        db.layoutVersion = 10
    end
    RestoreVolume()
    ns.SetLocale(db.lang)
    BuildPanel()
    ns.InicializarModoEdicion()
    ns.RefreshAll()
end

local events = CreateFrame("Frame")
local revisionGrupo = 0
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
events:RegisterEvent("PLAYER_LOGOUT")
events:RegisterEvent("SPELLS_CHANGED")
events:RegisterUnitEvent("UNIT_AURA", "player", "party1", "party2", "party3", "party4")
events:SetScript("OnEvent", function(_, event, unit)
    if event == "PLAYER_LOGIN" then
        Init()
    elseif not db then
        return
    elseif event == "SPELLS_CHANGED" then
        ns.SpellsChanged()
        ns.RefreshAll()
    elseif event == "PLAYER_LOGOUT" then
        RestoreVolume()
    elseif event == "UNIT_AURA" then
        for i = 1, 4 do
            if unit == "party" .. i or UnitFor(i) == unit then dirty[i] = true end
        end
    else
        if ns.editorWoWActivo then
            pendingSpacing = true
            for indice = 1, 4 do dirty[indice] = true end
            return
        end
        -- Esperar un cuadro permite que el juego termine de reconstruir los anclajes del grupo.
        revisionGrupo = revisionGrupo + 1
        local revision = revisionGrupo
        ns.reconstruccionPartyHasta = GetTime() + 3
        pendingSpacing = true
        ns.RefreshAll()
        C_Timer.After(0, function()
            if db and revision == revisionGrupo then
                pendingSpacing = true
                ns.RefreshAll()
                ns.ActualizarAurasParty()
                ApplySpacing(false)
                SincronizarContenedores()
            end
        end)
        for _, retraso in ipairs({ 0.5, 1.5, 3, 6 }) do
            C_Timer.After(retraso, function()
                if db and revision == revisionGrupo and not ns.editorWoWActivo then
                    for indice = 1, 4 do dirty[indice] = true end
                    pendingSpacing = true
                end
            end)
        end
    end
end)
ns.Envolver(events, "OnEvent", "evento")
ns.Envolver(driver, "OnUpdate", "driver total")

SLASH_VANILLAPARTYBUFFS1 = "/vpb"
SLASH_VANILLAPARTYBUFFS2 = "/vanillapartybuffs"
SlashCmdList.VANILLAPARTYBUFFS = function(msg)
    if not db then return end
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    local mode = msg:match("^dispel%s+(%a+)$")
    local prefix = "|cff33ff99Vanilla Party Buffs|r: "
    if mode == "any" or mode == "mine" then
        db.dispel = mode
        ns.RefreshAll()
        print(prefix .. (mode == "any" and L.DISPEL_ANY_SET or L.DISPEL_MINE_SET))
    elseif msg:match("^perf") then
        ns.Perf(prefix, msg:match("^perf%s*(%d*)$"))
    elseif msg == "debug" then
        local function show(v)
            if issecret(v) then return "<secret>" end
            return tostring(v)
        end
        for i = 1, 4 do
            local unit = UnitFor(i)
            if UnitExists(unit) then
                local list = EnumAuras(unit, FILTER_HELPFUL)
                local mySet = MyBuffSetFor(unit)
                print(prefix .. unit .. ": " .. (list and (#list .. " helpful auras") or "auras not readable now"))
                for k, d in ipairs(list or {}) do
                    local id = d.auraInstanceID
                    GameTooltip:SetOwner(UIParent, "ANCHOR_NONE")
                    local r1 = TryTip(GameTooltip.SetUnitBuffByAuraInstanceID, unit, id)
                    local r2 = TryTip(GameTooltip.SetUnitAuraByAuraInstanceID, unit, id, FILTER_HELPFUL)
                    local r3 = (d.spellId and not issecret(d.spellId)) and TryTip(GameTooltip.SetSpellByID, d.spellId) or false
                    GameTooltip:Hide()
                    print(("  tooltip #%d  byInstance=%s byInstance2=%s bySpell=%s"):format(k, tostring(r1), tostring(r2), tostring(r3)))
                    print(("  %s id=%s src=%s -> %s"):format(show(d.name), show(d.spellId), show(d.sourceUnit),
                        AcceptBuff(unit, d, mySet) and "SHOWN" or "hidden"))
                end
            end
        end
    elseif msg == "dump" then
        local lines = {}
        local function val(v)
            if issecret(v) then return "<secret>" end
            local t = type(v)
            if t == "table" or t == "function" or t == "userdata" then return "<" .. t .. ">" end
            return tostring(v)
        end
        lines[#lines + 1] = ("time=%s hideGlobal=%s mineOnly=%s test=%s"):format(
            date("%H:%M:%S"), tostring(db.hideGlobal), tostring(db.mineOnly), tostring(ns.testMode))
        for i = 1, 4 do
            local unit = UnitFor(i)
            local m = GetMember(i)
            lines[#lines + 1] = ("member %d unit=%s shown=%s exists=%s"):format(i, unit,
                tostring(m and m:IsShown()), tostring(UnitExists(unit)))
            if m and UnitExists(unit) then
                for _, filter in ipairs({ FILTER_HELPFUL, FILTER_MY_BUFFS }) do
                    local list = EnumAuras(unit, filter)
                    lines[#lines + 1] = ("  filter=%s -> %s auras"):format(filter, list and #list or "unreadable")
                    for k, d in ipairs(list or {}) do
                        local keys = {}
                        for key in pairs(d) do keys[#keys + 1] = tostring(key) end
                        table.sort(keys)
                        local parts = {}
                        for _, key in ipairs(keys) do parts[#parts + 1] = key .. "=" .. val(d[key]) end
                        lines[#lines + 1] = ("    #%d %s | readableName=%s global=%s accepted=%s"):format(k,
                            table.concat(parts, "; "), tostring(ReadableName(d)), tostring(IsGlobalBuff(d)),
                            tostring(AcceptBuff(unit, d, MyBuffSetFor(unit))))
                    end
                end
            end
        end
        db.dump = lines
        print(prefix .. "dump saved (" .. #lines .. " lines). Type /reload to write it to disk.")
    elseif msg == "sound" then
        PlayAlert(true)
    elseif msg:match("^[xy]%s+%-?[%d%.]+$") then
        -- exact decimal offsets: /vpb y 3.4   /vpb x 5.5
        local axis, v = msg:match("^([xy])%s+(%-?[%d%.]+)$")
        v = tonumber(v)
        if v then
            db[axis == "x" and "offsetX" or "offsetY"] = v
            for _, c in ipairs(controls) do c.refresh() end
            ns.RefreshAll()
            print(prefix .. ("offset %s = %s"):format(axis, tostring(v)))
        end
    elseif msg == "tipdebug" then
        ns.tipDebug = not ns.tipDebug
        print(prefix .. "tooltip debug " .. (ns.tipDebug and "ON" or "OFF"))
    elseif msg == "test" then
        ns.SetTest(not ns.testMode)
        for _, c in ipairs(controls) do c.refresh() end
        print(prefix .. (ns.testMode and L.TEST_ON or L.TEST_OFF))
    elseif msg == "petdebug" then
        ns.VolcarMarcoMascota()
    elseif msg:match("^movelog") then
        local arg = msg:match("^movelog%s*(.-)$")
        if arg == "" then
            if ML.active then ML.Off() else ML.On() end
            print(prefix .. "movement log " .. (ML.active and "on" or "off"))
        elseif arg == "chat" then
            print(prefix .. "movement log in the chat: " .. (ML.ToggleEcho() and "on" or "off"))
        elseif arg:match("^show") then
            ML.Show(tonumber(arg:match("show%s*(%d+)")) or 30)
        elseif arg == "stats" then
            ML.Stats()
        elseif arg == "clear" then
            ML.Clear()
        end
    elseif msg == "move" then
        if ns.EnterPlacement then ns.EnterPlacement() end
    elseif msg == "reset" then
        ns.ResetDB()
        print(prefix .. L.RESET_DONE)
    elseif msg == "help" or msg == "?" then
        print(prefix .. L.USAGE)
    elseif ns.OpenUI then
        ns.OpenUI()   -- the window with the shared look
    elseif categoryID then
        Settings.OpenToCategory(categoryID)
    end
end
