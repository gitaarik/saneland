-- ~/.config/hypr/lua/new-windows.lua
--
-- What happens to a window while it maps, before its first frame is drawn:
-- a second window of an app may not maximize itself, and a window with a
-- remembered geometry opens at it. The in-compositor half of
-- bin/hypr-max-on-open, which does the rest from outside.

local ctx = ...
local home, hypr = ctx.home, ctx.hypr

-- ----------------------------------------------------------------------------
-- New windows, before they are drawn
-- ----------------------------------------------------------------------------
-- Two things hypr-max-on-open can't do from outside, because it only hears
-- about a window once it is already on screen: everything it does to a new
-- window is a visible jump or resize, and a client's own set_maximized has
-- usually landed before it gets there. Hyprland 0.57 runs Lua hooks inside the
-- map itself — window.open_early before the window's first frame and
-- window.open just after its rules, both before anything is drawn — so these
-- two parts of the daemon's job happen here instead. The daemon still runs
-- after them, finds the window already where it would have put it, and is left
-- with what needs watching over time: a client that sizes itself late, and one
-- that refuses a size (see apply_and_settle there).
--
-- THE ONE RULE from hypr-max-on-open applies here too: only a window that is
-- the ONLY ONE OF ITS CLASS is a main window, unless window-policy.conf lists
-- its class `multi` (a browser). Lua has no regexes, so the policy's `multi` and
-- `never` lines become rules that tag those windows `multi` / `policy-never`,
-- and Hyprland matches them before either hook runs. That reads the files with
-- the same parsing as hypr_policy_lookup, local file first.
local policy_files = {
    hypr .. "window-policy.local.conf",
    hypr .. "window-policy.conf",
}
for _, path in ipairs(policy_files) do
    local f = io.open(path, "r")
    if f then
        local n = 0
        for raw in f:lines() do
            local line = raw:gsub("%s#.*$", "")
            local kw, re = line:match("^%s*([a-z]+)%s+(.-)%s*$")
            if (kw == "multi" or kw == "never") and re ~= "" then
                n = n + 1
                hl.window_rule({
                    name  = "policy-" .. kw .. "-" .. path:match("[^/]*$") .. "-" .. n,
                    match = { class = re },
                    tag   = kw == "multi" and "+multi" or "+policy-never",
                })
            end
        end
        f:close()
    end
end

-- Does window W carry tag T? A tag set by a rule reads back with a trailing `*`.
local function has_tag(w, t)
    for _, x in ipairs(w.tags or {}) do
        if x:gsub("%*$", "") == t then return true end
    end
    return false
end

-- Is another window of W's class open right now — hidden and minimized ones
-- included, as in the daemon's alone_of_class?
local function has_sibling(w)
    for _, o in ipairs(hl.get_windows()) do
        if o.class == w.class and o.address ~= w.address then return true end
    end
    return false
end

-- Runs F(W) and logs an error instead of raising it: a bug in here must never
-- cost a window its map.
local function guarded(name, f)
    return function(w)
        local ok, err = pcall(f, w)
        if not ok then print("hyprland.lua " .. name .. ": " .. tostring(err)) end
    end
end

-- 1. A second window of an app may not maximize itself. Some clients call
-- set_maximized() on their own windows: Thunderbird's event-details popups do
-- it from what looks like a stale "restore window state" flag, as the window
-- opens. hypr-max-on-open used to turn that into its own maximize, so the
-- popup came up filling the screen. suppress_event refuses it at the protocol
-- level instead, so it never happens at all.
--
-- Nothing tells a Thunderbird popup from Thunderbird's main window but the
-- count, and suppress_event is a STATIC effect: Hyprland matches it once, as
-- the window maps, before even window.open_early runs. A tag set from a hook
-- comes too late for it (tried, with the rules forced to re-run: the tag lands,
-- the maximize goes through anyway). So the rule is armed AHEAD of the second
-- window instead: when a class's first window opens, a `nomax:<class>` rule
-- matching that class is put in place, and it is disarmed again when the
-- class's last window closes. The first window mapped before its rule existed
-- and static rules are only matched at map, so the first window keeps its
-- maximize. Rules are replaced by name, so arming and disarming just rewrites
-- the one rule per class.
--
-- Being static, the suppression lasts for the window's lifetime, so a second
-- window's OWN maximize button is refused too. mod+m and the hyprbars button
-- still maximize it: those are the compositor's doing, not the client's.
-- Windows that mark themselves modal are already covered by the `dialog` rule
-- in rules.lua, and `multi` classes are left out: a browser's second window is a real
-- window.
local function set_nomax(class, armed)
    hl.window_rule({
        name  = "nomax:" .. class,
        -- "a^" can never match anything: a character before the start of text.
        match = { class = armed and "^" .. class:gsub("%p", "\\%0") .. "$" or "a^" },
        suppress_event = "maximize",
    })
end
hl.on("window.open", guarded("nomax", function(w)
    if not has_tag(w, "multi") then set_nomax(w.class, true) end
end))
hl.on("window.close", guarded("nomax", function(w)
    if not has_sibling(w) then set_nomax(w.class, false) end
end))
-- A config reload starts with no rules at all, so re-arm the classes already open.
for _, w in ipairs(hl.get_windows()) do
    if not has_tag(w, "multi") then set_nomax(w.class, true) end
end

-- 2. A window opens at its remembered geometry, not at Hyprland's choice of
-- geometry followed by a jump to the remembered one. This is apply_saved_geometry
-- from hypr-max-on-open, step for step, and reads the same
-- ~/.cache/hypr-window-state/<class>.json (see hypr-window-lib.sh for the
-- schema). It leaves the rest of the daemon's open path alone: `multi` classes
-- (decided partly by title, which a browser dialog sets only after it maps)
-- and a first-ever open of an `always` class are still sized from outside.
local state_dir = (os.getenv("XDG_CACHE_HOME") or (home .. "/.cache")) .. "/hypr-window-state/"
local edge_tolerance = 8   -- hypr-max-on-open's edge_tolerance

-- The work area of monitor M, as hypr_work_area measures it. Hyprland's scale
-- is exact (1.5666667 on the laptop panel, where wlr-randr says 1.566406), so
-- 2256 px come to 1439.99995 logical px and need rounding, not truncating, to
-- agree with the daemon's 1440.
local function work_area(m)
    local r = m.reserved
    local l, t = math.floor(r.left), math.floor(r.top)
    local rr, b = math.floor(r.right), math.floor(r.bottom)
    return {
        name = m.name,
        x = m.x + l,
        y = m.y + t,
        w = math.floor(m.width / m.scale + 0.5) - l - rr,
        h = math.floor(m.height / m.scale + 0.5) - t - b,
    }
end

-- Just enough JSON for the geometry files: objects, arrays, strings without
-- \u escapes, numbers, true/false/null.
local function json_decode(s)
    local pos = 1
    local function ws() pos = s:find("[^ \t\r\n]", pos) or #s + 1 end
    local function str()
        local out, i = {}, pos + 1
        while true do
            local c = s:sub(i, i)
            if c == "" then error("unterminated string") end
            if c == '"' then pos = i + 1; return table.concat(out) end
            if c == "\\" then c = s:sub(i + 1, i + 1); i = i + 1 end
            out[#out + 1] = c
            i = i + 1
        end
    end
    local value
    local function list(close, item)
        local t = {}
        pos = pos + 1
        ws()
        if s:sub(pos, pos) == close then pos = pos + 1; return t end
        while true do
            item(t)
            ws()
            local d = s:sub(pos, pos)
            pos = pos + 1
            if d == close then return t end
            if d ~= "," then error("expected , at " .. pos) end
        end
    end
    function value()
        ws()
        local c = s:sub(pos, pos)
        if c == "{" then
            return list("}", function(t)
                ws()
                local k = str()
                ws()
                if s:sub(pos, pos) ~= ":" then error("expected : at " .. pos) end
                pos = pos + 1
                t[k] = value()
            end)
        elseif c == "[" then
            return list("]", function(t) t[#t + 1] = value() end)
        elseif c == '"' then
            return str()
        end
        for _, lit in ipairs({ { "true", true }, { "false", false }, { "null", nil } }) do
            local word = lit[1]
            if s:sub(pos, pos + #word - 1) == word then pos = pos + #word; return lit[2] end
        end
        local num = s:match("^-?[%d.eE+-]+", pos)
        if not num then error("unexpected input at " .. pos) end
        pos = pos + #num
        return tonumber(num)
    end
    return value()
end

-- Re-express one axis of a saved geometry (extent S at offset P, measured in a
-- work area of A) for a work area of B. hypr-max-on-open's reanchor_axis —
-- read the comment there.
local function reanchor(s, p, A, B)
    local tol = edge_tolerance
    local function edge(v)
        if v <= tol then return v end
        local d = A - v
        if d <= tol and d >= -tol then return B - d end
        d = v - A / 2
        if d <= tol and d >= -tol then return B / 2 + d end
        return nil
    end
    local a, b = edge(p), edge(p + s)
    local ns, np
    if a and b and b - a >= 1 then
        np, ns = a, b - a
    else
        ns = math.min(s, B)
        np = (A - s > 0) and p * (B - ns) / (A - s) or 0
    end
    if np < 0 then np = 0 end
    if np + ns > B then np = B - ns end
    return math.floor(ns + 0.5), math.floor(np + 0.5)
end

-- The smallest connected work area a v2 geometry (no screen recorded) fits in.
-- hypr-max-on-open's infer_work_area.
local function infer_area(w, h)
    local best
    for _, m in ipairs(hl.get_monitors()) do
        local a = work_area(m)
        if a.w >= w and a.h >= h and (not best or a.w * a.h < best.w * best.h) then best = a end
    end
    if not best then return 0, 0 end
    return best.w, best.h
end

-- The remembered entry for CLASS on monitor NAME: this screen's, else the one
-- saved last, else a v2 file's single geometry. Returns nil if there is none.
local function saved_entry(class, name)
    local f = io.open(state_dir .. (class:gsub("/", "_")) .. ".json", "r")
    if not f then return nil end
    local text = f:read("a")
    f:close()
    local ok, d = pcall(json_decode, text)
    if not ok or type(d) ~= "table" then return nil end
    local e
    if d.v == 3 and type(d.mons) == "table" then
        e = d.mons[name] or d.mons[d.last or ""]
    elseif d.v == 2 then
        e = d
    end
    if type(e) ~= "table" then return nil end
    for _, k in ipairs({ "width", "height", "x", "y" }) do
        if type(e[k]) ~= "number" then return nil end
    end
    return e
end

hl.on("window.open", guarded("restore", function(w)
    if not w.floating or w.fullscreen ~= 0 then return end
    if has_tag(w, "multi") or has_tag(w, "dialog") or has_tag(w, "policy-never") then return end
    if has_sibling(w) then return end

    local area = work_area(w.monitor)
    local e = saved_entry(w.class, area.name)
    if not e then return end

    local gw, gh, gx, gy = e.width, e.height, e.x, e.y
    local aw, ah = tonumber(e.aw) or 0, tonumber(e.ah) or 0
    if aw == 0 or ah == 0 then aw, ah = infer_area(gw, gh) end
    if aw > 0 and ah > 0 and (aw ~= area.w or ah ~= area.h) then
        gw, gx = reanchor(gw, gx, aw, area.w)
        gh, gy = reanchor(gh, gy, ah, area.h)
    end
    gw, gh = math.min(gw, area.w), math.min(gh, area.h)
    gx = math.max(0, math.min(gx, area.w - gw))
    gy = math.max(0, math.min(gy, area.h - gh))

    local win = "address:" .. w.address
    hl.dispatch(hl.dsp.window.resize({ x = gw, y = gh, window = win }))
    hl.dispatch(hl.dsp.window.move({ x = area.x + gx, y = area.y + gy, window = win }))
    -- At work-area size it wears hypr_chrome's `max` look, as the daemon would
    -- give it. Anything smaller already has the default (`normal`) one.
    if math.abs(gw - area.w) <= 3 and math.abs(gh - area.h) <= 3 then
        hl.dispatch(hl.dsp.window.set_prop({ prop = "border_size", value = "0", window = win }))
        hl.dispatch(hl.dsp.window.set_prop({ prop = "rounding", value = "0", window = win }))
        hl.dispatch(hl.dsp.window.tag({ tag = "+nobar", window = win }))
    end
end))

-- Stacking-first flow: new windows get sized to the work area WITHOUT
-- using the maximize/fullscreen state (Hyprland un-maximizes the previous
-- window on every focus change, which flashes during mod+Tab; plain
-- size+move via the daemon has no state to swap — just z-order. Smooth).
--
-- Sizing is owned by hypr-max-on-open: it watches openwindow events, restores
-- each class's remembered geometry, and maximizes a window only when
-- window-policy.conf lists its class as `always`. Everything else opens at the
-- size it asked for. Read the header of config/hypr/window-policy.conf for why
-- it is a list rather than a heuristic — the short version is that Hyprland
-- exposes nothing that distinguishes a dialog from a main window, so guessing
-- meant password prompts and file choosers opening full-screen.
--
-- For the same reason it only ever sizes a window that is the ONLY ONE of its
-- class: a second window of an app is usually a dialog, and no automatic sizing
-- is better than sizing GIMP's Export As to the whole screen. mod+m sizes the
-- ones it leaves alone.
--
-- Two things can't be done with a static windowrule here, which is why the
-- daemon exists at all:
--   - `size 100% 100%` is accepted by the parser but does nothing in 0.55.4
--     (measured: the window keeps its own size), and even working percentages
--     are relative to the MONITOR, so they'd sit under the 30px eww bar.
--   - absolute pixels can't serve two outputs of different sizes, and rules
--     can't match on which monitor a window opened on.
-- Trade-off for using the daemon: a visible jump on apps that would otherwise
-- have been sized before first paint. A REMEMBERED geometry no longer pays it —
-- the window.open hook above restores that before the window is drawn — but a
-- browser's (`multi`) and a first-ever `always` maximize still do.
-- mod+Shift+m still toggles real fullscreen when you want bar-covering, and
-- mod+Alt+m flips the focused window's class between `always` and `leave`.
