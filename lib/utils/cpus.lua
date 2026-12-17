--Free crafting CPUs, shared by the autostocker and infusion.
--  cpus.list(me)                getCpus() of an ME component: list, or nil and the reason
--  cpus.reservedSet(text)       names in a comma separated setting (spaces trimmed): set, count
--  cpus.pickFree(list, reserved)
--      true, name, entry for the first free CPU that has a name and is not reserved;
--      true, nil, entry for a free unnamed CPU, only when nothing is reserved (AE then picks the CPU itself,
--      which could be a reserved one); false when no CPU may be used.
--  cpus.candidates(list, reserved)
--      free CPUs that may be used, largest first (storage, then coprocessors, then name):
--      {{name = 名稱 or nil, size = storage}, ...}; an unnamed CPU (name nil: AE picks itself) comes last and
--      only when nothing is reserved. storage／coprocessors 欄位名稱未在遊戲內核對，讀不到當 0（照清單順序）。
local cpus = {}

--OC（GTNH）的 request 指定 CPU 名稱時，取 CPU 清單裡「第一台」叫這個名字的，不管它忙不忙
--（NetworkControl.scala 的 collectFirst）；那台忙時 AE 拒絕，回報 request failed (missing resources?)。
--所以同名的 CPU 只看第一台：第一台空閒才列，名稱重複的其他台指定不到。
function cpus.candidates(list, reserved)
    reserved = reserved or {}
    local named, unnamed, seen = {}, false, {}
    for i = 1, #(list or {}) do
        local entry = list[i]
        if type(entry) == "table" then
            local name = entry.name
            if name ~= nil and name ~= "" then
                if not seen[name] then
                    seen[name] = true
                    if not entry.busy and not reserved[name] then
                        table.insert(named, {name = name, size = tonumber(entry.storage) or 0,
                            co = tonumber(entry.coprocessors) or 0, order = i})
                    end
                end
            elseif not entry.busy then
                unnamed = true
            end
        end
    end
    table.sort(named, function(a, b)
        if a.size ~= b.size then return a.size > b.size end
        if a.co ~= b.co then return a.co > b.co end
        return a.order < b.order
    end)
    if unnamed and next(reserved) == nil then table.insert(named, {name = nil, size = 0}) end
    return named
end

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
