--[[
Vanguard Dancer know-how (1.7.0, his request 2026-12-06: "create a dnc profile for vanguard" from BG Wiki's Community
Dancer Guide and FFXIAH's "The Last Dance III"). Used by the action engine (vg_actions) for the DNC job list in vg_jobs:

  finishing moves   how many I hold (the buff icons Finishing Move 1-5 / (6+))
  steps             each Step's Daze on each mob, read from the game's own "is afflicted with ... Daze (lv.N)" messages:
                    a Step is due on a new mob, while the Daze is under its top level (10), and again before it runs
                    out (it lasts 1 minute, each Step adds 30 s, at most 2 minutes)
  Healing Waltz     the party member (within 20') carrying an ailment it removes
  Divine Waltz      how many party members within its 10' reach are under an HP %
Only reads game data; sends nothing.
]]

local util = require('vg_util')

local dancer = {}

local function now() return os.clock() end

-- Finishing Move 1-5 and (6+) (res.buffs 381-385, 588)
local FM = { [381] = 1, [382] = 2, [383] = 3, [384] = 4, [385] = 5, [588] = 6 }
-- (Grand Pas: Flourishes cost no finishing moves while it is up - as if I held plenty, 1.13.0)
local GRAND_PAS = 507
function dancer.grand_pas(buffs) return util.has_buff(buffs, GRAND_PAS) and true or false end
function dancer.fm(player)
    if player and player.buffs and dancer.grand_pas(player.buffs) then return 6 end
    local n = 0
    for _, id in ipairs((player and player.buffs) or {}) do
        if FM[id] and FM[id] > n then n = FM[id] end
    end
    return n
end

-- Step -> its Daze (action messages 519 Lethargic / 520 Sluggish / 521 Weakened / 591 Bewildered, param = level)
dancer.DAZE = { ['Quickstep'] = 'lethargic', ['Box Step'] = 'sluggish', ['Stutter Step'] = 'weakened', ['Feather Step'] = 'bewildered' }
local DAZE_MSG = { [519] = 'lethargic', [520] = 'sluggish', [521] = 'weakened', [591] = 'bewildered' }
dancer.MAX_LEVEL = 10        -- (main job Dancer; BG Wiki Step / Daze)
dancer.REFRESH = 30          -- step again when this many seconds are left
local daze = {}              -- [mob id] = { [kind] = { lv = , ends = , t = } }

function dancer.on_action(act, player)
    if not act or not player or act.actor_id ~= player.id then return end
    for _, tg in ipairs(act.targets or {}) do
        for _, a in ipairs(tg.actions or {}) do
            local kind = DAZE_MSG[a.message]
            if kind then
                daze[tg.id] = daze[tg.id] or {}
                local d, t = daze[tg.id][kind], now()
                local left = d and d.ends > t and (d.ends - t) or 0
                -- first Step: 1 minute; each further Step: +30 s, capped at 2 minutes (BG Wiki)
                local ends = left > 0 and math.min(t + 120, d.ends + 30) or (t + 60)
                daze[tg.id][kind] = { lv = tonumber(a.param) or 1, ends = ends, t = t }
            end
        end
    end
    -- old mobs out (a long session fights hundreds)
    local n = 0
    for id, kinds in pairs(daze) do
        n = n + 1
        local alive = false
        for _, d in pairs(kinds) do if d.ends > now() then alive = true end end
        if not alive then daze[id] = nil end
    end
end

-- Is this Step due on this mob?
function dancer.step_due(step_name, mob_id)
    local kind = dancer.DAZE[step_name]
    if not kind or not mob_id then return true end
    local d = daze[mob_id] and daze[mob_id][kind]
    if not d or d.ends <= now() then return true end                -- none yet, or it ran out
    if d.lv < dancer.MAX_LEVEL then return true end                  -- still climbing
    return d.ends - now() <= dancer.REFRESH                           -- capped: only to keep it from running out
end

-- A Step action by what it is for (1.13.0). fm = finishing moves held; other_on = the after_step action is switched on.
-- refill: a Step that is there for the finishing moves (Feather Step) - with that few left, or to keep its Daze from running
-- out. refill_at_cap: a capped Daze still gives one move - worth 100 TP only with that few left.
function dancer.step_wanted(a, mob_id, fm, other_on)
    if a.after_step and other_on and dancer.level(a.after_step[2], mob_id) < dancer.MAX_LEVEL then return false end
    local lv = dancer.level(a.name, mob_id)
    local top = lv >= dancer.MAX_LEVEL
    if a.refill then
        return fm <= a.refill or (lv > 0 and dancer.left(a.name, mob_id) <= dancer.REFRESH)
    end
    if top and a.refill_at_cap and fm <= a.refill_at_cap then return true end
    return dancer.step_due(a.name, mob_id)
end

function dancer.left(step_name, mob_id)
    local d = daze[mob_id or 0] and daze[mob_id][dancer.DAZE[step_name] or '']
    return d and math.max(0, d.ends - now()) or 0
end

function dancer.level(step_name, mob_id)
    local d = daze[mob_id or 0] and daze[mob_id][dancer.DAZE[step_name] or '']
    return d and d.ends > now() and d.lv or 0
end

function dancer.reset() daze = {} end

-- What Healing Waltz removes (BG Wiki Healing Waltz: what Erase removes, and Curse, paralysis, blindness, poison, disease,
-- plague, silence - not enemy Bard songs, Petrification, Doom, Amnesia, Helix). Names as res.buffs spells them.
local WALTZ_ERASE = { 'poison', 'paralysis', 'blindness', 'silence', 'disease', 'plague', 'slow', 'weight', 'bind',
    'addle', 'bio', 'dia', 'burn', 'frost', 'choke', 'rasp', 'shock', 'drown', 'flash', 'attack down', 'defense down',
    'accuracy down', 'evasion down', 'magic atk. down', 'magic def. down', 'magic acc. down', 'magic evasion down',
    'max hp down', 'max mp down', 'str down', 'dex down', 'vit down', 'agi down', 'int down', 'mnd down', 'chr down' }
local erase_ids
local function erase_set()
    if erase_ids then return erase_ids end
    erase_ids = {}
    for _, n in ipairs(WALTZ_ERASE) do
        local id = util.buff_id(n)
        if id then erase_ids[id] = n end
    end
    erase_ids[9] = 'curse'                -- (two buffs are called curse: 9 is the one a Holy Water takes off, 1.13.0)
    return erase_ids
end
function dancer.removable(buffs)
    local set = erase_set()
    for _, id in ipairs(buffs or {}) do
        if set[id] then return set[id] end
    end
    return nil
end

-- The first party member (me first) within 20' with something Healing Waltz takes off: name, its buff list, the ailment.
function dancer.ailing(ctx)
    local p = ctx.player
    local what = dancer.removable(p.buffs)
    if what then return '<me>', p.buffs, what end
    for _, m in ipairs(ctx.party_members(20)) do
        if m.name ~= p.name and (m.hpp or 0) > 0 then
            local bl = ctx.buffs_of(m, p)
            what = bl and dancer.removable(bl)
            if what then return m.name, bl, what end
        end
    end
    return nil
end

-- Party members within reach (Divine Waltz: 10') whose HP % is under 'below'.
function dancer.hurt_count(ctx, below, reach)
    local n = 0
    for _, m in ipairs(ctx.party_members(reach or 10)) do
        if (m.hpp or 0) > 0 and m.hpp < below then n = n + 1 end
    end
    return n
end

return dancer
