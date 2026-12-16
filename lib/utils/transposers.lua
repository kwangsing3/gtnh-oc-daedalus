-- 貼在機器輸入倉／輸入匯流排旁的轉運器：讀內容（機器顯示判斷「卡住」）與清空（自動補貨卡單取消後）。
--
-- 為什麼要轉運器：控制器旁轉接器的 gt_machine 元件沒有讀輸入倉內容的方法，
-- OC（GTNH 版）也只有 ME 輸入倉、輸出匯流排、輸出倉的驅動，沒有一般輸入匯流排的。
-- 轉運器貼在輸入匯流排／輸入倉旁，就能用 getAllStacks／getStackInSlot 讀物品、getFluidInTank 讀流體，
-- 並用 transferItem／transferFluid 倒到另一面（例如接回 ME 的 ME 接口或箱子）。
--
-- 設定存在 /home/NIDAS/settings/transposers：
--   [轉運器位址] = {machine = 機器名稱（和「主伺服器」設定的機器名稱相同）, input = 輸入倉那一面, output = 倒出那一面, autoClear = bool}
-- 一台機器可以有多台轉運器（多個輸入匯流排／輸入倉）。
-- 以上 API 的實際回傳格式（getAllStacks、getFluidInTank）尚待遊戲內 dump 確認，所以讀法都有退路、全部包 pcall。

local component = require("component")
local serialization = require("serialization")

local transposers = {}

local configPath = "/home/NIDAS/settings/transposers"
local config = {}
transposers.config = config

--面的編號照 OC 的 sides：0 下、1 上、2 北、3 南、4 西、5 東。存檔值是數字，畫面顯示中文。
local sideLabels = {[0] = "下", [1] = "上", [2] = "北", [3] = "南", [4] = "西", [5] = "東"}
transposers.sideLabels = sideLabels

function transposers.load()
    local file = io.open(configPath, "r")
    if file then
        local saved = serialization.unserialize(file:read("*a"))
        file:close()
        if type(saved) == "table" then
            for k in pairs(config) do config[k] = nil end
            for address, entry in pairs(saved) do
                if type(entry) == "table" then config[address] = entry end
            end
        end
    end
end

function transposers.save()
    local file = io.open(configPath, "w")
    if file then
        --沒填任何東西的轉運器不存
        local toSave = {}
        for address, entry in pairs(config) do
            if (entry.machine and entry.machine ~= "None" and entry.machine ~= "") or entry.input or entry.output then
                toSave[address] = entry
            end
        end
        file:write(serialization.serialize(toSave))
        file:close()
    end
end

local function proxy(address)
    local ok, full = pcall(component.get, address)
    if not ok or full == nil then return nil end
    local okProxy, result = pcall(component.proxy, full)
    if okProxy then return result end
    return nil
end

--目前接著的轉運器，依位址排序：{address, entry}；沒設定過的給一筆空設定（不存檔）。
function transposers.list()
    local list = {}
    for address in component.list("transposer", true) do
        config[address] = config[address] or {autoClear = true}
        table.insert(list, {address = address, entry = config[address]})
    end
    table.sort(list, function(a, b) return a.address < b.address end)
    return list
end

--屬於這台機器（依機器名稱）且設定了輸入面的轉運器。
function transposers.forMachine(name)
    local list = {}
    if type(name) ~= "string" then return list end
    for address, entry in pairs(config) do
        if entry.machine == name and entry.input ~= nil then
            table.insert(list, {address = address, entry = entry})
        end
    end
    return list
end

--這一面接的方塊名稱，給設定畫面核對用；讀不到時回傳 nil。
function transposers.inventoryName(address, side)
    local t = proxy(address)
    if t == nil or t.getInventoryName == nil then return nil end
    local ok, name = pcall(t.getInventoryName, side)
    if ok and type(name) == "string" then return name end
    return nil
end

local scanSlotsLimit = 32 -- getAllStacks 不能用時，最多逐格讀這麼多格

--讀一面的內容：{items = {物品表...}, fluids = {流體表...}}；轉運器不在或完全讀不到時回傳 nil, 原因。
function transposers.readSide(address, side)
    local t = proxy(address)
    if t == nil then return nil, "找不到轉運器" end
    local items, fluids, readable = {}, {}, false
    if t.getAllStacks ~= nil then
        local ok, stacks = pcall(t.getAllStacks, side)
        if ok and stacks ~= nil then
            local all = nil
            if type(stacks) == "table" and stacks.getAll == nil then
                all = stacks
            elseif stacks.getAll ~= nil then
                local okAll, result = pcall(stacks.getAll)
                if okAll and type(result) == "table" then all = result end
            end
            if all ~= nil then
                readable = true
                for _, stack in pairs(all) do
                    if type(stack) == "table" and (tonumber(stack.size) or 0) > 0 then table.insert(items, stack) end
                end
            end
        end
    end
    if not readable and t.getInventorySize ~= nil then
        local okSize, size = pcall(t.getInventorySize, side)
        if okSize and type(size) == "number" then
            readable = true
            for slot = 1, math.min(size, scanSlotsLimit) do
                local okStack, stack = pcall(t.getStackInSlot, side, slot)
                if okStack and type(stack) == "table" and (tonumber(stack.size) or 0) > 0 then
                    table.insert(items, stack)
                end
            end
        end
    end
    if t.getFluidInTank ~= nil then
        local ok, tanks = pcall(t.getFluidInTank, side)
        if ok and type(tanks) == "table" then
            readable = true
            for _, tank in pairs(tanks) do
                if type(tank) == "table" and (tonumber(tank.amount) or 0) > 0 then table.insert(fluids, tank) end
            end
        end
    end
    if not readable then return nil, "讀不到這一面" end
    return {items = items, fluids = fluids}
end

--這台機器的輸入倉有沒有東西：true／false；沒有設定轉運器或都讀不到時回傳 nil。
function transposers.machineHasInput(name)
    local any = nil
    for _, item in ipairs(transposers.forMachine(name)) do
        local contents = transposers.readSide(item.address, item.entry.input)
        if contents ~= nil then
            if #contents.items > 0 or #contents.fluids > 0 then return true end
            any = false
        end
    end
    return any
end

-- 清空輸入倉：排進佇列，每次 step() 只搬幾格，不卡住主程式。
local queue = {}
local log = function() end

--記錄用的函式（自動補貨把訊息寫到它的紀錄）。
function transposers.setLogger(fn)
    log = fn or function() end
end

--排入清空；同一台轉運器已在佇列中就不重複排。回傳是否排入。
function transposers.requestClear(address, reason)
    local entry = config[address]
    if entry == nil or entry.input == nil or entry.output == nil then
        log("轉運器 " .. address:sub(1, 8) .. " 未設定輸入面或倒出面，無法清空")
        return false
    end
    if entry.input == entry.output then
        log("轉運器 " .. address:sub(1, 8) .. " 輸入面與倒出面相同，無法清空")
        return false
    end
    for _, job in ipairs(queue) do
        if job.address == address then return false end
    end
    table.insert(queue, {address = address, input = entry.input, output = entry.output, slot = 0, moved = 0,
        reason = reason, name = entry.machine})
    return true
end

function transposers.clearing()
    return #queue
end

local function finish(job, message)
    table.remove(queue, 1)
    local label = (job.name and job.name ~= "None" and job.name) or job.address:sub(1, 8)
    log("清空 " .. label .. "：" .. message)
end

--處理佇列最前面的工作，最多搬 budget 格（每格一次 transferItem）。
function transposers.step(budget)
    local job = queue[1]
    if job == nil then return end
    local t = proxy(job.address)
    if t == nil then
        finish(job, "找不到轉運器")
        return
    end
    if job.size == nil then
        local ok, size = pcall(t.getInventorySize, job.input)
        if not ok or type(size) ~= "number" then
            job.size = 0 -- 可能只是輸入倉（只有流體），仍往下清流體
        else
            job.size = size
        end
    end
    for _ = 1, budget or 4 do
        job.slot = job.slot + 1
        if job.slot > job.size then break end
        local okStack, stack = pcall(t.getStackInSlot, job.input, job.slot)
        if okStack and type(stack) == "table" and (tonumber(stack.size) or 0) > 0 then
            local ok, moved = pcall(t.transferItem, job.input, job.output, stack.size, job.slot)
            if not ok then
                finish(job, "搬移失敗：" .. tostring(moved))
                return
            end
            moved = tonumber(moved) or 0
            if moved == 0 then
                finish(job, "倒出端已滿或不接受，已搬 " .. job.moved .. " 個")
                return
            end
            job.moved = job.moved + moved
        end
    end
    if job.slot >= job.size then
        local fluidNote = ""
        if t.transferFluid ~= nil then
            local ok, tanks = pcall(t.getFluidInTank, job.input)
            if ok and type(tanks) == "table" then
                for _, tank in pairs(tanks) do
                    if type(tank) == "table" and (tonumber(tank.amount) or 0) > 0 then
                        local okMove, moved = pcall(t.transferFluid, job.input, job.output, tank.amount)
                        if not okMove or not moved then fluidNote = "，流體未能倒出" end
                    end
                end
            end
        end
        finish(job, "完成，搬出 " .. job.moved .. " 個物品" .. fluidNote)
    end
end

-- 設定畫面：每台轉運器一列，「位址  機器名稱  入:面  出:面  清空」。
-- x, y：設定頁左上角（同各模組 configure 的 x, y）；top：從第幾列開始畫；maxRows：最多幾列；
-- refresh：改了面之後重畫整個設定頁的函式。
function transposers.configureRows(x, top, page, pageTable, maxRows, refresh)
    local gui = require("lib.graphics.gui")
    local graphics = require("lib.graphics.graphics")
    graphics.context().gpu.setActiveBuffer(page)
    local list = transposers.list()
    graphics.text(3, 2 * top - 1, "轉運器（輸入倉旁）", gui.primaryColor())
    if #list == 0 then
        graphics.text(3, 2 * (top + 1) - 1, "沒有接轉運器", gui.borderColor())
        return
    end
    graphics.text(3, 2 * (top + 1) - 1, "位址      機器名稱          輸入   倒出", gui.borderColor())
    local function setSide(address, key, side)
        config[address][key] = side
        transposers.save()
        refresh()
    end
    local function chooseSide(address, key, bx, by)
        local choices = {}
        for side = 0, 5 do
            local name = transposers.inventoryName(address, side)
            table.insert(choices, {
                displayName = sideLabels[side] .. " " .. (name or "（無方塊）"),
                value = setSide,
                args = {address, key, side}
            })
        end
        table.insert(choices, {displayName = gui.displayValue("None"), value = setSide, args = {address, key, nil}})
        gui.selectionBox(bx, by, choices)
    end
    local function clearNow(address)
        if transposers.requestClear(address, "manual") then log("已排入清空：" .. address:sub(1, 8)) end
    end
    for i, item in ipairs(list) do
        local row = top + 1 + i
        if i > maxRows then
            graphics.text(3, 2 * row - 1, "……還有 " .. (#list - i + 1) .. " 台", gui.borderColor())
            break
        end
        local address, entry = item.address, item.entry
        gui.multiAttributeList(x + 3, row - 1, page, pageTable,
            {{name = address:sub(1, 8), attribute = "machine", type = "string", defaultValue = "None"}},
            config, address, 16)
        local inLabel = entry.input and sideLabels[entry.input] or gui.displayValue("None")
        local outLabel = entry.output and sideLabels[entry.output] or gui.displayValue("None")
        table.insert(pageTable, gui.smallButton(x + 30, row, inLabel, chooseSide, {address, "input", x + 30, row}))
        table.insert(pageTable, gui.smallButton(x + 37, row, outLabel, chooseSide, {address, "output", x + 37, row}))
        table.insert(pageTable, gui.smallButton(x + 44, row, "清空", clearNow, {address}))
    end
end

transposers.load()

return transposers
