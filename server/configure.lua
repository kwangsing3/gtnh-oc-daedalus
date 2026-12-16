-- Iport section

local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local gui = require("lib.graphics.gui")

--

local function setConfigure(server)
    local selectedMachineAddress = "None"
    local currentConfigWindow = {}
    local function configure(x, y, page)
        graphics.context().gpu.setActiveBuffer(page)

        --Rows relative to y (the menu's detail panel is not at the top of the screen).
        graphics.text(3, 2 * (y + 5) - 1, "機器：")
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
            gui.selectionBox(x + 15, y + 5, onActivation)
        end
        table.insert(
            currentConfigWindow,
            gui.smallButton(x + 10, y + 5, gui.displayValue(selectedMachineAddress), refreshAndOpenSelectionBox)
        )

        local _, ySize = graphics.context().gpu.getBufferSize(page)
        table.insert(currentConfigWindow, gui.bigButton(x + 2, y + tonumber(ySize) - 4, "儲存設定", server.save))
        local attributeChangeList = {
            {name = "主伺服器", attribute = "isMain", type = "boolean", defaultValue = false},
            {
                name = "電力緩衝",
                attribute = "powerAddress",
                type = "component",
                defaultValue = "None",
                componentType = {"gt_machine", "gt_batterybuffer"},
                nameTable = server.statuses.multiblocks
            },
        }
        gui.multiAttributeList(x + 3, y + 1, page, currentConfigWindow, attributeChangeList, server.serverData)

        if selectedMachineAddress ~= "None" then
            attributeChangeList = {
                {name = "機器名稱", attribute = "name", type = "string", defaultValue = nil}
            }
            gui.multiAttributeList(
                x + 3,
                y + 7,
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
                text, color = "上層：直接連上主伺服器", nil
            elseif status.mode == "relay" then
                text, color = "上層：經由 " .. tostring(status.parent) .. "（到主伺服器 " .. tostring(status.depth) .. " 跳）", nil
            end
            graphics.text(3, 2 * (y + 10) - 1, gui.truncate(text, 70), color)
        end

        --Overview of the computers reporting to this main server, by source name.
        if server.serverData.isMain and server.getSources then
            local top = y + 10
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
