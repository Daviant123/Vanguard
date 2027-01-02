--[[
Vanguard: party forming, formation follow, hold and camp (round 2, 2026-10-14).

  //vg party               invite every character running Vanguard that isn't in your party yet;
                           they accept by themselves (/join) when the invite comes from their leader
                           (or another Vanguard character). //vg set party.accept false to stop that.
  //vg formation spread    alts stand in a fan behind the leader instead of on top of it (default)
  //vg formation line      single file behind the leader     //vg formation off   plain follow
  //vg hold  / //vg come   on the leader: the alts stop where they are / start following again
  //vg camp  / //vg camp off   on the leader: the alts go back to this spot after every fight and wait there

Trail follow (round 3, after FastFollow): the leader sends its position over IPC (10 times a second while moving); when an alt
is more than a few yalms behind it follows the leader's actual path (around corners, not straight into a
wall), and when the leader zones it runs the rest of the path to the zone line and through it.
//vg set follow.trail false turns it off.

Characters find each other through Windower's local IPC ("vg_hello" every minute); everything they do
is a normal game command (/pcmd add, /join) or ordinary movement.
]]

local party = {}
local S, state, h
local util = require('vg_util')

local function clock() return os.clock() end

------------------------------------------------------------------------
-- Who else is running Vanguard (and whom they follow)
------------------------------------------------------------------------
party.known = {}                -- name -> { leader = name, t = time }
local last_hello = -100

function party.hello(player)
    if clock() - last_hello < 60 then return end
    last_hello = clock()
    windower.send_ipc_message(('vg_hello %s %s %s'):format(player.name, S.leader ~= '' and S.leader or '-', player.main_job or ''))
end

function party.on_hello(name, leader)
    party.known[name] = { leader = (leader ~= '-' and leader or ''), t = clock() }
    party.followers_changed()
end

local function in_party(name)
    local p = windower.ffxi.get_party() or {}
    for _, k in ipairs({ 'p0', 'p1', 'p2', 'p3', 'p4', 'p5' }) do
        if p[k] and p[k].name and p[k].name:lower() == name:lower() then return true end
    end
    return false
end

-- //vg party: invite the Vanguard characters seen in the last 5 minutes.
function party.invite_all(player)
    local names = {}
    for name, k in pairs(party.known) do
        if clock() - k.t < 300 and name:lower() ~= player.name:lower() and not in_party(name) then names[#names + 1] = name end
    end
    table.sort(names)
    if #names == 0 then h.log('Party: everyone running Vanguard is already in the party (or none seen yet).') return end
    local cmds = {}
    for i, name in ipairs(names) do
        if i > 1 then cmds[#cmds + 1] = 'wait 2' end
        cmds[#cmds + 1] = 'input /pcmd add ' .. name
    end
    windower.send_command(table.concat(cmds, '; '))
    h.log('Party: inviting ' .. table.concat(names, ', '))
end

-- A party invite arrived (from the 0x0DC packet or the chat line): accept it if it's from my leader
-- or another Vanguard character.
function party.on_invite(player, from)
    if not S.party.accept or not from or from == '' then return end
    local ok = (S.leader ~= '' and from:lower() == S.leader:lower()) or party.known[from] ~= nil
    if not ok then return end
    if h.recently('join', 5) then return end
    h.mark('join')
    windower.send_command('wait 1; input /join')
    h.log('Party: accepting the invite from ' .. from)
end

------------------------------------------------------------------------
-- Formation, hold and camp
------------------------------------------------------------------------
-- My place among the alts following the same leader (1, 2, 3, ...), alphabetical.
local function slot(player)
    local names = { player.name }
    for name, k in pairs(party.known) do
        if clock() - k.t < 300 and k.leader ~= '' and S.leader ~= '' and k.leader:lower() == S.leader:lower()
            and name:lower() ~= player.name:lower() then names[#names + 1] = name end
    end
    table.sort(names)
    for i, n in ipairs(names) do if n == player.name then return i end end
    return 1
end
party.slot = slot

local SPREAD = { -45, 45, 0, -90, 90, 180 }          -- degrees off "straight behind"

-- The spot for slot i behind a point (x, y) that faces `facing` (Windower facing: the nose points at -facing).
function party.spot(x, y, facing, i, shape, base)
    local r = base + 1
    local off = 0
    if shape == 'line' then r = base + 1.5 * i
    else off = SPREAD[((i - 1) % #SPREAD) + 1] if i >= 3 then r = r + 1.5 end end
    local a = -(facing or 0) + math.pi + math.rad(off)
    return x + r * math.cos(a), y + r * math.sin(a)
end

------------------------------------------------------------------------
-- Trail: the leader's recent positions (sent by the leader over IPC)
------------------------------------------------------------------------
local last_pos, last_pos_xy = -100, nil
local followed_at, followed_cached = -100, false
function party.followers_changed() followed_at = -100 end     -- (a hello: look again at once)

-- On every character: if someone follows me, send my position - every follow.move_tick (0.1 s) while I move (more
-- than 0.3 yalm since the last one sent; Silmaril audit 1.1, was twice a second), every 3 s while standing still.
-- Called from both Vanguard passes (decisions 0.25 s, movement 0.1 s); "is anyone following me" is looked up once a
-- second, so the fast calls stay light.
function party.send_pos(player)
    local mt = tonumber(S.follow and S.follow.move_tick) or 0
    if mt <= 0 then mt = 0.5 elseif mt < 0.05 then mt = 0.05 end
    if clock() - last_pos < mt - 0.005 then return end
    if clock() - followed_at >= 1 then
        followed_at, followed_cached = clock(), false
        for _, k in pairs(party.known) do
            if clock() - k.t < 300 and k.leader ~= '' and k.leader:lower() == player.name:lower() then followed_cached = true break end
        end
    end
    if not followed_cached then return end
    local me = windower.ffxi.get_mob_by_target('me')
    if not me then return end
    local zone = (windower.ffxi.get_info() or {}).zone
    local moved = not last_pos_xy or math.abs(me.x - last_pos_xy[1]) + math.abs(me.y - last_pos_xy[2]) > 0.3 or last_pos_xy[3] ~= zone
    if not moved and clock() - last_pos < 3 then return end
    last_pos, last_pos_xy = clock(), { me.x, me.y, zone }
    windower.send_ipc_message(('vg_pos %s %.2f %.2f %.2f %d'):format(player.name, me.x, me.y, me.z or 0, zone or 0))
end

-- Crumbs are kept about 2 yalms apart whatever the send rate (follow.move_tick 0.1 sends ~1 yalm apart at run
-- speed; spacing them by distance keeps the remembered path as long as before: ~200 yalms in 100 crumbs). When the
-- list is full the oldest crumb goes, but the last few of the previous zone stay (the zone-line follow needs them).
local CRUMB_GAP, CRUMB_MAX, KEEP_OLD_ZONE = 2, 100, 5
party.WARP_JUMP, party.WARP_WAIT, party.POS_FRESH = 40, 90, 5

-- A new leader: the old one's path and warp are not his (1.16.2)
function party.leader_changed()
    state.crumbs, state.leader_warp, state.leader_pos_at = {}, nil, nil
end
function party.on_pos(player, from, x, y, z, zone)
    if S.leader == '' or from:lower() ~= S.leader:lower() then return end
    state.crumbs = state.crumbs or {}
    local c = state.crumbs
    local last = c[#c]
    -- (1.11.0, his "complete all" 2026-12-28, items 3-4: follow through Home Points, Sortie devices and other warps)
    -- the leader warped: a jump of more than WARP_JUMP yalms in its zone (a Sortie device, a Home Point in the same
    -- zone), or (on_warped) it zoned right after an NPC menu. The alts then don't run the path into the
    -- crystal / device: they wait, and with menu mirroring on they take the same warp (vg_mirror).
    -- (a zone change is told by the leader itself: vg_warped, see on_warped - a zone line is followed as before)
    -- (1.16.2, his Odyssey run 2027-01-01: "CharC used a warp" four times with no warp, CharB standing still up to
    -- 90 s each time. A jump only counts when the leader's last position came in moments ago; after a gap (positions
    -- not sent while nobody followed her, a reload...) the old path is just old: dropped, and following goes on.)
    local fresh = state.leader_pos_at and clock() - state.leader_pos_at < party.POS_FRESH
    state.leader_pos_at = clock()
    if last and last.zone == zone and math.abs(last.x - x) + math.abs(last.y - y) > party.WARP_JUMP then
        if fresh then
            state.leader_warp = { at = clock(), zone = zone, from = last.zone, x = x, y = y }
        else
            state.crumbs = {}
            c, last = state.crumbs, nil
        end
    end
    state.leader_zone = zone
    if last and last.zone == zone and math.abs(last.x - x) + math.abs(last.y - y) < CRUMB_GAP then return end
    c[#c + 1] = { x = x, y = y, z = z, zone = zone, t = clock() }
    if #c > CRUMB_MAX then
        -- the first crumb of the newest zone; old-zone crumbs just before it are kept (up to KEEP_OLD_ZONE)
        local first_new = #c
        while first_new > 1 and c[first_new - 1].zone == zone do first_new = first_new - 1 end
        local drop = 1
        if first_new > 1 and first_new - 1 <= KEEP_OLD_ZONE then drop = first_new end   -- (keep them: drop a new one)
        if drop >= #c then drop = 1 end
        table.remove(c, drop)
    end
end

function party.trail() return state.crumbs or {} end   -- (the remembered path; for the status box and the tests)

local function dist2(me, x, y) local dx, dy = x - me.x, y - me.y return math.sqrt(dx * dx + dy * dy) end

local function go(me, x, y, near)
    if dist2(me, x, y) > (near or 1) then h.run_toward(me, { x = x, y = y }) return true end
    h.stop_running()
    return true
end

-- Follow the trail: the crumb just after the one nearest to me (only crumbs in my zone).
local function trail_target(me, zone)
    local c = state.crumbs or {}
    local best, best_d
    for i, p in ipairs(c) do
        if p.zone == zone then
            local d = dist2(me, p.x, p.y)
            if not best_d or d < best_d then best, best_d = i, d end
        end
    end
    if not best then return nil end
    local nxt = best
    while c[nxt] and c[nxt].zone == zone and dist2(me, c[nxt].x, c[nxt].y) < 1.5 do nxt = nxt + 1 end
    if c[nxt] and c[nxt].zone == zone then return c[nxt], false end
    return c[nxt - 1], true                                  -- end of the trail in my zone
end

-- 1.6.2 (his report 2026-12-05, "the follow on my alt keeps stopping and she gets lost"): a healer stands still to cast,
-- the leader gets past follow.max_distance (40) or out of sight, and following used to give up there for good. Now,
-- in the leader's zone, the alt runs the leader's path (the trail, ~200 yalms of it) until it's close again; with no
-- trail, straight at the leader if it can still be seen.
local function catch_up(player, me, zone)
    if state.leader_zone ~= zone then return false end
    local l = h.leader_mob(player)
    if l and math.sqrt(l.distance or 0) < S.follow.max_distance then return false end
    local p, at_end = nil, false
    if S.follow.trail then p, at_end = trail_target(me, zone) end
    if p and not (at_end and dist2(me, p.x, p.y) < 1.5) then
        if not state.catching_up then h.log('Far behind ' .. S.leader .. ': running the path to catch up') end
        state.catching_up = true
        h.run_toward(me, p)
        return true
    end
    if l then state.catching_up = true h.run_toward(me, l) return true end
    return false
end

-- "vg_warped <leader> <zone>": the leader zoned right after an NPC menu (Home Point, Survival Guide, Sortie device...)
function party.on_warped(player, from, zone)
    if (S.leader or '') == '' or from:lower() ~= S.leader:lower() then return end
    state.leader_warp = { at = clock(), zone = zone }
    state.leader_zone = zone
end

-- The leader warped (state.leader_warp, set in on_pos / on_warped): stand and wait instead of running a path through walls (or into
-- the Home Point crystal), up to WARP_WAIT s or until the leader is near again. With menu mirroring on, the alt walks
-- to the same NPC / device and takes the same warp by itself (vg_mirror), then follows from there.
function party.warp_wait(player, me, zone)
    local lw = state.leader_warp
    if not lw or not (S.modules and S.modules.follow) or (S.leader or '') == '' then return false end
    if clock() - lw.at > party.WARP_WAIT then state.leader_warp = nil return false end
    -- (1.16.2: the leader is right here to be seen, close by, a couple of seconds on: no warp after all - follow)
    local lm = h.leader_mob(player)
    if lm and lm.distance and clock() - lw.at > 2 and math.sqrt(lm.distance) < (tonumber(S.follow.max_distance) or 40) then
        state.leader_warp = nil
        return false
    end
    local c = state.crumbs or {}
    local lp = c[#c]
    -- (the leader's spot seen after the warp is near again: follow as usual)
    if lp and (lp.t or 0) > lw.at and lp.zone == zone and dist2(me, lp.x, lp.y) < party.WARP_JUMP then state.leader_warp = nil return false end
    local mir = package.loaded.vg_mirror
    local mirroring = mir and mir.active and mir.active()
    if not lw.told then
        lw.told = true
        h.log(mirroring and (S.leader .. ' used a warp: taking the same one (menu mirroring)')
              or (S.leader .. ' used a warp: waiting here. Turn on Menu mirroring (Team tab) and the others take the same Home Point / device'))
    end
    if mir and mir.walking and mir.walking() then return true end    -- (mirror is running to the NPC itself)
    h.stop_running()
    return true
end

-- Called from Vanguard's movement step; returns true when it handled movement.
function party.movement(player, me)
    -- Retreat: drop the fight and run back to the camp spot (or the leader), then hold.
    if state.retreat then
        local zone0 = (windower.ffxi.get_info() or {}).zone
        local c = state.camp
        local l = h.leader_mob(player)
        local x, y
        if c and c.zone == zone0 then x, y = party.spot(c.x, c.y, c.facing, slot(player), S.follow.formation, 0)
        elseif l then x, y = l.x, l.y end
        if x and dist2(me, x, y) > 3 then h.run_toward(me, { x = x, y = y }) return true end
        state.retreat, state.hold = false, true
        h.stop_running()
        h.log('Retreated: holding (//vg come to follow again)')
        return true
    end
    if state.hold then h.stop_running() return true end
    local zone = (windower.ffxi.get_info() or {}).zone
    if party.warp_wait(player, me, zone) then return true end
    -- The leader zoned: run the rest of its path, then keep going the same way through the zone line.
    if S.modules.follow and S.follow.trail and state.leader_zone and state.leader_zone ~= zone and player.status == 0 then
        if state.zone_push_until and clock() < state.zone_push_until then
            h.run_toward(me, { x = me.x + state.zone_push[1], y = me.y + state.zone_push[2] })
            return true
        end
        local p, at_end = trail_target(me, zone)
        -- (1.14.0: still on after a warp or a KO somewhere else: an old path of his far from here isn't the way to him)
        if p and dist2(me, p.x, p.y) > party.WARP_JUMP then p = nil end
        if p and not at_end then h.run_toward(me, p) return true end
        if p and at_end and not state.zone_push_until then
            local c = state.crumbs
            local i = #c
            while i > 1 and c[i].zone ~= zone do i = i - 1 end
            local a, b = c[i - 1] or p, c[i]
            local dx, dy = b.x - a.x, b.y - a.y
            local len = math.sqrt(dx * dx + dy * dy)
            if len < 0.01 then dx, dy, len = p.x - me.x, p.y - me.y, math.max(0.01, dist2(me, p.x, p.y)) end
            if dist2(me, p.x, p.y) > 1.5 then h.run_toward(me, p) return true end
            state.zone_push, state.zone_push_until = { dx / len, dy / len }, clock() + 6
            h.log('Following ' .. S.leader .. ' through the zone line')
            return true
        end
        h.stop_running()
        return true
    end
    local camp = state.camp
    if camp and camp.zone == zone and player.status == 0 and not h.party_engaged(player) then
        local x, y = party.spot(camp.x, camp.y, camp.facing, slot(player), S.follow.formation, 0)
        return go(me, x, y, 1.5)
    end
    if S.modules.follow and player.status == 0 and catch_up(player, me, zone) then return true end
    state.catching_up = nil
    if not S.modules.follow or S.follow.formation == 'off' then return false end
    local l = h.leader_mob(player)
    if not l then return false end
    local d = math.sqrt(l.distance or 0)
    if d >= S.follow.max_distance then return false end
    if d > S.follow.distance * 4 then                                        -- far behind: catch up first
        local p = S.follow.trail and trail_target(me, zone)
        if p and dist2(me, p.x, p.y) < d then h.run_toward(me, p) else h.run_toward(me, l) end
        return true
    end
    -- 1.19.0 (his report 2027-01-01: "the characters are constantly trying to fan out or run away which causes aggro"):
    -- the spot behind the leader went round with his facing, so every turn he made (to a mob, a wall, the camera) sent
    -- everyone running round him. Now "behind" is the way he last walked, and while he stands still a follower already
    -- close (within follow.distance + 3) stays where it is.
    local lt = state.lead_track
    if not lt or lt.name ~= l.name then lt = { name = l.name, x = l.x, y = l.y, at = os.clock() } state.lead_track = lt end
    local mdx, mdy = l.x - lt.x, l.y - lt.y
    if mdx * mdx + mdy * mdy > 1.5 * 1.5 then
        lt.heading = -(math.atan2 or math.atan)(mdy, mdx)          -- (the game's facing for that way)
        lt.x, lt.y, lt.at = l.x, l.y, os.clock()
    end
    local still = os.clock() - lt.at > 1
    local dl = dist2(me, l.x, l.y)
    if still and dl <= S.follow.distance + 3 and dl >= 0.8 then h.stop_running() return true end
    local x, y = party.spot(l.x, l.y, lt.heading or l.facing, slot(player), S.follow.formation, S.follow.distance)
    return go(me, x, y, 1)
end

-- "Stay on when zoning" (1.14.0, follow.keep_zone): this character follows somebody, so a zone change doesn't stop it
function party.keep_zone()
    if S.follow.keep_zone == false or (S.leader or '') == '' or not (S.modules and S.modules.follow) then return false end
    local me = windower.ffxi.get_player()
    return not (me and me.name:lower() == S.leader:lower())
end

-- 1.10.0 (his "follow the leader through zone lines"): this zone change was walking after the leader through a zone
-- line, so the bot stays on and keeps following (farming still stops). Not after a warp (vg_warp) or a copied menu
-- (vg_mirror, last 60 s). Walking after him = the push through the line was on, or I was running after him (the
-- movement step's run), or he is already in the new zone and I was moving right by a known exit (vg_zonelines) or by the
-- spot he left the old zone from (his last crumb there).
-- pushed / ran_after: state.zone_push_until / a movement-step run, taken before the zone change cleared them.
function party.followed_through(new_id, old_id, pushed, ran_after)
    if (S.leader or '') == '' or not (S.modules and S.modules.follow) then return false end
    if state.warp then return false end
    local mir = package.loaded.vg_mirror
    -- (1.11.0) a warp copied from the leader (menu mirroring: Home Point, Survival Guide...) into the leader's zone
    if mir and mir.recent and mir.recent(60) then return tonumber(state.leader_zone) == tonumber(new_id) end
    if pushed or ran_after then return true end
    new_id, old_id = tonumber(new_id), tonumber(old_id)
    if tonumber(state.leader_zone) ~= new_id then return false end
    local zlx = package.loaded.vg_zonelines
    if zlx and zlx.walked_through and zlx.walked_through() then return true end
    local l = zlx and zlx.last_spot_before and zlx.last_spot_before() or nil
    if not (l and l.zone == old_id and clock() - (l.moved_at or -100) < 15) then return false end
    local c = state.crumbs or {}
    for i = #c, 1, -1 do
        if c[i].zone == old_id then
            return math.sqrt((c[i].x - l.x) ^ 2 + (c[i].y - l.y) ^ 2) < 10
        end
    end
    return false
end

-- //vg hold / come / camp on the leader: tell the alts.
function party.order(player, what, arg)
    if what == 'retreat' then
        windower.send_ipc_message(('vg_hold %s retreat'):format(player.name))
        h.log('Retreat: the alts stop fighting and come back to you (then hold; //vg come)')
        return
    end
    if what == 'hold' or what == 'come' then
        state.hold = (what == 'hold')
        windower.send_ipc_message(('vg_hold %s %s'):format(player.name, what))
        h.log(what == 'hold' and 'Hold: the alts stay where they are (//vg come to follow again)' or 'Come: the alts follow again')
    elseif what == 'camp' then
        if arg == 'off' then
            state.camp, state.my_camp = nil, nil
            windower.send_ipc_message(('vg_camp %s off'):format(player.name))
            h.log('Camp off: the alts follow again')
        else
            local me = windower.ffxi.get_mob_by_target('me')
            local zone = (windower.ffxi.get_info() or {}).zone
            if not me then return end
            windower.send_ipc_message(('vg_camp %s %.2f %.2f %.3f %d'):format(player.name, me.x, me.y, me.facing or 0, zone or 0))
            state.my_camp = { x = me.x, y = me.y, zone = zone }      -- a puller brings mobs back here
            h.log('Camp set here: the alts come back to this spot after every fight (//vg camp off)')
        end
    end
end

function party.on_order(player, from, what, rest)
    if S.leader == '' or from:lower() ~= S.leader:lower() then return end
    if what == 'hold' and rest == 'retreat' then
        state.retreat, state.hold = true, false
        h.log('Retreating to ' .. from)
    elseif what == 'hold' then state.hold = (rest == 'hold') state.retreat = false
        h.log(state.hold and ('Holding (by ' .. from .. ')') or ('Following ' .. from .. ' again'))
    elseif what == 'camp' then
        if rest == 'off' then state.camp = nil h.log('Camp off') return end
        local x, y, f, z, pull = rest:match('^(%-?[%d.]+) (%-?[%d.]+) (%-?[%d.]+) (%d+)%s*(%a*)$')
        if x then
            -- "pull": the farmer brings each mob back here, so wait for it instead of running out to it
            state.camp = { x = tonumber(x), y = tonumber(y), facing = tonumber(f), zone = tonumber(z), pull = pull == 'pull' }
            h.log('Camp set by ' .. from)
            -- a character that can cure, with Cures off: say so when farming starts (his KO 2026-11-12: CharB on RDM,
            -- "support" role, Cures off - not one cure all fight). "Farming: " lines ring the app's alarm.
            local me = windower.ffxi.get_player()
            if me and not S.modules.heal then
                for _, n in ipairs({ 'Cure IV', 'Cure III', 'Cure II', 'Cure' }) do
                    local sp = util.spell(n)
                    if sp and util.can_cast(sp, me) then
                        h.log('Farming: my Cures are off - turn Cures on in Vanguard Control if I should heal the party')
                        break
                    end
                end
            end
        end
    end
end

-- Pull to camp: the farmer has pulled its target (farm.pull_cmd) and has its own camp: run back to camp
-- and wait there for the mob, instead of chasing it. Returns true when it handled movement.
-- Round 10 (farming 3/5): "Bring each mob back to camp" on the Farming tab uses the farming camp, works for melee
-- pulls too (once the mob is ours it follows), and runs all the way back once per mob before fighting.
function party.pull_to_camp(player, me, t)
    -- pulling from where it stands and letting the mob come ("Then: let it come to me" with a pull): nothing to bring
    -- back - "bring each mob back to camp" had his BLU run to the bat and back before using Provoke (2026-10-19)
    if S.modules.farm and S.farm.approach == false and require('vg_farm').has_pull() then return false end
    local zone = (windower.ffxi.get_info() or {}).zone
    local camp = state.my_camp
    local back = S.modules.farm and S.farm.pull_back and S.farm.area == 'camp'
    if back then
        local fc = require('vg_farm').camp()
        camp = fc and { x = fc.x, y = fc.y, zone = zone } or nil
    end
    if not camp or camp.zone ~= zone or not S.modules.farm or not t then return false end
    state.farm_atcamp = state.farm_atcamp or {}
    if state.farm_atcamp[t.id] then return false end                         -- brought it back already: fight
    local ours = false
    if t.claim_id and t.claim_id ~= 0 then
        local p = windower.ffxi.get_party() or {}
        for _, k in ipairs({ 'p0', 'p1', 'p2', 'p3', 'p4', 'p5' }) do
            if p[k] and p[k].mob and p[k].mob.id == t.claim_id then ours = true end
        end
    end
    if not (state.farm_pulled[t.id] or (back and ours)) then return false end
    local home = dist2(me, camp.x, camp.y)
    if back then
        if home <= 3 then state.farm_atcamp[t.id] = true h.stop_running() return false end
        h.run_toward(me, camp)
        state.farm_status = ('bringing %s back to camp (%d yalms to go)'):format(t.name, math.floor(home + 0.5))
        return true
    end
    local td = math.sqrt(t.distance or 0)
    if td <= S.assist.melee_range + 0.5 then return false end                 -- it's here: fight normally
    if home > 2 then h.run_toward(me, camp) return true end
    h.stop_running()
    h.face(me, t)
    return true
end

-- On the others with a camp: wait at camp until the leader's mob is close to it (the puller is bringing it back)
function party.mob_far_from_camp(mob)
    local camp = state.camp
    local zone = (windower.ffxi.get_info() or {}).zone
    if not camp or not camp.pull or camp.zone ~= zone or not mob or not mob.x then return false end
    return dist2(mob, camp.x, camp.y) > 10
end

function party.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return party
