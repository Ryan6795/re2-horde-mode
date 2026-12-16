-- horde_waves.lua: zombies come in waves through the station's breakable windows.
-- Targets RE2 (2019) ray-tracing build (TDB 70) with REFramework's RE2 build.
-- Loads after horde_mode.lua and uses its Horde table (points, game state).
--
-- How it works
--   * Zombies: the map's own enemy entries are kept as a pool, parked far below the map so they
--     never appear by themselves. To spawn a zombie the mod moves a free entry to a spot just
--     outside a window, gives it the game's own "window" role (walk up and knock) and asks the game
--     to create it.
--   * Breaking in: after a few seconds of knocking the mod tells the zombie its knocking is over,
--     and the game's own behaviour takes it from there: smash the glass, climb in, hunt the player.
--   * Boards: in the base game a boarded window holds forever. Here every second a zombie spends
--     at a boarded window wears the boards down; when they give, the mod takes them off.
--   * Repair: stand at a window and hold V to board it up again (and earn a few points).
--   * A zombie arriving at an already smashed, unboarded window would only stand there (the game
--     keeps it waiting until it is hurt). The mod answers that wait for it, and the game's own
--     "climb in" follows.
--   * A zombie is never lost: one whose window is unloaded (the player walked away), or that falls
--     far behind the player, is removed out of sight and goes back into the wave to come in again
--     at a window near the player.
--   * Window state: the game forgets a window's state when its room is unloaded and shows it
--     whole again on return, so the mod remembers which windows are smashed or boarded and puts
--     that back.
--   * A zombie killed just after climbing in keeps the window reserved for itself, and the next
--     zombie would wait outside for ever; the mod releases a window held by a dead zombie.
--   * Pool entries: the game records every dead enemy as "eliminated" and will not create it
--     again; the mod clears that record when it reuses an entry.
--   * Windows: most windows on the 4th Survivor station never finish their own set-up (the level
--     has no controller for them); the mod completes it so they behave like the working ones.

local function ns(name)
    return sdk.game_namespace(name)
end

Horde = Horde or {}
Horde.wave_pool = true -- tells horde_mode.lua to leave the map's enemy folder switched on
if Horde.waves_on == nil then Horde.waves_on = true end
Horde.max_alive = Horde.max_alive or 8 -- zombies alive at once (the game slows down badly past ~15)
Horde.wave = Horde.wave or 0
Horde.wave_left = Horde.wave_left or 0 -- zombies of this wave still to spawn

local KIND_ZOMBIE = 0
local STATUS_FREE = 0
local ROLE_WINDOW = 8                       -- em0000.RoleAction.RolePattern.WINDOW
local WINDOW_SET_KNOCK = 2                  -- RoleAction.WindowSet.KNOCK
local WINDOW_IN_BREAK_TO_IN = 0             -- RoleAction.WindowIn.BREAK_TO_IN
local WINDOW_SEALED_REACH = 0               -- RoleAction.WindowSealed.REACH
local BARRICADE_NONE, BARRICADE_NEW = 0, 2  -- GimmickWindow.BarricadeType
local DISP_NORMAL = 0                       -- GimmickWindow.DispType.BROKEN_OR_WAIT

local PARK_Y = -500          -- where unused enemy entries wait
local OUTSIDE_DISTANCE = 0.8 -- metres outside the window the first zombie is placed
local MAX_PER_WINDOW = 1     -- zombies outside one window at a time (several at once jam in the game's window role)
local HEALTH_FIRST_WAVE = 250 -- zombie health in wave 1: two or three handgun shots to the body
local HEALTH_PER_WAVE = 75    -- added each wave after that
local ENTER_TIMEOUT = 12     -- seconds: a zombie that has not got in by then is brought round again
local KNOCK_TIME = 1.5       -- seconds of knocking before an unboarded window is broken
local OPEN_WINDOW_TIME = 0.3 -- seconds a zombie waits at an already smashed, unboarded window
local WINDOW_SPEED = 1.8     -- animation speed of a zombie breaking and climbing through a window
local WINDOW_RANGE = 30      -- metres: zombies come to any window this close to the player on their floor
                             -- (from further away they do not notice the player and stand around)
local NEAR_DISTANCE = 8      -- metres: a zombie this close to the player is left to its own senses
local LOST_TIME = 20         -- seconds inside without moving or being near the player before a zombie is
                             -- brought round again through another window (it is shut in somewhere)
local WINDOW_REST = 60       -- seconds a window is then left out
local MARCH_GAP = 1          -- seconds between checks on a zombie walking to the player
local MARCH_WALK = 1         -- EnemyDefine.ForceMoveType.Walk
local MARCH_BY_SCRIPT = 1    -- EnemyDefine.ForceMoveFactor.Fsm
local STALL_TIME = 3         -- seconds standing still at a door before the zombie is put through it
local DOOR_REACH = 3         -- metres from a door's standing spot that counts as "at the door"
local DOOR_AGAIN = 20        -- seconds before the same zombie may be put through the same door again
local BOARD_HOLD = 8         -- seconds of knocking a set of boards withstands
local SPAWN_GAP = 0.8        -- seconds between spawns
local WAVE_PAUSE = 8         -- seconds between waves
local REPAIR_RANGE = 2.2     -- metres
local REPAIR_HOLD = 2        -- seconds the key must be held
local POINTS_PER_REPAIR = 20
local VK_REPAIR = 0x56       -- V

local function log_error_once(key, err)
    Horde.wave_errors = Horde.wave_errors or {}
    if not Horde.wave_errors[key] then
        Horde.wave_errors[key] = tostring(err)
        log.error("[horde waves] " .. key .. ": " .. tostring(err))
    end
end

local function current_scene()
    local manager = sdk.get_native_singleton("via.SceneManager")
    return manager and sdk.call_native_func(manager, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene()")
end

local function player_position()
    local pm = sdk.get_managed_singleton(ns("PlayerManager"))
    if not pm or not pm:call("get_CurrentPlayer") then return nil end
    return pm:call("get_CurrentPosition")
end

---------------------------------------------------------------------------------------------------
-- The enemy pool

local parked = {}        -- context object address -> true
local last_pool_count = -1

local function enemy_list()
    local em = sdk.get_managed_singleton(ns("EnemyManager"))
    return em and em:call("get_EnemyList")
end

-- Moves every enemy entry the mod has not seen yet far below the map, so the game never brings it
-- to life on its own. Entries the mod uses later are moved by the spawner and not touched again.
local function park_pool(force)
    local list = enemy_list()
    if not list then return end
    local count = list:call("get_Count")
    if count == 0 then parked = {} end
    if count == last_pool_count and not force then return end
    last_pool_count = count
    for i = 0, count - 1 do
        local go = list:call("get_Item", i):call("get_ContextGameObject")
        if go and not parked[go:get_address()] then
            parked[go:get_address()] = true
            local transform = go:call("get_Transform")
            local pos = transform:call("get_Position")
            transform:call("set_Position", Vector3f.new(pos.x, PARK_Y, pos.z))
        end
    end
end

local zombies = {}   -- records: { info, context, window = name, phase = "spawning" | "knock" | "entering" | "inside", since }

-- An entry stays "free" by the game's own account for a moment after it has been asked to create
-- its zombie, so the entries the mod is using are skipped by their own list.
local function in_use(context)
    for _, record in ipairs(zombies) do
        if record.context == context then return true end
    end
    return false
end

local function free_zombie_entry()
    local list = enemy_list()
    if not list then return nil end
    for i = 0, list:call("get_Count") - 1 do
        local info = list:call("get_Item", i)
        local go = info:call("get_ContextGameObject")
        if info:call("get_KindID") == KIND_ZOMBIE and not info:call("get_GameObject") and go
            and not in_use(go:get_address()) then
            local context = info:call("get_Context")
            if context and context:call("get_Status") == STATUS_FREE and not context:call("get_RequestedSpawn") then
                return info
            end
        end
    end
    return nil
end

---------------------------------------------------------------------------------------------------
-- Windows

local windows = {}       -- object name -> { window, position, inward } for every usable loaded window
local window_state = {}  -- object name -> { wear = seconds of knocking on the current boards, zombie = record or nil }
local start_asked = {}   -- window address -> os.clock() of the last set-up request

local function state_of(name)
    local state = window_state[name]
    if not state then
        state = { wear = 0 }
        window_state[name] = state
    end
    return state
end

local function is_boarded(window)
    return window:call("get_BarricadeState") == BARRICADE_NEW
end

local function set_boards(window, on)
    window:call("set_BarricadeState", on and BARRICADE_NEW or BARRICADE_NONE)
    window:call("set_HasNewBarricade", on)
    window:call("setupDisp", DISP_NORMAL)
end

local function scan_windows()
    windows = {}
    local scene = current_scene()
    if not scene then return end
    local found = scene:call("findComponents(System.Type)", sdk.typeof(ns("gimmick.action.GimmickWindow")))
    local now = os.clock()
    for _, window in ipairs(found:get_elements()) do
        local go = window:call("get_GameObject")
        local name = go:call("get_Name")
        if name:find("ZombieWindow") then
            if window:call("get_IsInitialize") then
                local transform = go:call("get_Transform")
                windows[name] = { window = window, position = transform:call("get_Position"), inward = transform:call("get_AxisZ") }
                local state = state_of(name)
                local address = window:get_address()
                if state.loaded ~= address then
                    -- Newly loaded (or loaded again): put back what the mod remembers of it.
                    state.loaded = address
                    if state.broken ~= nil then
                        window:call("set_IsBrokenWindow", state.broken)
                        set_boards(window, state.boarded)
                    end
                else
                    state.broken, state.boarded = window:call("get_IsBrokenWindow"), is_boarded(window)
                end
                -- A zombie that is dead, or already through and inside, must not keep the window reserved
                -- (one left crawling under the window holds it for as long as it lies there).
                if window:call("get_IsOccupied") then
                    local holder = window:call("get_OccupiedObject")
                    local hp = holder and holder:call("getComponent(System.Type)", sdk.typeof(ns("HitPointController")))
                    local through = false
                    if holder then
                        local spot, pos = windows[name], holder:call("get_Transform"):call("get_Position")
                        through = (pos.x - spot.position.x) * spot.inward.x + (pos.z - spot.position.z) * spot.inward.z > 0.6
                    end
                    if not holder or through or (hp and hp:call("get_IsDead")) then
                        window:call("occupyEnd", window:get_field("_OccupyInfo"))
                        log.info("[horde waves] released " .. name .. " from a zombie that is " .. (through and "inside" or "dead"))
                    end
                end
            elseif not window:get_field("_GimmickControl") and window:call("isMapActive") then
                -- No controller on this level: complete the set-up the controller would have started.
                local address = window:get_address()
                if now - (start_asked[address] or -100) > 5 then
                    start_asked[address] = now
                    window:set_field("_IsPairComplete", true)
                    window:call("requestStartGimmick")
                    log.info("[horde waves] set up window " .. name)
                end
            end
        end
    end
    for name, state in pairs(window_state) do
        if not windows[name] then state.loaded = nil end -- unloaded: restore its state when it returns
    end
end

---------------------------------------------------------------------------------------------------
-- Zombies

local released = {}  -- zombie object address -> true: its knocking is over

-- The game asks this to learn whether a zombie's role (here: knocking) has ended.
do
    local t = sdk.find_type_definition(ns("enemy.em0000.Em0000ParamBase"))
    local m = t and t:get_method("isRoleActionEnd")
    if m then
        local answers = {}
        sdk.hook(m, function(args)
            local yes = false
            if next(released) then
                local ok, go = pcall(function() return sdk.to_managed_object(args[2]):call("get_GameObject") end)
                yes = ok and go ~= nil and released[go:get_address()] == true
            end
            answers[#answers + 1] = yes
        end, function(retval)
            if table.remove(answers) then return sdk.to_ptr(1) end
            return retval
        end)
    else
        log.error("[horde waves] Em0000ParamBase.isRoleActionEnd not found")
    end
end

-- A zombie waiting at a smashed window leaves that wait when this condition says yes. The mod says
-- yes for a zombie it has released, which sends it into the game's own climb-in.
do
    local t = sdk.find_type_definition(ns("enemy.em0000.fsmv2.condition.Em0000MFsmCondition_CheckSealedWindowAction"))
    local m = t and t:get_method("doEvaluate")
    if m then
        local answers = {}
        sdk.hook(m, function(args)
            local yes = false
            if next(released) then
                local ok, go = pcall(function() return sdk.to_managed_object(args[3]):call("get_OwnerGameObject") end)
                yes = ok and go ~= nil and released[go:get_address()] == true
            end
            answers[#answers + 1] = yes
        end, function(retval)
            if table.remove(answers) then return sdk.to_ptr(1) end
            return retval
        end)
    else
        log.error("[horde waves] CheckSealedWindowAction.doEvaluate not found")
    end
end

-- How many zombies are outside a window (on their way, knocking or climbing in).
local function waiting_at(name, only_phase)
    local count = 0
    for _, record in ipairs(zombies) do
        if record.window == name and record.phase ~= "inside" and (not only_phase or record.phase == only_phase) then
            count = count + 1
        end
    end
    return count
end

local function spawn_at_window(name, spot)
    local info = free_zombie_entry()
    if not info then return false end
    local context = info:call("get_Context")
    -- Forget that this entry's last zombie died, or the game refuses to create it again.
    local em = sdk.get_managed_singleton(ns("EnemyManager"))
    local records = em and em:get_field("StoreDataStorage")
    if records then records:call("Clear") end
    context:call("set_IsEliminated", false)
    local param = context:get_field("ContextParam")
    param:call("set_RolePatternType", ROLE_WINDOW)
    param:set_field("RolePattern", ROLE_WINDOW)
    param:call("set_WindowSetAction", WINDOW_SET_KNOCK)
    param:call("set_WindowInAction", WINDOW_IN_BREAK_TO_IN)
    param:call("set_WindowSealedAction", WINDOW_SEALED_REACH)

    local inward, at = spot.inward, spot.position
    local yaw = math.atan(inward.x, inward.z)
    local transform = info:call("get_ContextGameObject"):call("get_Transform")
    -- The first zombie stands at the window; others line up behind it, a little to either side.
    local queued = waiting_at(name)
    local back = OUTSIDE_DISTANCE + 0.8 * queued
    local side = queued == 0 and 0 or (queued % 2 == 1 and 0.6 or -0.6)
    transform:call("set_Position", Vector3f.new(at.x - inward.x * back + inward.z * side, at.y, at.z - inward.z * back - inward.x * side))
    transform:call("set_Rotation", Quaternion.new(math.cos(yaw / 2), 0, math.sin(yaw / 2), 0))
    context:call("setStayStandbyArea", true)
    context:call("setStayActiveArea", true)
    context:call("setSpawnStandby", true)
    context:call("requestEnemyCreate")

    local record = { info = info, context = info:call("get_ContextGameObject"):get_address(), window = name,
                     phase = "spawning", since = os.clock() }
    log.info("[horde waves] zombie sent to " .. name)
    zombies[#zombies + 1] = record
    return true
end

-- requeue: the zombie was not killed, so it goes back into the wave and comes in again.
local function drop(record, index, destroy, why, requeue)
    log.info("[horde waves] zombie at " .. record.window .. " (" .. record.phase .. "): " .. why)
    if requeue then Horde.wave_left = Horde.wave_left + 1 end
    local state = window_state[record.window]
    if record.address then released[record.address] = nil end
    if destroy then
        pcall(function() record.info:call("get_Context"):call("requestEnemyDestroy") end)
    end
    table.remove(zombies, index)
end

-- Walking to the player.
-- A zombie only notices the player from a room or so away, so one that climbs in further off is
-- given the game's own "walk to this object" order (EnemyMoveController.requestForceMove), which
-- ends by itself when the zombie notices the player. The zombie then finds its way through the
-- station along the game's navigation.
-- Doors: on this map zombies cannot open most doors. One that has stood still at a door for a few
-- seconds is put on the other side of it. Doors the mod keeps closed (not bought yet, or leading out
-- of the station) are never passed, so buying a door also lets the zombies through it.
local REQUEST_FORCE_MOVE = "requestForceMove(via.GameObject, app.ropeway.EnemyDefine.ForceMoveType, "
    .. "app.ropeway.EnemyDefine.ForceMoveFactor, System.Boolean, System.Boolean, System.Boolean, System.Single, System.Boolean)"
local door_spots, door_spots_at = {}, -100

local function update_door_spots(now)
    if now - door_spots_at < 5 then return end
    door_spots, door_spots_at = {}, now
    local scene = current_scene()
    local found = scene and scene:call("findComponents(System.Type)", sdk.typeof(ns("gimmick.action.GimmickDoorBase")))
    for _, door in ipairs(found and found:get_elements() or {}) do
        local info = door:get_field("_MapSpaceInfo")
        if info and not (Horde.door_is_closed and Horde.door_is_closed(door)) then
            local a, b = info:get_field("CheckPositionA"), info:get_field("CheckPositionB")
            door_spots[#door_spots + 1] = {
                name = door:call("get_GameObject"):call("get_Name"),
                a = { x = a.x, y = a.y, z = a.z }, b = { x = b.x, y = b.y, z = b.z },
            }
        end
    end
end

local function march(go, target)
    local mover = go:call("getComponent(System.Type)", sdk.typeof(ns("EnemyMoveController")))
    if mover then mover:call(REQUEST_FORCE_MOVE, target, MARCH_WALK, MARCH_BY_SCRIPT, false, true, false, 0.0, true) end
end

-- Puts a zombie standing at a door on the other side of it. Returns true when it did.
local function pass_door(record, go, pos, player, now)
    for _, door in ipairs(door_spots) do
        local da = (door.a.x - pos.x) ^ 2 + (door.a.z - pos.z) ^ 2
        local db = (door.b.x - pos.x) ^ 2 + (door.b.z - pos.z) ^ 2
        local from, to = door.a, door.b
        if db < da then from, to, da = door.b, door.a, db end
        if da < DOOR_REACH ^ 2 and math.abs(from.y - pos.y) < 1.5
            and not (record.last_door == door.name and now - record.last_door_at < DOOR_AGAIN)
            and (to.x - player.x) ^ 2 + (to.z - player.z) ^ 2 > 3 ^ 2 then
            go:call("get_Transform"):call("set_Position", Vector3f.new(to.x, to.y, to.z))
            local body = go:call("getComponent(System.Type)", sdk.typeof("via.physics.CharacterController"))
            if body then body:call("warp") end
            record.last_door, record.last_door_at = door.name, now
            Horde.doors_passed = (Horde.doors_passed or 0) + 1
            log.info("[horde waves] zombie put through " .. door.name)
            return true
        end
    end
    return false
end

local function player_object()
    local pm = sdk.get_managed_singleton(ns("PlayerManager"))
    return pm and pm:call("get_CurrentPlayer")
end

local function update_zombies(now, dt)
    update_door_spots(now)
    for index = #zombies, 1, -1 do
        local record = zombies[index]
        local go = record.info:call("get_GameObject")
        local spot = windows[record.window]
        local state = state_of(record.window)

        if record.phase == "spawning" then
            if go then
                record.phase, record.since, record.address = "knock", now, go:get_address()
                local hp = go:call("getComponent(System.Type)", sdk.typeof(ns("HitPointController")))
                if hp then
                    local health = HEALTH_FIRST_WAVE + HEALTH_PER_WAVE * math.max(0, Horde.wave - 1)
                    hp:call("set_DefaultHitPoint", health)
                    hp:call("set_CurrentHitPoint", health)
                end
            elseif now - record.since > 15 then
                drop(record, index, true, "never appeared", true)
            end
        elseif not go then
            drop(record, index, false, "unloaded by the game", true)
        else
            local hp = go:call("getComponent(System.Type)", sdk.typeof(ns("HitPointController")))
            if record.phase == "knock" or record.phase == "entering" then
                local motion = go:call("getComponent(System.Type)", sdk.typeof("via.motion.Motion"))
                if motion then motion:call("set_PlaySpeed", WINDOW_SPEED) end
            end
            if hp and hp:call("get_IsDead") then
                drop(record, index, false, "killed")
            elseif record.phase == "knock" then
                if not spot then
                    drop(record, index, true, "its window was unloaded", true) -- the player went far away
                elseif is_boarded(spot.window) then
                    state.wear = state.wear + dt
                    if state.wear >= BOARD_HOLD then
                        set_boards(spot.window, false)
                        state.wear = 0
                        record.since = now
                        log.info("[horde waves] boards torn off " .. record.window)
                    end
                elseif now - record.since >= (spot.window:call("get_IsBrokenWindow") and OPEN_WINDOW_TIME or KNOCK_TIME) then
                    released[record.address] = true
                    record.phase, record.since = "entering", now
                    log.info("[horde waves] zombie breaking in at " .. record.window)
                end
            elseif record.phase == "entering" then
                local inside = false
                if spot and spot.window:call("get_IsBrokenWindow") then
                    local pos = go:call("get_Transform"):call("get_Position")
                    local along = (pos.x - spot.position.x) * spot.inward.x + (pos.z - spot.position.z) * spot.inward.z
                    inside = along > 0.5
                end
                if inside then
                    record.phase, record.since = "inside", now
                    local motion = go:call("getComponent(System.Type)", sdk.typeof("via.motion.Motion"))
                    if motion then motion:call("set_PlaySpeed", 1.0) end
                    log.info("[horde waves] zombie got in at " .. record.window)
                elseif not spot or now - record.since > ENTER_TIMEOUT then
                    drop(record, index, true, "did not get in", true)
                end
            elseif record.phase == "inside" then
                local player = player_position()
                local pos = go:call("get_Transform"):call("get_Position")
                local near = player and (pos.x - player.x) ^ 2 + (pos.z - player.z) ^ 2 < NEAR_DISTANCE ^ 2
                    and math.abs(pos.y - player.y) < 3
                -- record.since: the last time the zombie was near the player or got somewhere.
                if not record.at or (pos.x - record.at.x) ^ 2 + (pos.z - record.at.z) ^ 2 > 0.25 then
                    record.at, record.moved_at, record.since = { x = pos.x, z = pos.z }, now, now
                end
                if near then
                    record.reached = true
                    record.since = now
                elseif now - record.since > LOST_TIME then
                    if not record.reached then state.rest_until = now + WINDOW_REST end
                    drop(record, index, true, "could not reach the player", true)
                elseif player and now >= (record.next_march or 0) then
                    record.next_march = now + MARCH_GAP
                    local controller = go:call("getComponent(System.Type)", sdk.typeof(ns("EnemyController")))
                    local mover = go:call("getComponent(System.Type)", sdk.typeof(ns("EnemyMoveController")))
                    local target = player_object()
                    local passed = now - record.moved_at > STALL_TIME and pass_door(record, go, pos, player, now)
                    if passed then record.at, record.moved_at, record.since = nil, now, now end
                    if controller and mover and target
                        and (passed or (controller:call("get_TargetFindState") == 0 and not mover:call("get_ForceMove"))) then
                        march(go, target)
                        Horde.march_orders = (Horde.march_orders or 0) + 1
                    end
                end
            end
        end
    end
end

local function free_windows()
    local names = {}
    local player = player_position()
    if not player then return names end
    for name, spot in pairs(windows) do
        local dx, dz = spot.position.x - player.x, spot.position.z - player.z
        if waiting_at(name) < MAX_PER_WINDOW and dx * dx + dz * dz < WINDOW_RANGE * WINDOW_RANGE
            and math.abs(spot.position.y - player.y) < 3
            and os.clock() >= (state_of(name).rest_until or 0) then
            names[#names + 1] = name
        end
    end
    return names
end

local next_spawn, pause_until = 0, nil

-- The 4th Survivor music. The game starts it from two flags ("Hunk's intro started / ended"),
-- which the horde game never sets because it skips that intro. Setting them puts the sound states
-- where the real mode has them; one state group then turns the track on (wave) and off (break).
local MUSIC_GROUP, MUSIC_ON, MUSIC_OFF = 3999299756, 513261136, 2612921938
local music_on, next_music = false, 0

local function update_music(now)
    if now < next_music then return end
    next_music = now + 1
    if music_on then
        local data = sdk.get_managed_singleton(ns("gamemastering.GlobalUserDataManager"))
        if data and not data:call("isOnBoolFlag(System.String)", "CF930_End") then
            data:call("setBoolFlag(System.String, System.Boolean)", "CF930_Start", true)
            data:call("setBoolFlag(System.String, System.Boolean)", "CF930_End", true)
        end
    end
    local manager = sdk.get_native_singleton("via.wwise.WwiseManager")
    if manager then
        sdk.call_native_func(manager, sdk.find_type_definition("via.wwise.WwiseManager"),
            "setStateWithSave(System.UInt32, System.UInt32)", MUSIC_GROUP, music_on and MUSIC_ON or MUSIC_OFF)
    end
end

local function update_waves(now)
    music_on = Horde.wave > 0 and not pause_until
    pcall(update_music, now)
    if Horde.wave_left > 0 then
        if #zombies < Horde.max_alive and now >= next_spawn then
            local names = free_windows()
            if #names > 0 then
                local name = names[math.random(#names)]
                local spot = windows[name]
                if spawn_at_window(name, spot) then
                    Horde.wave_left = Horde.wave_left - 1
                    next_spawn = now + SPAWN_GAP
                end
            end
        end
    elseif #zombies == 0 then
        if not pause_until then
            pause_until = now + WAVE_PAUSE
        elseif now >= pause_until then
            pause_until = nil
            Horde.wave = Horde.wave + 1
            Horde.wave_left = 4 + 2 * Horde.wave
            log.info("[horde waves] wave " .. Horde.wave .. ": " .. Horde.wave_left .. " zombies")
        end
    end
end

function Horde.reset_waves()
    for index = #zombies, 1, -1 do drop(zombies[index], index, true, "reset") end
    released, window_state, start_asked = {}, {}, {}
    Horde.wave, Horde.wave_left = 0, 0
    next_spawn, pause_until = 0, nil
    last_pool_count = -1
end

-- Called by horde_mode.lua when the player leaves the level: every zombie the mod sent is destroyed
-- and nothing more is sent (the update above stops while Horde.leaving is set).
function Horde.stop_waves()
    Horde.reset_waves()
end

function Horde.zombies_alive()
    return #zombies
end

---------------------------------------------------------------------------------------------------
-- Repair

local repair_held = 0

local function repairable_window()
    local pos = player_position()
    if not pos then return nil end
    local best, best_distance = nil, REPAIR_RANGE
    for name, spot in pairs(windows) do
        local dx, dy, dz = spot.position.x - pos.x, spot.position.y - pos.y, spot.position.z - pos.z
        local distance = math.sqrt(dx * dx + dz * dz)
        if math.abs(dy) < 1.5 and distance < best_distance then
            best, best_distance = name, distance
        end
    end
    if not best then return nil end
    if is_boarded(windows[best].window) or waiting_at(best, "entering") > 0 then return nil end
    return best
end

local WEAPON_LE5 = 23      -- EquipmentDefine.WeaponType.WP2200
local ITEM_SMG_AMMO = 17   -- Item.ID.sm70_102

function Horde.give_test_gun()
    local im = sdk.get_managed_singleton(ns("gamemastering.InventoryManager"))
    if not im then return false end
    Horde.infinite_ammo = true
    return im:call("addAndEquipMainWeapon", WEAPON_LE5, 32, ITEM_SMG_AMMO) ~= nil
end

local function top_up_ammo()
    local im = sdk.get_managed_singleton(ns("gamemastering.InventoryManager"))
    if not im then return end
    for i = 0, im:call("get_InventoryItemSlotCurrentSize") - 1 do
        if im:call("isEquipSlot", i) then
            local slot = im:call("getInventorySlot", i)
            local max = slot:call("get_MaxNumber")
            if max and max > 0 and slot:call("get_Number") < max then slot:call("set_Number", max) end
        end
    end
end

---------------------------------------------------------------------------------------------------
-- Frame hooks

local was_in_game = false
local last_tick, tick_count = os.clock(), 0

re.on_pre_application_entry("UpdateBehavior", function()
    local playing = Horde.active and Horde.in_game and Horde.base == 1 and not Horde.leaving
    if playing and not was_in_game then Horde.reset_waves() end
    was_in_game = playing
    if not playing then return end

    tick_count = tick_count + 1
    local ok, err = pcall(park_pool, tick_count % 30 == 0)
    if not ok then log_error_once("pool", err) end
    if tick_count % 15 ~= 0 then return end
    if Horde.infinite_ammo then pcall(top_up_ammo) end

    local now = os.clock()
    local dt = math.min(1, now - last_tick)
    last_tick = now
    ok, err = pcall(function()
        scan_windows()
        update_zombies(now, dt)
        if Horde.waves_on and not Horde.ending then update_waves(now) end
    end)
    if not ok then log_error_once("update", err) end
end)

local last_frame = os.clock()

re.on_frame(function()
    local now = os.clock()
    local dt = math.min(0.1, now - last_frame)
    last_frame = now
    if not (Horde.active and Horde.in_game and Horde.base == 1) or Horde.leaving then return end
    local ok, err = pcall(function()
        -- For the display (horde_hud.lua).
        Horde.zombies_left = Horde.wave_left + #zombies
        Horde.next_wave_in = pause_until and (pause_until - now) or nil
        local name = repairable_window()
        if not name then
            repair_held = 0
            return
        end
        if reframework:is_key_down(VK_REPAIR) then
            repair_held = repair_held + dt
            if repair_held >= REPAIR_HOLD then
                repair_held = 0
                set_boards(windows[name].window, true)
                state_of(name).wear = 0
                if Horde.add_points then Horde.add_points(POINTS_PER_REPAIR) end
                log.info("[horde waves] boarded up " .. name)
                return
            end
        else
            repair_held = 0
        end
        if Horde.hud_prompt then Horde.hud_prompt("V", "Hold to board up the window", repair_held / REPAIR_HOLD) end
    end)
    if not ok then log_error_once("frame", err) end
end)

-- Testing aid: the equipped gun never runs dry.
do
    local function always_when_on(type_name, method_name)
        local t = sdk.find_type_definition(ns(type_name))
        local m = t and t:get_method(method_name)
        if not m then return end
        sdk.hook(m, function(args) end, function(retval)
            if Horde.infinite_ammo and Horde.active then return sdk.to_ptr(1) end
            return retval
        end)
    end
    always_when_on("EquipmentManager", "isInfinityMainWeapon")
    always_when_on("gamemastering.InventoryManager", "isMainWeaponBulletInfinity")
end

re.on_draw_ui(function()
    if not imgui.tree_node("Horde waves") then return end
    local changed
    changed, Horde.infinite_ammo = imgui.checkbox("Infinite ammo (testing)", Horde.infinite_ammo == true)
    if imgui.button("Give the LE 5 with infinite ammo (testing)") then Horde.give_test_gun() end
    changed, Horde.waves_on = imgui.checkbox("Send waves of zombies through the windows", Horde.waves_on)
    changed, Horde.keep_station_loaded = imgui.checkbox("Keep more of the police station loaded around the player", Horde.keep_station_loaded)
    changed, Horde.hide_unseen_rooms = imgui.checkbox("Do not draw rooms kept active only for the zombies (frame rate)", Horde.hide_unseen_rooms)
    imgui.text("  rooms running but not drawn: " .. tostring(Horde.rooms_hidden or 0))
    changed, Horde.station_radius = imgui.slider_int("Active rooms radius (m) - costs frame rate", Horde.station_radius or 45, 10, 90)
    changed, Horde.max_alive = imgui.slider_int("Zombies alive at once", Horde.max_alive, 1, 20)
    imgui.text("Wave " .. Horde.wave .. "   still to spawn: " .. Horde.wave_left .. "   alive: " .. #zombies)
    local loaded = 0
    for _ in pairs(windows) do loaded = loaded + 1 end
    imgui.text("Usable windows near the player: " .. loaded)
    if imgui.button("Start the next wave now") then
        Horde.wave = Horde.wave + 1
        Horde.wave_left = Horde.wave_left + 4 + 2 * Horde.wave
    end
    if imgui.button("Remove all zombies and restart from wave 1") then Horde.reset_waves() end
    if Horde.wave_errors then
        for key, err in pairs(Horde.wave_errors) do imgui.text("error in " .. key .. ": " .. err) end
    end
    imgui.tree_pop()
end)
