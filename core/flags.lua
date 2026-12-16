--Program-wide switches, set from the global settings (settings/enabledModules) when Daedalus loads and when
--they are saved. Read them where they are used (flags.debug), so a change applies at once.
--  debug          開發者模式: debug output, dev- tags in the update check
--  legacyScaling  舊版文字縮放 for the AR glasses (lib/graphics/ar.lua)
local flags = {
    debug = false,
    legacyScaling = false
}

return flags
