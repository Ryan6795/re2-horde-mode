-- horde_mode.lua: entry point for the horde mode.
-- Targets RE2 (2019) ray-tracing build (TDB 70).
--
-- Step 2a: start the mode straight from the title screen.
--   Title screen: press F6, or REFramework menu (Insert) -> Script Generated UI -> Horde mode -> Start.
--   This starts a fresh new game (so no story progress is touched) but loads the police station
--   instead of the opening, which puts the player in the main hall with no cutscene.

local VK_F6 = 0x75

local MainFlow = "gamemastering.MainFlowManager"

local function ns(name)
    return sdk.game_namespace(name)
end

local function enum_value(type_name, value_name)
    local t = sdk.find_type_definition(ns(type_name))
    if not t then return nil end
    local f = t:get_field(value_name)
    if not f then return nil end
    return f:get_data(nil)
end

-- Values are read from the game by name so a renumbered enum fails loudly instead of silently.
local Story = {
    Leon = enum_value("gamemastering.TitleFlow.Story", "LEON"),
    Claire = enum_value("gamemastering.TitleFlow.Story", "CLAIRE"),
    Fourth = enum_value("gamemastering.TitleFlow.Story", "THE_4TH"),
}
-- Player characters by the game's own type names: pl0000 is Leon, pl1000 is Claire.
local Survivor = {
    Leon = enum_value("SurvivorDefine.SurvivorType", "PL0000"),
    Claire = enum_value("SurvivorDefine.SurvivorType", "PL1000"),
}
local Difficulty = {
    enum_value(MainFlow .. ".Difficulty", "EASY"),
    enum_value(MainFlow .. ".Difficulty", "NORMAL"),
    enum_value(MainFlow .. ".Difficulty", "HARD"),
}
local LOCATION_RPD = enum_value("gamemastering.Location.ID", "RPD")
local TITLE_NEW_GAME_END = enum_value("gamemastering.TitleFlow.State", "TITLE_MAIN_SCENARIO_NEW_GAME_END")
local TITLE_FINALIZE = enum_value("gamemastering.TitleFlow.State", "FINALIZE")

local characters = { "Leon", "Claire" }
-- Which version of the station the horde game is built on:
--   1. The 4th Survivor's station: every door is unlocked, there are no story objectives, and the game
--      itself loads the front yard when the player walks out of the front door.
--   2. The story's station (early Leon/Claire scenario): needs the scenario, shutter and outside fixes below.
local bases = { "4th Survivor station", "Story station" }
local difficulties = { "Assisted", "Standard", "Hardcore" }

Horde = Horde or {}
Horde.character = Horde.character or 1
Horde.base = Horde.base or 1
Horde.difficulty = Horde.difficulty or 2
Horde.pending = false -- Start was pressed, waiting for the game to set up its new game
Horde.active = false  -- the current game was started as a horde game
Horde.in_game = false -- the horde game has reached gameplay
Horde.status = ""
if Horde.unlock_doors == nil then Horde.unlock_doors = true end
if Horde.load_outside == nil then Horde.load_outside = true end
if Horde.freeze_story == nil then Horde.freeze_story = true end

local function story_base()
    return Horde.base == 2
end

local function main_flow()
    return sdk.get_managed_singleton(ns(MainFlow))
end

-- The title sits in WAIT_GUI_ANIMATION on both the press-start screen and its menus, so the state alone
-- does not say "menu". Ready = in the title flow with its scene loaded and no new game already starting.
local function at_title_menu()
    local mf = main_flow()
    if not mf or not mf:call("get_IsInTitle") then return false end
    local title = mf:call("get_Title")
    if not title or not title:call("get_IsSceneLoaded") then return false end
    if not mf:call("get_IsTitleSceneEnvironmentLoaded") then return false end
    local state = title:call("get_StateValue")
    return state ~= TITLE_NEW_GAME_END and state ~= TITLE_FINALIZE
end

Horde.at_title_menu = at_title_menu
Horde.character_names, Horde.difficulty_names = characters, difficulties

function Horde.start()
    if not (LOCATION_RPD and TITLE_NEW_GAME_END and Story.Leon and Story.Claire and Story.Fourth and Survivor.Leon and Survivor.Claire) then
        Horde.status = "This game version is missing a type the mod needs (see log)."
        log.error("[horde] enum lookup failed: RPD=" .. tostring(LOCATION_RPD) .. " state=" .. tostring(TITLE_NEW_GAME_END))
        return false
    end
    if not at_title_menu() then
        Horde.status = "Go to the title menu first."
        return false
    end
    local title = main_flow():call("get_Title")
    title:call("set_StoryValue", story_base() and Story[characters[Horde.character]] or Story.Fourth)
    title:call("set_CursorDifficulty", Difficulty[Horde.difficulty])
    Horde.pending = true
    -- The same state the Story menu ends in after picking a difficulty: the game runs its own new-game flow.
    title:call("set_StateValue", TITLE_NEW_GAME_END)
    Horde.status = "Starting..."
    log.info("[horde] start requested: " .. characters[Horde.character] .. ", " .. difficulties[Horde.difficulty] .. ", " .. bases[Horde.base])
    return true
end

-- The game's new-game setup picks the opening as the location to load. Swap it for the police station.
do
    local t = sdk.find_type_definition(ns(MainFlow))
    local m = t and t:get_method("setupNewGame")
    if m then
        sdk.hook(m, function(args) end, function(retval)
            if Horde.pending then
                Horde.pending = false
                Horde.active = true
                pcall(Horde.guard_records)
                Horde.status = "Horde game running."
                main_flow():call("set_LoadLocation", LOCATION_RPD)
                if not story_base() then
                    -- The 4th Survivor would load its own character; load the chosen one instead.
                    main_flow():call("set_LoadSurvivorType", Survivor[characters[Horde.character]])
                end
                log.info("[horde] new game redirected to the police station")
            end
            return retval
        end)
    else
        log.error("[horde] MainFlowManager.setupNewGame not found")
    end
end

-- Doors. In a horde game the mod decides which doors are locked, not the story's keys:
--   * a door the mod has closed answers "locked" (and not "needs a key", so no key prompt),
--   * every other door answers "not locked" while Horde.unlock_doors is on.
-- A door is closed when its object name is in Horde.closed_doors, or, with Horde.station_only on,
-- when it does not belong to the station building (location RPD). The basement (parking garage,
-- cells, firing range, and the way to the sewers) is its own location, RPD_B1, reached by open
-- stairs; its doors are closed, so those stairs end at a locked door.
-- (Horde.closed_doors is also what buying doors with points will use later.)
Horde.closed_doors = Horde.closed_doors or {}
if Horde.station_only == nil then Horde.station_only = true end

local door_closed_cache = {} -- door address -> true/false; cleared regularly, doors load and unload

local function door_in_station(door)
    local locations = door:get_field("<MyLocations>k__BackingField")
    if not locations then return false end
    for _, location in ipairs(locations:get_elements()) do
        if location:get_field("value__") == LOCATION_RPD then return true end
    end
    return false
end

local function door_closed(door)
    local address = door:get_address()
    local closed = door_closed_cache[address]
    if closed == nil then
        local go = door:call("get_GameObject")
        local name = go and go:call("get_Name") or ""
        closed = Horde.closed_doors[name] == true or (Horde.station_only and not door_in_station(door))
        door_closed_cache[address] = closed
    end
    return closed
end

-- For the other scripts: is this a door the mod keeps closed?
function Horde.door_is_closed(door)
    return door_closed(door)
end

function Horde.reset_door_cache()
    door_closed_cache = {}
end

do
    local t = sdk.find_type_definition(ns("gimmick.action.GimmickDoorBase"))
    -- true = this check reports "locked" for a door the mod has closed
    local checks = {
        checkLocked = true, checkLockedForEnemy = true, get_IsLocked = true, get_IsLockedForEnemy = true,
        checkLockedByLockFlag = false, get_IsLockedByKey = false,
    }
    local pending = {} -- answers for calls in progress (lock checks call each other)
    for name, locks_when_closed in pairs(checks) do
        local m = t and t:get_method(name)
        if m then
            sdk.hook(m, function(args)
                local answer = false -- false = leave the game's own answer alone
                if Horde.active then
                    local ok, closed = pcall(function() return door_closed(sdk.to_managed_object(args[2])) end)
                    if ok and closed then
                        answer = locks_when_closed and 1 or 0
                    elseif Horde.unlock_doors then
                        answer = 0
                    end
                end
                pending[#pending + 1] = answer
            end, function(retval)
                local answer = table.remove(pending)
                if answer then return sdk.to_ptr(answer) end
                return retval
            end)
        else
            log.error("[horde] GimmickDoorBase." .. name .. " not found")
        end
    end

    -- Pushing a door (a shove, or the slow "peek" push) does not ask the lock checks above; it asks
    -- these. For a door the mod has closed they answer "no", so pushing does nothing at all.
    for _, name in ipairs{ "isValidTriggerTryPeek", "isValidTriggerForceOpen", "isValidTriggerForceOpenBase" } do
        local m = t and t:get_method(name)
        if m then
            local closed_stack = {}
            sdk.hook(m, function(args)
                local closed = false
                if Horde.active then
                    local ok, answer = pcall(function() return door_closed(sdk.to_managed_object(args[2])) end)
                    closed = ok and answer
                end
                closed_stack[#closed_stack + 1] = closed
            end, function(retval)
                if table.remove(closed_stack) then return sdk.to_ptr(0) end
                return retval
            end)
        else
            log.error("[horde] GimmickDoorBase." .. name .. " not found")
        end
    end

    -- Backstop, should a closed door still be asked to swing open: for a door the mod has
    -- closed, the moment the game goes to swing it open is swapped for its own "won't open" rattle.
    -- The door is then released a moment later, in case the rattle leaves it marked as in use
    -- (a door left that way never opens again).
    local m = t and t:get_method("execForceOpen")
    if m then
        local refused = {}
        sdk.hook(m, function(args)
            local refuse = false
            if Horde.active then
                local ok, closed = pcall(function()
                    local door = sdk.to_managed_object(args[2])
                    if not door_closed(door) then return false end
                    pcall(door.call, door, "execCantOpen", sdk.to_int64(args[3]) & 0xFFFFFFFF)
                    Horde.rattled_doors[door] = os.clock()
                    return true
                end)
                refuse = ok and closed
            end
            refused[#refused + 1] = refuse
            if refuse then return sdk.PreHookResult.SKIP_ORIGINAL end
        end, function(retval)
            if table.remove(refused) then return sdk.to_ptr(0) end
            return retval
        end)
    else
        log.error("[horde] GimmickDoorBase.execForceOpen not found")
    end
end

Horde.rattled_doors = {} -- door -> time it refused to open

local function release_rattled_doors()
    local now = os.clock()
    for door, at in pairs(Horde.rattled_doors) do
        if now - at > 1.5 then
            Horde.rattled_doors[door] = nil
            pcall(function()
                if door:call("get_IsOccupied") then door:call("endOccupied") end
            end)
        end
    end
end

-- Shutters. They are not doors: each one opens when a story flag is set in the game's flag store.
-- IDs were read from the shutter objects' own flag conditions in the RT build (see tools/dev_helpers.lua).
local SHUTTER_FLAGS = {
    { "main hall west shutter", "6a1427ea-4820-4aa1-b90e-c22af9890aed" },
    { "main hall east shutter (half)", "cf4f6c4b-21dc-43b1-9b94-0b4a9d59d277" },
    { "main hall east shutter (full)", "425cd341-8a20-4be4-be52-dec97295ef57" },
    { "2F east shutter", "7992b8e0-018d-4d43-ad7e-73729b8558a7" },
    { "east fuse shutter, state 1", "11349f4a-3ba8-4f23-ad91-1ee6d9147fe8" },
    { "east fuse shutter, state 2", "21fd0d2d-fd84-42a1-bc4d-d2aa8eb971fe" },
    { "east fuse shutter, state 3", "fa8a2aba-329e-46ba-862d-e5e88344d82a" },
    { "east fuse shutter, state 4", "1ad12f53-8a9f-4043-8c23-39a7c465fe61" },
    { "yard and street outside the front door are displayable", "a465e2dd-8526-43be-8b1e-2746a21de911" },
}

function Horde.open_shutters()
    local flags = sdk.get_managed_singleton(ns("gamemastering.GlobalUserDataManager"))
    local parse = sdk.find_type_definition("System.Guid"):get_method("Parse(System.String)")
    if not flags or not parse then
        log.error("[horde] flag store not available")
        return false
    end
    for _, entry in ipairs(SHUTTER_FLAGS) do
        local guid = parse:call(nil, entry[2])
        local ok = flags:call("setFlag(System.Guid, System.Boolean)", guid, true)
        if not ok then log.warn("[horde] could not set flag for " .. entry[1]) end
    end
    log.info("[horde] shutter flags set")
    return true
end

-- The main hall east shutter stops at the game's half-open stage when both of its flags are set at once.
-- Once its control is waiting there, push it on to its full-open state.
local EAST_SHUTTER_CONTROL = "sm60_033_PipeShutter01A_control"

local function current_scene()
    local sm = sdk.get_native_singleton("via.SceneManager")
    if not sm then return nil end
    return sdk.call_native_func(sm, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene()")
end

local function node_is_running(tree_component, node_name)
    local tree = tree_component:get_tree(0)
    local obj = tree and tree:get_tree_object()
    if not obj then return false end
    for i = 0, obj:get_node_count() - 1 do
        local node = obj:get_node(i)
        if node:get_name() == node_name and node:get_status1() == 2 then return true end
    end
    return false
end

-- Returns true once the shutter no longer needs a push.
local function raise_east_shutter()
    local scene = current_scene()
    local go = scene and scene:call("findGameObject(System.String)", EAST_SHUTTER_CONTROL)
    if not go then return false end -- not loaded yet
    local control = go:call("getComponent(System.Type)", sdk.typeof(ns("gimmick.action.GimmickPipeShutterControl")))
    local tree = go:call("getComponent(System.Type)", sdk.typeof("via.behaviortree.BehaviorTree"))
    if not control or not tree then return false end
    if node_is_running(tree, "HalfOpenedWait") then
        control:call("setFSMState", "FullOpen")
        log.info("[horde] east shutter pushed to full open")
        return true
    end
    return node_is_running(tree, "Finish")
end

-- The street outside the front door belongs to a different location (Opening3) that a game started in
-- the station never loads. Asking for it every frame is how the game itself keeps a location loaded.
local LOCATION_OUTSIDE = enum_value("gamemastering.Location.ID", "Opening3")
local LOAD_REASON = enum_value("EnvironmentStandbyManager.LocationLoadReason", "ManagerRequest")
local LOAD_ACTIVE = enum_value("SceneStandbyController.Status", "Active")
local LOAD_PRIORITY = enum_value("EnvironmentStandbyManager.LocationLoadPriority", "Normal")

local function keep_outside_loaded()
    if not (LOCATION_OUTSIDE and LOAD_REASON and LOAD_ACTIVE and LOAD_PRIORITY) then return end
    local env = sdk.get_managed_singleton(ns("EnvironmentStandbyManager"))
    if env then env:call("upkeepLoadLocation", LOCATION_OUTSIDE, LOAD_REASON, LOAD_ACTIVE, LOAD_PRIORITY) end
end

-- The station's doors, shutter controls and prompts live in a scenario folder that only loads once the
-- game is on the first police-station scenario step. A new game reaches that step through story
-- triggers, which the freeze refuses, so the mod applies it itself (with the freeze held off).
local SCENARIO_STATION = enum_value("ScenarioDefine.ScenarioNo", "S02_0000")

local function setup_station_scenario()
    local seq = sdk.get_managed_singleton(ns("gamemastering.ScenarioSequenceManager"))
    if not seq or not SCENARIO_STATION then
        log.error("[horde] scenario manager or S02_0000 not available")
        return
    end
    Horde.booting = true
    seq:call("changeScenarioNo", SCENARIO_STATION)
    seq:call("setupScenarioNoFolder", LOCATION_RPD)
    Horde.booting = false
    log.info("[horde] station scenario applied")
end

-- Outside the front door: the yard and street are one map piece (st8_410_0) in the Opening3 location.
-- Three things have to hold for it to be drawn from a game that starts inside the station:
--   1. the location is kept loaded (keep_outside_loaded above),
--   2. the piece's story display flag is set (in SHUTTER_FLAGS) and the streaming keeps wanting it
--      active; left alone, the streaming only wants it while the player stands in it,
--   3. the front door stops hiding what is behind it (it is an occluder, because it never opens in the story).
local MAP_OUTSIDE = enum_value("gamemastering.Map.ID", "st8_410_0")
local TARGET_ACTIVE = enum_value("EnvironmentStandbyController.Target", "Active")
local REASON_ADDITIONAL = enum_value("EnvironmentStandbyController.AreaLoadReason", "CurrentAdditional")
local FRONT_DOOR = "Door_2_1_030w_gimmick"

local outside_controller_address = nil

do
    local t = sdk.find_type_definition(ns("EnvironmentStandbyController"))
    local m = t and t:get_method("setTargetStatus")
    if m and TARGET_ACTIVE and REASON_ADDITIONAL then
        -- setTargetStatus(Target NewTarget, AreaLoadReason NewReason): args[2] = this, args[3], args[4]
        sdk.hook(m, function(args)
            if not (Horde.active and Horde.load_outside and story_base() and outside_controller_address) then return end
            if sdk.to_int64(args[2]) == outside_controller_address then
                args[3] = sdk.to_ptr(TARGET_ACTIVE)
                args[4] = sdk.to_ptr(REASON_ADDITIONAL)
            end
        end, function(retval) return retval end)
    else
        log.error("[horde] EnvironmentStandbyController.setTargetStatus not found")
    end

end

local function find_outside_controller()
    outside_controller_address = nil
    local env = sdk.get_managed_singleton(ns("EnvironmentStandbyManager"))
    local controller = env and MAP_OUTSIDE and env:call("getStandbyController", MAP_OUTSIDE)
    if controller then outside_controller_address = controller:get_address() end
end

local function open_front_door_view()
    local scene = current_scene()
    local go = scene and scene:call("findGameObject(System.String)", FRONT_DOOR)
    if not go then return end
    local door = go:call("getComponent(System.Type)", sdk.typeof(ns("gimmick.action.GimmickDoorBase")))
    if not door or not door:call("get_IsEnableOccludee") then return end
    door:set_field("DisableOccludee", true)
    door:call("set_IsEnableOccludee", false)
    local occludee = door:get_field("_OccludeeController")
    if occludee then occludee:call("setEnable", false) end
    log.info("[horde] front door no longer hides the outside")
end

-- Street props that are placed by a story event and otherwise sit at the level origin, which is the
-- reception desk in the main hall. The mod hides them. They must not be destroyed: the street's
-- loader still holds them, and the game crashes in EnvironmentStandbyController.update if they go.
local MISPLACED_PROPS = { "sm60_108_CrashedPato01A_01" } -- crashed patrol car (mesh only, no collision)

local function hide_misplaced_props()
    local scene = current_scene()
    if not scene then return end
    for _, name in ipairs(MISPLACED_PROPS) do
        local go = scene:call("findGameObject(System.String)", name)
        if go and go:call("get_DrawSelf") then
            go:call("set_DrawSelf", false)
            log.info("[horde] hid misplaced prop " .. name)
        end
    end
end

local function activate_outside()
    find_outside_controller()
    open_front_door_view()
    hide_misplaced_props()
end

-- Enemies the map ships with. The 4th Survivor places its own horde (zombies, dogs, lickers, the
-- Tyrant and more) from one folder per location. The horde mode spawns its own enemies outside the
-- windows, so those folders are switched off, which removes everything they placed.
-- A folder is switched off, never destroyed: destroying level objects has crashed the game.
local MAP_ENEMY_FOLDERS = {
    { "Location_RPD", "Level_210", "Enemy" },
    { "Location_Opening3", "Level_210", "Enemy" },
}
if Horde.remove_map_enemies == nil then Horde.remove_map_enemies = true end

local function find_folder(path)
    local scene = current_scene()
    local folder = scene and scene:call("findFolder(System.String)", path[1])
    for i = 2, #path do
        local child = folder and folder:call("get_Child")
        folder = nil
        while child do
            if child:call("get_Name") == path[i] then folder = child break end
            child = child:call("get_Next")
        end
    end
    return folder
end

local function remove_map_enemies()
    for _, path in ipairs(MAP_ENEMY_FOLDERS) do
        local folder = find_folder(path)
        if folder and folder:call("get_Active") then
            folder:call("deactivate")
            log.info("[horde] switched off the map's own enemies: " .. table.concat(path, "/"))
        end
    end
end

-- The watchman's room shutter (the way out to the east side of the grounds). It stands open in the
-- 4th Survivor's station; the mod sends its control to the game's own "Close" state.
local WATCHMAN_SHUTTER = "sm60_034_Shutter02A_control"

local function node_running(tree_component, node_name)
    local tree = tree_component and tree_component:get_tree(0)
    local object = tree and tree:get_tree_object()
    if not object then return false end
    for i = 0, object:get_node_count() - 1 do
        local node = object:get_node(i)
        if node:get_name() == node_name then return node:get_status1() == 2 end
    end
    return false
end

local function close_watchman_shutter()
    local scene = current_scene()
    local go = scene and scene:call("findGameObject(System.String)", WATCHMAN_SHUTTER)
    local control = go and go:call("getComponent(System.Type)", sdk.typeof(ns("gimmick.action.GimmickFuseShutterControl")))
    if control and node_running(control:get_field("fsm"), "Opened") then
        control:call("setFSMState", "Close")
        log.info("[horde] watchman's room shutter closed")
    end
end

-- Blockages. The 4th Survivor blocks each main hall staircase with a barricade prop and, around it,
-- areas that take the stairs out of the enemies' navigation. In the horde mode a barricade stays
-- until the players buy it (see "Points and buying"); then the mod hides the prop, switches off its
-- collision and switches off the navigation areas. Nothing is destroyed (that has crashed the game).
local STAIR_FOOT_X, STAIR_FOOT_Z = 5.5, -9.4 -- foot of the east staircase; the west one mirrors it in x

local function switch_off_collision(go)
    for _, component in ipairs(go:call("get_Components"):get_elements()) do
        local type_name = component:get_type_definition():get_full_name()
        if type_name == "via.physics.Colliders" or type_name:find("RigidBody") then
            component:call("set_Enabled", false)
        end
    end
end

-- An "AIMapApplyer" keeps enemies from pathing through its area, and can carry collision of its own.
local function switch_off_nav_blocker(applyer)
    local effectors = applyer:get_field("_Effectors")
    if effectors then
        for i = 0, effectors:call("get_Count") - 1 do
            effectors:call("get_Item", i):call("set_Enabled", false)
        end
    end
    applyer:call("set_Enabled", false)
    switch_off_collision(applyer:call("get_GameObject"))
end

local function nav_blockers()
    local scene = current_scene()
    local found = scene and scene:call("findComponents(System.Type)", sdk.typeof(ns("gimmick.action.GimmickAIMapApplyer")))
    return found and found:get_elements() or {}
end

-- side: 1 = east staircase, -1 = west staircase. Safe to call repeatedly.
local function clear_stair_barricade(barricade_name, side)
    local scene = current_scene()
    local go = scene and scene:call("findGameObject(System.String)", barricade_name)
    if go and go:call("get_DrawSelf") then
        go:call("set_DrawSelf", false)
        switch_off_collision(go)
        log.info("[horde] cleared stair barricade " .. barricade_name)
    end
    for _, applyer in ipairs(nav_blockers()) do
        if applyer:call("get_Enabled") then
            local pos = applyer:call("get_GameObject"):call("get_Transform"):call("get_Position")
            if math.abs(pos.x - side * STAIR_FOOT_X) < 1 and math.abs(pos.z - STAIR_FOOT_Z) < 1 then
                switch_off_nav_blocker(applyer)
            end
        end
    end
end

-- A pile of furniture standing in a doorway (the front doors have one), and the enemy navigation
-- blocker that goes with it. Two objects can share the pile's name (one per scenario, one of them
-- already hidden), so every object of that name that is still drawn is hidden. Safe to call repeatedly.
local function clear_door_barricade(barricade_name, blocker_name)
    local scene = current_scene()
    if not scene then return end
    local found = scene:call("findComponents(System.Type)", sdk.typeof("via.dynamics.RigidBodyMeshSet"))
    for _, body in ipairs(found and found:get_elements() or {}) do
        local go = body:call("get_GameObject")
        if go and go:call("get_Name") == barricade_name and go:call("get_DrawSelf") then
            go:call("set_DrawSelf", false)
            switch_off_collision(go)
            log.info("[horde] cleared door barricade " .. barricade_name)
        end
    end
    for _, applyer in ipairs(nav_blockers()) do
        if applyer:call("get_Enabled") and applyer:call("get_GameObject"):call("get_Name") == blocker_name then
            switch_off_nav_blocker(applyer)
        end
    end
end

-- The main hall's grille shutter (the one with the taped-up box beside it). It stays down in the
-- 4th Survivor's station and no story flag opens it there, so the mod moves the shutter's own state
-- machine from "NotYet" to "Animation", which plays the game's opening animation and leaves it open.
local HALL_GRILLE_SHUTTER = "sm42_010_HallPipeShutter01A_gimmick"
local HALL_GRILLE_NAV_BLOCKER = "sm49_038_AIMapApplyer_13_gimmick"

local function open_hall_grille_shutter()
    local scene = current_scene()
    local go = scene and scene:call("findGameObject(System.String)", HALL_GRILLE_SHUTTER)
    local fsm = go and go:call("getComponent(System.Type)", sdk.typeof("via.motion.MotionFsm2"))
    if fsm and node_running(fsm, "NotYet") then
        fsm:call("setCurrentNode(System.String, System.UInt32, via.behaviortree.SetNodeInfo)", "Animation", 0, nil)
        log.info("[horde] main hall grille shutter opened")
    end
    if not (go and fsm) or node_running(fsm, "NotYet") then return end
    -- Jumping to the animation skips the step where the game makes the doorway passable: the shutter
    -- body, its "Shutter" child and the navigation blocker in the doorway all keep their collision.
    local body = go:call("getComponent(System.Type)", sdk.typeof("via.physics.Colliders"))
    if not body or not body:call("get_Enabled") then return end
    switch_off_collision(go)
    local child = go:call("get_Transform"):call("get_Child")
    while child do
        switch_off_collision(child:call("get_GameObject"))
        child = child:call("get_Next")
    end
    for _, applyer in ipairs(nav_blockers()) do
        if applyer:call("get_GameObject"):call("get_Name") == HALL_GRILLE_NAV_BLOCKER then
            switch_off_nav_blocker(applyer)
        end
    end
    log.info("[horde] main hall grille shutter doorway made passable")
end

-- Stuck doors. On the 4th Survivor station some doors (reception, the front door and a few more)
-- never finish their own set-up, so walking into them does nothing although they are not locked.
-- Asking such a door to open from script leaves the player stuck in the door's open sequence
-- (no menu, no other doors), so instead the doors named here are taken out of their doorway:
-- hidden, with their collision off.
Horde.removed_doors = Horde.removed_doors or { Door_2_1_001_gimmick = true } -- reception

local function remove_stuck_doors()
    local scene = current_scene()
    if not scene then return end
    for name in pairs(Horde.removed_doors) do
        local go = scene:call("findGameObject(System.String)", name)
        if go and go:call("get_DrawSelf") then
            go:call("set_DrawSelf", false)
            switch_off_collision(go)
            local child = go:call("get_Transform"):call("get_Child")
            while child do
                local child_go = child:call("get_GameObject")
                switch_off_collision(child_go)
                for _, component in ipairs(child_go:call("get_Components"):get_elements()) do
                    if component:get_type_definition():get_full_name():find("AIMapEffector") then
                        component:call("set_Enabled", false)
                    end
                end
                child = child:call("get_Next")
            end
            log.info("[horde] removed stuck door " .. name)
        end
    end
end

re.on_pre_application_entry("UpdateBehavior", function()
    if not (Horde.active and Horde.in_game) then return end
    local fix_outside = Horde.load_outside and story_base()
    if fix_outside then keep_outside_loaded() end
    Horde.tick = (Horde.tick or 0) + 1
    if Horde.tick % 120 == 0 then Horde.reset_door_cache() end
    if Horde.tick % 30 ~= 0 then return end
    if Horde.keep_station_loaded and not story_base() then pcall(Horde.update_near_rooms) end
    if fix_outside then pcall(activate_outside) end
    -- With horde_waves.lua loaded the map's enemy entries are kept (parked out of sight) as the
    -- pool that waves are spawned from, so their folder must stay switched on.
    if Horde.remove_map_enemies and not story_base() and not Horde.wave_pool then pcall(remove_map_enemies) end
    if not story_base() then pcall(close_watchman_shutter) end
    if not story_base() then pcall(Horde.update_buyables) end
    pcall(Horde.update_shops)
    if not story_base() then pcall(open_hall_grille_shutter) end
    if not story_base() then pcall(remove_stuck_doors) end
    pcall(release_rattled_doors)
    if not Horde.east_shutter_done then
        local ok, done = pcall(raise_east_shutter)
        if ok and done then Horde.east_shutter_done = true end
    end
end)

-- Story freeze. A horde game is a real new game underneath, so the story would try to carry on:
-- scenario steps advance, cutscenes get ordered, objectives appear. While Horde.freeze_story is on:
--   * the scenario number cannot advance or change,
--   * orders to preset, stand by or play a timeline event (cutscene) are dropped; cancels still pass,
--   * objectives are never evaluated, and the current list is kept empty.
-- Dropped requests are counted in Horde.blocked so they can be seen in the menu.
Horde.blocked = Horde.blocked or { scenario = 0, events = 0, last_event = "" }

do
    local function frozen()
        return Horde.active and Horde.freeze_story and not Horde.booting and not Horde.ending
    end

    local function skip_when_frozen(type_name, method_name, on_skip)
        local t = sdk.find_type_definition(ns(type_name))
        local m = t and t:get_method(method_name)
        if not m then
            log.error("[horde] " .. type_name .. "." .. method_name .. " not found")
            return
        end
        sdk.hook(m, function(args)
            if frozen() then
                if on_skip then on_skip(args) end
                return sdk.PreHookResult.SKIP_ORIGINAL
            end
        end, function(retval) return retval end)
    end

    local function count_scenario() Horde.blocked.scenario = Horde.blocked.scenario + 1 end
    skip_when_frozen("gamemastering.ScenarioSequenceManager", "advanceScenarioNo", count_scenario)
    skip_when_frozen("gamemastering.ScenarioSequenceManager", "changeScenarioNo", count_scenario)

    skip_when_frozen("gamemastering.PurposeManager", "checkAllPurpose")
    skip_when_frozen("gamemastering.PurposeManager", "checkPurpose")

    -- requestOrder(EventID eventID, EventOrder order, Param param): args[3] = event, args[4] = order
    local ORDER_CANCEL = enum_value("gamemastering.TimelineEventManager.EventOrder", "Cancel")
    local t = sdk.find_type_definition(ns("gamemastering.TimelineEventManager"))
    local m = t and t:get_method("requestOrder")
    if m and ORDER_CANCEL then
        sdk.hook(m, function(args)
            if not frozen() then return end
            local order = sdk.to_int64(args[4]) & 0xFFFFFFFF
            if order == ORDER_CANCEL then return end
            Horde.blocked.events = Horde.blocked.events + 1
            Horde.blocked.last_event = tostring(sdk.to_int64(args[3]) & 0xFFFFFFFF)
            return sdk.PreHookResult.SKIP_ORIGINAL
        end, function(retval) return retval end)
    else
        log.error("[horde] TimelineEventManager.requestOrder not found")
    end
end

-- Objectives already on the list when the freeze starts are removed.
function Horde.clear_objectives()
    local pm = sdk.get_managed_singleton(ns("gamemastering.PurposeManager"))
    local list = pm and pm:call("get_CurrentPurposes")
    if list then list:call("Clear") end
end

-- Triggers. Every scripted reaction in a level goes through one place in the game: button prompts
-- (typewriter, tape, levers), walk-in areas that advance the story or start a conversation, and flag
-- watchers. While the story is frozen, only triggers whose object name matches ALLOWED_TRIGGERS run.
-- Everything else is refused, so its prompt never becomes usable and its area never fires.
-- Refused names are collected in Horde.refused_triggers (shown in the menu) to make tuning easy.
local ALLOWED_TRIGGERS = {
    "^Door_",   -- doors
    "Window",   -- windows and barricades
    "Ladder",   -- ladders
    "^SE_",     -- ambient sound areas
    "^sm7%d_",  -- item pickups (ammo, herbs)
}
Horde.refused_triggers = Horde.refused_triggers or {}

-- The way out. The gates of the yard outside the front doors carry the 4th Survivor's own ending
-- trigger. Using it ends the horde game: the story freeze is lifted from that moment (Horde.ending),
-- so the game plays its own ending and results, and the waves stop.
local ENDING_TRIGGER = "4thEnd"

local function trigger_allowed(name)
    for _, pattern in ipairs(ALLOWED_TRIGGERS) do
        if name:find(pattern) then return true end
    end
    return false
end

do
    local t = sdk.find_type_definition(ns("gimmick.action.InteractManager"))
    local m = t and t:get_method("procAsExcutable")
    if m then
        local refuse = false
        sdk.hook(m, function(args)
            refuse = false
            if not (Horde.active and Horde.freeze_story) then return end
            local trigger = sdk.to_managed_object(args[3])
            local owner = trigger and trigger:call("get_Owner")
            local name = owner and owner:call("get_Name") or ""
            if name == ENDING_TRIGGER then
                Horde.ending = true
                log.info("[horde] the gates were used: ending the game on wave " .. tostring(Horde.wave))
                return
            end
            if trigger_allowed(name) then return end
            Horde.refused_triggers[name] = true
            refuse = true
            return sdk.PreHookResult.SKIP_ORIGINAL
        end, function(retval)
            if refuse then
                refuse = false
                return sdk.to_ptr(0)
            end
            return retval
        end)
    else
        log.error("[horde] InteractManager.procAsExcutable not found")
    end
end

-- Records and achievements.
-- A horde game runs on top of The 4th Survivor, so left alone the game would count horde kills
-- towards the player's records and achievements, and using the gates would save a 4th Survivor
-- clear with a time of zero. From the moment a horde game starts until the title menu is back
-- (Horde.guard), the mod therefore:
--   * drops every call that changes a record or unlocks an achievement,
--   * keeps a copy of the saved records as they were when the horde game began, and puts it back
--     just before the game writes its system save, so the file never holds anything a horde game did.
do
    local RECORD_CALLS = {
        "clearRecord", "addRecordCount", "addRecordCountKillstreak", "setRecordCount", "checkRecordProgress",
        "startRecordProgress", "fixRecordProgress", "setClearedGame", "setClearedGameExtra", "set_ClearedThe4thGame",
        "set_ClearedTofuGame", "backupGameElapsedTimeForExtra", "openRecord", "openReward", "setUseSpecialWeapon",
        "setUseAimAssist",
    }
    local ACHIEVEMENT_CALLS = {
        "unlockClearRecord", "unlockAddRecordCount", "unlockSetRecordCount", "addCountOfDefeatEnemy", "addCountOfClearGame",
        "addCountOfBittenByZombie", "unlockRogueClearRecord", "unlockAdditionalFileAchievement", "unlockRecord",
    }
    Horde.guard_blocked = Horde.guard_blocked or 0

    local function drop_while_guarded(type_name, names)
        local t = sdk.find_type_definition(ns(type_name))
        for _, name in ipairs(names) do
            local m = t and t:get_method(name)
            if m then
                sdk.hook(m, function(args)
                    if Horde.guard then
                        Horde.guard_blocked = Horde.guard_blocked + 1
                        return sdk.PreHookResult.SKIP_ORIGINAL
                    end
                end, function(retval) return retval end)
            else
                log.error("[horde] " .. type_name .. "." .. name .. " not found")
            end
        end
    end
    drop_while_guarded("gamemastering.RecordManager", RECORD_CALLS)
    drop_while_guarded("gamemastering.AchievementManager", ACHIEVEMENT_CALLS)

    local ARRAYS = {
        "IsClearedGame", "ClearTime", "SaveCount", "ClearRank", "TofuClearPlayTime", "RecordProgressNumber",
        "IsClearedRecord", "IsNewClearedRecord", "IsOpenedReward", "IsNewReward",
    }
    local VALUES = { "IsClearedGameImmediately", "The4thClearPlayTime", "HuntedTreasureOfRecord059" }
    local snapshot = nil

    local function saved_records()
        local manager = sdk.get_managed_singleton(ns("gamemastering.RecordManager"))
        return manager and manager:get_field("systemSaveData")
    end

    -- Called when a horde game starts.
    function Horde.guard_records()
        Horde.guard = true
        snapshot = nil
        local data = saved_records()
        if not data then
            log.error("[horde] records could not be copied; record changes are still dropped")
            return
        end
        local copy = { arrays = {}, values = {} }
        for _, name in ipairs(ARRAYS) do
            local array = data:get_field(name)
            if array then copy.arrays[name] = array:call("Clone"):add_ref() end
        end
        for _, name in ipairs(VALUES) do copy.values[name] = data:get_field(name) end
        snapshot = copy
        log.info("[horde] records guarded for this horde game")
    end

    function Horde.restore_records()
        local data = saved_records()
        if not (snapshot and data) then return end
        for name, array in pairs(snapshot.arrays) do data:set_field(name, array:call("Clone")) end
        for name, value in pairs(snapshot.values) do data:set_field(name, value) end
    end

    local t = sdk.find_type_definition(ns("gamemastering.RecordManager"))
    local m = t and t:get_method("saveSystemSaveData")
    if m then
        sdk.hook(m, function(args)
            if Horde.guard then
                local ok, err = pcall(Horde.restore_records)
                if not ok then log.error("[horde] restoring records before a save failed: " .. tostring(err)) end
            end
        end, function(retval) return retval end)
    else
        log.error("[horde] RecordManager.saveSystemSaveData not found")
    end
end

-- Starting loadout. A game redirected to the station skips the prologue where the handgun is handed
-- out, so the mod adds and equips it: the standard handgun with a full magazine.
local WEAPON_HANDGUN = enum_value("EquipmentDefine.WeaponType", "WP0000")
local ITEM_HANDGUN_AMMO = enum_value("gamemastering.Item.ID", "sm70_100")
local HANDGUN_MAGAZINE = 12

function Horde.give_loadout()
    local inv = sdk.get_managed_singleton(ns("gamemastering.InventoryManager"))
    if not (inv and WEAPON_HANDGUN and ITEM_HANDGUN_AMMO) then
        log.error("[horde] cannot give the starting handgun")
        return false
    end
    inv:call("addAndEquipMainWeapon", WEAPON_HANDGUN, HANDGUN_MAGAZINE, ITEM_HANDGUN_AMMO)
    log.info("[horde] starting handgun given")
    return true
end

-- Points and buying.
-- Points come from kills. They are spent, by standing next to something and pressing the buy key,
-- on doors (a bought door unlocks) and blockages (a bought barricade goes away).
-- What can be bought is the table below: object names are the game's own.
local VK_BUY = 0x42 -- B
local POINTS_AT_START = 500
local POINTS_PER_KILL = 100
local BUY_RANGE = 2.5 -- metres

local BUYABLES = {
    { id = "stairs_west", label = "Clear the west staircase", price = 750, kind = "blockage", object = "sm48_700_barricade01A", side = -1 },
    { id = "stairs_east", label = "Clear the east staircase", price = 750, kind = "blockage", object = "sm48_701_barricade01A", side = 1 },
    { id = "door_003", label = "Open the door", price = 500, kind = "door", object = "Door_2_1_003_gimmick" },
    { id = "door_112w", label = "Open the door", price = 750, kind = "door", object = "Door_2_1_112w_gimmick" },
    { id = "door_114", label = "Open the door", price = 750, kind = "door", object = "Door_2_1_114_gimmick" },
    -- The front doors never open on this map (see "Stuck doors"), so buying them takes them out of
    -- the doorway. The yard outside is the late-game area, hence the price.
    { id = "front_door", label = "Open the front doors", price = 5000, kind = "stuck_door", object = "Door_2_1_030w_gimmick",
      barricade = "sm48_605_HallDoorBarricade01A", nav_blocker = "sm49_038_AIMapApplyer-11_gimmick" },
}

Horde.points = Horde.points or 0
Horde.bought = Horde.bought or {}

-- Start of a horde game: starting points, nothing bought, every buyable door closed.
function Horde.reset_economy()
    Horde.points = POINTS_AT_START
    Horde.bought = {}
    for _, buyable in ipairs(BUYABLES) do
        buyable.position = nil
        if buyable.kind == "stuck_door" then Horde.removed_doors[buyable.object] = nil end
        if buyable.kind == "door" then Horde.closed_doors[buyable.object] = true end
    end
    Horde.reset_door_cache()
end

function Horde.add_points(amount)
    Horde.points = math.max(0, Horde.points + amount)
end

local function buyable_position(buyable)
    local scene = current_scene()
    local go = scene and scene:call("findGameObject(System.String)", buyable.object)
    if not go then return nil end
    if buyable.kind == "door" or buyable.kind == "stuck_door" then
        local door = go:call("getComponent(System.Type)", sdk.typeof(ns("gimmick.action.GimmickDoorBase")))
        if door then return door:call("get_Center") end
    end
    return go:call("get_Transform"):call("get_Position")
end

-- Runs a few times a second: finds where each buyable is (objects load and unload with their room)
-- and keeps bought blockages cleared.
function Horde.update_buyables()
    for _, buyable in ipairs(BUYABLES) do
        buyable.position = buyable_position(buyable)
        if Horde.bought[buyable.id] and buyable.kind == "stuck_door" then
            Horde.removed_doors[buyable.object] = true
            if buyable.barricade then clear_door_barricade(buyable.barricade, buyable.nav_blocker) end
        elseif Horde.bought[buyable.id] and buyable.kind == "blockage" then
            clear_stair_barricade(buyable.object, buyable.side)
        end
    end
end

function Horde.buy(buyable)
    if Horde.bought[buyable.id] or Horde.points < buyable.price then return false end
    Horde.points = Horde.points - buyable.price
    Horde.bought[buyable.id] = true
    if buyable.kind == "door" then
        Horde.closed_doors[buyable.object] = nil
        Horde.reset_door_cache()
    elseif buyable.kind == "stuck_door" then
        Horde.removed_doors[buyable.object] = true -- remove_stuck_doors() takes it out within half a second
        if buyable.barricade then pcall(clear_door_barricade, buyable.barricade, buyable.nav_blocker) end
    else
        pcall(clear_stair_barricade, buyable.object, buyable.side)
    end
    log.info("[horde] bought " .. buyable.id .. " for " .. buyable.price .. ", points left " .. Horde.points)
    return true
end

local function nearest_buyable()
    local pm = sdk.get_managed_singleton(ns("PlayerManager"))
    if not pm or not pm:call("get_CurrentPlayer") then return nil end
    local pos = pm:call("get_CurrentPosition")
    local best, best_distance = nil, BUY_RANGE
    for _, buyable in ipairs(BUYABLES) do
        local at = buyable.position
        if at and not Horde.bought[buyable.id] and math.abs(at.y - pos.y) < 2 then
            local dx, dz = at.x - pos.x, at.z - pos.z
            local distance = math.sqrt(dx * dx + dz * dz)
            if distance < best_distance then best, best_distance = buyable, distance end
        end
    end
    return best
end

-- The game counts every kill through EnemyManager.addEnemyKillCount(num); each one pays out.
do
    local t = sdk.find_type_definition(ns("EnemyManager"))
    local m = t and t:get_method("addEnemyKillCount")
    if m then
        sdk.hook(m, function(args)
            if Horde.active and Horde.in_game then
                Horde.add_points(POINTS_PER_KILL * (sdk.to_int64(args[3]) & 0xFFFFFFFF))
            end
        end, function(retval) return retval end)
    else
        log.error("[horde] EnemyManager.addEnemyKillCount not found")
    end
end

-- The game only keeps the few rooms around the player loaded and active, and a zombie only moves
-- (and a window only exists) in an active room. So the mod widens the game's own circle:
--   * every station room within Horde.station_radius metres of the player, on the player's floor,
--     is kept active, so zombies come from rooms all around;
--   * every other station room is kept loaded on standby (in memory, not drawn), so walking into
--     it does not wait on a load.
-- An active room is also drawn, even behind walls, and that is what costs the frame rate (profiled:
-- with 30 rooms active the main thread waits 10-19 ms a frame on the renderer; game logic grows by
-- about 1.5 ms). So a room that is active only because the mod asked - one the game itself would
-- not have active right now - has its folder's drawing switched off. It still runs; it is drawn
-- again the moment the game wants it active. Measured with 30 rooms active: 28-47 FPS drawn,
-- 63-78 FPS with this, against 84 with the game's own 7 rooms.
-- Rooms named st4_1xx to st4_6xx are the station's three floors; the rest are left to the game.
if Horde.keep_station_loaded == nil then Horde.keep_station_loaded = true end
if Horde.hide_unseen_rooms == nil then Horde.hide_unseen_rooms = true end
Horde.station_radius = Horde.station_radius or 45
Horde.rooms_hidden = 0
do
    local TARGET_STANDBY, TARGET_ACTIVE = 2, 3 -- EnvironmentStandbyController.Target
    local REASON_NEXT, REASON_STANDBY = 3, 5   -- EnvironmentStandbyController.AreaLoadReason
    local station = {}
    local ids = sdk.find_type_definition(ns("gamemastering.Map.ID"))
    if ids then
        for _, field in pairs(ids:get_fields()) do
            if field:is_static() and field:get_name():match("^st4_[1-6]%d%d_") then station[field:get_data(nil)] = true end
        end
    end

    -- Where each room is, taken from the standing spots either side of every door.
    local spots, spots_at = {}, -100
    local near = {} -- room id -> true: keep active

    Horde.update_near_rooms = function()
        local pm = sdk.get_managed_singleton(ns("PlayerManager"))
        local scene = current_scene()
        if not (pm and scene) then return end
        local now = os.clock()
        if #spots == 0 or now - spots_at > 20 then
            spots, spots_at = {}, now
            local doors = scene:call("findComponents(System.Type)", sdk.typeof(ns("gimmick.action.GimmickDoorBase")))
            for _, door in ipairs(doors and doors:get_elements() or {}) do
                local info = door:get_field("_MapSpaceInfo")
                if info then
                    for _, side in ipairs({ "A", "B" }) do
                        local id, at = info:get_field("Scene" .. side), info:get_field("CheckPosition" .. side)
                        if id and id ~= 0 and station[id] then spots[#spots + 1] = { id = id, x = at.x, y = at.y, z = at.z } end
                    end
                end
            end
        end
        local player = pm:call("get_CurrentPosition")
        local radius = Horde.station_radius
        local found = {}
        for _, spot in ipairs(spots) do
            if math.abs(spot.y - player.y) < 3 and (spot.x - player.x) ^ 2 + (spot.z - player.z) ^ 2 < radius * radius then
                found[spot.id] = true
            end
        end
        near = found
    end

    local rooms = {} -- controller address -> room id, or false when not a station room
    local wanted_at = {} -- room id -> os.clock() when the game itself last asked for the room active
    local t = sdk.find_type_definition(ns("EnvironmentStandbyController"))
    local m = t and t:get_method("setTargetStatus")
    if m then
        sdk.hook(m, function(args)
            if not (Horde.keep_station_loaded and Horde.active and Horde.in_game and not Horde.leaving and not story_base()) then return end
            local address = sdk.to_int64(args[2])
            local id = rooms[address]
            if id == nil then
                local ok, value = pcall(function() return sdk.to_managed_object(args[2]):get_field("MapID") end)
                id = ok and station[value] and value or false
                rooms[address] = id
            end
            if not id then return end
            local target = sdk.to_int64(args[3]) & 0xFF
            if target >= TARGET_ACTIVE then wanted_at[id] = os.clock() end -- the game's own wish
            local want = near[id] and TARGET_ACTIVE or TARGET_STANDBY
            if target < want then
                args[3] = sdk.to_ptr(want)
                if (sdk.to_int64(args[4]) & 0xFF) == 0 then
                    args[4] = sdk.to_ptr(want == TARGET_ACTIVE and REASON_NEXT or REASON_STANDBY)
                end
            end
        end, function(retval) return retval end)
    else
        log.error("[horde] EnvironmentStandbyController.setTargetStatus not found")
    end

    -- Drawing of the rooms only the mod keeps active.
    local STEP_ACTIVE = 11 -- EnvironmentStandbyController.Step
    local entries, entries_at, next_check = {}, -100, 0 -- entries: controller address -> { controller, id, hidden }
    re.on_frame(function()
        local now = os.clock()
        if now < next_check then return end
        next_check = now + 0.15
        local on = Horde.keep_station_loaded and Horde.hide_unseen_rooms and Horde.active and Horde.in_game
            and not Horde.leaving and not story_base()
        if not on and Horde.rooms_hidden == 0 then return end
        local ok, err = pcall(function()
            if now - entries_at > 3 then
                entries_at = now
                local scene = current_scene()
                local found = scene and scene:call("findComponents(System.Type)", sdk.typeof(ns("EnvironmentStandbyController")))
                local fresh = {}
                for _, controller in ipairs(found and found:get_elements() or {}) do
                    local id = controller:get_field("MapID")
                    if station[id] then
                        local address = controller:get_address()
                        fresh[address] = entries[address] or { controller = controller, id = id, hidden = false }
                    end
                end
                entries = fresh
            end
            local count = 0
            for _, entry in pairs(entries) do
                local hide = on and near[entry.id] == true and now - (wanted_at[entry.id] or -100) > 0.5
                    and entry.controller:call("get_CurrentStep") == STEP_ACTIVE
                if hide ~= entry.hidden then
                    local folder = entry.controller:get_field("RefFolder")
                    if folder then
                        folder:call("set_DrawSelf", not hide)
                        entry.hidden = hide
                    end
                end
                if entry.hidden then count = count + 1 end
            end
            Horde.rooms_hidden = count
        end)
        if not ok and not Horde.room_draw_error then
            Horde.room_draw_error = tostring(err)
            log.error("[horde] room drawing: " .. Horde.room_draw_error)
        end
    end)
end

-- The shop.
-- Every typewriter in the station is a shop (saving is switched off in horde games, so they are
-- free). Standing at one shows the list; Up/Down choose, the buy key buys. The game is not paused.
-- A weapon row sells the weapon once, and after that sells ammunition for it.
-- Weapon and item numbers are the game's own (EquipmentDefine.WeaponType, gamemastering.Item.ID).
local VK_UP, VK_DOWN = 0x26, 0x28
local SHOP_RANGE = 2.5 -- metres
local ITEM_SPRAY, ITEM_HANDGUN, ITEM_SHELLS, ITEM_SMG, ITEM_MAG, ITEM_ACID = 1, 15, 16, 17, 18, 22
local POUCH_SLOTS = 2

local SHOP = {
    { label = "Heal to full health", price = 500, kind = "heal" },
    { label = "First aid spray", price = 750, kind = "item", item = ITEM_SPRAY, count = 1 },
    { label = "Handgun ammo x30", price = 150, kind = "item", item = ITEM_HANDGUN, count = 30 },
    { label = "W-870 shotgun", price = 1500, kind = "weapon", weapon = 11, item = ITEM_SHELLS, count = 12, ammo_label = "Shotgun shells x12", ammo_price = 400 },
    { label = "MQ 11 submachine gun", price = 2000, kind = "weapon", weapon = 21, item = ITEM_SMG, count = 100, ammo_label = "MQ 11 ammo x100", ammo_price = 500 },
    { label = "Lightning Hawk magnum", price = 2500, kind = "weapon", weapon = 31, item = ITEM_MAG, count = 14, ammo_label = "Magnum ammo x14", ammo_price = 700 },
    { label = "LE 5 submachine gun", price = 3000, kind = "weapon", weapon = 23, item = ITEM_SMG, count = 100, ammo_label = "LE 5 ammo x100", ammo_price = 500 },
    { label = "GM 79 grenade launcher", price = 4000, kind = "weapon", weapon = 42, item = ITEM_ACID, count = 6, ammo_label = "Acid rounds x6", ammo_price = 900 },
    { label = "Hip pouch (+2 item slots)", price = 1000, kind = "pouch" },
}

Horde.shop_spots = Horde.shop_spots or {}
local shop_choice = 1
local shop_note, shop_note_at = nil, -100

local function inventory()
    return sdk.get_managed_singleton(ns("gamemastering.InventoryManager"))
end

-- Calls visit(slot) for each used inventory slot.
local function each_slot(inv, visit)
    for i = 0, inv:call("get_InventoryItemSlotCurrentSize") - 1 do
        local slot = inv:call("getInventorySlot", i)
        if slot and not slot:call("get_IsBlank") then visit(slot) end
    end
end

local function weapon_slot(inv, weapon)
    local found
    each_slot(inv, function(slot) if slot:call("get_WeaponType") == weapon then found = slot end end)
    return found
end

local function item_total(inv, item)
    local total = 0
    each_slot(inv, function(slot) if slot:call("get_ItemID") == item then total = total + slot:call("get_Number") end end)
    return total
end

local function player_health()
    local pm = sdk.get_managed_singleton(ns("PlayerManager"))
    local player = pm and pm:call("get_CurrentPlayer")
    return player and player:call("getComponent(System.Type)", sdk.typeof(ns("HitPointController")))
end

-- What a row sells right now: a weapon row turns into its ammunition once the weapon is owned.
local function shop_offer(inv, row)
    if row.kind == "weapon" and weapon_slot(inv, row.weapon) then
        return row.ammo_label, row.ammo_price, "item"
    end
    return row.label, row.price, row.kind
end

-- Hands over what the row sells. Returns nil when done, or the reason it could not be.
local function shop_deliver(inv, row, kind)
    if kind == "heal" then
        local health = player_health()
        if not health then return "Not now" end
        local full = health:call("get_DefaultHitPoint")
        if health:call("get_CurrentHitPoint") >= full then return "Already at full health" end
        health:call("set_CurrentHitPoint", full)
    elseif kind == "item" then
        local before = item_total(inv, row.item)
        inv:call("addItemCount", row.item, row.count)
        if item_total(inv, row.item) <= before then return "No room for it" end
    elseif kind == "weapon" then
        if inv:call("getValidEmptySlotNo") < 0 then return "No room for it" end
        inv:call("addAndEquipMainWeapon", row.weapon, 1, row.item)
        local slot = weapon_slot(inv, row.weapon)
        if not slot then return "Not now" end
        local magazine = slot:call("get_MaxNumber")
        if magazine and magazine > 0 then slot:call("set_Number", magazine) end
        inv:call("addItemCount", row.item, row.count) -- spare ammunition, if there is room
    elseif kind == "pouch" then
        local size, max = inv:call("get_InventoryItemSlotCurrentSize"), inv:call("get_InventoryItemSlotMaxSize")
        if size >= max then return "No more pouches" end
        inv:call("set_InventoryItemSlotCurrentSize", math.min(max, size + POUCH_SLOTS))
    end
    return nil
end

function Horde.shop_buy(index)
    local inv, row = inventory(), SHOP[index]
    if not (inv and row) then return false end
    local label, price, kind = shop_offer(inv, row)
    local problem = Horde.points < price and "Not enough points" or shop_deliver(inv, row, kind)
    if problem then
        shop_note, shop_note_at = problem, os.clock()
        return false
    end
    Horde.points = Horde.points - price
    shop_note, shop_note_at = "Bought: " .. label, os.clock()
    log.info("[horde] shop: " .. label .. " for " .. price .. ", points left " .. Horde.points)
    return true
end

-- Runs a few times a second: the typewriters the game has loaded are where the shops are.
function Horde.update_shops()
    local scene = current_scene()
    local found = scene and scene:call("findComponents(System.Type)", sdk.typeof(ns("gimmick.action.GimmickTypeWriter")))
    local spots = {}
    for _, typewriter in ipairs(found and found:get_elements() or {}) do
        local at = typewriter:call("get_GameObject"):call("get_Transform"):call("get_Position")
        spots[#spots + 1] = { x = at.x, y = at.y, z = at.z }
    end
    Horde.shop_spots = spots
end

local function at_shop()
    local pm = sdk.get_managed_singleton(ns("PlayerManager"))
    if not pm or not pm:call("get_CurrentPlayer") then return false end
    local pos = pm:call("get_CurrentPosition")
    for _, spot in ipairs(Horde.shop_spots) do
        if math.abs(spot.y - pos.y) < 2 and (spot.x - pos.x) ^ 2 + (spot.z - pos.z) ^ 2 < SHOP_RANGE * SHOP_RANGE then return true end
    end
    return false
end

local up_was_down, down_was_down = false, false

-- Shows the shop while the player stands at one, and takes its keys. buy_pressed: the buy key went down this frame.
local function run_shop(buy_pressed)
    Horde.hud_shop = nil
    local inv = inventory()
    if not (inv and at_shop()) then return end
    local up, down = reframework:is_key_down(VK_UP), reframework:is_key_down(VK_DOWN)
    if up and not up_was_down then shop_choice = shop_choice > 1 and shop_choice - 1 or #SHOP end
    if down and not down_was_down then shop_choice = shop_choice < #SHOP and shop_choice + 1 or 1 end
    up_was_down, down_was_down = up, down
    if buy_pressed then Horde.shop_buy(shop_choice) end

    local rows = {}
    for index, row in ipairs(SHOP) do
        local label, price = shop_offer(inv, row)
        rows[index] = { label = label, price = price, affordable = Horde.points >= price, chosen = index == shop_choice }
    end
    Horde.hud_shop = { rows = rows, note = os.clock() - shop_note_at < 2.5 and shop_note or nil }
end

local buy_was_down = false

local function draw_hud()
    local buyable = nearest_buyable()
    local down = reframework:is_key_down(VK_BUY)
    run_shop(not buyable and down and not buy_was_down)
    if buyable then
        if Horde.points >= buyable.price then
            if Horde.hud_prompt then Horde.hud_prompt("B", buyable.label .. "   " .. buyable.price, nil, false) end
            if down and not buy_was_down then Horde.buy(buyable) end
        elseif Horde.hud_prompt then
            Horde.hud_prompt(nil, buyable.label .. "   " .. buyable.price .. "   (need " .. (buyable.price - Horde.points) .. " more)", nil, true)
        end
    end
    buy_was_down = down
end

local f6_was_down = false

-- MainFlowManager.MainState values during which the player is in the level.
local MAIN_IN_GAME_INITIALIZE, MAIN_IN_GAME, MAIN_GAME_OVER, MAIN_PAUSE = 5, 6, 7, 9

re.on_frame(function()
    local mf = main_flow()
    if not mf then return end

    -- The flow is still "in title" for a moment after the new game is set up, so only end the horde game
    -- once it has actually been in game and then come back to the title.
    --
    -- Leaving the level (the ending at the gates, quitting to the title, dying and continuing): the
    -- game resets itself, and that reset never finishes - the screen stays black - if the mod is
    -- still sending zombies or holding rooms loaded, or if it stands down before the reset has run.
    -- Tested order that works: stop the waves, destroy the mod's zombies, let go of the extra rooms,
    -- and keep everything else (doors, story freeze, trigger refusal) in place until the title is back.
    if Horde.active then
        local state = mf:call("get_MainStateValue")
        local in_level = state == MAIN_IN_GAME_INITIALIZE or state == MAIN_IN_GAME or state == MAIN_GAME_OVER or state == MAIN_PAUSE
        if mf:call("get_IsInGame") then
            if Horde.leaving and not Horde.ending and state == MAIN_IN_GAME then
                Horde.in_game = false -- back in the level after a continue: set the horde game up again
            end
            if not Horde.in_game then
                Horde.in_game = true
                Horde.ending = false
                Horde.leaving = false
                Horde.east_shutter_done = false
                if story_base() then
                    setup_station_scenario()
                    Horde.open_shutters()
                end
                Horde.give_loadout()
                Horde.reset_economy()
                if Horde.freeze_story then Horde.clear_objectives() end
            end
        elseif Horde.in_game and mf:call("get_IsInTitle") then
            Horde.active = false
            Horde.in_game = false
            Horde.ending = false
            Horde.leaving = false
            Horde.status = ""
        end
        if Horde.active and Horde.in_game and not Horde.leaving and (Horde.ending or not in_level) then
            Horde.leaving = true
            if Horde.stop_waves then pcall(Horde.stop_waves) end
            log.info("[horde] leaving the level (game state " .. tostring(state) .. "): waves stopped, rooms released")
        end
    end

    if Horde.active and Horde.in_game and not mf:call("get_IsInPause") then
        local ok, err = pcall(draw_hud)
        if not ok and not Horde.hud_error then Horde.hud_error = true; log.error("[horde] HUD: " .. tostring(err)) end
    end

    if Horde.guard and not Horde.active and not Horde.pending and at_title_menu() then
        pcall(Horde.restore_records) -- the horde game is over: the records are as they were before it
        Horde.guard = false
        log.info("[horde] records guard lifted; " .. tostring(Horde.guard_blocked) .. " record and achievement calls dropped so far")
    end

    -- horde_menu.lua, when present, owns F6 and the title screen prompt.
    if at_title_menu() and not Horde.pending and not Horde.menu then
        draw.text("F6: Horde Mode (" .. characters[Horde.character] .. ", " .. difficulties[Horde.difficulty] .. ", " .. bases[Horde.base] .. ")", 60, 60, 0xFFFFFFFF)
        local down = reframework:is_key_down(VK_F6)
        if down and not f6_was_down then Horde.start() end
        f6_was_down = down
    end
end)

re.on_draw_ui(function()
    if not imgui.tree_node("Horde mode") then return end
    local changed
    changed, Horde.character = imgui.combo("Character", Horde.character, characters)
    changed, Horde.base = imgui.combo("Map", Horde.base, bases)
    changed, Horde.difficulty = imgui.combo("Difficulty", Horde.difficulty, difficulties)
    if imgui.button("Start (from the title menu)") then Horde.start() end
    changed, Horde.station_only = imgui.checkbox("Station only: close doors outside the station building (basement, sewers)", Horde.station_only)
    if changed then Horde.reset_door_cache() end
    changed, Horde.remove_map_enemies = imgui.checkbox("Remove the map's own enemies", Horde.remove_map_enemies)
    changed, Horde.unlock_doors = imgui.checkbox("Unlock all doors in horde games", Horde.unlock_doors)
    changed, Horde.freeze_story = imgui.checkbox("Freeze the story (no objectives, cutscenes, prompts or scenario steps)", Horde.freeze_story)
    imgui.text("  blocked: " .. Horde.blocked.scenario .. " scenario steps, " .. Horde.blocked.events .. " events")
    changed, Horde.load_outside = imgui.checkbox("Story station: load the yard and street outside the front door", Horde.load_outside)
    imgui.text("Records and achievements guarded: " .. (Horde.guard and "yes" or "no") .. ", calls dropped: " .. tostring(Horde.guard_blocked))
    imgui.text("Points: " .. tostring(Horde.points))
    if imgui.button("+1000 points (testing)") then Horde.add_points(1000) end
    if imgui.button("Reset points and purchases") then Horde.reset_economy() end
    if imgui.button("Give starting handgun") then Horde.give_loadout() end
    if imgui.button("Open shutters now") then Horde.east_shutter_done = false; Horde.open_shutters() end
    if imgui.tree_node("Refused triggers") then
        local names = {}
        for name in pairs(Horde.refused_triggers) do names[#names + 1] = name end
        table.sort(names)
        for _, name in ipairs(names) do imgui.text(name) end
        imgui.tree_pop()
    end
    if Horde.status ~= "" then imgui.text(Horde.status) end
    imgui.text("Active: " .. (Horde.active and "yes" or "no"))
    imgui.tree_pop()
end)
