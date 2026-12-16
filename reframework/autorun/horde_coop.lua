-- horde_coop.lua: online co-op for the horde mod, step 1: players see each other move.
-- Targets RE2 (2019) ray-tracing build (TDB 70) with REFramework's RE2 build.
-- Needs the horde_net plugin (reframework/plugins/horde_net.dll) and a relay (server/cmd/relay).
--
-- How it works
--   Each player's own game runs their real character. Several times a second it sends that
--   character's pose (position, facing and every joint's rotation) to the relay, which passes it to
--   the other players. On their screens the player is a puppet: the game's own "actor" version of
--   Leon or Claire (the bodies it uses in cutscenes), which the mod poses joint by joint.
--   A puppet has no health, collision or weapons yet; enemies do not see it.
--
-- Limits for now:
--   * One puppet per character (one Leon and one Claire), so at most two other players can be shown,
--     and they must be playing different characters from each other.
--   * Poses are sent 30 times a second and blended in between, so a puppet is shown about one
--     update (1/30 s) behind what was received.

local function ns(name)
    return sdk.game_namespace(name)
end

Coop = Coop or {}
Coop.host = Coop.host or "127.0.0.1"
Coop.port = Coop.port or 27915
Coop.room = Coop.room or "test"
Coop.my_id = nil
Coop.players = {}      -- id -> { pose = latest decoded pose or nil }
Coop.said_hello = false
Coop.message = ""
Coop.sent, Coop.received = 0, 0
Coop.send_interval = 1 / 30 -- seconds between pose sends

local ROLE_ACTOR = 3
local SURVIVOR_LEON, SURVIVOR_CLAIRE = 0, 1
local CHARACTER_OF_OBJECT = { pl0000 = SURVIVOR_LEON, pl1000 = SURVIVOR_CLAIRE }
local ROOT_JOINTS = 3  -- root, Null_Offset, COG: these also carry a position (the body's bob and lean)
local HIDDEN_Y = -1000 -- where a puppet waits when its player is gone

local function log_error_once(key, err)
    Coop.errors = Coop.errors or {}
    if not Coop.errors[key] then
        Coop.errors[key] = tostring(err)
        log.error("[horde coop] " .. key .. ": " .. tostring(err))
    end
end

---------------------------------------------------------------------------------------------------
-- The local player's pose

local function local_player()
    local pm = sdk.get_managed_singleton(ns("PlayerManager"))
    return pm and pm:call("get_CurrentPlayer")
end

local my_joints = { owner = nil, list = {}, hashes = {} }

local function refresh_my_joints(player)
    if my_joints.owner == player then return end
    my_joints.owner = player
    my_joints.list, my_joints.hashes = {}, {}
    for i, joint in ipairs(player:call("get_Transform"):call("get_Joints"):get_elements()) do
        my_joints.list[i] = joint
        my_joints.hashes[i] = joint:call("get_NameHash")
    end
end

local function q16(value) -- a quaternion component, -1..1, as a 16-bit integer
    return math.floor(math.max(-1, math.min(1, value)) * 32767 + 0.5)
end

-- Pose packet: "P", character u8, position 3xf32, facing 4xf32 (x y z w), joint count u8,
-- then ROOT_JOINTS local positions (3xf32 each), then per joint: name hash u32, rotation 4xi16.
local function encode_pose(player)
    refresh_my_joints(player)
    local transform = player:call("get_Transform")
    local pos, rot = transform:call("get_Position"), transform:call("get_Rotation")
    local character = CHARACTER_OF_OBJECT[player:call("get_Name")] or SURVIVOR_LEON
    local count = math.min(#my_joints.list, 255)
    local parts = { string.pack("<c1BfffffffB", "P", character, pos.x, pos.y, pos.z, rot.x, rot.y, rot.z, rot.w, count) }
    for i = 1, ROOT_JOINTS do
        local p = my_joints.list[i]:call("get_LocalPosition")
        parts[#parts + 1] = string.pack("<fff", p.x, p.y, p.z)
    end
    for i = 1, count do
        local r = my_joints.list[i]:call("get_LocalRotation")
        parts[#parts + 1] = string.pack("<I4hhhh", my_joints.hashes[i], q16(r.x), q16(r.y), q16(r.z), q16(r.w))
    end
    return table.concat(parts)
end

local function decode_pose(data)
    local pose = { joints = {}, roots = {} }
    local at
    local tag, count
    tag, pose.character, pose.px, pose.py, pose.pz, pose.rx, pose.ry, pose.rz, pose.rw, count, at =
        string.unpack("<c1BfffffffB", data)
    for i = 1, ROOT_JOINTS do
        local x, y, z
        x, y, z, at = string.unpack("<fff", data, at)
        pose.roots[i] = { x, y, z }
    end
    for i = 1, count do
        local hash, x, y, z, w
        hash, x, y, z, w, at = string.unpack("<I4hhhh", data, at)
        pose.joints[i] = { hash, x / 32767, y / 32767, z / 32767, w / 32767 }
    end
    return pose
end

---------------------------------------------------------------------------------------------------
-- Puppets: the game's actor Leon / Claire

local puppets = {}       -- character -> { object, joints = { [name hash] = joint } }
local wanted_actors = {} -- character -> true: keep in the game's casting
local create_asked = {}  -- character -> os.clock() of the last load / create request

local function survivor_manager()
    return sdk.get_managed_singleton(ns("SurvivorManager"))
end

-- The game decides which characters exist through "casting requests", and removes characters that
-- are not on the current one. Whenever a request is made, the co-op's actors are added to it so
-- that the game keeps them.
do
    local t = sdk.find_type_definition(ns("SurvivorManager"))
    local m = t and t:get_method("requestCasting")
    if m then
        sdk.hook(m, function(args)
            if not next(wanted_actors) then return end
            local ok, err = pcall(function()
                local request = sdk.to_managed_object(args[3])
                for character in pairs(wanted_actors) do
                    request:call("addLoadActor", character)
                    request:call("addInstantiateActor", character)
                end
            end)
            if not ok then log_error_once("casting", err) end
        end, function(retval) return retval end)
    else
        log.error("[horde coop] SurvivorManager.requestCasting not found")
    end
end

-- The game's own entry for a character's actor body: its prefab and, once created, its object.
local function actor_info(character)
    local sm = survivor_manager()
    local list = sm and sm:call("get_PrefabInfoList")
    if not list then return nil end
    for i = 0, list:call("get_Count") - 1 do
        local info = list:call("get_Item", i)
        if info:call("get_RoleType") == ROLE_ACTOR and info:call("get_SurvivorType") == character then
            return info
        end
    end
    return nil
end

-- Returns the puppet for a character. When it does not exist yet, this asks the game to load the
-- actor's prefab and then to create it (two steps, each takes a moment), and returns nil meanwhile.
local function puppet_for(character, at)
    local info = actor_info(character)
    if not info then return nil end
    local object = info:call("get_GameObject")
    local puppet = puppets[character]
    if puppet and object and puppet.object == object then return puppet end
    puppets[character] = nil

    if not object then
        wanted_actors[character] = true
        if os.clock() - (create_asked[character] or -100) < 3 then return nil end
        create_asked[character] = os.clock()
        local sm = survivor_manager()
        if not sm:call("checkLoad", info) then
            sm:call("loadPrefab", info)
        elseif not info:call("get_WaitInstantiate") then
            info:call("request(via.vec3, via.Quaternion, via.Folder)", at, Quaternion.new(1, 0, 0, 0), sm:call("getInstantiateFolder", ROLE_ACTOR))
        end
        return nil
    end

    puppet = { object = object, joints = {} }
    for _, joint in ipairs(object:call("get_Transform"):call("get_Joints"):get_elements()) do
        puppet.joints[joint:call("get_NameHash")] = joint
    end
    puppets[character] = puppet
    log.info("[horde coop] puppet ready: " .. object:call("get_Name"))
    return puppet
end

local function apply_pose(puppet, pose)
    local transform = puppet.object:call("get_Transform")
    transform:call("set_Position", Vector3f.new(pose.px, pose.py, pose.pz))
    transform:call("set_Rotation", Quaternion.new(pose.rw, pose.rx, pose.ry, pose.rz))
    for i, entry in ipairs(pose.joints) do
        local joint = puppet.joints[entry[1]]
        if joint then
            joint:call("set_LocalRotation", Quaternion.new(entry[5], entry[2], entry[3], entry[4]))
            local root = pose.roots[i]
            if root then joint:call("set_LocalPosition", Vector3f.new(root[1], root[2], root[3])) end
        end
    end
end

-- Smoothing: a puppet moves from the pose it was showing when an update arrived to that update,
-- over the time between the last two updates.
local function nlerp(ax, ay, az, aw, bx, by, bz, bw, t)
    if ax * bx + ay * by + az * bz + aw * bw < 0 then bx, by, bz, bw = -bx, -by, -bz, -bw end
    local x, y, z, w = ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t, aw + (bw - aw) * t
    local length = math.sqrt(x * x + y * y + z * z + w * w)
    if length < 1e-6 then return bx, by, bz, bw end
    return x / length, y / length, z / length, w / length
end

local SNAP_DISTANCE = 3 -- metres: further than this in one update is a teleport, not a walk

local function blended_pose(remote, now)
    local to, from = remote.pose, remote.from
    local t = math.min(1, (now - remote.at) / remote.interval)
    if not from or t >= 1 or #from.joints ~= #to.joints
        or math.abs(to.px - from.px) + math.abs(to.py - from.py) + math.abs(to.pz - from.pz) > SNAP_DISTANCE then
        return to
    end
    local pose = { character = to.character, joints = {}, roots = {} }
    pose.px, pose.py, pose.pz = from.px + (to.px - from.px) * t, from.py + (to.py - from.py) * t, from.pz + (to.pz - from.pz) * t
    pose.rx, pose.ry, pose.rz, pose.rw = nlerp(from.rx, from.ry, from.rz, from.rw, to.rx, to.ry, to.rz, to.rw, t)
    for i, b in ipairs(to.roots) do
        local a = from.roots[i]
        pose.roots[i] = { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }
    end
    for i, b in ipairs(to.joints) do
        local a = from.joints[i]
        if a[1] == b[1] then
            local x, y, z, w = nlerp(a[2], a[3], a[4], a[5], b[2], b[3], b[4], b[5], t)
            pose.joints[i] = { b[1], x, y, z, w }
        else
            pose.joints[i] = b
        end
    end
    return pose
end

local function hide_puppet(puppet)
    local transform = puppet.object:call("get_Transform")
    local pos = transform:call("get_Position")
    if pos.y > HIDDEN_Y + 1 then transform:call("set_Position", Vector3f.new(pos.x, HIDDEN_Y, pos.z)) end
end

---------------------------------------------------------------------------------------------------
-- Connection

-- Messages between players other than poses. Coop.handlers[kind] = function(sender_id, payload),
-- where kind is one character (not "P", which is a pose). Coop.send_data sends one to the others.
Coop.handlers = Coop.handlers or {}

function Coop.send_data(kind, payload)
    if not (hordenet and Coop.my_id) then return false end
    hordenet.send("D" .. kind .. (payload or ""))
    return true
end

function Coop.connect()
    if not hordenet then
        Coop.message = "The horde_net plugin is not loaded (reframework/plugins/horde_net.dll)."
        return false
    end
    Coop.my_id, Coop.players, Coop.said_hello = nil, {}, false
    Coop.sent, Coop.received = 0, 0
    local ok, err = hordenet.connect(Coop.host, Coop.port)
    Coop.message = ok and "Connecting..." or ("Could not connect: " .. tostring(err))
    return ok
end

function Coop.disconnect()
    if hordenet then hordenet.close() end
    Coop.my_id, Coop.players, Coop.said_hello = nil, {}, false
    Coop.message = "Disconnected."
end

local function handle_frame(body)
    local kind = body:sub(1, 1)
    if kind == "W" then
        Coop.my_id = body:byte(2)
        for i = 3, #body do Coop.players[body:byte(i)] = {} end
        Coop.message = "In room \"" .. Coop.room .. "\" as player " .. Coop.my_id .. "."
        log.info("[horde coop] joined as player " .. Coop.my_id)
    elseif kind == "J" then
        Coop.players[body:byte(2)] = {}
        log.info("[horde coop] player " .. body:byte(2) .. " joined")
    elseif kind == "L" then
        Coop.players[body:byte(2)] = nil
        log.info("[horde coop] player " .. body:byte(2) .. " left")
    elseif kind == "E" then
        Coop.message = "The relay refused: " .. body:sub(2)
    elseif kind == "D" and Coop.handlers[body:sub(3, 3)] then
        -- Any other kind of message between players (the lobby uses these): "D", sender, kind, payload.
        local ok, err = pcall(Coop.handlers[body:sub(3, 3)], body:byte(2), body:sub(4))
        if not ok then log_error_once("message " .. body:sub(3, 3), err) end
    elseif kind == "D" and body:sub(3, 3) == "P" then
        local id = body:byte(2)
        local ok, pose = pcall(decode_pose, body:sub(3))
        if ok then
            local remote = Coop.players[id] or {}
            Coop.players[id] = remote
            local now = os.clock()
            remote.from = remote.shown
            remote.interval = math.max(0.02, math.min(0.25, now - (remote.at or now)))
            remote.at = now
            remote.pose = pose
            Coop.received = Coop.received + 1
        else
            log_error_once("decode", pose)
        end
    end
end

local last_send = 0

-- Network once a frame, on the game thread.
re.on_pre_application_entry("UpdateBehavior", function()
    if not hordenet then return end
    local state = hordenet.status()
    if state == "closed" then
        if Coop.my_id or Coop.said_hello then
            local _, err = hordenet.status()
            Coop.my_id, Coop.players, Coop.said_hello = nil, {}, false
            Coop.message = "Connection lost" .. (err and (": " .. err) or ".")
        end
        return
    end
    if state ~= "open" then return end
    if not Coop.said_hello then
        hordenet.send("H" .. Coop.room)
        Coop.said_hello = true
    end
    for _, body in ipairs(hordenet.recv()) do handle_frame(body) end

    local now = os.clock()
    if Coop.my_id and now - last_send >= Coop.send_interval then
        last_send = now
        local player = local_player()
        if player then
            local ok, packet = pcall(encode_pose, player)
            if ok then
                hordenet.send("D" .. packet)
                Coop.sent = Coop.sent + 1
            else
                log_error_once("encode", packet)
            end
        end
    end
end)

-- Pose the puppets late in the frame, after the game's own animation has run.
re.on_pre_application_entry("LockScene", function()
    if not local_player() then return end
    local shown = {}
    local now = os.clock()
    for id, remote in pairs(Coop.players) do
        local character = remote.pose and remote.pose.character
        if character and not shown[character] then
            local ok, err = pcall(function()
                local puppet = puppet_for(character, Vector3f.new(remote.pose.px, remote.pose.py, remote.pose.pz))
                if puppet then
                    remote.shown = blended_pose(remote, now)
                    apply_pose(puppet, remote.shown)
                    shown[character] = true
                end
            end)
            if not ok then log_error_once("puppet", err) end
        end
    end
    for character, puppet in pairs(puppets) do
        if not shown[character] then pcall(hide_puppet, puppet) end
    end
end)

re.on_draw_ui(function()
    if not imgui.tree_node("Horde co-op") then return end
    local changed
    if not hordenet then
        imgui.text("The horde_net plugin is not loaded.")
    else
        local state, err = hordenet.status()
        changed, Coop.host = imgui.input_text("Relay address", Coop.host)
        changed, Coop.port = imgui.drag_int("Relay port", Coop.port, 1, 1, 65535)
        changed, Coop.room = imgui.input_text("Room", Coop.room)
        if state == "closed" then
            if imgui.button("Connect") then Coop.connect() end
        else
            if imgui.button("Disconnect") then Coop.disconnect() end
        end
        imgui.text("Connection: " .. state .. (err and (" (" .. err .. ")") or ""))
        imgui.text(Coop.message)
        local others = {}
        for id in pairs(Coop.players) do others[#others + 1] = tostring(id) end
        table.sort(others)
        imgui.text("Other players: " .. (#others > 0 and table.concat(others, ", ") or "none"))
        imgui.text("Poses sent: " .. Coop.sent .. "   received: " .. Coop.received)
    end
    if Coop.errors then
        for key, err in pairs(Coop.errors) do imgui.text("error in " .. key .. ": " .. err) end
    end
    imgui.tree_pop()
end)
