--[[
Vanguard action engine: runs the job abilities from vg_jobs.lua under their
conditions, and remembers Phantom Roll totals for the Double-Up logic.
]]

local util = require('vg_util')
local jobs = require('vg_jobs')
local dancer = require('vg_dancer')
local rune = require('vg_rune')

local engine = {}

local function now() return os.clock() end

local nuke_tiers = {' VI', ' V', ' IV', ' III', ' II', ''}

------------------------------------------------------------------------
-- Availability (what this character can use right now)
------------------------------------------------------------------------
local function ability_set()
    local set = {}
    local ab = windower.ffxi.get_abilities()
    if ab and ab.job_abilities then
        for _, id in pairs(ab.job_abilities) do set[id] = true end
    end
    return set
end

------------------------------------------------------------------------
-- Beastmaster: Ready moves by number, and the jug to call (2026-12-17)
------------------------------------------------------------------------
-- The Ready moves of the pet that's out, in the game's own order (by id): { res entry, ... }
local function pet_moves()
    local out = {}
    local ab = windower.ffxi.get_abilities()
    for _, id in pairs(ab and ab.job_abilities or {}) do
        local ja = require('resources').job_abilities[id]
        if ja and ja.type == 'Monster' then out[#out + 1] = ja end
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end
engine.pet_moves = pet_moves

-- Ready charges up now (3 at most). One charge comes back every <charge> seconds: 30 at first, less with merits / job
-- points / gear, learned from the longest Ready timer seen (all 3 charges spent = 3 x charge).
local charge = { secs = 30, max_seen = 0 }
local function ready_charges()
    local r = (windower.ffxi.get_ability_recasts() or {})[102] or 0
    if r > charge.max_seen then
        charge.max_seen = r
        if r > 30 then charge.secs = math.max(10, math.min(30, r / 3)) end
    end
    return math.max(0, math.floor((3 * charge.secs - r) / charge.secs + 0.001))
end
engine.ready_charges = ready_charges

------------------------------------------------------------------------
-- Summoner: Blood Pacts by number, Puppetmaster: the maneuvers to keep up (1.10.0)
------------------------------------------------------------------------
-- The avatar's pacts of one kind the game lists for me now (the avatar that's out), strongest first: 1 = the last in
-- the game's Blood Pact menu (the highest-level one). Astral Flow pacts (no MP cost) are left out.
local PACT_KIND = { rage = 'BloodPactRage', ward = 'BloodPactWard' }
local function pacts(kind)
    local out, want = {}, PACT_KIND[kind]
    local ab = windower.ffxi.get_abilities()
    for _, id in pairs(ab and ab.job_abilities or {}) do
        local ja = require('resources').job_abilities[id]
        if ja and ja.type == want and (ja.mp_cost or 0) > 0 then out[#out + 1] = ja end
    end
    table.sort(out, function(a, b) return a.id > b.id end)
    return out
end
engine.pacts = pacts

-- Puppetmaster: pup.maneuvers = "Fire,Fire,Wind" (up to 3). The next one to use, or nil: one whose count is short,
-- and only while there's room (under 3 up) or one up that isn't wanted (a 4th pushes the oldest off).
local MANEUVER_BUFF = { Fire = 300, Ice = 301, Wind = 302, Earth = 303, Thunder = 304, Water = 305, Light = 306, Dark = 307 }
engine.MANEUVERS = { 'Fire', 'Ice', 'Wind', 'Earth', 'Thunder', 'Water', 'Light', 'Dark' }
function engine.maneuver_picks(settings)
    local out = {}
    local raw = settings.pup and settings.pup.maneuvers or ''
    if type(raw) == 'table' then raw = table.concat(raw, ',') end      -- (config may hand back "a,b" as a list)
    for word in tostring(raw):gmatch('[^,]+') do
        local w = word:gsub('^%s+', ''):gsub('%s+$', ''):gsub('%s*[Mm]aneuver$', '')
        w = w:sub(1, 1):upper() .. w:sub(2):lower()
        if MANEUVER_BUFF[w] and #out < 3 then out[#out + 1] = w end
    end
    return out
end
function engine.maneuver_next(settings, buffs)
    local picks = engine.maneuver_picks(settings)
    if #picks == 0 then return nil end
    local want, have, total = {}, {}, 0
    for _, w in ipairs(picks) do want[w] = (want[w] or 0) + 1 end
    for _, b in ipairs(buffs or {}) do
        for el, id in pairs(MANEUVER_BUFF) do
            if b == id then have[el] = (have[el] or 0) + 1 total = total + 1 end
        end
    end
    local surplus = false
    for el, n in pairs(have) do if n > (want[el] or 0) then surplus = true end end
    if total >= 3 and not surplus then return nil end
    for _, w in ipairs(picks) do
        if (have[w] or 0) < want[w] then return w end
    end
    return nil
end

-- The jug item names this character has (inventory and wardrobes - /equip takes them from there), sorted.
local JUG_BAGS = { 0, 8, 10, 11, 12, 13, 14, 15, 16 }
function engine.jugs()
    local items, seen, out = require('vg_items'), {}, {}   -- (never resources.items: 5 MB, out of memory)
    for _, b in ipairs(JUG_BAGS) do
        for _, it in ipairs(windower.ffxi.get_items(b) or {}) do
            local r = type(it) == 'table' and it.id and it.id > 0 and items.get(it.id)
            if r and r.enl and r.enl:lower():find('^jugs? of') and not seen[r.en] then seen[r.en] = true out[#out + 1] = r.en end
        end
    end
    table.sort(out)
    return out
end

-- Before Call Beast / Bestial Loyalty: put the picked jug in the ammo slot. 'sent' = equipping now (the call waits
-- a moment), nil = go ahead (the jug is on, none is picked, or none is left: then the one equipped is used).
local jug_told = {}
local function jug_ready(ctx)
    local want = ctx.settings.bst and ctx.settings.bst.jug or ''
    if want == '' then return nil end
    local eq = windower.ffxi.get_items('equipment') or {}
    local cur = eq.ammo and eq.ammo > 0 and windower.ffxi.get_items(eq.ammo_bag or 0, eq.ammo)
    local r = cur and cur.id and require('vg_items').get(cur.id)
    if r and r.en:lower() == want:lower() then return nil end
    for _, n in ipairs(engine.jugs()) do
        if n:lower() == want:lower() then
            windower.send_command(('input /equip ammo "%s"'):format(n))
            ctx.state.busy_until = now() + 1.5
            return 'sent'
        end
    end
    if not jug_told[want] then
        jug_told[want] = true
        ctx.log(('No %s left: calling with the jug equipped'):format(want))
    end
    return nil
end

local function best_nuke(element, player, ready_only)
    for _, suffix in ipairs(nuke_tiers) do
        local spell = util.spell(element .. suffix)
        if spell and util.can_cast(spell, player)
            and (not ready_only or util.spell_ready(spell, player)) then
            return spell
        end
    end
    return nil
end

-- Ninja tools (1.3.0, CurePlease audit F23): Utsusemi needs Shihei (or Shikanofuda, the universal tool for
-- enhancing ninjutsu, only with NIN as the main job; Chonofuda is the enfeebling one and does nothing for Utsusemi).
-- Without them the game refuses the cast and it was tried again and again. A Toolbag in the bag isn't a tool: the
-- log says to open it. Logged once until the tools are back. Other spells: always true.
-- Names are looked up through vg_items (ids only), never require('resources').items: that table is the 5 MB item
-- list that ran the game out of memory (GitHub issues #2-#5).
local TOOLS = { ['Utsusemi: Ichi'] = true, ['Utsusemi: Ni'] = true, ['Utsusemi: San'] = true }
local tools_warned = false
local function in_inventory(name)
    local id = require('vg_items').id(name)
    if not id then return false end
    local list = windower.ffxi.get_items('inventory')
    for _, it in ipairs(type(list) == 'table' and list or {}) do
        if type(it) == 'table' and it.id == id and (it.count or 1) > 0 then return true end
    end
    return false
end
function engine.tools_ok(spell_name, player, log)
    if not TOOLS[spell_name] then return true end
    local nin = player.main_job == 'NIN'
    if in_inventory('Shihei') or (nin and in_inventory('Shikanofuda')) then
        tools_warned = false
        return true
    end
    if not tools_warned and log then
        tools_warned = true
        log((in_inventory('Toolbag (Shihe)') and 'Utsusemi: no Shihei left - open a Toolbag (Shihei)')
            or (nin and in_inventory('Toolbag (Shika)') and 'Utsusemi: no Shikanofuda left - open a Toolbag (Shikanofuda)')
            or 'Utsusemi: no Shihei (ninja tools) - not casting it')
    end
    return false
end

-- Is a shield in the off hand? true / false, or nil when it can't be told (then it isn't held against anything).
function engine.has_shield()
    local eq = windower.ffxi.get_items('equipment')
    if type(eq) ~= 'table' or eq.sub == nil then return nil end
    if eq.sub == 0 then return false end
    local it = windower.ffxi.get_items(eq.sub_bag or 0, eq.sub)
    local r = it and it.id and it.id ~= 0 and require('vg_items').get(it.id)
    if not r then return nil end
    return (r.shield_size or 0) > 0
end

-- Actions the game refused ("That action requires a shield.", "Unable to use job ability."): paused (10 minutes for
-- a missing shield / pet / weapon, 1 minute for a plain "unable") instead of retried every few seconds (his real game: Shield Bash while dual-wielding, 2026-10-17)
local refused = {}          -- action id -> time it may be tried again
local last_used             -- { id, label, t } the action engine's last command

local REFUSED = { [199] = { 'it needs a shield', 600 }, [215] = { 'it needs a pet', 600 },
                  [216] = { 'no ranged weapon equipped', 600 }, [307] = { 'it needs a two-handed weapon', 600 },
                  [40] = { "it can't be used in this area", 600 },
                  [87] = { 'the game says it is unable to use it', 60 }, [88] = { 'the game says it is unable to use it', 60 } }

function engine.on_message(actor_id, message_id, me)
    local r = REFUSED[message_id]
    if not r or actor_id ~= me or not last_used or now() - last_used.t > 4 then return nil end
    refused[last_used.id] = now() + r[2]
    local l = last_used
    last_used = nil
    return ('%s paused for %s: %s'):format(l.label, r[2] >= 120 and (math.floor(r[2] / 60) .. ' minutes') or (r[2] .. ' seconds'), r[1])
end

function engine.refused(id) return refused[id] and now() < refused[id] end

-- an Unbridled spell (Unbridled Learning first) or a Scholar's Addendum spell (Addendum first) is listed / tried: prep
local UNBRIDLED_OK = { unbridled = true, addendum = true }

------------------------------------------------------------------------
-- "Use these abilities first" (his request 2026-11-09: Mighty Guard with Diffusion, and the same for other spells):
--   pre       job abilities used on me right before the action, "Diffusion/Chain Affinity" ('none' = none)
--   pre_mode  go (a prep that isn't ready is left out) | wait (the action waits for it)
--   ub        an Unbridled spell's opener: learning | wisdom | either (Learning, or Wisdom while Learning is on recast)
------------------------------------------------------------------------
function engine.pre_names(a)
    local out = {}
    if (a.pre or '') == '' or tostring(a.pre):lower() == 'none' then return out end
    for _, n in ipairs(util.split(tostring(a.pre), '/')) do
        n = n:match('^%s*(.-)%s*$')
        if n ~= '' and n:lower() ~= 'none' then out[#out + 1] = n end
    end
    return out
end

local function prep_ready(ja, p)
    if ja.recast_id == 231 then                         -- Scholar stratagems: a charge left is enough
        local ok, strat = pcall(require, 'vg_strat')
        if ok and strat.charges then return strat.charges(p) > 0 end
    end
    return util.ability_ready(ja)
end

local waitlog = {}
local function note_wait(ctx, key, text)
    if waitlog[key] and now() - waitlog[key] < 60 then return end
    waitlog[key] = now()
    ctx.log(text)
end

-- One prep step per call (a /ja, then the 1.5 s wait the next tick keeps). 'sent' = a /ja was sent; 'wait' = the
-- action waits (the abilities below it get their turn meanwhile); nil = nothing (more) first, the action may go now.
local function prep(a, ctx, ja_set)
    local p = ctx.player
    local amnesia = ctx.amnesia(p)                        -- no job abilities: as if none were ready
    local function send(ja, key)
        ctx.use_ja(ja, '<me>')
        ctx.mark(key)
        last_used = { id = 'prep:' .. ja.en, label = ja.en, t = now() }
        ctx.log(('%s before %s'):format(ja.en, a.label))
        return 'sent'
    end
    -- an Unbridled spell: Unbridled Learning / Wisdom has to be up (it can't go without it). Checked before anything else
    -- is used, so Diffusion isn't spent while Learning is still on recast.
    local opener
    local sp = a.kind == 'ma' and util.spell(a.name)
    if sp and util.unbridled(sp) and not util.unbridled_up(p.buffs) then
        -- just used it: wait for the buff to show (the spell is never sent without it - after an interrupted or used-up
        -- Learning the spell went again on its own, which the game refuses: seen in the panel test 2026-11-09)
        if ctx.recently('prep:unbridled', 8) then return 'wait' end
        local ul, uw = util.ability('Unbridled Learning'), util.ability('Unbridled Wisdom')
        local pick = a.ub or 'learning'
        if amnesia then
        elseif pick ~= 'wisdom' and ul and ja_set[ul.id] and util.ability_ready(ul) then opener = ul
        elseif pick ~= 'learning' and uw and ja_set[uw.id] and util.ability_ready(uw) then opener = uw end
        if not opener then
            note_wait(ctx, a.id .. 'ub', ('%s waits for %s'):format(a.label,
                pick == 'wisdom' and 'Unbridled Wisdom' or pick == 'either' and 'Unbridled Learning or Wisdom' or 'Unbridled Learning'))
            return 'wait'
        end
    end
    -- a Scholar's Addendum spell (Reraise on RDM/SCH, Poisona, Sleep...): Addendum: White / Black first, by itself
    -- (without it the game refuses the spell: CharB sent Reraise every 11 s for 15 minutes, 2026-11-12)
    if sp and not opener and util.ADDENDUM[sp.en] and not util.has_buff(p.buffs, util.ADDENDUM[sp.en])
        and not util.can_cast(sp, p) and util.can_cast(sp, p, { addendum = true }) then
        if ctx.recently('prep:addendum', 8) then return 'wait' end
        local ad = util.ability(util.ADDENDUM[sp.en] == 401 and 'Addendum: White' or 'Addendum: Black')
        if not amnesia and ad and ja_set[ad.id] and prep_ready(ad, p) then return send(ad, 'prep:addendum') end
        note_wait(ctx, a.id .. 'addendum', ('%s waits for %s'):format(a.label, ad and ad.en or 'Addendum'))
        return 'wait'
    end
    -- the abilities picked to go first, in their order; with "wait for it" all of them have to be ready before any is used
    local todo = {}
    for _, name in ipairs(engine.pre_names(a)) do
        local ja = util.ability(name)
        -- (an ability I don't have right now - another sub job - is left out)
        if ja and ja.en:lower() ~= tostring(a.name):lower() and ja_set[ja.id] then
            local up = (ja.status and util.has_buff(p.buffs, ja.status)) or ctx.recently('prep:' .. ja.en, 8)
            if not up then
                if not amnesia and not engine.refused('prep:' .. ja.en) and prep_ready(ja, p) then
                    todo[#todo + 1] = ja
                elseif a.pre_mode == 'wait' then
                    note_wait(ctx, a.id .. ja.en, ('%s waits for %s'):format(a.label, ja.en))
                    return 'wait'
                end
            end
        end
    end
    if todo[1] then return send(todo[1], 'prep:' .. todo[1].en) end
    if opener then return send(opener, 'prep:unbridled') end
    return nil
end
engine.prep = prep

-- What the game's own data says an ability needs (checked 2026-11-13/14 against BG Wiki: Saber Dance, Fan Dance,
-- Climactic Flourish): TP for dances, MP for blood pacts, no Waltz under Saber Dance, no Samba under Fan Dance, a
-- finishing move for a Flourish. Before, these were sent, refused by the game, and paused for a minute.
local FINISHING = { 381, 382, 383, 384, 385, 588 }
function engine.ja_rules_ok(ja, p)
    local v = p.vitals or {}
    if (ja.tp_cost or 0) > 0 and (v.tp or 0) < ja.tp_cost and not util.has_buff(p.buffs, util.buff_id('Trance')) then return false end
    if ja.prefix == '/pet' and (ja.mp_cost or 0) > (v.mp or 0) then return false end
    if ja.type == 'Waltz' and util.has_buff(p.buffs, 410) then return false end
    if ja.type == 'Samba' and util.has_buff(p.buffs, 411) then return false end
    if type(ja.type) == 'string' and ja.type:find('^Flourish') then
        local fm = false
        for _, id in ipairs(FINISHING) do if util.has_buff(p.buffs, id) then fm = true break end end
        if not fm and not dancer.grand_pas(p.buffs) then return false end
    end
    return true
end

function engine.available(action, player, ja_set)
    ja_set = ja_set or ability_set()
    if action.shield and engine.has_shield() == false then return false end
    if action.kind == 'ja' or action.kind == 'roll' then
        local ja = util.ability(action.name)
        return ja ~= nil and ja_set[ja.id] == true
    elseif action.kind == 'ma' then
        return util.can_cast(util.spell(action.name), player, UNBRIDLED_OK)
    elseif action.kind == 'nuke' then
        for _, el in ipairs(action.name) do
            if best_nuke(el, player, false) then return true end
        end
        return false
    elseif action.kind == 'ra' then
        return true
    elseif action.kind == 'ready' then                 -- (a Beastmaster with Ready / Sic)
        return player.main_job == 'BST' and (ja_set[251] or ja_set[72]) == true
    elseif action.kind == 'rage' or action.kind == 'ward' then   -- (a Summoner)
        return player.main_job == 'SMN'
    elseif action.kind == 'maneuvers' or action.kind == 'pup_mp' then   -- (a Puppetmaster)
        return player.main_job == 'PUP'
    elseif action.kind == 'run' then                   -- (a Rune Fencer: runes by element, barspell - vg_rune)
        return player.main_job == 'RUN'
    end
    return false
end

-- All actions this character can use, with their on/off state.
-- The job's actions in this profile's priority order (MMOMinion-style Skill Manager: top first). Actions the
-- profile hasn't placed keep the job's order after the placed ones.
function engine.ordered(job, profile)
    local list = jobs.actions_for(job)
    local order = profile and profile.order
    if not order or #order == 0 then return list end
    local rank = {}
    for i, id in ipairs(order) do rank[id] = i end
    local out = {}
    for i, a in ipairs(list) do out[i] = a end
    local base = {}
    for i, a in ipairs(list) do base[a.id] = i end
    table.sort(out, function(x, y)
        local rx, ry = rank[x.id] or (1000 + base[x.id]), rank[y.id] or (1000 + base[y.id])
        return rx < ry
    end)
    return out
end

-- Move an action: up | down | top | bottom, or reset the whole order.
function engine.move(job, profile, id, how)
    if how == 'reset' then profile.order = nil return true end
    local ids = {}
    for _, a in ipairs(engine.ordered(job, profile)) do ids[#ids + 1] = a.id end
    local at
    for i, x in ipairs(ids) do if x == id then at = i end end
    if not at then return false end
    local to = ({ up = at - 1, down = at + 1, top = 1, bottom = #ids })[how]
    if not to then return false end
    to = math.max(1, math.min(#ids, to))
    table.remove(ids, at)
    table.insert(ids, to, id)
    profile.order = ids
    return true
end

-- The action with this profile's threshold changes on top of the job's defaults.
function engine.effective(a, profile)
    local o = profile and profile.opts and profile.opts[a.id]
    if not o then return a end
    local t = {}
    for k, v in pairs(o) do t[k] = v end
    return setmetatable(t, { __index = a })
end

local LIMITS = { 'party_below', 'hpp_below', 'mpp_below', 'mpp_above', 'tp_min', 'tp_max', 'pet_hpp_below', 'pet_mpp_below' }

-- All actions this character can use, with their on/off state and editable thresholds.
function engine.list(profile, player)
    local out = {}
    local ja_set = ability_set()
    for _, a in ipairs(engine.ordered(player.main_job, profile)) do
        if engine.available(a, player, ja_set) then
            local e = engine.effective(a, profile)
            local limits = {}
            for _, k in ipairs(LIMITS) do
                if a[k] ~= nil or e[k] ~= nil then limits[#limits + 1] = { k = k, v = e[k], d = a[k] } end
            end
            limits[#limits + 1] = { k = 'cooldown', v = e.cooldown or 5, d = a.cooldown or 5 }
            limits[#limits + 1] = { k = 'when', v = e.when, d = a.when }
            local label = a.label
            if a.kind == 'ready' then                 -- "Pet move 1: Foot Kick (1 charge)" while a pet is out
                local mv = pet_moves()[a.name]
                label = mv and ('%s: %s (%d charge%s)'):format(a.label, mv.en, mv.mp_cost or 1, (mv.mp_cost or 1) == 1 and '' or 's')
                    or (a.label .. (#pet_moves() > 0 and ': this pet has no such move' or ' (call a pet to see its moves)'))
            elseif a.kind == 'rage' or a.kind == 'ward' then   -- "Rage pact 1: Predator Claws (164 MP)" with an avatar out
                local list = pacts(a.kind)
                local bp = list[a.name]
                label = bp and ('%s: %s (%d MP)'):format(a.label, bp.en, bp.mp_cost or 0)
                    or (a.label .. (#list > 0 and ': this avatar has no such pact' or ' (summon an avatar to see its pacts)'))
            end
            local row = { id = a.id, label = label, group = a.group, on = engine.enabled(a, profile), limits = limits, custom = a.custom or nil }
            row.owned = engine.owner and engine.owner(a) or nil      -- "handled by the Buffs tab / EasyFarm's ... list"

            if a.kind ~= 'roll' then              -- "use these first": the app's First: chips
                row.pre = engine.pre_names(e)
                row.pre_d = engine.pre_names(a)
                row.pre_mode = e.pre_mode or 'go'
                local sp = a.kind == 'ma' and util.spell(a.name)
                if sp and util.unbridled(sp) then row.ub = e.ub or 'learning' end
            end
            out[#out + 1] = row
        end
    end
    return out
end

function engine.enabled(action, profile)
    local t = profile.toggles[action.id]
    if t ~= nil then return t end
    return jobs.default_on(action, profile.role)
end

------------------------------------------------------------------------
-- Conditions
------------------------------------------------------------------------
local function member_by_name(ctx, name)
    for _, m in ipairs(ctx.party_members(20)) do
        if m.name:lower() == name:lower() then return m end
    end
end

local function resolve_target(a, ctx)
    local p = ctx.player
    if a.target == '{leader}' then
        local leader = ctx.settings.leader
        if leader == '' or leader:lower() == p.name:lower() then return '<me>', p.buffs end
        local m = member_by_name(ctx, leader)
        -- (not on a KO'd leader: CharB sent Refresh III to CharA every 8 s after he died, 2026-11-12)
        if not m or (m.hpp or 1) <= 0 then return nil end
        return m.name, ctx.buffs_of(m, p)
    elseif a.target == 'lowest' then
        local worst
        for _, m in ipairs(ctx.party_members(20)) do
            if m.hpp > 0 and (not worst or m.hpp < worst.hpp) then worst = m end
        end
        if not worst then return nil end
        if worst.name == p.name then return '<me>', p.buffs end
        return worst.name, ctx.buffs_of(worst, p)
    elseif a.target == 'ailing' then                 -- Healing Waltz: who carries an ailment it removes (vg_dancer)
        local who, bl = dancer.ailing(ctx)
        return who, bl
    elseif a.target == '<t>' then
        if p.status ~= 1 then return nil end
        local t = windower.ffxi.get_mob_by_target('t')
        if not t or t.hpp == 0 or util.dist(t) > 21 then return nil end
        return '<t>', nil, t
    elseif a.target == '<bt>' then
        local bt = ctx.battle_target()
        if not bt or util.dist(bt) > 21 then return nil end
        return '<bt>', nil, bt
    end
    return '<me>', p.buffs
end

local function lowest_party_hpp(ctx)
    local low = 101
    for _, m in ipairs(ctx.party_members(20)) do
        if m.hpp > 0 and m.hpp < low then low = m.hpp end
    end
    return low
end

local function buff_up(a, buffs)
    if not buffs then return false end
    if a.buff_ids then
        for _, id in ipairs(a.buff_ids) do
            if util.has_buff(buffs, id) then return true end
        end
        return false
    end
    if a.buff_any then
        for _, name in ipairs(a.buff_any) do
            if util.has_buff(buffs, util.buff_id(name)) then return true end
        end
        return false
    end
    local id
    if a.buff then
        id = util.buff_id(a.buff)
    elseif a.kind == 'ma' then
        local spell = util.spell(a.name)
        id = spell and spell.status
    elseif a.kind == 'roll' then
        id = util.buff_id(a.name)
    end
    -- (1.19.3: Addendum: White / Black is Light / Dark Arts plus more - with it up, Light / Dark Arts must not be used:
    -- the game refuses it, and the "Light Arts" ability was sent every 5 s for 25 minutes)
    if id == 358 and util.has_buff(buffs, 401) then return true end
    if id == 359 and util.has_buff(buffs, 402) then return true end
    return id ~= nil and util.has_buff(buffs, id)
end

-- Can pets be called in this zone? (res.zones' can_pet; unknown zones count as yes)
function engine.pets_allowed()
    local info = windower.ffxi.get_info()
    local z = info and info.zone and require('resources').zones[info.zone]
    if not z then return true end
    return z.can_pet == true
end

-- The weapon skill coming next: this character's weapon skill chain (vg_wschain) or the Job tab's weapon skill.
local function next_ws(ctx)
    local c = package.loaded.vg_wschain
    local list = c and c.list and ctx.state and c.list() or {}
    return tostring(#list > 0 and list[c.step()] or (ctx.settings.ws or {}).name or '')
end
local function in_list(list, name)
    for _, n in ipairs(list) do if n:lower() == name:lower() then return true end end
    return false
end

local function conditions_ok(a, ctx)
    local p, v = ctx.player, ctx.player.vitals
    local w = a.when
    if w == 'engaged' and p.status ~= 1 then return false end
    if w == 'combat' and not ctx.party_engaged(p) then return false end
    if w == 'idle' and (p.status ~= 0 or ctx.party_engaged(p)) then return false end
    if a.hpp_below and v.hpp >= a.hpp_below then return false end
    -- (2.5: MP tools such as Convert wait out an emergency - vg_heal.panic, when the heal module is loaded)
    if a.no_panic and package.loaded.vg_heal and package.loaded.vg_heal.panic() then return false end
    if a.hpp_above and v.hpp <= a.hpp_above then return false end      -- (Berserk and the like: not while hurt)
    if a.need_buff and not util.has_buff(p.buffs, util.buff_id(a.need_buff)) then return false end   -- Cooldown: Overload
    if a.maneuver and #engine.maneuver_picks(ctx.settings) > 0 then return false end   -- (1.10.0: the picked set decides)
    -- Vallation / Valiance / Pflug work off the runes up: all of them (three as RUN), so normal dispels can't take the
    -- ward and it cuts the most (1.12.2: one rune of any element was enough before)
    if a.need_rune and rune.count(p.buffs) < math.max(1, rune.max(p)) then return false end
    if (a.run_gate or a.after_flash or a.near_min or a.run_gap or a.five_min) and not rune.gate(a, ctx) then return false end
    if a.avatar then                                                   -- a blood pact belongs to one avatar
        local pet = windower.ffxi.get_mob_by_target('pet')
        if not pet or pet.name ~= a.avatar then return false end
    end
    if a.mpp_below and v.mpp >= a.mpp_below then return false end
    if a.mpp_above and v.mpp <= a.mpp_above then return false end
    if a.tp_min and v.tp < a.tp_min then return false end
    if a.tp_max and v.tp >= a.tp_max then return false end
    if a.party_below and lowest_party_hpp(ctx) >= a.party_below then return false end
    -- Dancer (1.7.0, vg_dancer): finishing moves held, several hurt at once (Divine Waltz), buffs that rule it out
    if a.party_above and lowest_party_hpp(ctx) < a.party_above then return false end    -- (Saber Dance: not while someone needs a Waltz)
    if a.fm_min and dancer.fm(p) < a.fm_min then return false end
    if a.fm_max and dancer.fm(p) > a.fm_max then return false end
    if a.need_tp and (v.tp or 0) < a.need_tp and not util.has_buff(p.buffs, util.buff_id('Trance')) then return false end
    if a.ws_not and in_list(a.ws_not, next_ws(ctx)) then return false end
    if a.hurt_min and dancer.hurt_count(ctx, a.party_below or 75, a.reach or 10) < a.hurt_min then return false end
    for _, b in ipairs(a.skip_buffs or {}) do
        if util.has_buff(p.buffs, util.buff_id(b)) then return false end
    end
    -- ...or one of these actions was just used (its buff icon takes a moment to show: Building Flourish went right after
    -- Climactic in the test, which takes every finishing move)
    for _, id in ipairs(a.skip_acts or {}) do
        if ctx.recently('act:' .. id, 4) then return false end
    end
    if a.no_pld and ctx.pld_in_party and ctx.pld_in_party(p) then return false end
    if a.geo_next then                                            -- Blaze of Glory: only right before a Geo spell
        local g = ctx.settings.geo or {}
        local sp = (g.geo or '') ~= '' and util.spell(g.geo)
        if not ctx.settings.modules.geo or not sp or not util.spell_ready(sp, p) or ctx.silenced(p) then return false end
        if util.has_buff(p.buffs, 569) then return false end       -- (already up: the luopan goes next)
        if util.targets(sp, 'Enemy') then                       -- enemy bubbles always go on the mob
            local bt = ctx.battle_target()
            if not bt or util.dist(bt) > 21.5 then return false end     -- no mob, or out of casting range
        end
        -- 1.19.5: not before the luopan itself may go down (it was used on a mob still being pulled in)
        local sup = package.loaded.vg_support
        if sup and sup.geo_wait and sup.geo_wait(p, sp) then return false end
    end
    if a.pet_hpp_below then                                       -- e.g. Life Cycle only for a luopan running low
        local pet = windower.ffxi.get_mob_by_target('pet')
        if not pet or (pet.hpp or 100) >= a.pet_hpp_below then return false end
    end
    if a.pet then
        local pet = windower.ffxi.get_mob_by_target('pet')
        if a.pet == 'none' and pet then return false end
        -- calling a pet where pets aren't allowed (towns: the game's can_pet) was retried every few seconds - seen on
        -- his PUP in Aht Urhgan Whitegate, 2026-10-18
        if a.pet == 'none' and not engine.pets_allowed() then return false end
        if a.pet == 'present' and not pet then return false end
    end
    return true
end

------------------------------------------------------------------------
-- Execution
------------------------------------------------------------------------
local function try(a, ctx, ja_set, profile)
    local p = ctx.player
    ja_set = ja_set or ability_set()
    if ctx.recently('act:' .. a.id, a.cooldown or 5) then return false end
    if not conditions_ok(a, ctx) then return false end

    local target, buffs, mob = resolve_target(a, ctx)
    if not target then return false end
    -- a Step: only within reach (melee), and only while its Daze on this mob needs it (vg_dancer: under level 10, or
    -- about to run out) - a capped Daze gives one finishing move and costs 100 TP
    if a.step then
        if not mob or util.dist(mob) - (mob.model_size or 0) > (a.reach or 4) then return false end
        local other_on = false
        if a.after_step and profile then
            for _, o in ipairs(engine.ordered(p.main_job, profile)) do
                if o.id == a.after_step[1] then other_on = engine.enabled(o, profile) break end
            end
        end
        if not dancer.step_wanted(a, mob.id, dancer.fm(p), other_on) then return false end
        -- the 100 TP it costs never come out of a weapon skill that is ready (held for a skillchain, say; 1.13.0)
        local set, tp = ctx.settings, p.vitals.tp or 0
        local need = math.max(1000, tonumber((set.ws or {}).tp) or 1000)
        if set.modules.ws and tp >= need and tp - 100 < need and not util.has_buff(p.buffs, util.buff_id('Trance')) then return false end
        -- (Presto does nothing for a Daze that is already at its top level: kept for the next Step)
        if a.pre == 'Presto' and dancer.level(a.name, mob.id) >= dancer.MAX_LEVEL then a = setmetatable({ pre = 'none' }, { __index = a }) end
    end
    if a.once and mob and ctx.state.action_once[a.id] == mob.id then return false end
    if (a.buff or a.buff_any or a.kind == 'roll' or (a.kind == 'ma' and buffs)) and buff_up(a, buffs) then
        -- 1.19.6: a party-area buff on me (Protectra V...) is up on me, but a party member close by lacks it: cast it
        local sp = a.kind == 'ma' and buffs == p.buffs and util.party_area_buff(a.name) and util.spell(a.name)
        local id = sp and (a.buff and util.buff_id(a.buff) or sp.status)
        if not (id and ctx.party_members and ctx.buffs_of and #util.area_missing(p, id, ctx.party_members, ctx.buffs_of) > 0) then
            return false
        end
    end

    local done = false
    if a.kind == 'roll' and ctx.roll_in_range and not ctx.roll_in_range(p) then
        ctx.roll_approach(p)                       -- rolls only reach party members close by
        return false
    end
    if a.kind == 'ja' or a.kind == 'roll' then
        if ctx.amnesia(p) then return false end
        local ja = util.ability(a.name)
        if not util.ability_ready(ja) then return false end
        if not engine.ja_rules_ok(ja, p) then return false end
        -- Crooked Cards right before the chosen roll (AutoCOR's option): a stronger roll
        if a.kind == 'roll' and ctx.crooked and ctx.crooked(a.name, p) then return true end
        if a.kind == 'ja' then local pre = prep(a, ctx, ja_set) if pre then return pre == 'sent' end end
        if a.jug and jug_ready(ctx) == 'sent' then return true end
        done = ctx.use_ja(ja, target)
        if done then ctx.log(a.label) end
    elseif a.kind == 'ma' then
        if ctx.silenced(p) then return false end
        local spell = util.spell(a.name)
        if not util.spell_ready(spell, p, UNBRIDLED_OK) then return false end
        if not engine.tools_ok(spell.en, p, ctx.log) then return false end   -- (Utsusemi: only with ninja tools)
        local pre = prep(a, ctx, ja_set) if pre then return pre == 'sent' end
        done = ctx.cast(spell, target, a.label)
    elseif a.kind == 'nuke' then
        if ctx.silenced(p) then return false end
        for _, el in ipairs(a.name) do
            local spell = best_nuke(el, p, true)
            if spell then
                local pre = prep(a, ctx, ja_set) if pre then return pre == 'sent' end
                done = ctx.cast(spell, target, 'free nuke')
                break
            end
        end
    elseif a.kind == 'ready' then
        if ctx.amnesia(p) then return false end
        local pet = windower.ffxi.get_mob_by_target('pet')
        local mv = pet_moves()[a.name]
        if not pet or pet.status ~= 1 or not mv then return false end      -- (only while the pet fights)
        if ready_charges() < (mv.mp_cost or 1) then return false end
        done = ctx.use_ja(mv, '<me>')
        if done then ctx.log(('Pet move %d: %s'):format(a.name, mv.en)) end
    elseif a.kind == 'rage' or a.kind == 'ward' then
        if ctx.amnesia(p) then return false end
        local bp = pacts(a.kind)[a.name]
        if not bp or not windower.ffxi.get_mob_by_target('pet') then return false end
        if not util.ability_ready(bp) then return false end                 -- (the Rage / Ward timer)
        if ((p.vitals or {}).mp or 0) < (bp.mp_cost or 0) then return false end
        local enemy = util.targets(bp, 'Enemy') and true or false      -- (resources gives targets as a set of names)
        if enemy and not (mob or (ctx.battle_target and ctx.battle_target())) then return false end
        if not enemy and bp.status and util.has_buff(buffs or p.buffs, bp.status) then return false end   -- (a Ward buff still up)
        done = ctx.use_ja(bp, enemy and '<bt>' or '<me>')
        if done then ctx.log(('%s: %s'):format(a.label, bp.en)) end
    elseif a.kind == 'maneuvers' then
        if ctx.amnesia(p) then return false end
        local el = engine.maneuver_next(ctx.settings, p.buffs)
        local ja = el and util.ability(el .. ' Maneuver')
        if not ja or not util.ability_ready(ja) then return false end
        done = ctx.use_ja(ja, '<me>')
        if done then ctx.log(el .. ' Maneuver (picked set: ' .. table.concat(engine.maneuver_picks(ctx.settings), ', ') .. ')') end
    elseif a.kind == 'pup_mp' then
        -- (1.11.1, his ask 2026-12-28: "something that checks the MP of pup pets, there is a trick to dismiss the pet and
        -- resummon it to regain the full mp"). BG Wiki (Deactivate / Activate): "If Deactivate is used when your automaton
        -- is at full HP, the reuse timer on Activate will be set to 0:00" - so: automaton MP low + its HP full (or
        -- Activate ready anyway) -> Deactivate, then Activate at once: a fresh automaton with full MP. Never with HP
        -- short of full and Activate on its 20-minute timer (no puppet for 20 minutes). The automaton's MP comes from
        -- the game's pet status packet (0x068, read only: state.pet_mp); a melee automaton with no MP (always 0) is left alone.
        local st = ctx.state
        local pet = windower.ffxi.get_mob_by_target('pet')
        local act = util.ability('Activate')
        if not pet then
            if not (st.pup_reactivate and now() < st.pup_reactivate) then return false end
            if not (act and util.ability_ready(act)) or not engine.pets_allowed() then return false end
            done = ctx.use_ja(act, '<me>')
            if done then st.pup_reactivate = nil ctx.log('Activate: the automaton is back with full MP') end
        else
            local pm = st.pet_mp
            local below = tonumber(a.pet_mpp_below) or 25
            if not pm or now() - pm.at > 10 or pm.index ~= pet.index or (pm.max or 0) <= 0 or pm.mpp >= below then return false end
            local deact = util.ability('Deactivate')
            if not (deact and util.ability_ready(deact)) then return false end
            local full = (pet.hpp or 0) >= 100
            if not full and not (act and util.ability_ready(act)) then return false end
            done = ctx.use_ja(deact, '<me>')
            if done then
                st.pup_reactivate = now() + 15
                ctx.log(('Automaton MP %d%%: Deactivate %s, then Activate for full MP'):format(pm.mpp,
                    full and "at full HP (Activate's timer resets)" or '(Activate is ready)'))
            end
        end
    elseif a.kind == 'run' then
        done = rune.try(a, ctx)
    elseif a.kind == 'ra' then
        local pre = prep(a, ctx, ja_set) if pre then return pre == 'sent' end
        windower.send_command('input /ra <t>')
        ctx.state.busy_until = now() + 2.5
        done = true
    end

    if done then
        last_used = { id = a.id, label = a.label, t = now() }
        ctx.mark('act:' .. a.id)
        if a.once and mob then ctx.state.action_once[a.id] = mob.id end
    end
    return done
end

-- filter(a) -> bool selects which actions this pass may run.
function engine.run(ctx, profile, filter)
    if not ctx.settings.modules.actions or not profile then return false end
    -- only what this job / sub job / level can use now: a toggle left on from another sub job (Warcry from /WAR while
    -- /DNC) would otherwise be tried, since an ability the character doesn't have has no recast and looks ready
    local ja_set = ability_set()
    for _, a in ipairs(engine.ordered(ctx.player.main_job, profile)) do
        -- Nightingale / Troubadour / Marcato belong to the songs while Songs is on (NiTro right before the songs, Marcato
        -- right before its song): used on their own they went off at random and the songs missed them (2026-10-18)
        local songs_own = a.songs_managed and ctx.settings.modules.songs and (ctx.settings.songs.list or '') ~= ''
        -- one owner per spell: the same spell ticked on the Buffs tab (same target) or switched on in one of EasyFarm's
        -- lists while it farms is left to that feature (his log 2026-11-10..14: Haste II on the leader, Reraise, Aquaveil,
        -- Auspice from both the Job tab and the Buffs tab; White Wind from the Job tab and EasyFarm's Healing list)
        local owned = engine.owner and engine.owner(a)
        -- reactive actions (COR Quick Draw, 1.2.0) are used by their own feature when the thing they answer happens
        -- (vg_support.quick_draw), never from this list: the toggle only says whether that feature may use it
        if not a.reactive and not songs_own and not owned and (not filter or filter(a)) and engine.enabled(a, profile) and not engine.refused(a.id)
            and engine.available(a, ctx.player, ja_set) then
            -- ws_auto: switched on by hand it goes before any weapon skill, by itself only before the ones it suits (1.13.0)
            local suits = not a.ws_auto or profile.toggles[a.id] == true or in_list(a.ws_auto, next_ws(ctx))
            if suits and try(engine.effective(a, profile), ctx, ja_set, profile) then return true end
        end
    end
    return false
end

------------------------------------------------------------------------
-- Phantom Roll: remember the last roll and its total.
------------------------------------------------------------------------
function engine.note_roll(name, value)
    if name == 'Double-Up' then name = engine.current_roll end
    if not name then return end
    engine.current_roll = name
    engine.last_roll = { name = name, value = value, time = now() }
end

-- Double-Up decisions (lucky / 11 / Snake Eye / Fold / bust odds) live in vg_support.lua.

return engine
