-- Iport section

local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local gui = require("lib.graphics.gui")
local event = require("event")

--

local function setConfigure(server)
    local selectedMachineAddress = "None"
    local currentConfigWindow = {}
    --每次建立設定頁 + 1：搜尋結果只畫在還是目前這一頁時（設定頁重建後，舊的計時器不再畫到已換掉的緩衝區）。
    local buildId = 0
    local function configure(x, y, page)
        buildId = buildId + 1
        local myBuild = buildId
        graphics.context().gpu.setActiveBuffer(page)
        --分頁按鈕（第 y 列）和下面的內容之間空一列：內容從 oy = y + 1 往下算（「宣告自己是 Main」在 oy + 1）。
        local oy = y + 1

        --Rows relative to y (the menu's detail panel is not at the top of the screen).
        graphics.text(3, 2 * (oy + 5) - 1, "機器：")
        local function changeMachine(machineAddress)
            selectedMachineAddress = machineAddress
            renderer.removeObject(currentConfigWindow)
            configure(x, y, page)
        end
        local function refreshAndOpenSelectionBox()
            local onActivation = {}
            for address, machine in pairs(server.knownMachines or {}) do
                table.insert(
                    onActivation,
                    {displayName = machine.name or address, value = changeMachine, args = {address}}
                )
            end
            gui.selectionBox(x + 15, oy + 5, onActivation)
        end
        table.insert(
            currentConfigWindow,
            gui.smallButton(x + 10, oy + 5, gui.displayValue(selectedMachineAddress), refreshAndOpenSelectionBox)
        )

        local _, ySize = graphics.context().gpu.getBufferSize(page)
        table.insert(currentConfigWindow, gui.bigButton(x + 2, y + tonumber(ySize) - 4, "儲存設定", server.save))
        local attributeChangeList = {
            {name = "", type = "header"}, --第 1 列是「宣告自己是 Main」勾選框（下面另外畫）
            {
                name = "電力緩衝",
                attribute = "powerAddress",
                type = "component",
                defaultValue = "None",
                componentType = {"gt_machine", "gt_batterybuffer"},
                nameTable = server.statuses.multiblocks
            },
        }
        gui.multiAttributeList(x + 3, oy + 1, page, currentConfigWindow, attributeChangeList, server.serverData)

        --「宣告自己是 Main」勾選框：按下立刻切換並存檔（serverData.isMain，和舊版的「主伺服器」開關是同一個值，
        --舊存檔照用）。勾起來這台就是 Main；取消就當子主機，下一輪 update() 開始找 Main。錯誤只顯示在旁邊。
        local function toggleMain()
            local ok, err = pcall(function()
                server.serverData.isMain = not (server.serverData.isMain == true)
                server.save()
            end)
            renderer.removeObject(currentConfigWindow)
            currentConfigWindow = {}
            local gpu = graphics.context().gpu
            gpu.setActiveBuffer(page)
            gpu.fill(1, oy + 1, 200, 12, " ")
            configure(x, y, page)
            if not ok then
                gpu.setActiveBuffer(page)
                graphics.text(3, 2 * (oy + 1) - 1, gui.truncate("切換失敗：" .. tostring(err), 70), 0xFF0000)
                gpu.setActiveBuffer(0)
            end
            renderer.update()
        end
        local declared = server.serverData.isMain == true
        table.insert(currentConfigWindow, gui.smallButton(x + 2, oy + 1,
            (declared and "[✓]" or "[ ]") .. " 宣告自己是 Main", toggleMain, nil, nil,
            declared and gui.primaryColor() or 0xFFFFFF, true))

        if selectedMachineAddress ~= "None" then
            attributeChangeList = {
                {name = "機器名稱", attribute = "name", type = "string", defaultValue = nil}
            }
            gui.multiAttributeList(
                x + 3,
                oy + 7,
                page,
                currentConfigWindow,
                attributeChangeList,
                server.knownMachines,
                selectedMachineAddress
            )
        end

        --Non-main servers: how this computer reaches the main server (see server/uplink.lua).
        if not server.serverData.isMain and server.getUplinkStatus then
            local status = server.getUplinkStatus()
            local text, color = "上層：尋找中", 0xFF0000
            if status.mode == "direct" then
                text, color = "上層：直接連上 Main", nil
            elseif status.mode == "relay" then
                text, color = "上層：經由 " .. tostring(status.parent) .. "（到 Main " .. tostring(status.depth) .. " 跳）", nil
            end
            graphics.text(3, 2 * (oy + 10) - 1, gui.truncate(text, 70), color)

            --搜尋 Main：按下後廣播尋找，結果在 networkResponseTime 秒後畫在按鈕右邊（讀取都包 pcall）。
            --按鈕是螢幕座標（x + 2），文字畫在設定頁緩衝區（第 c 欄 = 螢幕 x + c - 1），所以結果在第 15 欄。
            local row = oy + 11
            --結果可能很長（含診斷）：第一段畫在按鈕右邊，其餘畫在下一列。
            local function writeResult(message, resultColor)
                local gpu = graphics.context().gpu
                gpu.fill(15, row, 70, 1, " ")
                gpu.fill(3, row + 1, 82, 1, " ")
                local first = gui.truncate(message, 66)
                graphics.text(15, 2 * row - 1, first, resultColor)
                local unicode = require("unicode")
                local rest = unicode.sub(message, unicode.len(first) + 1)
                if rest ~= "" then graphics.text(3, 2 * (row + 1) - 1, gui.truncate(rest, 80), resultColor) end
            end
            local function showResult(message, resultColor)
                if myBuild ~= buildId then return end
                pcall(function()
                    local gpu = graphics.context().gpu
                    gpu.setActiveBuffer(page)
                    writeResult(message, resultColor)
                    gpu.setActiveBuffer(0)
                    renderer.update()
                end)
            end
            local watchSearch
            local function search()
                local ok, started, reason = pcall(server.searchMain)
                if not ok or not started then
                    showResult("無法搜尋：" .. tostring(ok and reason or started), 0xFF0000)
                    return
                end
                showResult("搜尋中……", gui.accentColor())
                watchSearch()
            end
            --等搜尋結果：每秒看一次，結果出來（uplink.update 決定後）就畫上去，最多等 10 秒。
            --結果存在 uplink（searchMainStatus），設定頁重建時也照樣顯示；搜尋中重建的頁面自己再等。
            function watchSearch()
                local tries, timerId, done = 0, nil, false
                --event.timer 的回呼回傳值不會停掉計時器，結束時自己 cancel；done 防止 cancel 前多跑一次。
                local function finish()
                    done = true
                    if timerId then event.cancel(timerId) end
                end
                timerId = event.timer(1, function()
                    if done then return end
                    tries = tries + 1
                    if myBuild ~= buildId then finish() return end
                    local okStatus, status = pcall(server.searchMainStatus)
                    if okStatus and type(status) == "table" and status.searching then
                        if tries >= 10 then
                            showResult("搜尋逾時，稍後再試", 0xFF0000)
                            finish()
                        end
                        return
                    end
                    finish()
                    if not okStatus or type(status) ~= "table" or not status.text then
                        showResult("搜尋逾時，稍後再試", 0xFF0000)
                    else
                        showResult(status.text, status.ok and gui.primaryColor() or 0xFF0000)
                        --上層那一列也跟著更新
                        pcall(function()
                            local now = server.getUplinkStatus()
                            local line, lineColor = "上層：尋找中", 0xFF0000
                            if now.mode == "direct" then
                                line, lineColor = "上層：直接連上 Main", nil
                            elseif now.mode == "relay" then
                                line, lineColor = "上層：經由 " .. tostring(now.parent) .. "（到 Main " .. tostring(now.depth) .. " 跳）", nil
                            end
                            local gpu = graphics.context().gpu
                            gpu.setActiveBuffer(page)
                            gpu.fill(3, oy + 10, 80, 1, " ")
                            graphics.text(3, 2 * (oy + 10) - 1, gui.truncate(line, 70), lineColor)
                            gpu.setActiveBuffer(0)
                            renderer.update()
                        end)
                    end
                end, 10)
            end
            --診斷：網卡、最後送出、最後收到上層回覆
            pcall(function()
                local modemsLib = require("lib.utils.modems")
                graphics.text(3, 2 * (oy + 13) - 1, gui.truncate(modemsLib.describeText(), 76), gui.borderColor())
                local function ago(seconds)
                    if seconds == nil then return "還沒有" end
                    return math.floor(seconds) .. " 秒前"
                end
                graphics.text(3, 2 * (oy + 14) - 1, gui.truncate("最後送出 " .. ago(status.sentAgo) .. "　最後收到上層回覆 " .. ago(status.heardAgo), 76), gui.borderColor())
            end)
            if server.searchMain then
                table.insert(currentConfigWindow, gui.smallButton(x + 2, row, "搜尋 Main", search, nil, nil, gui.primaryColor()))
                local okLast, last = pcall(server.searchMainStatus)
                if okLast and type(last) == "table" and last.searching then
                    pcall(writeResult, "搜尋中……", gui.accentColor())
                    pcall(watchSearch)
                elseif okLast and type(last) == "table" and last.text then
                    pcall(writeResult, last.text, last.ok and gui.borderColor() or 0xFF0000)
                end
            end
        end

        --Overview of the computers reporting to this main server, by source name.
        if server.serverData.isMain and server.getSources then
            --診斷：最近收到的「搜尋 Main」（哪台、幾秒前、用哪張網卡收、有沒有回覆）與本機網卡
            pcall(function()
                local modemsLib = require("lib.utils.modems")
                graphics.text(3, 2 * (oy + 10) - 1, gui.truncate("本機" .. modemsLib.describeText(), 76), gui.borderColor())
                local log = server.getProbeLog and server.getProbeLog() or {}
                local entry = log[1]
                local line = "最近收到的搜尋：還沒有（子主機按「搜尋 Main」後這裡會出現）"
                if entry then
                    line = "最近收到的搜尋：" .. tostring(entry.name) .. "，" .. math.floor(entry.secondsAgo) .. " 秒前，網卡 " ..
                        tostring(entry.card) .. "，" .. (entry.replied and "已回覆" or ("沒回覆：" .. tostring(entry.reason)))
                end
                graphics.text(3, 2 * (oy + 11) - 1, gui.truncate(line, 76), entry and (entry.replied and gui.primaryColor() or 0xFF0000) or gui.borderColor())
            end)
            local top = oy + 13
            graphics.text(3, 2 * top - 1, "回報來源", gui.primaryColor())
            local function refresh()
                renderer.removeObject(currentConfigWindow)
                graphics.context().gpu.setActiveBuffer(page)
                graphics.context().gpu.fill(1, top, 200, math.max(1, tonumber(ySize) - 5 - top), " ")
                configure(x, y, page)
            end
            table.insert(currentConfigWindow, gui.smallButton(x + 12, top, "重新整理", refresh))
            local sources = server.getSources()
            local maxRows = tonumber(ySize) - 6 - top
            if #sources == 0 then
                graphics.text(3, 2 * (top + 1) - 1, "尚未收到其他主機的回報", gui.borderColor())
            end
            for i, source in ipairs(sources) do
                if i > maxRows then
                    graphics.text(3, 2 * (top + i) - 1, "……還有 " .. (#sources - i + 1) .. " 台", gui.borderColor())
                    break
                end
                local name = gui.truncate(source.name, 20)
                local padding = string.rep(" ", 21 - gui.textWidth(name))
                local age = math.floor(source.secondsAgo) .. " 秒前"
                if source.stale then
                    graphics.text(3, 2 * (top + i) - 1, name .. padding .. age .. "  過時", 0xFF0000)
                else
                    graphics.text(3, 2 * (top + i) - 1, name .. padding .. age)
                end
            end
        end

        renderer.update()
        return currentConfigWindow
    end
    return configure
end

return setConfigure
