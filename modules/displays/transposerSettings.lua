-- 機器顯示設定頁裡的轉運器清單（從 lib/utils/transposers.lua 移出來：那邊只管設定與讀取）。
local transposers = require("lib.utils.transposers")

-- 設定畫面：每台轉運器一列，「位址  機器名稱  輸入面」。
-- x, y：設定頁左上角（同各模組 configure 的 x, y）；top：從第幾列開始畫；maxRows：最多幾列；
-- refresh：改了面之後重畫整個設定頁的函式。
-- 只列轉運器（＝有接轉運器的機器），沒接轉運器的機器不逐台列出，最後收成一行「還有 N 台沒接轉運器」（使用者定案）。
local function configureRows(x, top, page, pageTable, maxRows, refresh)
    local gui = require("lib.graphics.gui")
    local graphics = require("lib.graphics.graphics")
    graphics.context().gpu.setActiveBuffer(page)
    local list = transposers.list()
    graphics.text(3, 2 * top - 1, "轉運器（輸入倉旁）", gui.primaryColor())
    --沒接轉運器的機器台數：已知機器裡，名稱沒有出現在任何轉運器設定的
    local withoutText
    pcall(function()
        local used, total, missing = {}, 0, 0
        for _, item in ipairs(list) do
            if item.entry and item.entry.machine then used[tostring(item.entry.machine)] = true end
        end
        for address, machine in pairs(require("core.state").knownMachines() or {}) do
            total = total + 1
            if not used[tostring(machine.name or address)] then missing = missing + 1 end
        end
        if missing > 0 then withoutText = "還有 " .. missing .. " 台沒接轉運器（共 " .. total .. " 台機器）" end
    end)
    if withoutText then
        graphics.text(3 + gui.textWidth("轉運器（輸入倉旁）") + 2, 2 * top - 1, withoutText, gui.borderColor())
    end
    if #list == 0 then
        graphics.text(3, 2 * (top + 1) - 1, "沒有接轉運器", gui.borderColor())
        return
    end
    graphics.text(3, 2 * (top + 1) - 1, "位址      機器名稱          輸入   類型", gui.borderColor())
    local function toggleStocking(address)
        transposers.config[address].meStocking = not transposers.config[address].meStocking or nil
        transposers.save()
        refresh()
    end
    local function setSide(address, key, side)
        transposers.config[address][key] = side
        transposers.save()
        refresh()
    end
    local function chooseSide(address, key, bx, by)
        local choices = {}
        for side = 0, 5 do
            local name = transposers.inventoryName(address, side)
            table.insert(choices, {
                displayName = transposers.sideLabels[side] .. " " .. (name or "（無方塊）"),
                value = setSide,
                args = {address, key, side}
            })
        end
        table.insert(choices, {displayName = gui.displayValue("None"), value = setSide, args = {address, key, nil}})
        gui.selectionBox(bx, by, choices)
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
            transposers.config, address, 16)
        local inLabel = entry.input and transposers.sideLabels[entry.input] or gui.displayValue("None")
        table.insert(pageTable, gui.smallButton(x + 30, row, inLabel, chooseSide, {address, "input", x + 30, row}))
        --ME 庫存型的輸入倉只顯示設定的幽靈物品，不讀
        local kindLabel = entry.meStocking and "ME庫存（不讀）" or "一般"
        table.insert(pageTable, gui.smallButton(x + 37, row, kindLabel, toggleStocking, {address}))
    end
end

return configureRows
