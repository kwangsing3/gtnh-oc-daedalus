-- Paste this into OpenComputer terminal to download and set up NIDAS
-- wget https://raw.githubusercontent.com/kwangsing3/gtnh-oc-daedalus/master/setup.lua -f

local shell = require("shell")
local filesystem = require("filesystem")
local computer = require("computer")
local component = require("component")
local gpu = component.gpu
local width, height = gpu.getResolution()

local colorA = 0x00A6FF
local colorB = 0xFF00FF

gpu.fill(1, 1, width, height, " ")
gpu.setForeground(0x181818)
gpu.fill(width / 2 - 11, height / 2 - 3, 23, 6, "▄")
gpu.fill(width / 2 - 10, height / 2 - 2, 21, 4, " ")
-- 在框內第 row 列（相對畫面中央）置中顯示文字；先清掉該列，避免殘留較長的舊字
-- 中文字在 OC 佔 2 格，寬度用 unicode.wlen 計算
local function showLine(row, text)
    local y = math.floor(height / 2) + row
    gpu.fill(math.floor(width / 2) - 10, y, 21, 1, " ")
    gpu.set(math.floor(width / 2 - unicode.wlen(text) / 2) + 1, y, text)
end

gpu.setForeground(colorA)
showLine(-2, "更新 Daedalus")
local tarMan = "https://raw.githubusercontent.com/mpmxyz/ocprograms/master/usr/man/tar.man"
local tarBin = "https://raw.githubusercontent.com/mpmxyz/ocprograms/master/home/bin/tar.lua"

shell.setWorkingDirectory("/usr/man")
shell.execute("wget -fq " .. tarMan)
shell.setWorkingDirectory("/bin")
shell.execute("wget -fq " .. tarBin)

local NIDAS
local arg = {...}
if arg[1] == "test" or arg[1] == "latest" then
    NIDAS = "https://github.com/kwangsing3/gtnh-oc-daedalus/releases/download/v-1/NIDAS.tar"
elseif arg[1] == "dev" or arg[1] == "staging" then
    NIDAS = "https://github.com/kwangsing3/gtnh-oc-daedalus/releases/download/v0/NIDAS.tar"
else
    NIDAS = "https://github.com/kwangsing3/gtnh-oc-daedalus/releases/latest/download/NIDAS.tar"
end

local successful =
    pcall(
    function()
        local workDir = "/home/NIDAS/"
        local persistent = {
            "tar-exclude.txt",
            ".gitignore",
            ".github",
            "README.md",
            "settings",
            ".git",
            ".vscode"
        }
        filesystem.makeDirectory("/home/temp")
        for _, thing in ipairs(persistent) do
            if filesystem.exists(workDir .. thing) then
                shell.execute("cp -r " .. workDir .. thing .. " /home/temp/" .. thing)
            end
        end

        filesystem.remove(workDir)
        filesystem.makeDirectory(workDir)
        shell.setWorkingDirectory(workDir)
        showLine(-1, "下載中 . . .")
        shell.execute("wget -fq " .. NIDAS)
        showLine(-1, "")
        showLine(0, "解壓縮中 . . .")
        shell.execute("tar -xf NIDAS.tar")
        filesystem.remove(workDir .. "NIDAS.tar")
        filesystem.copy(workDir .. ".shrc", "/home/.shrc")
        filesystem.copy(workDir .. "setup.lua", "/home/setup.lua")
        filesystem.makeDirectory(workDir .. "settings")

        for _, thing in ipairs(persistent) do
            if filesystem.exists("/home/temp/" .. thing) then
                shell.execute("cp -r /home/temp/" .. thing .. " " .. workDir)
            end
        end
        filesystem.remove("/home/temp/")

        filesystem.remove("/lib/core/boot.lua")
        filesystem.copy(workDir .. "nidas_boot.lua", "/lib/core/boot.lua")

        filesystem.remove("/etc/profile.lua")
        filesystem.copy(workDir .. "nidas_profile.lua", "/etc/profile.lua")

        showLine(0, "更新完成")
        gpu.setForeground(colorB)
        showLine(1, "重新開機中")
        os.sleep(1)
        computer.shutdown(true)
    end
)
if (not successful) then
    gpu.setForeground(0xFF0000)
    showLine(0, "更新失敗！")
end
