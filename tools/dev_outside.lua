-- Experiment helpers: report the state of the yard and street outside the station's front door.
local sm = sdk.get_native_singleton("via.SceneManager")
scene_ = sdk.call_native_func(sm, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene()")
function child_folder(parent_name, ...)
    local f = scene_:call("findFolder(System.String)", parent_name)
    for _, name in ipairs{...} do
        local c = f and f:call("get_Child"); f = nil
        while c do if c:call("get_Name") == name then f = c break end c = c:call("get_Next") end
    end
    return f
end
function kids(f)
    if not f then return "missing" end
    local parts = {}; local c = f:call("get_Child")
    while c do parts[#parts+1] = c:call("get_Name") .. "=" .. (c:call("get_Active") and "on" or "off"); c = c:call("get_Next") end
    return "[" .. (f:call("get_Active") and "on" or "off") .. "] " .. table.concat(parts, " ")
end
function outside_report()
    local mf = S("gamemastering.MainFlowManager")
    emit("main state", mf:call("get_MainStateValue"), "scenario", S("gamemastering.ScenarioSequenceManager"):call("get_CurrentScenarioNo"))
    local pm = S("PlayerManager"); local p = pm:call("get_CurrentPlayer")
    if p then local v = pm:call("get_CurrentPosition"); emit("player", v.x, v.y, v.z) else emit("no player") end
    local esm = S("EnvironmentStandbyManager")
    emit("current map", esm:call("get_CurrentMap"), "yard(300) active", esm:call("checkActive(app.ropeway.gamemastering.Map.ID)", 300), "street(358) active", esm:call("checkActive(app.ropeway.gamemastering.Map.ID)", 358))
    emit("yard   " .. kids(child_folder("Condominium_RPD_Opening2", "Environments", "st8_501_0")))
    emit("street " .. kids(child_folder("Location_Opening3", "Environments", "st8_410_0")))
    emit("Opening3 " .. kids(scene_:call("findFolder(System.String)", "Location_Opening3")))
    emit("Condominium " .. kids(scene_:call("findFolder(System.String)", "Condominium_RPD_Opening2")))
    for _, id in ipairs{300, 358} do
        local c = esm:call("getStandbyController", id)
        if c then emit(id, c:get_type_definition():get_name(), "step", c:call("get_CurrentStep"), "target", c:call("get_TargetStep"), "reason", c:call("get_CurrentLoadReason")) else emit(id, "no controller") end
    end
end
