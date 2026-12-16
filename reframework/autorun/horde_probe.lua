-- horde_probe.lua: step 1 check. Read-only: shows what the mod will later drive.
-- Targets RE2 (2019) ray-tracing build (TDB 70) with REFramework's RE2 build.
-- Open the REFramework menu (Insert) -> Script Generated UI -> "Horde probe".

local function try(fn, ...)
    local ok, res = pcall(fn, ...)
    if ok then return res end
    return nil
end

local function singleton(name)
    return try(sdk.get_managed_singleton, sdk.game_namespace(name))
end

local function list_count(list)
    if not list then return nil end
    return try(list.call, list, "get_Count")
end

local function current_scene()
    local sm = sdk.get_native_singleton("via.SceneManager")
    if not sm then return nil end
    return try(sdk.call_native_func, sm, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene()")
end

local function find_components(type_name)
    local scene = current_scene()
    local t = sdk.typeof(type_name)
    if not scene or not t then return {} end
    local arr = try(scene.call, scene, "findComponents(System.Type)", t)
    if not arr then return {} end
    return try(arr.get_elements, arr) or {}
end

local function vec3(v)
    if not v then return "?" end
    return string.format("%.2f, %.2f, %.2f", v.x, v.y, v.z)
end

local function yn(v)
    if v == nil then return "?" end
    return v and "yes" or "no"
end

local windows = {}
local windows_scanned = false

re.on_draw_ui(function()
    if not imgui.tree_node("Horde probe") then return end

    imgui.text("TDB version: " .. tostring(sdk.get_tdb_version()) .. " (expected 70)")

    -- Player
    local pm = singleton("PlayerManager")
    local player = pm and try(pm.call, pm, "get_CurrentPlayer")
    imgui.text("PlayerManager: " .. yn(pm ~= nil) .. "   current player: " .. yn(player ~= nil))
    if pm and player then
        imgui.text("  position: " .. vec3(try(pm.call, pm, "get_CurrentPosition")))
        imgui.text("  HP: " .. tostring(try(pm.call, pm, "get_CurrentHP")))
        imgui.text("  PlayerList count: " .. tostring(list_count(try(pm.get_field, pm, "PlayerList"))))
    end

    -- Survivors (player + NPC casting)
    local sv = singleton("SurvivorManager")
    imgui.text("SurvivorManager: " .. yn(sv ~= nil))
    if sv then
        imgui.text("  loaded prefabs: " .. tostring(list_count(try(sv.call, sv, "get_PrefabInfoList"))))
    end

    -- Input units (the route to a second gamepad)
    local input = singleton("InputSystem")
    imgui.text("InputSystem: " .. yn(input ~= nil))
    if input then
        imgui.text("  input units: " .. tostring(list_count(try(input.call, input, "get_InputUnitList"))))
    end

    -- Enemies
    local em = singleton("EnemyManager")
    imgui.text("EnemyManager: " .. yn(em ~= nil))
    if em then
        imgui.text("  enemies: " .. tostring(list_count(try(em.call, em, "get_EnemyList")))
            .. "   active: " .. tostring(list_count(try(em.call, em, "get_ActiveEnemyList"))))
    end

    -- Windows
    if imgui.button("Scan windows in loaded scene") then
        windows = find_components(sdk.game_namespace("gimmick.action.GimmickWindow"))
        windows_scanned = true
    end
    if windows_scanned then
        imgui.text("GimmickWindow components: " .. tostring(#windows))
        for i, w in ipairs(windows) do
            local go = try(w.call, w, "get_GameObject")
            local name = go and try(go.call, go, "get_Name") or "?"
            imgui.text(string.format("  %d %s  barricade=%s  broken=%s  newBoards=%s  canBreakAndInvade=%s",
                i, tostring(name),
                tostring(try(w.call, w, "get_BarricadeState")),
                yn(try(w.call, w, "get_IsBrokenWindow")),
                yn(try(w.call, w, "get_HasNewBarricade")),
                yn(try(w.call, w, "get_CanBreakAndInvade"))))
        end
    end

    imgui.tree_pop()
end)
