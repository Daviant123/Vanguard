--[[
Vanguard triggers: "if this, then that" rules.

Rule format (one per settings.triggers.tN entry):
    condition [and condition ...] -> command [| cooldown seconds]

Conditions:
    hpp<40   mpp<30   tp>=1000            your own HP%/MP%/TP (operators: < <= > >= ==)
    hpp:Name<50                            a party member's HP%
    party_hpp<50                           any party member below 50% HP
    mob_hpp<25                             battle target HP%
    buff:Haste      !buff:Haste            you have / don't have a buff
    engaged   idle   resting               your status
    mob:Name                               battle target name contains Name
    readies:Ability Name                   a mob started a TP move in the last 3s
    casts:Spell Name                       a mob started casting in the last 3s
    chat:some text                         a chat line containing the text in the last 5s

Cooldown: a number of seconds, or "once" = once per battle target (EasyFarm-style battle lists).

Examples:
    mob:Locus and engaged -> input /ja "Provoke" <t> | once
    hpp<35 and engaged -> input /ja "Sentinel" <me> | 60
    readies:Hurricane Wing -> input /ma "Stoneskin" <me> | 30
    mpp<25 and idle -> input /heal | 30
]]

local util = require('vg_util')

local triggers = {}

local recent = { readies = {}, casts = {}, chat = {} }
local names_seen = { readies = {}, casts = {} }   -- TP moves / spells mobs were seen using (for the app's menus)
local fired = {}

local function now() return os.clock() end

function triggers.note_mob(kind, name, actor)
    recent[kind][#recent[kind] + 1] = { name = name:lower(), orig = name, t = now() }
    if #recent[kind] > 20 then table.remove(recent[kind], 1) end
    local list = names_seen[kind]
    if list then
        for i = #list, 1, -1 do if list[i] == name then table.remove(list, i) end end
        list[#list + 1] = name
        if #list > 30 then table.remove(list, 1) end
    end
end

-- The app's Enemy watch: the last TP move / spell a mob readied, if it was in the last few seconds.
function triggers.last_move(secs)
    local best
    for _, kind in ipairs({ 'readies', 'casts' }) do
        local e = recent[kind][#recent[kind]]
        if e and now() - e.t <= (secs or 6) and (not best or e.t > best.t) then best = { n = e.orig or e.name, k = kind, t = e.t } end
    end
    return best and { n = best.n, k = best.k } or nil
end

-- The app's Reactions builder: moves / spells seen lately (newest last).
function triggers.seen_names()
    return { readies = names_seen.readies, casts = names_seen.casts }
end

function triggers.note_chat(text, mode)
    if type(text) ~= 'string' then return end
    triggers.chat_refused(text, mode)      -- (a refusal of a rule just sent, below)
    recent.chat[#recent.chat + 1] = { name = text:lower(), t = now() }
    if #recent.chat > 30 then table.remove(recent.chat, 1) end
end

local function seen(kind, text, window)
    text = text:lower()
    for i = #recent[kind], 1, -1 do
        local e = recent[kind][i]
        if now() - e.t > window then break end
        if (kind == 'chat' and e.name:find(text, 1, true)) or e.name == text then return true end
    end
    return false
end

local function compare(a, op, b)
    if op == '<' then return a < b
    elseif op == '<=' then return a <= b
    elseif op == '>' then return a > b
    elseif op == '>=' then return a >= b
    elseif op == '==' or op == '=' then return a == b end
    return false
end

local function party()
    local out = {}
    local p = windower.ffxi.get_party()
    if not p then return out end
    for _, k in ipairs({'p0', 'p1', 'p2', 'p3', 'p4', 'p5'}) do
        if p[k] and p[k].name then out[#out + 1] = p[k] end
    end
    return out
end

local function check(cond, player)
    cond = util.trim(cond)
    local lc = cond:lower()

    if lc == 'engaged' then return player.status == 1 end
    if lc == 'idle' then return player.status == 0 end
    if lc == 'resting' then return player.status == 33 end
    local mobname = cond:match('^[Mm]ob:(.+)$')
    if mobname then
        local bt = windower.ffxi.get_mob_by_target('bt') or windower.ffxi.get_mob_by_target('t')
        return bt ~= nil and bt.name:lower():find(util.trim(mobname):lower(), 1, true) ~= nil
    end

    local neg, buffname = cond:match('^(!?)buff:(.+)$')
    if buffname then
        local has = util.has_buff(player.buffs, util.buff_id(util.trim(buffname)))
        return (neg == '!') ~= has
    end

    local kind, text = cond:match('^(%a+):(.+)$')
    if kind == 'readies' or kind == 'casts' then return seen(kind, util.trim(text), 3) end
    if kind == 'chat' then return seen('chat', util.trim(text), 5) end

    local stat, who, op, num = cond:match('^([%a_]+):?([^<>=]*)%s*([<>=]+)%s*(%d+)$')
    if not stat then return false end
    stat, who, num = stat:lower(), util.trim(who), tonumber(num)

    if stat == 'party_hpp' then
        for _, m in ipairs(party()) do
            if m.hpp > 0 and compare(m.hpp, op, num) then return true end
        end
        return false
    elseif stat == 'mob_hpp' then
        local bt = windower.ffxi.get_mob_by_target('bt')
        return bt ~= nil and compare(bt.hpp, op, num)
    elseif who ~= '' then
        for _, m in ipairs(party()) do
            if m.name:lower() == who:lower() then
                return compare(m[stat] or 0, op, num)
            end
        end
        return false
    end

    local v = player.vitals
    if stat == 'hpp' then return compare(v.hpp, op, num) end
    if stat == 'mpp' then return compare(v.mpp, op, num) end
    if stat == 'tp' then return compare(v.tp, op, num) end
    return false
end

local function parse(rule)
    local conds, action = rule:match('^(.-)%s*%->%s*(.+)$')
    if not conds then return nil end
    local cmd, cd = action:match('^(.-)%s*|%s*(%w+)%s*$')
    cmd = cmd or action
    if cd == 'once' then return nil, nil, nil, true, conds, cmd end
    local list = {}
    for c in (conds .. ' and '):gmatch('(.-)%s+and%s+') do
        if util.trim(c) ~= '' then list[#list + 1] = c end
    end
    return list, util.trim(cmd), tonumber(cd) or 10
end

local function parse_rule(rule)
    local list, cmd, cd, once, conds, ocmd = parse(rule)
    if once then
        list = {}
        for c in (conds .. ' and '):gmatch('(.-)%s+and%s+') do
            if util.trim(c) ~= '' then list[#list + 1] = c end
        end
        return list, util.trim(ocmd), 5, true
    end
    return list, cmd, cd, false
end

local fired_on = {}   -- [rule key] = mob id it fired on (for "once")

-- Returns true if a trigger fired this tick.
-- A weapon skill can only be used engaged, and anything aimed at the battle target needs one: a rule like
-- "tp>=1000 -> vg act ws bt Atonement" (no "engaged") kept firing between fights - his report, 2026-10-17 - so such
-- commands wait until they can work (without using up the rule's cooldown).
local settings_ref
local function can_work(cmd, player, bt)
    local c = ' ' .. cmd:lower() .. ' '
    local ws = c:find(' act ws ', 1, true) or c:find('/ws ', 1, true) or c:find('/weaponskill ', 1, true)
    if ws and player.status ~= 1 then return false end
    -- a reactive skillchain follow-up (vg_scfollow) is waiting for its moment: it owns the TP, the rule waits
    if ws and require('vg_scfollow').owns_tp(player, windower.ffxi.get_mob_by_target('t')) then return false end
    -- a finishing weapon skill is set (vg_finish): it owns the TP - a reaction firing the same weapon skill (or any,
    -- when TP is saved for the finisher) would spend it before the mob is low enough to die from it
    local fin = settings_ref and settings_ref.ws and settings_ref.ws.finish or ''
    -- (with "only when a Magian trial needs that mob", only while one does)
    local active = true
    if ws and settings_ref and settings_ref.ws and settings_ref.ws.finish_trial_only then
        local ok, tr = pcall(require, 'vg_trials')
        active = ok and ((tr.assisting and tr.assisting()) or (tr.wants and bt and bt.name and tr.wants(bt.name, fin))) or false
    end
    if ws and active and fin ~= '' and fin:lower() ~= 'none' then
        if c:find(fin:lower(), 1, true) or settings_ref.ws.finish_save or (tonumber(settings_ref.ws.finish_at) or 25) <= 0 then return false end
    end
    local at_bt = c:find('<bt>', 1, true) or c:find(' act %a+ bt ')
    if at_bt and not bt then return false end
    return true
end

-- Rules run in a fixed order (1.5, Silmaril compare 2026-12): t1, t2, ... t10 by number, then any other keys sorted.
-- pairs() ran them in a random order, so which of two rules that both matched fired first changed from tick to tick.
local function ordered_keys(list)
    local keys = {}
    for k in pairs(list) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        local na, nb = tostring(a):match('^t(%d+)$'), tostring(b):match('^t(%d+)$')
        if na and nb then return tonumber(na) < tonumber(nb) end
        if na or nb then return na ~= nil end
        return tostring(a) < tostring(b)
    end)
    return keys
end
triggers.ordered_keys = ordered_keys

-- The weapon skill a command uses ("vg act ws bt Atonement", "input /ws "Savage Blade" <t>"), or nil.
local function ws_of(cmd)
    local name = cmd:match('^%s*[Vv][Gg]%s+[Aa][Cc][Tt]%s+[Ww][Ss]%s+%S+%s+(.-)%s*$')
    if not name then
        name = cmd:match('/ws%s+"([^"]+)"') or cmd:match('/weaponskill%s+"([^"]+)"')
            or cmd:match('/ws%s+(.-)%s*<') or cmd:match('/weaponskill%s+(.-)%s*<')
    end
    if not name then return nil end
    name = util.trim((name:gsub('^"(.*)"$', '%1')))
    return name ~= '' and name or nil
end

-- Can I use this weapon skill right now? I need 1000 TP, and it must fit the weapon in my hands (util.ws_fits, the
-- same check as the other weapon skill senders: an empty list - just zoned, Amnesia - counts as "don't know, allow";
-- a refusal then counts towards the pause below). "tp>=1000 -> vg act ws bt Atonement" kept firing on jobs / weapons
-- without Atonement: 311 "Unable to use weapon skill" on 2026-12-09.
local function ws_usable(name, player)
    if (player.vitals and player.vitals.tp or 0) < 1000 then return false end
    return util.ws_fits(name)
end
triggers.ws_of, triggers.ws_usable = ws_of, ws_usable

-- The spell a command casts and its target ("vg act ma me Banish" -> "Banish", "me"; "input /ma "Cure" <t>"), or nil.
local function ma_of(cmd)
    local tg, name = cmd:match('^%s*[Vv][Gg]%s+[Aa][Cc][Tt]%s+[Mm][Aa]%s+(%S+)%s+(.-)%s*$')
    if not name then
        name, tg = cmd:match('/ma%s+"([^"]+)"%s*(%S*)')
        if not name then name, tg = cmd:match('/magic%s+"([^"]+)"%s*(%S*)') end
    end
    if not name then return nil end
    name = util.trim((name:gsub('^"(.*)"$', '%1')))
    return name ~= '' and name or nil, (tg or ''):lower():gsub('[<>]', '')
end

-- Can this rule's spell be cast at all? Not when this job can't cast it (his SAM CharB, 2026-12-15: "vg act ma me
-- Banish" every 30 s, "...A command error occurred."), and never an enemy-only spell on yourself (Banish, Addle on
-- <me>). Said once per rule.
local told_ma = {}
local function ma_usable(key, name, tg, player)
    local sp = util.spell(name)
    if not sp then return true end                      -- (not a spell name it knows: let the game decide)
    local why
    if (tg == 'me' or tg == 'self') and util.targets and util.targets(sp, 'Enemy') and not util.targets(sp, 'Self') then
        why = name .. ' can only be cast on a monster, not on yourself'
    elseif not util.can_cast(sp, player) then
        why = ('%s/%s can\'t cast %s'):format(player.main_job or '?', player.sub_job or '?', name)
    end
    if why then
        local k = key .. '|' .. (player.main_job or '') .. '|' .. (player.sub_job or '')
        if not told_ma[k] then
            told_ma[k] = true
            windower.add_to_chat(207, ('[Vanguard] trigger %s skipped: %s'):format(key, why))
        end
        return false
    end
    return true
end
triggers.ma_of, triggers.ma_usable = ma_of, ma_usable

-- Reaction rules that can never work - a monster-only spell cast on yourself ("vg act ma me Banish", "... Addle") - are
-- removed when Vanguard loads (his "clean the rules", 2026-12-17: the 12-15 Banish / Addle rules). Removed = '' like the
-- app's x (it also hides a rule of the same key in settings.xml's global section). Returns the keys removed.
function triggers.cleanup(settings)
    local gone = {}
    for _, key in ipairs(ordered_keys(settings.triggers or {})) do
        local rule = settings.triggers[key]
        if type(rule) == 'string' and rule ~= '' then
            local _, cmd = parse_rule(rule)
            local name, tg = nil, nil
            if cmd then name, tg = ma_of(cmd) end
            local sp = name and util.spell(name)
            if sp and (tg == 'me' or tg == 'self') and util.targets(sp, 'Enemy') and not util.targets(sp, 'Self') then
                settings.triggers[key] = ''
                gone[#gone + 1] = ('%s (%s)'):format(key, rule)
            end
        end
    end
    return gone
end

-- What kind of action a command asks the game for (the game answers only those): 'ws', 'ma', 'ja', 'ra', 'item',
-- or nil ("input /echo", "vg mode ...", a macro... - the game never answers, so nothing can be refused).
local function cmd_kind(cmd)
    local c = ' ' .. cmd:lower() .. ' '
    if ws_of(cmd) or c:find(' act ws ', 1, true) or c:find('/ws ', 1, true) or c:find('/weaponskill ', 1, true) then return 'ws' end
    if c:find(' act ma ', 1, true) or c:find('/ma ', 1, true) or c:find('/magic ', 1, true) or c:find('/song ', 1, true)
        or c:find('/ninjutsu ', 1, true) or c:find('/nin ', 1, true) or c:find('/sing ', 1, true) then return 'ma' end
    if c:find(' act ja ', 1, true) or c:find('/ja ', 1, true) or c:find('/jobability ', 1, true) or c:find('/pet ', 1, true)
        or c:find('/jobabil ', 1, true) then return 'ja' end
    if c:find('/ra ', 1, true) or c:find('/range ', 1, true) or c:find('/shoot ', 1, true) then return 'ra' end
    if c:find('/item ', 1, true) then return 'item' end
    return nil
end
triggers.cmd_kind = cmd_kind

-- Stop a rule that keeps failing: 3 identical refusals in a row ("Unable to use weapon skill", "You must wait
-- longer", "Unable to cast spells"...) pause it until my job or main weapon changes, or for 5 minutes.
-- A refusal only counts against a rule whose command is of a kind it answers (a weapon skill refusal - often from
-- Vanguard's own auto weapon skill - never counts against a "/ma" or "input /echo" rule). ANY = every kind.
local PAUSE_SECS, FAIL_LIMIT, ANSWER_SECS = 300, 3, 3
local WS, MA, JA = { ws = true }, { ma = true }, { ja = true }
local ANY = { ws = true, ma = true, ja = true, ra = true, item = true }
local REFUSED_MSGS = {                     -- action messages the game sends when what I asked for doesn't happen
    [89] = { 'unable to use weapon skill', WS }, [90] = { 'unable to use weapon skill', WS },
    [190] = { 'unable to use weapon skill', WS }, [192] = { 'not enough TP', WS },
    [87] = { 'unable to use job ability', JA }, [88] = { 'unable to use job ability', JA },
    [428] = { 'unable to use job ability', JA }, [661] = { 'unable to use job ability', JA },
    [665] = { 'unable to use job ability', JA },
    [17] = { 'unable to cast', MA }, [18] = { 'unable to cast', MA }, [47] = { 'unable to cast', MA },
    [48] = { 'unable to cast', MA }, [49] = { 'unable to cast', MA }, [313] = { 'unable to cast', MA },
    [94] = { 'must wait longer', ANY }, [217] = { 'cannot see the target', ANY }, [219] = { 'cannot see the target', ANY },
    [71] = { 'cannot perform that action', ANY }, [72] = { 'cannot perform that action', ANY },
    [155] = { 'cannot perform that action', ANY },
    [78] = { 'too far away', ANY }, [198] = { 'too far away', ANY }, [328] = { 'too far away', ANY },
}
-- The same refusals as chat lines: only the game's own sentences, at the start of the line (not party / linkshell /
-- tell chat, not other addons' lines that quote them). "%s" = my name (the game's "<me> cannot use that weapon
-- ability."). They give the same reason as the action message, so the pair counts once.
local REFUSED_TEXT = {
    { '^unable to use weapon skill', 'unable to use weapon skill', WS },
    { '^%s cannot use that weapon ability', 'unable to use weapon skill', WS },
    { '^%s does not have enough tp', 'not enough TP', WS },
    { '^unable to use job ability', 'unable to use job ability', JA },
    { '^unable to cast spells', 'unable to cast', MA },
    { '^you must wait longer', 'must wait longer', ANY },
    { '^you cannot see ', 'cannot see the target', ANY },
}
-- chat modes that are people talking (say, shout, yell, tell, party, linkshell 1/2, emote, unity, assist...): never
-- a refusal, whatever the words
local PLAYER_MODES = { [1] = true, [2] = true, [3] = true, [4] = true, [5] = true, [6] = true, [7] = true,
    [8] = true, [9] = true, [10] = true, [11] = true, [12] = true, [13] = true, [14] = true, [15] = true,
    [211] = true, [212] = true, [213] = true, [214] = true, [220] = true, [221] = true, [222] = true }
local pending = {}         -- [rule key] = { at, rule, kind, answered } - rules sent, waiting for the game's answer
local fails = {}           -- [rule key] = { why, n, rule }
local paused = {}          -- [rule key] = { untl, job, weapon, why }

local function weapon_sig()
    local ok, sig = pcall(function()
        local eq = windower.ffxi.get_items('equipment')
        if type(eq) ~= 'table' or eq.main == nil then return '' end
        local it = windower.ffxi.get_items(eq.main_bag or 0, eq.main)
        return tostring(eq.main_bag) .. ':' .. tostring(eq.main) .. ':' .. tostring(type(it) == 'table' and it.id or '')
    end)
    return ok and sig or ''
end

-- A refusal arrived: it belongs to the newest rule still waiting for an answer whose kind it answers.
local last_refusal         -- { why, at }: the same refusal as an action message and as a chat line counts once
local function failed(why, kinds)
    if last_refusal and last_refusal.why == why and now() - last_refusal.at < 0.5 then return end
    last_refusal = { why = why, at = now() }
    local key, lf
    for k, p in pairs(pending) do
        if not p.answered and now() - p.at <= ANSWER_SECS and kinds[p.kind] and (not lf or p.at > lf.at) then key, lf = k, p end
    end
    if not lf then return end
    lf.answered = true
    local f = fails[key]
    if f and f.why == why and f.rule == lf.rule then f.n = f.n + 1 else f = { why = why, n = 1, rule = lf.rule } fails[key] = f end
    if f.n >= FAIL_LIMIT then
        local p = windower.ffxi.get_player()
        paused[key] = { untl = now() + PAUSE_SECS, job = p and p.main_job, weapon = weapon_sig(), why = why,
                        rule = lf.rule }
        fails[key] = nil
        windower.add_to_chat(207, ('[Vanguard] trigger %s paused: the game refused it %d times in a row (%s); it tries '
            .. 'again after a job or weapon change, or in 5 minutes'):format(key, FAIL_LIMIT, why))
    end
end

-- Called by Vanguard.lua's 'action message' handler for my own messages (one reader of the game's messages).
function triggers.on_message(message_id)
    local m = REFUSED_MSGS[message_id]
    if m then failed(m[1], m[2]) end
end

local function refused_text(text)
    local lc = util.trim(text:gsub('[%c\127-\255]', ''):lower())   -- (colour codes / auto-translate bytes)
    local me = windower.ffxi.get_player()
    local myname = me and me.name and me.name:lower():gsub('%p', '%%%0') or nil
    for _, e in ipairs(REFUSED_TEXT) do
        local pat = e[1]
        if pat:find('%s', 1, true) then pat = myname and pat:gsub('%%s', function() return myname end) or nil end
        if pat and lc:find(pat) then return e[2], e[3] end
    end
end

local function is_paused(key, rule, player)
    local p = paused[key]
    if not p then return false end
    if now() >= p.untl or player.main_job ~= p.job or rule ~= p.rule or weapon_sig() ~= p.weapon then
        paused[key] = nil
        return false
    end
    return true
end
triggers.paused = function(key) return paused[key] end

function triggers.chat_refused(text, mode)
    if type(text) ~= 'string' or next(pending) == nil or PLAYER_MODES[tonumber(mode) or -1] then return end
    local why, kinds = refused_text(text)
    if why then failed(why, kinds) end
end

function triggers.run(settings, player, state)
    settings_ref = settings
    -- each rule sent whose answer window ended without a refusal worked: its run of failures is over
    for k, p in pairs(pending) do
        if now() - p.at > ANSWER_SECS then
            if not p.answered then fails[k] = nil end
            pending[k] = nil
        end
    end
    for _, key in ipairs(ordered_keys(settings.triggers)) do
        local rule = settings.triggers[key]
        if type(rule) == 'string' and rule ~= '' and not is_paused(key, rule, player) then
            local conds, cmd, cooldown, once = parse_rule(rule)
            local bt = windower.ffxi.get_mob_by_target('bt')
            local blocked = once and bt and fired_on[key] == bt.id
            local wsname = cmd and ws_of(cmd)
            local maname, matg = nil, nil
            if cmd then maname, matg = ma_of(cmd) end
            if conds and #conds > 0 and not blocked and (not fired[key] or now() - fired[key] >= cooldown)
                and can_work(cmd, player, bt) and (not wsname or ws_usable(wsname, player))
                and (not maname or ma_usable(key, maname, matg, player)) then
                local ok = true
                for _, c in ipairs(conds) do
                    if not check(c, player) then ok = false break end
                end
                if ok then
                    fired[key] = now()
                    if once and bt then fired_on[key] = bt.id end
                    local kind = cmd_kind(cmd)
                    if kind then pending[key] = { at = now(), rule = rule, kind = kind } end
                    windower.send_command(cmd)
                    windower.add_to_chat(207, '[Vanguard] trigger ' .. key .. ': ' .. cmd)
                    return true
                end
            end
        end
    end
    return false
end

return triggers
