--[[
Vanguard: SHA-256 of a string (1.4.0, Maru-gun audit 3.4: "check each update file before installing it").
Used by vg_update to compare each downloaded file with the hash in manifest.txt before anything is written.
Windower's Lua (LuaJIT) has the `bit` library; the test harness's Lua 5.4+ has native bit operators; both are
picked up here, so the same file works in the game and in the tests. Read only: no game commands, no packets.
]]

local M = {}

local band, bor, bxor, bnot, rshift, lshift
local okbit, bit = pcall(require, 'bit')
if okbit and bit then
    -- LuaJIT bit ops return signed 32-bit numbers; tobit/% keeps the arithmetic unsigned
    band, bor, bxor, bnot, rshift, lshift = bit.band, bit.bor, bit.bxor, bit.bnot, bit.rshift, bit.lshift
else
    local f = load([[
        local M = 0xFFFFFFFF
        return function(a, b) return a & b end, function(a, b) return a | b end, function(a, b) return a ~ b end,
            function(a) return (~a) & M end, function(a, n) return (a & M) >> n end,
            function(a, n) return (a << n) & M end
    ]])
    band, bor, bxor, bnot, rshift, lshift = f()
end

local function u32(x) return x % 4294967296 end
local function rrot(x, n) return u32(bor(rshift(x, n), lshift(x, 32 - n))) end

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

function M.hex(msg)
    local len = #msg
    local bits = len * 8
    msg = msg .. '\128' .. string.rep('\0', (55 - len) % 64)
    local hi, lo = math.floor(bits / 4294967296), bits % 4294967296
    local function be(n) return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
        math.floor(n / 256) % 256, n % 256) end
    msg = msg .. be(hi) .. be(lo)
    local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    local w = {}
    for chunk = 1, #msg, 64 do
        for i = 0, 15 do
            local a, b, c, d = msg:byte(chunk + i * 4, chunk + i * 4 + 3)
            w[i] = ((a * 256 + b) * 256 + c) * 256 + d
        end
        for i = 16, 63 do
            local x, y = w[i - 15], w[i - 2]
            local s0 = bxor(bxor(rrot(x, 7), rrot(x, 18)), rshift(x, 3))
            local s1 = bxor(bxor(rrot(y, 17), rrot(y, 19)), rshift(y, 10))
            w[i] = u32(w[i - 16] + u32(s0) + w[i - 7] + u32(s1))
        end
        local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
        for i = 0, 63 do
            local S1 = u32(bxor(bxor(rrot(e, 6), rrot(e, 11)), rrot(e, 25)))
            local ch = u32(bxor(band(e, f), band(bnot(e), g)))
            local t1 = u32(h + S1 + ch + K[i + 1] + w[i])
            local S0 = u32(bxor(bxor(rrot(a, 2), rrot(a, 13)), rrot(a, 22)))
            local maj = u32(bxor(bxor(band(a, b), band(a, c)), band(b, c)))
            local t2 = u32(S0 + maj)
            h, g, f, e, d, c, b, a = g, f, e, u32(d + t1), c, b, a, u32(t1 + t2)
        end
        h0, h1, h2, h3 = u32(h0 + a), u32(h1 + b), u32(h2 + c), u32(h3 + d)
        h4, h5, h6, h7 = u32(h4 + e), u32(h5 + f), u32(h6 + g), u32(h7 + h)
    end
    return ('%08x%08x%08x%08x%08x%08x%08x%08x'):format(h0, h1, h2, h3, h4, h5, h6, h7)
end

return M
