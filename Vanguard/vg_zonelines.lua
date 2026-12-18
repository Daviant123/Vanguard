--[[
Vanguard: zone exits (1.7.7, his report 2026-12-12: "verin walked into another zone" - farming in Palborough Mines, a
stuck detour ran her through the Waughroon Shrine exit and the run ended there).

  knowing    exits known in advance (vg_zonedata, about 80 zones) plus every exit a character has run through: the
             last spot seen before the zone changed while running is remembered for that zone (data/zonelines_<Name>.lua,
             everyone's files read at load, like vg_paths).
  keeping away  a walk (or a stuck detour) that would take the character within KEEP yalms of a known exit, heading
             towards it, slides past it instead; straight at it, it stops (the mob or point is given up by farming as
             unreachable, like a wall). Since Phase 1 (2026-12-13) every walk, not only farming: following, assisting,
             closing in too - except when the walk's own goal (the leader, his trail, the push through the line after
             him) is at that exit or just past it, so following him through a zone line still works. Farming walks
             never get that exception. Exits with a height (vg_zonedata 6th value) only count on that floor.
  walking back  farming and it still ran through an exit: it turns round and runs back through (the exit back, when
             known, else the way it came - the game puts you just inside, facing away from it), up to 6 s, and farming
             starts again in the old zone. Not after a warp, a KO or a deliberate zone (only a run while farming).
Only reads positions and steers the walk; sends nothing to the game.
]]

local zl = {}
local res = require('resources')
local S, state, h

local function clock() return os.clock() end
local function zone() local i = windower.ffxi.get_info() return i and i.zone or 0 end

zl.KEEP, zl.MERGE, zl.BACK_SECS, zl.FLOOR = 7, 4, 6, 8

local known = {}             -- [zone] = { { x, y, to, dx, dy, z }, ... }   (data + learned, everyone's)
local mine = {}              -- [zone] = { { x, y, to }, ... }           (learned by this character)
local loaded_for = nil
local last = nil             -- the last spot seen: { zone, x, y, t, running, farming }
local back = nil             -- walking back: { zone, to, start, untill }

function zl.dir() return (windower.addon_path or '') .. 'data/' end
local function file_for(name) return zl.dir() .. 'zonelines_' .. name .. '.lua' end

local function read_file(path)
    local f = io.open(path, 'r')
    if not f then return nil end
    local text = f:read('*a')
    f:close()
    local chunk = (loadstring or load)(text)
    if not chunk then return nil end
    if setfenv then setfenv(chunk, {}) end
    local ok, t = pcall(chunk)
    return ok and type(t) == 'table' and t or nil
end

local function add(into, z, e)
    into[z] = into[z] or {}
    for _, o in ipairs(into[z]) do
        if math.sqrt((o[1] - e[1]) ^ 2 + (o[2] - e[2]) ^ 2) < zl.MERGE then return false end
    end
    into[z][#into[z] + 1] = e
    return true
end

function zl.load(name)
    if not name or loaded_for == name .. '|' .. zl.dir() then return end
    loaded_for = name .. '|' .. zl.dir()
    zl.who = name
    known, mine = {}, {}
    local ok, data = pcall(require, 'vg_zonedata')
    for z, l in pairs(ok and type(data) == 'table' and data or {}) do
        for _, e in ipairs(l) do add(known, z, { e[1], e[2], e[3], e[4], e[5], e[6] }) end
    end
    for z, l in pairs(read_file(file_for(name)) or {}) do
        for _, e in ipairs(l) do add(mine, tonumber(z), { e[1], e[2], e[3] }) add(known, tonumber(z), { e[1], e[2], e[3] }) end
    end
    local list = windower.get_dir and windower.get_dir(zl.dir()) or {}
    for _, fname in ipairs(list) do
        local who = tostring(fname):match('^zonelines_(.+)%.lua$')
        if who and who ~= name then
            for z, l in pairs(read_file(zl.dir() .. fname) or {}) do
                for _, e in ipairs(l) do add(known, tonumber(z), { e[1], e[2], e[3] }) end
            end
        end
    end
end

local function save()
    if not zl.who then return end
    local out = { '-- Vanguard zone exits (vg_zonelines): where ' .. zl.who .. ' ran through one - { x, y, zone it leads to }\nreturn {' }
    for z, l in pairs(mine) do
        local parts = {}
        for _, e in ipairs(l) do parts[#parts + 1] = ('{ %.1f, %.1f, %d }'):format(e[1], e[2], e[3] or 0) end
        if #parts > 0 then out[#out + 1] = ('[%d] = { %s },'):format(z, table.concat(parts, ', ')) end
    end
    out[#out + 1] = '}\n'
    local f = io.open(file_for(zl.who), 'w')
    if f then f:write(table.concat(out, '\n')) f:close() end
end

function zl.count(z) return #(known[z or zone()] or {}) end

------------------------------------------------------------------------
-- every pass: where we are (for learning an exit run through)
------------------------------------------------------------------------
local anchor, moved_at = nil, -100           -- (1.10.0: moving by hand counts too, for walked_through)
function zl.track(me)
    if not me then return end
    local z = zone()
    if not anchor or anchor.zone ~= z or math.abs(me.x - anchor.x) + math.abs(me.y - anchor.y) > 1.5 then
        if anchor and anchor.zone == z then moved_at = clock() end
        anchor = { zone = z, x = me.x, y = me.y }
    end
    last = { zone = z, x = me.x, y = me.y, z = me.z, t = clock(), running = state.running and true or false,
             farming = (S.modules.farm and S.enabled) and true or false, moved_at = moved_at }
end

-- 1.10.0: the last zone change was a walk through a zone line (not a warp, a menu or a KO): moving (by Vanguard or by
-- hand) in the 15 s before it, and the last spot seen within 12 yalms of an exit known for that zone. Set by on_zone.
zl.WALK_NEAR, zl.WALK_SECS = 12, 15
local walked = false
function zl.walked_through() return walked end
local function near_known(l)
    for _, e in ipairs(known[l.zone] or {}) do
        if not (e[6] and l.z and math.abs(l.z - e[6]) > zl.FLOOR)
           and math.sqrt((e[1] - l.x) ^ 2 + (e[2] - l.y) ^ 2) < zl.WALK_NEAR then return true end
    end
    return false
end
local before = nil                                   -- (the last spot before the latest zone change)
function zl.last_spot_before() return before end

-- the zone changed (called before farming is stopped). True when it ran through an exit while farming.
function zl.on_zone(new_id, old_id)
    new_id, old_id = tonumber(new_id), tonumber(old_id)
    local l = last
    last = nil
    before = l
    walked = (l and old_id and l.zone == old_id and (l.running or clock() - (l.moved_at or -100) < zl.WALK_SECS)
              and near_known(l)) and true or false
    if back and new_id == back.to then
        back = nil
        h.stop_running()
        h.log('Back through the zone line')
        return false
    end
    back = nil
    if not (l and old_id and l.zone == old_id and l.running and clock() - l.t < 30) then return false end
    -- ran through an exit: remember it
    if add(mine, old_id, { l.x, l.y, new_id }) then
        add(known, old_id, { l.x, l.y, new_id })
        save()
        local z = res and res.zones and res.zones[new_id]
        h.log(('Learned a zone exit (to %s): keeping away from it when farming'):format(z and z.en or 'another zone'))
    end
    if not l.farming then return false end
    back = { zone = new_id, to = old_id, start = clock() + 4, untill = clock() + 4 + zl.BACK_SECS }
    h.log('Ran into another zone while farming: going back')
    return true
end

-- walking back through the exit just run through: true while it owns the walk
function zl.back_tick(me)
    if not back then return false end
    if zone() ~= back.zone then back = nil return false end
    if clock() < back.start then return true end          -- (loading in)
    if not me then return true end
    if clock() > back.untill then
        back = nil
        h.stop_running()
        h.log("Couldn't find the way back: staying here")
        return false
    end
    if not back.dir then
        -- the exit back, when known; else back the way it came (you arrive facing away from the line)
        local best, bd
        for _, e in ipairs(known[back.zone] or {}) do
            if e[3] == back.to then
                local d = math.sqrt((e[1] - me.x) ^ 2 + (e[2] - me.y) ^ 2)
                if d < 40 and (not bd or d < bd) then best, bd = e, d end
            end
        end
        if best then
            local tx, ty = best[1] + (best[4] or 0) * 6, best[2] + (best[5] or 0) * 6
            local dx, dy = tx - me.x, ty - me.y
            local l = math.sqrt(dx * dx + dy * dy)
            if l > 0.1 then back.dir = { dx / l, dy / l } end
        end
        if not back.dir and me.facing then back.dir = { -math.cos(me.facing), math.sin(me.facing) } end
        if not back.dir then back = nil return false end
    end
    windower.ffxi.run(back.dir[1], back.dir[2])
    state.running, state.run_dir = true, { back.dir[1], back.dir[2] }
    return true
end

function zl.going_back() return back ~= nil end

------------------------------------------------------------------------
-- keeping away (run_toward, every walk): the way to run, or nil to stand
------------------------------------------------------------------------
-- the walk's own goal is at this exit or just past it (on its far side, near it): the character is meant to go there.
-- A goal on another floor (height known for both, more than FLOOR apart) is not at it: a leader standing on the
-- level above or below must not open the exit on this one (Palborough Mines). "Just past it" is a narrow strip
-- through the line: up to 1.5 x KEEP beyond it and under KEEP to either side.
local function goal_at(e, goal)
    if not (goal and goal.x and goal.y) then return false end
    if e[6] and goal.z and math.abs(goal.z - e[6]) > zl.FLOOR then return false end
    local gx, gy = goal.x - e[1], goal.y - e[2]
    if gx * gx + gy * gy < zl.KEEP * zl.KEEP then return true end
    if e[4] == nil then return false end
    local ox, oy = e[4], e[5] or 0
    local ol = math.sqrt(ox * ox + oy * oy)
    if ol < 0.01 then return false end
    ox, oy = ox / ol, oy / ol
    local along, side = gx * ox + gy * oy, math.abs(gx * oy - gy * ox)
    return along > 0 and along < 1.5 * zl.KEEP and side < zl.KEEP
end

-- goal: where the walk is going ({ x, y }; run_toward's target). Farming keeps away from every exit; any other walk
-- not from the one its goal is at (following the leader through a zone line).
function zl.steer(me, ux, uy, goal)
    if not me then return ux, uy end
    local farming = S.modules.farm and S.enabled
    for _, e in ipairs(known[zone()] or {}) do
        local cx, cy = e[1] - me.x, e[2] - me.y
        local d = math.sqrt(cx * cx + cy * cy)
        if d < zl.KEEP and d > 0.01 and not (e[6] and me.z and math.abs(me.z - e[6]) > zl.FLOOR)
           and (farming or not goal_at(e, goal)) then
            cx, cy = cx / d, cy / d
            local into = ux * cx + uy * cy
            if into > 0 then
                -- slide past it (only the part towards it is taken out)
                ux, uy = ux - into * cx, uy - into * cy
                local l = math.sqrt(ux * ux + uy * uy)
                if l < 0.35 then return nil end
                ux, uy = ux / l, uy / l
            end
        end
    end
    return ux, uy
end

-- a spot (mob, route point) farming should leave alone: right by a known exit
function zl.near_exit(x, y, r)
    for _, e in ipairs(known[zone()] or {}) do
        if math.sqrt((e[1] - x) ^ 2 + (e[2] - y) ^ 2) < (r or zl.KEEP) then return true end
    end
    return false
end

function zl.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return zl
