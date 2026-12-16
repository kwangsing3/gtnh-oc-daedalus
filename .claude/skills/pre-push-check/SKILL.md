---
name: pre-push-check
description: 推送 Daedalus（gtnh-oc-daedalus）之前必跑的檢查：用 Lua 5.3 的 luac -p 編譯檢查全部 .lua，並對照 GTNH 2.9.2 的 OpenComputers／GT5U／Computronics API 檢查元件方法呼叫與 modem 封包上限。任何 git push（含推 tag）之前都要先跑，任一項沒過就不推送。
---

# 推送前檢查（pre-push-check）

每次推送這個 repo（`git push`、推 tag 都算）之前都要跑。**任一項失敗或沒跑到，就不推送**，回報檔案與行號。

## 怎麼跑

在 repo 根目錄：

```bash
lua53 .claude/skills/pre-push-check/check.lua [base]
```

- `base`：要檢查「新增的呼叫」的比較起點，預設 `origin/master`（也就是這次要推上去的內容，含工作目錄未提交的修改）。要檢查特定提交時給那些提交之前的提交，例如檢查 `bcea87b`、`e95bbb2` 就給 `712ce2b`。
- 直譯器名稱依安裝方式可能是 `lua53`、`lua5.3` 或 `lua`，一定要是 5.3（`lua -v` 確認）。
- 結束碼 0 才算通過；非 0 就不推送。
- 新增的檔案要先 `git add`（或 `git add -N`），`git diff` 才看得到它的新增行；已提交的不用。

## 檢查內容

1. **Lua 編譯檢查**：對 `git ls-files '*.lua'` 的每個檔案跑 `luac -p`（依序找 `luac53`、`luac5.3`、`luac`，`-v` 必須是 5.3）。
   - OC 在 GTNH 2.9.2 用 Lua 5.3（`nidas_boot.lua` 用了 `>>`、`&`，5.1／5.2 編不過），所以不能用 5.1／5.4 代替：5.4 會放過 OC 不認得的語法（例如 `<const>`）。
   - **找不到 luac 5.3 時，這一項算「沒檢查到」，不是通過**：回報裡要明說，並且不推送。
2. **OC SDK 呼叫檢查**（對照 `reference/oc-gtnh-2.9.2.md` 與 `reference/api-methods.txt`）：
   - **新增的方法呼叫**：比較起點之後新增的行裡，每個 `x.method(`、`x:method(`，方法名要在 `api-methods.txt`（元件 API、OpenOS 與 Lua 標準庫）裡，或是 repo 自己定義的函式／欄位。都不是就算失敗。確認真的是遊戲裡有的方法後（遊戲內 dump、官方原始碼），把它加進 `api-methods.txt` 並在註解寫出處，再重跑。
   - **modem 封包**：`modem.send(位址, port, ...)`、`modem.broadcast(port, ...)`、`modems.send(本機網卡, 位址, port, ...)`、`modems.broadcast(port, ...)` 的資料參數超過 8 個就失敗。直接呼叫 `modem.*`（不經 `lib/utils/modems.lua`）只列警告：大小（8192 bytes）沒檢查到，要人工確認內容很小；新程式一律經 `modems`。參數裡有 `...` 或 `table.unpack` 數不出來時也列警告。
   - **已知規則**：
     - Craftable 用 `getStack()`，`getItemStack()` 只能當退路（出現在 `{"getStack", "getItemStack"}` 這種退路清單以外就警告）。
     - `getSensorInformation()` 用關鍵字解析（`lib/utils/sensor.lua`），不可用固定行號：`sensorInformation[數字]` 或 `getSensorInformation()[` 就失敗；唯一例外是 `server/usecases/get-lsc-status.lua` 目前還用行號的那幾個欄位（只警告）。
     - `me_interface`、`fluid_interface` 沒有網路方法（`getItemsInNetwork`、`getCraftables`、`getCpus` 等只在 `me_controller`）：ME 網路一律經 `lib/utils/me.lua` 的 `me.get(方法)`。直接 `component.me_interface` 或 `component.list("me_interface")` 取網路方法就失敗。`getInterfacePattern` 只在 `me_interface` 有，出現時列警告，人工確認呼叫對象。
3. **任一項失敗就不推送**，把輸出裡的 `檔案:行號` 原樣回報給使用者，修好重跑。警告不擋推送，但要在回報裡列出。

## 這台沒有 Lua 時（Windows）

repo 不附 Lua，要在推送的電腦上裝 Lua 5.3。**下載與安裝前先問使用者**（說明檔名、來源、大小）。

- **LuaBinaries（建議）**：SourceForge 的 LuaBinaries 專案，`5.3.6/Tools Executables/lua-5.3.6_Win64_bin.zip`，內含 `lua53.exe`、`luac53.exe`、`lua53.dll`。解壓到 repo 以外的資料夾（例如 `C:\tools\lua53`），把資料夾加進 PATH，或直接用完整路徑執行：

  ```powershell
  C:\tools\lua53\lua53.exe .claude\skills\pre-push-check\check.lua
  ```

  `check.lua` 找 luac 時也會找和 `lua53.exe` 同一個資料夾。
- 確認版本：`luac53 -v` 應顯示 `Luac 5.3.x`。
- Git Bash 與 MSYS2 預設沒有 Lua；winget、scoop 上的 Lua 套件多半是 5.4，不能用。

沒裝 Lua 時，`check.lua` 根本跑不起來：回報「Lua 編譯檢查與 SDK 呼叫檢查都沒有執行（這台沒有 Lua 5.3）」，不推送，並問使用者要不要安裝。

## 維護

- `reference/oc-gtnh-2.9.2.md`：元件方法的說明、出處與遊戲內核對狀態。新增方法時同步補上。
- `reference/api-methods.txt`：檢查用的方法白名單（一行一個，`#` 後為註解）。
- 版本：GTNH 2.9.2、OpenComputers 1.12.71-GTNH、GT5U 5.09.54.277、Computronics 1.9.13-GTNH。換版本時重新 dump 核對。
