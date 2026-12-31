# OC API 參考（GTNH 2.9.2）

版本：OpenComputers 1.12.71-GTNH、GT5U 5.09.54.277、Computronics 1.9.13-GTNH、GTNHLib（master）、OpenOS 1.7.5、Lua 5.3。

## 原始碼出處

方法清單照各 repo 的 `@Callback`（`doc` 字串就是簽名）抽出；`direct = true` 的不佔 tick，其他每次呼叫佔 1 tick。查新方法時在 GTNewHorizons 組織搜尋 `@Callback`。

| 簡稱 | repo（tag） | 路徑 |
| --- | --- | --- |
| OC | GTNewHorizons/OpenComputers（1.12.71-GTNH） | 元件 `src/main/scala/li/cil/oc/server/component/`；整合 `src/main/scala/li/cil/oc/integration/`（`appeng/`、`gregtech/`、`vanilla/`）；預設設定 `src/main/resources/application.conf`、`Settings.scala` |
| CT | GTNewHorizons/Computronics（1.9.13-GTNH） | `src/main/java/pl/asie/computronics/integration/gregtech/gregtech5/`；設定 `reference/Config.java` |
| GT | GTNewHorizons/GT5-Unofficial（5.09.54.277） | `MTEMultiBlockBase.java` 的 `getInfoData()`；字串 `resources/assets/gregtech/lang/en_US.lang`（中文 `zh_CN.lang`） |
| GTNHLib | GTNewHorizons/GTNHLib | `NumberFormatUtil.java`（`formatNumber`） |
| AE2 | GTNewHorizons/Applied-Energistics-2-Unofficial | `appeng/me/cache/CraftingGridCache.java`（挑 CPU） |
| OC（TPS 卡） | 同 OC | `server/component/TpsCard.scala`（見「tps_card」） |
| OG | OpenGlasses：**不在 GTNewHorizons 組織**（GTNH 用的是外部分支），方法只照舊程式與文件，沒對過原始碼 | — |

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
| OC 設定（預設值） | `misc.maxNetworkPacketSize` 8192、`misc.maxNetworkPacketParts` 8、`misc.maxWirelessRange` [16, 400]（T1、T2）、`misc.allowItemStackInspection` true（轉運器 `getAllStacks` 要它）、`misc.mfuRange` 16（0～128）、`debug.insertIdsInConverters` **false**（物品表的 `id`、`oreNames` 只在它開著時有；GTNH 整合包是開的，遊戲內讀得到 `oreNames`）。整合包可能改過，以 `config/opencomputers.cfg` 為準 | 原始碼（OC `application.conf`） |
| 物品表欄位 | OC `ConverterItemStack`：`name`、`label`、`damage`、`maxDamage`、`size`、`maxSize`、`hasTag`，有 lore／附魔才有 `lore`、`enchantments`；`id`、`oreNames` 只在 `insertIdsInConverters` 開時。AE 的物品（`AEStackFactory`）先走同一個轉換，再加 `isCraftable`，流體另有 `amount`（Long） | 原始碼（OC） |
| 流體表欄位 | `ConverterFluidStack`：`name`、`label`、`amount`、`hasTag`（`id` 同上）；槽資訊 `capacity`、`amount` | 原始碼（OC） |

## gt_machine、gt_batterybuffer（Computronics 的 GT5 驅動，經適配器）

程式裡經 `lib/components/gtMachine.lua` 讀（`read`、`state`、`coordinates`）。

出處：CT `DriverMachine.java`（元件 `gt_machine`）、`DriverBaseMetaTileEntity.java`（所有 GT 方塊）、`DriverDeviceInformation.java`、`DriverBatteryBuffer.java`（元件 `gt_batterybuffer`）。除了 `getSensorInformation` 都是 direct。

| 方法 | 回傳／用途 | 出處 | 狀態 |
| --- | --- | --- | --- |
| `getSensorInformation()` | 字串陣列（GT 的 `getInfoData()` 加 `getExtraInfoData()`）。**非 direct**，一次讀取只呼叫一次。行數隨狀態增減：一律用 `lib/utils/sensor.lua` 依關鍵字解析（LSC 的幾個欄位例外，見 `server/usecases/get-lsc-status.lua`）。各行格式見下面「感測資訊格式」 | CT `DriverDeviceInformation` | 遊戲內 |
| `hasWork()` | 是否在做配方 | CT `DriverMachine` | 遊戲內 |
| `isWorkAllowed()`、`setWorkAllowed(bool)` | 允許運作開關；`setWorkAllowed` 每 tick 上限 256 次、下一 tick 才生效 | CT `DriverMachine` | 遊戲內 |
| `getWorkProgress()`、`getWorkMaxProgress()` | 進度（tick） | CT `DriverMachine` | 遊戲內 |
| `isMachineActive()` | 多方塊機器上 GT 在 MTEMultiBlockBase 設 `setActive(mMaxProgresstime > 0)`，等同 `hasWork()`。沒有時退回 `hasWork()` | CT `DriverMachine` | 原始碼 |
| `getName()` | metaName；不是 GT 機器回 `nil, "not a GregTech machine"` | CT `DriverMachine` | 原始碼 |
| `getCoordinates()` | **三個數字 `x, y, z`**（機器方塊的世界座標）。Computronics 設定 `gregtech` 分類的 `GregtechMachineCoordinates`（預設 true）關掉時什麼都不回。`server/machines.lua` 每台每次開機問一次，表或三個數字都收 | CT `DriverMachine`、`reference/Config.java` | 原始碼 |
| `getEUStored()`、`getEUMaxStored()`、`getSteamStored()`、`getSteamMaxStored()`、`getEUInputAverage()`、`getEUOutputAverage()`、`getOwnerName()` | 所有 GT 方塊的電力、蒸汽、平均輸入輸出、擁有者 | CT `DriverBaseMetaTileEntity` | 原始碼 |
| `getBatteryCharge(slot)`、`getMaxBatteryCharge(slot)` | 電池箱某格電池的 EU | CT `DriverBatteryBuffer` | 原始碼 |
| `getEUCapacity()`、`getStoredEU()`、`getAverageElectricInput()`、`getAverageElectricOutput()`、`getOutputVoltage()`、`getOutputAmperage()`、`getInputVoltage()`、`getSteamCapacity()`、`getStoredSteam()`、`getStoredEUString()`、`getEUCapacityString()` | OC 自己的 GT 驅動，元件名 `gt_energyContainer`（平均是最近 5 tick）；`*String` 給超大數值 | OC `integration/gregtech/DriverEnergyContainer.java` | 原始碼（只在模擬物件用過） |
| `getStoredEU()`、`getEUCapacity()`、`getStoredEUString()`、`getEUCapacityString()` | 元件名 **`LSC`**（OC 的 LSC 驅動；數值夾在 Long 上限，字串版不夾）。Daedalus 目前用 `gt_machine` 的感測資訊讀 LSC | OC `integration/gregtech/DriverLSC.scala` | 原始碼 |
| 輸入倉內容 | `gt_machine` 讀不到輸入倉；OC 只有 ME 輸入匯流排／倉（`me_inputbus`、`me_inputhatch`：`getConfiguration(slot)`、`setConfiguration`、`getAutoPull` 等，只是設定）與輸出匯流排／倉（`outputbus`、`outputhatch`：`getFilter`、`setFilter`）的驅動，都讀不到一般輸入倉的內容，要在輸入倉旁接轉運器 | OC `integration/gregtech/DriverMEInputHatch.scala`、`DriverOutputBus.scala`、`DriverOutputHatch.scala` | 遊戲內＋原始碼 |

### 感測資訊格式（`getSensorInformation`，多方塊機器）

出處：GT `MTEMultiBlockBase.getInfoData()`。每行用 `translateToLocalFormatted` 組，**語言是伺服器端的語言**（GT 語言檔），所以要同時認英文與簡中；`§x` 是顏色碼。

| 行 | en_US | zh_CN | 什麼時候有 |
| --- | --- | --- | --- |
| 進度 | `Progress: §a%s§r s / §e%s§r s` | — | 一律 |
| 儲電 | `Stored Energy: §a%s §rEU / §e%s §rEU` | — | 一律 |
| 耗電 | `Currently uses: §c%s §rEU/t` | `大概功率: §c%s §rEU/t` | 只在 `getActualEnergyUsage() > 0` |
| 問題數 | `Problems: §c%s` | `问题: §c%s` | 一律 |
| 效率 | 編碼字串 `GT5U.multiblock.scanner.efficiency\數字`（不翻譯） | 同左 | 只在 > 0；數字是 `mEfficiency / 100`，即**百分比**（100 = 滿效率） |

- 數字由 GTNHLib `formatNumber` 排版：依伺服器語言加千分位（英文、中文用 `,`；俄文、法文等用空格或不換行空格），**1 兆（1e12）以上改成科學記號**。`sensor.lua` 目前只去掉逗號：語言用空格分位或耗電超過 1 兆 EU/t 時會讀錯（2.9.2 一般情況碰不到；遇到再改成去掉所有非數字字元）。
- 其他行（擁有者、`mei`／`mrv` 等）依機器而定，不要依賴行號。

## AE2：me_controller、me_interface、fluid_interface

- **只有 `me_controller`（轉接器貼 ME 控制器）有網路方法**；`me_interface`、`fluid_interface` 只有介面設定方法；轉接器接 P2P 只會出現 `aemultipart`。（遊戲內）
- 一律經 `lib/utils/me.lua` 的 `me.get(方法名)` 取元件，不要直接 `component.me_interface`。
- 原始碼出處：OC `integration/appeng/NetworkControl.scala`（網路方法、Craftable、Cpu、CraftingStatus；除了 `is*EventSubscription` 都**不是 direct**，每次 1 tick）；AE2 行為看 AE2 `CraftingGridCache.java`。
- 物品表（`getItemInNetwork`、`getItemsInNetwork`、`getStack`、`finalOutput`、CPU 的物品清單）都經 OC 同一個物品轉換（`AEStackFactory.convert` → `ConverterItemStack`）：`name`、`label`、`damage`、`size`、`isCraftable` 等（見「共通限制」的物品表欄位）。**`oreNames` 只在 OC 設定 `debug.insertIdsInConverters = true` 時才有**（OC 預設 false；GTNH 2.9.2 整合包遊戲內讀得到 `oreNames`，使用者確認，所以整合包是開的）：自動補貨的型態分類靠它，讀不到時整份樣板退回純搜尋清單。
- AE2-NH 另有 `PartP2POpenComputers`（OC 的 P2P 通道，只轉送元件連線，本身沒有方法）。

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

`isDone`／`isCanceled` 只轉述 AE2 的 `CraftingLink`（rv3-beta-1104-GTNH），**可能兩個永遠是 false**，不能當唯一依據：
- OC 的 Craftable 不是網路上的機器，ME 網路重組時 `CraftingGridCache` 只把 CPU 那一側的 link 接到新網路，追蹤物件的 link 還綁在舊的 `CraftingLinkNexus`；舊網路不再 tick 就不會更新。
- `completeJob()` 只在成品交完的那一刻呼叫，還有沒推完的樣板就直接返回；之後 CPU 變閒也不會補標完成。

### CPU 物件（`getCpus()` 每筆的 `cpu`）

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `cancel()` | 取消這台目前的單（材料退回網路，網路放不下的留著，AE 每 tick 再試）；不忙時回 false、什麼都不做 | 遊戲內＋原始碼 |
| `isBusy()`、`isActive()` | 忙碌、已成形 | 遊戲內（方法存在） |
| `finalOutput()` | 這張單最後的產物（物品表）。**這台 CPU 要接合成監控器**，沒有回 `nil, "No crafting monitor"`；沒有目標成品回 `nil, "Nothing is crafted"`（監控器的 `getJobProgress()`；成品全部交出後也是這個。世界重載時 CPU 的 `done()` 讀回存檔後會更新監控器，不會誤報） | 原始碼／文件（回傳未 dump） |
| `activeItems()`、`pendingItems()`、`storedItems()` | 物品表陣列（`size`）。AE2 rv3-beta-1104-GTNH `CraftingCPUCluster.getModernListOfItem`：active = `waitingFor`（已推給機器、還沒交回；缺料模式缺的料也算）；pending = 每個樣板剩餘次數 × `getCondensedAEOutputs()`（含副產物）；stored = CPU 的 `inventory`（交回的中間產物進這裡，成品經 `injectItems` 直接送給下單的一方，不進這裡）。都不是 direct。程式經 `lib/components/aeCpu.lua` 讀 | 原始碼（回傳未 dump） |
| 卡單（成品交完、CPU 還忙） | `isBusy` = 還有沒推完的樣板或 `waitingFor` 不為空。成品交完時 `completeJob()` 若還有沒推完的樣板就直接返回：單子不結束，`finalOutput` 為 `Nothing is crafted`、active 為空、stored 留著材料、CPU 一直忙碌，`cancel()` 才會退回。單已結束只是網路放不下時 `isBusy` = false，`cancel()` 無效、AE 自己每 tick 重試 | 原始碼（AE2 rv3-beta-1104-GTNH `CraftingCPUCluster`） |
| CPU 合成事件 | **沒有**：`network_item_changed` 只管 ME 庫存。要看每批進度只能輪詢 active／pending 的差值（合成計時模組） | 原始碼 |

### 下單行為（原始碼）

- `request` 是非同步的：另一條執行緒算計畫（`isComputing` = true），算完才在伺服器執行緒 `submitJob` 送到 CPU。剛下單時 `getCpus()` 裡那台 CPU 還是空閒。
- 指定 `cpuName`：取 CPU 清單裡**第一台**同名的（`collectFirst`，不看忙不忙），而且**不檢查允許模式**，「仅限玩家」的也會被用。那台忙或放不下時 `submitJob` 回 null，`hasFailed` = `true, "request failed (missing resources?)"`。
- 不指定 `cpuName`：AE 自己挑。條件：已成形、空閒、可用容量放得下；機器（OC）來源不用「仅限玩家」（ONLY_PLAYER）的，玩家來源不用「仅限自動」（ONLY_NONPLAYER）的。`prioritizePower = true` 時協處理器多的優先，再來容量大的，再依名稱；`false` 時反過來，協處理器少、容量小（放得下）的優先（自動補貨 v1.94 起用 `false`，照 AE2FC 等級維持器）。找不到可用的 CPU 一樣是 `"request failed (missing resources?)"`。
- 缺料也是 `"request failed (missing resources?)"`（有問號）：AE2 rv3-beta-1104-GTNH 的 `CraftingJobV2` 缺料時由 `SimulateMissingItemResolver` 假裝有料（`context.wasSimulated = true`），計畫照樣算完、future 不取消；OC 接著 `submitJob`，`isSimulation()` 為 true 就回 null。所以這句分不出缺料還是沒 CPU，自動補貨看那一輪的 CPU 是不是全忙來分（原始碼，2027-01-01）。
- 計畫算到一半出錯（`simulateFor` 例外或 FAILURE）時 future 被取消：`"request failed (missing resources)"`（沒有問號）。
- 自動補貨的做法（不指定 CPU、認出 AE 挑的 CPU 來做逾時取消）寫在 CLAUDE.md「自動補貨」。

## 轉運器 transposer

出處：OC `server/component/Transposer.scala`，方法來自 `traits/WorldInventoryAnalytics`、`WorldTankAnalytics`、`WorldFluidContainerAnalytics`、`InventoryTransfer`、`FluidContainerTransfer`。`side` 是 OC 的 sides 數字。

| 方法 | 回傳／用途 | 狀態 |
| --- | --- | --- |
| `getAllStacks(side)` | `ItemStackArrayValue`（userdata）：呼叫它本身（`v()`）逐格回傳物品表、`v.getAll()` 回傳整個陣列、`v.count()`、`v.reset()`。空格是空表。OC 設定 `misc.allowItemStackInspection` 關掉時回 `nil, "not enabled in config"`。程式有退路（逐格 `getStackInSlot`，最多 32 格） | 原始碼（OC `ItemStackArrayValue.java`，未 dump） |
| `getStackInSlot(side, slot)` | 物品表（欄位見「共通限制」），空格回 nil；同樣受 `allowItemStackInspection` 限制 | 原始碼 |
| `getInventorySize(side)`、`getInventoryName(side)`、`getSlotStackSize(side, slot)`、`getSlotMaxStackSize(side, slot)` | 格數、名稱、單格數量 | 原始碼 |
| `getFluidInTank(side[, tank])` | 不給 tank：每個槽一個表的陣列；給 tank：單一表（槽資訊 `capacity`、`amount`，有流體時加流體表欄位）。沒有流體槽回 `nil, "no tank"`；同樣受 `allowItemStackInspection` 限制 | 原始碼（未 dump） |
| `getTankLevel(side[, tank])`、`getTankCapacity(side[, tank])`、`getTankCount(side)` | 流體量、容量、槽數 | 原始碼 |
| `transferItem(來源面, 目的面[, 數量[, 來源格[, 目的格]]])` | 回傳搬了幾個 | 原始碼 |
| `transferFluid(來源面, 目的面[, 數量[, 來源槽]])` | 回傳 `是否成功, 搬的量`；出錯是 `nil, 原因`。來源槽從 **0** 起算（`getFluidInTank` 的陣列從 1），指到空槽會丟錯。搬完讓整台電腦停住「搬的量 ÷ 速率 − 0.05」秒，所以大量流體要分批 | 原始碼（未 dump） |
| `getFluidTransferRate()` | 流體速率 L/秒（非 direct）。依轉運器的等級／流體調節器，沒有時是 OC 設定 `transposerFluidTransferRate`（預設 16,000） | 原始碼（未 dump） |
| 編程電路板 | `gregtech:gt.integrated_circuit`，輸入匯流排最後一格，不算「有東西」 | 未核對 |

## 淨水廠（gt_machine 貼在主控或單元上）

出處：GT5U 5.09.54.277 `multi/purification/` 的 `getInfoData`、`LoaderMetaTileEntities`，Computronics 的 `getName()`；全部未在遊戲內 dump。解析在 `lib/components/purification.lua`。

- `getName()`（metaName）：主控 `multimachine.purificationplant`；T1～T8 `multimachine.purificationunit` 接 `clarifier`、`ozonation`、`flocculator`、`phadjustment`、`plasmaheater`、`uvtreatment`、`degasifier`、`extractor`。
- `setWorkAllowed(開)` 下一 tick 才生效；機器自己停機也會把 `isWorkAllowed()` 變成 false。
- 主控一輪 2,400 tick，結束與下一輪開始在同一 tick：`hasWork()` 可能一直是 true，要看 `getWorkProgress()` 變小。
- 感測資訊是 `翻譯鍵\\參數\\參數`，參數帶 § 顏色碼。沒有 Problems／Currently uses 那幾行。`GT5U.infodata.` 之後的鍵：

| 鍵 | 參數 |
| --- | --- |
| `purification_unit_base.linked_at`／`.not_linked` | 主控 x、y、z |
| `purification_unit_base.success_chance` | 即時成功率 %，只在週期中有 |
| `parallel.current` | 並聯，週期結束重設成 1 |
| `purification_unit_flocculation.consumed` | 流體名稱、已吃 L（T3） |
| `purification_unit_ph_adjustment.ph` | pH（T4） |
| `purification_unit_plasma_heater.temperature`、`.heating_cycles` | K、完成的循環（T5） |
| `purification_unit_uv_treatment.lens_swaps`、`.lens_requested`、`.removed_too_early` | 換片次數、要求的鏡片（伺服器重開後那一輪沒有）、太早拿走（T6） |
| `purification_unit_degasser.control_signal`、`.output_multiplier`、`.fluid_inserted` | 二進位訊號（不補零）、倍率、已放的量與流體名稱；最後 4 行是各位元狀態，含 OK／NOT OK（T7） |
| `pubp.catalyst_entry`、`pubp.quark_combination` | 序號、觸媒（顏色碼：上 9、下 d、奇 e、魅 a、底 b、頂 c）；找到了沒（§a Yes／§c No）（T8） |

- 流體內部名稱是材料名稱轉小寫：`grade1purifiedwater`～`grade8purifiedwater`、`ozone`、`polyaluminiumchloride`、`hydrochloricacid_gt5u`、`supercoolant`、`helium`、`neon`、`krypton`、`xenon`；電漿 `plasma.` 開頭、熔融 `molten.` 開頭。
- 物品（`gregtech:gt.metaitem.03`）：活性碳濾網 32233；觸媒 32235 上、32236 下、32237 奇、32238 魅、32239 底、32240 頂。氫氧化鈉粉推定是 `gregtech:gt.metaitem.01` 的 2685。

## tps_card（TPS 卡，OC 本體）

出處：OC（1.12.71-GTNH）`src/main/scala/li/cil/oc/server/component/TpsCard.scala`（元件）、`integration/opencomputers/DriverTpsCard.scala`（卡槽）；物品 `oc:tpsCard`，中文名「TPS卡」。元件名 `tps_card`，插在電腦或伺服器的卡槽（不是適配器）。所有方法**都不是 direct**，每次呼叫佔 1 tick。tick 時間是 Minecraft 伺服器最近 100 tick 的平均（`worldTickTimes`／`tickTimeArray` 取平均 × 1e-6），單位毫秒。Daedalus 用 `lib/components/tpsCard.lua`。狀態：原始碼（未在遊戲內 dump）。

| 方法 | 回傳 | 備註 |
| --- | --- | --- |
| `getTickTimeInDim([維度 id])` | 毫秒（數字） | 不給參數 = 卡所在的維度。維度沒載入時 Java 端空指標丟錯，要 `pcall` |
| `getOverallTickTime()` | 毫秒 | 整台伺服器（所有維度加起來的一個 tick） |
| `convertTickTimeIntoTps(毫秒)` | TPS | `1000 / 毫秒`，最高 20。Daedalus 在 Lua 自己算，省一次呼叫 |
| `getAllTickTimes()` | 表 [維度 id] = 毫秒 | 已載入的維度 |
| `getAllDims()` | 表 [維度 id] = 名稱 | |
| `getNameForDim(維度 id)` | 名稱 | 沒載入回 `nil, "Dimension not loaded: id"` |
| `getOverallTileEntitiesLoaded()`、`getOverallChunksLoaded()`、`getOverallEntitiesLoaded()`、`getOverallDimsLoaded()` | 數字 | 全伺服器的 TE、區塊、實體、維度數 |
| `getChunksLoadedForDim(維度 id)` | 數字 | |
| `getEntitiesListForDim(維度 id)`、`getTileEntitiesListForDim(維度 id)` | 表 [Java 類別名] = 數量 | 實體多時表很大 |
| `getCoordinatesForEntityClassInDim(類別名, 維度 id)` | 座標清單 | 卡沒綁玩家時回 `nil, "Access denied"` |

讀不到「這台在哪個維度」的 id（沒有直接的方法）；要名稱只能先 `getAllDims()` 再對。

## 其他元件

| 元件 | 方法 | 狀態 |
| --- | --- | --- |
| gpu（OC `GraphicsCard.scala`；除了 `bind`、`setResolution`、`setDepth`、`setViewport` 都是 direct） | `bind`、`getScreen`、`get/setResolution`、`maxResolution`、`getDepth`（1／4／8）、`get/setForeground`、`get/setBackground`、`set`、`fill`、`allocateBuffer`、`freeBuffer`、`freeAllBuffers`、`get/setActiveBuffer`、`getBufferSize`、`bitblt`、`setPaletteColor` | 原始碼／文件 |
| modem（OC `NetworkCard.scala`、`WirelessNetworkCard.scala`） | `open(port)`、`close([port])`（不給 port 全關）、`isOpen(port)`（direct）、`send(位址, port, ...)`、`broadcast(port, ...)`（成功回 true）、`isWireless()`、`isWired()`、`maxPacketSize()`、`get/setWakeMessage`；無線另有 `getStrength`、`setStrength`。上限見「共通限制」的 OC 設定 | 原始碼 |
| redstone（OC `RedstoneVanilla.scala` 等） | `getInput([side])`、`getOutput([side])`（direct；不給 side 回傳各面的表）、`setOutput([side,] 值 或 表)`（回傳舊值）、`getComparatorInput(side)`、`get/setWakeThreshold`；bundled 有 `get/setBundledInput/Output` | 原始碼 |
| navigation（OC `UpgradeNavigation.scala`） | `getPosition()`（三個數字；超出地圖範圍回 `nil, "out of range"`）、`getFacing()`、`getRange()`、`findWaypoints(範圍)` | 原始碼 |
| MFU（多方塊升級，OC `UpgradeMF.scala`） | 裝在適配器上，綁定 `misc.mfuRange`（整合包 16 格）內、同一維度的遠端方塊，轉送那個方塊的驅動（例如遠處的 `gt_machine`）；超出範圍或換維度就斷 | 原始碼 |
| glasses（OpenGlasses，見出處「OG」） | `getBindPlayers`、`removeAll`、`removeObject(id)`、`addQuad`、`addTriangle`、`addTextLabel`、`addFloatingText`；物件 `setColor`、`setAlpha`、`setPosition`、`setVertex`、`setText`、`setScale`、`set3DPos`、`getID`。`addFloatingText` 的 `set3DPos` 是相對於眼鏡終端方塊的座標（終端世界座標讀不到，HUD 設定頁手填）；字級與行距未在遊戲內核對 | 原始碼／文件 |
| hologram（全像投影機） | `clear`、`set(x, y, z, 色號)`（座標 1 起算：x、z 1～48，y 1～32；direct，每 tick 256 次）、`fill`、`setScale`（0.333～T1 3／T2 4；1 倍是 3×2×3 格）、`setTranslation`、`setPaletteColor(1～3, 色)`（T1 一色、T2 三色）、`setRotation`、`setRotationSpeed(速度, x, y, z)`（**只有 T2**，T1 回 false）、`getDimensions`。用在 `tools/hologram-logo.lua` | 原始碼（tag 1.12.71-GTNH 的 `Hologram.scala`、`application.conf`） |
| internet | `internet.request(url, nil, 標頭)`（setup.lua 查 releases） | 原始碼／文件 |

## OpenOS

- `event.timer(秒, 函式, 次數)` 回傳 id，`event.cancel(id)` 停止；計時器只在 `event.pull`／`os.sleep` 時觸發。
- `event.listen` 的回呼出錯時 OpenOS 呼叫 `event.onError`（`lib/graphics/renderer.lua` 有覆寫），主迴圈不會停。
- `filesystem.get(路徑)` 回傳該路徑所在硬碟的元件 proxy（和掛載點）；proxy 的 `spaceTotal()`、`spaceUsed()` 是位元組數（OC 的 filesystem 元件方法；`setup.lua` 用來判斷下載中文名稱前的剩餘空間）。（原始碼／文件，未 dump）
- `computer.uptime()`、`computer.freeMemory()`、`computer.totalMemory()`、`computer.shutdown(重開)`。
- `computer.getDeviceInfo()`：[位址] = {class, description, product, ...}。主機狀態用 `class == "processor"` 的 `product`（照 OC 原始碼是 "FlexiArch 2 Processor" 這類）算 CPU／APU 階數與元件上限（8／12／16）。（原始碼／文件，未 dump）
