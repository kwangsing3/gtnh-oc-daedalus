# Daedalus 開發與維護說明

給開發者（和 AI）的細節。玩家用的說明在 [README](../README.md)；維護規則在 [`CLAUDE.md`](../CLAUDE.md)。

- [寫模組](#寫模組)
- [模組的運作細節](#模組的運作細節)
- [硬體與接線的細節](#硬體與接線的細節)
- [設定選項](#設定選項)
- [尚未實作](#尚未實作)
- [建置方式](#建置方式)
- [開發循環](#開發循環)

# **寫模組**

新模組一律用新介面（`interface = 2`），照抄範例 `modules/tools/powerControl.lua`。介面的完整說明在 `core/runtime.lua` 開頭。

## 骨架

```lua
local myModule = {interface = 2, interval = 5}   --interval：runtime 每幾秒呼叫 update（0 或 nil = 每圈）

local context, config, saveConfig

function myModule.init(ctx)                      --啟用時一次
    context = ctx
    config, saveConfig = ctx:config("myModuleConfig", {enabled = true})
end

function myModule.update(ctx, now)               --每 interval 秒
    local data = ctx:data()                      --區網連線上一次成功的資料，可能是 nil
    if ctx:throttle("slow", 60) then             --比 interval 更慢的工作
        --……
    end
    ctx:publish({count = 3})                     --回報給 Main（數字先取整）
end

function myModule.stop(ctx) end                  --停用或程式結束時（選用）

return myModule
```

## ctx 有什麼

| 方法 | 用途 |
| --- | --- |
| `ctx:config(名稱, 預設值)` | 讀 `settings/<名稱>`，缺的鍵用預設值補；第二個回傳值 `save()` 存回去。不要自己 `io.open` |
| `ctx:throttle(名稱, 秒)` | 每個名稱每幾秒最多回傳一次 true，取代自己記 `computer.uptime()` |
| `ctx:server()` | 區網連線模組（`feed`、`isMain`、`getPowerAddress`…），沒啟用時 nil；舊介面的檔案用 `require("core.runtime").serverModule()` |
| `ctx:data()` | 區網連線上一次成功的資料 |
| `ctx:component(位址[, mock])` | 元件 proxy，找不到回傳 nil、不丟錯 |
| `ctx:publish(資料)` | 模組回報（`report.publish(模組路徑, 資料)`） |
| `ctx:on(事件, fn)`、`ctx:every(秒, fn)` | 監聽與計時器，停用時自動清掉；回呼出錯只標這個模組 |
| `ctx.state`、`ctx.flags` | 共用狀態（只讀）、開關旗標 |

## 規則

- 錯誤不用自己吞：`init`、`update`、`stop`、`ctx:on`／`ctx:every` 的回呼都由 runtime 包 `pcall`，出錯只在主選單把這個模組標成「錯誤」，主流程照跑。會出錯的元件呼叫照樣包 `pcall`，讀不到時就略過這一輪。
- 主選單直接呼叫的 `configure`、`windowButton`、`monitorView`、`getStatus`、`getProblem` 照舊寫在模組表上。只有啟用（`init` 跑過）的模組才會被呼叫，所以可以用 `init` 存下的 `context`。
- 讀元件經元件存取層 `lib/components/`（例如 GT 機器用 `gtMachine.read(proxy)` 拿解析好的讀值，不自己呼叫 `getSensorInformation`）。新元件照 `gtMachine.lua` 的寫法加一個檔案：開頭寫方法、回傳與出處，錯誤往外丟給呼叫端 `pcall`。
- 新的元件方法先查 `.claude/skills/pre-push-check/reference/oc-gtnh-2.9.2.md`，並把方法名加進 `api-methods.txt`。
- 模組自己開的畫面（`windowButton` 開的編輯頁、監控頁）要跟著玩家操作加快刷新時，用 `lib/utils/interaction.lua`：刷新節流改成 `interaction.due(狀態表, 平常秒數)`（有新操作馬上回 true，操作後 10 秒內每 3 tick 一次），畫面開啟時 `interaction.setForeground(名稱, tick 函式)`、關閉時 `interaction.clearForeground(名稱)`。只登記正在顯示的那個畫面，背景的工作不要用它。
- 監控面板用 `lib/graphics/panelKit.lua` 的畫筆，只用傳進來的 gpu 畫。
- 模組要放進主選單，加到 `configuration/menu.lua` 的 `groups`。

# **模組的運作細節**

## **主伺服器**（`server/`）

- 輪詢這台電腦接到的 GT 多方塊機器，取得狀態（運作中／閒置／停機／故障／找不到）、問題數量、進度、效率與耗電。
- 機器多時分批輪流讀，每次主迴圈讀 8 台（`constants.machineReadsPerUpdate`）。是否運轉用 `isMachineActive()`，元件沒有這個方法時才用 `hasWork()`。
- 機器讀值（問題數、耗電、效率、LSC 維修狀態）依關鍵字找行解析，對應 GTNH 2.9.2 的新格式；讀取出錯時沿用上一次的狀態，不會讓主程式停掉。
- 同時有有線和無線網卡時，每張網卡都會收送；用 T1 無線網卡時範圍只有 16 格。
- 設定中可指定這台是不是「主伺服器」。不是主伺服器的電腦，在機器狀態改變時送 `local_multiblock_statuses` 給主伺服器；主伺服器收到後轉成 HUD 通知。
- 可指定一台電力緩衝（LSC 或電池箱），讀取儲電量、容量、輸入輸出，並送 `local_power_status` 給主伺服器。
- **子主機回報：** 心跳帶這台啟用了哪些模組；各模組用同一種格式（`module_report`）送自己的資料，只送平均值或有變化的數字，每 5 分鐘才整包重送一次。主伺服器依主機名稱分開存（`server.getModuleReports()`），超過 90 秒沒收到就標成過時。
- **多層轉送：** 子主機找不到主伺服器時（例如無線網卡不在範圍內），會找範圍內已連上主伺服器的其他子主機當上層，選到主伺服器跳數最少的；也可以在「設定」的「指定上層主機」填主機名稱。中間的主機不拆內容，加一跳往上送，主伺服器仍依原始主機名稱記。每則轉送帶跳數上限（8）與編號，重複或繞圈的會被丟掉；上層沒回應時自動重新找。非主伺服器的「主伺服器」設定頁會顯示目前的上層。
- 電量百分比會記成歷史，存到 `settings/power-history`。程式有讀取歷史的介面（`server.getPowerHistory`），但目前沒有畫面使用它。
- 接上新的 GT 機器或路徑點時，會用 modem 詢問定位機器人取得座標，並把機器加入已知清單。
- 多台主機之間用 port `0x575`（`machineStatusPort`）通訊。

## **HUD**（`hud/`）

> v1.95 起（機器資訊規格）：眼鏡畫面先不放任何卡，下面的電力顯示、工具列、通知、流體顯示都不畫（程式碼留在 `hud/`，之後要再接回來）；眼鏡只投影機器資訊到每台機器上方，而且只在 Main 畫。

- **機器投影（`hud/machineLabels.lua`）：** 每台有座標的機器上方浮著兩行字：名稱＋狀態（運轉綠、閒置黃、停機灰、維修／卡住紅），下面是近 1 小時忙碌率與平均 EU/t。資料是 Main 的 feed（含子主機的機器），每 2 秒更新，只有文字或位置變了才改。
  - 機器座標：設定裡有座標（舊的定位機器人流程）就用它，否則向機器問一次 `getCoordinates()`（每次開機一次）。子主機的機器座標跟著機器狀態送到 Main。
  - OpenGlasses 的浮空物件座標是相對於眼鏡終端方塊的，OC 讀不到終端自己的座標，所以每個眼鏡終端要在 HUD 設定頁手填終端座標。
- 以下是 v1.94 以前的眼鏡卡片（目前停用）：
- **電力顯示：**
  - 目前儲電、容量、百分比、即時輸入輸出 EU/t。
  - 依速率推算充滿或耗盡的時間。
  - 電力緩衝停機或需要維護時會標示。
  - 偵測到無線電網時，改顯示 5 分鐘與 1 小時的平均值，以及無線電網的儲電量。
  - 在主伺服器上可以分開看每台主機的電力：每副眼鏡在設定選「電力來源」，可選「全部加總」、某一台主機，或「輪流顯示」（每 10 秒換一個）。長條上方會標出目前顯示的來源；過時的來源以紅字標示「過時（N 秒前）」，加總會排除過時的來源並註明幾台過時。
- **工具列：** 遊戲內時間（第幾年第幾天）與現實時間。
- **通知：** 機器停機或需要維護時跳出通知，恢復後自動消失。
- **流體顯示：** 用長條顯示 ME 網路中選定流體的存量與最大值。最大值是程式記錄的歷史最高值。流體從 ME 控制器（`me_controller`）讀取。

## **電力控制**（`modules/tools/powerControl.lua`）

- 依電力緩衝的電量百分比控制紅石，用來開關發電機。
  - 低於「啟動門檻」時，六面輸出紅石 15。
  - 高於「停止門檻」時關閉。
- 門檻用 0.00–1.00 表示。
- 新介面的範例模組（`interface = 2`、`interval = 5`）：runtime 每 5 秒呼叫一次 `update`；讀不到電量（還沒讀到、容量 0）時這一輪不動紅石；出錯由 runtime 標成模組錯誤（以前自己吞掉錯誤，看不出來）。紅石 I/O 用 `ctx:component` 取，存檔裡的位址找不到時不再在載入時丟錯。

## **機器顯示**（`modules/displays/machineDisplay.lua`）

- 在 OC 螢幕上開一個「機器」畫面，可以在格線上放多張機器小卡。
- 每張小卡顯示：
  - 機器名稱、進度條、目前／總秒數
  - 故障、已停機、找不到等狀態
  - 10 分鐘忙碌率（例如「忙85%」），卡住時顯示「卡住」
- 資料來自同一台電腦上的主伺服器模組。
- **忙碌率：** 每台記 1 分、10 分、1 小時三個指數移動平均值，不存歷史取樣、不存檔；取樣共用主伺服器原本的讀取，不額外呼叫機器。
  - 卡住＝輸入倉或輸入匯流排有東西、機器允許運作卻不運轉，持續超過「卡住門檻」（預設 60 秒，避開換配方的空檔）。需要接轉運器才能判斷，沒接的機器不會標卡住。卡住不算忙碌。
  - 太久沒讀到的機器（拆掉、離線、找不到）超過「清除統計」時間（預設 60 分鐘）自動刪掉統計。
  - 統計結果透過子主機回報送到主伺服器。

## **注魔**（`modules/infusion/`）

> 目前列在「規劃中」，不能啟用、不載入：注魔用 ME 直接接紅石鐘控制，不需要 OC（使用者決定）。程式碼保留，以下是原本的運作方式。舊存檔啟用過的注魔在載入時略過。

- 在 ME 子網路中找出符合的注魔樣板。
- 確認源質足夠、而且有空閒的合成 CPU 後，把材料放上祭壇並開始注魔，完成後取出成品。
- 目前只支援一座祭壇、一台轉運器；ME 網路從 ME 控制器讀取。

## **自動補貨**（`modules/tools/autostocker.lua`）

**基本運作：**
- 在「自動補貨」畫面列出 ME 網路所有可合成的樣板，可以替每個物品設定要維持的數量。物品以 `英文名稱|damage|內部名稱` 區分（v1.94 起；舊的 `英文名稱|damage` 開機後自動轉換一次，見 CLAUDE.md「自動補貨」）。
- 補貨只查有設定目標量的項目：用內部名稱＋damage 直接向 ME 要那一個樣板（同名的不同物品不會抓錯）、查那一項的數量，不掃整個 ME，每輪查 10 項。查不到樣板的項目 5 分鐘後再試。
- 存量加上製作中的數量低於目標的 95% 時，就下單補到目標數量（留 5% 的緩衝，避免一點點落差就反覆下單）。

**合成 CPU：**
- 照 AE2FC 等級維持器的做法：下單不指定 CPU，交給 AE 挑放得下的最小那台；沒有空閒的 CPU 就等下一輪（10 秒）。
- 下單前掃一遍所有 CPU：同一個物品已經在任何 CPU 上合成（玩家手動下的也算）就不下，世界存檔、重開機後也不會重複。
- 保留給玩家的 CPU：在遊戲裡把那台 CPU 設成「仅限玩家」，AE 就不會拿它做自動補貨的單（舊的「保留CPU」設定已拿掉）。
- 每輪從清單的下一項開始檢查，某項一直失敗不會拖住後面的項目。
- 卡住：認出的那台 CPU 剩餘數量「卡住取消(分)」分鐘（預設 20，0 = 不取消）沒變就取消並記一筆；認不出是哪台 CPU 時只提示手動取消。

**多台主機（`modules/tools/autostockerLease.lua`）：**
- 同一個 ME 網路只有一台主機下單。負責的主機每 10 秒在 port `0xA57` 廣播 `autostocker_claim`（網路代號、主機名稱）；剛啟用的主機先聽 21 秒，聽到就待命，沒聽到才負責；待命的主機 35 秒沒聽到就接手。兩台同時負責時主機名稱較小的留下。
- 待命時清單與說明分頁顯示「待命」與負責的主機名稱，仍會追蹤自己先前下的單，但不再下新單；確認期間顯示「確認中」。
- 判斷是不是同一個 ME：OC 沒有 ME 網路 ID，元件位址每台主機也不同，所以用 `getCpus()` 的 CPU 清單當指紋（每台的名稱、容量、並行處理器數，排序後串起來），指紋相同就是同一個網路。CPU 都沒取名、規格又相同時，兩個不同的 ME 可能撞到同一個指紋；給 CPU 取名就能避免。讀不到 CPU 清單時這台暫不下單。容量與並行處理器數的欄位名稱（`storage`、`coprocessors`）還沒在遊戲內核對。
- 廣播只到得了收得到的網卡（同一條有線網路或無線範圍內），不經主伺服器轉送；兩台主機名稱相同時無法分辨。

**啟動與容錯：**
- 開機就讀目標量並開始補貨，不必先開畫面，也不必先讀完整份樣板清單。
- 編輯畫面的樣板清單在第一次開畫面時讀取，讀完快取到 `/home/NIDAS/settings/autostockerPatterns`，之後開畫面直接用快取。
  - 讀取在背景進行，不會卡住主程式：HUD、補貨與其他畫面照常運作。畫面會提示樣板正在讀取，可以先離開，晚點再回來看；底部顯示進度（已讀／總數）。讀完才更新清單並存檔，還在畫面上就直接刷新。
  - 先用 `getItemsInNetwork({isCraftable = true})` 一次拿回所有可合成物品，通常很快（遊戲內實測可用，1100 個可合成物品）。
  - 這個呼叫出錯、沒有回傳，或回傳的物品沒有 `isCraftable` 欄位時，改成逐個樣板讀取，右側紀錄會寫一行說明。逐個讀取每個樣板至少 1 tick，每次主迴圈只處理 5 個，樣板多或 TPS 低時要好幾分鐘。
  - 背景讀取靠主程式執行，要先按「執行」，讀取才會進行。
- 新增或移除樣板後，按畫面底部的「重新讀取樣板」更新清單，同樣在背景讀取；讀取中再按不會重複開始。
- 讀樣板不再等所有 CPU 空閒；舊版會一直等到全部 CPU 閒下來才顯示。
- 「自動下單」可以關閉下單。關閉時，仍會追蹤已下的單和做逾時取消。
- ME 與 CPU 的呼叫都包在 `pcall` 裡，出錯只記一筆，程式繼續跑。
- 找不到 ME 控制器時，不會讓主程式停掉，會顯示接線提示，並每分鐘重試一次。

## **流體選擇**（`modules/displays/fluidSelector.lua`）

- 列出 ME 網路中的流體（從 ME 控制器 `me_controller` 讀取），替每副眼鏡挑選要在 HUD 顯示哪些流體、以什麼順序顯示。
- 可調整：名稱與數量的縮放、文字顏色、寬度、長條高度與位置。

## **合成計時**（自動補貨的一部分，`modules/tools/autostocker/craftTiming.lua`）

- 不是獨立模組：啟用自動補貨就會跑，由 `modules/tools/autostocker.lua` 的 `update` 呼叫並包 `pcall`，錯誤經自動補貨的 `getProblem()` 標在主選單，補貨照常。畫面是自動補貨底部的「合成計時」頁。
- 回報代號與存檔沿用獨立模組時的 `modules.tools.craftTiming`、`settings/craftTimingConfig`；代號由 `lib/utils/report.lua` 的 `companions` 跟著自動補貨啟用。舊存檔裡啟用的合成計時載入時略過（`configuration/menu.lua` 的 `mergedModules`）。
- 元件呼叫在 `lib/components/aeCpu.lua`，差值與批次佇列在 `modules/tools/autostocker/craftTracker.lua`，面板是 `lib/graphics/craftPanel.lua`（panelKit）。
- 沒有 CPU 合成事件，只能輪詢差值：每「輪詢間隔」（預設 5 秒）一輪，`getCpus()` 一次，列出忙碌的 CPU（最多「最多追蹤CPU」台，預設 8）；之後每 0.5 秒讀一台的 `activeItems`、`pendingItems`（各 1 tick），新的單另讀一次 `finalOutput`。一輪約 0.05 秒 + 每台 0.1 秒的 tick，台數多時一輪變長，每台的精度 ≈ max(輪詢間隔, 一輪實際時間)，畫面上的「精度」是兩次讀同一台最久隔多久。
- 每個物品：投料 = pending 減少的量；交回 = 投料 − active 增量（active 多出來的也當投料）。投料進佇列（數量、時刻），交回先進先出抵銷，一筆抵完就是一批，耗時 = 交回 − 投料。同一次輪詢裡投的好幾批併成一筆（只看得到總數）。開始監看前就在機器裡的量不知道投料時刻，交回時不算。
- 成品：CPU 有接合成監控器時用 `finalOutput` 標「成品」；沒接時成品混在列表裡（`storedItems` 不讀：交回的中間產物常常馬上被下一批用掉，看不出來，又多 1 tick）。
- 缺料模式下缺的料也在 active 裡，會一直顯示在途。
- 清掉：CPU 變閒、換了一台（名稱／容量／協處理器）就結束那張單，摘要放進「最近完成」（最多 6 張、「保留完成」分後丟掉）。每張單最多 60 個物品、每個物品佇列最多 32 筆；只存統計，不存每批歷史，不存檔。
- 卡單自動清空（`autoPurge`，預設開；`checkStuck`）：成品已交完但還有沒推完的樣板時，AE 不結束那張單，材料一直留在 CPU 裡。`finalOutput` 回 `Nothing is crafted` 且 `storedItems` 有東西、`activeItems` 為空、`storedItems` 完全沒變，三項連續 120 秒（至少 3 次讀值）才 `cancel()`。沒接合成監控器的 CPU 標「無法判斷卡單」，不取消。`activeItems` 用同一輪的讀值，為空時才多讀 `finalOutput`，沒有成品時才再讀 `storedItems`（各 1 tick）。只看有追蹤的 CPU（「最多追蹤CPU」以內）。面板上方留最近 3 筆紀錄（時間、CPU、退回幾種），不存檔；取消失敗經 `getProblem()` 標在主選單。
- 補貨判斷卡住時也會讀認出的 CPU 的 pending／active／stored，那幾台每輪多讀幾次。

## **淨水廠**（`modules/tools/purification.lua`）

規格是 Claude Doc「淨水廠模組規格：閾值調度＋八級投料」；數字照 GT5U 5.09.54.277 原始碼，還沒在遊戲內實測。

| 檔案 | 內容 |
| --- | --- |
| `modules/tools/purification.lua` | 元件讀寫、每秒一輪的流程、驗收、事件、回報 |
| `purification/cycle.lua` | 一台主控的週期：start／adopt／decide（90%）／check（95%）／finish／abort |
| `purification/scheduler.lua` | 決定點的調度：門檻、同級分配、電力 |
| `purification/materials.lua` | 原料名稱、每級的轉運器路徑、一輪用量 |
| `purification/feeders/t1.lua`～`t8.lua` | 各級投料狀態機，一台單元一個實例；介面寫在 `feeders/common.lua` 開頭 |
| `purification/form.lua`、`editor.lua`、`remote.lua` | 設定頁：內容（跑模組的那台產生）、畫面、經 Main 的請求 |
| `lib/components/purification.lua`、`transposerFeed.lua` | 元件存取層 |
| `lib/graphics/purificationPanel.lua` | 監控面板，只用回報資料 |

- `cycle`、`scheduler`、`materials`、`feeders` 不碰元件，輸入輸出都是表。
- 用 `interval = 1` 的 `update`，不用 `ctx:every`：主選單「暫停」時 `update` 會停、計時器不會。
- 轉運器搬流體時整台電腦停住「量 ÷ 速率」秒，所以每批最多 0.9 秒的量，建議用專用子主機。T2、T3 的轉運器低於 32,000 L/s 時設定頁標紅。
- 存檔 `settings/purificationConfig`。執行狀態不存檔（重開機中途接手）；例外是單元的 `manual`，否則重開機後會把玩家手動關掉的單元又打開。

## **礦物處理**（`modules/tools/OreProcessing.lua`）

- 每隔「讀取間隔」（預設 60 秒）讀一次 ME 子網路的全部物品，在背景分批分類，不卡住主程式。請接礦物專用的子網路，不要接主 ME。
- 依礦物辭典分類各階段（礦石、粗礦、粉碎、洗淨、離心礦石、含雜粉、洗淨粉），畫面列出各階段的數量與占全部礦物的比例。各礦物（材料）的比重已拿掉：回到主網時一律是 0（使用者決定）。物品有 `oreNames` 時用它，沒有時用英文名稱判斷。
- 在設定頁勾選哪些已知機器是礦物處理機器，畫面列出每台的狀態、需要維修的項目數與耗電（EU/t），以及總耗電；讀值共用主伺服器的讀取。
- 統計結果透過子主機回報送到主伺服器。
- 舊版的轉運器分送礦石功能已移除（要找回可看 git 歷史），舊設定檔 `settings/oreFilters`、`settings/oreAddr` 不再使用。


# **硬體與接線的細節**

> **查 ME 網路要把適配器貼在 ME 控制器旁。** 遊戲內實測，只有 ME 控制器（`me_controller`）提供查網路的方法（樣板、物品、流體、源質、合成 CPU）：
> - 普通 ME 接口（`me_interface`）、AE2FC 二合一接口（`fluid_interface`）只有介面設定的方法，讀不到網路。
> - 適配器接在 P2P 通道上只會出現 `aemultipart`，也讀不到網路。
>
> 自動補貨、HUD 流體顯示、流體選擇、注魔都從 ME 控制器讀；找不到時才退回 `me_interface`。都讀不到時不會讓主程式停掉：自動補貨會顯示接線提示，流體顯示則略過。

> **讀輸入倉內容要用轉運器。** 控制器旁適配器的 `gt_machine` 元件沒有讀輸入倉內容的方法，OC（GTNH 版）也只有 ME 輸入倉、輸出匯流排、輸出倉的驅動，沒有一般輸入匯流排的。所以要把轉運器貼在輸入匯流排或輸入倉旁，用 OC 纜線接到電腦。匯流排裡的編程電路板不算「有東西」；ME 庫存型的輸入匯流排／輸入倉只顯示設定的幽靈物品，請在設定頁把那台轉運器切成「ME庫存（不讀）」。一台機器有多個輸入倉時，每個都要一台轉運器。在「機器顯示」的設定頁替每台轉運器填機器名稱（和主伺服器設定的機器名稱相同），選輸入倉在哪一面；選單會列出每一面接的方塊名稱，方便核對。設定存在 `settings/transposers`。轉運器只讀內容不搬東西，清空輸入倉／輸出倉之後由另外規劃的巡檢模組負責。
## **其他程式**

- **定位機器人**（`location-robot/`）：在裝有導航升級的機器人上執行時，`init.lua` 會自動改跑這支程式。
  - 第一次要輸入機器人自己的座標。
  - 之後回應伺服器對路徑點座標的詢問，讓伺服器記下機器位置。
  - 需要導航升級和網路卡。
- **平板**（`tablet/`）：可以回報自己與路徑點的座標，並讓玩家輸入機器名稱。伺服器端對應的流程（`server/usecases/add-tablet-machine.lua`）目前沒有被呼叫，實際上用不到。
- **任務板**（`modules/tools/taskboard.lua`）：獨立腳本，不在主選單裡，要手動執行。可以管理分類與任務。
- **微控制器腳本**（`modules/microcontrollers/`）：`biovat.lua`、`quantumshield.lua` 是給微控制器單獨燒錄的小腳本，沒有接進主程式。

# **設定選項**

在主選單底部按「全域設定」，或在模組詳情面板選「設定」分頁。

## **系統**

- 主機名稱：回報給主伺服器（ME 主機）時用的來源名稱，多台同類主機（例如兩台礦物處理主機）靠它分辨。沒設定時用電腦位址的前 8 碼；按「儲存設定」或「儲存」後存檔，重開機仍保留。只能輸入英數字與半形符號。
- 指定上層主機：子主機找不到主伺服器時要經由哪台轉送。「無」表示自動選跳數最少的；填主機名稱時，那台有回應就用它，沒回應時仍自動選。
- 配色：主色、強調色、邊框色可以個別設定，也支援自訂顏色。
- 螢幕解析度。
- 主螢幕：選擇連接到電腦的螢幕中，哪一台作為主螢幕。
- 自動執行：電腦開機後是否立即執行程式。
- 多重投放（Multicasting）：是否讓所有連接的螢幕顯示相同畫面。
- 開發者模式：顯示除錯資訊，例如已配置的記憶體；檢查更新時也會看 `dev-` 開頭的 tag 與 master 最新的開發版（見 README 的「[更新](../README.md#更新)」）。

## **主伺服器**

- 這台電腦是否為系統中的中央伺服器，也就是連接電力緩衝、控制眼鏡的那一台。
- 選擇連接的機器中，哪一台作為電力緩衝。
- 有接電力緩衝的非主伺服器，每秒把自己的電力回報給主伺服器一次；主伺服器依主機名稱分開記錄，自己有接時也算一個來源。
- 回報來源（只在主伺服器顯示）：列出每台回報主機的名稱、最後收到回報是幾秒前，超過 90 秒沒收到就標成「過時」；按「重新整理」更新。非主伺服器每 30 秒會送一次心跳。這份紀錄不存檔，主伺服器重開機後從頭記起。

## **HUD**

- 眼鏡持有者的名稱。
- 機器投影（開／關）。
- 終端座標 X／Y／Z：眼鏡終端方塊的世界座標（F3 看），投影以它為原點；沒填不投影。
- 投影高度(格)：標籤在機器上方幾格，預設 2。
- 投影字級：預設 10（＝ OpenGlasses 縮放 0.1）。
- 只有 Main 會畫；子主機啟用 HUD 時清單顯示「子主機」。

## **電力控制**

- 控制電力的紅石元件。
- 開啟、關閉發電機的門檻值。
- 判斷用的電量：這台電腦自己有接電力緩衝就用自己的；主伺服器沒接時，用所有未過時來源的加總。

## **機器顯示**

- 記錄忙碌率／EU（開／關）：同一次取樣也算平均 EU/t（1 分、10 分、1 小時），機器面板每台那一行顯示近 1 小時的值（黃字）
- 取樣間隔(秒)：每台多久取一次樣，預設 5
- 清除統計(分)：多久沒讀到就刪掉統計，預設 60
- 卡住門檻(秒)：輸入倉有東西卻不運轉多久算卡住，預設 60
- 轉運器清單：機器名稱、輸入倉那一面、類型（一般／ME庫存）

## **自動補貨**

- 自動下單（開／關）
- 卡住取消(分)：CPU 剩餘數量多久沒變算卡住，預設 20（0 = 不取消）
- 每次下單(%)
- 最多佔用CPU
- 合成計時（同一頁下半，存在 `settings/craftTimingConfig`）：
  - 輪詢間隔(秒)：2–60，預設 5
  - 最多追蹤CPU：1–32，預設 8
  - 保留完成(分)：1–1440，預設 30
  - 卡單自動清空（啟用／停用）：預設啟用

## **礦物處理**

- 讀取間隔(秒)
- 勾選礦物處理機器

# **尚未實作**

以下是規劃中的功能，目前程式**還沒有**：

- 各規劃區的分區用電統計。
- 監控牆與面板尺寸（下一段）。
- 補貨的其他規則：
  - 只用名為 `AUTO` 的合成 CPU
  - 下單失敗後的冷卻
  - 電量低時暫停大量補貨
- 把資料送到遊戲外，以及網頁端輪詢下單。

# **建置方式**

本專案不需要編譯。「建置」就是把程式打包成 `NIDAS.tar`，再讓遊戲內的 `setup` 下載解開。

## **打包**

由 GitHub Actions 打包（`.github/workflows/`）：

- **`CI-master`**（`master-release.yml`）：
  ```shell
  tar -cvf NIDAS.tar .shrc --exclude-from=tar-exclude.txt *
  ```
  打包完上傳成正式 Release 的 `NIDAS.tar`。
- **`CI-test`**（`test-release.yml`）：
  - 同樣打包 `NIDAS.tar`，但沒有加入 `.shrc`。
  - 另外把 `modules/` 底下每個資料夾各打成一個 `.tar`。
  - 上傳到 `auto-release-<分支名>` 預先發行版。
- **`CI-delete`**（`delete-release.yml`）：刪除分支時，刪掉對應的 `auto-release-<分支名>` Release 與 tag。

`tar-exclude.txt` 排除 `*.tar`、`.gitignore`、`.github`、`*.md`、`*.png`、`*.gif`、`*.py`、`settings`、`music`。`*` 本來就不含點開頭的檔案，所以只有 `.shrc` 要另外指定加入。

本機手動打包時，在 repo 根目錄執行同一行 `tar` 指令即可。

## **發佈的觸發方式**

- **推 tag（`auto-release*` 以外）才會產生正式 Release**，由 `CI-master` 執行。它的觸發條件只寫了 `tags-ignore: auto-release*`，沒有寫 `branches`，所以推 `master` 不會發正式版。
- **推 `master` 會更新開發版**：`CI-dev`（`.github/workflows/dev-build.yml`）先跑 Lua 檢查，過了才打包 `NIDAS.tar`、`NIDAS-tablet.tar`、`item-names.txt`，刪掉舊的再建同一個預先發行版 `auto-release-master`（tag 指向這次的 commit）。內文的 `daedalus-version=` 是那個 commit 的 `nidas_version`。開發者模式（`setup dev`、主選單檢查更新）把它當成 `master-<版本>@<commit 前 7 碼>`，只看它、不看任何 tag；和已裝的版本比，數字相同時開發版比 tag 新，commit 不同就算有新版。檢查沒過就不更新，留著上一份；刪掉與建好之間的幾秒下載會失敗，舊版不受影響。
- 發佈步驟：
  1. 在 `master` 上調高 `nidas_version.lua` 的版本號（主選單顯示用），並推上去。
  2. 再推 tag：正式版用 `v1.67` 這種一般 tag；開發版用 `dev-` 開頭，例如 `dev-1.67`、`dev-1.67.1`。

  遊戲內的更新檢查查的是 Release 的 tag，不是 `master` 上的 `nidas_version.lua`。
- `dev-` 開頭的 tag 會發成**預先發行版**，也不會被標成 latest，所以正式版使用者（`setup`、`releases/latest`）不會裝到。其他 tag 發成正式版並標成 latest。
- 版本依 tag 裡的數字逐段比較：`1.66` 比 `1.65` 新，`1.66.1` 比 `1.66` 新；但 `1.7` 會被當成比 `1.66` 舊（7 < 66），小版號請維持兩位數。數字相同時，一般 tag 比 `dev-` tag 新（`v1.67` 比 `dev-1.67` 新）。
- `CI-test` 在推 `master` 以外的分支時執行。
- 會發佈的 workflow（CI-master、CI-dev、CI-test、CI-delete）都使用 repo secret `RELEASE_SECRET`。

## **遊戲內安裝（`setup.lua`）**

在 OC shell 執行 `setup`，可以加參數：

| 參數 | 安裝的版本 |
|---|---|
| 無或 `latest` | 最新的正式版（一般 tag）；查不到時（例如 GitHub API 次數用完）退回 `releases/latest` |
| `dev` 或 `staging` | master 最新的開發版 `auto-release-master`，不看 tag；API 查不到代號時照樣從固定網址下載，記成 `master-<版本>@unknown` |
| 其他（例如 `v1.66`、`dev-1.67`） | 指定的 tag：`releases/download/<tag>/NIDAS.tar` |
| `query`、`query dev` | 不安裝，只回傳查到的 tag（主選單檢查更新用） |

tag 從 GitHub 的 releases API 查（未登入每小時 60 次，以 IP 計），正式版略過草稿、預先發行版、`dev-` 與 `auto-release-*`。需要網際網路卡。

安裝流程。任何一步失敗都會停下、在畫面上顯示原因，而且**不會**重新開機：

1. 下載 `tar` 程式到 `/bin`、說明檔到 `/usr/man`，確認 `/bin/tar.lua` 真的拿到。
2. 把新版下載並解開到暫存的 `/home/NIDAS_new/`，確認以下檔案都在、而且不是空檔。到這一步為止，舊安裝完全沒動：
   - `init.lua`、`setup.lua`
   - `nidas_boot.lua`、`nidas_profile.lua`、`nidas_version.lua`
3. 把舊安裝的 `settings`、`.git`、`.vscode`、`README.md` 等檔案複製進新版。
4. 換版本：
   - 舊版先改名成 `/home/NIDAS_old/`，新版再改名成 `/home/NIDAS/`。
   - 新版改名失敗時，把舊版換回來。
5. 複製 `.shrc` 到 `/home/.shrc`、`setup.lua` 到 `/home/setup.lua`。
6. 最後才換開機檔：`nidas_boot.lua` 取代 `/lib/core/boot.lua`，`nidas_profile.lua` 取代 `/etc/profile.lua`。
   - 換之前先用 `loadfile` 確認新檔能載入，並把舊檔備份成 `.bak`。
   - 換的時候先寫成 `.new` 並核對大小，再換名蓋上。
   - 任何一步失敗都從備份還原；profile 失敗時，開機檔也一併還原。
7. 全部成功才刪除 `/home/NIDAS_old/`，然後重新開機。

> 原作者的 `test`／`dev` 參數對應 `v-1`、`v0` 兩個 tag，本 repo 沒有，已改成上表的查法；`test` 不再有特別意義，會被當成 tag 名稱。

# **開發循環**

1. **在電腦上改程式。** 遵守 `CLAUDE.md` 的規則，例如遊戲內文字、寬度計算、`/home/NIDAS` 路徑等。
2. **確認換行是 LF。** 根目錄的 `.gitattributes` 已經把 `.lua`、`.shrc` 等檔案固定成 LF，一般不用特別處理。想確認時可以執行：
   ```shell
   git ls-files --eol "*.lua"
   ```
   每一行都應該是 `i/lf w/lf`（空檔是 `i/none`）。
3. **把程式放進遊戲內的 OC 電腦。** 擇一：
   - **直接複製到存檔（最快）。** OC 硬碟在存檔裡對應一個資料夾：
     ```text
     <Minecraft 實例>/saves/<世界名稱>/opencomputers/<硬碟位址>/home/NIDAS/
     ```
     - 硬碟位址可以在遊戲內用 `df` 或 `ls /mnt` 查到。
     - 複製後在遊戲內重新開機，不要覆蓋 `settings/`。
     - OC 預設會把檔案寫入暫存在記憶體裡（設定檔的 `filesystem.bufferChanges`）。世界開著時從外部改檔，可能讀不到，或被遊戲寫回蓋掉；最穩的做法是先離開世界再複製。
   - **用遊戲內 `wget` 抓單一檔案。** 適合只改一兩個檔：
     ```shell
     wget -f https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/<分支>/<檔案路徑> /home/NIDAS/<檔案路徑>
     ```
   - **用 Release 安裝整包。** 推非 `master` 分支會產生 `auto-release-<分支名>` 預先發行版，正式版則照「發佈的觸發方式」推 tag。
4. **在遊戲內實測。** 至少確認：
   - 畫面排版（中文字寬）
   - 存檔讀寫
   - 改到的模組實際運作

   機器讀值、物品名稱這類字串，要先在遊戲內 dump 核對。
5. **commit。** 使用 Conventional Commits（`feat:`、`fix:`、`docs:` 等），訊息用繁體中文。
6. **push。** 推到 GitHub，不要 force push 已推送的歷史。
7. **發佈。** 在 `master` 上調高 `nidas_version.lua` 並推上去，再推 tag 產生 Release（見「發佈的觸發方式」）。

## 物品中文名稱（`data/item-names.txt`）

- 發佈：不放進 `NIDAS.tar`（`tar-exclude.txt` 排除），`CI-master` 另外把它附在 Release（`item-names.txt`）；`setup.lua` 開始時先刪掉舊的、換上新版並刪掉舊版之後，硬碟剩 900 KB 以上才下載，失敗或不夠就略過（照舊顯示英文）。放在 tar 裡時安裝包 1.5 MB，安裝時舊版＋tar＋解開的新版同時佔空間，2 MB 硬碟會出現 `not enough space`（dev-1.78）。
- 自動補貨的樣板清單、補貨編輯、其他主機的清單顯示中文名稱，搜尋中英文都可以；對不到的保留英文。執行時由 `lib/utils/itemNames.lua` 只查需要的名稱（檔案約 850 KB，整份讀進記憶體放不下），在模組 `update` 裡每次讀 300 行。
- 檔案分三段：`@prefixes` GT 前綴樣式（`%s Ingot`）、`@materials` GT 材料、`@names` 逐項物品名稱。GT 材料物品用前綴＋材料組出來；材料的英文名稱和物品上的寫法不同時（例如 `Raw Silicon`）就對不到。
- 重新產生（GTNH 更新後）：
  1. 從 GTNewHorizons/GTNH-Translations 下載 `zh_CN/` 與 `daily-history/` 底下的語言檔（`*.lang`，略過 `betterquesting` 任務書），各放一個新目錄，每個目錄寫 `map.tsv`（每行：本機檔名<TAB>原始路徑）。
  2. `python -I docs/item-names.py <zh 目錄> <en 目錄> data/item-names.txt`
- 簡轉繁用 `docs/item-names.py` 裡的字表（`PAIRS`）與詞表（`PHRASES`，一對多的字照詞改，例如「复合」→「複合」「恢复」→「恢復」），不用外部套件（使用者決定）；「硅」維持原字。看到轉錯的字就改這兩個表再重新產生。
