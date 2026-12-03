-- ~/.config/hypr/lua/rules.lua
--
-- Static window rules: everything floats, a few dialogs get a sane size, and
-- modal windows are tagged `dialog`. The rules that have to be computed —
-- per-class tags from window-policy.conf, the `nomax:<class>` rules armed as
-- windows open — are in new-windows.lua, and the `nobar` rule is in
-- plugins.lua because its effect only exists once hyprbars has loaded.

-- ----------------------------------------------------------------------------
-- Window rules
-- ----------------------------------------------------------------------------
-- Workflow: stacking-first DE feel ("Windows-like"). Every window floats by
-- default; combined with the maximize rule below, every new window opens
-- floating + maximized, so you see one full-screen window at a time and
-- switch between them via mod+Tab / taskbar clicks. Per-workspace taskbar
-- (eww's taskbar widget) still works regardless of float
-- state. The float-everything rule replaces the tiling master layout's
-- auto-tile behavior, and nothing is bound to togglefloating, so no window
-- ever tiles: "tiling" here is mod+Ctrl+h/j/k/l snapping a floating window to
-- half the work area. (A real tiled window would sit below every floating
-- one, which in this setup just means "hidden".)
hl.window_rule({ name = "float-everything", match = { class = "^(.*)$" }, float = true })

-- (The rule that hides the hyprbars title bar on windows tagged `nobar` lives in
-- plugins.lua: its effect only exists once hyprbars has loaded.)

-- Float-specific small dialogs (already covered by the catch-all above, but
-- kept explicit for clarity in case the catch-all is ever scoped back).
for _, class in ipairs({
    "^\\.?([Bb]lueman-manager)(-wrapped)?$",
    "^(copyq)$",
    "^(nm-connection-editor)$",
    "^(org\\.pulseaudio\\.)?([Pp]avucontrol)$",
    "^(pinentry-.*)$",
    "^(Sxiv)$",
    "^(Tor Browser)$",
    "^(.*vnc.*)$",
}) do
    hl.window_rule({ match = { class = class }, float = true })
end
hl.window_rule({ match = { title = "^(Download.*)$" }, float = true }) -- was Firefox DTA window

-- Sane initial size + center for floating dialogs. XWayland apps that don't
-- request a specific size inherit the master-layout slot size (i.e. the full
-- work area) when their float rule fires — these explicit sizes restore the
-- "small dialog" feel.
--
-- Match both spellings of each class. These rules used to say plain
-- `pavucontrol` and `[Bb]lueman-manager`, which match nothing: the real
-- Wayland app_id is org.pulseaudio.pavucontrol, and blueman comes through as
-- .blueman-manager-wrapped wherever the binary is a wrapper script. So neither
-- rule had ever fired, and pavucontrol was being opened full-screen instead.
-- (Check a class with `hyprctl clients | grep class` before trusting one.)
hl.window_rule({
    name  = "blueman-size",
    match = { class = "^\\.?([Bb]lueman-manager)(-wrapped)?$" },
    size  = "800 600",
    center = true,
})
hl.window_rule({
    name  = "pavucontrol-size",
    match = { class = "^(org\\.pulseaudio\\.)?([Pp]avucontrol)$" },
    size  = "700 500",
    center = true,
})

-- Dialogs that say they are one. A client can mark a window modal through
-- xdg-dialog-v1 (GTK4, libadwaita and Qt 6 do), and that is the only "this is
-- a dialog" signal Hyprland passes on: `hyprctl clients` shows no parent window
-- and no window type, but a rule can match `modal` and leave a tag that DOES
-- show up there. hypr-max-on-open never sizes, remembers or maximizes a window
-- tagged `dialog` (it also tags windows that refuse a main window's size).
-- suppress_event refuses a modal's own set_maximized, so a confirmation prompt
-- that remembers being maximized can't come back that way either.
-- GTK3 apps (Firefox, Thunderbird) don't speak xdg-dialog-v1. Their dialogs
-- set a parent window, but Hyprland only logs that. It doesn't expose it.
hl.window_rule({ name = "dialog", match = { modal = true }, tag = "+dialog", suppress_event = "maximize" })
