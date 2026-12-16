-- RE2 Horde: the on-screen display.
-- Target: RESIDENT EVIL 2 (2019), ray-tracing build (TDB 70), REFramework for that build.
--
-- Draws everything with REFramework's own drawing calls and its built-in font; the mod ships no
-- images or fonts. The other scripts only say what there is to show:
--   Horde.wave, Horde.zombies_left, Horde.next_wave_in   (horde_waves.lua)
--   Horde.points                                         (horde_mode.lua)
--   Horde.hud_prompt(key, text, progress, locked)        (any script, every frame it wants one shown)
--   Horde.hud_shop, Horde.shop_spots                     (horde_mode.lua)

Horde = Horde or {}

-- Colours are 0xAABBGGRR.
local function rgba(r, g, b, a)
    return (math.floor(a or 255) << 24) | (math.floor(b) << 16) | (math.floor(g) << 8) | math.floor(r)
end
local function fade(r, g, b, alpha) return rgba(r, g, b, math.floor(255 * math.max(0, math.min(1, alpha)))) end

local BLOOD = { 196, 22, 22 }
local BONE = { 236, 228, 210 }
local GOLD = { 240, 196, 80 }

local fonts = {}
for _, size in ipairs({ 20, 28, 44, 120 }) do
    local ok, font = pcall(imgui.load_font, nil, size)
    if ok then fonts[size] = font end
end

-- Text with a soft dark outline so it reads over any background. align: 0 left, 0.5 centre, 1 right.
local function text(size, str, x, y, colour, alpha, align)
    local font = fonts[size]
    if font then imgui.push_font(font) end
    local width = imgui.calc_text_size(str).x
    x = x - width * (align or 0)
    local shadow = fade(0, 0, 0, (alpha or 1) * 0.85)
    local offset = size >= 44 and 3 or 2
    draw.text(str, x + offset, y + offset, shadow)
    draw.text(str, x - 1, y, shadow)
    draw.text(str, x + 1, y, shadow)
    draw.text(str, x, y, fade(colour[1], colour[2], colour[3], alpha or 1))
    if font then imgui.pop_font() end
    return width
end

local function bar(x, y, width, height, ratio, colour, alpha)
    alpha = alpha or 1
    draw.filled_rect(x - 2, y - 2, width + 4, height + 4, fade(0, 0, 0, 0.6 * alpha))
    draw.filled_rect(x, y, width * math.max(0, math.min(1, ratio)), height, fade(colour[1], colour[2], colour[3], alpha))
end

local prompts = {}

-- Ask for a prompt this frame: a key cap, a line of text, and optionally a 0..1 progress bar.
function Horde.hud_prompt(key, str, progress, locked)
    prompts[#prompts + 1] = { key = key, text = str, progress = progress, locked = locked }
end

local shown_wave, wave_changed_at = 0, -100
local wave_total = 0
local shown_points, popups = nil, {}
local points_bump = -100
local last = os.clock()

local function draw_wave(size, now)
    local wave = Horde.wave or 0
    if wave ~= shown_wave then
        shown_wave, wave_changed_at, wave_total = wave, now, 0
    end
    if wave <= 0 then return end
    local left = Horde.zombies_left or 0
    if left > wave_total then wave_total = left end

    local x, y = 56, size.y - 250
    local since = now - wave_changed_at
    -- The number flashes bone-white when the wave starts and settles to red.
    local flash = math.max(0, 1 - since / 2.5)
    local pulse = flash * (0.5 + 0.5 * math.sin(now * 14))
    local colour = {
        BLOOD[1] + (BONE[1] - BLOOD[1]) * pulse,
        BLOOD[2] + (BONE[2] - BLOOD[2]) * pulse,
        BLOOD[3] + (BONE[3] - BLOOD[3]) * pulse,
    }
    text(20, "WAVE", x + 4, y - 14, BONE, 0.8)
    local width = text(120, tostring(wave), x, y, colour, 1)
    -- Tally scratch under the number.
    draw.filled_rect(x, y + 126, math.max(width, 70), 3, fade(BLOOD[1], BLOOD[2], BLOOD[3], 0.9))

    local line_y = y + 140
    if Horde.next_wave_in then
        text(28, "NEXT WAVE IN  " .. math.max(0, math.ceil(Horde.next_wave_in)), x, line_y, BONE, 0.6 + 0.4 * math.abs(math.sin(now * 3)))
    else
        text(20, "ZOMBIES LEFT", x + 2, line_y, BONE, 0.8)
        text(28, tostring(left), x + 150, line_y - 5, BONE, 1)
        if wave_total > 0 then bar(x + 2, line_y + 32, 190, 6, left / wave_total, BLOOD) end
    end

    -- Announcement across the top when a wave starts.
    if since < 3.5 then
        local alpha = math.min(1, since / 0.4) * math.min(1, (3.5 - since) / 0.8)
        local cy = size.y * 0.16
        draw.filled_rect(0, cy - 12, size.x, 96, fade(0, 0, 0, 0.35 * alpha))
        draw.filled_rect(size.x * 0.5 - 220, cy + 70, 440, 3, fade(BLOOD[1], BLOOD[2], BLOOD[3], alpha))
        text(44, "WAVE  " .. wave, size.x * 0.5, cy + 10, BLOOD, alpha, 0.5)
    end
end

local function draw_points(size, now, dt)
    local points = Horde.points or 0
    if shown_points == nil then shown_points = points end
    if points ~= shown_points then
        local delta = points - shown_points
        popups[#popups + 1] = { delta = delta, age = 0, drift = (math.random() - 0.5) * 60 }
        if #popups > 8 then table.remove(popups, 1) end
        shown_points, points_bump = points, now
    end
    local x, y = size.x - 60, size.y - 210
    text(20, "POINTS", x, y - 22, BONE, 0.8, 1)
    local bump = math.max(0, 1 - (now - points_bump) / 0.35)
    local colour = { GOLD[1] + (255 - GOLD[1]) * bump, GOLD[2] + (255 - GOLD[2]) * bump, GOLD[3] + (255 - GOLD[3]) * bump }
    local width = text(44, tostring(points), x, y, colour, 1, 1)
    draw.filled_rect(x - math.max(width, 90), y + 52, math.max(width, 90), 3, fade(GOLD[1], GOLD[2], GOLD[3], 0.9))

    -- "+60" rises and fades beside the total; spending shows in red.
    for index = #popups, 1, -1 do
        local popup = popups[index]
        popup.age = popup.age + dt
        if popup.age > 1.2 then
            table.remove(popups, index)
        else
            local t = popup.age / 1.2
            local str = (popup.delta > 0 and "+" or "") .. popup.delta
            text(28, str, x - width - 24 + popup.drift * t, y + 8 - 70 * t, popup.delta > 0 and GOLD or BLOOD, 1 - t * t, 1)
        end
    end
end

local function draw_prompts(size)
    local y = size.y * 0.72
    for _, prompt in ipairs(prompts) do
        local font = fonts[28]
        if font then imgui.push_font(font) end
        local text_width = imgui.calc_text_size(prompt.text).x
        local key_width = prompt.key and math.max(40, imgui.calc_text_size(prompt.key).x + 22) or 0
        if font then imgui.pop_font() end
        local width = key_width + (prompt.key and 16 or 0) + text_width + 44
        local x = size.x * 0.5 - width * 0.5
        local accent = prompt.locked and BLOOD or GOLD
        draw.filled_rect(x, y, width, 52, fade(0, 0, 0, 0.62))
        draw.filled_rect(x, y, 4, 52, fade(accent[1], accent[2], accent[3], 1))
        local tx = x + 22
        if prompt.key then
            draw.filled_rect(tx, y + 8, key_width, 36, fade(BONE[1], BONE[2], BONE[3], 0.95))
            draw.outline_rect(tx, y + 8, key_width, 36, fade(0, 0, 0, 0.9))
            if font then imgui.push_font(font) end
            local kw = imgui.calc_text_size(prompt.key).x
            draw.text(prompt.key, tx + (key_width - kw) * 0.5, y + 10, rgba(20, 16, 12))
            if font then imgui.pop_font() end
            tx = tx + key_width + 16
        end
        text(28, prompt.text, tx, y + 10, BONE, prompt.locked and 0.75 or 1)
        if prompt.progress and prompt.progress > 0 then
            draw.filled_rect(x, y + 48, width * math.min(1, prompt.progress), 4, fade(GOLD[1], GOLD[2], GOLD[3], 1))
        end
        y = y + 60
    end
end

-- The shop list (Horde.hud_shop, set by horde_mode.lua while the player stands at a shop).
local function draw_shop(size)
    local shop = Horde.hud_shop
    if not shop then return end
    local row_height, width = 42, 560
    local height = 70 + #shop.rows * row_height + 56
    local x, y = size.x - width - 60, math.max(40, size.y * 0.5 - height * 0.5 - 60)
    draw.filled_rect(x, y, width, height, fade(0, 0, 0, 0.72))
    draw.filled_rect(x, y, width, 4, fade(GOLD[1], GOLD[2], GOLD[3], 1))
    text(44, "SHOP", x + 22, y + 12, GOLD, 1)
    local row_y = y + 70
    for _, row in ipairs(shop.rows) do
        if row.chosen then
            draw.filled_rect(x, row_y, width, row_height - 2, fade(BONE[1], BONE[2], BONE[3], 0.16))
            draw.filled_rect(x, row_y, 5, row_height - 2, fade(GOLD[1], GOLD[2], GOLD[3], 1))
        end
        text(28, row.label, x + 24, row_y + 5, BONE, row.affordable and 1 or 0.55)
        text(28, tostring(row.price), x + width - 24, row_y + 5, row.affordable and GOLD or BLOOD, 1, 1)
        row_y = row_y + row_height
    end
    if shop.note then
        text(28, shop.note, x + 24, row_y + 12, shop.note:match("^Bought") and GOLD or BLOOD, 1)
    else
        text(20, "UP / DOWN  choose        B  buy", x + 24, row_y + 18, BONE, 0.75)
    end
end

-- A small "SHOP" label over each shop on the player's floor within a few metres.
local function draw_shop_labels()
    if Horde.hud_shop or not (Horde.shop_spots and draw.world_to_screen) then return end
    local pm = sdk.get_managed_singleton("app.ropeway.PlayerManager")
    if not pm or not pm:call("get_CurrentPlayer") then return end
    local player = pm:call("get_CurrentPosition")
    for _, spot in ipairs(Horde.shop_spots) do
        local distance = math.sqrt((spot.x - player.x) ^ 2 + (spot.z - player.z) ^ 2)
        if distance < 12 and math.abs(spot.y - player.y) < 2 then
            local at = draw.world_to_screen(Vector3f.new(spot.x, spot.y + 0.45, spot.z))
            if at then text(20, "SHOP", at.x, at.y, GOLD, math.min(1, (12 - distance) / 4), 0.5) end
        end
    end
end

re.on_frame(function()
    local now = os.clock()
    local dt = math.min(0.1, now - last)
    last = now
    local pending = prompts
    if not (Horde.active and Horde.in_game) then
        prompts, shown_points, shown_wave = {}, nil, 0
        return
    end
    local ok, err = pcall(function()
        local size = imgui.get_display_size()
        if Horde.waves_on and Horde.base == 1 then draw_wave(size, now) end
        draw_points(size, now, dt)
        prompts = pending
        draw_prompts(size)
        draw_shop_labels()
        draw_shop(size)
    end)
    prompts = {}
    if not ok and not Horde.hud_error then
        Horde.hud_error = tostring(err)
        log.error("[horde hud] " .. Horde.hud_error)
    end
end)

log.info("[horde hud] loaded")
