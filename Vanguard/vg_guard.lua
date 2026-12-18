--[[
Vanguard: an error guard for each decision area (Phase 2, 2.1). Cures, raise, ailments, buffs, weapon skills, songs,
Geomancy... each runs through guard.area(name, fn): an error inside one is caught there and reported like any other
crash (vg_crash: told once in chat, a report for Vanguard Control), and that decision counts as "did nothing" so the
rest of the decision pass still runs - before, one broken area stopped every decision after it, every pass.

After LIMIT errors within WINDOW seconds the area rests for REST seconds (one line in chat says so, and when it is
back), then it is tried again. Nothing else changes: with no error the area's own result is passed on untouched.

Never yields: the guarded code must not coroutine.sleep (Windower can't yield across pcall); no decision does.
]]

local crash = require('vg_crash')

local guard = {}

guard.LIMIT = 5          -- errors ...
guard.WINDOW = 60        -- ... within this many seconds ...
guard.REST = 120         -- ... and the area rests this long

local areas = {}         -- [name] = { errs = { os.clock() of each recent error }, off_until = t or nil }
local say = function(msg) windower.add_to_chat(207, '[Vanguard] ' .. msg) end

local function now() return os.clock() end
local unpack_ = rawget(_G, 'unpack') or rawget(table, 'unpack')     -- Lua 5.1 / LuaJIT has unpack; newer Lua table's
local function pack(...) return { n = select('#', ...), ... } end
local function on_error(e) return { e = e, tb = debug.traceback(tostring(e), 2) } end

-- h.log: Vanguard's log (chat + the app's log)
function guard.init(h)
    if h and h.log then say = h.log end
end

-- fn run guarded as the decision area `name`; returns fn's results, or false when it failed or the area is resting.
function guard.area(name, fn)
    local a = areas[name] or { errs = {} }
    areas[name] = a
    return function(...)
        if a.off_until then
            if now() < a.off_until then return false end
            a.off_until, a.errs = nil, {}
            say(('%s: trying again after its errors'):format(name))
        end
        local args = pack(...)
        local res = pack(xpcall(function() return fn(unpack_(args, 1, args.n)) end, on_error))
        if res[1] then return unpack_(res, 2, res.n) end
        local info = res[2]
        if type(info) == 'table' then crash.report('decision: ' .. name, info.e, info.tb)
        else crash.report('decision: ' .. name, info) end
        local t, kept = now(), {}
        for _, at in ipairs(a.errs) do if t - at < guard.WINDOW then kept[#kept + 1] = at end end
        kept[#kept + 1] = t
        a.errs = kept
        if #kept >= guard.LIMIT then
            a.off_until = t + guard.REST
            say(('%s: %d errors in %d s - left out for %d s (the rest carries on)'):format(name, #kept, guard.WINDOW, guard.REST))
        end
        return false
    end
end

-- { [name] = seconds it still rests } for the areas resting now (//vg why, tests)
function guard.resting()
    local out, t = {}, now()
    for name, a in pairs(areas) do
        if a.off_until and t < a.off_until then out[name] = math.floor(a.off_until - t + 0.5) end
    end
    return out
end

return guard
