--[[
Vanguard: NMs from widescan (1.5.0; his request 2026-11-29: "Tracking NMs in Sortie by widescan"). Read only - nothing
is sent: you open widescan yourself, as usual.

  - The widescan list (incoming 0x0F4) is read: every monster on the watch list (scan.watch, comma names; empty = the
    Sortie bosses and Naakuals) that shows up is told to the others (IPC "vg_scan") and said once in chat.
  - When you TRACK a mob in widescan (incoming 0x0F5, its real position every few seconds), every character knows where
    it is: the chat says its direction and distance from you once, the app shows it (snapshot "scan"), and
    //vg scan says it again. A track older than 60 s is forgotten.
]]

local scan = {}
local S, state, h
local seen = {}          -- [index] = { name, level, at } from the widescan list
local track              -- { name, x, y, level, at, from } the latest track
local tracks = {}        -- [name] = the same, every NM tracked this zone (the Sortie overlay)
local announced = {}     -- [name] = true: said in chat once this zone
local sent_at = {}       -- [name] = clock: last IPC for it (at most every IPC_GAP s)
local IPC_GAP = 2

local function clock() return os.clock() end
-- the Sortie sector bosses (vg_sortie's list) and any Naakual: the default watch list
local SORTIE_NMS = { 'Ghatjot', 'Leshonn', 'Skomora', 'Degei', 'Dhartok', 'Gartell', 'Triboulex', 'Aita', 'Naakual' }

local function watched(name)
    if not name or name == '' then return false end
    local list = type(S.scan.watch) == 'string' and S.scan.watch or ''
    local lname = name:lower()
    if list:find('%S') then
        for item in list:gmatch('[^,]+') do
            local w = item:gsub('^%s+', ''):gsub('%s+$', ''):lower()
            if w ~= '' and lname:find(w, 1, true) then return true end
        end
        return false
    end
    for _, w in ipairs(SORTIE_NMS) do if lname:find(w:lower(), 1, true) then return true end end
    return false
end

local DIRS = { 'east', 'north-east', 'north', 'north-west', 'west', 'south-west', 'south', 'south-east' }
function scan.where(t)
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or not me.x or not t then return nil end
    local dx, dy = t.x - me.x, t.y - me.y
    local d = math.sqrt(dx * dx + dy * dy)
    local a = (math.atan2 or math.atan)(dy, dx)        -- (LuaJIT: atan2; Lua 5.4+: atan(y, x))
    local i = math.floor(((a / (2 * math.pi)) * 8 + 0.5)) % 8 + 1
    return math.floor(d + 0.5), DIRS[i]
end

-- Chat lines only with scan.say on (1.5.3; his report 2026-11-30: "i was getting spammed with a message because of
-- vanguard, it started when i zoned down a floor"). The SortiePlus addon he loads tracks the roaming NMs in widescan
-- one after another by itself; each switch was said in chat - on every character, through IPC. Now quiet by default
-- (the overlay and the app show it), and each NM at most once a zone even with scan.say on. //vg scan always answers.
local function say(t, force)
    if not force then
        if not S.scan.say or announced[t.name] then return end
        announced[t.name] = true
    end
    local d, dir = scan.where(t)
    if d then h.log(('Widescan: %s%s is %d\' %s of me'):format(t.name, t.level and t.level > 0 and (' (lv ' .. t.level .. ')') or '', d, dir)) end
end

function scan.incoming(id, data)
    if id == 0x0F4 and #data >= 0x1C then
        local index, level = data:unpack('H', 0x04 + 1), data:byte(0x06 + 1)
        local name = data:sub(0x0C + 1, 0x0C + 16):gsub('%z.*$', '')
        if name == '' then
            local m = windower.ffxi.get_mob_by_index(index)
            name = m and m.name or ''
        end
        seen[index] = { name = name, level = level, at = clock() }
        if watched(name) and S.scan.say and not announced['list:' .. name] then
            announced['list:' .. name] = true
            h.log(('Widescan: %s is in the zone (lv %d) - track it in widescan and everyone sees where'):format(name, level))
        end
    elseif id == 0x0F5 and #data >= 0x18 then
        local x, y = data:unpack('f', 0x04 + 1), data:unpack('f', 0x0C + 1)
        local level, index = data:byte(0x10 + 1), data:unpack('H', 0x12 + 1)
        local status = data:unpack('I', 0x14 + 1)
        if index == 0 or status == 0 and x == 0 and y == 0 then return end
        local s = seen[index]
        local m = windower.ffxi.get_mob_by_index(index)
        local name = (s and s.name ~= '' and s.name) or (m and m.name) or ('mob ' .. index)
        track = { name = name, x = x, y = y, level = level, at = clock(), from = 'me' }
        tracks[name] = track
        if clock() - (sent_at[name] or -100) >= IPC_GAP then
            sent_at[name] = clock()
            local me = windower.ffxi.get_player()
            windower.send_ipc_message(('vg_scan %s %.1f %.1f %d %s'):format(me and me.name or '?', x, y, level, name))
        end
        say(track)
    end
end

function scan.on_ipc(msg)
    local from, x, y, level, name = msg:match('^vg_scan (%S+) (%-?[%d%.]+) (%-?[%d%.]+) (%d+) (.+)$')
    if not from then return end
    track = { name = name, x = tonumber(x), y = tonumber(y), level = tonumber(level), at = clock(), from = from }
    tracks[name] = track
    say(track)
end

-- names seen in the widescan list this zone (the Sortie overlay's "in widescan")
function scan.listed()
    local out = {}
    for _, e in pairs(seen) do if e.name and e.name ~= '' then out[e.name] = true end end
    return out
end
function scan.on_zone() seen, track, tracks, announced, sent_at = {}, nil, {}, {}, {} end

-- every NM tracked (by anyone) in the last 60 s: [name] = { dist, dir, level, from, age }
function scan.tracks()
    local out = {}
    for name, t in pairs(tracks) do
        if clock() - t.at <= 60 then
            local d, dir = scan.where(t)
            out[name] = { dist = d, dir = dir, level = t.level, from = t.from, age = math.floor(clock() - t.at) }
        end
    end
    return out
end

-- what the app shows (nil when nothing is tracked)
function scan.snap()
    if not track or clock() - track.at > 60 then return nil end
    local d, dir = scan.where(track)
    return { name = track.name, level = track.level, dist = d, dir = dir, from = track.from, age = math.floor(clock() - track.at) }
end

function scan.command(args)
    local a = (args[1] or ''):lower()
    if a == 'watch' then
        S.scan.watch = table.concat(args, ' ', 2)
        h.save()
        h.log(('Widescan watch list: %s'):format(S.scan.watch ~= '' and S.scan.watch or 'the Sortie bosses and Naakuals'))
        return
    end
    local t = scan.snap()
    if t then say(track, true) else h.log('Widescan: nothing tracked. Open widescan and Track a monster; the others see it too.') end
end

function scan.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
    S.scan = S.scan or { watch = '', say = false }
end

return scan
