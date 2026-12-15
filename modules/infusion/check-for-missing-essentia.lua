-- Import section

local me = require("lib.utils.me")

--

local function exec(pattern)
    local missing = false
    local missingEssentia = {}
    -- 讀不到源質時當成全部缺少，不會下單
    local meNet = me.get("getEssentiaInNetwork")
    local ok, essentiaInNetwork = false, nil
    if meNet ~= nil then ok, essentiaInNetwork = pcall(meNet.getEssentiaInNetwork) end
    if not ok or type(essentiaInNetwork) ~= "table" then essentiaInNetwork = {} end
    -- Searches for each essentia in the pattern
    for patternName, patternAmount in pairs(pattern.essentia) do
        local found = false
        -- Checks all essentia in the network
        for _, essentia in ipairs(essentiaInNetwork) do
            if string.match(essentia.label, "(%w+)") == patternName then
                if patternAmount > essentia.amount then
                    missing = true
                    missingEssentia[patternName] = patternAmount - essentia.amount
                    missing = true
                end
                found = true
                break
            end
        end
        if not found then
            missing = true
            missingEssentia[patternName] = patternAmount
        end
    end

    return missing and missingEssentia
end

return exec
