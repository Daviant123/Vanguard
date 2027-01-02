--[[
Vanguard settings saving that is safe with several characters running Vanguard at once.

1.12.2 (a player's report 2026-12-31: "the profile set for each char doesn't seem to save, have to reclick a few
options here and there, or after a while it randomly defaults back"): every character now keeps its own file,
data/chars/<Name>.lua, and that file is what counts. All three game windows used to rewrite the one shared
settings.xml (read it, put their own part back, write it all), and Vanguard saves by itself during play (learned
buff lengths, song lengths, trial counts, weapon skill timings). Two windows saving within the same moment, or one
reading the 200 KB file while another was half way through writing it, wrote the other characters' older settings
back over their newer ones: options "randomly defaulting back". A file per character has nobody else writing it.

settings.xml is still written as before (old Vanguard versions and Windower's config library read it, and it is
where a character's settings come from the first time: they are copied into its own file).
]]

local config = require('config')

local store = {}

local function copy(v)
    if type(v) ~= 'table' then return v end
    local t = {}
    for k, x in pairs(v) do if type(x) ~= 'function' then t[k] = copy(x) end end
    return t
end

local function assign(dst, src)
    for k, v in pairs(src) do
        if type(v) == 'table' and type(rawget(dst, k)) == 'table' then assign(rawget(dst, k), v)
        else rawset(dst, k, v) end
    end
end

-- after the re-read, this character's values must be exactly what it had: anything it removed (a deleted team
-- setup, a cleared list entry) must not come back from the file
local function mirror(dst, src)
    for k, v in pairs(dst) do
        if type(v) ~= 'function' then
            if src[k] == nil then rawset(dst, k, nil)
            elseif type(v) == 'table' and type(src[k]) == 'table' then mirror(v, src[k]) end
        end
    end
end

--[[ Lists where text belongs (CharA's crash 2026-11-09: "attempt to compare string with number" in config's
nest_xml, every save failing). Windower's config reads an empty entry back as an empty table, and when the file
later holds text with commas for it (a priority order "fighting,cures,...", a weapon skill chain) it splits the
text into a numbered list {1 = 'fighting', 2 = 'cures', ...}. A list read back with more items than the one in
memory gets text keys "13", "14" next to the number keys, and config can't sort those keys to write the file.
No Vanguard setting is a list: everything saved is text, numbers or true/false. So tidy turns a list back into
its text (joined with ',', as config split it), and drops number keys anywhere else. Done after every load,
reload and before every save. ]]
local TEXT = { 'charm_sleeps', 'crowd_sleeps', 'profiles', 'menus', 'priorities', 'customs', 'blists', 'wschains', 'wschains_mine', 'scf_rules', 'trials',
    'triggers', 'farmspots', 'cure_learn', 'cure_off' }

local function as_text(v)
    local parts = {}
    for k, x in pairs(v) do
        local n = tonumber(k)
        if n and type(x) ~= 'table' then parts[#parts + 1] = { n, tostring(x) } end
    end
    table.sort(parts, function(a, b) return a[1] < b[1] end)
    local out = {}
    for i, p in ipairs(parts) do out[i] = p[2] end
    return table.concat(out, ',')
end

local function drop_numbers(t)
    local has_text, nums = false, {}
    for k in pairs(t) do if type(k) == 'number' then nums[#nums + 1] = k elseif type(k) == 'string' then has_text = true end end
    if #nums > 0 and has_text then for _, k in ipairs(nums) do rawset(t, k, nil) end end
    for k, v in pairs(t) do
        if type(v) == 'table' then
            if next(v) ~= nil and rawget(v, 1) ~= nil then
                local only_numbers = true
                for kk in pairs(v) do if type(kk) ~= 'number' then only_numbers = false break end end
                if only_numbers then rawset(t, k, as_text(v)) else drop_numbers(v) end
            else drop_numbers(v) end
        end
    end
end

-- 1.12.2: a text setting left empty reads back from settings.xml as an empty table ({} instead of ''), and then a
-- profile from Vanguard Control skipped it (the types differ) - one of the "have to reclick a few options". Where the
-- default is text, a table becomes text again (and a number saved as text a number).
local defaults_ref
local function text_where_text(t, def, depth)
    if depth > 6 then return end
    for k, d in pairs(def) do
        local v = rawget(t, k)
        if type(d) == 'string' and type(v) == 'table' then rawset(t, k, as_text(v))
        elseif type(d) == 'number' and type(v) == 'string' and tonumber(v) then rawset(t, k, tonumber(v))
        elseif type(d) == 'table' and type(v) == 'table' and next(d) ~= nil then text_where_text(v, d, depth + 1) end
    end
end

function store.tidy(settings)
    if type(settings) ~= 'table' then return settings end
    for _, name in ipairs(TEXT) do
        local t = rawget(settings, name)
        if type(t) == 'table' then
            for k, v in pairs(t) do if type(v) == 'table' then rawset(t, k, as_text(v)) end end
        end
    end
    local setups = rawget(settings, 'setups')
    if type(setups) == 'table' then
        for _, s in pairs(setups) do
            if type(s) == 'table' then
                for k, v in pairs(s) do if type(v) == 'table' then rawset(s, k, as_text(v)) end end
            end
        end
    end
    drop_numbers(settings)
    if defaults_ref then text_where_text(settings, defaults_ref, 0) end
    return settings
end

------------------------------------------------------------------------
-- The character's own file (1.12.2)
------------------------------------------------------------------------
local loaded_for                    -- the character whose file is in these settings
local saving = false
store.before_save = nil             -- set by Vanguard.lua: puts the current job's setup into the settings first

function store.set_defaults(d) defaults_ref = d end

-- file reading / writing (the tests put an in-memory one here: VG_STORE_IO)
local disk = {
    read = function(path)
        local f = io.open(path, 'r')
        if not f then return nil end
        local text = f:read('*a')
        f:close()
        return text
    end,
    write = function(path, text)
        local dir = path:match('^(.*)[/\\]')
        if dir and windower.dir_exists and windower.create_dir and not windower.dir_exists(dir) then pcall(windower.create_dir, dir) end
        -- written beside it first, then swapped in: a game closing half way through a save leaves the old file whole
        local tmp = path .. '.tmp'
        local f = io.open(tmp, 'w')
        if not f then return false end
        f:write(text)
        f:close()
        os.remove(path)
        if not os.rename(tmp, path) then
            local g = io.open(path, 'w')
            if not g then return false end
            g:write(text) g:close()
            os.remove(tmp)
        end
        return true
    end,
    rename = function(a, b) return os.rename(a, b) end,
}
local function io_() return rawget(_G, 'VG_STORE_IO') or disk end

local function char_name()
    local p = windower.ffxi.get_player()
    return p and type(p.name) == 'string' and p.name ~= '' and p.name or nil
end
function store.path(name) return (windower.addon_path or '') .. 'data/chars/' .. name .. '.lua' end

local KEYWORDS = {}
for w in ('and break do else elseif end false for function goto if in local nil not or repeat return then true until while')
    :gmatch('%a+') do KEYWORDS[w] = true end

local function key_text(k)
    if type(k) == 'string' then
        if k:match('^[%a_][%w_]*$') and not KEYWORDS[k] then return k end
        return ('[%q]'):format(k)
    end
    return ('[%s]'):format(('%.17g'):format(k))
end

local function value_text(v)
    local t = type(v)
    if t == 'string' then return (('%q'):format(v):gsub('\r', '\\r'):gsub('\n', 'n')) end
    if t == 'number' then
        if v ~= v or v == math.huge or v == -math.huge then return nil end
        if v == math.floor(v) and math.abs(v) < 2^53 then return ('%d'):format(v) end
        return ('%.17g'):format(v)
    end
    if t == 'boolean' then return tostring(v) end
    return nil
end

local function serialize(t, indent, out, depth)
    if depth > 30 then return end
    local keys = {}
    for k, v in pairs(t) do
        if (type(k) == 'string' or type(k) == 'number') and type(v) ~= 'function' and type(v) ~= 'userdata' then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b)
        if type(a) == type(b) then return a < b end
        return type(a) == 'number'
    end)
    for _, k in ipairs(keys) do
        local v = t[k]
        if type(v) == 'table' then
            out[#out + 1] = ('%s%s = {'):format(indent, key_text(k))
            serialize(v, indent .. '    ', out, depth + 1)
            out[#out + 1] = indent .. '},'
        else
            local text = value_text(v)
            if text then out[#out + 1] = ('%s%s = %s,'):format(indent, key_text(k), text) end
        end
    end
end

function store.encode(settings)
    local out = { '-- Vanguard settings for one character (written by Vanguard; data/chars/<Name>.lua)', 'return {' }
    serialize(settings, '    ', out, 0)
    out[#out + 1] = '}'
    out[#out + 1] = ''
    return table.concat(out, '\n')
end

-- read a saved file: plain data only (it runs with nothing reachable)
function store.decode(text)
    if type(text) ~= 'string' or text == '' then return nil end
    local f
    if rawget(_G, 'setfenv') and rawget(_G, 'loadstring') then
        f = loadstring(text, 'vanguard settings')
        if f then setfenv(f, {}) end
    else
        f = load(text, 'vanguard settings', 't', {})
    end
    if not f then return nil end
    local ok, t = pcall(f)
    if ok and type(t) == 'table' then return t end
    return nil
end

-- Put a saved file on the settings, in place (the modules keep references to the sections). A section whose
-- default is empty (team setups, job profiles, rules...) is exactly what was saved: something deleted stays deleted.
-- Anything newer than the file (a setting added in an update) keeps its default.
local function apply(dst, src, def)
    for k, v in pairs(src) do
        local cur = rawget(dst, k)
        if type(v) == 'table' and type(cur) == 'table' then apply(cur, v, type(def) == 'table' and def[k] or nil)
        elseif type(v) == 'table' then rawset(dst, k, copy(v))
        else rawset(dst, k, v) end
    end
    if type(def) ~= 'table' or next(def) == nil then
        for k, v in pairs(dst) do
            if src[k] == nil and type(v) ~= 'function' then rawset(dst, k, nil) end
        end
    end
end
store.apply = apply

local function write_char(settings, name)
    local ok = io_().write(store.path(name), store.encode(settings))
    if ok then loaded_for = name end
    return ok
end

-- This character's own settings onto the settings (at load and at login). The first time (no file yet), what it
-- has now - its part of settings.xml - becomes its file. Returns true when its file was read.
function store.load_char(settings)
    local name = char_name()
    if not name or type(settings) ~= 'table' then return false end
    local path = store.path(name)
    local text = io_().read(path) or io_().read(path .. '.tmp')
    if text then
        local t = store.decode(text)
        if t then
            apply(settings, t, defaults_ref)
            store.tidy(settings)
            loaded_for = name
            return true
        end
        -- unreadable (hand-edited?): put aside, and start again from settings.xml
        io_().rename(path, path:gsub('%.lua$', '') .. '_broken_' .. os.date('%Y%m%d_%H%M%S') .. '.lua')
    end
    store.tidy(settings)
    write_char(settings, name)
    return false
end

-- Windower's config library re-read settings.xml (load, login, logout): this character's own file wins again
function store.on_reload(settings)
    if saving then return end
    store.load_char(settings)
end

function store.loaded_for() return loaded_for end

function store.save(settings)
    if not settings then return end
    if store.before_save then pcall(store.before_save) end
    store.tidy(settings)
    local name = char_name()
    -- (logged in as someone else since this file was read: theirs first, so this character's file is never
    -- written with another character's settings)
    if name and loaded_for ~= name then store.load_char(settings) end
    if name then write_char(settings, name) end
    -- settings.xml as before
    local mine = {}
    for k, v in pairs(settings) do if type(v) ~= 'function' then mine[k] = copy(v) end end
    saving = true
    if type(config.reload) == 'function' then
        pcall(config.reload, settings)
        mirror(settings, mine)
        assign(settings, mine)
        store.tidy(settings)
    end
    saving = false
    local ok, err = pcall(settings.save, settings)
    if not ok and not name then error(err, 0) end
    return settings
end

return store
