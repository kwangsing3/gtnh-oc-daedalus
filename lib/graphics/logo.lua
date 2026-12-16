--Daedalus logo: a square maze of three rings (cyan outside, blue, purple inside) with three magenta
--"wing" cells in the centre chamber, the word DAEDALUS in brass and a credit line.
--  logo.drawMaze / logo.drawWing: the 13x7-cell maze (main menu, boot animation)
--  logo.bootAnimation(gpu): the boot animation, driven by the clock (see configuration/menu.lua)
--Everything is drawn with gpu.set on the active buffer, black background, one color per cell.
local computer = require("computer")
local logo = {}

logo.colors = {
    rings = {0x00E5FF, 0x3070FF, 0x9A40FF}, --outer, middle, inner
    wing = 0xFF00FF,
    wingDark = 0x660066,
    brass = 0xC8A04A,
    credit = 0x808080
}
logo.credit = "by kwangsing3 - github"
logo.mazeWidth = 13
logo.mazeHeight = 7
--Wing cells, relative to the maze's top-left cell (0-based): 3 cells on the middle row.
logo.wingX, logo.wingY, logo.wingText = 5, 3, "◢█◣"

--The maze in square pixels: 13x13, two pixels per text cell vertically. Ring k sits at offset 2k
--with side 13-4k, so every text cell holds pixels of one ring only (or of none).
local size = 13
local gaps = {["6,12"] = true, ["6,2"] = true, ["6,8"] = true} --openings: outer bottom, middle top, inner bottom
local stubs = {{1, 6, 1}, {9, 6, 2}}                            --short walls between rings: x, y, ring

--cells[ring] = list of {x, y, char} in drawing order (clockwise from the top-left corner).
--Two-argument arctangent: math.atan(y, x) in Lua 5.3, math.atan2 in Lua 5.2 (OC can run either).
local atan2 = math.atan2 or math.atan

local cells = {}
do
    local pixels = {} --["x,y"] = ring
    for ring = 1, 3 do
        local offset = 2 * (ring - 1)
        local last = offset + size - 4 * (ring - 1) - 1
        for i = offset, last do
            for _, p in ipairs({{i, offset}, {i, last}, {offset, i}, {last, i}}) do
                local key = p[1] .. "," .. p[2]
                if not gaps[key] then pixels[key] = ring end
            end
        end
    end
    for _, stub in ipairs(stubs) do pixels[stub[1] .. "," .. stub[2]] = stub[3] end
    for ring = 1, 3 do
        local list = {}
        for cy = 0, logo.mazeHeight - 1 do
            for cx = 0, size - 1 do
                local top = pixels[cx .. "," .. (2 * cy)] == ring
                local bottom = pixels[cx .. "," .. (2 * cy + 1)] == ring
                if top or bottom then
                    local char = (top and bottom) and "█" or (top and "▀" or "▄")
                    --Clockwise angle from the top-left corner around the centre (6, 6) in pixels
                    local angle = atan2(2 * cy + 0.5 - 6, cx - 6) - atan2(-6, -6)
                    if angle < 0 then angle = angle + 2 * math.pi end
                    table.insert(list, {x = cx, y = cy, char = char, angle = angle})
                end
            end
        end
        table.sort(list, function(a, b) return a.angle < b.angle end)
        cells[ring] = list
    end
end
logo.cells = cells

local function drawCell(gpu, x, y, cell, color)
    gpu.setForeground(color)
    gpu.set(x + cell.x, y + cell.y, cell.char)
end

--Whole maze with its top-left cell at (x, y) of the active buffer.
function logo.drawMaze(gpu, x, y)
    for ring = 1, 3 do
        for _, cell in ipairs(cells[ring]) do drawCell(gpu, x, y, cell, logo.colors.rings[ring]) end
    end
end

--Wing cells of a maze at (x, y); only the foreground color changes.
function logo.drawWing(gpu, x, y, color)
    gpu.setForeground(color or logo.colors.wing)
    gpu.set(x + logo.wingX, y + logo.wingY, logo.wingText)
end

--Big letters for the boot animation: 5 cells wide, 7 rows (same glyphs as nidas_boot.lua).
local glyphs = {
    D = {"███◣ ", "█  ◥◣", "█   █", "█   █", "█   █", "█  ◢◤", "███◤ "},
    A = {" ◢█◣ ", "◢◤ ◥◣", "█   █", "█▃▃▃█", "█   █", "█   █", "█   █"},
    E = {"█████", "█    ", "█    ", "█▃▃▃ ", "█    ", "█    ", "█████"},
    L = {"█    ", "█    ", "█    ", "█    ", "█    ", "█    ", "█████"},
    U = {"█   █", "█   █", "█   █", "█   █", "█   █", "◥◣ ◢◤", " ◥█◤ "},
    S = {"◢███◣", "█    ", "█    ", "◥███◣", "    █", "    █", "◢███◤"}
}
local word = "DAEDALUS"

--Boot animation, about 2.6 s: rings drawn cell by cell from outside in (12 ms per cell, 120 ms between
--rings), the wing appears and flashes three times (120 ms each), the letters appear left to right
--(110 ms each), then the credit. It is driven by the clock: step() draws every frame that is due, so
--the caller can load modules in between and the animation catches up; finish() draws the rest at once.
function logo.bootAnimation(gpu)
    local width, height = gpu.getResolution()
    local small = width < logo.mazeWidth + 3 + #word * 6 - 1 or height < logo.mazeHeight + 2
    local lettersWidth = small and #word or (#word * 6 - 1)
    local totalWidth = logo.mazeWidth + 3 + lettersWidth
    local x = math.max(1, math.floor((width - totalWidth) / 2) + 1)
    local y = math.max(1, math.floor((height - logo.mazeHeight - 2) / 2) + 1)
    local lettersX = x + logo.mazeWidth + 3

    local frames = {}
    local t = 0
    local function at(delay, draw)
        t = t + delay
        table.insert(frames, {t = t, draw = draw})
    end
    at(0, function()
        gpu.setBackground(0x000000)
        gpu.fill(1, 1, width, height, " ")
    end)
    for ring = 1, 3 do
        for i, cell in ipairs(cells[ring]) do
            at((i == 1 and ring > 1) and 0.12 or 0.012, function() drawCell(gpu, x, y, cell, logo.colors.rings[ring]) end)
        end
    end
    at(0.12, function() logo.drawWing(gpu, x, y, logo.colors.wing) end)
    for _ = 1, 3 do
        at(0.06, function() logo.drawWing(gpu, x, y, 0x000000) end)
        at(0.06, function() logo.drawWing(gpu, x, y, logo.colors.wing) end)
    end
    for i = 1, #word do
        local letter = word:sub(i, i)
        at(0.11, function()
            gpu.setForeground(logo.colors.brass)
            if small then
                gpu.set(lettersX + i - 1, y + 3, letter)
            else
                for row = 1, 7 do gpu.set(lettersX + (i - 1) * 6, y + row - 1, glyphs[letter][row]) end
            end
        end)
    end
    at(0.11, function()
        gpu.setForeground(logo.colors.credit)
        gpu.set(math.max(1, lettersX + lettersWidth - #logo.credit), y + logo.mazeHeight + 1, logo.credit)
    end)

    local animation = {}
    local start = nil
    local nextFrame = 1
    function animation.step()
        start = start or computer.uptime()
        local elapsed = computer.uptime() - start
        while nextFrame <= #frames and frames[nextFrame].t <= elapsed do
            frames[nextFrame].draw()
            nextFrame = nextFrame + 1
        end
    end
    function animation.done()
        return nextFrame > #frames
    end
    function animation.finish()
        while nextFrame <= #frames do
            frames[nextFrame].draw()
            nextFrame = nextFrame + 1
        end
    end
    return animation
end

return logo
