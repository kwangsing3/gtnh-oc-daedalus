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
  - `core/settings.lua` 的 `settings.dir`（`/home/NIDAS/settings`）與 `nidas_boot.lua`
- 要改路徑就全部一起改，不可只改一部分。

## 發佈

- 發佈方式：推 tag（`auto-release*` 以外）才產生正式 Release（`NIDAS.tar`），由 `CI-master` 執行。`CI-master` 的觸發條件（只寫 `tags-ignore: auto-release*`）不要改。
- 開發版（使用者定案，2026-12-18）：每次推 `master`，`CI-dev`（`.github/workflows/dev-build.yml`）先跑同一支 Lua 檢查，過了才打包 `NIDAS.tar`、`NIDAS-tablet.tar`、`item-names.txt`，先刪舊的再建同一個預先發行版 `auto-release-master`（tag 指向這次的 commit，`make_latest: false`，Releases 不會堆）；內文的 `daedalus-version=<nidas_version>` 給 setup 讀，不要改格式。檢查沒過就不更新，留著上一份。
- 發 release 時 `CI-master` 先跑 `lua` job（`.github/scripts/lua-check.sh`：`luac5.3 -p` 全部 `.lua` 加 `.claude/skills/pre-push-check/check.lua` 的 SDK 規則），沒過就不跑 `release` job（Actions 圖：lua → release）；手動檢查用 `Lua-check` workflow；推 `master` 時 `CI-dev` 也跑同一支（沒過就不更新開發版）。推送前不在本機檢查或安裝 Lua，也不推 `check-*` 檢查分支（使用者決定）；流程見 `.claude/skills/pre-push-check/SKILL.md`。
- 發佈前先在 `master` 上調高 `nidas_version.lua` 的版本號（主選單顯示用）並推上去，再推 tag。
- 正式版 tag 用 `v1.67` 這種；開發版用 `dev-` 開頭（`dev-1.67`）。`CI-master` 把 `dev-` tag 發成預先發行版且 `make_latest: false`，其他 tag 發成正式版並標 latest。
- 遊戲內更新檢查與安裝都用 `setup.lua` 的同一套查法（releases API，`setup query [dev]` 回傳 tag，主選單再執行 `setup <tag>`）：開發者模式（`enabledModules` 的 `debug`）關閉時只看非 `dev-`、非預先發行的 tag，打開時只看 master 最新的開發版（`auto-release-master`，代號 `master-<版本>@<commit 前 7 碼>`，下載時換回 `auto-release-master`；使用者定案 2026-12-24：不再看 `dev-` tag，也不和 tag 比）；`setup dev` 查不到代號時照樣從固定網址下載，記成 `master-<版本>@unknown`，不退回舊 tag。版本依數字逐段比（開發版用它的版本號），數字相同時開發版比 tag 新、兩個開發版 commit 不同就算新版、一般 tag 比 `dev-` 新；這套完整規則在主選單的 `newerId`（和已裝的版本比，舊的 `dev-` 紀錄也要比得出來）；`setup.lua`、`setup-tablet.lua` 的 `newerTag` 只比正式版 tag 的數字。裝好的 tag 記在 `settings/installedTag`，沒有時用 `"v" .. nidas_version`；`nidas_version` 比紀錄新時以 `nidas_version` 為準（v1.66 的 setup 不寫紀錄，從 v1.66 更新會留下舊紀錄，曾讓 v1.71 顯示成 v1.66 並一直提示更新）。`setup` 不帶參數時讀存檔的開發者模式（`enabledModules` 的 `debug`），打開就等於 `setup dev`（`setup latest` 強制正式版）。
- v1.66 的更新不看開發者模式（v1.71 是第一個含開發者模式的正式版）：選單一律執行不帶參數的 `setup`（裝 latest），`setup dev` 指向不存在的 `v0`。裝 v1.66 的主機要手動下載 master 的 `setup.lua` 執行 `setup.lua dev` 一次（README「更新」），或先更新到 v1.71 以後的正式版，才能拉 `dev-` 版。
- 安裝包要小：安裝時舊版、`NIDAS.tar`、解開的新版同時在硬碟上。大的資料檔（`data/item-names.txt`）不放進 tar，另外附在 Release，`setup.lua` 換好新版後空間夠才下載（見 `docs/development.md`）。
- 推 `master` 以外的分支，由 `CI-test` 產生 `auto-release-<分支名>` 預先發行版。
- 刪除分支時 `CI-delete` 會用 runner 內建的 `gh release delete --cleanup-tag` 刪除對應的 Release 與 tag。
- 建立 Release 用 `softprops/action-gh-release@v3`，checkout 用 `actions/checkout@v6`（兩者都以 Node 24 執行）；升級 action 時先確認 `action.yml` 的 `runs.using` 不是已淘汰的 Node 版本。
- 打包、安裝與開發循環的細節寫在 `docs/development.md`。`README.md` 只給玩家讀（需要什麼、安裝、第一次開機、模組各一句、常見問題）；開發者與內部細節一律寫進 `docs/development.md` 或這份檔案。
- `setup.lua` 的 repo（`local repo`）要指向 `kwangsing3/gtnh-oc-daedalus`：releases API、`releases/download/<tag>/NIDAS.tar`、退路 `releases/latest/download/NIDAS.tar` 都從它組出來。
- 權杖使用 repo secret `RELEASE_SECRET`（已設定），或內建 `GITHUB_TOKEN`（workflow 需加 `permissions: contents: write`）。權杖不得寫進程式或提交。

## 範圍

1. 第一段：只在遊戲內執行——OC 監控、遊戲內表板、ME 自動補貨、發電監控。
2. 第二段：才把資料送到遊戲外、輪詢網頁下單。第一段完成前不做。

## 架構

- 存檔一律經 `core/settings.lua`：`settings.load(名稱, 預設值)`、`settings.save(名稱, 值)`（serialization 格式）、`settings.loadText`／`saveText`（純文字，例如 `installedTag`）、`settings.path(名稱)`。檔名與格式沿用舊版，舊存檔照樣讀得到；讀不到或壞掉時回傳預設值，寫入失敗回傳 false，都不會中斷程式。不要再寫 `/home/NIDAS/settings/...` 完整路徑或自己 `io.open` 存檔。
- 共用狀態在 `core/state.lua`：擁有者 `state.set`，其他模組只讀不改。`knownMachines`（主伺服器載入或機器人新增後設定）用 `state.knownMachines()` 讀，本機沒跑主伺服器時退回讀存檔；`serverData` 是主伺服器上一次成功的資料（runtime 設定）。機器顯示與礦物處理不再自己開 `known-machines`。新介面模組用 `ctx.state` 讀、`ctx:publish(資料)` 回報（等於 `report.publish(模組路徑, 資料)`）。
- 元件 proxy 用 `core/components.lua` 的 `components.proxy(位址[, mock 模組路徑])`（新介面為 `ctx:component`），找不到回傳 nil、不丟錯；`server.usecases.get-machine` 只給主伺服器讀機器用，模組不要再引用。
- 主伺服器模組（模組代號 `server`，畫面上叫「區網連線」；只改顯示名稱，啟用清單與存檔照用 `server`）。設定頁第 1 列是「宣告自己是 Main」勾選框（`serverData.isMain`，和舊版「主伺服器」開關同一個值），按下立刻切換並存檔，勾了就是 Main、取消就當子主機找 Main。
- 主伺服器模組（`server/init.lua`）的 `update()` 分成三部分：`core/net.lua`（上層連線、心跳、機器狀態與模組回報的傳送）、`server/machines.lua`（分批讀機器）、`server/power.lua`（電力緩衝、回報、歷史、各來源清單與加總）。啟用清單仍只有一個 `server`，存檔與訊息名稱、參數都沒變；回傳的狀態格式也不變，舊模組照樣用 `update(serverData)` 拿。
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
  - 非主伺服器不再廣播回報，改由 `uplink.send()` 送：直連 Main 時送原訊息，經其他子主機時包成 `relay_report`（id, hops, maxHops, 原訊息名稱, 內容, 原始名稱），共 7 個封包參數，OC 上限 8 個，不要再加。原訊息只有一個字串參數時內容就是那個字串（不重複序列化）；否則序列化成表、訊息名稱加 `#t`。
  - 封包上限 8 個參數、8192 位元組：一律經 `lib/utils/modems.lua` 送，送前檢查，超過就不送並回傳 false（不要讓 pcall 默默吞掉）。大的表先用 `report.chunkTable()` 分段（機器狀態已分段）。
  - 網卡：`component.modem` 只是主要網卡，不一定是無線的。所有網卡都開 port、廣播時每張都送，回覆用收到訊息的那張（事件第 2 個參數），上層用聽到它回覆的那張。T1 無線網卡範圍只有 16 格。
  - 找上層：廣播 `uplink_probe`，Main 與已連上的子主機回 `uplink_offer`（depth、path、Main 開機編號）；設定頁「指定上層主機」（`enabledModules` 的 `uplinkParent`）有回應就用它，否則選 depth 最小的；path 含自己的不採用。
  - 手動「搜尋 Main」（主伺服器設定頁的按鈕，只有非 Main 才有）：`uplink.search()` 廣播 `uplink_probe`，3 秒後在 `uplink.update()` 決定：還沒連上就接上最好的回覆（指定的上層，否則跳數最少）；已連上時只換到指定的上層或跳數更少的，否則維持；`uplink.searchStatus()` 給畫面顯示結果。暫停時主選單每秒呼叫 `server.networkUpdate()`（找上層、心跳與回報、主機狀態、往下傳送；不讀機器、電力），搜尋照樣會完成（使用者決定：暫停只停模組動作）。
  - 每 15 秒 `uplink_ping`，上層回 `uplink_pong` 或 `uplink_lost`；連續 2 次沒回就重新找。中間主機不拆內容，記住 id（120 秒）防重複，hops 到上限（8）丟掉。
- 區網連線每輪更新的每一步（找上層、回報、主機狀態、讀機器、送機器狀態、讀電力）各自 `pcall`（`server/init.lua` 的 `step`），心跳與模組回報排在讀機器之前；錯誤記在 `namespace.stepErrors`，經 `server.getProblem()` 顯示在主選單，也放進主機狀態回報的 `errors`（`server:<步驟>`）。
- 拆掉的主機（使用者定案）：Main 每逢偶數整點（`os.date`，和畫面「更新」同一個時鐘）把沒回報（超過 `sourceStaleTime`）的主機從 `sources`、`moduleReports`、`powerSources` 拿掉（`server/init.lua` 的 `sweepStaleHosts`），不另外記時間；剛開機的那個小時不清。拿掉後再回報就照新主機出現。
- 兩台 Main：Main 每 30 秒廣播 `main_hello`（名稱），另一台 Main 收到就由 `server.getProblem()` 標錯誤「網路上還有另一台 Main」（`uplink.otherMain()`，90 秒內）。舊版自動當 Main 存下的 `isMain = true` 靠這個找出來。
- 主迴圈每圈結尾 `os.sleep()`（約 1 tick），模組都沒設 `interval`、每圈都被呼叫，所以各模組自己用 `computer.uptime()` 節流（使用者要求，不要每圈碰元件）：電力緩衝每 `powerReadInterval`（2）秒讀一次（使用者同意降頻；HUD 的 I/O 每 5 秒一窗，2 秒才不會有窗口沒新讀值）、之間沿用上次讀值（`server/power.lua`）；HUD 電力條每 1 秒、數字沒變的眼鏡欄位不呼叫（`hud/powerdisplay.lua` 的 `cached`），I/O、5 分、1 小時平均依時間算，充電動畫因此每秒一格；HUD 流體清單每 10 秒（v1.95 起眼鏡卡片停用，HUD 只有機器投影，每 2 秒）；電力控制紅石每 5 秒檢查；自動補貨下單檢查每 10 秒一輪。
- 耗時：`core/runtime.lua` 記每個模組每輪 `update` 的耗時（`runtime.timing(id)` = 上次與 60 秒內最長，`computer.uptime()`，含非 direct 呼叫等的 tick），說明分頁顯示；模組有 `getTimings()` 時接在後面（區網連線：各步驟上次耗時，`namespace.stepTimes`）。一個模組耗時超過 0.05 秒，接下一個之前先 `os.sleep(0)` 處理排隊的點擊。
- 玩家操作時加快刷新（`lib/utils/interaction.lua`，使用者要求 2026-12-18）：OC 沒有 OnFocus 事件，主選單開始時監聽 `touch`、`drag`、`drop`、`scroll`、`key_down`、`clipboard`（鍵盤算主螢幕），結束時取消。收到後那塊螢幕 10 秒內是快速模式，每次操作重新計時。畫面用 `interaction.due(狀態表, 平常秒數)` 節流：有新操作時下一圈馬上刷新，快速模式時每 0.15 秒（3 tick）一次，否則照原本的秒數。只加速正在操作的那個畫面：補貨編輯頁（含遠端，平常 2 秒）、補貨監控（平常 5 秒）、「開始監控」的面板（平常 2 秒，自動補貨 5 秒）開啟時用 `interaction.setForeground` 登記自己的 tick，關閉時 `clearForeground`；主迴圈結尾與 `runtime.tick` 每個模組之後呼叫 `interaction.pump()`，快速模式時先 `os.sleep(0)` 處理排隊的點擊（點擊優先），再跑前景畫面的 tick，上次 tick 花多久下次至少隔多久（重畫最多佔一半時間；2026-12-18 修「監控頁點按鈕沒反應」：重畫一次超過 3 tick 時原本每個模組之後都重畫，點擊要等整圈），所以其他模組一輪跑很久時操作中的畫面照樣刷新。沒接這層的畫面：拓撲的舊版監控畫面（`server/topology-view.lua` 的 monitorView）與額外 GPU 螢幕（`lib/graphics/screens.lua`）照原頻率。多螢幕的其他面板照原頻率（GPU 每 tick 能畫的量有上限）。補貨編輯頁的 tick 什麼都沒變就不 `renderer.multicast()`。快速模式時非 Main 的 `display_request` 每 1 秒一次（平常 5 秒）。別台改了這台的補貨清單（`autostocker_set`：改單、開關、整包重送）時 `report.soon()`：2 秒後就送一次回報差異，不等 10 秒（`core/net.lua` 用 `report.takeSoon()` 檢查），改的那台「同步中」更快對上。
- 數字輸入框（`gui.numberInput`）：Enter、Tab 或點框外都套用目前的數字（使用者要求）；輸入時 `renderer.setFocus()` 不處理其他點擊，結束輸入的那一下點擊之後重新 push，按鈕拿得到新數字。
- 沒設定過 `isMain`（nil）的主機一律當子主機並存檔（使用者決定）：舊版廣播 `are_you_the_main_server`、沒人回就自動當 Main，輪流重開時會多出一台 Main。要當 Main 只能勾設定頁的勾選框。
- 連線診斷：手動搜尋的結果帶「回應：名稱（Main／N 跳，經網卡前 4 碼）」與 `modems.describeText()`（每張網卡前 4 碼、無線／有線、強度）；子主機設定頁顯示網卡、最後送出與最後收到上層回覆的秒數（`uplink.status()` 的 `sentAgo`、`heardAgo`）；Main 收到 `uplink_probe` 都記進 `uplink.probeLog()`（最多 5 筆：名稱、網卡、有沒有回覆與原因），設定頁顯示最近一筆。主機狀態畫面逾時／離線標「N 秒前／N 分前」（10 秒一格），只有心跳來源的主機標「只收過心跳」。
- 往下傳送（`server/downlink.lua`）：上行只到 Main，Main 往下送靠路徑表：每台依「原始主機名稱」記住訊息從哪個鄰居來（`relay_report` 的最後一個參數、直送回報的最後一個名稱參數），300 秒沒更新就丟。Main 送 `down`（target, kind, id, part, total, chunk；6 個參數），序列化後每 6000 位元組一段，不是目標的中間主機照路徑往下轉，目標組好後呼叫 `downlink.on(kind)` 的處理。顯示端：非 Main 的 `server.feed(keys)` 自己的模組回報用本機的，其他 key 用 Main 送來的；`power` 例外：本機接了電力緩衝時，Main 清單裡本機那一筆換成本機最新讀值、加總重算（`mergeOwnPower`；使用者回報藍波頓接在子主機時子主機的電力不更新）；畫面要的 key 每 5 秒以 `display_request`（{id, keys}）經 uplink 向 Main 要，Main 回 kind `display` = `feed.build(keys)`；沒有畫面要就不送。「開始監控」的主機狀態在非 Main 上也用 Main 的資料。
- 機器讀取分批：每 `machineRoundSeconds`（5）秒最多開始一輪，一輪內 `server.update()` 每次讀 `machineReadsPerUpdate`（8）台，讀完等下一輪（使用者要求降頻；以前讀完馬上重讀）；上次讀到停機（OFF）或維修（BROKEN）的機器改成每 `slowMachineSeconds`（300）秒才排進一輪（使用者定案，重新開機或修好後最久 5 分鐘才反映）；狀態帶 `active`（`isMachineActive()`，沒有時 `hasWork()`）與 `sampledAt`（`computer.uptime()`，載入存檔時清掉）。讀取包 `pcall`，失敗沿用上一次狀態，只有「沒有介面」的接線提示照舊中斷程式。
  - `isMachineActive()` 由 Computronics 提供；多方塊機器上 GT 在 MTEMultiBlockBase 設 `setActive(mMaxProgresstime > 0)`，等同 `hasWork()`。
- 元件存取層 `lib/components/`：讀元件一律經這層，不在模組裡直接呼叫 proxy 的方法；每個檔案開頭寫方法、回傳與出處（對到 OC API 參考）。目前有 `gtMachine.lua`（`read(proxy)` 一次讀取＋感測資訊解析、`state(讀值)`、`coordinates(proxy)`）、`tpsCard.lua`（`find()`、`read(proxy)`：所在維度與整台伺服器的 tick 毫秒與 TPS，區網連線的主機狀態回報用）、`aeCpu.lua`（合成計時），`server/usecases/get-multiblock-status.lua` 與 `server/machines.lua` 的座標用它；LSC、電池箱（`get-lsc-status.lua`）、ME（`lib/utils/me.lua`）、轉運器（`lib/utils/transposers.lua`）還沒搬。新元件照這個寫法加檔案。
- `getSensorInformation()` 不是 direct 呼叫（每次 1 tick），一次讀取只呼叫一次。解析一律用 `lib/utils/sensor.lua` 依關鍵字找行，不用固定行號（2.9.2 格式已變、行數會隨狀態增減）：
  - 問題數：含 `Problems`／`问题` 的行；耗電：`Currently uses`／`大概功率`（只在 > 0 時出現）；效率：編碼字串 `GT5U.multiblock.scanner.efficiency\\數字`（只在 > 0 時出現，數字是百分比）；數字由 GTNHLib `formatNumber` 依伺服器語言加千分位、1 兆以上用科學記號（格式與出處見 OC API 參考「感測資訊格式」）；LSC 維修：`maintenance_status.bad`／`.ok`；電池箱儲存／上限在第 2 行、用 `\\` 分隔。找不到一律當 0。
  - LSC 的儲存、容量、損耗、輸入、輸出、無線仍用行號（[2]、[5]、[7]、[8]、[9]、[23]），目前對得上；之後可改成關鍵字。
- 電力緩衝（藍波頓／電池箱）只在電力控制設定頁選（使用者定案：讀藍波頓統一歸電力控制，區網連線設定頁不再列）：值仍是 `serverData.powerAddress`，電力控制透過 `server.getPowerAddress`／`setPowerAddress`（立刻存檔）／`powerCandidates`（適配器上的 `gt_machine`、`gt_batterybuffer`）／`powerReading` 改；讀值與回報 Main 仍在 `server/power.lua`，但只在本機啟用電力控制時讀（沒啟用就不讀、不回報）。沒啟用區網連線時，電力控制只顯示提示。
- 電力監控面板（`lib/graphics/powerPanel.lua`，照定案草稿 artifact「Daedalus 電力監控模擬」）：外框「電力」，總儲電＋長條、輸入／輸出／淨流量＋充滿或耗盡預估、無線 EU、各主機（燈號：運作綠、維修紅、停用黃、離線灰；類型 LSC／電池箱；本機、經 N 層中繼）、總儲電近 2 小時歷史圖（高／低）。淨流量（總計與各主機）用 30 秒平均（EMA，120 秒沒讀值就重來），充滿／耗盡預估以 10 分鐘為一格（不到 10 分寫「10分內」），數字才不會每次跳。版面依大小：寬 ≥ 130 左總計右各主機、≥ 120 表格、≥ 90 兩欄卡片、更窄時每台 3 列或 1 列。只用 feed 的 `power`（`{total, sources（含 depth）, history}`），歷史是 `server/power.lua` 每 30 秒取一點、留 240 點（Main 用加總，其他主機用本機讀值），不存檔。電力控制模組的「電力監控」畫面（`windowButton`／`monitorView`，經 `panelMonitor.open("power", …)`，沒有區網連線時畫面寫要先啟用）與多螢幕的「電力」面板都用它。模組「開啟畫面」開的 `panelMonitor`（機器、電力）也由主迴圈 tick（`panelMonitor.isOpen()`）。
- HUD（AR 眼鏡，`hud/init.lua`；機器資訊規格 2026-12-18 定案，Claude Doc「Daedalus 機器資訊規格」）：眼鏡畫面先不放任何卡（電力、流體、工具列、通知都不畫，`hud/powerdisplay.lua` 等程式碼與存檔欄位 `powerSource` 等留著，之後要再接回來）；機器資訊只投影在每台機器上方（`hud/machineLabels.lua`：兩行浮空字 `addFloatingText`，名稱＋狀態（`machinePanel.describe` 的分類與顏色）、近 1 小時忙碌率與平均 EU/t（`machinePanel.formatEU`），每 2 秒、文字或位置變了才呼叫眼鏡）。AR 眼鏡統一綁 Main：只有 Main 畫，資料用 Main 的 `server.feed({"machines"})`（含子主機）；子主機啟用 HUD 時 `getStatus` 回「子主機」、不畫，剛從 Main 改成子主機時清掉已畫的。OpenGlasses 的 `set3DPos` 相對於眼鏡終端方塊，OC 讀不到終端自己的座標，所以每個終端在設定頁手填 `termX/termY/termZ`（`settings/hudConfig`），另有 `labels`（開關）、`labelHeight`（預設 2 格）、`labelSize`（預設 10 ＝縮放 0.1）；沒填座標不投影、清單顯示「沒填座標」。每次開機與存設定時 `removeAll` 一次（拿掉舊版的卡片）。行距（縮放 × 3 格）與字級未在遊戲內核對。
- 機器座標（`server/machines.lua` 的 `locate`）：`known-machines` 有三個數字的座標（舊的定位機器人流程）就用它，否則向機器問一次 `getCoordinates()`（每台每次開機一次，失敗 300 秒後再試，不存檔；照 Computronics 原始碼回傳三個數字，Computronics 設定 `GregtechMachineCoordinates` 關掉時不回；表也收，未在遊戲內 dump）。座標放進機器狀態的 `location`，第一次拿到時也算「狀態變了」送給上層，Main 才投影得到子主機的機器；feed 的 `machines` 帶 `location`。

## 主選單（`configuration/menu.lua`）

- 能點的東西一律看得出是按鈕（使用者要求）：`gui.smallButton` 有底色 `gui.buttonBackground`（0x333333），設定頁的值、分頁、底部操作列、更新提示都走它；改值後重畫也用同一個底色。左側清單每列是燈號｜名稱（點了開說明）｜狀態按鈕（8 格，點了啟用／停用，和燈號一樣）。「開始監控」是唯一實心按鈕。
- 點擊（`renderer.lua` 的 `checkClick`）：一次點擊只觸發一個物件，先找完再觸發，重疊時取最後建立的（畫在最上面），沒有一般物件才用低優先的。以前邊找邊觸發、觸發後繼續找，按鈕動作重建畫面時，新建在同一位置的按鈕會被同一次點擊再觸發，主選單的啟用／停用因此啟用後馬上停用（點不開、像自己切換）。
- 啟用模組：清單的燈號、狀態按鈕，或說明分頁上方的「啟用／停用」按鈕（三者同一個 `toggle`）。左下角「執行／暫停」只讓已啟用的模組開始或停下，不會啟用模組（使用者曾以為它是啟用：沒啟用區網連線就按執行，狀態列一直「執行中」沒結果）；沒有啟用任何模組時按「執行」會在說明分頁提示，狀態列寫「● 執行中（沒有啟用的模組）」。
- 模組的 `getStatus()` 回傳（文字, 說明, 顏色）：顏色可省略（用強調色）。區網連線用它在清單顯示連線狀態（`server.getStatus`）：Main、已連上、經N跳、找Main（黃）、找超過 60 秒「連不上」（紅，說明附最近一次自動搜尋幾秒前、幾個回應與網卡狀態，`uplink.status()` 的 `searchingFor`、`lastProbeAgo`、`lastProbeResponses`）；區網連線暫停時照樣連線，所以暫停時也顯示這個狀態。
- 「搜尋 Main」結果存在 `uplink.searchStatus()`：設定頁每秒看一次、最多 10 秒，只畫在建立時那一頁（`server/configure.lua` 的 `buildId`）；設定頁重建時照樣顯示上次結果，搜尋中重建的頁面自己再等。以前 4 秒後畫回當時的緩衝區，期間重建就停在「搜尋中……」。
- 左側模組清單的行距依高度選最寬鬆、放得下的一種：分組名下空一行＋每個模組後空一行 → 每個模組後空一行 → 每組後空一行 → 不空行。
- 版面：第 1 列狀態列（右側唯一的實心按鈕「開始監控」）、第 2 列分隔線；左側 26 格寬的模組清單；右側詳情面板（說明／設定／Main 才有的回報來源）；倒數第 2 列分隔線（開發者模式的 GPU 記憶體印在這列）、最後一列操作按鈕與記憶體用量。
- 模組目錄是 `menu.lua` 的 `groups`（核心、監控、自動化、顯示、規劃中）；注魔放在「規劃中」（使用者用 ME 直接接紅石鐘控制注魔，不需要 OC），程式碼保留在 `modules/infusion/`，舊存檔裡啟用過的注魔載入時略過；`taskboard.lua`、`microcontrollers/` 不列入。存檔裡有、目錄裡沒有的模組放在「其他」組，才能停用。
- 模組的設定頁（`configure(x, y, gui, graphics, renderer, page)`）是照「面板在第 1 列」寫的，混用緩衝區列與螢幕列。詳情面板因此讓設定頁的緩衝區列等於螢幕列，只顯示面板內那段（`renderer.setSourceOffset`），傳入的 `y` 是分頁列；設定頁的文字列一律寫成相對於 `y`，不要寫死列號。
  - 捲動（`buildSettingsContent`、`scrollSettings`）：捲 s 列時，用 `y - s` 重建整個設定頁、緩衝區多 s 列，所以按鈕、輸入框與點下去開的東西都在真正的螢幕列上，「儲存設定」（`y + 緩衝區高 - 4`）不動。建立時 `renderer.hold(true)` 不畫，建好後移除分頁列到「儲存設定」之間以外的物件（`renderer.objectsFrom`）。可捲多少只在未捲動（s = 0）時量：有些設定頁依緩衝區高決定清單列數，只有那時剛好放得下面板。滑鼠滾輪（`scroll` 事件）每次 3 列，右側邊框有 ▲▼ 與捲軸可點。換模組或分頁時歸零。
- 模組的載入、啟用、排程與錯誤保護在 `core/runtime.lua`，主選單只負責畫面（`runtime.enable/disable/get/list/tick/loadError`）：
  - 新介面（`module.interface == 2`）：`interval`、`init(ctx)`、`update(ctx, now)`、`stop(ctx)`；`ctx:on(事件, fn)`、`ctx:every(秒, fn)` 登記的監聽與計時器在停用或程式結束時自動清掉，`ctx:data()` 是主伺服器上一次成功的資料；`ctx:config(名稱, 預設值)`（回傳 表, save）、`ctx:throttle(名稱, 秒)`、`ctx:server()`（＝ `runtime.serverModule()`，舊介面的檔案也用它，不要再自己 `runtime.get("server").func`）。範例模組是電力控制（`modules/tools/powerControl.lua`），寫法在 `docs/development.md`「寫模組」。舊介面（`update(serverData)`，主伺服器 `update()` 回傳資料）由 runtime 包一層轉接。
  - 開關旗標在 `core/flags.lua`（`flags.debug`、`flags.legacyScaling`），不再用全域 `DEBUG`、`legacyScaling`。
  - 設定分頁只對已啟用的模組呼叫 `configure`，不為了顯示設定而載入停用的模組。
- 模組錯誤不能打壞主流程：`require`、`init`、每次 `update`（含主伺服器）、`stop`、`getProblem`、`ctx:on`／`ctx:every` 的回呼、設定頁、`windowButton` 與開啟畫面都包 `pcall`，錯誤記在該模組（清單顯示「錯誤」、說明分頁顯示訊息）；含 `interrupted` 的錯誤照樣往外丟，Ctrl+Alt+C 才停得下來。主伺服器失敗時其他模組拿上一次的資料。主伺服器的接線錯誤（「偵測到沒有介面」）不再丟出，改存在 `server.getProblem()`，主選單每次更新後讀它標錯誤。
- 不能在 OC 裡替玩家開瀏覽器（沒有跳出視窗的辦法），所以 credit 只是文字；使用者明確不要用聊天盒發網址或在畫面上顯示網址代替。
- 「開始監控」與多螢幕的面板選單（使用者要求：監控面板不用啟用模組也能用）：一律列出固定五個面板（主機狀態、機器、電力、自動補貨、礦物處理；`panels.list`），Main 另列其他主機各自的自動補貨／礦物處理（`report|主機|模組`）。自動補貨、礦物處理的面板代號是 `stock`、`ore`，資料是 feed 的 `module|<模組>` = `{host, data}`：本機有這個模組的回報就用本機的，否則只從 Main 拿（使用者定案：不直接收子主機）；Main 上依名稱找第一台有回報的主機。非 Main 的 `server.feed` 除了本機自己的回報，其他 key 一律用 Main 送來的（連不到 Main 就沒資料）。沒資料的面板選單上用灰字加「（沒有資料）」（`panels.hasData`；`gui.selectionBox` 的選項可帶 `color`），照樣打開，中間寫說明與最後更新時間（`panels.signatureExtra` 加上分鐘數，時間才會走）。沒有區網連線時資料只有本機回報（`menu.lua` 的 `monitorFeed`），機器顯示與電力控制有啟用的改用它們自己的 `monitorView`。面板清單有快取（使用者要求：按下立刻出選單，不要每次展開都讀）：清單只在模組啟用狀態或資料來源（區網連線有無、index 裡各主機的模組）改變時重建，主選單空閒時每 5 秒比對簽章、每 30 秒更新灰字；子主機的灰字只看已經收到的資料（`peekFeed`，不向 Main 要）。面板畫面是 `lib/graphics/panelMonitor.lua`：打開時先畫外框、面板名稱與「讀取中……」，下一圈主迴圈才取資料畫面板；整頁畫 `panels.draw`（高度少 1 列）、每 2 秒檢查、資料與 `panels.signatureExtra(id)` 沒變不重畫，點畫面出現底部「返回選單」「切換面板」（5 秒收起）。取資料、畫面、選擇都包 `pcall`，錯誤畫在畫面上。各模組說明分頁的「開啟畫面」不變（主機狀態畫面 `server.windowButton` 仍是 `server/topology-view.lua`）。多螢幕：一塊螢幕一個面板、依那塊大小排版，不切格、不輪播、不自動換面板（使用者定案）。
- 監控螢幕的解析度依螢幕拼了幾格（`lib/graphics/screenSize.lua`，使用者要求：拼法不同版面就不同）：讀那塊螢幕的 `getAspectRatio()`（`gpu.getResolution()` 只看階數、不管拼幾格，以前一律 `maxResolution()`，怎麼拼都畫一樣的版面），每格 48×24 字（OC 字高是寬的 2 倍，剛好填滿一格），高超過 3 格時整體等比例降低密度（資訊量停在 3 格高、字放大），不超過 `maxResolution()`。T3 對應：1×1 48×24、2×1 96×24、1×2 48×48、2×2 96×48、4×3 133×50。面板仍依字寬選版面，所以 1 格寬＝窄版、2 格寬＝兩欄、3 格以上寬＝寬版／表格。多螢幕在綁定、交換主選單螢幕時設定，每 10 秒比對拼法，變了就重設並整頁重畫；「開始監控」（`panelMonitor`）只在監控期間改主螢幕的解析度（graphics context），返回選單恢復原解析度，同樣每 10 秒比對。
- 機器顯示模組的畫面（說明分頁的「開啟畫面」、沒有區網連線時的「開始監控」）就是「機器」面板（`panelMonitor` + `machinePanel`），自動排滿整個畫面，不再讓玩家手動放置機器格（使用者要求）；有區網連線時資料用 `server.feed`，否則用本機最近一次的資料加本機忙碌率。舊的手動放置存檔 `settings/machineDisplayData` 不再使用。
- 機器監控面板（`lib/graphics/machinePanel.lua`，照定案草稿「Daedalus 機器顯示模擬」與「62 台模擬」）：外框「機器」，狀態 維修（problems > 0 或 BROKEN）／卡住（stuck）／停機（OFF、NOT FOUND）／運轉（active）／其餘閒置，沒有「失聯」（使用者定案）；問題機器（維修、卡住）排前，其餘依名稱（使用者定案：忙碌率只顯示不排序，位置不跟著數字跳）。寬 < 90：高 < 40 只列需要處理的（「其餘 N 台正常 · 大螢幕看全部」），全部正常時寫「全部 N 台正常」加各主機一列摘要（台數、1 時平均）；高 ≥ 40 加各主機摘要（台數、1 時平均長條、待處理數）；寬 ≥ 90 一台一行排成多欄（約 40 格一欄），放不下每 10 秒自動換頁，頁碼在右上（外框頂線）。資料是 feed 的 `machines`（加上 `h1`；忙碌率 0～100）。多螢幕「機器狀態」面板與「開始監控」的機器都用它。
- 礦物處理監控面板（`lib/graphics/orePanel.lua`，照定案草稿「Daedalus 礦物處理模擬」）：子網路礦物總數、各階段（長條＝占總數比例）、礦物機器（燈號：運轉綠、閒置黃、維修紅、停機灰）、總耗電與需要維修台數；不做各礦物比重（使用者定案）。寬 < 90 一欄、更寬兩欄；機器列不下時最後一列「……還有 N 台」。只用 `modules.tools.OreProcessing` 的回報。礦物處理設定頁的機器勾選有「搜尋機器」＋「篩選」／「清除」（名稱含關鍵字才列，英文不分大小寫；已勾的一律列在前面，搜尋字串不存檔）。
  - 主機狀態畫面與「主機狀態」面板（`lib/graphics/hostPanel.lua`，照定案草稿 artifact「Daedalus 主機狀態：網路拓撲」；資料是 `server/topology-view.lua` 的 `collect()`）：樹由左往右，Main 在左、子主機用 ┌├└┼ 往右分支、子主機串的子主機再往右一層（找不到父節點掛在 Main 下）。狀態（使用者定案，`node.status`）：在線綠、模組錯誤黃、逾時（45 秒沒收到）黃、沒回報（90 秒）紅；連到沒回報主機的線紅色加 ✕；回報封包不畫（使用者定案：不需要動畫）。頂端「N 台 在線 沒回報 模組錯誤（有逾時才列）」，右上「更新 HH:MM:SS」（使用者要保留）。寬 ≥ 90 且放得下時每台 6 列的框（名稱、元件長條 n/m、TPS、模組縮寫＝名稱前 2 字（不列區網連線）或「錯誤 n」／「逾時」／「沒回報」）；否則每台 2 列（● 名稱、元件 n/m，欄寬 ≥ 24 時後面接「TPS 數字」）；層數或台數放不下退回直式清單（每台一列、多欄）。「需要處理」（沒回報寫「沒回報，檢查電源或網卡」，不寫秒數，使用者定案）在樹下面；寬 ≥ 125，或寬 ≥ 90 且高 < 36（2×1 的 96×24，使用者定案）改放右側欄，下面接「各主機模組」；高 ≥ 30 最後一列圖例。TPS（使用者要的可選功能，2026-12-18）：每台主機（含子主機）由區網連線每 30 秒（使用者定案）用 `lib/components/tpsCard.lua` 讀自己插的 TPS 卡一次（2 tick），放進 `server._host.tps` 跟著每 5 秒的主機狀態回報（Main 的本機節點用同一份快取，畫面重畫不讀卡）；框裡顯示所在維度的 TPS 與平均 tick 毫秒（≥ 19 綠、≥ 15 黃、其他紅），沒插卡寫「缺少TPS卡」、讀失敗寫「TPS讀取失敗」（不算模組錯誤）、舊版主機寫「TPS ?」、顯示端不寫；標題列更新時間左邊是整台伺服器 TPS（先取 Main 的）。有沒有卡、讀不讀得到算拓撲改變，數字只覆寫。重畫（使用者定案）：拓撲變了（主機增減、上下層、狀態、錯誤訊息、模組、螢幕大小；`hostPanel.layoutKey`）才整頁重畫框線，平常只覆寫元件數字、長條、TPS 與更新時間（`hostPanel.drawDynamic`）：監控面板經 `panels.render` 用畫面緩衝的 `fb:patch`（只貼畫到的那一段），主機狀態畫面直接畫在螢幕。主伺服器 `update()` 每 2 秒檢查一次（暫停時不更新）。按的那塊螢幕（`renderer.getScreen()`）暫時當主螢幕，監控期間停用多螢幕同步。
- LOGO（`lib/graphics/logo.lua`，使用者核准的版本）：11×11 方形迷宮，牆依離外框的圈數上色（最外圈青、第 2-3 圈藍、內圈紫），右下出口外 3 格品紅翅膀；用半格字元，一格 = 上下兩個像素，兩色時用前景＋背景，迷宮加翅膀 13 欄 × 6 列。DAEDALUS 是 4×7 像素字、字距 1（39 欄 × 4 列）、黃銅色。README 的 GIF 由 `docs/boot-animation.py`（Pillow）讀 `logo.lua` 的資料與時序產生，改 LOGO 或動畫後重跑。
  - 主選單：右下角（右側面板下方、底部操作列上方 6 列），主角是專案名稱：左邊 DAEDALUS 像素大字（第 2-5 列）、下面灰色 credit（第 6 列），右邊迷宮，底部對齊；右側面板因此短 6 列；狀態列不再有 DAEDALUS。螢幕小於 `cornerLogoFits`（寬 < 121 或高 < 30）時只在倒數第 2 列右邊放 DAEDALUS 一行字。
  - 呼吸燈：`event.timer` 每 0.25 秒只重畫翅膀 3 格的前景色（右下角那 3 格，同時寫進 LOGO 自己的緩衝區），8 位元色深 6 步來回，以下亮暗各半。進入監控、開啟模組畫面、命令列、重新開機、儲存設定時 `stopBreathing()`；`refreshMenu()` 在主選單在前景時重新啟動。計時器發現主選單不在前景、或主迴圈超過 3 秒沒跑時自己停掉。彈出選單開著（`renderer.focused()`）時跳過。不做多螢幕同步。
  - 開機流程（使用者決定）：先載模組並顯示讀取條（`menu.lua` 的 `loadingBar`，直接畫在螢幕，每載一個模組推進一格並標名稱，最後一格是檢查更新），全部載完才從頭完整播開機動畫（`logo.bootAnimation(gpu)`，依時間排好每一格，`step()` 畫出到期的；落後超過 0.1 秒就把時鐘往後挪、不一次補完；每次畫在螢幕緩衝區 0），動畫播放時模組已照常執行，播完才 `buildMenu()`。`nidas_boot.lua`（OS 開機階段）不畫 LOGO（使用者要求拿掉舊的開機 LOGO）。
- 多螢幕（`lib/graphics/screens.lua`）：主 GPU（`component.gpu`）以外的每張 GPU 綁一塊沒被用的螢幕，當監控螢幕，各顯示一個面板（`lib/graphics/panels.lua`：主機狀態、機器狀態、電力、各主機各模組的回報）。點那塊螢幕出現選單：選面板，或「把主選單移到這塊螢幕」（兩張 GPU 交換螢幕）；選擇存 `settings/screenPanels`（[螢幕位址] = 面板代號）。renderer 不處理這些螢幕的點擊、多螢幕同步也跳過它們（`renderer.setOwnScreens`）。面板只用 feed 資料畫（`server/feed.lua`，`server.feed(keys)`），不讀模組自己的狀態，直接畫在螢幕、不開 GPU 緩衝區、資料沒變不重畫（每 2 秒檢查）；每塊螢幕的錯誤只顯示在那塊。只有一張 GPU 時不變。
- 監控面板的畫面緩衝（`lib/graphics/frameBuffer.lua`，照 NIDAS 的做法）：OC 畫在 GPU 緩衝區的 set/fill 不扣 GPU 預算，只有 bitblt 貼上螢幕才算、依面積計。「開始監控」（`panelMonitor`）、多螢幕（`screens`，每塊螢幕一個）、自動補貨的「補貨監控」都先把面板整頁畫進自己的緩衝區，再只把內容有變的列 bitblt 上螢幕：畫圖時拿到的 gpu 包了一層，`setActiveBuffer(0)` 換成緩衝區，`set`／`fill` 照畫並記下每列的座標、文字、顏色，和上一次比對，框線、標題那些列不會再送。面板程式不用改，但只能用傳進來的 gpu 畫（不要用 `graphics.text` 或 `graphics.context().gpu`）。比對以紀錄為單位，只貼有變的那一段（span）：新舊紀錄數相同時取有差異的紀錄（新舊都算）的範圍，否則從第一筆不同到列尾；相鄰列合併後面積不超過分開貼的 1.25 倍才合併。所以只有數字變時只貼那幾格（各面板「只刷數值」都靠這層，不用各自寫）。強制重畫、錯誤畫面、選單蓋過時整頁貼（`invalidate`）；只改幾格用 `fb:patch`（上一次整頁畫成功、尺寸沒變才行，`fb:canPatch`；畫到的列清掉紀錄，下次整頁畫一定重貼），面板一律經 `panels.render` 畫；配置緩衝區失敗時直接畫在螢幕上。多螢幕同步（`renderer.multicast`）沒有同步對象時不配置整頁緩衝區。
- 面板畫筆（`lib/graphics/panelKit.lua`）：機器、電力、主機狀態、礦物處理、自動補貨面板共用 `panelKit.pen()` 的 `put`／`putRight`／`line`／`bar`／`box`／`frame`，每次畫之前 `pen.bind(target)`；新面板照用，不要再各自複製一份。`panels.lua` 的小工具（灰底長條）另一套，沒有併。
- 大模組的檔案分工：模組檔（啟用清單裡的路徑，不能改）留畫面、設定與存檔，邏輯放同名資料夾：`modules/tools/autostocker/crafting.lua`（下單、追蹤、逾時、回報、多主機協調）、`modules/tools/autostocker/editor.lua`（補貨編輯頁）、`modules/displays/machineDisplay/utilization.lua`（忙碌率與卡住）、`modules/displays/transposerSettings.lua`（轉運器設定清單）。拆出去的檔案是 `require(路徑)(共用參數)` 的工廠函式，共用的表從參數傳入，不用全域變數。
- 模組的畫面狀態（`inView`、`initialized` 等）一律用模組內的 `local`，不要用全域變數（自動補貨與流體選擇曾共用而互相干擾）。

## 自動補貨

- 物品鍵（`modules/tools/autostocker/itemKey.lua`）：`英文名稱|damage|內部名稱`（v1.94 起；照 AE2FC 等級維持器用物品 ID 找樣板，同名的不同物品不會抓錯）。舊格式 `英文名稱|damage` 開機後在背景轉一次（`autostocker.lua` 的 `convertLegacyKeys`，每秒 2 項）：用英文名稱查樣板取第一個（和舊版下單抓的同一個）的內部名稱，目標量、每項選項、追蹤中的單（`crafting.renameKey`）一起搬並存檔；同名的有好幾個時寫紀錄請玩家到編輯頁確認；查不到樣板的留舊鍵、5 分鐘後再試。樣板清單存檔有舊鍵時排一次背景重讀（`migratePatternCache`）。找樣板（`findCraftable`）先 `getCraftables({name, damage})`，查不到退回 `{label, damage}`，結果都比對內部名稱（`itemKey.matches`）。第一段一直是英文名稱，`getName`、中文名稱、型態分類不用改。
- 設定水位下限與上限（遲滯），低於下限才補到上限；分批補（使用者要求）：每批最多目標量的 `batchPercent` %（設定頁「每次下單(%)」，預設 2，最少 1 個、不超過缺的量），上一批做完才下下一批，直到庫存到目標量（`crafting.lua` 的 `filling`）。
- 挑 CPU 的規則在 `lib/utils/cpus.lua`（`list`、`reservedSet`、`pickFree`），自動補貨與注魔共用。
- 挑 CPU（照 AE2FC 等級維持器；使用者定案：AE 設成「仅限玩家」的 CPU 不用）：下單一律不指定 CPU、不逐台試，交給 AE 挑（`request(數量, false)`：prioritizePower = false，AE 挑協處理器最少、容量最小、放得下的那台，大 CPU 留給玩家）。GTNH AE2 的 `CraftingGridCache.submitJob` 只在沒指定 CPU 時檢查允許模式（機器來源不用 ONLY_PLAYER 的）；指定名稱時不檢查允許模式、OC 又只取第一台同名的，玩家專用的 CPU 曾被佔走。`getCpus()` 讀不到允許模式，只用來看有沒有空閒的。保留給玩家的 CPU 一律在遊戲裡設成「仅限玩家」：設定頁的「保留CPU」（`reservedCpus`）已拿掉、舊存檔的值不再使用，面板 CPU 概況的 `reserved` 一律 0。AE 回 `request failed (missing resources?)` 時，那一輪讀到的 CPU 全部在忙才記 `nocpu`（下一輪 10 秒再試，不另外等），否則記缺料（見下方「缺料紀錄」）。認 CPU（只看 CPU 忙／閒、在記憶體計時）：下單前記下忙碌的 CPU 索引；計畫算完後「下單前空閒、現在忙碌、沒被其他單認走」的剛好一台就是這張單的（`identifyCpus`，下單後 300 秒內每輪試）；同時多台變忙才用物品比對分（CPU 物件的 `finalOutput`／`pendingItems`／`activeItems`，`itemKey.matches`），分不出就不猜。認到後每輪（每 10 秒讀一次 `getCpus()`）看那台：被看到空閒或名稱、容量、協處理器變了就當單已結束（`cpuEnded`），不再取消它。
- 卡住改看進度（照 AE2FC，取代固定 50 分鐘）：認出的那台 CPU 的 `pendingItems`／`activeItems`／`storedItems` 數量（`cpuProgress`，有 size 加 size，回傳格式未 dump）每輪比對，有變就記時間（`progressAt`）；`stuckMinutes`（設定頁「卡住取消(分)」，預設 20，0 = 不取消，存在 `settings/autostockerConfig`）分鐘沒變才取消：那台從認到起一直在忙、還是同一台、讀得到 `finalOutput` 時還是這個物品，才 `cpu.cancel()`（OC 1.12.71-GTNH 的追蹤物件沒有 `cancel`），紀錄 `timeout`；取消不了記 `timeoutKept`。認不出 CPU 或讀不到進度時無法判斷，同樣久之後只提示一次「卡住請手動取消」，不記逾時。舊存檔的 `timeoutMinutes` 不再使用。
- 判斷單子結束（2026-12-25 修「取消或做完看不出來、之後不再下單」）：追蹤物件的 `isDone`／`isCanceled` 只轉述 AE 的 `CraftingLink`，可能兩個永遠是 false（依原始碼：ME 網路重組後 link 綁在舊網路；成品先交完、剩下的樣板後來才推完），以前這種單一直留著，佔滿 `maxCpus` 後每輪都停在第一項。追蹤物件沒有結果時改由 CPU 判斷（`crafting.lua` 的 `goneFromCpus`，每 10 秒一輪）：認出的那台變閒 2 輪；認出的那台連續 2 輪 `finalOutput` 回 `Nothing is crafted`（成品交完）；認不出或清單順序變了時，連續 3 輪沒有任何忙碌的 CPU 在做這個物品（有 CPU 讀不到、清單是空的不算；AE 還在算計畫時不判斷，最久 600 秒）。庫存多了這一批的量記 `done`，否則記 `ended`（面板「已結束」）。看錯也不會重複下單，下單前照樣掃 CPU；`finalOutput` 回 `Nothing is crafted` 的 CPU 不算在做。單一合成單、單一項目、回報各自包 `guard`，錯誤經 `crafting.takeProblem()` 標在主選單，不會讓整輪停下。
- 下單診斷：`tools/aedump.lua`（遊戲內在補貨主機的 shell 執行，結果寫 `/home/aedump.txt`）列 `getCpus()` 欄位、照自動補貨的方法找樣板（列出同名的所有樣板），並真的下單（預設 1 個）每秒記追蹤物件各方法的回傳；不進平板安裝包。遊戲內 dump 結果（dev-1.88）：`getCpus()` 每台 `{busy, coprocessors, name, storage, cpu}`（`cpu` 有 activeItems、cancel、finalOutput、isActive、isBusy、pendingItems、storedItems）；樣板物件 getStack、request；合成追蹤物件（CraftingStatus）isDone、isCanceled、isComputing、hasFailed（回傳 是否失敗, 原因；沒失敗時原因是 "no link"）。CPU 名稱可以重複（使用者的 CPU 有多台都叫「自動」「手動」，不少台沒名字）。OC 原始碼（GTNH OpenComputers 的 `NetworkControl.scala`）：`request(數量, prioritizePower, cpuName, ignoreMissing, lite)`；指定名稱時取 CPU 清單裡第一台同名的（`collectFirst`，不看忙不忙），那台忙時 `submitJob` 回 null，狀態 `hasFailed` = true、「request failed (missing resources?)」；計畫算不出來是「request failed (missing resources)」；沒指定名稱由 AE 自己挑（照允許模式）。`request` 是非同步的（另一條執行緒算計畫，之後才在伺服器執行緒 submitJob），剛下單的 CPU 在 `getCpus()` 還是空閒；指定名稱時同一輪接著下的單會挑到同一台而被拒（dev-1.90 以前的做法，已改成不指定 CPU）。追蹤物件 `reason` 預設 "no link"，`isDone`／`isCanceled` 在還沒拿到 job 時回 `(not failed／failed, reason)`。
- `hasFailed` 只信原因是 `request failed (…)` 的：OC 1.12.71-GTNH 的 `CraftingStatus.save()`（世界存檔、區塊卸載）把還沒做完的單設成 `failed = true`、原因留預設 `"no link"`，單子其實還在跑；以前當成失敗丟掉追蹤再重下，同一物品佔了好幾台 CPU（使用者回報鈦錠 5 台、紀錄「F … no link」）。`missing resources?`（有問號）不只是沒有 CPU：依 AE2 rv3-beta-1104-GTNH 原始碼，`CraftingJobV2` 缺料時用 `SimulateMissingItemResolver` 假裝有料把計畫算完（`wasSimulated`），future 不會被取消，OC 接著 `submitJob`，`isSimulation()` 讓它回 null，所以缺料也是這句（2027-01-01 查證；以前把它全記成 `nocpu`，缺料單因此從畫面消失）。沒問號的 `missing resources` 只在計畫算到一半出錯被取消時出現。`failedReason` 回傳（中文說明, AE 原文）。
- 失敗原因：下單後立刻與追蹤時都看 `hasFailed`，失敗當成被取消處理（記 `nocpu` 或缺料）；中文說明寫進紀錄的 `why` 與主選單紀錄。
- 缺料紀錄（使用者要求 2027-01-01：缺料的單要留在監控畫面，事後找得到；`crafting.lua` 的 `noteShortage`／`clearShortage`）：`shortages[物品鍵] = {since, last（os.time()）, n 試了幾次, amount 上次下單量, why AE 原文}`，存 `settings/autostockerShortages`（變動後最多每 5 秒存一次，stop 時存），重開機後還在。第一次缺料與原因變了才寫進最近補貨（重試不洗版）。清掉的時機：之後一次下單真的送上 CPU（`isComputing` = false 且沒失敗，`tracker.submitted`；不是一下單就清，AE 還沒算完）、庫存到目標、項目停用、項目刪掉（清單整個是空的時不清，避免存檔還沒讀到就清光）、補貨編輯頁修改區第 17 列的「清除缺料」（本機呼叫 `crafting.clearShortage`，別台送 `autostocker_set` 的 `{clearShortage = 物品鍵}`，舊版子主機不認）。和卡單自動清空無關：缺料單沒上 CPU。
- 同時最多佔用 `maxCpus` 台（設定頁「最多佔用CPU」，預設 4，0 = 不限；追蹤中的單一張算一台，滿了這一輪剩下的等下一輪）。`cpus.reservedSet`、`cpus.pickFree` 只剩注魔在用。
- 開機就讀目標量與樣板並開始補貨，不必先開畫面；設定 `enabled` 關閉時不下單。
- 防重複下單（照 AE2FC 等級維持器）：記錄追蹤中的製作物件；而且每次下單前都掃 `getCpus()`，忙碌的 CPU 在做同一個物品（玩家或別的系統下的也算）就這一輪不下，紀錄「AE 已經在做 物品（CPU 名稱）」每物品最多 300 秒一次（`crafting.lua` 的 `busyMaking`）。不靠記憶體裡的追蹤，所以世界存檔、OC 重開機後也不重複。先看 `finalOutput()`；那台沒接合成監控器讀不到時退回看 `pendingItems`／`activeItems` 有沒有它（中間產物也會擋：寧可晚補也不重複佔 CPU）；比對用 `itemKey.matches`；回傳格式照原始碼，未 dump。
- 同一個 ME 網路只有一台主機下單（`modules/tools/autostockerLease.lua`）：負責的主機每 10 秒在 `constants.autostockerLeasePort`（0xA57）廣播 `autostocker_claim`（網路代號, 主機名稱）；新啟用的先聽 21 秒，聽到就待命，35 秒沒聽到就接手，同時負責時名稱小的留下。網路代號是 CPU 指紋（`getCpus()` 每台的名稱、容量、並行處理器數排序後串起來；使用者選定，不加手動名稱欄；`storage`、`coprocessors` 欄位名稱待遊戲內核對）。待命時 `autostocker.getStatus()` 回傳「待命」與負責主機，主選單顯示在清單與說明分頁（runtime 支援模組的 `getStatus()`、舊介面的 `stop()`）。
- 回報（`modules.tools.autostocker`）另帶 `power`（ME 控制器電力，AE/t：`injection` 產、`usage` 耗、`idle` 待機、`stored`、`maxStored`，每 10 秒讀、方法不在就略過，未 dump 核對）與 `history`（最近 30 筆補貨紀錄 `[序號] = {time = os.time(), item, result, amount}`，result 存英文：`done`、`failed`、`canceled`、`timeout`、`timeoutKept`、`lost`、`nocpu`、`ended`）。ME 容量與物品種類數 OC 讀不到，不做。
- 跨主機設定：回報另帶補貨清單，每項一個頂層鍵 `item:<物品鍵>` = `{n 名稱, t 目標量, s 上次查到的庫存, c 製作中, f 缺料中（缺料紀錄還在）, fs 開始缺料的 os.time(), fn 試了幾次, fa 上次下單量, fw AE 原文, q 分批補中, p 每次下單%, off 停用}`；另有 `crafts`、`cpus`（stock／free／reserved／reservedBusy／other）、`powerLog`、`lowPercent`、`listVersion`（清單版本）、`listCount`（項目數）、`search`（Main 要的樣板搜尋結果 `{q, r = {{k 物品鍵, d 顯示名稱}}, n, more, loading}`，序列化約 4500 位元組內）（頂層分開，report 才能依頂層鍵切段）。子主機的清單是正本：Main 的改動經 `server.downlink.send(主機, "autostocker_set", 內容)` 送回那台，由它存檔並照自己的租約下單，Main 不替它補。內容：`{label, target[, p, off]}`（0 = 刪除；舊版 Main 只送 label/target，選項不動）、`{label, target = 0, delete = true}`、`{enabled}`、`{resend = true}`（`report.resend()`，下次整包重送）、`{search = 關鍵字}`。子主機在 `update()` 登記處理（需要區網連線）。
- 補貨編輯頁（`modules/tools/autostocker/editor.lua`，照定案草稿 artifact「Daedalus 補貨編輯模擬」；說明分頁的「開啟畫面」）：清單優先，上方切換主機（本機、Main 上有回報自動補貨的子主機）與自動下單開關；每列 物品／目標／目前／狀態（同步中、未確認、停用、合成中、缺料、逾時、排隊、未查、達標、待補），分頁按鈕（不用滾輪），每 2 秒只重畫內容有變的列。點一列在右側（寬 < 100 時蓋住清單）修改 補貨至、每次下單%（0 = 用設定頁的 `batchPercent`）、啟用；儲存、刪除（按兩次確認）、取消。「＋新增」換成選樣板：搜尋框（中英文）＋分頁結果、已在清單的標「（已在清單）」，加入清單後留在選樣板（搜尋、型態、頁碼不變，可連續加入；使用者要求，遠端與平板相同），按「返回清單」才離開；本機在記憶體搜尋樣板清單，子主機送 `{search}` 等它回報。每項選項另存 `settings/autostockerItems` = `{version, items = {[物品鍵] = {p, off}}}`，`stockingLevels` 格式不變；任何改動 version + 1。子主機的改動那一列顯示「同步中」，回報對上才清掉，60 秒沒對上標「未確認」並請它整包重送；Main 每 2 秒比對 `listVersion`（變了）與 `listCount`（和收到的 `item:` 數不同），就請子主機整包重送（30 秒一次）。所有畫面步驟包 `pcall`，錯誤畫在畫面上。
- 選樣板依礦詞的型態分類（使用者定案：只依型態，不依材料；`modules/tools/autostocker/oreTypes.lua`）：讀樣板時 `getStack()` 的 `oreNames`（OC 設定 `debug.insertIdsInConverters` 開著才有；OC 預設關，GTNH 整合包遊戲內讀得到，使用者確認）存進樣板清單（`craftablesList[物品鍵]` = 礦詞清單，讀不到礦詞或舊存檔是 `true`）。型態 = 礦詞開頭的小寫字（後面接 `Gt` 的連 `Gt`，`wireFine`、`stickLong` 另算，`gearGt` 併入 `gear`），認得的翻中文、認不得照原字；一個物品可在多個型態，沒礦詞的歸「其他」。分類在樣板清單或中文名稱變了時重算（`autostocker.lua` 的 `patternTypeIndex`，讀取中最多每 10 秒）。畫面：搜尋列旁「含沒礦詞的：開／關」（預設關）；寬螢幕左欄型態按鈕附數量（「全部」第一、依數量排、「其他」最後，放不下時「更多 ›」換頁），窄螢幕第 4 列橫排；清單每列 名稱、礦詞（灰）、「（已在清單）」；搜尋只在目前型態裡（中英文名稱、礦詞）；點物品右側出現新增區（加入清單）。子主機：Main 送 `{search, type, all, page, rows}`，子主機只回傳那一頁與各型態數量（約 4200 位元組內，超過標 `cut`）。整份樣板都沒有礦詞時退回純搜尋清單（沒有型態欄）。
- 遠端補貨（使用者定案：隨手補貨，任何一台都能遠端看、改某台的補貨清單）：一律經 Main。`server/downlink.lua` 的 `downlink.request(目標, kind, 資料)`：非 Main 送 `remote_request`（序列化 `{id, target, kind, data, from}`，經 uplink；直送時最後一個參數是名稱），Main 依 id 去重，目標是自己就直接交給處理函式，否則 `downlink.send` 往下送；回覆也是 request（目標＝發問的那台）。處理函式收到 `(資料, from)`。舊版 Main 不認 `remote_request`，發問端只會等不到回應。`modules/tools/autostocker/remote.lua`：`hosts()`（Main 讀收到的回報含自己，其他主機用 feed 的 `index` 與 `report|主機|modules.tools.autostocker` 向 Main 要）、`send`（`autostocker_set`，帶 `from`，紀錄寫「誰 改了補貨單」）、`search`（帶 `reply` = 本機名稱，目標收到就立刻回 `autostocker_search_result` `{host, result}`，不等 10 秒的回報；舊版目標照舊放回報的 `search`）。以單一物品為單位、最後送到的生效，沿用「同步中／未確認」。自動補貨的編輯頁也用它（子主機現在也能改 Main 與別台）。
- 遠端補貨編輯頁（`modules/tools/autostocker/remoteEditor.lua`）：本機沒跑自動補貨也能開，是 `editor.lua` 的遠端模式（`shared.remoteOnly`、視窗 `remoteStock`）：沒有「本機」、不碰 ME、不讀樣板，選樣板只列目標主機有樣板的、分頁由目標主機篩；搜尋 3 秒沒回應寫出來並給「重試」；送不出去（沒連上、沒路徑）立刻顯示，窄螢幕顯示在底部那列；補貨至旁有快捷鈕 64／1000／5000／1萬／×2（放不下時整排移到下一列）。清單名稱用回報的 `n`（中文，平板沒有中文名稱檔）。入口：「開始監控」的自動補貨面板點畫面後的「補貨編輯」（`panelMonitor`），返回時重開同一個面板；主選單監控期間每圈 `remoteEditor.tick()`。
- 顯示端（平板，`lib/utils/displayMode.lua`）：有 `tablet` 元件或 `enabledModules.displayOnly = true`。不讀機器、電力（`server.update` 略過），不回 `uplink_probe`（不當別台的上層），主機狀態回報 `_host.display = true`，Main 的主機狀態標「顯示端」（青色；45 秒沒收到寫「顯示端（不在線）」灰色，不算沒回報、不列需要處理，計數另列「顯示端 n」）。平板解析度一律用 GPU 最大值（內建螢幕 `getAspectRatio` 只算 1 格，`screenSize.fit`）。開機直接進監控，打開上次的面板（`settings/displayPanel`），沒有紀錄就跳面板選單。
- 平板安裝（使用者定案：另外一個 `setup-tablet.lua`，`setup.lua` 不動）：同一套查 tag，但只看附了 `NIDAS-tablet.tar` 的 Release（沒有正式版附時退回開發版），不下載中文名稱，裝好後把自己複製成 `/home/setup.lua`、`/home/setup-tablet.lua`、`/home/NIDAS/setup.lua`（主選單的更新也裝平板版），並寫 `enabledModules`：`displayOnly`、`autorun`、啟用 `server`。`CI-master` 的 `tablet` job（排在 `release` 後、`continue-on-error`）用 `tar-exclude-tablet.txt`（`--anchored --no-wildcards-match-slash`：拿掉 hud、data、docs、location-robot、modules 裡除了 `modules/tools/autostocker/` 的 editor／oreTypes／remote／remoteEditor 以外的檔案）打包並附到同一個 Release，約 640 KB。
- 模組回報漏送：`report.collect()` 送出前就把內容記成已送，有一段 `uplink.send` 失敗那段差異就補不回來（以前要等 300 秒整包重送），所以 `core/net.lua` 有失敗就 `report.resend()`。子主機清單沒同步到 Main 的原因之一。
- 樣板清單（只給編輯畫面用）漸進讀取（使用者要求：讀到哪些先顯示、邊讀邊存）：不用 `getItemsInNetwork`（AE2 在伺服器主執行緒轉換整個 ME 網路，大網路會卡住整台伺服器，Main 也跟著停）；OC 的 AE2 驅動沒有分頁呼叫，折衷是 `getCraftables()` 一次，再每 0.5 秒 `getStack` 5 個。讀到的立刻加進清單，畫面最多每 10 秒刷新；每 30 秒存清單與進度（`settings/autostockerPatternLoad` = `{index, total, fromStart}`，讀完為 `{done = true}`）。開機有未完成的進度就在背景接著讀，總數沒變從存的位置繼續；只有從頭讀完的一輪才取代整份清單。
- 目標量（`settings/stockingLevels`）只在開機讀一次、讀進同一個表；任何改動每秒比對後立刻存檔，關畫面也存。舊版只在按「加入補貨清單」時存、每次開畫面又從存檔讀回，沒按就離開會被蓋掉。
- 中文名稱：`lib/utils/itemNames.lua` 查 `data/item-names.txt`（`docs/item-names.py` 從 GTNH-Translations 產生，流程在 `docs/development.md`）；只查樣板清單與目標量裡的名稱（每 10 秒看清單數量有沒有變），`update` 裡每次讀 300 行，讀完一輪刷新畫面。顯示用 `itemNames.display`，搜尋用 `itemNames.matches`（英文不分大小寫或中文）。存檔與鍵仍是英文。搜尋框（`gui.textInput`）收中文字元與貼上（`clipboard` 事件）。
- 補貨監控底部「< < < 返回選單」回主選單、「補貨編輯」回補貨編輯頁（編輯頁的「補貨監控」開監控，兩頁互相切換）；三種版面右上都有「更新 HH:MM:SS」：呼叫端的 key（`panels.signatureExtra` ＋資料）不含時間，時間另由 `panels.clockTick` 判斷；key 沒變時 `panels.render` 只用 `fb:patch` 重畫那一格（`panelKit.drawClock`，合成計時同一套），資料變了才整頁畫（使用者定案 2026-12-22）；合成中依開始時間排（最早開始的在前，跑最久的最上面）。
- 補貨監控（`lib/graphics/stockPanel.lua`，照定案草稿 artifact「Daedalus 自動補貨模擬」）：不列逐項庫存（使用者定案）。外框「自動補貨 · ME」：負責／待命、ME 一行「產 耗 淨 儲」（儲 = stored／maxStored）、補貨達成率（達標項目／全部）與計數（達標、合成中 `c`、排隊 `q`、缺料 `f`、逾時＝該物品最近一筆紀錄是 timeout／timeoutKept／lost 且未達標）、需要處理（逾時）、合成中（`crafts`：物品、CPU、分鐘）、排隊、CPU 概況（`cpus`）、最近補貨（時間 `os.date`）、寬版加 ME 近 1 小時產／耗趨勢（`powerLog`，每 60 秒一點留 60 點）。缺料清單（使用者定案 2027-01-01，`drawShortages`）：標題「缺料清單 N 項」，最近開始缺料的在前，每項一列「缺料 HH:MM 起 · 試 N 次 · 上次 N」（放不下改「缺料 · N 次」），放不下的最後一列「還有 N 項缺料，完整清單在補貨編輯頁」；三欄、兩欄時鋪滿左欄 ME 下面的整塊（ME 那塊高度固定；兩欄時最近補貨用剩下的列），一欄時放最下面（頁尾上方，最多一半高度）；計數的「缺料」＝缺料清單筆數。三欄時右欄上 1/3 最近補貨、下 2/3「合成 CPU」（使用者定案 2027-01-01，`drawCpuJobs`）：回報的 `cpuJobs` = `[i] = {n CPU 名稱, f 成品（中文）, m 分鐘, e 開機前就在做（顯示「≥」）, a 自動補貨下的}`、`cpuSkipped`（超過合成計時「最多追蹤CPU」的台數），資料來自合成計時的 `craftTiming.cpuJobs()`，時間用 Daedalus 自己看到 CPU 開始忙的時間（不用 ME 的），自動補貨的單取下單時間，做最久的在前；舊版主機沒有 `cpuJobs` 時整欄給最近補貨。版面：寬 < 90 一欄、< 125 兩欄（左 ME＋缺料清單＋最近補貨、右補貨）、更寬三欄（ME＋缺料清單｜補貨｜最近補貨＋合成 CPU）加底部說明。ME 容量、物品種類不做。只用回報資料：自動補貨畫面底部「補貨監控」用本機最近一次回報（`crafting.reportData()`），每 5 秒檢查、有變才重畫（使用者定案；「開始監控」與多螢幕的自動補貨面板也是 5 秒，`panels.refreshSeconds`，其他面板 2 秒）；多螢幕的「自動補貨（主機）」面板用 feed 的回報；錯誤只畫在畫面上。中文名稱只有跑自動補貨的主機查得到，所以那台組回報時就把名稱換成中文（使用者定案：`crafting.lua` 的 `reportName`，用於 `item:` 的 `n`、`crafts` 的 `i`、`history` 複本的 `item`；名稱檔還沒讀到時是英文），Main、子主機、平板直接顯示，不需要名稱檔。存檔、紀錄本身與物品鍵仍是英文；遠端修改一律送物品鍵（`label = 物品鍵`），不送名稱。
- 下單失敗後進入冷卻。
- 下單檢查每 10 秒一輪（使用者要求，`crafting.lua` 的 `checkInterval`）：一輪開始時檢查完成／卡住、排好有目標量的項目（依物品鍵排序，起點每輪往後挪一項，照 AE2FC：查到一半停下時後面的項目也輪得到，一直失敗的項目不會每輪排最前），之後每次 update 查 10 項庫存分攤，查完等下一輪；以前模組沒設 interval，每次主迴圈（約每 tick）都查 10 項庫存、檢查所有追蹤中的單。沒有空閒 CPU 時這一輪剩下的不查，提示最多每 300 秒一次。回報（每秒有變才送）、ME 電力（10 秒）、CPU 指紋（10 秒）、畫面與背景讀樣板不受影響。
- 所有 ME 呼叫一律包在 `pcall` 裡。
- 電量低於門檻時暫停大量補貨。
- 只查有設定目標量的項目：用 `getItemInNetwork({name=內部名稱, damage=...})` 精確查數量，不用 `allItems()`／`getItemsInNetwork(filter)` 掃整個 ME（後者在 OC 端仍會轉換全部物品）。
- 樣板物品：OC 1.12.24-GTNH 起 Craftable 的方法是 `getStack()`（舊名 `getItemStack()` 留作退路）。`request` 回傳 nil（含 `nil, 錯誤訊息`）時也清掉 `resolved` 快取，下次重查。

## 合成計時

- 自動補貨的一部分（使用者定案 2026-12-22：不再是獨立模組，主選單不單獨列，啟用自動補貨就會跑，卡單自動清空也是）：`modules/tools/autostocker/craftTiming.lua`，由 `autostocker.update` 呼叫、包 `pcall`，載入或執行錯誤經 `autostocker.getProblem()` 只標在主選單的自動補貨，不影響下單。設定在自動補貨設定頁下半。
- 相容：回報代號沿用 `modules.tools.craftTiming`（`lib/utils/report.lua` 的 `companions`：自動補貨啟用時它也算啟用，舊版 Main 與已存的面板選擇照樣能用；不併進自動補貨的回報，否則那個面板會跟著每 5 秒整頁重畫），存檔沿用 `settings/craftTimingConfig`。顯示模組清單時用 `report.withoutCompanions` 藏起來。舊存檔啟用的合成計時載入時略過（`menu.lua` 的 `mergedModules`），不替玩家啟用自動補貨（會下單），只在說明分頁提示。
- AE 合成 CPU 裡每批（樣板推一次）的投料與交回，算各物品每批耗時。元件呼叫只在 `lib/components/aeCpu.lua`（`list`、`items`、`finalOutput`、`fingerprint`），差值與佇列在 `modules/tools/autostocker/craftTracker.lua`，面板 `lib/graphics/craftPanel.lua`。
- 沒有 CPU 合成事件，只輪詢：每 `pollSeconds`（5）秒 `getCpus()` 一次，忙碌的 CPU 最多 `maxCpus`（8）台，之後每 0.5 秒讀一台（active＋pending 2 tick，新單加 finalOutput 1 tick），比照忙碌率的成本規則；精度約一輪的時間。投料 = pending 減少；交回 = 投料 − active 增量；FIFO 抵銷。耗時計算不讀 storedItems；成品靠 finalOutput（要接合成監控器）。
- 清除：CPU 變閒或換了一台就結束那張單，摘要進「最近完成」（6 張、`keepMinutes` 30 分）；每單 60 個物品、每物品佇列 32 筆；不存檔。設定存 `settings/craftTimingConfig`。
- 卡單自動清空（使用者定案；`craftTimingConfig` 的 `autoPurge`，預設開）：三項同時成立、連續 120 秒才 `cancel()`：`finalOutput` 明確回 `Nothing is crafted` 且 `storedItems` 有東西、`activeItems` 為空、`storedItems` 完全沒變。沒接合成監控器（`No crafting monitor`）標「無法判斷卡單」、不取消。共用合成計時的輪詢，只有 active 為空時才多讀。紀錄（時間、哪台 CPU）在合成計時面板上方，最多 3 筆。原始碼依據見 OC API 參考「CPU 物件」。
- 顯示：自動補貨畫面底部的「合成計時」頁（和補貨編輯、補貨監控互相切換，本機回報）；「開始監控」與多螢幕的面板選單在有回報的主機列「自動補貨：合成計時（主機）」（`report|主機|modules.tools.craftTiming`，和自動補貨／礦物處理的各主機面板同一套），5 秒檢查一次。不加進固定的五個面板。

## 轉運器（輸入倉）

- `lib/utils/transposers.lua`，設定存 `/home/NIDAS/settings/transposers`：`[轉運器位址] = {machine, input}`，`machine` 是主伺服器設定的機器名稱，面用 OC 的 sides 數字。清單列在機器顯示的設定頁（畫面在 `modules/displays/transposerSettings.lua`，`transposers.lua` 只管設定與讀取）。
- 機器顯示設定頁只列轉運器（＝接了轉運器的機器），沒接的機器不逐台列，標題旁收成一行「還有 N 台沒接轉運器（共 M 台機器）」（使用者定案）。
- 只讀不搬：清空輸入倉／輸出倉不由自動補貨（或任何現有模組）負責，之後交給另外規劃的巡檢模組（機器人）。
- 控制器旁適配器的 `gt_machine` 讀不到輸入倉內容，OC（GTNH）也沒有一般輸入匯流排的驅動，所以讀輸入倉一定要靠貼在輸入倉旁的轉運器。
- 機器顯示的「卡住」：允許運作但不運轉（IDLE）、輸入倉有東西，持續 `stuckSeconds`（預設 60 秒）以上；只在 IDLE 時才呼叫轉運器。沒接轉運器時 `stuck = nil`（無法判斷）。
- 不算「有東西」：編程電路板 `gregtech:gt.integrated_circuit`（輸入匯流排最後一格）；設定頁標成「ME庫存」的轉運器不讀（ME 庫存型匯流排／輸入倉只顯示幽靈物品），視為無法判斷。
- `getAllStacks`、`getFluidInTank` 的實際回傳格式尚未在遊戲內 dump，程式都有退路且包 `pcall`；dump 後要回來核對。

## 機器顯示忙碌率

- 平均 EU/t（機器資訊規格定案）：和忙碌率共用同一次取樣、同樣 1 分／10 分／1 時（`e1`、`e10`、`eh1`），兩次取樣之間的 EU 估成「這次讀到的 EU/t（`probablyUses`，不運轉算 0）× 兩次取樣之間的 tick 數」，用同一個依間隔加權的 EMA，所以存的就是平均 EU/t（不存總 EU）；保存比照忙碌率。回報 `modules.displays.machineDisplay` 每台多帶整數 `e1/e10/eh1`（子主機自己算好送 Main），feed 的 `machines` 帶 `eu10`、`euH1`；機器面板寬版每台那一行在最右邊顯示近 1 小時平均 EU/t（黃字，欄寬不夠時省略忙碌率長條）。
- 每台存 1 分、10 分、1 小時三個 EMA（`alpha = 1 - exp(-dt/週期)`），不存歷史、不存檔；只取本機機器（狀態沒有 `source` 的）。子主機的機器在 Main 上沒有本機統計，改讀那台子主機回報的 `modules.displays.machineDisplay`（整數百分比，換回 0～1；子主機要啟用機器顯示才有）。
- 主機狀態（給監控牆）：模組回報 `server` 除了機器清單，還有 `_host`（位址不會以 `_` 開頭）：`parent`（上層主機名稱）、`mode`、`depth`、`errors`（`runtime.errors()`：載入失敗 `load` 與 300 秒內的執行錯誤 `run`，訊息截 200 字）、`components`（`{count, limit, bus}`；`limit` = CPU／APU 階數算出的 8／12／16 加主機設定頁「元件匯流排」手填值，CPU 認不出時為 nil；`lib/utils/components-limit.lua`，`getDeviceInfo` 的 product 寫法未 dump 核對）。
- 子主機的機器（`server/remote-machines.lua`）：每台主伺服器把自己讀的機器以模組回報 `server` = `{[位址] = 名稱}` 送出（有變才送）；Main 依這份清單列出子主機目前的機器（`state.allMachines()`，機器顯示選單名稱後面帶「@主機名」），清單裡沒有的、或那台主機過時（90 秒）的，就從 `statuses.multiblocks` 移除。不做「失聯」狀態、不保留舊資料，子主機的機器狀態也不存檔（使用者決定：子主機看到什麼就傳什麼）。沒送清單的舊版子主機，機器在它還有回報時保留。
- 取樣用主伺服器讀到的狀態（`sampledAt` 變了才算新讀值），不另外呼叫機器；`sampleSeconds` 控制每台取樣間隔。
- `pruneMinutes` 沒讀到（找不到也算）就刪掉；設定存 `/home/NIDAS/settings/machineDisplayConfig`。

## 礦物處理

- 讀 ME 子網路全部物品（`getItemsInNetwork()`，例外於「不掃整個 ME」的規則：只能接礦物專用子網路），分類在背景每次 50 筆。
- 分類先用物品的 `oreNames`，沒有時用英文 label；兩者都未在遊戲內核對。
- 礦物機器在設定頁從已知機器勾選（`settings/oreConfig` 的 `machines`），維修／耗電讀主伺服器狀態的 `problems`、`probablyUses`。
- 舊的轉運器分送礦石功能已移除。

## 淨水廠

- `modules/tools/purification.lua`（規格：Claude Doc「淨水廠模組規格：閾值調度＋八級投料」，檔案分工見 `docs/development.md`）。使用者定案：專用子主機跑；能源倉上限手填，沒填不自動開也不動開關；主控讀不到（連續 3 次）就停調度、T3～T8 全部 `setWorkAllowed(false)`、T1／T2 不動；同一台連續 3 輪驗收失敗就停用並標人工；加水每級一個開關，預設關；機器面板不列主控與單元；調度與投料以 OC 判斷為準，不用 ME 請求器。
- 純邏輯（`cycle`、`scheduler`、`materials`、`feeders/`）不碰元件；元件只在本體與 `lib/components/purification.lua`、`transposerFeed.lua`。感測資訊依翻譯鍵找行；T6 的鏡片只看那行有沒有變、不比對名稱；T8 的觸媒照顏色碼認。
- T2 任何時候讀到超過 1,024,000 L 就停用並抽回。T1、T2 是備下一輪的料，沒在跑的單元也照補。
- 開關和 OC 上次設的不同就標「人工」並存檔（`units[].manual`），投料照做；按「交回自動」才恢復。機器自己停機看起來一樣，也會標人工。
- 錯誤各台自己 `pcall`：轉運器、適配器的問題標「接線」並停用那台（能源倉上限沒填時不動開關），主控、ME、電力的問題寫在面板頂列。
- 設定頁是表單（`form.lua` 產生、`editor.lua` 畫）：本機直接呼叫，其他主機與平板經 `purification_set`／`purification_result`（`server.downlink.request`，單次內容 7000 位元組內）。加欄位只改 `form.lua`。
- 狀態帶 `purification = true` 的機器（`get-multiblock-status.lua` 依感測資訊判斷），feed 的 `machines`、忙碌率、HUD 都略過。
- 平板包只留 `purification/editor.lua` 與 `remote.lua`（`tar-exclude-tablet.txt`）；面板與這兩個檔不可引用其他淨水廠檔案。
- 流體、物品名稱、感測格式、轉運器行為都沒在遊戲內 dump，核對後回來改這裡與 OC API 參考。

## 核對資料

- 機器讀值文字、物品名稱、LSC 元件與 API 名稱，都要先在遊戲內 dump 核對過再寫進程式；不可照猜測或舊版行號寫。
- OC API 參考（各元件方法、回傳、出處與核對狀態，AE2 的下單與挑 CPU 行為）：`.claude/skills/pre-push-check/reference/oc-gtnh-2.9.2.md`。用到新方法或查到新行為時更新它，方法名加進同目錄的 `api-methods.txt`。

## 遊戲內顯示文字

- 螢幕上的文字用繁體中文；存檔值、設定鍵、modem 訊息名稱、元件類型、機器狀態名（`server/entities/states.lua`）與拿來比對遊戲讀值的字串維持英文。
- 存的值是英文、畫面要顯示中文時，用 `gui.displayValue`（例如 `"None"` → 「無」）或模組內的對照表（例如 OreProcessing 的礦物種類 `kindLabels`），不要直接改存的值。
- 中文字在 OC 佔 2 格、UTF-8 佔 3 位元組：算寬度、置中、截字一律用 `gui.textWidth`／`gui.truncate`（底層是 `unicode.wlen`、`unicode.sub`），不要用 `#text`、`string.sub`。
- 固定位置的標籤後面接按鈕時，確認中文標籤寬度不會蓋到按鈕。

## 用語

- OC 方塊：Adapter =「適配器」（讀機器、ME、LSC 都用它），Transposer =「轉運器」（只用在讀輸入倉）；不要寫成「轉接器」，和轉運器太像，使用者會看錯。

- GTNH 中文名照官方簡體中文轉繁體。
- 硅系列保留「硅」（例如「硅岩」），不改成「矽」。
