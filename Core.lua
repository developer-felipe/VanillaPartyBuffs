-- Small helpers shared by every file of the addon, in one place instead of copied around.
-- Midnight-era client: values of auras, casts and the geometry of Blizzard's frames can be "secret" in combat.
-- We never compare or do math on them; they are only handed to widgets. These helpers are the safe ways to read them.
local _, ns = ...

local util = {}
ns.util = util

-- true for a secret value (false everywhere the API does not exist)
util.issecret = issecretvalue or function() return false end
local issecret = util.issecret

-- smooth step used by every animation of the addon: 0 -> 0, 1 -> 1, gentle at both ends
function util.SuavizarProgreso(progreso)
    return progreso * progreso * (3 - 2 * progreso)
end

-- a number from a region (GetLeft, GetWidth...), or nil when it is secret or not a usable number
function util.MedidaPublica(region, metodo)
    if not region or not region[metodo] then return nil end
    local valor = region[metodo](region)
    if not issecret(valor) and type(valor) == "number" and valor == valor and valor > -math.huge and valor < math.huge then return valor end
    return nil
end

-- the frame of the party member in slot i
function util.GetMember(i)
    return PartyFrame and PartyFrame["MemberFrame" .. i]
end

-- the unit token that frame shows
function util.UnitFor(i)
    local m = util.GetMember(i)
    local u = m and m.unit
    if type(u) == "string" and not issecret(u) then return u end
    return "party" .. i
end
