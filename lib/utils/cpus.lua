--Free crafting CPUs, shared by the autostocker and infusion.
--  cpus.list(me)                getCpus() of an ME component: list, or nil and the reason
--  cpus.reservedSet(text)       names in a comma separated setting (spaces trimmed): set, count
--  cpus.pickFree(list, reserved)
--      true, name, entry for the first free CPU that has a name and is not reserved;
--      true, nil, entry for a free unnamed CPU, only when nothing is reserved (AE then picks the CPU itself,
--      which could be a reserved one); false when no CPU may be used.
local cpus = {}

function cpus.list(me)
    if me == nil or me.getCpus == nil then return nil, "沒有 getCpus" end
    local ok, list = pcall(me.getCpus)
    if not ok or type(list) ~= "table" then return nil, tostring(list) end
    return list
end

function cpus.reservedSet(text)
    local set, count = {}, 0
    for name in string.gmatch(tostring(text or ""), "[^,，]+") do
        name = string.match(name, "^%s*(.-)%s*$")
        if name ~= "" then
            set[name] = true
            count = count + 1
        end
    end
    return set, count
end

function cpus.pickFree(list, reserved)
    reserved = reserved or {}
    local unnamed = nil
    for i = 1, #(list or {}) do
        local entry = list[i]
        if not entry.busy then
            local name = entry.name
            if name ~= nil and name ~= "" then
                if not reserved[name] then return true, name, entry end
            elseif unnamed == nil then
                unnamed = entry
            end
        end
    end
    if unnamed ~= nil and next(reserved) == nil then return true, nil, unnamed end
    return false
end

return cpus
