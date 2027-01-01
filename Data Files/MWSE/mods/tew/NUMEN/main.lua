--[[
TODO:
1) Cloud speed from lua to shader (done)
2) Horizon clouds
3) Refs = from search and WtS
4) Simulate event instead of enterFrame (done)
5) Transitions between weather
6) Types variations between weathers
7) More cloud types + variations (wispy cirrus etc.)
8) Foggy: small clumps
9) Overcast: MAMMOTH CLOUDS
]]

-- NUMEN: loads tew_clouds.fx, switches it on and off, and drives it with the game's wind and weather
local SHADER_NAME = "tew\\tew_clouds" -- Data Files/shaders/XEshaders/tew/tew_clouds.fx
local SPEED_COEFFICIENT = 8           -- drift per second = the weather's cloudsSpeed * 4 * this
local MIN_SPEED = 20                  -- drift in units per second, even in calm weather
local FLIP = 1                        -- set to -1 if the clouds go the opposite way
local SPAN = 1.15                     -- low clouds reach this far past the distant land draw distance
local CELL_SIZE = 8192                -- drawDistance is measured in cells

-- Low clouds: amount (on/off), coverage (fullness), density, towers (big banks),
--   overcast (fill the gaps), ragged (broken edges), height (0.4 stratus, 2.5 storm),
--   storm (storm layout), anvil (spread tops), billow (cauliflower towers)
-- High clouds: cirrus, alto (rippled flecks), veil (thin sheet),
--   broken (ragged layer) and brokenCover (0.35 scattered, 0.7 mostly covered)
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
        wxAnvil = s.anvil or 0, wxBillow = s.billow or 0,
        wxCirrus = s.cirrus or 0,
        wxAlto = s.alto or 0,
        wxVeil = s.veil or 0,
        wxBroken = s.broken or 0,
        wxBrokenCover = s.brokenCover or 0.5,
    }
end

local OFF = w { amount = 0 }

local WEATHER = {
    [0] = w { coverage = 0.38, density = 0.8, towers = 0.4, ragged = 1.3, cirrus = 0.8 },             -- clear
    [1] = w { coverage = 0.52, density = 1.8, alto = 0.3, cirrus = 0.3 },                             -- cloudy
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
local speed = MIN_SPEED
local churnPhase = 0

local shader

-- MGE XE's scattering settings, so the shader can work out the sky colour itself
local function sendSky(controller)
    local sky = controller.currentSkyColor
    shader.skyColour = tes3vector3.new(sky.r or sky.x, sky.g or sky.y, sky.b or sky.z)

    local function vector(t) return tes3vector3.new(t[1], t[2], t[3]) end
    pcall(function()
        local s = mge.weather.getScattering()
        shader.inscatter = vector(s.inscatter)
        shader.outscatter = vector(s.outscatter)
    end)
    pcall(function()
        local s = mge.weather.getSkylightScattering()
        shader.skylight = vector(s.skylight)
        shader.skylightMix = s.mix
    end)

    -- MGE XE only applies scattering in clear and cloudy weather
    local now = controller.currentWeather.index
    local later = controller.nextWeather and controller.nextWeather.index or now
    local t = controller.nextWeather and controller.transitionScalar or 0
    local nice = (now <= 1 and 1 or 0) * (1 - t) + (later <= 1 and 1 or 0) * t
    shader.niceWeather = nice * nice
end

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

-- Clear and cloudy skies come in several kinds. One is picked each time the weather rolls in.
local FORCE_KIND = nil               -- set to 1, 2, 3 or 4 to test one kind
local KINDS = {
    [0] = {
        WEATHER[0],                                                                                  -- 1: cirrus
        w { coverage = 0.35, density = 0.8, towers = 0.3, alto = 1, cirrus = 0.1 },                  -- 2: rippled flecks
        w { coverage = 0.35, density = 0.8, towers = 0.3, broken = 0.8, brokenCover = 0.38 },        -- 3: scattered patches
    },
    [1] = {
        WEATHER[1],                                                                                  -- 1: fair cumulus
        w { coverage = 0.5, density = 1.8, towers = 1.3, height = 2.5, billow = 1, cirrus = 0.2 },   -- 2: towering
        w { coverage = 0.4, density = 1.4, broken = 1, brokenCover = 0.68, cirrus = 0.2 },           -- 3: broken sky
        w { coverage = 0.45, density = 1.6, alto = 1, broken = 0.6, brokenCover = 0.4 },             -- 4: flecks and patches
    },
}
local picked = {}

local function settingsFor(index)
    local kinds = KINDS[index]
    if not kinds then return WEATHER[index] or WEATHER[1] end
    return kinds[FORCE_KIND] or kinds[picked[index]]
end

local function blendedSettings(controller)
    local current = controller.currentWeather.index
    local upcoming = controller.nextWeather and controller.nextWeather.index
    for index, kinds in pairs(KINDS) do
        if current ~= index and upcoming ~= index then
            picked[index] = nil
        elseif not picked[index] then
            picked[index] = math.random(#kinds)
        end
    end

    local now = settingsFor(current)
    local nextWeather = controller.nextWeather
    local later = nextWeather and settingsFor(nextWeather.index) or now
    local t = nextWeather and controller.transitionScalar or 0

    local settings = {}
    for name, value in pairs(now) do
        settings[name] = value + (later[name] - value) * t
    end
    return settings
end

local function hasClouds(s)
    return s.wxAmount > 0.01 or s.wxCirrus > 0.01 or s.wxAlto > 0.01 or s.wxVeil > 0.01 or s.wxBroken > 0.01
end

local function update(e)
    if not getShader() then return end

    local cell = tes3.player and tes3.player.cell
    if not cell or not cell.isOrBehavesAsExterior then
        shader.enabled = false
        return
    end

    local controller = tes3.worldController.weatherController

    local wind = controller.windVelocityCurrWeather
    local strength = math.sqrt(wind.x * wind.x + wind.y * wind.y)
    local ease = math.min(1, e.delta * 0.3)
    -- Direction follows the wind. The raw value is jittery, so ease toward it
    if strength > 0.001 then
        dirX = dirX + (wind.x / strength - dirX) * ease
        dirY = dirY + (wind.y / strength - dirY) * ease
    end

    -- Speed follows the weather's own cloud speed
    local cloudsSpeed = controller.currentWeather.cloudsSpeed
    if controller.nextWeather then
        cloudsSpeed = cloudsSpeed + (controller.nextWeather.cloudsSpeed - cloudsSpeed) * controller.transitionScalar
    end
    local target = math.max(cloudsSpeed * 4 * SPEED_COEFFICIENT, MIN_SPEED)
    speed = speed + (target - speed) * ease

    x = x + FLIP * dirX * speed * e.delta
    y = y + FLIP * dirY * speed * e.delta
    churnPhase = churnPhase + e.delta * speed / 40      -- shapes change faster in fast weather

    local settings = blendedSettings(controller)
    if not hasClouds(settings) then
        shader.enabled = false
        return
    end

    sendSky(controller)
    shader.scripted = 1
    shader.cloudOffsetX = x
    shader.cloudOffsetY = y
    shader.churnPhase = churnPhase
    shader.maxDist = mge.distantLandRenderConfig.drawDistance * CELL_SIZE * SPAN
    for name, value in pairs(settings) do
        shader[name] = value
    end
    shader.enabled = true
end

event.register("initialized", function()
    if not getShader() then return end
    -- simulate doesn't run in menus, where nothing needs to move
    event.register("simulate", update)
    event.register("load", function() shader.enabled = false end)
end)
