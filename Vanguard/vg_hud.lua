--[[
Vanguard: alt overview box on the leader's screen (round 3, 2026-10-15; after FastFollow's distance box
and CurePlease's party view).

Each alt sends a short status line over Windower's local IPC every 2 seconds:
  "vg_status <name> <leader> <job> <hpp> <mpp> <tp> <distance> <doing>"
The character they follow shows them in one small box:
  CharB         WHM/SCH  HP 100  MP  82  TP    0    3y  following
  CharC  BRD/WHM  HP  64  MP  40  TP  950    2y  fighting
Red when KO'd / low / far, grey when an alt has gone quiet. Drag the box to move it.
  //vg hud on|off
]]

local texts = require('texts')

local hud = { alts = {} }
local S, state, h
local box
local last_send, last_draw = -100, -100

local function clock() return os.clock() end

-- What this character is doing, in a word.
local function doing(player)
    if player.status == 2 or player.status == 3 then return 'KO' end
    if player.status == 33 then return 'resting' end
    if player.status == 1 then return 'fighting' end
    if state.hold then return 'holding' end
    if state.camp then return 'camp' end
    for _, b in ipairs(player.buffs or {}) do if b == 252 then return 'mounted' end end
    if state.running then return 'following' end
    return 'idle'
end

-- On the alt: send my status to my leader every 2 s.
function hud.send(player)
    if S.leader == '' or S.leader:lower() == player.name:lower() or clock() - last_send < 2 then return end
    last_send = clock()
    local v = player.vitals or {}
    local l = windower.ffxi.get_mob_by_name(S.leader)
    local d = l and math.floor(math.sqrt(l.distance or 0) + 0.5) or -1
    windower.send_ipc_message(('vg_status %s %s %s/%s %d %d %d %d %s'):format(player.name, S.leader,
        player.main_job or '?', player.sub_job or '-', v.hpp or 0, (v.max_mp or 0) > 0 and (v.mpp or 0) or -1,
        v.tp or 0, d, doing(player)))
end

-- On every character: keep the statuses meant for me.
function hud.on_status(player, name, leader, job, hpp, mpp, tp, dist, what)
    if leader:lower() ~= player.name:lower() then return end
    hud.alts[name] = { job = job, hpp = tonumber(hpp), mpp = tonumber(mpp), tp = tonumber(tp),
                       dist = tonumber(dist), doing = what, t = clock() }
end

local RED, GREY, GREEN = '\\cs(240,110,100)', '\\cs(140,140,150)', '\\cs(120,210,140)'

function hud.lines()
    local names = {}
    for name in pairs(hud.alts) do names[#names + 1] = name end
    table.sort(names)
    local out = {}
    for _, name in ipairs(names) do
        local a = hud.alts[name]
        local stale = clock() - a.t > 10
        local line = ('%-13s %-8s HP %3d  MP %s  TP %4d  %s  %s'):format(name:sub(1, 13), a.job, a.hpp,
            a.mpp >= 0 and ('%3d'):format(a.mpp) or '  -', a.tp, a.dist >= 0 and ('%3dy'):format(a.dist) or ' ---',
            stale and '(no word)' or a.doing)
        local bad = a.doing == 'KO' or a.hpp < (tonumber(S.alerts.hp) or 30) or (a.mpp >= 0 and a.mpp < (tonumber(S.alerts.mp) or 10))
            or a.dist < 0 or a.dist > (tonumber(S.alerts.far) or 30)
        out[#out + 1] = { text = line, color = stale and GREY or (bad and RED or nil) }
    end
    return out
end

-- Farming (upgrade 13): one line for the farmer - what it's doing, kills, kills / hour, the chain - so it can be
-- followed from the game window without the app
function hud.farm_line()
    if not S.modules.farm then return nil end
    local ok, f = pcall(require, 'vg_farm')
    if not ok then return nil end
    local r = f.run_stats and f.run_stats() or nil
    local c = f.chain_info and f.chain_info() or nil
    local parts = { 'Farming: ' .. (S.enabled and (state.farm_status or 'starting') or (r and r.paused and 'paused' or 'stopped')) }
    if r then
        parts[#parts + 1] = r.kills .. ' kills'
        if r.kph then parts[#parts + 1] = r.kph .. '/h' end
        if r.item then parts[#parts + 1] = ('%d/%d %s'):format(r.item.have, r.item.goal or 0, r.item.n) end
    end
    if c and c.n >= 1 then parts[#parts + 1] = 'chain #' .. c.n end
    return table.concat(parts, '  ')
end

-- On the leader: draw the box once a second (hidden when nobody reports to me).
function hud.draw()
    if clock() - last_draw < 1 then return end
    last_draw = clock()
    for name, a in pairs(hud.alts) do if clock() - a.t > 60 then hud.alts[name] = nil end end
    -- (1.19.2, his request 2027-01-01: "if vanguard isnt running, dont show this screen": while //vg off no alts list
    -- and no buttons - only a paused farming run's own line, "Farming: paused")
    local lines = S.enabled == false and {} or hud.lines()
    local fl = hud.farm_line()
    if not S.alts.hud or (#lines == 0 and not fl) then
        if box then box:hide() end
        hud.text = nil
        hud.draw_buttons()
        return
    end
    if not box then
        box = texts.new('', { pos = { x = S.hud.x, y = S.hud.y }, bg = { alpha = 190, red = 18, green = 20, blue = 26 },
            text = { font = 'Consolas', size = 10 }, flags = { draggable = true }, padding = 4 })
    end
    local t = { GREEN .. (#lines > 0 and 'Vanguard alts' or 'Vanguard') .. '\\cr' }
    if fl then t[#t + 1] = fl:sub(1, 90) end
    for _, l in ipairs(lines) do t[#t + 1] = l.color and (l.color .. l.text .. '\\cr') or l.text end
    box:text(table.concat(t, '\n'))
    box:show()
    hud.text = table.concat(t, '\n')
    hud.draw_buttons()
end

------------------------------------------------------------------------
-- The Sneak + Invisible button under the box (1.17.0, his request 2027-01-01: "make a button that will allow me to sneak
-- and invisble the entire party using accession both times. also let me select the character that does it", "i should
-- be able to click it"). Two small boxes right under the alts box: [Sneak + Invisible party] casts; "by <name> >" goes
-- to the next character who can (Scholar main or sub: me or an alt reporting to me). Saved: hud.stealth_by.
------------------------------------------------------------------------
local gobox, whobox, buttons_on = nil, nil, false
local BTN = { bg = { alpha = 220, red = 40, green = 70, blue = 60 }, text = { font = 'Consolas', size = 10 }, padding = 4 }

-- who can do it: me first (when I can), then the alts, by name
function hud.stealth_casters()
    local out = {}
    local p = windower.ffxi.get_player()
    local sl = package.loaded.vg_stealth
    if p and sl and sl.job_ok((p.main_job or '') .. '/' .. (p.sub_job or '')) then out[#out + 1] = p.name end
    local names = {}
    for name, a in pairs(hud.alts) do if sl and sl.job_ok(a.job) and clock() - a.t < 60 then names[#names + 1] = name end end
    table.sort(names)
    for _, n in ipairs(names) do out[#out + 1] = n end
    return out
end

function hud.stealth_by()
    local list = hud.stealth_casters()
    local want = S.hud.stealth_by or ''
    for _, n in ipairs(list) do if n:lower() == want:lower() then return n end end
    -- (the saved one isn't here / can't: the first who can - and it stays the one, so a newcomer doesn't take over)
    if list[1] then S.hud.stealth_by = list[1] end
    return list[1]
end

function hud.draw_buttons()
    if not box or not hud.text or S.enabled == false then
        if gobox then gobox:hide() whobox:hide() end
        buttons_on = false
        return
    end
    if not gobox then
        gobox = texts.new('', { pos = { x = 0, y = 0 }, bg = BTN.bg, text = BTN.text, padding = BTN.padding })
        whobox = texts.new('', { pos = { x = 0, y = 0 }, bg = { alpha = 200, red = 30, green = 32, blue = 40 }, text = BTN.text, padding = BTN.padding })
    end
    local bx, by = box:pos()
    local _, bh = box:extents()
    local by_name = hud.stealth_by()
    gobox:text(by_name and '[ Sneak + Invisible party ]' or '\\cs(140,140,150)[ Sneak + Invisible party ]\\cr')
    whobox:text(by_name and ('by ' .. by_name .. '  >') or 'nobody with /SCH')
    gobox:pos(bx, by + (bh or 0) + 3)
    gobox:show()
    local gw = select(1, gobox:extents()) or 190
    whobox:pos(bx + gw + 4, by + (bh or 0) + 3)
    whobox:show()
    buttons_on = true
end

-- left click on one of the two (Windower mouse: 1 = button down, 2 = up). True = the click was ours (not the game's).
function hud.mouse(mtype, x, y)
    if not gobox or not buttons_on then return false end
    local on_go, on_who = gobox:hover(x, y), whobox:hover(x, y)
    if not on_go and not on_who then return false end
    if mtype == 2 then return true end
    if mtype ~= 1 then return mtype == 0 and false or true end
    if on_who then
        local list = hud.stealth_casters()
        if #list == 0 then h.log('Sneak + Invisible: nobody here has Scholar as main or sub job') return true end
        local cur, i = hud.stealth_by(), 0
        for k, n in ipairs(list) do if n == cur then i = k end end
        S.hud.stealth_by = list[i % #list + 1]
        if h.save then h.save() end
        h.log('Sneak + Invisible: ' .. S.hud.stealth_by .. ' will cast it')
        hud.draw_buttons()
        return true
    end
    local who = hud.stealth_by()
    if not who then h.log('Sneak + Invisible: nobody here has Scholar as main or sub job') return true end
    windower.send_command('vg sneakinvis ' .. who)
    return true
end

-- Party TP / battle target HP (1.2.0, Silmaril audit 2.8, after Insight; off by default: //vg set hud.tp true).
-- A small box of its own, on any character: one line per party member with its TP (green at 1000+, ready for a
-- weapon skill), then the mob being fought and its HP %. Read from the game's own party list - nothing is sent.
-- Redrawn at most 4 times a second.
local tpbox
local last_tp = -100
local PARTY_KEYS = { 'p0', 'p1', 'p2', 'p3', 'p4', 'p5' }

function hud.tp_lines()
    local party = windower.ffxi.get_party() or {}
    local out = {}
    for _, k in ipairs(PARTY_KEYS) do
        local m = party[k]
        if m and m.name then
            local tp = tonumber(m.tp) or 0
            out[#out + 1] = { text = ('%-13s TP %4d'):format(m.name:sub(1, 13), tp), color = tp >= 1000 and GREEN or nil }
        end
    end
    local bt = windower.ffxi.get_mob_by_target('bt')
    if bt and (bt.hpp or 0) > 0 then
        out[#out + 1] = { text = ('%-13s HP %3d%%'):format((bt.name or '?'):sub(1, 13), bt.hpp or 0),
                          color = (bt.hpp or 0) <= 25 and RED or nil }
    end
    return out
end

function hud.draw_tp()
    if not (S.hud and S.hud.tp) then
        if tpbox then tpbox:hide() end
        hud.tp_text = nil
        return
    end
    if clock() - last_tp < 0.25 then return end
    last_tp = clock()
    local lines = hud.tp_lines()
    if #lines == 0 then if tpbox then tpbox:hide() end return end
    if not tpbox then
        tpbox = texts.new('', { pos = { x = S.hud.tp_x or 20, y = S.hud.tp_y or 220 },
            bg = { alpha = 190, red = 18, green = 20, blue = 26 }, text = { font = 'Consolas', size = 10 },
            flags = { draggable = true }, padding = 4 })
    end
    local t = {}
    for _, l in ipairs(lines) do t[#t + 1] = l.color and (l.color .. l.text .. '\\cr') or l.text end
    hud.tp_text = table.concat(t, '\n')
    tpbox:text(hud.tp_text)
    tpbox:show()
end

function hud.destroy()
    if gobox then gobox:destroy() whobox:destroy() gobox, whobox = nil, nil end
    if box then box:destroy() box = nil end
    if tpbox then tpbox:destroy() tpbox = nil end
end

function hud.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return hud
