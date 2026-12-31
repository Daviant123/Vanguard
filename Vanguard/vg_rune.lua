--[[
Vanguard: Rune Fencer (1.12.2; his "do all the vanguard and gsd fixes", 2026-12-31, after the research in
reports\Rune Fencer play for Vanguard.md). What good Rune Fencers do, as the guides and players describe it:

  Runes     three runes of the right element (a rune resists the element its own element beats: Ignis -> ice,
            Unda -> fire, Tellus -> thunder ...). The element: the Job tab's pick, or Auto - the boss table below,
            then what the battle target last readied or cast, then the monster family, then the default (Tellus).
            Bosses that change element (Aminon, Degei, Leshonn / Gartell, Bumba) get new runes when it changes.
            Runes about to run out (5:00 each) are put up again. As a sub job: two.
  Wards     Vallation / Valiance / Pflug only with all the runes up (three as RUN): stronger, and normal dispels can't
            take them. Not before the fight: after the first Flash. Valiance when 3+ party members are within 14',
            otherwise Vallation, never one over the other.
  Burst     Gambit, then Rayke, on three runes of the burst element - never an element the target absorbs (that
            heals it); then back to the defending runes. Auto: when a BLM, SCH or GEO is in the party.
  Reactions Liement when the target readies a big move of an element the runes resist; One for All for a big area
            move or the party under 40 %; Elemental Sforzo for a few named moves (Aminon's Bane of Tartarus).
  Gap       on encumbrance bosses (Arebati, Marmorkrebs) spells go only in the 2.5 s after a TP move.

Only normal game commands (/ja, /ma); the monster's "readies" / casting messages are read, nothing is sent.
]]

local util = require('vg_util')

local rune = {}
local S, state, h

local function now() return os.clock() end

rune.IDS = { Ignis = 523, Gelus = 524, Flabra = 525, Tellus = 526, Sulpor = 527, Unda = 528, Lux = 529, Tenebrae = 530 }
rune.NAMES = { 'Ignis', 'Gelus', 'Flabra', 'Tellus', 'Sulpor', 'Unda', 'Lux', 'Tenebrae' }
-- defending: the rune that resists an element; attacking: the rune that deals it
rune.FOR = { fire = 'Unda', ice = 'Ignis', wind = 'Gelus', earth = 'Flabra', thunder = 'Tellus', water = 'Sulpor', light = 'Tenebrae', dark = 'Lux' }
rune.DEALING = { fire = 'Ignis', ice = 'Gelus', wind = 'Flabra', earth = 'Tellus', thunder = 'Sulpor', water = 'Unda', light = 'Lux', dark = 'Tenebrae' }
rune.RESISTS, rune.DEALS = {}, {}
for el, r in pairs(rune.FOR) do rune.RESISTS[r] = el end
for el, r in pairs(rune.DEALING) do rune.DEALS[r] = el end
local ELEMENT = { [0] = 'fire', 'ice', 'wind', 'earth', 'thunder', 'water', 'light', 'dark' }
local BAR = { fire = 'Barfire', ice = 'Barblizzard', wind = 'Baraero', earth = 'Barstone', thunder = 'Barthunder', water = 'Barwater' }

-- Named bosses (the research's tables: FFXIAH Destiny's Device #3736533 for Sortie, BG Wiki for Odyssey).
--   rune: what to hold; rotates: follow the element it uses now; absorb: elements it absorbs ('current' = the one
--   it uses now); gap: an encumbrance boss (cast only right after its TP moves)
rune.BOSS = {
    ['ghatjot'] = { rune = 'Sulpor', absorb = { 'water' } },
    ['dhartok'] = { rune = 'Sulpor', absorb = { 'water' } },
    ['leshonn'] = { rune = 'Tellus', rotates = true, absorb = { 'wind', 'thunder' } },
    ['gartell'] = { rune = 'Tellus', rotates = true, absorb = { 'wind', 'thunder' } },
    ['skomora'] = { rune = 'Tellus', absorb = { 'dark' } },
    ['triboulex'] = { rune = 'Tellus', absorb = { 'dark' } },
    ['degei'] = { rune = 'Flabra', absorb = { 'current' } },                  -- (vs its Slow: "Haste2 rarely survives")
    ['aminon'] = { rune = 'Lux', rotates = true, absorb = { 'current' } },
    ['ngai'] = { rune = 'Sulpor', absorb = { 'water' } },
    ['arebati'] = { rune = 'Ignis', gap = true },
    ['kalunga'] = { rune = 'Unda' },
    ['ongo'] = { rune = 'Tellus' },
    ['xevioso'] = { rune = 'Gelus', absorb = { 'wind' } },
    ['bumba'] = { rune = 'Tellus', rotates = true, absorb = { 'current' } },
    ['marmorkrebs'] = { rune = 'Sulpor', gap = true },
}
-- monster families (Dynamis Divergence wave 2, FFXIAH "Dyna-D strategy for new groups")
rune.FAMILY = { { 'orc', 'Unda' }, { 'quadav', 'Sulpor' }, { 'yagudo', 'Gelus' }, { 'goblin', 'Unda' } }
-- TP moves by name first (Aminon's, BG Wiki), then words in the name
rune.MOVES = { ['demonfire'] = 'fire', ['torrential pain'] = 'water', ['frozen blood'] = 'ice', ['ensepulcher'] = 'earth',
               ['ceaseless surge'] = 'thunder', ['blast of reticence'] = 'wind' }
local WORDS = {
    { 'fire', { 'fire', 'flame', 'blaze', 'burn', 'inferno', 'magma', 'searing', 'ember', 'scorch', 'pyro', 'heat' } },
    { 'ice', { 'ice', 'icy', 'frost', 'blizzard', 'frozen', 'glacial', 'freez', 'hail', 'snow', 'cold' } },
    { 'wind', { 'wind', 'gust', 'aero', 'cyclone', 'tornado', 'whirl', 'gale', 'typhoon' } },
    { 'earth', { 'earth', 'stone', 'rock', 'quake', 'sand', 'landslide', 'tremor' } },
    { 'thunder', { 'thunder', 'lightning', 'bolt', 'shock', 'spark', 'volt', 'electr', 'static' } },
    { 'water', { 'water', 'aqua', 'tidal', 'torrent', 'flood', 'deluge', 'hydro', 'tsunami' } },
    { 'light', { 'holy', 'radiant', 'divine', 'light' } },
    { 'dark', { 'dark', 'shadow', 'abyss', 'void', 'nether', 'gloom', 'umbra', 'tartarus' } },
}
-- Elemental Sforzo (magic immunity, a 1-hour ability): only these moves
rune.SFORZO = { ['bane of tartarus'] = true }

function rune.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
    S.run = S.run or {}
    for k, v in pairs({ rune = 'auto', default = 'Tellus', burst = 'auto', burst_rune = 'auto', cor_reset = false }) do
        if S.run[k] == nil then S.run[k] = v end
    end
    state.run_seen = state.run_seen or {}       -- [mob id] = { element, at }
    state.run_casts = state.run_casts or {}     -- the runes I put up, oldest first: { name, at }
    state.run_done = state.run_done or {}       -- [mob id] = when its last TP move finished
end

------------------------------------------------------------------------
-- reading what the monster does
------------------------------------------------------------------------
function rune.move_element(name)
    local n = tostring(name or ''):lower()
    if rune.MOVES[n] then return rune.MOVES[n] end
    for _, e in ipairs(WORDS) do
        for _, w in ipairs(e[2]) do
            if n:find(w, 1, true) then return e[1] end
        end
    end
    return nil
end

local function boss_of(mob)
    if not mob or not mob.name then return nil end
    local n = mob.name:lower()
    if rune.BOSS[n] then return rune.BOSS[n] end
    for key, b in pairs(rune.BOSS) do
        if n:find(key, 1, true) then return b end
    end
    return nil
end
rune.boss_of = boss_of

local function is_bt(actor)
    local bt = windower.ffxi.get_mob_by_target('bt')
    return bt and actor and bt.id == actor.id
end

-- a monster readied a TP move (Vanguard's action event, category 7)
function rune.on_readies(actor, move_name, target_id)
    if not actor or not state then return end
    local el = rune.move_element(move_name)
    if el and is_bt(actor) then state.run_seen[actor.id] = { element = el, at = now() } end
    local name = tostring(move_name or ''):lower()
    local boss = boss_of(actor)
    local me = windower.ffxi.get_mob_by_target('me')
    -- a big move: a named boss's elemental move, or anything Sforzo is for
    if is_bt(actor) and ((boss and el) or rune.SFORZO[name]) then
        state.run_big = { id = actor.id, element = el, name = name, me = me and target_id == me.id, untl = now() + 4 }
    end
end

-- a monster started casting (category 8): the spell's element
function rune.on_cast(actor, spell)
    if not actor or not spell or not state then return end
    local el = ELEMENT[spell.element]
    if el and is_bt(actor) then state.run_seen[actor.id] = { element = el, at = now() } end
end

-- its move went off (category 11) or was interrupted
function rune.on_done(actor_id)
    if not state then return end
    state.run_done[actor_id] = now()
    if state.run_big and state.run_big.id == actor_id then state.run_big = nil end
end

------------------------------------------------------------------------
-- runes held
------------------------------------------------------------------------
function rune.count(buffs, name)
    local n = 0
    for _, id in pairs(buffs or {}) do
        if (name and id == rune.IDS[name]) or (not name and id >= 523 and id <= 530) then n = n + 1 end
    end
    return n
end

-- how many runes this character can hold: 3 as RUN (level 65+), 2 as a sub job (35+), else 1
function rune.max(p)
    if not p then return 0 end
    if p.main_job == 'RUN' then
        local lv = p.main_job_level or 99
        return lv >= 65 and 3 or lv >= 35 and 2 or 1
    elseif p.sub_job == 'RUN' then
        return (p.sub_job_level or 0) >= 35 and 2 or 1
    end
    return 0
end

local function seen_element(mob, within)
    local s = mob and state.run_seen[mob.id]
    if s and now() - s.at <= (within or 120) then return s.element end
    return nil
end

local function valid_rune(n)
    for _, r in ipairs(rune.NAMES) do if r:lower() == tostring(n or ''):lower() then return r end end
    return nil
end

-- the runes to defend with, as a list (one name per rune held)
function rune.defense(mob)
    local pick = tostring(S.run.rune or 'auto')
    if pick:lower() ~= 'auto' and pick ~= '' then
        local list = {}
        for _, n in ipairs(util.split(pick, '+')) do list[#list + 1] = valid_rune(util.trim(n)) end
        if #list > 0 then
            while #list < 3 do list[#list + 1] = list[#list] end
            return list, 'picked'
        end
    end
    local one, why
    local boss = boss_of(mob)
    local seen = seen_element(mob, boss and boss.rotates and 60 or 120)
    if boss and boss.rotates and seen then one, why = rune.FOR[seen], ('%s uses %s'):format(mob.name, seen)
    elseif boss then one, why = boss.rune, mob.name
    elseif seen then one, why = rune.FOR[seen], ('it uses %s'):format(seen)
    elseif mob and mob.name then
        local n = mob.name:lower()
        for _, f in ipairs(rune.FAMILY) do
            if n:find('%f[%a]' .. f[1]) then one, why = f[2], f[1] break end
        end
    end
    one = one or valid_rune(S.run.default) or 'Tellus'
    return { one, one, one }, why or 'default'
end

-- does the target absorb this element (Lunge / Gambit / Rayke into it would heal it)?
function rune.absorbs(mob, element)
    local boss = boss_of(mob)
    if not boss or not boss.absorb or not element then return false end
    for _, a in ipairs(boss.absorb) do
        if a == element then return true end
        if a == 'current' and seen_element(mob, 60) == element then return true end
    end
    return false
end

-- the rune to burst with (Gambit / Rayke): the Job tab's pick, or the defending rune when its element is safe
function rune.attack(mob)
    local pick = valid_rune(S.run.burst_rune)
    local r = pick or rune.defense(mob)[1]
    if rune.absorbs(mob, rune.DEALS[r]) then return nil end
    return r
end

local function party_has(jobs_set)
    local mj = (package.loaded.vg_mages and package.loaded.vg_mages.jobs) or {}
    local p = windower.ffxi.get_player()
    for _, m in ipairs(h.party_members(30)) do
        if not p or m.name ~= p.name then
            if jobs_set[mj[m.name:lower()] or ''] then return true end
        end
    end
    return false
end
rune.party_has = party_has

function rune.burst_on()
    local b = tostring(S.run.burst or 'auto'):lower()
    if b == 'on' then return true end
    if b == 'off' then return false end
    return party_has({ BLM = true, SCH = true, GEO = true })
end

-- is this Rune Fencer action switched on in the job setup?
local function on(ctx, id)
    local eng, jobs = package.loaded.vg_actions, package.loaded.vg_jobs
    local pr = ctx.state and ctx.state.profile
    if not eng or not jobs or not pr or not eng.enabled then return true end
    for _, a in ipairs(jobs.actions_for('RUN')) do
        if a.id == id then return eng.enabled(a, pr) end
    end
    return false
end
rune.on = on

local function ja_ready(name)
    local ja = util.ability(name)
    return ja and util.ability_ready(ja), ja
end

-- Burst steps: 'gambit' (3 attack runes, then Gambit), 'rayke' (3 fresh attack runes, then Rayke), or nil (defend)
function rune.phase(ctx, mob)
    if not mob or not ctx.party_engaged(ctx.player) or not rune.burst_on() then return nil end
    local atk = rune.attack(mob)
    if not atk then return nil end
    if on(ctx, 'gambit') and ja_ready('Gambit') and not ctx.recently('act:gambit', 20) then return 'gambit', atk end
    if on(ctx, 'rayke') and ja_ready('Rayke') and (ctx.recently('act:gambit', 90) or not on(ctx, 'gambit')) then return 'rayke', atk end
    return nil
end

-- the runes wanted right now
function rune.wanted(ctx, mob)
    local ph, atk = rune.phase(ctx, mob)
    if ph then return { atk, atk, atk }, ph end
    return rune.defense(mob)
end

-- which rune to put up next (nil: the runes are right)
function rune.next(ctx, mob)
    local p = ctx.player
    local max = rune.max(p)
    if max == 0 then return nil end
    local want = rune.wanted(ctx, mob)
    -- forget runes no longer up (spent by Lunge / Gambit / Rayke, or worn off)
    local total = rune.count(p.buffs)
    local casts = state.run_casts
    for i = #casts, 1, -1 do if now() - casts[i].at > 300 then table.remove(casts, i) end end
    while #casts > total do table.remove(casts, 1) end
    local need = {}
    for i = 1, max do need[want[i]] = (need[want[i]] or 0) + 1 end
    for i = 1, max do
        local n = want[i]
        if rune.count(p.buffs, n) < need[n] then return n end
    end
    -- all there: put up again the one about to run out (under 20 s of its 5:00 left)
    local oldest = casts[1]
    if oldest and now() - oldest.at > 280 and need[oldest.name] then return oldest.name end
    return nil
end

-- the 'run' kinds of action (vg_actions): 'runes' keeps them; 'bar' a barspell of the target's element
function rune.try(a, ctx)
    local p = ctx.player
    if a.name == 'runes' then
        if ctx.amnesia(p) then return false end
        local mob = ctx.battle_target and ctx.battle_target()
        local name = rune.next(ctx, mob)
        if not name then return false end
        local ready, ja = ja_ready(name)
        if not ready then return false end
        local done = ctx.use_ja(ja, '<me>')
        if done then
            table.insert(state.run_casts, { name = name, at = now() })
            while #state.run_casts > rune.max(p) do table.remove(state.run_casts, 1) end
            local _, why = rune.wanted(ctx, mob)
            ctx.log(('Rune: %s (vs %s; %s)'):format(name, rune.RESISTS[name], why or ''))
        end
        return done
    elseif a.name == 'bar' then
        if ctx.silenced(p) then return false end
        -- a WHM's barspell covers the party, and mine would overwrite it on me: left to the WHM
        if party_has({ WHM = true }) then return false end
        local mob = ctx.battle_target and ctx.battle_target()
        local el = rune.RESISTS[rune.defense(mob)[1]]
        local sp = BAR[el or ''] and util.spell(BAR[el])
        if not sp or not util.spell_ready(sp, p) then return false end
        for _, name in pairs(BAR) do
            local s2 = util.spell(name)
            if s2 and s2.status and util.has_buff(p.buffs, s2.status) then return false end
        end
        return ctx.cast(sp, '<me>', 'Barspell vs ' .. el)
    end
    return false
end

------------------------------------------------------------------------
-- conditions for the Rune Fencer's actions (vg_actions' conditions_ok: a.run_gate)
------------------------------------------------------------------------
local function lowest_hpp(ctx)
    local low = 101
    for _, m in ipairs(ctx.party_members(20)) do if m.hpp > 0 and m.hpp < low then low = m.hpp end end
    return low
end

function rune.gate(a, ctx)
    local p, v = ctx.player, ctx.player.vitals
    local g = a.run_gate
    local engaged = ctx.party_engaged(p)
    -- when the fight started (the wards wait for the first Flash, or a few seconds)
    if engaged then state.run_fight = state.run_fight or now() else state.run_fight = nil end
    -- "COR reset": only Gambit and Rayke of the long abilities, so Random Deal always resets one of them
    if a.five_min and S.run.cor_reset then return false end
    if a.need_runes and rune.count(p.buffs) < rune.max(p) then return false end
    if a.after_flash then
        if not engaged then return false end
        if not ctx.recently('act:flash_run', 120) and now() - (state.run_fight or now()) < 6 then return false end
    end
    if a.near_min then
        local n = #ctx.party_members(a.near_range or 14)
        if n < a.near_min then return false end
    end
    if a.run_gap then
        local mob = ctx.battle_target and ctx.battle_target()
        local boss = boss_of(mob)
        if boss and boss.gap then
            local done = state.run_done[mob.id]
            if not done or now() - done > 2.5 then return false end
        end
    end
    if not g then return true end
    local mob = ctx.battle_target and ctx.battle_target()
    if g == 'gambit' or g == 'rayke' then
        local ph, atk = rune.phase(ctx, mob)
        return ph == g and rune.count(p.buffs, atk) >= rune.max(p)
    elseif g == 'liement' then
        local big = state.run_big
        if not big or now() > big.untl or not big.element then return false end
        return rune.count(p.buffs, rune.FOR[big.element]) > 0
    elseif g == 'ofa' then
        if lowest_hpp(ctx) < 40 then return true end
        local big = state.run_big
        return big ~= nil and now() <= big.untl and not big.me
    elseif g == 'sforzo' then
        local big = state.run_big
        return big ~= nil and now() <= big.untl and rune.SFORZO[big.name] == true
    elseif g == 'pulse' then
        if v.hpp < 75 then return true end
        return rune.count(p.buffs, 'Tenebrae') > 0 and v.mpp < 75
    elseif g == 'no_rdm' then
        return not party_has({ RDM = true })
    end
    return true
end

return rune
