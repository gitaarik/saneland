-- ~/.config/hypr/lua/screen-power.lua
--
-- An external monitor switched off at its own power button stops being a
-- screen. Loaded after lid.lua, whose rule_for() it borrows.
--
-- Hyprland can't see this by itself — on a lot of hardware the connector stays
-- "connected" when the monitor is powered off — so the detecting is done from
-- outside: bin/hypr-screen-power asks each monitor over DDC/CI and keeps a list
-- of the connectors that have gone silent, one name per line, in this
-- instance's runtime dir. This file is the half that acts on the list.
--
-- A listed output is disabled, which to the rest of the desktop is an unplug:
-- hypr-adopt-orphans gathers its windows, eww-bars.sh closes its bar, lid.lua
-- re-evaluates the laptop panel. An output that is off the list again gets its
-- own rule from the config back.
--
-- The daemon calls saneland_screens_sync() after every change to the list
-- (`hyprctl eval` runs in this same Lua state, hence the global). The list is
-- also applied while the config loads: a `hyprctl reload` starts from the
-- config's monitor rules alone and would switch a dark monitor back on.

local ctx = ...
local set_monitor, rule_for, is_panel = ctx.set_monitor, ctx.rule_for, ctx.is_panel

local list = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hypr/"
    .. (os.getenv("HYPRLAND_INSTANCE_SIGNATURE") or "") .. "/saneland-screens-off"

local function listed()
    local off = {}
    local f = io.open(list, "r")
    if f then
        for line in f:lines() do
            if line ~= "" then off[line] = true end
        end
        f:close()
    end
    return off
end

-- `loading`: the call made while the config is being read. The rules have just
-- been reset, so a listed output is about to come back on however it reads now
-- and its "disabled" has to be issued again; and everything that isn't listed
-- is already being enabled by its config rule, so there is nothing to restore.
local function sync(loading)
    local off = listed()
    local mons = hl.get_monitors({ all = true })

    -- Never the last screen. The daemon applies the same rule; this is for the
    -- list and the monitors having changed since it was written.
    local stays = false
    for _, m in ipairs(mons) do
        if m.enabled and not off[m.name] then stays = true end
    end

    for _, m in ipairs(mons) do
        if not is_panel(m.name) then
            if off[m.name] then
                if stays and (m.enabled or loading) then
                    set_monitor({ output = m.name, disabled = true })
                end
            elseif not m.enabled and not loading then
                -- Back on with the config's rule — unless the config itself
                -- says this output is disabled, which is not ours to undo.
                local spec, disabled_by_config = rule_for(m)
                if not disabled_by_config then set_monitor(spec) end
            end
        end
    end
end

function saneland_screens_sync() sync(false) end

sync(true)
