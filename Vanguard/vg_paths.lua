--[[
Vanguard: learned paths (1.7.5, his question 2026-12-11: "is it possible for the pathing/route to learn on vanguard,
after the corrections are made so it isn't making the same errors and running into the same things").

  learning   every time the stuck detour (vg_safety) gets the character past something - a rock, a box, a fence - it
             remembers, for that zone: where it got stuck, which way it wanted to go, the point the detour that worked
             ended at (from there the way was clear) and the first point 3 yalms past the thing.
  using      every walk goes through run_toward; when the straight line ahead (the next 12 yalms) runs into a spot it
             got stuck at before, going the same way, it walks to the learned side point, then the point past it,
             then on - no bumping, no detour. Reached (or taking too long), that spot is left alone for 10 s.
  unlearning a learned point that still ends in a stuck counts against it; one that keeps failing is forgotten.
             Spots not used for 60 days are forgotten. //vg paths clear (this zone) | clear all, //vg paths: counts.
  sharing    each character saves its own file (data/paths_<Name>.lua - no two clients writing one file) and reads
             everyone's at load, so what one character learns the others use after their next reload.
Only reads positions and steers the walk; sends nothing to the game.
]]

local paths = {}
local S, state, h

local function clock() return os.clock() end
local function zone() local i = windower.ffxi.get_info() return i and i.zone or 0 end

paths.LOOK, paths.NEAR, paths.MERGE = 12, 2.5, 3     -- look ahead (yalms), how close the line passes, same spot
paths.MAX_PER_ZONE, paths.FORGET_DAYS, paths.SURE = 200, 60, 3

local spots = {}             -- [zone] = { { sx, sy, dx, dy, bx, by, n, used }, ... }   (mine + everyone's, merged)
local mine = {}              -- the same, only what this character learned (its own file)
local dirty, saved_at, loaded_for = false, 0, nil

function paths.dir() return (windower.addon_path or '') .. 'data/' end
local function file_for(name) return paths.dir() .. 'paths_' .. name .. '.lua' end

------------------------------------------------------------------------
-- files
------------------------------------------------------------------------
local function read_file(path)
    local f = io.open(path, 'r')
    if not f then return nil end
    local text = f:read('*a')
    f:close()
    local chunk = (loadstring or load)(text)
    if not chunk then return nil end
    if setfenv then setfenv(chunk, {}) end           -- (data only)
    local ok, t = pcall(chunk)
    return ok and type(t) == 'table' and t or nil
end

local function add(into, z, e)
    into[z] = into[z] or {}
    for _, o in ipairs(into[z]) do
        if math.sqrt((o.sx - e.sx) ^ 2 + (o.sy - e.sy) ^ 2) < paths.MERGE and o.dx * e.dx + o.dy * e.dy > 0.5 then
            if (e.n or 1) > (o.n or 1) then o.bx, o.by, o.ex, o.ey, o.n = e.bx, e.by, e.ex, e.ey, e.n end
            o.used = math.max(o.used or 0, e.used or 0)
            return o
        end
    end
    local c = { sx = e.sx, sy = e.sy, dx = e.dx, dy = e.dy, bx = e.bx, by = e.by, ex = e.ex, ey = e.ey, n = e.n or 1, used = e.used or os.time() }
    into[z][#into[z] + 1] = c
    return c
end

-- at load (and when the character changes): my own file and every other character's
function paths.load(name)
    if not name or loaded_for == name .. '|' .. paths.dir() then return end
    loaded_for = name .. '|' .. paths.dir()
    paths.who = name
    spots, mine = {}, {}
    local own = read_file(file_for(name)) or {}
    local old = os.time() - paths.FORGET_DAYS * 86400
    for z, list in pairs(own) do
        for _, e in ipairs(list) do if (e.used or 0) > old then add(mine, tonumber(z), e) add(spots, tonumber(z), e) end end
    end
    -- the others' files (Windower's own directory listing when there is one)
    local list = windower.get_dir and windower.get_dir(paths.dir()) or {}
    for _, fname in ipairs(list) do
        local who = tostring(fname):match('^paths_(.+)%.lua$')
        if who and who ~= name then
            for z, l in pairs(read_file(paths.dir() .. fname) or {}) do
                for _, e in ipairs(l) do if (e.used or 0) > old then add(spots, tonumber(z), e) end end
            end
        end
    end
end

function paths.save(force)
    if not loaded_for or not dirty then return end
    if not force and clock() - saved_at < 60 then return end
    saved_at, dirty = clock(), false
    local out = { '-- Vanguard learned paths (vg_paths): where ' .. paths.who .. ' got stuck and the way round\nreturn {' }
    for z, list in pairs(mine) do
        if #list > 0 then
            out[#out + 1] = ('[%d] = {'):format(z)
            for _, e in ipairs(list) do
                local past = e.ex and (', ex = %.1f, ey = %.1f'):format(e.ex, e.ey) or ''
                out[#out + 1] = ('  { sx = %.1f, sy = %.1f, dx = %.3f, dy = %.3f, bx = %.1f, by = %.1f%s, n = %d, used = %d },')
                    :format(e.sx, e.sy, e.dx, e.dy, e.bx, e.by, past, math.floor(e.n or 1), math.floor(e.used or 0))
            end
            out[#out + 1] = '},'
        end
    end
    out[#out + 1] = '}\n'
    local f = io.open(file_for(paths.who), 'w')
    if f then f:write(table.concat(out, '\n')) f:close() end
end

------------------------------------------------------------------------
-- learning (called by vg_safety)
------------------------------------------------------------------------
-- got past it: stuck at (sx, sy) wanting (dx, dy); the detour that worked ended at (bx, by)
function paths.learn(sx, sy, dx, dy, bx, by, ex, ey)
    if S.farm and S.farm.learn == false then return end
    if math.sqrt((bx - sx) ^ 2 + (by - sy) ^ 2) < 1 then return end
    local z = zone()
    local e = { sx = sx, sy = sy, dx = dx, dy = dy, bx = bx, by = by, ex = ex, ey = ey, n = 1, used = os.time() }
    local m = add(mine, z, e)
    local s = add(spots, z, e)
    -- the same spot again: the newest way round (it worked just now), more sure of it
    m.bx, m.by, m.ex, m.ey, m.n, m.used = bx, by, ex, ey, math.min((m.n or 1) + 1, 9), os.time()
    s.bx, s.by, s.ex, s.ey, s.n, s.used = bx, by, ex, ey, m.n, os.time()
    -- too many in one zone: the least used go
    for _, set in ipairs({ mine, spots }) do
        local l = set[z]
        if #l > paths.MAX_PER_ZONE then
            table.sort(l, function(a, b) return (a.used or 0) > (b.used or 0) end)
            for i = #l, paths.MAX_PER_ZONE + 1, -1 do l[i] = nil end
        end
    end
    dirty = true
    h.log(('Learned a way round here (%d known in this zone)'):format(#spots[z]))
end

local function drop(set, z, e)
    for i, o in ipairs(set[z] or {}) do
        if math.abs(o.sx - e.sx) < 0.05 and math.abs(o.sy - e.sy) < 0.05 then table.remove(set[z], i) return end
    end
end

-- stuck while walking to a learned point: it didn't help this time
function paths.failed()
    local v = state.path_via
    if not v then return end
    state.path_via = nil
    local e, z = v.e, zone()
    e.n = (e.n or 1) - 2
    for _, o in ipairs(mine[z] or {}) do if math.abs(o.sx - e.sx) < 0.05 and math.abs(o.sy - e.sy) < 0.05 then o.n = e.n end end
    if e.n < paths.SURE then            -- (1.16.3: no longer sure enough to be used: forgotten)
        drop(spots, z, e) drop(mine, z, e)
        h.log('A learned way round did not work: forgotten')
    end
    dirty = true
end

------------------------------------------------------------------------
-- using (called by run_toward): the point to walk to instead of the target, or nil
------------------------------------------------------------------------
function paths.via(me, target)
    if S.farm and S.farm.learn == false then state.path_via = nil return nil end
    local list = spots[zone()]
    if not list or #list == 0 then return nil end
    local tx, ty = target.x - me.x, target.y - me.y
    local L = math.sqrt(tx * tx + ty * ty)
    if L < 1 then return nil end
    local ux, uy = tx / L, ty / L
    local v = state.path_via
    if v then
        -- on the way round: the side point, then the point past the thing; until there (1.5 yalms), taking much longer
        -- than the walk should (its length at run speed + 3 s), or where it is going is right here now (a mob that
        -- came to it). (Not when the way to the target turns: a route point next to the thing changes direction all
        -- the time on the way round.)
        local gx, gy = v.e.bx, v.e.by
        if v.stage == 2 then gx, gy = v.e.ex, v.e.ey end
        local d = math.sqrt((gx - me.x) ^ 2 + (gy - me.y) ^ 2)
        if d < 1.5 and v.stage == 1 and v.e.ex then
            v.stage, v.t, gx, gy = 2, clock(), v.e.ex, v.e.ey
            v.limit = math.sqrt((gx - me.x) ^ 2 + (gy - me.y) ^ 2) / 4 + 3
            d = math.sqrt((gx - me.x) ^ 2 + (gy - me.y) ^ 2)
        end
        -- (1.7.6: "right here now" only for a mob - route points are 4 yalms apart, so the next one was often within 3
        -- yalms halfway round and the learned way was dropped there, straight into the thing)
        if d < 1.5 or clock() - v.t > v.limit or (L < 3 and target.id) then
            state.path_via = nil
            state.path_rest = state.path_rest or {}
            state.path_rest[v.e] = clock()
            if d < 1.5 then v.e.used = os.time() dirty = true state.path_done_t = clock() end   -- (routes: points it went round count as passed)
            -- (not another one on this step: a route point it went round is still "ahead" until the route walker
            -- marks it passed, and the way back round the same thing - learned going the other way - matched it)
            return nil
        else
            return { x = gx, y = gy }
        end
    end
    if state.path_done_t and clock() - state.path_done_t < 1 then return nil end   -- (same: give the walker a moment)
    local best, bt
    for _, e in ipairs(list) do
        local rest = state.path_rest and state.path_rest[e]
        -- (1.16.3: only a way round learned twice at the same spot - n 3 or more. One stuck alone was often nothing
        -- there at all: an engage, a weapon skill, a Bind - and the character then ran round nothing there every time;
        -- his 12-30 logs: 275 learned ways round taken, 228 of them ended stuck and forgotten)
        if (e.n or 1) >= paths.SURE and (not rest or clock() - rest > 10) and ux * e.dx + uy * e.dy > 0.5 then
            local px, py = e.sx - me.x, e.sy - me.y
            local t = px * ux + py * uy                                   -- how far ahead along the way
            -- (ahead, within LOOK - and not far past where it is going: route points are only 4 yalms apart, so a spot
            -- just past the next point counts; a mob 3 yalms off with the spot 10 beyond it doesn't)
            if t > 0.5 and t < math.min(L + paths.NEAR + 1, paths.LOOK) then
                local off = math.abs(px * uy - py * ux)                    -- how far off the line
                if off < paths.NEAR and (not bt or t < bt) then best, bt = e, t end
            end
        end
    end
    if not best then return nil end
    local far = math.sqrt((best.bx - me.x) ^ 2 + (best.by - me.y) ^ 2)
    state.path_via = { e = best, t = clock(), ux = ux, uy = uy, limit = far / 4 + 3, stage = 1 }
    if not h.recently('paths:use', 5) then
        h.mark('paths:use')
        h.log('Taking the learned way round')
    end
    return { x = best.bx, y = best.by }
end

------------------------------------------------------------------------
-- //vg paths [clear [all]]
------------------------------------------------------------------------
function paths.count(z) return #(spots[z or zone()] or {}) end
function paths.total() local n = 0 for _, l in pairs(spots) do n = n + #l end return n end
function paths.clear(all)
    if all then spots, mine = {}, {}
    else local z = zone() spots[z], mine[z] = {}, {} end
    state.path_via, state.path_rest = nil, nil
    dirty = true
    paths.save(true)
end

function paths.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return paths
