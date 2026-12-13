-- rew-calendar-v4.lua — rew-calendar (v1 look) with a light / dark mode  (conky -c rew-calendar-v4.lua)
--   Weekday header (today's weekday cyan), details row, then 6 week rows of
--   boxed dates: 1 px border, per-month background, Sun/Sat dimmed, today red
--   bold, the 1st of a month a blue "Mon / Year" cell.
--   LIGHT = the original CSS colours (v1).  DARK = the same layout with dark
--   month tints, so it sits into a dark wallpaper instead of glowing on it.
--
--   Left-click                    → next month
--   Shift+left-click              → previous month
--   Left-click cyan weekday       → current month (the JS headerHighlight click)
--   Right-click on the dates      → toggle light / dark (remembered across restarts)
--   Right-click elsewhere         → current month
--   Hover a date                  → red border, and the details row shows that
--                                   date with its delta from today
--                                   (the JS click-a-cell "+5 Days")
--   Alt+drag / Ctrl+left-click / Ctrl+right-click → shared window.lua controls
--
-- Lua functions first; conky.config/text guarded by `if conky`.
-- v4 2026-12-11 @rew62  (v3 at 150 px; v4 is any width: size=<px> on the command line, default 200)

if not conky then require 'cairo'; pcall(require, 'cairo_xlib') end

local _dir = debug.getinfo(1,'S').source:match("@?(.*/)") or "./"
local ENIGMA_DIR = os.getenv("ENIGMA_DIR") or (os.getenv("HOME") or "") .. "/.conky/enigma"
package.path = _dir .. "?.lua;" .. _dir .. "../scripts/?.lua;" .. package.path
    .. ";" .. ENIGMA_DIR .. "/scripts/?.lua"

local function try_require(mod)
    local ok, result = pcall(require, mod)
    if not ok then
        print("[rew-calendar-v4] failed to load " .. mod .. ": " .. tostring(result))
        os.exit(1)
    end
    return result
end

local window  = try_require("window")
local surface = try_require("surface")
local scale   = try_require("scale")

-- ── User config ───────────────────────────────────────────────────────────────
local FONT        = "Roboto Condensed"  -- stand-in for 'Open Sans Condensed'
local DETAIL_FONT = "Roboto Condensed"
local START_DARK  = true                -- mode used when no saved mode exists
local MODE_FILE   = (os.getenv("XDG_CACHE_HOME") or ((os.getenv("HOME") or "") .. "/.cache"))
                    .. "/rew-calendar-v4.mode"

-- SIZE is the widget width in px; everything else is worked out from it.
-- Override per run:  conky -c rew-calendar-v4.lua size=180
local SIZE       = 200
local W          = scale.requested() or SIZE
local SCALE      = W / 150                          -- the design size is v3's 150 px

local function px(v) return math.max(1, math.floor(v * SCALE)) end              -- whole px
local function pt(v) return math.floor(v * SCALE * 2 + 0.5) / 2 end             -- nearest 0.5

-- Boxes, gaps and edges must be whole px AND add up to exactly W:
--   W = 1 border + EDGE + 7 * CW + 6 * SP + EDGE + 1 border
-- so try the sizes near the scaled design (18 / 3 / 2) and keep the closest fit.
local function fit_row(w)
    local k, best = w / 150, nil
    for cw = math.floor(18 * k) - 2, math.ceil(18 * k) + 2 do
        for sp = 1, math.ceil(3 * k) + 2 do
            local rest = w - 2 - 7 * cw - 6 * sp    -- what is left for the two edges
            if rest >= 2 and rest % 2 == 0 then
                local edge = rest // 2
                local err = math.abs(cw - 18 * k) + math.abs(sp - 3 * k) + math.abs(edge - 2 * k)
                if not best or err < best.err then
                    best = { err = err, cw = cw, sp = sp, edge = edge }
                end
            end
        end
    end
    return best.cw, best.sp, best.edge
end

local CW, SP, EDGE = fit_row(W)                     -- box width, gap, outer edge
local CH         = math.floor(CW * 17 / 18 + 0.5)   -- box height
local HEAD_H     = px(12)     -- weekday header row
local DET_H      = px(13)     -- details row
local DET_R      = px(3)      -- details pill corner radius
local ROWS       = 6          -- fixed, so the stack height never changes

local DAY_FS     = pt(11)     -- date numbers
local HEAD_FS    = pt(9)      -- Sun..Sat
local NEW_FS     = pt(7)      -- "Dec" / "2026" in the 1st-of-month cell
local DET_FS     = pt(9)

local function hex(h, a)
    return { ((h >> 16) & 255) / 255, ((h >> 8) & 255) / 255, (h & 255) / 255, a or 1 }
end

-- CSS .month-N backgrounds
local MONTH_PASTEL = {
    0xfcfcff, 0xf2f2ff, 0xe5fae9, 0xfae5f6, 0xefffc8, 0xecffdc,
    0xffcdcc, 0xffaeae, 0xffc996, 0xffdcc6, 0xffe6dc, 0xfff1f1,
}

-- Dark tint of a pastel: keep its hue (how far each channel sits above the
-- lowest one), drop it onto a dark base.  #ffaeae → deep red-brown, #fcfcff →
-- near-neutral charcoal.
local DARK_BASE, DARK_GAIN = 0.12, 0.55
local function dark_tint(h, a)
    local c = hex(h)
    local lo = math.min(c[1], c[2], c[3])
    return { DARK_BASE + (c[1] - lo) * DARK_GAIN,
             DARK_BASE + (c[2] - lo) * DARK_GAIN,
             DARK_BASE + (c[3] - lo) * DARK_GAIN, a or 1 }
end

local THEMES = {
    light = {                                   -- v1 / the CSS
        table_bg   = hex(0xffffff),
        table_brd  = hex(0x808080),
        cell_brd   = hex(0xd3d3d3),
        hover_brd  = hex(0xff0000),
        head_bg    = hex(0x4169e1),             -- royalblue
        head_fg    = hex(0xffffff),
        head_today = hex(0x00ffff),
        text       = hex(0x000000),
        weekend    = hex(0x708090),             -- slategrey
        today      = hex(0xff0000),
        new_bg     = hex(0x1e90ff),             -- DodgerBlue
        new_fg     = hex(0xffffff),
        det_bg     = hex(0x00008b),             -- darkblue
        det_brd    = hex(0xcccccc),
        det_fg     = hex(0xffffff),
        det_pick   = hex(0x00ffff),             -- details text while hovering a date
        month      = {},
    },
    dark = {
        table_bg   = hex(0x0e1014, 0.55),       -- lets the wallpaper through
        table_brd  = hex(0x808080),
        cell_brd   = hex(0x3c4048),
        hover_brd  = hex(0xff3b3b),
        head_bg    = hex(0x26408c),             -- royalblue, dimmed
        head_fg    = hex(0xc8cdd8),
        head_today = hex(0x00e5e5),
        text       = hex(0xdddddd),
        weekend    = hex(0x8c96a8),             -- slategrey, lifted
        today      = hex(0xff5050),
        new_bg     = hex(0x135a9e),             -- DodgerBlue, dimmed
        new_fg     = hex(0xe8eef8),
        det_bg     = hex(0x0a0a3c),
        det_brd    = hex(0x555a66),
        det_fg     = hex(0xc8cdd8),
        det_pick   = hex(0x00e5e5),
        month      = {},
    },
}
for i, h in ipairs(MONTH_PASTEL) do
    THEMES.light.month[i] = hex(h)
    THEMES.dark.month[i]  = dark_tint(h, 0.9)
end

local HEADS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

-- derived layout
local X0      = 1 + EDGE                        -- first column x
local Y_HEAD  = 1 + EDGE
local Y_DET   = Y_HEAD + HEAD_H + SP
local Y_GRID  = Y_DET + DET_H + SP
local H       = Y_GRID + ROWS * (CH + SP) - SP + EDGE + 1

-- ── State ─────────────────────────────────────────────────────────────────────
local offset = 0            -- months from the current one
local hover  = nil          -- { col, row } under the mouse, or nil

local function load_mode()
    local f = io.open(MODE_FILE, "r")
    if not f then return START_DARK end
    local s = f:read("*l"); f:close()
    if s == "dark" then return true elseif s == "light" then return false end
    return START_DARK
end

local dark = load_mode()

local function save_mode()
    local f = io.open(MODE_FILE, "w")
    if f then f:write(dark and "dark\n" or "light\n"); f:close() end
end

-- ── Helpers ───────────────────────────────────────────────────────────────────
local function set_rgba(cr, c) cairo_set_source_rgba(cr, c[1], c[2], c[3], c[4] or 1) end

local function rounded_rect(cr, x, y, w, h, r)
    cairo_new_sub_path(cr)
    cairo_arc(cr, x+w-r, y+r,   r, -math.pi/2, 0)
    cairo_arc(cr, x+w-r, y+h-r, r, 0, math.pi/2)
    cairo_arc(cr, x+r,   y+h-r, r, math.pi/2, math.pi)
    cairo_arc(cr, x+r,   y+r,   r, math.pi, 3*math.pi/2)
    cairo_close_path(cr)
end

local function font(cr, face, size, bold)
    cairo_select_font_face(cr, face, CAIRO_FONT_SLANT_NORMAL,
        bold and CAIRO_FONT_WEIGHT_BOLD or CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, size)
end

-- centre text horizontally on cx, vertically on cy (by the glyph ink box)
local function center_text(cr, text, cx, cy)
    local e = cairo_text_extents_t:create(); tolua.takeownership(e)
    cairo_text_extents(cr, text, e)
    cairo_move_to(cr, math.floor(cx - e.width / 2 - e.x_bearing + 0.5),
                      math.floor(cy - e.height / 2 - e.y_bearing + 0.5))
    cairo_show_text(cr, text)
end

-- centre on a fixed cap-height baseline so mixed glyphs don't bob
local function center_text_cap(cr, text, cx, cy, cap)
    local e = cairo_text_extents_t:create(); tolua.takeownership(e)
    cairo_text_extents(cr, text, e)
    cairo_move_to(cr, math.floor(cx - e.width / 2 - e.x_bearing + 0.5),
                      math.floor(cy + cap / 2 + 0.5))
    cairo_show_text(cr, text)
end

-- crisp 1 px box: stroke on the half-pixel inside the cell
local function box(cr, x, y, w, h, fill, stroke)
    if fill then
        set_rgba(cr, fill)
        cairo_rectangle(cr, x, y, w, h)
        cairo_fill(cr)
    end
    if stroke then
        set_rgba(cr, stroke)
        cairo_set_line_width(cr, 1)
        cairo_rectangle(cr, x + 0.5, y + 0.5, w - 1, h - 1)
        cairo_stroke(cr)
    end
end

local function col_x(c) return X0 + c * (CW + SP) end
local function row_y(r) return Y_GRID + r * (CH + SP) end

-- noon avoids DST edges when stepping by 86400
local function noon(y, m, d) return os.time{ year = y, month = m, day = d, hour = 12 } end

-- first Sunday shown for the viewed month
local function grid_start()
    local now   = os.date("*t")
    local first = os.date("*t", noon(now.year, now.month + offset, 1))
    return noon(first.year, first.month, 1) - (first.wday - 1) * 86400
end

-- details text for a date: "Fri Dec 11 2026 | Wk 50 | D 345" for today,
-- "Tue Dec 15 | Wk 51 | +4 Days" for a hovered date (JS highlightCell wording)
local function details_for(t, today_t)
    local d = os.date("*t", t)
    local head = os.date("%a %b ", t) .. d.day
    local wk   = " | Wk " .. tonumber(os.date("%V", t))
    if not today_t then
        return head .. os.date(" %Y", t) .. wk .. " | D " .. tonumber(os.date("%j", t))
    end
    local diff = math.floor((t - today_t) / 86400 + 0.5)
    local rel
    if diff == 0 then rel = "Today"
    else
        rel = (diff > 0 and "+" or "") .. diff .. ((diff == 1 or diff == -1) and " Day" or " Days")
    end
    -- show the year only when it isn't this year
    if d.year ~= os.date("*t", today_t).year then head = head .. os.date(" %Y", t) end
    return head .. wk .. " | " .. rel
end

-- ── Drawing ───────────────────────────────────────────────────────────────────
local function draw_calendar(cr, w, h)
    local T = dark and THEMES.dark or THEMES.light

    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE)
    cairo_set_source_rgba(cr, 0, 0, 0, 0)
    cairo_paint(cr)
    cairo_set_operator(cr, CAIRO_OPERATOR_OVER)

    local now     = os.date("*t")
    local today   = string.format("%04d%02d%02d", now.year, now.month, now.day)
    local today_t = noon(now.year, now.month, now.day)
    local start   = grid_start()

    -- table background + 1 px gray border
    box(cr, 0, 0, w, h, T.table_bg, T.table_brd)

    -- ── Weekday header ───────────────────────────────────────────────────────
    font(cr, FONT, HEAD_FS, false)
    local he = cairo_text_extents_t:create(); tolua.takeownership(he)
    cairo_text_extents(cr, "S", he)
    local head_cap = he.height
    for c = 0, 6 do
        local x = col_x(c)
        box(cr, x, Y_HEAD, CW, HEAD_H, T.head_bg, nil)
        set_rgba(cr, (c == now.wday - 1) and T.head_today or T.head_fg)
        center_text_cap(cr, HEADS[c + 1], x + CW / 2, Y_HEAD + HEAD_H / 2, head_cap)
    end

    -- ── Details row: today, or the hovered date + delta ──────────────────────
    local dx, dw = X0, W - 2 * X0
    set_rgba(cr, T.det_bg)
    rounded_rect(cr, dx, Y_DET, dw, DET_H, DET_R)
    cairo_fill(cr)
    set_rgba(cr, T.det_brd)
    cairo_set_line_width(cr, 1)
    rounded_rect(cr, dx + 0.5, Y_DET + 0.5, dw - 1, DET_H - 1, DET_R)
    cairo_stroke(cr)

    local det
    if hover then
        det = details_for(start + (hover[2] * 7 + hover[1]) * 86400, today_t)
        set_rgba(cr, T.det_pick)
    else
        det = details_for(os.time())
        set_rgba(cr, T.det_fg)
    end
    -- shrink to fit the pill rather than clip
    local fs = DET_FS
    local e = cairo_text_extents_t:create(); tolua.takeownership(e)
    repeat
        font(cr, DETAIL_FONT, fs, false)
        cairo_text_extents(cr, det, e)
        fs = fs - 0.25
    until e.x_advance <= dw - 6 or fs < 5
    center_text(cr, det, dx + dw / 2, Y_DET + DET_H / 2)

    -- ── Date grid ────────────────────────────────────────────────────────────
    -- fixed cap height for the digits so every number sits on one baseline
    font(cr, FONT, DAY_FS, false)
    local cap_e = cairo_text_extents_t:create(); tolua.takeownership(cap_e)
    cairo_text_extents(cr, "0", cap_e)
    local cap = cap_e.height

    for r = 0, ROWS - 1 do
        for c = 0, 6 do
            local d  = os.date("*t", start + (r * 7 + c) * 86400)
            local x, y = col_x(c), row_y(r)
            local is_today = string.format("%04d%02d%02d", d.year, d.month, d.day) == today
            local is_hover = hover and hover[1] == c and hover[2] == r
            local brd = is_hover and T.hover_brd or T.cell_brd

            if d.day == 1 then
                -- .newmonth: blue, bold "Mon" over "Year"
                box(cr, x, y, CW, CH, T.new_bg, brd)
                set_rgba(cr, is_today and T.today or T.new_fg)
                font(cr, FONT, NEW_FS, true)
                local cx = x + CW / 2
                center_text(cr, os.date("%b", noon(d.year, d.month, 1)), cx, y + CH * 0.30)
                center_text(cr, tostring(d.year), cx, y + CH * 0.72)
            else
                box(cr, x, y, CW, CH, T.month[d.month], brd)
                if is_today then
                    set_rgba(cr, T.today)
                elseif c == 0 or c == 6 then
                    set_rgba(cr, T.weekend)
                else
                    set_rgba(cr, T.text)
                end
                font(cr, FONT, DAY_FS, is_today)
                center_text_cap(cr, tostring(d.day), x + CW / 2, y + CH / 2, cap)
            end
        end
    end
end

-- ─────────────────────────────────────────────────────────────────────────────

local _size_logged = false

function conky_draw_rew_calendar_v4()
    if conky_window == nil then return end
    local w, h = conky_window.width, conky_window.height
    if w == 0 or h == 0 then return end

    if not _size_logged then
        print(string.format("[rew-calendar-v4] window: %d x %d  mode: %s",
                            w, h, dark and "dark" or "light"))
        _size_logged = true
    end

    local cs, owns = surface.get()
    if cs == nil then return end
    local cr = cairo_create(cs)
    draw_calendar(cr, W, H)
    cairo_destroy(cr)
    surface.put(cs, owns)
end

-- ─────────────────────────────────────────────────────────────────────────────

local function cell_at(mx, my)
    for c = 0, 6 do
        local x = col_x(c)
        if mx >= x and mx < x + CW then
            for r = 0, ROWS - 1 do
                local y = row_y(r)
                if my >= y and my < y + CH then return { c, r } end
            end
        end
    end
    return nil
end

-- anywhere over the date grid, gaps between boxes included
local function in_grid(mx, my)
    return mx >= X0 and mx < W - X0 and my >= Y_GRID and my < H - 1 - EDGE
end

function conky_mouse_hook(event)
    if window.handle_mouse(event) then return true end   -- ctrl/alt controls

    if event.type == "mouse_move" then
        hover = cell_at(event.x, event.y)
        return false
    elseif event.type == "mouse_leave" then
        hover = nil
        return false
    elseif event.type == "button_down" then
        local m = event.mods or {}
        if m.control or m.alt or m.super then return false end
        if event.button == "left" then
            -- today's (cyan) weekday header → current month, like headerHighlight()
            local hx = col_x(tonumber(os.date("%w")))
            if event.x >= hx and event.x < hx + CW
               and event.y >= Y_HEAD and event.y < Y_HEAD + HEAD_H then
                offset = 0
                return true
            end
            offset = offset + (m.shift and -1 or 1)
            return true
        elseif event.button == "right" then
            if in_grid(event.x, event.y) then
                dark = not dark
                save_mode()
            else
                offset = 0
            end
            return true
        end
    end
    return false
end

-- When loaded via lua_load, conky global is nil — skip config/text.
if conky then
    conky.config = {
        lua_load          = './rew-calendar-v4.lua',
        lua_draw_hook_pre = 'draw_rew_calendar_v4',
        lua_mouse_hook    = 'mouse_hook',

        background             = false,
        own_window             = true,
        own_window_type        = 'normal',
        own_window_title       = 'rew-calendar-v4',
        own_window_hints       = 'undecorated,below,sticky,skip_taskbar,skip_pager',
        own_window_argb_visual = true,
        own_window_argb_value  = 0,
        own_window_transparent = true,

        double_buffer          = true,
        minimum_width          = W,
        minimum_height         = H,
        maximum_width          = W,

        border_inner_margin    = 0,
        border_outer_margin    = 0,
        border_width           = 0,

        draw_shades            = false,
        draw_borders           = false,
        draw_outline           = false,

        update_interval        = 0.25,   -- clicks/hover show up promptly

        -- Position moved via Alt+drag, saved via Ctrl+left-click
        alignment = 'top_left',
        gap_x = 420,
        gap_y = 100,
    }

    conky.text = [[]]
end
