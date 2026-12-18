---
name: pre-push-check
description: Daedalus（gtnh-oc-daedalus）的推送與發佈檢查流程：推 master 前人工核對新增的 OC 元件呼叫；推 release tag 時由 GitHub Actions（CI-master 的 lua job）跑 Lua 5.3 編譯與 OC SDK 呼叫檢查，沒過就不發 release。推送或打 tag 前後都照這份做。
---

# 推送與發佈檢查（pre-push-check）

使用者決定：**推送前不在本機檢查 Lua，也不在本機安裝 Lua**；不推檢查分支。Lua 檢查由 GitHub Actions 跑：推 master（`CI-dev`）與發新 release（`CI-master`）。

## 推 master

1. 直接推 `master`（本機不跑 Lua、不推 `check-*` 分支）。推上去後 `CI-dev` 跑同一支 Lua 檢查，過了才覆蓋開發版 `auto-release-master`；看結果用 `gh run list --workflow CI-dev`，沒過就照 log 修好再推。
2. 推之前，新增的元件呼叫要先對照 `reference/oc-gtnh-2.9.2.md` 與 `reference/api-methods.txt`；用到清單沒有的方法，先確認遊戲裡真的有（遊戲內 dump、官方原始碼），補進兩份 reference 再推。發 release 時 `lua` job 會照下面的規則再擋一次。

## 發 release（推 tag）

1. 推 tag（`v1.xx` 或 `dev-1.xx`）後，`CI-master` 先跑 `lua` job（`.github/scripts/lua-check.sh`），通過才跑 `release` job 打包、發 Release（Actions 圖：lua → release）。
2. 推完 tag 要去看結果（`gh run list --workflow CI-master`、`gh run view <id> --log-failed`）：
   - 通過：Release 已發佈，回報給使用者。
   - 沒過：沒有發 Release。照 log 裡的 `檔案:行號` 修好、推 master，再打**下一個** tag（不要改寫或重推已推的 tag），並回報使用者。
3. 想在不發 release 的情況下先跑一次：`gh workflow run Lua-check --ref master`，再看結果。

`lua` job（與手動的 `Lua-check`）在 Ubuntu 上裝 `lua5.3`，執行：

```bash
lua5.3 .claude/skills/pre-push-check/check.lua <上一個發佈 tag>
```

結束碼 0 才算通過。`check.lua` 也可以在任何有 Lua 5.3 的環境手動跑（參數是比較起點，預設 `origin/master`）。

## 檢查內容

1. **Lua 編譯檢查**：對 `git ls-files '*.lua'` 的每個檔案跑 `luac -p`（依序找 `luac53`、`luac5.3`、`luac`，`-v` 必須是 5.3）。
   - OC 在 GTNH 2.9.2 用 Lua 5.3（`nidas_boot.lua` 用了 `>>`、`&`，5.1／5.2 編不過），所以不能用 5.1／5.4 代替：5.4 會放過 OC 不認得的語法（例如 `<const>`）。
2. **OC SDK 呼叫檢查**（對照 `reference/oc-gtnh-2.9.2.md` 與 `reference/api-methods.txt`）：
   - **新增的方法呼叫**：比較起點之後新增的行裡，每個 `x.method(`、`x:method(`，方法名要在 `api-methods.txt`（元件 API、OpenOS 與 Lua 標準庫）裡，或是 repo 自己定義的函式／欄位。都不是就算失敗。確認真的是遊戲裡有的方法後（遊戲內 dump、官方原始碼），把它加進 `api-methods.txt` 並在註解寫出處，再重跑。
   - **modem 封包**：`modem.send(位址, port, ...)`、`modem.broadcast(port, ...)`、`modems.send(本機網卡, 位址, port, ...)`、`modems.broadcast(port, ...)` 的資料參數超過 8 個就失敗。直接呼叫 `modem.*`（不經 `lib/utils/modems.lua`）只列警告：大小（8192 bytes）沒檢查到，要人工確認內容很小；新程式一律經 `modems`。參數裡有 `...` 或 `table.unpack` 數不出來時也列警告。
   - **已知規則**：
     - Craftable 用 `getStack()`，`getItemStack()` 只能當退路（出現在 `{"getStack", "getItemStack"}` 這種退路清單以外就警告）。
     - `getSensorInformation()` 用關鍵字解析（`lib/utils/sensor.lua`），不可用固定行號：`sensorInformation[數字]` 或 `getSensorInformation()[` 就失敗；唯一例外是 `server/usecases/get-lsc-status.lua` 目前還用行號的那幾個欄位（只警告）。
     - `me_interface`、`fluid_interface` 沒有網路方法（`getItemsInNetwork`、`getCraftables`、`getCpus` 等只在 `me_controller`）：ME 網路一律經 `lib/utils/me.lua` 的 `me.get(方法)`。直接 `component.me_interface` 或 `component.list("me_interface")` 取網路方法就失敗。`getInterfacePattern` 只在 `me_interface` 有，出現時列警告，人工確認呼叫對象。
3. 任一項失敗，`lua` job 就失敗、這次不發 release；警告不擋，但要在回報裡列出。

## 維護

- `reference/oc-gtnh-2.9.2.md`：元件方法的說明、出處與遊戲內核對狀態。新增方法時同步補上。
- `reference/api-methods.txt`：檢查用的方法白名單（一行一個，`#` 後為註解）。
- 版本：GTNH 2.9.2、OpenComputers 1.12.71-GTNH、GT5U 5.09.54.277、Computronics 1.9.13-GTNH。換版本時重新 dump 核對。
