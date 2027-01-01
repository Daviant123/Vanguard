--[[
Vanguard job knowledge base.

For every job: the roles it can fill, the abilities/spells worth automating
(with the conditions they should be used under), preferred weapon skills,
and the module configuration each role should start with.

Action fields
  id       unique key (used for on/off toggles)
  label    text shown in the control panel
  group    Buffs | Offense | Defense | Healing | Support | Debuffs | Pet | Recovery
  kind     ja | ma | ra (ranged attack) | roll (COR) | nuke (best available tier) | pet
  name     exact in-game name (for nuke: list of element spell bases)
  target   <me> | <t> | <bt> | {leader} | lowest (lowest-HP party member)
  when     engaged | combat (party fighting) | idle | always
  buff     keep this buff up on the target (spells fall back to their own status)
  buff_any any of these buffs counts as "up" (Utsusemi shadows)
  buff_ids buff ids that count as "up" (when a name is ambiguous, e.g. storm I / II)
  hpp_below / mpp_below / mpp_above / tp_min / tp_max   your own stats
  party_below  lowest party member HP% below this (healing actions)
  once     once per enemy
  cooldown minimum seconds between uses (default 5)
  pet      none (only without a pet) | present (only with a pet)
  no_pld   skip while a Paladin is in the party (Majesty is better than Protect)
  on       roles where this starts enabled (true = all roles)
  pre      job abilities used on me first, "Diffusion/Chain Affinity" (each only when ready; vg_actions prep)
  pre_mode go (one that isn't ready is left out) | wait (the action waits for it)
  ub       Unbridled spells: learning | wisdom | either (Unbridled Learning / Wisdom goes first by itself)
  fm_min / fm_max  Dancer finishing moves held (vg_dancer)
  step     a Dancer Step: only in melee reach, and only while its Daze on this mob needs it (vg_dancer)
  party_above  not while anyone in the party is under this HP % (Saber Dance: the Waltzes get their turn)
  skip_buffs  not while any of these buffs is up on me
  need_tp     my TP at least this (unlike tp_min it doesn't tie the action to weapon skills)
  refill / refill_at_cap / after_step   a Step only with this few finishing moves left / the same once its Daze is at
              its top level / only once another Step's Daze is at its top level (vg_dancer.step_wanted)
  ws_not / ws_auto   never before these weapon skills / on by itself only for these (switched on by hand: for all)
  skip_acts   not within 4 s of these actions (their buff may not show yet)
  hurt_min with party_below: at least this many party members within reach (10') under it (Divine Waltz)
  first    in the group that runs before weapon skills (emergency heals)
  target 'ailing'  the party member carrying an ailment Healing Waltz removes (vg_dancer)

Only actions the character can actually use right now (job, sub job, level,
spells learned) are shown and executed, so sub-job abilities appear
automatically (e.g. /WAR gives Berserk and Warcry to anyone).
]]

local jobs = {}

local function A(id, label, group, kind, name, opts)
    local a = opts or {}
    a.id, a.label, a.group, a.kind, a.name = id, label, group, kind, name
    a.target = a.target or ((kind == 'ja' or kind == 'roll') and '<me>' or '<me>')
    a.when = a.when or 'engaged'
    return a
end

local COPY = {'Copy Image', 'Copy Image (2)', 'Copy Image (3)', 'Copy Image (4+)'}

------------------------------------------------------------------------
-- Role templates: which modules each role turns on
------------------------------------------------------------------------
jobs.role_modules = {
    tank     = {assist = true, ws = true, actions = true, triggers = true},
    melee    = {follow = true, assist = true, ws = true, actions = true, triggers = true},
    ranged   = {follow = true, assist = true, ws = true, actions = true, triggers = true},
    healer   = {follow = true, heal = true, raise = true, cleanse = true, mana = true, rest = true, actions = true, triggers = true},
    support  = {follow = true, debuff = true, actions = true, rest = true, triggers = true},
    nuker    = {follow = true, burst = true, debuff = true, mana = true, rest = true, actions = true, triggers = true},
    pet      = {follow = true, assist = true, ws = true, actions = true, triggers = true},
}
jobs.role_modules.support_caster = jobs.role_modules.support
-- Roles that should not run into melee range.
jobs.ranged_roles = {ranged = true, healer = true, support = true, nuker = true, support_caster = true}

jobs.role_labels = {
    tank = 'Tank', melee = 'Melee DPS', ranged = 'Ranged DPS', healer = 'Healer',
    support = 'Support (melee party)', support_caster = 'Support (caster party)',
    nuker = 'Nuker', pet = 'Pet DPS',
}

------------------------------------------------------------------------
-- Shared sub-job style blocks (appear for any job that can use them)
------------------------------------------------------------------------
local common = {
    A('berserk', 'Berserk', 'Buffs', 'ja', 'Berserk', {buff = 'Berserk', hpp_above = 50, on = {melee = true, pet = true}}),   -- (defense down: not while hurt)
    A('warcry', 'Warcry', 'Buffs', 'ja', 'Warcry', {buff = 'Warcry', on = {melee = true, tank = true}}),
    A('aggressor', 'Aggressor', 'Buffs', 'ja', 'Aggressor', {buff = 'Aggressor', on = {melee = true}}),
    A('provoke', 'Provoke (hold hate)', 'Defense', 'ja', 'Provoke', {target = '<t>', cooldown = 30, on = {tank = true}}),
    A('hasso', 'Hasso', 'Buffs', 'ja', 'Hasso', {buff = 'Hasso', on = {melee = true}}),
    A('meditate', 'Meditate (build TP)', 'Offense', 'ja', 'Meditate', {tp_max = 1000, on = {melee = true}}),
    A('third_eye', 'Third Eye', 'Defense', 'ja', 'Third Eye', {buff = 'Third Eye'}),
    A('jump', 'Jump', 'Offense', 'ja', 'Jump', {target = '<t>', tp_max = 1000, on = {melee = true}}),
    A('high_jump', 'High Jump', 'Offense', 'ja', 'High Jump', {target = '<t>', tp_max = 1000, on = {melee = true}}),
    A('utsu_ni', 'Utsusemi: Ni (keep shadows)', 'Defense', 'ma', 'Utsusemi: Ni', {buff_any = COPY, when = 'combat', on = {tank = true}}),
    A('utsu_ichi', 'Utsusemi: Ichi (keep shadows)', 'Defense', 'ma', 'Utsusemi: Ichi', {buff_any = COPY, when = 'combat', on = {tank = true}}),
    A('haste_samba', 'Haste Samba', 'Buffs', 'ja', 'Haste Samba', {buff = 'Haste Samba', on = {melee = true}}),
    A('waltz3', 'Curing Waltz III (party heal)', 'Healing', 'ja', 'Curing Waltz III', {target = 'lowest', party_below = 50, when = 'always', cooldown = 6, on = true}),
    A('waltz2', 'Curing Waltz II (party heal)', 'Healing', 'ja', 'Curing Waltz II', {target = 'lowest', party_below = 45, when = 'always', cooldown = 6}),
    A('box_step', 'Box Step (lower defense)', 'Debuffs', 'ja', 'Box Step', {target = '<t>', cooldown = 30}),
    A('light_arts', 'Light Arts', 'Buffs', 'ja', 'Light Arts', {buff = 'Light Arts', when = 'always', on = {healer = true}}),
    A('dark_arts', 'Dark Arts', 'Buffs', 'ja', 'Dark Arts', {buff = 'Dark Arts', when = 'always', on = {nuker = true}}),
    A('refresh_self', 'Refresh (self)', 'Buffs', 'ma', 'Refresh', {when = 'always', on = {healer = true, nuker = true, support = true, tank = true}}),
    A('phalanx_self', 'Phalanx (self)', 'Defense', 'ma', 'Phalanx', {buff = 'Phalanx', when = 'combat', on = {tank = true}}),
    A('stoneskin', 'Stoneskin', 'Defense', 'ma', 'Stoneskin', {when = 'combat'}),
    A('blink', 'Blink', 'Defense', 'ma', 'Blink', {when = 'combat'}),
    A('aquaveil', 'Aquaveil', 'Defense', 'ma', 'Aquaveil', {when = 'always'}),
    A('haste_leader', 'Haste on leader', 'Support', 'ma', 'Haste', {target = '{leader}', when = 'always', on = {healer = true, support = true}}),
    A('cure_self', 'Cure IV on self when low', 'Healing', 'ma', 'Cure IV', {hpp_below = 50, when = 'always', on = {tank = true}}),
    A('flash', 'Flash (enmity)', 'Defense', 'ma', 'Flash', {target = '<t>', cooldown = 20, on = {tank = true}}),
    A('reraise', 'Reraise (self)', 'Recovery', 'ma', 'Reraise', {buff = 'Reraise', when = 'idle'}),
}

------------------------------------------------------------------------
-- Jobs
------------------------------------------------------------------------
jobs.WAR = {
    roles = {'melee', 'tank'},
    ws = {"Ukko's Fury", 'Upheaval', "King's Justice", 'Savage Blade', 'Resolution', 'Steel Cyclone', 'Raging Rush', 'Fell Cleave'},
    actions = {
        A('restraint', 'Restraint', 'Buffs', 'ja', 'Restraint', {buff = 'Restraint', on = {melee = true}}),
        A('blood_rage', 'Blood Rage', 'Buffs', 'ja', 'Blood Rage', {buff = 'Blood Rage', on = {melee = true}}),
        A('retaliation', 'Retaliation', 'Defense', 'ja', 'Retaliation', {buff = 'Retaliation', on = {tank = true}}),
        A('defender', 'Defender', 'Defense', 'ja', 'Defender', {buff = 'Defender', on = {tank = true}}),
        A('warriors_charge', "Warrior's Charge (before WS)", 'Offense', 'ja', "Warrior's Charge", {tp_min = 1000, on = {melee = true}}),
        A('tomahawk', 'Tomahawk (new mob)', 'Debuffs', 'ja', 'Tomahawk', {target = '<t>', once = true}),
        A('mighty_strikes', 'Mighty Strikes (2-hour)', 'Offense', 'ja', 'Mighty Strikes', {}),
    },
}

jobs.MNK = {
    roles = {'melee', 'tank'},
    ws = {'Victory Smite', 'Shijin Spiral', 'Raging Fists', 'Howling Fist', 'Asuran Fists', 'Combo'},
    actions = {
        A('impetus', 'Impetus', 'Buffs', 'ja', 'Impetus', {buff = 'Impetus', on = {melee = true}}),
        A('focus', 'Focus', 'Buffs', 'ja', 'Focus', {buff = 'Focus', on = {melee = true}}),
        A('dodge', 'Dodge', 'Defense', 'ja', 'Dodge', {buff = 'Dodge', on = {tank = true}}),
        A('footwork', 'Footwork', 'Offense', 'ja', 'Footwork', {buff = 'Footwork'}),
        A('counterstance', 'Counterstance', 'Defense', 'ja', 'Counterstance', {buff = 'Counterstance', on = {tank = true}}),
        A('chakra', 'Chakra when HP < 50%', 'Recovery', 'ja', 'Chakra', {hpp_below = 50, when = 'always', on = true}),
        A('mantra', 'Mantra', 'Defense', 'ja', 'Mantra', {}),
        A('hundred_fists', 'Hundred Fists (2-hour)', 'Offense', 'ja', 'Hundred Fists', {}),
    },
}

jobs.WHM = {
    roles = {'healer'},
    ws = {'Black Halo', 'Hexa Strike', 'Realmrazer', 'Judgment'},
    actions = {
        -- Afflatus stance (1.3.0, CurePlease audit 2.2): Solace and Misery replace each other in the game, so only the
        -- one picked on the Job tab (whm.afflatus: solace | misery, default solace = as before) is ever used; the other
        -- one is "owned" by that choice (Vanguard.lua action_owner) and left alone. afflatus = which choice it belongs to.
        A('afflatus_solace', 'Afflatus Solace', 'Buffs', 'ja', 'Afflatus Solace', {buff = 'Afflatus Solace', when = 'always', afflatus = 'solace', on = {healer = true}}),
        A('afflatus_misery', 'Afflatus Misery', 'Buffs', 'ja', 'Afflatus Misery', {buff = 'Afflatus Misery', when = 'always', afflatus = 'misery', on = {healer = true}}),
        -- Divine Caress (1.3.0, audit 2.1): only right before a -na spell is cast on someone (do_status in Vanguard.lua
        -- owns it; reactive = never used from the action list). Off by default: tick it on the Job tab.
        A('divine_caress', 'Divine Caress (right before a -na spell)', 'Healing', 'ja', 'Divine Caress', {when = 'always', reactive = true}),
        A('divine_seal', 'Divine Seal when party is low', 'Healing', 'ja', 'Divine Seal', {party_below = 40, when = 'always', on = {healer = true}}),
        -- (Phase 2, 2.5: 3 or more members under 30 %, not one member under 20 % - a two-hour on one member was wasted;
        -- the emergency check in vg_heal uses it on its own too, by heal.benediction_min)
        A('benediction', 'Benediction when 3+ members are critical (2-hour)', 'Healing', 'ja', 'Benediction', {party_below = 30, hurt_min = 3, reach = 20, when = 'always'}),
        A('regen_leader', 'Regen IV on leader', 'Support', 'ma', 'Regen IV', {target = '{leader}', when = 'combat', on = {healer = true}}),
        A('protectra', 'Protectra V', 'Buffs', 'ma', 'Protectra V', {buff = 'Protect', when = 'always', no_pld = true, on = {healer = true}}),
        A('shellra', 'Shellra V', 'Buffs', 'ma', 'Shellra V', {buff = 'Shell', when = 'always', on = {healer = true}}),
        A('auspice', 'Auspice', 'Buffs', 'ma', 'Auspice', {when = 'combat', on = {healer = true}}),
        A('reraise4', 'Reraise IV (self)', 'Recovery', 'ma', 'Reraise IV', {buff = 'Reraise', when = 'idle', on = {healer = true}}),
        A('boost_str', 'Boost-STR', 'Buffs', 'ma', 'Boost-STR', {when = 'combat'}),
    },
}

jobs.BLM = {
    roles = {'nuker'},
    ws = {'Myrkr', 'Vidohunir', 'Shattersoul'},
    actions = {
        A('free_nuke', 'Free nuke (best tier) between bursts', 'Offense', 'nuke', {'Thunder', 'Blizzard', 'Fire', 'Aero', 'Water', 'Stone'},
          {target = '<bt>', when = 'combat', mpp_above = 30, cooldown = 3, on = {nuker = true}}),
        A('aspir', 'Aspir III when MP < 50%', 'Recovery', 'ma', 'Aspir III', {target = '<bt>', when = 'combat', mpp_below = 50, on = {nuker = true}}),
        A('aspir2', 'Aspir II when MP < 50%', 'Recovery', 'ma', 'Aspir II', {target = '<bt>', when = 'combat', mpp_below = 50, on = {nuker = true}}),
        A('elemental_seal', 'Elemental Seal', 'Offense', 'ja', 'Elemental Seal', {when = 'combat'}),
        A('manawall', 'Mana Wall', 'Defense', 'ja', 'Mana Wall', {buff = 'Mana Wall', when = 'combat'}),
        A('manafont', 'Manafont (2-hour)', 'Offense', 'ja', 'Manafont', {when = 'combat'}),
    },
}

jobs.RDM = {
    roles = {'support', 'nuker', 'melee'},
    ws = {'Savage Blade', 'Chant du Cygne', 'Requiescat', 'Sanguine Blade', 'Seraph Blade', 'Death Blossom', 'Black Halo'},
    actions = {
        A('composure', 'Composure', 'Buffs', 'ja', 'Composure', {buff = 'Composure', when = 'always', on = true}),
        A('refresh3_leader', 'Refresh III on leader', 'Support', 'ma', 'Refresh III', {target = '{leader}', when = 'always', on = {support = true}}),
        A('refresh3_self', 'Refresh III (self)', 'Buffs', 'ma', 'Refresh III', {when = 'always', on = true}),
        A('haste2_leader', 'Haste II on leader', 'Support', 'ma', 'Haste II', {target = '{leader}', when = 'always', on = {support = true}}),
        A('haste2_self', 'Haste II (self)', 'Buffs', 'ma', 'Haste II', {when = 'always', on = {melee = true}}),
        A('phalanx2_leader', 'Phalanx II on leader', 'Support', 'ma', 'Phalanx II', {target = '{leader}', when = 'combat', on = {support = true}}),
        A('temper2', 'Temper II', 'Buffs', 'ma', 'Temper II', {when = 'combat', on = {melee = true}}),
        A('gain_str', 'Gain-STR', 'Buffs', 'ma', 'Gain-STR', {when = 'combat', on = {melee = true}}),
        A('enfire2', 'Enfire II', 'Offense', 'ma', 'Enfire II', {when = 'combat', on = {melee = true}}),
        A('free_nuke', 'Free nuke (best tier)', 'Offense', 'nuke', {'Thunder', 'Blizzard', 'Fire', 'Aero', 'Water', 'Stone'},
          {target = '<bt>', when = 'combat', mpp_above = 40, cooldown = 4, on = {nuker = true}}),
        A('saboteur', 'Saboteur', 'Debuffs', 'ja', 'Saboteur', {when = 'combat'}),
        A('convert', 'Convert at low MP', 'Recovery', 'ja', 'Convert', {mpp_below = 15, hpp_below = 101, when = 'always', on = true, no_panic = true}),
    },
    debuffs = {support = 'Dia III,Distract III,Frazzle III,Slow II,Paralyze II', nuker = 'Dia III,Frazzle III'},
}

jobs.THF = {
    roles = {'melee', 'tank'},
    ws = {"Rudra's Storm", 'Evisceration', 'Exenterator', 'Savage Blade', 'Aeolian Edge'},
    actions = {
        A('sneak_attack', 'Sneak Attack (before WS)', 'Offense', 'ja', 'Sneak Attack', {tp_min = 1000, on = {melee = true}}),
        A('trick_attack', 'Trick Attack (before WS)', 'Offense', 'ja', 'Trick Attack', {tp_min = 1000}),
        A('feint', 'Feint', 'Debuffs', 'ja', 'Feint', {cooldown = 60, on = {melee = true}}),
        A('conspirator', 'Conspirator', 'Buffs', 'ja', 'Conspirator', {buff = 'Conspirator', on = {melee = true}}),
        A('bully', 'Bully', 'Offense', 'ja', 'Bully', {target = '<t>', once = true}),
        A('despoil', 'Despoil', 'Offense', 'ja', 'Despoil', {target = '<t>', cooldown = 60}),
    },
}

jobs.PLD = {
    roles = {'tank'},
    ws = {'Savage Blade', 'Chant du Cygne', 'Requiescat', 'Atonement', 'Sanguine Blade'},
    actions = {
        A('majesty', 'Majesty', 'Buffs', 'ja', 'Majesty', {buff = 'Majesty', when = 'combat', on = {tank = true}}),
        A('crusade', 'Crusade', 'Buffs', 'ma', 'Crusade', {buff = 'Enmity Boost', when = 'always', on = {tank = true}}),
        A('phalanx', 'Phalanx', 'Defense', 'ma', 'Phalanx', {buff = 'Phalanx', when = 'always', on = {tank = true}}),
        A('reprisal', 'Reprisal', 'Defense', 'ma', 'Reprisal', {buff = 'Reprisal', shield = true, when = 'combat', on = {tank = true}}),
        A('enlight2', 'Enlight II', 'Offense', 'ma', 'Enlight II', {buff = 'Enlight', when = 'combat', on = {tank = true}}),
        A('protect5', 'Protect V', 'Defense', 'ma', 'Protect V', {buff = 'Protect', when = 'always', on = {tank = true}}),
        A('shell4', 'Shell IV', 'Defense', 'ma', 'Shell IV', {buff = 'Shell', when = 'always', on = {tank = true}}),
        A('flash_pld', 'Flash (enmity)', 'Defense', 'ma', 'Flash', {target = '<t>', cooldown = 20, on = {tank = true}}),
        A('shield_bash', 'Shield Bash', 'Defense', 'ja', 'Shield Bash', {target = '<t>', cooldown = 15, shield = true, on = {tank = true}}),
        A('palisade', 'Palisade', 'Defense', 'ja', 'Palisade', {buff = 'Palisade', shield = true, on = {tank = true}}),
        A('sentinel', 'Sentinel when HP < 40%', 'Defense', 'ja', 'Sentinel', {hpp_below = 40, on = {tank = true}}),
        A('rampart', 'Rampart when party is low', 'Defense', 'ja', 'Rampart', {party_below = 50, when = 'combat', on = {tank = true}}),
        A('chivalry', 'Chivalry at low MP', 'Recovery', 'ja', 'Chivalry', {mpp_below = 20, tp_min = 1000, on = {tank = true}}),
        A('cure4_self', 'Cure IV on self when low', 'Healing', 'ma', 'Cure IV', {hpp_below = 55, when = 'always', on = {tank = true}}),
        A('invincible', 'Invincible (2-hour)', 'Defense', 'ja', 'Invincible', {hpp_below = 25}),
    },
}

jobs.DRK = {
    roles = {'melee', 'tank'},
    ws = {'Torcleaver', 'Resolution', 'Insurgency', 'Cross Reaper', 'Catastrophe', 'Entropy', 'Savage Blade'},
    actions = {
        A('last_resort', 'Last Resort', 'Buffs', 'ja', 'Last Resort', {buff = 'Last Resort', hpp_above = 50, on = {melee = true}}),
        A('arcane_circle', 'Arcane Circle', 'Buffs', 'ja', 'Arcane Circle', {buff = 'Arcane Circle', on = {melee = true}}),
        A('scarlet_delirium', 'Scarlet Delirium', 'Buffs', 'ja', 'Scarlet Delirium', {buff = 'Scarlet Delirium', on = {melee = true}}),
        A('endark2', 'Endark II', 'Buffs', 'ma', 'Endark II', {buff = 'Endark', when = 'combat', on = {melee = true}}),
        A('dread_spikes', 'Dread Spikes', 'Defense', 'ma', 'Dread Spikes', {when = 'combat', on = {tank = true}}),
        A('absorb_tp', 'Absorb-TP', 'Debuffs', 'ma', 'Absorb-TP', {target = '<t>', cooldown = 60}),
        A('drain3', 'Drain III when HP < 50%', 'Recovery', 'ma', 'Drain III', {target = '<t>', hpp_below = 50, on = true}),
        A('stun', 'Stun', 'Debuffs', 'ma', 'Stun', {target = '<t>', cooldown = 45}),
        A('souleater', 'Souleater', 'Offense', 'ja', 'Souleater', {hpp_above = 60}),
    },
}

jobs.BST = {
    roles = {'pet', 'melee'},
    ws = {'Decimation', 'Ruinator', 'Cloudsplitter', 'Mistral Axe', 'Primal Rend', 'Rampage'},
    actions = {
        A('call_beast', 'Call Beast (the jug picked below, or the one equipped)', 'Pet', 'ja', 'Call Beast', {pet = 'none', when = 'idle', jug = true, on = {pet = true}}),
        A('bestial_loyalty', 'Bestial Loyalty (the jug picked below, or the one equipped)', 'Pet', 'ja', 'Bestial Loyalty', {pet = 'none', when = 'idle', jug = true, on = {pet = true}}),
        A('fight', 'Fight (send pet in)', 'Pet', 'ja', 'Fight', {target = '<t>', pet = 'present', once = true, on = {pet = true}}),
        A('killer_instinct', 'Killer Instinct', 'Buffs', 'ja', 'Killer Instinct', {pet = 'present'}),
        A('spur', 'Spur', 'Pet', 'ja', 'Spur', {pet = 'present', cooldown = 180}),
        -- pet safety (1.11.0, his "complete all" 2026-12-28): a pet near death is saved, then fights again (or a new one is called)
        A('reward', 'Reward when the pet is low (Pet Food in the ammo slot)', 'Pet', 'ja', 'Reward', {pet = 'present', pet_hpp_below = 45, when = 'combat', cooldown = 90, on = {pet = true}}),
        A('heel_low', 'Heel: pull the pet back when it is nearly dead', 'Pet', 'ja', 'Heel', {pet = 'present', pet_hpp_below = 20, when = 'combat', cooldown = 30, on = {pet = true}}),
        -- Ready moves by number, as the game lists them for the pet that's out (a player's ask 2026-12-17: "pet move
        -- 1234", the pet only has 2-4 moves). Used while the pet fights, when enough Ready charges are up (vg_actions).
        A('pet_move_1', 'Pet move 1', 'Pet', 'ready', 1, {pet = 'present', cooldown = 3, on = {pet = true}}),
        A('pet_move_2', 'Pet move 2', 'Pet', 'ready', 2, {pet = 'present', cooldown = 3}),
        A('pet_move_3', 'Pet move 3', 'Pet', 'ready', 3, {pet = 'present', cooldown = 3}),
        A('pet_move_4', 'Pet move 4', 'Pet', 'ready', 4, {pet = 'present', cooldown = 3}),
    },
}

jobs.BRD = {
    roles = {'support', 'support_caster'},
    ws = {"Rudra's Storm", 'Savage Blade', 'Evisceration', 'Mordant Rime'},
    songs = {
        support = 'Honor March,Valor Minuet V,Valor Minuet IV,Blade Madrigal',
        support_caster = "Mage's Ballad III,Mage's Ballad II,Sage Etude,Logical Etude",   -- (there is no "Arcane Etude")
    },
    debuffs = {support = 'Carnage Elegy', support_caster = 'Carnage Elegy'},
    actions = {
        A('nightingale', 'Nightingale (with Songs on: used by the songs)', 'Support', 'ja', 'Nightingale', {when = 'combat', songs_managed = true}),
        A('troubadour', 'Troubadour (with Songs on: used by the songs)', 'Support', 'ja', 'Troubadour', {when = 'combat', songs_managed = true}),
        A('marcato', 'Marcato (with Songs on: used by the songs)', 'Support', 'ja', 'Marcato', {when = 'combat', songs_managed = true}),
        A('soul_voice', 'Soul Voice (2-hour)', 'Support', 'ja', 'Soul Voice', {}),
        -- +1 song while it's up: the songs list's next song (or songs.clarion_song) is sung in the extra slot (vg_bard)
        A('clarion_call', 'Clarion Call (+1 song: with Songs on, used right before the songs)', 'Support', 'ja', 'Clarion Call', {when = 'combat', buff = 'Clarion Call', songs_managed = true}),
    },
}

jobs.RNG = {
    roles = {'ranged'},
    ws = {'Last Stand', 'Trueflight', "Jishnu's Radiance", 'Coronach', 'Empyreal Arrow', 'Hot Shot', 'Wildfire'},
    actions = {
        A('auto_ra', 'Ranged attack loop', 'Offense', 'ra', 'Ranged', {target = '<t>', cooldown = 0, on = {ranged = true}}),
        A('velocity_shot', 'Velocity Shot', 'Buffs', 'ja', 'Velocity Shot', {buff = 'Velocity Shot', on = {ranged = true}}),
        A('double_shot', 'Double Shot', 'Buffs', 'ja', 'Double Shot', {buff = 'Double Shot', on = {ranged = true}}),
        A('sharpshot', 'Sharpshot', 'Buffs', 'ja', 'Sharpshot', {buff = 'Sharpshot', on = {ranged = true}}),
        A('barrage', 'Barrage', 'Offense', 'ja', 'Barrage', {buff = 'Barrage'}),
        A('hover_shot', 'Hover Shot', 'Buffs', 'ja', 'Hover Shot', {buff = 'Hover Shot', on = {ranged = true}}),
        A('decoy_shot', 'Decoy Shot', 'Defense', 'ja', 'Decoy Shot', {buff = 'Decoy Shot'}),
        A('bounty_shot', 'Bounty Shot (new mob)', 'Offense', 'ja', 'Bounty Shot', {target = '<t>', once = true}),
    },
}

jobs.SAM = {
    roles = {'melee', 'tank'},
    ws = {'Tachi: Fudo', 'Tachi: Shoha', 'Tachi: Kasha', 'Tachi: Rana', 'Tachi: Jinpu', 'Tachi: Gekko'},
    actions = {
        A('sekkanoki', 'Sekkanoki (before WS)', 'Offense', 'ja', 'Sekkanoki', {tp_min = 1000, on = {melee = true}}),
        A('seigan', 'Seigan', 'Defense', 'ja', 'Seigan', {buff = 'Seigan', on = {tank = true}}),
        A('konzen', 'Konzen-ittai', 'Offense', 'ja', 'Konzen-ittai', {target = '<t>', tp_min = 1000}),   -- (on the enemy: BG Wiki)
        A('sengikori', 'Sengikori', 'Offense', 'ja', 'Sengikori', {tp_min = 1000}),
        A('hagakure', 'Hagakure', 'Offense', 'ja', 'Hagakure', {tp_min = 1000}),
        A('meikyo', 'Meikyo Shisui (2-hour)', 'Offense', 'ja', 'Meikyo Shisui', {}),
    },
}

jobs.NIN = {
    roles = {'tank', 'melee'},
    ws = {'Blade: Hi', 'Blade: Shun', 'Blade: Metsu', 'Blade: Ten', 'Blade: Ku', 'Evisceration'},
    actions = {
        A('utsu_san', 'Utsusemi: San (keep shadows)', 'Defense', 'ma', 'Utsusemi: San', {buff_any = COPY, when = 'combat', on = true}),
        A('yonin', 'Yonin', 'Defense', 'ja', 'Yonin', {buff = 'Yonin', on = {tank = true}}),
        A('innin', 'Innin', 'Buffs', 'ja', 'Innin', {buff = 'Innin', on = {melee = true}}),
        A('issekigan', 'Issekigan', 'Defense', 'ja', 'Issekigan', {buff = 'Issekigan', on = {tank = true}}),
        A('migawari', 'Migawari: Ichi', 'Defense', 'ma', 'Migawari: Ichi', {when = 'combat', on = {tank = true}}),
        A('kakka', 'Kakka: Ichi', 'Buffs', 'ma', 'Kakka: Ichi', {when = 'combat', on = true}),
        A('myoshu', 'Myoshu: Ichi', 'Buffs', 'ma', 'Myoshu: Ichi', {when = 'combat', on = {melee = true}}),
        A('kurayami', 'Kurayami: Ni', 'Debuffs', 'ma', 'Kurayami: Ni', {target = '<t>', once = true, on = {tank = true}}),
        A('hojo', 'Hojo: Ni', 'Debuffs', 'ma', 'Hojo: Ni', {target = '<t>', once = true, on = {tank = true}}),
        A('jubaku', 'Jubaku: Ichi', 'Debuffs', 'ma', 'Jubaku: Ichi', {target = '<t>', once = true}),
    },
}

jobs.DRG = {
    roles = {'melee'},
    ws = {'Stardiver', "Camlann's Torment", 'Drakesbane', 'Geirskogul', 'Impulse Drive', 'Sonic Thrust'},
    actions = {
        A('call_wyvern', 'Call Wyvern', 'Pet', 'ja', 'Call Wyvern', {pet = 'none', when = 'always', on = true}),
        A('spirit_jump', 'Spirit Jump', 'Offense', 'ja', 'Spirit Jump', {target = '<t>', tp_max = 1000, on = {melee = true}}),
        A('soul_jump', 'Soul Jump', 'Offense', 'ja', 'Soul Jump', {target = '<t>', tp_max = 1000, on = {melee = true}}),
        A('angon', 'Angon (new mob)', 'Debuffs', 'ja', 'Angon', {target = '<t>', once = true}),
        A('spirit_link', 'Spirit Link when the wyvern is low', 'Recovery', 'ja', 'Spirit Link', {pet_hpp_below = 50, hpp_above = 50, pet = 'present', on = true}),   -- (on: pet safety 1.11.0) (it spends MY HP to heal the wyvern)
    },
}

jobs.SMN = {
    roles = {'support', 'pet'},
    ws = {'Garland of Bliss', 'Shattersoul', 'Retribution'},
    actions = {
        A('summon_garuda', 'Keep Garuda out', 'Pet', 'ma', 'Garuda', {pet = 'none', when = 'always', on = {support = true}}),
        A('summon_ifrit', 'Keep Ifrit out', 'Pet', 'ma', 'Ifrit', {pet = 'none', when = 'always', on = {pet = true}}),
        A('avatars_favor', "Avatar's Favor", 'Support', 'ja', "Avatar's Favor", {buff = "Avatar's Favor", pet = 'present', when = 'always', on = true}),
        A('hastega2', 'Hastega II (Garuda)', 'Support', 'ja', 'Hastega II', {buff = 'Haste', pet = 'present', avatar = 'Garuda', when = 'combat', on = {support = true}}),
        A('crystal_blessing', 'Crystal Blessing (Shiva)', 'Support', 'ja', 'Crystal Blessing', {pet = 'present', avatar = 'Shiva', when = 'combat', cooldown = 180}),
        A('assault', 'Assault (send avatar in)', 'Pet', 'ja', 'Assault', {target = '<bt>', pet = 'present', when = 'combat', once = true, on = {pet = true}}),
        -- pet safety (1.11.0, his "complete all" 2026-12-28): a pet near death is saved, then fights again (or a new one is called)
        A('release_low', 'Release the avatar when it is nearly dead (it is called again at full HP)', 'Pet', 'ja', 'Release', {pet = 'present', pet_hpp_below = 15, when = 'combat', cooldown = 30, on = {pet = true}}),
        A('apogee', 'Apogee', 'Pet', 'ja', 'Apogee', {pet = 'present', when = 'combat'}),
        -- 1.10.0 (pick by number, like the Beastmaster's Pet move 1-4): the avatar that's out, 1 = its strongest pact
        -- (the last in the game's Blood Pact menu). Rage on the mob in fights; Ward on me (a buff Ward waits while it's up).
        A('rage_1', 'Rage pact 1', 'Pet', 'rage', 1, {pet = 'present', when = 'combat', cooldown = 3}),
        A('rage_2', 'Rage pact 2', 'Pet', 'rage', 2, {pet = 'present', when = 'combat', cooldown = 3}),
        A('rage_3', 'Rage pact 3', 'Pet', 'rage', 3, {pet = 'present', when = 'combat', cooldown = 3}),
        A('rage_4', 'Rage pact 4', 'Pet', 'rage', 4, {pet = 'present', when = 'combat', cooldown = 3}),
        A('ward_1', 'Ward pact 1', 'Pet', 'ward', 1, {pet = 'present', when = 'combat', cooldown = 30}),
        A('ward_2', 'Ward pact 2', 'Pet', 'ward', 2, {pet = 'present', when = 'combat', cooldown = 30}),
        A('ward_3', 'Ward pact 3', 'Pet', 'ward', 3, {pet = 'present', when = 'combat', cooldown = 30}),
        A('ward_4', 'Ward pact 4', 'Pet', 'ward', 4, {pet = 'present', when = 'combat', cooldown = 30}),
    },
}

jobs.BLU = {
    roles = {'melee', 'tank', 'nuker'},
    ws = {'Expiacion', 'Chant du Cygne', 'Savage Blade', 'Requiescat', 'Sanguine Blade'},
    actions = {
        A('erratic_flutter', 'Erratic Flutter (Haste)', 'Buffs', 'ma', 'Erratic Flutter', {when = 'combat', on = true}),
        A('cocoon', 'Cocoon', 'Defense', 'ma', 'Cocoon', {when = 'combat', on = {tank = true}}),
        A('nat_meditation', 'Nat. Meditation', 'Buffs', 'ma', 'Nat. Meditation', {when = 'combat', on = {melee = true}}),
        A('barrier_tusk', 'Barrier Tusk', 'Defense', 'ma', 'Barrier Tusk', {when = 'combat', on = {tank = true}}),
        A('occultation', 'Occultation (blink)', 'Defense', 'ma', 'Occultation', {buff = 'Blink', when = 'combat', on = {tank = true}}),
        A('battery_charge', 'Battery Charge (refresh)', 'Buffs', 'ma', 'Battery Charge', {when = 'always', on = true}),
        A('mighty_guard', 'Mighty Guard (Unbridled)', 'Defense', 'ma', 'Mighty Guard', {when = 'combat', pre = 'Diffusion'}),
        A('carcharian_verve', 'Carcharian Verve (Unbridled)', 'Buffs', 'ma', 'Carcharian Verve', {when = 'combat'}),
        A('magic_fruit', 'Magic Fruit when HP < 50%', 'Healing', 'ma', 'Magic Fruit', {hpp_below = 50, when = 'always', on = true}),
        A('free_nuke_blu', 'Free nuke (Spectral Floe)', 'Offense', 'ma', 'Spectral Floe', {target = '<bt>', when = 'combat', cooldown = 10, on = {nuker = true}}),
    },
}

-- Phantom Roll {lucky, unlucky} numbers (used for automatic Double-Up / Snake Eye).
jobs.lucky = {
    ["Chaos Roll"] = {4, 8}, ["Samurai Roll"] = {2, 6}, ["Fighter's Roll"] = {5, 9}, ["Hunter's Roll"] = {4, 8},
    ["Wizard's Roll"] = {5, 9}, ["Warlock's Roll"] = {4, 8}, ["Evoker's Roll"] = {5, 9}, ["Corsair's Roll"] = {5, 9},
    ["Allies' Roll"] = {3, 10}, ["Rogue's Roll"] = {5, 9}, ["Magus's Roll"] = {2, 6}, ["Gallant's Roll"] = {3, 7},
    ["Monk's Roll"] = {3, 7}, ["Healer's Roll"] = {3, 7}, ["Drachen Roll"] = {4, 8}, ["Choral Roll"] = {2, 6},
    ["Beast Roll"] = {4, 8}, ["Ninja Roll"] = {4, 8}, ["Tactician's Roll"] = {5, 8}, ["Miser's Roll"] = {5, 7},
    ["Companion's Roll"] = {2, 10}, ["Avenger's Roll"] = {4, 8}, ["Naturalist's Roll"] = {3, 7},
    ["Runeist's Roll"] = {4, 8}, ["Bolter's Roll"] = {3, 9}, ["Caster's Roll"] = {2, 7}, ["Courser's Roll"] = {3, 9},
    ["Blitzer's Roll"] = {4, 9}, ["Scholar's Roll"] = {2, 6}, ["Dancer's Roll"] = {3, 7}, ["Puppet Roll"] = {3, 7},
}

jobs.COR = {
    roles = {'support', 'support_caster', 'ranged'},
    ws = {'Leaden Salute', 'Savage Blade', 'Last Stand', 'Wildfire', 'Evisceration'},
    actions = {
        A('roll_samurai', 'Samurai Roll (Store TP)', 'Support', 'roll', 'Samurai Roll', {when = 'combat', on = {support = true, ranged = true}}),
        A('roll_chaos', 'Chaos Roll (Attack)', 'Support', 'roll', 'Chaos Roll', {when = 'combat', on = {support = true, ranged = true}}),
        A('roll_fighters', "Fighter's Roll (Double Attack)", 'Support', 'roll', "Fighter's Roll", {when = 'combat'}),
        A('roll_hunters', "Hunter's Roll (Accuracy)", 'Support', 'roll', "Hunter's Roll", {when = 'combat'}),
        A('roll_wizards', "Wizard's Roll (Magic Attack)", 'Support', 'roll', "Wizard's Roll", {when = 'combat', on = {support_caster = true}}),
        A('roll_warlocks', "Warlock's Roll (Magic Accuracy)", 'Support', 'roll', "Warlock's Roll", {when = 'combat', on = {support_caster = true}}),
        A('roll_rogues', "Rogue's Roll (Critical hit rate)", 'Support', 'roll', "Rogue's Roll", {when = 'combat'}),
        A('roll_casters', "Caster's Roll (Fast Cast)", 'Support', 'roll', "Caster's Roll", {when = 'combat'}),
        A('roll_evokers', "Evoker's Roll (Refresh)", 'Support', 'roll', "Evoker's Roll", {when = 'always'}),
        A('roll_corsairs', "Corsair's Roll (EXP)", 'Support', 'roll', "Corsair's Roll", {when = 'always'}),
        A('auto_ra_cor', 'Ranged attack loop', 'Offense', 'ra', 'Ranged', {target = '<t>', cooldown = 0, on = {ranged = true}}),
        A('triple_shot', 'Triple Shot', 'Buffs', 'ja', 'Triple Shot', {buff = 'Triple Shot', on = {ranged = true}}),
        A('crooked_cards', 'Crooked Cards (before first roll)', 'Support', 'ja', 'Crooked Cards', {when = 'combat'}),
        -- Quick Draw (1.2.0, Silmaril audit 2.1): after a party member's enfeeble lands on the battle target, the Shot of
        -- its element (Dia -> Light Shot, Bio / Blind -> Dark Shot ...; which elements: cor.quickdraw). reactive = not run
        -- by the action engine's list: vg_support.quick_draw uses it when vg_support.qd_on_action saw the spell land.
        -- Off by default (it spends cards and draws hate): switch it on on the Job tab or //vg action quick_draw on.
        A('quick_draw', 'Quick Draw after an enfeeble lands (Light / Dark Shot)', 'Debuffs', 'ja', 'Light Shot', {target = '<bt>', when = 'combat', reactive = true}),
    },
}

jobs.PUP = {
    roles = {'pet', 'melee'},
    ws = {'Victory Smite', 'Shijin Spiral', 'Stringing Pummel', 'Howling Fist', 'Asuran Fists'},
    actions = {
        A('activate', 'Activate automaton', 'Pet', 'ja', 'Activate', {pet = 'none', when = 'idle', on = true}),
        A('deus_ex', 'Deus Ex Automata (if Activate is down)', 'Pet', 'ja', 'Deus Ex Automata', {pet = 'none', when = 'idle', on = true}),
        A('deploy', 'Deploy (send automaton in)', 'Pet', 'ja', 'Deploy', {target = '<t>', pet = 'present', once = true, on = true}),
        -- 1.10.0: the maneuvers picked in the app's Puppetmaster box (up to 3, e.g. Fire, Fire, Wind); once picked, the
        -- single ones below stand aside (maneuver = true)
        A('maneuver_set', 'Keep the picked maneuvers up', 'Pet', 'maneuvers', 'set', {pet = 'present', when = 'combat', cooldown = 2, on = true}),
        A('fire_maneuver', 'Fire Maneuver', 'Pet', 'ja', 'Fire Maneuver', {buff = 'Fire Maneuver', pet = 'present', when = 'combat', maneuver = true, on = {pet = true}}),
        A('wind_maneuver', 'Wind Maneuver', 'Pet', 'ja', 'Wind Maneuver', {buff = 'Wind Maneuver', pet = 'present', when = 'combat', maneuver = true, on = {pet = true}}),
        A('light_maneuver', 'Light Maneuver', 'Pet', 'ja', 'Light Maneuver', {buff = 'Light Maneuver', pet = 'present', when = 'combat', maneuver = true, on = {pet = true}}),
        A('repair', 'Repair when automaton is low (needs oil)', 'Pet', 'ja', 'Repair', {pet = 'present', pet_hpp_below = 50, cooldown = 90}),
        -- pet safety (1.11.0, his "complete all" 2026-12-28): a pet near death is saved, then fights again (or a new one is called)
        A('retrieve_low', 'Retrieve: pull the automaton back when it is nearly dead', 'Pet', 'ja', 'Retrieve', {pet = 'present', pet_hpp_below = 20, when = 'combat', cooldown = 30, on = {pet = true}}),
        A('pup_mp', 'Automaton out of MP: Deactivate at full HP, Activate again (full MP)', 'Pet', 'pup_mp', 'Deactivate', {pet_mpp_below = 25, when = 'always', cooldown = 5, on = {pet = true}}),
        A('cooldown', 'Cooldown (when overloaded)', 'Pet', 'ja', 'Cooldown', {pet = 'present', need_buff = 'Overload', cooldown = 30}),
    },
}

-- Dancer (1.7.0, his request 2026-12-06, from BG Wiki's Community Dancer Guide and FFXIAH's "The Last Dance III", both
-- read in full). What the guides say, and how it is set up here:
--   Steps first thing on a mob and right after a weapon skill (TP is low then anyway); Box Step is the one to keep
--   at level 10 (Defense -23 %), Presto right before a Step (+5 levels, 6 finishing moves); a capped Daze is only
--   refreshed before it runs out (vg_dancer reads the level from the game's messages). Quickstep / Feather Step on top
--   when wanted, Stutter Step "broadly useless".
--   Climactic Flourish right before a weapon skill (forced critical, the big one: Rudra's Storm); Building Flourish
--   before the weapon skills while Climactic is on recast. Reverse Flourish shares Building's timer: off (zerg / solo).
--   No Foot Rise when out of finishing moves. Saber Dance full time with full support (it blocks Waltzes); Haste Samba
--   always (the shared Samba entry); Fan Dance for tanking (it blocks Sambas).
--   Curing Waltz III is the efficient heal, IV / V for emergencies (each Waltz has its own timer), Divine Waltz II when 3+
--   are hurt, Healing Waltz takes an ailment off a party member, Contradance doubles an emergency Waltz.
--   Trance / Grand Pas (SP), Violent Flourish (stun), Chocobo Jig II: there, off.
-- 1.13.0 (his request 2027-01-01: "a deep dive on how to play dnc for a default dnc vanguard profile"; every BG Wiki
-- Dancer page, the Kaius / Dumo / Iminiillusions guides and the newest pages of the FFXIAH thread, notes in RESEARCH.md):
--   A capped Daze gives one finishing move even with Presto, so once Box Step is at 10 the moves ran dry and Climactic /
--   Building stopped going. Feather Step (criticals, "mandatory" next to Box) now refills them: refill = step when that
--   few moves are left; after_step = only once that Step is at 10 on this mob. Box Step at 10: again with no moves at all.
--   Climactic only with 3+ moves (each move is one forced critical) and only for weapon skills that hit hard on their first
--   hit (ws_not); Pyrrhic Kleos gets Striking Flourish instead (ws_auto: on by itself for that weapon skill).
--   Saber Dance blocks Waltzes: in an emergency Fan Dance ends it (the game's own rule), then the Waltz goes.
jobs.DNC = {
    roles = {'melee', 'tank'},
    ws = {"Rudra's Storm", 'Ruthless Stroke', 'Shark Bite', 'Evisceration', 'Pyrrhic Kleos', 'Exenterator', 'Dancing Edge', 'Aeolian Edge'},
    actions = {
        -- emergencies: before weapon skills (first = in the group that goes before them)
        A('fan_rescue', 'Fan Dance to end Saber Dance (someone is dying: Waltzes work again)', 'Healing', 'ja', 'Fan Dance', {party_below = 35, need_buff = 'Saber Dance', need_tp = 500, when = 'always', cooldown = 10, first = true, on = {melee = true}}),
        A('waltz5', 'Curing Waltz V (emergency, party heal)', 'Healing', 'ja', 'Curing Waltz V', {target = 'lowest', party_below = 30, when = 'always', cooldown = 4, first = true, on = true}),
        A('waltz4', 'Curing Waltz IV (emergency, Contradance first)', 'Healing', 'ja', 'Curing Waltz IV', {target = 'lowest', party_below = 40, when = 'always', cooldown = 4, first = true, pre = 'Contradance', on = true}),
        A('divine_waltz2', 'Divine Waltz II (3+ hurt near me)', 'Healing', 'ja', 'Divine Waltz II', {party_below = 60, hurt_min = 3, when = 'always', cooldown = 6, first = true, on = true}),
        A('divine_waltz', 'Divine Waltz (3+ hurt near me)', 'Healing', 'ja', 'Divine Waltz', {party_below = 60, hurt_min = 3, when = 'always', cooldown = 6, first = true}),
        -- right before a weapon skill
        A('climactic', 'Climactic Flourish (before WS)', 'Offense', 'ja', 'Climactic Flourish', {tp_min = 1000, fm_min = 3, ws_not = {'Pyrrhic Kleos', 'Exenterator', 'Dancing Edge', 'Aeolian Edge'}, buff = 'Climactic Flourish', skip_buffs = {'Building Flourish'}, skip_acts = {'building', 'striking', 'ternary'}, on = {melee = true}}),   -- (on me)
        A('striking', 'Striking Flourish (before WS; by itself for Pyrrhic Kleos)', 'Offense', 'ja', 'Striking Flourish', {tp_min = 1000, fm_min = 2, ws_auto = {'Pyrrhic Kleos'}, buff = 'Striking Flourish', skip_buffs = {'Climactic Flourish', 'Building Flourish'}, skip_acts = {'climactic', 'building'}, on = {melee = true}}),
        A('building', 'Building Flourish (before WS, Climactic on recast)', 'Offense', 'ja', 'Building Flourish', {tp_min = 1000, fm_min = 1, buff = 'Building Flourish', skip_buffs = {'Climactic Flourish', 'Striking Flourish'}, skip_acts = {'climactic', 'striking'}, on = {melee = true}}),
        A('ternary', 'Ternary Flourish (before WS)', 'Offense', 'ja', 'Ternary Flourish', {tp_min = 1000, fm_min = 3, buff = 'Ternary Flourish', skip_buffs = {'Climactic Flourish'}, skip_acts = {'climactic', 'building', 'striking'}}),
        -- dances
        A('saber_dance', 'Saber Dance (no Waltzes while it is up)', 'Buffs', 'ja', 'Saber Dance', {buff = 'Saber Dance', party_above = 50, on = {melee = true}}),
        A('fan_dance', 'Fan Dance (no Sambas while it is up)', 'Defense', 'ja', 'Fan Dance', {buff = 'Fan Dance', on = {tank = true}}),
        -- heals and ailments
        A('waltz3', 'Curing Waltz III (party heal)', 'Healing', 'ja', 'Curing Waltz III', {target = 'lowest', party_below = 60, when = 'always', cooldown = 4, on = true}),
        A('waltz2', 'Curing Waltz II (party heal)', 'Healing', 'ja', 'Curing Waltz II', {target = 'lowest', party_below = 50, when = 'always', cooldown = 4}),
        A('healing_waltz', 'Healing Waltz (an ailment off a party member)', 'Healing', 'ja', 'Healing Waltz', {target = 'ailing', when = 'always', cooldown = 8, on = true}),
        -- finishing moves
        A('no_foot_rise', 'No Foot Rise (out of finishing moves)', 'Offense', 'ja', 'No Foot Rise', {fm_max = 0, on = {melee = true, tank = true}}),
        A('box_step', 'Box Step (Defense down, Presto first)', 'Debuffs', 'ja', 'Box Step', {target = '<t>', step = true, refill_at_cap = 0, pre = 'Presto', on = {melee = true, tank = true}}),
        A('quickstep', 'Quickstep (Evasion down, Presto first)', 'Debuffs', 'ja', 'Quickstep', {target = '<t>', step = true, pre = 'Presto'}),
        A('feather_step', 'Feather Step (critical hits; refills finishing moves once Box Step is at 10)', 'Debuffs', 'ja', 'Feather Step', {target = '<t>', step = true, after_step = {'box_step', 'Box Step'}, refill = 2, pre = 'Presto', on = {melee = true}}),
        A('stutter_step', 'Stutter Step (Magic Evasion down)', 'Debuffs', 'ja', 'Stutter Step', {target = '<t>', step = true, pre = 'Presto'}),
        A('reverse_flourish', 'Reverse Flourish (finishing moves to TP)', 'Offense', 'ja', 'Reverse Flourish', {tp_max = 1000, fm_min = 4, cooldown = 30}),
        A('animated_flourish', 'Animated Flourish (pull hate)', 'Defense', 'ja', 'Animated Flourish', {target = '<t>', fm_min = 1, cooldown = 30, on = {tank = true}}),
        A('violent_flourish', 'Violent Flourish (stun)', 'Debuffs', 'ja', 'Violent Flourish', {target = '<t>', fm_min = 1, cooldown = 20}),
        -- two-hours and travel
        A('trance', 'Trance (SP: party below 30 %)', 'Healing', 'ja', 'Trance', {party_below = 30, buff = 'Trance', when = 'combat'}),
        A('grand_pas', 'Grand Pas (SP)', 'Offense', 'ja', 'Grand Pas', {buff = 'Grand Pas'}),
        A('chocobo_jig2', 'Chocobo Jig II (run faster, not fighting)', 'Support', 'ja', 'Chocobo Jig II', {buff_ids = {176}, when = 'idle', cooldown = 60}),
    },
}

jobs.SCH = {
    roles = {'healer', 'nuker'},
    ws = {'Omniscience', 'Myrkr', 'Black Halo', 'Shattersoul'},
    actions = {
        A('addendum_white', 'Addendum: White', 'Buffs', 'ja', 'Addendum: White', {buff = 'Addendum: White', when = 'always', on = {healer = true}}),
        A('addendum_black', 'Addendum: Black', 'Buffs', 'ja', 'Addendum: Black', {buff = 'Addendum: Black', when = 'always', on = {nuker = true}}),
        A('regen5_leader', 'Regen V on leader', 'Support', 'ma', 'Regen V', {target = '{leader}', when = 'combat', on = {healer = true}}),
        A('protect5_sch', 'Protect V (self)', 'Buffs', 'ma', 'Protect V', {buff = 'Protect', when = 'always', on = {healer = true}}),
        A('shell5_sch', 'Shell V (self)', 'Buffs', 'ma', 'Shell V', {buff = 'Shell', when = 'always', on = {healer = true}}),
        A('reraise3', 'Reraise III (self)', 'Recovery', 'ma', 'Reraise III', {buff = 'Reraise', when = 'idle', on = true}),
        A('aurorastorm', 'Aurorastorm II (self: cures stay strong)', 'Buffs', 'ma', 'Aurorastorm II', {buff_ids = {184, 595}, when = 'always', on = {healer = true}}),
        A('klimaform', 'Klimaform', 'Buffs', 'ma', 'Klimaform', {when = 'combat', on = {nuker = true}}),
        A('storm_fire', 'Firestorm II', 'Buffs', 'ma', 'Firestorm II', {when = 'combat'}),
        A('storm_thunder', 'Thunderstorm II', 'Buffs', 'ma', 'Thunderstorm II', {when = 'combat', on = {nuker = true}}),
        A('free_nuke', 'Free nuke (best tier)', 'Offense', 'nuke', {'Thunder', 'Blizzard', 'Fire', 'Aero', 'Water', 'Stone'},
          {target = '<bt>', when = 'combat', mpp_above = 30, cooldown = 3, on = {nuker = true}}),
        A('helix', 'Ionohelix II (DoT, new mob)', 'Debuffs', 'ma', 'Ionohelix II', {target = '<bt>', when = 'combat', once = true, on = {nuker = true}}),
    },
}

jobs.GEO = {
    roles = {'support', 'support_caster'},
    ws = {'Black Halo', 'Exudation', 'Realmrazer', 'Hexa Strike'},
    geo = {
        support = {indi = 'Indi-Fury', geo = 'Geo-Frailty', geo_target = 'bt'},
        support_caster = {indi = 'Indi-Acumen', geo = 'Geo-Malaise', geo_target = 'bt'},
    },
    debuffs = {support = 'Dia II', support_caster = 'Dia II'},
    actions = {
        -- boosts the next luopan: only when the Geo spell can follow at once (set, ready, MP, a mob for an enemy bubble)
        A('blaze', 'Blaze of Glory (before Geo)', 'Support', 'ja', 'Blaze of Glory', {pet = 'none', when = 'combat', geo_next = true}),
        A('ecliptic', 'Ecliptic Attrition', 'Support', 'ja', 'Ecliptic Attrition', {pet = 'present', when = 'combat'}),
        A('dematerialize', 'Dematerialize (protect luopan)', 'Support', 'ja', 'Dematerialize', {pet = 'present', when = 'combat'}),
        -- a luopan loses HP over time: Life Cycle tops it up when it runs low (used at once on a full luopan, it was wasted)
        A('life_cycle', 'Life Cycle (luopan running low)', 'Support', 'ja', 'Life Cycle', {pet = 'present', when = 'combat', pet_hpp_below = 50}),
        A('radial_arcana', 'Radial Arcana at low MP', 'Recovery', 'ja', 'Radial Arcana', {pet = 'present', mpp_below = 25, when = 'always'}),
    },
}

-- Rune Fencer (1.12.2, vg_rune: the guides' play - reports\Rune Fencer play for Vanguard.md). Reactions first (Sforzo,
-- Liement, One for All), then the runes, the burst (Gambit then Rayke), the wards on three runes after the first Flash,
-- the enmity tools, the buffs. Sub job spells show only with that sub job (and, for /BLU, set).
jobs.RUN = {
    roles = {'tank'},
    ws = {'Dimidiation', 'Resolution', 'Fimbulvetr', 'Herculean Slash', 'Steel Cyclone', 'Shockwave'},
    actions = {
        A('sforzo', 'Elemental Sforzo vs a few named moves (Bane of Tartarus)', 'Defense', 'ja', 'Elemental Sforzo', {run_gate = 'sforzo', cooldown = 2, on = {tank = true}}),
        A('liement', 'Liement when the target readies a big move the runes resist', 'Defense', 'ja', 'Liement', {run_gate = 'liement', cooldown = 2, on = {tank = true}}),
        A('one_for_all', 'One for All (party < 40%, or a big area move)', 'Defense', 'ja', 'One for All', {run_gate = 'ofa', cooldown = 2, five_min = true, on = {tank = true}}),
        A('vivacious_pulse', 'Vivacious Pulse (HP < 75%, or MP with Tenebrae)', 'Recovery', 'ja', 'Vivacious Pulse', {run_gate = 'pulse', when = 'combat', on = {tank = true}}),
        A('rune', 'Keep 3 runes of the right element (Rune setting: Auto)', 'Defense', 'run', 'runes', {cooldown = 1, on = {tank = true}}),
        A('gambit', 'Gambit on 3 burst runes (Burst: Auto = with a BLM/SCH/GEO)', 'Support', 'ja', 'Gambit', {target = '<t>', run_gate = 'gambit', when = 'combat', on = {tank = true}}),
        A('rayke', 'Rayke after Gambit, on 3 fresh burst runes', 'Support', 'ja', 'Rayke', {target = '<t>', run_gate = 'rayke', when = 'combat', on = {tank = true}}),
        A('flash_run', 'Flash (enmity)', 'Defense', 'ma', 'Flash', {target = '<t>', when = 'combat', cooldown = 3, run_gap = true, on = {tank = true}}),
        A('valiance', "Valiance (3 runes, 3+ party members within 14')", 'Defense', 'ja', 'Valiance', {buff = 'Valiance', need_rune = true, after_flash = true, near_min = 3, near_range = 14, five_min = true, skip_buffs = {'Vallation', 'Liement'}, skip_acts = {'vallation'}, on = {tank = true}}),
        A('vallation', 'Vallation (3 runes, after the first Flash)', 'Defense', 'ja', 'Vallation', {buff = 'Vallation', need_rune = true, after_flash = true, skip_buffs = {'Valiance', 'Liement'}, skip_acts = {'valiance'}, on = {tank = true}}),
        A('foil', 'Foil', 'Defense', 'ma', 'Foil', {buff = 'Foil', when = 'combat', run_gap = true, on = {tank = true}}),
        A('pflug', 'Pflug (3 runes)', 'Defense', 'ja', 'Pflug', {buff = 'Pflug', need_rune = true, when = 'combat', on = {tank = true}}),
        A('battuta', 'Battuta (parry)', 'Defense', 'ja', 'Battuta', {buff = 'Battuta', when = 'engaged', five_min = true, on = {tank = true}}),
        A('swordplay', 'Swordplay', 'Buffs', 'ja', 'Swordplay', {buff = 'Swordplay', when = 'combat', five_min = true, on = {tank = true}}),
        -- sub job enmity tools (only with that sub job; /BLU: only spells that are set)
        A('jettatura', 'Jettatura (/BLU, enmity)', 'Defense', 'ma', 'Jettatura', {sub = 'BLU', target = '<t>', when = 'combat', run_gap = true, on = {tank = true}}),
        A('blank_gaze', 'Blank Gaze (/BLU, enmity + dispel)', 'Defense', 'ma', 'Blank Gaze', {sub = 'BLU', target = '<t>', when = 'combat', run_gap = true, on = {tank = true}}),
        A('geist_wall', 'Geist Wall (/BLU, enmity + dispel)', 'Defense', 'ma', 'Geist Wall', {sub = 'BLU', target = '<t>', when = 'combat', run_gap = true, on = {tank = true}}),
        A('cocoon_run', 'Cocoon (/BLU)', 'Defense', 'ma', 'Cocoon', {sub = 'BLU', buff = 'Defense Boost', when = 'combat', run_gap = true, on = {tank = true}}),
        A('stun_run', 'Stun (/DRK, enmity)', 'Defense', 'ma', 'Stun', {sub = 'DRK', target = '<t>', when = 'combat', cooldown = 30, run_gap = true, on = {tank = true}}),
        A('poisonga_run', 'Poisonga (/DRK, tags every monster around)', 'Defense', 'ma', 'Poisonga', {sub = 'DRK', target = '<t>', when = 'combat', cooldown = 60, run_gap = true}),
        A('provoke_run', 'Provoke (/WAR)', 'Defense', 'ja', 'Provoke', {target = '<t>', when = 'combat', on = {tank = true}}),
        A('banishga_run', 'Banishga (/WHM, tags every monster around)', 'Defense', 'ma', 'Banishga', {sub = 'WHM', target = '<t>', when = 'combat', cooldown = 60, run_gap = true}),
        A('healing_breeze_run', 'Healing Breeze (/BLU) when HP < 60%', 'Recovery', 'ma', 'Healing Breeze', {sub = 'BLU', hpp_below = 60, when = 'combat', run_gap = true, on = {tank = true}}),
        A('wild_carrot_run', 'Wild Carrot (/BLU) when HP < 60%', 'Recovery', 'ma', 'Wild Carrot', {sub = 'BLU', hpp_below = 60, when = 'combat', run_gap = true, on = {tank = true}}),
        -- buffs
        A('phalanx_run', 'Phalanx (Embolden first when it is ready)', 'Defense', 'ma', 'Phalanx', {buff = 'Phalanx', when = 'always', pre = 'Embolden', pre_mode = 'go', run_gap = true, on = {tank = true}}),
        A('aquaveil_run', 'Aquaveil', 'Buffs', 'ma', 'Aquaveil', {buff = 'Aquaveil', when = 'always', run_gap = true, on = {tank = true}}),
        A('crusade_run', 'Crusade', 'Buffs', 'ma', 'Crusade', {buff = 'Enmity Boost', when = 'always', run_gap = true, on = {tank = true}}),
        A('bar_run', 'Barspell of the target\'s element (left to a WHM in the party)', 'Buffs', 'run', 'bar', {when = 'combat', cooldown = 10, run_gap = true, on = {tank = true}}),
        A('stoneskin_run', 'Stoneskin before a pull', 'Defense', 'ma', 'Stoneskin', {buff = 'Stoneskin', when = 'idle', on = {tank = true}}),
        A('refresh_run', 'Refresh (self; not with a RDM in the party)', 'Buffs', 'ma', 'Refresh', {buff = 'Refresh', when = 'always', run_gate = 'no_rdm', run_gap = true, on = {tank = true}}),
        A('temper', 'Temper', 'Buffs', 'ma', 'Temper', {buff = 'Multi Strikes', when = 'combat', run_gap = true, on = {tank = true}}),
        A('regen4_run', 'Regen IV (self)', 'Recovery', 'ma', 'Regen IV', {buff = 'Regen', when = 'combat', run_gap = true, on = {tank = true}}),
    },
}

------------------------------------------------------------------------
-- Build the full action list for a job (job actions + shared actions).
------------------------------------------------------------------------
function jobs.actions_for(job)
    local def = jobs[job]
    local out, seen, same = {}, {}, {}
    local function key(a) return a.kind .. '|' .. tostring(a.name) .. '|' .. tostring(a.target) end
    if def then
        for _, a in ipairs(def.actions) do out[#out + 1] = a; seen[a.id] = true; same[key(a)] = true end
    end
    -- a shared action the job already has its own copy of (PLD's Flash, Phalanx, Cure IV on self) is left out: with
    -- both on, Flash went off twice in 3 s in his real game (2026-10-17)
    for _, a in ipairs(common) do
        if not seen[a.id] and not same[key(a)] then out[#out + 1] = a; seen[a.id] = true end
    end
    -- the player's own additions (his request 2026-10-19: "a setting where i can manually add things like job
    -- abilities, magic etc"), from Vanguard.lua's settings.customs
    for _, a in ipairs(jobs.custom_provider and jobs.custom_provider(job) or {}) do
        if not seen[a.id] then out[#out + 1] = a; seen[a.id] = true end
    end
    return out
end

-- One custom action from its saved form "kind#target#Name" (kind ja / ma, target me / mob / leader).
function jobs.custom(entry)
    local kind, tgt, name = tostring(entry):match('^(%a+)#(%a+)#(.+)$')
    if not kind or (kind ~= 'ja' and kind ~= 'ma') then return nil end
    local target = tgt == 'mob' and '<t>' or tgt == 'leader' and '{leader}' or '<me>'
    local id = 'c_' .. kind .. '_' .. tgt .. '_' .. name:lower():gsub('[^%w]', '')
    local opts = { target = target, when = target == '<t>' and 'engaged' or 'always', cooldown = 10, on = true, custom = true }
    -- a job ability on me that gives a buff of the same name (Berserk, Warcry...): not used while it's up
    if kind == 'ja' and target == '<me>' then
        local ok, util = pcall(require, 'vg_util')
        if ok and util.buff_id and util.buff_id(name) then opts.buff = name end
    end
    return A(id, name .. ' (added by you)', 'Yours', kind, name, opts)
end

function jobs.roles_for(job)
    local def = jobs[job]
    return def and def.roles or {'melee'}
end

function jobs.default_on(action, role)
    if action.on == true then return true end
    return type(action.on) == 'table' and action.on[role] == true
end

return jobs
