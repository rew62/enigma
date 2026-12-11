-- arc-clock-v4.lua — v3 tuned: white current time, fuller hour ring, optional seconds
--   (conky -c arc-clock-v4.lua)
--   Three rotating rings share one center:
--     inner = hours (24h or 12h, half-hour ticks; the current hour swells at the
--     reading line), middle = minutes, outer = seconds (fades out away from the line)
--   v3: the pill (magnifier) shows the actual minute (white) and second (in the
--   outside color) as digits sized to fit it; everything outside the magnifier
--   is drawn in an off-white/gray (OUT_INK).
--   v4: every digit of the current time is white (the hour label warms to white as
--   it reaches the line); minute digits sit left of the minute arc, seconds digits
--   match their size at 50% alpha; hour ring fills the visible arc; SHOW_SECONDS
--   hides the seconds ring + digits, shortens the pill and pulls the date in.
--   Both turn so "now" sits on the horizontal reading line, inside a pill-shaped
--   window with a hairline index. Date + weekday ride to the right of the pill.
--
--   Height is configurable (HEIGHT below / ARC_CLOCK_HEIGHT env); default = 1/2 of
--   the primary monitor's height. Everything else scales from it.
--
-- Preview any time:  ARC_CLOCK_TIME=16:26:31 conky -c arc-clock-v4.lua
-- Lua functions first; conky.config/text guarded by `if conky`.
-- v4 2026-12-11 @rew62  (v1 big digit hour, v2 hour ring, v3 magnifier digits)

if not conky then require 'cairo'; pcall(require, 'cairo_xlib') end

local _dir = debug.getinfo(1,'S').source:match("@?(.*/)") or "./"
local ENIGMA_DIR = os.getenv("ENIGMA_DIR") or (os.getenv("HOME") or "") .. "/.conky/enigma"
package.path = _dir .. "?.lua;" .. _dir .. "../scripts/?.lua;" .. package.path
    .. ";" .. ENIGMA_DIR .. "/scripts/?.lua"

local function try_require(mod)
    local ok, result = pcall(require, mod)
    if not ok then
        print("[arc-clock-v4] failed to load " .. mod .. ": " .. tostring(result))
        os.exit(1)
    end
    return result
end

local window  = try_require("window")
local surface = try_require("surface")

-- ── User config ───────────────────────────────────────────────────────────────
local HEIGHT      = nil            -- window height in px; nil → HEIGHT_FRAC of monitor
local HEIGHT_FRAC = 0.5            -- used when HEIGHT is nil
local WIDTH_RATIO = 1.20           -- window width = WIDTH_RATIO * height (+ CX, with the hub at x = CX)

local HOUR_24     = true           -- false → 12h dial (1-12)
local SHOW_SECONDS = true          -- start state; plain left-click toggles. hidden → no seconds
                                   -- ring/digits, shorter pill, date moves in
local FONT        = "Inter Tight"
local SECONDS_MODE = "smooth"      -- "smooth" continuous sweep, "tick" snap each second,
                                   -- "glide" quick ease into each new second
local SMOOTH      = 0.35           -- per-frame ease for "glide" and the hour ring step

-- geometry, all as fractions of the window height
local VISIBLE     = 0.52           -- fraction of the minute ring shown (0.5 = half; sets CX)

-- rings. units = values per turn shown, deg_per = degrees per unit, sub = ticks per
-- unit, label_every = units between labels. label_out = radius of the label's
-- outer end (labels grow inward when magnified). mag = extra label scale at the
-- reading line, falling off over mag_w degrees; label_a = label alpha away from it.
-- fade0/fade1: full alpha to fade0°, gone at fade1°. pill_fade: hide labels near the pill.
local HOUR_RING = {                -- inner: hours
    units = HOUR_24 and 24 or 12, deg_per = 21, sub = 2, label_every = 1,
    label_out = 0.205, tick_r = 0.225, major = 0.026, minor = 0.012,
    font = 0.032, mag = 1.75, mag_w = 8, label_a = 0.55,
    fade0 = 125, fade1 = 150,      -- runs out to the window's left edge
}
local MIN_RING = {                 -- middle: minutes
    units = 60, deg_per = 6, sub = 1, label_every = 5,
    label_out = 0.355, tick_r = 0.395, major = 0.028, minor = 0.014,
    font = 0.034, mag = 0, mag_w = 1, label_a = 0.92,
    fade0 = 90, fade1 = 100, pill_fade = true,   -- fade0/1 reset from VISIBLE below
}
local SEC_RING = {                 -- outer: seconds
    units = 60, deg_per = 6, sub = 1, label_every = 5,
    label_out = 0.555, tick_r = 0.595, major = 0.028, minor = 0.014,
    font = 0.034, mag = 0, mag_w = 1, label_a = 0.92,
    fade0 = 18, fade1 = 52, pill_fade = true,
}

-- hub x so the window's left edge cuts the minute ring at ±VISIBLE*180°; the minute
-- ring stays full-bright right up to that edge
local CX = math.max(0, -MIN_RING.tick_r * math.cos(math.pi * VISIBLE))
MIN_RING.fade0 = VISIBLE * 180
MIN_RING.fade1 = VISIBLE * 180 + 10
WIDTH_RATIO = WIDTH_RATIO + CX

local PILL_R0     = 0.275          -- pill spans these radii along the reading line
local PILL_R1     = 0.6739         -- pill end with seconds (30px shorter than the original 0.715)
local PILL_R1_NOSEC = 0.47         -- pill end when SHOW_SECONDS = false
local PILL_H      = 0.11
local INDEX_R     = 0.505          -- hairline index inside the pill
local SEC_DIGIT_DX = 0.0137       -- seconds digits only, extra shift left (10px at 730)
local SEC_SHIFT   = 0.0479         -- index + seconds digits moved left by this (× height; 35px at 730)

local TEXT_GAP    = 0.0715         -- pill end → date text (50px tighter than the original 0.14)
local TEXT_GAP_NOSEC = 0.0715      -- same, seconds hidden (50px tighter at 730)
local DATE_SIZE   = 0.022
local DAY_SIZE    = 0.036
local DATE_TRACK  = 0.30           -- letter spacing, in ems
local DAY_TRACK   = 0.32

local INK         = {1.00, 1.00, 1.00}   -- inside the magnifier: pill, index, minute digits
local OUT_INK     = {0.78, 0.77, 0.74}   -- outside the magnifier (rings) + the second digits
local DIGIT_FILL  = 0.56                 -- digit ink height as a fraction of the pill height
local DIGIT_GAP   = 0.008                -- clearance from the minute arc / index line (× height)
local DIGIT_CAP   = 0.10                 -- clearance from the pill's round end (× pill height)
local MATCH_HOUR  = true                 -- hour label at the line = DIGIT_MAX size
local DIGIT_MAX   = 0.0685               -- cap on the hour digit size (× height; 50px at 730)
local MIN_DIGIT   = 0.06575              -- cap on minute/second digit size (48px at 730)
local TRI_RGB     = {1.00, 0.55, 0.12}   -- hub ▶ color (mid-bright orange)
local TRI_SIZE    = 0.014                -- hub ▶ half-height (× height)
local SEC_DIGIT_A = 1.00                 -- seconds digits alpha
local MAJOR_A     = 0.85
local MINOR_A     = 0.40
local PILL_A      = 0.55
local BG_RGBA     = {0.08, 0.08, 0.09, 0.0}   -- alpha 0 = transparent desktop

-- ── Window size ───────────────────────────────────────────────────────────────
local function monitor_height()
    local p = io.popen("xrandr --listactivemonitors 2>/dev/null")
    if p then
        local out = p:read("*a"); p:close()
        local first
        for line in out:gmatch("[^\n]+") do
            local star, h = line:match("^%s*%d+:%s*%+(%*?)%S+%s+%d+/%d+x(%d+)/")
            if h then
                if star == "*" then return tonumber(h) end
                first = first or tonumber(h)
            end
        end
        if first then return first end
    end
    return 1080
end

local WIN_H = tonumber(os.getenv("ARC_CLOCK_HEIGHT") or "") or HEIGHT
    or math.floor(monitor_height() * HEIGHT_FRAC)
-- WIDTH_RATIO was sized for a 0.14 gap with seconds shown; trim by what the gap
-- (and, with seconds hidden, the shorter pill) saves
-- the window is sized for whichever layout is wider, so the click toggle fits both
local WIN_W = math.ceil(WIN_H * (WIDTH_RATIO - math.min(0.715 - PILL_R1 + 0.14 - TEXT_GAP,
    0.715 - PILL_R1_NOSEC + 0.14 - TEXT_GAP_NOSEC)))

-- ── Drawing ───────────────────────────────────────────────────────────────────
local function rgba(cr, a, ink)
    ink = ink or INK
    cairo_set_source_rgba(cr, ink[1], ink[2], ink[3], a)
end

local function fade(ring, deg)
    local d = math.abs(deg)
    if d <= ring.fade0 then return 1 end
    if d >= ring.fade1 then return 0 end
    local t = (d - ring.fade0) / (ring.fade1 - ring.fade0)
    return 1 - t * t * (3 - 2 * t)
end

-- pill along the reading line, as a path
local function pill_path(cr, x0, x1, cy, h, keep)
    local r = h / 2
    if not keep then cairo_new_path(cr) end
    cairo_new_sub_path(cr)
    cairo_arc(cr, x0 + r, cy, r, math.pi / 2, 3 * math.pi / 2)
    cairo_arc(cr, x1 - r, cy, r, -math.pi / 2, math.pi / 2)
    cairo_close_path(cr)
end

-- one ring. value = continuous reading in the ring's units; whatever sits at
-- angle 0 is "now". labels run outward along the radius, ending before the tick,
-- and flip on the left half so they never read upside-down.
local function ring_label(ring, n)
    if ring == HOUR_RING then
        if HOUR_24 then return string.format("%02d", n) end
        return tostring(n == 0 and 12 or n)
    end
    return string.format("%02d", n)
end

local function draw_ring(cr, H, cx, cy, ring, value, with_labels)
    local sub  = ring.sub
    local kv   = value * sub
    local span = math.ceil(ring.fade1 / ring.deg_per * sub) + 1
    local tr   = ring.tick_r * H
    local lo   = ring.label_out * H
    local ext  = cairo_text_extents_t:create(); tolua.takeownership(ext)
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_BUTT)
    cairo_select_font_face(cr, FONT, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD)

    for k = math.floor(kv) - span, math.floor(kv) + span do
        local deg = (k - kv) / sub * ring.deg_per
        local a = fade(ring, deg)
        if a > 0 then
            local th = math.rad(deg)
            local c, s = math.cos(th), math.sin(th)
            local on_unit = (k % sub == 0)
            local n = (k // sub) % ring.units
            local major = on_unit and (n % ring.label_every == 0)
            local len = (major and ring.major or ring.minor) * H

            cairo_set_line_width(cr, major and math.max(1.2, H * 0.0028) or math.max(1, H * 0.0019))
            rgba(cr, (major and MAJOR_A or MINOR_A) * a, OUT_INK)
            cairo_move_to(cr, cx + c * tr, cy + s * tr)
            cairo_line_to(cr, cx + c * (tr + len), cy + s * (tr + len))
            cairo_stroke(cr)

            if major and with_labels then
                local txt = ring_label(ring, n)
                local m = ring.mag * math.exp(-(deg / ring.mag_w) ^ 2)
                cairo_set_font_size(cr, ring.font * H * (1 + m))
                cairo_text_extents(cr, txt, ext)
                cairo_save(cr)
                cairo_translate(cr, cx + c * lo, cy + s * lo)
                if c >= 0 then   -- local +x points outward: outer end = right edge
                    cairo_rotate(cr, th)
                    cairo_move_to(cr, -ext.x_bearing - ext.width, -ext.y_bearing - ext.height / 2)
                else             -- flipped: local +x points inward, outer end = left edge
                    cairo_rotate(cr, th + math.pi)
                    cairo_move_to(cr, -ext.x_bearing, -ext.y_bearing - ext.height / 2)
                end
                -- fade out as the label slides toward the pill instead of being sliced
                local la = 1
                if ring.pill_fade and c > 0 then
                    local clear = math.abs(s * lo) - PILL_H * H / 2 - ext.height * 0.6
                    la = math.max(0, math.min(1, clear / (0.03 * H)))
                end
                local base = ring.label_a + (1 - ring.label_a) * math.min(1, m / math.max(ring.mag, 1e-6))
                -- the label on the reading line is part of the current time: white
                local w = math.min(1, m / math.max(ring.mag, 1e-6))
                local ink = {}
                for i = 1, 3 do ink[i] = OUT_INK[i] + (INK[i] - OUT_INK[i]) * w end
                rgba(cr, base * a * la, ink)
                cairo_show_text(cr, txt)
                cairo_restore(cr)
            end
        end
    end
end

local function text_tracked(cr, x, y, txt, track_px)
    local ext = cairo_text_extents_t:create(); tolua.takeownership(ext)
    for ch in txt:gmatch(".") do
        cairo_move_to(cr, x, y)
        cairo_show_text(cr, ch)
        cairo_text_extents(cr, ch, ext)
        x = x + ext.x_advance + track_px
    end
    return x
end

-- displayed (gliding) readings; nil until the first frame. the hour ring steps
-- whole hours (gliding over at the change) so the current hour is unambiguous
local shown, shown_h
local show_sec = SHOW_SECONDS       -- runtime seconds toggle (click)

-- sub-second phase for "smooth": Lua only sees whole seconds, so lock the
-- monotonic /proc/uptime clock (1/100 s) to the wall clock. every observed second
-- change brackets the true offset between the previous frame and this one; keep
-- the tightest bracket and use its middle
local off_lo, off_hi, last_t, last_u

local function uptime()
    local f = io.open("/proc/uptime")
    if not f then return nil end
    local v = f:read("*n"); f:close()
    return v
end

local function sweep_frac(t)
    local u = uptime()
    if not u then return 0 end
    if last_t and t ~= last_t then
        if t == last_t + 1 then
            off_lo = math.max(off_lo or -math.huge, last_u - t)
            off_hi = math.min(off_hi or math.huge, u - t)
            if off_lo > off_hi then off_lo, off_hi = last_u - t, u - t end   -- clock stepped
        else
            off_lo, off_hi = nil, nil                                    -- jump: recalibrate
        end
    end
    last_t, last_u = t, u
    if not (off_lo and off_hi) then return 0 end
    local f = u - (off_lo + off_hi) / 2 - t
    return math.max(0, math.min(0.999, f))
end

local function now_seconds()
    local fake = os.getenv("ARC_CLOCK_TIME")
    if fake then
        local fh, fm, fs = fake:match("^(%d+):(%d+):?(%d*)$")
        if fh then
            local t = os.date("*t")
            t.hour, t.min, t.sec = tonumber(fh), tonumber(fm), tonumber(fs) or 0
            return os.time(t)
        end
    end
    return os.time()
end

local function draw(cr, W, H)
    local target = now_seconds()
    local frac = 0
    if SECONDS_MODE == "smooth" then
        frac = sweep_frac(target)
    elseif SECONDS_MODE == "glide" then
        if not shown or math.abs(target - shown) > 5 then shown = target
        else shown = shown + (target - shown) * SMOOTH end
        if math.abs(target - shown) < 0.002 then shown = target end
        frac = shown - target
    end

    local cx, cy = CX * H, H / 2
    local lt = os.date("*t", target)
    -- local seconds/minutes so the rings match the wall clock in any timezone
    local secs  = lt.sec + frac
    local mins  = lt.min + secs / 60
    local ht = lt.hour
    if not shown_h then shown_h = ht end
    if ht - shown_h > 12 then shown_h = shown_h + 24 elseif shown_h - ht > 12 then shown_h = shown_h - 24 end
    shown_h = shown_h + (ht - shown_h) * SMOOTH
    if math.abs(ht - shown_h) < 0.002 then shown_h = ht end
    local hours = shown_h

    if BG_RGBA[4] > 0 then
        cairo_set_source_rgba(cr, table.unpack(BG_RGBA))
        cairo_paint(cr)
    end

    local px0, ph = cx + PILL_R0 * H, PILL_H * H
    local px1 = cx + (show_sec and PILL_R1 or PILL_R1_NOSEC) * H

    -- magnifier digit size: the minute sits between the pill's round end and the
    -- minute arc and the font is fitted to that slot (and the pill height). with
    -- MATCH_HOUR the hour label on the reading line swells to the same size.
    local gap   = DIGIT_GAP * H
    local slotL = { px0 + ph * DIGIT_CAP, cx + MIN_RING.tick_r * H - gap }
    local ext = cairo_text_extents_t:create(); tolua.takeownership(ext)
    cairo_select_font_face(cr, FONT, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD)
    cairo_set_font_size(cr, 100)
    cairo_text_extents(cr, "00", ext)
    local fs = math.min(100 * DIGIT_FILL * ph / ext.height,
                        100 * (slotL[2] - slotL[1]) / ext.width,
                        DIGIT_MAX * H)
    if MATCH_HOUR then HOUR_RING.mag = fs / (HOUR_RING.font * H) - 1 end
    local mfs = math.min(fs, MIN_DIGIT * H)

    -- rings, minus the pill
    cairo_save(cr)
    cairo_set_fill_rule(cr, CAIRO_FILL_RULE_EVEN_ODD)
    cairo_new_path(cr)
    cairo_rectangle(cr, 0, 0, W, H)
    pill_path(cr, px0, px1, cy, ph, true)
    cairo_clip(cr)
    draw_ring(cr, H, cx, cy, HOUR_RING, hours, true)
    draw_ring(cr, H, cx, cy, MIN_RING, mins, true)
    if show_sec then draw_ring(cr, H, cx, cy, SEC_RING, secs, true) end
    cairo_restore(cr)

    -- pill outline + index hairline
    cairo_set_line_width(cr, math.max(1, H * 0.0022))
    rgba(cr, PILL_A)
    pill_path(cr, px0, px1, cy, ph)
    cairo_stroke(cr)
    local ix = cx + (INDEX_R - SEC_SHIFT) * H
    if show_sec then
        cairo_set_line_width(cr, math.max(1, H * 0.0018))
        rgba(cr, 0.75)
        cairo_move_to(cr, ix, cy - ph * 0.26)
        cairo_line_to(cr, ix, cy + ph * 0.26)
        cairo_stroke(cr)
    end

    -- magnifier digits (size from above); seconds match the minute size,
    -- centered right of the index at 50% alpha
    cairo_select_font_face(cr, FONT, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD)
    cairo_set_font_size(cr, mfs)
    local function digits(txt, slot, a)
        cairo_text_extents(cr, txt, ext)
        local x = (slot[1] + slot[2]) / 2 - ext.width / 2 - ext.x_bearing
        local y = cy - ext.height / 2 - ext.y_bearing
        rgba(cr, a)
        cairo_move_to(cr, x, y)
        cairo_show_text(cr, txt)
    end
    digits(string.format("%02d", lt.min), slotL, 1)
    if show_sec then
        digits(string.format("%02d", lt.sec), { ix + gap - SEC_DIGIT_DX * H, cx + 0.715 * H - ph * 0.35 - (SEC_SHIFT + SEC_DIGIT_DX) * H }, SEC_DIGIT_A)
    end

    -- small ▶ at the hub, pointing down the reading line
    -- (kept just inside the window when the hub sits on the left edge)
    local ms = H * TRI_SIZE
    local mx = math.max(cx, ms * 0.8 + 2)
    cairo_new_path(cr)
    cairo_move_to(cr, mx - ms * 0.8, cy - ms)
    cairo_line_to(cr, mx + ms, cy)
    cairo_line_to(cr, mx - ms * 0.8, cy + ms)
    cairo_close_path(cr)
    rgba(cr, 1, TRI_RGB)
    cairo_fill(cr)

    -- date + weekday
    local tx = px1 + (show_sec and TEXT_GAP or TEXT_GAP_NOSEC) * H
    cairo_select_font_face(cr, FONT, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD)
    cairo_set_font_size(cr, DATE_SIZE * H)
    rgba(cr, 0.85)
    text_tracked(cr, tx, cy - H * 0.012, os.date("%d %b %Y", target):upper(), DATE_TRACK * DATE_SIZE * H)
    cairo_set_font_size(cr, DAY_SIZE * H)
    rgba(cr, 0.95)
    text_tracked(cr, tx, cy + H * 0.040, os.date("%A", target):upper(), DAY_TRACK * DAY_SIZE * H)
end

-- ─────────────────────────────────────────────────────────────────────────────

local _size_logged = false

function conky_draw_arc_clock()
    if conky_window == nil then return end
    local w, h = conky_window.width, conky_window.height
    if w <= 0 or h <= 0 then return end
    if not _size_logged then
        print(string.format("[arc-clock-v4] window: %d x %d", w, h))
        _size_logged = true
    end
    local cs, owns = surface.get()
    if cs == nil then return end
    local cr = cairo_create(cs)
    cairo_set_antialias(cr, CAIRO_ANTIALIAS_BEST)
    draw(cr, w, h)
    cairo_destroy(cr)
    surface.put(cs, owns)
end

function conky_mouse_hook(event)
    if window.handle_mouse(event) then return true end   -- ctrl/alt controls
    if event.type == "button_down" and event.button == "left" then
        local m = event.mods or {}
        if m.control or m.alt or m.super or m.shift then return false end
        show_sec = not show_sec                          -- plain click: seconds on/off
        return true
    end
    return false
end

-- When loaded via lua_load, conky global is nil — skip config/text.
if conky then
    conky.config = {
        lua_load          = './arc-clock-v4.lua',
        lua_draw_hook_pre = 'draw_arc_clock',
        lua_mouse_hook    = 'mouse_hook',

        background             = false,
        own_window             = true,
        own_window_type        = 'normal',
        own_window_title       = 'arc-clock-v4',
        own_window_hints       = 'undecorated,below,sticky,skip_taskbar,skip_pager',
        own_window_argb_visual = true,
        own_window_argb_value  = 0,
        own_window_transparent = true,

        double_buffer          = true,
        minimum_width          = WIN_W,
        minimum_height         = WIN_H,
        maximum_width          = WIN_W,

        draw_shades            = false,
        draw_borders           = false,
        draw_outline           = false,

        update_interval        = 0.1,   -- glide between seconds

        -- Position moved via Alt+drag, saved via Ctrl+left-click
        alignment = 'top_left',
        gap_x = 0,
        gap_y = 360,
    }

    conky.text = [[]]
end
