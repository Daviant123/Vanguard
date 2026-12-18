--[[
Vanguard: session stats per character (series 2 round 1, 2026-10-15). Paid automation suites (MMOMinion, the
DreamBot / TriBot / OSBot script clients) all show live per-session numbers - experience per hour, kills, deaths -
so you can see at a glance whether a camp or a party setup is worth it. Vanguard Control shows them for every
character on the Team tab.

Counted from the game's own messages (Windower 'action message' event), nothing is sent to the game:
  XP       8 / 105 / 253 "gains N experience points" (- 10 "loses N")
  Limit    371 / 372 "gains N limit points"
  CP       718 / 735 "gains N capacity points"
  Kills    a mob falls / is defeated (6, 20, 97, 113, 406, 605, 646) by someone in the party, once per mob - and,
           since his real game still showed 0 kills after 0.56.1 (2026-10-17, limit points counted, kills not), also
           seen directly: a mob our party has claimed that reaches 0 % HP / falls dead (or vanishes from 5 % or less)
           counts, whatever message the game sent. The message ids seen for those mobs are kept (stats.get().msgs)
           so the real kill message can be read from the app.
  Deaths   this character goes from alive to KO'd
  Combat   (Phase 2 item 2.8, //vg report) skillchains made / tried by the party, magic bursts (cast by Vanguard,
           landed "Magic Burst!", most in one skillchain), dispels landed / tried, and how many of our spells on
           mobs were resisted. Read from the game's action event (stats.on_action), nothing is sent.
           A "try" is a party weapon skill landing on a mob within 10 s of another one there (one that could close a
           skillchain); "made" is the game's skillchain effect.
//vg stats reset (the app's Reset button) starts a new session.
]]

local stats = {}
local S, state, h

local function now() return os.time() end

local s = { since = now(), exp = 0, lp = 0, cp = 0, kills = 0, deaths = 0 }
local seen_kill = {}       -- mob id -> time counted
local watch = {}           -- mob id -> { hpp, name } for mobs our party is fighting (kills seen directly)
local msgs_seen = {}       -- message ids that named a watched mob (newest last), for diagnosing
local was_dead = false

-- Combat report (2.8): counters, and our cast-time samples (Fast Cast learned from the game's own timing)
local function clock() return os.clock() end
local function new_combat()
    return { chains_made = 0, chains_tried = 0, burst_cast = 0, burst_landed = 0, burst_most = 0,
             dispel_tried = 0, dispel_landed = 0, resists = 0 }
end
local c = new_combat()
local last_ws = {}         -- mob id -> clock() of the party's last weapon skill landing on it
local cast_start = nil     -- { id = spell id, at = clock() } our cast that began
local fc_samples = {}      -- 1 - (real cast time / base cast time), newest last

-- After-cast gaps (CurePlease audit 1.4, measuring only): seconds from our cast finishing to the game accepting our
-- next action (the next cast beginning, ability, weapon skill or item), when that came within 10 s. Kept for the
-- session so the after-cast wait (cast.tail) can later be set from real numbers: //vg stats shows them.
local gap = { n = 0, sum = 0, min = nil, max = nil, last = nil }

function stats.note_gap(secs)
    secs = tonumber(secs)
    if not secs or secs < 0 then return end
    gap.n, gap.sum, gap.last = gap.n + 1, gap.sum + secs, secs
    if not gap.min or secs < gap.min then gap.min = secs end
    if not gap.max or secs > gap.max then gap.max = secs end
end

-- nil before the first gap; else { n, avg, min, max, last } in seconds
function stats.cast_gap()
    if gap.n == 0 then return nil end
    return { n = gap.n, avg = gap.sum / gap.n, min = gap.min, max = gap.max, last = gap.last }
end

function stats.reset()
    s = { since = now(), exp = 0, lp = 0, cp = 0, kills = 0, deaths = 0 }
    seen_kill = {}
    gap = { n = 0, sum = 0, min = nil, max = nil, last = nil }
    c, last_ws = new_combat(), {}
end

-- Combat report counters (2.8). stats.count('dispel_tried') / stats.count('burst_cast', 1) ...
function stats.count(key, n)
    if c[key] == nil then return end
    c[key] = c[key] + (tonumber(n) or 1)
end
-- the most bursts made inside one skillchain's window
function stats.most_bursts(n)
    n = tonumber(n) or 0
    if n > c.burst_most then c.burst_most = n end
end
function stats.combat()
    local out = {}
    for k, v in pairs(c) do out[k] = v end
    return out
end

local function pct(a, b) return b > 0 and math.floor(a * 100 / b + 0.5) or 0 end
-- the //vg report lines (also under //vg stats)
function stats.report_lines()
    local fc = stats.fast_cast()
    return {
        ('Skillchains: %d made of %d tried (%d%%)'):format(c.chains_made, c.chains_tried, pct(c.chains_made, c.chains_tried)),
        ('Magic bursts: %d cast, %d landed as a burst, most in one skillchain: %d%s'):format(c.burst_cast, c.burst_landed,
            c.burst_most, fc and (', Fast Cast seen %d%%'):format(math.floor(fc * 100 + 0.5)) or ''),
        ('Dispels: %d landed of %d tried (%d%%)'):format(c.dispel_landed, c.dispel_tried, pct(c.dispel_landed, c.dispel_tried)),
        ('Our spells on mobs resisted: %d'):format(c.resists),
    }
end

-- Fast Cast as seen from our own casts (0 to 0.8; nil before 3 casts were timed): base cast time vs. the time from
-- "casting begins" to the spell going off. Only spells of 2 s or more count (short ones are too noisy).
function stats.fast_cast()
    if #fc_samples < 3 then return nil end
    local sum = 0
    for _, v in ipairs(fc_samples) do sum = sum + v end
    return math.max(0, math.min(0.8, sum / #fc_samples))
end

local BURST_MSGS = { [252] = true, [265] = true, [268] = true, [269] = true, [271] = true, [272] = true, [274] = true,
                     [275] = true, [379] = true, [650] = true, [747] = true, [748] = true, [749] = true, [750] = true,
                     [751] = true, [752] = true, [753] = true, [754] = true, [755] = true, [803] = true, [804] = true }
local RESIST_MSGS = { [85] = true, [284] = true, [653] = true, [654] = true, [655] = true, [656] = true }


-- one kill per mob, whichever way it was seen
local function count_kill(id, mob)
    watch[id] = nil
    local t = seen_kill[id]
    if t and now() - t <= 60 then return end
    seen_kill[id] = now()
    s.kills = s.kills + 1
    if stats.kill_hook then pcall(stats.kill_hook, mob or { id = id, name = '' }) end   -- farming's mob report
end

function stats.get()
    return { since = s.since, secs = math.max(1, now() - s.since), exp = s.exp, lp = s.lp, cp = s.cp,
             kills = s.kills, deaths = s.deaths, msgs = #msgs_seen > 0 and table.concat(msgs_seen, ',') or nil,
             combat = stats.combat() }
end

local KILL = { [6] = true, [20] = true, [97] = true, [113] = true, [406] = true, [605] = true, [646] = true }

local function party_ids()
    local ids = {}
    local p = windower.ffxi.get_party() or {}
    for _, k in ipairs({ 'p0', 'p1', 'p2', 'p3', 'p4', 'p5' }) do
        local m = p[k]
        if m and m.mob and m.mob.id then ids[m.mob.id] = true end
    end
    return ids
end

-- Windower 'action message': (actor_id, target_id, actor_index, target_index, message_id, param_1, param_2, param_3)
function stats.on_message(actor_id, target_id, message_id, p1, p2)
    local player = windower.ffxi.get_player()
    if not player then return end
    local me = player.id
    if actor_id == me and stats.chain_hook then
        -- chains (farming): 253 "EXP chain #p2", 735 "Capacity chain #p1", 372 "Limit chain #p2"; 8 / 718 / 371: no chain
        local chain = ({ [253] = tonumber(p2), [735] = tonumber(p1), [372] = tonumber(p2), [8] = 0, [718] = 0, [371] = 0 })[message_id]
        if chain then pcall(stats.chain_hook, chain) end
    end
    if actor_id == me then
        if message_id == 8 or message_id == 253 then s.exp = s.exp + (tonumber(p1) or 0)
        elseif message_id == 105 then s.exp = s.exp + (tonumber(p2) or 0)
        elseif message_id == 10 then s.exp = s.exp - (tonumber(p1) or 0)
        elseif message_id == 371 or message_id == 372 then s.lp = s.lp + (tonumber(p1) or 0)
        elseif message_id == 718 then s.cp = s.cp + (tonumber(p1) or 0)
        elseif message_id == 735 then s.cp = s.cp + (tonumber(p2) or 0)
        end
    end
    if KILL[message_id] and target_id then
        local mob = windower.ffxi.get_mob_by_id(target_id)
        local ids = party_ids()
        local by_party = ids[actor_id] or (mob and mob.claim_id and ids[mob.claim_id])
        -- (the mob may already be gone by the time the kill message arrives: then our party's word is enough)
        if (mob and mob.is_npc and mob.spawn_type == 16 and by_party) or (not mob and ids[actor_id]) then
            count_kill(target_id, mob or { id = target_id, name = (watch[target_id] or {}).name or '' })
        end
    end
    if target_id and watch[target_id] and message_id then
        msgs_seen[#msgs_seen + 1] = tostring(message_id)
        while #msgs_seen > 12 do table.remove(msgs_seen, 1) end
    end
end

-- Every action (Windower 'action' event): the combat report's counts and the Fast Cast samples.
function stats.on_action(act, player, res)
    if type(act) ~= 'table' or not player then return end
    local first = act.targets and act.targets[1]
    local fa = first and first.actions and first.actions[1]
    local util = require('vg_util')
    local ids = party_ids()
    ids[player.id] = true
    -- skillchains: the game's skillchain effect on a weapon skill (or a spell: Immanence) of the party
    if fa and ids[act.actor_id] and (act.category == 3 or act.category == 4) then
        local made = fa.has_add_effect and util.skillchain_by_msg[fa.add_effect_message]
        if act.category == 3 and require('vg_wschain').landed(act) then
            local t = clock()
            if made or (last_ws[first.id] and t - last_ws[first.id] <= 10) then c.chains_tried = c.chains_tried + 1 end
            last_ws[first.id] = t
            if made then c.chains_made = c.chains_made + 1 end
        elseif act.category == 4 and made then
            c.chains_made, c.chains_tried = c.chains_made + 1, c.chains_tried + 1
        end
    end
    if act.actor_id ~= player.id then return end
    if act.category == 8 and act.param == 24931 and fa then cast_start = { id = fa.param, at = clock() } end
    if act.category == 8 and act.param == 28787 then cast_start = nil end
    if act.category == 4 then
        local sp = res and res.spells[act.param]
        if cast_start and cast_start.id == act.param and sp and (sp.cast_time or 0) >= 2 then
            local took = clock() - cast_start.at
            if took > 0 then
                fc_samples[#fc_samples + 1] = math.max(0, 1 - took / sp.cast_time)
                while #fc_samples > 10 do table.remove(fc_samples, 1) end
            end
        end
        cast_start = nil
        local burst, resisted = false, false
        for _, t in ipairs(act.targets or {}) do
            local a1 = t.actions and t.actions[1]
            local msg = a1 and tonumber(a1.message)
            if msg and BURST_MSGS[msg] then burst = true end
            if msg and RESIST_MSGS[msg] then resisted = true end
        end
        if burst then c.burst_landed = c.burst_landed + 1 end
        if resisted then c.resists = c.resists + 1 end
    end
end

-- Every tick: count our own KOs.
function stats.tick(player)
    local dead = player.status == 2 or player.status == 3 or ((player.vitals or {}).hp == 0)
    if dead and not was_dead then s.deaths = s.deaths + 1 end
    was_dead = dead
    -- kills seen directly: the mobs our party is fighting (the ones we target, claimed by us)
    local ids = party_ids()
    for _, which in ipairs({ 't', 'bt' }) do
        local m = windower.ffxi.get_mob_by_target(which)
        if m and m.id and m.is_npc and m.spawn_type == 16 and m.claim_id and m.claim_id ~= 0 and ids[m.claim_id]
            and (m.hpp or 0) > 0 and m.status ~= 2 and m.status ~= 3 then
            watch[m.id] = watch[m.id] or { name = m.name }
        end
    end
    for id, w in pairs(watch) do
        local m = windower.ffxi.get_mob_by_id(id)
        if m and m.valid_target ~= false and (m.hpp or 0) > 0 and m.status ~= 2 and m.status ~= 3 then
            w.hpp, w.name, w.mob = m.hpp, m.name or w.name, m
        elseif m and ((m.hpp or 1) <= 0 or m.status == 2 or m.status == 3) then
            count_kill(id, m)
        elseif (w.hpp or 100) <= 5 then
            count_kill(id, w.mob or { id = id, name = w.name or '' })   -- gone between two looks, nearly dead
        else
            watch[id] = nil                                               -- walked off / despawned: not a kill
        end
    end
end

function stats.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return stats
