-- multimon.lua - draws the multi-month calendar for multimon.rc
--
-- scripts/multimon.sh stays the one place for settings (months, start day,
-- colours). It prints conky markup; this reads that text and draws it in Cairo
-- on a fixed grid, so size=<px> (scripts/scale.lua) scales it evenly. Only the
-- tags the script emits are handled: ${color [hex]}, ${font mono[:bold]:size=N}
-- and ${voffset N}.
-- v1 2026-12-13 @rew62

require 'cairo'
pcall(require, 'cairo_xlib')  -- conky 1.22+ splits xlib fns into cairo_xlib; no-op on older builds
local surface = require("surface")
local scale   = require("scale")

local ENIGMA_DIR = os.getenv("ENIGMA_DIR") or (os.getenv("HOME") or "") .. "/.conky/enigma"
local SCRIPT     = ENIGMA_DIR .. "/scripts/multimon.sh"

-- native px, at the script's default FONT_SIZE=9 (12 px)
local X      = 2      -- left edge of the text
local PAD    = 6      -- space above the first line and below the last
local LINE_H = 15     -- per line, blank ones included
local CHAR_W = 7      -- mono advance
local ASCENT = 13     -- line top → baseline
local TEXT_H = 15     -- the one (unscaled) line of conky.text that carries the ${voffset}

local _lines, _height, _hour = {}, 0, nil

-- script output → lines of { words = { {col, text, colour, bold, px}, ... }, gap = px above }
local function parse(out)
    local lines, height = {}, 2 * PAD
    local color, bold, size = "ffffff", false, 12
    for raw in out:gmatch("([^\n]*)\n") do
        local line, col, pos = { words = {}, gap = 0 }, 0, 1
        while pos <= #raw do
            local s, e, tag = raw:find("^%${([^}]*)}", pos)
            if s then
                local name, arg = tag:match("^(%S+)%s*(.*)$")
                if name == "color" then
                    color = arg ~= "" and arg or "ffffff"
                elseif name == "font" then
                    bold = arg:find(":bold", 1, true) ~= nil
                    size = (tonumber(arg:match("size=([%d%.]+)")) or 9) * 96 / 72
                elseif name == "voffset" then
                    line.gap = line.gap + (tonumber(arg) or 0)
                end
            else
                s, e = raw:find("^[^$]+", pos)
                if not s then s, e = pos, pos end
                local text = raw:sub(s, e)
                for at, word in text:gmatch("()(%S+)") do
                    line.words[#line.words + 1] = { col + at - 1, word, tonumber(color, 16) or 0xffffff, bold, size }
                end
                col = col + #text
            end
            pos = e + 1
        end
        lines[#lines + 1] = line
        height = height + LINE_H + line.gap
    end
    return lines, height
end

-- hourly, on the hour, so today's highlight moves at midnight
local function refresh()
    local hour = os.date("%Y%m%d%H")
    if hour == _hour then return end
    local p = io.popen("bash '" .. SCRIPT .. "'")
    if not p then return end
    local out = p:read("*a"); p:close()
    if out == "" then return end
    _lines, _height = parse(out)
    _hour = hour
end

-- ${lua_parse multimon_size} in conky.text sets the window height (the window's
-- 2 px top and bottom margins are part of _height)
function conky_multimon_size()
    refresh()
    return "${voffset " .. (scale.px(_height) - 4 - TEXT_H) .. "}"
end

function conky_draw_multimon()
    if conky_window == nil then return end
    refresh()

    local cs, owns = surface.get()
    if cs == nil then return end
    local cr = cairo_create(cs)
    scale.apply(cr)

    local y = PAD
    for _, line in ipairs(_lines) do
        y = y + line.gap
        for _, w in ipairs(line.words) do
            local c = w[3]
            cairo_select_font_face(cr, "mono", CAIRO_FONT_SLANT_NORMAL,
                w[4] and CAIRO_FONT_WEIGHT_BOLD or CAIRO_FONT_WEIGHT_NORMAL)
            cairo_set_font_size(cr, w[5])
            cairo_set_source_rgba(cr, (c >> 16) / 255, ((c >> 8) & 255) / 255, (c & 255) / 255, 1)
            cairo_move_to(cr, X + w[1] * CHAR_W, y + ASCENT)
            cairo_show_text(cr, w[2])
        end
        y = y + LINE_H
    end

    cairo_destroy(cr)
    surface.put(cs, owns)
end
