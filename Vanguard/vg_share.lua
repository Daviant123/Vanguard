--[[
Vanguard: characters sharing what they do, and sending commands (round 7, 2026-10-15; after HealBot's
IPC debuff sharing and the Send addon from Byrth's dualboxing guide).

  Shared enfeebles   When one character casts an enfeeble on a mob ("vg_debuff <mob> <spell> cast") the others
                     wait; when it lands ("landed") they never cast it on that mob; if it's resisted they may try.
  Healer teamwork    A healer starting a cure tells the others ("vg_cure <healer> <target> <seconds>"); they
                     leave that member to it for the cast time, unless the member drops under share.emergency
                     (35%). A Curaga covers everyone.
  //vg send <command>          on every other character   (e.g. //vg send /ma "Haste" CharA, //vg send warp)
  //vg sendall <command>       on every character, this one too
  //vg sendto <name> <command> on one character
                     A command starting with / is typed into the game (input /...); anything else is a Windower
                     command (e.g. another addon's command).

All over Windower's local IPC; the commands themselves are normal game / Windower commands.
]]

local share = {}
local util = require('vg_util')
local S, state, h

local function clock() return os.clock() end

------------------------------------------------------------------------
-- Enfeebles
------------------------------------------------------------------------
function share.debuff(mob_id, spell, what)
    windower.send_ipc_message(('vg_debuff %d %s %s'):format(mob_id, spell, what))
end

function share.on_debuff(mob_id, spell, what)
    state.debuffs[mob_id] = state.debuffs[mob_id] or {}
    local r = state.debuffs[mob_id][spell] or { tries = 0, landed = false }
    state.debuffs[mob_id][spell] = r
    if what == 'landed' then r.landed = true
    elseif what == 'cast' then r.other_until = clock() + 8
    elseif what == 'resisted' then r.other_until, r.resisted = nil, true end
end

-- Someone else is casting it right now / it already landed.
function share.debuff_blocked(r) return r.landed or (r.other_until and clock() < r.other_until) end

------------------------------------------------------------------------
-- Cures
------------------------------------------------------------------------
local my_claim            -- { target = lower name or '*', at } my last "I'm curing X" (for share.release)

function share.cure(player, target, seconds)
    my_claim = { target = target:lower(), at = clock() }
    windower.send_ipc_message(('vg_cure %s %s %d'):format(player.name, target, math.max(1, math.ceil(seconds))))
end

-- The game refused my cure because I can't see this member (1.3.0, CurePlease audit 3.1): take back my claim on him
-- (or my Curaga's claim on everyone), so the other healers don't keep leaving him to me. "vg_cure <me> <who> 0" =
-- released (real claims are always 1 s or more). Returns true when a claim was taken back.
function share.release(player, name)
    if not my_claim or clock() - my_claim.at > 15 or type(name) ~= 'string' then return false end
    local n = name:lower()
    if my_claim.target ~= n and my_claim.target ~= '*' then return false end
    windower.send_ipc_message(('vg_cure %s %s 0'):format(player.name, my_claim.target == '*' and '*' or name))
    my_claim = nil
    return true
end

-- I can't see this member (cant_see): told to the others so the team planner's split doesn't keep him mine
-- ("vg_unseen <me> <who> <seconds>", see plan.cure_elsewhere).
function share.unseen(player, name, seconds)
    windower.send_ipc_message(('vg_unseen %s %s %d'):format(player.name, name, math.ceil(seconds)))
end

function share.on_unseen(player, from, target, seconds)
    if from:lower() == player.name:lower() then return end
    state.unseen_by = state.unseen_by or {}
    state.unseen_by[target:lower() .. '#' .. from:lower()] = clock() + (tonumber(seconds) or 3) + 1
end

-- does this healer report he can't see this member right now?
function share.unseen_by(healer, member_name)
    local t = (state.unseen_by or {})[tostring(member_name):lower() .. '#' .. tostring(healer):lower()]
    return t ~= nil and clock() < t
end

function share.on_cure(player, from, target, seconds)
    if from:lower() == player.name:lower() then return end
    state.cured = state.cured or {}
    -- 0 = the healer took his claim back (share.release). (A second healer's claim on the same member is only one
    -- line of state here; it goes too - the worst case is that member being looked at again, not left alone.)
    if tonumber(seconds) == 0 then state.cured[target:lower()] = nil return end
    state.cured[target:lower()] = clock() + (tonumber(seconds) or 3) + 1
end

-- Any other player's cure on its way (1.11.0, his "complete all" 2026-12-28, item 2: "healer watches other healers. In an
-- alliance, CharB skips a cure when another healer's cure is about to land on the same person"). Read from the action
-- event everyone in the zone sends: a Cure starting (category 8, 24931) marks its target for the cast time + 1 s, like a
-- Vanguard healer's vg_cured message does; an interrupt (28787) or the cast landing (category 4) clears it.
-- Below share.emergency HP% (35) she cures anyway (being_cured says no there).
local SINGLE_CURES = { ['Cure'] = true, ['Cure II'] = true, ['Cure III'] = true, ['Cure IV'] = true, ['Cure V'] = true,
                       ['Cure VI'] = true, ['Full Cure'] = true, ['Cura'] = true }
local others = {}       -- [caster id] = the lower-case name of whom their cure is going to

function share.on_action(act, my_id, spells)
    if not act or act.actor_id == my_id then return end
    state.cured = state.cured or {}
    if act.category == 8 then
        local t = act.targets and act.targets[1]
        local a = t and t.actions and t.actions[1]
        if act.param == 24931 and a then
            local sp = spells[a.param]
            local mob = sp and SINGLE_CURES[sp.en] and windower.ffxi.get_mob_by_id(t.id)
            if mob and mob.name then
                local key = mob.name:lower()
                local untl = clock() + (sp.cast_time or 2) + 1
                if not state.cured[key] or state.cured[key] < untl then state.cured[key] = untl end
                others[act.actor_id] = key
            end
        elseif act.param == 28787 and others[act.actor_id] then
            state.cured[others[act.actor_id]] = nil
            others[act.actor_id] = nil
        end
    elseif act.category == 4 and others[act.actor_id] then
        state.cured[others[act.actor_id]] = clock() + 1   -- (landed: the party list shows the new HP within a second)
        others[act.actor_id] = nil
    end
end

-- Another healer is already curing this member (or the whole party with Curaga)?
function share.being_cured(member)
    local c = state.cured or {}
    if member.hpp < (tonumber(S.share.emergency) or 35) then return false end
    local t1, t2 = c[member.name:lower()], c['*']
    return (t1 and clock() < t1) or (t2 and clock() < t2) or false
end

------------------------------------------------------------------------
-- Raises (1.4.0, Maru-gun audit 2.6): "vg_raise <me> <who>" when my Raise goes out, so the other healers don't
-- raise the same KO'd member too (state.raised: do_raise leaves him for 60 s, as it does after its own raise).
------------------------------------------------------------------------
function share.raise(player, target)
    windower.send_ipc_message(('vg_raise %s %s'):format(player.name, target))
end

function share.on_raise(player, from, target)
    if from:lower() == player.name:lower() or type(target) ~= 'string' then return end
    for _, m in ipairs(h.party_members and h.party_members(50) or {}) do
        if m.name:lower() == target:lower() then target = m.name break end
    end
    state.raised[target] = clock()
end

------------------------------------------------------------------------
-- Sleep immunity (Phase 2 item 2.8): "vg_sleepimm <mob id>" when Sleep has no effect on a mob (or it completely
-- resists, or resisted 3 times without ever landing): the others stop trying sleep on that mob too (mages.crowd /
-- the enfeebler read state.sleep_immune).
------------------------------------------------------------------------
function share.sleep_immune(mob_id)
    windower.send_ipc_message(('vg_sleepimm %d'):format(mob_id))
end

function share.on_sleep_immune(mob_id)
    mob_id = tonumber(mob_id)
    if not mob_id then return end
    state.sleep_immune = state.sleep_immune or {}
    state.sleep_immune[mob_id] = true
    state.slept = state.slept or {}
    state.slept[mob_id] = nil
end

------------------------------------------------------------------------
-- Sending commands to the other characters
------------------------------------------------------------------------
local function run(cmd)
    if cmd:sub(1, 1) == '/' then windower.send_command('input ' .. cmd) else windower.send_command(cmd) end
end

function share.send(player, who, cmd)
    if not cmd or cmd == '' then h.log('Usage: //vg send <command>   //vg sendall <command>   //vg sendto <name> <command>') return end
    windower.send_ipc_message(('vg_send %s %s %s'):format(player.name, who, cmd))
    if who == '**' then run(cmd) end
    h.log(('Sent to %s: %s'):format(who == '*' and 'the others' or (who == '**' and 'everyone') or who, cmd))
end

function share.on_send(player, from, who, cmd)
    if from:lower() == player.name:lower() then return end
    if who ~= '*' and who ~= '**' and who:lower() ~= player.name:lower() then return end
    local pmob, phealer = cmd:match('^vg:provoke (%d+) (%S+)$')
    if pmob then share.on_provoke(player, tonumber(pmob), phealer) return end
    run(cmd)
end

------------------------------------------------------------------------
-- Provoke for a healer who is being hit (Phase 2, 2.6). The healer's Vanguard sends "vg:provoke <mob id> <healer>"
-- over the send path above (vg_send ... *); the tank's Vanguard answers with /ja "Provoke" on that mob when it has
-- Provoke ready - a normal game command, on <t> or <bt> when that is the mob (picking a mob by its id would take a
-- packet, so a mob that is neither is left to the healer's own defence). Who answers: a character on the tank role,
-- or a Paladin / Rune Fencer; share.provoke false (//vg set share.provoke false) = never.
------------------------------------------------------------------------
function share.provoke(player, mob_id)
    windower.send_ipc_message(('vg_send %s * vg:provoke %d %s'):format(player.name, mob_id, player.name))
end

local PROVOKE_RANGE = 17
function share.on_provoke(player, mob_id, healer)
    if S.share and S.share.provoke == false then return false end
    if S.enabled == false then return false end
    local role = state.profile and state.profile.role or ''
    if role ~= 'tank' and player.main_job ~= 'PLD' and player.main_job ~= 'RUN' then return false end
    if (player.status ~= 0 and player.status ~= 1) or util.has_buff(player.buffs, 16) or util.incapacitated(player.buffs) then return false end
    local ja = util.ability('Provoke')
    if not ja or not util.ability_ready(ja) then return false end
    state.provoked = state.provoked or {}
    if clock() - (state.provoked[mob_id] or -99) < 8 then return false end
    local mob = windower.ffxi.get_mob_by_id(mob_id)
    if not mob or mob.spawn_type ~= 16 or (mob.hpp or 0) <= 0 or util.dist(mob) > PROVOKE_RANGE then return false end
    local tgt
    local t, bt = windower.ffxi.get_mob_by_target('t'), windower.ffxi.get_mob_by_target('bt')
    if t and t.id == mob.id then tgt = '<t>' elseif bt and bt.id == mob.id then tgt = '<bt>' end
    if not tgt then
        -- (2.6 review: say why nothing happened - a mob that is neither my target nor the battle target can't be picked
        -- without a packet; once per mob every 15 s)
        state.provoke_note = state.provoke_note or {}
        if clock() - (state.provoke_note[mob_id] or -99) >= 15 then
            state.provoke_note[mob_id] = clock()
            h.log(('Provoke asked for %s (hitting %s): not my target, so I can\'t aim it'):format(mob.name or 'a mob', healer))
        end
        return false
    end
    state.provoked[mob_id] = clock()
    windower.send_command(('input /ja "%s" %s'):format(ja.en, tgt))
    state.busy_until = math.max(state.busy_until or 0, clock() + 1.5)
    h.log(('Provoke: %s is hitting %s'):format(mob.name or 'a mob', healer))
    return true
end

function share.init(settings, runtime_state, helpers)
    S, state, h = settings, runtime_state, helpers
end

return share
