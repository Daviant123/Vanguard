--[[
Vanguard: job profiles - role, weapon skill, ability toggles, the setup sent to Vanguard Control.
Moved here from Vanguard.lua unchanged (Phase 2, 2.1): Windower's LuaJIT refuses a function with more than 200
local names or 60 upvalues, and Vanguard.lua's main chunk and its tick() were close to both. The helpers it
shares with Vanguard.lua (cast, log, the party lists...) come in through init.
]]

local res = require('resources')
local util = require('vg_util')
local bridge = require('vg_bridge')
local jobs = require('vg_jobs')
local engine = require('vg_actions')
local menu = require('vg_menu')
local store = require('vg_store')
local mages = require('vg_mages')
local support = require('vg_support')
local link = require('vg_link')
local strat = require('vg_strat')
local bard = require('vg_bard')
local wschain = require('vg_wschain')
local blist = require('vg_blist')
local bufftime = require('vg_bufftime')
local quick = require('vg_quick')

local profiles = {}

local settings, state                   -- (Vanguard.lua's, from init)
-- Vanguard.lua's helpers (set by init: the same functions it uses itself)
local log, recently, mark, cast, use_ja, silenced
local amnesia, party_members, buffs_of, battle_target, status_cures, PRIORITY_LABEL
local priority_order, party_engaged

local function now() return os.clock() end

------------------------------------------------------------------------
-- Job profiles: automatic per-job setup
------------------------------------------------------------------------
-- Who else already does this action (vg_actions' engine.owner): the Buffs tab keeps the same spell up on the same target
-- (it also has the "recast before it wears off" timers), or one of EasyFarm's lists has it switched on while it farms.
local function action_owner(a)
    -- Afflatus Solace / Misery (1.3.0, audit 2.2): the Job tab's choice (whm.afflatus) wins; the stance not picked is
    -- never used, so the two never replace each other back and forth
    if a.afflatus then
        local pick = util.trim(tostring((settings.whm or {}).afflatus or 'solace')):lower()
        if pick ~= 'misery' then pick = 'solace' end
        if a.afflatus ~= pick then return 'the Afflatus choice' end
    end
    if a.kind ~= 'ma' and a.kind ~= 'ja' then return nil end
    local name = tostring(a.name):lower()
    if settings.modules.buffs and (a.target == '<me>' or a.target == '{leader}') then
        local p = windower.ffxi.get_player()
        local my = p and p.name:lower() or ''
        local want = my
        if a.target == '{leader}' and settings.leader ~= '' then want = settings.leader:lower() end
        for _, entry in ipairs(util.split(settings.buffs.list or '', ',')) do
            local what, who = entry:match('^(.-)%s*>%s*(.+)$')
            what, who = (what or entry):lower(), (who or 'me'):lower()
            if what:sub(1, 3) == 'ja:' then what = util.trim(what:sub(4)) end
            if who == 'me' then who = my end
            if what == name and who == want then return 'the Buffs tab' end
        end
    end
    for _, l in ipairs(blist.LISTS) do                               -- (1.6.0: the rules run everywhere)
        if l ~= 'pull' and l ~= 'trusts' then
            for _, e in ipairs(blist.get(l)) do
                if tonumber(e.on) == 1 and tostring(e.n):lower() == name then return ("the Combat tab's %s rules"):format(l) end
            end
        end
    end
    return nil
end
engine.owner = action_owner

local function make_ctx(player)
    return {
        player = player, settings = settings, state = state,
        cast = cast, use_ja = use_ja, log = log, recently = recently, mark = mark,
        silenced = silenced, amnesia = amnesia, party_members = party_members,
        buffs_of = buffs_of, party_engaged = party_engaged, battle_target = battle_target,
        pld_in_party = function(p) return mages.pld_in_party(p) end,
        roll_in_range = support.roll_in_range, roll_approach = support.roll_approach,
        crooked = function(roll, p)
            local want = settings.cor.crooked or ''
            if want == '' or want:lower() ~= roll:lower() then return false end
            if util.has_buff(p.buffs, 601) or recently('ja:Crooked Cards', 10) then return false end   -- (on already)
            local cc = util.ability('Crooked Cards')
            if not cc or not util.ability_ready(cc) then return false end
            mark('ja:Crooked Cards')
            log('Crooked Cards before ' .. roll)
            return use_ja(cc, '<me>')
        end,
    }
end

local function encode_profile(pr)
    local on, off = {}, {}
    for id, v in pairs(pr.toggles) do
        if v then on[#on + 1] = id else off[#off + 1] = id end
    end
    -- '+' separates ids (commas would be split by Windower's config library).
    return ('role=%s|ws=%s|on=%s|off=%s|o=%s|q=%s'):format(pr.role, pr.ws or '', table.concat(on, '+'), table.concat(off, '+'),
        link.encode_opts(pr.opts), table.concat(pr.order or {}, '+'))
end

local function decode_profile(job, str)
    local pr = { job = job, toggles = {} }
    for k, v in str:gmatch('(%w+)=([^|]*)') do
        if k == 'role' then pr.role = v
        elseif k == 'ws' then pr.ws = v
        elseif k == 'on' then for _, id in ipairs(util.split(v, '+')) do pr.toggles[id] = true end
        elseif k == 'off' then for _, id in ipairs(util.split(v, '+')) do pr.toggles[id] = false end
        elseif k == 'o' then pr.opts = link.decode_opts(v)
        elseif k == 'q' then pr.order = util.split(v, '+')    -- ability priority order
        end
    end
    return pr
end

local function known_ws()
    local list = {}
    local ab = windower.ffxi.get_abilities()
    for _, id in pairs(ab and ab.weapon_skills or {}) do
        local ws = res.weapon_skills[id]
        if ws then list[#list + 1] = ws.en end
    end
    table.sort(list)
    return list
end

local function default_ws(job)
    local known = {}
    for _, n in ipairs(known_ws()) do known[n:lower()] = n end
    for _, n in ipairs((jobs[job] and jobs[job].ws) or {}) do
        if known[n:lower()] then return known[n:lower()] end
    end
    return ''
end

-- Turn the role into module settings.
local function apply_profile(pr)
    local job = pr.job
    local def = jobs[job] or {}
    local mods = jobs.role_modules[pr.role] or jobs.role_modules.melee
    for k in pairs(settings.modules) do settings.modules[k] = mods[k] == true end
    settings.assist.approach = not jobs.ranged_roles[pr.role]
    if settings.assist.approach_mode == 'on' then settings.assist.approach = true
    elseif settings.assist.approach_mode == 'off' then settings.assist.approach = false end
    if def.songs then
        settings.modules.songs = true
        settings.songs.list = def.songs[pr.role] or def.songs.support or ''
    end
    if def.geo then
        local g = def.geo[pr.role] or def.geo.support
        settings.modules.geo = true
        settings.geo.indi, settings.geo.geo, settings.geo.geo_target = g.indi, g.geo, g.geo_target
    end
    if def.debuffs and def.debuffs[pr.role] then
        settings.debuff.list = def.debuffs[pr.role]
        settings.modules.debuff = true
    end
    settings.ws.name = pr.ws or ''
    settings.modules.ws = settings.modules.ws and settings.ws.name ~= ''
    state.profile = pr
end

-- The job setup now in use, written into the settings (not saved yet). Done before every save (vg_store's
-- before_save, 1.12.2): a choice that only saved the settings - a module switch, a buff list - used to stay out of the
-- job setup, and the next login, job change or update put the older setup back ("have to reclick a few options").
-- Keyed by the job these settings are for (state.profile.job), not the job the character is on now: in the two
-- seconds after a job change they still belong to the old job.
local function snapshot()
    if not state or not state.profile or not state.profile.job then return end
    util.job_set(settings.profiles, state.profile.job, encode_profile(state.profile))
    util.job_set(settings.menus, state.profile.job, menu.encode(settings))
end

local function save_profile()
    if not state.profile then return end
    store.save(settings)          -- (store.save puts the job setup in first: snapshot)
end

local function send_profile(player)
    player = player or windower.ffxi.get_player()
    local pr = state.profile
    if not player or not pr then return end
    local roles = {}
    for _, r in ipairs(jobs.roles_for(player.main_job)) do
        roles[#roles + 1] = { id = r, label = jobs.role_labels[r] or r }
    end
    bridge.send({
        type = 'profile', name = player.name,
        job = player.main_job, sub = player.sub_job or '',
        role = pr.role, roles = roles,
        ws = settings.ws.name, ws_list = known_ws(),
        actions = engine.list(pr, player),
        leader = settings.leader,
        menu = menu.catalog(player, status_cures),
        config = (function()
            local c = menu.config(settings)
            c.strat_info = strat.info(player)
            if player.main_job == 'BRD' then c.bard_info = bard.info(player) end
            c.blists = blist.all()
            c.bufftime = bufftime.info()
            c.priority = {}
            for _, k in ipairs(priority_order(player.main_job)) do c.priority[#c.priority + 1] = { k = k, l = PRIORITY_LABEL[k] } end
            c.wschain = { presets = wschain.presets(player), weapon = wschain.weapon_type(), step = wschain.step(),
                          list = wschain.list(), rep = wschain.rep() }
            if player.main_job == 'GEO' then c.geo_info = support.geo_info(player) end
            c.known = quick.known(player)                -- for the app's quick buttons
            c.hotkeys = settings.hotkeys
            return c
        end)(),
        party = menu.party(),
    })
    state.profile_sent = now()
end

-- //vg rolls: switch the Corsair's roll actions to this set.
local function apply_rolls(set)
    if not state.profile then return end
    local on, names = {}, {}
    for _, id in ipairs(set) do on[id] = true end
    for _, a in ipairs(jobs.COR.actions) do
        if a.kind == 'roll' then
            state.profile.toggles[a.id] = on[a.id] == true
            if on[a.id] then names[#names + 1] = a.name end
        end
    end
    save_profile()
    send_profile()
    log('Rolls: ' .. table.concat(names, ' + '))
end

local function load_profile(player, force_default)
    player = player or windower.ffxi.get_player()
    if not player or not player.main_job then return end
    local job = player.main_job
    local saved = util.job_get(settings.profiles, job)
    local pr
    if saved and saved ~= '' and not force_default then
        pr = decode_profile(job, saved)
    end
    if not pr or not pr.role then
        pr = { job = job, role = jobs.roles_for(job)[1], ws = default_ws(job), toggles = {} }
    end
    if not pr.ws or pr.ws == '' then pr.ws = default_ws(job) end
    menu.reset_cache()
    apply_profile(pr)
    local saved_menu = util.job_get(settings.menus, job)
    if saved_menu and saved_menu ~= '' and not force_default then
        menu.apply(settings, saved_menu)
    else
        settings.buffs.list = ''
    end
    log(('%s %s ready (%s%s)'):format(job, player.sub_job and ('/' .. player.sub_job) or '',
        jobs.role_labels[pr.role] or pr.role, pr.ws ~= '' and (', WS ' .. pr.ws) or ''))
    send_profile(player)
end

-- (first = true: in the group before weapon skills too - a Dancer's emergency Waltz, 1.7.0)
local function pre_ws_filter(a) return a.tp_min ~= nil or a.first == true end
local function normal_filter(a) return a.tp_min == nil and a.first ~= true end

function profiles.init(s, st, h)
    settings, state = s, st
    log, recently, mark, cast = h.log, h.recently, h.mark, h.cast
    use_ja, silenced, amnesia, party_members = h.use_ja, h.silenced, h.amnesia, h.party_members
    buffs_of, battle_target, status_cures, PRIORITY_LABEL = h.buffs_of, h.battle_target, h.status_cures, h.PRIORITY_LABEL
    priority_order, party_engaged = h.priority_order, h.party_engaged
end

profiles.make_ctx = make_ctx
profiles.default_ws = default_ws
profiles.apply_profile = apply_profile
profiles.save_profile = save_profile
profiles.snapshot = snapshot
profiles.send_profile = send_profile
profiles.apply_rolls = apply_rolls
profiles.load_profile = load_profile
profiles.pre_ws_filter = pre_ws_filter
profiles.normal_filter = normal_filter

return profiles
