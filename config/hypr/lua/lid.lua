-- ~/.config/hypr/lua/lid.lua
--
-- Closing the laptop lid with another screen attached turns the panel off.
-- Loaded AFTER local.lua, so ctx.monitor_rules already holds the panel's own
-- rule when lid_sync() first runs.

local ctx = ...
local monitor_rules, set_monitor = ctx.monitor_rules, ctx.set_monitor

-- ----------------------------------------------------------------------------
-- Laptop lid
-- ----------------------------------------------------------------------------
-- Lid closed with another screen attached: switch the laptop panel off and keep
-- working on the other screen(s). Lid closed with nothing else attached: leave
-- it to logind, which suspends.
--
-- Not suspending is logind's half and needs no setup: HandleLidSwitchDocked
-- defaults to `ignore`, and logind counts any connected external display as
-- docked (`busctl get-property org.freedesktop.login1 /org/freedesktop/login1
-- org.freedesktop.login1.Manager Docked`). What logind doesn't do is turn the
-- panel off, and with Hyprland the closed panel stays a live screen: its own
-- workspaces, windows opening on it, the cursor wandering onto it. This is that
-- half. The rest of the desktop already copes with eDP-1 going away (see
-- hypr-adopt-orphans and eww-bars.sh).
--
-- lid_sync() works from the state as it is rather than from the event that
-- woke it, so it runs from every place that state can change: the lid itself,
-- a screen plugged or unplugged (unplug the last external with the lid shut and
-- the panel comes back, then logind suspends since nothing is docked), and
-- every config load (a `hyprctl reload` re-applies local.lua's panel rule,
-- which would switch it back on behind the shut lid). It is idempotent, so the
-- monitor.removed/added its own disable/enable fires is a no-op.
local function internal(name)
    return name:match("^eDP") or name:match("^LVDS") or name:match("^DSI")
end

local function lid_closed_now()
    for _, dev in ipairs({ "LID0", "LID", "LID1" }) do
        local f = io.open("/proc/acpi/button/lid/" .. dev .. "/state", "r")
        if f then
            local s = f:read("a") or ""
            f:close()
            return s:match("closed") ~= nil
        end
    end
    return false -- no ACPI lid: a desktop, never a closed lid
end

-- The rule the config gave this monitor (later rules win, as in Hyprland),
-- falling back to the wildcard; output pinned to the panel's own name.
local function rule_for(m)
    local found
    for _, r in ipairs(monitor_rules) do
        local o = r.output or ""
        local desc = o:match("^desc:(.*)$")
        if o == m.name or (desc and (m.description or ""):sub(1, #desc) == desc)
            or (o == "" and not found) then
            found = r
        end
    end
    local spec = {}
    for k, val in pairs(found or { mode = "preferred", position = "auto", scale = 1 }) do spec[k] = val end
    spec.output = m.name
    spec.disabled = false
    return spec
end

local function lid_sync(closed)
    if closed == nil then closed = lid_closed_now() end
    local panels, externals = {}, 0
    for _, m in ipairs(hl.get_monitors({ all = true })) do
        if internal(m.name) then
            panels[#panels + 1] = m
        elseif m.enabled then
            externals = externals + 1
        end
    end
    local want_off = closed and externals > 0
    for _, m in ipairs(panels) do
        if want_off and m.enabled then
            set_monitor({ output = m.name, disabled = true })
        elseif not want_off and not m.enabled then
            set_monitor(rule_for(m))
        end
    end
end

-- locked: the lid works the same on the lock screen.
hl.bind("switch:on:Lid Switch",  function() lid_sync(true) end,  { locked = true })
hl.bind("switch:off:Lid Switch", function() lid_sync(false) end, { locked = true })
hl.on("monitor.added",   function() lid_sync() end)
hl.on("monitor.removed", function() lid_sync() end)
hl.on("hyprland.start",  function() lid_sync() end)
lid_sync()
