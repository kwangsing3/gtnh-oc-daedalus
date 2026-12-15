-- Paste this into OpenComputer terminal to download and set up NIDAS
-- wget https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/master/setup.lua -f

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
showLine(-2, "更新 Daedalus")

local NIDAS
local arg = {...}
if arg[1] == "test" or arg[1] == "latest" then
    NIDAS = "https://github.com/kwangsing3/gtnh-oc-daedalus/releases/download/v-1/NIDAS.tar"
elseif arg[1] == "dev" or arg[1] == "staging" then
    NIDAS = "https://github.com/kwangsing3/gtnh-oc-daedalus/releases/download/v0/NIDAS.tar"
else
    NIDAS = "https://github.com/kwangsing3/gtnh-oc-daedalus/releases/latest/download/NIDAS.tar"
end

local workDir = "/home/NIDAS/"
local newDir = "/home/NIDAS_new/" -- 新版先解在這裡，確認完整才換上
local oldDir = "/home/NIDAS_old/" -- 換上新版時暫放舊版，成功後刪除

-- 換上新版後一定要有的檔案；缺任何一個就不換，舊版原封不動
-- （.shrc 不列入：CI-test 的預先發行版沒有打包它，有才複製）
local requiredFiles = {"init.lua", "setup.lua", "nidas_boot.lua", "nidas_profile.lua", "nidas_version.lua"}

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

        -- 清掉上次失敗留下的暫存
        shell.setWorkingDirectory("/home")
        filesystem.remove(newDir)
        filesystem.remove(oldDir)
        filesystem.makeDirectory(newDir)
        shell.setWorkingDirectory(newDir)

        showLine(-1, "下載中 . . .")
        shell.execute("wget -fq " .. NIDAS)
        if not nonEmptyFile(newDir .. "NIDAS.tar") then
            fail("下載 NIDAS.tar 失敗，請確認網路連線與 Release 是否存在")
        end
        showLine(-1, "")
        showLine(0, "解壓縮中 . . .")
        shell.execute("tar -xf NIDAS.tar")
        filesystem.remove(newDir .. "NIDAS.tar")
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

        for _, pair in ipairs({{".shrc", "/home/.shrc"}, {"setup.lua", "/home/setup.lua"}}) do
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
    showDetail(5, "沒有重新開機；可修正後再執行 setup")
end
