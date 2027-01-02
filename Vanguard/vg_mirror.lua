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
  Following copies clicks too (1.14.0, his request 2027-01-01: "if the vanguard target is set to follow someone it also
  includes what they are clicking, so multiple clicks are not needed"): a character whose Follow is on copies its leader's
  talks and menu choices without the mirror switch (mirror.follow, on; //vg mirror follow off). Trades and shop buys
  spend items and gil: those still need the mirror switch. vg_click messages carry who clicked; only the leader's count.
  The copying character's own menu / shop window is hidden from its game (like the Porter addons do): an open window makes
  its status "event", which stopped the copy, and it was left standing in the menu. When your menu ends early, or its menu is
  a different one, its event is closed for it (0x05B, the same packet Esc sends).
  What is copied (1.15.0, his request 2027-01-01: "create several appropriate options for me to click what actions should be
  copied"): settings.mirror menus (NPC talks + menu choices), warps (Home Points, Survival Guides, Waypoints... and any
  0x05C choice), trades, buys (shop), walk (run to an NPC up to 60' away; off = only when already within 6'). One set of
  switches for both ways of copying (following and the mirror switch). Defaults: menus, warps, walk on; trades, buys off.
  Never left stuck (1.16.1, his report 2027-01-01: "the auto click locked CharB out from being able to use the portals in
  sortie, so she got stuck in basement"): a hidden menu the server still has open locks the character (no portals, every
  spell refused) while its own screen shows nothing. The server answers a finished menu with 0x052 (NPC release). After
  each copy: no 0x052 since its last step within 3 s -> the menu is closed (Esc, up to 2 tries); still none -> the menu is
  put back on its screen (inject_incoming of the hidden 0x034) and it says "press Escape". Its own click (not injected)
  stops the copy and its menu is never hidden. The leader gone (warped / zoned) with our menu open: closed after 5 s
  (was: up to 2 minutes). //vg mirror unlock (and the app's Unlock button) closes the last hidden menu by hand.
  Packets sent (only these, only here): 0x01A talk, 0x05B, 0x05C, 0x036, 0x083; incoming 0x034 only to show a stuck menu.
]]

local mirror = {}
local S, state, h
local queue, busy, ev, shop = {}, false, nil, nil
local expect, expect_until = nil, -100   -- the NPC whose menu is hidden when it opens, and until when
local skipping = false                   -- following: a trade was left out, so are the choices that belong to it
local walking_now, stop_at = false, nil  -- running to an NPC right now; when //vg off last asked us to stop
-- (1.16.1) the last menu hidden here, when our last step went out, the server's last 0x052 (menu finished), my own click
local last_ev, last_step_at, released_at, own_click_at = nil, -100, -100, -100

local function clock() return os.clock() end
local function le32(n) n = math.floor(n) % 4294967296 return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256) end
local function le16(n) n = math.floor(n) % 65536 return string.char(n % 256, math.floor(n / 256) % 256) end
local function u32(s, at) local a, b, c, d = s:byte(at + 1, at + 4) return a + b * 256 + c * 65536 + d * 16777216 end
local function u16(s, at) local a, b = s:byte(at + 1, at + 2) return a + b * 256 end
local function hex(s) return (s:gsub('.', function(c) return ('%02x'):format(c:byte()) end)) end
local function unhex(x) return (x:gsub('%x%x', function(p) return string.char(tonumber(p, 16)) end)) end
local function patch(s, at, bytes) return s:sub(1, at) .. bytes .. s:sub(at + #bytes + 1) end
local function cancel_packet(e)        -- what Esc sends for that menu
    return le32(0) .. le32(e.npc) .. le16(0) .. le16(16384) .. le16(e.index) .. le16(0) .. le16(e.zone) .. le16(e.menu)
end

function mirror.on() return S.mirror and S.mirror.on == true end

-- which kinds of click this character copies (1.15.0)
-- (1.16.4, his report 2027-01-01 evening: "again vanguard CharB is stuck in a menu due to the vanguard"): hiding the
-- copied menu was what made a stuck one invisible and unclosable. Now the follower SEES its copied menu (mirror.hide off,
-- the default): the injected choices still make it, the server's release closes it as usual, and if anything stalls it
-- is right there to close with Escape. //vg mirror hide on brings the hidden way back.
local function hiding() return S.mirror and S.mirror.hide == true end
-- each step in the log file (not the chat), to see what happened next time
local function note(fmt, ...)
    local vl = package.loaded.vg_log
    if vl and vl.line then pcall(vl.line, 'Menu mirror: ' .. fmt:format(...)) end
end
local KINDS = { 'menus', 'warps', 'trades', 'buys', 'walk' }
mirror.KINDS = KINDS
local function allowed(kind) return S.mirror and S.mirror[kind] == true end
-- NPCs that warp you: their talks count as warps, not menus
local WARP_NPC = { 'Home Point', 'Survival Guide', 'Waypoint', 'Veridical Conflux', 'Eschan Portal', 'Ethereal Ingress', 'Cavernous Maw',
    'Diaphanous' }     -- (Sortie's Diaphanous Device / Bitzer / Gadget)
local function warp_npc(name)
    for _, w in ipairs(WARP_NPC) do if name:find(w, 1, true) then return true end end
    return false
end
mirror.warp_npc = warp_npc

-- following a leader: his clicks are copied too
function mirror.following(from)
    if not S.mirror or S.mirror.follow == false or S.enabled == false then return false end
    local p, leader = windower.ffxi.get_player(), S.leader or ''
    if leader == '' or not (S.modules and S.modules.follow) or (p and p.name:lower() == leader:lower()) then return false end
    return not from or from:lower() == leader:lower()
end
function mirror.active() return mirror.on() or mirror.following() end
-- true while an NPC's menu is open for a copy (moving or casting then does nothing but break it)
function mirror.in_menu() return busy and (ev ~= nil or clock() < expect_until - 3) or false end

-- true while this alt runs to an NPC for a mirrored menu (other modules could leave movement / casting alone then)
function mirror.walking() return walking_now end
-- 1.10.0: a copied menu step ran in the last secs seconds (a zone change then was a warp / menu, not a walk)
local step_at = -100
function mirror.recent(secs) return clock() - step_at < (secs or 60) end

local WALK_START, WALK_STOP, WALK_GIVEUP, WALK_MAX = 5, 3, 20, 60   -- yalms, yalms, seconds, yalms

-- The NPC the leader clicked: the one with the same index in this zone (the same on every client: there are many "???" and
-- "Planar Rift"), else the nearest with that name.
local function find_npc(name, index)
    local m = index and windower.ffxi.get_mob_by_index and windower.ffxi.get_mob_by_index(index)
    if m and m.name == name and m.is_npc then return m end
    return windower.ffxi.get_mob_by_name(name)
end

local function npc_named(name, index)
    local m = find_npc(name, index)
    if m and m.is_npc and m.valid_target ~= false and m.distance and math.sqrt(m.distance) < 6 then return m end
    return nil
end

local function send(step)
    local text = table.concat(step, '|')
    if mirror.on() then windower.send_ipc_message('vg_mirror|' .. text) end
    local p = windower.ffxi.get_player()
    if p then                     -- (always told: each follower's own mirror.follow says if it copies them)
        windower.send_ipc_message(('vg_click|%s|%d|%s'):format(p.name, mirror.on() and 1 or 0, text))
    end
end

------------------------------------------------------------------------
-- The character you play: read what its game sends, tell the others
------------------------------------------------------------------------
local door                       -- a door's talk, told only once it opens a menu (plain doors are just walked through)
local leading                    -- { npc = name, at } the NPC we're talking to (for trades / choices)

-- adds where the NPC stands (x|y|zone) so far-away alts can walk there; nothing when its position is unknown (an alt
-- that can't see the NPC then refuses, instead of running toward a made-up spot at 0,0)
local function with_spot(step, m)
    if m.x and m.y then
        step[#step + 1] = ('%.1f'):format(m.x)
        step[#step + 1] = ('%.1f'):format(m.y)
        step[#step + 1] = (windower.ffxi.get_info() or {}).zone or 0
        if m.index then step[#step + 1] = m.index end
    end
    return step
end

function mirror.outgoing(id, data, injected)
    -- my own click while a copy runs (1.16.1): the copy stops and the menu I opened is mine (never hidden)
    -- A hidden menu still open on the server would refuse it: that one is closed first (Esc) and my click sent right after.
    -- Returns true to hold my click back for that moment.
    -- (1.16.2: only a real NPC talk - 0x01A category 0 - or a trade. 0x01A is also every spell, attack and ability: in
    -- Odyssey CharB's own Haste counted as "you clicked yourself" and cancelled her copy of the Otherworldly Vortex.)
    local own = (id == 0x01A and #data >= 0x10 and u16(data, 0x0A) == 0) or id == 0x036
    if busy and not injected and own then
        own_click_at = clock()
        if #queue > 0 or expect or ev then h.log('Menu mirror: you clicked yourself: copying stopped') end
        queue, expect, expect_until, stop_at = {}, nil, -100, clock()
        local e = ev or last_ev
        ev, last_ev = nil, nil
        note('you clicked yourself (%s)', id == 0x036 and 'trade' or 'talk')
        -- (menus shown - the default: the copied menu is on the screen, the game handles it; nothing held back)
        if e and hiding() then
            windower.packets.inject_outgoing(0x05B, cancel_packet(e))
            local mine = patch(data, 0, string.rep('\0', 4))
            coroutine.schedule(function() windower.packets.inject_outgoing(id, mine) end, 1)
            return true
        end
        return
    end
    if injected or not S.mirror or busy then return end
    if (windower.ffxi.get_info() or {}).mog_house then return end       -- (everyone has their own Mog House)
    if id == 0x01A and #data >= 0x10 and u16(data, 0x0A) == 0 then                  -- talk
        local m = windower.ffxi.get_mob_by_id(u32(data, 0x04))
        leading, door = nil, nil
        if m and m.is_npc and m.spawn_type ~= 16 and (m.name or '') ~= '' then
            leading = { npc = m.name, at = clock() }
            local step = with_spot({ 'talk', m.name }, m)
            if m.spawn_type == 34 then door = step else send(step) end
        end
        return
    end
    if door and (id == 0x05B or id == 0x05C) then send(door) door = nil end
    if not leading or clock() - leading.at > 120 then return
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
-- Returns true to hide the window from this game: only the one our own copied talk / trade opened.
-- (0x03E buy / sell window, 0x04C auction counter: nothing to copy there, and it would block the alt's screen)
function mirror.incoming(id, data)
    if id == 0x052 then
        if busy or last_ev then note('the server released the menu (0x052, type %d)', data:byte(0x04 + 1) or -1) end
        released_at = clock()
        return
    end
    if id == 0x00A then released_at, last_ev = clock(), nil return end  -- (zoned: no menu is open any more)
    if not busy or clock() > expect_until or own_click_at > last_step_at then return end
    local new
    if id == 0x034 and #data >= 0x30 then
        new = { npc = u32(data, 0x04), index = u16(data, 0x28), zone = u16(data, 0x2A), menu = u16(data, 0x2C) }
    elseif (id == 0x032 or id == 0x033) and #data >= 0x10 then
        new = { npc = u32(data, 0x04), index = u16(data, 0x08), zone = u16(data, 0x0A), menu = u16(data, 0x0C) }
    elseif id == 0x03C then
        shop = { at = clock() }
        return hiding() or nil
    elseif id == 0x03E or id == 0x04C then return hiding() or nil end
    if new and new.npc == expect then
        local m = windower.ffxi.get_mob_by_id(new.npc)
        new.name = m and m.name
        ev = new
        last_ev = { id = id, raw = data, npc = new.npc, index = new.index, zone = new.zone, menu = new.menu, name = new.name }
        note('%s opened menu %d (%s)', new.name or '?', new.menu or -1, hiding() and 'hidden' or 'shown')
        return hiding() or nil
    end
end

local STEP = { [0x01A] = 'talk', [0x05B] = 'choice', [0x05C] = 'warp choice', [0x036] = 'trade', [0x083] = 'buy' }
local function inject(id, data)
    data = patch(data, 0, string.rep('\0', 4))                     -- (the game fills in the header)
    last_step_at = clock()
    if id == 0x05B and #data >= 0x14 then
        note('sent %s: option %d, menu %d%s', STEP[id], u16(data, 0x08), u16(data, 0x12), data:byte(0x0E + 1) == 1 and ' (more to come)' or '')
    else
        note('sent %s', STEP[id] or ('0x%03X'):format(id))
    end
    windower.packets.inject_outgoing(id, data)
end


-- our hidden menu is still open on the server: close it (what Esc sends), or this character can't act any more
local function close_menu()
    local e = ev
    ev = nil
    if not e then return end
    inject(0x05B, cancel_packet(e))
end

-- After a copy (1.16.1): the server must have finished the menu (0x052 since our last step). If not, Esc (twice at most),
-- then the menu is shown on this screen to close by hand. Sleeps: runs in the worker, outside pcall.
local SETTLE = 3
local function settle()
    local e = last_ev
    if not e or last_step_at < 0 then last_ev = nil return end
    local function wait()
        local t = clock()
        while released_at < last_step_at and clock() - t < SETTLE do coroutine.sleep(0.25) end
        return released_at >= last_step_at
    end
    for _ = 1, 2 do
        if wait() then last_ev = nil return end
        if last_ev ~= e then return end                          -- (zoned, or a new copy took over)
        inject(0x05B, cancel_packet(e))
    end
    if wait() or last_ev ~= e then last_ev = nil return end
    last_ev = nil
    expect, expect_until = nil, -100
    note('no release after 2 Esc')
    if not hiding() then      -- (it was on the screen all along)
        h.log(("Menu mirror: %s's menu didn't close by itself: press Escape on this character"):format(e.name or 'the NPC'))
        return
    end
    if windower.packets.inject_incoming and e.raw then pcall(windower.packets.inject_incoming, e.id, e.raw) end
    h.log(("Menu mirror: %s's menu was still open on the server (that locks this character): it's on screen now, press Escape to close it")
        :format(e.name or 'the NPC'))
end

-- //vg mirror unlock: close the last menu hidden here (and stop copying)
local function unlock()
    queue, stop_at = {}, clock()
    local e = ev or last_ev
    ev = nil
    if not e then h.log('Menu mirror: no hidden menu known here. Still stuck? Click any NPC and press Escape.') return end
    inject(0x05B, cancel_packet(e))
    h.log(("Menu mirror: closed %s's menu"):format(e.name or 'the NPC'))
end

local function why(text)
    h.log('Menu mirror: ' .. text)
    queue = {}
    close_menu()
end

local function idle_ok()
    local p = windower.ffxi.get_player()
    -- (1.16.4: the copied menu on the screen makes the status "event" (4): that is our own copy going on, not a stop)
    return p and (p.status == 0 or (p.status == 4 and busy and not hiding())) or false
end
local target_index                -- the index of the NPC this session talks to (the leader's)

-- one step; returns false to stop the rest of this session, and 'menu' when the worker should wait for the NPC's
-- menu / shop to open. Never sleeps (it runs inside pcall: Windower's Lua can't yield there - CLAUDE.md).
local function run(step)
    local kind, npc = step[1], step[2]
    if kind == 'close' then close_menu() return true end           -- (a step it doesn't copy: its menu is closed)
    if not idle_ok() then why('not idle (fighting, resting or dead): stopped') return false end
    if kind == 'talk' then target_index = tonumber(step[6]) elseif kind == 'trade' then target_index = tonumber(step[7]) end
    local m = npc_named(npc, target_index)
    if not m then why(('%s is not within 6\': stopped'):format(npc)) return false end
    if kind == 'talk' then
        close_menu()
        shop, expect, expect_until = nil, m.id, clock() + 5
        local data = le32(0) .. le32(m.id) .. le16(m.index) .. le16(0) .. le16(0) .. le16(0) .. string.rep('\0', 12)
        inject(0x01A, data)
        return true, 'menu'
    elseif kind == 'opt' or kind == 'warp' then
        local menu, raw = tonumber(step[3]), unhex(step[4] or '')
        if not ev then why(('%s did not open a menu here: stopped'):format(npc)) return false end
        if ev.menu ~= menu then why(('%s showed a different menu here (%d, yours %d): stopped, click it on this character yourself'):format(npc, ev.menu, menu)) return false end
        if kind == 'opt' then
            raw = patch(raw, 0x04, le32(ev.npc)); raw = patch(raw, 0x0C, le16(ev.index))
            inject(0x05B, raw)
            -- (that choice closed the menu; the NPC may open another one right after it)
            if raw:byte(0x0E + 1) == 0 then ev, expect, expect_until = nil, m.id, clock() + 5 end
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
        close_menu()
        shop, expect, expect_until = nil, m.id, clock() + 5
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
    if not mirror.active() then return 'fail', 'turned off: stopped' end
    -- Vanguard's own stop controls: //vg off (or Vanguard switched off while walking), the leader's / app's Hold
    if (stop_at and stop_at >= started) or (was_enabled and S.enabled == false) then return 'fail', 'Vanguard is off: stopped' end
    if not idle_ok() then return 'fail', 'not idle (fighting, resting or dead): stopped' end
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or not me.x then return 'fail', "can't find my own position: stopped" end
    -- changed zone since the leader's message (e.g. ran over a zone line): a same-named NPC here is not the one
    local seen, here = seen_at(step), (windower.ffxi.get_info() or {}).zone
    if seen and seen.zone and here and seen.zone ~= here then return 'fail', ('%s is in another zone: stopped'):format(npc) end
    local m = find_npc(npc, tonumber(step[step[1] == 'trade' and 7 or 6]))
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
    if not allowed('walk') then return 'fail', ("%s is not within %d' (walking to the NPC is off): stopped"):format(npc, WALK_START) end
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
        local step
        -- a choice waits for the menu it belongs to (the NPC's next menu can take a moment), at most 3 s
        local q = queue[1]
        if not (q and (q[1] == 'opt' or q[1] == 'warp' or q[1] == 'close') and not ev and clock() < expect_until and clock() - last < 3) then
            step = table.remove(queue, 1)
        end
        if mirror.in_menu() and state then state.busy_until = math.max(state.busy_until or 0, clock() + 0.5) end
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
            -- (with a menu open: as long as the leader may take to choose, then it's closed - also when he turned it off)
            local off = not mirror.active() or (stop_at and stop_at >= last)
            -- the leader warped / zoned away while our copy of the menu is open: nothing more will come (1.16.1)
            local lead = S.leader ~= '' and windower.ffxi.get_mob_by_name(S.leader)
            local gone = ev and S.leader ~= '' and (not lead or (lead.distance and math.sqrt(lead.distance) > 40))
            if off or clock() - last > (ev and (gone and 5 or 60) or 20) then break end
            coroutine.sleep(0.25)
        end
    end
    close_menu()
    settle()
    busy, shop, expect_until = false, nil, -100
end

-- vg_mirror|step...            from a character with the mirror on, to everyone with it on
-- vg_click|who|mirror on|step...   every click, for the characters following who (1.14.0)
function mirror.on_ipc(msg)
    local body
    if msg:sub(1, 9) == 'vg_click|' then
        local who, full, rest = msg:match('^vg_click|([^|]+)|(%d)|(.+)$')
        if not who or not mirror.following(who) or (full == '1' and mirror.on()) then return end    -- (that one came as vg_mirror)
        body = rest
        -- fighting, resting, dead: nothing to copy, and no chat line for every click
        if not idle_ok() then return end
    elseif mirror.on() then body = msg:sub(11)
    else return end
    local step = {}
    for part in body:gmatch('[^|]+') do step[#step + 1] = part end
    if #step < 2 then return end
    -- only the kinds of click ticked for this character (1.15.0); a talk or trade starts a new group of steps, and
    -- the menu choices after it go with it
    local kind = step[1]
    if kind == 'talk' then skipping = not allowed(warp_npc(step[2]) and 'warps' or 'menus')
    elseif kind == 'trade' then skipping = not allowed('trades') end
    if skipping then return end
    if (kind == 'warp' and not allowed('warps')) or (kind == 'buy' and not allowed('buys')) then
        skipping = true
        step = { 'close', step[2] }                  -- (its copy of the menu is open: closed instead of left open)
    end
    queue[#queue + 1] = step
    if #queue > 30 then table.remove(queue, 1) end
    -- (busy at once: two messages in the same frame used to start two workers, and the second took the menu choice
    -- while the first was still walking / waiting for the menu)
    if not busy then busy = true coroutine.schedule(worker, 0) end
end

local LABEL = { menus = 'NPC menus', warps = 'warps (Home Points, Survival Guides, Waypoints...)', trades = 'trades',
    buys = 'shop buys', walk = 'walking to the NPC' }
local function kinds_text()
    local on = {}
    for _, k in ipairs(KINDS) do if allowed(k) then on[#on + 1] = LABEL[k] end end
    return #on > 0 and table.concat(on, ', ') or 'nothing'
end

function mirror.command(args)
    local a = (args[1] or ''):lower()
    local b = (args[2] or ''):lower()
    if a == 'unlock' then
        unlock()
    elseif a == 'hide' then
        if b == 'on' or b == 'off' then S.mirror.hide = (b == 'on') h.save() end
        h.log(S.mirror.hide and "Copied menus: hidden on the followers' screens (if one sticks: //vg mirror unlock)"
            or "Copied menus: shown on the followers' screens (one that sticks: press Escape)")
    elseif LABEL[a] then
        if b == 'on' or b == 'off' then S.mirror[a] = (b == 'on') h.save() end
        h.log(('Copying %s: %s. Copied now: %s'):format(LABEL[a], S.mirror[a] and 'ON' or 'OFF', kinds_text()))
    elseif a == 'follow' then
        if b == 'on' or b == 'off' then S.mirror.follow = (b == 'on') h.save() end
        h.log(S.mirror.follow ~= false and ("Following copies the leader's clicks: " .. kinds_text())
            or "Following doesn't copy the leader's clicks")
    elseif a == 'on' or a == 'off' then
        S.mirror.on = (a == 'on')
        h.save()
        h.log(('Menu mirror %s: %s'):format(a:upper(), a == 'on'
            and ('clicks made on this character are copied by the others with it on (and it copies theirs): ' .. kinds_text())
            or 'nothing is copied'))
    else
        h.log(('Menu mirror is %s, following copies the leader %s. Copied: %s'):format(mirror.on() and 'ON' or 'OFF',
            S.mirror.follow ~= false and 'ON' or 'OFF', kinds_text()))
        h.log('  //vg mirror menus|warps|trades|buys|walk on|off   (follow on|off, on|off, hide on|off, unlock)')
    end
end

function mirror.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
    S.mirror = S.mirror or { on = false }
    -- 1.15.0: the switches for what is copied. Someone who had the mirror switch on kept copying trades and buys.
    if tonumber(S.mirror.kinds) ~= 1 then
        for _, k in ipairs({ 'menus', 'warps', 'walk' }) do if S.mirror[k] == nil then S.mirror[k] = true end end
        local old = S.mirror.on == true
        S.mirror.trades, S.mirror.buys = old, old
        S.mirror.kinds = 1                         -- (saved with the next change; doing it again gives the same)
    end
    for _, k in ipairs(KINDS) do if type(S.mirror[k]) ~= 'boolean' then S.mirror[k] = (S.mirror[k] == 'true') end end
    if type(S.mirror.hide) ~= 'boolean' then S.mirror.hide = (S.mirror.hide == 'true') end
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
