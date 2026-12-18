-- 玩家操作時加快刷新（使用者要求，2026-12-18）：OC 沒有 OnFocus 事件，把 touch、drag、scroll、
-- key_down、clipboard 當成「玩家在操作」。收到後那塊螢幕進入快速模式：正在操作的畫面每 fastSeconds
--（0.15 秒 = 3 tick）刷新一次，每次操作重新計時，閒置 activeSeconds（10）秒後回到原本的頻率。
-- 只加速玩家正在操作的那個畫面（前景畫面），多螢幕的其他面板照原頻率（GPU 每 tick 能畫的量有上限）。
--
--   interaction.start() / interaction.stop()   主選單開始／結束時登記、取消事件監聽（OpenOS 的監聽不會隨程式結束）
--   interaction.active([螢幕位址])             那塊螢幕（省略 = 主螢幕）10 秒內有沒有操作
--   interaction.due(狀態表, 平常秒數[, 螢幕])   節流：該刷新了回傳 true；有新操作時立刻 true（點了馬上重畫），
--                                              快速模式時每 fastSeconds 一次，否則每「平常秒數」一次
--   interaction.setForeground(名稱, fn[, 螢幕]) 目前在前景、要跟著加速的畫面；interaction.clearForeground(名稱)
--   interaction.pump()                         主迴圈與 runtime 在模組之間呼叫：快速模式時先處理排隊的點擊，
--                                              再照 due 跑前景畫面的 fn（重畫最多佔一半時間），所以別的模組
--                                              一輪跑很久時，操作中的畫面照樣跟著刷新，點擊也不會被重畫擋住
-- 鍵盤事件（key_down、clipboard）沒有螢幕位址，算主螢幕的操作。前景 fn 包 pcall，錯誤只記下不往外丟
--（含 interrupted 的照樣丟，Ctrl+Alt+C 才停得下來）。
local computer = require("computer")
local event = require("event")

local interaction = {}

local activeSeconds = 10
local fastSeconds = 0.15
interaction.activeSeconds = activeSeconds
interaction.fastSeconds = fastSeconds

local lastAt = {}   -- [螢幕位址] = 最後一次操作（computer.uptime()）
local seq = {}      -- [螢幕位址] = 操作次數（due 用來判斷「有新操作」）
local keyAt, keySeq = -math.huge, 0
local listening = false
local foreground = nil -- {name, fn, screen, state}
interaction.lastError = nil

local function primary()
    local ok, renderer = pcall(require, "lib.graphics.renderer")
    if not ok then return nil end
    local okScreen, screen = pcall(renderer.getPrimaryScreen)
    return okScreen and screen or nil
end

local function onScreenEvent(_, screen)
    local now = computer.uptime()
    if type(screen) ~= "string" then
        keyAt, keySeq = now, keySeq + 1
        return
    end
    lastAt[screen] = now
    seq[screen] = (seq[screen] or 0) + 1
end

local function onKeyEvent()
    keyAt, keySeq = computer.uptime(), keySeq + 1
end

local screenEvents = {"touch", "drag", "scroll", "drop"}
local keyEvents = {"key_down", "clipboard"}

function interaction.start()
    if listening then return end
    listening = true
    for _, name in ipairs(screenEvents) do event.listen(name, onScreenEvent) end
    for _, name in ipairs(keyEvents) do event.listen(name, onKeyEvent) end
end

function interaction.stop()
    if not listening then return end
    listening = false
    for _, name in ipairs(screenEvents) do event.ignore(name, onScreenEvent) end
    for _, name in ipairs(keyEvents) do event.ignore(name, onKeyEvent) end
    foreground = nil
end

--那塊螢幕最後一次操作的時間與次數；主螢幕加上鍵盤
local function lastOf(screen)
    screen = screen or primary()
    local at, count = lastAt[screen or ""] or -math.huge, seq[screen or ""] or 0
    if screen == nil or screen == primary() then
        if keyAt > at then at = keyAt end
        count = count + keySeq
    end
    return at, count
end

function interaction.active(screen)
    local at = lastOf(screen)
    return computer.uptime() - at < activeSeconds
end

--state 是呼叫端自己的表（記 at、seq），第一次呼叫時一定回 true
function interaction.due(state, normalSeconds, screen)
    local now = computer.uptime()
    local at, count = lastOf(screen)
    local wait = normalSeconds or 0
    if now - at < activeSeconds then wait = math.min(wait, fastSeconds) end
    if state.at == nil or count ~= state.seq or now - state.at >= wait then
        state.at, state.seq = now, count
        return true
    end
    return false
end

--正在操作的畫面登記自己的刷新函式（同時只有一個；開另一個畫面就換掉）
function interaction.setForeground(name, fn, screen)
    foreground = {name = name, fn = fn, screen = screen}
end

function interaction.clearForeground(name)
    if foreground ~= nil and (name == nil or foreground.name == name) then foreground = nil end
end

function interaction.foreground()
    return foreground and foreground.name or nil
end

--只在快速模式時跑；平常的刷新仍由各畫面原本的地方負責（fn 自己再節流，多叫一次不會多畫）
--2026-12-18 修正「監控頁點按鈕沒反應」：重畫一次常要好幾 tick（超過 fastSeconds），原本 runtime 每跑完一個模組
--都再畫一次，整圈主迴圈幾乎都在重畫，排隊的點擊要等整圈跑完才處理。現在 (1) 要畫之前先 os.sleep(0) 處理排隊的
--事件（點擊優先，按鈕的動作先跑）；(2) 上次 fn 花多久，下次至少隔多久才再跑，重畫最多佔一半時間。
local nextAt = -math.huge
function interaction.pump()
    local current = foreground
    if current == nil or not interaction.active(current.screen) then return end
    if computer.uptime() < nextAt then return end
    os.sleep(0) -- 先處理排隊的點擊等事件；Ctrl+Alt+C 的 interrupted 照樣往外丟
    current = foreground -- 點擊可能已關掉或換掉畫面
    if current == nil or not interaction.active(current.screen) then return end
    local started = computer.uptime()
    local ok, message = pcall(current.fn)
    nextAt = computer.uptime() + (computer.uptime() - started)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        interaction.lastError = tostring(message)
    end
end

return interaction
