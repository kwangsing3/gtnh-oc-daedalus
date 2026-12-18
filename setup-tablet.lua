-- 平板（顯示端）用的安裝程式（使用者定案：精簡安裝包另外一個 setup-tablet，setup.lua 不動）。
-- wget https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/master/setup-tablet.lua -f
--
-- 和 setup.lua 同一套查 tag 的方法，差別：
--   下載 Release 的 NIDAS-tablet.tar（不含功能模組、HUD、中文名稱檔；只有面板、區網連線與遠端補貨）；
--   只有附了 NIDAS-tablet.tar 的 Release 才裝得了（dev-1.85 起）；
--   不下載中文名稱對照（物品名稱由跑自動補貨的主機給）；
--   裝好後把自己複製成 /home/setup.lua 與 /home/setup-tablet.lua，主選單的「更新」也裝平板版；
--   設定 settings/enabledModules：displayOnly = true（顯示端）、啟用區網連線、開機自動執行。
--
-- 用法：
--   setup              安裝最新的正式版（最新的一般 tag，例如 v1.66）
--   setup dev          開發者模式：一般 tag、dev- tag 與 master 最新的開發版（auto-release-master，CI-dev
--                      每次推 master 覆蓋）中最新的一版；開發版記成 master-<版本>@<commit>，commit 變了就算新版
--   （不帶參數時，存檔的開發者模式打開就等於 setup dev；要強制裝正式版用 setup latest）
--   setup <tag>        安裝指定的 tag（例如 setup v1.66、setup dev-1.67）
--   setup query [dev]  不安裝、不畫畫面，只回傳查到的 tag（主選單檢查更新用，和安裝用同一套查法）
--
-- tag 從 GitHub 的 releases API 查（只有發了 Release、附 NIDAS.tar 的 tag 才裝得了）：
-- 略過草稿與 auto-release-*（分支預先發行版）；一般模式只看非 dev- 且非預先發行的 tag，
-- dev 模式再加上 dev- 開頭的 tag。版本依 tag 裡的數字逐段比大小（1.66 > 1.65，1.66.1 > 1.66），
-- 數字相同時一般 tag 比 dev- tag 新。裝好後把 tag 記在 /home/NIDAS/settings/installedTag。

local repo = "kwangsing3/gtnh-oc-daedalus"
local releasesApi = "https://api.github.com/repos/" .. repo .. "/releases?per_page=30"
-- 開發版另外直接查（releases 清單依 commit 日期排，不保證在前 30 筆）
local masterApi = "https://api.github.com/repos/" .. repo .. "/releases/tags/auto-release-master"
local downloadBase = "https://github.com/" .. repo .. "/releases/download/"
local packageName = "NIDAS-tablet.tar"
local latestDownload = "https://github.com/" .. repo .. "/releases/latest/download/" .. packageName

local function isDevTag(tag)
    return tag:sub(1, 4) == "dev-"
end

-- 開發版（CI-dev 每次推 master 覆蓋的預先發行版 auto-release-master）：代號 "master-<版本>@<commit 前 7 碼>"，
-- 版本是那個 commit 的 nidas_version（Release 內文的 daedalus-version=）。下載時換回 auto-release-master。
local masterTag = "auto-release-master"
local function isMasterId(id)
    return id:sub(1, 7) == "master-"
end
local function idVersion(id)
    if isMasterId(id) then return id:match("^master%-([%d%.]+)") or "" end
    return id
end

local function versionParts(tag)
    local parts = {}
    for number in tag:gmatch("%d+") do table.insert(parts, tonumber(number)) end
    return parts
end

--a 比 b 新時回傳 true。開發版用它的版本號比（使用者定案：master 和 tag 取新）。
local function newerTag(a, b)
    if b == nil then return true end
    local pa, pb = versionParts(idVersion(a)), versionParts(idVersion(b))
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x > y end
    end
    -- 版本號相同：開發版比 tag 新（tag 之後的 commit 都在 master 上）；兩個開發版 commit 不同就當 a 較新
    if isMasterId(a) or isMasterId(b) then
        if isMasterId(a) and isMasterId(b) then return a ~= b end
        return isMasterId(a)
    end
    -- 數字相同：一般 tag 比 dev- tag 新
    return isDevTag(b) and not isDevTag(a)
end

local function fetch(url)
    local internet = require("internet")
    local chunks = {}
    local ok, err = pcall(function()
        for chunk in internet.request(url, nil, {["User-Agent"] = "Daedalus-OC", ["Accept"] = "application/vnd.github+json"}) do
            table.insert(chunks, chunk)
        end
    end)
    if not ok then return nil, tostring(err) end
    return table.concat(chunks)
end

--查最新可安裝的 tag；dev 為 true 時也看 dev- tag。失敗回傳 nil, 原因。
local latestTag
latestTag = function(dev)
    if not require("component").isAvailable("internet") then return nil, "沒有網際網路卡" end
    local body, err = fetch(releasesApi)
    if body == nil then return nil, "查詢 Release 失敗：" .. tostring(err) end
    local best = nil
    -- 每個 Release 物件裡 tag_name 之後才是 draft、prerelease；以 "tag_name" 切段逐筆看
    local position = 1
    while true do
        local start, finish, tag = body:find('"tag_name"%s*:%s*"([^"]+)"', position)
        if start == nil then break end
        local nextStart = body:find('"tag_name"%s*:', finish + 1) or (#body + 1)
        local segment = body:sub(finish + 1, nextStart - 1)
        local draft = segment:match('"draft"%s*:%s*(%a+)') == "true"
        local prerelease = segment:match('"prerelease"%s*:%s*(%a+)') == "true"
        local usable = not draft and tag:sub(1, 13) ~= "auto-release-" and tag:match("%d") ~= nil
            and segment:find(packageName, 1, true) ~= nil -- 只看附了平板安裝包的 Release
        if usable then
            if isDevTag(tag) then
                usable = dev
            else
                usable = dev or not prerelease
            end
        end
        if usable and newerTag(tag, best) then best = tag end
        position = nextStart
    end
    -- 開發者模式也看 master 最新的開發版（附了安裝包、內文有版本、不是草稿才算）；查不到就只看 tag
    if dev then
        local master = fetch(masterApi)
        if master and master:find('"tag_name"%s*:%s*"' .. masterTag .. '"') and master:find(packageName, 1, true)
            and master:match('"draft"%s*:%s*(%a+)') ~= "true" then
            local version = master:match("daedalus%-version=([%d%.]+)")
            local commit = master:match('"target_commitish"%s*:%s*"(%x+)"')
            if version and commit and #commit >= 7 then
                local id = "master-" .. version .. "@" .. commit:sub(1, 7)
                if newerTag(id, best) then best = id end
            end
        end
    end
    if best == nil then
        --還沒有附平板安裝包的正式版時退回開發版（平板跟著 dev- 更新，直到正式版也附平板安裝包）
        if not dev then return latestTag(true) end
        return nil, "找不到附平板安裝包（" .. packageName .. "）的 Release"
    end
    return best
end

local arg = {...}
if arg[1] == "query" then
    return latestTag(arg[2] == "dev")
end

-- 從主選單「有可用更新！」執行時沒有全域 unicode，一律用 require 取得
local unicode = require("unicode")
local shell = require("shell")
local filesystem = require("filesystem")
local computer = require("computer")
local component = require("component")
local gpu = component.gpu
local width, height = gpu.getResolution()

local colorA = 0x00A6FF
local colorB = 0xFF00FF
local colorError = 0xFF0000

local centerX = math.floor(width / 2)
local centerY = math.floor(height / 2)

gpu.fill(1, 1, width, height, " ")
gpu.setForeground(0x181818)
gpu.fill(centerX - 11, centerY - 3, 23, 6, "▄")
gpu.fill(centerX - 10, centerY - 2, 21, 4, " ")
-- 在框內第 row 列（相對畫面中央）置中顯示文字；先清掉該列，避免殘留較長的舊字
-- 中文字在 OC 佔 2 格，寬度用 unicode.wlen 計算
local function showLine(row, text)
    local y = centerY + row
    gpu.fill(centerX - 10, y, 21, 1, " ")
    gpu.set(math.floor(width / 2 - unicode.wlen(text) / 2) + 1, y, text)
end

-- 框下方整列置中顯示較長的訊息（失敗原因）
local function showDetail(row, text)
    local y = centerY + row
    gpu.fill(1, y, width, 1, " ")
    gpu.set(math.max(1, math.floor(width / 2 - unicode.wlen(text) / 2) + 1), y, text)
end

-- 任何一步失敗就丟出原因，由最外層顯示並停下，不重新開機
local function fail(reason)
    error(reason, 0)
end

local function nonEmptyFile(path)
    return filesystem.exists(path) and not filesystem.isDirectory(path) and filesystem.size(path) > 0
end

gpu.setForeground(colorA)
showLine(-2, "更新 Daedalus 平板")

-- 存檔裡的開發者模式（主選單全域設定，settings/enabledModules 的 debug；v1.66 起就有這個欄位）。
-- 讀不到一律當關閉。
local function savedDeveloperMode()
    local ok, enabled = pcall(function()
        local file = io.open("/home/NIDAS/settings/enabledModules", "r")
        if file == nil then return false end
        local text = file:read("*a")
        file:close()
        local data = require("serialization").unserialize(text)
        return type(data) == "table" and data.debug == true
    end)
    return ok and enabled == true
end

-- 要安裝的 tag：沒給參數時依存檔的開發者模式（打開就同 dev），latest 查最新正式版，
-- dev（或 staging）查含 dev- 的最新版，其他參數當成 tag。
-- 沒給參數也看開發者模式，是因為 v1.66 的主選單更新一律執行不帶參數的 setup：
-- 這樣從 master 重新下載的 setup.lua 不帶參數執行，也能裝到 dev- 版。
if arg[1] == nil and savedDeveloperMode() then arg[1] = "dev" end
local NIDAS
local installTag = nil
local lookupError = nil
if arg[1] == nil or arg[1] == "latest" then
    installTag, lookupError = latestTag(false)
elseif arg[1] == "dev" or arg[1] == "staging" then
    installTag, lookupError = latestTag(true)
    if installTag == nil then
        gpu.setForeground(colorError)
        showLine(0, "更新失敗！")
        showDetail(4, tostring(lookupError))
        showDetail(5, "沒有重新開機；可修正後再執行 setup-tablet dev")
        return
    end
else
    installTag = arg[1]
end
-- 開發版的代號（master-版本@commit）從 auto-release-master 下載；記錄仍寫代號，主選單才比得出有沒有新 commit
local downloadTag = installTag ~= nil and isMasterId(installTag) and masterTag or installTag
if installTag ~= nil then
    NIDAS = downloadBase .. downloadTag .. "/" .. packageName
else
    -- 查不到 tag（例如 API 次數用完）時，正式版退回 releases/latest（dev- 不會被標成 latest）
    NIDAS = latestDownload
end
-- 平板不下載物品中文名稱對照：名稱由跑自動補貨的主機查好再送來。

local workDir = "/home/NIDAS/"
local newDir = "/home/NIDAS_new/" -- 新版先解在這裡，確認完整才換上
local oldDir = "/home/NIDAS_old/" -- 換上新版時暫放舊版，成功後刪除

-- 換上新版後一定要有的檔案；缺任何一個就不換，舊版原封不動
-- （.shrc 不列入：CI-test 的預先發行版沒有打包它，有才複製）
local requiredFiles = {"init.lua", "setup-tablet.lua", "nidas_boot.lua", "nidas_profile.lua", "nidas_version.lua"}

-- 換掉系統檔（開機檔等）：先確認新檔能編譯、先備份舊檔成 .bak，
-- 先複製成 .new 核對大小，再換名蓋上；換名失敗就從備份還原。
-- 回傳備份路徑，供後續步驟失敗時還原。
local function replaceSystemFile(source, target, label)
    if not nonEmptyFile(source) then
        fail(label .. "：找不到或是空檔 " .. source)
    end
    local compiled, compileError = loadfile(source)
    if not compiled then
        fail(label .. "：新檔無法載入 " .. tostring(compileError))
    end
    local backup = target .. ".bak"
    if filesystem.exists(target) then
        filesystem.remove(backup)
        local ok, reason = filesystem.copy(target, backup)
        if not ok or filesystem.size(backup) ~= filesystem.size(target) then
            filesystem.remove(backup)
            fail(label .. "：無法備份 " .. target .. " " .. tostring(reason or ""))
        end
    else
        backup = nil
    end
    local staged = target .. ".new"
    filesystem.remove(staged)
    local ok, reason = filesystem.copy(source, staged)
    if not ok or filesystem.size(staged) ~= filesystem.size(source) then
        filesystem.remove(staged)
        fail(label .. "：無法寫入 " .. staged .. " " .. tostring(reason or ""))
    end
    filesystem.remove(target)
    ok, reason = filesystem.rename(staged, target)
    if not ok then
        filesystem.remove(staged)
        if backup then filesystem.copy(backup, target) end
        fail(label .. "：無法換上 " .. target .. "，已從備份還原 " .. tostring(reason or ""))
    end
    return backup
end

local function restoreSystemFile(backup, target)
    if backup and nonEmptyFile(backup) then
        filesystem.remove(target)
        filesystem.copy(backup, target)
    end
end

local successful, failReason =
    pcall(
    function()
        -- tar 程式：下載後確認真的拿到
        local tarMan = "https://raw.githubusercontent.com/mpmxyz/ocprograms/master/usr/man/tar.man"
        local tarBin = "https://raw.githubusercontent.com/mpmxyz/ocprograms/master/home/bin/tar.lua"
        filesystem.makeDirectory("/usr/man")
        shell.setWorkingDirectory("/usr/man")
        shell.execute("wget -fq " .. tarMan)
        shell.setWorkingDirectory("/bin")
        shell.execute("wget -fq " .. tarBin)
        if not nonEmptyFile("/bin/tar.lua") then
            fail("下載 tar 程式失敗（/bin/tar.lua），請確認網路卡與網路連線")
        end

        -- 舊的中文名稱對照先刪掉騰出空間（裝好後重新下載）
        filesystem.remove(workDir .. "data/item-names.txt")
        -- 清掉上次失敗留下的暫存
        shell.setWorkingDirectory("/home")
        filesystem.remove(newDir)
        filesystem.remove(oldDir)
        filesystem.makeDirectory(newDir)
        shell.setWorkingDirectory(newDir)

        showLine(-1, "下載中 . . .")
        shell.execute("wget -fq " .. NIDAS)
        if not nonEmptyFile(newDir .. packageName) then
            fail("下載 " .. packageName .. " 失敗：請確認網路連線，以及這個 Release 有平板安裝包（dev-1.85 起）")
        end
        showLine(-1, "")
        showLine(0, "解壓縮中 . . .")
        shell.execute("tar -xf " .. packageName)
        filesystem.remove(newDir .. packageName)
        for _, file in ipairs(requiredFiles) do
            if not nonEmptyFile(newDir .. file) then
                fail("解壓縮不完整，缺少 " .. file .. "；舊版未變動")
            end
        end

        -- 保留舊安裝中的設定等檔案，搬進新版
        local persistent = {
            "tar-exclude.txt",
            ".gitignore",
            ".github",
            "README.md",
            "settings",
            ".git",
            ".vscode"
        }
        for _, thing in ipairs(persistent) do
            if filesystem.exists(workDir .. thing) then
                filesystem.remove(newDir .. thing)
                shell.execute("cp -r " .. workDir .. thing .. " " .. newDir .. thing)
                if not filesystem.exists(newDir .. thing) then
                    fail("無法保留 " .. workDir .. thing .. "；舊版未變動")
                end
            end
        end
        filesystem.makeDirectory(newDir .. "settings")
        -- 顯示端設定：displayOnly、啟用區網連線（server）、開機自動執行；其他設定（主機名稱等）保留
        do
            local serialization = require("serialization")
            local path = newDir .. "settings/enabledModules"
            local data = nil
            local file = io.open(path, "r")
            if file then
                local okData, value = pcall(serialization.unserialize, file:read("*a"))
                file:close()
                if okData and type(value) == "table" then data = value end
            end
            data = data or {}
            data.displayOnly = true
            data.autorun = true
            data.processes = type(data.processes) == "table" and data.processes or {}
            local hasServer = false
            for _, entry in ipairs(data.processes) do
                if type(entry) == "table" and entry.module == "server" then hasServer = true end
            end
            if not hasServer then table.insert(data.processes, {name = "區網連線", module = "server"}) end
            local out = io.open(path, "w")
            if not out then fail("無法寫入 " .. path) end
            out:write(serialization.serialize(data))
            out:close()
        end
        -- 記下裝的是哪個 tag，主選單檢查更新時和查到的 tag 比；不知道 tag 時刪掉舊紀錄，改用 nidas_version.lua
        local tagPath = newDir .. "settings/installedTag"
        filesystem.remove(tagPath)
        if installTag ~= nil then
            local file = io.open(tagPath, "w")
            if file then
                file:write(installTag)
                file:close()
            end
        end

        -- 換上新版：舊版先改名暫放，新版改名失敗就換回來
        shell.setWorkingDirectory("/home")
        if filesystem.exists(workDir) then
            local ok, reason = filesystem.rename(workDir, oldDir)
            if not ok then
                fail("無法移開舊版 " .. workDir .. " " .. tostring(reason or ""))
            end
        end
        local ok, reason = filesystem.rename(newDir, workDir)
        if not ok then
            if filesystem.exists(oldDir) then filesystem.rename(oldDir, workDir) end
            fail("無法換上新版 " .. workDir .. "，已還原舊版 " .. tostring(reason or ""))
        end

        -- 平板的 setup 就是這支：主選單「更新」執行的 setup 也會裝平板版
        -- /home/NIDAS/setup.lua 也換成平板版：主選單查更新先讀它，命令列的 setup 也可能找到它
        for _, pair in ipairs({{".shrc", "/home/.shrc"}, {"setup-tablet.lua", "/home/setup.lua"},
            {"setup-tablet.lua", "/home/setup-tablet.lua"}, {"setup-tablet.lua", workDir .. "setup.lua"}}) do
            if filesystem.exists(workDir .. pair[1]) then
                filesystem.remove(pair[2])
                local copied, copyReason = filesystem.copy(workDir .. pair[1], pair[2])
                if not copied then
                    fail("無法複製 " .. pair[1] .. " 到 " .. pair[2] .. " " .. tostring(copyReason or ""))
                end
            end
        end

        -- 開機檔：最後才換，失敗會還原，不會留下開不了機的電腦
        local bootBackup = replaceSystemFile(workDir .. "nidas_boot.lua", "/lib/core/boot.lua", "開機檔")
        local profileOk, profileReason =
            pcall(replaceSystemFile, workDir .. "nidas_profile.lua", "/etc/profile.lua", "profile")
        if not profileOk then
            restoreSystemFile(bootBackup, "/lib/core/boot.lua")
            fail(tostring(profileReason) .. "；開機檔已還原")
        end

        filesystem.remove(oldDir)

        -- 平板不下載物品中文名稱（舊的留著也刪掉，騰出空間）
        filesystem.remove(workDir .. "data/item-names.txt")
        showLine(0, "更新完成")
        gpu.setForeground(colorB)
        showLine(1, "重新開機中")
        os.sleep(1)
        computer.shutdown(true)
    end
)
if not successful then
    filesystem.remove(newDir)
    gpu.setForeground(colorError)
    showLine(0, "更新失敗！")
    showDetail(4, tostring(failReason))
    showDetail(5, "沒有重新開機；可修正後再執行 setup-tablet")
end
