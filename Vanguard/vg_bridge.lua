--[[
Vanguard bridge: talks to the Vanguard Control desktop app over local UDP.

  addon -> app : JSON status snapshots every settings.bridge.interval seconds,
                 plus {"type":"log"} lines.
  app -> addon : plain text "cmd <vg command>", e.g. "cmd follow on";
                 "plan <seq> ..." team planner assignments (vg_plan.lua; only from the app's own port).

Only 127.0.0.1 is used by default; nothing leaves your PC.
]]

local util = require('vg_util')
local res = require('resources')

local ok_socket, socket = pcall(require, 'socket')

local bridge = { udp = nil, last_send = 0, queue = {} }

local function now() return os.clock() end

function bridge.start(settings)
    if not ok_socket or not settings.bridge.enabled then return end
    local udp = socket.udp()
    udp:settimeout(0)
    udp:setsockname('127.0.0.1', 0)
    bridge.udp = udp
    bridge.host, bridge.port = settings.bridge.host, settings.bridge.port
end

function bridge.stop()
    if bridge.udp then bridge.udp:close() bridge.udp = nil end
end

-- Messages bigger than one UDP packet here (8 KB; a main Scholar's profile is ~14 KB) go in parts:
-- "vgpart <id> <i>/<n> <text>", put back together by Vanguard Control.
local PART = 8000                -- + a short header: stays under 8192
function bridge.pack(text)
    if #text <= PART then return { text } end
    bridge.msgid = (bridge.msgid or 0) % 100000 + 1
    local n = math.ceil(#text / PART)
    local out = {}
    for i = 1, n do
        out[i] = ('vgpart %d %d/%d '):format(bridge.msgid, i, n) .. text:sub((i - 1) * PART + 1, i * PART)
    end
    return out
end

local function send(tbl)
    if not bridge.udp then return end
    for _, msg in ipairs(bridge.pack(util.json(tbl))) do
        bridge.udp:sendto(msg, bridge.host, bridge.port)
    end
end

function bridge.send(tbl) send(tbl) end

function bridge.log(text)
    local p = windower.ffxi.get_player()
    send({ type = 'log', name = p and p.name or '?', text = text })
end

-- Enemy watch (series 3 round 4): the battle target and how the team's enfeebles stand on it - landed, resisted,
-- being cast (shared between characters, vg_share), or not tried yet - plus its last TP move.
function bridge.foe(settings, state)
    local bt = windower.ffxi.get_mob_by_target('bt')
    if not bt or (bt.hpp or 0) <= 0 then return nil end
    local rec = state and state.debuffs and state.debuffs[bt.id] or {}
    local effects, seen = {}, {}
    local function add(name, r)
        if seen[name] then return end
        seen[name] = true
        local st = 'wanted'
        if r then
            if r.landed then st = 'landed'
            elseif r.other_until and os.clock() < r.other_until then st = 'casting'
            elseif r.resisted or (r.tries or 0) > 0 then st = 'resisted' end
        end
        effects[#effects + 1] = { n = name, s = st }
    end
    for _, name in ipairs(settings.modules.debuff and util.split(settings.debuff.list, ',') or {}) do add(name, rec[name]) end
    for name, r in pairs(rec) do if type(r) == 'table' then add(name, r) end end
    return { id = bt.id, name = bt.name, hpp = bt.hpp, d = math.floor(util.dist(bt) + 0.5), effects = effects,
             move = require('vg_triggers').last_move(6),
             -- the last buff it gained (1.2.0, util.MOB_BUFF_MOVES): shown for a minute; nil = none seen
             buff = state and state.mob_buff and state.mob_buff.id == bt.id and os.clock() - state.mob_buff.at < 60
                    and state.mob_buff.name or nil }
end

-- Cooldowns (series 3 round 7): every job ability this character has, with the seconds until it's ready (0 = ready)
-- and where it's aimed (bt = the enemy, me = itself or the party), for the app's Cooldowns box. Click bars in paid
-- multibox suites (ISBoxer) show cooldowns per window; this shows the whole team on one screen.
function bridge.cooldowns()
    local ab = windower.ffxi.get_abilities() or {}
    local rc = windower.ffxi.get_ability_recasts() or {}
    local out, seen = {}, {}
    local player = windower.ffxi.get_player()
    -- Stratagems share one timer but have charges: ready while a charge is left
    local ok, charges = pcall(function() return player and require('vg_strat').charges(player) end)
    charges = ok and tonumber(charges) or nil
    for _, id in pairs(ab.job_abilities or {}) do
        local ja = res.job_abilities[id]
        if ja and ja.en and ja.type ~= 'Monster' and not seen[ja.en] then
            seen[ja.en] = true
            local left = ja.recast_id and rc[ja.recast_id] or 0
            if ja.recast_id == 231 and charges and charges > 0 then left = 0 end
            out[#out + 1] = { n = ja.en, s = math.floor((left or 0) + 0.5), t = util.targets(ja, 'Enemy') and 'bt' or 'me',
                                 sp = (ja.recast_id == 0 or ja.recast_id == 254) or nil }   -- SP abilities (1-hour)
        end
    end
    table.sort(out, function(a, b) return a.n < b.n end)
    return out
end

-- Farming for the app: what it's doing, the run's numbers, the route being recorded and (while the Farming tab is
-- open, or while farming) the radar.
function bridge.farm(settings, state)
    if not state then return nil end
    local f = require('vg_farm')
    local on = settings.modules.farm
    local out = {}
    if on then out.status = settings.enabled and (state.farm_status or 'starting') or (state.farm_run and state.farm_run.paused and 'paused') or 'stopped'
    elseif state.farm_status and state.farm_status:find('^stopped: ') then out.status = state.farm_status end
    if state.recording then out.rec = #(state.recording_pts or {}) end
    if on then out.run = f.run_stats() end
    if on or (state.radar_until and os.clock() < state.radar_until) then
        local ok, radar = pcall(f.radar)
        if ok then out.radar = radar end
    end
    return next(out) and out or nil
end

-- Members the game just said it can't see (1.3.0, CurePlease audit 3.1; Vanguard.lua cant_see): names, for the
-- app's "can't see X". nil when there are none.
function bridge.unseen(state)
    local out = {}
    for _, u in pairs(state and state.unseen or {}) do
        if os.clock() < u.untl then out[#out + 1] = u.name end
    end
    table.sort(out)
    return #out > 0 and out or nil
end

-- Game chat for Vanguard Control's Game chat tab (1.3.0, CurePlease audit 3.3 / F80). Read only: the lines the game
-- shows are copied, nothing is ever typed into the game. Only while the app is there: it says "vgapp" every 2 s from
-- its own port (bridge.app_seen); without it no line is even kept. A small rolling buffer (CHAT_KEEP lines) is sent in
-- "chat" messages with the lines the app hasn't had yet; sid tells the app this load from the last one (ids restart).
bridge.CHAT_KEEP, bridge.APP_TIMEOUT, bridge.CHAT_EVERY = 40, 6, 0.3
bridge.chat = { lines = {}, seq = 0, sent = 0, at = 0, sid = tostring(os.time()) .. '-' .. math.random(1000, 9999) }

function bridge.app_connected()
    return bridge.app_seen ~= nil and now() - bridge.app_seen < bridge.APP_TIMEOUT
end

-- The game's text without its colour / auto-translate codes and with plain ASCII only (the rest is Shift-JIS).
function bridge.clean(text)
    text = tostring(text or '')
    text = text:gsub('\239\039', '{'):gsub('\239%(', '}')        -- auto-translate brackets (0xEF 0x27 / 0x28; '(' escaped in the pattern)
    text = text:gsub('[\030\031\127].', '')                        -- colour codes: 0x1E / 0x1F / 0x7F + one byte
    text = text:gsub('[%c\128-\255]', ' '):gsub('%s+', ' ')
    text = text:match('^%s*(.-)%s*$') or ''
    if #text > 300 then text = text:sub(1, 300) end
    return text
end

function bridge.on_text(text, mode)
    if not bridge.app_connected() then return end
    local t = bridge.clean(text)
    if t == '' then return end
    local c = bridge.chat
    c.seq = c.seq + 1
    c.lines[#c.lines + 1] = { i = c.seq, m = tonumber(mode) or 0, t = t }
    while #c.lines > bridge.CHAT_KEEP do table.remove(c.lines, 1) end
end

-- The lines the app hasn't had (sent from poll, at most every CHAT_EVERY s).
function bridge.flush_chat(force)
    local c = bridge.chat
    if c.seq <= c.sent or not bridge.app_connected() then return end
    if not force and now() - c.at < bridge.CHAT_EVERY then return end
    local out = {}
    for _, l in ipairs(c.lines) do if l.i > c.sent then out[#out + 1] = l end end
    c.sent, c.at = c.seq, now()
    local p = windower.ffxi.get_player()
    if #out > 0 then send({ type = 'chat', name = p and p.name or '?', sid = c.sid, lines = out }) end
end

-- The party and alliance as the game shows them (1.11.0, his ask 2026-12-28: "for curing i like the cure please look
-- better ... i do like the idea of it though for alliance"): the app's Healing tab draws Party 1 / 2 / 3 like that,
-- with a box per member to cure them or not. { {p = party 1-3, n = name, h = HP %, m = MP %, r = in cure range} }
local SLOTS = { 'p0', 'p1', 'p2', 'p3', 'p4', 'p5', 'a10', 'a11', 'a12', 'a13', 'a14', 'a15', 'a20', 'a21', 'a22', 'a23', 'a24', 'a25' }
function bridge.alliance()
    local pt = windower.ffxi.get_party()
    if not pt then return nil end
    local out = {}
    for i, k in ipairs(SLOTS) do
        local m = pt[k]
        if m and m.name then
            local mob = m.mob
            out[#out + 1] = { p = math.floor((i - 1) / 6) + 1, n = m.name, h = m.hpp or 0, m = m.mpp or 0,
                              r = (mob and (mob.distance or 9999) <= 21 * 21) and true or false }
        end
    end
    return #out > 1 and out or nil
end

local function snapshot(settings, state)
    local p = windower.ffxi.get_player()
    if not p then return nil end
    local info = windower.ffxi.get_info()
    local t = windower.ffxi.get_mob_by_target('t')
    return {
        type = 'state',
        name = p.name,
        job = (p.main_job or '?') .. (p.main_job_level or '') .. '/' .. (p.sub_job or '-') .. (p.sub_job_level or ''),
        hpp = p.vitals.hpp, mpp = p.vitals.mpp, tp = p.vitals.tp,
        hp = p.vitals.hp, mp = p.vitals.mp,
        status = ({[0] = 'Idle', [1] = 'Engaged', [2] = 'Dead', [3] = 'Dead', [33] = 'Resting'})[p.status] or tostring(p.status),
        zone = info and res.zones[info.zone] and res.zones[info.zone].en or '?',
        target = t and t.name or '',
        target_hpp = t and t.hpp or 0,
        enabled = settings.enabled,
        leader = settings.leader,
        modules = settings.modules,
        version = _addon.version,
        autostart = settings.autostart,
        stats = require('vg_stats').get(),
        buffs = util.buff_list(p.buffs),
        foe = bridge.foe(settings, state),
        cd = bridge.cooldowns(),
        hold = state and state.hold or false,
        camp = state and state.camp ~= nil or false,
        retreat = state and state.retreat or false,
        away = state and state.away or false,
        defense = state and state.defense or 'off',
        strat = state and state.strat_now or nil,
        farm = bridge.farm(settings, state),
        sortie = require('vg_sortie').snap(),
        -- team planner (Control 2.0.0): only while the app's planner sends plans (vg_plan.snap)
        plan = require('vg_plan').snap(p),
        unseen = bridge.unseen(state),
        why = state and state.why or nil,          -- why it isn't acting right now (1.4.0, waiting())
        did = state and state.did and state.did.t or nil,                          -- the last thing it did (1.11.0)
        did_ago = state and state.did and math.floor(now() - state.did.at) or nil,
        alliance = bridge.alliance(),               -- Party 1 / 2 / 3 with HP (1.11.0, the Healing tab's grid)
        scan = require('vg_scan').snap(),          -- the NM tracked in widescan, from any character (1.5.0)
    }
end

function bridge.poll(settings, state)
    if not bridge.udp then return end
    -- Incoming commands
    for _ = 1, 10 do
        -- (receivefrom also says who sent it; a socket without it: no sender known, so no plan lines are taken)
        local data, ip, port
        if bridge.udp.receivefrom then data, ip, port = bridge.udp:receivefrom() else data = bridge.udp:receive() end
        if not data then break end
        bridge.on_message(data, ip, port)
    end
    -- Outgoing status
    if now() - bridge.last_send >= settings.bridge.interval then
        bridge.last_send = now()
        local snap = snapshot(settings, state)
        if snap then send(snap) end
    end
    bridge.flush_chat()
end

-- One message from the app. ip / port: who sent it (the team planner's lines are only taken from the app's own port).
function bridge.on_message(data, ip, port)
    do
        if require('vg_plan').on_message(data, ip, port) then return end
        -- the app is there (its keep-alive, every 2 s; only from the app's own port): the chat buffer runs
        if data == 'vgapp' then
            if ip == nil or (ip == '127.0.0.1' and tonumber(port) == tonumber(bridge.port)) then bridge.app_seen = now() end
            return
        end
        local cmd = data:match('^cmd (.+)$')
        if cmd then windower.send_command('vg ' .. cmd) end
        local n, total, part = data:match('^cfg (%d+)/(%d+) (.*)$')
        if n then
            n, total = tonumber(n), tonumber(total)
            if n == 1 then bridge.parts = {} end
            bridge.parts = bridge.parts or {}
            bridge.parts[n] = part
            if n == total and #bridge.parts == total and bridge.on_cfg then
                local json = table.concat(bridge.parts)
                bridge.parts = nil
                bridge.on_cfg(json)
            end
        end
    end
end

return bridge
