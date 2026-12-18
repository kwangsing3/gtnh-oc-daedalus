--Module runtime: loads, starts, schedules and stops the enabled modules, and keeps any module error from
--stopping the program. The menu (configuration/menu.lua) only draws; it asks the runtime what runs.
--
--A module is the table its file returns. Two kinds:
--
--  New interface (module.interface == 2):
--    module.interval        seconds between updates (0 or nil: every main loop pass)
--    module.init(ctx)       once, when enabled (optional)
--    module.update(ctx, now) every interval; now = computer.uptime()
--    module.stop(ctx)       once, when disabled or the program stops (optional)
--    ctx.id                 the module path, e.g. "modules.tools.autostocker"
--    ctx:on(event, fn)      event.listen that is undone when the module stops; errors mark the module
--    ctx:every(seconds, fn) event.timer that is cancelled when the module stops; errors mark the module
--    ctx:data()             the main server's last good data (nil until it has run)
--    ctx:component(address[, mock]) component proxy by (partial) address, or nil (core/components.lua)
--    ctx:publish(data)      report.publish under this module's path (sent to Main by the server)
--    ctx:config(name, defaults) the saved table settings/<name> (core/settings.lua), with missing keys
--                           filled from defaults, and save(): writes it back (true, or false and the reason)
--    ctx:throttle(name, seconds) true at most once every `seconds` per name (computer.uptime()); for work
--                           slower than the module's interval, so it does not touch components every pass
--    ctx:server()           the main server module (runtime.serverModule()), or nil when it is not enabled
--  A worked example: modules/tools/powerControl.lua; how to write one: docs/development.md「寫模組」.
--    ctx.state              core.state: shared state other modules own (read only)
--    ctx.flags              core.flags
--
--  Old interface (everything written before core/): module.update(serverData) returns anything; the main
--  server's module.update() takes no argument and returns the data the others get. The runtime wraps it.
--  Either kind may have stop() (old interface: no argument) and getStatus() (short text and a longer
--  explanation for the menu, e.g. "待命"; nil for the usual status). Either kind may have getProblem() (a problem to show without failing, e.g. a wiring hint), configure(),
--  windowButton() and other functions the menu calls directly through record.func.
--
--Every call into a module (require, init, update, stop, getProblem, listeners, timers) runs in pcall: an
--error marks only that module (record.error, record.errorAt) and the others keep running. An error whose
--text contains "interrupted" (Ctrl+Alt+C) is passed on, so the program can still be stopped.
local computer = require("computer")
local event = require("event")
local flags = require("core.flags")
local state = require("core.state")
local interaction = require("lib.utils.interaction")

local runtime = {}

local serverId = "server"
local records = {}    --enabled modules in run order, the main server first
local loadErrors = {} --[id] = message when the module could not be enabled
local serverData = nil

local function isInterrupt(message)
    return tostring(message):find("interrupted", 1, true) ~= nil
end

local function fail(record, message)
    record.error = tostring(message)
    record.errorAt = computer.uptime()
end

--Runs fn(...) in pcall for record; returns ok, result. Interrupts are passed on.
local function protect(record, fn, ...)
    local result = table.pack(pcall(fn, ...))
    if not result[1] then
        if isInterrupt(result[2]) then error(result[2], 0) end
        fail(record, result[2])
        return false, result[2]
    end
    return true, table.unpack(result, 2, result.n)
end

local function makeContext(record)
    local ctx = {id = record.id, flags = flags, state = state}
    function ctx:on(name, fn)
        local function handler(...)
            local ok, message = pcall(fn, ...)
            if not ok and not isInterrupt(message) then fail(record, message) end
        end
        event.listen(name, handler)
        table.insert(record.listeners, {name, handler})
        return handler
    end
    function ctx:every(seconds, fn)
        local id = event.timer(seconds, function()
            local ok, message = pcall(fn)
            if not ok and not isInterrupt(message) then fail(record, message) end
        end, math.huge)
        table.insert(record.timers, id)
        return id
    end
    function ctx:data()
        return serverData
    end
    function ctx:component(address, mock)
        return require("core.components").proxy(address, mock)
    end
    function ctx:publish(data)
        return require("lib.utils.report").publish(record.id, data)
    end
    function ctx:config(name, defaults)
        local settings = require("core.settings")
        local saved = settings.load(name, nil)
        local value = type(saved) == "table" and saved or {}
        for key, default in pairs(defaults or {}) do
            if value[key] == nil then value[key] = default end
        end
        return value, function() return settings.save(name, value) end
    end
    local throttles = {}
    function ctx:throttle(name, seconds)
        local now = computer.uptime()
        local last = throttles[name]
        if last ~= nil and now - last < seconds then return false end
        throttles[name] = now
        return true
    end
    function ctx:server()
        return runtime.serverModule()
    end
    return ctx
end

--The old interface, as the new one.
local function adapt(id, module)
    local adapter = {interface = 2, interval = module.interval}
    if id == serverId then
        function adapter.update()
            local data = module.update()
            if data ~= nil then
                serverData = data
                state.set("serverData", data)
            end
            return data
        end
    else
        function adapter.update()
            return module.update(serverData)
        end
    end
    if module.stop then
        function adapter.stop()
            return module.stop()
        end
    end
    return adapter
end

local function indexOf(id)
    for i = 1, #records do
        if records[i].id == id then return i end
    end
    return nil
end

--Enabled module's record, or nil: {id, name, desc, func (the module table), error, errorAt, returnValue}.
function runtime.get(id)
    local i = indexOf(id)
    return i and records[i] or nil
end

--Enabled module paths, in run order.
function runtime.list()
    local list = {}
    for i = 1, #records do table.insert(list, records[i].id) end
    return list
end

--Why the module could not be enabled, or nil.
function runtime.loadError(id)
    return loadErrors[id]
end

--Errors to report to the main server: [module path] = {message, kind = "load" (could not be enabled) or
--"run" (last error of an enabled module within the past `seconds`, default 300), secondsAgo}.
function runtime.errors(seconds)
    seconds = seconds or 300
    local now = computer.uptime()
    local list = {}
    for id, message in pairs(loadErrors) do
        list[id] = {message = tostring(message), kind = "load"}
    end
    for _, record in ipairs(records) do
        if record.error and record.errorAt and now - record.errorAt <= seconds then
            list[record.id] = {message = tostring(record.error), kind = "run", secondsAgo = math.floor(now - record.errorAt)}
        end
    end
    return list
end

--Marks an enabled module as failed (e.g. the menu could not open its screen).
function runtime.markError(id, message)
    local record = runtime.get(id)
    if record then fail(record, message) end
end

--The main server module's table (server/init.lua: feed, isMain, getPowerAddress…), or nil when it is
--not enabled. Modules use this instead of runtime.get("server").func.
function runtime.serverModule()
    local record = runtime.get(serverId)
    return record and type(record.func) == "table" and record.func or nil
end

--The main server's last good data.
function runtime.serverData()
    return serverData
end

--Loads and starts a module. info = {name, desc} for the menu. Returns true, or false and the reason.
function runtime.enable(id, info)
    if runtime.get(id) then return true end
    info = info or {}
    local ok, module = pcall(require, id)
    if ok and (type(module) ~= "table" or type(module.update) ~= "function") then
        ok, module = false, "模組沒有 update 函式（require 回傳 " .. type(module) .. "）"
    end
    if not ok then
        if isInterrupt(module) then error(module, 0) end
        loadErrors[id] = tostring(module)
        return false, loadErrors[id]
    end
    local impl = module.interface == 2 and module or adapt(id, module)
    local record = {
        id = id, module = id, name = info.name or id, desc = info.desc,
        func = module, impl = impl, listeners = {}, timers = {}, lastRun = nil
    }
    record.ctx = makeContext(record)
    if impl.init then
        local okInit, message = protect(record, impl.init, record.ctx)
        if not okInit then
            loadErrors[id] = "啟動失敗：" .. tostring(message)
            return false, loadErrors[id]
        end
    end
    loadErrors[id] = nil
    if id == serverId then table.insert(records, 1, record) else table.insert(records, record) end
    return true
end

local function release(record)
    if record.impl.stop then protect(record, record.impl.stop, record.ctx) end
    for _, listener in ipairs(record.listeners) do event.ignore(listener[1], listener[2]) end
    for _, timer in ipairs(record.timers) do event.cancel(timer) end
    record.listeners, record.timers = {}, {}
end

--Stops a module and forgets it (and its load error).
function runtime.disable(id)
    loadErrors[id] = nil
    local i = indexOf(id)
    if i == nil then return end
    local record = table.remove(records, i)
    release(record)
    if id == serverId then
        serverData = nil
        state.set("serverData", nil)
    end
end

--Stops every module (program exit); they stay listed as enabled for saving.
function runtime.stopAll()
    for i = 1, #records do release(records[i]) end
end

--One main loop pass: runs each module whose interval has passed, the main server first.
function runtime.tick()
    local now = computer.uptime()
    for i = 1, #records do
        local record = records[i]
        if record then
            local interval = record.impl.interval or 0
            if record.lastRun == nil or now - record.lastRun >= interval then
                record.lastRun = now
                local started = computer.uptime()
                local ok, result = protect(record, record.impl.update, record.ctx, now)
                --耗時（秒，computer.uptime()；元件的非 direct 呼叫每次等 1 tick 也算在內）：上次與 60 秒內最長
                local took = computer.uptime() - started
                record.lastDuration = took
                if record.maxDuration == nil or took >= record.maxDuration or computer.uptime() - (record.maxAt or 0) > 60 then
                    record.maxDuration, record.maxAt = took, computer.uptime()
                end
                if ok then
                    record.returnValue = result
                    if record.func.getProblem then
                        local okProblem, problem = protect(record, record.func.getProblem)
                        if okProblem and problem then fail(record, problem) end
                    end
                end
                --模組之間先處理排隊的事件（點擊等），點擊不必等整輪跑完才有反應。
                if took > 0.05 then os.sleep(0) end
                --玩家操作中（lib/utils/interaction.lua）：前景畫面照 3 tick 刷新，不等整輪跑完
                interaction.pump()
            end
        end
    end
end

--給說明分頁：這個模組每輪 update 的耗時，{last, max}（秒），還沒跑過時 nil。
function runtime.timing(id)
    local record = runtime.get(id)
    if record == nil or record.lastDuration == nil then return nil end
    return {last = record.lastDuration, max = record.maxDuration or record.lastDuration}
end

return runtime
