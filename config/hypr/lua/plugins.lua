-- ~/.config/hypr/lua/plugins.lua
--
-- The hyprpm plugins: loading them at login, and their configuration.

local ctx = ...
local bin, TAG_KEYS = ctx.bin, ctx.tag_keys

-- ----------------------------------------------------------------------------
-- Plugins (hyprpm)
-- ----------------------------------------------------------------------------
-- hyprbars draws a per-window title bar with clickable close/maximize buttons — a
-- mouse/touchpad-friendly way to close a window (complements CTRL SHIFT q).
--
-- The bar shows ONLY on free-floating windows. Snapped (mod+Ctrl+h/j/k/l) and
-- maximized windows get NO bar: the window-management helper scripts tag them
-- `nobar` via hypr_chrome() (bin/hypr-window-lib.sh), and the `hyprbars:no_bar`
-- window rule below hides the bar on anything carrying that tag. Rationale: the
-- bar is drawn above the window content, so on top/maximized windows it's
-- clipped off-screen anyway, and on bottom snaps it appeared as a stray
-- mid-screen titlebar — inconsistent. Tagging makes it deterministic: bar on
-- free floats, none on snapped/maximized.
--
-- hyprexpo draws the workspace overview bound to mod+x in binds.lua: a grid of live
-- thumbnails per screen. Upstream dropped it from hyprwm/hyprland-plugins in
-- May 2026; the maintained fork is sandwichfarm/hyprexpo, pinned to tagged
-- Hyprland releases.
--
-- Both are COMPILED plugins pinned to the Hyprland ABI: after every `hyprland`
-- upgrade they must be rebuilt or they silently fail to load. See
-- docs/ARCHITECTURE.md ("hyprbars") for the rebuild step. One-time install:
--     hyprpm update
--     hyprpm add https://github.com/hyprwm/hyprland-plugins
--     hyprpm enable hyprbars
--     hyprpm add https://github.com/sandwichfarm/hyprexpo
--     hyprpm enable hyprexpo
-- `hyprpm reload` loads all enabled plugins at login, AFTER this file's first
-- pass; loading a plugin makes Hyprland re-run the config. Their option keys
-- and the hyprbars:no_bar rule effect only exist once they're loaded, so
-- everything plugin-specific sits behind a loaded check: skipped on the first
-- pass instead of raising "unknown config key", applied on the re-run. If the
-- bars or the overview are missing, `hyprctl plugin list` says whether the
-- plugin loaded at all.
--
-- hyprpm itself reports through Hyprland's notification overlay, which keeps
-- nothing; bin/hypr-plugins-load runs `hyprpm reload` and puts a failure into
-- swaync instead, where the panel and the bar's bell keep it.
hl.on("hyprland.start", function() hl.exec_cmd(bin .. "hypr-plugins-load") end)

local loaded = {}
for _, p in ipairs(hl.get_loaded_plugins()) do loaded[p.name] = true end

if loaded.hyprbars then
    hl.config({
        plugin = {
            hyprbars = {
                bar_height                 = 24,
                bar_color                  = "rgb(282828)", -- gruvbox bg
                col = { text               = "rgb(ebdbb2)" }, -- gruvbox fg
                bar_text_size              = 11,
                bar_text_font              = "JetBrainsMono Nerd Font",
                bar_button_padding         = 8,
                bar_padding                = 10,
                bar_precedence_over_border = false, -- draw the window border over the bar so the top border stays visible
                on_double_click            = bin .. "hypr-toggle-maximize", -- same as mod+m / the maximize button
            },
        },
    })

    -- Buttons render right-to-left, so close (red) ends up rightmost. Plain
    -- coloured dots, no glyph; fg_color is required by add_button all the same.
    -- hyprbars clears its buttons before every reload, so these don't pile up.
    hl.plugin.hyprbars.add_button({
        bg_color = "rgb(cc241d)", fg_color = "rgb(ebdbb2)", size = 13, icon = "",
        action   = "hyprctl dispatch 'hl.dsp.window.close()'", -- close
    })
    hl.plugin.hyprbars.add_button({
        bg_color = "rgb(d79921)", fg_color = "rgb(ebdbb2)", size = 13, icon = "",
        action   = bin .. "hypr-toggle-maximize", -- same as mod+m
    })

    -- Hide the hyprbars title bar on any window tagged `nobar`. The window-management
    -- helper scripts (hypr_chrome in bin/hypr-window-lib.sh) add this tag to snapped
    -- and maximized windows and remove it from free-floating ones, so the bar only
    -- appears on free floats.
    hl.window_rule({ name = "nobar", match = { tag = "nobar" }, ["hyprbars:no_bar"] = true })
end

if loaded.hyprexpo then
    hl.config({
        plugin = {
            hyprexpo = {
                -- A FIXED 4x3 grid, empty tags included, so every tile sits where its
                -- key is (1234 / qwer / asdf) and `kb_selecti N` in binds.lua's submap is
                -- local tag N. skip_empty/dynamic_grid would collapse the grid to the
                -- populated tags and break that mapping.
                columns      = 4,
                rows         = 3,
                skip_empty   = 0,
                dynamic_grid = 0,

                -- Which 12 the grid shows. `center current` bounds the grid to the
                -- workspaces that exist on the screen PLUS the ids reserved for it by
                -- workspace rules naming a monitor — the very rules hypr-workspace-blocks
                -- issues at runtime. A 12-tile grid over a 12-id range is pinned to the
                -- block, so the laptop shows 1-12 and the external 13-24 without
                -- naming a connector here (a name is not a rank — see local.lua).
                workspace_method = "center current",

                -- The submap defines the digit keys itself; `workspace` mode would have
                -- the plugin read a bare `1` as GLOBAL workspace 1 on every screen.
                number_key_mode = "passthrough",

                -- Label each tile with the key that selects it, not the global id.
                label_text_mode     = "token",
                label_token_map     = table.concat(TAG_KEYS, ","),
                label_position      = "top-left",
                label_offset_x      = 10,
                label_offset_y      = 10,
                label_font_family   = "JetBrainsMono Nerd Font",
                label_font_size     = 14,
                label_font_bold     = 1,
                label_bg_shape      = "rounded",
                label_bg_color      = "rgba(282828cc)",
                label_color_default = "rgb(ebdbb2)", -- gruvbox fg, as hyprbars
                label_color_current = "rgb(d79921)", -- yellow — matches the maximize button
                label_color_focus   = "rgb(fabd2f)",
                label_color_hover   = "rgb(fbf1c7)",

                -- Chrome. The gruvbox bg behind the tiles rather than the wallpaper:
                -- thumbnails of windows over a photo were hard to read.
                bg_col               = "rgb(1d2021)",
                gaps_in              = 12,
                gaps_out             = 12,
                tile_rounding        = 6,
                border_width         = 2,
                border_color         = "rgb(3c3836)",
                border_color_current = "rgb(d79921)",
                border_color_focus   = "rgb(fabd2f)",
                border_color_hover   = "rgb(ebdbb2)",

                -- Four-finger swipe up opens it, following the finger; swipe back down
                -- or let go early to cancel. Four because three-finger up/down is the
                -- zoom step (the gestures in binds.lua) and libinput reserves two for scroll.
                gesture_fingers   = 4,
                gesture_direction = "up",
                gesture_distance  = 250,
            },
        },
    })
end
