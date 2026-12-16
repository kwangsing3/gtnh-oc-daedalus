-- Import section

local flags = require("core.flags")
local component = require("component")

local findMatchingPattern = require("modules.infusion.find-matching-pattern")
local checkForMissingEssentia = require("modules.infusion.check-for-missing-essentia")
local getRequiredEssentia = require("modules.infusion.get-required-essentia")
local getFreeCPU = require("modules.infusion.get-free-cpu")
local me = require("lib.utils.me")

--

local function printIfDebug(...)
    if flags.debug then
        print(...)
    end
end

local function setCheckAndInfuse(namespace)
    -- TODO: Order missing essentia
    local hasWarnedAboutMissingEssentia = false
    local function warnAboutMissingEssentia(missingEssentia, label)
        printIfDebug("警告！源質不足" .. (label and "，無法製作 " .. label .. "！" or "！"))
        printIfDebug("缺少：")
        for essentia, amount in pairs(missingEssentia) do
            printIfDebug("  " .. essentia .. ": " .. amount)
        end
        printIfDebug()
        hasWarnedAboutMissingEssentia = true
    end

    local function emptyCenterPedestal()
        while namespace.infusionData.transposer.getStackInSlot(namespace.infusionData.centerPedestalNumber, 1) do
            namespace.infusionData.transposer.transferItem(
                namespace.infusionData.centerPedestalNumber,
                namespace.infusionData.outputSlotNumber
            )
            os.sleep(0)
        end
    end

    local request
    local function checkAndInfuse()
        -- 優先用 ME 控制器，沒有才退回 me_interface（見 lib/utils/me.lua）
        local meNet = me.get("getCraftables")
        if meNet == nil then
            printIfDebug("找不到 ME 控制器（me_controller），無法注魔。")
            for _, line in ipairs(me.hintLines) do printIfDebug(line) end
            return
        end
        if getFreeCPU(meNet.address) then
            local itemsInChest = {}
            -- Adds all items in the chest connected through the storage bus to the list
            for item in meNet.allItems() do
                if item.size > 0 then
                    table.insert(itemsInChest, item)
                end
            end

            local pattern = findMatchingPattern(itemsInChest, meNet.address)
            if pattern then
                local label
                for _, output in ipairs(pattern.outputs) do
                    if output.name then
                        label = output.name
                        break
                    end
                end

                local missingEssentia = checkForMissingEssentia(namespace.recipes[label] or {essentia = {}})
                if not namespace.recipes[label] or not missingEssentia then
                    local craftable = meNet.getCraftables({label = label})[1]
                    printIfDebug("正在製作 " .. label)
                    request = craftable.request()

                    local isCanceled, reason = request.isCanceled()
                    if isCanceled then
                        printIfDebug("請求已取消。若是如此，請清理你的祭壇")
                        printIfDebug(reason)
                        printIfDebug()
                        return
                    end

                    -- TODO: event-based, non-blocking code

                    -- Waits for an item to be in the center pedestal
                    local itemLabel
                    local item
                    while not itemLabel do
                        item =
                            namespace.infusionData.transposer.getStackInSlot(
                            namespace.infusionData.centerPedestalNumber,
                            1
                        )
                        itemLabel = item and item.label
                        os.sleep(0)
                    end

                    -- Starts the infusion
                    component.redstone.setOutput({15, 15, 15, 15, 15, 15})
                    component.redstone.setOutput({0, 0, 0, 0, 0, 0})

                    -- Checks for the required essentia on the first time the recipe is crafted
                    if not namespace.recipes[label] and not request.isCanceled() then
                        local inputs = {}
                        for _, input in ipairs(pattern and pattern.inputs or {}) do
                            -- Searches for input items in the pattern
                            if input.name then
                                table.insert(inputs, input.name)
                            end
                        end

                        namespace.recipes[label] = {
                            inputs = inputs,
                            essentia = getRequiredEssentia(component.blockstonedevice_2.address)
                        }
                        namespace.save()

                        missingEssentia = checkForMissingEssentia(namespace.recipes[label])
                        if missingEssentia then
                            warnAboutMissingEssentia(missingEssentia, label)

                            emptyCenterPedestal()

                            printIfDebug("已從中央基座取出 " .. itemLabel .. "。抱歉產生了咒波。")
                            printIfDebug("請手動取消製作。")
                            printIfDebug()
                            return
                        end
                    end

                    -- TODO: event-based non-blocking code

                    -- Waits for the item in the center pedestal to change
                    while itemLabel == item.label do
                        item =
                            namespace.infusionData.transposer.getStackInSlot(
                            namespace.infusionData.centerPedestalNumber,
                            1
                        ) or {}
                        os.sleep(0)
                    end

                    emptyCenterPedestal()

                    if request.isDone() then
                        printIfDebug("完成")
                    else
                        printIfDebug("糟糕……")
                        printIfDebug("已從基座取出 " .. itemLabel .. "。")
                        printIfDebug("但 ME 系統中 " .. label .. " 的製作仍在進行。")
                        printIfDebug("請手動取消製作。")
                        printIfDebug("你是否使用了假物品？")
                    end
                    printIfDebug()
                    hasWarnedAboutMissingEssentia = false
                else
                    if not hasWarnedAboutMissingEssentia then
                        warnAboutMissingEssentia(missingEssentia, label)
                    end
                end
            else
                hasWarnedAboutMissingEssentia = false
            end
        end
    end
    return checkAndInfuse
end

return setCheckAndInfuse
