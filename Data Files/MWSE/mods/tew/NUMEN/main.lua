--[[
TODO:
1) Cloud speed from lua to shader
2) Horizon clouds
3) Refs = from search and WtS
4) Simulate event instead of enterFrame
5) Transitions between weather
6) Types variations between weathers
7) More cloud types + variations (wispy cirrus etc.)
8) Foggy: small clumps
9) Overcast: MAMMOTH CLOUDS
]]

-- NUMEN: loads tew_clouds.fx, switches it on and off, and drives it with the game's wind and weather
local SHADER_NAME = "tew\\tew_clouds" -- Data Files/shaders/XEshaders/tew/tew_clouds.fx
local BASE_SPEED = 30                 -- drift in units per second, even in calm weather
local WIND_SPEED = 200                -- extra speed per unit of game wind
local FLIP = 1                        -- set to -1 if the clouds go the opposite way

-- Low clouds: amount (on/off), coverage (fullness), density, towers (big banks),
--   overcast (fill the gaps), ragged (broken edges), height (0.4 stratus, 2.5 storm),
--   storm (storm layout), anvil (spread tops)
-- High clouds: cirrus, alto (rows of small cells), veil (thin sheet)
local function w(s)
    return {
        wxAmount = s.amount or 1,
        wxCoverage = s.coverage or 0.5,
        wxDensity = s.density or 1,
        wxTowers = s.towers or 1,
        wxOvercast = s.overcast or 0,
        wxRagged = s.ragged or 1,
        wxHeight = s.height or 1,
        wxStorm = s.storm or 0,
        wxAnvil = s.anvil or 0,
        wxCirrus = s.cirrus or 0,
        wxAlto = s.alto or 0,
        wxVeil = s.veil or 0,
    }
end

local OFF = w { amount = 0 }

local WEATHER = {
    [0] = w { coverage = 0.38, density = 0.8, towers = 0.4, ragged = 1.3, cirrus = 0.8 },             -- clear
    [1] = w { coverage = 0.52, alto = 0.3, cirrus = 0.3 },                                            -- cloudy
    [2] = w { amount = 0.7, density = 0.4, towers = 0, overcast = 0.8, height = 0.4 },                -- foggy: stratus
    [3] = w { coverage = 0.55, density = 0.9, towers = 0.2, overcast = 1, height = 0.5, veil = 0.6 }, -- overcast
    [4] = w { coverage = 0.6, density = 1.3, overcast = 1, height = 0.8, veil = 0.7 },                -- rain
    [5] = w { coverage = 0.55, density = 1.8, overcast = 0.3, height = 2.5, storm = 1, anvil = 1 },   -- thunder
    [6] = OFF,                                                                                        -- ashstorm
    [7] = OFF,                                                                                        -- blight
    [8] = w { density = 0.8, towers = 0.2, overcast = 0.9, height = 0.5, veil = 0.5 },                -- snow
    [9] = OFF,                                                                                        -- blizzard
}

local x, y = 0, 0
local dirX, dirY = 0, 1
local speed = BASE_SPEED

local shader
local loadFailed = false

-- Returns the shader handle, loading it the first time. A failed load is not retried,
-- because every attempt recompiles the file and would stall the game.
local function getShader()
    if shader or loadFailed then return shader end

    local ok, result = pcall(function()
        return mge.shaders.find({ name = SHADER_NAME })
            or mge.shaders.load({ name = SHADER_NAME })
    end)

    if ok and result then
        shader = result
        shader.enabled = false
    else
        loadFailed = true
        mwse.log("[NUMEN] Could not load shader '%s'. See mgeXE.log. %s", SHADER_NAME, ok and "" or tostring(result))
    end
    return shader
end

local function blendedSettings(controller)
    local now = WEATHER[controller.currentWeather.index] or WEATHER[1]
    local nextWeather = controller.nextWeather
    local later = nextWeather and WEATHER[nextWeather.index] or now
    local t = nextWeather and controller.transitionScalar or 0

    local settings = {}
    for name, value in pairs(now) do
        settings[name] = value + (later[name] - value) * t
    end
    return settings
end

local function hasClouds(s)
    return s.wxAmount > 0.01 or s.wxCirrus > 0.01 or s.wxAlto > 0.01 or s.wxVeil > 0.01
end

local function update(e)
    if not getShader() then return end

    local cell = tes3.player and tes3.player.cell
    if not cell or not cell.isOrBehavesAsExterior then
        shader.enabled = false
        return
    end

    local controller = tes3.worldController.weatherController

    if not e.menuMode then
        local wind = controller.windVelocityCurrWeather
        local strength = math.sqrt(wind.x * wind.x + wind.y * wind.y)
        -- The raw value is jittery, so ease toward it
        local ease = math.min(1, e.delta * 0.3)
        if strength > 0.001 then
            dirX = dirX + (wind.x / strength - dirX) * ease
            dirY = dirY + (wind.y / strength - dirY) * ease
        end
        speed = speed + (BASE_SPEED + WIND_SPEED * strength - speed) * ease
        x = x + FLIP * dirX * speed * e.delta
        y = y + FLIP * dirY * speed * e.delta
    end

    local settings = blendedSettings(controller)
    if not hasClouds(settings) then
        shader.enabled = false
        return
    end

    shader.scripted = 1
    shader.cloudOffsetX = x
    shader.cloudOffsetY = y
    for name, value in pairs(settings) do
        shader[name] = value
    end
    shader.enabled = true
end

-- event.register("initialized", function()
--     if not getShader() then return end
--     event.register("enterFrame", update)
-- end)
