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
static const float shading     = 2.0;     // how dark the shaded parts get
static const float resScale    = 0.5;     // render resolution: lower = faster
static const int   maxSteps    = 130;     // lower = faster, may cut off far clouds
static const float maxDist     = 75000;  // the real layer now reaches the horizon
static const float horizonAmount = 1.0;   // far-off cumulus on the horizon, 0 = off
static const float horizonHeight = 0.11;  // how far up the tallest ones reach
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
    float n = volume(float3(q.xy / (float2(15000, 10000) * puffSize), q.z / 5000 + 0.004 * churn * time));
    return tall * (0.5 + 1.05 * big * wxTowers) * 1.25 - h + (n - 0.5) * (0.8 + 0.7 * big)
           - 0.08 - 0.05 * (1 - big) - (0.5 - coverage - wxCoverage + 0.5) + anvil;
}

float nightAmount()
{
    float lum = dot(fogcol + suncol * 0.5, 0.333);
    return 1 - smoothstep(0.12, 0.45, lum);
}

// Thin high layer, drawn at full resolution so the fibres stay sharp
float3 addCirrus(float3 scene, float2 tex)
{
    float3 v = toWorld(tex);
    float3 dir = normalize(v);
    if (max(wxCirrus, max(wxAlto, wxVeil)) <= 0.01 || dir.z <= 0.02 || eyepos.z >= cirrusHeight) return scene;
    if (eyepos.z + v.z * tex2Dlod(sDepth, float4(tex, 0, 0)).r < cirrusHeight) return scene;   // behind terrain

    float2 drift = scripted > 0.5 ? float2(cloudOffsetX, cloudOffsetY) : wind * time;
    float2 pos = eyepos.xy + dir.xy * ((cirrusHeight - eyepos.z) / dir.z) - drift * 0.5;
    float3 layers = tex2Dlod(sCirrus, float4(pos / 220000, 0, clamp(log2(0.15 / dir.z), 0, 4))).rgb;
    float a = saturate(dot(layers, float3(wxCirrus, wxAlto, wxVeil)));

    float night = nightAmount();
    float3 colour = lerp(saturate(fogcol * 0.5 + suncol * 0.6), fogcol + sunamb * 0.25, night);
    a *= smoothstep(0.02, 0.2, dir.z) * lerp(0.8, 0.35, night);
    return lerp(scene, colour, a);
}

// Distant cumulus. Painted by direction, so it costs very little.
float3 addHorizon(float3 scene, float2 tex)
{
    float3 v = toWorld(tex);
    float3 dir = normalize(v);
    float el = dir.z - clamp((cloudBase - eyepos.z) / 400000, -0.02, 0.02) - 0.004;   // height above their bases
    if (wxAmount <= 0.01 || el < -0.02 || el > horizonHeight * 1.6) return scene;

    float depth = tex2Dlod(sDepth, float4(tex, 0, 0)).r;
    if (depth < 1e7 && eyepos.z + v.z * depth >= 100) return scene;   // behind terrain

    float2 drift = (scripted > 0.5 ? float2(cloudOffsetX, cloudOffsetY) : wind * time) / 150000;
    float big = volume(float3(dir.xy * 1.6 - drift + float2(0.2, 0.7), 0.3 + 0.0005 * churn * time));
    float top = saturate((big - 0.36 + (wxCoverage - 0.5) + wxOvercast * 0.15) * 3.2) * horizonHeight;
    float n = volume(float3(dir.xy * 3.5 - drift * 2, dir.z * 24)) - 0.5;

    float a = saturate((top - el) / 0.028 + n * 2.6 - 0.1) * saturate(top * 60);
    a *= smoothstep(-0.006, 0.008, el + n * 0.006) * horizonAmount * wxAmount;

    float night = nightAmount();
    float light = saturate(el / max(top, 0.025) * 0.8 + 0.2 + n * 1.6);
    float3 lit = lerp(saturate(fogcol * 0.5 + suncol * 0.65), fogcol * 1.2 + sunamb * 0.3, night);
    float3 shade = lerp(fogcol * 0.68 + sunamb * 0.12, fogcol + sunamb * 0.15, night);
    float3 colour = lerp(lerp(shade, lit, light), fogcol, 0.2);      // hazed by distance
    return lerp(scene, colour, a * lerp(1, 0.5, night));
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
    t += jitter * max(130, t * 0.012);

    // No colour here: x = sunlight reaching the cloud, y = glow, z = distance haze
    float3 sum = 0;
    float trans = 1;

    [loop]
    for (int i = 0; i < maxSteps; i++)
    {
        if (t >= tEnd || trans < 0.04) break;

        // Fine steps nearby, long ones toward the horizon
        float dt = max(130, t * (t < 45000 ? 0.012 : 0.035));
        float3 p = eyepos + dir * t;
        float3 q;
        float tall;
        float e = baseShape(p, q, tall);

        if (e > 0)
        {
            float h = saturate((p.z - cloudBase) / layerDepth());
            float fine = volume(float3(q.xy / float2(6000, 2800), q.z / 1500 - 0.012 * churn * time));
            float distant = smoothstep(12000, 40000, t);
            float edge = saturate(1 - e * 2);
            float cut = lerp((1 - fine) * ragged, 0.18, distant);
            float dens = saturate((e - edge * cut) * lerp(2.5, 1.3, distant)) * smoothstep(0.0, 0.1, h);

            if (dens > 0.001)
            {
                // Light is absorbed by whatever cloud lies toward the sun
                float3 unusedQ;
                float unusedTall;
                float toSun = baseShape(p + sun * 700, unusedQ, unusedTall);
                float light = exp(-max(toSun, 0) * shading) * (0.55 + 0.45 * smoothstep(0.0, 0.6, h));

                float alpha = 1 - exp(-dens * min(dt, tEnd - t) * thickness);
                alpha *= 1 - smoothstep(100000, maxDist, t);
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
    scene = addCirrus(scene, tex);
    scene = addHorizon(scene, tex);
    // Colour the clouds from the sky behind them, as the dome clouds do
    float3 dir = normalize(toWorld(tex));
    float3 sun = normalize(sunpos);
    float isSky = step(1e7, tex2Dlod(sDepth, float4(tex, 0, 0)).r);
    float3 sky = lerp(fogcol, scene, isSky * saturate(dir.z * 6));

    float3 lit = lerp(sky, suncol, 0.45);
    lit = max(lit, sky * 1.08);                         // never a dark patch on a bright sky
    float3 shade = lerp(lit, sky, 0.65) * 0.82;
    float3 colour = lerp(shade, lit, saturate(info.x * 1.2));

    // A low sun warms the side facing it
    float lowSun = saturate(1 - abs(sun.z) * 3);
    float facing = pow(saturate(dot(dir, sun) * 0.5 + 0.5), 4);
    float3 sunHue = suncol / max(max(suncol.r, max(suncol.g, suncol.b)), 0.001);
    colour *= lerp(1, sunHue * 1.15, lowSun * facing * 0.5);

    colour += suncol * info.y * 0.25;                   // glowing thin edges
    colour = lerp(colour, sky, info.z * 0.75);          // distant clouds melt into the sky

    return float4(lerp(scene, saturate(colour), cloud.a), 1);
}

technique T0 < string MGEinterface = "MGE XE 0"; string category = "atmosphere"; int priorityAdjust = 1; >
{
    pass { PixelShader = compile ps_3_0 march(); }
    pass { PixelShader = compile ps_3_0 combine(); }
}
