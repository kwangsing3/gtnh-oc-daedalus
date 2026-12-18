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
| `getOwnerName()`、`getName()`、`getCoordinates()` | 擁有者、名稱、座標。`getCoordinates()` 給 AR 眼鏡投影用（`server/machines.lua` 每台每次開機問一次；回傳是三個數字還是 `{x, y, z}` 表未 dump，兩種都收） | 原始碼／文件 |
| `isMachineActive()` | **Computronics 1.9.13-GTNH** 提供。多方塊機器上 GT 在 MTEMultiBlockBase 設 `setActive(mMaxProgresstime > 0)`，等同 `hasWork()`。沒有時退回 `hasWork()`。 | 原始碼／文件 |
| 輸入倉內容 | `gt_machine` 讀不到輸入倉；OC（GTNH）沒有一般輸入匯流排的驅動，要在輸入倉旁接轉運器。 | 遊戲內 |

## AE2：me_controller、me_interface、fluid_interface

- **只有 `me_controller`（轉接器貼 ME 控制器）有網路方法**；`me_interface`、`fluid_interface` 只有介面設定方法；轉接器接 P2P 只會出現 `aemultipart`。（遊戲內）
- 一律經 `lib/utils/me.lua` 的 `me.get(方法名)` 取元件，不要直接 `component.me_interface`。
- 原始碼出處：GTNH OpenComputers 的 `src/main/scala/li/cil/oc/integration/appeng/NetworkControl.scala`（網路方法、Craftable、Cpu、CraftingStatus）；AE2 行為看 GTNH `Applied-Energistics-2-Unofficial` 的 `appeng/me/cache/CraftingGridCache.java`。
- 物品表（`getItemInNetwork`、`getItemsInNetwork`、`getStack`、`finalOutput`、CPU 的物品清單）都經 OC 同一個物品轉換（`AEStackFactory.convert`）：`name`、`label`、`damage`、`size`、`isCraftable`、`oreNames`（礦詞，遊戲內用過）等。

### 網路（me_controller）

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `getItemInNetwork(名稱[, damage[, nbt]])` 或 `getItemInNetwork({name=, damage=})` | 單一物品，精確查數量（自動補貨用這個，不掃整個 ME） | 遊戲內 |
| `getItemsInNetwork([filter])` | 物品清單。OC 端會轉換全部物品，很慢；只有礦物處理（專用子網路）與自動補貨的 `{isCraftable = true}` 快速讀法可用 | 遊戲內 |
| `getItemsInNetworkById(filter)` | filter 是物品 ID 陣列 | 原始碼／文件 |
| `allItems()` | 迭代器（注魔用） | 未核對 |
| `store(filter, 資料庫位址[, 起始格[, 數量]])` | 把符合的物品存進資料庫元件 | 原始碼／文件 |
| `getFluidsInNetwork()`、`getFluidInNetwork([名稱 或 detail])` | 流體清單 | 遊戲內（前者） |
| `getCraftables([filter])` | Craftable 清單。filter 比對樣板產物的物品表欄位；自動補貨用 `{name, damage}`（內部名稱，v1.94 起），查不到退回 `{label, damage}` 再比對 `getStack().name`（`{name}` 過濾在遊戲內尚未核對） | 遊戲內（label 過濾） |
| `getCraftable(detail, type)` | 單一 Craftable，沒有樣板回 nil | 原始碼／文件 |
| `getCpus()` | CPU 清單，每筆 `{name, storage, coprocessors, busy, cpu}`（`storage` 是可用容量）。**讀不到 CPU 的允許模式（仅限玩家／仅限自動）**。名稱可以重複、可以是空的 | 遊戲內 |
| `getAvgPowerInjection()`、`getAvgPowerUsage()`、`getIdlePowerUsage()`、`getStoredPower()`、`getMaxStoredPower()` | ME 網路電力（AE/t，儲存量為 AE）。自動補貨每 10 秒讀一次回報；方法不在時略過 | 原始碼／文件（未 dump） |
| `setItemEventSubscription(bool)`、`isItemEventSubscription()`、`setFluidEventSubscription(bool)`、`isFluidEventSubscription()` | 訂閱 `network_item_changed`／`network_fluid_changed` 事件 | 原始碼／文件 |
| `getEssentiaInNetwork()` | 源質（Thaumic Energistics） | 未核對 |
| `getInterfacePattern(slot)` | **只有 me_interface 有**。注魔的 `find-matching-pattern.lua` 目前用 `me_controller` 的位址呼叫，要在遊戲內確認 | 未核對 |

### Craftable（`getCraftables` 的每一項）

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `getStack()` | 樣板產物的物品表。OC 1.12.24-GTNH 起從 `getItemStack()` 改名，舊名只當退路 | 遊戲內 |
| `request([數量[, prioritizePower[, cpuName[, ignoreMissing[, lite]]]]])` | 回傳合成追蹤物件（CraftingStatus）；回傳 nil（含 `nil, 錯誤訊息`）時要清掉快取。見下面「下單行為」 | 遊戲內 |

### 合成追蹤物件（CraftingStatus，`request` 的回傳）

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `isComputing()` | AE 還在算合成計畫 | 遊戲內 |
| `hasFailed()` | `是否失敗, 原因`；沒失敗時原因是預設的 `"no link"`。**OC 1.12.71-GTNH 的 `save()`（世界存檔、區塊卸載）把還沒做完的單設成 `true, "no link"`**，單子其實還在跑：只信原因是 `request failed (…)` 的 | 遊戲內＋原始碼（tag 1.12.71-GTNH） |
| `isCanceled()` | `是否取消, 原因`；電腦卸載期間單子結束、結果不明時回 `true, "job lost"` | 遊戲內 |
| `isDone()` | `是否完成, 原因` | 遊戲內 |
| `cancel` | **沒有**（OC 1.12.71-GTNH）。要取消用 `getCpus()` 那台的 `cpu.cancel()` | 遊戲內 |

### CPU 物件（`getCpus()` 每筆的 `cpu`）

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `cancel()` | 取消這台目前的單；不忙時回 false | 遊戲內 |
| `isBusy()`、`isActive()` | 忙碌、已成形 | 遊戲內（方法存在） |
| `finalOutput()` | 這張單最後的產物（物品表）。**這台 CPU 要接合成監控器**，沒有回 `nil, "No crafting monitor"`；沒在做回 `nil, "Nothing is crafted"` | 原始碼／文件（回傳未 dump） |
| `activeItems()`、`pendingItems()`、`storedItems()` | 正在做、等著做、CPU 裡存的物品清單 | 原始碼／文件（回傳未 dump） |

### 下單行為（原始碼）

- `request` 是非同步的：另一條執行緒算計畫（`isComputing` = true），算完才在伺服器執行緒 `submitJob` 送到 CPU。剛下單時 `getCpus()` 裡那台 CPU 還是空閒。
- 指定 `cpuName`：取 CPU 清單裡**第一台**同名的（`collectFirst`，不看忙不忙），而且**不檢查允許模式**，「仅限玩家」的也會被用。那台忙或放不下時 `submitJob` 回 null，`hasFailed` = `true, "request failed (missing resources?)"`。
- 不指定 `cpuName`：AE 自己挑。條件：已成形、空閒、可用容量放得下；機器（OC）來源不用「仅限玩家」（ONLY_PLAYER）的，玩家來源不用「仅限自動」（ONLY_NONPLAYER）的。`prioritizePower = true` 時協處理器多的優先，再來容量大的，再依名稱；`false` 時反過來，協處理器少、容量小（放得下）的優先（自動補貨 v1.94 起用 `false`，照 AE2FC 等級維持器）。找不到可用的 CPU 一樣是 `"request failed (missing resources?)"`。
- 計畫算不出來（缺料等）時 future 被取消：`"request failed (missing resources)"`（沒有問號）。
- 自動補貨的做法（不指定 CPU、認出 AE 挑的 CPU 來做逾時取消）寫在 CLAUDE.md「自動補貨」。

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
| glasses（OpenGlasses） | `getBindPlayers`、`removeAll`、`removeObject(id)`、`addQuad`、`addTriangle`、`addTextLabel`、`addFloatingText`；物件 `setColor`、`setAlpha`、`setPosition`、`setVertex`、`setText`、`setScale`、`set3DPos`、`getID`。`addFloatingText` 的 `set3DPos` 是相對於眼鏡終端方塊的座標（終端世界座標讀不到，HUD 設定頁手填）；字級與行距未在遊戲內核對 | 原始碼／文件 |
| hologram（全像投影機） | `clear`、`set(x, y, z, 色號)`（座標 1 起算：x、z 1～48，y 1～32；direct，每 tick 256 次）、`fill`、`setScale`（0.333～T1 3／T2 4；1 倍是 3×2×3 格）、`setTranslation`、`setPaletteColor(1～3, 色)`（T1 一色、T2 三色）、`setRotation`、`setRotationSpeed(速度, x, y, z)`（**只有 T2**，T1 回 false）、`getDimensions`。用在 `tools/hologram-logo.lua` | 原始碼（tag 1.12.71-GTNH 的 `Hologram.scala`、`application.conf`） |
| internet | `internet.request(url, nil, 標頭)`（setup.lua 查 releases） | 原始碼／文件 |

## OpenOS

- `event.timer(秒, 函式, 次數)` 回傳 id，`event.cancel(id)` 停止；計時器只在 `event.pull`／`os.sleep` 時觸發。
- `event.listen` 的回呼出錯時 OpenOS 呼叫 `event.onError`（`lib/graphics/renderer.lua` 有覆寫），主迴圈不會停。
- `filesystem.get(路徑)` 回傳該路徑所在硬碟的元件 proxy（和掛載點）；proxy 的 `spaceTotal()`、`spaceUsed()` 是位元組數（OC 的 filesystem 元件方法；`setup.lua` 用來判斷下載中文名稱前的剩餘空間）。（原始碼／文件，未 dump）
- `computer.uptime()`、`computer.freeMemory()`、`computer.totalMemory()`、`computer.shutdown(重開)`。
- `computer.getDeviceInfo()`：[位址] = {class, description, product, ...}。主機狀態用 `class == "processor"` 的 `product`（照 OC 原始碼是 "FlexiArch 2 Processor" 這類）算 CPU／APU 階數與元件上限（8／12／16）。（原始碼／文件，未 dump）
