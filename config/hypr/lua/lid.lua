-- ~/.config/hypr/lua/lid.lua
--
-- Closing the laptop lid with another screen attached turns the panel off.
-- Loaded AFTER local.lua, so ctx.monitor_rules already holds the panel's own
-- rule when lid_sync() first runs.
--
-- The login screen runs this same file: greeter/install.sh copies it to
-- /etc/greetd/lid.lua and greeter/hyprland.lua loads it with its own ctx. So it
-- may only use ctx.monitor_rules and ctx.set_monitor, nothing session-specific.

local ctx = ...
local monitor_rules, set_monitor = ctx.monitor_rules, ctx.set_monitor

-- ----------------------------------------------------------------------------
-- Laptop lid
-- ----------------------------------------------------------------------------
-- Lid closed with another screen attached: switch the laptop panel off and keep
-- working on the other screen(s). Lid closed with nothing else attached: leave
-- it to logind, which suspends.
--
-- Not suspending is logind's half and needs no setup while this compositor is
-- up: HandleLidSwitchDocked defaults to `ignore`, and logind counts an external
-- display that is connected and enabled as docked (`busctl get-property
-- org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager
-- Docked`). "Enabled" stops being true for a second or two at logout and login,
-- between one compositor and the next, and logind suspends right there;
-- greeter/lid-guard.sh covers that. What logind doesn't do is turn the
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
    local disabled_by_config = spec.disabled == true
    spec.disabled = false
    return spec, disabled_by_config
end
-- Borrowed by screen-power.lua, which switches externals back on the same way.
ctx.rule_for = rule_for

-- Connectors the KERNEL reports as connected, by name, split the same way.
--
-- Asked alongside Hyprland because Hyprland learns about screens late. Logging
-- in with the lid shut on a dock, the dock's outputs turned up about five
-- seconds into the session; until then lid_sync saw a shut lid and no other
-- screen, left the panel on, and switched it off only once they arrived —
-- under the feet of everything the autostart had just launched. A Wayland
-- client that is mid-handshake when an output vanishes is killed for it
-- ("global wl_output is unavailable"), and that took out the eww daemon,
-- hyprsunset and the GTK portal in one go: a session with no bars.
--
-- The kernel knows from the first moment, so a shut lid with something
-- attached can be acted on at config load, before the panel is ever shown to a
-- client. It also names a panel Hyprland hasn't created yet.
local function attached()
    local panels, externals = {}, 0
    local p = io.popen and
        io.popen('grep -l "^connected" /sys/class/drm/card*-*/status 2>/dev/null')
    if p then
        for line in p:lines() do
            local name = line:match("/card%d+%-([^/]+)/status$")
            if name and internal(name) then
                panels[name] = true
            elseif name and not name:match("^Writeback") and not name:match("^Virtual") then
                externals = externals + 1
            end
        end
        p:close()
    end
    return panels, externals
end

-- `loading` is the call made while the config is being read. A (re)load starts
-- from no monitor rules at all, so the panel's "disabled" from last time is
-- gone and the wildcard rule would switch it back on the moment the load
-- finishes. The panel still READS as off at that point, so the rule has to be
-- re-issued regardless of what it reads as.
local function lid_sync(closed, loading)
    if closed == nil then closed = lid_closed_now() end
    local panels, externals = {}, 0
    for _, m in ipairs(hl.get_monitors({ all = true })) do
        if internal(m.name) then
            panels[#panels + 1] = m
        elseif m.enabled then
            externals = externals + 1
        end
    end
    -- Only a shut lid needs the kernel's view: it can add a reason to keep the
    -- panel off, never one to switch it on, and behind a shut lid a panel that
    -- is off by mistake costs nothing.
    local sys_panels, sys_externals = {}, 0
    if closed then sys_panels, sys_externals = attached() end

    local want_off = closed and (externals > 0 or sys_externals > 0)

    -- Panel rules the config held back because the lid was shut when it loaded
    -- (see hl.monitor in hyprland.lua). Staying on after all — nothing else is
    -- attached — means they are due now; going off, they are simply dropped, and
    -- rule_for() finds them in monitor_rules when the panel comes back.
    local held = ctx.held_rules or {}
    ctx.held_rules = {}
    if not want_off then
        for _, spec in ipairs(held) do set_monitor(spec) end
    end
    for _, m in ipairs(panels) do
        sys_panels[m.name] = nil
        if want_off and (m.enabled or loading) then
            set_monitor({ output = m.name, disabled = true })
        elseif not want_off and not m.enabled then
            set_monitor(rule_for(m))
        end
    end
    -- Panels Hyprland doesn't have yet (startup): the rule is in place before
    -- the output exists, so it comes up disabled.
    if want_off then
        for name in pairs(sys_panels) do
            set_monitor({ output = name, disabled = true })
        end
    end
end

-- locked: the lid works the same on the lock screen.
hl.bind("switch:on:Lid Switch",  function() lid_sync(true) end,  { locked = true })
hl.bind("switch:off:Lid Switch", function() lid_sync(false) end, { locked = true })
hl.on("monitor.added",   function() lid_sync() end)
hl.on("monitor.removed", function() lid_sync() end)
hl.on("hyprland.start",  function() lid_sync() end)
lid_sync(nil, true)
