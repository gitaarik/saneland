-- ~/.config/hypr/lua/autostart.lua
--
-- What starts with the session. (The hyprpm plugins are loaded from
-- plugins.lua, next to their configuration.)

local ctx = ...
local bin = ctx.bin

-- ----------------------------------------------------------------------------
-- Autostart
-- ----------------------------------------------------------------------------
-- Lean by design — the eww bar handles the tray/system-status surface (network,
-- bluetooth, volume, battery, clock) so no separate applets are needed. Screen
-- color temp via hyprsunset; idle/lock via hypridle+hyprlock; screenshots via
-- grim+slurp (keybinds in binds.lua).
--
-- `hyprland.start` fires once per session; a `hyprctl reload` re-runs this file
-- but fires `config.reloaded` instead, so nothing here gets started twice.
hl.on("hyprland.start", function()
    hl.exec_cmd("hypridle")
    hl.exec_cmd("awww-daemon")                          -- wallpaper daemon (crossfades; driven by hypr-wallpaper)
    hl.exec_cmd(bin .. "hypr-wallpaper-rotate")         -- rotate the current theme's wallpaper pool on a timer
    -- LC_TIME=en_GB.UTF-8: GtkCalendar reads first-day-of-week from the locale's
    -- first_weekday; en_GB gives Monday-first while keeping English day/month
    -- names. Needs the locale generated: uncomment en_GB.UTF-8 in
    -- /etc/locale.gen and run `sudo locale-gen`.
    -- The bar renders on EVERY monitor, one instance per screen. eww-bars.sh opens
    -- `bar` on each connected output and re-syncs on hot-plug (--watch), and it
    -- owns the LC_TIME above — its first `eww open` auto-starts the daemon (baking
    -- LC_TIME in) if none is running. Still one starter, so no `eww daemon`/`eww
    -- open` race: the two-line form could let `eww open` beat the daemon's socket
    -- bind and spawn a second daemon (→ duplicate bars).
    -- stderr is kept: when the bars go missing, this log is the only witness.
    hl.exec_cmd('~/.config/eww/scripts/eww-bars.sh --watch 2>>"${XDG_RUNTIME_DIR:-/tmp}/eww-bars.log"')
    -- swaync is deliberately NOT started here. The packaged swaync.service is
    -- D-Bus-activated on org.freedesktop.Notifications, so an autostart line makes
    -- two starters race for one daemon. swaync claims its single-instance name
    -- (org.erikreider.swaync) about 5s BEFORE it claims org.freedesktop.Notifications
    -- — measured 12.9s vs 18.1s, and far wider during a loaded session start. A
    -- notification arriving in that gap finds the name unowned and activates the
    -- unit; that second copy then finds the instance lock taken, exits 1, and
    -- Restart=on-failure retries it forever. Each attempt is slower than the
    -- 5-starts-per-10s limiter needs to trip, so systemd never gives up: seen once
    -- as 115 restarts in ten minutes, a full core spent on GTK4 startups. So there
    -- is exactly one starter, and it is systemd:
    --     systemctl --user enable swaync.service
    hl.exec_cmd(bin .. "hypr-battery-monitor")          -- notify (swaync) on low battery (20% / 10%)
    hl.exec_cmd("hyprsunset -t 4500")
    hl.exec_cmd(bin .. "hypr-raise-focused")            -- raise focused window to top of floating z-order
    hl.exec_cmd(bin .. "hypr-max-on-open")              -- resize new non-dialog windows to work area
    hl.exec_cmd(bin .. "hypr-window-order")             -- track window creation order (for mod+Tab cycle)
    hl.exec_cmd(bin .. "hypr-alttab-daemon")            -- MRU window stack for ALT+Tab
    hl.exec_cmd(bin .. "hypr-keep-screen-focus")        -- stay on a screen whose last window just closed
    hl.exec_cmd(bin .. "hypr-notify-focus")             -- clicking a notification focuses its app's window
    hl.exec_cmd(bin .. "hypr-workspace-blocks --watch") -- pin each screen's block of 12 workspaces to it, by rank (survives a cable moving to another port)
    hl.exec_cmd(bin .. "hypr-adopt-orphans --watch")    -- unplug a screen -> its windows merge into the same tag on the one that's left
    -- a monitor switched off at its power button is dropped like an unplugged one
    -- (asks each monitor over DDC/CI; needs udev/60-saneland-ddc.rules, exits quietly without)
    hl.exec_cmd(bin .. 'hypr-screen-power 2>>"${XDG_RUNTIME_DIR:-/tmp}/hypr-screen-power.log"')
end)
-- Add your own autostarts (tray apps, etc.) in ~/.config/hypr/local.lua
-- rather than here, so this base config stays generic. Example:
--   hl.on("hyprland.start", function() hl.exec_cmd("syncthingtray-qt6 --wait") end)
