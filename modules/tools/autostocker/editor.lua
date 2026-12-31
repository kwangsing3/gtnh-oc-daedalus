-- 補貨編輯頁（照定案草稿 artifact「Daedalus 補貨編輯模擬」）：自動補貨的「開啟畫面」。
-- 清單優先：上方切換主機（本機、各子主機），每列 物品／目標／目前／狀態，分頁（不用滾輪），
-- 每 2 秒只重畫內容有變的列（玩家操作中每 3 tick，見 lib/utils/interaction.lua）。點一列在右側（窄螢幕蓋住清單）修改：補貨至、每次下單%、啟用，
-- 儲存／刪除（按兩次確認）／取消。「＋新增」換成選樣板：搜尋（中英文）＋分頁結果，挑一個填進右側。
-- 子主機的清單以子主機為正本：Main 的改動經 downlink "autostocker_set" 送過去，
-- 那一列顯示「同步中」直到子主機的回報對上；回報帶清單版本與項目數，對不上就請子主機整包重送。
-- local editor = require("modules.tools.autostocker.editor")(shared)，shared 見 modules/tools/autostocker.lua。
-- 遠端模式（shared.remoteOnly，modules/tools/autostocker/remoteEditor.lua）：本機沒跑自動補貨也能開（顯示端、平板），
-- 沒有「本機」，只能選有回報自動補貨的主機；不碰 ME、不讀樣板，選樣板一律請那台篩選並回傳那一頁。
-- 搜尋：shared.searchResult(主機) 是那台立刻回的結果（新版），沒有時退回讀它回報裡的 search（舊版，約 10 秒）；
-- 3 秒沒回應就寫出來並給「重試」。送不出去（沒連上、沒路徑）立刻顯示。
local computer = require("computer")
local serialization = require("serialization")
local graphics = require("lib.graphics.graphics")
local renderer = require("lib.graphics.renderer")
local gui = require("lib.graphics.gui")
local colors = require("lib.graphics.colors")
local itemNames = require("lib.utils.itemNames")
local oreTypes = require("modules.tools.autostocker.oreTypes")
local interaction = require("lib.utils.interaction")

return function(shared)
local editor = {}

local white, grey = 0xFFFFFF, 0x777777
local green, yellow, red = 0x55DD55, 0xDDCC44, colors.red
local timeoutResults = {timeout = true, timeoutKept = true, lost = true}
local pendingSeconds = 60   -- 送出後這麼久子主機還沒對上就標「未確認」
local resendSeconds = 30    -- 請子主機整包重送的最短間隔

local open = false
local host = nil            -- nil = 本機，否則子主機名稱（遠端模式一定是主機名稱）
local remoteOnly = shared.remoteOnly and true or false
local windowName = shared.windowName or "autostocker"
local replyWaitSeconds = 3  -- 搜尋送出後這麼久沒回應就提示並給重試
local mode = "list"         -- "list" 清單、"pick" 選樣板
local page, pickPage = 1, 1
local draft = nil           -- 編輯中的補貨單 {key, target, p, off, isNew}
local confirmDelete = false
local keyword = ""
local pickType = oreTypes.ALL -- 選樣板目前的型態
local showAll = false         -- 「含沒礦詞的」：預設只列有礦詞的
local typePage = 1            -- 型態按鈕放不下時的頁
local typeButtonW = 18        -- 寬螢幕左欄型態按鈕的寬度
local searchSentAt = nil
local notice, noticeColor = nil, white
local objs = {}             -- 這個畫面建立的物件（重畫時整批移除）
local rowObjs = {}          -- [列] = {page, sig}
local L = nil               -- 版面
local pageItems = {}        -- 目前頁面上每列的項目（點擊時才查，列內容換了也不會點錯）
local pending = {}          -- [主機][物品鍵] = {expect = {t, p, off} 或 {deleted = true}, sentAt, late}
local resendAsked = {}      -- [主機] = 上次請它整包重送的時間
local seenVersion = {}      -- [主機] = 上次看到的清單版本
local tickState = {}          -- interaction.due 的節流狀態：平常 2 秒，玩家操作中 3 tick
local tickSeconds = 2
local footerSig, panelSig = nil, nil
local panelShort = nil -- 修改區畫出來的缺料紀錄文字（有沒有「清除缺料」按鈕）

local function gpu() return graphics.context().gpu end

local function put(x, y, text, color, bg)
    local g = gpu()
    g.setForeground(color or white)
    if bg then g.setBackground(bg) end
    g.set(x, y, text)
    if bg then g.setBackground(0x000000) end
end

local function putRight(x, y, w, text, color)
    text = gui.truncate(text, w)
    put(x + w - gui.textWidth(text), y, text, color)
end

local function fmt(n)
    n = tonumber(n)
    if n == nil then return "?" end
    n = math.floor(n)
    local s = tostring(math.abs(n)):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if s:sub(1, 1) == "," then s = s:sub(2) end
    return (n < 0 and "-" or "") .. s
end

local function layout()
    local c = graphics.context()
    local w, h = c.width, c.height
    local l = {w = w, h = h, wide = w >= 100}
    l.editW = l.wide and math.min(50, math.floor(w * 0.36)) or w
    l.listW = l.wide and (w - l.editW - 1) or w
    l.editX = l.wide and (l.listW + 3) or 3
    l.panelW = l.wide and (l.editW - 3) or (w - 4)
    -- 選樣板在窄螢幕時第 4 列放型態按鈕，清單從第 5 列起
    l.top = (mode == "pick" and not l.wide) and 5 or 4
    l.bottom = h - 3
    l.rows = math.max(1, l.bottom - l.top + 1)
    l.pagerY = h - 2
    -- 欄位：物品（其餘寬度）、目標、目前、狀態
    l.stW, l.tW, l.sW = 8, 11, 11
    l.nameW = math.max(10, l.listW - 2 - l.tW - l.sW - l.stW - 4)
    l.colT = 2 + l.nameW + 1
    l.colS = l.colT + l.tW + 1
    l.colSt = l.colS + l.sW + 2
    return l
end

local function btn(x, y, text, fn, width, color)
    local obj = gui.smallButton(x, y, text, fn, nil, width, color or gui.primaryColor())
    table.insert(objs, obj)
    return obj
end

local function setNotice(text, color)
    notice, noticeColor = text, color or gui.accentColor()
end

-- 目前選的主機的回報：本機用最近一次的回報，子主機用 Main 收到的
local function hostRecord()
    if host == nil then
        if remoteOnly then return nil, nil end
        return shared.reportData() or {}, nil
    end
    for _, entry in ipairs(shared.remoteHosts()) do
        if entry.name == host then return entry.data or {}, entry end
    end
    return nil, nil
end

local function requestResend(name, force)
    local now = computer.uptime()
    if not force and now - (resendAsked[name] or -math.huge) < resendSeconds then return end
    resendAsked[name] = now
    pcall(shared.sendRemote, name, {resend = true})
end

local function latestResults(data)
    local list = {}
    for seq, entry in pairs(type(data) == "table" and type(data.history) == "table" and data.history or {}) do
        if type(seq) == "number" and type(entry) == "table" then table.insert(list, {seq = seq, entry = entry}) end
    end
    table.sort(list, function(a, b) return a.seq < b.seq end)
    local latest = {}
    for _, e in ipairs(list) do latest[tostring(e.entry.item)] = e.entry.result end
    return latest
end

local function same(a, b) return (a and true or false) == (b and true or false) end

-- 清單：{key, label, name, t, p, off, s, c, f, q, syncing, late}，依顯示名稱排序
local function buildItems()
    local data, record = hostRecord()
    local items, byKey = {}, {}
    if data == nil then return items, byKey, nil end
    local function add(key, it)
        it.key = key
        --子主機回報帶英文名稱 n：本機查不到（平板沒有樣板清單）時用它
        it.label = shared.getName(key) or it.n or key
        it.name = itemNames.display(it.label)
        table.insert(items, it)
        byKey[key] = it
    end
    if host == nil then
        local opts = shared.itemOptions()
        for key, t in pairs(shared.stockingLevels()) do
            if type(t) == "number" and t > 0 then
                local r = type(data["item:" .. key]) == "table" and data["item:" .. key] or {}
                local o = opts[key] or {}
                add(key, {t = t, p = o.p, off = o.off, s = r.s, c = r.c, f = r.f, q = r.q, fs = r.fs, fn = r.fn})
            end
        end
    else
        local wanted = {}
        for k, v in pairs(data) do
            local key = type(k) == "string" and k:match("^item:(.+)$")
            if key and type(v) == "table" then
                add(key, {t = tonumber(v.t) or 0, p = v.p, off = v.off, s = v.s, c = v.c, f = v.f, q = v.q,
                    fs = v.fs, fn = v.fn, n = type(v.n) == "string" and v.n or nil})
                wanted[shared.getName(key) or key] = true
            end
        end
        pcall(itemNames.want, wanted)
        local hostPending = pending[host] or {}
        local now = computer.uptime()
        for key, p in pairs(hostPending) do
            local it = byKey[key]
            local done
            if p.expect.deleted then
                done = it == nil
            else
                done = it ~= nil and it.t == p.expect.t and it.p == p.expect.p and same(it.off, p.expect.off)
            end
            if done then
                hostPending[key] = nil
            else
                if not p.late and now - p.sentAt > pendingSeconds then
                    p.late = true
                    requestResend(host, true)
                end
                if it == nil and not p.expect.deleted then
                    add(key, {t = p.expect.t, p = p.expect.p, off = p.expect.off})
                    it = byKey[key]
                end
                if it then
                    if p.late then it.late = true else it.syncing = true end
                end
            end
        end
    end
    local latest = latestResults(data)
    for _, it in ipairs(items) do it.latest = latest[it.label] end
    table.sort(items, function(a, b) return a.name < b.name end)
    return items, byKey, record
end

local function itemStatus(it)
    if it.syncing then return "同步中", gui.accentColor() end
    if it.late then return "未確認", red end
    if it.off then return "停用", grey end
    local reached = it.s ~= nil and it.s >= it.t
    if it.c then return "合成中", gui.primaryColor() end
    if it.f then return "缺料", red end
    if timeoutResults[it.latest] and not reached then return "逾時", red end
    if it.q then return "排隊", yellow end
    if it.s == nil then return "未查", grey end
    if reached then return "達標", green end
    return "待補", white
end

-- 選樣板的結果：本機在記憶體裡依型態篩選（分類在 autostocker.lua 算好，見 oreTypes.lua）；
-- 子主機請它篩選並只回傳目前這一頁（放在它的回報 search）。
-- 回傳 list, search（子主機的回應或 nil）, meta = {types = {{id, n}} 或 nil, total, remotePaged}
local resultCache = {}
local function pickResults()
    if host ~= nil then
        local data = hostRecord()
        local function matches(search)
            return type(search) == "table" and search.q == keyword and (search.ty == nil or search.ty == pickType)
                and (search.all == nil or (search.all and true or false) == showAll) and (search.pg == nil or search.pg == pickPage)
        end
        --那台立刻回的結果優先，沒有（舊版）才用它回報裡的
        local search = shared.searchResult and shared.searchResult(host) or nil
        if not matches(search) then search = type(data) == "table" and data.search or nil end
        if not matches(search) then
            return nil, search, {}
        end
        local list = {}
        for _, r in ipairs(type(search.r) == "table" and search.r or {}) do
            if type(r) == "table" and type(r.k) == "string" then
                local label = shared.getName(r.k) or r.k
                table.insert(list, {key = r.k, label = label, name = r.d or itemNames.display(label), oreText = r.o})
            end
        end
        local meta = {types = search.ores and type(search.types) == "table" and search.types or nil,
            total = tonumber(search.n) or #list, remotePaged = search.pg ~= nil, cut = search.cut}
        return list, search, meta
    end
    local idx = shared.patternTypeIndex()
    if resultCache.kw ~= keyword or resultCache.index ~= idx or resultCache.ty ~= pickType or resultCache.all ~= showAll then
        resultCache = {kw = keyword, index = idx, ty = pickType, all = showAll,
            list = oreTypes.filter(idx, pickType, showAll, keyword, itemNames.matches),
            types = idx.hasOres and oreTypes.counts(idx, showAll) or nil}
    end
    return resultCache.list, nil, {types = resultCache.types, total = #resultCache.list}
end

local redraw -- 下面定義

local function selectItem(it)
    if it == nil then return end
    draft = {key = it.key, label = it.label, name = it.name, target = it.t or 0, p = it.p, off = it.off and true or false,
        isNew = it.isNew and true or false}
    confirmDelete = false
    notice = nil
    redraw()
end

local function saveDraft()
    local d = draft
    if d == nil then return end
    if (tonumber(d.target) or 0) <= 0 then
        setNotice("補貨至要大於 0；不想補請按刪除", red)
        redraw()
        return
    end
    if host == nil then
        shared.setItem(d.key, d.target, d.p, d.off)
        setNotice("已儲存：" .. d.name)
    else
        local ok, reason = shared.sendRemote(host, {label = d.key, target = d.target, p = d.p or 0, off = d.off and true or false})
        if ok then
            pending[host] = pending[host] or {}
            pending[host][d.key] = {expect = {t = d.target, p = d.p, off = d.off and true or false}, sentAt = computer.uptime()}
            setNotice("已送給 " .. host .. "，等它回報確認")
        else
            setNotice("送不出去：" .. tostring(reason), red)
        end
    end
    -- 留在原本的畫面：從選樣板加入的可以接著挑下一個（搜尋、型態、頁碼不變），要離開按「返回清單」
    draft, confirmDelete = nil, false
    redraw()
end

local function deleteDraft()
    local d = draft
    if d == nil or d.isNew then return end
    if not confirmDelete then
        confirmDelete = true
        redraw()
        return
    end
    if host == nil then
        shared.deleteItem(d.key)
        setNotice("已刪除：" .. d.name)
    else
        -- target = 0 讓舊版子主機也會刪掉
        local ok, reason = shared.sendRemote(host, {label = d.key, target = 0, delete = true})
        if ok then
            pending[host] = pending[host] or {}
            pending[host][d.key] = {expect = {deleted = true}, sentAt = computer.uptime()}
            setNotice("已請 " .. host .. " 刪除，等它回報確認")
        else
            setNotice("送不出去：" .. tostring(reason), red)
        end
    end
    draft, confirmDelete = nil, false
    redraw()
end

-- 清掉這一項的缺料紀錄（本機直接清，子主機送 clearShortage 給它；舊版子主機不認，下次下單成功才會清）
local function clearShortageDraft()
    local d = draft
    if d == nil then return end
    if host == nil then
        local ok, cleared = pcall(shared.clearShortage, d.key)
        setNotice(ok and cleared and ("已清除缺料紀錄：" .. d.name) or "沒有缺料紀錄可清", ok and cleared and nil or grey)
    else
        local ok, reason = shared.sendRemote(host, {clearShortage = d.key})
        if ok then
            setNotice("已請 " .. host .. " 清除缺料紀錄，等它回報確認")
        else
            setNotice("送不出去：" .. tostring(reason), red)
        end
    end
    redraw()
end

-- 缺料紀錄一行：「缺料 HH:MM 起 · 試 N 次」，沒有紀錄時 nil
local function shortageText(it)
    if it == nil or not it.f then return nil end
    local parts = {"缺料"}
    if tonumber(it.fs) then
        local ok, clock = pcall(os.date, "%H:%M", tonumber(it.fs))
        if ok and clock then parts[1] = "缺料 " .. tostring(clock) .. " 起" end
    end
    if tonumber(it.fn) then table.insert(parts, "試 " .. math.floor(tonumber(it.fn)) .. " 次") end
    return table.concat(parts, " · ")
end

local function cancelDraft()
    draft, confirmDelete, notice = nil, false, nil
    redraw()
end

local function switchHost(name)
    if remoteOnly and name == nil then return end
    host, page, pickPage, draft, confirmDelete, notice = name, 1, 1, nil, false, nil
    mode = "list"
    if name ~= nil then requestResend(name, true) end
    redraw()
end

local function sendSearch()
    if host == nil then return end
    local rows = L and L.rows or 20
    local ok, reason = shared.sendRemote(host, {search = keyword, type = pickType, all = showAll, page = pickPage, rows = rows})
    searchSentAt = computer.uptime()
    if not ok then setNotice("搜尋送不出去：" .. tostring(reason), red) else notice = nil end
end

local function openPicker()
    mode, pickPage, draft, confirmDelete, notice = "pick", 1, nil, false, nil
    pickType, typePage = oreTypes.ALL, 1
    L = layout() -- 選樣板的列數（子主機要照這個分頁）
    if host == nil then
        local status = shared.patternStatus()
        if not status.initialized and not status.loading and not status.meMissing then shared.startPatternLoad() end
    else
        sendSearch()
    end
    redraw()
end

local function closePicker()
    mode, draft, confirmDelete, notice = "list", nil, false, nil
    redraw()
end

local function editKeyword(x, width)
    local ok, value = pcall(gui.textInput, x, 3, width, keyword)
    if ok and type(value) == "string" then
        keyword = value
        pickPage = 1
        sendSearch()
    end
    redraw()
end

local emptyLines = nil -- 清單是空的時候畫在列裡的說明（畫在列物件裡，重畫列才不會蓋掉）
local function emptyText(list, search)
    if #list > 0 then return nil end
    if mode == "list" then
        if hostRecord() == nil then return {"這台主機目前沒有回報（可能過時或未啟用自動補貨）"} end
        return {"清單是空的，按下方「＋新增」從樣板挑物品。"}
    end
    if host ~= nil then
        if search == nil or search.q ~= keyword or (search.pg ~= nil and search.pg ~= pickPage)
            or (search.ty ~= nil and search.ty ~= pickType) then
            local waited = searchSentAt and (computer.uptime() - searchSentAt) or 0
            if waited > 40 then return {"等不到 " .. host .. " 的搜尋結果；那台可能是舊版，更新後再試。"} end
            if waited > replyWaitSeconds then
                return {"查詢中…… " .. replyWaitSeconds .. " 秒沒有回應：可能超出無線範圍，或 " .. host .. " 是舊版（約 10 秒）。",
                    "按下方「重試」再送一次。"}
            end
            return {"查詢中……"}
        end
        if search.loading then return {host .. " 的樣板還沒讀好：" .. tostring(search.loading)} end
        return {"沒有符合的樣板。"}
    end
    local status = shared.patternStatus()
    if status.meMissing and not status.initialized then return status.meMissing end
    if status.loading then return {"樣板正在背景讀取：" .. status.loading, "讀到的會先列出來，可以先離開晚點再回來。"} end
    if not status.initialized then return {"還沒有樣板清單，按下方「重新讀取樣板」。"} end
    return {"沒有符合的樣板。"}
end

-- 一列：清單模式是補貨單，選樣板模式是樣板
local function rowContent(i)
    local it = pageItems[i]
    if it == nil then
        local line = emptyLines and emptyLines[i - 1]
        if line then return {line = line, color = i == 2 and gui.accentColor() or white}, "empty|" .. line end
        return {}, ""
    end
    local selected = draft ~= nil and draft.key == it.key
    if mode == "pick" then
        local mark = it.inList and "（已在清單）" or ""
        return {it = it, selected = selected, mark = mark},
            it.key .. "|" .. it.name .. "|" .. tostring(it.oreText) .. mark .. tostring(selected) .. L.rowW
    end
    local status, color = itemStatus(it)
    local sig = table.concat({it.key, it.name, fmt(it.t), fmt(it.s), status, tostring(selected), tostring(it.off)}, "|")
    return {it = it, selected = selected, status = status, statusColor = color}, sig
end

local function paintRow(i)
    local row = rowObjs[i]
    if row == nil then return false end
    local content, sig = rowContent(i)
    if sig == row.sig then return false end
    row.sig = sig
    local g = gpu()
    g.setActiveBuffer(row.page)
    local bg = content.selected and gui.buttonBackground or 0x000000
    g.setBackground(bg)
    g.fill(1, 1, L.rowW, 1, " ")
    local it = content.it
    if content.line then put(3, 1, gui.truncate(content.line, L.rowW - 4), content.color) end
    if it then
        if mode == "pick" then
            -- 名稱｜礦詞（灰）｜（已在清單）
            local markW = gui.textWidth(content.mark)
            local space = L.rowW - 3 - markW
            local nameW = it.oreText and math.max(10, math.floor(space * 0.55)) or space
            local name = gui.truncate(it.name, nameW)
            put(2, 1, name, white, bg)
            if it.oreText and space - nameW > 4 then
                put(3 + nameW, 1, gui.truncate(it.oreText, space - nameW - 1), grey, bg)
            end
            if markW > 0 then put(L.rowW - markW, 1, content.mark, grey, bg) end
        else
            put(2, 1, gui.truncate(it.name, L.nameW), it.off and grey or white, bg)
            g.setBackground(bg)
            putRight(L.colT, 1, L.tW, fmt(it.t), gui.accentColor())
            local low = it.s ~= nil and it.s < it.t
            putRight(L.colS, 1, L.sW, it.s ~= nil and fmt(it.s) or "—", low and red or white)
            put(L.colSt, 1, content.status, content.statusColor, bg)
        end
    end
    g.setBackground(0x000000)
    g.setActiveBuffer(0)
    return true
end

local pickMeta = {}
local function currentList()
    if mode == "pick" then
        local list, search, meta = pickResults()
        pickMeta = meta or {}
        return list or {}, search
    end
    pickMeta = {}
    local items = buildItems()
    return items, nil
end

-- 列的位置：清單從第 1 欄；選樣板在寬螢幕有型態時讓出左欄
local function rowGeometry()
    if mode == "pick" and L.wide and pickMeta.types then
        L.rowX, L.rowW = typeButtonW + 2, L.listW - typeButtonW - 1
    else
        L.rowX, L.rowW = 1, L.listW
    end
end

local function fillPage()
    local list, search = currentList()
    rowGeometry()
    local current = mode == "pick" and pickPage or page
    local total = pickMeta.remotePaged and pickMeta.total or #list
    local pages = math.max(1, math.ceil(total / L.rows))
    if current > pages then current = pages end
    if mode == "pick" then
        if not pickMeta.remotePaged then pickPage = current end
        local _, byKey = buildItems()
        for _, e in ipairs(list) do
            local existing = byKey[e.key]
            e.inList, e.isNew = existing ~= nil, existing == nil
            e.t = existing and existing.t or nil
            e.p = existing and existing.p or nil
            e.off = existing and existing.off or nil
        end
    else
        page = current
    end
    pageItems = {}
    local offset = pickMeta.remotePaged and 0 or (current - 1) * L.rows
    for i = 1, L.rows do pageItems[i] = list[offset + i] end
    emptyLines = emptyText(list, search)
    return list, current, pages, search, total
end

local function drawHeader(record)
    local title = remoteOnly and "遠端補貨" or "自動補貨 · 補貨清單"
    put(2, 1, title, gui.primaryColor())
    local hosts = shared.remoteHosts()
    local bx = 2 + gui.textWidth(title) + 3
    if remoteOnly and #hosts == 0 then
        local reason = shared.hostsProblem and shared.hostsProblem() or nil
        put(bx, 1, gui.truncate(reason or "還沒有主機回報自動補貨", math.max(1, L.w - bx)), yellow)
    end
    if #hosts > 0 then
        if not remoteOnly then
            btn(bx, 1, "本機", function() switchHost(nil) end, nil, host == nil and gui.accentColor() or gui.primaryColor())
            bx = bx + gui.textWidth("本機") + 3
        end
        for _, entry in ipairs(hosts) do
            local label = tostring(entry.name) .. (entry.stale and "（過時）" or "")
            if bx + gui.textWidth(label) + 2 > L.w then break end
            local name = entry.name
            btn(bx, 1, label, function() switchHost(name) end, nil, host == name and gui.accentColor() or gui.primaryColor())
            bx = bx + gui.textWidth(label) + 3
        end
    end
    -- 第 2 列：這台的角色與自動下單開關
    if remoteOnly and host == nil then return end
    local data = host == nil and (shared.reportData() or {}) or ((record and record.data) or {})
    local enabled
    if host == nil then enabled = shared.config.enabled and true or false else enabled = data.enabled and true or false end
    local role
    if data.role == "standby" then
        role = "待命（負責：" .. tostring(data.owner or "?") .. "）"
    else
        role = enabled and "負責下單" or "自動下單關閉"
    end
    put(2, 2, gui.truncate((host or "本機") .. "：" .. role, L.listW - 20), grey)
    btn(L.listW - 15, 2, enabled and "自動下單：開" or "自動下單：關", function()
        if host == nil then
            shared.setEnabled(not shared.config.enabled)
        else
            local ok, reason = shared.sendRemote(host, {enabled = not enabled})
            setNotice(ok and "已送出，下次回報（約 10 秒）會更新" or ("送不出去：" .. tostring(reason)), ok and nil or red)
        end
        redraw()
    end, 14, enabled and green or yellow)
end

local function drawColumns()
    if mode == "pick" then
        put(2, 3, "搜尋：", gui.accentColor())
        local x = 2 + gui.textWidth("搜尋：")
        local toggle = showAll and "含沒礦詞的：開" or "含沒礦詞的：關"
        local toggleW = gui.textWidth(toggle) + 2
        local width = math.max(10, L.listW - x - 12 - toggleW - 1)
        local hint = pickMeta.types and "（只在目前型態裡搜，中英文、礦詞都可）" or "（點這裡輸入，中英文都可）"
        local text = keyword ~= "" and keyword or hint
        btn(x, 3, text, function() editKeyword(x + 1, width - 2) end, width, keyword ~= "" and white or grey)
        btn(x + width + 1, 3, toggle, function()
            showAll, pickType, pickPage, typePage = not showAll, oreTypes.ALL, 1, 1
            sendSearch()
            redraw()
        end, toggleW, showAll and green or grey)
        btn(L.listW - 10, 3, "返回清單", closePicker, 10)
        return
    end
    put(2, 3, "物品", grey)
    putRight(L.colT, 3, L.tW, "目標", grey)
    putRight(L.colS, 3, L.sW, "目前", grey)
    put(L.colSt, 3, "狀態", grey)
end

-- 型態按鈕：寬螢幕在左欄直排，窄螢幕在第 4 列橫排；放不下時最後一顆是「更多 ›」換頁
local function drawTypes()
    local types = pickMeta.types
    L.typesDrawn = types ~= nil
    L.typesSig = types and serialization.serialize(types) or nil
    if types == nil then return end
    local function choose(id)
        pickType, pickPage = id, 1
        sendSearch()
        redraw()
    end
    local function label(t) return oreTypes.label(t.id) .. " " .. tostring(t.n) end
    local slots = {}
    if L.wide then
        local perPage = math.max(2, L.rows)
        local pages = math.max(1, math.ceil(#types / (perPage - 1)))
        if #types <= perPage then pages = 1 end
        if typePage > pages then typePage = 1 end
        local first = pages == 1 and 1 or (typePage - 1) * (perPage - 1) + 1
        local last = pages == 1 and #types or math.min(#types, first + perPage - 2)
        for i = first, last do table.insert(slots, types[i]) end
        for i, t in ipairs(slots) do
            local id = t.id
            btn(1, L.top + i - 1, label(t), function() choose(id) end, typeButtonW,
                id == pickType and gui.accentColor() or gui.primaryColor())
        end
        if pages > 1 then
            btn(1, L.top + #slots, "更多 ›（" .. typePage .. "/" .. pages .. "）", function()
                typePage = typePage % pages + 1
                redraw()
            end, typeButtonW, grey)
        end
        return
    end
    -- 窄螢幕：第 4 列橫排，從 typePage 那顆開始放
    local x = 1
    local start = math.min(math.max(1, typePage), #types)
    local shown = 0
    for i = start, #types do
        local t = types[i]
        local text = label(t)
        local w = gui.textWidth(text) + 2
        if x + w > L.listW - 8 then break end
        local id = t.id
        btn(x, 4, text, function() choose(id) end, w, id == pickType and gui.accentColor() or gui.primaryColor())
        x = x + w + 1
        shown = shown + 1
    end
    if start > 1 or start + shown - 1 < #types then
        btn(L.listW - 6, 4, "更多", function()
            typePage = start + shown
            if typePage > #types then typePage = 1 end
            redraw()
        end, 6, grey)
    end
end

local function drawList()
    local list, current, pages, search, total = fillPage()
    if mode == "pick" then drawTypes() end
    rowObjs = {}
    for i = 1, L.rows do
        local y = L.top + i - 1
        local x, w = L.rowX, L.rowW
        local obj = renderer.createObject(x, y, w, 1)
        table.insert(objs, obj)
        renderer.setClickable(obj, function() selectItem(pageItems[i]) end, nil, {x, y}, {x + w - 1, y + 1}, true)
        rowObjs[i] = {page = obj, sig = nil}
        paintRow(i)
    end
    return list, current, pages, total
end

local function drawPager(count, current, pages)
    local y = L.pagerY
    btn(1, y, "‹ 上一頁", function()
        if mode == "pick" then
            pickPage = math.max(1, pickPage - 1)
            sendSearch()
        else
            page = math.max(1, page - 1)
        end
        redraw()
    end)
    local text = " " .. current .. " / " .. pages .. " "
    L.pagerText = text
    local px = 1 + gui.textWidth("‹ 上一頁") + 3
    put(px, y, text, white)
    px = px + gui.textWidth(text) + 1
    btn(px, y, "下一頁 ›", function()
        if mode == "pick" then
            pickPage = math.min(pages, pickPage + 1)
            sendSearch()
        else
            page = page + 1
        end
        redraw()
    end)
    px = px + gui.textWidth("下一頁 ›") + 4
    if mode == "list" then
        btn(px, y, "＋新增", openPicker, nil, gui.accentColor())
        px = px + gui.textWidth("＋新增") + 4
    end
    L.footerX = px
end

local function footerText(count)
    local data, record = hostRecord()
    local parts = {(mode == "pick" and "結果 " or "共 ") .. count .. " 項"}
    if mode == "pick" and pickMeta.cut then table.insert(parts, "這頁太長，只列出一部分") end
    local version = host == nil and shared.listVersion() or (type(data) == "table" and data.listVersion)
    if version then table.insert(parts, "清單版本 v" .. tostring(version)) end
    if record and tonumber(record.secondsAgo) then
        local ago = math.floor(tonumber(record.secondsAgo) or 0)
        table.insert(parts, "上次同步 " .. (ago < 60 and (ago .. " 秒前") or (math.floor(ago / 60) .. " 分前")))
    end
    return table.concat(parts, " · ")
end

local function drawFooter(count)
    local x = L.footerX or 40
    local width = L.w - x
    if width <= 4 then return end
    --窄螢幕（平板）沒有右側說明欄：提示（送出結果、送不出去）放這一列
    local showNotice = notice ~= nil and not L.wide and draft == nil
    local text = gui.truncate(showNotice and notice or footerText(count), width)
    if text == footerSig then return false end
    footerSig = text
    gpu().fill(x, L.pagerY, width, 1, " ")
    put(x, L.pagerY, text, showNotice and noticeColor or grey)
    return true
end

local logSig = nil
local function panelLog(x, y, width, bottom, onlyIfChanged)
    local log = shared.getLog()
    local first = log[1]
    local sig = #log .. "|" .. tostring(type(first) == "table" and first.text or "")
    if onlyIfChanged and sig == logSig then return false end
    logSig = sig
    put(x, y, (host == nil or remoteOnly) and "紀錄" or "本機紀錄", grey)
    local row = y + 1
    for i = 1, #log do
        local entry = log[i]
        if row > bottom then break end
        if type(entry) == "table" and entry.text then
            gpu().fill(x, row, width, 1, " ")
            put(x, row, gui.truncate(entry.text, width), entry.color or white)
            row = row + 1
        end
    end
    while row <= bottom do gpu().fill(x, row, width, 1, " ") row = row + 1 end
    return true
end

local function draftStatus(byKey)
    local it = draft and byKey[draft.key]
    if it == nil then return "目前庫存：—", "狀態：新項目", grey end
    local status, color = itemStatus(it)
    return "目前庫存：" .. (it.s ~= nil and fmt(it.s) or "—"), "狀態：" .. status, color
end

local function drawPanel()
    local x, w = L.editX, L.panelW
    local bottom = L.bottom
    if L.wide then
        for y = 3, L.pagerY do put(L.listW + 1, y, "│", gui.borderColor()) end
    end
    if draft == nil then
        if not L.wide then return end
        put(x, 3, "說明", gui.accentColor())
        put(x, 4, gui.truncate("點清單的一列修改，", w), white)
        put(x, 5, gui.truncate("「＋新增」從樣板挑物品。", w), white)
        if notice then put(x, 7, gui.truncate(notice, w), noticeColor) end
        panelLog(x, 9, w, bottom)
        return
    end
    if not L.wide then gpu().fill(1, 3, L.w, L.bottom - 2, " ") end
    put(x, 3, draft.isNew and "新增補貨單" or "修改補貨單", gui.accentColor())
    put(x, 5, "樣板：", grey)
    put(x + 6, 5, gui.truncate(draft.name, w - 6), white)
    put(x + 6, 6, gui.truncate(draft.key, w - 6), grey)
    local bx = x + 12
    put(x, 8, "補貨至：", grey)
    btn(bx, 8, draft.target > 0 and fmt(draft.target) or "點這裡輸入", function()
        local ok, value = pcall(gui.numberInput, bx + 1, 8, 12, draft.target, true, "", 0)
        if ok and tonumber(value) then draft.target = math.max(0, math.floor(tonumber(value))) end
        confirmDelete = false
        redraw()
    end, 16, gui.accentColor())
    --快捷鈕：不打字也能設（平板隨手補貨）。輸入框右邊放不下全部時整排移到下一列，不藏按鈕
    local quicks = {{"64", 64}, {"1000", 1000}, {"5000", 5000}, {"1萬", 10000}, {"×2", "double"}}
    local quickW = -1
    for _, quick in ipairs(quicks) do quickW = quickW + gui.textWidth(quick[1]) + 3 end
    local qx, qy = bx + 18, 8
    if qx + quickW > x + w then
        qx, qy = bx, 9
        if qx + quickW > x + w then qx = x end
    end
    for _, quick in ipairs(quicks) do
        local label, amount = quick[1], quick[2]
        btn(qx, qy, label, function()
            if amount == "double" then draft.target = math.max(1, (tonumber(draft.target) or 0) * 2)
            else draft.target = amount end
            confirmDelete = false
            redraw()
        end, gui.textWidth(label) + 2)
        qx = qx + gui.textWidth(label) + 3
    end
    put(x, 10, "每次下單：", grey)
    local percentText = draft.p and (tostring(draft.p) .. "%") or ("預設 " .. tostring(shared.config.batchPercent or 2) .. "%")
    btn(bx, 10, percentText, function()
        local ok, value = pcall(gui.numberInput, bx + 1, 10, 6, draft.p or 0, true, "", 0, 100)
        if ok and tonumber(value) then
            local p = math.floor(tonumber(value))
            if p <= 0 then draft.p = nil else draft.p = math.min(100, p) end
        end
        confirmDelete = false
        redraw()
    end, 16)
    put(x, 11, gui.truncate("目標量的幾 %，0 = 用設定頁的預設", w), grey)
    put(x, 13, "啟用：", grey)
    btn(bx, 13, draft.off and "關（不補）" or "開", function()
        draft.off = not draft.off
        confirmDelete = false
        redraw()
    end, 16, draft.off and yellow or green)
    local _, byKey = buildItems()
    local stockText, statusText, statusColor = draftStatus(byKey)
    put(x, 15, gui.truncate(stockText, w), white)
    put(x, 16, gui.truncate(statusText, w), statusColor)
    panelSig = stockText .. statusText
    --缺料紀錄：第 17 列寫從什麼時候、試了幾次，旁邊「清除缺料」（材料補齊後下次下單成功也會自己清掉）
    local shortText = not draft.isNew and shortageText(byKey[draft.key]) or nil
    panelShort = shortText
    if shortText then
        local clearW = gui.textWidth("清除缺料") + 2
        put(x, 17, gui.truncate(shortText, math.max(1, w - clearW - 1)), red)
        btn(x + w - clearW, 17, "清除缺料", clearShortageDraft, clearW, red)
        panelSig = panelSig .. shortText
    end
    local by = 18
    local saveLabel = draft.isNew and "加入清單" or "儲存"
    btn(x, by, saveLabel, saveDraft, gui.textWidth(saveLabel) + 4, green)
    local cx = x + gui.textWidth(saveLabel) + 6
    if not draft.isNew then
        local label = confirmDelete and "再按一次確認刪除" or "刪除"
        btn(cx, by, label, deleteDraft, gui.textWidth(label) + 2, red)
        cx = cx + gui.textWidth(label) + 4
    end
    btn(cx, by, "取消", cancelDraft, 8)
    if notice then put(x, by + 2, gui.truncate(notice, w), noticeColor) end
end

local function drawBottom()
    local h = L.h
    local bar = string.rep("▂", L.w)
    put(1, h - 1, bar, gui.borderColor())
    btn(1, h, "< < < 返回", shared.back)
    local bx = 16
    if not remoteOnly then
        btn(16, h, "重新讀取樣板", shared.startPatternLoad)
        btn(33, h, "補貨監控", shared.openMonitor)
        btn(44, h, "合成計時", shared.openCraftTiming)
        bx = 55
    end
    if mode == "pick" and host ~= nil then
        btn(bx, h, "重試", function() sendSearch() redraw() end, 8)
    end
end

local function redrawUnsafe()
    local g = gpu()
    renderer.removeObject(objs)
    objs, rowObjs = {}, {}
    footerSig, panelSig, logSig = nil, nil, nil
    g.setActiveBuffer(0)
    g.setBackground(0x000000)
    L = layout()
    g.fill(1, 1, L.w, L.h, " ")
    local _, record = hostRecord()
    drawHeader(record)
    local narrowEdit = draft ~= nil and not L.wide
    local list, current, pages, total = {}, 1, 1, 0
    if not narrowEdit then
        -- 先算一次清單（決定有沒有型態欄），再畫搜尋列與清單
        if mode == "pick" then currentList() end
        drawColumns()
        list, current, pages, total = drawList()
    else
        list, current, pages, _, total = fillPage()
    end
    drawPager(total, current, pages)
    drawPanel()
    drawBottom()
    renderer.update()
    drawFooter(total)
    if shared.drawStatus then shared.drawStatus() end
    renderer.multicast()
end

redraw = function()
    if not open then return end
    local ok, message = pcall(redrawUnsafe)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        pcall(function()
            local g = gpu()
            g.setActiveBuffer(0)
            put(2, 2, gui.truncate("補貨編輯畫面出錯：" .. tostring(message), graphics.context().width - 3), red)
            renderer.multicast()
        end)
    end
end

-- 每 2 秒（玩家操作中每 3 tick）：只重畫內容有變的列、底部版本／同步時間、右側紀錄或編輯中項目的庫存。
-- 什麼都沒變就不呼叫 renderer.multicast（整頁複製到同步螢幕，3 tick 一次太重）。
local function tickUnsafe()
    --遠端模式還沒選到主機（開的時候 Main 的清單還沒到）：有主機了就選第一台
    if remoteOnly and host == nil then
        local hosts = shared.remoteHosts()
        if hosts[1] then switchHost(hosts[1].name) end
        return
    end
    local data = hostRecord()
    if host ~= nil and type(data) == "table" then
        -- 版本變了或項目數對不上：請子主機整包重送（差異可能分段送丟）
        local count = 0
        for k in pairs(data) do if type(k) == "string" and k:sub(1, 5) == "item:" then count = count + 1 end end
        local version = data.listVersion
        if (tonumber(data.listCount) and tonumber(data.listCount) ~= count)
            or (version ~= nil and seenVersion[host] ~= nil and seenVersion[host] ~= version) then
            requestResend(host)
        end
        if version ~= nil then seenVersion[host] = version end
    end
    local narrowEdit = draft ~= nil and not L.wide
    local list, current, pages, _, total = fillPage()
    -- 選樣板：型態欄出現／消失或數量變了（子主機的回應到了），整頁重畫
    if mode == "pick" and not narrowEdit then
        local typesSig = pickMeta.types and serialization.serialize(pickMeta.types) or nil
        if (pickMeta.types ~= nil) ~= (L.typesDrawn and true or false) or typesSig ~= L.typesSig then
            redraw()
            return
        end
    end
    local changed = {}
    if not narrowEdit then
        for i = 1, L.rows do
            if paintRow(i) then table.insert(changed, rowObjs[i].page) end
        end
    end
    if #changed > 0 then renderer.update(changed) end
    -- 頁數變了：頁碼寬度會變、按鈕要挪，整頁重畫
    if " " .. current .. " / " .. pages .. " " ~= L.pagerText then
        redraw()
        return
    end
    local drew = #changed > 0
    if drawFooter(total) then drew = true end
    if draft == nil then
        if L.wide and panelLog(L.editX, 9, L.panelW, L.bottom, true) then drew = true end
    else
        local _, byKey = buildItems()
        local stockText, statusText, statusColor = draftStatus(byKey)
        local shortText = not draft.isNew and shortageText(byKey[draft.key]) or nil
        local sig = stockText .. statusText .. (shortText or "")
        if sig ~= panelSig then
            if (shortText ~= nil) ~= (panelShort ~= nil) then
                --缺料紀錄出現或清掉：「清除缺料」按鈕要加或拿掉，整頁重畫
                redraw()
                return
            end
            panelSig = sig
            gpu().fill(L.editX, 15, L.panelW, 2, " ")
            put(L.editX, 15, gui.truncate(stockText, L.panelW), white)
            put(L.editX, 16, gui.truncate(statusText, L.panelW), statusColor)
            if shortText then
                local clearW = gui.textWidth("清除缺料") + 2
                local tw = math.max(1, L.panelW - clearW - 1)
                gpu().fill(L.editX, 17, tw, 1, " ")
                put(L.editX, 17, gui.truncate(shortText, tw), red)
            end
            panelShort = shortText
            drew = true
        end
    end
    if drew then renderer.multicast() end
end

function editor.tick()
    if not open or renderer.focused() then return end
    if not interaction.due(tickState, tickSeconds) then return end
    local ok, message = pcall(tickUnsafe)
    if not ok then
        if tostring(message):find("interrupted") then error(message, 0) end
        redraw()
    end
end

function editor.open(target)
    open = true
    renderer.switchWindow(windowName)
    if target ~= nil then host = target end
    if remoteOnly and host == nil then
        local hosts = shared.remoteHosts()
        if hosts[1] then host = hosts[1].name end
    end
    objs = {}
    tickState = {}
    interaction.due(tickState, tickSeconds) -- 下面整頁畫，從現在起算
    --前景畫面：玩家操作中，主迴圈與 runtime 在模組之間也跑這個 tick（不必等自動補貨這個模組輪到）
    interaction.setForeground(windowName, function()
        pcall(gpu().setActiveBuffer, 0)
        editor.tick()
    end)
    if host ~= nil then requestResend(host, true) end
    redraw()
end

-- 離開畫面（物件由呼叫端清掉視窗）
function editor.close()
    open = false
    interaction.clearForeground(windowName)
    objs, rowObjs = {}, {}
    draft, confirmDelete = nil, false
end

function editor.isOpen() return open end

-- 樣板清單有變（背景讀取）：選樣板時刷新
function editor.patternsChanged()
    if open and mode == "pick" and host == nil and draft == nil then redraw() end
end

-- 中文名稱讀完一輪：整頁重畫（名稱與排序會變）
function editor.namesChanged()
    if open and draft == nil and not renderer.focused() then redraw() end
end

editor.redraw = function() redraw() end

return editor
end
