-- horde_dev.lua: development bridge (not part of the shipped mod).
-- Runs Lua from reframework/data/horde_dev/cmd.lua on the game thread and writes the
-- result to reframework/data/horde_dev/out_<id>.txt. Driven by tools/devcmd.py.
-- cmd.lua format: first line "--id <number>", then the code. Globals persist between commands.

local last_id = nil
local frame = 0

local function read_cmd()
    local f = io.open("horde_dev/cmd.lua", "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    if not text then return nil end
    local id = text:match("^%-%-id (%d+)")
    if not id then return nil end
    return id, text
end

local function run(id, text)
    local out = {}
    local env = setmetatable({
        print = function(...)
            local parts = {}
            for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
            out[#out + 1] = table.concat(parts, "\t")
        end,
    }, { __index = _G, __newindex = _G })

    local chunk, err = load(text, "cmd", "t", env)
    if not chunk then
        out[#out + 1] = "COMPILE ERROR: " .. tostring(err)
    else
        local res = table.pack(xpcall(chunk, debug.traceback))
        if not res[1] then
            out[#out + 1] = "RUNTIME ERROR: " .. tostring(res[2])
        else
            for i = 2, res.n do out[#out + 1] = "=> " .. tostring(res[i]) end
        end
    end

    local f = io.open("horde_dev/out_" .. id .. ".txt", "w")
    if f then
        f:write(table.concat(out, "\n"))
        f:write("\n--done--\n")
        f:close()
    end
end

-- Start by ignoring whatever command is already on disk.
last_id = read_cmd()

re.on_pre_application_entry("UpdateBehavior", function()
    frame = frame + 1
    if frame % 6 ~= 0 then return end
    local id, text = read_cmd()
    if id and id ~= last_id then
        last_id = id
        run(id, text)
    end
end)
