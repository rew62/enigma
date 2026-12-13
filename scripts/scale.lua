-- scale.lua - one widget file, several sizes
--
--   conky -c worldmap.rc size=180
--
-- size=<px> on the command line asks for a window that many pixels wide. The
-- widget keeps its layout in its native (base) pixels and the whole drawing is
-- scaled by width / base: same file, any size. Without it → factor 1, so
-- nothing changes.
--
-- conky ignores the extra word, but it stays in the process's command line,
-- which both of conky's Lua passes can read.
--
-- Used in both of conky's Lua passes:
--   .rc config pass:  local scale = dofile(ENIGMA_DIR .. "/scripts/scale.lua")
--                     local S = scale.factor(154)          -- base window width
--                     minimum_width = scale.px(154, S) - 2 * margin, ...
--   lua_load state:   local scale = require("scale")
--                     scale.set(scale.factor(base_w))       -- once, in setup
--                     ... cairo_create(cs); scale.apply(cr) -- in the draw
--                     logical width = conky_window.width / scale.get()
--
-- Background, dividers and window.lua stay in device pixels (unscaled), so
-- their hairlines stay crisp; only the widget's own drawing goes through
-- apply().
--
-- v1 2026-12-11 @rew62

local M = {}

local SIZE_MIN, SIZE_MAX = 120, 1200

local current = 1

-- the size=<px> this conky was started with, or nil
function M.requested()
    local f = io.open("/proc/self/cmdline", "r")
    if not f then return nil end
    local s = f:read("*a"); f:close()
    local val
    for a in s:gmatch("%Z+") do val = a:match("^%-*size=(.*)$") or val end
    if not val then return nil end
    local n = tonumber(val:match("^(%d+)$") or val:match("^(%d+)px$"))
    if n and n >= SIZE_MIN and n <= SIZE_MAX then return math.floor(n) end
    print(string.format("[scale] ignoring size=%s (want %d-%d)", val, SIZE_MIN, SIZE_MAX))
    return nil
end

-- factor for a widget whose native window is base_w px wide
function M.factor(base_w)
    local w = M.requested()
    if not w or not base_w or base_w <= 0 then return 1 end
    return w / base_w
end

-- base pixels → device pixels
function M.px(n, s)
    return math.floor(n * (s or current) + 0.5)
end

function M.set(s) current = s or 1 end
function M.get() return current end

-- scale a fresh cairo context into base pixels
function M.apply(cr)
    if current ~= 1 then cairo_scale(cr, current, current) end
end

return M
