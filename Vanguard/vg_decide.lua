--[[
Vanguard's decisions: priority order, buffs, weapon skills and skillchains, magic bursts, songs, Geomancy,
enfeebles, dispel, resync, resting, MP, trusts.
Moved here from Vanguard.lua unchanged (Phase 2, 2.1): Windower's LuaJIT refuses a function with more than 200
local names or 60 upvalues, and Vanguard.lua's main chunk and its tick() were close to both. The helpers it
shares with Vanguard.lua (cast, log, the party lists...) come in through init. Each decision below runs under
its own error guard (vg_guard): an error there is reported and that one area rests for a while after repeated
errors, instead of stopping the whole decision pass.
]]

local util = require('vg_util')
local jobs = require('vg_jobs')
local engine = require('vg_actions')
local share = require('vg_share')
local mages = require('vg_mages')
local support = require('vg_support')
local bard = require('vg_bard')
local wschain = require('vg_wschain')
local scfollow = require('vg_scfollow')
local blist = require('vg_blist')
local bufftime = require('vg_bufftime')
local finish = require('vg_finish')
local guard = require('vg_guard')

local decide = {}

local settings, state                   -- (Vanguard.lua's, from init)
-- Vanguard.lua's helpers (set by init: the same functions it uses itself)
local log, recently, mark, unseen, cast, use_ja
local ws_fits, use_ws, try_cast, silenced, amnesia, party_members
local buffs_of, leader_mob, enemy_of, battle_target

local function now() return os.clock() end

------------------------------------------------------------------------
-- What goes first (his request 2026-10-28: "Choose the order of priorities yourself" - Silmaril's Priority page).
-- Twelve groups in the order they're tried every tick; the first that acts wins. Saved per job as text
-- (settings.priorities["<JOB>"] = "raise,cures,..."); empty = this default, the order Vanguard always used.
------------------------------------------------------------------------
local PRIORITY_DEFAULT = { 'raise', 'cures', 'ailments', 'songs', 'fighting', 'abilities', 'ws', 'bursts', 'abilities2',
                           'enfeebles', 'geo', 'buffs' }
local PRIORITY_LABEL = { raise = 'Raise', cures = 'Cures', ailments = 'Remove ailments (-na, items)', songs = 'Songs',
    fighting = 'Fighting: engage, pull, battle lists', abilities = 'Job abilities before weapon skills',
    ws = 'Weapon skills and skillchains', bursts = 'Magic bursts', abilities2 = 'Other job abilities, rolls, MP',
    enfeebles = 'Dispel and enfeebles', geo = 'Geomancy', buffs = 'Buffs' }
local function priority_order(job)
    local raw = tostring(util.job_get(settings.priorities, job or '') or '')
    local out, seen = {}, {}
    for _, k in ipairs(util.split(raw, ',')) do
        k = util.trim(k):lower()
        if PRIORITY_LABEL[k] and not seen[k] then out[#out + 1] = k seen[k] = true end
    end
    for _, k in ipairs(PRIORITY_DEFAULT) do if not seen[k] then out[#out + 1] = k end end   -- (new / missing groups)
    return out
end

------------------------------------------------------------------------
-- Buff upkeep
------------------------------------------------------------------------
-- A buff that never shows up on its target (it doesn't take: a stronger one already there, out of reach...): after 3
-- casts in 90 s without it appearing, wait 3 minutes (his CharB 2026-11-21: Haste on Lilmagic 6 times in a minute at
-- 3-7 % MP, 52 Hastes in 52 minutes)
local function buff_backoff(spell, who)
    state.buff_fail = state.buff_fail or {}
    local f = state.buff_fail[spell .. '>' .. who:lower()]
    if not f then return false end
    if f.wait and now() < f.wait then return true end
    if f.n >= 3 and now() - f.first <= 90 then
        f.wait = now() + 180
        f.n, f.first = 0, now() + 180
        log(("%s on %s doesn't take (3 casts, never there): trying again in 3 minutes"):format(spell, who))
        return true
    end
    return false
end
local function buff_sent(spell, who)                 -- (only casts that really went out count)
    state.buff_fail = state.buff_fail or {}
    local k = spell .. '>' .. who:lower()
    local f = state.buff_fail[k]
    if not f or now() - f.first > 90 then f = { n = 0, first = now() } state.buff_fail[k] = f end
    f.n = f.n + 1
end
local function buff_took(spell, who)
    if state.buff_fail then state.buff_fail[spell .. '>' .. who:lower()] = nil end
end

local function do_buffs(player)
    if not settings.modules.buffs then return false end
    local members = {}
    for _, m in ipairs(party_members(20)) do members[m.name:lower()] = m end

    for _, entry in ipairs(util.split(settings.buffs.list, ',')) do
        local what, who = entry:match('^(.-)%s*>%s*(.+)$')
        what, who = what or entry, who or 'me'
        local is_ja = what:lower():sub(1, 3) == 'ja:'
        if is_ja then what = util.trim(what:sub(4)) end

        local target_name = (who:lower() == 'me') and player.name or who
        local m = members[target_name:lower()]
        if m and not unseen(m.name) then
            local bl = buffs_of(m, player)
            local action = is_ja and util.ability(what) or util.spell(what)
            if action and bl then
                local buff_id = action.status or util.buff_id(what:gsub('%s+[IVX]+$', ''))
                local present = buff_id and util.has_buff(bl, buff_id)
                if present then buff_took(action.en, target_name) end
                local due = buff_id and not present
                -- 1.19.6: Protectra / Shellra / -ra Bar spells / Boost- / Auspice on me: also due when a party member
                -- close by lacks it (util.area_missing); a member it never takes on is left out for a while (buff_backoff)
                local lacking = {}
                if buff_id and not is_ja and target_name == player.name and util.party_area_buff(action.en) then
                    lacking = util.area_missing(player, buff_id, party_members, buffs_of,
                        function(n) return unseen(n) or buff_backoff(action.en, n) end)
                    for _, pm in ipairs(party_members(util.AREA_BUFF_R)) do
                        local pb = pm.name ~= player.name and buffs_of(pm, player)
                        if pb and util.has_buff(pb, buff_id) then buff_took(action.en, pm.name) end
                    end
                    if #lacking > 0 then due = true end
                end
                if buff_id and not is_ja then
                    if not present and target_name ~= player.name then bufftime.on_gone(action, target_name) end
                    -- "Recast this long before it wears off" (Buffs tab): due while it still has that long or less
                    if present then
                        local before = bufftime.before(action.en)
                        local left = before > 0 and bufftime.left(action, target_name, target_name == player.name)
                        if left and left <= before then due = true end
                    end
                end
                if due then
                    local tgt = (target_name == player.name) and '<me>' or target_name
                    if is_ja then
                        if not amnesia(player) and util.ability_ready(action)
                            and not recently('ja:' .. action.en .. ':' .. tgt, 5) then
                            return use_ja(action, tgt)
                        end
                    elseif not silenced(player) and util.spell_ready(action, player)
                        and not recently('ma:' .. action.en .. ':' .. tgt, 6) and not buff_backoff(action.en, target_name)
                        and engine.tools_ok(action.en, player, log) then   -- (Utsusemi: only with ninja tools)
                        local why = #lacking > 0 and present
                            and ('buff: %s %s no %s'):format(table.concat(lacking, ', '), #lacking > 1 and 'have' or 'has',
                                ((require('resources').buffs or {})[buff_id] or {}).en or action.en)
                            or 'buff'
                        local ok = cast(action, tgt, why)
                        if ok and state.casting_until and now() < state.casting_until and recently('ma:' .. action.en .. ':' .. tgt, 0.1) then
                            buff_sent(action.en, target_name)
                            for _, n in ipairs(lacking) do buff_sent(action.en, n) end
                        end
                        if ok then return true end
                    end
                end
            end
        end
    end
    return false
end

------------------------------------------------------------------------
-- Weapon skills, skillchains, magic bursts
------------------------------------------------------------------------
local function sc_steps()
    local steps = {}
    for _, s in ipairs(util.split(settings.sc.steps, ',')) do
        local who, ws = s:match('^(.-)%s*:%s*(.+)$')
        if who and ws then steps[#steps + 1] = {who = who:lower(), ws = ws} end
    end
    return steps
end

local function party_tp(name)
    for _, m in ipairs(party_members()) do
        if m.name:lower() == name then return m.tp or 0 end
    end
    return 0
end

local function ws_in_range(t)
    return t and t.hpp >= settings.ws.min_mob_hpp and util.dist(t) <= settings.ws.max_range
end

local function do_skillchain(player)
    if not settings.modules.sc or player.status ~= 1 or amnesia(player) then return false end
    local steps = sc_steps()
    if #steps == 0 then return false end
    local t = windower.ffxi.get_mob_by_target('t')
    if not ws_in_range(t) then return false end
    local me = player.name:lower()

    -- Expire an unfinished chain.
    local wmin, wmax = scfollow.sc_window()       -- (1.2.0: never under 2 s / over 10 s; scf.tune_sc: the learned window)
    if state.sc.step > 0 and (now() - state.sc.time > wmax or state.sc.target ~= t.id) then
        state.sc = { target = 0, step = 0, time = 0 }
    end

    local next_step = state.sc.step + 1
    local step = steps[next_step]
    if not step or step.who ~= me or player.vitals.tp < 1000 then return false end

    if next_step == 1 then
        -- Open only when every participant has enough TP to continue.
        if player.vitals.tp < settings.sc.open_tp then return false end
        for i = 2, #steps do
            if steps[i].who ~= me and party_tp(steps[i].who) < 1000 then return false end
        end
        return use_ws(step.ws)
    end
    local elapsed = now() - state.sc.time
    if elapsed >= wmin and elapsed <= wmax then
        return use_ws(step.ws)
    end
    return false
end

-- Aftermath upkeep (ws.am, his request 2026-10-19): the level wanted and its weapon skill when Aftermath is below it
-- (or under 8 s left), else nil. do_ws saves TP for it; vg_scfollow lets it win over a follow-up.
-- fits: do_ws passes ws_fits (says once why a weapon skill doesn't fit the weapon); others the quiet util.ws_fits.
local function am_need(player, fits)
    local am = tonumber(settings.ws.am) or 0
    local am_ws = settings.ws.am_ws ~= '' and settings.ws.am_ws or settings.ws.name
    if am <= 0 or not am_ws or am_ws == '' or not (fits or util.ws_fits)(am_ws) then return nil end
    local have, id = 0, nil
    if util.has_buff(player.buffs, 273) then have, id = 3, 273               -- relic Aftermath
    elseif util.has_buff(player.buffs, 272) then have, id = 3, 272
    elseif util.has_buff(player.buffs, 271) then have, id = 2, 271
    elseif util.has_buff(player.buffs, 270) then have, id = 1, 270 end
    local left = id and bard.buff_left(id)
    if have >= am and left and left < 8 then have = 0 end
    if have < am then return am, am_ws end
    return nil
end

local function do_ws(player)
    -- (AutoSkillchain picked in EasyFarm's Battles works like its Weaponskill list: without the Job tab's weapon skill)
    local chain_farm = settings.modules.farm and wschain.mode_on()
    -- (1.17.1, his question 2027-01-01: "why didnt dav do the skill chain that was here" - the Weapon skill box on
    -- "None" switched weapon skills off, chain and all. A chain with no single weapon skill picked is meant to run.)
    local chain_only = settings.ws.name == '' and #wschain.list() > 0
    if not (settings.modules.ws or chain_farm or chain_only) or player.status ~= 1 or amnesia(player) then return false end
    local t = windower.ffxi.get_mob_by_target('t')
    -- a reactive skillchain follow-up (vg_scfollow) is waiting for its moment on this mob: it owns the TP until it's used
    -- or its window runs out - ahead of the finisher, Aftermath, battle lists, wschain and the normal weapon skill
    -- (sc.steps still wins: a character listed there never follows rules)
    if scfollow.owns_tp(player, t) then return false end
    local fin = finish.ws(player, t)                                  -- the finishing weapon skill comes first
    if fin == 'used' then return true elseif fin == 'block' then return false end
    if not wschain.mp_ok(player) then return false end                -- Weapon skill MP limit (his request 2026-10-30)
    -- (a Weaponskill battle list counts too: with no normal weapon skill set it was never reached)
    if settings.ws.name == '' and #wschain.list() == 0 and not blist.any('ws') then return false end
    if settings.modules.sc then
        for _, s in ipairs(sc_steps()) do
            if s.who == player.name:lower() then return false end   -- chain owns our TP
        end
    end
    -- Aftermath (his request 2026-10-19): keep Lv.1 / 2 / 3 up - without it (or with under 8 s left by the game's timer)
    -- TP is saved to 1000 / 2000 / 3000 and the Aftermath weapon skill used; with it up, the normal weapon skill
    -- (another weapon's Aftermath weapon skill: no saving TP for it, the chain goes on - am_need checks the weapon)
    local am, am_ws = am_need(player, ws_fits)
    if am then
        if player.vitals.tp < am * 1000 or recently('ws:' .. am_ws, 3) or not ws_in_range(t) then return false end
        log(('%s at %d TP for Aftermath Lv.%d'):format(am_ws, player.vitals.tp, am))
        return use_ws(am_ws)
    end
    -- farming with a Weaponskill battle list (EasyFarm): its weapon skills instead
    local ba, br = blist.ws(player, t)
    if ba == 'hold' then return false end
    if ba then
        if recently('ws:' .. br.en, 3) then return false end
        use_ws(br.en)
        blist.ws_used(ba, t)
        return true
    end
    -- a weapon skill chain for this character (AutoSkillchain, vg_wschain): its next weapon skill instead
    local nx = wschain.next(player, t)
    if nx == 'hold' then return false end
    if nx then
        if recently('ws:' .. nx, 3) or (t and t.hpp < settings.ws.min_mob_hpp) then return false end
        use_ws(nx)
        wschain.used()
        return true
    end
    if settings.ws.name == '' then return false end
    if player.vitals.tp < settings.ws.tp or recently('ws:' .. settings.ws.name, 3) then return false end
    if not ws_in_range(t) then return false end
    return use_ws(settings.ws.name)
end

local function burst_map()
    local map = {}
    for _, entry in ipairs(util.split(settings.burst.spells, ',')) do
        local el, list = entry:match('^(.-)%s*:%s*(.+)$')
        if el then map[el:lower()] = util.split(list, '|') end
    end
    return map
end

-- More than one burst per skillchain (Phase 2 item 2.8; it used to close the window after the first): keep bursting
-- while the window is open, with a spell whose cast time still fits the time left - its cast time from the game's
-- data, shortened by Fast Cast (burst.fast_cast %, else what our own casts showed: stats.fast_cast), plus
-- burst.margin s. A spell too slow for the time left is skipped (the next one on the list, e.g. Fire IV for Fire V).
local function burst_fc()
    local set = tonumber(settings.burst.fast_cast) or 0
    if set > 0 then return math.min(80, set) / 100 end
    return require('vg_stats').fast_cast() or 0
end
local function burst_fits(spell, left)
    local t = (spell.cast_time or 2) * (1 - burst_fc())
    return t + (tonumber(settings.burst.margin) or 0.5) <= left
end

local function do_burst(player)
    local b = state.burst
    if not settings.modules.burst or not b or silenced(player) then return false end
    local left = b.expires - now()
    if left <= 0 then state.burst = nil return false end
    local map = burst_map()
    for _, element in ipairs(mages.burst_order(b.elements, battle_target())) do
        for _, name in ipairs(map[element:lower()] or {}) do
            local spell = util.spell(name)
            if spell and burst_fits(spell, left)
                and try_cast(name, '<bt>', ('burst %s%s'):format(b.chain, (b.count or 0) > 0 and (' #' .. (b.count + 1)) or ''), player) then
                b.count = (b.count or 0) + 1
                local stats = require('vg_stats')
                stats.count('burst_cast')
                stats.most_bursts(b.count)
                return true
            end
        end
    end
    return false
end

------------------------------------------------------------------------
-- Songs, Geomancy, enfeebles, dispel
------------------------------------------------------------------------
-- "In a fight": I'm engaged, the leader is, anyone in the party is, or the party has a claimed mob (<bt>). It used to
-- be only me or the leader - a bard set to "Nobody (I lead)" standing back never saw a fight, so NiTro, Clarion Call
-- and the other "in a fight" abilities never went off (2026-10-18)
local function party_engaged(player)
    if player.status == 1 then return true end
    local l = leader_mob(player)
    if l and l.status == 1 then return true end
    local pt = windower.ffxi.get_party() or {}
    for _, k in ipairs({ 'p1', 'p2', 'p3', 'p4', 'p5' }) do
        local m = pt[k] and pt[k].mob
        if m and m.status == 1 and (m.distance or 0) < 900 then return true end
    end
    return battle_target() ~= nil
end

local function do_songs(player)
    if not settings.modules.songs or settings.songs.list == '' or silenced(player) then return false end
    if settings.songs.when == 'engaged' and not party_engaged(player) then return false end
    return bard.sing(player)
end

local function do_geo(player)
    if not settings.modules.geo or silenced(player) then return false end
    -- Full Circle when the luopan isn't reaching anyone (vg_support.luopan_off); the bubble is put down again below
    local pet = windower.ffxi.get_mob_by_target('pet')
    local why = pet and support.luopan_off(player, pet, battle_target())
    if why then
        local fc = util.ability('Full Circle')
        if util.ability_ready(fc) and not amnesia(player) and not recently('ja:Full Circle:<me>', 15) then
            log('Full Circle (' .. why .. ')')
            return use_ja(fc, '<me>')
        end
    end
    -- 1.19.5: Blaze of Glory up and no luopan: the luopan goes down first (Entrust's Indi went between them at 08:20:37)
    local blaze_up = not pet and settings.geo.geo ~= '' and util.has_buff(player.buffs, 569)
    if blaze_up then
        local t = support.geo_place(player, util.spell(settings.geo.geo))
        if t == 'bt' then
            if battle_target() and try_cast(settings.geo.geo, '<bt>', 'geo (Blaze of Glory up)', player) then return true end
        elseif try_cast(settings.geo.geo, t == 'me' and '<me>' or t, 'geo (Blaze of Glory up)', player) then return true end
    end
    -- 2+ mobs: a cure on whoever most of them attack puts us on all their hate lists, so the enemy bubble works on each
    if support.geo_spread(player) then return true end
    -- Entrust: "Indi-Spell>Member" - kept up like our own Indi, in and out of fights (it was only done in a fight, so
    -- each fight started without it), and only with the member alive within 20' (Entrust used to go off for a member
    -- out of range and the Indi then failed - a 10-minute ability wasted; 2026-10-19 GEO round)
    local entrust = support.entrust_setting(player)
    if entrust ~= '' then
        local spell, who = entrust:match('^(.-)%s*>%s*(.+)$')
        if spell and who then
            if util.has_buff(player.buffs, util.buff_id('Entrust')) then
                if try_cast(spell, who, 'entrust', player) then return true end
            else
                local ent = util.ability('Entrust')
                local target_has, near = false, false
                for _, m in ipairs(party_members(20)) do
                    if m.name:lower() == who:lower() and (m.hpp or 0) > 0 then
                        near = true
                        target_has = util.has_buff(buffs_of(m, player) or {}, 612)
                        -- carrying another Indi than the one picked now: entrust the new one
                        local was = (state.indi_on or {})[m.name:lower()]
                        if target_has and was and was:lower() ~= spell:lower() then target_has = false end
                    end
                end
                if near and not target_has and util.ability_ready(ent) and util.spell_ready(util.spell(spell), player)
                    and not recently('ja:Entrust:<me>', 30) then
                    return use_ja(ent, '<me>')
                end
            end
        end
    end
    -- Indi: keep "Colure Active" on self - and the Indi picked in the app: another one picked replaces the one up
    -- (it used to wait for the old one to wear off, minutes; 2026-10-19 GEO round)
    local indi_on = state.indi_on or {}
    local mine = util.has_buff(player.buffs, 612) and indi_on.me
    -- (geo.indi_engaged: only while the party fights; an Indi already up is left to wear off by itself)
    if settings.geo.indi ~= '' and (not settings.geo.indi_engaged or party_engaged(player))
        and (not util.has_buff(player.buffs, 612) or (mine and mine:lower() ~= settings.geo.indi:lower())) then
        if try_cast(settings.geo.indi, '<me>', mine and ('indi: ' .. mine .. ' -> ' .. settings.geo.indi) or 'indi', player) then return true end
    end
    -- Geo: keep a luopan out.
    -- 1.19.1 (his request 2027-01-01: "give me the option to designate the time before a new luopan is used"):
    -- geo.new_delay seconds after the luopan is gone (died, wore off, Full Circle) before the next one goes down
    -- 1.19.5: ...and the rest of "when" (support.geo_wait: the mob standing still, in melee, seconds into the fight)
    if settings.geo.geo ~= '' and not windower.ffxi.get_mob_by_target('pet') then
        local sp = util.spell(settings.geo.geo)
        local wait = support.geo_wait(player, sp)
        state.geo_wait_reason = wait
        if wait then
            local bt = battle_target()
            -- (getting on the hate list - Dia first - doesn't wait: the bubble then works the moment it lands)
            if bt and party_engaged(player) and support.geo_place(player, sp) == 'bt'
                and support.geo_hate(player, sp, bt) then return true end
            local key = (bt and bt.id or 0) .. ':' .. wait:gsub('%d+ s', '')
            if state.geo_wait_told ~= key then
                state.geo_wait_told = key
                log('Luopan: not yet - ' .. wait)
            end
            return false
        end
    end
    if settings.geo.geo ~= '' and not windower.ffxi.get_mob_by_target('pet') then
        local tgt = support.geo_place(player, util.spell(settings.geo.geo))
        local foe = tgt == 'bt' and enemy_of(settings.geo.enemy_of)
        if foe then
            if util.dist(foe) > 21.5 then return false end       -- (too far for the spell: CAST_REACH)
            return try_cast(settings.geo.geo, tostring(foe.id), 'geo on ' .. settings.geo.enemy_of .. "'s " .. (foe.name or 'mob'), player)
        elseif tgt == 'bt' then
            if party_engaged(player) and battle_target() then
                if support.geo_hate(player, util.spell(settings.geo.geo), battle_target()) then return true end
                return try_cast(settings.geo.geo, '<bt>', 'geo', player)
            end
        else
            return try_cast(settings.geo.geo, tgt == 'me' and '<me>' or tgt, 'geo', player)
        end
    end
    return false
end

local function do_debuff(player)
    if not settings.modules.debuff or silenced(player) then return false end
    if settings.enfeebler.on then return false end        -- (Enfeebler mode owns enfeebling: mages.enfeebler)
    local bt = battle_target()
    if not bt or util.dist(bt) > 21 then return false end
    state.debuffs[bt.id] = state.debuffs[bt.id] or {}
    local rec = state.debuffs[bt.id]
    for _, name in ipairs(util.split(settings.debuff.list, ',')) do
        local r = rec[name] or {tries = 0, landed = false}
        rec[name] = r
        if not share.debuff_blocked(r) and r.tries <= settings.debuff.retries then
            if mages.before_enfeeble(player, bt, name, r) then return true end
            if try_cast(name, '<bt>', 'debuff', player) then
                r.tries = r.tries + 1
                share.debuff(bt.id, name, 'cast')
                return true
            end
        end
    end
    return false
end

-- A Blue Mage's dispels (0.99.2; BG Wiki read 2026-11-14): Blank Gaze - one buff off one enemy within 14', a gaze,
-- so the mob must be looking at me; Geist Wall - one buff off the enemies within 6' of ME. Only when set.
local function blu_dispel(player)
    local bt = battle_target()
    if not bt then return false end
    local d = util.dist(bt)
    local me = windower.ffxi.get_mob_by_target('me')
    local on_me = not bt.target_index or bt.target_index == 0 or (me and bt.target_index == me.index)
    if d <= 12 and on_me and try_cast('Blank Gaze', '<bt>', 'mob buffed', player) then return true end
    if d <= 5 and try_cast('Geist Wall', '<bt>', 'mob buffed', player) then return true end
    return false
end
-- Desync recovery (1.2.0, Silmaril audit 2.5; read only, no packets sent). The game window shows us fighting
-- (status 1) but the server's own character update (0x037, read in 'incoming chunk') has said idle for 2 s or more:
-- swings never come. Send /attack <t> once (then not again for 10 s) when the target is alive and in reach.
-- Who owns what: engaging / switching / disengaging stay with combat.tick, assist and the farmer (they pick the
-- target and run first); this never picks a target, only repeats the fight the game already shows. Off by default
-- (assist.resync).
local function desync_check(player)
    if not settings.assist.resync or player.status ~= 1 then state.engaged_since = nil return false end
    state.engaged_since = state.engaged_since or now()
    if state.retreat or state.srv_status ~= 0 or not state.srv_status_at then return false end
    if now() - state.engaged_since < 2 or now() - state.srv_status_at < 2 or recently('resync', 10) then return false end
    local t = windower.ffxi.get_mob_by_target('t')
    if not t or not t.is_npc or (t.hpp or 0) <= 0 or t.valid_target == false then return false end
    if util.dist(t) > settings.assist.melee_range + 3 then return false end
    mark('resync')
    log(('Out of step with the server (it says I am not fighting %s): /attack again'):format(t.name or 'the mob'))
    windower.send_command('input /attack <t>')
    return true
end
-- Dispel until the buff is gone (Phase 2 item 2.8): the window stays open after a cast until its result comes
-- (mages.on_dispel_action: landed closes it, resisted keeps it for another try, up to mages.DISPEL_TRIES in a row).
local function do_dispel(player)
    if not settings.modules.dispel or now() > state.dispel_until or silenced(player) then return false end
    local bt = battle_target()
    if bt and not mages.dispel_allowed(bt.id, bt.name) then state.dispel_until = 0 return false end
    local why = (state.mob_buff and state.mob_buff.name and state.mob_buff.name ~= 'a buff')
        and ('mob buffed: ' .. state.mob_buff.name) or 'mob buffed'
    local r = bt and mages.dispel_rec(bt.id)
    if r and r.resisted > 0 then why = ('%s, try %d'):format(why, r.resisted + 1) end
    if try_cast('Dispelga', '<bt>', why, player) or try_cast('Dispel', '<bt>', why, player)
        or blu_dispel(player) then
        mages.dispel_sent(bt and bt.id, 3)
        return true
    end
    return false
end


------------------------------------------------------------------------
-- Rest, MP management, trusts (CurePlease / EasyFarm style)
------------------------------------------------------------------------
-- Something attacking the party right now (a mob our party has claimed, alive, close by)? Then nobody sits down to rest.
-- (Found by the farming simulator: a mob hitting a low-HP farmer interrupted its rest, and it sat down again, and again.)
-- A mob is fighting us: claimed by the party, or going for one of us (a mob on us after /attackoff - waiting for TP to
-- finish it - still counts: his report 2026-10-17, "if in combat the bot should not try to summon trusts, or if under
-- attack")
local function under_attack(player)
    local ids, idx = {}, {}
    local p = windower.ffxi.get_party() or {}
    for _, k in ipairs({ 'p0', 'p1', 'p2', 'p3', 'p4', 'p5' }) do
        if p[k] and p[k].mob then ids[p[k].mob.id] = true if p[k].mob.index then idx[p[k].mob.index] = true end end
    end
    for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
        if type(m) == 'table' and m.spawn_type == 16 and (m.hpp or 0) > 0 and util.dist(m) <= 20
            and ((m.claim_id and ids[m.claim_id]) or (m.status == 1 and m.target_index and idx[m.target_index])) then
            return true
        end
    end
    return false
end

local function do_rest(player)
    if not settings.modules.rest then return false end
    local v, r = player.vitals, settings.rest
    if player.status == 33 then
        state.rest_fails = 0                                        -- (it sat down: the /heal worked)
        -- Stand up when recovered (MP check only for jobs with MP).
        local mp_ok = (v.max_mp or 0) == 0 or v.mpp >= r.mp_high
        if v.hpp >= r.hp_high and mp_ok then
            windower.send_command('input /heal off')
            state.resting = false
            log('Done resting')
            return true
        end
        return false
    end
    if player.status ~= 0 or party_engaged(player) or state.running or under_attack(player) then return false end
    local low_mp = (v.max_mp or 0) > 0 and v.mpp < r.mp_low
    -- 1.19.4 (QoL audit 2027-01-02: "Resting (HP 86%, MP 15%)" every 6 s for a minute - /heal sent again and again and
    -- it never sat down): two tries that didn't take, and it leaves resting alone for a minute (says so once)
    if (state.rest_hold_until or 0) > now() then return false end
    if (v.hpp < r.hp_low or low_mp) and not recently('rest', 6) then
        if state.rest_sent_at and now() - state.rest_sent_at < 12 then
            state.rest_fails = (state.rest_fails or 0) + 1
            if state.rest_fails >= 2 then
                state.rest_fails, state.rest_sent_at, state.resting = 0, nil, false
                state.rest_hold_until = now() + 60
                log("Can't rest here right now (it didn't sit down): trying again in a minute")
                return false
            end
        end
        state.rest_sent_at = now()
        mark('rest')
        windower.send_command('input /heal on')
        state.resting = true
        log(('Resting (HP %d%%, MP %d%%)'):format(v.hpp, v.mpp))
        return true
    end
    return false
end

local function do_mana(player)
    if not settings.modules.mana or amnesia(player) then return false end
    local v = player.vitals
    -- an emergency (vg_heal's panic, Phase 2 2.5: 3+ members near KO): no new Sublimation charge, no Convert - a
    -- finished Sublimation may still be released (instant MP for the Curaga). His CharB log 12-13: Sublimation went
    -- off in the middle of the Schah wipe.
    -- (heal.panic() also counts the party itself when this character's heal module is off - final review point 3)
    local hm = package.loaded.vg_heal
    local panic = (state.panic_until or 0) > os.clock() or (hm and hm.panic and hm.panic()) or false
    -- Sublimation: start charging, then release when MP is low.
    if settings.mana.sublimation then
        local sub = util.ability('Sublimation')
        if sub and util.ability_ready(sub) and not recently('ja:Sublimation:<me>', 10) then
            local active = util.has_buff(player.buffs, util.buff_id('Sublimation: Activated'))
            local complete = util.has_buff(player.buffs, util.buff_id('Sublimation: Complete'))
            -- mana.sub_skip_refresh (audit 2.7, like CurePlease): no new charge while my own Refresh is up (buff 43 or
            -- 541), unless my MP is already under sublimation_mpp - the charge eats HP for MP Refresh already gives
            local start = not active and not complete and not panic
            if start and settings.mana.sub_skip_refresh and v.mpp >= settings.mana.sublimation_mpp
                and (util.has_buff(player.buffs, 43) or util.has_buff(player.buffs, 541)) then
                start = false
            end
            if start or (complete and v.mpp < settings.mana.sublimation_mpp) then
                return use_ja(sub, '<me>')
            end
        end
    end
    -- Devotion (White Mage; CurePlease / Silmaril): MP to a party member who runs low, while my HP is healthy
    local dv = tonumber(settings.mana.devotion_mpp) or 0
    -- (1.3.0, audit 2.3: mana.devotion_to = only that member; mana.devotion_engaged = only while the party fights)
    -- (an empty entry reads back from settings.xml as an empty table, see vg_store: text only, else '' = anyone)
    local dv_raw = settings.mana.devotion_to
    local dv_to = type(dv_raw) == 'string' and util.trim(dv_raw):lower() or ''
    if dv > 0 and player.main_job == 'WHM' and v.hpp >= 70
        and (not settings.mana.devotion_engaged or party_engaged(player)) then
        local ja = util.ability('Devotion')
        if ja and util.ability_ready(ja) and not recently('ja:Devotion', 10) then
            for _, m in ipairs(party_members(10)) do
                if m.name ~= player.name and (dv_to == '' or m.name:lower() == dv_to)
                    and (m.hpp or 0) > 0 and (m.mpp or 100) < dv and (m.mp or 0) + 1 > 0 then
                    mark('ja:Devotion')
                    log(('Devotion: %s at %d%% MP'):format(m.name, m.mpp))
                    return use_ja(ja, m.name)
                end
            end
        end
    end
    -- Convert when MP is very low and HP is healthy.
    -- (while the job's own "Convert at low MP" action is on, that action does the low-MP Convert and this one only
    -- the mana.plan_mpp top-up above it - final review: with the default toggles a Red Mage only Converted at 15 %)
    local own_convert = false
    if settings.modules.actions and state.profile then
        for _, a in ipairs(jobs.actions_for(player.main_job)) do
            if a.id == 'convert' and engine.enabled(a, state.profile) then own_convert = true end
        end
    end
    -- (mana.plan_mpp, 2.5: Convert already under plan_mpp, before MP runs low - in a fight too, his 12-13 MP ran out
    -- in one - but never in an emergency, and only with HP over 80 %)
    local conv_at = settings.mana.convert_mpp
    if conv_at > 0 then conv_at = math.max(conv_at, tonumber(settings.mana.plan_mpp) or 0) end
    if own_convert and conv_at <= settings.mana.convert_mpp then conv_at = 0 end    -- (no plan above it: the action's job)
    if not panic and settings.mana.convert_mpp > 0 and v.mpp < conv_at and v.hpp > 80 then
        local conv = util.ability('Convert')
        if conv and util.ability_ready(conv) and not recently('ja:Convert:<me>', 10) then
            log('Convert')
            return use_ja(conv, '<me>')
        end
    end
    return false
end

local function do_trusts(player)
    if not settings.modules.trusts or settings.trusts.list == '' or player.status ~= 0 then return false end
    if party_engaged(player) or silenced(player) or under_attack(player) or state.finish_wait then return false end
    local members = party_members()
    if #members >= settings.trusts.party_size then return false end
    -- only the party leader can call trusts: an alt in someone else's party kept trying (the EasyFarm engine already
    -- knew; found checking the features together, 2026-10-28)
    local pt = windower.ffxi.get_party() or {}
    if pt.party1_leader and pt.party1_leader ~= 0 and pt.party1_leader ~= player.id and #members > 1 then return false end
    local present = {}
    for _, m in ipairs(members) do present[m.name:lower()] = true end
    for _, name in ipairs(util.split(settings.trusts.list, ',')) do
        local short = name:lower():gsub('%s*%(.-%)', ''):gsub('%s+ii$', '')
        if not present[short] and not present[name:lower()] then
            if try_cast(name, '<me>', 'trust', player) then return true end
            -- not sent because he was still moving and is stopping for it: that is this pass's action - farming must
            -- not walk him off again before the trust is called (0.99.2)
            if now() - (state.stand_wait or -9) < 0.1 then return true end
        end
    end
    return false
end

function decide.init(s, st, h)
    settings, state = s, st
    log, recently, mark, unseen = h.log, h.recently, h.mark, h.unseen
    cast, use_ja, ws_fits, use_ws = h.cast, h.use_ja, h.ws_fits, h.use_ws
    try_cast, silenced, amnesia, party_members = h.try_cast, h.silenced, h.amnesia, h.party_members
    buffs_of, leader_mob, enemy_of, battle_target = h.buffs_of, h.leader_mob, h.enemy_of, h.battle_target
end

decide.PRIORITY_LABEL = PRIORITY_LABEL
decide.priority_order = priority_order
decide.do_buffs = guard.area('buffs', do_buffs)
decide.sc_steps = sc_steps
decide.ws_in_range = ws_in_range
decide.do_skillchain = guard.area('skillchains', do_skillchain)
decide.am_need = am_need
decide.do_ws = guard.area('weapon skills', do_ws)
decide.do_burst = guard.area('magic bursts', do_burst)
decide.party_engaged = party_engaged
decide.do_songs = guard.area('songs', do_songs)
decide.do_geo = guard.area('Geomancy', do_geo)
decide.do_debuff = guard.area('enfeebles', do_debuff)
decide.desync_check = guard.area('resync', desync_check)
decide.do_dispel = guard.area('dispel', do_dispel)
decide.do_rest = guard.area('resting', do_rest)
decide.do_mana = guard.area('MP (Sublimation, Devotion, Convert)', do_mana)
decide.do_trusts = guard.area('trusts', do_trusts)

return decide
