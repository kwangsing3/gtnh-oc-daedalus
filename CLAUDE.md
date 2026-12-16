# Daedalus 維護規則

回覆與文件一律使用繁體中文。

## 專案

- Daedalus：GTNH 2.9.2 的 OpenComputers（OC）基地監控程式。
- Fork 自 [S4mpsa/NIDAS](https://github.com/S4mpsa/NIDAS)，授權為 GPLv3。
  - 保留 `LICENSE.md`，公開發佈時必須維持 GPLv3。
- 合併原作者更新時，透過 `upstream` remote（指向 S4mpsa/NIDAS）取得，不要改寫已推送的歷史（不 force push、不 rebase 已推送的提交）。

## 換行

- 所有 `.lua` 一律使用 LF 換行，否則 OC 會報錯。
- 由根目錄的 `.gitattributes` 固定成 LF（`*.lua`、`.shrc`、`*.txt` 等），不受各人 `core.autocrlf` 設定影響，不用另外提醒；新增會被遊戲讀取的文字檔類型時，記得加進 `.gitattributes`。

## 遊戲內安裝路徑

- 安裝路徑寫死為 `/home/NIDAS`，出現在：
  - `init.lua` 的 `package.path`
  - `.shrc`
  - `setup.lua` 的 `workDir`
  - 各模組的 settings 讀寫（`/home/NIDAS/settings/...`）與 `nidas_boot.lua`
- 要改路徑就全部一起改，不可只改一部分。

## 發佈

- 發佈方式：推 tag（`auto-release*` 以外）才產生正式 Release（`NIDAS.tar`），由 `CI-master` 執行；推 `master` 不會發佈。`CI-master` 的觸發條件（只寫 `tags-ignore: auto-release*`）就是為此，不要改。
- 發佈前先在 `master` 上調高 `nidas_version.lua` 的版本號並推上去，再推 tag；遊戲內的更新檢查讀的是 `master` 上的 `nidas_version.lua`。
- 推 `master` 以外的分支，由 `CI-test` 產生 `auto-release-<分支名>` 預先發行版。
- 刪除分支時 `CI-delete` 會用 runner 內建的 `gh release delete --cleanup-tag` 刪除對應的 Release 與 tag。
- 建立 Release 用 `softprops/action-gh-release@v3`，checkout 用 `actions/checkout@v6`（兩者都以 Node 24 執行）；升級 action 時先確認 `action.yml` 的 `runs.using` 不是已淘汰的 Node 版本。
- 打包、安裝與開發循環的細節寫在 `README.md` 的「建置方式」「開發循環」。
- `setup.lua` 的下載網址與 `configuration/menu.lua` 的版本檢查網址都要指向 `kwangsing3/gtnh-oc-daedalus`：
  - Release：`https://github.com/kwangsing3/gtnh-oc-daedalus/releases/latest/download/NIDAS.tar`
  - raw 檔：`https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/master/nidas_version.lua`
- 權杖使用 repo secret `RELEASE_SECRET`（已設定），或內建 `GITHUB_TOKEN`（workflow 需加 `permissions: contents: write`）。權杖不得寫進程式或提交。

## 範圍

1. 第一段：只在遊戲內執行——OC 監控、遊戲內表板、ME 自動補貨、發電監控。
2. 第二段：才把資料送到遊戲外、輪詢網頁下單。第一段完成前不做。

## 架構

- 每台主機只跑一支主程式：用計時器輪流執行各模組、用事件接收訊息，不開多支程序。
- 發電主機與各規劃區蘭波頓旁的 OC 主動回報（push）給 ME 主機的固定 port，使用同一種回報格式。
- ME 主機記錄每個來源最後收到的時間，逾時就標成「過時」。
  - 來源名稱是各主機在主選單「設定」填的「主機名稱」（`settings/enabledModules` 的 `hostname`，由 `lib/utils/hostname.lua` 取用）；沒填時用 `computer.address()` 前 8 碼。
  - 回報訊息的最後一個參數帶來源名稱（`local_multiblock_statuses`、`local_power_status`、`source_heartbeat`、`module_report`）；舊版沒帶名稱時，Main 改用對方網卡位址前 8 碼。
  - `source_heartbeat` 的參數是（序列化的啟用模組路徑清單, 名稱）；只有一個參數時是舊版的（名稱）。
  - Main 的訊息處理集中在 `server/event-listen.lua` 的 `handlers` 與 `server.handleReport(sender, 訊息名稱, 名稱, ...)`，直接收到與轉送來的都走這裡。
  - 非主伺服器每 30 秒送 `source_heartbeat`，Main 超過 90 秒沒收到就標成過時（`configuration/constants.lua`）。Main 的紀錄用 `computer.uptime()`，不存檔；`server.getSources()` 給總覽與日後的平板使用。
- 電力依來源分開存（`server/usecases/get-power-sources.lua`）：
  - Main 的 `namespace.powerSources[名稱] = {status, address, lastSeen, isLocal}`；Main 自己接了電力緩衝也算一個來源（名稱是它的主機名稱，改名時移除舊名稱）。不存檔。
  - 非主伺服器每 `powerReportInterval`（1 秒）送一次 `local_power_status`，不再接收別台的電力；Main 自己不廣播電力。
  - `server.update()` 回傳的狀態：`powerSources`（依名稱排序的清單，含 `stale`、`secondsAgo`）、`powerTotal`（未過時來源加總，`wirelessEU` 取最大值，另有 `sources`／`staleSources` 台數）、`power`（本機讀值，Main 沒接時為加總，給電力控制等只吃單一值的模組）。非主伺服器只有 `power`。
  - 對外介面 `server.getPowerSources()`、`server.getPowerTotal([清單])`，給日後平板或網頁使用。
  - 存檔的 `settings/machineData` 只寫 `multiblocks` 與 `power`。
  - 遠端送來的狀態經過序列化，`state` 不是 `states` 裡的同一個 table，比對一律用 `state.name`。
- 模組回報（`lib/utils/report.lua`、`server/usecases/get-module-reports.lua`）：
  - 模組呼叫 `report.publish(模組路徑, 資料)`，模組代號一律用模組路徑（和啟用清單相同）；數字先四捨五入，只放平均值或整數。
  - server 每 `moduleReportInterval`（10 秒）用 `report.collect()` 做差異（巢狀比對，刪除的鍵放 `__del`），送 `module_report`；每 `moduleFullReportInterval`（300 秒）或上層連線改變、Main 重開時整包重送（`full = true`）。單則超過約 6000 位元組依頂層鍵切段（OC 封包上限 8192）。
  - Main 存 `namespace.moduleReports[名稱] = {modules, data, lastSeen, isLocal, via}`，心跳的模組清單沒有的模組資料會丟掉；Main 自己的模組存成本機來源。不存檔。對外 `server.getModuleReports()`。
- 上層與多層轉送（`server/uplink.lua`）：
  - 非主伺服器不再廣播回報，改由 `uplink.send()` 送：直連 Main 時 `modem.send` 原訊息，經其他子主機時包成 `relay_report`（id, hops, maxHops, 原訊息名稱, 序列化參數, 原始名稱），共 7 個封包參數，OC 上限 8 個，不要再加。
  - 找上層：廣播 `uplink_probe`，Main 與已連上的子主機回 `uplink_offer`（depth、path、Main 開機編號）；設定頁「指定上層主機」（`enabledModules` 的 `uplinkParent`）有回應就用它，否則選 depth 最小的；path 含自己的不採用。
  - 每 15 秒 `uplink_ping`，上層回 `uplink_pong` 或 `uplink_lost`；連續 2 次沒回就重新找。中間主機不拆內容，記住 id（120 秒）防重複，hops 到上限（8）丟掉。
- 機器讀取分批：`server.update()` 每次讀 `machineReadsPerUpdate`（8）台、輪流讀；狀態帶 `active`（`isMachineActive()`，沒有時 `hasWork()`）與 `sampledAt`（`computer.uptime()`，載入存檔時清掉）。
- HUD 電力顯示每副眼鏡設定 `powerSource`（`All`、`Cycle` 或來源名稱，存在 `settings/hudConfig`），速率與平均值依來源各自計算。

## 自動補貨

- 物品鍵使用 `名稱|damage`。
- 設定水位下限與上限（遲滯），低於下限才補到上限。
- 用任何空閒 CPU，但不用保留給玩家下單的 CPU（設定 `reservedCpus`，逗號分隔的名稱）；有設定保留 CPU 時只用有名字且不在清單的 CPU，沒有可用的就跳過本輪。
- 開機就讀目標量與樣板並開始補貨，不必先開畫面；設定 `enabled` 關閉時不下單。
- 記錄追蹤中的製作物件，防止重複下單。
- 下單失敗後進入冷卻。
- 每輪限制下單數量（節流）。
- 所有 ME 呼叫一律包在 `pcall` 裡。
- 電量低於門檻時暫停大量補貨。
- 只查有設定目標量的項目：用 `getItemInNetwork({name=內部名稱, damage=...})` 精確查數量，不用 `allItems()`／`getItemsInNetwork(filter)` 掃整個 ME（後者在 OC 端仍會轉換全部物品）。
- 卡住超時自動取消：預設 50 分鐘，存在 `/home/NIDAS/settings/autostockerConfig` 的 `timeoutMinutes`。OC 1.12.71-GTNH 的合成追蹤物件沒有 `cancel`，要透過 `getCpus()` 每筆的 `cpu.cancel()` 取消；下單時用 `request(數量, true, CPU名稱)` 指定 CPU，才知道要取消哪台，CPU 沒名字時退而比對 `cpu.finalOutput()`。

## 轉運器（輸入倉）

- `lib/utils/transposers.lua`，設定存 `/home/NIDAS/settings/transposers`：`[轉運器位址] = {machine, input, output, autoClear}`，`machine` 是主伺服器設定的機器名稱，面用 OC 的 sides 數字。機器顯示與自動補貨的設定頁都列這份清單（共用）。
- 控制器旁轉接器的 `gt_machine` 讀不到輸入倉內容，OC（GTNH）也沒有一般輸入匯流排的驅動，所以讀輸入倉一定要靠貼在輸入倉旁的轉運器。
- 機器顯示的「卡住」：允許運作但不運轉（IDLE）、輸入倉有東西，持續 `stuckSeconds`（預設 60 秒）以上；只在 IDLE 時才呼叫轉運器。沒接轉運器時 `stuck = nil`（無法判斷）。
- 自動補貨逾時取消：取消前讀 CPU 的 `activeItems()`／`pendingItems()`，取消後找輸入倉有這些材料的轉運器排入清空；讀不到材料時不猜。清空在 `transposers.step()` 每次搬 4 格。
- `getAllStacks`、`getFluidInTank`、`activeItems`、`pendingItems` 的實際回傳格式尚未在遊戲內 dump，程式都有退路且包 `pcall`；dump 後要回來核對。

## 機器顯示忙碌率

- 每台存 1 分、10 分、1 小時三個 EMA（`alpha = 1 - exp(-dt/週期)`），不存歷史、不存檔；只取本機機器（狀態沒有 `source` 的）。
- 取樣用主伺服器讀到的狀態（`sampledAt` 變了才算新讀值），不另外呼叫機器；`sampleSeconds` 控制每台取樣間隔。
- `pruneMinutes` 沒讀到（找不到也算）就刪掉；設定存 `/home/NIDAS/settings/machineDisplayConfig`。

## 礦物處理

- 讀 ME 子網路全部物品（`getItemsInNetwork()`，例外於「不掃整個 ME」的規則：只能接礦物專用子網路），分類在背景每次 50 筆。
- 分類先用物品的 `oreNames`，沒有時用英文 label；兩者都未在遊戲內核對。
- 礦物機器在設定頁從已知機器勾選（`settings/oreConfig` 的 `machines`），維修／耗電讀主伺服器狀態的 `problems`、`probablyUses`。
- 舊的轉運器分送礦石功能已移除。

## 核對資料

- 機器讀值文字、物品名稱、LSC 元件與 API 名稱，都要先在遊戲內 dump 核對過再寫進程式；不可照猜測或舊版行號寫。

## 遊戲內顯示文字

- 螢幕上的文字用繁體中文；存檔值、設定鍵、modem 訊息名稱、元件類型、機器狀態名（`server/entities/states.lua`）與拿來比對遊戲讀值的字串維持英文。
- 存的值是英文、畫面要顯示中文時，用 `gui.displayValue`（例如 `"None"` → 「無」）或模組內的對照表（例如 OreProcessing 的礦物種類 `kindLabels`），不要直接改存的值。
- 中文字在 OC 佔 2 格、UTF-8 佔 3 位元組：算寬度、置中、截字一律用 `gui.textWidth`／`gui.truncate`（底層是 `unicode.wlen`、`unicode.sub`），不要用 `#text`、`string.sub`。
- 固定位置的標籤後面接按鈕時，確認中文標籤寬度不會蓋到按鈕。

## 用語

- GTNH 中文名照官方簡體中文轉繁體。
- 硅系列保留「硅」（例如「硅岩」），不改成「矽」。
