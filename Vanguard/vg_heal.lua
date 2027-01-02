--[[
Vanguard's healing decisions: cures, raise, ailments (-na spells, items), waking with a Prime weapon, MP items,
Scavenge; the emergency check and the healer under attack (Phase 2, 2.5 / 2.6: see "Emergency healing" below).
Moved here from Vanguard.lua unchanged (Phase 2, 2.1): Windower's LuaJIT refuses a function with more than 200
local names or 60 upvalues, and Vanguard.lua's main chunk and its tick() were close to both. The helpers it
shares with Vanguard.lua (cast, log, the party lists...) come in through init. Each decision below runs under
its own error guard (vg_guard): an error there is reported and that one area rests for a while after repeated
errors, instead of stopping the whole decision pass.
]]

local items = require('vg_items')
local cure = require('vg_cure')
local util = require('vg_util')
local jobs = require('vg_jobs')
local engine = require('vg_actions')
local share = require('vg_share')
local mages = require('vg_mages')
local planner = require('vg_plan')
local guard = require('vg_guard')

local heal = {}

local settings, state                   -- (Vanguard.lua's, from init)
-- Vanguard.lua's helpers (set by init: the same functions it uses itself)
local log, recently, mark, unseen, cast, use_ja
local out_of_reach, try_cast, silenced, amnesia, alliance_members, party_members
local buffs_of
local run_toward, stop_running          -- (2.6: stepping back from a mob that hits me)

local function now() return os.clock() end

------------------------------------------------------------------------
-- Emergency healing (Phase 2, 2.5) and the healer under attack (2.6)
-- His CharB log 2026-12-13 (the Schah wipe, lines 3790-3851): Banneret Charge left six members near 1 HP and the
-- answer was "Curaga -> CharA (6 members hurt)" - Curaga I; before that Cure V was interrupted while CharB was being
-- hit, and Sublimation went off in the middle of it all.
--   Panic: heal.panic_count (3) or more party members under heal.panic_hpp (30 %) HP. Then, in this order:
--     Benediction (White Mage, ready, at least heal.benediction_min members low; 0 = never);
--     Divine Seal, when a Curaga will follow on the next pass (the seal doubles it; mages.seal_reserved keeps it from
--       being spent on a -na meanwhile);
--     the Curaga picked for the worst-off members (vg_cure.pick_curaga: never a Curaga I far short of them - then
--       the biggest single cure on the worst-off member instead).
--   While a panic lasts (and 4 s after): no raising, no new Sublimation charge, no Convert or MP items (vg_decide /
--   do_temp_mp ask heal.panic()).
--   Under attack (a monster's target is me, or it hit me in the last HIT_SECS s - mages.on_action notes the hits; an
--   area move counts only when I am its main target), for a healer only (EM.is_healer: not a melee / tank / pet role or
--   job; engaged too, but no step back while engaged):
--     the tank is asked to Provoke it (vg_share.provoke: his Vanguard answers with /ja Provoke if it has it ready);
--     Aquaveil, then Stoneskin, Blink when known and missing (while nobody, me included, is under EM.SKIN_HPP);
--     a step back (STEP yalms) from a mob right next to me when following allows it (no leader to follow, or the
--       spot stays within follow.distance of him; never as the leader, with DO NOT MOVE or while farming);
--     the single cure that is quickest to cast (vg_cure.quickest).
-- Nothing here sends a packet: abilities and spells are normal /ja and /ma commands.
------------------------------------------------------------------------
local EM = { HIT_SECS = 4, STEP = 4, SEAL_BUFF = 78 }
EM.SKIN = { 'Aquaveil', 'Stoneskin', 'Blink' }

function EM.num(v, d) return tonumber(v) or d end

-- the party members (not alliance / watched outsiders) under heal.panic_hpp, lowest first
function EM.low(members)
    local limit = EM.num(settings.heal.panic_hpp, 30)
    local out = {}
    for _, m in ipairs(members) do
        if not m.outsider and (m.hpp or 0) > 0 and m.hpp < limit then out[#out + 1] = m end
    end
    table.sort(out, function(a, b) return a.hpp < b.hpp end)
    return out
end

-- Is a panic on (3+ members low now, or in the last 4 s)?
-- (final review: on a character whose heal module is off nothing else sets panic_until - a melee-role Red Mage's
-- Convert and MP items went mid-wipe - so it counts the party itself then, at most every half second.)
function heal.panic()
    if not state then return false end
    if (state.panic_until or 0) > now() then return true end
    if (settings and settings.modules and settings.modules.heal) or not party_members then return false end
    if state.panic_look and now() - state.panic_look < 0.5 then return false end
    state.panic_look = now()
    return EM.check() or false
end

-- A fresh look at the party (for the raise group, which runs before the cures): a panic now? (sets panic_until too)
function EM.check(range)
    local count = EM.num(settings.heal.panic_count, 3)
    if count <= 0 then return false end
    local members = {}
    for _, m in ipairs(party_members(range or settings.heal.range)) do
        if not unseen(m.name) then members[#members + 1] = m end
    end
    if #EM.low(members) < count then return (state.panic_until or 0) > now() end
    state.panic_until = now() + 4
    return true
end

-- Monsters attacking me: engaged with me as their target, or seen hitting me in the last HIT_SECS s. Nearest first.
function EM.attackers(player)
    local me = windower.ffxi.get_mob_by_target('me')
    local hits = (state and state.hit_on_me) or {}
    local out = {}
    for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
        if type(m) == 'table' and m.spawn_type == 16 and (m.hpp or 0) > 0 and m.valid_target ~= false and util.dist(m) <= 20
            and ((me and m.status == 1 and m.target_index == me.index) or (hits[m.id] and now() - hits[m.id] < EM.HIT_SECS)) then
            out[#out + 1] = m
        end
    end
    table.sort(out, function(a, b) return util.dist(a) < util.dist(b) end)
    return out
end
heal.attackers = EM.attackers
heal.is_healer = function(p) return EM.is_healer(p) end   -- (the healer alarm, vg_alts)

-- A monster hit me (vg_mages.on_action: melee, TP move or spell on me): remembered for HIT_SECS.
function heal.on_hit(mob_id)
    if not state then return end
    state.hit_on_me = state.hit_on_me or {}
    state.hit_on_me[mob_id] = now()
end

local function gap(a, b)
    if not a or not b or not a.x or not b.x then return 999 end
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

-- The stepping back in progress: carried on until the spot is reached or 2 s have passed. True = still stepping.
function EM.step_tick(lowest)
    local sb = state.step_back
    if not sb then return false end
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or now() > sb.untl or gap(me, sb) < 0.7 or lowest < 50 then
        state.step_back = nil
        if stop_running then stop_running() end
        return false
    end
    return run_toward(me, sb) and true or false
end

-- A step back from mob `foe` (right next to me), when following allows it. True when the step started.
function EM.step_back(player, foe)
    if not run_toward or settings.heal.step_back == false or recently('heal_step', 6) then return false end
    if settings.farm.stay or settings.modules.farm or (settings.enfeebler.on and settings.enfeebler.stay) then return false end
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or not me.x or not foe.x or player.status == 1 then return false end
    local d = gap(me, foe)
    if d > 6 or d < 0.05 then return false end
    local spot = { x = foe.x + (me.x - foe.x) / d * (d + EM.STEP), y = foe.y + (me.y - foe.y) / d * (d + EM.STEP), z = me.z }
    if (settings.leader or ''):lower() == player.name:lower() then return false end   -- (the leader stays where he is)
    if settings.modules.follow and settings.leader ~= '' then
        local l = windower.ffxi.get_mob_by_name(settings.leader)
        if l and gap(spot, l) > (tonumber(settings.follow.distance) or 2.5) then return false end
    end
    mark('heal_step')
    state.step_back = { x = spot.x, y = spot.y, z = spot.z, untl = now() + 2 }
    log(('Being hit by %s: stepping back'):format(foe.name or 'a mob'))
    return run_toward(me, spot) and true or false
end

-- Is this character one the healer defence is for? (2.6 review: his CharA runs the heal module too - BLU, melee and
-- leader - and must not step away from the mob he is hitting, call for Provoke on it or skin up before curing.)
-- Not on the tank / melee / pet roles, not on a melee or tank main job (unless set to the healer role). An engaged healer
-- (assist on, approach off: CharB's settings) keeps the Provoke call and the skin spells (final review); only the step
-- back waits while engaged (EM.step_back).
EM.MELEE_JOBS = { WAR = true, MNK = true, THF = true, PLD = true, DRK = true, BST = true, SAM = true, NIN = true,
                  DRG = true, BLU = true, PUP = true, DNC = true, RUN = true }
EM.MELEE_ROLES = { tank = true, melee = true, pet = true }
function EM.is_healer(player)
    local role = state.profile and state.profile.role or ''
    if EM.MELEE_ROLES[role] then return false end
    if role ~= 'healer' and EM.MELEE_JOBS[player.main_job or ''] then return false end   -- (a BLU set to healer: his call)
    return true
end

-- Under attack: ask the tank to Provoke, put up Aquaveil / Stoneskin / Blink, step back. Returns acted, attackers.
-- The skin spells (5-7 s casts) and the step back only while everyone, me included, is healthy (EM.SKIN_HPP): with someone under it the
-- cures come first (2.6 review: at 56 % and falling, CharB would have started a 5 s Aquaveil instead of a cure). Stoneskin
-- and Blink wait for Aquaveil when it is known (without it they are interrupted by the very hits they are for).
EM.SKIN_HPP = 70
function EM.defend(player, lowest)
    local foes = EM.attackers(player)
    if #foes == 0 or not EM.is_healer(player) then return false, foes end
    local foe = foes[1]
    if settings.heal.ask_provoke ~= false and not recently('provoke_ask:' .. foe.id, 10) then
        mark('provoke_ask:' .. foe.id)
        share.provoke(player, foe.id)
        log(('%s is hitting me: asking the tank to Provoke it'):format(foe.name or 'a mob'))
    end
    local my_hpp = (player.vitals and player.vitals.hpp) or 100
    if lowest >= EM.SKIN_HPP and my_hpp >= EM.SKIN_HPP and not silenced(player) then
        local veil = util.spell('Aquaveil')
        local veil_known = veil and util.can_cast(veil, player)
        for _, name in ipairs(EM.SKIN) do
            local sp = util.spell(name)
            if sp and sp.status and not util.has_buff(player.buffs, sp.status) then
                if name ~= 'Aquaveil' and veil_known and not util.has_buff(player.buffs, veil.status) then break end
                if util.spell_ready(sp, player) and try_cast(name, '<me>', 'being hit', player) then return true, foes end
            end
        end
    end
    if lowest >= EM.SKIN_HPP and my_hpp >= EM.SKIN_HPP and EM.step_back(player, foe) then return true, foes end   -- (cures first too)
    return false, foes
end

-- The emergency check (see above). Returns true when it acted.
function EM.panic(player, members, priority)
    local count = EM.num(settings.heal.panic_count, 3)
    if count <= 0 then return false end
    local low = EM.low(members)
    if #low < count then return false end
    state.panic_until = now() + 4
    state.step_back = nil
    if not recently('panic_note', 10) then
        mark('panic_note')
        log(('Emergency: %d members under %d%% HP'):format(#low, EM.num(settings.heal.panic_hpp, 30)))
    end
    local no_ja = amnesia(player)
    -- 1. Benediction
    local bmin = EM.num(settings.heal.benediction_min, 3)
    if player.main_job == 'WHM' and bmin > 0 and #low >= bmin and not no_ja then
        local ja = util.ability('Benediction')
        if ja and util.ability_ready(ja) and not recently('ja:Benediction:<me>', 5) then
            log(('Benediction: %d members under %d%%'):format(#low, EM.num(settings.heal.panic_hpp, 30)))
            return use_ja(ja, '<me>')
        end
    end
    -- 2. Divine Seal + the Curaga (vg_cure decides the centre and the tier, for the worst-off members)
    local seal_up = util.has_buff(player.buffs, EM.SEAL_BUFF)
    local seal = (not seal_up) and not no_ja and util.ability('Divine Seal') or nil
    if seal and (not util.ability_ready(seal) or recently('ja:Divine Seal:<me>', 4)) then seal = nil end
    local plan = cure.plan(members, player, priority, nil, nil, { panic = true, seal = seal_up or seal ~= nil })
    if plan and plan.curaga and cure.is_aoe(plan.spell.en) and plan.spell.en:find('^Curaga') then
        if seal then
            log(('Divine Seal for %s (%d members under %d%%)'):format(plan.spell.en, #low, EM.num(settings.heal.panic_hpp, 30)))
            return use_ja(seal, '<me>')
        end
        return EM.send(player, plan, members, 'emergency: ' .. plan.why)
    end
    -- 3. no Curaga worth casting: the biggest single cure on the worst-off member (priority members first)
    local worst
    for _, m in ipairs(low) do
        if not worst or (priority[m.name:lower()] and not priority[worst.name:lower()]) then worst = m end
    end
    local single = {}
    for _, n in ipairs(cure.CURES) do single[#single + 1] = n end
    local sp = cure.pick(cure.missing(worst), player, single)
    if sp and not recently('ma:' .. sp.en .. ':' .. worst.name, 3) and not out_of_reach(sp, worst.name) then
        return EM.send(player, { spell = sp, target = worst }, members, ('emergency: %s at %d%%'):format(worst.name, worst.hpp))
    end
    return false                                    -- (nothing of mine fits: the usual cure plan below)
end

-- Cast a planned cure (the same bookkeeping as the usual plan: what each member was missing, the shared claim).
function EM.send(player, plan, members, why)
    local who = plan.target.name
    if recently('ma:' .. plan.spell.en .. ':' .. who, 3) or out_of_reach(plan.spell, who) then return false end
    local miss = {}
    for _, m in ipairs(members) do if m.mob then miss[m.mob.id] = cure.missing(m) end end
    state.cure_cast = { spell = plan.spell.en, missing = miss, at = now() }
    share.cure(player, plan.curaga and '*' or who, plan.spell.cast_time or 3)
    return cast(plan.spell, who, why)
end

------------------------------------------------------------------------
-- Healing, raising, status removal
------------------------------------------------------------------------
local cure_tiers = {
    {'Cure VI', 1300}, {'Cure V', 1000}, {'Cure IV', 650},
    {'Cure III', 350}, {'Cure II', 170}, {'Cure', 70},
}
local curaga_tiers = {'Curaga V', 'Curaga IV', 'Curaga III', 'Curaga II', 'Curaga'}
local raise_tiers = {'Arise', 'Raise III', 'Raise II', 'Raise'}

local status_cures = {
    {'petrification', 'Stona'}, {'doom', 'Cursna'}, {'paralysis', 'Paralyna'},
    {'silence', 'Silena'}, {'curse', 'Cursna'}, {'plague', 'Viruna'},
    {'disease', 'Viruna'}, {'blindness', 'Blindna'}, {'poison', 'Poisona'},
    {'slow', 'Erase'}, {'weight', 'Erase'}, {'bind', 'Erase'}, {'Addle', 'Erase'},
    {'Elegy', 'Erase'}, {'Requiem', 'Erase'}, {'Threnody', 'Erase'}, {'Helix', 'Erase'},
    {'Bio', 'Erase'}, {'Dia', 'Erase'}, {'Flash', 'Erase'}, {'Burn', 'Erase'}, {'Frost', 'Erase'},
    {'Choke', 'Erase'}, {'Rasp', 'Erase'}, {'Shock', 'Erase'}, {'Drown', 'Erase'},
    {'Attack Down', 'Erase'}, {'Defense Down', 'Erase'}, {'Accuracy Down', 'Erase'},
    {'Evasion Down', 'Erase'}, {'Magic Atk. Down', 'Erase'}, {'Magic Acc. Down', 'Erase'},
    {'Magic Def. Down', 'Erase'}, {'Max HP Down', 'Erase'}, {'Max MP Down', 'Erase'},
    {'STR Down', 'Erase'}, {'DEX Down', 'Erase'}, {'VIT Down', 'Erase'}, {'AGI Down', 'Erase'},
    {'INT Down', 'Erase'}, {'MND Down', 'Erase'}, {'CHR Down', 'Erase'},
    {'Amnesia', 'Esuna'},
}
local status_ids = {}
for _, pair in ipairs(status_cures) do
    local id = util.buff_id(pair[1])
    if id then status_ids[#status_ids + 1] = {id, pair[2], pair[1]} end
end

-- The cure tiers from settings.heal.tiers ("Cure IV:650,..."), biggest first; 0 leaves a tier out.
local function tiers()
    local out = {}
    for _, entry in ipairs(util.split(settings.heal.tiers or '', ',')) do
        local name, hp = entry:match('^(.-)%s*:%s*(%d+)$')
        if name and tonumber(hp) > 0 then out[#out + 1] = { name, tonumber(hp) } end
    end
    if #out == 0 then return cure_tiers end
    table.sort(out, function(a, b) return a[2] > b[2] end)
    return out
end

local function pick_cure(missing, player)
    local best
    local list = tiers()
    for i = #list, 1, -1 do                 -- smallest first
        local s = util.spell(list[i][1])
        if util.spell_ready(s, player) then
            best = s
            if list[i][2] >= missing then return s end
        end
    end
    return best                              -- biggest available
end

local sleep_ids = {2, 19}   -- sleep, lullaby/sleep II
local do_status             -- (defined below; do_heal lets a dangerous ailment go first)

local function do_heal(player)
    if not settings.modules.heal or silenced(player) then return false end
    local members = {}
    local ignore = {}
    for _, n in ipairs(util.split(settings.heal.ignore, ',')) do ignore[n:lower()] = true end
    local in_party, lowest = {}, 100
    for _, m in ipairs(party_members(settings.heal.range)) do
        in_party[m.name:lower()] = true
        if not ignore[m.name:lower()] and not unseen(m.name) then          -- (can't see: the others first, 3.1)
            members[#members + 1] = m
            if (m.hpp or 0) > 0 and m.hpp < lowest then lowest = m.hpp end
        end
    end
    -- the alliance's other two parties (heal.alliance): their real HP is in the party list; never in a Curaga
    if settings.heal.alliance then
        for _, m in ipairs(alliance_members(settings.heal.range)) do
            if not ignore[m.name:lower()] and not in_party[m.name:lower()] and not unseen(m.name) then
                in_party[m.name:lower()] = true
                members[#members + 1] = { name = m.name, hpp = m.hpp, hp = (m.hp and m.hp > 0) and m.hp or (m.hpp or 0) * 15,
                                          mob = m.mob, outsider = true, alliance = true }
            end
        end
    end
    -- people outside the party on the watch list: cured by their HP% (their HP isn't known: counted as 1500 at full,
    -- HealBot's guess). Curaga never counts them - it only reaches the party.
    for _, n in ipairs(util.split(settings.heal.watch or '', ',')) do
        if not in_party[n:lower()] and not unseen(n) then
            local mob = windower.ffxi.get_mob_by_name(n)
            if mob and not mob.is_npc and mob.valid_target ~= false and (mob.hpp or 0) > 0 and util.dist(mob) <= settings.heal.range then
                members[#members + 1] = { name = mob.name, hpp = mob.hpp, hp = mob.hpp * 15, mob = mob, outsider = true }
            end
        end
    end
    -- a dangerous ailment goes before a routine cure (HealBot: Paralyna on the healer first; CurePlease: "prioritise
    -- debuffs"): Doom or petrification on anyone, my own paralysis - unless someone is under 40 %
    if lowest >= 40 and settings.modules.cleanse and do_status(player, true) then return true end

    local priority = {}
    for _, n in ipairs(util.split(settings.heal.priority, ',')) do priority[n:lower()] = true end
    -- the emergency check (2.5) before anything else; then a step back that is under way, then being hit (2.6)
    if EM.panic(player, members, priority) then return true end
    if EM.step_tick(lowest) then return true end
    local acted, foes = EM.defend(player, lowest)
    if acted then return true end
    local opts = { panic = heal.panic(), quick = #foes > 0 }

    -- Wake sleeping members (CurePlease "wake sleep").
    if settings.heal.wake_sleep then
        for _, m in ipairs(members) do
            local bl = buffs_of(m, player)
            if m.name ~= player.name and m.hpp > 0 and bl
                and (util.has_buff(bl, sleep_ids[1]) or util.has_buff(bl, sleep_ids[2])) then
                for _, name in ipairs({'Cure', 'Cure II', 'Curaga'}) do
                    if try_cast(name, m.name, 'wake ' .. m.name, player) then return true end
                end
            end
        end
    end

    -- covered by someone else: another healer's cure is on its way (vg_share), or the app's team planner gave this
    -- member to another healer (vg_plan: only a fresh plan, never under share.emergency HP - then anyone cures)
    local function being_cured(m) return planner.cure_elsewhere(m, player) or share.being_cured(m) end

    -- AUTO (the default): vg_cure decides - learned potencies per job, triage, Curaga by who stands near whom
    if settings.heal.auto ~= false then
        -- (the planner's split only picks the single-cure target: everyone hurt still counts towards a Curaga)
        -- (predictive healing, 3.2: every pass adds a sample to the HP history; the party updates below add the rest)
        if settings.heal.predict then
            for _, m in ipairs(members) do cure.observe(cure.hkey(m), m.hpp, now()) end
        end
        local plan = cure.plan(members, player, priority, share.being_cured, function(m) return planner.cure_elsewhere(m, player) end, opts)
        if not plan then return false end
        local who = plan.target.name
        if recently('ma:' .. plan.spell.en .. ':' .. who, 3) or out_of_reach(plan.spell, who) then return false end
        -- what everyone was missing when it was cast: a heal that fills someone up teaches only "at least this much"
        local miss = {}
        for _, m in ipairs(members) do if m.mob then miss[m.mob.id] = cure.missing(m) end end
        state.cure_cast = { spell = plan.spell.en, missing = miss, at = now() }
        share.cure(player, plan.curaga and '*' or who, plan.spell.cast_time or 3)
        return cast(plan.spell, who, plan.why)
    end

    local worst, worst_hpp, low_count = nil, 101, 0
    for _, m in ipairs(members) do
        if m.hpp > 0 then
            if m.hpp < settings.heal.curaga_at then low_count = low_count + 1 end
            local is_prio = priority[m.name:lower()]
            local threshold = is_prio and settings.heal.priority_at or settings.heal.cure_at
            if m.alliance then threshold = math.min(threshold, tonumber(settings.heal.alliance_at) or 60) end
            -- Priority members sort ahead of everyone else.
            local score = is_prio and (m.hpp - 100) or m.hpp
            if m.hpp < threshold and score < worst_hpp and not being_cured(m) then
                worst, worst_hpp = m, score
            end
        end
    end
    if not worst then return false end

    if settings.heal.curaga and low_count >= settings.heal.curaga_count then
        local allowed = {}
        for _, n in ipairs(util.split(settings.heal.curagas or '', ',')) do allowed[n:lower()] = true end
        for _, name in ipairs(curaga_tiers) do
            if allowed[name:lower()] and try_cast(name, worst.name, low_count .. ' members hurt', player) then
                local sp = util.spell(name)
                share.cure(player, '*', sp and sp.cast_time or 3)
                return true
            end
        end
    end
    local max_hp = worst.hpp > 0 and math.floor(worst.hp * 100 / worst.hpp) or worst.hp
    local spell = pick_cure(max_hp - worst.hp, player)
    if spell and not recently('ma:' .. spell.en .. ':' .. worst.name, 3) then
        share.cure(player, worst.name, spell.cast_time or 3)
        return cast(spell, worst.name, worst.name .. ' at ' .. worst.hpp .. '%')
    end
    return false
end

-- Raising (2.5): the best tier first - Arise, Raise III, Raise II; plain Raise only when none of those is known, or
-- after RAISE_WAIT s with all of them on recast (his CharB log 12-13 raised with Raise I while better ones were coming).
-- No raising during a panic (the cures first), and none while monsters still fight the party unless it is safe
-- (heal.raise_safe, on by default): no monster on me (targeting me or hitting me) and none fighting within RAISE_CLEAR
-- yalms of the body - a member raised next to a mob that is still swinging only falls again.
local RAISE_WAIT, RAISE_CLEAR = 30, 10
local function fight_near(player, body)
    if settings.heal.raise_safe == false then return nil end
    local p = windower.ffxi.get_party() or {}
    local idx, ids = {}, {}
    for _, k in ipairs({ 'p0', 'p1', 'p2', 'p3', 'p4', 'p5' }) do
        local mb = p[k] and p[k].mob
        if mb then ids[mb.id] = true if mb.index then idx[mb.index] = true end end
    end
    if #EM.attackers(player) > 0 then return 'a monster is attacking me' end
    for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
        if type(m) == 'table' and m.spawn_type == 16 and (m.hpp or 0) > 0 and m.status == 1
            and ((m.target_index and idx[m.target_index]) or (m.claim_id and ids[m.claim_id]))
            and body and gap(m, body) <= RAISE_CLEAR then
            return (m.name or 'a monster') .. ' is still fighting next to him'
        end
    end
    return nil
end

local function do_raise(player)
    if not settings.modules.raise or silenced(player) then return false end
    if EM.check() then return false end                     -- (members near 1 HP: the cures first)
    local list = party_members(20)
    if settings.heal.alliance_raise then                  -- (the alliance's other parties too, after my own)
        for _, m in ipairs(alliance_members(20)) do list[#list + 1] = m end
    end
    state.ko_seen = state.ko_seen or {}
    for _, m in ipairs(list) do
        if m.hpp == 0 and m.name ~= player.name and not unseen(m.name) then
            local t = state.raised[m.name]
            state.ko_seen[m.name] = state.ko_seen[m.name] or now()
            if not t or now() - t > 60 then
                local why_not = fight_near(player, m.mob)
                if why_not then
                    if not recently('raise_wait:' .. m.name, 15) then
                        mark('raise_wait:' .. m.name)
                        log(('Raise for %s waits: %s'):format(m.name, why_not))
                    end
                else
                    local better_known = false
                    for _, name in ipairs(raise_tiers) do
                        local sp = util.spell(name)
                        if name == 'Raise' and better_known and now() - state.ko_seen[m.name] < RAISE_WAIT then break end
                        if try_cast(name, m.name, 'KO', player) then
                            state.raised[m.name] = now()
                            state.ko_seen[m.name] = nil
                            share.raise(player, m.name)              -- (the other healers leave him to me, 1.4.0)
                            return true
                        end
                        if sp and util.can_cast(sp, player) then better_known = true end
                    end
                end
            end
        elseif state.ko_seen[m.name] and (m.hpp or 0) > 0 then
            state.ko_seen[m.name] = nil
        end
    end
    return false
end

-- Divine Caress (1.3.0, CurePlease audit 2.1): used right before a -na spell goes on someone, and only then (CurePlease
-- fires it whenever it's ready, debuff or not). Who owns it: do_status alone - the WHM action "divine_caress" is
-- reactive (never used from the action list), its Job-tab tick only says whether this may use it (off by default).
-- Returns true when Divine Caress was sent (the -na follows on the next pass, with the Caress up).
local DIVINE_CARESS = 453
local function caress_first(player, spell_name, target)
    if player.main_job ~= 'WHM' or not settings.modules.actions or not state.profile then return false end
    if not spell_name:find('na$') then return false end                   -- (Poisona ... Cursna, Esuna; not Erase)
    if util.has_buff(player.buffs, DIVINE_CARESS) or amnesia(player) then return false end
    local action
    for _, a in ipairs(jobs.WHM.actions) do if a.id == 'divine_caress' then action = a end end
    if not action or not engine.enabled(action, state.profile) then return false end
    local ja = util.ability('Divine Caress')
    if not ja or not util.ability_ready(ja) or recently('ja:Divine Caress:<me>', 5) then return false end
    -- only when the -na itself can go right now (else Caress would wait up unused)
    local spell = util.spell(spell_name)
    if not spell or not util.spell_ready(spell, player) or recently('ma:' .. spell.en .. ':' .. target, 4) then return false end
    log(('Divine Caress before %s on %s'):format(spell.en, target))
    return use_ja(ja, '<me>')
end

local URGENT = { doom = true, petrification = true }
-- Waking myself with a Prime weapon (1.4.0, Maru-gun audit 2.1; heal.prime_wake, off by default). Stage 1 and 2 Prime
-- weapons drain the wearer's HP, and any damage ends Sleep - the one thing an asleep character can still do is change
-- equipment. Asleep (sleep 2 / 19, nothing else that stops actions): GearSwap is told to leave the slot alone
-- (gs disable), the weapon is equipped (/equip, a normal command), at most PRIME_TRIES times 2 s apart; awake again,
-- GearSwap gets the slot back (gs enable) and puts the usual weapon back on the next action. Owner: only this.
local PW = {}                    -- (one local: the main chunk is near Lua's 200-locals limit)
PW.SLOT = { ['prime sword'] = 'main', ['prime maul'] = 'main', ['prime staff'] = 'main', ['prime horn'] = 'range',
                caliburnus = 'main', ['lorg mor'] = 'main', opashoro = 'main', loughnashade = 'range' }
PW.BY_JOB = { WHM = { 'Prime Maul', 'Lorg Mor' }, GEO = { 'Prime Maul', 'Lorg Mor' },
                       RDM = { 'Prime Sword', 'Caliburnus' }, SCH = { 'Prime Staff', 'Opashoro' },
                       BRD = { 'Prime Horn', 'Loughnashade' } }
PW.TRIES = 3
PW.BAGS = { 'inventory', 'wardrobe', 'wardrobe2', 'wardrobe3', 'wardrobe4', 'wardrobe5', 'wardrobe6',
                     'wardrobe7', 'wardrobe8' }
function PW.owned(name)
    local id = items.id(name)
    if not id then return false end
    for _, bag in ipairs(PW.BAGS) do
        local ok, list = pcall(windower.ffxi.get_items, bag)
        for _, it in ipairs(ok and type(list) == 'table' and list or {}) do
            if type(it) == 'table' and it.id == id then return true end
        end
    end
    return false
end
local function prime_wake(player)
    local pw = state.prime_wake
    local asleep = util.has_buff(player.buffs, 2) or util.has_buff(player.buffs, 19)
    if not asleep then
        if pw and pw.equipped then
            windower.send_command('gs enable ' .. pw.slot)
            log(('Awake: GearSwap has the %s slot back'):format(pw.slot))
        end
        state.prime_wake = nil
        return false
    end
    local want = type(settings.heal.prime_wake) == 'string' and util.trim(settings.heal.prime_wake) or ''
    if want == '' or not settings.modules.heal then return false end
    -- only Sleep may stand in the way (stun, petrify, terror, charm: equipping does nothing for them)
    local others = {}
    for _, b in ipairs(player.buffs or {}) do if b ~= 2 and b ~= 19 then others[#others + 1] = b end end
    if util.incapacitated(others) then return false end
    if pw and (pw.tries >= PW.TRIES or now() - pw.at < 2) then return false end
    local choice
    local list = want:lower() == 'auto' and (PW.BY_JOB[player.main_job] or {}) or { want }
    for _, name in ipairs(list) do
        if PW.SLOT[name:lower()] and PW.owned(name) then choice = name break end
    end
    if not choice then
        if not recently('prime_wake_none', 60) then
            mark('prime_wake_none')
            log("Asleep: no Prime weapon to wake up with (heal.prime_wake)")
        end
        return false
    end
    local slot = PW.SLOT[choice:lower()]
    pw = pw or { tries = 0 }
    pw.slot, pw.at, pw.tries, pw.equipped = slot, now(), pw.tries + 1, true
    state.prime_wake = pw
    windower.send_command('gs disable ' .. slot)
    windower.send_command(('input /equip %s "%s"'):format(slot, choice))
    log(('Asleep: equipping %s to wake up (%d/%d)'):format(choice, pw.tries, PW.TRIES))
    return true
end

local NA_HOLD = 8
do_status = function(player, urgent)
    if not settings.modules.cleanse or silenced(player) then return false end
    local ignore, skip = {}, {}
    for _, n in ipairs(util.split(settings.heal.ignore, ',')) do ignore[n:lower()] = true end
    for _, n in ipairs(util.split(settings.cleanse.skip, ',')) do skip[n:lower()] = true end
    local members, wanted = {}, {}
    for _, m in ipairs(party_members(settings.heal.range)) do
        if not ignore[m.name:lower()] and not unseen(m.name) then members[#members + 1] = m end
    end
    for _, entry in ipairs(status_ids) do
        if not skip[entry[3]:lower()] then wanted[#wanted + 1] = entry end
    end
    if not urgent and mages.aoe_na(player, wanted, members) then return true end
    -- Divine Seal up while someone is low: it stays for the Curaga, so only Doom / Petrification get a -na now
    local keep_seal = mages.seal_reserved(player, members)
    for _, m in ipairs(members) do
        local bl = buffs_of(m, player)
        if bl and m.hpp > 0 then
            for _, entry in ipairs(status_ids) do
              if (not urgent or URGENT[entry[3]] or (entry[3] == 'paralysis' and m.name == player.name))
                  and not (keep_seal and not URGENT[entry[3]]) then
                -- Esuna only removes an ailment the caster has too (BG Wiki): on someone else's Amnesia it did nothing,
                -- six times in a row on Godbolt (his log 2026-11-14)
                local esuna_ok = entry[2] ~= 'Esuna' or util.has_buff(player.buffs, entry[1])
                -- Erase at low MP (under 40 %): only on myself; the mobs put Defense Down & co. back at once and
                -- the MP is needed for cures (his CharB 2026-11-21: 21 Erases, 10 on Zurii, MP at 1-9 %)
                if entry[2] == 'Erase' and m.name ~= player.name and ((player.vitals or {}).mpp or 100) < 40 then esuna_ok = false end
                local held = (state.na_hold[entry[2] .. '>' .. m.name:lower()] or 0) > now()     -- ("no effect": NA_HOLD)
                if not URGENT[entry[3]] and mages.na_back_held(entry[3], m) then held = true end   -- (comes straight back)
                if esuna_ok and not held and not skip[entry[3]:lower()] and util.has_buff(bl, entry[1]) then
                    if caress_first(player, entry[2], m.name) then return true end
                    if try_cast(entry[2], m.name, entry[3], player) then mages.na_sent(entry[2], entry[3], m.name) return true end
                end
              end
            end
        end
    end
    return false
end

-- Items for my own ailments (CurePlease "use item for Doom / Silence", Silmaril "remove those nasty debuffs" -
-- compared 2026-10-28): any job, when the item is in the inventory and I can't fix it with my own spell.
local AILMENT_ITEMS = {
    { 'silence', { 'Echo Drops', 'Remedy' } }, { 'doom', { 'Holy Water', 'Hallowed Water' } },
    { 'curse', { 'Holy Water', 'Hallowed Water' } }, { 'paralysis', { 'Remedy' } }, { 'poison', { 'Remedy', 'Antidote' } },
    { 'blindness', { 'Remedy', 'Eye Drops' } }, { 'disease', { 'Remedy' } }, { 'plague', { 'Remedy' } },
}
-- In the inventory or the Temporary Items bag (bag 3, CurePlease audit 2.9): Abyssea / Sortie temporaries (Dusty /
-- Lucid items, Megalixir) live there and /item uses them from it.
local function have_item(name)
    local id = items.id(name)
    if not id then return false end
    for _, bag in ipairs({ 'inventory', 'temporary' }) do
        local list = windower.ffxi.get_items(bag)
        for _, it in ipairs(type(list) == 'table' and list or {}) do
            if type(it) == 'table' and it.id == id and (it.count or 1) > 0 then return true end
        end
    end
    return false
end
-- Temporary MP items (audit 2.9, CurePlease F51), weakest first, the ones that also restore HP after, Megalixir last.
-- items.temp_mp = under this MP% (0 = off). Owner: this is the only item use for MP (Sublimation / Convert / Devotion
-- in do_mana are spells and abilities). It runs right after do_mana in the 'abilities2' group, so when one of those
-- is ready it goes first, MP is back up and this stays quiet.
local TEMP_MP_ITEMS = { 'Dusty Ether', 'Lucid Ether I', 'Lucid Ether II', 'Lucid Ether III', 'Dusty Elixir',
                        'Lucid Elixir I', 'Lucid Elixir II', 'Megalixir' }
-- Scavenge (1.4.0, Maru-gun audit 2.2): a Ranger whose equipped ammo is down to its last shot (or gone: the game's 216
-- "You do not have an appropriate ranged weapon equipped") uses Scavenge when it's ready, to find ammo on the ground.
-- Off with the Job abilities switch (modules.actions); never more than once a minute.
local function do_scavenge(player)
    if player.main_job ~= 'RNG' or not settings.modules.actions or recently('scavenge', 60) then return false end
    local low = recently('no_ammo', 30)
    if not low then
        local ok, all = pcall(windower.ffxi.get_items)
        local eq = ok and type(all) == 'table' and all.equipment
        if eq and eq.ammo and eq.ammo > 0 and eq.ammo_bag then
            local ok2, it = pcall(windower.ffxi.get_items, eq.ammo_bag, eq.ammo)
            low = ok2 and type(it) == 'table' and (it.count or 0) < 2
        elseif eq and eq.ammo == 0 then low = true end
    end
    if not low then return false end
    local ja = util.ability('Scavenge')
    if not ja or not util.ability_ready(ja) then return false end
    mark('scavenge')
    log('Ammo low: Scavenge')
    return use_ja(ja, '<me>')
end

local function do_temp_mp(player)
    local at = tonumber((settings.items or {}).temp_mp) or 0
    if at <= 0 or heal.panic() then return false end        -- (2.5: not in the middle of an emergency)
    -- (items.temp_mp is his own number: mana.plan_mpp does not raise it - 2.5 review)
    if player.status ~= 0 and player.status ~= 1 then return false end
    local v = player.vitals or {}
    if (v.max_mp or 0) <= 0 or (v.mpp or 100) >= at or recently('temp_mp', 10) then return false end
    for _, item in ipairs(TEMP_MP_ITEMS) do
        if have_item(item) then
            mark('temp_mp')
            windower.send_command(('input /item "%s" <me>'):format(item))
            state.busy_until = now() + 2
            log(('MP %d%%: %s'):format(v.mpp or 0, item))
            return true
        end
    end
    return false
end
local function do_items(player)
    if settings.cleanse.items == false then return false end
    if player.status ~= 0 and player.status ~= 1 then return false end
    for _, entry in ipairs(AILMENT_ITEMS) do
        local id = util.buff_id(entry[1])
        if id and util.has_buff(player.buffs, id) then
            -- my own -na spell first, when I can cast it (silence: never)
            local fix
            for _, pair in ipairs(status_cures) do if pair[1] == entry[1] then fix = util.spell(pair[2]) end end
            local own = fix and not silenced(player) and util.can_cast(fix, player)
            if not own then
                for _, item in ipairs(entry[2]) do
                    if have_item(item) and not recently('item:' .. item, 4) then
                        mark('item:' .. item)
                        windower.send_command(('input /item "%s" <me>'):format(item))
                        state.busy_until = now() + 2
                        log(('%s: %s'):format(entry[1]:gsub('^%l', string.upper), item))
                        return true
                    end
                end
            end
        end
    end
    return false
end

-- Doom or Silence on me can't wait behind the cures (0.99.2): with a member under 40 % the cures went first every pass,
-- so the Holy Water for my own Doom (a countdown to a KO) never got its turn; and a silenced healer can't cure at all
-- until the Echo Drops are used. Only these two, only with the item in the bag; everything else keeps its place.
local URGENT_ITEMS = { { 'doom', { 'Holy Water', 'Hallowed Water' } }, { 'silence', { 'Echo Drops', 'Remedy' } } }
local function do_urgent_items(player)
    if settings.cleanse.items == false then return false end
    if player.status ~= 0 and player.status ~= 1 then return false end
    for _, entry in ipairs(URGENT_ITEMS) do
        local id = util.buff_id(entry[1])
        if id and util.has_buff(player.buffs, id) then
            for _, item in ipairs(entry[2]) do
                if have_item(item) and not recently('item:' .. item, 4) then
                    mark('item:' .. item)
                    windower.send_command(('input /item "%s" <me>'):format(item))
                    state.busy_until = now() + 2
                    log(('%s: %s (first)'):format(entry[1]:gsub('^%l', string.upper), item))
                    return true
                end
            end
        end
    end
    return false
end

function heal.init(s, st, h)
    settings, state = s, st
    log, recently, mark, unseen = h.log, h.recently, h.mark, h.unseen
    cast, use_ja, out_of_reach, try_cast = h.cast, h.use_ja, h.out_of_reach, h.try_cast
    silenced, amnesia = h.silenced, h.amnesia
    -- (2.5 review: a member left at 1 HP of 3000 shows 0 % in the party list - Banneret Charge's "HP to 1" - and was
    -- taken for KO: raise tried, no cure. With HP above 0 he counts as 1 %.)
    local function alive_fix(list)
        for _, m in ipairs(list) do
            if (m.hpp or 0) == 0 and (m.hp or 0) > 0 then m.hpp = 1 end
        end
        return list
    end
    party_members = function(range) return alive_fix(h.party_members(range)) end
    alliance_members = function(range) return alive_fix(h.alliance_members(range)) end
    buffs_of = h.buffs_of
    run_toward, stop_running = h.run_toward, h.stop_running
end

heal.status_cures = status_cures
heal.do_status = guard.area('ailments', do_status)
heal.do_heal = guard.area('cures', do_heal)
heal.do_raise = guard.area('raise', do_raise)
heal.prime_wake = guard.area('Prime weapon wake-up', prime_wake)
heal.NA_HOLD = NA_HOLD
heal.do_scavenge = guard.area('Scavenge', do_scavenge)
heal.do_temp_mp = guard.area('MP items', do_temp_mp)
heal.do_items = guard.area('ailment items', do_items)
heal.do_urgent_items = guard.area('Doom / Silence items', do_urgent_items)

return heal
