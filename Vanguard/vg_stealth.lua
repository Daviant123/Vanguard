--[[
Vanguard: Sneak + Invisible on the whole party with Accession (1.17.0, his request 2027-01-01: "make a button that will
allow me to sneak and invisble the entire party using accession both times. also let me select the character that does
it" ... "i should be able to click it").

  The button is in the "Vanguard alts" box on the leader's screen (vg_hud): [Sneak + Invisible party] casts, "by <name>"
  picks who does it (a click goes to the next character with Scholar as main or sub job). In game: //vg si
  (this character does it) or //vg si <name> (that character does it); long name //vg sneakinvis.

  The caster: Light Arts first if neither Light Arts nor Addendum: White is up, then Accession -> Sneak on itself,
  Accession -> Invisible on itself (Accession makes each reach the party members around it). Needs Scholar as main or sub,
  both spells learned, 2 stratagem charges, not silenced. Vanguard's own actions wait while it runs (busy_until), so
  nothing else uses the Accession. Only normal game commands (/ja, /ma).
]]

local util = require('vg_util')

local stealth = {}
local S, state, h
local running = false
local started_at = 0
-- (1.19.3 audit: the caster's whole Vanguard waits while this runs - Vanguard.lua tick. If the coroutine ever died
-- mid-way (an error can't be caught around coroutine.sleep: no yield inside pcall), `running` would stay true and the
-- character would stand idle for good. The longest the sequence can take is about 60 s: after MAX_SECS it counts as over.)
local MAX_SECS = 75

local function clock() return os.clock() end
local SNEAK, INVIS = 137, 136

-- Can a character with this job string ("WHM/SCH") do it? (Accession: Scholar main or sub; Sneak / Invisible come
-- with WHM, RDM or SCH - the Scholar side already gives them.)
function stealth.job_ok(job)
    job = (job or ''):upper()
    local main, sub = job:match('^(%a+)/(%a+)')
    return main == 'SCH' or sub == 'SCH'
end

local function has_buff(player, name)
    local id = util.buff_id(name)
    for _, b in ipairs(player.buffs or {}) do if b == id then return true end end
    return false
end

local function ja_ready(name)
    local ja = util.ability(name)
    if not ja then return false end
    local r = (windower.ffxi.get_ability_recasts() or {})[ja.recast_id] or 0
    return r <= 0 or ja.recast_id == 231        -- (stratagems share one recast: their charges are counted instead)
end

-- What stops this character now, or nil.
function stealth.problem(player)
    player = player or windower.ffxi.get_player()
    if not player then return 'not logged in' end
    if player.main_job ~= 'SCH' and player.sub_job ~= 'SCH' then return 'needs Scholar as main or sub job' end
    local spells = windower.ffxi.get_spells() or {}
    if not spells[SNEAK] or not spells[INVIS] then return "hasn't learned Sneak and Invisible" end
    if player.status ~= 0 and player.status ~= 1 then return 'busy (KO, resting or in a menu)' end
    for _, n in ipairs({ 'silence', 'mute', 'Amnesia', 'sleep', 'stun', 'petrification', 'terror' }) do
        if has_buff(player, n) then return 'can\'t act (' .. n .. ')' end
    end
    local strat = package.loaded.vg_strat
    local ch = strat and strat.charges and strat.charges(player) or 0
    if ch < 2 then return ('needs 2 stratagem charges (has %d)'):format(ch) end
    if ((player.vitals or {}).mp or 0) < 27 then return 'not enough MP (27)' end
    return nil
end

local function hold(secs)
    state.busy_until = math.max(state.busy_until or 0, clock() + secs)
    state.casting_until = math.max(state.casting_until or 0, clock() + secs)
end

-- wait up to secs for f() to be true (sleeps: this runs in its own coroutine, never inside pcall)
local function wait_for(secs, f)
    local t = clock()
    while clock() - t < secs do
        if f() then return true end
        hold(1)
        coroutine.sleep(0.25)
    end
    return f()
end

local function me() return windower.ffxi.get_player() or {} end

local function cast_one(spell_name)
    if not wait_for(4, function() return ja_ready('Accession') end) then return false, 'Accession not ready' end
    windower.send_command('input /ja "Accession" <me>')
    if not wait_for(3, function() return has_buff(me(), 'Accession') end) then return false, 'Accession did not go off' end
    coroutine.sleep(1.2)                                          -- (the ability's own delay before a spell)
    local sp = util.spell(spell_name)
    local sid = sp and sp.recast_id
    if sid and not wait_for(10, function() return ((windower.ffxi.get_spell_recasts() or {})[sid] or 0) <= 0 end) then
        return false, spell_name .. ' still on recast'
    end
    windower.send_command(('input /ma "%s" <me>'):format(spell_name))
    -- done when the Accession buff is used up (the spell went off), or give up after its cast time + 5 s
    if not wait_for(((sp and sp.cast_time) or 3) + 5, function() return not has_buff(me(), 'Accession') end) then
        return false, spell_name .. ' did not go off (interrupted?)'
    end
    h.log(spell_name .. ' -> the party (Accession)')
    coroutine.sleep(1.5)
    return true
end

local function sequence()
    local player = windower.ffxi.get_player()
    hold(3)
    if player and not has_buff(player, 'Light Arts') and not has_buff(player, 'Addendum: White') then
        if not util.ability('Light Arts') or not ja_ready('Light Arts') then
            running = false
            h.log('Sneak + Invisible: Light Arts is not ready: stopped')
            return
        end
        windower.send_command('input /ja "Light Arts" <me>')
        if not wait_for(3, function() return has_buff(me(), 'Light Arts') end) then
            running = false
            h.log('Sneak + Invisible: Light Arts did not go off: stopped')
            return
        end
        coroutine.sleep(1.2)
    end
    for _, sp in ipairs({ 'Sneak', 'Invisible' }) do
        local ok, why = cast_one(sp)
        if not ok then
            running = false
            state.busy_until, state.casting_until = clock(), clock()
            h.log('Sneak + Invisible: ' .. why .. ': stopped')
            return
        end
    end
    running = false
    state.busy_until, state.casting_until = clock(), clock()
    h.log('Sneak + Invisible: done (stand close to the caster: Accession reaches the members around it)')
end

-- This character does it.
function stealth.start()
    if running then h.log('Sneak + Invisible: already going') return end
    local why = stealth.problem()
    if why then
        h.log('Sneak + Invisible: ' .. why)
        -- (the leader clicked it on its box: tell it too)
        if S.leader ~= '' then
            windower.send_ipc_message(('vg_alert %s %s|Sneak + Invisible: %s'):format(S.leader, (me().name or '?'), why))
        end
        return
    end
    running, started_at = true, clock()
    h.log('Sneak + Invisible: Accession -> Sneak, Accession -> Invisible')
    coroutine.schedule(sequence, 0)
end

function stealth.running()
    if running and clock() - started_at > MAX_SECS then
        running = false
        state.busy_until, state.casting_until = clock(), clock()
        h.log('Sneak + Invisible: took too long - stopped, back to normal')
    end
    return running
end

-- //vg sneakinvis [name] (//vg si)
function stealth.command(player, who)
    if not who or who == '' or who:lower() == player.name:lower() then return stealth.start() end
    windower.send_ipc_message(('vg_send %s %s vg sneakinvis'):format(player.name, who))
    h.log('Sneak + Invisible: asked ' .. who)
end

function stealth.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return stealth
