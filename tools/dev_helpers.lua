-- Lookup helpers for the dev bridge. Load once per game start: tools/dev.sh tools/dev_helpers.lua
function S(name) return sdk.get_managed_singleton(sdk.game_namespace(name)) end
function methods(tname, pat)
    local t = sdk.find_type_definition(tname)
    if not t then emit("no type " .. tname) return end
    for _, m in pairs(t:get_methods()) do
        local n = m:get_name()
        if not pat or n:find(pat) then
            local ps = {}
            local names = m:get_param_names()
            for i, pt in pairs(m:get_param_types()) do ps[#ps+1] = pt:get_name() .. " " .. tostring(names[i]) end
            emit((m:is_static() and "static " or "") .. m:get_return_type():get_name() .. " " .. n .. "(" .. table.concat(ps, ", ") .. ")")
        end
    end
end
function fields(tname, pat)
    local t = sdk.find_type_definition(tname)
    if not t then emit("no type " .. tname) return end
    for _, f in pairs(t:get_fields()) do
        local n = f:get_name()
        if not pat or n:find(pat) then emit((f:is_static() and "static " or "") .. f:get_type():get_full_name() .. " " .. n) end
    end
end
function enum(tname)
    local t = sdk.find_type_definition(tname)
    if not t then emit("no type " .. tname) return end
    local parts = {}
    for _, f in pairs(t:get_fields()) do
        if f:is_static() then parts[#parts+1] = f:get_name() .. "=" .. tostring(f:get_data(nil)) end
    end
    emit(tname .. ": " .. table.concat(parts, " "))
end
function tname_of(obj) return obj:get_type_definition():get_full_name() end

-- Scene helpers
function gobj(name)
    local sm = sdk.get_native_singleton("via.SceneManager")
    local scene = sdk.call_native_func(sm, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene()")
    return scene:call("findGameObject(System.String)", name)
end
function comp(go, tn) return go:call("getComponent(System.Type)", sdk.typeof(tn)) end
function comps(tn)
    local sm = sdk.get_native_singleton("via.SceneManager")
    local scene = sdk.call_native_func(sm, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene()")
    local arr = scene:call("findComponents(System.Type)", sdk.typeof(tn))
    return arr and arr:get_elements() or {}
end

-- Story flags: show_flags("<object name>") lists the flag IDs an object's CheckFlagSettings (or shutter
-- control) waits for, with the value it wants and the value now. setflag("<guid>", true) sets one.
local function each_field(o, fn)
    local t = o:get_type_definition()
    while t and not t:get_full_name():find("^System%.Object") and not t:get_full_name():find("^via%.") do
        for _, f in pairs(t:get_fields()) do if not f:is_static() then fn(f) end end
        t = t:get_parent_type()
    end
end
function all_flag_params(o, out, depth, path)
    out = out or {}; depth = depth or 0; path = path or ""
    if depth > 5 or not o then return out end
    each_field(o, function(f)
        local ok, v = pcall(o.get_field, o, f:get_name())
        if ok and type(v) == "userdata" and sdk.is_managed_object(v) then
            local vt = v:get_type_definition():get_full_name()
            if vt == "app.ropeway.gimmick.CheckCondition" then
                local list = v:get_field("FlagList")
                if list then for i = 0, list:call("get_Count") - 1 do
                    local e = list:call("get_Item", i)
                    out[#out+1] = { path = path .. "." .. f:get_name(), id = e:get_field("FlagID"), want = e:get_field("Value") }
                end end
            elseif vt:find("%[%]$") then
                for i = 0, math.min(v:get_size(), 16) - 1 do local e = v:get_element(i); if e and type(e) == "userdata" and sdk.is_managed_object(e) then all_flag_params(e, out, depth + 1, path .. "." .. f:get_name() .. "[" .. i .. "]") end end
            elseif vt:find("^app%.ropeway%.gimmick%.option") or vt:find("Param$") then
                all_flag_params(v, out, depth + 1, path .. "." .. f:get_name())
            end
        end
    end)
    return out
end
function show_flags(name)
    local gud = S("gamemastering.GlobalUserDataManager")
    local go = gobj(name)
    emit("== " .. name)
    for _, c in ipairs(go:call("get_Components"):get_elements()) do
        local tn = c:get_type_definition():get_name()
        if tn == "CheckFlagSettings" or tn:find("Shutter") then
            for _, f in ipairs(all_flag_params(c)) do
                emit("  " .. tn .. f.path, f.id:call("ToString()"), "want", f.want, "now", gud:call("isOnBoolFlag(System.Guid)", f.id))
            end
        end
    end
end
function setflag(guid_str, value)
    local gud = S("gamemastering.GlobalUserDataManager")
    local g = sdk.find_type_definition("System.Guid"):get_method("Parse(System.String)"):call(nil, guid_str)
    return gud:call("setFlag(System.Guid, System.Boolean)", g, value), gud:call("isOnBoolFlag(System.Guid)", g)
end
