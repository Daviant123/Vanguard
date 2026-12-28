--[[
Vanguard: its own log file with the time on every line (1.11.0, his "complete all of these" 2026-12-28, item 1:
"times on every log line ... and a short why when a character does nothing").

  addons\Vanguard\data\logs\<Name>_<YYYY-MM-DD>.log
  14:03:27 Cure IV -> CharA (CharA at 62%)
  14:03:29 waiting: casting (Cure IV)

Every [Vanguard] chat line goes in, and every change of the "waiting: ..." reason (the same reasons the app shows
under the character and //vg why lists). Lines are written in small batches (every 2 s, or 30 lines), and a file is
kept 14 days (older ones of this character are deleted at load). Reading files back is never needed by the addon.
]]

local vlog = {}
local buf, last_flush, who = {}, 0, nil
local KEEP_DAYS = 14

local function dir() return windower.addon_path .. 'data/logs/' end

local function name()
    if who then return who end
    local p = windower.ffxi.get_player()
    if p and p.name then who = p.name end
    return who
end

function vlog.flush()
    last_flush = os.clock()
    if #buf == 0 then return end
    local n = name()
    if not n then return end
    if windower.dir_exists and windower.create_dir and not windower.dir_exists(dir()) then windower.create_dir(dir()) end
    local f = io.open(dir() .. n .. '_' .. os.date('%Y-%m-%d') .. '.log', 'a')
    if f then
        f:write(table.concat(buf, '\n'), '\n')
        f:close()
    end
    buf = {}
end

function vlog.line(msg)
    buf[#buf + 1] = os.date('%H:%M:%S ') .. tostring(msg)
    if #buf >= 30 or os.clock() - last_flush > 2 then vlog.flush() end
end

-- called from the addon's prerender: writes what is waiting at most every 2 s
function vlog.tick()
    if #buf > 0 and os.clock() - last_flush > 2 then vlog.flush() end
end

-- old files of this character (older than KEEP_DAYS) are removed, once at load
function vlog.tidy()
    local n = name()
    if not n or not windower.get_dir then return end
    local cut = os.date('%Y-%m-%d', os.time() - KEEP_DAYS * 86400)
    for _, f in ipairs(windower.get_dir(dir()) or {}) do
        local d = f:match('^' .. n .. '_(%d%d%d%d%-%d%d%-%d%d)%.log$')
        if d and d < cut then os.remove(dir() .. f) end
    end
end

-- a new character logged in (or a test): start again
function vlog.reset() who = nil; buf = {} end

return vlog
