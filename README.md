# **GTNH-OC-Daedalus** - 網路化資訊顯示與自動化軟體（Networked Information Display &amp; Automation Software）

GTNH-OC-Daedalus 是在 OpenOS shell 上執行的程式。

專案的基底為 [NIDAS](https://github.com/S4mpsa/NIDAS)。

本程式主要為 GregTech: New Horizons 模組包而開發。

# **安裝**

- 在 OC shell 中下載並執行 `setup` 檔案：
  ```shell
  wget -f https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/master/setup.lua && setup
  ```
- 注意：`setup.lua` 會從本 repo 的 Release 下載程式，但本 repo 目前還沒有任何 Release，所以暫時無法安裝，詳見「建置方式」。

# **功能清點（依目前程式）**

以下依照 repo 裡的程式實際能做到的內容整理。所需元件是指該功能會用到的 OC 元件；GT 機器都要透過轉接器（Adapter）接到電腦。

## **主選單與模組管理**（`configuration/`）

- 開機後進入圖形主選單，可以啟用、停用、查看說明與設定各模組，設定存在 `/home/NIDAS/settings/`。
- 底部按鈕：執行、儲存、重新開機、回到命令列、系統設定（解析度、主螢幕、配色、開機自動執行、多螢幕同步、開發者模式）。
- 啟動時會比對 GitHub 上的 `nidas_version.lua`，有新版會顯示「有可用更新！」，按下後執行 `setup` 重新安裝。
- 需要：GPU、螢幕、鍵盤；檢查更新需要網路卡。
- `setup` 會把 `/lib/core/boot.lua` 換成 `nidas_boot.lua`、`/etc/profile.lua` 換成 `nidas_profile.lua`，並用 `/home/.shrc` 在開機時自動進入主選單。

## **伺服器與多台主機回報**（`server/`）

- 每台執行「主伺服器」模組的電腦會輪詢自己知道的 GT 多方塊機器，取得狀態（運作中／閒置／停機／故障／找不到）、問題數量、進度、效率與耗電。
- 設定中可指定這台是不是「主伺服器」。非主伺服器在機器狀態改變時用 modem 廣播 `local_multiblock_statuses`；主伺服器收到後轉成 HUD 通知。
- 可指定一台電力緩衝（LSC 或電池箱），讀取儲電量、容量、輸入輸出，並廣播 `local_power_status`。
- 電量百分比會記錄成歷史存到 `settings/power-history`，程式裡有讀取歷史的介面（`server.getPowerHistory`），但目前沒有任何畫面使用它。
- 接上新的 GT 機器或路徑點時，會透過 modem 詢問定位機器人取得座標，並把機器加入已知清單。
- 需要：轉接器接 GT 機器（`gt_machine`／`gt_batterybuffer`）；多台主機之間需要網路卡（modem），使用 port `0x575`（`machineStatusPort`）。

## **AR 眼鏡 HUD**（`hud/`）

- 每副 OpenGlasses 眼鏡可個別設定持有者、解析度、GUI 縮放、精簡模式、UTC 時差、配色，以及要開哪幾個 HUD 元件。
- **電力顯示**：目前儲電、容量、百分比、即時輸入輸出 EU/t，以及依速率推算的充滿或耗盡時間；電力緩衝停機或需要維護時會標示。偵測到無線電網時改顯示 5 分鐘與 1 小時平均，並顯示無線電網的儲電量。
- **工具列覆蓋**：遊戲內時間（第幾年第幾天）與現實時間。
- **通知**：機器停機或需要維護時跳出通知，恢復後自動消失。
- **流體顯示**：在 HUD 上以長條顯示 ME 網路中選定流體的存量與最大值（最大值由程式記錄的歷史最高值推算）。
- 需要：OpenGlasses 眼鏡終端（`glasses`）；流體顯示需要 ME 介面（`me_interface`）。

## **機器顯示**（`modules/displays/machineDisplay.lua`）

- 在 OC 螢幕上開一個「機器」視窗，可在格線上放置多個機器小卡，每張顯示機器名稱、進度條、目前／總秒數，以及故障、已停機、找不到等狀態。
- 資料來自同一台電腦上的主伺服器模組。
- 需要：GPU、螢幕，並啟用主伺服器模組。

## **電力控制**（`modules/tools/powerControl.lua`）

- 依電力緩衝的電量百分比控制紅石：低於「啟動門檻」時六面輸出紅石 15，高於「停止門檻」時關閉，用來開關發電機。
- 門檻以 0.00–1.00 表示。
- 需要：紅石 I/O（`redstone`），並啟用主伺服器模組且設定電力緩衝。

## **自動補貨**（`modules/tools/autostocker.lua`）

- 讀取 ME 網路所有可合成的樣板，可替每個物品設定要維持的數量。
- 只查有設定目標量的物品（用名稱＋damage 向 ME 直接查數量，不掃整個 ME），每輪查 10 項；存量加上製作中的數量低於目標的 95%（5% 遲滯）時，下單補到目標數量。
- 下單前會確認是否還有空閒的合成 CPU，沒有就暫停一段時間再試；會追蹤下單後的製作狀態，失敗只記一次。
- 用任何空閒 CPU 下單，但不用「保留 CPU」：在系統設定的「自動補貨」頁填入保留給玩家下單的 CPU 名稱（逗號分隔，例如 `玩家,Player`）。有填保留 CPU 時，只用有名字、且不在清單裡的 CPU，因為不指定名稱會由 AE 自己挑，可能挑到保留的那台；所以給自動補貨用的 CPU 要取名，且名稱不要重複。
- 單子超過設定時間（預設 50 分鐘，可在同一頁調整）仍未完成，就取消那台 CPU 的工作並記一筆。
- ME 與 CPU 的呼叫都包在 `pcall` 裡，出錯只記一筆，程式繼續跑。
- NIDAS 啟動後就在背景讀取樣板並開始補貨，不必先開畫面；同一頁的「自動下單」可以關閉下單（關閉時仍會追蹤已下的單與逾時取消）。
- 物品以 `名稱|damage` 區分。
- 需要：ME 介面（`me_interface`）。

## **流體選擇**（`modules/displays/fluidSelector.lua`）

- 列出 ME 網路中的流體，替每副眼鏡挑選要顯示在 HUD 上的流體與順序，並設定名稱／數量縮放、文字顏色、寬度、長條高度與位置。
- 需要：ME 介面、眼鏡終端。

## **礦石處理**（`modules/tools/OreProcessing.lua`）

- 依自訂的篩選表，把工作儲存區裡的礦石用兩台轉運器分送到 8 個輸出箱子（主產物、洗礦、汞浸洗、第三副產物、熔煉、篩選、特殊、其他）。
- 篩選依礦石名稱比對；舊版模式下另外比對損傷值。
- 需要：兩台轉運器（`transposer`），所有箱子都只能有 1 格。設定畫面內有擺放說明。

## **注魔**（`modules/infusion/`）

- 在 ME 子網路中找出符合的注魔樣板，確認源質足夠且有空閒的合成 CPU 後，把材料放上祭壇並開始注魔，完成後取出成品。
- 目前只支援一座祭壇、一台轉運器、一個 ME 介面。
- 需要：ME 介面、轉運器、紅石 I/O；建議用獨立的電腦。

## **定位機器人**（`location-robot/`）

- 在裝有導航升級的機器人上執行時，`init.lua` 會自動改跑定位機器人程式：第一次要輸入機器人自己的座標，之後回應伺服器對路徑點座標的詢問，讓伺服器記下機器位置。
- 需要：機器人、導航升級（`navigation`）、網路卡。

## **平板**（`tablet/`）

- 平板程式可回報自己與路徑點的座標，並讓玩家輸入機器名稱。
- 注意：伺服器端對應的流程（`server/usecases/add-tablet-machine.lua`）目前沒有被任何程式呼叫，實際上用不到。

## **任務板**（`modules/tools/taskboard.lua`）

- 獨立腳本，不在主選單的模組清單裡，要手動執行。在螢幕上管理分類與任務，可新增、刪除、改名，玩家點擊可加入或退出任務。
- 需要：GPU、螢幕。

## **微控制器腳本**（`modules/microcontrollers/`）

- `biovat.lua`：讓轉運器把槽內流體維持在一半，並短暫輸出紅石。
- `quantumshield.lua`：用轉運器在電量不足時替換身上的胸甲（`GraviChestPlate`）。
- 這兩支是給微控制器單獨燒錄用的小腳本，沒有接進主程式。

## **尚未實作**

以下是 Daedalus 規劃中的功能，目前程式**還沒有**：

- 各規劃區的分區用電統計，以及多台主機用同一種格式主動回報給 ME 主機。
- ME 主機記錄每個來源最後收到的時間、逾時標成過時（斷線判斷）。
- 只使用名為 `AUTO` 的合成 CPU、失敗冷卻、電量低時暫停大量補貨等補貨規則。
- 把資料送到遊戲外，以及網頁端輪詢下單（第二段）。

# **設定選項**

## **系統**

- 配色方案，支援自訂顏色。三種顏色都可以個別設定。
- 螢幕解析度。
- 主螢幕：選擇連接到電腦的螢幕中哪一台作為主螢幕。
- 自動執行：選擇是否在電腦開機後立即執行程式。也有 `run` 按鈕可以手動執行。
- 多重投放（Multicasting）：選擇是否讓所有連接的螢幕顯示相同畫面。
- 開發者模式：顯示除錯資訊，例如已配置的記憶體。

## **伺服器**

- 選擇此伺服器是否為系統中的中央伺服器，也就是連接電力緩衝並控制眼鏡的那一台。
- 選擇連接的機器中哪一台作為電力緩衝。我們很快就會根據機器提供的 `sensorInformation` 自動建議電力緩衝。

## **HUD**

- 設定眼鏡持有者的名稱。
- 變更渲染解析度。
- 依遊戲影像設定中的 GUI 縮放選擇：1 為小、2 為中、3 為大、4 為自動。
- 選擇你的時區偏移，讓現實時鐘正確顯示你的當地時間。

## **電力**

- 設定控制電力的紅石元件。
- 設定開啟或關閉發電機的門檻值。

# **建置方式**

本專案不需要編譯，「建置」就是把程式打包成 `NIDAS.tar`，再讓遊戲內的 `setup` 下載解開。

## **打包**

由 GitHub Actions 打包（`.github/workflows/`）：

- `CI-master`（`master-release.yml`）：
  ```shell
  tar -cvf NIDAS.tar .shrc --exclude-from=tar-exclude.txt *
  ```
  打包完上傳成正式 Release 的 `NIDAS.tar`。
- `CI-test`（`test-release.yml`）：同樣打包 `NIDAS.tar`（但沒有加入 `.shrc`），另外把 `modules/` 底下每個資料夾各打成一個 `.tar`，上傳到 `auto-release-<分支名>` 預先發行版。
- `CI-delete`（`delete-release.yml`）：刪除分支時，刪掉對應的 `auto-release-<分支名>` Release。

`tar-exclude.txt` 排除 `*.tar`、`.gitignore`、`.github`、`*.md`、`*.png`、`settings`；`*` 本來就不含點開頭的檔案，所以只有 `.shrc` 是另外指定加入的。

本機手動打包可在 repo 根目錄執行同一行 `tar` 指令。

## **發佈的觸發方式**

- **推 tag（`auto-release*` 以外）才會產生正式 Release**，由 `CI-master` 執行；它的觸發條件只寫了 `tags-ignore: auto-release*`、沒有寫 `branches`，所以推 `master` 不會發佈。
- 發佈前先在 `master` 上調高 `nidas_version.lua` 的版本號並推上去，再推 tag。遊戲內的更新檢查是拿 `master` 上的 `nidas_version.lua` 跟本機版本比較。
- `CI-test` 在推 `master` 以外的分支時執行。
- 三個 workflow 都使用 repo secret `RELEASE_SECRET`（已設定）。目前還沒有任何 Release 或 tag。

## **遊戲內安裝（`setup.lua`）**

在 OC shell 執行 `setup`（可加參數）：

| 參數 | 下載來源 |
|---|---|
| 無 | `releases/latest/download/NIDAS.tar` |
| `test` 或 `latest` | `releases/download/v-1/NIDAS.tar` |
| `dev` 或 `staging` | `releases/download/v0/NIDAS.tar` |

安裝流程：

1. 下載 `tar` 程式到 `/bin`、說明檔到 `/usr/man`。
2. 把 `/home/NIDAS` 裡的 `settings`、`.git`、`.vscode`、`README.md` 等暫存到 `/home/temp`。
3. 刪掉 `/home/NIDAS`，下載 `NIDAS.tar` 並解開到 `/home/NIDAS`。
4. 複製 `.shrc` 到 `/home/.shrc`、`setup.lua` 到 `/home/setup.lua`，把暫存的檔案搬回來。
5. 用 `nidas_boot.lua` 取代 `/lib/core/boot.lua`、`nidas_profile.lua` 取代 `/etc/profile.lua`，然後重新開機。

注意事項：

- `setup.lua` 的下載網址與主選單的更新檢查（`configuration/menu.lua`）都指向本 repo（`kwangsing3/gtnh-oc-daedalus`）。**本 repo 目前還沒有任何 Release**，所以在產生第一個 Release 之前，`setup` 會下載失敗。
- `test`／`dev` 對應的是 `v-1`、`v0` 這兩個 tag（沿用原作者的命名），本 repo 目前沒有這兩個 tag，也不是 `CI-test` 產生的 `auto-release-<分支名>`。這兩個參數要怎麼對應還待決定。
- 需要網路卡。

# **開發循環**

1. **在電腦上改程式。** 遵守 `CLAUDE.md` 的規則（遊戲內文字、寬度計算、`/home/NIDAS` 路徑等）。
2. **確認換行是 LF。** 根目錄的 `.gitattributes` 已把 `.lua`、`.shrc` 等檔案固定成 LF，一般不用特別處理；想確認時可以執行：
   ```shell
   git ls-files --eol "*.lua"
   ```
   每一行都應該是 `i/lf w/lf`（空檔是 `i/none`）。
3. **把程式放進遊戲內的 OC 電腦。** 擇一：
   - **直接複製到存檔（最快）。** OC 硬碟在存檔裡對應一個資料夾：
     ```text
     <Minecraft 實例>/saves/<世界名稱>/opencomputers/<硬碟位址>/home/NIDAS/
     ```
     硬碟位址可在遊戲內用 `df` 或 `ls /mnt` 查到。複製後在遊戲內重新開機。不要覆蓋 `settings/`。
     OC 預設會把檔案寫入暫存在記憶體（設定檔的 `filesystem.bufferChanges`），世界開著時從外部改檔，可能讀不到或被遊戲寫回蓋掉；最穩的做法是先離開世界再複製。
   - **用遊戲內 `wget` 抓單一檔案。** 適合只改一兩個檔：
     ```shell
     wget -f https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/<分支>/<檔案路徑> /home/NIDAS/<檔案路徑>
     ```
   - **用 Release 安裝整包。** 等本 repo 能正常產生 Release 之後才能用。
4. **在遊戲內實測。** 至少確認畫面排版（中文字寬）、存檔讀寫，以及改到的模組實際運作；機器讀值、物品名稱這類字串先在遊戲內 dump 核對。
5. **commit。** 使用 Conventional Commits（`feat:`、`fix:`、`docs:` 等），訊息用繁體中文。
6. **push。** 推到 GitHub，不要 force push 已推送的歷史。
7. **發佈。** 在 `master` 上調高 `nidas_version.lua` 並推上去，再推 tag 產生 Release（見「發佈的觸發方式」）。
