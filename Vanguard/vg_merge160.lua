--[[
Vanguard 1.6.0: one place for each setting (his choice 2026-12-02, "path A": "the job ability tab and the farming tab
seem to conflict and overlap heavily"). The Combat tab says how a character fights (everywhere, farming included);
Farming says where and what to fight. Done once per character (farm.merged), when 1.6.0 first loads:

  trusts    the trusts ticked in Farming > Battles > Trusts (any job) join the Team tab's trust list
  resting   Farming > Resting's HP / MP rest (when it was on) becomes the Recovery settings
  follow    Farming > Follow's name becomes the Team tab's follow / assist pick (when none was picked)

The fight rules (Start, Battle, End, Healing, Weaponskill) are kept where they are saved; they now show on the Combat
tab and run everywhere. Nothing is deleted: the old farming values stay in the file.
]]
local util = require('vg_util')

local merge = {}

local function split(s, sep)
    local out = {}
    for e in tostring(s or ''):gmatch('[^' .. sep .. ']+') do out[#out + 1] = e end
    return out
end

-- returns the lines to tell him (empty when nothing moved), and whether anything changed
function merge.run(S)
    S.farm = S.farm or {}
    if S.farm.merged == true or S.farm.merged == 'true' then return {}, false end
    local said = {}
    -- trusts
    local have, list = {}, split(S.trusts and S.trusts.list or '', ',')
    for _, n in ipairs(list) do have[util.trim(n):lower()] = true end
    local added = {}
    for k, raw in pairs(S.blists or {}) do
        if type(k) == 'string' and k:match('_trusts$') then
            for e in tostring(raw):gmatch('[^~]+') do
                local n, on = e:match('n=([^;]*)'), e:match('on=(%d)')
                if n and n ~= '' and on ~= '0' and not have[n:lower()] then
                    have[n:lower()] = true
                    list[#list + 1] = n
                    added[#added + 1] = n
                end
            end
        end
    end
    if #added > 0 then
        S.trusts = S.trusts or { party_size = 5 }
        S.trusts.list = table.concat(list, ',')
        said[#said + 1] = 'trusts ' .. table.concat(added, ', ') .. ' -> Team tab'
    end
    -- resting
    local f = S.farm
    local hp_on, mp_on = f.rest_hp == true or f.rest_hp == 'true', f.rest_mp == true or f.rest_mp == 'true'
    if hp_on or mp_on then
        S.rest = S.rest or {}
        if hp_on then S.rest.hp_low, S.rest.hp_high = tonumber(f.rest_hp_low) or 50, tonumber(f.rest_hp_high) or 100 end
        if mp_on then S.rest.mp_low, S.rest.mp_high = tonumber(f.rest_mp_low) or 50, tonumber(f.rest_mp_high) or 100 end
        S.modules.rest = true
        said[#said + 1] = 'farming rest -> Recovery'
    end
    -- follow
    local who = util.trim(tostring(f.follow or ''))
    if who ~= '' and (S.leader or '') == '' then
        S.leader = who
        S.modules.follow = true
        said[#said + 1] = 'follow ' .. who .. ' -> Team tab'
    end
    f.merged = true
    return said, true
end

return merge
