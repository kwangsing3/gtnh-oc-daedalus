# **GTNH-OC-Daedalus**

Daedalus 是給 **GregTech: New Horizons 2.9.2** 用的 OpenComputers（OC）基地監控程式，在 OpenOS 上執行。主要功能有：GT 多方塊機器與電力的監控、AR 眼鏡 HUD，以及 ME 網路自動補貨。

本專案 fork 自 S4mpsa 的 [NIDAS](https://github.com/S4mpsa/NIDAS)（Networked Information Display & Automation Software），在原作基礎上中文化並加入自動補貨等功能。授權沿用原作的 **GPLv3**，全文見 [`LICENSE.md`](LICENSE.md)。

![Daedalus 主選單](docs/screenshot.png)

*主選單（v1.62）：左欄「可用」列出所有模組，中間「啟用中」是這台電腦目前執行的模組，下方是執行／儲存／重新開機／命令列／設定按鈕，右下角是 DAEDALUS logo 與版本號。*

# **目錄**

- [硬體需求](#硬體需求)
- [安裝](#安裝)
- [更新](#更新)
- [使用方式](#使用方式)
- [模組說明](#模組說明)
- [常見錯誤提示](#常見錯誤提示)
- [設定選項](#設定選項)
- [尚未實作](#尚未實作)
- [建置方式](#建置方式)
- [開發循環](#開發循環)

# **硬體需求**

**每台執行主選單的電腦：**

| 元件 | 用途 |
|---|---|
| T3 GPU、T3 螢幕、鍵盤 | 主選單預設解析度 125×35，超過 T2 的上限 80×25 |
| 網際網路卡（Internet Card） | 安裝（`wget setup.lua`）、下載程式，以及開機時檢查新版 |
| 網路卡或無線網路卡 | 「主伺服器」模組一定要有，沒有就無法啟動，見[常見錯誤提示](#常見錯誤提示) |

**各模組另外需要的元件：**

| 模組 | 需要 |
|---|---|
| 主伺服器 | 轉接器（Adapter）貼著 GT 機器或電力緩衝（LSC、電池箱），用 OC 纜線接到電腦 |
| 自動補貨 | **ME 控制器**（`me_controller`）：轉接器貼著 ME 控制器，再用 OC 纜線把轉接器接到電腦 |
| HUD | OpenGlasses 眼鏡終端（`glasses`）。流體顯示需要 **ME 控制器**（`me_controller`），程式透過它的 `getFluidsInNetwork()` 讀流體 |
| 流體選擇 | ME 控制器（`me_controller`）、眼鏡終端 |
| 電力控制 | 紅石 I/O（`redstone`）；並啟用主伺服器模組，設好電力緩衝 |
| 機器顯示 | 啟用主伺服器模組 |
| 礦石處理 | 兩台轉運器（`transposer`），設定畫面內有擺放說明 |
| 注魔 | ME 控制器（`me_controller`）、轉運器、紅石 I/O；建議用獨立電腦接 ME 子網路 |

> **查 ME 網路要把轉接器貼在 ME 控制器旁。** 遊戲內實測，只有 ME 控制器（`me_controller`）提供查網路的方法（樣板、物品、流體、源質、合成 CPU）：
> - 普通 ME 接口（`me_interface`）、AE2FC 二合一接口（`fluid_interface`）只有介面設定的方法，讀不到網路。
> - 轉接器接在 P2P 通道上只會出現 `aemultipart`，也讀不到網路。
>
> 自動補貨、HUD 流體顯示、流體選擇、注魔都從 ME 控制器讀；找不到時才退回 `me_interface`。都讀不到時不會讓主程式停掉：自動補貨會顯示接線提示，流體顯示則略過。

# **安裝**

在 OC 電腦的 shell 執行：

```shell
wget -f https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/master/setup.lua && setup
```

`setup` 會從本 repo 最新的 [Release](https://github.com/kwangsing3/gtnh-oc-daedalus/releases) 下載 `NIDAS.tar` 並安裝到 `/home/NIDAS`，完成後自動重新開機進入主選單。安裝的細節見「[遊戲內安裝（`setup.lua`）](#遊戲內安裝setuplua)」。

# **更新**

- 開機時主選單會比對 GitHub `master` 上的 `nidas_version.lua`。有新版時，右下角會出現「有可用更新！」，點下去就會執行 `setup` 重新安裝。`settings/` 裡的設定會保留。
- 也可以在 shell 直接執行 `setup`。

> **從 v1.61 更新，要手動做一次。**
> v1.61 的 `setup.lua` 從主選單執行時，會出現 `attempt to index a nil value (global 'unicode')` 錯誤。這個問題在 v1.62 修好了，但機器上執行的是舊的 `/home/setup.lua`，所以要先手動換掉一次：
>
> ```shell
> wget -f https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/master/setup.lua /home/setup.lua && setup
> ```
>
> 之後就能照常從主選單更新。

# **使用方式**

1. 開機後進入主選單。左欄「可用」點一下模組，選「啟用」就會移到中間的「啟用中」。也可以從這裡查看「說明」或進入「設定」。
2. 「主伺服器」啟用時一定排在啟用中的第一個。它負責更新資料，大多數模組都靠它（注魔例外）。
3. 按「儲存」把啟用的模組與設定存到 `/home/NIDAS/settings/`。「執行」切換模組開始／暫停運作；設定裡開了「自動執行」時，開機就會自動運作。
4. 有自己畫面的模組（機器、自動補貨、流體選擇、礦石篩選）會在底部多出一個同名按鈕，點了開啟該畫面，在畫面內按「返回」回到主選單。
5. 「命令列」會中斷程式回到 shell，「重新開機」會重啟電腦。

# **模組說明**

## **主伺服器**（`server/`）

- 輪詢這台電腦接到的 GT 多方塊機器，取得狀態（運作中／閒置／停機／故障／找不到）、問題數量、進度、效率與耗電。
- 設定中可指定這台是不是「主伺服器」。不是主伺服器的電腦，在機器狀態改變時會用 modem 廣播 `local_multiblock_statuses`；主伺服器收到後轉成 HUD 通知。
- 可指定一台電力緩衝（LSC 或電池箱），讀取儲電量、容量、輸入輸出，並廣播 `local_power_status`。
- 電量百分比會記成歷史，存到 `settings/power-history`。程式有讀取歷史的介面（`server.getPowerHistory`），但目前沒有畫面使用它。
- 接上新的 GT 機器或路徑點時，會用 modem 詢問定位機器人取得座標，並把機器加入已知清單。
- 多台主機之間用 port `0x575`（`machineStatusPort`）通訊。

## **HUD**（`hud/`）

- 每副 OpenGlasses 眼鏡都可以個別設定：
  - 持有者、解析度、GUI 縮放、精簡模式、UTC 時差、配色
  - 要開哪幾個 HUD 元件
- **電力顯示：**
  - 目前儲電、容量、百分比、即時輸入輸出 EU/t。
  - 依速率推算充滿或耗盡的時間。
  - 電力緩衝停機或需要維護時會標示。
  - 偵測到無線電網時，改顯示 5 分鐘與 1 小時的平均值，以及無線電網的儲電量。
- **工具列：** 遊戲內時間（第幾年第幾天）與現實時間。
- **通知：** 機器停機或需要維護時跳出通知，恢復後自動消失。
- **流體顯示：** 用長條顯示 ME 網路中選定流體的存量與最大值。最大值是程式記錄的歷史最高值。流體從 ME 控制器（`me_controller`）讀取。

## **電力控制**（`modules/tools/powerControl.lua`）

- 依電力緩衝的電量百分比控制紅石，用來開關發電機。
  - 低於「啟動門檻」時，六面輸出紅石 15。
  - 高於「停止門檻」時關閉。
- 門檻用 0.00–1.00 表示。

## **機器顯示**（`modules/displays/machineDisplay.lua`）

- 在 OC 螢幕上開一個「機器」畫面，可以在格線上放多張機器小卡。
- 每張小卡顯示：
  - 機器名稱、進度條、目前／總秒數
  - 故障、已停機、找不到等狀態
- 資料來自同一台電腦上的主伺服器模組。

## **注魔**（`modules/infusion/`）

- 在 ME 子網路中找出符合的注魔樣板。
- 確認源質足夠、而且有空閒的合成 CPU 後，把材料放上祭壇並開始注魔，完成後取出成品。
- 目前只支援一座祭壇、一台轉運器；ME 網路從 ME 控制器讀取。

## **自動補貨**（`modules/tools/autostocker.lua`）

**基本運作：**
- 在「自動補貨」畫面列出 ME 網路所有可合成的樣板，可以替每個物品設定要維持的數量。物品以 `名稱|damage` 區分。
- 補貨只查有設定目標量的項目：用名稱＋damage 直接向 ME 要那一個樣板、查那一項的數量，不掃整個 ME，每輪查 10 項。查不到樣板的項目 5 分鐘後再試。
- 存量加上製作中的數量低於目標的 95% 時，就下單補到目標數量（留 5% 的緩衝，避免一點點落差就反覆下單）。

**合成 CPU：**
- 下單前會確認還有沒有空閒的合成 CPU，沒有就暫停一段時間再試。
- 下單後會追蹤製作狀態，失敗只記一筆。
- 不會用到保留給玩家的 CPU：在「設定」→「自動補貨」的「保留CPU」填入 CPU 名稱，用逗號分隔，例如 `玩家,Player`。
- 有填保留 CPU 時，只用有名字、而且不在清單裡的 CPU。原因是下單時不指定名稱，會由 AE 自己挑，可能挑到保留的那台。所以給自動補貨用的 CPU 要取名，名稱也不要重複。
- 單子超過設定時間仍未完成（預設 50 分鐘，「卡住取消(分)」可調），就取消那台 CPU 的工作，並記一筆。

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

## **礦石處理**（`modules/tools/OreProcessing.lua`）

- 依自訂的篩選表，把工作儲存區裡的礦石，用兩台轉運器分送到 8 個輸出箱子：
  - 主產物、洗礦、汞浸洗、第三副產物
  - 熔煉、篩選、特殊、其他
- 依礦石名稱比對；舊版模式下會另外比對損傷值。
- 所有箱子都只能有 1 格。

## **其他程式**

- **定位機器人**（`location-robot/`）：在裝有導航升級的機器人上執行時，`init.lua` 會自動改跑這支程式。
  - 第一次要輸入機器人自己的座標。
  - 之後回應伺服器對路徑點座標的詢問，讓伺服器記下機器位置。
  - 需要導航升級和網路卡。
- **平板**（`tablet/`）：可以回報自己與路徑點的座標，並讓玩家輸入機器名稱。伺服器端對應的流程（`server/usecases/add-tablet-machine.lua`）目前沒有被呼叫，實際上用不到。
- **任務板**（`modules/tools/taskboard.lua`）：獨立腳本，不在主選單裡，要手動執行。可以管理分類與任務。
- **微控制器腳本**（`modules/microcontrollers/`）：`biovat.lua`、`quantumshield.lua` 是給微控制器單獨燒錄的小腳本，沒有接進主程式。

# **常見錯誤提示**

| 畫面上的訊息 | 原因與處理 |
|---|---|
| `找不到網卡：主伺服器需要插入網卡或無線網卡才能執行。` | 主伺服器模組需要網路卡或無線網路卡，插上後重新開機。 |
| `找不到 ME 控制器（me_controller），無法自動補貨。` | 自動補貨找不到 ME 控制器。請把轉接器貼在 **ME 控制器**旁，可用 OC 纜線把轉接器接到這台電腦。ME 接口、二合一接口、P2P 都讀不到網路。接好後約一分鐘內會自動開始。 |
| `更新失敗！`，下方附一行原因 | `setup` 有某一步失敗，例如下載失敗或解壓縮不完整。電腦**不會**重新開機，舊版與開機檔維持原樣。依原因修正（多半是網際網路卡或網路），再執行一次 `setup`。 |
| `attempt to index a nil value (global 'unicode')` | v1.61 的 `setup.lua` 從主選單執行時的錯誤，見「[更新](#更新)」，手動換掉一次 `setup.lua`。 |
| `未安裝導航升級！` | 在機器人上執行時缺少導航升級，把升級放進插槽。 |

# **設定選項**

在主選單按「設定」，或在模組上選「設定」。

## **系統**

- 主機名稱：回報給主伺服器（ME 主機）時用的來源名稱，多台同類主機（例如兩台礦石處理主機）靠它分辨。沒設定時用電腦位址的前 8 碼；按「儲存設定」或「儲存」後存檔，重開機仍保留。只能輸入英數字與半形符號。
- 配色：主色、強調色、邊框色可以個別設定，也支援自訂顏色。
- 螢幕解析度。
- 主螢幕：選擇連接到電腦的螢幕中，哪一台作為主螢幕。
- 自動執行：電腦開機後是否立即執行程式。
- 多重投放（Multicasting）：是否讓所有連接的螢幕顯示相同畫面。
- 開發者模式：顯示除錯資訊，例如已配置的記憶體。

## **主伺服器**

- 這台電腦是否為系統中的中央伺服器，也就是連接電力緩衝、控制眼鏡的那一台。
- 選擇連接的機器中，哪一台作為電力緩衝。
- 回報來源（只在主伺服器顯示）：列出每台回報主機的名稱、最後收到回報是幾秒前，超過 90 秒沒收到就標成「過時」；按「重新整理」更新。非主伺服器每 30 秒會送一次心跳。這份紀錄不存檔，主伺服器重開機後從頭記起。

## **HUD**

- 眼鏡持有者的名稱。
- 渲染解析度。
- GUI 縮放：依遊戲影像設定選擇，1 為小、2 為中、3 為大、4 為自動。
- 時區偏移，讓現實時鐘顯示你的當地時間。

## **電力控制**

- 控制電力的紅石元件。
- 開啟、關閉發電機的門檻值。

## **自動補貨**

- 自動下單（開／關）
- 卡住取消(分)
- 保留CPU

# **尚未實作**

以下是規劃中的功能，目前程式**還沒有**：

- 各規劃區的分區用電統計，以及多台主機用同一種格式，主動回報給 ME 主機。
- 補貨的其他規則：
  - 只用名為 `AUTO` 的合成 CPU
  - 下單失敗後的冷卻
  - 電量低時暫停大量補貨
- 轉運器清空輸入倉（設計見 `CLAUDE.md`）。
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

`tar-exclude.txt` 排除 `*.tar`、`.gitignore`、`.github`、`*.md`、`*.png`、`settings`。`*` 本來就不含點開頭的檔案，所以只有 `.shrc` 要另外指定加入。

本機手動打包時，在 repo 根目錄執行同一行 `tar` 指令即可。

## **發佈的觸發方式**

- **推 tag（`auto-release*` 以外）才會產生正式 Release**，由 `CI-master` 執行。它的觸發條件只寫了 `tags-ignore: auto-release*`，沒有寫 `branches`，所以推 `master` 不會發佈。
- 發佈步驟：
  1. 在 `master` 上調高 `nidas_version.lua` 的版本號，並推上去。
  2. 再推 tag，例如 `v1.62`。

  遊戲內的更新檢查，是拿 `master` 上的 `nidas_version.lua` 跟本機版本比較，所以版本號要先推。
- `CI-test` 在推 `master` 以外的分支時執行。
- 三個 workflow 都使用 repo secret `RELEASE_SECRET`。

## **遊戲內安裝（`setup.lua`）**

在 OC shell 執行 `setup`，可以加參數：

| 參數 | 下載來源 |
|---|---|
| 無 | `releases/latest/download/NIDAS.tar` |
| `test` 或 `latest` | `releases/download/v-1/NIDAS.tar` |
| `dev` 或 `staging` | `releases/download/v0/NIDAS.tar` |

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

> `test`／`dev` 對應的是 `v-1`、`v0` 這兩個 tag（沿用原作者的命名）。本 repo 沒有這兩個 tag，它們也不是 `CI-test` 產生的 `auto-release-<分支名>`，這兩個參數要怎麼對應還待決定。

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

# **授權與致謝**

- 原作：[S4mpsa/NIDAS](https://github.com/S4mpsa/NIDAS)。
- 本專案以 GPLv3 授權釋出，見 [`LICENSE.md`](LICENSE.md)。
- Daedalus 維護：[kwangsing3](https://github.com/kwangsing3)。
