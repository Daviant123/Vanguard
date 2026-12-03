--[[
Vanguard: the Sortie overlay (1.5.1; his request 2026-11-29: "create a simplified overlay for the game, for sortie
map, and have it list the roaming nms in a fashion thats easy"). Only in Sortie; on by default there:
//vg sortiemap on|off; drag it where you like (the spot is kept).

  Sortie  Sector D   Degei: Vivisection in 2:14
  Roaming NMs
  > D  Demisang Deleterious    42' NE    80%      (the sector you're in is marked >, the nearest one green)
    A  Abject Obdella          defeated
    B  Biune Porxie            in widescan
    C  Cachaemic Bhoot         -
    ...

Where an NM is comes from (all read only - nothing is sent): the monster in view (its distance, direction, HP),
the monster tracked in widescan on any character (vg_scan), the widescan list (vg_scan: "in widescan").
Defeated: the chat's "defeats <name>" or its HP seen at 0. The 8 roaming NMs, one per sector, are the ones the
SortiePlus addon lists (RESEARCH.md "Sortie addons").
]]

local texts = require('texts')
local map = {}
local S, state, h
local box
local last = -100
local dead = {}           -- [name] = true
local mem = {}            -- [name] = { x, y, hpp, at } last seen in view

local function clock() return os.clock() end
local GREEN, GREY, RED, YELLOW = '\\cs(120,210,140)', '\\cs(140,140,150)', '\\cs(240,110,100)', '\\cs(235,200,90)'

map.NMS = {
    { 'A', 'Abject Obdella' }, { 'B', 'Biune Porxie' }, { 'C', 'Cachaemic Bhoot' }, { 'D', 'Demisang Deleterious' },
    { 'E', 'Esurient Botulus' }, { 'F', 'Fetid Ixion' }, { 'G', 'Gyvewrapped Naraka' }, { 'H', 'Haughty Tulittia' },
}

local DIRS = { 'E', 'NE', 'N', 'NW', 'W', 'SW', 'S', 'SE' }
local function where(x, y)
    local me = windower.ffxi.get_mob_by_target('me')
    if not me or not me.x then return nil end
    local dx, dy = x - me.x, y - me.y
    local a = (math.atan2 or math.atan)(dy, dx)
    return math.floor(math.sqrt(dx * dx + dy * dy) + 0.5), DIRS[math.floor(((a / (2 * math.pi)) * 8 + 0.5)) % 8 + 1]
end

-- one line per NM: { sec, name, status text, color, dist }
function map.rows()
    local scan = require('vg_scan')
    local all = scan.tracks and scan.tracks() or {}       -- (every NM tracked this zone, 1.5.3)
    local listed = scan.listed and scan.listed() or {}
    local out = {}
    for _, nm in ipairs(map.NMS) do
        local sec, name = nm[1], nm[2]
        local m = windower.ffxi.get_mob_by_name(name)
        if m and m.x and m.valid_target ~= false then
            if (m.hpp or 0) <= 0 or m.status == 2 or m.status == 3 then dead[name] = true
            else mem[name] = { x = m.x, y = m.y, hpp = m.hpp, at = clock() } end
        end
        local row = { sec = sec, name = name }
        local seen = mem[name]
        if dead[name] then row.text, row.color = 'defeated', GREY
        elseif seen and clock() - seen.at < 3 then
            local d, dir = where(seen.x, seen.y)
            row.text, row.dist = d and ("%3d' %-2s  %3d%%"):format(d, dir, seen.hpp or 0) or 'in view', d
        elseif all[name] then
            local tracked = all[name]
            row.text, row.dist = ("%3d' %-2s  (widescan)"):format(tracked.dist or 0, ({ ['east'] = 'E', ['north-east'] = 'NE',
                ['north'] = 'N', ['north-west'] = 'NW', ['west'] = 'W', ['south-west'] = 'SW', ['south'] = 'S',
                ['south-east'] = 'SE' })[tracked.dir or ''] or '?'), tracked.dist
        elseif seen then
            local d, dir = where(seen.x, seen.y)
            row.text = d and ("~%d' %s (%d s ago)"):format(d, dir, math.floor(clock() - seen.at)) or 'seen'
            row.color = YELLOW
        elseif listed[name] then row.text, row.color = 'in widescan', YELLOW
        else row.text, row.color = '-', GREY end
        out[#out + 1] = row
    end
    -- the nearest live, located NM in green
    local best
    for _, r in ipairs(out) do if r.dist and (not best or r.dist < best.dist) then best = r end end
    if best then best.color = GREEN end
    return out
end

function map.text()
    local so = require('vg_sortie')
    local snap = so.snap() or {}
    local head = 'Sortie' .. (snap.sector ~= nil and snap.sector ~= '' and ('  Sector ' .. snap.sector) or '')
    if snap.boss and snap.left then
        head = head .. ('   %s%s: %s in %d:%02d\\cr'):format(snap.left <= 30 and RED or YELLOW, snap.boss, snap.what or '',
            math.floor(snap.left / 60), snap.left % 60)
    end
    local t = { head, 'Roaming NMs' }
    for _, r in ipairs(map.rows()) do
        local mark = (snap.sector == r.sec) and '>' or ' '
        local line = ('%s %s  %-21s %s'):format(mark, r.sec, r.name, r.text)
        t[#t + 1] = r.color and (r.color .. line .. '\\cr') or line
    end
    return table.concat(t, '\n')
end

-- "<someone> defeats Abject Obdella." (from the chat, vg_sortie.on_text)
function map.on_text(text)
    for _, nm in ipairs(map.NMS) do
        if text:find('defeats ' .. nm[2], 1, true) or text:find(nm[2] .. ' falls to the ground', 1, true) then dead[nm[2]] = true end
    end
end

function map.draw()
    local on = S.sortie_map == nil or S.sortie_map.on ~= false
    if not on or not require('vg_sortie').active() then
        if box then box:hide() end
        map.shown = nil
        return
    end
    if clock() - last < 1 then return end
    last = clock()
    if not box then
        box = texts.new('', { pos = { x = S.sortie_map.x or 20, y = S.sortie_map.y or 420 },
            bg = { alpha = 190, red = 18, green = 20, blue = 26 }, text = { font = 'Consolas', size = 10 },
            flags = { draggable = true }, padding = 4 })
    end
    map.shown = map.text()
    box:text(map.shown)
    box:show()
    -- (keep where he dragged it)
    local x, y
    if box.pos then x, y = box:pos() end
    if x and y and (x ~= S.sortie_map.x or y ~= S.sortie_map.y) and not h.recently('sortiemap_pos', 5) then
        h.mark('sortiemap_pos')
        S.sortie_map.x, S.sortie_map.y = x, y
        h.save()
    end
end

function map.on_zone()
    dead, mem = {}, {}
end

function map.command(args)
    local a = (args[1] or ''):lower()
    if a == 'on' or a == 'off' then
        S.sortie_map.on = (a == 'on')
        h.save()
        h.log(('Sortie overlay %s (shows only in Sortie)'):format(a:upper()))
    else
        h.log(('Sortie overlay is %s: //vg sortiemap on|off'):format(S.sortie_map.on ~= false and 'ON' or 'OFF'))
    end
end

function map.destroy() if box then box:destroy() box = nil end end

function map.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
    S.sortie_map = S.sortie_map or { on = true, x = 20, y = 420 }
end

return map
