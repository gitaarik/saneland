-- ~/.config/hypr/lua/binds.lua
--
-- Every keybind, mouse bind and touchpad gesture. Loaded after local.lua, so
-- the binds see your ctx.v (mod, term, browser, …).

local ctx = ...
local v, bin, TAG_KEYS = ctx.v, ctx.bin, ctx.tag_keys
local mod = v.mod

-- bind(KEYS, DISPATCHER, OPTS) with KEYS written the way the old config did:
-- modifiers space-separated, then the key — "SUPER SHIFT, Return". Saves
-- spelling `mod .. " + SHIFT + Return"` on 120 lines.
local function bind(keys, dispatcher, opts)
    local mods, key = keys:match("^%s*(.-)%s*,%s*(.-)%s*$")
    local combo = {}
    for m in mods:gmatch("%S+") do combo[#combo + 1] = m end
    combo[#combo + 1] = key
    return hl.bind(table.concat(combo, " + "), dispatcher, opts)
end

local function exec(cmd) return hl.dsp.exec_cmd(cmd) end

-- ----------------------------------------------------------------------------
-- Keybinds
-- ----------------------------------------------------------------------------
-- Translated from rc.lua key_binding_funcs. Intentionally partial — covers the
-- daily-driver set; rare binds (menu, snapshot/restore floating) come later.

-- Bar popup dismissal. Registered ONCE, here, and never touched again.
--
-- The eww popups are `:focusable false` layer-shell surfaces, so the compositor
-- will not dismiss them on focus-out the way it would a normal menu — that has to
-- be rebuilt from the outside, and these two binds are it.
--
-- They used to be armed when a popup opened and unbound when it closed, which
-- meant keeping global compositor state in sync with per-window state from
-- several short-lived scripts that ONE click starts at once (Hyprland fires the
-- bind while eww fires the widget's onclick, in no defined order). Every
-- stuck-popup bug in this system came out of that: stale binds, duplicate binds,
-- a teardown wiping a fresh arm, a ~700ms window where nothing was bound at all,
-- and menus left on screen that nothing would close. Binding once removes the
-- shared state and the whole class with it.
--
-- The cost is that both handlers now run on every left click and every Escape.
-- The click handler starts with a marker-file test that exits in about a
-- millisecond when no popup is open (see popup-lib.sh); non_consuming, so the
-- click still reaches what is under the cursor.
--
-- Escape is different: it must be SWALLOWED when it closes a popup — otherwise
-- the browser underneath also gets it and stops a load, leaves fullscreen,
-- closes its own dialog. So Escape is a Lua function that decides at press time
-- and returns pass_event = true when there is nothing to close. The check reads
-- the compositor's own layer list, not the marker file, because the marker may
-- say "maybe" when nothing is open and that would eat a real Escape. Every eww
-- popup is `:stacking "overlay"` and the bars are "fg", so an eww
-- (gtk-layer-shell) surface on the overlay layer means a popup is on screen.
-- auto_consuming: if this function ever errors, the key still goes through.
local OVERLAY_LAYER = 3
local function eww_popup_open()
    for _, l in ipairs(hl.get_layers()) do
        if l.namespace == "gtk-layer-shell" and l.layer == OVERLAY_LAYER and l.mapped then
            return true
        end
    end
    return false
end

bind(", mouse:272", exec("~/.config/eww/scripts/popup-dismiss-if-outside.sh"), { release = true, non_consuming = true })
bind(", ESCAPE", function()
    if not eww_popup_open() then return { pass_event = true } end
    hl.dispatch(exec("~/.config/eww/scripts/popup-dismiss.sh --if-open"))
    return {}
end, { auto_consuming = true })

-- Apps
bind(mod .. ", Return",       exec(v.term))
bind(mod .. " SHIFT, Return", exec(v.browser))
bind(mod .. ", Space",        exec(v.launcher))

-- Focus. Directional, and whatever is beyond this window counts as one more
-- step in the same direction: mod+h from the leftmost window on the laptop
-- lands on the external, mod+j from the lowest window drops to the next
-- workspace on this screen. Monitors across, workspaces down — screens sit
-- side by side, and each one's block of 12 workspaces is the vertical axis, so
-- mod+h/j/k/l is one grid rather than four unrelated keys. No separate
-- workspace bind. hypr-focus-dir decides which step applies;
-- see the script for why the built-in directional focus can't (it treats
-- stacked maximized windows as neighbours, and can't reach a screen whose
-- workspace is empty).
bind(mod .. ", h", exec(bin .. "hypr-focus-dir l"))
bind(mod .. ", l", exec(bin .. "hypr-focus-dir r"))
bind(mod .. ", j", exec(bin .. "hypr-focus-dir d"))
bind(mod .. ", k", exec(bin .. "hypr-focus-dir u"))
-- The one shortcut through that grid: jump straight to the next screen,
-- landing on whatever was last focused there. mod+h/l only gets there after
-- walking past every window on this screen in that direction, and needs you to
-- know which way the other screen is. Sits above mod+Tab on purpose. Inert on a
-- single screen.
bind(mod .. ", grave", hl.dsp.focus({ monitor = "+1" }))
-- The mouse twin of mod+grave: a left click on another screen's empty desktop
-- or on its bar moves keyboard focus there, so the next mod+1 switches THAT
-- screen's workspace. Clicking a window already did this (focusing a window
-- moves the focused monitor, see mouse_move_focuses_monitor); the desktop and
-- the bar are not windows, so with follow_mouse = 2 nothing took focus.
--
-- The press alone gets halfway: Hyprland marks the clicked screen as the
-- focused monitor, but keyboard focus stays on the window over on the other
-- screen, and hypr-workspace (like every key bind) follows that window. So
-- whenever the focused window is not on the clicked screen, focus is bounced
-- through the window's screen and back: focusing the clicked screen directly
-- would hit focusmonitor's already-focused early return (see hypr-focus-dir),
-- and the round trip is what lands on that screen with its last-used window,
-- or with no window at all when it is empty.
--
-- On RELEASE, after the press has done its own focusing: a click on a window
-- over there has by then focused it, and so has a window dragged across, so
-- both fall out at the first guard. non_consuming, so the click still reaches
-- the bar and the desktop, and it shares the button with the popup-dismiss
-- bind above.
bind(", mouse:272", function()
    local target = hl.get_monitor_at_cursor()
    if not target then return end
    local win = hl.get_active_window()
    local from = win and win.monitor
    if from then
        if from.name == target.name then return end
        hl.dispatch(hl.dsp.focus({ monitor = from.name }))
    else
        local active = hl.get_active_monitor()
        if active and active.name == target.name then return end
    end
    hl.dispatch(hl.dsp.focus({ monitor = target.name }))
end, { release = true, non_consuming = true })
bind(mod .. ", Tab",       exec(bin .. "hypr-cycle-maximize"))      -- cycle next, re-apply maximize
bind(mod .. " SHIFT, Tab", exec(bin .. "hypr-cycle-maximize prev"))
-- Snap active window to a half of the work area (Mod+Ctrl+h/j/k/l).
bind(mod .. " CTRL, h", exec(bin .. "hypr-snap-window left"))
bind(mod .. " CTRL, l", exec(bin .. "hypr-snap-window right"))
bind(mod .. " CTRL, k", exec(bin .. "hypr-snap-window top"))
bind(mod .. " CTRL, j", exec(bin .. "hypr-snap-window bottom"))

-- Reorder the focused window left/right in the taskbar / cycle order
-- (manipulates ~/.cache/hypr-window-order, which eww reads).
bind(mod .. " SHIFT, h", exec(bin .. "hypr-reorder-window left"))
bind(mod .. " SHIFT, l", exec(bin .. "hypr-reorder-window right"))

-- Throw the focused window across the same grid mod+h/j/k/l navigates:
-- sideways to another screen, up/down to another workspace on this screen.
--
-- h/l is the built-in dispatcher — a `monitor = "l"` target is the monitor
-- that way, so it's a no-op with nothing there (inert on a single screen). A
-- window that was filling the screen it left is re-maximized on the one it
-- arrives at (the movewindow handler in hypr-max-on-open), so it doesn't turn
-- up wearing the other screen's dimensions.
--
-- k/j used `mon:u`/`mon:d`, which never fired on screens side by side. They
-- step the window through this screen's block of 12 instead, skipping empty
-- tags exactly as mod+k/j does — except at the end of the column, where a MOVE
-- may open the next tag (the window itself is what populates it) while a switch
-- stops. Focus stays put, matching mod+shift+<tag>.
bind(mod .. " CTRL SHIFT, h", hl.dsp.window.move({ monitor = "l" }))
bind(mod .. " CTRL SHIFT, l", hl.dsp.window.move({ monitor = "r" }))
bind(mod .. " CTRL SHIFT, k", exec(bin .. "hypr-workspace move-dir u"))
bind(mod .. " CTRL SHIFT, j", exec(bin .. "hypr-workspace move-dir d"))
-- Direction-free twin of mod+ctrl+shift+h/l, paired with mod+grave: throw the
-- window to the next screen. Same re-maximize on arrival.
bind(mod .. " SHIFT, grave", hl.dsp.window.move({ monitor = "+1" }))

-- Docked: toggle EVERY window between the external (the last screen) and the
-- laptop, each to the same tag it had, carrying the current tag and focus over
-- with them — first press makes the external the main screen, second press
-- brings it all back. Inert on a single screen. Undocking needs no key:
-- hypr-adopt-orphans merges them back into the laptop's tags.
bind(mod .. ", g", exec(bin .. "hypr-gather-windows"))

-- Window state
-- mod+M toggles maximize: first press fills work area, second press restores
-- to whatever the window's size+position was right before the first press.
-- Per-window memory in /tmp/hypr-window-prev-size.$UID, shared with an app's own
-- titlebar double-click (hypr-max-on-open), so either can undo the other.
bind(mod .. ", m", exec(bin .. "hypr-toggle-maximize"))
-- mod+SHIFT+M is real fullscreen (bar-hiding). This DOES use fullscreen state
-- and triggers the one-per-workspace rule, which is correct for video etc.
bind(mod .. " SHIFT, m", hl.dsp.window.fullscreen({ mode = "fullscreen" }))
-- mod+ALT+M teaches the auto-maximize policy: flips the FOCUSED WINDOW'S CLASS
-- between "maximize this on open" and "open it at its own size", and says which
-- way it went in a notification. That is the intended way to correct a wrong
-- guess — window-policy.local.conf is written for you, no restart needed.
bind(mod .. " ALT, m", exec(bin .. "hypr-window-policy toggle"))
-- mod+ALT+SHIFT+M remembers the focused window's exact size and position for its
-- class, right now. hypr-max-on-open saves a geometry by itself only while an app
-- has ONE window open (so a dialog can't overwrite the real one); this is how you
-- record a size you set up with a second window of the app still on screen.
bind(mod .. " ALT SHIFT, m", exec(bin .. "hypr-window-policy remember"))
-- mod+T toggles the focused window's hyprbars title bar (the `nobar` tag that
-- hypr_chrome sets). The next snap, maximize or center re-applies that look's
-- own bar state. A bare window.tag bind doesn't redraw — see the script.
bind(mod .. ", t", exec(bin .. "hypr-toggle-titlebar"))
bind(mod .. " SHIFT, t", hl.dsp.window.pin())                        -- was: toggle on-top
-- mod+Z minimizes: hides the window on `special:min<tag>`, still listed (dimmed)
-- in that tag's taskbar and in Alt+Tab, either of which brings it back.
-- mod+SHIFT+Z restores the tag's most recently minimized window.
bind(mod .. ", z",       exec(bin .. "hypr-minimize"))
bind(mod .. " SHIFT, z", exec(bin .. "hypr-minimize restore"))
bind(mod .. ", c",       exec(bin .. "hypr-center-window"))         -- resize to ~60% + center + restore border
bind(mod .. " SHIFT, c", exec(bin .. "hypr-center-window 80"))      -- same, bigger (~80%)
bind(mod .. " CTRL, c",  exec(bin .. "hypr-center-window tall"))    -- full height, 60% wide, centered (a snap shape)
bind("CTRL SHIFT, q", hl.dsp.window.close())
-- Escalation for a hung window. window.close only asks the app to close, which a
-- frozen one ignores. window.kill SIGKILLs the focused window's process;
-- `hyprctl kill` is xkill: click the window to SIGKILL it, Escape to back out.
-- mod+shift+q is taken by the tag keys (move to tag 5), hence mod+ctrl.
bind(mod .. " CTRL, q",       hl.dsp.window.kill())
bind(mod .. " CTRL SHIFT, q", exec("hyprctl kill"))

-- Alt+Tab — MRU focus history via hypr-alttab-daemon. While Alt is held,
-- Tab walks back through previously-focused windows; Shift+Tab walks
-- forward. The cycle commits when Alt is physically released: the daemon
-- reads the real Alt key off /dev/input (needs the 'input' group — see
-- docs/ARCHITECTURE.md), so timing no longer matters. Hyprland's release
-- bind on modifier-only Alt_L release doesn't reliably fire in this build,
-- hence the evdev approach instead.
bind("ALT, Tab",       exec(bin .. "hypr-alttab next"))
bind("ALT SHIFT, Tab", exec(bin .. "hypr-alttab prev"))

-- Workspaces — 1-4 on the number row, 5-8 on qwer, 9-12 on asdf (two
-- left-hand rows reachable without leaving home position).
-- Per-screen workspaces: each number is a LOCAL tag 1..12 on the focused
-- window's screen. hypr-workspace maps it to the global workspace by the
-- monitor's rank (laptop 1-12, external 13-24); hypr-workspace-blocks pins each
-- block to its screen the same way. On a single monitor this is exactly
-- workspace 1..12.
--
-- TAG_KEYS[n] is the key for local tag n; the overview submap below and the
-- overview's tile labels (plugins.lua) use the same list, so they can't drift
-- apart.
for n, key in ipairs(TAG_KEYS) do
    bind(mod .. ", " .. key, exec(bin .. "hypr-workspace switch " .. n))
end

-- Move active window to workspace (focus stays on current workspace)
-- Move the active window to a LOCAL tag on its own screen (silent = stay put).
for n, key in ipairs(TAG_KEYS) do
    bind(mod .. " SHIFT, " .. key, exec(bin .. "hypr-workspace move " .. n))
end

-- Overview (hyprexpo plugin, configured in plugins.lua): every
-- screen shows its own block of 12 tags as a 4x3 grid of live thumbnails, laid
-- out like the keys above — 1234 / qwer / asdf — so the tile is where the key
-- is. Click a tile to switch, drag a window thumbnail onto another tile to move
-- it there, Escape or mod+x again to back out. `all` opens it on every screen
-- at once (each screen its own block); a selection on one screen closes all of
-- them and only switches that screen. x so that, like the tag keys, it is a
-- left-hand key: open, pick a tag, all without reaching across.
--
-- Plugin calls are Lua functions under hl.plugin.hyprexpo since 0.57 (the old
-- `hyprexpo:expo` dispatcher names are gone). Wrapped in a function so the
-- lookup happens on keypress, after the plugin has loaded — at parse time on
-- the first pass it hasn't yet.
local function expo(fn, ...)
    local args = { ... }
    return function() hl.plugin.hyprexpo[fn](table.unpack(args)) end
end

bind(mod .. ", x", expo("expo", "toggle all"))

-- Keys while the overview is open. The plugin enters this submap on open and
-- resets it on close, so plain keys work here: tag keys jump to that tile,
-- h/j/k/l (and the arrows) walk the grid, Return takes the focused tile. The
-- mod+ variants are the same keys with the modifier still held — mod+x, tag
-- key is one motion. Anything not listed is swallowed while it is open.
-- `kb_selecti` takes a 1-based tile POSITION, which in this fixed grid is the
-- local tag — the block offset is the screen's own, exactly like hypr-workspace.
hl.define_submap("hyprexpo", function()
    for n, key in ipairs(TAG_KEYS) do
        bind(", " .. key,          expo("kb_selecti", n))
        bind(mod .. ", " .. key,   expo("kb_selecti", n))
    end
    for key, dir in pairs({ h = "left", j = "down", k = "up", l = "right",
                            left = "left", down = "down", up = "up", right = "right" }) do
        bind(", " .. key, expo("kb_focus", dir))
    end
    bind(", Return",   expo("kb_confirm"))
    bind(", Escape",   expo("expo", "cancel"))
    bind(mod .. ", x", expo("expo", "cancel"))
end)

-- System
bind(mod .. ", Escape", exec(v.lock))
bind(mod .. " ALT, l",  exec(v.lock))
bind(mod .. " ALT, q",  hl.dsp.exit())                                      -- quit Hyprland (back to the login manager)
bind(mod .. " ALT, r",  hl.dsp.reload_config())                             -- reload hyprland.lua
bind(mod .. " SHIFT, n", exec("swaync-client -t -sw"))                      -- toggle notification panel
bind(mod .. ", b",      exec(bin .. "hypr-wallpaper-rotate next"))          -- next wallpaper now (and restart the timer)
bind(", XF86PowerOff",  exec(bin .. "hypr-power-menu"))                     -- confirm before shutdown (needs HandlePowerKey=ignore in logind.conf)

-- Screenshots: hyprshot saves to v.shotdir AND copies to clipboard;
-- Shift variant pipes raw PNG into satty for annotation before saving.
bind(", Print",      exec("hyprshot -m region -o " .. v.shotdir))
bind("SHIFT, Print", exec("hyprshot -m region --raw | satty --filename - --output-dir " .. v.shotdir .. " --copy-command wl-copy --early-exit"))
bind("CTRL, Print",  exec("hyprshot -m output -o " .. v.shotdir))
bind("ALT, Print",   exec("hyprshot -m window -o " .. v.shotdir))

-- Media keys
bind(", XF86AudioRaiseVolume",  exec("wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 1%+"), { locked = true, repeating = true })
bind(", XF86AudioLowerVolume",  exec("wpctl set-volume @DEFAULT_AUDIO_SINK@ 1%-"),        { locked = true, repeating = true })
bind(", XF86AudioMute",         exec("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"),       { locked = true })
bind(", XF86AudioMicMute",      exec("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"),     { locked = true })
bind(", XF86MonBrightnessUp",   exec(bin .. "brightness-step up"),                        { locked = true, repeating = true })
bind(", XF86MonBrightnessDown", exec(bin .. "brightness-step down"),                      { locked = true, repeating = true })

-- ----------------------------------------------------------------------------
-- Mouse
-- ----------------------------------------------------------------------------
bind(mod .. ", mouse:272",     hl.dsp.window.drag(),   { mouse = true }) -- super+left-drag to move
bind(mod .. ", mouse:273",     hl.dsp.window.resize(), { mouse = true }) -- super+right-drag to resize (grab anywhere, no need to aim at the border)
bind(mod .. " ALT, mouse:272", hl.dsp.window.resize(), { mouse = true }) -- super+alt+left-drag to resize (touchpad-friendly: no right button needed)
-- Three ways to resize, all corner-only (Hyprland has no single-edge resize —
-- see the note in settings.lua's general block): the two binds above (grab anywhere in
-- the window — right-drag, or super+alt+left-drag for touchpads) and
-- general.resize_on_border (grab a window border, no modifier).

-- ----------------------------------------------------------------------------
-- Magnifier
-- ----------------------------------------------------------------------------
-- super+scroll zooms the screen the cursor is on, super+0 restores 1:1.
-- Hyprland's own cursor.zoom_factor does the work; hypr-zoom just steps it
-- multiplicatively and clamps the ends (see the script for why, and for the
-- zoom_rigid knob).
--
-- A bind consumes the event it handles, so the window under the cursor does NOT
-- also scroll — worth stating because follow_mouse = 2 means a merely-hovered
-- window normally does get the wheel. That consumption depends on
-- binds.scroll_event_delay = 0 in settings.lua; at the default 300ms most events bypass
-- the bind and reach the window. Same over the bar: plain scroll there still
-- switches workspaces, super+scroll zooms instead of reaching eww.
--
-- mod+0 is the reset because the workspace keys stop at 4 on the number row
-- (5-12 live on qwer/asdf), leaving 0 free.
bind(mod .. ", mouse_up",   exec(bin .. "hypr-zoom in"))
bind(mod .. ", mouse_down", exec(bin .. "hypr-zoom out"))
bind(mod .. ", 0",          exec(bin .. "hypr-zoom reset"))

-- Same magnifier on the touchpad: super + two-finger pinch, zooming live with
-- the pinch and anchored where the cursor is.
--
-- Not a bind, because a bind cannot do this: keybind dispatch only looks at
-- scroll events whose source is a WHEEL, and touchpad scrolling is
-- source FINGER. Super+two-finger-scroll therefore never reached hypr-zoom at
-- all and went straight to the window — nothing to fix in the bind, the touchpad
-- needs its own mechanism. Hyprland has one: cursorZoom is a built-in trackpad
-- gesture (mode `live` = follow the pinch continuously; `mult`/omitted are step
-- and toggle variants, and zoom_level is the factor those two use).
--
-- mods = SUPER keeps it off apps' own pinch-zoom: gesture matching compares the
-- modifier mask exactly, so a bare two-finger pinch still belongs to Firefox,
-- image viewers and the like. Prefer it without a modifier? Use three fingers
-- (`fingers = 3`, no mods) rather than claiming plain pinch.
--
-- One seam: the gesture moves the monitor's zoom inside the compositor without
-- updating cursor.zoom_factor, and nothing exposes that internal value — not
-- even `hyprctl monitors`. So the first super+scroll notch after a pinch jumps
-- to the wheel's own idea of where the zoom was. super+0 always gets you back
-- to 1:1 whichever one you used.
hl.gesture({ fingers = 2, direction = "pinch", mods = "SUPER", action = "cursorZoom", zoom_level = "1", mode = "live" })

-- And a stepped version on a three-finger vertical swipe, no modifier: fingers
-- up zooms in, down zooms out, matching super+scroll-up = in. (Swipe direction
-- is raw finger motion — natural_scroll inverts libinput's scroll axis, not its
-- gesture deltas — so this stays "up is in" whatever the touchpad's scrolling
-- does.)
--
-- Three fingers rather than two because libinput reserves two-finger motion for
-- scrolling and only reports swipes from three up; that is also why there is no
-- two-finger-scroll version of this. No modifier is needed because gesture
-- matching compares the modifier mask exactly, so this fires only when nothing
-- is held, and vertical only, leaving left/right free for a workspace swipe.
--
-- `mult` multiplies the current zoom the moment the swipe is recognised (~5px
-- in, so a stray three-finger touch won't trigger it) — one step per swipe,
-- mid-gesture rather than on release, which is why this isn't a dispatcher
-- gesture running hypr-zoom: those fire on gesture END. It goes through the
-- same animated variable, so the step glides like the wheel's does.
--
-- 1.4 and its inverse: up-then-down lands exactly back on 1:1, because the
-- gesture clamps at 1 and 1.4 × 0.714 is a hair under it. Unlike super+scroll
-- and super+pinch, this one zooms EVERY monitor rather than the one under the
-- cursor — Hyprland's mult mode walks all of them.
--
-- Same seam as the pinch above: neither updates cursor.zoom_factor, so the next
-- super+scroll notch jumps to the wheel path's own idea of the zoom. super+0
-- still resets everything.
hl.gesture({ fingers = 3, direction = "up",   action = "cursorZoom", zoom_level = "1.4",   mode = "mult" })
hl.gesture({ fingers = 3, direction = "down", action = "cursorZoom", zoom_level = "0.714", mode = "mult" })

-- Keyboard, for when the pointer isn't where the work is: super+- / super+=
-- step out and in, held down they repeat, and super+0 (above) is 1:1 — the
-- browser's zoom trio, on the same keys.
--
-- Spelled `equal`, not `plus`: bind matching resolves the keycode through an xkb
-- state that is created fresh and never told which modifiers are down
-- (KeybindManager.cpp), so it always sees the unshifted symbol. `SUPER SHIFT,
-- plus` would therefore never fire — but SHIFT+= is what the key is labelled, so
-- it gets its own line pointing at the same place.
--
-- repeating, with a per-press step of 1.1: one tap is 10%, holding walks
-- 1:1 → 8× in about a second at the default repeat rate of 25/s. Those repeats
-- arrive 40ms apart, comfortably slower than hypr-zoom's 25ms velocity knee, so
-- a held key zooms at a constant rate instead of accelerating like a flicked
-- wheel.
--
-- Worth knowing: the magnifier is anchored to the CURSOR, not to the focused
-- window, so a keyboard zoom magnifies wherever the pointer happens to be
-- parked.
bind(mod .. ", minus",       exec(bin .. "hypr-zoom out 1.1"), { repeating = true })
bind(mod .. ", equal",       exec(bin .. "hypr-zoom in 1.1"),  { repeating = true })
bind(mod .. " SHIFT, equal", exec(bin .. "hypr-zoom in 1.1"),  { repeating = true })
