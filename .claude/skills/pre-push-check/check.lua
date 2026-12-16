-- Daedalus pre-push check (see SKILL.md). Run from the repo root with Lua 5.3:
--   lua53 .claude/skills/pre-push-check/check.lua [base]
-- Exit code 0 = passed; anything else = do not push.
local base = arg[1] or "origin/master"
local here = (arg[0] or ""):match("^(.*)[/\\]") or "."
local isWindows = package.config:sub(1, 1) == "\\"
local quiet = isWindows and " 2>NUL" or " 2>/dev/null"

local failures, warnings = {}, {}
local function fail(where, message) table.insert(failures, where .. "  " .. message) end
local function warn(where, message) table.insert(warnings, where .. "  " .. message) end

local function run(command)
    local handle = io.popen(command)
    if not handle then return "" end
    local output = handle:read("a") or ""
    handle:close()
    return output
end

local function readFile(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("a")
    file:close()
    return text
end

local files = {}
for path in run("git ls-files \"*.lua\""):gmatch("[^\r\n]+") do table.insert(files, path) end
if #files == 0 then
    fail("(repo)", "git ls-files 找不到任何 .lua：請在 repo 根目錄執行")
end

--------------------------------------------------------------------------------------------------
-- 1. luac -p (Lua 5.3)
--------------------------------------------------------------------------------------------------
local interpreterDir = (arg[-1] or ""):match("^(.*)[/\\]")
local candidates = {"luac53", "luac5.3", "luac"}
if interpreterDir then
    for _, name in ipairs({"luac53", "luac5.3", "luac"}) do
        table.insert(candidates, 1, interpreterDir .. (isWindows and "\\" or "/") .. name)
    end
end
local luac = nil
for _, name in ipairs(candidates) do
    local version = run("\"" .. name .. "\" -v" .. quiet)
    if version:match("Lua%S*%s+5%.3") then luac = name break end
end
if luac == nil then
    fail("(luac)", "找不到 Lua 5.3 的 luac：編譯檢查沒有執行，不算通過（安裝方式見 SKILL.md）")
else
    for _, path in ipairs(files) do
        local output = run("\"" .. luac .. "\" -p \"" .. path .. "\" 2>&1")
        for line in output:gmatch("[^\r\n]+") do
            local file, number, message = line:match("^[^:]*:%s*(.-):(%d+):%s*(.*)$")
            if file then fail(file .. ":" .. number, "luac: " .. message) else fail(path, "luac: " .. line) end
        end
    end
end

--------------------------------------------------------------------------------------------------
-- 2. SDK checks
--------------------------------------------------------------------------------------------------
-- Allowlist
local allowed = {}
for line in (readFile(here .. "/reference/api-methods.txt") or ""):gmatch("[^\r\n]+") do
    local name = line:gsub("#.*$", ""):match("^%s*([%a_][%w_]*)%s*$")
    if name then allowed[name] = true end
end
if next(allowed) == nil then fail(here .. "/reference/api-methods.txt", "讀不到方法白名單") end

-- Names the repo defines itself: functions and any assigned field or variable.
local defined = {}
local sources = {}
for _, path in ipairs(files) do
    local text = readFile(path) or ""
    sources[path] = text
    for name in text:gmatch("function%s+[%w_%.:]-([%a_][%w_]*)%s*%(") do defined[name] = true end
    for name in text:gmatch("([%a_][%w_]*)%s*=[^=]") do defined[name] = true end
end

-- Line number of a position in a text
local function lineOf(text, position)
    local count = 1
    for _ in text:sub(1, position - 1):gmatch("\n") do count = count + 1 end
    return count
end

-- Arguments of the call whose "(" is at position: count of top-level commas + 1, and whether it is uncountable.
local function callArguments(text, open)
    local depth, count, i = 0, 0, open
    local sawAny, uncountable = false, false
    local quote = nil
    while i <= #text do
        local c = text:sub(i, i)
        if quote then
            if c == "\\" then i = i + 1 elseif c == quote then quote = nil end
        elseif c == "\"" or c == "'" then
            quote = c
            sawAny = true
        elseif c == "(" or c == "{" or c == "[" then
            depth = depth + 1
            if depth > 1 then sawAny = true end
        elseif c == ")" or c == "}" or c == "]" then
            depth = depth - 1
            if depth == 0 then break end
        elseif c == "," and depth == 1 then
            count = count + 1
        elseif depth >= 1 and not c:match("%s") then
            sawAny = true
        end
        i = i + 1
    end
    local inside = text:sub(open + 1, i - 1)
    if inside:find("%.%.%.") or inside:find("table%.unpack") or inside:find("[^%w_]unpack%(") then uncountable = true end
    return sawAny and (count + 1) or 0, uncountable
end

for _, path in ipairs(files) do
  if not path:match("^%.claude/") then
    local text = sources[path]
    local isModemsLib = path:match("lib/utils/modems%.lua$") ~= nil

    -- modem packets: at most 8 data parameters
    for start, receiver, method, open in text:gmatch("()([%w_%.]*modems?)%.([%a]+)%s*()%(") do
        if method == "send" or method == "broadcast" then
            local total, uncountable = callArguments(text, open)
            local fixed
            if receiver:match("modems$") then
                fixed = method == "send" and 3 or 1
            else
                fixed = method == "send" and 2 or 1
            end
            local where = path .. ":" .. lineOf(text, start)
            local data = total - fixed
            if uncountable then
                warn(where, receiver .. "." .. method .. "：參數含 ... 或 unpack，數不出封包參數，請人工確認 ≤ 8")
            elseif data > 8 then
                fail(where, receiver .. "." .. method .. "：封包資料參數 " .. data .. " 個，OC 上限 8 個")
            end
            if not receiver:match("modems$") and not isModemsLib then
                warn(where, receiver .. "." .. method .. "：沒有經過 lib/utils/modems.lua，封包大小（8192 bytes）沒檢查到")
            end
        end
    end

    -- getSensorInformation by fixed line number
    for start in text:gmatch("()getSensorInformation%(%)%[") do
        fail(path .. ":" .. lineOf(text, start), "getSensorInformation() 用了固定行號，改用 lib/utils/sensor.lua 依關鍵字解析")
    end
    for start in text:gmatch("()[sS]ensorInformation%[%d+%]") do
        local where = path .. ":" .. lineOf(text, start)
        if path:match("get%-lsc%-status%.lua$") then
            warn(where, "LSC 仍用固定行號（已知例外，見 CLAUDE.md）")
        else
            fail(where, "getSensorInformation() 用了固定行號，改用 lib/utils/sensor.lua 依關鍵字解析")
        end
    end

    -- getItemStack only as the fallback after getStack
    for start in text:gmatch("()getItemStack") do
        local lineStart = text:sub(1, start):match(".*\n()") or 1
        local line = text:match("[^\n]*", lineStart) or ""
        if not line:find("getStack", 1, true) and not line:match("^%s*%-%-") then
            warn(path .. ":" .. lineOf(text, start), "getItemStack 是舊名，OC 1.12.24-GTNH 起用 getStack()（只能當退路）")
        end
    end

    -- ME network methods: never straight from me_interface / fluid_interface
    for start in text:gmatch("()component%.me_interface") do
        fail(path .. ":" .. lineOf(text, start), "me_interface 沒有網路方法，改用 lib/utils/me.lua 的 me.get(方法)")
    end
    for start in text:gmatch("()component%.fluid_interface") do
        fail(path .. ":" .. lineOf(text, start), "fluid_interface 沒有網路方法，改用 lib/utils/me.lua 的 me.get(方法)")
    end
    for start in text:gmatch("()getInterfacePattern%s*%(") do
        warn(path .. ":" .. lineOf(text, start), "getInterfacePattern 只有 me_interface 有，確認呼叫對象不是 me_controller")
    end
  end
end

-- New method calls since base
local diff = run("git diff -U0 " .. base .. " -- \"*.lua\"" .. quiet)
if diff == "" then
    local check = run("git rev-parse --verify " .. base .. quiet)
    if check == "" then fail("(git)", "找不到比較起點 " .. base) end
end
local currentFile, currentLine = nil, 0
for line in diff:gmatch("[^\n]*") do
    local file = line:match("^%+%+%+ b/(.*)$")
    if file then
        currentFile = file
    elseif line:match("^%+%+%+ ") then
        currentFile = nil
    else
        local newStart = line:match("^@@ %-%d+,?%d* %+(%d+)")
        if newStart then
            currentLine = tonumber(newStart)
        elseif currentFile and line:sub(1, 1) == "+" then
            local code = line:sub(2):gsub("%-%-.*$", "") -- drop comments
            code = code:gsub("\"[^\"]*\"", "\"\""):gsub("'[^']*'", "''") -- and strings
            for name in code:gmatch("[%.:]%s*([%a_][%w_]*)%s*%(") do
                if not allowed[name] and not defined[name] then
                    fail(currentFile .. ":" .. currentLine, "未知的方法呼叫 " .. name .. "()：不在 reference/api-methods.txt，也不是 repo 自己定義的")
                end
            end
            currentLine = currentLine + 1
        end
    end
end

--------------------------------------------------------------------------------------------------
-- Report
--------------------------------------------------------------------------------------------------
print("Lua 編譯檢查：" .. (luac and ("luac = " .. luac .. "，" .. #files .. " 個檔案") or "沒有執行"))
print("SDK 呼叫檢查：比較起點 " .. base)
for _, line in ipairs(warnings) do print("警告  " .. line) end
for _, line in ipairs(failures) do print("失敗  " .. line) end
if #failures > 0 then
    print(("沒通過：%d 項失敗、%d 項警告。不要推送。"):format(#failures, #warnings))
    os.exit(1)
end
print(("通過（%d 項警告）。"):format(#warnings))
os.exit(0)
