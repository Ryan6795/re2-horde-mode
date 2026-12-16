-- horde_menu.lua: "Horde Mode" as an entry in the game's own title menu.
-- Target: RESIDENT EVIL 2 (2019), ray-tracing build (TDB 70), REFramework for that build.
--
-- The title menu (app.ropeway.gui.MenuMainBehavior) is a scroll list: Story, Extra Modes, Bonuses,
-- Online Store, Options, Exit. The mod adds one more line to that same list, "Horde Mode", and when
-- it is chosen it reuses the list for its own pages, so everything is drawn by the game in the
-- game's font, with its cursor, sounds and the help line at the bottom:
--
--   Horde Mode
--     Play Solo     -> character -> difficulty -> starts
--     Host a Game   -> character -> difficulty -> lobby: room code to give to friends, player list,
--                                                 "Start Game" starts it for everyone in the room
--     Join a Game   -> character -> type the host's room code -> lobby, waits for the host
--
-- Keys are the game's own (confirm / cancel / up / down). Only the join page reads the keyboard
-- itself, to type the room code and server address (Tab switches field, Enter joins, Esc goes back).
--
-- How it hooks in:
--   * after MenuMainBehavior.initList the list is resized by one and the extra line is labelled;
--     its entry in the menu's DecidedList is a value the game does not use (RESULT_HORDE);
--   * the title flow's handler for the menu's choice is hooked: the mod's values are taken by the
--     mod and never reach the game; "cancel" on a mod page goes back one page.
--
-- Online play goes through the relay (server/cmd/relay): everyone connects to the same relay
-- address and room code. The address is remembered in reframework/data/horde_menu.json.

Horde = Horde or {}
Horde.menu = true -- tells horde_mode.lua not to draw its own F6 prompt

local CONFIG_FILE = "horde_menu.json"
local RESULT_CANCEL = 8     -- MenuMainBehavior.DecidedResult.CANCEL
local RESULT_HORDE = 7      -- DecidedResult.MAX: a value no menu line uses
local RESULT_ROW = 100      -- rows of the mod's pages are RESULT_ROW + row number
local HORDE_LINE = 3        -- where "Horde Mode" goes in the title menu (after Extra Modes)
local VK = { UP = 0x26, DOWN = 0x28, ENTER = 0x0D, ESC = 0x1B, BACK = 0x08, TAB = 0x09 }
local LOBBY_SEND_GAP = 0.5  -- seconds between "I am here" messages in a lobby
local LOBBY_FORGET = 3      -- seconds without one before a player is dropped from the list
local CODE_LENGTH = 4
local CODE_LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ" -- no I or O, they read as 1 and 0

local HORDE_GUIDE = "Defend the police station against waves of zombies, alone or online with friends."
local CHARACTERS = { "Leon", "Claire" }
local DIFFICULTIES = { "Assisted", "Standard", "Hardcore" }

local function log_error_once(key, err)
    Horde.menu_errors = Horde.menu_errors or {}
    if not Horde.menu_errors[key] then
        Horde.menu_errors[key] = tostring(err)
        log.error("[horde menu] " .. key .. ": " .. tostring(err))
    end
end

---------------------------------------------------------------------------------------------------
-- Settings

local settings = { character = 1, difficulty = 2, address = "127.0.0.1", port = 27915, code = "" }

do
    local ok, saved = pcall(json.load_file, CONFIG_FILE)
    if ok and type(saved) == "table" then
        for key, default in pairs(settings) do
            if type(saved[key]) == type(default) then settings[key] = saved[key] end
        end
    end
    settings.character = math.max(1, math.min(#CHARACTERS, settings.character))
    settings.difficulty = math.max(1, math.min(#DIFFICULTIES, settings.difficulty))
end

local function save_settings()
    pcall(json.dump_file, CONFIG_FILE, settings)
end

local function new_code()
    math.randomseed(os.time())
    local code = ""
    for _ = 1, CODE_LENGTH do
        local at = math.random(#CODE_LETTERS)
        code = code .. CODE_LETTERS:sub(at, at)
    end
    return code
end

---------------------------------------------------------------------------------------------------
-- The game's menu list

local menu = nil          -- the MenuMainBehavior the mod's pages are shown in
local page = nil          -- nil: the game's own title menu | name of the mod's page
local rows = {}           -- the current page's rows: { label, guide, action }
local mode = "solo"       -- "solo" | "host" | "join"
local pending = nil       -- function to run next frame (never change the list inside the game's own update)
local lobby = { others = {}, next_send = 0, started = false, next_draw = 0 }
local join_field = 1      -- 1 room code, 2 server address
local show_page           -- defined below

local function child_named(element, name)
    local child = element:call("get_Child")
    while child do
        if child:call("get_Name") == name then return child end
        child = child:call("get_Next")
    end
end

-- The list's lines from top to bottom.
local function list_items(list)
    local out = {}
    local child = list:call("get_Child")
    while child do
        if child:get_type_definition():get_name() == "SelectItem" then out[#out + 1] = child end
        child = child:call("get_Next")
    end
    table.sort(out, function(a, b) return a:call("get_Position").y < b:call("get_Position").y end)
    return out
end

local function item_text(item)
    local holder = child_named(item, "c_list")
    return holder and holder:call("get_Child")
end

-- The help line at the bottom of the screen is the game's shared guide bar.
local guide_bar, guide_shown = nil, nil
local OPEN_GUIDE = "open(System.String, app.ropeway.gui.GeneralGuideBehavior.ButtonType, System.Int32)"

local function find_guide_bar()
    local scene = sdk.call_native_func(sdk.get_native_singleton("via.SceneManager"),
        sdk.find_type_definition("via.SceneManager"), "get_CurrentScene")
    local found = scene and scene:call("findComponents(System.Type)", sdk.typeof("app.ropeway.gui.GeneralGuideBehavior"))
    return found and found:get_elements()[1]
end

local function cursor_row()
    local list = menu and menu:get_field("Selector")
    return list and (list:call("get_CursorIndex") + 1) or 1
end

-- The text is put up on the next frame (from re.on_frame), never from inside the game's own menu
-- update: calling the guide bar from there throws.
-- force: show it even if it is the text the mod set last (the game may have replaced it since).
local guide_wanted = nil

local function set_guide(message, force)
    if not message or (message == guide_shown and not force) then return end
    guide_wanted = message
end

local function show_wanted_guide()
    if not guide_wanted then return end
    local message = guide_wanted
    guide_wanted = nil
    guide_bar = guide_bar or find_guide_bar()
    if not guide_bar then return end
    guide_bar:call(OPEN_GUIDE, message, guide_bar:get_field("BtnType"), guide_bar:get_field("AddParam"))
    guide_shown = message
end

-- The title flow hands the menu a "what to do with the choice" callback when it opens it, and the
-- menu drops it once a choice is made. The flow would open the menu again with a new one; for the
-- mod's pages the menu stays open, so the mod keeps the callback and puts it back. Without this the
-- next choice goes nowhere and the menu stops taking input.
local decide_callback = nil

local function remember_callback(callback)
    if callback and callback ~= decide_callback then
        pcall(function() callback:add_ref() end)
        decide_callback = callback
    end
end

local function restore_callback()
    if menu and decide_callback and not menu:get_field("CallbackOnDecide") then
        menu:set_field("CallbackOnDecide", decide_callback)
    end
end

local function set_row_label(index, label)
    local list = menu and menu:get_field("Selector")
    if not list then return end
    local item = list_items(list)[index]
    local label_text = item and item_text(item)
    if label_text then label_text:call("set_Message", label) end
end

-- Adds the "Horde Mode" line to the game's freshly built title menu.
local function add_horde_line()
    local list = menu:get_field("Selector")
    local decided = menu:call("get_DecidedList")
    local count = decided:call("get_Count")
    local results, ids = {}, {}
    for i = 0, count - 1 do
        if decided:call("get_Item", i) == RESULT_HORDE then return end -- already there
        results[i + 1] = decided:call("get_Item", i)
    end
    local items = list_items(list)
    for i = 1, count do ids[i] = item_text(items[i]):call("get_MessageId") end

    local at = math.min(HORDE_LINE, count + 1)
    list:call("set_ItemCount", count + 1) -- the list rebuilds its lines from its template here
    items = list_items(list)
    decided:call("Clear")
    local from = 1
    for i = 1, count + 1 do
        items[i]:call("set_Visible", true)
        local label = item_text(items[i])
        if i == at then
            label:call("set_Message", "Horde Mode")
            decided:call("Add", RESULT_HORDE)
        else
            label:call("set_MessageId", ids[from])
            decided:call("Add", results[from])
            from = from + 1
        end
    end
    Horde.menu_line = at
end

-- Shows one of the mod's pages in the list. new_rows: { { label =, guide =, action = function } }.
local function show_rows(name, new_rows, cursor)
    page, rows = name, new_rows
    local list = menu:get_field("Selector")
    local decided = menu:call("get_DecidedList")
    list:call("set_ItemCount", #rows)
    local items = list_items(list)
    decided:call("Clear")
    for i, row in ipairs(rows) do
        items[i]:call("set_Visible", true)
        item_text(items[i]):call("set_Message", row.label)
        decided:call("Add", RESULT_ROW + i)
    end
    for i = #rows + 1, #items do items[i]:call("set_Visible", false) end
    cursor = math.max(1, math.min(#rows, cursor or 1))
    pcall(function() list:call("set_CursorIndex", cursor - 1) end)
    set_guide(rows[cursor].guide, true)
    restore_callback()
    menu:call("set_EnableInput", true)
end

-- Back to the game's own title menu, cursor on "Horde Mode".
local function show_title_menu()
    page, rows = nil, {}
    menu:call("initList", 0) -- the hook below adds the Horde Mode line again
    local list = menu:get_field("Selector")
    pcall(function() list:call("set_CursorIndex", (Horde.menu_line or HORDE_LINE) - 1) end)
    set_guide(HORDE_GUIDE, true)
    restore_callback()
    menu:call("set_EnableInput", true)
end

---------------------------------------------------------------------------------------------------
-- Starting, and the lobby

local function start_game()
    Horde.character, Horde.difficulty = settings.character, settings.difficulty
    save_settings()
    local ok = Horde.start and Horde.start()
    if ok then
        lobby.started = true
        page = nil
    else
        set_guide(Horde.status ~= "" and Horde.status or "Could not start.")
    end
    return ok
end

local function connection()
    if not hordenet then return "missing" end
    return (hordenet.status())
end

local function connect_lobby()
    lobby.others, lobby.next_send, lobby.started, lobby.next_draw = {}, 0, false, 0
    Coop.host, Coop.port, Coop.room = settings.address, settings.port, settings.code
    save_settings()
    if connection() ~= "closed" then Coop.disconnect() end
    Coop.connect()
end

if Coop then
    -- "L" + character + difficulty + host flag: sent by everyone twice a second while in a lobby.
    Coop.handlers.L = function(id, payload)
        lobby.others[id] = { character = payload:byte(1) or 1, difficulty = payload:byte(2) or 2,
                             host = payload:byte(3) == 1, seen = os.clock() }
    end
    -- "G" + difficulty: sent by the host, start now.
    Coop.handlers.G = function(_, payload)
        if page == "lobby" and mode == "join" and not lobby.started then
            settings.difficulty = math.max(1, math.min(#DIFFICULTIES, payload:byte(1) or settings.difficulty))
            log.info("[horde menu] the host started the game")
            pending = start_game
        end
    end
end

local function lobby_lines()
    local state = connection()
    local connected = state == "open" and Coop.my_id ~= nil
    local names, host_seen = { CHARACTERS[settings.character] .. " (you)" }, mode == "host"
    local ids = {}
    for id in pairs(lobby.others) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local other = lobby.others[id]
        host_seen = host_seen or other.host
        names[#names + 1] = (CHARACTERS[other.character] or "?") .. (other.host and " (host)" or "")
    end
    local status
    if state == "closed" then
        status = (Coop.message ~= "" and Coop.message or "Not connected.") .. " Choose Reconnect to try again."
    elseif not connected then
        status = "Connecting to " .. settings.address .. "..."
    elseif mode == "host" then
        status = #ids == 0 and "Give the room code to your friends. They choose Join a Game and type it in."
            or "Everyone in the room starts when you choose Start Game."
    else
        status = host_seen and "Waiting for the host to start the game..." or "Nobody is hosting this room yet. Check the code with your friend."
    end
    return "Room Code:  " .. settings.code, "Players:  " .. table.concat(names, ",  "), status, connected
end

local function leave_lobby()
    if Coop then pcall(Coop.disconnect) end
    show_page(mode == "host" and "difficulty" or "join")
end

---------------------------------------------------------------------------------------------------
-- Pages

local function character_rows(next_page)
    local out = {}
    for index, name in ipairs(CHARACTERS) do
        out[index] = { label = name, guide = "Play as " .. (index == 1 and "Leon S. Kennedy." or "Claire Redfield."),
                       action = function() settings.character = index; show_page(next_page) end }
    end
    out[#out + 1] = { label = "Back", guide = "Return to the Horde Mode menu.", action = function() show_page("horde") end }
    return out
end

local PAGES = {
    horde = function()
        local online = hordenet and Coop
        return {
            { label = "Play Solo", guide = "Defend the police station on your own.",
              action = function() mode = "solo"; show_page("character") end },
            { label = "Host a Game", guide = online and "Open a room and get a code to give to your friends."
                  or "Online play is off: the network plugin (horde_net.dll) is not loaded.",
              action = function() if online then mode = "host"; show_page("character") end end },
            { label = "Join a Game", guide = online and "Enter the room code your friend gave you."
                  or "Online play is off: the network plugin (horde_net.dll) is not loaded.",
              action = function() if online then mode = "join"; show_page("character") end end },
            { label = "Back", guide = "Return to the main menu.", action = show_title_menu },
        }, ({ solo = 1, host = 2, join = 3 })[mode]
    end,
    character = function()
        return character_rows(mode == "join" and "join" or "difficulty"), settings.character
    end,
    difficulty = function()
        local out = {}
        local guides = { "Weaker enemies and aim assist.", "The standard experience.", "Tougher enemies." }
        for index, name in ipairs(DIFFICULTIES) do
            out[index] = { label = name, guide = guides[index], action = function()
                settings.difficulty = index
                if mode == "solo" then
                    start_game()
                else
                    settings.code = new_code()
                    connect_lobby()
                    show_page("lobby")
                end
            end }
        end
        out[#out + 1] = { label = "Back", guide = "Choose a different character.", action = function() show_page("character") end }
        return out, settings.difficulty
    end,
    join = function()
        join_field = 1
        settings.code = "" -- the code comes from the host each time
        local hint = "Type the room code. Tab: switch to the server address. Enter: join. Esc: back."
        return {
            { label = "Room Code:  ", guide = hint, action = function() end },
            { label = "Server:  ", guide = hint, action = function() end },
        }, 1
    end,
    lobby = function()
        local code, players, status = lobby_lines()
        local out = {
            { label = code, guide = status, action = function() end },
            { label = players, guide = status, action = function() end },
        }
        if mode == "host" then
            out[#out + 1] = { label = "Start Game", guide = status, action = function()
                if connection() == "open" and Coop.my_id then
                    Coop.send_data("G", string.char(settings.difficulty))
                    start_game()
                else
                    Coop.connect()
                end
            end }
        else
            out[#out + 1] = { label = "Reconnect", guide = status, action = function() Coop.connect() end }
        end
        out[#out + 1] = { label = mode == "host" and "Close Room" or "Leave Room", guide = status, action = leave_lobby }
        return out, 3
    end,
}

show_page = function(name)
    local new_rows, cursor = PAGES[name]()
    show_rows(name, new_rows, cursor)
    if name == "join" then menu:call("set_EnableInput", false) end -- the keyboard types into the fields
end

local function go_back()
    if page == "horde" then show_title_menu()
    elseif page == "character" then show_page("horde")
    elseif page == "difficulty" then show_page("character")
    elseif page == "join" then show_page("character")
    elseif page == "lobby" then leave_lobby()
    end
end

---------------------------------------------------------------------------------------------------
-- The join page's typing

local was_down = {}
local function pressed(vk)
    local down = reframework:is_key_down(vk)
    local hit = down and not was_down[vk]
    was_down[vk] = down
    return hit
end

local function typed(value, max_length, allowed)
    if pressed(VK.BACK) and #value > 0 then value = value:sub(1, -2) end
    local function add(vk, char)
        if pressed(vk) and #value < max_length then value = value .. char end
    end
    for vk = 0x41, 0x5A do add(vk, string.char(vk)) end -- A to Z
    if allowed == "address" then
        for digit = 0, 9 do
            add(0x30 + digit, tostring(digit)) -- top row
            add(0x60 + digit, tostring(digit)) -- number pad
        end
        add(0xBE, ".")
        add(0x6E, ".") -- number pad
        add(0xBD, "-")
    end
    return value
end

local function update_join(now)
    if pressed(VK.TAB) or pressed(VK.UP) or pressed(VK.DOWN) then
        join_field = join_field == 1 and 2 or 1
        pcall(function() menu:get_field("Selector"):call("set_CursorIndex", join_field - 1) end)
    end
    if join_field == 1 then
        settings.code = typed(settings.code, CODE_LENGTH, "code")
    else
        settings.address = typed(settings.address, 40, "address"):lower()
    end
    local caret = math.floor(now * 2) % 2 == 0 and "_" or " "
    set_row_label(1, "Room Code:  " .. settings.code .. (join_field == 1 and caret or ""))
    set_row_label(2, "Server:  " .. settings.address .. (join_field == 2 and caret or ""))
    if pressed(VK.ENTER) then
        if #settings.code < CODE_LENGTH then
            set_guide("The room code is " .. CODE_LENGTH .. " letters.")
        elseif settings.address == "" then
            set_guide("Enter the server address (the same one the host uses).")
        else
            connect_lobby()
            show_page("lobby")
        end
    elseif pressed(VK.ESC) then
        show_page("character")
    end
end

local function update_lobby(now)
    for id, other in pairs(lobby.others) do
        if now - other.seen > LOBBY_FORGET then lobby.others[id] = nil end
    end
    if Coop.my_id and now >= lobby.next_send then
        lobby.next_send = now + LOBBY_SEND_GAP
        Coop.send_data("L", string.char(settings.character, settings.difficulty, mode == "host" and 1 or 0))
    end
    if now >= lobby.next_draw then
        lobby.next_draw = now + 0.25
        local code, players, status = lobby_lines()
        set_row_label(1, code)
        set_row_label(2, players)
        for _, row in ipairs(rows) do row.guide = status end
        set_guide(status)
    end
end

---------------------------------------------------------------------------------------------------
-- Hooks

local menu_type = sdk.find_type_definition("app.ropeway.gui.MenuMainBehavior")
local flow_type = sdk.find_type_definition("app.ropeway.gamemastering.TitleFlow")

-- The flow opens the menu: keep its choice callback (see remember_callback).
sdk.hook(menu_type:get_method("open"), function(args)
    local ok, err = pcall(function()
        menu = sdk.to_managed_object(args[2])
        remember_callback(sdk.to_managed_object(args[4]))
    end)
    if not ok then log_error_once("open", err) end
end, function(retval) return retval end)

-- The game builds its title menu: add the Horde Mode line.
sdk.hook(menu_type:get_method("initList"), function(args)
    menu = sdk.to_managed_object(args[2])
    guide_bar, guide_shown = nil, nil
end, function(retval)
    if menu then
        page, rows = nil, {}
        local ok, err = pcall(add_horde_line)
        if not ok then log_error_once("add line", err) end
    end
    return retval
end)

-- The help line at the bottom follows the cursor; the game does not know the mod's lines.
-- Only noted here; the cursor is read on the next frame (reading it inside the game's own update throws).
local selection_changed = false
sdk.hook(menu_type:get_method("selectionChangedEvent"), function() end, function(retval)
    selection_changed = true
    return retval
end)

local function follow_cursor()
    if not selection_changed then return end
    selection_changed = false
    local row = cursor_row()
    if page then
        if rows[row] then set_guide(rows[row].guide, true) end
    elseif row == Horde.menu_line then
        set_guide(HORDE_GUIDE, true)
    end
end

-- The title flow's handler for the title menu's choice: the one taking a MenuMainBehavior.DecidedResult.
local hooked_handler = false
for _, method in ipairs(flow_type:get_methods()) do
    local first = method:get_param_types()[1]
    if method:get_name():find("b__", 1, true) and first
        and first:get_full_name() == "app.ropeway.gui.MenuMainBehavior.DecidedResult" then
        hooked_handler = true
        sdk.hook(method, function(args)
            local value = sdk.to_int64(args[3]) & 0xffffffff
            Horde.menu_last_choice = value
            if value == RESULT_HORDE then
                pending = function() show_page("horde") end
            elseif page and value == RESULT_CANCEL then
                pending = go_back
            elseif page and value > RESULT_ROW then
                local row = rows[value - RESULT_ROW]
                pending = row and row.action
            else
                return
            end
            return sdk.PreHookResult.SKIP_ORIGINAL
        end, function(retval) return retval end)
    end
end
if not hooked_handler then log.error("[horde menu] the title menu's choice handler was not found; Horde Mode cannot be opened from the menu") end

re.on_frame(function()
    if not menu then return end
    local now = os.clock()
    local ok, err = pcall(function()
        remember_callback(menu:get_field("CallbackOnDecide"))
        follow_cursor()
        if pending then
            local action = pending
            pending = nil
            action()
            -- An action that only showed a message leaves the list as it was: give input back.
            if page and page ~= "join" and menu then
                restore_callback()
                menu:call("set_EnableInput", true)
            end
        end
        if page == "join" then
            update_join(now)
        elseif page == "lobby" then
            update_lobby(now)
        end
    end)
    if not ok then log_error_once("frame", err) end
    local shown, guide_err = pcall(show_wanted_guide)
    if not shown then log_error_once("guide bar", guide_err) end
    if Horde.active and page then page = nil end
end)

-- For the dev bridge.
function Horde.menu_state()
    return page, mode, menu and cursor_row() or 0, settings.code
end

function Horde.menu_show(name, as_mode)
    mode = as_mode or mode
    if name then show_page(name) else show_title_menu() end
end

log.info("[horde menu] loaded")
