--[[
Vanguard: menu mirroring (1.5.0; his request 2026-11-29: "Menu mirroring: you click through an NPC menu, trade or
shop once, and every character copies it"). He chose to allow packets for this inside Vanguard (CLAUDE.md, Hard
rules). Off by default: //vg mirror on|off (each character; the app's Team tab switches everyone).

How it works
  The character you play (mirror on): what its game sends to an NPC is read (outgoing chunk, never changed) and told
  to the others over IPC, one step at a time, as it happens:
    talk   you talked to an NPC (0x01A, category 0)
    opt    you picked a menu choice (0x05B) - with the menu's id
    warp   a warp choice (0x05C: Home Points, Survival Guides, Waypoints...) - with the menu's id
    trade  you traded items / gil to an NPC (0x036) - by item id and count
    buy    you bought from an NPC shop (0x083) - shop slot and count
  The others (mirror on, idle) do the same steps in order with their own NPC id / index /
  inventory slots, 0.6 s apart: talk, wait for their own menu (0x032 / 0x034) or shop (0x03C), then each choice.
  Walking there (Phase 2 item 2.4): an alt more than 5' from that NPC (or not seeing it yet) first runs to it with
  normal running (windower.ffxi.run, like follow) - toward the NPC, or toward where the leader saw it (the talk / trade
  message carries its x / y and zone) until it shows up - and stops within 3'. It gives up after 20 s (or when the NPC
  is over 60' away, in another zone, or DO NOT MOVE is on) and says why. The menu choices wait in the queue meanwhile.
  It also stops (and drops the queue) on //vg off or a Hold / Retreat order. "Close enough" is the flat (x / y)
  distance, so an NPC on a raised step still counts. mirror.walking() says when it's running (for other modules).
  Safety: a choice is only sent when their menu has the SAME menu id as yours (else they stop and say so); a trade
  only when they have every item; nothing while fighting, dead or far away; the queue is dropped after 20 s idle.
  Packets sent (only these, only here): 0x01A talk, 0x05B, 0x05C, 0x036, 0x083.
]]

local mirror = {}
local S, state, h
local queue, busy, ev, shop = {}, false, nil, nil
local walking_now, stop_at = false, nil  -- running to an NPC right now; when //vg off last asked us to stop

local function clock() return os.clock() end
local function le32(n) n = math.floor(n) % 4294967296 return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256) end
local function le16(n) n = math.floor(n) % 65536 return string.char(n % 256, math.floor(n / 256) % 256) end
local function u32(s, at) local a, b, c, d = s:byte(at + 1, at + 4) return a + b * 256 + c * 65536 + d * 16777216 end
local function u16(s, at) local a, b = s:byte(at + 1, at + 2) return a + b * 256 end
local function hex(s) return (s:gsub('.', function(c) return ('%02x'):format(c:byte()) end)) end
local function unhex(x) return (x:gsub('%x%x', function(p) return string.char(tonumber(p, 16)) end)) end
local function patch(s, at, bytes) return s:sub(1, at) .. bytes .. s:sub(at + #bytes + 1) end

function mirror.on() return S.mirror and S.mirror.on == true end

-- true while this alt runs to an NPC for a mirrored menu (other modules could leave movement / casting alone then)
function mirror.walking() return walking_now end
-- 1.10.0: a copied menu step ran in the last secs seconds (a zone change then was a warp / menu, not a walk)
local step_at = -100
function mirror.recent(secs) return clock() - step_at < (secs or 60) end

local WALK_START, WALK_STOP, WALK_GIVEUP, WALK_MAX = 5, 3, 20, 60   -- yalms, yalms, seconds, yalms

local function npc_named(name)
    local m = windower.ffxi.get_mob_by_name(name)
    if m and m.is_npc and m.valid_target ~= false and m.distance and math.sqrt(m.distance) < 6 then return m end
    return nil
end

local function send(step) windower.send_ipc_message('vg_mirror|' .. table.concat(step, '|')) end

------------------------------------------------------------------------
-- The character you play: read what its game sends, tell the others
------------------------------------------------------------------------
local leading                    -- { npc = name, at } the NPC we're talking to (for trades / choices)

-- adds where the NPC stands (x|y|zone) so far-away alts can walk there; nothing when its position is unknown (an alt
-- that can't see the NPC then refuses, instead of running toward a made-up spot at 0,0)
local function with_spot(step, m)
    if m.x and m.y then
        step[#step + 1] = ('%.1f'):format(m.x)
        step[#step + 1] = ('%.1f'):format(m.y)
        step[#step + 1] = (windower.ffxi.get_info() or {}).zone or 0
    end
    return step
end

function mirror.outgoing(id, data, injected)
    if injected or not mirror.on() or busy then return end
    if id == 0x01A and #data >= 0x10 and u16(data, 0x0A) == 0 then                  -- talk
        local m = windower.ffxi.get_mob_by_id(u32(data, 0x04))
        if m and m.is_npc and m.spawn_type ~= 16 and m.name then
            leading = { npc = m.name, at = clock() }
            send(with_spot({ 'talk', m.name }, m))
        end
    elseif not leading or clock() - leading.at > 120 then return
    elseif id == 0x05B and #data >= 0x14 then
        leading.at = clock()
        send({ 'opt', leading.npc, u16(data, 0x12), hex(data) })
    elseif id == 0x05C and #data >= 0x20 then
        leading.at = clock()
        send({ 'warp', leading.npc, u16(data, 0x1A), hex(data) })
    elseif id == 0x036 and #data >= 0x3D then
        local bag = windower.ffxi.get_items(0) or {}
        local parts = {}
        for i = 0, (data:byte(0x3C + 1) or 0) - 1 do
            local count, idx = u32(data, 0x08 + i * 4), data:byte(0x30 + i + 1)
            if idx == 0 then parts[#parts + 1] = 'gil:' .. count
            elseif bag[idx] and bag[idx].id then parts[#parts + 1] = bag[idx].id .. ':' .. count end
        end
        local m = windower.ffxi.get_mob_by_id(u32(data, 0x04))
        if m and m.name and #parts > 0 then
            leading = { npc = m.name, at = clock() }
            send(with_spot({ 'trade', m.name, table.concat(parts, ',') }, m))
        end
    elseif id == 0x083 and #data >= 0x10 then
        leading.at = clock()
        send({ 'buy', leading.npc, hex(data) })
    end
end

------------------------------------------------------------------------
-- The others: their own menu / shop opened (read only)
------------------------------------------------------------------------
function mirror.incoming(id, data)
    if not busy then return end
    if id == 0x034 and #data >= 0x30 then
        ev = { npc = u32(data, 0x04), index = u16(data, 0x28), zone = u16(data, 0x2A), menu = u16(data, 0x2C) }
    elseif (id == 0x032 or id == 0x033) and #data >= 0x10 then
        ev = { npc = u32(data, 0x04), index = u16(data, 0x08), zone = u16(data, 0x0A), menu = u16(data, 0x0C) }
    elseif id == 0x03C then
        shop = { at = clock() }
    end
end

local function inject(id, data)
    data = patch(data, 0, string.rep('\0', 4))                     -- (the game fills in the header)
    windower.packets.inject_outgoing(id, data)
end

local function why(text)
    h.log('Menu mirror: ' .. text)
    queue = {}
end

local function idle_ok()
    local p = windower.ffxi.get_player()
    return p and p.status == 0
end

-- one step; returns false to stop the rest of this session, and 'menu' when the worker should wait for the NPC's
-- menu / shop to open. Never sleeps (it runs inside pcall: Windower's Lua can't yield there - CLAUDE.md).
local function run(step)
    local kind, npc = step[1], step[2]
    if not idle_ok() then why('not idle (fighting, resting or dead): stopped') return false end
    local m = npc_named(npc)
    if not m then why(('%s is not within 6\': stopped'):format(npc)) return false end
    if kind == 'talk' then
        ev, shop = nil, nil
        local data = le32(0) .. le32(m.id) .. le16(m.index) .. le16(0) .. le16(0) .. le16(0) .. string.rep('\0', 12)
        inject(0x01A, data)
        return true, 'menu'
    elseif kind == 'opt' or kind == 'warp' then
        local menu, raw = tonumber(step[3]), unhex(step[4] or '')
        if not ev then why(('%s did not open a menu here: stopped'):format(npc)) return false end
        if ev.menu ~= menu then why(('%s showed a different menu here (%d, yours %d): stopped'):format(npc, ev.menu, menu)) return false end
        if kind == 'opt' then
            raw = patch(raw, 0x04, le32(ev.npc)); raw = patch(raw, 0x0C, le16(ev.index))
            inject(0x05B, raw)
            if raw:byte(0x0E + 1) == 0 then ev = nil end              -- (that choice closed the menu)
        else
            raw = patch(raw, 0x10, le32(ev.npc)); raw = patch(raw, 0x1C, le16(ev.index))
            inject(0x05C, raw)
        end
        return true
    elseif kind == 'trade' then
        local bag = windower.ffxi.get_items(0) or {}
        local counts, idxs = {}, {}
        for item in (step[3] or ''):gmatch('[^,]+') do
            local what, n = item:match('^(%w+):(%d+)$')
            n = tonumber(n)
            if what == 'gil' then
                local gil = (windower.ffxi.get_items() or {}).gil or 0
                if gil < n then why(('not enough gil for the trade to %s: stopped'):format(npc)) return false end
                counts[#counts + 1], idxs[#idxs + 1] = n, 0
            else
                local id, slot = tonumber(what), nil
                for i = 1, bag.max or 80 do
                    local it = bag[i]
                    if type(it) == 'table' and it.id == id and (it.count or 0) >= n and (it.status or 0) == 0 then slot = i break end
                end
                if not slot then
                    -- (vg_items, never resources.items: the whole item list ran Lua out of memory - GitHub #2-#9)
                    local name = require('vg_items').name(id)
                    why(('no %s (x%d) to trade to %s: stopped'):format(name or ('item ' .. id), n, npc)) return false
                end
                counts[#counts + 1], idxs[#idxs + 1] = n, slot
            end
        end
        local body = le32(0) .. le32(m.id)
        for i = 1, 9 do body = body .. le32(counts[i] or 0) end
        body = body .. le32(0)
        for i = 1, 9 do body = body .. string.char(idxs[i] or 0) end
        body = body .. '\0' .. le16(m.index) .. string.char(#counts) .. string.rep('\0', 3)
        ev, shop = nil, nil
        inject(0x036, body)
        return true, 'menu'
    elseif kind == 'buy' then
        if not shop then why(("%s's shop isn't open here: stopped"):format(npc)) return false end
        inject(0x083, unhex(step[3] or ''))
        return true
    end
    return true
end

------------------------------------------------------------------------
-- Walking to the NPC first (Phase 2 item 2.4): normal running only
------------------------------------------------------------------------
-- where the leader saw the NPC: talk|npc|x|y|zone, trade|npc|items|x|y|zone (older messages carry none)
local function seen_at(step)
    local k = step[1] == 'trade' and 4 or 3
    local x, y, zone = tonumber(step[k]), tonumber(step[k + 1]), tonumber(step[k + 2])
    if x and y then return { x = x, y = y, zone = zone } end
end

-- one look: 'near' (close enough, talk now), 'walk' (running toward it) or 'fail', why. Never sleeps (runs in pcall).
local function walk_step(step, walking, started, was_enabled)
    local npc = step[2]
    if not mirror.on() then return 'fail', 'turned off: stopped' end
    -- Vanguard's own stop controls: //vg off (or Vanguard switched off while walking), the leader's / app's Hold
    if (stop_at and stop_at >= started) or (was_enabled and S.enabled == false) then return 'fail', 'Vanguard is off: stopped' end
    if not idle_ok() then return 'fail', 'not idle (fighting, resting or dead): stopped' end
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or not me.x then return 'fail', "can't find my own position: stopped" end
    -- changed zone since the leader's message (e.g. ran over a zone line): a same-named NPC here is not the one
    local seen, here = seen_at(step), (windower.ffxi.get_info() or {}).zone
    if seen and seen.zone and here and seen.zone ~= here then return 'fail', ('%s is in another zone: stopped'):format(npc) end
    local m = windower.ffxi.get_mob_by_name(npc)
    if not (m and m.is_npc and m.valid_target ~= false and m.distance and m.x) then m = nil end
    local goal
    if m then
        -- flat distance (x / y) decides, like the steering: an NPC on a raised step is never within 3' in 3D, and
        -- the alt ran back and forth over it until the 20 s give-up. The game's own reach (3D, under 6') still counts.
        local flat, d3 = math.sqrt((m.x - me.x) ^ 2 + (m.y - me.y) ^ 2), math.sqrt(m.distance)
        if d3 < 6 and flat <= (walking and WALK_STOP or WALK_START) then return 'near' end
        if flat <= WALK_STOP then return 'fail', ("%s is out of reach (%d' above or below me): stopped"):format(npc, math.floor(d3)) end
        goal = m
    else
        goal = seen_at(step)
        if not goal then return 'fail', ('%s is not in sight: stopped'):format(npc) end
        local zone = (windower.ffxi.get_info() or {}).zone
        if goal.zone and zone and goal.zone ~= zone then return 'fail', ('%s is in another zone: stopped'):format(npc) end
    end
    -- Hold / Retreat only stop the walk: an alt already standing by the NPC still copies the menu (as before 2.4)
    if state and (state.hold or state.retreat) then return 'fail', 'holding position (Hold / Retreat): stopped' end
    local dx, dy = goal.x - me.x, goal.y - me.y
    local len = math.sqrt(dx * dx + dy * dy)
    if not m and len <= WALK_STOP then return 'fail', ('%s is not here: stopped'):format(npc) end
    if not walking and len > WALK_MAX then return 'fail', ("%s is %d' away (too far to walk): stopped"):format(npc, math.floor(len)) end
    if S.farm and S.farm.stay then return 'fail', ("%s is not within %d' and DO NOT MOVE is on: stopped"):format(npc, WALK_START) end
    if len < 0.01 then return 'walk' end
    if not walking then h.log(("Menu mirror: walking to %s (%d')"):format(npc, math.floor(len + 0.5))) end
    windower.ffxi.run(dx / len, dy / len)
    return 'walk'
end

-- runs to the NPC if needed; true when close enough to talk / trade. Sleeps here, outside pcall.
local function walk_to(step)
    local started, walking, was_enabled = clock(), false, S.enabled == true
    while true do
        local ok, res, msg = pcall(walk_step, step, walking, started, was_enabled)
        if not ok then res, msg = 'fail', 'error: ' .. tostring(res) end
        if res == 'walk' and clock() - started > WALK_GIVEUP then
            res, msg = 'fail', ("couldn't reach %s in %d s: stopped"):format(step[2], WALK_GIVEUP)
        end
        if res ~= 'walk' then
            walking_now = false
            if walking then pcall(windower.ffxi.run, false) end
            if res == 'near' then return true end
            why(msg) return false
        end
        walking, walking_now = true, true
        coroutine.sleep(0.2)
    end
end

local function worker()
    busy = true
    local last = clock()
    while true do
        local step = table.remove(queue, 1)
        if step and (step[1] == 'talk' or step[1] == 'trade') and not walk_to(step) then
            last = clock()                                   -- (could not get there: why() said so, queue dropped)
        elseif step then
            last = clock()
            step_at = clock()
            local ok, go, wait = pcall(run, step)
            if not ok then why('error: ' .. tostring(go)) end
            if ok and go and wait == 'menu' then          -- (waiting happens here, outside pcall)
                local waited = 0
                while not ev and not shop and waited < 4 do coroutine.sleep(0.25) waited = waited + 0.25 end
            end
            coroutine.sleep(0.6)
        else
            if clock() - last > 20 then break end
            coroutine.sleep(0.25)
        end
    end
    busy, ev, shop = false, nil, nil
end

function mirror.on_ipc(msg)
    if not mirror.on() then return end
    local step = {}
    for part in msg:sub(11):gmatch('[^|]+') do step[#step + 1] = part end
    if #step < 2 then return end
    queue[#queue + 1] = step
    if #queue > 30 then table.remove(queue, 1) end
    -- (busy at once: two messages in the same frame used to start two workers, and the second took the menu choice
    -- while the first was still walking / waiting for the menu)
    if not busy then busy = true coroutine.schedule(worker, 0) end
end

function mirror.command(args)
    local a = (args[1] or ''):lower()
    if a == 'on' or a == 'off' then
        S.mirror.on = (a == 'on')
        h.save()
        h.log(('Menu mirror %s: %s'):format(a:upper(), a == 'on'
            and 'NPC menus, trades and shop buys made on this character are copied by the others with it on (and it copies theirs)'
            or 'nothing is copied'))
    else
        h.log(('Menu mirror is %s (//vg mirror on|off)'):format(mirror.on() and 'ON' or 'OFF'))
    end
end

function mirror.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
    S.mirror = S.mirror or { on = false }
    -- //vg off stops a mirror walk and drops what's queued (Vanguard.lua's own handler stops the run only once, and
    -- the walk would start it again 0.2 s later). Our own listener: Vanguard.lua stays untouched.
    windower.register_event('addon command', function(cmd)
        if cmd and cmd:lower() == 'off' then
            stop_at = clock()
            queue = {}
        end
    end)
end

return mirror
