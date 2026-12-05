-- ~/.config/hypr/hyprland.lua
--
-- Main Hyprland config: monitors, autostart, input, gaps, keybinds, window rules.
-- Companion files: hypridle.conf (idle/lock policy), hyprlock.conf (lock screen).
--
-- Lua since Hyprland 0.57, which removed the hyprlang `.conf` format outright
-- (hypridle and hyprlock still read hyprlang — only the compositor moved). The
-- same goes for scripts: `hyprctl dispatch` now evaluates a Lua dispatcher
-- (`hyprctl dispatch 'hl.dsp.focus({ monitor = "+1" })'`), and `hyprctl
-- keyword` is gone in favour of `hyprctl eval 'hl.config({ ... })'`.

--
-- This file is the entry point: it sets up what the modules share, then runs
-- them in order from lua/ —
--
--     settings.lua      environment, input, appearance, animations
--     autostart.lua     what starts with the session
--     rules.lua         static window rules
--     new-windows.lua   maximize-suppression and remembered geometry, applied
--                       while a window maps
--     (local.lua)       your per-machine overrides
--     lid.lua           lid closed + external screen = laptop panel off
--     screen-power.lua  external monitor switched off = no longer a screen
--     binds.lua         keybinds, mouse binds, gestures
--     plugins.lua       hyprbars and hyprexpo
--
-- The order is load-bearing in two places: local.lua has to run after the
-- defaults it overrides and before the binds that read them, and lid.lua has
-- to run after local.lua has declared the laptop panel's monitor rule.

local home = os.getenv("HOME")
local hypr = home .. "/.config/hypr/"

-- Where the modules are when ~/.config/hypr doesn't have them: next to the
-- real hyprland.lua. install.sh links this directory file by file when you keep
-- a local/hypr overlay, so a module added upstream is missing from it until
-- install.sh is run again — and a config that loads without binds.lua is a
-- session you can't open a terminal in. A file in ~/.config/hypr still wins, so
-- an overlay can replace a module.
local repo_hypr
do
    local ok, p = pcall(io.popen, 'readlink -f "' .. hypr .. 'hyprland.lua"')
    if ok and p then
        local real = p:read("l")
        p:close()
        repo_hypr = real and real:match("^(.*/)[^/]*$")
    end
end

-- source(NAME, ...) — run ~/.config/hypr/NAME if it exists, passing it the
-- extra arguments. A missing file is fine (local.lua is optional); a file that
-- exists but fails is an error, not something to skip quietly — but it is
-- raised at the END of this file (see the bottom), not here. Raising here
-- would stop the config at that line, and a typo in local.lua would cost you
-- every keybind below it, mod+Return included.
-- loadfile rather than require: require caches, so a `hyprctl reload` after
-- `theme` flips border-colors.lua would keep the old palette.
local source_errors = {}
local function readable(path)
    local f = io.open(path, "r")
    if f then f:close() end
    return f ~= nil
end
local function run(path, ...)
    local chunk, err = loadfile(path)
    local ok = chunk ~= nil
    if ok then ok, err = pcall(chunk, ...) end
    if not ok then source_errors[#source_errors + 1] = tostring(err) end
end
local function source(name, ...)
    if readable(hypr .. name) then run(hypr .. name, ...) end
end

-- What every module gets as its argument.
local ctx = {
    home   = home,
    hypr   = hypr,
    bin    = "~/.local/bin/",
    source = source,
}

-- module(NAME) — run lua/NAME.lua with ctx. Unlike source(), a module that
-- can't be found is an error: the config is not whole without it.
local function module(name)
    local rel = "lua/" .. name .. ".lua"
    for _, dir in ipairs({ hypr, repo_hypr }) do
        if readable(dir .. rel) then return run(dir .. rel, ctx) end
    end
    source_errors[#source_errors + 1] = "hyprland.lua: " .. rel .. " not found — re-run install.sh"
end

-- ----------------------------------------------------------------------------
-- Monitors
-- ----------------------------------------------------------------------------
-- Format: hl.monitor({ output = NAME, mode = "RESOLUTION@REFRESH", position = "XxY", scale = S })
-- Use `hyprctl monitors` to discover names/modes.
--
-- The wildcard below is a safe default for any output (auto-detect mode and
-- position, no scaling). Put YOUR specific monitors — resolution, refresh,
-- fractional scale, arrangement — in ~/.config/hypr/local.lua (loaded below,
-- after the defaults). Rules there override this wildcard, so this base
-- config stays generic across machines.
--
-- `preferred` means the output's EDID-preferred mode, which is NOT always its
-- best one: 4K TVs commonly prefer 3840x2160@30 while happily driving @60. The
-- symptom is a laggy cursor rather than an error, so pin the mode explicitly in
-- local.lua for any output you actually care about (see local.lua.example).
--
-- Every rule is also remembered in ctx.monitor_rules, so the lid handling
-- (lua/lid.lua) can switch the laptop panel back on with ITS rule from local.lua. A
-- runtime hl.monitor() replaces the output's rule outright, and a rule without
-- `disabled = false` leaves a disabled screen off — so turning the panel back
-- on means re-issuing its full rule, which only the config ever knew.
-- lid_sync's own runtime rules go through ctx.set_monitor, past the recording, so
-- the panel's disable never becomes the rule it is restored from.
--
-- While the lid is SHUT, a rule for the laptop panel is remembered but not
-- applied (ctx.held_rules), and lua/lid.lua decides what becomes of it. Applying
-- it and letting lid.lua take it back a moment later is what every config load
-- used to do — and hypr-plugins-load reloads the config twice during startup.
-- Docked with the lid shut that switched the panel on and off again twice, and
-- an output vanishing kills any Wayland client that is mid-handshake with it:
-- logging in that way lost the eww daemon, hyprsunset, Xwayland and the GTK
-- portal. A rule that is never applied has nothing to take back.
local function lid_shut()
    for _, dev in ipairs({ "LID0", "LID", "LID1" }) do
        local f = io.open("/proc/acpi/button/lid/" .. dev .. "/state", "r")
        if f then
            local state = f:read("a") or ""
            f:close()
            return state:match("closed") ~= nil
        end
    end
    return false
end
local function is_panel(output)
    return output:match("^eDP") or output:match("^LVDS") or output:match("^DSI")
end
ctx.monitor_rules = {}
ctx.held_rules = {}
ctx.is_panel = is_panel
ctx.set_monitor = hl.monitor
hl.monitor = function(spec)
    ctx.monitor_rules[#ctx.monitor_rules + 1] = spec
    if is_panel(spec.output or "") and lid_shut() then
        ctx.held_rules[#ctx.held_rules + 1] = spec
        return
    end
    return ctx.set_monitor(spec)
end
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })

-- ----------------------------------------------------------------------------
-- Workspaces
-- ----------------------------------------------------------------------------
-- Each screen owns a block of 12 workspaces — local tags 1..12 — pinned to it
-- at runtime by bin/hypr-workspace-blocks, by monitor rank rather than by
-- connector name; nothing here declares a workspace. ctx.tag_keys[n] is the key
-- for local tag n: 1-4 on the number row, 5-8 on qwer, 9-12 on asdf. The count
-- has to match HYPR_WS_PER_MON in bin/hypr-lib.sh.
ctx.tag_keys = { "1", "2", "3", "4", "q", "w", "e", "r", "a", "s", "d", "f" }

module("settings")
module("autostart")
module("rules")
module("new-windows")

-- ----------------------------------------------------------------------------
-- Variables
-- ----------------------------------------------------------------------------
ctx.v = {
    mod      = "SUPER",
    term     = "kitty",
    browser  = "firefox", -- your browser of choice
    launcher = "rofi -show drun",
    lock     = "hyprlock",
    shotdir  = "~/Pictures/Screenshots",
}

-- Per-machine overrides — monitors, v.term/v.browser, extra autostarts, etc.
-- Loaded HERE: after the defaults above (so your values win) and before
-- lua/binds.lua (so the keybinds see your values). It gets the table above as its
-- argument and changes it in place. Git-ignored and created from
-- local.lua.example by install.sh; a missing file is harmless. Keep
-- personal/machine-specific settings there, not here.
source("local.lua", ctx.v)

module("lid")
module("screen-power")
module("binds")
module("plugins")

-- Errors from the files source() loaded, raised now that everything else is
-- in place, so they still reach the config-error banner.
if #source_errors > 0 then
    error(table.concat(source_errors, "\n"), 0)
end
