// Low volumetric cumulus layer for MGE XE
// Needs: Data Files/Textures/tew/NUMEN/xe_cloudmap.png and xe_cirrus.png
// Loaded and switched by Data Files/MWSE/mods/tew/NUMEN/main.lua

int mgeflags = 9;   // off indoors and underwater

//---------------- tweakables ----------------
static const float cloudBase   = 8000;    // altitude of flat bottoms (game units)
static const float cloudTop    = 12500;   // altitude of the tallest towers
static const float coverage    = 0.5;     // 0.35 = sparse, 0.65 = bigger, fuller clouds
static const float density     = 0.0045;   // lower = thinner, more see-through
static const float puffSize    = 1.0;     // higher = bigger clouds, wider gaps
static const float2 wind       = float2(40, 15);   // drift, units per second
static const float churn       = 1.0;     // how fast shapes change (0 = frozen)
static const float raggedness  = 0.3;     // broken wispy edges (0 = smooth)
static const float sunStrength = 0.5;     // how much sun colour the lit sides take, all layers
static const float sunHaze     = 0.45;    // clouds near the sun melt into its glow, 0 = off
static const float farDarken   = 0.93;    // distant clouds against the sky: below 1 = darker
static const float highOpacity = 0.6;     // high layers: lower = more see-through
static const float shading     = 2.0;     // how dark the shaded parts get
static const float resScale    = 0.5;     // render resolution: lower = faster
static const int   maxSteps    = 130;     // lower = faster, may cut off far clouds
static const float cirrusHeight = 40000;
static const float3 cloudTint  = float3(1.0, 0.98, 0.94);

//---------------- MGE inputs ----------------
texture depthframe;
texture lastshader;
texture lastpass;
texture texNoise < string src = "tew/NUMEN/xe_cloudmap.png"; >;

sampler sDepth = sampler_state { texture = <depthframe>; minfilter = point; magfilter = point; addressu = clamp; addressv = clamp; };
sampler sScene = sampler_state { texture = <lastshader>; minfilter = point; magfilter = point; addressu = clamp; addressv = clamp; };
sampler sPass  = sampler_state { texture = <lastpass>;   minfilter = point; magfilter = point; addressu = clamp; addressv = clamp; };
sampler sNoise = sampler_state { texture = <texNoise>;   minfilter = linear; magfilter = linear; mipfilter = none; addressu = wrap; addressv = wrap; };

float3 eyepos;
float3 sunpos;
float3 suncol;
float3 sunamb;
float3 fogcol;
float2 rcpres;
float time;

// Filled in by the MWSE script so the clouds follow the game's wind
float scripted = 0;

// MGE XE's sky scattering inputs, filled in by the script. Defaults match the engine's.
float3 skyColour = float3(0.46, 0.61, 0.80);
float3 inscatter = float3(0.25, 0.38, 0.48);
float3 outscatter = float3(0.07, 0.36, 0.76);
float3 skylight = float3(0.4456, 0.6194, 1.0);
float skylightMix = 0.44;
float niceWeather = 0;
float maxDist = 200000;   // how far the low clouds reach, set from the distant land draw distance
float cloudOffsetX = 0;
float cloudOffsetY = 0;

// Weather settings, also set by the script. These defaults are fair weather.
float wxAmount = 1;       // 0 turns the low clouds off
float wxCoverage = 0.5;
float wxDensity = 1;
float wxTowers = 1;       // how tall the big banks grow
float wxOvercast = 0;     // fills the gaps into a sheet
float wxRagged = 1;
float wxCirrus = 0;       // high wispy layer
float wxAlto = 0;         // high rows of small cells
float wxVeil = 0;         // high thin sheet
float wxHeight = 1;       // layer thickness: 0.4 = flat stratus, 2.5 = storm towers
float wxStorm = 0;        // switches to the storm layout (alpha channel)
float wxAnvil = 0;        // spreads the tops of tall clouds
float wxBroken = 0;       // high ragged layer
float wxBrokenCover = 0.5; // 0.35 = scattered patches, 0.7 = mostly covered
float churnPhase = 0;     // how far the shapes have evolved, advanced by the script
float wxBillow = 0;       // 1 = rounded cauliflower towers instead of wisps

texture texCirrus < string src = "tew/NUMEN/xe_cirrus.png"; >;
sampler sCirrus = sampler_state { texture = <texCirrus>; minfilter = linear; magfilter = linear; mipfilter = linear; addressu = wrap; addressv = wrap; };
matrix mview;
matrix mproj;

//---------------- helpers ----------------
float3 toWorld(float2 tex)
{
    float3 v = float3(mview[0][2], mview[1][2], mview[2][2]);
    v += (1/mproj[0][0] * (2*tex.x-1)).xxx * float3(mview[0][0], mview[1][0], mview[2][0]);
    v += (-1/mproj[1][1] * (2*tex.y-1)).xxx * float3(mview[0][1], mview[1][1], mview[2][1]);
    return v;
}

// Baked 3D noise: 64 slices in an 8x8 atlas, red = this slice, green = the next
float volume(float3 p)
{
    float z = frac(p.z) * 64;
    float slice = floor(z);
    float2 tile = float2(fmod(slice, 8), floor(slice / 8));
    float2 uv = (tile * 128 + 1 + frac(p.xy) * 126) / 1024;
    float2 rg = tex2Dlod(sNoise, float4(uv, 0, 0)).rg;
    return lerp(rg.r, rg.g, z - slice);
}

// Cloud layout, painted in the blue channel: brightness = how tall the puff is there
float cloudMap(float2 xy)
{
    float4 m = tex2Dlod(sNoise, float4(xy / (80000 * puffSize), 0, 0));
    return lerp(m.b, m.a, wxStorm);
}

float layerDepth()
{
    return (cloudTop - cloudBase) * wxHeight;
}

// Shape evolution. The script accumulates it, so speed changes never make clouds jump.
float evolved()
{
    return (scripted > 0.5 ? churnPhase : time) * churn;
}

// Above zero is inside a cloud. tall is the layout value, q the drifting position.
float baseShape(float3 p, out float3 q, out float tall)
{
    float h = (p.z - cloudBase) / layerDepth();
    q = p;
    // Moving downwind means sampling upwind
    q.xy -= scripted > 0.5 ? float2(cloudOffsetX, cloudOffsetY) : wind * time;
    tall = max(cloudMap(q.xy), wxOvercast * 0.45);
    if (tall <= 0.01 || h <= 0 || h >= 1) return -0.5;   // empty sky costs one lookup

    // Anvil: near the top, the whole footprint fills out
    float anvil = wxAnvil * 0.55 * smoothstep(0.6, 0.78, h);

    // A much larger pattern: some areas build towers, others only thin scraps
    float big = max(smoothstep(0.0, 0.55, cloudMap(q.xy * 0.23 + float2(0.37, 0.61) * 80000 * puffSize)), wxStorm * 0.7);
    float n = volume(float3(q.xy / (lerp(float2(15000, 10000), float2(11000, 11000), wxBillow) * puffSize), q.z / 5000 + 0.004 * evolved()));
    return tall * (0.5 + 1.05 * big * wxTowers) * 1.25 - h + (n - 0.5) * (0.8 + 0.7 * big)
           - 0.08 - 0.05 * (1 - big) - (0.5 - coverage - wxCoverage + 0.5) + anvil
           - wxBillow * 0.9 * smoothstep(0.6, 1.0, h);          // rounds off tall tops
}

float nightAmount()
{
    float lum = dot(fogcol + suncol * 0.5, 0.333);
    return 1 - smoothstep(0.12, 0.45, lum);
}

// The sky colour in any direction: fogColourSky() from MGE XE's XE Common.fx
float3 mgeSky(float3 dir)
{
    float3 base = lerp(fogcol, skyColour, 1 - pow(saturate(1 - 2.22 * saturate(dir.z - 0.075)), 1.15));
    float3 sun = normalize(sunpos);

    float3 zenith = lerp(skyColour, skylight, skylightMix);
    float altitude = max(pow(max(1 + sun.z, 0), 10), 0.000001);
    float altA = 2.8 + 4.3 / altitude;
    float altB = saturate(1 - exp2(-1.9 * altitude));
    float altC = saturate(exp(-4 * sun.z)) * saturate(altitude);

    float suncos = dot(dir, sun);
    float mie = (1.58 / (1.24 - suncos)) * altC;
    float rayl = 1 - 0.09 * mie;
    float atmdep = 1.33 * exp(-2 * saturate(dir.z));
    float3 att = atmdep * lerp(inscatter, outscatter, 0.5 * (1 + suncos)) * (altA + 0.7 * mie);
    att = (1 - exp(-att)) / max(att, 0.00001);

    float3 colour = (0.125 * mie + zenith * rayl) * att * (1.17 * atmdep + 0.89) * altB;
    return lerp(base, colour, niceWeather);
}

// Thin high layer, drawn at full resolution so the fibres stay sharp
// One colouring for every layer, so they agree whichever way you look.
// light: 0 = shaded side, 1 = lit side. haze: 0 = near, 1 = melted into the sky.
float3 cloudColour(float light, float haze, float3 dir, float3 lit, float3 shade, float3 skyHere)
{
    float3 colour = lerp(shade, lit, light);
    float nearSun = pow(saturate(dot(dir, normalize(sunpos))), 16);
    colour = lerp(colour, skyHere, nearSun * sunHaze);
    return lerp(colour, skyHere * lerp(farDarken, 1.04, light), haze);
}

float3 addCirrus(float3 scene, float2 tex, float3 lit, float3 shade, float3 skyHere)
{
    float3 v = toWorld(tex);
    float3 dir = normalize(v);
    if (max(max(wxCirrus, wxBroken), max(wxAlto, wxVeil)) <= 0.01 || dir.z <= 0.02 || eyepos.z >= cirrusHeight) return scene;
    if (eyepos.z + v.z * tex2Dlod(sDepth, float4(tex, 0, 0)).r < cirrusHeight) return scene;   // behind terrain

    float2 drift = scripted > 0.5 ? float2(cloudOffsetX, cloudOffsetY) : wind * time;
    float2 pos = eyepos.xy + dir.xy * ((cirrusHeight - eyepos.z) / dir.z) - drift * 0.5;
    float lod = clamp(log2(0.1 / (dir.z * dir.z)), 0, 5);
    float4 layers = tex2Dlod(sCirrus, float4(pos / 220000, 0, lod));

    // A second, much finer copy breaks up the soft blocks of the magnified texture
    float fineLod = clamp(log2(0.5 / (dir.z * dir.z)), 0, 6);
    float detail = tex2Dlod(sCirrus, float4(pos / 41000 + 0.37, 0, fineLod)).a - 0.5;
    layers.g *= saturate(1 + detail * 1.2);
    float ragged = layers.a + detail * 0.3;

    // Broken layer: coverage decides how much of the ragged pattern shows
    float threshold = 1 - wxBrokenCover;
    float broken = smoothstep(threshold - 0.05, threshold + 0.38, ragged) * wxBroken;
    float thick = smoothstep(threshold + 0.15, threshold + 0.65, ragged) * wxBroken;
    float a = saturate(dot(layers.rgb, float3(wxCirrus, wxAlto, wxVeil)) + broken);

    // A second look toward the sun: thicker that way means this side is shaded
    float3 sun = normalize(sunpos);
    float sunward = tex2Dlod(sCirrus, float4((pos + sun.xy * 2500) / 220000, 0, lod)).a;
    thick = saturate(thick + (sunward - layers.a) * 1.5 * wxBroken);

    float3 colour = cloudColour(1 - thick * 0.6, 0.25, dir, lit, shade, skyHere);
    a *= smoothstep(0.02, 0.2, dir.z) * highOpacity * lerp(1, 0.4, nightAmount());
    return lerp(scene, saturate(colour), a);
}

//---------------- pass 1: march at reduced resolution ----------------
float4 march(float2 tex : TEXCOORD0) : COLOR0
{
    clip(resScale + 2 * rcpres - tex);
    if (wxAmount <= 0.01) return 0;
    float2 uv = tex / resScale;

    float3 v = toWorld(uv);
    float len = length(v);
    float3 dir = v / len;

    float depth = tex2Dlod(sDepth, float4(uv, 0, 0)).r;
    float sceneDist = depth * len;
    if (eyepos.z + v.z * depth < 100) sceneDist = 1e7;   // sky and sea never hide clouds

    float dz = abs(dir.z) < 1e-4 ? 1e-4 : dir.z;
    float a = (cloudBase - eyepos.z) / dz;
    float b = (cloudBase + layerDepth() - eyepos.z) / dz;
    float t = max(0, min(a, b));
    float tEnd = min(max(a, b), min(sceneDist, maxDist));
    if (t >= tEnd) return 0;

    float3 sun = normalize(sunpos);
    float forward = pow(saturate(dot(dir, sun)), 8);

    // At night: thinner and more broken
    float night = nightAmount();
    float thickness = density * wxDensity * lerp(1, 0.4, night);
    float ragged = raggedness * wxRagged * (1 + night);

    // Regular 2x2 offsets, which the filter in pass 2 averages away
    float2 cell = fmod(floor(tex / rcpres), 2);
    float jitter = (cell.x * 2 + cell.y * 3 - cell.x * cell.y * 4) * 0.25;
    t += jitter * max(130, t * 0.018);

    // Longer strides far out, so the step budget still reaches maxDist
    float farStep = max(0.035, log(max(maxDist, 45000) / 45000) / 30);

    // No colour here: x = sunlight reaching the cloud, y = glow, z = distance haze
    float3 sum = 0;
    float trans = 1;

    [loop]
    for (int i = 0; i < maxSteps; i++)
    {
        if (t >= tEnd || trans < 0.04) break;

        // Fine steps nearby, long ones toward the horizon
        float dt = max(130, t * (t < 45000 ? 0.018 : farStep));
        float3 p = eyepos + dir * t;
        float3 q;
        float tall;
        float e = baseShape(p, q, tall);

        if (e > 0)
        {
            float h = saturate((p.z - cloudBase) / layerDepth());
            float fine = volume(float3(q.xy / lerp(float2(6000, 2800), float2(2800, 2800), wxBillow), q.z / lerp(1500, 2000, wxBillow) - 0.012 * evolved()));
            float distant = smoothstep(12000, 40000, t);
            float edge = saturate(1 - e * 2);
            float cut = lerp((1 - fine) * ragged * (1 + 0.6 * wxBillow), 0.18, distant);
            float dens = saturate((e - edge * cut) * lerp(2.8, 2.2, distant) * (1 + 0.5 * wxBillow)) * smoothstep(0.0, 0.1, h);

            if (dens > 0.001)
            {
                // Light is absorbed by whatever cloud lies toward the sun
                float3 unusedQ;
                float unusedTall;
                float toSun = baseShape(p + sun * 700, unusedQ, unusedTall);
                float light = exp(-max(toSun, 0) * shading) * (0.55 + 0.45 * smoothstep(0.0, 0.6, h));

                float alpha = 1 - exp(-dens * min(dt, tEnd - t) * thickness);
                alpha *= 1 - smoothstep(maxDist * 0.6, maxDist, t);
                sum += trans * alpha * float3(light, forward * (1 - dens), 1 - exp(-t / 90000));
                trans *= 1 - alpha;
            }
        }

        t += tall > 0.01 ? dt : dt * 1.3;
    }

    return float4(sum, 1 - trans) * wxAmount;
}

//---------------- pass 2: depth aware upscale and blend ----------------
float4 combine(float2 tex : TEXCOORD0) : COLOR0
{
    float3 scene = tex2Dlod(sScene, float4(tex, 0, 0)).rgb;
    float depth = min(tex2Dlod(sDepth, float4(tex, 0, 0)).r, maxDist);

    float2 h = tex * resScale / rcpres - 0.5;
    float2 base = floor(h + 0.5), f = h - base;
    float4 sum = 0;
    float total = 0;

    for (int y = -1; y <= 1; y++)
    {
        for (int x = -1; x <= 1; x++)
        {
            float2 huv = (base + float2(x, y) + 0.5) * rcpres;
            float hd = min(tex2Dlod(sDepth, float4(huv / resScale, 0, 0)).r, maxDist);
            float2 k = saturate(1.5 - abs(float2(x, y) - f));
            float w = k.x * k.y;
            w = (w + 0.001) / (1 + 50 * abs(hd - depth) / depth);
            sum += w * tex2Dlod(sPass, float4(huv, 0, 0));
            total += w;
        }
    }

    float4 cloud = sum / total;
    float amount = max(cloud.a, 0.0001);
    float3 info = cloud.rgb / amount;
    float3 dir = normalize(toWorld(tex));
    float3 sun = normalize(sunpos);
    float3 skyHere = mgeSky(normalize(float3(dir.xy, max(dir.z, 0))));   // behind the cloud

    // Cloud tones come from fixed points of the sky, never from the view direction
    float3 side = normalize(float3(-sun.y, sun.x, 0.1));               // horizon, side-on to the sun
    float3 ambient = lerp(mgeSky(side), mgeSky(float3(0, 0, 1)), 0.4);
    float3 lit = 1 - (1 - saturate(ambient * 0.65)) * (1 - saturate(suncol * sunStrength));
    float3 shade = ambient * 0.82 + sunamb * 0.05;

    scene = addCirrus(scene, tex, lit, shade, skyHere);

    float3 colour = cloudColour(saturate(info.x * 1.2), smoothstep(0.1, 0.8, info.z), dir, lit, shade, skyHere);
    colour += suncol * info.y * 0.15;                                   // glowing thin edges

    return float4(lerp(scene, saturate(colour), cloud.a), 1);
}

technique T0 < string MGEinterface = "MGE XE 0"; string category = "atmosphere"; int priorityAdjust = 1; >
{
    pass { PixelShader = compile ps_3_0 march(); }
    pass { PixelShader = compile ps_3_0 combine(); }
}
