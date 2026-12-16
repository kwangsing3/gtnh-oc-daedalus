# OC API 參考（GTNH 2.9.2）

版本：OpenComputers 1.12.71-GTNH、GT5U 5.09.54.277、Computronics 1.9.13-GTNH、OpenOS 1.7.5、Lua 5.3。

狀態欄：
- **遊戲內**：已在 GTNH 2.9.2 遊戲內 dump 或實測過。
- **原始碼／文件**：照模組原始碼或官方文件，沒在遊戲內 dump。
- **未核對**：照舊程式或猜測，用之前要先在遊戲內 dump（CLAUDE.md「核對資料」）。

新增方法時：在這裡補一列（含出處與狀態），並把方法名加進 `api-methods.txt`。

## 共通限制

| 項目 | 規則 | 狀態 |
| --- | --- | --- |
| modem 封包 | 資料最多 8 個參數、總大小 8192 bytes（`modem.maxPacketSize()`）。一律經 `lib/utils/modems.lua` 送：送前檢查，超過就不送並回傳 false。大的表先用 `report.chunkTable()` 分段。 | 原始碼／文件 |
| 網卡 | `component.modem` 只是主要網卡。所有網卡都開 port，廣播每張都送，回覆用收到訊息的那張（事件第 2 個參數）。T1 無線網卡範圍 16 格。 | 原始碼／文件 |
| direct 呼叫 | 非 direct 的方法每次呼叫佔 1 tick（例如 `getSensorInformation`），一次讀取只呼叫一次。 | 原始碼／文件 |
| 文字寬度 | 中文字佔 2 格：用 `unicode.wlen`／`gui.textWidth`、`gui.truncate`。 | 遊戲內 |

## gt_machine、gt_batterybuffer（GT5U 的 OC 驅動，經轉接器）

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `getSensorInformation()` | 字串陣列。2.9.2 格式已變、行數隨狀態增減：一律用 `lib/utils/sensor.lua` 依關鍵字解析，不用固定行號（LSC 的幾個欄位例外，見 `server/usecases/get-lsc-status.lua`）。非 direct。 | 遊戲內 |
| `hasWork()` | 是否在做配方 | 遊戲內 |
| `isWorkAllowed()`、`setWorkAllowed(bool)` | 允許運作開關 | 遊戲內 |
| `getWorkProgress()`、`getWorkMaxProgress()` | 進度（tick） | 遊戲內 |
| `getEUStored()`、`getEUMaxStored()`、`getEUCapacity()`、`getStoredEU()`、`getEUInputAverage()`、`getEUOutputAverage()`、`getAverageElectricInput()`、`getAverageElectricOutput()`、`getOutputVoltage()`、`getOutputAmperage()`、`getBatteryCharge(slot)`、`getMaxBatteryCharge(slot)` | 電力相關，電池箱與機器 | 原始碼／文件（部分只在模擬物件用過） |
| `getOwnerName()`、`getName()`、`getCoordinates()` | 擁有者、名稱、座標 | 原始碼／文件 |
| `isMachineActive()` | **Computronics 1.9.13-GTNH** 提供。多方塊機器上 GT 在 MTEMultiBlockBase 設 `setActive(mMaxProgresstime > 0)`，等同 `hasWork()`。沒有時退回 `hasWork()`。 | 原始碼／文件 |
| 輸入倉內容 | `gt_machine` 讀不到輸入倉；OC（GTNH）沒有一般輸入匯流排的驅動，要在輸入倉旁接轉運器。 | 遊戲內 |

## AE2：me_controller、me_interface、fluid_interface

- **只有 `me_controller`（轉接器貼 ME 控制器）有網路方法**；`me_interface`、`fluid_interface` 只有介面設定方法；轉接器接 P2P 只會出現 `aemultipart`。（遊戲內）
- 一律經 `lib/utils/me.lua` 的 `me.get(方法名)` 取元件，不要直接 `component.me_interface`。

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `getItemInNetwork({name=, damage=})` | 單一物品，精確查數量（自動補貨用這個，不掃整個 ME） | 遊戲內 |
| `getItemsInNetwork([filter])` | 物品清單。OC 端會轉換全部物品，很慢；只有礦物處理（專用子網路）與自動補貨的 `{isCraftable = true}` 快速讀法可用 | 遊戲內 |
| `allItems()` | 迭代器（注魔用） | 未核對 |
| `getCraftables([filter])` | Craftable 清單 | 遊戲內 |
| Craftable `getStack()` | 樣板產物。OC 1.12.24-GTNH 起從 `getItemStack()` 改名，舊名只當退路 | 原始碼／文件（回傳欄位未 dump） |
| Craftable `request(數量, 優先, CPU 名稱)` | 合成追蹤物件；回傳 nil（含 `nil, 錯誤訊息`）時要清掉快取 | 遊戲內 |
| 追蹤物件 `isDone()`、`isCanceled()` | 狀態。**OC 1.12.71-GTNH 沒有 `cancel`** | 遊戲內 |
| `getCpus()` | CPU 清單；每筆有 `name`、`busy`、`cpu`（`cpu.cancel()`、`cpu.finalOutput()`） | 遊戲內 |
| `getFluidsInNetwork()` | 流體清單 | 遊戲內 |
| `getAvgPowerInjection()`、`getAvgPowerUsage()`、`getIdlePowerUsage()`、`getStoredPower()`、`getMaxStoredPower()` | ME 網路電力（AE/t，儲存量為 AE）。自動補貨每 10 秒讀一次回報；方法不在時略過 | 原始碼／文件（AE2 的 OC 網路控制驅動；未 dump） |
| `getEssentiaInNetwork()` | 源質（Thaumic Energistics） | 未核對 |
| `getInterfacePattern(slot)` | **只有 me_interface 有**。注魔的 `find-matching-pattern.lua` 目前用 `me_controller` 的位址呼叫，要在遊戲內確認 | 未核對 |

## 轉運器 transposer

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `getAllStacks(side)` | 迭代器（`.getAll()`），回傳格式未 dump，程式有退路（逐格 `getStackInSlot`，最多 32 格） | 未核對 |
| `getStackInSlot(side, slot)`、`getInventorySize(side)`、`getInventoryName(side)` | 單格內容、格數、名稱 | 原始碼／文件 |
| `getFluidInTank(side)`、`getTankLevel(side)`、`getTankCapacity(side)` | 流體 | 未核對（格式未 dump） |
| `transferItem(來源面, 目的面, 數量, 來源格, 目的格)`、`transferFluid(...)` | 搬運 | 原始碼／文件 |
| 編程電路板 | `gregtech:gt.integrated_circuit`，輸入匯流排最後一格，不算「有東西」 | 未核對 |

## 其他元件

| 元件 | 方法 | 狀態 |
| --- | --- | --- |
| gpu | `bind`、`getScreen`、`get/setResolution`、`maxResolution`、`getDepth`（1／4／8）、`get/setForeground`、`get/setBackground`、`set`、`fill`、`allocateBuffer`、`freeBuffer`、`freeAllBuffers`、`get/setActiveBuffer`、`getBufferSize`、`bitblt`、`setPaletteColor` | 原始碼／文件 |
| modem | `open`、`close`、`isOpen`、`send(位址, port, ...)`、`broadcast(port, ...)`、`isWireless`、`maxPacketSize`、`setWakeMessage` | 原始碼／文件 |
| redstone | `setOutput(side 或 表)`、`getInput`、`setWakeThreshold` | 原始碼／文件 |
| navigation | `getPosition`、`findWaypoints(範圍)` | 原始碼／文件 |
| glasses（OpenGlasses） | `getBindPlayers`、`removeAll`、`addQuad`、`addTriangle`、`addTextLabel`、`addFloatingText`；物件 `setColor`、`setAlpha`、`setPosition`、`setVertex`、`setText`、`setScale`、`set3DPos`、`getID` | 原始碼／文件 |
| internet | `internet.request(url, nil, 標頭)`（setup.lua 查 releases） | 原始碼／文件 |

## OpenOS

- `event.timer(秒, 函式, 次數)` 回傳 id，`event.cancel(id)` 停止；計時器只在 `event.pull`／`os.sleep` 時觸發。
- `event.listen` 的回呼出錯時 OpenOS 呼叫 `event.onError`（`lib/graphics/renderer.lua` 有覆寫），主迴圈不會停。
- `filesystem.get(路徑)` 回傳該路徑所在硬碟的元件 proxy（和掛載點）；proxy 的 `spaceTotal()`、`spaceUsed()` 是位元組數（OC 的 filesystem 元件方法；`setup.lua` 用來判斷下載中文名稱前的剩餘空間）。（原始碼／文件，未 dump）
- `computer.uptime()`、`computer.freeMemory()`、`computer.totalMemory()`、`computer.shutdown(重開)`。
- `computer.getDeviceInfo()`：[位址] = {class, description, product, ...}。主機狀態用 `class == "processor"` 的 `product`（照 OC 原始碼是 "FlexiArch 2 Processor" 這類）算 CPU／APU 階數與元件上限（8／12／16）。（原始碼／文件，未 dump）
