--[[
Vanguard: walking by the map (Phase 2 items 2.2 and 2.3, 2026-12-14).

  The alts used to run in a straight line at whatever they were walking to and only went round a wall after running
  into it (vg_safety's detours; about 2,000 "Stuck" lines a week, mostly CharB). StoryQuest has maps of where you can
  walk (navigation meshes, one file per zone, made from LandSandBoat's xiNavmeshes) for about 90 zones. This file is a
  COPY of StoryQuest's path finder (sq/nav.lua), reworked to use less memory; it is not linked to StoryQuest while the
  game runs. The map files are not copied: they are read from a folder (farm.nav_dir; empty = StoryQuest's own
  data/mesh folder next to Vanguard's), one zone at a time, and the map is let go on zoning.

  Walking (run_toward, every walk): the way is planned once over the map and the alt runs from corner to corner; it is
  planned again only when the goal has moved more than 3 yalms, or the alt has been pushed off the way (a detour).
  No map for the zone (or farm.nav off, or the folder missing): everything works exactly as before - straight runs,
  vg_safety's detours, vg_paths' learned ways round. Stuck even on the map's way (the map says open, the game does
  not): the detour runs as before, and that spot costs more on the next plan.

  Picking mobs (vg_farm, vg_easyfarm): with a map, the nearest mob by walking distance; a mob with no way to walk to it,
  or one whose way is more than twice as long as the straight line (behind a cliff), is left alone (said once per mob).

  Map file format (StoryQuest tools/build_mesh.py; coordinates are Windower's, x / y flat, z height):
    p <cx> <cy> <cz> <x1> <y1> <z1> ... <xn> <yn> <zn>   a walkable polygon (numbered in file order from 1)
    l <a> <b> <x1> <y1> <x2> <y2>                        polygons a and b meet along that edge
    d <a> <b> <x> <y>                                    one way: drop off a ledge from a down onto b
  Licence: StoryQuest's map data comes from xiNavmeshes (GPL-2.0); the files are read, never shipped with Vanguard.
]]

local nav = {}
local S, state, h

local CELL = 16              -- the spatial grid's cell size, yalms
local MARGIN = 0.7           -- keep this far from the ends of a gap (walls) when possible
local REPLAN_MOVE = 3        -- the goal moved more than this: plan again
local OFF_PATH = 4           -- pushed this far off the way (a detour): plan again
local NEAR = 3               -- closer than this to the goal: straight at it
local LINES_PER_STEP = 3000  -- map lines read per call while loading (the game doesn't stall on a 7 MB file)
local WALK_PLANS = 6         -- mob picking: at most this many new plans per 0.2 s
nav.REPLAN_MOVE = REPLAN_MOVE

local function clock() return os.clock() end
local function zone() local i = windower.ffxi.get_info() return i and i.zone or 0 end
local sqrt, floor, huge, abs = math.sqrt, math.floor, math.huge, math.abs

------------------------------------------------------------------------
-- the map in memory: flat number arrays (a table per polygon and per link took ~50 MB for the biggest zone)
--   n            polygons;  cx, cy, cz: centre of polygon i
--   vs           first vertex of polygon i in V (vs[n + 1] = one past the last)
--   V            vertices, 3 numbers each (x, y, z)
--   la, lb       link k joins polygon la[k] to lb[k];  lx1, ly1, lx2, ly2: the shared edge;  drop[k] = true: one way
--   as, adj      the links of polygon i are adj[as[i]] .. adj[as[i + 1] - 1]
--   comp         which connected piece polygon i is on;  comp_size, reach (pieces reached by dropping)
--   grid         cell key -> list of polygons over that cell
------------------------------------------------------------------------
local function cell_key(cx, cy) return cx * 4096 + cy end

local function triarea2(ax, ay, bx, by, cx, cy) return (cx - ax) * (by - ay) - (bx - ax) * (cy - ay) end

local function point_in_poly(M, i, x, y)
    local V, a, b = M.V, M.vs[i], M.vs[i + 1] - 1
    local inside = false
    local jx, jy = V[3 * b - 2], V[3 * b - 1]
    for k = a, b do
        local ix, iy = V[3 * k - 2], V[3 * k - 1]
        if ((iy > y) ~= (jy > y)) and (x < (jx - ix) * (y - iy) / (jy - iy) + ix) then inside = not inside end
        jx, jy = ix, iy
    end
    return inside
end

-- Ground height of polygon i at a point inside it (a triangle fan; linear along every edge, so it agrees with the
-- polygon next door across a shared edge).
local function height(M, i, x, y)
    local V, a, b = M.V, M.vs[i], M.vs[i + 1] - 1
    local ax, ay, az = V[3 * a - 2], V[3 * a - 1], V[3 * a]
    local best, best_out
    for k = a + 1, b - 1 do
        local bx, by, bz = V[3 * k - 2], V[3 * k - 1], V[3 * k]
        local cx, cy, cz = V[3 * k + 1], V[3 * k + 2], V[3 * k + 3]
        local det = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
        if abs(det) > 1e-9 then
            local wa = ((by - cy) * (x - cx) + (cx - bx) * (y - cy)) / det
            local wb = ((cy - ay) * (x - cx) + (ax - cx) * (y - cy)) / det
            local wc = 1 - wa - wb
            local hh = wa * az + wb * bz + wc * cz
            local out = math.max(0, -wa, -wb, -wc)
            if out == 0 then return hh end
            if not best_out or out < best_out then best, best_out = hh, out end
        end
    end
    return best or M.cz[i]
end

-- Reads a map file into the flat arrays. pause(): called every LINES_PER_STEP lines (coroutine.yield while loading in
-- the background; nothing for a load all at once). Never called inside a pcall (Windower: no yield across pcall).
local function build(f, pause)
    local M = { n = 0, cx = {}, cy = {}, cz = {}, vs = {}, V = {}, nl = 0, la = {}, lb = {}, lx1 = {}, ly1 = {},
                lx2 = {}, ly2 = {}, drop = {}, grid = {} }
    local cx, cy, cz, vs, V = M.cx, M.cy, M.cz, M.vs, M.V
    local la, lb, lx1, ly1, lx2, ly2, drop = M.la, M.lb, M.lx1, M.ly1, M.lx2, M.ly2, M.drop
    local n, nv, nl, lines = 0, 0, 0, 0
    local num = {}
    for line in f:lines() do
        local kind = line:sub(1, 1)
        local c = 0
        for s in line:gmatch('[-%d.]+') do c = c + 1 num[c] = tonumber(s) end
        if kind == 'p' and c >= 12 then
            n = n + 1
            cx[n], cy[n], cz[n], vs[n] = num[1], num[2], num[3], nv + 1
            for k = 4, c - 2, 3 do
                nv = nv + 1
                V[3 * nv - 2], V[3 * nv - 1], V[3 * nv] = num[k], num[k + 1], num[k + 2]
            end
        elseif kind == 'l' and c >= 6 then
            nl = nl + 1
            la[nl], lb[nl], lx1[nl], ly1[nl], lx2[nl], ly2[nl] = num[1], num[2], num[3], num[4], num[5], num[6]
        elseif kind == 'd' and c >= 4 then
            nl = nl + 1
            la[nl], lb[nl], lx1[nl], ly1[nl], lx2[nl], ly2[nl] = num[1], num[2], num[3], num[4], num[3], num[4]
            drop[nl] = true
        end
        lines = lines + 1
        if lines % LINES_PER_STEP == 0 then pause() end
    end
    f:close()
    vs[n + 1] = nv + 1
    M.n, M.nl = n, nl
    -- links per polygon (a drop only from its top)
    local deg = {}
    for i = 1, n + 1 do deg[i] = 0 end
    for k = 1, nl do
        local a, b = la[k], lb[k]
        if not (a and b and a >= 1 and b >= 1 and a <= n and b <= n) then
            la[k], lb[k] = 1, 1             -- (a broken line: a link going nowhere)
            a, b = 1, 1
        end
        deg[a] = deg[a] + 1
        if not drop[k] then deg[b] = deg[b] + 1 end
    end
    local as, adj = {}, {}
    local at = 1
    for i = 1, n do as[i] = at at = at + deg[i] deg[i] = as[i] end
    as[n + 1] = at
    for k = 1, nl do
        local a, b = la[k], lb[k]
        if a ~= b then
            adj[deg[a]] = k deg[a] = deg[a] + 1
            if not drop[k] then adj[deg[b]] = k deg[b] = deg[b] + 1 end
        end
    end
    -- (self-links of broken lines leave holes: filled with 0, skipped)
    for i = 1, at - 1 do if adj[i] == nil then adj[i] = 0 end end
    M.as, M.adj = as, adj
    pause()
    -- spatial grid over the polygons' bounding boxes
    local grid = M.grid
    for i = 1, n do
        local minx, maxx, miny, maxy = huge, -huge, huge, -huge
        for k = vs[i], vs[i + 1] - 1 do
            local x, y = V[3 * k - 2], V[3 * k - 1]
            if x < minx then minx = x end
            if x > maxx then maxx = x end
            if y < miny then miny = y end
            if y > maxy then maxy = y end
        end
        if minx <= maxx then
            for gx = floor(minx / CELL), floor(maxx / CELL) do
                for gy = floor(miny / CELL), floor(maxy / CELL) do
                    local key = cell_key(gx, gy)
                    local cl = grid[key]
                    if not cl then cl = {} grid[key] = cl end
                    cl[#cl + 1] = i
                end
            end
        end
        if i % 20000 == 0 then pause() end
    end
    pause()
    -- connected pieces (islands - roofs, props - are never used as destinations) and what drops reach
    local comp, comp_size, ncomp = {}, {}, 0
    for i = 1, n do
        if not comp[i] then
            ncomp = ncomp + 1
            local stack, size = { i }, 0
            comp[i] = ncomp
            while #stack > 0 do
                local a = stack[#stack]
                stack[#stack] = nil
                size = size + 1
                for j = as[a], as[a + 1] - 1 do
                    local k = adj[j]
                    if k > 0 and not drop[k] then
                        local b = la[k] == a and lb[k] or la[k]
                        if not comp[b] then comp[b] = ncomp stack[#stack + 1] = b end
                    end
                end
            end
            comp_size[ncomp] = size
        end
    end
    local direct = {}
    for k in pairs(drop) do
        local ca, cb = comp[la[k]], comp[lb[k]]
        direct[ca] = direct[ca] or {}
        direct[ca][cb] = true
    end
    local reach = {}
    for c in pairs(direct) do
        local set, stack = { [c] = true }, { c }
        while #stack > 0 do
            local x = table.remove(stack)
            for y in pairs(direct[x] or {}) do
                if not set[y] then set[y] = true stack[#stack + 1] = y end
            end
        end
        reach[c] = set
    end
    M.comp, M.comp_size, M.reach = comp, comp_size, reach
    return M
end

-- A map file read all at once (tests, tools). Returns the map, or nil and why.
function nav.load_file(path)
    local f = io.open(path, 'r')
    if not f then return nil, 'map file not found: ' .. tostring(path) end
    return build(f, function() end)
end

------------------------------------------------------------------------
-- finding the way (StoryQuest's sq/nav.lua: locate, A*, funnel - on the flat arrays)
------------------------------------------------------------------------
-- The polygon under / nearest a spot: index, flat distance. comp: only that piece; min_size: ignore smaller pieces.
local function locate(M, x, y, z, comp, min_size)
    min_size = min_size or 30
    local best, best_score, best_d
    local cx0, cy0 = floor(x / CELL), floor(y / CELL)
    local seen = {}
    for ring = 0, 12 do
        for gx = cx0 - ring, cx0 + ring do
            for gy = cy0 - ring, cy0 + ring do
                if math.max(abs(gx - cx0), abs(gy - cy0)) == ring then
                    local cl = M.grid[cell_key(gx, gy)]
                    if cl then
                        for _, i in ipairs(cl) do
                            if not seen[i] and (comp == nil or M.comp[i] == comp) and M.comp_size[M.comp[i]] >= min_size then
                                seen[i] = true
                                local d, score
                                if point_in_poly(M, i, x, y) then
                                    local dz = z and abs(height(M, i, x, y) - z) or 0
                                    d = 0
                                    score = dz <= 4 and dz * 0.1 or 3 * dz
                                else
                                    d = sqrt((M.cx[i] - x) ^ 2 + (M.cy[i] - y) ^ 2) + 1
                                    score = d + 3 * abs(M.cz[i] - (z or M.cz[i]))
                                end
                                if not best_score or score < best_score then best, best_score, best_d = i, score, d end
                            end
                        end
                    end
                end
            end
        end
        if best and (best_score < 1 or best_score < (ring - 1) * CELL) then break end
    end
    return best, best_d
end
nav.locate = locate

local function heap_push(hp, node, f)
    local i = #hp + 1
    hp[i] = { node, f }
    while i > 1 do
        local parent = floor(i / 2)
        if hp[parent][2] <= hp[i][2] then break end
        hp[parent], hp[i] = hp[i], hp[parent]
        i = parent
    end
end

local function heap_pop(hp)
    local top = hp[1]
    local n = #hp
    hp[1] = hp[n]
    hp[n] = nil
    n = n - 1
    local i = 1
    while true do
        local l, r, s = 2 * i, 2 * i + 1, i
        if l <= n and hp[l][2] < hp[s][2] then s = l end
        if r <= n and hp[r][2] < hp[s][2] then s = r end
        if s == i then break end
        hp[s], hp[i] = hp[i], hp[s]
        i = s
    end
    return top[1]
end

local function astar(M, start, goal, cost_fn)
    local cx, cy, as, adj, la, lb = M.cx, M.cy, M.as, M.adj, M.la, M.lb
    local gx, gy = cx[goal], cy[goal]
    local g, from, via, closed = { [start] = 0 }, {}, {}, {}
    local open = {}
    heap_push(open, start, 0)
    while #open > 0 do
        local cur = heap_pop(open)
        if cur == goal then
            local chain = { goal }
            while from[chain[1]] do table.insert(chain, 1, from[chain[1]]) end
            return chain, via
        end
        if not closed[cur] then
            closed[cur] = true
            local px, py = cx[cur], cy[cur]
            for j = as[cur], as[cur + 1] - 1 do
                local k = adj[j]
                if k > 0 then
                    local to = la[k] == cur and lb[k] or la[k]
                    if not closed[to] then
                        local qx, qy = cx[to], cy[to]
                        local step = sqrt((px - qx) ^ 2 + (py - qy) ^ 2)
                        if cost_fn then step = step * cost_fn(qx, qy) end
                        local cost = g[cur] + step
                        if not g[to] or cost < g[to] then
                            g[to], from[to], via[to] = cost, cur, k
                            heap_push(open, to, cost + sqrt((qx - gx) ^ 2 + (qy - gy) ^ 2))
                        end
                    end
                end
            end
        end
    end
    return nil
end

-- A gap between polygons, made narrower at both ends so the way doesn't hug walls.
local function shrink(x1, y1, x2, y2)
    local len = sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
    if len < 1e-6 then return x1, y1, x2, y2 end
    local m = math.min(MARGIN, len * 0.45)
    local ux, uy = (x2 - x1) / len, (y2 - y1) / len
    return x1 + ux * m, y1 + uy * m, x2 - ux * m, y2 - uy * m
end

-- "Simple stupid funnel": the corners of the shortest line through the list of gaps.
local function funnel(sx, sy, gx, gy, portals)
    local pts = {}
    portals[#portals + 1] = { lx = gx, ly = gy, rx = gx, ry = gy }
    local ax, ay = sx, sy
    local lx, ly, rx, ry = sx, sy, sx, sy
    local ai, li, ri = 0, 0, 0
    local i, guard = 1, 0
    while i <= #portals do
        guard = guard + 1
        if guard > 20 * #portals + 100 then break end
        local p = portals[i]
        local restarted = false
        if triarea2(ax, ay, rx, ry, p.rx, p.ry) <= 0 then
            if (ax == rx and ay == ry) or triarea2(ax, ay, lx, ly, p.rx, p.ry) > 0 then
                rx, ry, ri = p.rx, p.ry, i
            else
                pts[#pts + 1] = { x = lx, y = ly }
                ax, ay, ai = lx, ly, li
                lx, ly, rx, ry = ax, ay, ax, ay
                li, ri = ai, ai
                i = ai + 1
                restarted = true
            end
        end
        if not restarted and triarea2(ax, ay, lx, ly, p.lx, p.ly) >= 0 then
            if (ax == lx and ay == ly) or triarea2(ax, ay, rx, ry, p.lx, p.ly) < 0 then
                lx, ly, li = p.lx, p.ly, i
            else
                pts[#pts + 1] = { x = rx, y = ry }
                ax, ay, ai = rx, ry, ri
                lx, ly, rx, ry = ax, ay, ax, ay
                li, ri = ai, ai
                i = ai + 1
                restarted = true
            end
        end
        if not restarted then i = i + 1 end
    end
    pts[#pts + 1] = { x = gx, y = gy }
    return pts
end

-- The way from (sx, sy, sz) to (gx, gy, gz): a list of { x, y } corners ending at the goal, and details
-- ({ partial = true, gap = yalms } when the goal is off the reachable map: the way ends at the nearest reachable
-- spot). nil and why when there is none. cost_fn(x, y): a multiplier (>= 1) on entering the polygon centred there.
function nav.path(M, sx, sy, sz, gx, gy, gz, cost_fn)
    local start, sd = locate(M, sx, sy, sz)
    if not start then return nil, 'start position is not on the map' end
    local info = { start_gap = sd }
    local comp = M.comp[start]
    -- on a small island of map (a gate tunnel, a ledge) with the goal on a bigger piece close by: onto that first
    local anywhere = locate(M, gx, gy, gz)
    if anywhere then
        local gcomp = M.comp[anywhere]
        if gcomp ~= comp and M.comp_size[gcomp] > M.comp_size[comp] then
            local s2, d2 = locate(M, sx, sy, sz, gcomp, 1)
            if s2 and d2 < 60 then
                start, comp = s2, gcomp
                info.bridge = { x = M.cx[s2], y = M.cy[s2] }
                sx, sy = info.bridge.x, info.bridge.y
            end
        end
    end
    local goal, gd = locate(M, gx, gy, gz, comp, 1)
    if M.reach[comp] then                                  -- a lower piece reached by dropping off a ledge
        local g2, d2 = locate(M, gx, gy, gz, nil, 1)
        if g2 and M.reach[comp][M.comp[g2]] and (not goal or d2 < gd) then goal, gd = g2, d2 end
    end
    if not goal then return nil, 'no reachable map near the destination' end
    local ex, ey = gx, gy
    if gd > 0 then
        ex, ey = M.cx[goal], M.cy[goal]
        info.partial = gd > 6
        info.gap = gd
    end
    local chain, via = astar(M, start, goal, cost_fn)
    if not chain then return nil, 'no path' end
    local portals = {}
    for i = 2, #chain do
        local k = via[chain[i]]
        local a = chain[i - 1]
        local x1, y1, x2, y2 = shrink(M.lx1[k], M.ly1[k], M.lx2[k], M.ly2[k])
        if triarea2(M.cx[a], M.cy[a], x1, y1, x2, y2) > 0 then
            portals[#portals + 1] = { lx = x1, ly = y1, rx = x2, ry = y2 }
        else
            portals[#portals + 1] = { lx = x2, ly = y2, rx = x1, ry = y1 }
        end
    end
    local pts = funnel(sx, sy, ex, ey, portals)
    if info.bridge then table.insert(pts, 1, info.bridge) end
    if gd > 0 and gd <= 6 then pts[#pts + 1] = { x = gx, y = gy } end
    info.polys = #chain
    return pts, info
end

function nav.length(pts, sx, sy)
    local total, px, py = 0, sx, sy
    for _, p in ipairs(pts) do
        total = total + sqrt((p.x - px) ^ 2 + (p.y - py) ^ 2)
        px, py = p.x, p.y
    end
    return total
end

------------------------------------------------------------------------
-- this zone's map: loaded in the background, let go on zoning
------------------------------------------------------------------------
local cur = { zone = nil, M = nil, status = 'off', co = nil }
local plan                    -- the way being walked: { gx, gy, pts, i, px, py, t, failed }
local bad = {}                -- spots it got stuck at even on the map's way (this zone): cost more on the next plan
local told = {}               -- mob id -> said once that it's left alone
local walks = {}              -- mob id -> { mx, my, sx, sy, len, why, t } (mob picking)
local budget = { t = -1, n = 0 }

local function on()
    return not (S and S.farm and S.farm.nav == false)
end

function nav.dir()
    local d = S and S.farm and type(S.farm.nav_dir) == 'string' and S.farm.nav_dir or ''
    d = d:gsub('^%s+', ''):gsub('%s+$', '')
    if d == '' then d = '../StoryQuest/data/mesh/' end
    if not (d:match('^%a:[/\\]') or d:match('^[/\\]')) then d = (windower.addon_path or '') .. d end
    if not d:match('[/\\]$') then d = d .. '/' end
    return d
end

local function free()
    local had = cur.M ~= nil or cur.co ~= nil
    if cur.co and cur.f then pcall(cur.f.close, cur.f) end   -- (zoned while still reading the old map: close its file)
    cur.M, cur.co, cur.f, plan = nil, nil, nil, nil
    bad, told, walks = {}, {}, {}
    if had then collectgarbage('collect') end        -- (the old zone's map: given back now, during the zoning)
end

-- This zone's map, or nil (none for this zone / still loading / nav off). Starts and carries on the loading -
-- one part (LINES_PER_STEP lines) per call, unless peek: then it only looks (mob picking calls this once per mob, so
-- it must not read N parts in one frame; the walk itself, nav.next_point, carries the loading on once a pass).
function nav.mesh(peek)
    if not on() then
        if cur.zone then free() cur.zone, cur.status = nil, 'off' end
        return nil
    end
    local z = zone()
    if cur.zone ~= z or cur.dir ~= nav.dir() then
        free()
        cur.zone, cur.dir = z, nav.dir()
        local f = io.open(cur.dir .. tostring(z) .. '.mesh', 'r')
        if not f then cur.status = 'none' return nil end
        cur.status, cur.f = 'loading', f
        cur.co = coroutine.create(function() return build(f, coroutine.yield) end)
    end
    if cur.status == 'loading' and not peek then
        local ok, M = coroutine.resume(cur.co)
        if not ok then
            if cur.f then pcall(cur.f.close, cur.f) end      -- (a broken map file: closed now, not at garbage collection)
            cur.status, cur.co, cur.f = 'broken', nil, nil
            if h and h.log then h.log('Map for this zone could not be read - walking without it (' .. tostring(M) .. ')') end
        elseif coroutine.status(cur.co) == 'dead' then
            cur.M, cur.co, cur.f = M, nil, nil
            cur.status = (M and M.n > 0) and 'ready' or 'none'
        end
    end
    return cur.M
end

-- Zoned (Vanguard.lua's zone change): the old zone's map is let go at once, not at the next walk or mob pick
-- (standing idle in town after zoning kept up to ~18 MB of the last zone's map). The new zone's starts on the next walk.
function nav.zone_change()
    free()
    cur.zone, cur.dir, cur.status = nil, nil, 'off'
end

-- 'off' | 'none' (no map for this zone) | 'loading' | 'ready' | 'broken', and the zone
function nav.status() return cur.status, cur.zone end
-- (tests, tools) load this zone's map now, all at once
function nav.load_now()
    nav.mesh()
    local n = 0
    while cur.status == 'loading' and n < 100000 do nav.mesh() n = n + 1 end
    return cur.M
end

local function cost(x, y)
    local m = 1
    for _, b in ipairs(bad) do
        if (b[1] - x) ^ 2 + (b[2] - y) ^ 2 < 9 then m = m + 8 end
    end
    return m
end

-- Stuck even on the map's way (vg_safety): the spot just ahead costs more from now on, and the way is planned again.
function nav.blocked(x, y, dx, dy)
    if not cur.M then return end
    dx, dy = dx or 0, dy or 0
    bad[#bad + 1] = { x + dx * 1.5, y + dy * 1.5 }
    if #bad > 40 then table.remove(bad, 1) end
    plan = nil
end

local function make_plan(M, me, goal)
    local p = { gx = goal.x, gy = goal.y, t = clock(), i = 1, px = me.x, py = me.y }
    local pts, info = nav.path(M, me.x, me.y, me.z, goal.x, goal.y, goal.z, #bad > 0 and cost or nil)
    -- (off the map where it stands - more than 5 yalms from any of it: the map doesn't cover here, straight as before)
    if not pts or (info.start_gap or 0) > 5 then p.failed = true return p end
    p.pts = pts
    return p
end

-- distance from (x, y) to the line a-b
local function seg_dist(x, y, ax, ay, bx, by)
    local vx, vy = bx - ax, by - ay
    local l2 = vx * vx + vy * vy
    local t = l2 > 0 and math.max(0, math.min(1, ((x - ax) * vx + (y - ay) * vy) / l2)) or 0
    return sqrt((x - ax - t * vx) ^ 2 + (y - ay - t * vy) ^ 2)
end

-- The next corner to run at on the way to goal ({ x, y }), or nil: run straight at the goal (no map here, no way
-- found, nearly there, or the last stretch).
function nav.next_point(me, goal)
    if not (me and goal and goal.x and goal.y) then return nil end
    local M = nav.mesh()
    if not M then plan = nil return nil end
    if sqrt((goal.x - me.x) ^ 2 + (goal.y - me.y) ^ 2) < NEAR then return nil end
    local p = plan
    if p and sqrt((goal.x - p.gx) ^ 2 + (goal.y - p.gy) ^ 2) > REPLAN_MOVE then p = nil end      -- the goal moved
    if p and p.failed and clock() - p.t > 3 then p = nil end                                       -- (try again now and then)
    if p and p.pts then
        local w = p.pts[p.i]
        local prev = p.i > 1 and p.pts[p.i - 1] or { x = p.px, y = p.py }
        if seg_dist(me.x, me.y, prev.x, prev.y, w.x, w.y) > OFF_PATH then p = nil end              -- pushed off the way
    end
    if not p then
        p = make_plan(M, me, goal)
        plan = p
        state.nav_plans = (state.nav_plans or 0) + 1
    end
    if p.failed then return nil end
    local pts = p.pts
    -- reached the corner (within a yalm), or just ran past it: the next one
    while p.i < #pts do
        local w = pts[p.i]
        local prev = p.i > 1 and pts[p.i - 1] or { x = p.px, y = p.py }
        local dx, dy = me.x - w.x, me.y - w.y
        local d = sqrt(dx * dx + dy * dy)
        if d < 1 or (d < 3 and dx * (w.x - prev.x) + dy * (w.y - prev.y) > 0) then p.i = p.i + 1 else break end
    end
    if p.i >= #pts then
        local last = pts[#pts]
        if sqrt((last.x - goal.x) ^ 2 + (last.y - goal.y) ^ 2) < 1.5 then return nil end     -- the last stretch: straight
        -- the goal is off the map (a boat, a lift, a gap in the map): the way ends at the map's nearest spot. There
        -- (within 1.5 yalms, or already past it towards the goal) it runs straight at the real goal as before, not
        -- back at the spot under its feet for ever.
        if sqrt((last.x - me.x) ^ 2 + (last.y - me.y) ^ 2) < 1.5
           or sqrt((goal.x - me.x) ^ 2 + (goal.y - me.y) ^ 2) < sqrt((goal.x - last.x) ^ 2 + (goal.y - last.y) ^ 2) + 1.5 then
            return nil
        end
    end
    return pts[p.i]
end

-- The plan being walked (tests, //vg status)
function nav.plan() return plan end

------------------------------------------------------------------------
-- picking mobs by walking distance (2.3)
------------------------------------------------------------------------
-- How far it is to walk to this mob: yalms, or nil and why ('no way' / 'too far round') - nil and nil when it can't
-- tell (no map, still loading, off the map here, too many plans this moment): then the straight distance counts.
-- Third value when it hasn't looked yet (too many plans this moment): a stand-in length, twice the straight line (the
-- longest it would allow), so a mob not yet looked at doesn't win over looked-at open ones just by being unchecked.
function nav.walk(me, mob)
    if not (me and mob and mob.x and mob.y) then return nil end
    local M = nav.mesh(true)
    if not M then return nil end
    local straight = sqrt((mob.x - me.x) ^ 2 + (mob.y - me.y) ^ 2)
    if straight < 5 then return straight end
    local key = mob.id or (mob.x .. ',' .. mob.y)
    local w = walks[key]
    if w and abs(w.mx - mob.x) + abs(w.my - mob.y) < REPLAN_MOVE and abs(w.sx - me.x) + abs(w.sy - me.y) < 8
       and clock() - w.t < 10 then
        if w.why then return nil, w.why end
        return w.len
    end
    if clock() - budget.t > 0.2 then budget.t, budget.n = clock(), 0 end
    if budget.n >= WALK_PLANS then return nil, nil, 2 * straight end
    budget.n = budget.n + 1
    local pts, info = nav.path(M, me.x, me.y, me.z, mob.x, mob.y, mob.z, #bad > 0 and cost or nil)
    w = { mx = mob.x, my = mob.y, sx = me.x, sy = me.y, t = clock() }
    walks[key] = w
    if pts and (info.start_gap or 0) > 5 then return nil end             -- (we're off the map: can't tell)
    if not pts or (info.gap or 0) > 8 then
        w.why = 'no way'
    else
        w.len = nav.length(pts, me.x, me.y) + (info.gap or 0)
        if w.len > 2 * straight then w.why = 'too far round' end
    end
    if w.why then return nil, w.why end
    return w.len
end

-- vg_farm / vg_easyfarm: may this mob be picked? false (and says so once per mob) when the map shows no way to it or
-- a way more than twice the straight line. Also the walking distance (nil: use the straight one).
-- current: the mob it is already going for. Not looked at this moment (too many plans), it is never counted as twice
-- the straight line (any looked-at mob a bit nearer would take over, the pull limits reset, and back again later):
-- its last walking length counts, or the straight line.
function nav.reachable(me, mob, current)
    local len, why, later = nav.walk(me, mob)
    if later and current then
        local w = walks[mob.id or (mob.x .. ',' .. mob.y)]
        return true, (w and not w.why and w.len) or nil
    end
    if why then
        if mob.id and not told[mob.id] then
            told[mob.id] = true
            if h and h.log then
                h.log(('Map: %s - leaving %s alone'):format(why == 'no way' and 'no way to walk to it' or
                    'the way round is more than twice as long', mob.name or 'that mob'))
            end
        end
        return false
    end
    return true, len or later
end

function nav.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return nav
