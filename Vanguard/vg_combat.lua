--[[
Vanguard: fighting alongside the leader (round 5, 2026-10-15).

  Disengage with the leader   When the leader stops attacking, alts that were assisting stop too (2 s later,
                              so a quick re-target doesn't count), and pets are called back
                              (BST Heel, SMN / PUP Retreat).                  //vg set assist.disengage false
  Self-defense                A mob attacking an alt while the leader isn't fighting: melee alts fight back
                              (target it, then /attack <t>); others tell the leader they're being attacked.
                                                                              //vg set assist.defend false
  Auto-target (round 6, after Trust's "target auto")   After a kill, if another monster is still attacking
                              someone in the party and the leader isn't fighting, melee alts take it on
                              (target it, then /attack <t>) instead of standing around.     //vg set assist.autotarget false
  Seek (1.2.0, Silmaril audit 2.6)   A melee alt standing idle while the leader isn't fighting takes the nearest
                              mob within assist.seek_range that the party has claimed or that is attacking the party
                              (unclaimed ones only with assist.seek_unclaimed), as long as the party then fights no more
                              than assist.max_mobs mobs. Off by default.      //vg set assist.seek true
  On engage (1.2.0, audit 2.7)   assist.on_engage: a command ('input /ra <t>'), a spell or an ability name, used
                              once per new mob right after this character engages. //vg set assist.on_engage Provoke
Only normal game commands.

Who owns the target (one owner per action):
  farming (modules.farm / EasyFarm) picks its own mobs - seek never runs then;
  the leader fighting -> assist (combat.assist, 2.7) follows the leader's mob - seek waits;
  otherwise self-defense (a mob on me) > auto-target (a mob on the party) > seek;
  disengage-with-the-leader leaves the mob seek picked alone while it is alive.
Who owns the first action on a new mob: when farming with a pull (farm.pull_cmd / the Pull list) the farmer's pull
wins and on_engage stays quiet; otherwise on_engage.
]]

local combat = {}
local util = require('vg_util')
local S, state, h

local function clock() return os.clock() end

-- A mob that targeting gave up on for now (aim: 3 wrong targets -> left alone for 30 s).
local function aim_skipped(m)
    return ((state.aim_skip or {})[m.id] or 0) > clock()
end

-- A monster that is attacking me right now (engaged and targeting me), nearest first. Mobs targeting gave up on
-- come last: the second value is true when every mob on me is one of those (then defend falls back, see tick).
local function attacker(player)
    local me = windower.ffxi.get_mob_by_target('me')
    if not me then return nil end
    local best, best_skipped
    for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
        if m.spawn_type == 16 and m.status == 1 and m.hpp and m.hpp > 0 and m.valid_target ~= false
            and (m.target_index == me.index or m.claim_id == player.id) and math.sqrt(m.distance or 9999) < 15 then
            if aim_skipped(m) then
                if not best_skipped or (m.distance or 0) < (best_skipped.distance or 0) then best_skipped = m end
            elseif not best or (m.distance or 0) < (best.distance or 0) then best = m end
        end
    end
    if best then return best, false end
    return best_skipped, best_skipped ~= nil
end
combat.attacker = attacker

-- How to /assist a party member: the name, or the party slot (<p1>, <a10>...) when the name has a space
-- (Trusts like "Ark Angel HM": "/assist Ark Angel HM" would not find them). Not me (p0).
local function assist_name(k, member)
    if k == 'p0' then return true end
    local name = member.name or (member.mob and member.mob.name)
    if type(name) == 'string' and name ~= '' and not name:find('[^%w]') then return name end
    return '<' .. k .. '>'
end
combat.assist_name = assist_name

-- A monster attacking anyone in my party (engaged on a party member), nearest first.
local function party_attacker(player)
    local p = windower.ffxi.get_party() or {}
    local idx = {}
    for _, k in ipairs(util.ALLIANCE_KEYS) do
        if p[k] and p[k].mob and p[k].mob.index then idx[p[k].mob.index] = assist_name(k, p[k]) end
    end
    local best
    for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
        if m.spawn_type == 16 and m.status == 1 and m.hpp and m.hpp > 0 and m.valid_target ~= false and idx[m.target_index]
            and math.sqrt(m.distance or 9999) < 15 and not aim_skipped(m) then
            if not best or (m.distance or 0) < (best.distance or 0) then best = m end
        end
    end
    -- (and how to /assist the party member it is hitting)
    return best, best and type(idx[best.target_index]) == 'string' and idx[best.target_index] or nil
end

------------------------------------------------------------------------
-- Making a chosen mob my target before /attack (Phase 1 item 1.4). /attack <bt> hits the party's battle target,
-- which can be a different mob than the one self-defense / auto-target picked. Targeting a mob by id would need a
-- packet, so normal commands only: "/assist <the party member it hits>" (their target, if they are on it), or face it
-- and /targetbnpc (the nearest enemy). The result is checked on the next pass; /attack <t> only once <t> is that mob.
-- If <t> or <bt> already is that mob, /attack it straight away (no targeting step).
-- After 3 tries that gave another target, the mob is left alone for 30 s (tries are counted per mob and forgotten
-- 5 s after the last one, so an attempt cut short doesn't use up the next one's tries).
------------------------------------------------------------------------
local AIM_TRIES, AIM_SKIP, AIM_STALE = 3, 30, 5

-- The /attack command that hits exactly mob m right now (<t> first, then <bt>), or nil when neither is m.
local function aim_cmd(m)
    if not m then return nil end
    local t = windower.ffxi.get_mob_by_target('t')
    if t and t.id == m.id then return 'input /attack <t>' end
    local bt = windower.ffxi.get_mob_by_target('bt')
    if bt and bt.id == m.id then return 'input /attack <bt>' end
    return nil
end
combat.aim_cmd = aim_cmd

local function aimed(m)
    local t = windower.ffxi.get_mob_by_target('t')
    return t ~= nil and m ~= nil and t.id == m.id
end
combat.aimed = aimed

-- Forget the targeting tries on mob m (it was attacked).
local function aim_done(m)
    if state.aim_try and m then state.aim_try[m.id] = nil end
end

-- One targeting step toward mob m (who: how to /assist the party member it is hitting, nil when it hits me).
-- True when it sent one.
local function aim(m, who)
    if aim_skipped(m) then return false end
    if h.recently('aim', 1.5) then return false end
    local now = clock()
    local tries = type(state.aim_try) == 'table' and state.aim_try or {}
    state.aim_try = tries
    for id, e in pairs(tries) do
        if type(e) ~= 'table' or now - (e.at or 0) > AIM_STALE then tries[id] = nil end
    end
    local tr = tries[m.id] or { n = 0 }
    tries[m.id] = tr
    tr.n, tr.at = tr.n + 1, now
    if tr.n > AIM_TRIES then
        state.aim_skip = state.aim_skip or {}
        state.aim_skip[m.id] = now + AIM_SKIP
        tries[m.id] = nil
        h.log(("Can't target %s (another mob is in the way) - leaving it for now"):format(m.name or 'the mob'))
        return false
    end
    h.mark('aim')
    if type(who) == 'string' and tr.n == 1 then
        windower.send_command(('input /assist %s'):format(who))
    else
        local me = windower.ffxi.get_mob_by_target('me')
        if me and h.face then h.face(me, m) end
        windower.send_command('input /targetbnpc')
    end
    return true
end
combat.aim = aim

------------------------------------------------------------------------
-- Engage time (Phase 1, items 1.0 / 1.4): one log line per fight with the seconds from the leader engaging to this
-- character engaging after him, so the assist speed can be measured from the logs. Called every pass (tick).
-- (Rough: it can be up to one pass late, and it counts this character engaging any mob, not only the leader's.)
------------------------------------------------------------------------
function combat.watch_engage(player)
    if player.status == 1 then combat.engaged_now() end    -- (2.7: the wait after /attack ends now)
    -- (2.7: waiting on an /assist or /attack but the leader stopped fighting: the wait is over - follow, camp...)
    if state.engage_try and player.status == 0 and not combat.leader_target(player) then
        combat.end_engage_wait(state.engage_try)
        state.engage_try = nil
    end
    if S.leader == '' then return end
    local l, lname = combat.assist_leader(player)            -- (2.7: the backup leader, when he is the one assisted)
    local ls, ps = l and l.status, player.status
    local w = state.engage_watch or {}
    state.engage_watch = w
    -- (no one to assist this pass - the leader out of sight for a moment (the 5 s grace), or KO: the watch waits as
    -- it is, so a short gap in the mob list is not taken for a fresh engage when he shows again)
    if not l then w.ps = ps return end
    -- (2.7: handed over to a backup leader who is already fighting: timed from the hand-over)
    if w.lname and lname ~= w.lname then w.ls = nil end
    w.lname = lname
    if ls == 1 then
        if w.ls ~= 1 then w.at, w.done = clock(), ps == 1 end   -- (already engaged before him: no line)
    else
        w.at, w.done = nil, nil
    end
    if ps == 1 and w.ps ~= 1 and w.at and not w.done then
        w.done = true
        h.log(('Engage time: %.1f s after %s engaged'):format(clock() - w.at, lname or S.leader))
    end
    w.ls, w.ps = ls, ps
end

------------------------------------------------------------------------
-- Seek (audit 2.6). Our own filter, built from the same checks as EasyFarm's mob filter (vg_easyfarm ef.mob_filter:
-- a live monster, in range, not too far up/down, not on the ignore list, claimed by the party/alliance or attacking it).
-- ef.mob_filter itself only works inside an EasyFarm pass (its settings are read per pass), so the checks are here.
------------------------------------------------------------------------
local function party_indexes()
    local p = windower.ffxi.get_party() or {}
    local idx = {}
    for _, k in ipairs(util.ALLIANCE_KEYS) do if p[k] and p[k].mob and p[k].mob.index then idx[p[k].mob.index] = true end end
    return idx
end

local function alive_monster(m)
    return type(m) == 'table' and m.spawn_type == 16 and m.is_npc ~= false and m.valid_target ~= false
        and (m.hpp or 0) > 0 and m.status ~= 2 and m.status ~= 3
end

-- The mobs seek may take now (a set by id), and the best one: party-fought first, nearest first. nil when none.
local function seek_pick(player)
    local a = S.assist
    local range = tonumber(a.seek_range) or 15
    local max_mobs = tonumber(a.max_mobs) or 2
    local height = tonumber(S.farm and S.farm.height) or 5
    local ignore = util.split(type(S.farm and S.farm.ignore) == 'string' and S.farm.ignore or '', ',')
    local ids, idx = util.alliance_ids(), party_indexes()
    local me = windower.ffxi.get_mob_by_target('me')
    local fought, near, free_near = 0, {}, {}
    for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
        if alive_monster(m) then
            local claim = m.claim_id or 0
            local ours = claim ~= 0 and ids[claim] == true
            local on_us = m.status == 1 and m.target_index and idx[m.target_index] and claim == 0
            local d = util.dist(m)
            if (ours or on_us) and d <= 50 then fought = fought + 1 end
            local ok = d <= range and not (me and math.abs((m.z or 0) - (me.z or 0)) > height)
            if ok then
                local name = (m.name or ''):lower()
                for _, q in ipairs(ignore) do
                    q = util.trim(q):lower()
                    if q ~= '' and name:find(q, 1, true) then ok = false break end
                end
            end
            if ok and (ours or on_us) then near[#near + 1] = m
            elseif ok and claim == 0 and a.seek_unclaimed == true then free_near[#free_near + 1] = m end
        end
    end
    -- max_mobs: joining a mob the party already fights adds nothing (allowed while the party fights max_mobs or
    -- fewer); a fresh unclaimed mob would make one more (allowed only while the party fights fewer than max_mobs).
    local pool = {}
    if fought <= max_mobs then for _, m in ipairs(near) do pool[#pool + 1] = m end end
    if #pool == 0 and fought + 1 <= max_mobs then for _, m in ipairs(free_near) do pool[#pool + 1] = m end end
    if #pool == 0 then return nil end
    local ok_ids = {}
    local best
    local skip = state.seek_skip or {}
    for _, m in ipairs(pool) do
        ok_ids[m.id] = true
        -- (a mob /targetbnpc kept missing - a nearer mob we may not take is in the way: left alone for a while)
        if not ((skip[m.id] or 0) > clock()) and (not best or (m.distance or 0) < (best.distance or 0)) then best = m end
    end
    return best, ok_ids                  -- (best nil, ok_ids set: all left alone for now, but still fair game when targeted)
end
combat.seek_pick = seek_pick

local function seek(player)
    local m, ok_ids = seek_pick(player)
    if not ok_ids then return false end
    local t = windower.ffxi.get_mob_by_target('t')
    local bt = windower.ffxi.get_mob_by_target('bt')
    local cmd
    if t and ok_ids[t.id] then m, cmd = t, 'input /attack <t>'          -- (already targeted one we may take)
    elseif bt and ok_ids[bt.id] then m, cmd = bt, 'input /attack <bt>'
    end
    if not m and not cmd then return false end
    if cmd then
        if h.recently('seek', 4) then return false end
        h.mark('seek')
        state.seek_try = nil
        windower.send_command(cmd)
        state.seek_id = m.id
        h.log(('Seek: taking on %s'):format(m.name or 'a mob'))
        state.busy_until = clock() + 1.5
        return true
    end
    -- not targeted yet: face it and pick the nearest enemy (/targetbnpc); the next pass attacks it. /targetbnpc takes
    -- the nearest one, which may be a mob we may not take: after 2 tries that gave another target, this mob is left
    -- alone for 30 s (no /targetbnpc every 1.5 s for ever, no decision passes thrown away).
    if h.recently('seek_target', 1.5) then return false end
    local tr = state.seek_try
    if tr and tr.id == m.id then tr.n = tr.n + 1 else tr = { id = m.id, n = 1 } state.seek_try = tr end
    if tr.n > 2 then
        state.seek_skip = state.seek_skip or {}
        state.seek_skip[m.id] = clock() + 30
        state.seek_try = nil
        h.log(("Seek: can't target %s (another mob is nearer) - leaving it for now"):format(m.name or 'the mob'))
        return false
    end
    h.mark('seek_target')
    local me = windower.ffxi.get_mob_by_target('me')
    if me and h.face then h.face(me, m) end
    windower.send_command('input /targetbnpc')
    return true
end

-- The mob seek took is still being fought by me: disengage-with-the-leader leaves it alone.
local function seeking_now(player)
    if not state.seek_id then return false end
    if player.status ~= 1 then state.seek_id = nil return false end
    local m = windower.ffxi.get_mob_by_id(state.seek_id)
    if not alive_monster(m) then state.seek_id = nil return false end
    return true
end

------------------------------------------------------------------------
-- Assist / engage (moved here from Vanguard.lua in Phase 2, item 2.7: faster engage, backup leaders).
-- Normal game commands only (/assist, /attack); the game's own data is only read.
--
--   Backup leaders   assist.leaders = 'CharB,CharC': when the leader is dead, or gone (zoned, out of sight)
--                    for more than 5 s, the next one on the list is assisted; back to the leader once he returns.
--                    (The leader himself is always first.)                //vg set assist.leaders CharB,CharC
--   Faster engage    assist.fast (on): no /assist when my <t> or <bt> already is the leader's mob - straight to
--                    /attack; otherwise /assist alone, and /attack on the pass the mob becomes <t> (no fixed
--                    1.2 s wait). The wait after /attack ends as soon as the game shows me engaged, and is sized
--                    from this character's own measured lag (0.4 s at least).
--                    assist.fast false: the old way (/assist; wait 1.2; /attack <t>, 2 s wait).
------------------------------------------------------------------------
local LEAD_GONE_SECS = 5             -- a missing leader counts as gone after this long (a dead one at once)
local LAG_MIN, LAG_SAMPLES = 0.4, 8
local ASSIST_WAIT, ATTACK_WAIT = 1.2, 2   -- the old fixed waits: the most the learned ones can be
local ASSIST_GIVE_UP = 2.5           -- /assist gave no target by then: try again

local function proper(n) return n:sub(1, 1):upper() .. n:sub(2):lower() end

-- The leader first, then assist.leaders in order (no repeats; never me). Second value: where my own name stands on
-- the list (the ones before me are list[1 .. me_at - 1]), nil when I am not on it.
local function leader_list(player)
    local out, seen, me_at = {}, {}, nil
    local me = player and player.name and player.name:lower() or ''
    local function add(n)
        n = type(n) == 'string' and util.trim(n) or ''
        if n == '' or seen[n:lower()] then return end
        seen[n:lower()] = true
        if n:lower() ~= me then out[#out + 1] = n else me_at = #out + 1 end
    end
    add(S.leader)
    for _, n in ipairs(util.split(type(S.assist.leaders) == 'string' and S.assist.leaders or '', ',')) do add(n) end
    return out, me_at
end
combat.leader_list = function(player) return (leader_list(player)) end

local function find_pc(name)
    return windower.ffxi.get_mob_by_name(name) or windower.ffxi.get_mob_by_name(proper(name))
end

-- The one to assist now: (mob, name), or nil. I am the leader (or no leader set): nil, as before.
function combat.assist_leader(player)
    if not S.leader or S.leader == '' or not player or S.leader:lower() == (player.name or ''):lower() then return nil end
    local list, me_at = leader_list(player)
    local gone = state.lead_gone or {}
    state.lead_gone = gone
    local t = clock()
    local pick, pick_name, why
    -- (everyone on the list is looked at each pass, so a backup missing all along is not given 5 s more later)
    local seen = {}
    for i, name in ipairs(list) do
        local m = find_pc(name)
        -- (KO = the game's dead status only: right after a player shows in the mob list his hpp can read 0 for a
        -- moment before the first update - that is not a KO, no hand-over and back again)
        local dead = m and (m.status == 2 or m.status == 3)
        local key = name:lower()
        if m and not dead then gone[key] = nil else gone[key] = gone[key] or t end
        seen[i] = { m = m, dead = dead, key = key }
    end
    local i_lead = false
    for i, name in ipairs(list) do
        -- (I am on the list myself and everyone before me is KO or gone: I lead now - no /assist of the ones after
        -- me, who would wait on me in turn: with the same list on two alts, neither would ever start)
        if me_at and i >= me_at then i_lead = true break end
        local e = seen[i]
        if e.m and not e.dead then pick, pick_name = e.m, name break end
        -- (out of sight for under 5 s: not handed over yet - a blink of the mob list, a short walk around a corner)
        if not e.dead and t - gone[e.key] < LEAD_GONE_SECS then return nil end
        why = why or (e.dead and 'is KO' or 'is gone')
    end
    if not pick and me_at then i_lead = true end      -- (I am last on the list, everyone before me KO or gone)
    local first = (list[1] or ''):lower()
    -- (the messages only while assist is on: this also runs for the Engage time line with assist off)
    local say = S.modules.assist and h.log or function() end
    if pick_name ~= state.lead_now or i_lead ~= (state.lead_self == true) then
        local was = state.lead_now or state.lead_self
        state.lead_now, state.lead_self = pick_name, i_lead or nil
        if i_lead then
            say(('Leading now (%s %s): no one to assist'):format(list[1] or S.leader, why or 'is gone'))
        elseif pick_name and pick_name:lower() ~= first then
            say(('Assisting %s now (%s %s)'):format(pick_name, list[1] or S.leader, why or 'is gone'))
        elseif pick_name and was then
            say(('Back to assisting %s'):format(pick_name))
        end
    end
    return pick, pick_name
end

-- The mob the assisted leader is fighting: engaged on it - or (assist.on_claim) not engaged but with a monster
-- targeted that the party has claimed (a leader who pulls with a spell or a ranged attack, a mage who never engages).
local function leader_target(player)
    local l = combat.assist_leader(player)
    if not l or not l.target_index or l.target_index == 0 then return nil end
    if l.status ~= 1 and not (S.assist.on_claim and l.status == 0) then return nil end
    local lt = windower.ffxi.get_mob_by_index(l.target_index)
    if not lt or (lt.hpp or 0) == 0 or lt.valid_target == false then return nil end
    if l.status ~= 1 then
        if not lt.is_npc or lt.spawn_type ~= 16 or not lt.claim_id or lt.claim_id == 0 then return nil end
        local mine = util.alliance_ids()[lt.claim_id] == true       -- (claimed by my party or the alliance)
        if not mine and lt.claim_id ~= l.id then return nil end
    end
    return lt
end
combat.leader_target = leader_target

-- This character's measured lags (seconds): 'assist' = /assist sent -> the mob is <t>; 'attack' = /attack sent ->
-- engaged. The average of the last 8; the wait used is that, at least 0.4 s, at most the old fixed wait.
local function lag_add(kind, secs)
    if secs <= 0 or secs > 5 then return end
    local lag = state.engage_lag or {}
    state.engage_lag = lag
    local l = lag[kind] or {}
    lag[kind] = l
    l[#l + 1] = secs
    if #l > LAG_SAMPLES then table.remove(l, 1) end
end
function combat.lag(kind)
    local l = state.engage_lag and state.engage_lag[kind]
    if not l or #l == 0 then return nil end
    local sum = 0
    for _, v in ipairs(l) do sum = sum + v end
    return sum / #l
end
local function lag_wait(kind, most)
    local avg = combat.lag(kind)
    if not avg then return most end
    return math.max(LAG_MIN, math.min(most, avg * 1.25))
end

-- End the wait an /assist or /attack set - only when nothing else (a spell...) set a later one since.
function combat.end_engage_wait(e)
    if e and e.busy and state.busy_until == e.busy and e.busy > clock() then state.busy_until = clock() end
end

-- The game shows me engaged (my status, or the server's 0x037 status - read only): the wait after /attack is over.
-- Called from the decision pass and from the 0x037 reader (then the next pass comes right away, h.wake).
function combat.engaged_now()
    local e = state.engage_try
    if not e or e.step ~= 'attack' then return end
    if not e.slow then lag_add('attack', clock() - e.sent) end
    state.engage_try = nil
    combat.end_engage_wait(e)
    if h.wake then h.wake(clock()) end
end

-- My target changed (Windower's 'target change' event): the /assist answered - a pass right away to /attack.
function combat.target_changed()
    local e = state.engage_try
    if not e or e.step ~= 'assist' then return end
    local t = windower.ffxi.get_mob_by_target('t')
    if t and t.id == e.id then
        combat.end_engage_wait(e)
        if h.wake then h.wake(clock()) end
    end
end

local function send_attack(lt, cmd, why, extra)
    h.mark('engage')
    windower.send_command(cmd)
    state.busy_until = clock() + (extra or 0) + lag_wait('attack', ATTACK_WAIT)
    -- (extra: a 'wait' inside the command line - that try's lag is not learned)
    state.engage_try = { id = lt.id, step = 'attack', sent = clock(), busy = state.busy_until, slow = extra ~= nil }
    h.log('Engaging ' .. (lt.name or 'the mob') .. (why or ''))
    return true
end

-- Follow the leader's mob: engage it (idle), or switch to it (engaged on another). Returns true when it acted.
function combat.assist(player)
    if not S.modules.assist or not S.assist.engage or state.hold or state.retreat then return false end
    if S.modules.farm then return false end              -- the farmer picks its own mobs
    local lt = leader_target(player)
    if not lt then state.assist_seen = nil state.engage_try = nil return false end
    if util.dist(lt) > S.assist.engage_range then return false end
    if player.status == 0 then
        -- "wait N seconds" / "only once it is at or under N % HP": let the leader get its attention first
        local seen = state.assist_seen
        if not seen or seen.id ~= lt.id then seen = { id = lt.id, t = clock() } state.assist_seen = seen end
        if clock() - seen.t < (tonumber(S.assist.delay) or 0) then return false end
        if (lt.hpp or 100) > (tonumber(S.assist.below_hp) or 100) then return false end
        -- the leader is bringing it back to camp: wait there for it
        if h.mob_far_from_camp and h.mob_far_from_camp(lt) then return false end
    end
    local leader = state.lead_now or S.leader

    if player.status == 0 then
        if S.assist.fast == false then                   -- (the old way, before 2.7)
            if h.recently('engage', 4) then return false end
            h.mark('engage')
            windower.send_command(('input /assist %s; wait 1.2; input /attack <t>'):format(leader))
            state.busy_until = clock() + 2
            h.log('Engaging ' .. lt.name)
            return true
        end
        local e = state.engage_try
        if e and e.id ~= lt.id then e = nil state.engage_try = nil end
        local t = windower.ffxi.get_mob_by_target('t')
        local bt = windower.ffxi.get_mob_by_target('bt')
        -- /attack sent, not engaged yet: wait (a new try after 3 s)
        -- (1.16.2: 2 s, or the measured lag: in Odyssey the first /attack often didn't take and the second went 3 s
        -- later - about 5 s to join each fight)
        local again = math.max(2, lag_wait('attack', 3) + 0.75)
        if e and e.step == 'attack' and clock() - e.sent < again + (e.slow and ASSIST_WAIT or 0) then return false end
        if t and t.id == lt.id then
            if e and e.step == 'assist' then lag_add('assist', clock() - e.sent) end
            return send_attack(lt, 'input /attack <t>', (e and e.step == 'assist') and '' or ' (already targeted)')
        end
        if bt and bt.id == lt.id and not (t and alive_monster(t)) then
            -- (<bt> is his mob and I target no other monster: /attack <bt> - no /assist needed)
            return send_attack(lt, 'input /attack <bt>', ' (battle target)')
        end
        -- not targeted yet: /assist alone; the pass the mob becomes <t> attacks it
        if e and e.step == 'assist' and clock() - e.sent < ASSIST_GIVE_UP then return true end
        if e and e.step == 'assist' then
            -- (the /assist alone gave no target in 2.5 s: the old line, which attacks whatever it gives)
            return send_attack(lt, ('input /assist %s; wait %.1f; input /attack <t>'):format(leader, ASSIST_WAIT),
                ' (slow /assist)', ASSIST_WAIT)
        end
        h.mark('engage_assist')
        windower.send_command(('input /assist %s'):format(leader))
        state.busy_until = clock() + lag_wait('assist', ASSIST_WAIT)
        state.engage_try = { id = lt.id, step = 'assist', sent = clock(), busy = state.busy_until }
        return true
    elseif player.status == 1 then
        state.engage_try = nil
        local t = windower.ffxi.get_mob_by_target('t')
        if S.assist.switch ~= false and (not t or t.id ~= lt.id) and not h.recently('switch', 4) then
            h.mark('switch')
            windower.send_command(('input /assist %s'):format(leader))
            state.busy_until = clock() + 1.5
            h.log('Switching to ' .. lt.name)
            return true
        end
    end
    return false
end

local PET_RECALL = { BST = 'Heel', SMN = 'Retreat', PUP = 'Retreat' }

-- Returns true when it sent a command this tick.
function combat.tick(player)
    if S.leader == '' or not S.modules.assist then return false end
    local l = h.leader_mob(player)
    -- (fighting: engaged - or, with assist.on_claim, pulling / casting on a mob the party has claimed; 2.7: or the
    -- backup leader assisted now is. Disengaging still follows the leader himself: a KO'd leader -> keep fighting.)
    local leader_fighting = (l and l.status == 1) or leader_target(player) ~= nil

    -- Self-defense: something is hitting me and the leader isn't fighting.
    if S.assist.defend and not leader_fighting then
        local m, given_up = attacker(player)
        if m then
            state.defending = m.id
            if player.status == 0 then
                if S.assist.approach then
                    -- (1.4: /attack only once this very mob is <t> or <bt> - <bt> alone could be another mob)
                    local cmd, what = aim_cmd(m), m.name
                    if not cmd and given_up then
                        -- (it can't be targeted: rather than stand there being hit, fight the party's battle
                        -- target, as before 1.4; with none, tell the leader)
                        local bt = windower.ffxi.get_mob_by_target('bt')
                        if alive_monster(bt) then
                            cmd, what = 'input /attack <bt>', ('%s (can\'t target %s)'):format(bt.name or 'the battle target', m.name or 'the mob')
                        else
                            if not h.recently('defend_alert', 30) then
                                h.mark('defend_alert')
                                windower.send_ipc_message(('vg_alert %s %s|attacked by %s'):format(S.leader, player.name, m.name))
                            end
                            return false
                        end
                    end
                    if not cmd then return aim(m, nil) end
                    if h.recently('defend', 4) then return false end
                    h.mark('defend')
                    aim_done(m)
                    windower.send_command(cmd)
                    h.log('Defending myself against ' .. (what or 'a mob'))
                    state.busy_until = clock() + 1.5
                    return true
                elseif not h.recently('defend_alert', 30) then
                    h.mark('defend_alert')
                    windower.send_ipc_message(('vg_alert %s %s|attacked by %s'):format(S.leader, player.name, m.name))
                end
            end
            return false
        end
        state.defending = nil
        -- Auto-target: someone else in the party is being attacked.
        if S.assist.autotarget and S.assist.approach and player.status == 0 then
            local m, who = party_attacker(player)
            local cmd = aim_cmd(m)
            if m and not cmd then
                state.defending = m.id
                return aim(m, who)
            end
            if m and not h.recently('autotarget', 4) then
                h.mark('autotarget')
                aim_done(m)
                windower.send_command(cmd)
                h.log('Next: ' .. m.name .. ' is attacking the party')
                state.busy_until = clock() + 1.5
                state.defending = m.id
                return true
            end
        end
    end

    -- Seek (audit 2.6): last in line - farming, the leader's fight, self-defense and auto-target all come first.
    if S.assist.seek == true and S.assist.approach and player.status == 0 and not leader_fighting and not S.modules.farm
        and not state.hold and not state.retreat and not state.defending then
        if seek(player) then return true end
    end

    -- Disengage with the leader (not while farming on my own, defending myself, or fighting the mob seek took).
    -- (only when the leader is standing idle: if the leader is KO'd, keep fighting)
    if S.assist.disengage and player.status == 1 and l and l.status == 0 and not leader_fighting and not S.modules.farm and not state.defending
        and not seeking_now(player) then
        state.leader_idle_since = state.leader_idle_since or clock()
        if clock() - state.leader_idle_since >= 2 and not h.recently('disengage', 4) then
            h.mark('disengage')
            local cmd = 'input /attackoff'
            local recall = PET_RECALL[player.main_job]
            if recall and windower.ffxi.get_mob_by_target('pet') then cmd = cmd .. ('; wait 1; input /pet "%s" <me>'):format(recall) end
            windower.send_command(cmd)
            h.log(S.leader .. ' stopped fighting: disengaging')
            state.busy_until = clock() + 1.5
            return true
        end
    else
        state.leader_idle_since = nil
    end
    return false
end

------------------------------------------------------------------------
-- On engage (audit 2.7): "when I engage a new mob, use X once" for any role (the farm's "Pull with" for everyone).
------------------------------------------------------------------------
local ON_ENGAGE_GIVE_UP = 6          -- seconds: not ready (recast, MP) by then -> skip it for this mob
-- The command for assist.on_engage now: a string to send, false (not ready yet), or nil (unknown / not usable).
-- A typed command whose quotes were lost on the way (Windower's command line takes quotes off //vg set ... arguments):
-- "input /ja Light Arts <me>" -> 'input /ja "Light Arts" <me>', so a name of two or more words still works.
local function requote(c)
    local pre, name, tgt = c:match('^(input%s+/%a+%s+)([^"<>]-%s[^"<>]-)%s+(<%a+>)%s*$')
    if pre and not name:find('"') then return ('%s"%s" %s'):format(pre, util.trim(name), tgt) end
    return c
end
combat.requote = requote

local function engage_command(c, player)
    local low = c:lower()
    if low:match('^input ') then return requote(c) end
    if c:sub(1, 1) == '/' then return requote('input ' .. c) end
    if low == 'ra' or low == 'ranged' or low == 'ranged attack' then return 'input /ra <t>' end
    local sp = util.spell(c)
    if sp then
        local tgt = util.targets(sp, 'Enemy') and '<t>' or '<me>'
        if h.try_cast and h.try_cast(sp.en, tgt, 'on engage', player) then return true end
        return false
    end
    local ja = util.ability(c)
    if ja then
        if not util.ability_known(ja) then return nil end
        if not util.ability_ready(ja) then return false end
        return ('input /ja "%s" %s'):format(ja.en, util.targets(ja, 'Enemy') and '<t>' or '<me>')
    end
    return nil
end

function combat.on_engage(player)
    local c = S.assist.on_engage
    c = type(c) == 'string' and util.trim(c) or ''
    if c == '' or player.status ~= 1 or state.hold or state.retreat then return false end
    -- farming with a pull: the farmer's pull is the first action on its mobs (farm.pull_cmd still wins)
    if S.modules.farm and h.farm_has_pull and h.farm_has_pull() then return false end
    local t = windower.ffxi.get_mob_by_target('t')
    if not t or not alive_monster(t) then return false end
    local seen = state.on_engage
    if seen and seen.id == t.id and seen.done then return false end
    if not seen or seen.id ~= t.id then seen = { id = t.id, t = clock() } state.on_engage = seen end
    if clock() - seen.t > ON_ENGAGE_GIVE_UP then seen.done = true return false end
    local cmd = engage_command(c, player)
    if cmd == nil then
        seen.done = true
        if not h.recently('on_engage_bad', 60) then
            h.mark('on_engage_bad')
            h.log(("On engage: '%s' isn't a command, spell or ability this job can use"):format(c))
        end
        return false
    end
    if cmd == false then return false end
    seen.done = true
    if cmd ~= true then windower.send_command(cmd) end           -- (true: try_cast already cast it)
    h.log(('On engage: %s -> %s'):format(c, t.name or 'the mob'))
    state.busy_until = math.max(state.busy_until or 0, clock() + 1.5)
    return true
end

function combat.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
    -- (2.7: /assist answered -> the /attack goes on a pass right away; the handler only asks for that pass)
    windower.register_event('target change', function() combat.target_changed() end)
end

return combat
