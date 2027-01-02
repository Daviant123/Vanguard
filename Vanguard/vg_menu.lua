--[[
Vanguard menu: what the control panel shows as checkboxes and dropdowns.

- catalog(): the spells this character can cast right now, sorted into
  party buffs, self buffs, enfeebles, songs, Indi/Geo bubbles and cleanses.
- encode()/apply(): per-job saved choices (buff grid, songs, geo, enfeebles, modules).
- command(): "//vg menu ..." changes coming from the panel.
]]

local util = require('vg_util')
local res = require('resources')

local menu = {}

------------------------------------------------------------------------
-- Spell catalog
------------------------------------------------------------------------
local target_bits = { Self = 1, Player = 2, Party = 4, Ally = 8, NPC = 16, Enemy = 32, Corpse = 64 }

local function targets(spell, what) return util.targets(spell, what) end

local roman = { I = 1, II = 2, III = 3, IV = 4, V = 5, VI = 6 }

-- "Protect V" -> "Protect", 5 ; "Haste" -> "Haste", 1
local function family(name)
    local base, num = name:match('^(.-)%s+([IVX]+)$')
    if base and roman[num] then return base, roman[num] end
    return name, 1
end

local function castable(spell, player, known)
    if not known[spell.id] and not util.instrument_song(spell) then return false end   -- Honor March, Aria of Passion
    local lv = spell.levels or {}
    local m, s = lv[player.main_job_id], lv[player.sub_job_id]
    if m and (m <= player.main_job_level or player.main_job_level >= 99) then return true end
    if s and s <= (player.sub_job_level or 0) then return true end
    return false
end

-- Display order for the party buff grid (anything else follows alphabetically).
local buff_order = {
    'Haste', 'Refresh', 'Regen', 'Protect', 'Shell', 'Phalanx', 'Flurry', 'Adloquium',
    'Protectra', 'Shellra', 'Firestorm', 'Hailstorm', 'Windstorm', 'Sandstorm',
    'Thunderstorm', 'Rainstorm', 'Aurorastorm', 'Voidstorm', 'Embrava',
}
local order_rank = {}
for i, n in ipairs(buff_order) do order_rank[n:lower()] = i end

local function sort_buffs(list)
    table.sort(list, function(a, b)
        local fa, fb = family(a):lower(), family(b):lower()
        local ra, rb = order_rank[fa] or 999, order_rank[fb] or 999
        if ra ~= rb then return ra < rb end
        return a < b
    end)
end

-- Keep only the highest tier of each family ("Protect V", not I-IV) - except where the tiers are different spells you
-- pick between: the Red Mage's enspells (his report 2026-10-27: "level 1 -en spells are missing for red mage" - Enfire
-- was hidden behind Enfire II).
local all_tiers = { enfire = true, enblizzard = true, enaero = true, enstone = true, enthunder = true, enwater = true,
                    enlight = true, endark = true }
local function best_tiers(names)
    local best = {}
    for _, n in ipairs(names) do
        local fam, tier = family(n)
        if all_tiers[fam:lower()] then fam = n end                  -- (each tier its own entry)
        local cur = best[fam]
        if not cur or tier > cur.tier then best[fam] = { name = n, tier = tier } end
    end
    local out = {}
    for _, v in pairs(best) do out[#out + 1] = v.name end
    return out
end

local never_debuff = { sleep = true, sleepga = true, lullaby = true, repose = true, ['foe lullaby'] = true,
                       ['horde lullaby'] = true }

local cache = { key = nil, time = 0, data = nil }

-- status_cures: {{status name, spell name}, ...} from the healer code.
function menu.catalog(player, status_cures)
    local key = ('%s%d/%s%d'):format(player.main_job or '', player.main_job_level or 0,
        player.sub_job or '', player.sub_job_level or 0)
    if cache.key == key and os.clock() - cache.time < 120 then return cache.data end

    local known = windower.ffxi.get_spells() or {}
    local party, self_only, debuffs, songs, indi, geo = {}, {}, {}, {}, {}, {}
    local has = {}
    for id, spell in pairs(res.spells) do
        if spell.en and castable(spell, player, known) then
            local name, t = spell.en, spell.type
            has[name:lower()] = true
            if t == 'BardSong' then
                if targets(spell, 'Enemy') then
                    if spell.status and not never_debuff[name:lower()] then debuffs[#debuffs + 1] = name end
                else
                    songs[#songs + 1] = name
                end
            elseif t == 'Geomancy' then
                if name:sub(1, 5) == 'Indi-' then indi[#indi + 1] = name
                elseif name:sub(1, 4) == 'Geo-' then geo[#geo + 1] = name end
            elseif t == 'BlueMagic' then
                -- a Blue Mage's enfeebles (0.99.2): spells that are SET and leave an ailment on the enemy, sleep
                -- aside (Venom Shell, Sweeping Gouge, Tenebral Crush, Silent Storm, Cruel Joke...)
                if spell.status and spell.status ~= 2 and spell.status ~= 19 and targets(spell, 'Enemy')
                    and util.can_cast(spell, player) then debuffs[#debuffs + 1] = name end
                if not util.can_cast(spell, player) then has[name:lower()] = nil end      -- (not set: not usable)
            elseif spell.status and (t == 'WhiteMagic' or t == 'BlackMagic' or t == 'Ninjutsu') then
                if targets(spell, 'Enemy') then
                    local fam = family(name):lower()
                    if not never_debuff[fam] then debuffs[#debuffs + 1] = name end
                elseif t ~= 'Ninjutsu' and (targets(spell, 'Party') or targets(spell, 'Ally')) then
                    party[#party + 1] = name
                elseif targets(spell, 'Self') then
                    self_only[#self_only + 1] = name
                end
            end
        end
    end

    party, self_only = best_tiers(party), best_tiers(self_only)
    sort_buffs(party)
    table.sort(self_only)
    debuffs = best_tiers(debuffs)
    table.sort(debuffs)
    table.sort(songs)
    table.sort(indi)
    table.sort(geo)

    local cleanse, seen = {}, {}
    for _, pair in ipairs(status_cures) do
        if has[pair[2]:lower()] and not seen[pair[1]] then
            seen[pair[1]] = true
            cleanse[#cleanse + 1] = pair[1]
        end
    end

    local function any(...)
        for _, n in ipairs({...}) do if has[n:lower()] then return true end end
        return false
    end

    local cures, curagas = {}, {}
    for _, n in ipairs({ 'Cure', 'Cure II', 'Cure III', 'Cure IV', 'Cure V', 'Cure VI' }) do
        if has[n:lower()] then cures[#cures + 1] = n end
    end
    for _, n in ipairs({ 'Curaga', 'Curaga II', 'Curaga III', 'Curaga IV', 'Curaga V' }) do
        if has[n:lower()] then curagas[#curagas + 1] = n end
    end

    local vc = require('vg_cure')                      -- a Blue Mage's own cures (set spells only)
    for _, list in ipairs({ vc.BLU_SINGLE, vc.BLU_SELF }) do
        for _, n in ipairs(list) do if has[n:lower()] then cures[#cures + 1] = n end end
    end
    for _, n in ipairs(vc.BLU_AOE) do if has[n:lower()] then curagas[#curagas + 1] = n end end

    cache.data = {
        cures = cures, curagas = curagas,
        party_buffs = party, self_buffs = self_only, debuffs = debuffs,
        songs = songs, indi = indi, geo = geo, cleanse = cleanse,
        can_cure = #cures > 0,
        can_curaga = any('Curaga', 'Curaga II', 'Curaga III', 'Curaga IV', 'Curaga V'),
        can_raise = any('Raise', 'Raise II', 'Raise III', 'Arise'),
        can_dispel = any('Dispel', 'Dispelga', 'Blank Gaze', 'Geist Wall'),
        -- any elemental nuke (GEO, BLM, SCH, RDM, DRK, RUN... and BLU's): the Job tab's Magic burst switch (his ask 2026-12-16)
        can_burst = any('Stone', 'Water', 'Aero', 'Fire', 'Blizzard', 'Thunder', 'Stone II', 'Fire II', 'Thunder II',
            'Geohelix', 'Hydrohelix', 'Anemohelix', 'Pyrohelix', 'Cryohelix', 'Ionohelix', 'Spectral Floe', 'Anvil Lightning',
            'Searing Tempest', 'Blinding Fulgor', 'Entomb', 'Tenebral Crush', 'Silent Storm', 'Scouring Spate'),
        sleeps = require('vg_charm').available(player),
    }
    cache.key, cache.time = key, os.clock()
    return cache.data
end

function menu.reset_cache() cache.key = nil end

-- Party member names, self first.
function menu.party()
    local out = {}
    local p = windower.ffxi.get_party()
    if not p then return out end
    for _, k in ipairs({'p0', 'p1', 'p2', 'p3', 'p4', 'p5'}) do
        if p[k] and p[k].name then out[#out + 1] = p[k].name end
    end
    return out
end

------------------------------------------------------------------------
-- What's currently chosen (sent to the panel)
------------------------------------------------------------------------
-- A copy of a settings section with these text entries as text: an empty entry reads back from settings.xml as an
-- empty table (vg_store), which the app would show as "[object Object]".
local function text_entries(t, names)
    if type(t) ~= 'table' then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    for _, n in ipairs(names) do if type(out[n]) ~= 'string' then out[n] = '' end end
    return out
end

-- what a follower copies (vg_mirror 1.15.0): the ticked kinds, e.g. 'menus,warps,walk'
local function mirror_copy(settings)
    local m, on = settings.mirror or {}, {}
    for _, k in ipairs({ 'menus', 'warps', 'trades', 'buys', 'walk' }) do if m[k] == true then on[#on + 1] = k end end
    return table.concat(on, ',')
end

function menu.config(settings)
    return {
        buffs = util.split(settings.buffs.list, ','),
        songs = util.split(settings.songs.list, ','),
        debuffs = util.split(settings.debuff.list, ','),
        indi = settings.geo.indi, geo = settings.geo.geo, geo_target = settings.geo.geo_target,
        entrust = settings.geo.entrust,
        heal = {
            cure_at = settings.heal.cure_at, curaga_at = settings.heal.curaga_at,
            curaga_count = settings.heal.curaga_count, priority_at = settings.heal.priority_at,
            priority = util.split(settings.heal.priority, ','), ignore = util.split(settings.heal.ignore, ','),
            wake_sleep = settings.heal.wake_sleep, curaga = settings.heal.curaga, tiers = settings.heal.tiers, curagas = settings.heal.curagas,
            auto = settings.heal.auto ~= false, trust_at = settings.heal.trust_at, alliance = settings.heal.alliance == true, alliance_at = settings.heal.alliance_at, alliance_raise = settings.heal.alliance_raise == true, watch = util.split(settings.heal.watch or '', ','), learned = require('vg_cure').info(),
            -- 1.3.0 (CurePlease audit 2.4 / 2.5 / 3.2; Control 2.1.0's Healing tab)
            priority_cover = tonumber(settings.heal.priority_cover) or 0.85,
            curaga_on = type(settings.heal.curaga_on) == 'string' and settings.heal.curaga_on or '',
            predict = settings.heal.predict == true, predict_lead = tonumber(settings.heal.predict_lead) or 2,
            predict_cap = tonumber(settings.heal.predict_cap) or 20, predict_window = tonumber(settings.heal.predict_window) or 3,
        },
        -- 1.3.0 (audit 2.9; Control 2.1.0's Recovery box): temporary MP items under this MP% (0 = off)
        items = { temp_mp = tonumber((settings.items or {}).temp_mp) or 0 },
        -- 1.3.0 reaction timing (audit 1.2-1.4; Control 2.1.0's Advanced tab)
        react = { ja_settle = tonumber((settings.ja or {}).settle) or 0.3, wake_on = (settings.wake or {}).on ~= false,
                  cast_tail = tonumber((settings.cast or {}).tail) or 3, cast_log_gap = (settings.cast or {}).log_gap == true,
                  -- 1.4.0 (Maru-gun audit; Control 2.2.0's Advanced tab): the measured waits and the new options
                  cast_after = tonumber((settings.cast or {}).after) or 2.8, cast_after_geo = tonumber((settings.cast or {}).after_geo) or 3.5,
                  ws_after = tonumber((settings.ws or {}).after) or 2.5,
                  prime_wake = type(settings.heal.prime_wake) == 'string' and settings.heal.prime_wake or '',
                  geo_enemy_of = type(settings.geo.enemy_of) == 'string' and settings.geo.enemy_of or '',
                  songs_call = type(settings.songs.call) == 'string' and settings.songs.call or '',
                  -- 1.5.0 (Control 2.3.0): menu mirroring, the Geo bubble shift, the widescan watch list
                  mirror_on = (settings.mirror or {}).on == true, mirror_follow = (settings.mirror or {}).follow ~= false,
                  -- 1.15.0: what is copied, one short text (the profile message is near its 8000-byte limit)
                  mirror_copy = mirror_copy(settings), mirror_hide = settings.mirror.hide == true, geo_shift = tonumber(settings.geo.shift) or 0,
                  geo_shift_to = settings.geo.shift_to == 'leader' and 'leader' or 'mob',
                  scan_watch = type((settings.scan or {}).watch) == 'string' and settings.scan.watch or '',
                  sortie_map = (settings.sortie_map or {}).on ~= false,      -- the Sortie overlay (1.5.1)
                  -- 1.12.0 (Control 2.9.0): danger awareness switches
                  danger_on = (settings.danger or {}).on ~= false, danger_gaze = (settings.danger or {}).gaze ~= false,
                  danger_dodge = (settings.danger or {}).dodge ~= false, danger_dodge_damage = (settings.danger or {}).dodge_damage == true, danger_stun = (settings.danger or {}).stun ~= false },
        rest = settings.rest, mana = text_entries(settings.mana, { 'devotion_to' }), cleanse = settings.cleanse,
        cleanse_skip = util.split(settings.cleanse.skip, ','),
        songs_when = settings.songs.when,
        debuff_retries = settings.debuff.retries,
        charm = require('vg_charm').info(windower.ffxi.get_player()),
        crowd = windower.ffxi.get_player() and require('vg_mages').crowd_info(windower.ffxi.get_player()) or nil,   -- (1.19.6)
        modules = settings.modules,
        extra = menu.extra(settings),
    }
end

-- Everything the panel's Team tab and job extras show (rounds 1-10 settings).
local function rune_job()                                           -- (keeps a non-RUN's profile message under one packet)
    local p = windower.ffxi.get_player()
    return p and (p.main_job == 'RUN' or p.sub_job == 'RUN')
end

function menu.extra(settings)
    local setups = {}
    for name, s in pairs(settings.setups or {}) do if type(s) == 'table' then setups[#setups + 1] = s.name or name end end
    table.sort(setups)
    local m, c = settings.mages or {}, settings.cor or {}
    return {
        alts = settings.alts, formation = settings.follow.formation, trail = settings.follow.trail, chat = settings.chat or 'normal',
        accept = settings.party and settings.party.accept, keys = settings.keys,
        away = settings.away and settings.away.minutes, gear_auto = settings.gear and settings.gear.auto,
        food = settings.upkeep and settings.upkeep.food, reraise = settings.upkeep and settings.upkeep.reraise,
        mount = settings.mount and settings.mount.name,
        bar = m.bar, bar_status = m.bar_status, sleep = m.sleep, chain = m.chain, immanence = m.immanence,
        chain_steps = m.chain_steps, chain_healer = m.chain_healer, helix_close = m.helix_close, helix_tier = m.helix_tier,
        finish_hp = m.finish_hp, elements = m.elements, storm_auto = m.storm_auto, klimaform = m.klimaform,
        sortie_auto = m.sortie_auto, sortie_procs = m.sortie_procs,
        chain_plan = (function()
            local ok, mg = pcall(require, 'vg_mages')
            if not ok or not mg.plan or (m.chain or '') == '' then return nil end
            local list, res = mg.plan(m.chain_steps or 2, m.chain)
            return list and { list = list, result = res } or nil
        end)(),
        aoe_na = m.aoe_na, saboteur = m.saboteur, stymie = m.stymie,
        cor_risk = c.risk, cor_range = c.range, cor_crooked = c.crooked,
        run = rune_job() and settings.run or nil,                    -- (the Rune Fencer box, vg_rune 1.12.2: only for a RUN, main or sub)
        nitro = settings.songs.nitro, nitro_when = settings.songs.nitro_when, marcato = settings.songs.marcato, pianissimo = settings.songs.pianissimo,
        song_slots = settings.songs.slots, dummy = settings.songs.dummy, marcato_song = settings.songs.marcato_song,
        clarion_song = settings.songs.clarion_song, aoe_names = settings.songs.aoe_names,
        song_duration = settings.songs.duration, refresh_before = settings.songs.refresh_before, song_party_fix = settings.songs.party_fix,
        hate_first = settings.geo.hate_first, cure_spread = settings.geo.cure_spread ~= false, geo_move = settings.geo.move ~= false, geo_move_delay = tonumber(settings.geo.move_delay) or 5, geo_keep_boosted = settings.geo.keep_boosted ~= false, geo_new_delay = tonumber(settings.geo.new_delay) or 0, geo_place_when = settings.geo.place_when or 'still', geo_place_wait = tonumber(settings.geo.place_wait) or 0, geo_party_fight = settings.geo.party_fight == true, party_mp = settings.geo.party_mp,
        disengage = settings.assist.disengage, defend = settings.assist.defend, autotarget = settings.assist.autotarget,
        assist = { range = settings.assist.engage_range, switch = settings.assist.switch ~= false, delay = settings.assist.delay or 0,
                   below_hp = settings.assist.below_hp or 100, on_claim = settings.assist.on_claim == true,
                   approach_mode = settings.assist.approach_mode or 'role', approach = settings.assist.approach,
                   -- 1.2.0 (the app's Job tab, Control 2.0.0): out-of-step /attack, seek, on-engage command
                   resync = settings.assist.resync == true, seek = settings.assist.seek == true,
                   seek_range = tonumber(settings.assist.seek_range) or 15, max_mobs = tonumber(settings.assist.max_mobs) or 2,
                   seek_unclaimed = settings.assist.seek_unclaimed == true,
                   on_engage = type(settings.assist.on_engage) == 'string' and settings.assist.on_engage or '',
                   -- 1.3.0 (audit 2.8; Control 2.1.0's Job tab): the hate spell and who it goes on ('' = the mob)
                   hate_spell = type(settings.assist.hate_spell) == 'string' and settings.assist.hate_spell or '',
                   hate_on = type(settings.assist.hate_on) == 'string' and settings.assist.hate_on or '' },
        -- 1.2.0 settings the app shows (Control 2.0.0): faster following, Enfeebler mode, reactive skillchains,
        -- Corsair Quick Draw, Ranger Hover Shot steps, the party TP box
        move_tick = tonumber(settings.follow.move_tick) or 0,
        enfeebler = (function()
            local E = settings.enfeebler or {}
            local str = function(v) return type(v) == 'string' and v or '' end
            return { on = E.on == true, count = tonumber(E.count) or 1, mobs = str(E.mobs), pull = E.pull == true,
                     range = tonumber(E.range) or 20, spells = str(E.spells), stay = E.stay == true,
                     wait_hp = tonumber(E.wait_hp) or 50 }
        end)(),
        scf = (function()
            local ok, info = pcall(function() return require('vg_scfollow').info() end)
            return ok and info or nil
        end)(),
        cor_quickdraw = type(c.quickdraw) == 'string' and c.quickdraw or '',
        rng_hover_step = settings.rng and settings.rng.hover_step == true or false,
        hud_tp = settings.hud and settings.hud.tp == true or false,
        -- 1.3.0 (CurePlease audit 2.2 / 2.6; Control 2.1.0's Job tab): the White Mage's Afflatus stance, Indi only in fights
        bst_jug = settings.bst and settings.bst.jug or '',
        pup_maneuvers = settings.pup and settings.pup.maneuvers or '',   -- (1.10.0: the Puppetmaster box's picks)
        bst_jugs = (function()           -- (only a Beastmaster gets the list of jugs it carries)
            local p = windower.ffxi.get_player()
            if not p or p.main_job ~= 'BST' then return nil end
            local ok, eng = pcall(require, 'vg_actions')
            return ok and eng.jugs and eng.jugs() or nil
        end)(),
        whm_afflatus = (settings.whm and tostring(settings.whm.afflatus or ''):lower() == 'misery') and 'misery' or 'solace',
        geo_indi_engaged = settings.geo.indi_engaged == true,
        setups = setups,
        strat = settings.strat,
        farm_targets = settings.farm.targets, farm_ignore = settings.farm.ignore,
        farm_claim = settings.farm.claim, farm_range = settings.farm.range, farm_height = settings.farm.height,
        farm_pull = settings.farm.pull_cmd, farm_loop = settings.farm.loop, farm_aggro = settings.farm.aggro_first,
        farm_route = #util.split(settings.farm.route or '', ';'),
        follow_keep_zone = settings.follow.keep_zone ~= false,
        rest_hp_low = settings.rest.hp_low, rest_mp_low = settings.rest.mp_low,
        ws_tp = settings.ws.tp, ws_mp_low = settings.ws.mp_low, ws_mp_high = settings.ws.mp_high, ws_mp_min = settings.ws.mp_min, ws_mp_max = settings.ws.mp_max, farm_ws_use = settings.farm.ws_use,
        ws_am = settings.ws.am, ws_am_ws = settings.ws.am_ws, ws_finish = settings.ws.finish, ws_finish_at = settings.ws.finish_at, ws_finish_trial_only = settings.ws.finish_trial_only, ws_finish_learned = require('vg_finish').learned_list(), ws_finish_save = settings.ws.finish_save,
        ws_finish_others = settings.ws.finish_others, ws_finish_wait = settings.ws.finish_wait,
        farm_approach = settings.farm.approach, farm_stay = settings.farm.stay, farm_engine = settings.farm.engine, farm_ef_jobs = settings.farm.ef_jobs, farm_avoid = settings.farm.avoid, farm_learn = settings.farm.learn, farm_approach_wait = settings.farm.approach_wait, farm_rest_hp = settings.farm.rest_hp, farm_rest_hp_low = settings.farm.rest_hp_low, farm_rest_hp_high = settings.farm.rest_hp_high, farm_rest_mp = settings.farm.rest_mp, farm_rest_mp_low = settings.farm.rest_mp_low, farm_rest_mp_high = settings.farm.rest_mp_high, farm_follow = settings.farm.follow, farm_follow_dist = settings.farm.follow_dist, farm_route_n = #require('vg_util').split(settings.farm.route or '', ';'), farm_f_unclaimed = settings.farm.f_unclaimed, farm_f_party = settings.farm.f_party, farm_f_claimed = settings.farm.f_claimed, farm_detect = settings.farm.detect, farm_gcd = settings.farm.gcd, farm_engage = settings.farm.engage, melee_range = settings.assist.melee_range, follow_distance = settings.follow.distance, rest_hp_high = settings.rest.hp_high, rest_mp_high = settings.rest.mp_high, rest_on = settings.modules.rest, farm_respawn = settings.farm.respawn, farm_respawn_learned = require('vg_farm').learned_respawn(), farm_mode = settings.farm.mode, farm_area = settings.farm.area,
        farm_camp = settings.farm.camp ~= '' and require('vg_farm').camp() ~= nil, farm_back = settings.farm.back_to_camp,
        farm_wait = settings.farm.wait_party, farm_wait_hp = settings.farm.wait_hp, farm_wait_mp = settings.farm.wait_mp,
        farm_wait_near = settings.farm.wait_near, farm_packs = settings.farm.packs, farm_pack_range = settings.farm.pack_range,
        farm_pack_strict = settings.farm.pack_strict, farm_stop_full = settings.farm.stop_full, farm_stop_kills = settings.farm.stop_kills,
        farm_spots = require('vg_farm').spots(),
        farm_pull_hp = tonumber(settings.farm.pull_hp) or 50,
        farm_pull_back = settings.farm.pull_back, farm_prefer = settings.farm.prefer_best, farm_keep_chain = settings.farm.keep_chain, farm_stop_mins = settings.farm.stop_mins, farm_strong = settings.farm.strong, farm_preset = settings.farm.preset, farm_th = settings.farm.th, farm_rotate = settings.farm.rotate, farm_rest_idle = settings.farm.rest_idle, farm_check = settings.farm.check, farm_polite = settings.farm.polite, farm_widen = settings.farm.widen, farm_time_alert = settings.farm.time_alert, farm_make_room = settings.farm.make_room, farm_rezone = settings.farm.rezone, pause_on_zone = settings.pause_on_zone, farm_stop_trial = settings.farm.stop_trial, stop_on_job = settings.stop_on_job, farm_stop_level = settings.farm.stop_level, my_level = (windower.ffxi.get_player() or {}).main_job_level, farm_hotkey = settings.farm.hotkey, farm_watch = settings.farm.watch, farm_emergency = settings.farm.emergency, farm_emergency_hp = settings.farm.emergency_hp, trials = require('vg_trials').list(), trial_game = require('vg_trials').game_line(), farm_skip_weak = settings.farm.skip_weak, farm_skip_tough = settings.farm.skip_tough, ws_min_hpp = settings.ws.min_mob_hpp, inv_free = require('vg_farm').inv_free(), farm_skip_strong = settings.farm.skip_strong, sleep_extra = settings.mages.sleep, farm_when_done = settings.farm.when_done, farm_item = settings.farm.item, farm_item_goal = settings.farm.item_goal, inv_items = require('vg_farm').inventory_names(), trusts_list = settings.trusts.list, trusts_size = settings.trusts.party_size,
        triggers = (function()
            local out = {}
            for k, v in pairs(settings.triggers or {}) do
                if type(v) == 'string' and v ~= '' then out[#out + 1] = { k = k, rule = v } end
            end
            table.sort(out, function(a, b) return (tonumber(a.k:sub(2)) or 0) < (tonumber(b.k:sub(2)) or 0) end)
            return out
        end)(),
        seen = require('vg_triggers').seen_names(),
        sc_steps = settings.sc.steps, sc_open_tp = settings.sc.open_tp,
    }
end

------------------------------------------------------------------------
-- Per-job save format: b=..|s=..|i=..|g=..|gt=..|e=..|d=..|m=a+b
-- (';' separates list items; commas would be split by Windower's config library)
------------------------------------------------------------------------
local function semi(s) return table.concat(util.split(s, ','), ';') end
local function comma(s) return table.concat(util.split(s or '', ';'), ',') end

function menu.encode(settings)
    local on = {}
    for k, v in pairs(settings.modules) do if v then on[#on + 1] = k end end
    table.sort(on)
    return ('b=%s|s=%s|i=%s|g=%s|gt=%s|e=%s|d=%s|m=%s'):format(
        semi(settings.buffs.list), semi(settings.songs.list), settings.geo.indi, settings.geo.geo,
        settings.geo.geo_target, settings.geo.entrust, semi(settings.debuff.list), table.concat(on, '+'))
end

function menu.apply(settings, str)
    local f = {}
    for k, v in str:gmatch('(%w+)=([^|]*)') do f[k] = v end
    settings.buffs.list = comma(f.b)
    settings.songs.list = comma(f.s)
    settings.geo.indi, settings.geo.geo = f.i or '', f.g or ''
    settings.geo.geo_target = (f.gt and f.gt ~= '') and f.gt or 'bt'
    settings.geo.entrust = f.e or ''
    settings.debuff.list = comma(f.d)
    if f.m then
        local on = {}
        for _, k in ipairs(util.split(f.m, '+')) do on[k] = true end
        for k in pairs(settings.modules) do settings.modules[k] = on[k] == true end
    end
end

------------------------------------------------------------------------
-- Commands from the panel
------------------------------------------------------------------------
local function same(a, b) return a:lower() == b:lower() end

-- Add or remove a name from a comma list setting.
local function toggle_in(list_str, item, on)
    local out = {}
    for _, x in ipairs(util.split(list_str, ',')) do
        if not same(x, item) then out[#out + 1] = x end
    end
    if on then out[#out + 1] = item end
    return table.concat(out, ',')
end

local function rest_of(args, from)
    local parts = {}
    for i = from, #args do parts[#parts + 1] = args[i] end
    return util.trim(table.concat(parts, ' '))
end

local function is_on(v) v = (v or ''):lower() return v == 'on' or v == 'true' or v == '1' end

-- Returns a short log message, or nil if the command was not understood.
function menu.command(settings, args, player)
    local sub = (args[1] or ''):lower()
    local me = player and player.name or ''

    if sub == 'buff' then
        -- menu buff <who|me> on|off <spell>
        local who, on, spell = args[2] or 'me', is_on(args[3]), rest_of(args, 4)
        if spell == '' then return nil end
        if same(who, me) then who = 'me' end
        local out = {}
        for _, entry in ipairs(util.split(settings.buffs.list, ',')) do
            local what, tgt = entry:match('^(.-)%s*>%s*(.+)$')
            what, tgt = what or entry, tgt or 'me'
            if same(tgt, me) then tgt = 'me' end
            if not (same(what, spell) and same(tgt, who)) then out[#out + 1] = entry end
        end
        if on then out[#out + 1] = spell .. '>' .. who end
        settings.buffs.list = table.concat(out, ',')
        if on then settings.modules.buffs = true end
        return ('%s on %s: %s'):format(spell, who, on and 'on' or 'off')

    elseif sub == 'song' then
        -- menu song <slot> <song|none>
        local slot, name = tonumber(args[2]), rest_of(args, 3)
        if not slot then return nil end
        local songs = util.split(settings.songs.list, ',')
        local fixed = {}
        for i = 1, math.max(#songs, slot) do fixed[i] = songs[i] or '' end
        fixed[slot] = (name:lower() == 'none') and '' or name
        local out = {}
        for i = 1, #fixed do if fixed[i] ~= '' then out[#out + 1] = fixed[i] end end
        settings.songs.list = table.concat(out, ',')
        settings.modules.songs = #out > 0
        return 'Songs: ' .. (#out > 0 and table.concat(out, ', ') or 'none')

    elseif sub == 'debuff' then
        local on, spell = is_on(args[2]), rest_of(args, 3)
        if spell == '' then return nil end
        settings.debuff.list = toggle_in(settings.debuff.list, spell, on)
        if on then settings.modules.debuff = true end
        return spell .. ': ' .. (on and 'on' or 'off')

    elseif sub == 'indi' or sub == 'geo' then
        local name = rest_of(args, 2)
        if name:lower() == 'none' then name = '' end
        settings.geo[sub] = name
        settings.modules.geo = settings.geo.indi ~= '' or settings.geo.geo ~= ''
        return sub .. ': ' .. (name ~= '' and name or 'none')

    elseif sub == 'geotarget' then
        settings.geo.geo_target = args[2] or 'bt'
        return 'Geo target: ' .. settings.geo.geo_target

    elseif sub == 'entrust' then
        -- menu entrust <member|none> <Indi-spell>
        local who, spell = args[2] or 'none', rest_of(args, 3)
        if who:lower() == 'none' or spell == '' or spell:lower() == 'none' then
            settings.geo.entrust = ''
            return 'Entrust: off'
        end
        settings.geo.entrust = spell .. '>' .. who
        return ('Entrust: %s on %s'):format(spell, who)

    elseif sub == 'heal' then
        -- menu heal <member> on|off   (off = don't cure or cleanse them)
        local who, on = args[2], is_on(args[3])
        if not who then return nil end
        settings.heal.ignore = toggle_in(settings.heal.ignore, who, not on)
        return ('Heal %s: %s'):format(who, on and 'on' or 'off')

    elseif sub == 'priority' then
        local who, on = args[2], is_on(args[3])
        if not who then return nil end
        settings.heal.priority = toggle_in(settings.heal.priority, who, on)
        return ('Priority %s: %s'):format(who, on and 'on' or 'off')

    elseif sub == 'cleanse' then
        -- menu cleanse on|off <status>
        local on, status = is_on(args[2]), rest_of(args, 3)
        if status == '' then return nil end
        settings.cleanse.skip = toggle_in(settings.cleanse.skip, status, not on)
        return ('Remove %s: %s'):format(status, on and 'on' or 'off')
    end
    return nil
end

return menu
