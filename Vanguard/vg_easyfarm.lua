--[[
Vanguard: EasyFarm's farming engine, rebuilt (his request 2026-10-21: "i want the farming part to run exactly as if i
was using easy farm. from top to bottom i basically want the clone here. the only exception i do not want to use the
.dll or api that it uses").

A line-by-line port of EasyFarm's state machine (github.com/EasyFarm/EasyFarm, EasyFarm/States/*.cs, read 2026-10-21):
the same states with the same priorities, checked in the same order every 250 ms, each one's Check / Enter / Run / Exit;
the same mob filter (UnitFilters.MobFilter), the same action filters (ActionFilters.BuffingFilter / TargetedFilter), the
same Executor rules (move into the action's distance, face, target, use; global cooldown after each action; usages and
recast per action, usages reset at End), the same rest rules (RestState) and route walking (Route.GetNextPosition).

Where EasyFarm reads or writes game memory through EliteAPI, this uses Windower's own functions and normal commands:
  memory target (Target.SetNPCTarget)  ->  /ta <bt> for the party's mob, else /targetbnpc and walking closer until the
                                           wanted mob is the nearest
  Navigator (GotoNPC / FaceHeading)    ->  windower.ffxi.run / windower.ffxi.turn (the same as Vanguard's walking)
  cast monitoring (CastPercentEx)      ->  Vanguard's own casting wait (busy until the cast time is over)
  chat log / key presses               ->  not used (Home Point On Death, Tab Targeting are left out; Avoid Objects is Vanguard's stuck detour, 1.7.3)
No packets are sent.

Priorities (higher first, EasyFarm's numbers): StartEngine (max), Dead 7, Zone 7, SetTarget 7, SetFighting 7,
SummonTrusts 6, Follow 5, Start 5, Pull 4, Battle 3, End 3, Rest 2, Weaponskill 2, Healing 2, Travel 1, Approach 0.
Every state whose Check is true runs, in that order, each pass.
]]
local util = require('vg_util')
local res = require('resources')
local wschain = require('vg_wschain')
local nav = require('vg_nav')            -- the zone's map: walking distance to a mob (Phase 2 2.3)

local ef = {}
local S, state, h

local function clock() return os.clock() end

------------------------------------------------------------------------
-- Settings, with EasyFarm's defaults (UserSettings/Config.cs, Constants.cs)
------------------------------------------------------------------------
local function num(v, d) v = tonumber(v) return v == nil and d or v end
local function cfg()
    local f = S.farm
    return {
        detect = num(f.detect, 0) > 0 and num(f.detect, 17) or 17,      -- DetectionDistance 17
        wander = num(f.range, 17),                                      -- WanderDistance (only used with a route)
        height = num(f.height, 5),                                      -- HeightThreshold 5
        melee = num(S.assist and S.assist.melee_range, 3),              -- MeleeDistance 3
        gcd = num(f.gcd, 1000) / 1000,                                  -- GlobalCooldown 1000 ms
        approach = f.approach ~= false, engage = f.engage ~= false,     -- IsApproachEnabled, IsEngageEnabled
        approach_wait = num(f.approach_wait, 0),                        -- seconds before walking to the mob (his request)
        aggro = f.aggro_first ~= false, party = f.f_party ~= false,     -- AggroFilter, PartyFilter
        unclaimed = f.f_unclaimed ~= false, claimed = f.f_claimed == true,
        trust_size = num(S.trusts and S.trusts.party_size, 5),         -- TrustPartySize 5
        -- (1.6.0: resting is the Recovery settings, following the Team tab's leader - one place each)
        rest_hp = S.modules.rest == true, hp_low = num(S.rest.hp_low, 40), hp_high = num(S.rest.hp_high, 95),
        rest_mp = S.modules.rest == true, mp_low = num(S.rest.mp_low, 25), mp_high = num(S.rest.mp_high, 95),
        follow = (S.modules.follow and tostring(S.leader or '') or ''), follow_dist = math.max(2, num(S.follow and S.follow.distance, 3)),
        targets = util.split(f.targets or '', ','), ignored = util.split(f.ignore or '', ','),
    }
end
local C          -- this pass's settings

------------------------------------------------------------------------
-- The game, through Windower (EasyFarm's IUnit / Player)
------------------------------------------------------------------------
local BUFF = { poison = 3, sleep = 2, sleep2 = 19, petrification = 7, stun = 10, charm1 = 14, charm2 = 17, terror = 28,
               chocobo = 252, lullaby = 193, silence = 6, mute = 29, amnesia = 16, bind = 11, bio = 135, dia = 134,
               frost = 129, burn = 128, choke = 131, rasp = 130, shock = 132, drown = 133, requiem = 192, disease = 8,
               plague = 31, helix = 186, chainspell = 48 }
local function has(player, ...)
    for _, k in ipairs({ ... }) do if util.has_buff(player.buffs, BUFF[k]) then return true end end
    return false
end
local CONTROL = { 'charm1', 'charm2', 'petrification', 'sleep', 'sleep2', 'stun', 'chocobo', 'terror', 'lullaby' }
local function control(player)
    for _, k in ipairs(CONTROL) do if has(player, k) then return true end end
    return false
end
local function dots(player)
    return has(player, 'bio', 'poison', 'frost', 'burn', 'choke', 'rasp', 'shock', 'drown', 'dia', 'requiem', 'disease', 'helix', 'plague')
end

local function party_ids()
    local ids, list = {}, {}
    local p = windower.ffxi.get_party() or {}
    for _, k in ipairs({ 'p0', 'p1', 'p2', 'p3', 'p4', 'p5' }) do
        local m = p[k]
        if m and m.name then
            list[#list + 1] = m
            local mob = m.mob or (m.name and windower.ffxi.get_mob_by_name(m.name))
            if mob and mob.id then ids[mob.id] = true end
        end
    end
    util.alliance_ids(ids)             -- (claims: a mob of the alliance is ours too; list stays my party)
    return ids, list
end

local function my_id() local p = windower.ffxi.get_player() return p and p.id end
-- EasyFarm's Unit properties
local function claimed(m) return (m.claim_id or 0) ~= 0 end
local function my_claim(m) return m.claim_id == my_id() end
local function party_claim(m, ids) return claimed(m) and ids[m.claim_id] == true end
local function fighting(m) return m.status == 1 end
local function has_aggroed(m) return (not claimed(m) or my_claim(m)) and fighting(m) end
local function dead(m) return m.status == 2 or m.status == 3 or (m.hpp or 0) <= 0 end
local function dist(m) return util.dist(m) end

local function match_any(name, patterns)
    name = (name or ''):lower()
    for _, p in ipairs(patterns) do
        local q = util.trim(p):lower()
        if q ~= '' and name:find(q, 1, true) then return true end
    end
    return false
end

local function route() return util.route_points(S, h and h.log) end
local ROUTE
local SKIP = {}                          -- (1.7.4) mobs it couldn't get to: [id] = until
-- (Phase 1.3, 2026-12-13) tries per mob that never got it fought: /targetbnpc next to it, /attack in reach, pulls
-- (Provoke...). 3 tries, then 2 minutes off. Picks ("Now targeting") are NOT counted: CharB's log (12-12) shows a
-- mob re-picked 5 times while she walked round an obstacle and then killed - a pick count would have dropped it.
local TRIES, MAX_TRIES = {}, 3
-- (the state machine's memory; declared here so give_up below can drop the target)
local M = { target = nil, fighting = false, zone = nil, route_i = 1, route = nil }
local function tries_of(id) TRIES[id] = TRIES[id] or { target = 0, attack = 0, pull = 0 } return TRIES[id] end

-- UnitFilters.MobFilter
function ef.mob_filter(mob, ids)
    if type(mob) ~= 'table' or not mob.id then return false end
    local m = windower.ffxi.get_mob_by_id(mob.id)                     -- fresh
    if not m then return false end
    if m.valid_target == false then return false end                -- IsActive / IsRendered
    if dead(m) then return false end
    if not m.is_npc or m.spawn_type ~= 16 then return false end      -- NpcType.Mob (not a pet / NPC / player)
    if not (dist(m) < C.detect) then return false end
    if #ROUTE > 0 then
        local near = false
        for _, w in ipairs(ROUTE) do
            local dx, dy = m.x - w.x, m.y - w.y
            if math.sqrt(dx * dx + dy * dy) <= C.wander then near = true break end
        end
        if not near then return false end
    end
    local me = windower.ffxi.get_mob_by_target('me')
    if me and math.abs((m.z or 0) - (me.z or 0)) > C.height then return false end
    if match_any(m.name, C.ignored) then return false end
    -- (1.7.4) one it couldn't get to (behind a fence / wall): left alone for 2 minutes, unless it comes for us
    if (SKIP[m.id] or 0) > clock() and not has_aggroed(m) then return false end
    if has_aggroed(m) and C.aggro then return true end
    -- party (alliance) claimed comes before the Mobs to Kill names, as in EasyFarm: whatever the party is fighting
    -- gets help even when its name isn't on the list (his report 2026-11-24: CharC stood by while the party
    -- fought mobs not on her list, "Party Claimed" ticked)
    if party_claim(m, ids) and C.party then return true end
    if not match_any(m.name, C.targets) and #C.targets > 0 then return false end
    if not claimed(m) and C.unclaimed then return true end
    if claimed(m) and C.claimed then return true end
    return my_claim(m)
end

------------------------------------------------------------------------
-- Actions (BattleAbility + ActionFilters + Executor)
------------------------------------------------------------------------
local BL                                 -- vg_blist (the lists, edited in the app)
local function meta(list, a)
    state.ef_meta = state.ef_meta or {}
    local k = list .. ':' .. a.n
    state.ef_meta[k] = state.ef_meta[k] or { last = 0, uses = 0 }
    return state.ef_meta[k]
end

local function kind_of(name)
    local kind, r = BL.kind(name)
    return kind, r
end
-- the command's target, as EasyFarm's Auto-Fill sets it from the resources
local function target_of(kind, r)
    if kind == 'ws' or kind == 'ra' then return '<t>' end
    if kind == 'trust' then return '<me>' end
    if r and r.targets then
        local t = r.targets
        local enemy = (type(t) == 'table' and (t.Enemy or t[32])) or (type(t) == 'number' and t % 64 >= 32)
        if util.targets then enemy = util.targets(r, 'Enemy') and not util.targets(r, 'Self') end
        return enemy and '<t>' or '<me>'
    end
    return '<me>'
end

local function recastable(kind, r, player)              -- AbilityUtils.IsRecastable
    if kind == 'ws' or kind == 'ra' then return true end
    if kind == 'ma' or kind == 'trust' then
        local rc = (windower.ffxi.get_spell_recasts() or {})[r.recast_id]
        return not rc or rc <= 0
    end
    if kind == 'ja' then return util.ability_ready(r) end
    return true
end

local function in_range(lo, hi, v)                     -- Range.InRange / NotSet
    if (lo or 0) == 0 and (hi or 0) == 0 then return true end
    return v >= lo and v <= hi
end

local function any_aggro(ids)
    for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
        if type(m) == 'table' and m.is_npc and m.spawn_type == 16 and not dead(m) and has_aggroed(m) then return true end
    end
    return false
end

-- ActionFilters.BuffingFilter
function ef.buffing_ok(list, a, player, ids)
    if tonumber(a.on) ~= 1 or (a.n or '') == '' then return false end
    local kind, r = kind_of(a.n)
    if not kind then return false end
    local v = player.vitals
    if (kind == 'ma' or kind == 'trust') and r and (r.mp_cost or 0) > v.mp then return false end
    -- a spell this character can't cast (not learned, not this job): EasyFarm's EnsureCast fails on it; here it
    -- doesn't count as usable at all (his report 2026-10-21: a trust that never went out held up every pull)
    if (kind == 'ma' or kind == 'trust') and r and util.can_cast and not util.can_cast(r, player) then return false end
    if kind == 'ws' and not util.ws_fits(r.en) then return false end -- (the same for a weapon skill this weapon can't use)
    if kind == 'trust' then
        local fail = (state.ef_trust_fail or {})[r.en]
        if fail and fail > clock() then return false end
        local p = windower.ffxi.get_party() or {}
        local leader = p.party1_leader
        if leader and leader ~= 0 and leader ~= player.id and p.p1 and p.p1.name then return false end   -- only the leader calls trusts
    end
    if kind == 'ws' and v.tp < 1000 then return false end
    if kind == 'ja' and r and (r.tp_cost or 0) > v.tp then return false end
    -- (no "not set" for MP: its default is 0-100, so 0-0 really means at 0 MP; it used to fire at any MP)
    if not BL.mp_ok(a, v) then return false end
    if not in_range(a.tpl, a.tph, v.tp) then return false end
    local m = meta(list, a)
    if (a.lim or 0) ~= 0 and m.uses >= a.lim then return false end
    if not recastable(kind, r, player) then return false end
    if (kind == 'ma' or kind == 'trust') and (has(player, 'silence', 'mute') or control(player)) then return false end
    if (kind == 'ja' or kind == 'ws') and (has(player, 'amnesia') or control(player)) then return false end
    if ((a.pl or 0) ~= 0 or (a.ph or 0) ~= 0) and (v.hpp > a.ph or v.hpp < a.pl) then return false end
    if (a.st or '') ~= '' then
        local id = util.buff_id(a.st)
        local present = id and util.has_buff(player.buffs, id) or false
        if present and tonumber(a.sp) ~= 1 then return false end
        if not present and tonumber(a.sp) == 1 then return false end
    end
    if (a.rc or 0) ~= 0 and m.last > clock() then return false end
    if kind == 'trust' and any_aggro(ids) then return false end
    return true
end

-- ActionFilters.TargetedFilter
function ef.targeted_ok(list, a, player, ids, unit)
    if not ef.buffing_ok(list, a, player, ids) then return false end
    if ((a.tl or 0) ~= 0 or (a.th or 0) ~= 0) and ((unit.hpp or 0) > a.th or (unit.hpp or 0) < a.tl) then return false end
    if (a.tn or '') ~= '' and not (unit.name or ''):lower():find(a.tn:lower(), 1, true) then return false end
    return true
end

------------------------------------------------------------------------
-- Moving, facing, targeting (EasyFarm's Navigator and Player.SetTarget)
------------------------------------------------------------------------
-- (its own "am I moving" flag: Vanguard's state.running is cleared elsewhere, so a stop through it never went out and he
-- ran past the mob and back - his report 2026-10-21: "approach just makes him run back and forth")
local moving = false
local function reset_nav()
    if moving then windower.ffxi.run(false) moving = false end
    h.stop_running()
end
local function goto_pos(me, pos, tol)                   -- Navigator.GotoNPC / GotoWaypoint, one step per pass
    local dx, dy = pos.x - me.x, pos.y - me.y
    if math.sqrt(dx * dx + dy * dy) <= tol then reset_nav() return true end
    if h.run_toward(me, pos) then moving = true end       -- (not while DO NOT MOVE or a spell / song is being cast)
    return false
end
local function face(me, mob) h.face(me, mob) end
-- a mob tried MAX_TRIES times without the fight starting: left alone for 2 minutes (unless it comes for us)
local function give_up(t, what)
    SKIP[t.id] = clock() + 120
    TRIES[t.id] = nil
    h.log(('[EasyFarm] %s: %s %d times and never fought - leaving it for 2 minutes'):format(t.name, what, MAX_TRIES))
    if M.target and M.target.id == t.id then M.target, M.prog = nil, nil reset_nav() end   -- (not another mob's walk)
end

-- Player.SetTarget (memory) -> normal commands: the party's mob with /ta <bt>, else /targetbnpc (nearest enemy)
local function set_target(target)
    local t = windower.ffxi.get_mob_by_target('t')
    if t and t.id == target.id then return true end
    if h.recently('ef:target', 1) then return false end
    -- (Phase 1.3) right next to it and still not targeted after 3 tries 2.5 s apart (out of sight, behind another
    -- one): leave it. Not one that is fighting us (it comes to us anyway) - a tries count is for mobs standing there.
    if dist(target) <= C.melee + 2 and not has_aggroed(target) then
        local tr = tries_of(target.id)
        if clock() - (tr.target_t or -99) >= 2.5 then
            if tr.target >= MAX_TRIES then give_up(target, 'tried to target it') return false end
            tr.target, tr.target_t = tr.target + 1, clock()
        end
    end
    h.mark('ef:target')
    local bt = windower.ffxi.get_mob_by_target('bt')
    if bt and bt.id == target.id then windower.send_command('input /ta <bt>')
    else windower.send_command('input /targetbnpc') end
    return false
end

-- one action, the Executor way (CastSpell / CastAbility); true when it was sent
local function use(list, a, target, player)
    local kind, r = kind_of(a.n)
    if not kind then return false end
    local tgt = target_of(kind, r)
    local sent = false
    if kind == 'ma' or kind == 'trust' then
        sent = h.try_cast(r.en, tgt, 'EasyFarm ' .. list, player)
    elseif kind == 'ja' then
        windower.send_command(('input /ja "%s" %s'):format(r.en, tgt)) sent = true
    elseif kind == 'ws' then
        sent = h.use_ws(r.en)
    elseif kind == 'item' then
        windower.send_command(('input /item "%s" %s'):format(r.en, tgt)) sent = true
    elseif kind == 'ra' then
        windower.send_command('input /ra <t>') sent = true
    end
    local m = meta(list, a)
    -- Not sent (0.99.2): since 0.99.1 a spell waits half a second for the character to stand still, and that pass
    -- still counted as a use, started the action's recast and paused for the whole cast time - a pull limited to 1 use
    -- was "used" without ever being cast. Now a short pause and another try; only after 8 tries in a row does it count
    -- as used, so a spell the game keeps refusing can't hold everything up.
    if not sent then
        m.fails = (m.fails or 0) + 1
        if m.fails < 8 then
            state.ef_wait = clock() + 0.35
            return false
        end
    end
    m.fails = 0
    m.uses = m.uses + 1
    m.last = clock() + (a.rc or 0)
    -- TimeWaiter.Pause(GlobalCooldown) after each action (+ the cast itself: MonitorCast)
    local cast = (kind == 'ma' or kind == 'trust') and r and (r.cast_time or 0) or 0
    state.ef_wait = clock() + C.gcd + cast + 0.1
    if sent then h.log(('[EasyFarm] %s%s'):format(r and r.en or a.n, target and (' -> ' .. target.name) or '')) end
    return sent
end

-- Executor.UseTargetedActions: move into the action's distance, face, target, use (one action per pass)
local function use_targeted(list, a, target, player, me)
    local d = (a.d or 0) > 0 and a.d or 21
    if dist(target) > d then goto_pos(me, target, d) return 'moving' end
    face(me, target)
    if not set_target(target) then return 'targeting' end
    reset_nav()
    use(list, a, target, player)
    return 'used'
end
-- Executor.UseBuffingActions: the first one that passes, this pass
-- AutoSkillchain picked in Battles (farm.ws_use): its next weapon skill, through the job's weapon skill path (do_ws), so
-- the finisher, Aftermath and party skillchains keep their turn. A skillchain has a time window: ahead of the Battle list.
local function chain_turn(player, t)
    if not wschain.due(player, t) or not h.do_ws(player) then return false end
    state.ef_wait = clock() + C.gcd + 0.1
    return true
end

local function use_buffing(list, actions, player, ids)
    for _, a in ipairs(actions) do
        if ef.buffing_ok(list, a, player, ids) then use(list, a, nil, player) return true end
    end
    return false
end

------------------------------------------------------------------------
-- The states
------------------------------------------------------------------------
local function target_ok(ids) return M.target and ef.mob_filter(M.target, ids) end

-- No NEW mob while I or a party player (not a trust, not someone KO'd) is under farm.pull_hp (50 %; 0 = off).
-- His wipes of 2026-11-14 (BLU + NIN + WAR on Apex Toads, no healer): in the last minute he used White Wind five
-- times and still pulled two more toads, the last one 9 s before the KO. A mob already on us is always fought.
local function hold_pull(player, ids)
    local floor = num(S.farm.pull_hp, 50)
    if floor <= 0 or any_aggro(ids) then return nil end
    local why
    local hpp = (player.vitals or {}).hpp or 100
    if hpp < floor then why = ('my HP is %d%%'):format(hpp) end
    if not why then
        local p = windower.ffxi.get_party() or {}
        for _, k in ipairs({ 'p1', 'p2', 'p3', 'p4', 'p5' }) do
            local m = p[k]
            if m and m.name and m.mob and not m.mob.is_npc and (m.hpp or 0) > 0 and m.hpp < floor and dist(m.mob) < 30 then
                why = ('%s is at %d%% HP'):format(m.name, m.hpp)
                break
            end
        end
    end
    if why and not h.recently('ef:hold', 30) then h.mark('ef:hold') h.log(('[EasyFarm] Not pulling: %s (pulls again at %d%%)'):format(why, floor)) end
    return why
end
ef.hold_pull = hold_pull
-- 1.6.0 (his choice 2026-12-02, "path A"): farming says where and what to fight, the Combat tab how. The fight rules
-- (start / battle / finish / healing / ws) are the Combat tab's; while this engine farms it runs them at its own
-- moments (start of a fight, after a kill...) and vg_blist runs the same rules everywhere else. Trusts are the Team
-- tab's list now (do_trusts), not a farming list.
local function list_of(name) if name == 'trusts' then return {} end return BL.get(name) end
local function any_enabled(name)
    for _, a in ipairs(list_of(name)) do if tonumber(a.on) == 1 then return true end end
    return false
end

local Rest, Trusts, Healing          -- (checks used by other states)

Rest = {
    check = function(player, ids)
        if dots(player) then return false end
        if any_aggro(ids) then return false end
        if player.status == 1 then return false end
        local v = player.vitals
        local healing = player.status == 33
        if C.rest_hp and (v.hpp <= C.hp_low or (v.hpp < C.hp_high and healing)) then return true end
        if C.rest_mp and (v.max_mp or 0) > 0 and (v.mpp <= C.mp_low or (v.mpp < C.mp_high and healing)) then return true end
        return false
    end,
    run = function(player)
        if player.status ~= 33 and not h.recently('ef:heal', 2) then h.mark('ef:heal') windower.send_command('input /heal on') end
    end,
    exit = function(player)
        if player.status == 33 then windower.send_command('input /heal off') end
    end,
}

-- SummonTrustsState
local function trust_in_party(name, plist)
    local comp = name:gsub(' %(UC%)', ''):gsub(' II', ''):gsub('AA', 'Ark'):gsub(' ', '')
    for i = 2, #plist do
        if plist[i].name == comp then
            if state.ef_trust_tries then state.ef_trust_tries[name] = nil end
            return true
        end
    end
    return false
end
local function party_has_space(plist) return #plist < 6 end
local function trusts_count(plist)
    local n = 0
    for i = 2, #plist do
        local mob = plist[i].mob or windower.ffxi.get_mob_by_name(plist[i].name)
        if mob and mob.is_npc then n = n + 1 end
    end
    return n
end
Trusts = {
    check = function(player, ids, plist)
        if Rest.check(player, ids) then return false end
        if player.status ~= 0 then return false end
        for _, t in ipairs(list_of('trusts')) do
            if tonumber(t.on) == 1 and ef.buffing_ok('trusts', t, player, ids) then
                if not trust_in_party(t.n, plist) and party_has_space(plist) and trusts_count(plist) < C.trust_size then return true end
            end
        end
        return false
    end,
    run = function(player, ids, plist)
        if player.status == 1 then return end
        for _, t in ipairs(list_of('trusts')) do
            if tonumber(t.on) == 1 and not trust_in_party(t.n, plist) and party_has_space(plist) and ef.buffing_ok('trusts', t, player, ids) then
                state.ef_trust_tries = state.ef_trust_tries or {}
                local tr = state.ef_trust_tries[t.n]
                if tr and clock() - tr > 20 then
                    -- called 20 s ago and still not here (not allowed in this area, the party is full...): skip it
                    state.ef_trust_fail = state.ef_trust_fail or {}
                    state.ef_trust_fail[t.n] = clock() + 120
                    state.ef_trust_tries[t.n] = nil
                    h.log(("[EasyFarm] %s didn't join: skipping it for 2 minutes"):format(t.n))
                    return
                end
                if use('trusts', t, nil, player) and not tr then state.ef_trust_tries[t.n] = clock() end
                return
            end
        end
    end,
}

Healing = {
    check = function(player, ids)
        if Rest.check(player, ids) then return false end
        for _, a in ipairs(list_of('healing')) do if ef.buffing_ok('healing', a, player, ids) then return true end end
        return false
    end,
    enter = function(player)
        if player.status == 33 then windower.send_command('input /heal off') end
        reset_nav()
    end,
    run = function(player, ids) use_buffing('healing', list_of('healing'), player, ids) end,
}

local STATES = {
    { name = 'Dead', pri = 7,
      check = function(player) return player.status == 2 or player.status == 3 end,
      run = function()
          reset_nav()
          if not h.recently('ef:dead', 10) then
              h.mark('ef:dead')
              h.log('[EasyFarm] KO: pausing')
              windower.send_command('vg farming pause')
          end
      end },
    { name = 'Zone', pri = 7,
      check = function()
          local z = (windower.ffxi.get_info() or {}).zone
          return M.zone ~= nil and z ~= M.zone
      end,
      run = function()
          M.zone = (windower.ffxi.get_info() or {}).zone
          M.target = nil
          reset_nav()
      end },
    { name = 'SetTarget', pri = 7,
      check = function(player, ids)
          -- The nearest enemy (his request 2026-10-22: "make sure that the farming section targets the nearest enemy").
          -- EasyFarm sorts party-claimed, then aggroed, then nearest, and keeps its pick; here it's simply the nearest
          -- one the filters allow, and until the fight starts a nearer one that shows up takes over. A mob that is
          -- already ours (claimed by the party, or fighting) is kept until it dies.
          local cur = target_ok(ids) and windower.ffxi.get_mob_by_id(M.target.id) or nil
          if cur and (party_claim(cur, ids) or fighting(cur) or player.status == 1) then TRIES[cur.id] = nil return false end
          if h.recently('ef:scan', 1) then return false end            -- UnitArrayCheckRate 1 s
          h.mark('ef:scan')
          -- between fights: the Finish list first (End clears this; 6 s at most, and never with a mob on us)
          if M.end_pending then
              if any_aggro(ids) or clock() - M.end_pending > 6 then M.end_pending, M.end_used = nil, nil else return false end
          end
          -- Phase 2 2.3: with a map of the zone, nearest by walking distance; a mob with no way to it on the map, or
          -- whose way round is more than twice the straight line, is left alone (said once) - unless it is on us or
          -- the party (it comes to us)
          local me = windower.ffxi.get_mob_by_target('me')
          local function wdist(m, current)
              if not me or has_aggroed(m) or party_claim(m, ids) then return dist(m) end
              local ok, len = nav.reachable(me, m, current)
              if not ok then return nil end
              return len or dist(m)
          end
          -- the current one is looked at first (before the others use up the plans of this moment), and is never
          -- counted as twice its straight line for want of a look: it would lose to any looked-at mob a bit nearer
          local cd = cur and (wdist(cur, true) or math.huge)   -- (the map shows no way to it: any other is better)
          local best, bd
          for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
              if type(m) == 'table' and m.is_npc and m.spawn_type == 16 and ef.mob_filter(m, ids) then
                  local d
                  if cur and m.id == cur.id then d = cd < math.huge and cd or nil else d = wdist(m) end
                  if d and (not bd or d < bd) then best, bd = m, d end
              end
          end
          if cur and best and best.id ~= cur.id and bd >= cd - 1 then return false end   -- (not worth switching)
          if best and (not cur or best.id ~= cur.id) then
              -- a new mob: EasyFarm's End state resets each action's Usages and runs the Finish list after a fight, but
              -- here a new target is picked at once, so End never ran - a pull with a use limit (Fire, limit 2) stayed
              -- used up for the rest of the run (his KO 2026-11-12: no pull after 23:02, then mobs hit from 7-10 yalms)
              for _, m in pairs(state.ef_meta or {}) do m.uses = 0 end
              -- (0.99.2) the fight just ended: the next mob is not picked on this pass. First the Finish list gets
              -- its turn with no target (before, the new mob was already picked and, with no pull list, Battle
              -- actions went out on it ahead of the Finish list). A mob that is on us is picked at once.
              if M.target and not cur and any_enabled('finish') and not any_aggro(ids) then
                  M.end_pending = clock()
                  M.target = nil
                  return false
              end
              M.target = best
              -- (Phase 1.3) logged once per mob: the same mob picked again (the filters flicker while she walks a
              -- ramp or round an obstacle) filled the log with "Now targeting" lines that looked like a loop
              if M.logged ~= best.id then
                  M.logged = best.id
                  h.log(('[EasyFarm] Now targeting %s : %d (%.1f yalms)'):format(best.name, best.id, bd))
              end
          elseif not best then
              M.target = nil
          end
          return false
      end },
    { name = 'SetFighting', pri = 7,
      check = function(player, ids)
          if target_ok(ids) then
              local t = windower.ffxi.get_mob_by_id(M.target.id)
              if not any_enabled('pull') then M.fighting = true return true end
              M.fighting = fighting(t)
              return M.fighting
          end
          M.fighting = false
          return false
      end },
    { name = 'SummonTrusts', pri = 6, check = function(...) return Trusts.check(...) end, run = function(...) Trusts.run(...) end },
    { name = 'Follow', pri = 5,
      check = function(player, ids)
          if M.fighting then return false end
          if Rest.check(player, ids) then return false end
          if C.follow == '' then return false end
          local p = windower.ffxi.get_mob_by_name(C.follow)
          if not p then return false end
          return dist(p) > C.follow_dist
      end,
      enter = function(player)
          if player.status == 33 then windower.send_command('input /heal off') end
          if player.status == 1 then windower.send_command('input /attack off') end
      end,
      run = function(player, ids, plist, me)
          local p = windower.ffxi.get_mob_by_name(C.follow)
          if p then goto_pos(me, p, C.follow_dist) end
      end },
    { name = 'Start', pri = 5,
      check = function(player, ids)
          if M.end_pending then return false end
          if Rest.check(player, ids) then return false end
          if not target_ok(ids) then return false end
          if hold_pull(player, ids) then return false end
          return not fighting(windower.ffxi.get_mob_by_id(M.target.id))
      end,
      enter = function() reset_nav() end,
      run = function(player, ids) use_buffing('start', list_of('start'), player, ids) end },
    { name = 'Pull', pri = 4,
      check = function(player, ids, plist)
          if M.fighting or M.end_pending then return false end
          if Rest.check(player, ids) then return false end
          if Trusts.check(player, ids, plist) then return false end
          if not target_ok(ids) then return false end
          if not fighting(windower.ffxi.get_mob_by_id(M.target.id)) and hold_pull(player, ids) then return false end
          return any_enabled('pull')
      end,
      enter = function() reset_nav() end,
      run = function(player, ids, plist, me)
          local t = windower.ffxi.get_mob_by_id(M.target.id)
          if not t then M.target = nil return end                     -- (gone: despawned / out of the mob array)
          -- (Phase 1.3) pulled 3 times (Provoke...) and it never came / never became the party's: leave it
          local tr = tries_of(t.id)
          if tr.pull >= MAX_TRIES and not fighting(t) and not party_claim(t, ids) then give_up(t, 'pulled') return end
          for _, a in ipairs(list_of('pull')) do
              if ef.targeted_ok('pull', a, player, ids, t) then
                  if use_targeted('pull', a, t, player, me) == 'used' then M.pulled = t.id tr.pull = tr.pull + 1 end
                  return
              end
          end
      end },
    { name = 'Battle', pri = 3,
      check = function(player, ids, plist)
          if Rest.check(player, ids) then return false end
          if Trusts.check(player, ids, plist) then return false end
          if not M.fighting then return false end
          if not target_ok(ids) then return false end
          if C.engage then return player.status == 1 end
          return true
      end,
      enter = function(player)
          if player.status == 33 then windower.send_command('input /heal off') end
          reset_nav()
      end,
      run = function(player, ids, plist, me)
          local t = windower.ffxi.get_mob_by_id(M.target.id)
          if player.status == 1 and chain_turn(player, t) then return end
          for _, a in ipairs(list_of('battle')) do
              if ef.targeted_ok('battle', a, player, ids, t) then use_targeted('battle', a, t, player, me) return end
          end
      end },
    { name = 'End', pri = 3,
      check = function(player, ids)
          if Rest.check(player, ids) then return false end
          return M.end_pending or not target_ok(ids)
      end,
      enter = function(player, ids)
          reset_nav()
          if player.status == 1 and not target_ok(ids) then windower.send_command('input /attack off') end
      end,
      run = function(player, ids)
          -- (every Finish action that is ready gets its turn, one per pass, before the next mob is picked)
          -- (each one once per fight: an item or an ability with no recast must not repeat until the time is up)
          if M.end_pending then
              M.end_used = M.end_used or {}
              local used = false
              for i, a in ipairs(list_of('finish')) do
                  if not M.end_used[i] and ef.buffing_ok('finish', a, player, ids) then
                      M.end_used[i] = true
                      use('finish', a, nil, player)
                      used = true
                      break
                  end
              end
              if not used then M.end_pending, M.end_used = nil, nil end
          else
              M.end_used = nil
              use_buffing('finish', list_of('finish'), player, ids)
          end
          for k, m in pairs(state.ef_meta or {}) do m.uses = 0 end          -- action.Usages = 0
      end },
    { name = 'Rest', pri = 2, check = function(...) return Rest.check(...) end, run = function(p) Rest.run(p) end,
      exit = function(p) Rest.exit(p) end },
    { name = 'Weaponskill', pri = 2,
      check = function(player, ids)
          if Rest.check(player, ids) then return false end
          if not target_ok(ids) then return false end
          return player.status == 1
      end,
      run = function(player, ids, plist, me)
          if player.status ~= 1 then return end
          local t = windower.ffxi.get_mob_by_id(M.target.id)
          if wschain.in_charge(t) then chain_turn(player, t) return end
          if not wschain.mp_ok(player) then return end                -- (Weapon skill MP limit: for every weapon skill)
          for _, a in ipairs(list_of('ws')) do
              if ef.targeted_ok('ws', a, player, ids, t) then use_targeted('ws', a, t, player, me) return end
          end
      end },
    { name = 'Healing', pri = 2, check = function(...) return Healing.check(...) end, enter = function(p) Healing.enter(p) end,
      run = function(p, ids) Healing.run(p, ids) end },
    { name = 'Travel', pri = 1,
      check = function(player, ids, plist)
          if #ROUTE == 0 then return false end
          if target_ok(ids) then return false end
          if Rest.check(player, ids) then return false end
          if Healing.check(player, ids) then return false end
          if Trusts.check(player, ids, plist) then return false end
          if has(player, 'bind') or control(player) then return false end
          return true
      end,
      run = function(player, ids, plist, me)
          -- Route.GetNextPosition: the next waypoint (the nearest when more than 15 away); a straight route turns
          -- round at its end, a circular one starts over
          local pts = M.route or ROUTE
          if M.route_i > #pts then
              if S.farm.loop == false then
                  local rev = {}
                  for i = #pts, 1, -1 do rev[#rev + 1] = pts[i] end
                  M.route, pts = rev, rev
              end
              M.route_i = 1
          end
          local w = pts[M.route_i]
          local dx, dy = w.x - me.x, w.y - me.y
          local dw = math.sqrt(dx * dx + dy * dy)
          if dw > 15 then
              local best, bd = 1, nil
              for i, p in ipairs(pts) do
                  local ex, ey = p.x - me.x, p.y - me.y
                  local d = math.sqrt(ex * ex + ey * ey)
                  if not bd or d < bd then best, bd = i, d end
              end
              -- (only a jump to a nearer point: with waypoints far apart it kept going back to the one it stood on)
              if bd and bd < dw and best ~= M.route_i - 1 then M.route_i = best w = pts[best] end
          end
          -- 1.7.4 (his report 2026-12-11, routes "in short bursts instead of a fluent run"): reaching a waypoint used to
          -- stop the run (goto_pos stops on arrival), every ~4 yalms; now it turns straight on to the next one
          local wx, wy = w.x - me.x, w.y - me.y
          -- (1.7.5) already past it (gone round something next to it): beyond it toward the next point
          local nx = pts[M.route_i + 1]
          local round = state.path_done_t and clock() - state.path_done_t < 3   -- (just went the learned way round)
          local passed = round and nx and math.sqrt(wx * wx + wy * wy) < 10 and ((me.x - w.x) * (nx.x - w.x) + (me.y - w.y) * (nx.y - w.y)) > 0
          -- (1.7.7) a point right by a known zone exit counts as reached: walking to it would run into the next zone
          local zlx = package.loaded.vg_zonelines
          if math.sqrt(wx * wx + wy * wy) <= 1.5 or passed or (zlx and zlx.near_exit(w.x, w.y)) then
              M.route_i = M.route_i + 1
              local nxt = pts[M.route_i]
              if nxt and h.run_toward(me, nxt) then moving = true end
          elseif h.run_toward(me, w) then moving = true end
      end,
      exit = function() reset_nav() end },
    { name = 'Approach', pri = 0,
      check = function(player, ids, plist)
          if Rest.check(player, ids) then return false end
          if Trusts.check(player, ids, plist) then return false end
          if not target_ok(ids) then return false end
          local t = windower.ffxi.get_mob_by_id(M.target.id)
          if fighting(t) then return true end
          if hold_pull(player, ids) then return false end
          local usable = false
          for _, a in ipairs(list_of('pull')) do if ef.buffing_ok('pull', a, player, ids) then usable = true break end end
          if not usable then return true end
          return dist(t) < 8
      end,
      run = function(player, ids, plist, me)
          local t = windower.ffxi.get_mob_by_id(M.target.id)
          -- "Wait before approaching" (his request 2026-10-27: "immediately, wait 1,2,3,4,5 seconds before approaching"):
          -- the clock starts when this mob first needs approaching (picked, or pulled and coming); until then he stays put,
          -- facing it (engaging still happens if it's close enough)
          if M.approach_for ~= t.id then M.approach_for, M.approach_at = t.id, clock() end
          local waiting = C.approach_wait > 0 and clock() - M.approach_at < C.approach_wait
          -- (goto_pos stops once within Melee Distance; before, nothing stopped him there and he ran past the mob)
          -- (a mob on the party that stayed out of reach: closed in on even with Approach off - vg_farm's stuck check)
          local close_in = state.farm_close_in == t.id and fighting(t)
          if (C.approach and not waiting) or close_in then goto_pos(me, t, C.melee) else reset_nav() end
          -- 1.7.4 (his report 2026-12-11: CharB "got stuck trying to go through a fence"): walking to a mob that isn't
          -- coming and getting no yalm closer for 15 s (30 s while going around something): it is out of reach -
          -- skipped for 2 minutes, the next one is picked
          if (C.approach and not waiting) and not fighting(t) and dist(t) > C.melee + 1 then
              local pg = M.prog
              if not pg or pg.id ~= t.id then pg = { id = t.id, best = dist(t), t = clock() } M.prog = pg end
              if dist(t) < pg.best - 1 then pg.best, pg.t = dist(t), clock() end
              if h.detouring and h.detouring() then pg.detoured = true end
              if clock() - pg.t > (pg.detoured and 30 or 15) then
                  SKIP[t.id] = clock() + 120
                  h.log(('[EasyFarm] Can\'t get to %s (no closer in %d s) - leaving it for 2 minutes'):format(t.name, pg.detoured and 30 or 15))
                  M.target, M.prog = nil, nil
                  if package.loaded.vg_safety then package.loaded.vg_safety.reset_detour() end
                  reset_nav()
                  return
              end
          end
          face(me, t)
          local targeted = set_target(t)
          -- Approach off: only a mob that is coming (fighting) or already in reach is engaged; /attack on one standing
          -- 7-25 yalms away did nothing but start the 25 s "out of reach" clock (his KO 2026-11-12)
          local reachable = C.approach or fighting(t) or dist(t) <= C.melee + 2
          if not reachable and M.wait_note ~= t.id then
              M.wait_note = t.id
              h.log(('[EasyFarm] %s is %.0f yalms away, no pull ready and Approach is off: waiting for a pull'):format(t.name, dist(t)))
          end
          if C.engage and targeted and reachable and player.status ~= 1 and dist(t) < 25 and not h.recently('ef:attack', 2) then
              -- (Phase 1.3) 3 /attack within reach that didn't engage: leave it (counted only in reach - from afar
              -- the /attack is the walk's "too far" and doesn't say the mob can't be fought)
              local tr = tries_of(t.id)
              local close = dist(t) <= C.melee + 2 and not has_aggroed(t)      -- (one fighting us comes anyway)
              if close and tr.attack >= MAX_TRIES then give_up(t, 'engaged') return end
              if close then tr.attack = tr.attack + 1 end
              h.mark('ef:attack')
              if dist(t) <= C.melee + 0.5 or not C.approach then reset_nav() end
              windower.send_command('input /attack <t>')
          end
      end },
}

------------------------------------------------------------------------
-- The loop (FiniteStateMachine.RunStateMachine), one pass per call
------------------------------------------------------------------------
function ef.active()
    return S.modules.farm and S.enabled and (S.farm.engine or 'easyfarm') == 'easyfarm'
end

-- the state that is doing something now, for the app's status bar
local function describe(name, player)
    local t = M.target and windower.ffxi.get_mob_by_id(M.target.id)
    local tn = t and t.name or 'a mob'
    return ({ Dead = 'KO', Zone = 'zoning', SummonTrusts = 'calling trusts', Follow = 'following ' .. C.follow,
              Start = 'starting on ' .. tn, Pull = 'pulling ' .. tn, Battle = 'fighting ' .. tn, End = 'no target',
              Rest = 'resting', Weaponskill = 'fighting ' .. tn, Healing = 'healing', Travel = 'walking the route',
              Approach = (player.status == 1 and 'fighting ' or 'approaching ') .. tn })[name] or name
end

function ef.start()
    -- StartEngineState: every action's recast timer starts now; a fresh machine
    state.ef_meta, state.ef_cache, state.ef_wait = {}, {}, 0
    M.target, M.fighting, M.route_i, M.route = nil, false, 1, nil
    SKIP, M.prog, TRIES, M.logged = {}, nil, {}, nil
    M.zone = (windower.ffxi.get_info() or {}).zone
    M.started = true
end

function ef.tick(player)
    C = cfg()
    BL = BL or require('vg_blist')
    ROUTE = route()
    if not M.started then ef.start() end
    local me = windower.ffxi.get_mob_by_target('me')
    if not me then return true end
    -- Engaged: always face the mob being fought, every pass - also during the pauses below, and when the game's
    -- target isn't the one picked (then that one is the target now) (his report 2026-10-22: "sometimes the vanguard
    -- will not face the monsters")
    if player.status == 1 then
        if next(TRIES) then TRIES = {} end                         -- fighting: every mob's tries start over (Phase 1.3)
        M.logged = nil                                             -- (the next pick is logged, even the same id respawned)
        local t = windower.ffxi.get_mob_by_target('t') or windower.ffxi.get_mob_by_target('bt')
        if t and t.is_npc and t.spawn_type == 16 and (t.hpp or 0) > 0 then
            if not M.target or M.target.id ~= t.id then M.target = t end
            face(me, t)
        end
    end
    -- the Executor's waits (global cooldown, a cast in progress): EasyFarm's thread sleeps; nothing happens meanwhile
    -- (and standing still meanwhile: EasyFarm's walking always finishes before a pause; left running, he ran past the
    -- mob and back again and again - his report 2026-10-21: "approach just makes him run back and forth")
    if (state.ef_wait or 0) > clock() or (state.busy_until or 0) > clock() then
        -- 1.7.4 (his report 2026-12-11: route running "in short bursts"): walking the route (Travel), the short wait after
        -- an ability keeps walking; walking to a mob still stops (it ran past the mob and back, 2026-10-21); casting stops
        local travel_state
        for _, st in ipairs(STATES) do if st.name == 'Travel' then travel_state = st end end
        if state.ef_cache and state.ef_cache.Travel and not M.target and (state.casting_until or 0) <= clock() and travel_state then
            local ids, plist = party_ids()
            if travel_state.check(player, ids, plist, me) then pcall(travel_state.run, player, ids, plist, me) return true end
        end
        reset_nav() return true
    end
    local wait_before = state.ef_wait or 0
    local ids, plist = party_ids()
    state.ef_cache = state.ef_cache or {}
    local doing
    for _, st in ipairs(STATES) do                                 -- (already in priority order)
        local ok, runnable = pcall(st.check, player, ids, plist, me)
        runnable = ok and runnable or false
        if state.ef_cache[st.name] ~= runnable then
            if runnable and st.enter then pcall(st.enter, player, ids, plist, me) end
            if not runnable and st.exit then pcall(st.exit, player, ids, plist, me) end
            state.ef_cache[st.name] = runnable
        end
        if runnable and st.run then
            local okr, err = pcall(st.run, player, ids, plist, me)
            if not okr then h.log('[EasyFarm] ' .. st.name .. ': ' .. tostring(err)) end
            if st.name ~= 'SetFighting' and st.name ~= 'SetTarget' then doing = doing or st.name end
        end
        if (state.ef_wait or 0) > clock() then break end           -- an action went out: the pause starts now
    end
    if h.status then h.status(doing and describe(doing, player) or 'looking for a target') end
    -- true: EasyFarm acted or is busy (an action sent, walking, resting, following); false: nothing for it to do
    -- this pass - the job's own features may take a turn (Vanguard.lua)
    local acted = (state.ef_wait or 0) ~= wait_before or moving or player.status == 33
        or doing == 'Rest' or doing == 'Dead' or doing == 'Zone'
    return acted
end

function ef.target() return M.target end                           -- (for the tests)
function ef.tries(id) return TRIES[id] end
function ef.states() return STATES end

function ef.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return ef
