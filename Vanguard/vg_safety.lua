--[[
Vanguard: gear modes, getting unstuck, and not running unattended (round 8, 2026-10-15).

  GearSwap sync   //vg defense physical|magical|off   every alt switches its GearSwap defense mode
                  (Mote-style files: "gs c set DefenseMode Physical" / "gs c reset DefenseMode"; change with
                  //vg set gear.physical ..., gear.magical ..., gear.off ...).  Ctrl+F7 with //vg keys on toggles.
                  //vg gs <command>   any GearSwap command on the alts, e.g. //vg gs cycle OffenseMode
                  Auto-defense (off by default): an alt under 40% HP in a fight switches to its physical
                  defense set until it's back over 75%.            //vg set gear.auto true
  Stuck recovery  Running but getting nowhere for 1 s (a rock, a tree, a wall, a fence - sliding along it counts): walks around it - to one
                  side, then further to the other side, then back and around - and tries the way again; the side
                  that worked last time is tried first. After 6 tries it tells the leader it's stuck. 1.7.1 (his
                  request 2026-12-08, "when farming if it runs into objects to go around them"): farming walks,
                  travel and every other walk take the detour too (before, only following did).
  Away safety     If the leader hasn't moved or fought for away.minutes (20), the alts pause themselves and
                  say so; they carry on as soon as the leader moves.   //vg set away.minutes 0 to turn off.
]]

local safety = {}
local util = require('vg_util')
local S, state, h

local function clock() return os.clock() end

------------------------------------------------------------------------
-- GearSwap sync
------------------------------------------------------------------------
local MODES = { physical = 'physical', phys = 'physical', pdt = 'physical', magical = 'magical', magic = 'magical',
                mdt = 'magical', off = 'off', none = 'off' }

function safety.apply_defense(mode)
    local cmd = S.gear[mode]
    if cmd and cmd ~= '' then windower.send_command(cmd) end
    state.defense = mode
end

-- On the leader: tell the alts.
function safety.defense(player, arg)
    local mode = MODES[(arg or ''):lower()]
    if arg == 'toggle' then mode = (state.defense_sent == 'physical') and 'off' or 'physical' end
    if not mode then h.log('Usage: //vg defense physical|magical|off') return end
    state.defense_sent = mode
    windower.send_ipc_message(('vg_gear %s defense %s'):format(player.name, mode))
    h.log('Alts defense: ' .. mode)
end

function safety.gs(player, rest)
    if not rest or rest == '' then h.log('Usage: //vg gs <GearSwap command>, e.g. //vg gs cycle OffenseMode') return end
    windower.send_ipc_message(('vg_gear %s gs %s'):format(player.name, rest))
    h.log('Alts: gs c ' .. rest)
end

function safety.on_gear(player, from, what, arg)
    if S.leader == '' or from:lower() ~= S.leader:lower() then return end
    if what == 'defense' and S.gear[arg] then safety.apply_defense(arg)
    elseif what == 'gs' then windower.send_command('gs c ' .. arg) end
end

-- Auto-defense on the alt itself.
function safety.auto_defense(player)
    if not S.gear.auto then return end
    local hpp = (player.vitals or {}).hpp or 100
    if player.status == 1 and hpp < 40 and state.defense ~= 'physical' then
        state.auto_defense = true
        safety.apply_defense('physical')
        h.log(('HP %d%%: defense set on'):format(hpp))
    elseif state.auto_defense and (hpp > 75 or player.status ~= 1) then
        state.auto_defense = false
        safety.apply_defense('off')
        h.log('Defense set off again')
    end
end

------------------------------------------------------------------------
-- Stuck recovery
------------------------------------------------------------------------
local watch = { x = nil, y = nil, t = 0, tries = 0, side = 1, good_side = nil, ended = 0 }
-- the detour tries: { angle off the way we were going (degrees; + = to 'side'), seconds, which side }
-- 1.7.4 (his report 2026-12-11, "she also got stuck trying to go through a fence"): a fence or a long wall needs going
-- along it, further each time, not a step to each side. Stuck again on the same thing (within 6 s of the last detour,
-- wanting the same way) carries on with the next try instead of starting over:
-- 1-2: along it to one side, 1.5 then 3 s; 3-4: the other side, 6 then 9 s (back past the start and on); 5: back and
-- away out of a corner; 6: the first side again, 12 s
-- 1.7.6 (his report 2026-12-12, "look how long the correction to pathing is taking, the bot is losing a considerable
-- amount of time"): it took 2 s of standing still to notice, and sliding along a fence or a box (the game slides you
-- along what you run into) never counted at all - it could scrape along it for ages. Now it is stuck as soon as it has
-- made under STUCK_RATE yalms a second of headway the way it wants to go, over STUCK_T s (a normal run makes ~5), and
-- the first tries go round at a slant (forward as well as sideways) instead of straight sideways.
-- A slanted try also ends early once it is clear of the thing: it is making headway the way it wants to go again (pressed
-- against a fence or a box a slant makes none), plus a moment more to clear the corner - not the whole time on past it.
local DETOUR = { { 65, 1.2, 1 }, { 70, 2.5, 1 }, { 70, 5, -1 }, { 70, 8, -1 }, { 135, 2, 1 }, { 75, 12, 1 } }
safety.MAX_TRIES = #DETOUR
local REST = 8
local HELD = { [2] = true, [7] = true, [10] = true, [11] = true, [19] = true, [28] = true }   -- sleep, petrify, stun, bind, sleep, terror
local STUCK_T, STUCK_RATE = 0.75, 0.8   -- (0.5 s straight after a detour try: still on the same thing?)

-- Called every tick after movement.
function safety.watch(player)
    local me = windower.ffxi.get_mob_by_target('me')
    -- (a weapon skill or spell keeps us standing: that's not being stuck - "Stuck: stepping around" came 4 s after
    -- nearly every Atonement in his real game)
    if state.no_move_until and clock() < state.no_move_until then watch.x, watch.tries = nil, 0 return end
    -- (1.16.3, his report 2027-01-01: "when assisting it'll try to run around weirdly") drawing or putting away the
    -- weapon (engaging / disengaging) holds the character a moment: that was "Stuck" right after nearly every engage,
    -- a detour into nothing, and a false "way round" learned there. So is being bound, asleep, stunned, petrified,
    -- terrorized: no moving, not a wall.
    local st = player and player.status
    if st ~= watch.status then watch.status, watch.hold_until = st, clock() + 2 end
    if clock() < (watch.hold_until or 0) then watch.x = nil return end
    for _, b in ipairs(player and player.buffs or {}) do
        if HELD[b] then watch.x, watch.tries = nil, 0 return end
    end
    -- going round it at a slant, and now getting ahead the way it wanted: past the end of it - on just a moment more
    if me and watch.dx and state.unstick_until and clock() < state.unstick_until and clock() - watch.dt0 > 0.6
        and (me.x - watch.dx) * watch.d[1] + (me.y - watch.dy) * watch.d[2] > 0.6 then
        state.unstick_until = math.min(state.unstick_until, clock() + 0.4)
        watch.dx = nil
    end
    if not me or not state.running or (state.unstick_until and clock() < state.unstick_until) then
        if not state.running then watch.x, watch.tries = nil, 0 end
        return
    end
    local d = state.run_dir or { 1, 0 }
    -- turned back (the end of a route, another mob behind it): whatever it was going round is behind it now
    if watch.tries > 0 and watch.d and d[1] * watch.d[1] + d[2] * watch.d[2] <= 0 then
        watch.tries, watch.ended, watch.x = 0, 0, nil
    end
    -- the detour just ran (this is the first look after it): from here the way was clear?
    if watch.tries > 0 and watch.ended == 0 then watch.ended = clock() watch.bx, watch.by = me.x, me.y end
    -- (1.7.5) the first spot 3 yalms past where it got stuck, the way it wanted to go: past the thing (vg_paths)
    if watch.tries > 0 and watch.ended > 0 and not watch.ex and watch.sx and watch.d
        and (me.x - watch.sx) * watch.d[1] + (me.y - watch.sy) * watch.d[2] > 3 then
        watch.ex, watch.ey = me.x, me.y
        -- past it (3 yalms beyond where it got stuck): remember the way round - next time the walk goes that way
        -- first instead of into the thing (it may stop to fight right after, so this is the moment, not later)
        if watch.bx then
            local ok, P = pcall(require, 'vg_paths')
            -- (1.7.6: a slanted try ends as soon as it is clear, right at the corner - the learned side point is kept
            -- 1.5 yalms further out to the side, so walking to it next time doesn't scrape the corner)
            local lx, ly = watch.bx - watch.sx, watch.by - watch.sy
            local along = lx * watch.d[1] + ly * watch.d[2]
            lx, ly = lx - along * watch.d[1], ly - along * watch.d[2]
            local ll = math.sqrt(lx * lx + ly * ly)
            local bx, by = watch.bx, watch.by
            if ll > 0.1 then bx, by = bx + lx / ll * 1.5, by + ly / ll * 1.5 end
            if ok and P.learn then P.learn(watch.sx, watch.sy, watch.d[1], watch.d[2], bx, by, watch.ex, watch.ey) end
        end
    end
    -- past it for good: 6 s on without getting stuck again
    if watch.tries > 0 and watch.ended > 0 and clock() - watch.ended > 6 then
        watch.good_side = watch.last_side                         -- that way round worked: first next time
        watch.tries, watch.ended = 0, 0
    end
    -- measuring from here: just started, or turned to a new way (headway is counted the way it wants to go now)
    -- (or moved a long way at once - a warp, a zone: nothing to do with running into things)
    local jump = watch.px and math.abs(me.x - watch.px) + math.abs(me.y - watch.py) > 8
    watch.px, watch.py = me.x, me.y
    if jump or not watch.x or not watch.wd or d[1] * watch.wd[1] + d[2] * watch.wd[2] < 0.85 then
        watch.x, watch.y, watch.t, watch.wd = me.x, me.y, clock(), { d[1], d[2] }
        return
    end
    local el = clock() - watch.t
    if el < ((watch.tries > 0 and clock() - watch.ended < 3) and 0.5 or STUCK_T) then return end
    -- (going round something: headway counts the way it wanted to go when it got stuck - sliding back along a fence
    -- towards the mob is not getting past it)
    local hd = watch.tries > 0 and watch.d or d
    local ahead = (me.x - watch.x) * hd[1] + (me.y - watch.y) * hd[2]
    if ahead >= STUCK_RATE * el then                               -- getting somewhere: measure the next stretch
        watch.x, watch.y, watch.t, watch.wd = me.x, me.y, clock(), { d[1], d[2] }
        return
    end
    -- stuck again on the same thing (soon after the last detour, wanting the same way): the next try, not try 1
    local same = watch.tries > 0 and watch.d and (d[1] * watch.d[1] + d[2] * watch.d[2]) > 0     -- (not turned back)
    if not same then watch.tries = 0 end
    -- stuck on the way to a learned point: it didn't help (vg_paths counts it against that point)
    if state.path_via then local ok, P = pcall(require, 'vg_paths') if ok and P.failed then P.failed() end end
    -- Phase 2 2.2: stuck even on the map's way (the map says open, the game doesn't): that spot costs more on the
    -- next plan, and the way is planned again once the detour is done (vg_nav; nothing when no map is loaded)
    local navm = package.loaded.vg_nav
    if navm and navm.blocked then navm.blocked(me.x, me.y, d[1], d[2]) end
    watch.ended = 0
    watch.tries = watch.tries + 1
    watch.x = nil                                                 -- (measured afresh after the detour)
    if watch.tries > #DETOUR then
        if not h.recently('stuck_alert', 60) and S.leader ~= '' then
            h.mark('stuck_alert')
            windower.send_ipc_message(('vg_alert %s %s|stuck, can\'t get to you'):format(S.leader, player.name))
        end
        -- 1.7.6 (his report 2026-12-12, CharB "kept running into a wall"): every try used - before, it then just ran
        -- on into it for good. Now it stops, stands REST s (farming / EasyFarm / routes move on to another mob or point
        -- meanwhile), then starts over, the other side first.
        h.log(("Stuck: can't find a way round - stopping for %d s"):format(REST))
        watch.rest_until = clock() + REST
        watch.tries, watch.ended, watch.x = 0, 0, nil
        watch.side = -(watch.side or 1)
        state.unstick_until = nil
        h.stop_running()
        return
    end
    if S.farm and S.farm.avoid == false then return end           -- Avoid Objects off (1.7.3): no going around
    if watch.tries == 1 then
        -- the side tried first: the one that got us round last time, else the other side from last time
        watch.side = watch.good_side or -watch.side
        watch.d = d                                    -- (the way we wanted to go, kept for all the tries)
        watch.sx, watch.sy, watch.bx, watch.ex = me.x, me.y, nil, nil   -- (where it got stuck: learned once past it)
    end
    local plan = DETOUR[watch.tries]
    local side = watch.side * plan[3]
    local wd = watch.d or d
    -- 1.19.0 (his report 2027-01-01: "constantly trying to fan out or run away which causes aggro"; Temenos: 30+
    -- detours a run, up to 12 s sideways): the way round isn't walked near a monster that isn't in the fight - the
    -- other side then, or only as far as it is clear; neither side clear: stand (REST) instead. Fighting (engaged) with
    -- the mob close (under 8'), a try is at most 2 s: what's in the way is the mob or the party, not a wall.
    local secs = plan[2]
    local bt0 = windower.ffxi.get_mob_by_target('bt')
    if player and player.status == 1 and bt0 and bt0.x and math.sqrt((bt0.x - me.x) ^ 2 + (bt0.y - me.y) ^ 2) < 8 then
        secs = math.min(secs, 2)
    end
    local function way(sd)
        local a = math.rad(plan[1]) * sd
        local c, s = math.cos(a), math.sin(a)
        return { wd[1] * c - wd[2] * s, wd[1] * s + wd[2] * c }
    end
    local function clear_for(v)                          -- seconds of that way before it comes near a monster
        local bt = windower.ffxi.get_mob_by_target('bt')
        local skip = { [bt and bt.id or false] = true, [state.walk_goal or false] = true }   -- (the mob fought / walked to)
        for t = 0.5, secs, 0.5 do
            if util.aggro_risk(me.x + v[1] * 5 * t, me.y + v[2] * 5 * t, util.AGGRO_R, skip) then return t - 0.5 end
        end
        return secs
    end
    local v = way(side)
    local ok_t = clear_for(v)
    if ok_t < secs then
        local v2 = way(-side)
        local ok2 = clear_for(v2)
        if ok2 > ok_t then side, v, ok_t = -side, v2, ok2 end
    end
    if ok_t < 0.5 then
        if not h.recently('stuck_mobs', 20) then h.mark('stuck_mobs') h.log('Stuck, but going round would bring monsters: standing a moment') end
        watch.rest_until = clock() + 3
        watch.x = nil
        state.unstick_until = nil
        h.stop_running()
        return
    end
    state.unstick = v                                                    -- the way we were going, turned
    state.unstick_until = clock() + ok_t
    watch.last_side = side
    if plan[1] < 90 then watch.dx, watch.dy, watch.dt0 = me.x, me.y, clock() else watch.dx = nil end   -- (ends when clear)
    h.log(watch.tries == 1 and 'Stuck: going around it' or ('Stuck: going around it (try %d)'):format(watch.tries))
end

-- The detour going on right now: its run direction, or nil. Every walk (h.run_toward) runs this way instead while it
-- lasts - farming used to send its own straight-line run straight after, so the step never happened.
function safety.detour()
    if S.farm and S.farm.stay or (S.enfeebler and S.enfeebler.on and S.enfeebler.stay) then return nil end
    if state.unstick_until and clock() < state.unstick_until then return state.unstick end
    return nil
end
function safety.trying() return watch.tries > 0 or safety.resting() end
-- every try used, standing a moment before starting over (run_toward walks nowhere meanwhile)
function safety.resting() return watch.rest_until ~= nil and clock() < watch.rest_until end
-- Going somewhere else now (a skipped route point, a mob given up on): the detour starts over for the new way
function safety.reset_detour()
    watch.tries, watch.ended, watch.x = 0, 0, nil
    state.unstick_until = nil
end

-- Called at the start of movement; returns true while stepping around.
function safety.unstick()
    if S.farm and S.farm.stay or (S.enfeebler and S.enfeebler.on and S.enfeebler.stay) then   -- DO NOT MOVE / enfeebler.stay
        state.unstick_until = nil return false                                      -- (no stepping around)
    end
    if (state.casting_until or 0) > clock() then return false end                 -- casting / singing: stand still
    if state.unstick_until and clock() < state.unstick_until then
        -- never towards a known zone exit (his report 2026-12-12: a detour while following ran CharB into Waughroon
        -- Shrine): slides past it; heading straight at it, this try ends and the next one goes another way
        local ux, uy = state.unstick[1], state.unstick[2]
        local zlx = package.loaded.vg_zonelines
        local me = zlx and windower.ffxi.get_mob_by_target('me')
        if me then ux, uy = zlx.steer(me, ux, uy, nil) end
        if not ux then
            state.unstick_until = nil
            h.stop_running()
            return false
        end
        windower.ffxi.run(ux, uy)
        state.running = true
        return true
    end
    return false
end

------------------------------------------------------------------------
-- Away safety (on the alt)
------------------------------------------------------------------------
local seen = { key = nil, t = clock(), last = nil }

-- anyone in the party fighting (engaged), or a mob that's after one of us: nobody is "away" then
-- (2026-12-15 wipe: CharC paused with "CharA hasn't moved for 20 min" while CharA stood at camp and
-- CharB brought the Locus Dire Bats to him; nobody cured CharB, both died)
local function party_busy(player)
    if player.status == 1 then return true end
    local ids = {}
    for _, m in pairs(windower.ffxi.get_party() or {}) do
        if type(m) == 'table' and m.mob then
            if m.mob.status == 1 then return true end
            ids[m.mob.id] = true
        end
    end
    for _, mob in pairs(windower.ffxi.get_mob_array() or {}) do
        if type(mob) == 'table' and mob.is_npc and mob.spawn_type == 16 and (mob.hpp or 0) > 0
           and (ids[mob.claim_id] or (mob.status == 1 and mob.target_index and mob.target_index > 0 and
                (function() local t = windower.ffxi.get_mob_by_index(mob.target_index) return t and ids[t.id] end)())) then
            return true
        end
    end
    return false
end

-- what the leader is doing, as a text: it changing means he's there (seen in the zone: spot, status, target, HP;
-- out of sight: his party-list line - zone, HP, MP, TP)
local function leader_key()
    local l = windower.ffxi.get_mob_by_name(S.leader)
    if l and l.x then
        return ('%.1f,%.1f,%d,%d,%d'):format(l.x, l.y, l.status or 0, l.target_index or 0, l.hpp or 0)
    end
    for _, m in pairs(windower.ffxi.get_party() or {}) do
        if type(m) == 'table' and m.name and m.name:lower() == S.leader:lower() then
            return ('party:%s,%s,%s,%s'):format(tostring(m.zone), tostring(m.hp), tostring(m.mp), tostring(m.tp))
        end
    end
    return nil
end

function safety.reset_away() seen.key, seen.t, seen.last = nil, clock(), clock() end

-- Returns true while paused because the leader is away.
function safety.away(player)
    local minutes = tonumber(S.away.minutes) or 0
    local now = clock()
    -- not checked for a while (Vanguard was off, zoning): the clock starts now, never a pause on switching on
    if not seen.last or now - seen.last > 5 then seen.t = now end
    seen.last = now
    if minutes <= 0 or S.leader == '' or S.leader:lower() == (player.name or ''):lower() then
        state.away, seen.t = false, now                 -- (the leader never pauses himself)
        return false
    end
    local back = false
    if party_busy(player) then seen.t, back = now, true end
    local key = leader_key()
    if key and key ~= seen.key then seen.key, seen.t, back = key, now, true end
    if state.away and back then
        state.away = false
        h.log(S.leader .. ' is back (or the party is fighting): carrying on')
    end
    if not state.away and now - seen.t > minutes * 60 then
        state.away = true
        h.stop_running()
        h.log(('%s hasn\'t moved for %d min and nobody is fighting: pausing until you\'re back'):format(S.leader, minutes))
        windower.send_ipc_message(('vg_alert %s %s|paused: you\'ve been away %d min'):format(S.leader, player.name, minutes))
    end
    return state.away
end

function safety.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return safety
