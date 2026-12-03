-- ~/.config/hypr/lua/settings.lua
--
-- Compositor settings: environment, input, appearance, animations and the
-- bind/layout options. Loaded first by hyprland.lua.

local ctx = ...

-- ----------------------------------------------------------------------------
-- Environment
-- ----------------------------------------------------------------------------
-- Qt's portal platform theme reads the dark/light preference that `theme` sets
-- (org.freedesktop.appearance color-scheme). Without a platform theme Qt reports
-- "no preference", and KDE apps on their "Default" color scheme (Dolphin, …)
-- then always pick Breeze Light. Reaches apps launched after a `hyprctl reload`.
hl.env("QT_QPA_PLATFORMTHEME", "xdgdesktopportal")

-- ----------------------------------------------------------------------------
-- Input
-- ----------------------------------------------------------------------------
hl.config({
    cursor = {
        no_warps = true, -- don't warp the mouse on focus changes (e.g. taskbar clicks)
    },

    input = {
        kb_layout    = "us",
        kb_variant   = "altgr-intl",  -- AltGr dead keys: AltGr+' then e → é, etc.
        kb_options   = "ctrl:nocaps", -- Caps Lock acts as Ctrl
        follow_mouse = 2,             -- click-to-focus for keyboard; pointer/scroll follow
                                      -- the cursor, so you can scroll a hovered window
                                      -- without focusing it (cursor focus detached)
        touchpad = {
            natural_scroll       = true,
            tap_to_click         = true,
            disable_while_typing = true,
            scroll_factor        = 0.5, -- slow touchpad scrolling (default 1.0)
        },
    },

    misc = {
        -- New windows open on the FOCUSED MONITOR, and by default Hyprland hands
        -- that to whichever screen the mouse is over. With no_warps + follow_mouse
        -- = 2 the cursor never follows the keyboard, so the focused monitor sat on
        -- whichever screen the mouse was parked on: move focus to the second screen
        -- with mod+h/j/k/l or Alt+Tab and mod+Return still opened the terminal back
        -- on the first one. Worse, Hyprland re-derives it from the cursor after
        -- every dispatch, so focusing a monitor or window couldn't hold it there.
        --
        -- Off, the focused monitor follows the focused WINDOW: focusing a window —
        -- by key OR by click — moves it, merely hovering a screen does not. That's
        -- the same split follow_mouse = 2 already draws for keyboard focus.
        --
        -- Pointer-driven bar actions must then name their own screen rather than
        -- ask which monitor is focused; eww/scripts/hypr-scroll.sh reads the
        -- cursor's monitor for exactly this reason.
        mouse_move_focuses_monitor = false,

        -- Let an app that asks to be focused actually get focus: an
        -- xdg-activation request carrying a valid token, or _NET_ACTIVE_WINDOW
        -- under XWayland. With this off — Hyprland's default — the request
        -- only marks the window urgent (CWindow::activate). It's what brings
        -- Firefox up when another app opens a link in it.
        --
        -- Clicking a NOTIFICATION needs more than this: swaync's tokens carry
        -- no input serial, so Hyprland never grants them focus whatever this
        -- says. bin/hypr-notify-focus covers that case (see its header).
        --
        -- The cost is that an app can pull focus to itself whenever it asks.
        -- If one abuses that, opt it out with a rule instead of turning this
        -- off: hl.window_rule({ match = { class = "..." }, focus_on_activate = false }).
        focus_on_activate = true,
    },
})

-- ----------------------------------------------------------------------------
-- General appearance
-- ----------------------------------------------------------------------------
hl.config({
    general = {
        gaps_in     = 0,
        gaps_out    = 0,
        border_size = 2,
        -- col.active_border / col.inactive_border are theme-aware: they live in
        -- border-colors.lua, a symlink the `theme` script flips between
        -- border-colors-{dark,light}.lua alongside eww/gtk/etc. Loaded below,
        -- after this block, so the theme palette is the sole definition.
        layout = "master", -- closest in feel to awful fair

        -- Border-drag resize (no modifier needed — just grab a window border).
        -- NOTE: this is still corner-only, like every resize in Hyprland. The drag
        -- picks one of four corners from the cursor's quadrant relative to the
        -- window centre (src/layout/supplementary/DragController.cpp, dragBegin) —
        -- single-edge resize does not exist (issue #6152 closed not_planned, PR
        -- #6571 closed unmerged, confirmed on main as of 0.55.4). The hover cursor
        -- may show an edge arrow near an edge midpoint, but the actual drag still
        -- resizes a corner. extend_border_grab_area widens the otherwise 2px-thin
        -- grab zone so the border is easy to hit.
        resize_on_border        = true,
        extend_border_grab_area = 8,
    },
})

-- Theme-aware border palette (active/inactive colors). Symlink flipped by the
-- `theme` script; see border-colors-{dark,light}.lua.
ctx.source("border-colors.lua")

hl.config({
    decoration = {
        rounding = 0,
        blur = {
            enabled = true,
            size    = 4,
            passes  = 1,
        },
        shadow = {
            enabled = false,
        },
    },
})

-- Workspace slide stays — that's the only animation we like. Vertical,
-- because that is the axis workspaces actually live on here: mod+j/k walks
-- DOWN a screen's block of 12 while mod+h/l steps ACROSS to the next screen
-- (see the focus binds in binds.lua). A horizontal slide contradicts the keys — you
-- press "down" and the screen moves sideways — and it spends the one
-- direction that already means "another monitor" on something else.
hl.animation({ leaf = "workspaces", enabled = true, speed = 2, bezier = "default", style = "slidevert" })

-- Everything else off. Under the stacking-first config, every animation
-- on focus change is just visual noise (the resize / fade transitions
-- produce the "flash" between the previous and next maximized window).
for _, leaf in ipairs({ "windows", "fadeIn", "fadeOut", "fade", "border", "borderangle" }) do
    hl.animation({ leaf = leaf, enabled = false })
end

-- Layer surfaces (eww bar + popups) too. Without this they inherit the
-- default `layers` animation, which popped in/out the eww "All apps"
-- pop-out as it resized (it toggles its panel with :visible, growing the
-- surface from nothing to full). 0.55's per-layer disable syntax
-- (noanim / animation none via layerrule) wouldn't take, so kill it
-- globally — consistent with everything else here being off anyway.
hl.animation({ leaf = "layers", enabled = false })

-- The magnifier is the one exception, and it is not decoration: super+scroll
-- only ever names a target factor, and setting cursor.zoom_factor assigns
-- that to an ANIMATED variable inside the compositor (each monitor's
-- m_cursorZoom, via the REFRESH_CURSOR_ZOOMS prop refresh). So this line is
-- the whole difference between the screen jumping between zoom levels and
-- gliding between them — hypr-zoom does not and cannot interpolate anything
-- itself.
--
-- Unset, the node inherits `global`, which nothing here gives a speed:
-- `hyprctl animations` reports zoomFactor at speed 0, i.e. instant.
--
-- 2 = 200ms, deliberately short. Every scroll event re-aims the goal
-- mid-flight, so the value chases the wheel; a long curve keeps travelling
-- after you stop scrolling, which reads as lag rather than as smoothness.
hl.animation({ leaf = "zoomFactor", enabled = true, speed = 2, bezier = "default" })

hl.config({
    binds = {
        -- Hyprland default is false (fullscreen = locked focus, guard rail against
        -- accidentally popping out of a video). Tiled workflow prefers seamless
        -- cycling: focus moves AND new window inherits fullscreen state.
        movefocus_cycles_fullscreen = true,

        -- Rate-limit for scroll-wheel keybinds, default 300ms. It must be 0 here,
        -- and that is not a preference — it is what stops super+scroll from also
        -- scrolling the window under the cursor.
        --
        -- The suppression is not a drop. CKeybindManager::onAxisEvent returns
        -- `true` while the timer is unexpired, and its caller reads that return as
        -- "pass this event on", so every scroll event inside the 300ms window is
        -- handed to the surface under the cursor instead of to the bind. The bind
        -- only consumes an event it actually handles. So with the default you get
        -- one zoom step per 300ms and ALL the remaining events land in the window —
        -- exactly the symptom of the document scrolling while the screen zooms.
        --
        -- At 0 every event reaches the bind, and every event is consumed. The cost
        -- is that a high-resolution wheel fires the bind ~8-15 times per physical
        -- notch, which hypr-zoom is built for (small per-event step, coalesced
        -- writes — see the script).
        --
        -- Safe to set globally because the zoom binds are the only scroll binds
        -- here. The bar's scroll-to-switch-workspaces is an eww :onscroll handler
        -- on a layer surface, not a keybind, so it never went through this timer
        -- and keeps its own debounce in eww/scripts/hypr-scroll.sh.
        scroll_event_delay = 0,
    },

    master = {
        new_status = "slave",
        mfact      = 0.55,
    },
})

-- ----------------------------------------------------------------------------
-- Debug
-- ----------------------------------------------------------------------------
-- Logs to ~/.local/share/hyprland/hyprland.log (and /tmp/hypr/<instance>/...).
-- Tail after a stuck session to find why input didn't bind.
hl.config({
    debug = {
        disable_logs = false,
    },
})
