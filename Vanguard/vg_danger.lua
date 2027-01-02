--[[
Vanguard: danger awareness (1.12.0; his "yes start danger awareness and publish", 2026-12-28). Every character, with no
setup, reacts when a monster readies a dangerous TP move (the "readies" message comes 1-3 s before it goes off):

  Gaze     a gaze move (Petro Eyes, Chaotic Eye, Mortal Ray, Baleful Gaze...): only who faces the monster is hit. The
           character turns its back to it until the move is done (or the ready time + 1 s), then turns back.
           A one-target gaze: only its target turns away.
  Dodge    an area move it can get out of in time: healers, mages and support step back out of a round area (around
           the monster, or around someone else it targets); everyone but the tank steps out of a cone (to the monster's
           side; melee go behind it). A dodge longer than the ready time allows is not tried. A spell being cast is
           finished first when the move only does damage (no ailment).
  Stun     a move that takes members out of the fight (petrify, charm, terror, doom, sleep, death...) on the battle
           target: whoever can stun it does (Stun, Head Butt, Violent Flourish, Shield Bash, Weapon Bash), and tells
           the other characters ("vg_stun <mob id>") so only one stuns.

Which moves: vg_dangerdata.lua, game facts from LandSandBoat (area type, radius, gaze, ailment, ready time) by the
game's own move id (tools/build_danger.py). Settings: danger.on / gaze / dodge / stun (the app's Team tab box); danger.leader (off): the leader, whom he steers
himself, only gets a warning line, no turning or stepping (the Stun still happens).
Only normal game commands (turning, running, /ma, /ja); nothing is sent as a packet.
]]

local util = require('vg_util')

local danger = {}
local S, state, h
local data

local function now() return os.clock() end
local function moves()
    if not data then
        local ok, d = pcall(require, 'vg_dangerdata')
        data = ok and type(d) == 'table' and d or {}
    end
    return data
end

-- ailments worth a Stun (they take a member out of the fight, or kill)
danger.STUN = { petrify = true, charm = true, terror = true, doom = true, death = true, sleep = true, amnesia = true,
                stun = true }
danger.RUN_SPEED = 5            -- yalms a second, about; a dodge longer than the time left isn't tried
danger.MARGIN = 2.5             -- how far past the edge of the area to stand
-- 1.19.0 (his report 2027-01-01, Temenos: "constantly trying to fan out or run away which causes aggro" - Grand Slam
-- (15' around a Gigas) sent the healers 17' out, into the next mobs): a step out is at most MAX_RUN yalms, never to a
-- spot near a monster that isn't in the fight (util.aggro_risk; turned as much as 90 degrees to find one, else
-- stay), and a round area that only does damage is stood through unless danger.dodge_damage is on (the healer cures it).
danger.MAX_RUN = 9

function danger.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
    S.danger = S.danger or {}
    for k, v in pairs({ on = true, gaze = true, dodge = true, stun = true, leader = false, dodge_damage = false }) do
        if S.danger[k] == nil then S.danger[k] = v end
    end
    state.stun_claim = state.stun_claim or {}
end

function danger.info(id) return moves()[id] end

local function flat(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
-- a facing (the game's: turn(f)) as a direction on the map, and back (Vanguard's face(): f = -atan2(dy, dx))
local function dir(f) return math.cos(f), -math.sin(f) end
local function facing_to(from, to) return -(math.atan2 or math.atan)(to.y - from.y, to.x - from.x) end
-- the angle between where the monster faces and where `p` stands from it (0 = right in front, pi = right behind)
local function off_front(mob, p)
    local fx, fy = dir(mob.facing or 0)
    local dx, dy = p.x - mob.x, p.y - mob.y
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.01 then return 0 end
    local c = (fx * dx + fy * dy) / len
    return math.acos(math.max(-1, math.min(1, c)))
end

local function role()
    return state.profile and state.profile.role or ''
end

local function say(key, text)
    state.danger_said = state.danger_said or {}
    if (state.danger_said[key] or -100) + 8 > now() then return end
    state.danger_said[key] = now()
    h.log(text)
end

-- a spot that doesn't bring a monster outside the fight onto us (skip: the one fought)
local function safe(p, skip) return util.aggro_risk(p.x, p.y, util.AGGRO_R, skip) == nil end

-- A dodge spot: `away_from` + the way to me, at `dist` from it - turned round `away_from` up to 90 degrees either way
-- when straight out is near another monster; nil when no spot is safe.
local function spot_away(away_from, me, dist, skip)
    local dx, dy = me.x - away_from.x, me.y - away_from.y
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.01 then dx, dy, len = 1, 0, 1 end
    dx, dy = dx / len, dy / len
    for _, deg in ipairs({ 0, 30, -30, 60, -60, 90, -90 }) do
        local a = math.rad(deg)
        local c, s = math.cos(a), math.sin(a)
        local p = { x = away_from.x + (dx * c - dy * s) * dist, y = away_from.y + (dx * s + dy * c) * dist }
        if safe(p, skip) then return p end
    end
    return nil
end

-- A spot beside (or behind) the monster at distance `dist`: the side nearer to me.
local function spot_side(mob, me, dist, behind)
    local f = mob.facing or 0
    local best, bd
    for _, turn in ipairs(behind and { math.pi } or { math.pi / 2 + 0.35, -(math.pi / 2 + 0.35) }) do
        local fx, fy = dir(f + turn)
        local p = { x = mob.x + fx * dist, y = mob.y + fy * dist }
        local d = flat(p, me)
        if not bd or d < bd then best, bd = p, d end
    end
    return best, bd
end

------------------------------------------------------------------------
-- the monster readied a move (Vanguard's action event: category 7, 24931) / finished or was interrupted
------------------------------------------------------------------------
function danger.on_readies(actor, move_id, target_id, player, move_name)
    if not (S.danger and S.danger.on) or not actor or not player then return end
    local d = moves()[move_id]
    if not d then return end
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or not actor.x then return end
    local aoe, r, gaze, eff, prep = d[1], d[2], d[3], d[4], d[5]
    local name = move_name or ('move ' .. move_id)
    local dist = flat(me, actor)
    local left = math.min(4, (prep or 1500) / 1000 + 0.3)
    local untl = now() + left + 1
    -- Stun: on the battle target, a move that takes members out of the fight
    if S.danger.stun and danger.STUN[eff] then
        local bt = windower.ffxi.get_mob_by_target('bt')
        if bt and bt.id == actor.id then state.danger_stun = { id = actor.id, move = name, untl = now() + left } end
    end
    -- the leader (he steers that character himself): a warning only, unless danger.leader is on
    if not S.danger.leader and h.is_leader and h.is_leader(player) then
        if gaze or (aoe ~= 0 and dist <= r + 1) then
            say('lead' .. actor.id .. ':' .. move_id, ('%s readies %s%s'):format(actor.name, name,
                gaze and ' (gaze: turn away!)' or ((aoe == 4 or aoe == 8) and ' (cone)' or ' (area)')))
        end
        return
    end
    -- Gaze: turn away
    if gaze and S.danger.gaze then
        local hit = (aoe == 0 and target_id == me.id)
            or (aoe ~= 0 and dist <= r + 2 and (aoe ~= 4 or off_front(actor, me) < math.pi / 2 + 0.3))
        if hit then
            state.face_away = { id = actor.id, untl = untl }
            say('gaze' .. actor.id, ('%s readies %s (gaze%s): turning away'):format(actor.name, name, eff ~= '' and (', ' .. eff) or ''))
            return
        end
    end
    if not S.danger.dodge or aoe == 0 then return end
    local rl = role()
    if rl == 'tank' then return end
    local melee = (rl == 'melee' or rl == 'pet' or rl == '')
    if eff == '' and h.casting and h.casting() then return end          -- (damage only: the cast in progress first)
    local spot, way
    local round_ok = eff ~= '' or S.danger.dodge_damage              -- (1.19.0: damage only - stand through it)
    if aoe == 1 and not melee and round_ok and dist <= r + 1 then                     -- all around the monster
        spot = spot_away(actor, me, r + danger.MARGIN, actor.id)
    elseif aoe == 2 and not melee and round_ok and target_id ~= me.id then           -- around someone else it targets
        local t = windower.ffxi.get_mob_by_id(target_id)
        if t and t.x and flat(me, t) <= r + 1 then spot = spot_away(t, me, r + danger.MARGIN, actor.id) end
    elseif aoe == 4 and dist <= r + 1 and off_front(actor, me) < math.pi / 3 + 0.2 then   -- cone in front
        spot = spot_side(actor, me, melee and 2.5 or math.max(dist, 4), melee)
    elseif aoe == 8 and dist <= r + 1 and off_front(actor, me) > 2 * math.pi / 3 - 0.2 then   -- cone behind
        spot = spot_side(actor, me, math.max(dist, 2.5), false)
    end
    if not spot or not safe(spot, actor.id) then return end
    way = flat(me, spot)
    if way > left * danger.RUN_SPEED or way > danger.MAX_RUN then return end   -- can't make it in time / too far: stay
    state.dodge = { x = spot.x, y = spot.y, id = actor.id, untl = untl }
    say('dodge' .. actor.id .. ':' .. move_id, ('%s readies %s: stepping out of it'):format(actor.name, name))
end

-- the move went off (category 11) or was interrupted: turn back / stop dodging at once
function danger.on_done(actor_id)
    if state.face_away and state.face_away.id == actor_id then state.face_away = nil end
    if state.dodge and state.dodge.id == actor_id then state.dodge = nil end
    if state.danger_stun and state.danger_stun.id == actor_id then state.danger_stun = nil end
end

------------------------------------------------------------------------
-- movement step (first thing): returns true while it owns the walk
------------------------------------------------------------------------
function danger.move_tick(me)
    if not me then return false end
    local fa = state.face_away
    if fa then
        if now() > fa.untl then state.face_away = nil
        else
            local mob = windower.ffxi.get_mob_by_id(fa.id)
            if mob and mob.x then
                h.stop_running()
                windower.ffxi.turn(facing_to(me, mob) + math.pi)
                return true
            end
            state.face_away = nil
        end
    end
    local dg = state.dodge
    if dg then
        if now() > dg.untl then state.dodge = nil h.stop_running() return false end
        if flat(me, dg) < 0.8 then
            h.stop_running()
            local mob = windower.ffxi.get_mob_by_id(dg.id)
            if mob and mob.x then windower.ffxi.turn(facing_to(me, mob)) end
            return true
        end
        h.run_toward(me, dg)
        return true
    end
    return false
end

-- (other features: hold off casting while stepping out)
function danger.dodging() return state.dodge ~= nil and now() <= state.dodge.untl end

------------------------------------------------------------------------
-- decision pass: the Stun
------------------------------------------------------------------------
local STUNS = {
    { kind = 'ma', name = 'Stun', range = 20.5 },
    { kind = 'ma', name = 'Head Butt', range = 4.5 },
    { kind = 'ja', name = 'Violent Flourish', range = 4.5 },
    { kind = 'ja', name = 'Shield Bash', range = 4.5 },
    { kind = 'ja', name = 'Weapon Bash', range = 4.5 },
}

-- only an ability really on this character's jobs (util.ability_known says yes to everything on an empty list)
function danger.has_ability(ja)
    local ab = windower.ffxi.get_abilities()
    for _, id in pairs(ab and ab.job_abilities or {}) do if id == ja.id then return true end end
    return false
end

function danger.act(player)
    local ds = state.danger_stun
    if not ds then return false end
    if now() > ds.untl then state.danger_stun = nil return false end
    if (state.stun_claim[ds.id] or -100) > now() then state.danger_stun = nil return false end   -- another character has it
    local bt = windower.ffxi.get_mob_by_target('bt')
    if not bt or bt.id ~= ds.id or (bt.hpp or 0) == 0 then state.danger_stun = nil return false end
    local d = util.dist(bt)
    for _, s in ipairs(STUNS) do
        if d <= s.range then
            if s.kind == 'ma' then
                local sp = util.spell(s.name)
                if sp and util.spell_ready(sp, player) and (player.vitals.mp or 0) >= (sp.mp_cost or 0)
                    and not (h.silenced and h.silenced(player)) then
                    windower.send_command(('input /ma "%s" <bt>'):format(sp.en))
                    return danger.stunned(player, ds, sp.en)
                end
            else
                local ja = util.ability(s.name)
                if ja and danger.has_ability(ja) and util.ability_ready(ja) and not (h.amnesia and h.amnesia(player)) then
                    windower.send_command(('input /ja "%s" <bt>'):format(ja.en))
                    return danger.stunned(player, ds, ja.en)
                end
            end
        end
    end
    return false
end

function danger.stunned(player, ds, what)
    state.danger_stun = nil
    state.stun_claim[ds.id] = now() + 3
    windower.send_ipc_message(('vg_stun %s %d'):format(player.name, ds.id))
    h.log(('%s to stop %s'):format(what, ds.move))
    state.busy_until = now() + 1.5
    return true
end

-- "vg_stun <who> <mob id>": another character is stunning that mob
function danger.on_stun(player, from, mob_id)
    if player and from:lower() == player.name:lower() then return end
    state.stun_claim[tonumber(mob_id) or 0] = now() + 3
end

return danger
