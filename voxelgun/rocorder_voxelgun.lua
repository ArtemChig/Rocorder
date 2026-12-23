--!nocheck
-- ===========================================================================
-- ROCORDER — Voxel Gun edition  (branch `voxelgun`)
--
-- The full ROCORDER (Record / Sources / Settings / Files tabs, Instant Replay,
-- indicator, hotkeys, live 3D labels, asset cache management) with its
-- capture engine replaced by one built for the Roblox game "Voxel Gun". It is
-- an explicit exception to ROCORDER's game-agnostic rule; the generic
-- recorder is `rocorder.lua` and is untouched by this file. The UI code is
-- carried over from `rocorder.lua` so the two look and behave alike.
--
-- WHY A DIFFERENT ENGINE (evidence: VOXELGUN_NOTES.md):
--   Voxel Gun has no Roblox characters — no Humanoid, no Motor6D, no
--   AnimationTrack. Every rig (body, held gun, first-person viewmodel, wear,
--   death pieces, rockets, pickups) is a Model of anchored MeshParts that the
--   game's own Lua animator positions every frame inside one render step
--   ("PG3DFrame", RenderPriority.Camera). So this captures what the game
--   actually produces: per-part world CFrame + Size + Transparency, keyed on
--   the live Instance.
--
-- ENGINE, IN SHORT
--   * Membership is EVENT-DRIVEN (container DescendantAdded/Removing, the body
--     pool's UserId attribute signal, TextureID/Color signals, map property
--     signals, workspace.ChildAdded). Only active parts' transforms are polled,
--     once per rendered frame after the game posed them, writing only what
--     changed.
--   * While capturing, the game's body culling + distance LOD are overridden
--     so players behind the camera are posed (and recorded) too. Restored the
--     moment capture stops.
--   * Death animations (pooled "death kits" — the game has no ragdolls) are
--     recorded, each with the exact victim from the game's own died(userId).
--   * First encounter of any mesh / texture / SurfaceAppearance / decal makes
--     a PRESERVED COPY under gethui() that the game cannot touch; asset
--     extraction runs only when no recording is running, from those copies.
--
-- OUTPUT  ROCORDER/recordings/<date>__<game>__{session|clip}/
--     <base>.vgrec        ROCORDER-VG/1 stream (grammar: voxelgun/README.md)
--     <base>.meta.json    ROCORDER-VG-META/1 (complete:false until Stop)
--     <base>.assets.json  per-asset extraction result
--     <base>.debug.log    when "Write Debug Log" is on
-- Import: Blender > File > Import > ROCORDER Voxel Gun (.vgrec)
-- ===========================================================================

local ROCORDER_VERSION = "2.13.0"
local REC_FORMAT       = "ROCORDER-VG/1"
local META_FORMAT      = "ROCORDER-VG-META/1"
local GEOM_FORMAT      = "ROCORDER-GEOM/2"
local VOXEL_GUN_GAME_ID = 8498377151   -- MEASURED: game.GameId during inspection

-- Reload guard. This edition also answers to _G.ROCORDER so that loading the
-- generic recorder tears this one down cleanly and vice versa — two recorders
-- bound to the same hotkeys would both start on F8.
for _, prev in ipairs({ _G.ROCORDER_VG, _G.ROCORDER }) do
    if type(prev) == "table" then
        print("[ROCORDER] reload guard: tearing down previous instance v"
            .. tostring(prev.version or "?"))
        if prev.Stop then pcall(function() prev:Stop() end) end
        if prev._destroy then pcall(function() prev:_destroy() end) end
    end
end
_G.ROCORDER_VG, _G.ROCORDER = nil, nil

local function svc(name)
    local s = game:GetService(name)
    if cloneref then
        local ok, r = pcall(cloneref, s)
        if ok and r then return r end
    end
    return s
end

local Players            = svc("Players")
local RunService         = svc("RunService")
local UserInputService   = svc("UserInputService")
local StarterGui         = svc("StarterGui")
local HttpService        = svc("HttpService")
local TweenService       = svc("TweenService")
local MarketplaceService = svc("MarketplaceService")
local AssetService       = svc("AssetService")
local ReplicatedStorage  = svc("ReplicatedStorage")

local fmt = string.format
local abs = math.abs

local writefile  = writefile or (syn and syn.writefile)
local appendfile = appendfile
local readfile   = readfile or (syn and syn.readfile)
local isfile     = isfile
local isfolder   = isfolder
local makefolder = makefolder
local listfiles  = listfiles
local delfile    = delfile

local function ioOK(...)
    for _, fn in ipairs({...}) do if not fn then return false end end
    return true
end

if not ioOK(writefile, appendfile, makefolder, isfolder) then
    warn("[ROCORDER] Executor missing required file IO.")
    return
end

local FOLDER = "ROCORDER"
local ASSETS_FOLDER = FOLDER .. "/assets"        -- shared with the generic recorder
local RECORDINGS_FOLDER = FOLDER .. "/recordings"
if not isfolder(FOLDER) then makefolder(FOLDER) end
if not isfolder(RECORDINGS_FOLDER) then pcall(makefolder, RECORDINGS_FOLDER) end
if not isfolder(ASSETS_FOLDER) then pcall(makefolder, ASSETS_FOLDER) end

local setClipboard = setclipboard or (syn and syn.write_clipboard)
    or toclipboard or set_clipboard

local function detectExecutorName()
    for _, fn in ipairs({
        identifyexecutor, getexecutorname, get_executor_name,
    }) do
        if fn then
            local ok, a, b = pcall(fn)
            if ok then
                if type(a) == "string" and a ~= "" then return a end
                if type(b) == "string" and b ~= "" then return b end
            end
        end
    end
    if Xeno then return "Xeno" end
    if syn then return "Synapse" end
    if potassium then return "Potassium" end
    return nil
end

local function workspaceShellPath(relativePath)
    local rel = relativePath:gsub("/", "\\")
    local exec = detectExecutorName()
    if exec then
        return fmt("%%LOCALAPPDATA%%\\%s\\workspace\\%s", exec, rel)
    end
    return rel
end

-- Forward-declared so rec methods can refresh it before the UI section runs.
local Indicator

----------------------------------------------------------------
-- Settings: defs, defaults, load/save
----------------------------------------------------------------
-- Same schema as the generic recorder (key, type, default, label, desc, group,
-- min/max/int, choices, advanced). Stored in their OWN file so this edition
-- never rewrites the generic recorder's settings.json.
local SETTING_DEFS = {
    -- Capture
    { key="TICK_RATE",       type="number", default=30,   label="Tick Rate (Hz)",
      desc="Sampling CEILING. One sample per rendered frame at most, taken right "
        .. "after the game posed every rig. The achieved rate is measured and "
        .. "written next to this one.",
      group="Capture", min=1, max=240, int=true },
    { key="FORCE_POSE_ALL",  type="bool",   default=true, label="Record off-screen players",
      desc="Voxel Gun only poses players inside your camera cone and slows "
        .. "posing with distance (BodyPlacement.inView / poseInterval). While "
        .. "capturing, this overrides both so every player is posed every "
        .. "frame. MEASURED: 5.0 bodies posed on average with the game's culling, "
        .. "7.7 with the override, same match. Restored when capture stops.",
      group="Capture" },
    { key="DEBUG",           type="bool",   default=true, label="Write Debug Log",
      desc="Write a .debug.log next to each recording: hooks, containers, "
        .. "deaths, health, extraction results.",
      group="Capture" },
    { key="KEYFRAME_SEC",    type="number", default=2.0,  label="Keyframe Interval (s)",
      desc="How often a frame spells out every part in the world in full "
        .. "(F! line, with a + for every present part). Instant Replay clips "
        .. "start on one; a reader can begin decoding at any of them.",
      group="Capture", min=0.5, max=30, advanced=true },
    { key="FLUSH_INTERVAL",  type="number", default=0.25, label="Flush Interval (s)",
      desc="Seconds between disk writes. MEASURED: 1 s chunks cost up to "
        .. "6.8 ms in a single frame, 0.25 s keeps each write small.",
      group="Capture", min=0.05, max=5, advanced=true },
    { key="HEALTH_INTERVAL", type="number", default=5.0,  label="Health Record (s)",
      desc="Seconds between in-band health notes (achieved rate, sampler cost, "
        .. "writer state) and meta rewrites, so a crash leaves an honest file.",
      group="Capture", min=1, max=120, advanced=true },

    -- Assets
    { key="PRESERVE_ASSETS", type="bool",   default=true, label="Preserve asset copies",
      desc="The first time a mesh, texture, SurfaceAppearance map or decal is "
        .. "seen, clone it into a gethui() folder the game cannot see or delete, "
        .. "so it can still be extracted after the game drops it.",
      group="Assets" },
    { key="EXTRACT_ASSETS",  type="bool",   default=true, label="Extract assets",
      desc="Extract meshes (EditableMesh) and textures (EditableImage) into "
        .. "ROCORDER/assets for Blender. NEVER during a recording: it starts at "
        .. "Stop, pauses if a new recording starts, and survives a reload. "
        .. "Roblox's CDN refuses these assets anonymously (401, measured).",
      group="Assets" },
    { key="EXTRACT_WHILE_BUFFERING", type="bool", default=true,
      label="Extract while Instant Replay buffers",
      desc="Instant Replay buffers continuously, so without this the clips' "
        .. "assets would wait until you turn it off. Extraction is paced to "
        .. "one asset per frame either way.",
      group="Assets" },
    { key="EXTRACT_BUDGET_MS", type="number", default=4, label="Extraction budget (ms/frame)",
      desc="Milliseconds of extraction work per frame before yielding.",
      group="Assets", min=1, max=30, advanced=true },

    -- Instant Replay
    { key="IR_ENABLED",      type="bool",   default=false, label="Instant Replay",
      desc="Continuously buffer recent capture in memory. Press the Save Replay "
        .. "hotkey (or the button) to write the last N seconds as a clip.",
      group="Instant Replay" },
    { key="IR_BUFFER_SEC",   type="number", default=30,   label="Buffer Length (s)",
      desc="How many seconds the rolling buffer keeps.",
      group="Instant Replay", min=5, max=300, int=true },

    -- Indicator
    { key="INDICATOR_ENABLED", type="bool",   default=true, label="Show indicator",
      desc="A small dot in a screen corner: red while recording, white while "
        .. "Instant Replay is buffering.",
      group="Indicator" },
    { key="INDICATOR_CORNER",  type="choice", default="TopRight", label="Corner",
      desc="Which corner of the screen the indicator appears in.",
      group="Indicator", choices={ "TopLeft", "TopRight", "BottomLeft", "BottomRight" } },

    -- Hotkeys
    { key="HOTKEY_UI",           type="key", default="RightShift", label="Open UI",
      desc="Shows / hides this window.", group="Hotkeys" },
    { key="HOTKEY_RECORD",       type="key", default="F8",         label="Record Toggle",
      desc="Starts / stops a full recording.", group="Hotkeys" },
    { key="HOTKEY_SAVE_REPLAY",  type="key", default="F7",         label="Save Instant Replay",
      desc="Writes the rolling buffer (when Instant Replay is on).", group="Hotkeys" },

    -- Sources (managed on the Sources tab)
    { key="SRC_PLAYERS",   type="bool", default=true, label="Players",
      desc="Every other player's body, wear and third-person gun (the gun rig "
        .. "carries the arms). Lives in workspace.RemotePlayers.",
      group="Sources" },
    { key="SRC_BOTS",      type="bool", default=true, label="Bots",
      desc="The match's bots. They get the same pooled bodies as players, with "
        .. "synthetic user ids that are not in the Players list.",
      group="Sources" },
    { key="INCLUDE_LOCAL", type="bool", default=true, label="Your third-person body",
      desc="Your own body when the game draws it (third-person view, kill cam).",
      group="Sources" },
    { key="SRC_VIEWMODEL", type="bool", default=true, label="First-person viewmodel",
      desc="Your hands + gun rigs the game parents to the camera. Imported as "
        .. "a Viewmodel collection; shares mesh data with the third-person gun.",
      group="Sources" },
    { key="SRC_DEATHS",    type="bool", default=true, label="Death animations",
      desc="The pooled death kits (angel statue / exploding dummy) the game "
        .. "plays instead of ragdolls, each tagged with its victim.",
      group="Sources" },
    { key="SRC_FX",        type="bool", default=true, label="Effects",
      desc="Bullet holes, hit marks, muzzle flashes, rockets, explosions, pickups "
        .. "(workspace.RemotePlayers.Fx).",
      group="Sources" },
    { key="SRC_MAP",       type="bool", default=true, label="Map",
      desc="workspace.Map (render parts, not Collision). Static: never polled, "
        .. "a property signal marks a moved part.",
      group="Sources" },
    { key="BOTH_VIEWS",    type="bool", default=true, label="Both first and third person",
      desc="Record your first-person hands + gun AND your full third-person body "
        .. "with its gun at the same time, whichever view you play in (O switches). "
        .. "The game normally builds only one of them; while capturing, the other is "
        .. "kept posed by the game's own code and hidden on YOUR screen only. Also "
        .. "records the first-person eye camera next to the shown camera, and every "
        .. "view switch as an event.",
      group="Sources" },
    { key="SRC_PARTICLES", type="bool", default=true, label="Particles",
      desc="Every ParticleEmitter's Emit/Clear calls, on/off switches, property "
        .. "changes and transform, written next to the recording as .pbjson. Roblox "
        .. "exposes no particle data, so Blender re-simulates them from this with the "
        .. "measured engine physics (ParticleBridge). Costs ~2% of a core while "
        .. "recording (a namecall hook). Session recordings only.",
      group="Sources" },
    { key="SRC_CAMERA",    type="bool", default=true, label="Camera",
      desc="CFrame + FieldOfView every sample. Imports as the scene camera.",
      group="Sources" },
    { key="SRC_EVENTS",    type="bool", default=true, label="Game events",
      desc="Shots, hits, reloads, kills, projectiles, pickups, your death and "
        .. "spawn, from the server->client remotes (passive listeners). "
        .. "Imported as timeline markers and a text log.",
      group="Sources" },

    -- Debug
    { key="DEBUG_VIEW",     type="bool",   default=false, label="Live 3D capture view",
      desc="Draw a label over every player and bot being captured: name, uid, "
        .. "parts in the file, held gun, distance. Costs nothing while off.",
      group="Debug" },
    { key="DEBUG_VIEW_MAX", type="number", default=24, label="Max labels drawn",
      desc="Cap on labels; the nearest win and the banner states drawn vs "
        .. "captured.",
      group="Debug", min=1, max=64, int=true },
    { key="DEBUG_VIEW_HZ",  type="number", default=5,  label="Label refresh (Hz)",
      desc="How often labels are re-evaluated, independent of Tick Rate.",
      group="Debug", min=1, max=60, int=true },
}

-- Groups that do NOT belong on the Settings tab (managed elsewhere).
local SETTINGS_TAB_OMIT = { Sources = true }

local SETTINGS_PATH = FOLDER .. "/settings_voxelgun.json"

local function loadSettings()
    local cfg = {}
    for _, d in ipairs(SETTING_DEFS) do cfg[d.key] = d.default end
    if isfile and readfile and isfile(SETTINGS_PATH) then
        local ok, body = pcall(readfile, SETTINGS_PATH)
        if ok and type(body) == "string" then
            local ok2, data = pcall(function() return HttpService:JSONDecode(body) end)
            if ok2 and type(data) == "table" then
                for _, d in ipairs(SETTING_DEFS) do
                    local v = data[d.key]
                    if v ~= nil and type(v) == type(d.default) then
                        if d.type == "choice" then
                            -- only accept values that are still in the allowed list
                            for _, c in ipairs(d.choices or {}) do
                                if c == v then cfg[d.key] = v; break end
                            end
                        else
                            cfg[d.key] = v
                        end
                    end
                end
            end
        end
    end
    return cfg
end

local function saveSettings(cfg)
    pcall(function()
        writefile(SETTINGS_PATH, HttpService:JSONEncode(cfg))
    end)
end

local function defByKey(key)
    for _, d in ipairs(SETTING_DEFS) do if d.key == key then return d end end
end

local function settingsByGroup(omit)
    omit = omit or {}
    local groups = {}
    local order = {}
    for _, d in ipairs(SETTING_DEFS) do
        if not omit[d.group] then
            if not groups[d.group] then
                groups[d.group] = {}
                order[#order + 1] = d.group
            end
            table.insert(groups[d.group], d)
        end
    end
    return order, groups
end

local function settingsForGroup(name)
    local list = {}
    for _, d in ipairs(SETTING_DEFS) do
        if d.group == name then list[#list + 1] = d end
    end
    return list
end


----------------------------------------------------------------
-- Places, names, folders (carried over from rocorder.lua)
----------------------------------------------------------------
local placeInfoCache = {}

local function _fetchPlaceInfo(placeId)
    if not placeId then return nil end
    if placeInfoCache[placeId] ~= nil then
        local v = placeInfoCache[placeId]
        return v ~= false and v or nil
    end
    local ok, info = pcall(function()
        return MarketplaceService:GetProductInfo(placeId)
    end)
    if not (ok and type(info) == "table") then
        placeInfoCache[placeId] = false
        return nil
    end
    local entry = {
        name = (info.Name and info.Name ~= "") and info.Name or nil,
        iconId = (type(info.IconImageAssetId) == "number"
            and info.IconImageAssetId > 0) and info.IconImageAssetId or nil,
    }
    placeInfoCache[placeId] = entry
    return entry
end

local function lookupGameName(placeId)
    local entry = _fetchPlaceInfo(placeId)
    return entry and entry.name or nil
end

local function lookupGameIcon(placeId)
    local entry = _fetchPlaceInfo(placeId)
    return entry and entry.iconId or nil
end

-- Filesystem-safe slug for a free-form name. Lowercases, replaces runs of
-- non-alphanumerics with `-`, trims leading/trailing `-`, caps length so
-- filenames stay sane on Windows. Always returns a non-empty string.
local function slugifyName(s)
    if not s or s == "" then return "unknown" end
    s = tostring(s):lower():gsub("[^%w]+", "-")
    s = s:gsub("^%-+", ""):gsub("%-+$", "")
    if s == "" then return "unknown" end
    if #s > 40 then s = s:sub(1, 40):gsub("%-+$", "") end
    return s
end

-- Build a recording's base name in the new (1.24.0) human-readable scheme:
--   2026-06-02_14-30-12__violence-district__session
--   2026-06-02_14-30-12__violence-district__clip
-- Time first so a lexical sort gives chronological order. Game slug second
-- so the filename tells you what game it came from at a glance. Kind last
-- to distinguish full sessions from IR saves. The old `replay_<placeId>_
-- <unixSeconds>` scheme is still readable from disk (Files tab handles
-- both) but no longer produced.
local function newRecordingBase(kind)
    local datepart = os.date("%Y-%m-%d_%H-%M-%S", os.time())
    local slug = slugifyName(
        lookupGameName(game.PlaceId) or ("place-" .. tostring(game.PlaceId)))
    return datepart .. "__" .. slug .. "__" .. (kind or "session")
end

-- New-layout folder for a recording: ROCORDER/recordings/<base>/
-- Created on demand by Session.new / Replay:save.
local function recordingFolderPath(base)
    return RECORDINGS_FOLDER .. "/" .. base
end


----------------------------------------------------------------
-- Per-player record filter (carried over from rocorder.lua)
----------------------------------------------------------------
local PLAYER_FILTER = {}

local function _filterHasAnyInclude()
    for _, m in pairs(PLAYER_FILTER) do
        if m == "include" then return true end
    end
    return false
end

-- Will this uid be recorded right now, given the current filter (ignoring
-- the local-player / INCLUDE_LOCAL nuance — that's layered on in
-- _shouldRecordPlayer)?
local function _isPlayerRecorded(uid)
    local mode = PLAYER_FILTER[uid]
    if _filterHasAnyInclude() then
        return mode == "include"
    else
        return mode ~= "exclude"
    end
end

-- Effective record decision: the include/exclude filter AND the INCLUDE_LOCAL
-- setting. The local player is recorded only when INCLUDE_LOCAL is on OR the
-- user has explicitly pinned themselves "include" (tapping yourself to
-- INCLUDED overrides INCLUDE_LOCAL). Both Tracker:snapshot and the UI panel
-- call this so they always agree on who's being recorded.
local function _shouldRecordPlayer(p, cfg)
    if not _isPlayerRecorded(p.UserId) then return false end
    if cfg and not cfg.INCLUDE_LOCAL and p == Players.LocalPlayer then
        return PLAYER_FILTER[p.UserId] == "include"
    end
    return true
end

-- Cycle a uid's explicit setting: default -> include -> exclude -> default.
local function _cyclePlayerFilter(uid)
    local m = PLAYER_FILTER[uid]
    if m == nil then PLAYER_FILTER[uid] = "include"
    elseif m == "include" then PLAYER_FILTER[uid] = "exclude"
    else PLAYER_FILTER[uid] = nil end
    return PLAYER_FILTER[uid]
end

----------------------------------------------------------------
-- [2.11.0/VGPARTICLES] ParticleBridge capture (PARTBRIDGE/1).
-- Source of truth: RO3D/ParticleBridge/lua/particle_capture.lua (copied verbatim).
-- Roblox exposes no particle state, so the emitters are recorded instead and the
-- Blender side re-simulates them (ParticleBridge docs/RESEARCH.md).
----------------------------------------------------------------
local PB = (function()
local RunService = game:GetService("RunService")

local FORMAT = "PARTBRIDGE/1"
local LIFETIME_CAP = 20 -- engine cap on Lifetime, seconds (docs)

local PROPS = {
	"Texture", "Rate", "Lifetime", "Speed", "SpreadAngle", "Acceleration", "Drag", "Rotation", "RotSpeed",
	"Size", "Transparency", "Squash", "Color", "LightEmission", "LightInfluence", "Brightness",
	"Orientation", "EmissionDirection", "Shape", "ShapeStyle", "ShapeInOut", "ShapePartial",
	"LockedToPart", "VelocityInheritance", "TimeScale", "ZOffset", "WindAffectsDrag",
	"FlipbookLayout", "FlipbookMode", "FlipbookFramerate", "FlipbookStartRandom", "FlipbookBlendFrames",
	"FlipbookSizeX", "FlipbookSizeY", "VelocitySpread",
}

local function r4(x) return math.floor(x * 1e4 + 0.5) / 1e4 end

local function enc(v)
	local t = typeof(v)
	if t == "number" then return r4(v)
	elseif t == "boolean" or t == "string" then return v
	elseif t == "NumberRange" then return { r4(v.Min), r4(v.Max) }
	elseif t == "Vector2" then return { r4(v.X), r4(v.Y) }
	elseif t == "Vector3" then return { r4(v.X), r4(v.Y), r4(v.Z) }
	elseif t == "EnumItem" then return v.Name
	elseif t == "NumberSequence" then
		local k = {}
		for _, kp in ipairs(v.Keypoints) do k[#k + 1] = { r4(kp.Time), r4(kp.Value), r4(kp.Envelope) } end
		return k
	elseif t == "ColorSequence" then
		local k = {}
		for _, kp in ipairs(v.Keypoints) do k[#k + 1] = { r4(kp.Time), r4(kp.Value.R), r4(kp.Value.G), r4(kp.Value.B) } end
		return k
	elseif t == "Content" then
		local ok, uri = pcall(function() return v.Uri end)
		return ok and uri or tostring(v)
	end
	return tostring(v)
end

local function cfArr(cf)
	local x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
	return { r4(x), r4(y), r4(z), r4(r00), r4(r01), r4(r02), r4(r10), r4(r11), r4(r12), r4(r20), r4(r21), r4(r22) }
end

local function worldCF(pe)
	local p = pe.Parent
	if p == nil then return nil end
	if p:IsA("Attachment") then return p.WorldCFrame end
	if p:IsA("BasePart") then return p.CFrame end
	return nil
end

local function extent(pe)
	local p = pe.Parent
	if p and p:IsA("BasePart") then return enc(p.Size) end
	return { 0, 0, 0 } -- Attachment: a point emitter (docs: "from the attachment's position")
end

local M = { FORMAT = FORMAT }

function M.start(opts)
	opts = opts or {}
	local root = opts.root or workspace
	local clock = opts.clock or os.clock
	local t0 = clock()

	local self = {
		emitters = {},  -- eid -> { name, path, parent, extent }
		snaps = {},     -- array of props tables
		events = {},    -- { t, eid, kind, arg, snap }
		xf = {},        -- eid -> { {t, cf12}, ... }
		textures = {},
		stats = { emits = 0, particles = 0, clears = 0, hookErrors = 0 },
	}
	local eidOf = setmetatable({}, { __mode = "k" }) -- Instance -> eid
	local state = setmetatable({}, { __mode = "k" }) -- Instance -> { on, snapKey, liveUntil, lastCF }
	local snapIdx = {}                               -- props key -> snap index
	local nextEid = 0

	local function now() return clock() - t0 end

	local function register(pe)
		local id = eidOf[pe]
		if id then return id end
		nextEid += 1
		id = tostring(nextEid)
		eidOf[pe] = id
		local par = pe.Parent
		self.emitters[id] = {
			name = pe.Name, path = pe:GetFullName(),
			parent = par and par.ClassName or "nil", extent = extent(pe),
		}
		state[pe] = { on = false, snapKey = nil, liveUntil = -1, lastCF = nil }
		return id
	end

	local function snapshot(pe)
		local props, parts = {}, {}
		for _, name in ipairs(PROPS) do
			local ok, v = pcall(function() return pe[name] end)
			if ok then
				local e = enc(v)
				props[name] = e
				parts[#parts + 1] = name .. "=" .. (type(e) == "table" and table.concat((function()
					local f = {}
					for i, x in ipairs(e) do f[i] = type(x) == "table" and table.concat(x, ",") or tostring(x) end
					return f
				end)(), ";") or tostring(e))
			end
		end
		local key = table.concat(parts, "|")
		local idx = snapIdx[key]
		if not idx then
			self.snaps[#self.snaps + 1] = props
			idx = #self.snaps
			snapIdx[key] = idx
			local tex = props.Texture
			if type(tex) == "string" and tex ~= "" then self.textures[tex] = true end
		end
		return idx, props
	end

	local function touch(pe, props)
		local st = state[pe]
		local life = props and props.Lifetime and props.Lifetime[2] or LIFETIME_CAP
		local ts = props and props.TimeScale or 1
		local span = (ts > 0) and math.min(life / ts, LIFETIME_CAP / math.max(ts, 1e-3)) or LIFETIME_CAP
		st.liveUntil = math.max(st.liveUntil, now() + span + 0.1)
	end

	local function sampleXF(pe, eid, t, force)
		local cf = worldCF(pe)
		if not cf then return end
		local st = state[pe]
		if not force and st.lastCF and st.lastCF == cf then return end
		st.lastCF = cf
		local arr = self.xf[eid]
		if not arr then arr = {}; self.xf[eid] = arr end
		arr[#arr + 1] = { r4(t), cfArr(cf) }
	end

	-- ---- Emit / Clear (namecall) ----
	local oldNamecall
	local active = true
	local gnm = getnamecallmethod
	-- The game's own call MUST run first and untouched. Anything this hook does that
	-- performs a namecall (GetFullName, IsA, CFrame:GetComponents ...) overwrites the
	-- thread's namecall method, and calling the original afterwards would dispatch the
	-- WRONG method (MEASURED in 2.11.0: muzzle-flash Emit calls threw inside the game's
	-- weapon code, guns vanished on the first shot and bodies spawned half-built).
	-- So: forward first, record afterwards in a pcall that can never reach the game.
	local function record(inst, m, n)
		local t = now()
		if m == "Emit" then
			local eid = register(inst)
			n = tonumber(n) or 16 -- engine default (docs)
			local sid, props = snapshot(inst)
			sampleXF(inst, eid, t, true)
			self.events[#self.events + 1] = { r4(t), eid, "emit", n, sid }
			self.stats.emits += 1
			self.stats.particles += n
			touch(inst, props)
		else
			local eid = eidOf[inst]
			if eid then -- a Clear on an emitter that never emitted while capturing changes nothing
				self.events[#self.events + 1] = { r4(t), eid, "clear" }
				self.stats.clears += 1
			end
		end
	end
	oldNamecall = hookmetamethod(game, "__namecall", newcclosure(function(inst, ...)
		if not active then return oldNamecall(inst, ...) end
		local m = gnm()
		if m ~= "Emit" and m ~= "Clear" then return oldNamecall(inst, ...) end
		local res = table.pack(oldNamecall(inst, ...))
		if typeof(inst) == "Instance" and inst.ClassName == "ParticleEmitter" then
			local okR = pcall(record, inst, m, (...))
			if not okR then self.stats.hookErrors = (self.stats.hookErrors or 0) + 1 end
		end
		return table.unpack(res, 1, res.n)
	end))

	-- ---- Enabled / property / transform polling, once per rendered frame ----
	local known = {}
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("ParticleEmitter") then known[d] = true end
	end
	local addConn = root.DescendantAdded:Connect(function(d)
		if d:IsA("ParticleEmitter") then known[d] = true end
	end)

	local stepConn = RunService.PreRender:Connect(function()
		local t = now()
		for pe in pairs(known) do
			if pe.Parent == nil then
				-- pooled emitters get parented out and back; keep the entry, skip it
				local st = state[pe]
				if st and st.on then
					st.on = false
					self.events[#self.events + 1] = { r4(t), eidOf[pe], "off" }
				end
			else
				local on = pe.Enabled
				local st = state[pe]
				if on and (not st or not st.on) then
					local eid = register(pe)
					st = state[pe]
					st.on = true
					local sid, props = snapshot(pe)
					st.snapKey = sid
					sampleXF(pe, eid, t, true)
					self.events[#self.events + 1] = { r4(t), eid, "on", sid }
					touch(pe, props)
				elseif on then
					local sid, props = snapshot(pe)
					if sid ~= st.snapKey then
						st.snapKey = sid
						self.events[#self.events + 1] = { r4(t), eidOf[pe], "snap", sid }
					end
					touch(pe, props)
				elseif st and st.on then
					st.on = false
					self.events[#self.events + 1] = { r4(t), eidOf[pe], "off" }
				end
				if st and t <= st.liveUntil then
					sampleXF(pe, eidOf[pe], t, false)
				end
			end
		end
	end)

	function self:stop()
		active = false
		hookmetamethod(game, "__namecall", oldNamecall)
		stepConn:Disconnect()
		addConn:Disconnect()
		local tex = {}
		for k in pairs(self.textures) do tex[#tex + 1] = k end
		table.sort(tex)
		return {
			format = FORMAT,
			duration = r4(now()),
			-- event times are seconds since capture start; add timeBase to get the clock's own time
			timeBase = t0,
			emitters = self.emitters,
			snapshots = self.snaps,
			events = self.events,
			xf = self.xf,
			textures = tex,
			stats = self.stats,
			coords = "roblox", -- studs, Y-up, right-handed; CFrame = pos + row-major rotation
		}
	end

	return self
end

return M
end)()


local function notify(title, text, duration)
    pcall(function()
        StarterGui:SetCore("SendNotification",
            { Title = title, Text = text, Duration = duration or 3 })
    end)
end

local function jenc(t)
    local ok, s = pcall(HttpService.JSONEncode, HttpService, t)
    return ok and s or "{}"
end

local function fileExists(p)
    local ok, r = pcall(isfile, p)
    return ok and r == true
end

----------------------------------------------------------------
-- Math
----------------------------------------------------------------
local function matrixToQuat(m00, m01, m02, m10, m11, m12, m20, m21, m22)
    local trace = m00 + m11 + m22
    local qw, qx, qy, qz
    if trace > 0 then
        local s = math.sqrt(trace + 1.0) * 2.0
        qw = 0.25 * s; qx = (m21 - m12) / s; qy = (m02 - m20) / s; qz = (m10 - m01) / s
    elseif m00 > m11 and m00 > m22 then
        local s = math.sqrt(1.0 + m00 - m11 - m22) * 2.0
        qw = (m21 - m12) / s; qx = 0.25 * s; qy = (m01 + m10) / s; qz = (m02 + m20) / s
    elseif m11 > m22 then
        local s = math.sqrt(1.0 + m11 - m00 - m22) * 2.0
        qw = (m02 - m20) / s; qx = (m01 + m10) / s; qy = 0.25 * s; qz = (m12 + m21) / s
    else
        local s = math.sqrt(1.0 + m22 - m00 - m11) * 2.0
        qw = (m10 - m01) / s; qx = (m02 + m20) / s; qy = (m12 + m21) / s; qz = 0.25 * s
    end
    if qw < 0 then qx, qy, qz, qw = -qx, -qy, -qz, -qw end
    return qx, qy, qz, qw
end

local function poseOf(cf)
    local x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
    local qx, qy, qz, qw = matrixToQuat(r00, r01, r02, r10, r11, r12, r20, r21, r22)
    return x, y, z, qx, qy, qz, qw
end

----------------------------------------------------------------
-- Writer: line buffer + appendfile. A failed append KEEPS the buffer (the
-- generic recorder's _flush rule).
----------------------------------------------------------------
local Writer = {}
Writer.__index = Writer

function Writer.new(path, firstLine)
    local ok, err = pcall(writefile, path, (firstLine or "") .. (firstLine and "\n" or ""))
    return setmetatable({ path = path, buf = {}, n = 0,
        bytes = ok and (firstLine and #firstLine + 1 or 0) or 0,
        failures = ok and 0 or 1, lastErr = (not ok) and tostring(err) or nil,
        flushMsMax = 0 }, Writer)
end

function Writer:line(s)
    local n = self.n + 1
    self.n = n
    self.buf[n] = s
end

function Writer:flush()
    if self.n == 0 then return true end
    local t0 = os.clock()
    local chunk = table.concat(self.buf, "\n", 1, self.n) .. "\n"
    local ok, err = pcall(appendfile, self.path, chunk)
    local ms = (os.clock() - t0) * 1000
    if ms > self.flushMsMax then self.flushMsMax = ms end
    if ok then
        table.clear(self.buf)
        self.n = 0
        self.bytes = self.bytes + #chunk
        return true
    end
    self.failures = self.failures + 1
    self.lastErr = tostring(err)
    return false
end

----------------------------------------------------------------
-- Preserved copies + extraction state. Session-wide through _G, so a reload
-- neither loses pending extraction nor runs it during a new recording.
----------------------------------------------------------------
_G.ROCORDER_VG_PRESERVED = _G.ROCORDER_VG_PRESERVED or { byId = {}, order = {} }
local PRES = _G.ROCORDER_VG_PRESERVED
PRES.jobs = PRES.jobs or {}
PRES.extract = PRES.extract or { running = false, done = 0, total = 0, failed = 0, skipped = 0 }
PRES.recording = false
local Extract = PRES.extract

local function assetIdOf(ref)
    if typeof(ref) ~= "string" or ref == "" then return nil end
    return ref:match("(%d%d%d%d+)")
end

local function _isCached(id)
    return fileExists(ASSETS_FOLDER .. "/" .. id .. ".geom.json")
        or fileExists(ASSETS_FOLDER .. "/" .. id .. ".rgba")
end

----------------------------------------------------------------
-- ENGINE
--
-- One table so this file stays far below Luau's 200-locals-per-function
-- limit. E runs whenever a recording is open OR Instant Replay is on, and
-- writes into two optional sinks: the open Session (a file) and the Replay
-- ring buffer (memory). Declarations (E/L/P/N records) are kept so a sink
-- attached later can be brought up to date.
----------------------------------------------------------------
local E = {
    running = false, conns = {}, cconns = {}, C = {},
    session = nil, replay = nil,
    EP_POS = 0.0005, EP_ROT = 0.00005, EP_SIZE = 0.0005, EP_TR = 0.0005,
    KEEP_CHILD = { SurfaceAppearance = true, Decal = true, Texture = true, SpecialMesh = true },
}

local rec -- fwd: the coordinator (defined after the engine)

function E.t() return os.clock() - (E.t0 or os.clock()) end

function E.reset()
    E.t0 = os.clock()
    E.decls = {}            -- every E/L/P/N line, in order
    E.parts = {}            -- Instance -> part record
    E.active, E.activeN = {}, 0
    E.staticDirty, E.visList, E.lookDirty = {}, {}, {}
    E.toks = {}
    E.bodyEnt, E.bodyWatch, E.fxEnt, E.vmEnt, E.mapEnt, E.deathEnt = {}, {}, {}, {}, {}, {}
    E.deathParts = setmetatable({}, { __mode = "k" })
    E.lookIds, E.assetKinds, E.assetOrder, E.uidNames = {}, {}, {}, {}
    E.nextPid, E.nextEid, E.nextLid = 0, 0, 0
    E.deathQueue = {}
    E.rigsDeclared = {}
    E.lastSample, E.lastKey = -1e9, -1e9
    E.camLast = nil
    E.eyeLast = nil
    E.variantsDeclared = {}
    E.forceFull = false
    E.stats = { frames = 0, tokens = 0, parts = 0, entities = 0, looks = 0, events = 0,
        deaths = 0, preserved = 0, hookErrors = 0, sampleMsSum = 0, sampleMsMax = 0,
        ownerChanges = 0 }
end

-- ---- sinks ------------------------------------------------------------------
function E.dbg(msg)
    local s = E.session
    if s and s.dbgW then s.dbgW:line(fmt("[%9.3f] %s", E.t(), msg)) end
end

function E.decl(tag, obj)
    local line = tag .. " " .. jenc(obj)
    E.decls[#E.decls + 1] = line
    if E.session then E.session.w:line(line) end
end

function E.event(tag, obj)
    local line = tag .. " " .. jenc(obj)
    if E.session then E.session.w:line(line) end
    if E.replay then E.replay:push(obj.t or E.t(), line, false) end
end

-- ---- preservation -------------------------------------------------------------
function E.preserveFolder()
    local f = PRES.folder
    if f and f.Parent then return f end
    local host
    local ok, h = pcall(function() return gethui and gethui() end)
    if ok and h then host = h else host = game:GetService("CoreGui") end
    f = host:FindFirstChild("ROCORDER_VG_Preserved")
    if not f then
        f = Instance.new("Folder")
        f.Name = "ROCORDER_VG_Preserved"
        f.Parent = host
    end
    PRES.folder = f
    return f
end

function E.cloneArchivable(inst)
    local arch = inst.Archivable
    if not arch then pcall(function() inst.Archivable = true end) end
    local ok, c = pcall(inst.Clone, inst)
    if not arch then pcall(function() inst.Archivable = arch end) end
    return ok and c or nil
end

function E.preserveIds(part, ids)
    if not rec.cfg.PRESERVE_ASSETS then return 0 end
    local need = false
    for id in pairs(ids) do
        if not PRES.byId[id] then need = true; break end
    end
    if not need then return 0 end
    local c = E.cloneArchivable(part)
    if c then
        for _, ch in ipairs(c:GetChildren()) do
            if not E.KEEP_CHILD[ch.ClassName] then pcall(ch.Destroy, ch) end
        end
        pcall(function()
            c.Anchored = true; c.CanCollide = false; c.CanQuery = false; c.CanTouch = false
        end)
        c.Parent = E.preserveFolder()
    end
    local added = 0
    for id, info in pairs(ids) do
        if not PRES.byId[id] then
            PRES.byId[id] = { kind = info.kind, ref = info.ref, role = info.role,
                inst = c, src = part.Name }
            PRES.order[#PRES.order + 1] = id
            added = added + 1
        end
    end
    return added
end

-- ---- looks --------------------------------------------------------------------
local function r4(v) return math.floor(v * 10000 + 0.5) / 10000 end

function E.lookOf(part)
    local L = { cls = part.ClassName, mat = part.Material.Name }
    local c = part.Color
    L.col = { r4(c.R), r4(c.G), r4(c.B) }
    local ids = {}
    -- [2.10.0/VGMAT] what MaterialBridge needs beyond colour + material
    pcall(function()
        if part.Reflectance > 0 then L.refl = r4(part.Reflectance) end
        if not part.CastShadow then L.cs = false end
        local mv = part.MaterialVariant
        if mv ~= "" then
            L.mv = mv
            E.declareVariant(mv, part.Material, ids)
        end
    end)
    if part:IsA("MeshPart") then
        L.mesh = part.MeshId
        L.tex = part.TextureID
        local ms = part.MeshSize
        L.ms = { r4(ms.X), r4(ms.Y), r4(ms.Z) }
        pcall(function() L.ds = part.DoubleSided end)
        local mid = assetIdOf(L.mesh)
        if mid then ids[mid] = { kind = "mesh", ref = L.mesh, role = "mesh" } end
        local tid = assetIdOf(L.tex)
        if tid then ids[tid] = { kind = "image", ref = L.tex, role = "texture" } end
    else
        pcall(function() L.shape = part.Shape.Name end)
    end
    local decals
    for _, ch in ipairs(part:GetChildren()) do
        local cls = ch.ClassName
        if cls == "SurfaceAppearance" then
            local sa = {}
            for _, prop in ipairs({ "ColorMap", "NormalMap", "MetalnessMap", "RoughnessMap" }) do
                local ok, v = pcall(function() return ch[prop] end)
                if ok and typeof(v) == "string" and v ~= "" then
                    sa[prop] = v
                    local id = assetIdOf(v)
                    if id then ids[id] = { kind = "image", ref = v, role = "sa." .. prop } end
                end
            end
            pcall(function() sa.alpha = ch.AlphaMode.Name end)
            -- [2.12.0/VGRESAMPLE] Pixelated = nearest-neighbour sampling (Roblox, Nov 2026); Default = bilinear
            pcall(function() if ch.ResampleMode ~= Enum.ResamplerMode.Default then sa.rm = ch.ResampleMode.Name end end)
            pcall(function()
                local sc = ch.Color
                if sc ~= Color3.new(1, 1, 1) then sa.col = { r4(sc.R), r4(sc.G), r4(sc.B) } end
            end)
            -- Emission only exists where a mask says so; without one, the
            -- default EmissiveStrength (1) lights nothing in the engine.
            pcall(function()
                local mask = ch.EmissiveMaskContent
                local uri = mask and mask.Uri
                if uri and uri ~= "" then
                    local et = ch.EmissiveTint
                    sa.emissive = { strength = r4(ch.EmissiveStrength), tint = { r4(et.R), r4(et.G), r4(et.B) },
                        mask = uri }
                    local id = assetIdOf(uri)
                    if id then ids[id] = { kind = "image", ref = uri, role = "sa.EmissiveMask" } end
                end
            end)
            L.sa = sa
        elseif cls == "Decal" or cls == "Texture" then
            local d = { kind = cls, tex = ch.Texture, face = ch.Face.Name, tr = r4(ch.Transparency) }
            local dc = ch.Color3
            d.col = { r4(dc.R), r4(dc.G), r4(dc.B) }
            if cls == "Texture" then d.su = r4(ch.StudsPerTileU); d.sv = r4(ch.StudsPerTileV) end
            pcall(function() if ch.ResampleMode ~= Enum.ResamplerMode.Default then d.rm = ch.ResampleMode.Name end end)
            decals = decals or {}
            decals[#decals + 1] = d
            local id = assetIdOf(d.tex)
            if id then ids[id] = { kind = "image", ref = d.tex, role = "decal" } end
        elseif cls == "SpecialMesh" then
            local sm = { mesh = ch.MeshId, tex = ch.TextureId, type = ch.MeshType.Name }
            local s, o = ch.Scale, ch.Offset
            sm.scale = { r4(s.X), r4(s.Y), r4(s.Z) }
            sm.offset = { r4(o.X), r4(o.Y), r4(o.Z) }
            L.special = sm
            local mid = assetIdOf(sm.mesh)
            if mid then ids[mid] = { kind = "mesh", ref = sm.mesh, role = "specialmesh" } end
            local tid = assetIdOf(sm.tex)
            if tid then ids[tid] = { kind = "image", ref = sm.tex, role = "specialmesh.tex" } end
        end
    end
    L.decals = decals
    return L, ids
end

function E.lookIdFor(part)
    local L, ids = E.lookOf(part)
    local key = jenc(L)
    local lid = E.lookIds[key]
    if not lid then
        E.nextLid = E.nextLid + 1
        lid = E.nextLid
        E.lookIds[key] = lid
        L.id = lid
        E.decl("L", L)
        E.stats.looks = E.stats.looks + 1
        for id, info in pairs(ids) do
            if not E.assetKinds[id] then
                E.assetKinds[id] = info.kind
                E.assetOrder[#E.assetOrder + 1] = id
            end
        end
        E.stats.preserved = E.stats.preserved + E.preserveIds(part, ids)
    end
    return lid
end

-- [2.10.0/VGMAT] A MaterialVariant's definition (MaterialService), declared
-- once per name so the importer can rebuild it: maps, base material, tiling.
-- Its map assets join the extraction list (by id; there is no part to clone).
function E.declareVariant(name, partMaterial, ids)
    E.variantsDeclared = E.variantsDeclared or {}
    if E.variantsDeclared[name] then return end
    E.variantsDeclared[name] = true
    local MS = game:GetService("MaterialService")
    local v
    pcall(function()
        for _, d in ipairs(MS:GetDescendants()) do
            if d:IsA("MaterialVariant") and d.Name == name
                and (d.BaseMaterial == partMaterial or v == nil) then
                v = d
            end
        end
    end)
    if not v then
        E.decl("V", { name = name, missing = true })
        return
    end
    local rec_ = { name = name, base = v.BaseMaterial.Name, maps = {} }
    for _, prop in ipairs({ "ColorMap", "NormalMap", "MetalnessMap", "RoughnessMap" }) do
        local ok, val = pcall(function() return v[prop] end)
        if ok and typeof(val) == "string" and val ~= "" then
            rec_.maps[prop] = val
            local id = assetIdOf(val)
            if id and not E.assetKinds[id] then
                E.assetKinds[id] = "image"
                E.assetOrder[#E.assetOrder + 1] = id
            end
        end
    end
    pcall(function() rec_.studsPerTile = v.StudsPerTile end)
    pcall(function() rec_.pattern = v.Pattern.Name end)
    E.decl("V", rec_)
end

-- ---- entities -----------------------------------------------------------------
function E.newEntity(kind, inst, extra)
    E.nextEid = E.nextEid + 1
    local ent = { eid = E.nextEid, kind = kind, inst = inst, name = inst and inst.Name or kind,
        partsByName = {}, inWorld = 0 }
    local d = { id = ent.eid, k = kind, name = ent.name, t = E.t() }
    if extra then for k, v in pairs(extra) do ent[k] = v; d[k] = v end end
    E.decl("E", d)
    E.stats.entities = E.stats.entities + 1
    E.dbg(fmt("entity %d %s %s%s", ent.eid, kind, tostring(ent.name),
        extra and extra.uid and (" uid=" .. tostring(extra.uid)) or ""))
    return ent
end

-- Body class from the pool's UserId attribute: you, a player in the server,
-- or a bot (synthetic id, not in Players).
function E.bodyClass(uid)
    if uid == nil then return "aux" end
    if uid == Players.LocalPlayer.UserId then return "self" end
    if Players:GetPlayerByUserId(uid) then return "player" end
    return "bot"
end

function E.bodyAllowed(cls, uid)
    local cfg = rec.cfg
    if cls == "self" then
        local p = Players.LocalPlayer
        return _shouldRecordPlayer(p, cfg)
    elseif cls == "player" then
        return cfg.SRC_PLAYERS and _isPlayerRecorded(uid)
    elseif cls == "bot" then
        return cfg.SRC_BOTS
    end
    return cfg.SRC_FX -- loose parts directly in RemotePlayers (aura emitters)
end

function E.onBodyOwnerChanged(model)
    -- The pool handed this model to someone else: close every part's life
    -- under the old owner and re-declare under the new one.
    E.stats.ownerChanges = E.stats.ownerChanges + 1
    E.dbg(fmt("pool: %s re-owned -> uid %s", model.Name, tostring(model:GetAttribute("UserId"))))
    for _, d in ipairs(model:GetDescendants()) do
        local r = E.parts[d]
        if r then
            local was = r.inWorld
            E.retire(r)
            if was then E.enter(d) end
        end
    end
end

function E.bodyEntity(model)
    local uid = model:GetAttribute("UserId")
    local cur = E.bodyEnt[model]
    if cur and cur.uid == uid then
        return E.bodyAllowed(cur.cls, uid) and cur or nil
    end
    if not E.bodyWatch[model] then
        E.bodyWatch[model] = model:GetAttributeChangedSignal("UserId"):Connect(function()
            if E.running then E.onBodyOwnerChanged(model) end
        end)
    end
    local cls = E.bodyClass(uid)
    if not E.bodyAllowed(cls, uid) then return nil end
    local kind = model:IsA("Model") and "body" or "aux"
    local ent = E.newEntity(kind, model, { uid = uid, cls = cls })
    if uid then E.uidNames[uid] = model.Name end
    E.bodyEnt[model] = ent
    return ent
end

function E.fxEntity(node)
    if E.deathParts[node] then
        if not rec.cfg.SRC_DEATHS then return nil end
        local ent = E.deathEnt[node]
        if not ent then
            ent = E.newEntity("death", node)
            E.deathEnt[node] = ent
        end
        return ent
    end
    if not rec.cfg.SRC_FX then return nil end
    local ent = E.fxEnt[node]
    if ent then return ent end
    ent = E.newEntity("fx", node, { owner = tonumber(node.Name:match("_(%d+)$")) })
    E.fxEnt[node] = ent
    return ent
end

function E.vmEntity(node)
    if not rec.cfg.SRC_VIEWMODEL then return nil end
    local ent = E.vmEnt[node]
    if ent then return ent end
    ent = E.newEntity("viewmodel", node, { uid = Players.LocalPlayer.UserId })
    E.vmEnt[node] = ent
    return ent
end

function E.mapEntity(node)
    if not rec.cfg.SRC_MAP then return nil end
    local ent = E.mapEnt[node]
    if ent then return ent end
    ent = E.newEntity("map", node)
    E.mapEnt[node] = ent
    return ent
end

-- entity, entityRoot, containerKind
function E.entityFor(part)
    local C = E.C
    local node, depth = part, 0
    while node do
        local parent = node.Parent
        if parent == nil then return nil end
        if C.fx and parent == C.fx then
            return E.fxEntity(node), node, "fx"
        elseif C.rp and parent == C.rp then
            if node == C.fx then return nil end
            return E.bodyEntity(node), node, "rp"
        elseif C.cam and parent == C.cam then
            return E.vmEntity(node), node, "cam"
        elseif C.map and parent == C.map then
            if node.Name == "Collision" then return nil end
            return E.mapEntity(node), node, "map"
        end
        node = parent
        depth = depth + 1
        if depth > 40 then return nil end
    end
    return nil
end

function E.rigPath(part, root)
    if part == root then return "" end
    local names = {}
    local node = part.Parent
    while node and node ~= root do
        table.insert(names, 1, node.Name)
        node = node.Parent
    end
    return table.concat(names, "/")
end

-- ---- active set ---------------------------------------------------------------
function E.activeAdd(r)
    if r.static then E.staticDirty[r] = true; return end
    if r.ai then return end
    local n = E.activeN + 1
    E.activeN = n
    E.active[n] = r
    r.ai = n
end

function E.activeRemove(r)
    if r.static then E.staticDirty[r] = nil; return end
    local i = r.ai
    if not i then return end
    local n = E.activeN
    local last = E.active[n]
    E.active[i] = last
    last.ai = i
    E.active[n] = nil
    E.activeN = n - 1
    r.ai = nil
end

function E.visChanged(r)
    if not r.queued then
        r.queued = true
        E.visList[#E.visList + 1] = r
    end
end

function E.setInWorld(r, v)
    if r.inWorld == v then return end
    r.inWorld = v
    r.ent.inWorld = r.ent.inWorld + (v and 1 or -1)
    if v then E.activeAdd(r) else E.activeRemove(r) end
    E.visChanged(r)
end

function E.retire(r)
    E.setInWorld(r, false)
    E.visChanged(r)
    for _, cn in ipairs(r.conns) do pcall(cn.Disconnect, cn) end
    table.clear(r.conns)
    if E.parts[r.inst] == r then E.parts[r.inst] = nil end
end

-- [2.9.0/VGRIG] A rig's bone hierarchy, straight from the game's own rig
-- table (Shared.Rig.GameAssets: pieces -> nodes -> node parents). Each piece's
-- parent is the nearest ancestor NODE that carries a piece; a piece with none
-- is a root. Declared once per rig name so the importer can build a real
-- skeleton instead of guessing one. Wear models have no rig entry (MEASURED:
-- "NO RIG ENTRY"), so their pieces stay roots.
function E.declareRig(name)
    if not name or name == "" then return end
    E.rigsDeclared = E.rigsDeclared or {}
    if E.rigsDeclared[name] ~= nil then return end
    E.rigsDeclared[name] = false
    if E.GA == nil then
        local GAm = E.safeRequire(E.findPath(ReplicatedStorage, "Shared.Rig.GameAssets"))
        local ok, ga = pcall(function() return GAm and GAm.default() end)
        E.GA = (ok and ga) or false
    end
    if not E.GA then return end
    local ok, rig = pcall(function() return E.GA:rig(name) end)
    if not ok or type(rig) ~= "table" or type(rig.pieces) ~= "table" then return end
    local nodes = rig.nodes or {}
    local pieceOfNode = {}
    local function pieceName(pc)
        return pc.bone or (type(pc.mesh) == "string" and pc.mesh:match("[^/]+$")) or "Piece"
    end
    for _, pc in ipairs(rig.pieces) do
        if pc.node then pieceOfNode[pc.node] = pieceName(pc) end
    end
    local parent = {}
    for _, pc in ipairs(rig.pieces) do
        local nd = pc.node and nodes[pc.node]
        local par = nd and nd.parent
        local guard = 0
        while par and par > 0 and guard < 128 do
            if pieceOfNode[par] and par ~= pc.node then
                parent[pieceName(pc)] = pieceOfNode[par]
                break
            end
            par = nodes[par] and nodes[par].parent
            guard = guard + 1
        end
    end
    E.rigsDeclared[name] = true
    E.decl("R", { rig = name, parent = parent, pieces = #rig.pieces })
end

function E.declarePart(part, ent, root, ckind)
    E.nextPid = E.nextPid + 1
    local pid = E.nextPid
    local rig = E.rigPath(part, root)
    local nm = part.Name
    -- Ordinal among same-named parts of the same rig: lets the importer merge
    -- one player's pieces across lives / pooled bodies into one object.
    local k = rig .. "\0" .. nm
    local ord = (ent.partsByName[k] or 0) + 1
    ent.partsByName[k] = ord
    local lid = E.lookIdFor(part)
    if ckind == "rp" and ent.kind == "body" and rig ~= "" then
        E.declareRig(rig:match("^[^/]+"))
    elseif ckind == "cam" then
        E.declareRig(ent.name)
    end
    E.decl("P", { id = pid, e = ent.eid, l = lid, rig = rig, n = nm, o = ord })
    local r = {
        inst = part, pid = pid, ent = ent, lid = lid, ckind = ckind, rig = rig,
        static = (ckind == "map"), conns = {},
        inWorld = false, wVis = false, queued = false, full = true,
    }
    E.parts[part] = r
    E.stats.parts = E.stats.parts + 1
    -- Skin / weapon-skin loads finish asynchronously and rewrite TextureID on
    -- live parts: event-driven, never polled.
    local function lookDirty() if E.running then E.lookDirty[r] = true end end
    if part:IsA("MeshPart") then
        r.conns[#r.conns + 1] = part:GetPropertyChangedSignal("TextureID"):Connect(lookDirty)
    end
    r.conns[#r.conns + 1] = part:GetPropertyChangedSignal("Color"):Connect(lookDirty)
    if r.static then
        local function dirty() if E.running and r.inWorld then E.staticDirty[r] = true end end
        r.conns[#r.conns + 1] = part:GetPropertyChangedSignal("CFrame"):Connect(dirty)
        r.conns[#r.conns + 1] = part:GetPropertyChangedSignal("Size"):Connect(dirty)
        r.conns[#r.conns + 1] = part:GetPropertyChangedSignal("Transparency"):Connect(dirty)
    end
    return r
end

function E.enter(part)
    if not E.running or not part:IsA("BasePart") then return nil end
    local ent, root, ckind = E.entityFor(part)
    local r = E.parts[part]
    if not ent then
        -- Filtered out (source off / player excluded): a tracked part leaves.
        if r and r.inWorld then E.setInWorld(r, false) end
        return nil
    end
    if ckind == "map" and part.Transparency >= 1 then return nil end
    if r and r.ent ~= ent then
        E.retire(r)
        r = nil
    end
    if not r then
        r = E.declarePart(part, ent, root, ckind)
    else
        E.lookDirty[r] = true -- a pooled part may come back with a new skin
    end
    E.setInWorld(r, true)
    return r
end

function E.leave(part)
    if not E.running then return end
    local r = E.parts[part]
    if r then E.setInWorld(r, false) end
end

----------------------------------------------------------------
-- Sampler: one BindToRenderStep after the game's PG3DFrame
----------------------------------------------------------------
function E.partToken(r, force, plus)
    local p = r.inst
    local cf, sz, tr = p.CFrame, p.Size, p.Transparency
    local x, y, z, qx, qy, qz, qw = poseOf(cf)
    local L = r.last
    local poseCh, sizeCh, trCh
    if force or not L then
        poseCh, sizeCh, trCh = true, true, true
        if not L then L = {}; r.last = L end
    else
        local EP, ER = E.EP_POS, E.EP_ROT
        poseCh = abs(x - L[1]) > EP or abs(y - L[2]) > EP or abs(z - L[3]) > EP
            or abs(qx - L[4]) > ER or abs(qy - L[5]) > ER or abs(qz - L[6]) > ER
            or abs(qw - L[7]) > ER
        sizeCh = abs(sz.X - L[8]) > E.EP_SIZE or abs(sz.Y - L[9]) > E.EP_SIZE
            or abs(sz.Z - L[10]) > E.EP_SIZE
        trCh = abs(tr - L[11]) > E.EP_TR
        if not (poseCh or sizeCh or trCh) then return nil end
    end
    L[1], L[2], L[3], L[4], L[5], L[6], L[7] = x, y, z, qx, qy, qz, qw
    local s = fmt("%d:%.3f,%.3f,%.3f,%.4f,%.4f,%.4f,%.4f", r.pid, x, y, z, qx, qy, qz, qw)
    if sizeCh then
        L[8], L[9], L[10] = sz.X, sz.Y, sz.Z
        s = s .. fmt("|%.3f,%.3f,%.3f", sz.X, sz.Y, sz.Z)
    end
    if trCh then
        L[11] = tr
        s = s .. fmt("~%.3f", tr)
    end
    if plus then s = "+" .. r.pid .. " " .. s end
    return s
end

-- Tokens restating a static part's last written state (used to make a
-- session start or an Instant Replay clip self-contained).
function E.staticTokens(out)
    for _, r in pairs(E.parts) do
        if r.static and r.inWorld and r.last then
            local L = r.last
            out[#out + 1] = fmt("+%d %d:%.3f,%.3f,%.3f,%.4f,%.4f,%.4f,%.4f|%.3f,%.3f,%.3f~%.3f",
                r.pid, r.pid, L[1], L[2], L[3], L[4], L[5], L[6], L[7], L[8], L[9], L[10], L[11])
        end
    end
    return out
end

function E.sample(force)
    if not E.running then return end
    local clk = os.clock()
    if force ~= true and clk - E.lastSample < (1 / math.max(1, rec.cfg.TICK_RATE)) * 0.95 then return end
    local t = clk - E.t0
    E.lastSample = clk
    local full = E.forceFull
    E.forceFull = false
    local isKey = full or (t - E.lastKey) >= (rec.cfg.KEYFRAME_SEC or 2)
    if isKey then E.lastKey = t end

    E.drainDeaths()
    local toks, n = E.toks, 0

    -- 1) look switches (event-driven)
    for r in pairs(E.lookDirty) do
        if E.parts[r.inst] == r then
            local lid = E.lookIdFor(r.inst)
            if lid ~= r.lid then
                r.lid = lid
                n = n + 1; toks[n] = fmt("=%d,%d", r.pid, lid)
            end
        end
    end
    table.clear(E.lookDirty)

    -- 2) visibility edges (event-driven)
    local vl = E.visList
    for i = 1, #vl do
        local r = vl[i]
        r.queued = false
        if r.inWorld ~= r.wVis then
            r.wVis = r.inWorld
            if r.inWorld then
                r.full = true
                -- a dynamic part gets its + from the keyframe restatement below
                if not (isKey and not r.static) then n = n + 1; toks[n] = "+" .. r.pid end
            else
                n = n + 1; toks[n] = "-" .. r.pid
            end
        end
    end
    table.clear(vl)

    -- 3) camera
    local cam = workspace.CurrentCamera
    if cam and rec.cfg.SRC_CAMERA then
        local x, y, z, qx, qy, qz, qw = poseOf(cam.CFrame)
        local fov = cam.FieldOfView
        local L = E.camLast
        local EP, ER = E.EP_POS, E.EP_ROT
        if isKey or not L or abs(x - L[1]) > EP or abs(y - L[2]) > EP or abs(z - L[3]) > EP
            or abs(qx - L[4]) > ER or abs(qy - L[5]) > ER or abs(qz - L[6]) > ER
            or abs(qw - L[7]) > ER or abs(fov - L[8]) > 0.005 then
            E.camLast = { x, y, z, qx, qy, qz, qw, fov }
            n = n + 1
            toks[n] = fmt("c:%.3f,%.3f,%.3f,%.4f,%.4f,%.4f,%.4f,%.2f", x, y, z, qx, qy, qz, qw, fov)
            E.camTicks = (E.camTicks or 0) + 1
            E.camLastClock = clk
        end
    end

    -- 3b) [2.10.0/VGVIEWS] the first-person eye camera (CameraController's
    --     unshifted CFrame). Equal to the shown camera in first person; in
    --     third person it is the shot the first-person rig is placed for.
    if rec.cfg.SRC_CAMERA and E.cr and E.cr.controller and E.cr.controller.camera then
        local okE, eye = pcall(function() return E.cr.controller.camera:getCFrame() end)
        if okE and typeof(eye) == "CFrame" then
            local x, y, z, qx, qy, qz, qw = poseOf(eye)
            local fov = cam and cam.FieldOfView or 70
            local L = E.eyeLast
            local EP, ER = E.EP_POS, E.EP_ROT
            if isKey or not L or abs(x - L[1]) > EP or abs(y - L[2]) > EP or abs(z - L[3]) > EP
                or abs(qx - L[4]) > ER or abs(qy - L[5]) > ER or abs(qz - L[6]) > ER
                or abs(qw - L[7]) > ER or abs(fov - L[8]) > 0.005 then
                E.eyeLast = { x, y, z, qx, qy, qz, qw, fov }
                n = n + 1
                toks[n] = fmt("e:%.3f,%.3f,%.3f,%.4f,%.4f,%.4f,%.4f,%.2f", x, y, z, qx, qy, qz, qw, fov)
            end
        end
    end
    if rec.cfg.BOTH_VIEWS then pcall(E.applyLocalHide) end

    -- 4) the only polled work: transforms of active (in-world, dynamic) parts.
    --    A keyframe restates every one of them with a leading + so a reader
    --    (and an Instant Replay clip) can start here with no prior state.
    local act = E.active
    for i = E.activeN, 1, -1 do
        local r = act[i]
        if r and r.inWorld then
            local ok, tok = pcall(E.partToken, r, isKey or r.full, isKey)
            r.full = false
            if ok and tok then n = n + 1; toks[n] = tok end
        end
    end

    -- 5) static parts marked dirty by their property signals
    for r in pairs(E.staticDirty) do
        if r.inWorld then
            local ok, tok = pcall(E.partToken, r, r.full or full, full)
            r.full = false
            if ok and tok then n = n + 1; toks[n] = tok end
        end
    end
    table.clear(E.staticDirty)
    if full then
        -- a sink just attached: restate the static parts too
        local before = n
        local extra = E.staticTokens({})
        for _, s in ipairs(extra) do n = n + 1; toks[n] = s end
        if n > before then E.dbg(fmt("full frame: restated %d static parts", n - before)) end
    end

    local line = (isKey and "F! " or "F ") .. fmt("%.4f", t)
        .. (n > 0 and (" " .. table.concat(toks, " ", 1, n)) or "")
    table.clear(toks)
    E.stats.frames = E.stats.frames + 1
    E.stats.tokens = E.stats.tokens + n
    local s = E.session
    if s then
        s.w:line(line)
        s.frames = s.frames + 1
    end
    if E.replay then E.replay:push(t, line, isKey) end
    local cost = (os.clock() - clk) * 1000
    E.stats.sampleMsSum = E.stats.sampleMsSum + cost
    if cost > E.stats.sampleMsMax then E.stats.sampleMsMax = cost end
    if s then
        s.sampleMsSum = s.sampleMsSum + cost
        if cost > s.sampleMsMax then s.sampleMsMax = cost end
        if clk - s.lastFlush >= rec.cfg.FLUSH_INTERVAL then
            s.lastFlush = clk
            s.w:flush()
            if s.dbgW then s.dbgW:flush() end
        end
        if clk - s.healthAt >= rec.cfg.HEALTH_INTERVAL then
            s.healthAt = clk
            s:writeHealth()
        end
    end
end

----------------------------------------------------------------
-- Game hooks (installed while the engine runs, restored when it stops)
----------------------------------------------------------------
local Hooks = {}

function E.safeRequire(inst)
    if not inst then return nil end
    local ok, m = pcall(require, inst)
    if ok and type(m) == "table" then return m end
    return nil
end

function E.findPath(root, path)
    local node = root
    for seg in string.gmatch(path, "[^%.]+") do
        if not node then return nil end
        node = node:FindFirstChild(seg)
    end
    return node
end

-- Runs on the GAME's thread inside its call to Deaths:play. That thread lacks
-- the executor's capabilities (MEASURED: "lacking capability Plugin" when it
-- touched gethui()), so it only copies plain data; the sampler declares it.
function E.onDeathPlayed(self, pos, yaw, typeDead)
    if not E.running then return end
    local pool = self._pool
    local slot = pool and pool.cursor
    local eff = slot and self._current and self._current[slot]
    local parts = {}
    if eff and type(eff.parts) == "table" then
        for i, p in ipairs(eff.parts) do
            parts[i] = p
            E.deathParts[p] = true
        end
    end
    local q = {
        t = E.t(), victim = E.pendingVictim, weapon = E.pendingWeapon,
        kind = (typeDead == 1) and "dummy" or "angel", slot = slot, parts = parts,
        yaw = type(yaw) == "number" and yaw or nil,
    }
    if typeof(pos) == "Vector3" then q.pos = { pos.X, pos.Y, pos.Z } end
    E.deathQueue[#E.deathQueue + 1] = q
end

function E.drainDeaths()
    local dq = E.deathQueue
    if #dq == 0 then return end
    for i = 1, #dq do
        local q = dq[i]
        local pids = {}
        if rec.cfg.SRC_DEATHS then
            for _, p in ipairs(q.parts) do
                local r = E.enter(p)
                if r then pids[#pids + 1] = r.pid end
            end
        end
        local name = q.victim and (E.uidNames[q.victim]
            or (Players:GetPlayerByUserId(q.victim) or {}).Name) or nil
        local kitRig = (q.kind == "dummy") and "dead_explosion" or "dead_angel"
        E.declareRig(kitRig)
        E.event("K", { t = q.t, victim = q.victim, name = name, weapon = q.weapon,
            kind = q.kind, slot = q.slot, rig = kitRig, pids = pids, pos = q.pos, yaw = q.yaw })
        E.stats.deaths = E.stats.deaths + 1
        if E.session then E.session.deaths = E.session.deaths + 1 end
        E.dbg(fmt("death: %s (uid %s) by %s, %s kit, %d pieces", tostring(name),
            tostring(q.victim), tostring(q.weapon), q.kind, #pids))
    end
    table.clear(dq)
end

function Hooks.installCulling()
    if Hooks.bp then return true end
    local BP = E.safeRequire(E.findPath(ReplicatedStorage, "Shared.Bodies.BodyPlacement"))
    if BP and type(BP.inView) == "function" and type(BP.poseInterval) == "function" then
        Hooks.bp, Hooks.bpInView, Hooks.bpPose = BP, BP.inView, BP.poseInterval
        BP.inView = function() return true end
        BP.poseInterval = function() return 0 end
        return true
    end
    return "BodyPlacement not found"
end

function Hooks.restoreCulling()
    if Hooks.bp then
        Hooks.bp.inView = Hooks.bpInView
        Hooks.bp.poseInterval = Hooks.bpPose
        Hooks.bp = nil
    end
end

function Hooks.install()
    local status = {}
    status.forcePoseAll = rec.cfg.FORCE_POSE_ALL and Hooks.installCulling() or false
    local ps = Players.LocalPlayer:FindFirstChildOfClass("PlayerScripts")
        or Players.LocalPlayer:FindFirstChild("PlayerScripts")
    local D = E.safeRequire(ps and E.findPath(ps, "Game.FxReal.Deaths"))
    if D and type(D.play) == "function" then
        local orig = D.play
        Hooks.deaths, Hooks.deathsPlay = D, orig
        local wrapper = function(self, pos, yaw, typeDead, ...)
            local r = orig(self, pos, yaw, typeDead, ...)
            if r and E.running then
                local ok, err = pcall(E.onDeathPlayed, self, pos, yaw, typeDead)
                if not ok then
                    E.stats.hookErrors = E.stats.hookErrors + 1
                    E.lastHookErr = tostring(err)
                end
            end
            return r
        end
        Hooks.deathsWrapper = wrapper
        D.play = wrapper
        status.deaths = true
    else
        status.deaths = "FxReal.Deaths not found"
    end
    local found = 0
    if getgc then
        local ok = pcall(function()
            for _, v in pairs(getgc(true)) do
                if type(v) == "table" and type(rawget(v, "died")) == "function"
                    and type(rawget(v, "wasGone")) == "function" then
                    local orig = rawget(v, "died")
                    local w = function(selfObj, uid, weapon, ...)
                        E.pendingVictim, E.pendingWeapon = uid, weapon
                        local a, b, c = orig(selfObj, uid, weapon, ...)
                        E.pendingVictim, E.pendingWeapon = nil, nil
                        return a, b, c
                    end
                    rawset(v, "died", w)
                    Hooks.died = Hooks.died or {}
                    Hooks.died[#Hooks.died + 1] = { obj = v, orig = orig, wrap = w }
                    found = found + 1
                end
            end
        end)
        if not ok then found = -1 end
    end
    status.diedHook = found
    if rec.cfg.BOTH_VIEWS then
        local okBV, res = pcall(Hooks.installBothViews)
        status.bothViews = okBV and res or ("error: " .. tostring(res))
    else
        status.bothViews = false
    end
    return status
end

-- [2.10.0/VGVIEWS] RECORD BOTH VIEWS. Voxel Gun builds your third-person body
-- only while you are in third person (CharacterRuntime.frame -> RemoteBodies
-- :setSelfPose) and poses the first-person rig only while you are in first
-- person (CombatClient -> ViewmodelRuntime:setVisible(not ViewMode.isBehind())).
-- While capturing, both are kept posed by the GAME'S OWN code paths:
--   * RemoteBodies:update is preceded by the same self-pose the game computes in
--     third person (body render position, controller yaw/pitch, getPose anim),
--     and the game's setSelfPose(nil) on leaving third person is ignored while
--     you are alive;
--   * ViewmodelRuntime:setVisible(false) issued BECAUSE of third person is
--     turned into setVisible(true). The rig is placed from the eye camera
--     (CameraController:getCFrame, never the pulled-back one).
-- What is not in use is hidden on YOUR screen only, via
-- LocalTransparencyModifier (the recorder writes Transparency, not that).
-- Everything is restored when capture stops.
function Hooks.installBothViews()
    if Hooks.bv then return true end
    local ps = Players.LocalPlayer:FindFirstChildOfClass("PlayerScripts")
        or Players.LocalPlayer:FindFirstChild("PlayerScripts")
    local g = ps and ps:FindFirstChild("Game")
    local VM = E.safeRequire(g and g:FindFirstChild("ViewMode"))
    local CR = E.safeRequire(g and g:FindFirstChild("CharacterRuntime"))
    local RB = E.safeRequire(g and g:FindFirstChild("RemoteBodies"))
    local VR = E.safeRequire(g and g:FindFirstChild("ViewmodelRuntime"))
    if not (VM and CR and RB and VR and type(CR.frame) == "function" and type(RB.update) == "function"
        and type(RB.setSelfPose) == "function" and type(VR.setVisible) == "function"
        and type(VM.isBehind) == "function") then
        return "view modules not found"
    end
    local bv = { VM = VM, CR = CR, RB = RB, VR = VR, frame = CR.frame, setSelfPose = RB.setSelfPose,
        update = RB.update, setVisible = VR.setVisible }
    Hooks.bv = bv
    if getgc then
        pcall(function()
            for _, v in pairs(getgc(true)) do
                if type(v) == "table" then
                    local mt = getmetatable(v)
                    if mt == CR and rawget(v, "bodies") then E.cr = v end
                    if mt == VR and rawget(v, "_rigs") then E.vr = v end
                end
            end
        end)
    end
    local function forcing() return E.running and rec.cfg.BOTH_VIEWS end
    bv.frameW = function(self, dt) E.cr = self; return bv.frame(self, dt) end
    bv.setSelfPoseW = function(self, p)
        if p == nil and forcing() then
            local cr = E.cr
            if cr and cr.bodies == self and cr.alive and cr.controller then return end
        end
        return bv.setSelfPose(self, p)
    end
    bv.updateW = function(self, t, dt)
        if forcing() then
            local cr = E.cr
            if cr and cr.bodies == self and cr.alive and cr.controller and not VM.isBehind() then
                local ok = pcall(E.feedSelfPose, cr, self)
                if not ok then E.stats.hookErrors = E.stats.hookErrors + 1 end
            end
        end
        return bv.update(self, t, dt)
    end
    bv.setVisibleW = function(self, v)
        E.vr = self
        E.vmGameVisible = v
        if v == false and forcing() and VM.isBehind() then
            return bv.setVisible(self, true)
        end
        return bv.setVisible(self, v)
    end
    CR.frame, RB.setSelfPose, RB.update, VR.setVisible =
        bv.frameW, bv.setSelfPoseW, bv.updateW, bv.setVisibleW
    -- already in third person: the game will not ask again, so show it now
    if E.vr and VM.isBehind() then
        E.vmGameVisible = false
        pcall(bv.setVisible, E.vr, true)
    end
    pcall(function()
        bv.conn = VM.changed:connect(function(third)
            if E.running then
                E.event("X", { t = E.t(), ev = "ViewMode", a = { third == true, VM.zoomed == true } })
            end
        end)
    end)
    E.decl("N", { t = E.t(), note = "views", thirdPerson = VM.thirdPerson, zoomed = VM.zoomed })
    return true
end

-- Runs on the game's thread inside RemoteBodies:update: plain data only.
function E.feedSelfPose(cr, bodies)
    local tbl = E.selfPoseTbl
    if not tbl then
        tbl = { position = Vector3.zero, yaw = 0, pitch = 0, anim = 0 }
        E.selfPoseTbl = tbl
    end
    local c = cr.controller
    local body = c.body
    tbl.position = (body.renderPosition and body:renderPosition()) or body.position
    tbl.yaw = c.yaw
    tbl.pitch = c.pitch
    tbl.anim = (c.getPose and c:getPose(cr._pose).anim) or 0
    if bodies._selfPose ~= tbl then
        Hooks.bv.setSelfPose(bodies, tbl)
        E.selfForced = true
    end
end

-- Per sample (executor thread): hide whichever view is not in use on the
-- local screen only. Writes only on change.
function E.applyLocalHide()
    local bv = Hooks.bv
    if not bv then return end
    local behind = bv.VM.isBehind()
    local act = E.active
    for i = 1, E.activeN do
        local r = act[i]
        local want
        if r.ent.cls == "self" then
            want = behind and 0 or 1
        elseif r.ent.kind == "viewmodel" then
            want = behind and 1 or 0
        end
        if want and r.ltm ~= want then
            r.ltm = want
            pcall(function() r.inst.LocalTransparencyModifier = want end)
            E.ltmTouched = E.ltmTouched or {}
            E.ltmTouched[r.inst] = true
        end
    end
end

function Hooks.restoreBothViews()
    local bv = Hooks.bv
    if not bv then return end
    if bv.CR.frame == bv.frameW then bv.CR.frame = bv.frame end
    if bv.RB.setSelfPose == bv.setSelfPoseW then bv.RB.setSelfPose = bv.setSelfPose end
    if bv.RB.update == bv.updateW then bv.RB.update = bv.update end
    if bv.VR.setVisible == bv.setVisibleW then bv.VR.setVisible = bv.setVisible end
    if bv.conn then pcall(function() bv.conn:Disconnect() end) end
    local behind = bv.VM.isBehind()
    -- hand the views back exactly as the game would have them
    if E.selfForced and not behind and E.cr and E.cr.bodies then
        pcall(bv.setSelfPose, E.cr.bodies, nil)
    end
    if E.vr and behind then pcall(bv.setVisible, E.vr, false) end
    for inst in pairs(E.ltmTouched or {}) do
        pcall(function() inst.LocalTransparencyModifier = 0 end)
    end
    E.ltmTouched, E.selfForced, E.selfPoseTbl = nil, nil, nil
    Hooks.bv = nil
end

function Hooks.restore()
    Hooks.restoreBothViews()
    Hooks.restoreCulling()
    if Hooks.deaths then
        if Hooks.deaths.play == Hooks.deathsWrapper then Hooks.deaths.play = Hooks.deathsPlay end
        Hooks.deaths = nil
    end
    if Hooks.died then
        for _, h in ipairs(Hooks.died) do
            if rawget(h.obj, "died") == h.wrap then rawset(h.obj, "died", h.orig) end
        end
        Hooks.died = nil
    end
end

----------------------------------------------------------------
-- Game events: passive OnClientEvent listeners on the s2c remotes
----------------------------------------------------------------
E.EVENT_DENY = {
    ["Char.Snapshots"] = true, ["Char.State"] = true, ["Match.Scoreboard"] = true,
    ["Self.Vitals"] = true, ["Self.Ammo"] = true,
}
E.EVENT_DENY_PREFIX = { "Lobby.", "Session.", "Gift", "Clan", "Friend", "Vote.", "Room.",
    "Server.", "Dev.", "Tutorial.", "Leaderboard", "Profile", "Codes", "Shop", "Bank", "Quest" }

function E.sanitize(v, depth)
    local ty = typeof(v)
    if ty == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return tostring(v) end
        return v
    elseif ty == "string" then return #v > 200 and v:sub(1, 200) or v
    elseif ty == "boolean" then return v
    elseif ty == "nil" then return "nil"
    elseif ty == "Vector3" then return { v.X, v.Y, v.Z }
    elseif ty == "CFrame" then return { v:GetComponents() }
    elseif ty == "Instance" then return "inst:" .. v.Name
    elseif ty == "buffer" then return "buffer:" .. buffer.len(v)
    elseif ty == "table" then
        if depth >= 2 then return "table" end
        local out, n = {}, 0
        for k, x in pairs(v) do
            n = n + 1
            if n > 24 then break end
            out[tostring(k)] = E.sanitize(x, depth + 1)
        end
        return out
    end
    return tostring(v)
end

function E.eventAllowed(name)
    if E.EVENT_DENY[name] then return false end
    for _, p in ipairs(E.EVENT_DENY_PREFIX) do
        if name:sub(1, #p) == p then return false end
    end
    return true
end

function E.connectRemotes()
    local net = ReplicatedStorage:FindFirstChild("Net")
    if not net then return 0 end
    local n = 0
    for _, r in ipairs(net:GetChildren()) do
        if (r:IsA("RemoteEvent") or r:IsA("UnreliableRemoteEvent")) and E.eventAllowed(r.Name) then
            local name = r.Name
            E.conns[#E.conns + 1] = r.OnClientEvent:Connect(function(...)
                if not E.running or not rec.cfg.SRC_EVENTS then return end
                local args = table.pack(...)
                local a = {}
                for i = 1, args.n do a[i] = E.sanitize(args[i], 0) end
                E.event("X", { t = E.t(), ev = name, a = a })
                E.stats.events = E.stats.events + 1
                if E.session then E.session.events = E.session.events + 1 end
            end)
            n = n + 1
        end
    end
    return n
end

----------------------------------------------------------------
-- Containers
----------------------------------------------------------------
function E.enterAll(root)
    for _, d in ipairs(root:GetDescendants()) do
        if d:IsA("BasePart") then E.enter(d) end
    end
end

function E.leaveAllOf(ckind)
    for _, r in pairs(E.parts) do
        if r.ckind == ckind and r.inWorld then E.setInWorld(r, false) end
    end
end

function E.watch(slot, inst)
    if E.cconns[slot] then
        for _, cn in ipairs(E.cconns[slot]) do pcall(cn.Disconnect, cn) end
    end
    E.cconns[slot] = nil
    E.C[slot] = inst
    if not inst then return end
    E.cconns[slot] = {
        inst.DescendantAdded:Connect(function(d)
            if d:IsA("BasePart") then E.enter(d) end
        end),
        inst.DescendantRemoving:Connect(function(d)
            if d:IsA("BasePart") then E.leave(d) end
        end),
    }
end

function E.attachRemotePlayers(rp)
    if E.C.rp and E.C.rp ~= rp then E.leaveAllOf("rp"); E.leaveAllOf("fx") end
    E.watch("rp", rp)
    E.C.fx = rp and rp:FindFirstChild("Fx") or nil
    if E.cconns.rpChild then
        for _, cn in ipairs(E.cconns.rpChild) do pcall(cn.Disconnect, cn) end
        E.cconns.rpChild = nil
    end
    if rp then
        E.cconns.rpChild = {
            rp.ChildAdded:Connect(function(c)
                if c.Name == "Fx" and c:IsA("Folder") then E.C.fx = c end
            end),
        }
        E.enterAll(rp)
        E.dbg("attached workspace.RemotePlayers")
    end
end

function E.attachCamera(cam)
    if E.C.cam and E.C.cam ~= cam then E.leaveAllOf("cam") end
    E.watch("cam", cam)
    if cam then E.enterAll(cam) end
end

function E.attachMap(map)
    if E.C.map and E.C.map ~= map then E.leaveAllOf("map") end
    E.watch("map", map)
    if map then
        E.enterAll(map)
        E.decl("N", { t = E.t(), note = "map", name = map.Name })
        E.dbg("attached workspace.Map")
    end
end

-- Re-apply Sources toggles and the player filter to what is already tracked:
-- parts that are no longer allowed leave (an explicit '-'), newly allowed
-- ones enter. Event-driven otherwise; this runs only when a toggle changes.
function E.refilter()
    if not E.running then return end
    -- Snapshot first: E.enter may retire a record and re-declare the same
    -- Instance key, and assigning a new key during pairs() is undefined.
    local live = {}
    for part, r in pairs(E.parts) do
        if r.inWorld then live[#live + 1] = part end
    end
    for _, part in ipairs(live) do E.enter(part) end
    for _, slot in ipairs({ "rp", "cam", "map" }) do
        local c = E.C[slot]
        if c then E.enterAll(c) end
    end
    E.dbg("refilter after a Sources / player-filter change")
end

----------------------------------------------------------------
-- Engine start / stop (driven by rec:_syncEngine)
----------------------------------------------------------------
function E.start()
    if E.running then return end
    E.reset()
    E.running = true
    E.hookStatus = Hooks.install()
    E.decl("N", { t = 0, note = "hooks", status = E.hookStatus })
    E.remoteCount = E.connectRemotes()
    E.attachRemotePlayers(workspace:FindFirstChild("RemotePlayers"))
    E.attachCamera(workspace.CurrentCamera)
    E.attachMap(workspace:FindFirstChild("Map"))
    E.conns[#E.conns + 1] = workspace.ChildAdded:Connect(function(c)
        if not E.running then return end
        if c.Name == "RemotePlayers" and c:IsA("Folder") then E.attachRemotePlayers(c)
        elseif c.Name == "Map" then E.attachMap(c) end
    end)
    E.conns[#E.conns + 1] = workspace.ChildRemoved:Connect(function(c)
        if not E.running then return end
        if c == E.C.rp then E.leaveAllOf("rp"); E.leaveAllOf("fx"); E.watch("rp", nil); E.C.fx = nil
        elseif c == E.C.map then E.leaveAllOf("map"); E.watch("map", nil) end
    end)
    E.conns[#E.conns + 1] = workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
        if E.running then E.attachCamera(workspace.CurrentCamera) end
    end)
    local bound = pcall(function()
        RunService:BindToRenderStep("ROCORDER_VG_Sample", Enum.RenderPriority.Last.Value + 10,
            function() E.sample(false) end)
    end)
    if bound then
        E.unbind = function()
            pcall(function() RunService:UnbindFromRenderStep("ROCORDER_VG_Sample") end)
        end
    else
        local cn = RunService.RenderStepped:Connect(function() E.sample(false) end)
        E.unbind = function() cn:Disconnect() end
    end
end

function E.stop()
    if not E.running then return end
    E.sample(true)
    E.running = false
    if E.unbind then E.unbind(); E.unbind = nil end
    for _, cn in ipairs(E.conns) do pcall(cn.Disconnect, cn) end
    E.conns = {}
    for _, list in pairs(E.cconns) do
        for _, cn in ipairs(list) do pcall(cn.Disconnect, cn) end
    end
    E.cconns = {}
    E.C = {}
    for _, cn in pairs(E.bodyWatch) do pcall(cn.Disconnect, cn) end
    for _, r in pairs(E.parts) do
        for _, cn in ipairs(r.conns) do pcall(cn.Disconnect, cn) end
    end
    Hooks.restore()
end

-- Roster for the Record tab + the live 3D view: one pass over tracked parts.
function E.roster()
    local out = { rows = {}, counts = {}, total = 0, emitting = 0, parts = 0,
        activeParts = E.activeN or 0 }
    if not E.running then return out end
    local byEnt = {}
    for _, r in pairs(E.parts) do
        local ent = r.ent
        local b = byEnt[ent]
        if not b then
            b = { ent = ent, inWorld = 0, total = 0, weapon = nil, anchor = nil }
            byEnt[ent] = b
        end
        b.total = b.total + 1
        if r.inWorld then
            b.inWorld = b.inWorld + 1
            out.parts = out.parts + 1
            if not b.anchor or r.inst.Name == "Bip001 Head" then b.anchor = r.inst end
            if not b.weapon and r.rig:sub(1, 6) == "weapon" then b.weapon = r.rig end
        end
    end
    local camPos = workspace.CurrentCamera and workspace.CurrentCamera.CFrame.Position
    for ent, b in pairs(byEnt) do
        local key
        if ent.kind == "body" then key = (ent.cls == "self") and "self" or ent.cls
        elseif ent.kind == "aux" then key = "fx"
        else key = ent.kind end
        out.counts[key] = (out.counts[key] or 0) + ((b.inWorld > 0) and 1 or 0)
        if (key == "player" or key == "bot" or key == "self")
            or (key == "viewmodel" and b.inWorld > 0) then
            local dist
            if camPos and b.anchor and b.anchor.Parent then
                dist = (b.anchor.Position - camPos).Magnitude
            end
            out.rows[#out.rows + 1] = { source = key, uid = ent.uid or ent.eid, name = ent.name,
                inWorld = b.inWorld, total = b.total, weapon = b.weapon, dist = dist,
                anchor = b.anchor, emitting = b.inWorld > 0, eid = ent.eid }
            out.total = out.total + 1
            if b.inWorld > 0 then out.emitting = out.emitting + 1 end
        end
    end
    table.sort(out.rows, function(a, c) return (a.dist or 1e9) < (c.dist or 1e9) end)
    return out
end

----------------------------------------------------------------
-- Session: one recording file + its sidecars
----------------------------------------------------------------
local Session = {}
Session.__index = Session

function Session.new(kind)
    local base = newRecordingBase(kind)
    local folder = recordingFolderPath(base)
    if not isfolder(folder) then pcall(makefolder, folder) end
    local s = setmetatable({
        kind = kind, base = base, folder = folder,
        path = folder .. "/" .. base .. ".vgrec",
        startClock = os.clock(), startedAt = os.time(), t0 = E.t(),
        frames = 0, deaths = 0, events = 0, sampleMsSum = 0, sampleMsMax = 0,
        lastFlush = os.clock(), healthAt = os.clock(),
    }, Session)
    return s
end

function Session:header(extra)
    local studs
    pcall(function()
        local WS = E.safeRequire(E.findPath(ReplicatedStorage, "Shared.Config.WorldScale"))
        studs = WS and WS.STUDS_PER_METRE
    end)
    local h = {
        format = REC_FORMAT, recorder = ROCORDER_VERSION, game = "Voxel Gun",
        source = (self.kind == "clip") and "instant-replay" or "session",
        placeId = game.PlaceId, gameId = game.GameId, jobId = game.JobId,
        placeName = lookupGameName(game.PlaceId),
        startedAt = self.startedAt, serverTime = workspace:GetServerTimeNow(),
        localUserId = Players.LocalPlayer.UserId, localName = Players.LocalPlayer.Name,
        requestedHz = rec.cfg.TICK_RATE, keyframeEvery = rec.cfg.KEYFRAME_SEC,
        t0 = self.t0, studsPerMetre = studs, viewmodelScale = 0.25,
        units = "studs, Roblox world space (Y up); quaternions x,y,z,w; t = engine "
            .. "seconds, subtract t0",
        assetsFolder = "../../assets",
        sources = {},
    }
    for _, d in ipairs(settingsForGroup("Sources")) do h.sources[d.key] = rec.cfg[d.key] end
    if extra then for k, v in pairs(extra) do h[k] = v end end
    return "H " .. jenc(h)
end

function Session:open()
    self.w = Writer.new(self.path, self:header())
    if rec.cfg.DEBUG then
        self.dbgW = Writer.new(self.folder .. "/" .. self.base .. ".debug.log",
            fmt("ROCORDER %s (Voxel Gun) debug log for %s", ROCORDER_VERSION, self.base))
    end
    -- Bring the file up to date with everything the engine already declared
    -- (it may have been running for Instant Replay), then force a full frame.
    for _, line in ipairs(E.decls) do self.w:line(line) end
    -- [2.11.0/VGPARTICLES] particles on the engine clock (E.t), the .vgrec time base
    if self.kind ~= "clip" and rec.cfg.SRC_PARTICLES then
        local okP, capOrErr = pcall(PB.start, { root = workspace, clock = E.t })
        if okP then self.pb = capOrErr
        else E.dbg("particle capture failed to start: " .. tostring(capOrErr)) end
    end
    E.forceFull = true
    self:writeMeta(false)
    self.w:flush()
end

function Session:elapsed() return os.clock() - self.startClock end

function Session:writeHealth()
    local el = self:elapsed()
    local h = { t = E.t(), note = "health", frames = self.frames,
        achievedHz = el > 0 and self.frames / el or 0,
        sampleMsAvg = self.frames > 0 and self.sampleMsSum / self.frames or 0,
        sampleMsMax = self.sampleMsMax, activeParts = E.activeN,
        bytes = self.w.bytes, writeFailures = self.w.failures, hookErrors = E.stats.hookErrors }
    self.w:line("N " .. jenc(h))
    E.dbg(fmt("health: %.2f Hz, %.2f ms avg sample, %d active parts, %d B, %d write failures",
        h.achievedHz, h.sampleMsAvg, h.activeParts, h.bytes, h.writeFailures))
    self:writeMeta(false)
end

function Session:buildMeta(complete)
    local el = (self.stopClock or os.clock()) - self.startClock
    local ids = {}
    for _, id in ipairs(E.assetOrder) do ids[#ids + 1] = id end
    return {
        format = META_FORMAT, recFormat = REC_FORMAT, recorder = ROCORDER_VERSION,
        complete = complete, source = (self.kind == "clip") and "instant-replay" or "session",
        file = self.base .. ".vgrec", placeId = game.PlaceId, gameId = game.GameId,
        jobId = game.JobId, placeName = lookupGameName(game.PlaceId),
        startedAt = self.startedAt, durationSec = el, frameCount = self.frames,
        requestedHz = rec.cfg.TICK_RATE, achievedHz = el > 0 and self.frames / el or 0,
        sampleMsAvg = self.frames > 0 and self.sampleMsSum / self.frames or 0,
        sampleMsMax = self.sampleMsMax, deaths = self.deaths, events = self.events,
        byteCount = (self.w and self.w.bytes or 0) + (self.w and #table.concat(self.w.buf, "\n") or 0),
        writer = self.w and { failures = self.w.failures, lastErr = self.w.lastErr,
            flushMsMax = self.w.flushMsMax } or nil,
        hooks = E.hookStatus, remotes = E.remoteCount,
        assetIds = ids, assetKinds = E.assetKinds,
        particles = self.particles,
    }
end

function Session:writeMeta(complete)
    pcall(writefile, self.folder .. "/" .. self.base .. ".meta.json", jenc(self:buildMeta(complete)))
end

function Session:closeParticles()
    if not self.pb then return end
    local okS, doc = pcall(function() return self.pb:stop() end)
    self.pb = nil
    if not okS or type(doc) ~= "table" then
        E.dbg("particle capture failed to stop: " .. tostring(doc))
        return
    end
    doc.recordingT0 = self.t0
    doc.recording = self.base .. ".vgrec"
    pcall(writefile, self.folder .. "/" .. self.base .. ".pbjson", jenc(doc))
    -- particle textures join the post-recording extraction like every other image
    for _, tex in ipairs(doc.textures or {}) do
        local id = assetIdOf(tex)
        if id and not E.assetKinds[id] then
            E.assetKinds[id] = "image"
            E.assetOrder[#E.assetOrder + 1] = id
        end
    end
    local ne = 0
    for _ in pairs(doc.emitters or {}) do ne = ne + 1 end
    self.particles = { file = self.base .. ".pbjson", emitters = ne, events = #(doc.events or {}),
        emits = doc.stats and doc.stats.emits or 0, textures = #(doc.textures or {}) }
    E.dbg(fmt("particles: %d emitters, %d events, %d Emit calls, %d textures",
        ne, self.particles.events, self.particles.emits, self.particles.textures))
end

function Session:close()
    self.stopClock = os.clock()
    self:closeParticles()
    local el = self:elapsed()
    self.w:line("M " .. jenc({ t = E.t(), frames = self.frames,
        achievedHz = el > 0 and self.frames / el or 0, stats = E.stats,
        assets = E.assetOrder, assetKinds = E.assetKinds }))
    if not self.w:flush() then task.wait(0.2); self.w:flush() end
    E.dbg(fmt("STOP after %.2fs: %d frames (%.2f Hz of %d requested), %d deaths, %d events, "
        .. "%.2f ms avg sample, %d B, %d write failures", el, self.frames,
        el > 0 and self.frames / el or 0, rec.cfg.TICK_RATE, self.deaths, self.events,
        self.frames > 0 and self.sampleMsSum / self.frames or 0, self.w.bytes, self.w.failures))
    if self.dbgW then self.dbgW:flush() end
    self:writeMeta(true)
end

----------------------------------------------------------------
-- Instant Replay: ring of frame/event lines in memory. A clip starts on a
-- keyframe (which restates every dynamic part), with the static parts
-- restated from their last written state.
----------------------------------------------------------------
local Replay = {}
Replay.__index = Replay

function Replay.new() return setmetatable({ ring = {}, head = 1, count = 0 }, Replay) end

function Replay:push(t, line, isKey)
    self.ring[#self.ring + 1] = { t = t, line = line, key = isKey }
    self.count = self.count + 1
    -- Retain the buffer plus one keyframe interval, so a clip of the full
    -- buffer length can still start on a keyframe.
    local keep = (rec.cfg.IR_BUFFER_SEC or 30) + (rec.cfg.KEYFRAME_SEC or 2) + 1
    local ring, h = self.ring, self.head
    while h <= #ring and t - ring[h].t > keep do
        ring[h] = false
        h = h + 1
        self.count = self.count - 1
    end
    self.head = h
    if h > 4096 then
        local nr = table.move(ring, h, #ring, 1, {})
        self.ring, self.head = nr, 1
    end
end

function Replay:seconds()
    local ring = self.ring
    if self.count <= 0 then return 0 end
    local first = ring[self.head]
    local last = ring[#ring]
    if not first or not last then return 0 end
    return math.min(last.t - first.t, rec.cfg.IR_BUFFER_SEC or 30)
end

function Replay:clear() self.ring = {}; self.head = 1; self.count = 0 end

function Replay:save(seconds)
    local ring = self.ring
    if self.count == 0 then return nil, "buffer empty" end
    local nowT = ring[#ring].t
    local cutoff = nowT - seconds
    local startI
    for i = #ring, self.head, -1 do
        local e = ring[i]
        if e and e.key and e.t <= cutoff then startI = i; break end
    end
    if not startI then
        for i = self.head, #ring do
            local e = ring[i]
            if e and e.key then startI = i; break end
        end
    end
    if not startI then return nil, "no keyframe buffered yet" end
    local s = Session.new("clip")
    s.t0 = ring[startI].t
    s.startedAt = os.time() - math.floor(nowT - s.t0 + 0.5)
    local w = Writer.new(s.path, s:header({ clipSeconds = nowT - s.t0 }))
    for _, line in ipairs(E.decls) do w:line(line) end
    local stat = E.staticTokens({})
    if #stat > 0 then
        w:line("F! " .. fmt("%.4f", s.t0 - 0.0001) .. " " .. table.concat(stat, " "))
    end
    local frames = 0
    for i = startI, #ring do
        local e = ring[i]
        if e then
            w:line(e.line)
            if e.line:sub(1, 1) == "F" then frames = frames + 1 end
        end
    end
    w:line("M " .. jenc({ t = nowT, frames = frames, assets = E.assetOrder,
        assetKinds = E.assetKinds }))
    w:flush()
    s.w = w
    s.frames = frames
    s.stopClock = s.startClock
    local meta = s:buildMeta(true)
    meta.durationSec = nowT - s.t0
    meta.achievedHz = meta.durationSec > 0 and frames / meta.durationSec or 0
    pcall(writefile, s.folder .. "/" .. s.base .. ".meta.json", jenc(meta))
    return s, frames, nowT - s.t0
end

----------------------------------------------------------------
-- Asset extraction: never during a recording, paced, from preserved copies
----------------------------------------------------------------
local X = { budgetStart = 0 }

function X.pace()
    if os.clock() - X.budgetStart >= (rec.cfg.EXTRACT_BUDGET_MS or 4) / 1000 then
        task.wait()
        X.budgetStart = os.clock()
    end
end

function X.toContent(ref)
    local ok, c = pcall(function() return Content.fromUri(ref) end)
    if ok and c then return c end
    return ref
end

function X.numArray(arr)
    local n = #arr
    if n == 0 then return "[]" end
    local pieces = table.create(n)
    for i = 1, n do
        local v = arr[i]
        pieces[i] = (v == math.floor(v)) and fmt("%d", v) or fmt("%.6g", v)
        if i % 2000 == 0 then X.pace() end
    end
    return "[" .. table.concat(pieces, ",") .. "]"
end

function X.mesh(entry)
    local content
    local inst = entry.inst
    if inst and inst.Parent and inst:IsA("MeshPart") and entry.role == "mesh" then
        local ok, mc = pcall(function() return inst.MeshContent end)
        if ok and mc then content = mc end
    end
    content = content or X.toContent(entry.ref)
    local ok, em = pcall(function() return AssetService:CreateEditableMeshAsync(content) end)
    if not ok or not em then return nil, "CreateEditableMeshAsync: " .. tostring(em) end
    X.budgetStart = os.clock()
    local verts, faces, faceUVs, idMap = {}, {}, {}, {}
    local okV, err = pcall(function()
        for i, vid in ipairs(em:GetVertices()) do
            idMap[vid] = i - 1
            local p = em:GetPosition(vid)
            verts[#verts + 1] = p.X; verts[#verts + 1] = p.Y; verts[#verts + 1] = p.Z
            if i % 500 == 0 then X.pace() end
        end
        local uvCache = {}
        local function uv(id)
            if id == nil then return 0, 0 end
            local c = uvCache[id]
            if c then return c[1], c[2] end
            local okU, u = pcall(em.GetUV, em, id)
            if okU and u then uvCache[id] = { u.X, u.Y }; return u.X, u.Y end
            uvCache[id] = { 0, 0 }
            return 0, 0
        end
        for i, fid in ipairs(em:GetFaces()) do
            local fv = em:GetFaceVertices(fid)
            if fv and #fv >= 3 then
                local a, b, c = idMap[fv[1]], idMap[fv[2]], idMap[fv[3]]
                if a and b and c then
                    faces[#faces + 1] = a; faces[#faces + 1] = b; faces[#faces + 1] = c
                    local fuv
                    pcall(function() fuv = em:GetFaceUVs(fid) end)
                    for k = 1, 3 do
                        local u, v = uv(fuv and fuv[k])
                        faceUVs[#faceUVs + 1] = u; faceUVs[#faceUVs + 1] = v
                    end
                end
            end
            if i % 300 == 0 then X.pace() end
        end
    end)
    pcall(em.Destroy, em)
    if not okV then return nil, "walk: " .. tostring(err) end
    if #faces == 0 then return nil, "no faces" end
    return table.concat({ '{"format":"', GEOM_FORMAT, '","verts":', X.numArray(verts),
        ',"faces":', X.numArray(faces), ',"faceUVs":', X.numArray(faceUVs), '}' }), #verts / 3
end

function X.image(entry)
    local ok, ei = pcall(function()
        return AssetService:CreateEditableImageAsync(X.toContent(entry.ref))
    end)
    if not ok or not ei then return nil, "CreateEditableImageAsync: " .. tostring(ei) end
    X.budgetStart = os.clock()
    local sz = ei.Size
    local w, h = math.floor(sz.X), math.floor(sz.Y)
    if w <= 0 or h <= 0 then pcall(ei.Destroy, ei); return nil, "zero-size image" end
    local rowStride = w * 4
    local stripRows = math.max(4, math.min(h, math.floor(65536 / rowStride)))
    local acc = buffer.create(w * h * 4)
    for y = 0, h - 1, stripRows do
        local sh = math.min(stripRows, h - y)
        local okR, strip = pcall(function()
            return ei:ReadPixelsBuffer(Vector2.new(0, y), Vector2.new(w, sh))
        end)
        if not okR or not strip then
            pcall(ei.Destroy, ei)
            return nil, "ReadPixelsBuffer: " .. tostring(strip)
        end
        buffer.copy(acc, y * rowStride, strip, 0, sh * rowStride)
        X.pace()
    end
    pcall(ei.Destroy, ei)
    return fmt("ROCORDER-RGBA8\n%d\n%d\n", w, h) .. buffer.tostring(acc), w .. "x" .. h
end

-- Extraction must wait while a recording is open; while only Instant Replay
-- is buffering it may run when the setting allows it.
-- Returns the reason extraction must wait right now, or nil. A pause the
-- user asked for wins over every automatic one so the panel can say so.
function X.mustWait()
    if Extract.userPaused then return "paused by you" end
    if not rec.cfg.EXTRACT_ASSETS then return "Extract assets is off" end
    if PRES.recording then return "a recording is running" end
    if E.running and not rec.cfg.EXTRACT_WHILE_BUFFERING then
        return "Instant Replay is buffering"
    end
    return nil
end

-- Read-modify-write the job's meta sidecar. An extraction that was stopped
-- leaves the recording WITHOUT assets it needs; that is recorded where the
-- Files tab and the importer's user will see it, never left silent.
function X.markMeta(job, fields)
    if not job.base then return end
    local path = job.folder .. "/" .. job.base .. ".meta.json"
    local meta = rec:_readJSON(path)
    if not meta then return end
    for k, v in pairs(fields) do meta[k] = v end
    pcall(writefile, path, jenc(meta))
    rec:_invalidateRecordingsCache()
end

function X.run(job)
    Extract.running = true
    Extract.done, Extract.failed, Extract.skipped = 0, 0, 0
    Extract.total = #job.order
    Extract.folder = job.folder
    local manifest = { format = "ROCORDER-VG-ASSETS/1", recorder = ROCORDER_VERSION, assets = {} }
    local mpath = job.folder .. "/" .. (job.base or "") .. ".assets.json"
    local dlog = job.base and (job.folder .. "/" .. job.base .. ".debug.log") or nil
    local function writeManifest() pcall(writefile, mpath, jenc(manifest)) end
    for i, id in ipairs(job.order) do
        while X.mustWait() and not Extract.cancel do
            Extract.paused = true
            Extract.pauseReason = X.mustWait()
            task.wait(0.25)
        end
        Extract.paused = false
        Extract.pauseReason = nil
        if Extract.cancel then break end
        local kind = (job.kinds and job.kinds[id]) or (PRES.byId[id] and PRES.byId[id].kind)
        local entry = PRES.byId[id] or { kind = kind, ref = "rbxassetid://" .. id, role = kind }
        Extract.current = id
        local path = ASSETS_FOLDER .. "/" .. id .. (kind == "mesh" and ".geom.json" or ".rgba")
        local res = { kind = kind, role = entry.role, src = entry.src, preserved = entry.inst ~= nil }
        if fileExists(path) then
            res.status = "cached"
            Extract.skipped = Extract.skipped + 1
        else
            local body, info
            if kind == "mesh" then body, info = X.mesh(entry) else body, info = X.image(entry) end
            if body then
                local okW, errW = pcall(writefile, path, body)
                if okW then
                    res.status = "ok"; res.info = info; res.bytes = #body
                else
                    res.status = "write_failed"; res.reason = tostring(errW)
                    Extract.failed = Extract.failed + 1
                end
            else
                res.status = "failed"; res.reason = tostring(info)
                Extract.failed = Extract.failed + 1
            end
            if dlog and appendfile then
                pcall(appendfile, dlog, fmt("[extract] %s %s %s %s\n", id, tostring(kind),
                    res.status, tostring(res.reason or res.info or "")))
            end
        end
        manifest.assets[id] = res
        Extract.done = i
        if i % 10 == 0 then writeManifest() end
        task.wait()
    end
    writeManifest()
    local cancelled = Extract.cancel == true
    local missing = 0
    if cancelled then
        -- Everything not yet on disk is now missing for this recording.
        for _, id in ipairs(job.order) do
            if not manifest.assets[id] then
                local kind = (job.kinds and job.kinds[id]) or (PRES.byId[id] and PRES.byId[id].kind)
                if not _isCached(id) then
                    missing = missing + 1
                    manifest.assets[id] = { kind = kind, status = "stopped" }
                else
                    manifest.assets[id] = { kind = kind, status = "cached" }
                end
            end
        end
        writeManifest()
        X.markMeta(job, { assetsIncomplete = true, assetsMissing = missing,
            assetsStoppedAt = os.time() })
        Extract.lastStopped = { base = job.base, missing = missing, total = #job.order }
        if dlog and appendfile then
            pcall(appendfile, dlog, fmt("[extract] STOPPED by user: %d of %d assets missing\n",
                missing, #job.order))
        end
    else
        X.markMeta(job, { assetsIncomplete = (Extract.failed > 0) or nil,
            assetsMissing = (Extract.failed > 0) and Extract.failed or nil, assetsStoppedAt = nil })
        Extract.lastStopped = nil
    end
    Extract.current = nil
    Extract.running = false
    Extract.cancel = nil
    if cancelled then
        notify("ROCORDER", fmt("Asset extraction STOPPED: %s is missing %d asset(s).",
            tostring(job.base), missing), 6)
    else
        notify("ROCORDER", fmt("Assets: %d extracted, %d cached, %d failed",
            Extract.done - Extract.skipped - Extract.failed, Extract.skipped, Extract.failed), 4)
    end
    return cancelled and "stopped" or "done"
end

-- One runner works through PRES.jobs; a job left by a previous instance is
-- resumed after a reload instead of being lost.
function X.runJobs()
    if Extract.running or PRES.runner then return end
    PRES.runner = true
    task.spawn(function()
        while true do
            local job
            for _, j in ipairs(PRES.jobs) do
                if not j.done then job = j; break end
            end
            if not job then break end
            local ok, result = pcall(X.run, job)
            if ok then
                -- "stopped" is final too: the user chose to drop this job, so
                -- the runner moves on to the next one instead of retrying it.
                job.done = true
                job.stopped = (result == "stopped") or nil
            else
                Extract.running = false
                break
            end
        end
        PRES.runner = nil
    end)
end

-- Controls behind the Assets panel buttons.
function X.pause() Extract.userPaused = true end
function X.resume() Extract.userPaused = nil end
function X.stop()
    if Extract.running then
        Extract.cancel = true
        Extract.userPaused = nil   -- a paused job must still reach its stop
        return true
    end
    return false
end

function X.queue(folder, base, order, kinds)
    local copy = {}
    for i, id in ipairs(order) do copy[i] = id end
    local k = {}
    for id, v in pairs(kinds or {}) do k[id] = v end
    PRES.jobs[#PRES.jobs + 1] = { folder = folder, base = base, order = copy, kinds = k, done = false }
    X.runJobs()
end

----------------------------------------------------------------
-- Coordinator — the same interface the generic recorder's UI drives
----------------------------------------------------------------
rec = {
    version       = ROCORDER_VERSION,
    edition       = "voxelgun",
    cfg           = loadSettings(),
    session       = nil,
    replay        = nil,
    scriptStart   = os.clock(),
    conns         = {},
    onStateChange = nil,
    engine        = E,
    extract       = Extract,
}
_G.ROCORDER_VG = rec
_G.ROCORDER = rec

function rec:_signalUI()
    if self.onStateChange then pcall(self.onStateChange) end
    if Indicator then Indicator:refresh() end
end

-- The engine runs whenever something consumes it: an open recording or the
-- Instant Replay buffer. Its hooks into the game live exactly that long.
function rec:_syncEngine()
    local want = (self.session ~= nil) or (self.cfg.IR_ENABLED == true)
    if want and not E.running then
        E.start()
    elseif not want and E.running then
        E.stop()
    end
    if self.cfg.IR_ENABLED and E.running then
        if not self.replay then
            self.replay = Replay.new()
            -- a fresh buffer needs a keyframe before anything can be saved
            E.forceFull = true
        end
        E.replay = self.replay
    else
        if self.replay then self.replay:clear() end
        self.replay = nil
        E.replay = nil
    end
end

function rec:Start()
    if self.session then return end
    local s = Session.new("session")
    self.session = s
    PRES.recording = true
    self:_syncEngine()
    E.session = s
    s.t0 = E.t()
    s:open()
    E.dbg(fmt("START %s  hooks=%s  remotes=%s", s.base, jenc(E.hookStatus or {}),
        tostring(E.remoteCount)))
    if game.GameId ~= VOXEL_GUN_GAME_ID then
        E.dbg(fmt("*** GameId %d is not Voxel Gun (%d): the containers this edition watches "
            .. "may not exist here", game.GameId, VOXEL_GUN_GAME_ID))
        notify("ROCORDER", "This is the Voxel Gun edition; this game is not Voxel Gun.", 5)
    end
    notify("ROCORDER", "Recording -> " .. s.base, 3)
    self:_signalUI()
end

function rec:Stop()
    local s = self.session
    if not s then return end
    E.sample(true)          -- whatever changed since the last frame
    E.session = nil
    self.session = nil
    PRES.recording = false
    s:close()
    self:_syncEngine()
    self:_invalidateRecordingsCache()
    local el = (s.stopClock or os.clock()) - s.startClock
    notify("ROCORDER", fmt("Saved %d frames @ %.1f Hz (asked %d Hz), %d deaths -> %s",
        s.frames, el > 0 and s.frames / el or 0, self.cfg.TICK_RATE, s.deaths, s.base), 5)
    if self.cfg.EXTRACT_ASSETS and #E.assetOrder > 0 then
        X.queue(s.folder, s.base, E.assetOrder, E.assetKinds)
    end
    self:_signalUI()
end

function rec:Toggle() if self.session then self:Stop() else self:Start() end end
function rec:IsRecording() return self.session ~= nil end

function rec:SaveReplay(seconds)
    if not self.cfg.IR_ENABLED or not self.replay then
        notify("ROCORDER", "Instant Replay is off - enable it in Settings.", 4)
        return nil, "IR off"
    end
    if self.replay.count == 0 then
        notify("ROCORDER", "Replay buffer is empty.", 3)
        return nil, "empty"
    end
    local ok, s, frames, secs = pcall(function()
        return self.replay:save(seconds or self.cfg.IR_BUFFER_SEC)
    end)
    if not ok then
        notify("ROCORDER", "Replay save threw: " .. tostring(s), 5)
        return nil, s
    end
    if not s then
        notify("ROCORDER", "Replay save failed: " .. tostring(frames), 5)
        return nil, frames
    end
    notify("ROCORDER", fmt("Saved %.1fs clip (%d frames) -> %s", secs, frames, s.base), 5)
    self:_invalidateRecordingsCache()
    if self.cfg.EXTRACT_ASSETS and #E.assetOrder > 0 then
        X.queue(s.folder, s.base, E.assetOrder, E.assetKinds)
    end
    self:_signalUI()
    return s.base
end

-- Re-queue extraction for an existing recording folder (e.g. one whose
-- extraction was cancelled). The asset list comes from its meta sidecar.
function rec:ExtractFolder(folder)
    local okL, files = pcall(listfiles, folder)
    if not okL then return false, "cannot list " .. tostring(folder) end
    for _, f in ipairs(files) do
        local norm = f:gsub("\\", "/")
        local name = norm:match("([^/]+)$") or norm
        if name:sub(-6) == ".vgrec" then
            local base = name:sub(1, -7)
            local meta = self:_readJSON(folder .. "/" .. base .. ".meta.json")
                or self:_readJSON(folder .. "/meta.json")
            local ids, kinds = meta and meta.assetIds, meta and meta.assetKinds
            if not ids then
                local okR, body = pcall(readfile, f)
                local last
                if okR then
                    for line in string.gmatch(body, "\nM [^\n]+") do last = line end
                end
                if last then
                    local okJ, m = pcall(HttpService.JSONDecode, HttpService, last:sub(4))
                    if okJ then ids, kinds = m.assets, m.assetKinds end
                end
            end
            if not ids then return false, "no asset list in " .. base end
            X.queue(folder, base, ids, kinds or {})
            return true, #ids
        end
    end
    return false, "no .vgrec in " .. tostring(folder)
end

-- Pause / resume / stop the asset extraction. Stopping leaves the recording
-- being extracted without the assets it still needs: it is marked
-- assetsIncomplete in its meta (Files tab: NO ASSETS) and can be finished
-- later with rec:ExtractFolder / the Files tab's Extract button.
function rec:PauseExtraction() X.pause(); self:_signalUI() end
function rec:ResumeExtraction() X.resume(); self:_signalUI() end
function rec:StopExtraction()
    local ok = X.stop()
    self:_signalUI()
    return ok
end
rec.CancelExtraction = rec.StopExtraction

function rec:Status()
    local s = self.session
    return {
        recording = s ~= nil, engine = E.running, version = ROCORDER_VERSION,
        t = s and s:elapsed() or nil, frames = s and s.frames or nil,
        bytes = s and s.w.bytes or nil, deaths = s and s.deaths or nil,
        activeParts = E.activeN, stats = E.stats, hooks = E.hookStatus,
        lastHookErr = E.lastHookErr,
        extract = { running = Extract.running, done = Extract.done, total = Extract.total,
            failed = Extract.failed, skipped = Extract.skipped, paused = Extract.paused,
            pauseReason = Extract.pauseReason, userPaused = Extract.userPaused == true,
            current = Extract.current, lastStopped = Extract.lastStopped },
        replaySeconds = self.replay and self.replay:seconds() or nil,
    }
end

-- ---- Files tab backend --------------------------------------------------
rec._recordingsCache = {}

function rec:_invalidateRecordingsCache(name)
    if name then self._recordingsCache[name] = nil else self._recordingsCache = {} end
end

function rec:_readJSON(path)
    if not (readfile and isfile and fileExists(path)) then return nil end
    local ok, body = pcall(readfile, path)
    if not ok or type(body) ~= "string" then return nil end
    local ok2, data = pcall(function() return HttpService:JSONDecode(body) end)
    return ok2 and data or nil
end

function rec:GetRecordings()
    if not listfiles then return {} end
    local out = {}
    if not (isfolder and isfolder(RECORDINGS_FOLDER)) then return out end
    local ok, subs = pcall(listfiles, RECORDINGS_FOLDER)
    if not ok or type(subs) ~= "table" then return out end
    for _, subPath in ipairs(subs) do
        local dir = subPath:gsub("\\", "/")
        local ok3, inner = pcall(listfiles, subPath)
        if ok3 and type(inner) == "table" then
            for _, p in ipairs(inner) do
                local norm = p:gsub("\\", "/")
                local name = norm:match("([^/]+)$") or norm
                if name:sub(-6) == ".vgrec" then
                    local base = name:sub(1, -7)
                    local meta = self:_readJSON(dir .. "/" .. base .. ".meta.json")
                        or self:_readJSON(dir .. "/meta.json")
                    local header
                    if not meta then
                        local okR, body = pcall(readfile, p)
                        if okR and type(body) == "string" then
                            local first = body:match("^H ([^\n]+)")
                            if first then
                                local okJ, h = pcall(HttpService.JSONDecode, HttpService, first)
                                if okJ then header = h end
                            end
                        end
                    end
                    local info = {
                        name = name, base = base, path = p, folder = dir,
                        size = (meta and meta.byteCount) or 0,
                        startedAt = (meta and meta.startedAt) or (header and header.startedAt),
                        durationSec = meta and (meta.durationSec or meta.duration) or nil,
                        frameCount = meta and (meta.frameCount or (meta.stats and meta.stats.frames)) or nil,
                        placeId = (meta and meta.placeId) or (header and header.placeId),
                        placeName = (meta and meta.placeName) or (header and header.placeName),
                        isClip = ((meta and meta.source) or (header and header.source)) == "instant-replay",
                        hasMeta = meta ~= nil,
                        recFormat = (meta and meta.recFormat) or (header and header.format),
                        achievedHz = meta and meta.achievedHz or nil,
                        complete = meta and (meta.complete == true) or false,
                        assetIds = meta and meta.assetIds or nil,
                        assetsIncomplete = meta and meta.assetsIncomplete == true or false,
                        assetsMissing = meta and meta.assetsMissing or nil,
                    }
                    if meta and meta.complete == nil then info.complete = nil end
                    if not info.placeName and info.placeId then
                        info.placeName = lookupGameName(info.placeId)
                    end
                    out[#out + 1] = info
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.name > b.name end)
    return out
end

function rec:DeleteRecording(name)
    if not delfile then return false, "executor lacks delfile" end
    if self.session and (self.session.base .. ".vgrec") == name then
        return false, "that recording is still open"
    end
    local base = name:gsub("%.vgrec$", "")
    local recFolder = recordingFolderPath(base)
    if isfolder and isfolder(recFolder) then
        for _, ext in ipairs({ ".vgrec", ".meta.json", ".assets.json", ".debug.log",
                               ".import_log.txt" }) do
            pcall(delfile, recFolder .. "/" .. base .. ext)
        end
        pcall(delfile, recFolder .. "/meta.json")
        pcall(delfile, recFolder .. "/assets.json")
        pcall(function() (delfolder or rmfolder)(recFolder) end)
    end
    self:_invalidateRecordingsCache(name)
    return true
end

function rec:_recordingAssetIds(info)
    local ids = {}
    if not info then return ids end
    if info.assetIds then
        for _, id in ipairs(info.assetIds) do ids[tostring(id)] = true end
        return ids
    end
    local man = self:_readJSON(info.folder .. "/" .. info.base .. ".assets.json")
        or self:_readJSON(info.folder .. "/assets.json")
    if man and man.assets then
        for id in pairs(man.assets) do ids[id] = true end
    end
    return ids
end

function rec:_buildAssetRefCount(allFiles)
    local count = {}
    for _, f in ipairs(allFiles or {}) do
        for id in pairs(self:_recordingAssetIds(f)) do
            count[id] = (count[id] or 0) + 1
        end
    end
    return count
end

function rec:UniqueAssetsFor(info, refCount, mustBeCached)
    if mustBeCached == nil then mustBeCached = true end
    local unique, n = {}, 0
    for id in pairs(self:_recordingAssetIds(info)) do
        if (refCount[id] or 0) <= 1 and (not mustBeCached or _isCached(id)) then
            unique[id] = true; n = n + 1
        end
    end
    return unique, n
end

function rec:ClearAssets(idSet)
    if not delfile or not listfiles or not isfolder then return 0 end
    if not isfolder(ASSETS_FOLDER) then return 0 end
    local n = 0
    if idSet then
        for id in pairs(idSet) do
            for _, ext in ipairs({ "", ".geom.json", ".rgba" }) do
                local p = ASSETS_FOLDER .. "/" .. id .. ext
                if fileExists(p) and pcall(delfile, p) then n = n + 1 end
            end
        end
        return n
    end
    local ok, files = pcall(listfiles, ASSETS_FOLDER)
    if not ok or type(files) ~= "table" then return 0 end
    for _, p in ipairs(files) do
        if pcall(delfile, p) then n = n + 1 end
    end
    return n
end

-- Source keys whose change must re-evaluate what is already tracked.
rec._REFILTER = { SRC_PLAYERS = true, SRC_BOTS = true, INCLUDE_LOCAL = true,
    SRC_VIEWMODEL = true, SRC_DEATHS = true, SRC_FX = true, SRC_MAP = true }

function rec:SetSetting(key, value)
    local d = defByKey(key)
    if not d then return false, "no such setting" end
    if d.type == "choice" then
        if type(value) ~= "string" then return false, "wrong type" end
        local valid = false
        for _, c in ipairs(d.choices or {}) do
            if c == value then valid = true; break end
        end
        if not valid then return false, "not in choices" end
    elseif type(value) ~= type(d.default) then
        return false, "wrong type"
    end
    self.cfg[key] = value
    saveSettings(self.cfg)
    if key == "IR_ENABLED" then self:_syncEngine() end
    if key == "FORCE_POSE_ALL" and E.running then
        if value then Hooks.installCulling() else Hooks.restoreCulling() end
        if E.hookStatus then E.hookStatus.forcePoseAll = value and (Hooks.bp ~= nil) or false end
        E.dbg("FORCE_POSE_ALL -> " .. tostring(value))
    end
    if self._REFILTER[key] then E.refilter() end
    if key == "EXTRACT_ASSETS" and value then X.runJobs() end
    if key == "IR_ENABLED" or key == "INDICATOR_ENABLED" or key == "INDICATOR_CORNER" then
        if Indicator then Indicator:refresh() end
    end
    self:_signalUI()
    return true
end

-- Called by the Players panel after a tap changes the include/exclude filter.
function rec:_refilter() E.refilter() end

----------------------------------------------------------------
-- UI (carried over from rocorder.lua unless marked Voxel Gun)
----------------------------------------------------------------
local THEME = {
    bg        = Color3.fromRGB(20, 22, 28),
    panel     = Color3.fromRGB(30, 33, 40),
    panelHi   = Color3.fromRGB(42, 46, 56),
    border    = Color3.fromRGB(55, 60, 72),
    text      = Color3.fromRGB(228, 231, 238),
    subtext   = Color3.fromRGB(150, 156, 168),
    accent    = Color3.fromRGB(88, 142, 252),
    accentHi  = Color3.fromRGB(118, 162, 255),
    danger    = Color3.fromRGB(236, 90, 90),
    dangerHi  = Color3.fromRGB(246, 110, 110),
    success   = Color3.fromRGB(96, 220, 132),
    -- [2.5.2/RECTAB] behind-but-not-broken. A rate at 0.9x request and a
    -- discovery scan at a quarter of a frame are neither green nor red.
    warn      = Color3.fromRGB(240, 190, 90),
    recording = Color3.fromRGB(236, 90, 90),
    standby   = Color3.fromRGB(150, 156, 168),
    titleBar  = Color3.fromRGB(24, 27, 33),
    tabActive = Color3.fromRGB(42, 46, 56),
    tabInact  = Color3.fromRGB(30, 33, 40),
    fontReg   = Enum.Font.Gotham,
    fontBold  = Enum.Font.GothamBold,
    fontMono  = Enum.Font.Code,
}

local function applyProps(o, props)
    if props then for k, v in pairs(props) do o[k] = v end end
    return o
end
local function mk(class, props, parent)
    local o = Instance.new(class)
    applyProps(o, props)
    if parent then o.Parent = parent end
    return o
end
local function corner(o, r)
    mk("UICorner", { CornerRadius = UDim.new(0, r or 6) }, o); return o
end
local function stroke(o, color, thick)
    mk("UIStroke", { Color = color or THEME.border, Thickness = thick or 1,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, o); return o
end
local function pad(o, l, t, r, b)
    mk("UIPadding", {
        PaddingLeft   = UDim.new(0, l or 0),
        PaddingTop    = UDim.new(0, t or l or 0),
        PaddingRight  = UDim.new(0, r or l or 0),
        PaddingBottom = UDim.new(0, b or t or l or 0),
    }, o); return o
end
local function vlist(o, gap)
    mk("UIListLayout", {
        FillDirection = Enum.FillDirection.Vertical,
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, gap or 6),
    }, o); return o
end
local function hlist(o, gap)
    mk("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal,
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, gap or 6),
    }, o); return o
end

local function getUIParent()
    if typeof and typeof(gethui) == "function" then
        local ok, h = pcall(gethui)
        if ok and h then return h end
    end
    local ok, cg = pcall(function() return game:GetService("CoreGui") end)
    if ok and cg then return cg end
    return Players.LocalPlayer and Players.LocalPlayer:WaitForChild("PlayerGui")
end

local function keyFromName(name)
    local ok, k = pcall(function() return Enum.KeyCode[name] end)
    if ok and k then return k end
    return Enum.KeyCode.F8
end

local function humanBytes(n)
    if n < 1024 then return fmt("%d B", n) end
    if n < 1024*1024 then return fmt("%.1f KB", n/1024) end
    return fmt("%.2f MB", n/1024/1024)
end

local function humanDuration(seconds)
    seconds = math.max(0, math.floor(seconds))
    local h = math.floor(seconds / 3600)
    local m = math.floor((seconds % 3600) / 60)
    local s = seconds % 60
    if h > 0 then return fmt("%d:%02d:%02d", h, m, s) end
    return fmt("%02d:%02d", m, s)
end

----------------------------------------------------------------
-- Indicator overlay (small dot in a screen corner while capturing)
----------------------------------------------------------------
Indicator = {
    gui        = nil,
    dot        = nil,
    ringStroke = nil,
    innerDot   = nil,
    DOT_SIZE   = 22,
    MARGIN     = 14,
    -- BackgroundTransparency 0.75 = 25% opaque per the user's request
    OPACITY    = 0.75,
}

function Indicator:_ensureGui()
    if self.gui and self.gui.Parent then return end
    local parent = getUIParent()
    if not parent then return end
    self.gui = mk("ScreenGui", {
        Name            = "ROCORDER_Indicator",
        IgnoreGuiInset  = true,
        ResetOnSpawn    = false,
        DisplayOrder    = 999990,   -- below the main UI window
        ZIndexBehavior  = Enum.ZIndexBehavior.Sibling,
    })
    self.gui.Parent = parent

    -- Container = the outer ring. Its background is transparent, the colored
    -- ring comes from a thick UIStroke. UICorner with radius=size/2 makes
    -- both the (invisible) background and the stroke render as a circle.
    local container = mk("Frame", {
        Name                   = "Indicator",
        Size                   = UDim2.fromOffset(self.DOT_SIZE, self.DOT_SIZE),
        BackgroundTransparency = 1,
        BorderSizePixel        = 0,
        Visible                = false,
    }, self.gui)
    corner(container, math.floor(self.DOT_SIZE / 2))

    local ringStroke = mk("UIStroke", {
        Color           = THEME.recording,
        Thickness       = math.max(2, math.floor(self.DOT_SIZE / 7)),
        Transparency    = self.OPACITY,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
    }, container)

    -- Inner solid dot — together with the ring this gives the classic
    -- record-button look (the user's reference image).
    local innerSize = math.max(4, math.floor(self.DOT_SIZE * 0.32))
    local inner = mk("Frame", {
        Name                   = "Inner",
        Size                   = UDim2.fromOffset(innerSize, innerSize),
        Position               = UDim2.fromScale(0.5, 0.5),
        AnchorPoint            = Vector2.new(0.5, 0.5),
        BackgroundColor3       = THEME.recording,
        BackgroundTransparency = self.OPACITY,
        BorderSizePixel        = 0,
    }, container)
    corner(inner, math.floor(innerSize / 2))

    self.dot        = container
    self.ringStroke = ringStroke
    self.innerDot   = inner
end

function Indicator:_setCorner(name)
    if not self.dot then return end
    local m = self.MARGIN
    if name == "TopLeft" then
        self.dot.AnchorPoint = Vector2.new(0, 0)
        self.dot.Position    = UDim2.new(0,  m, 0,  m)
    elseif name == "BottomLeft" then
        self.dot.AnchorPoint = Vector2.new(0, 1)
        self.dot.Position    = UDim2.new(0,  m, 1, -m)
    elseif name == "BottomRight" then
        self.dot.AnchorPoint = Vector2.new(1, 1)
        self.dot.Position    = UDim2.new(1, -m, 1, -m)
    else  -- TopRight (default)
        self.dot.AnchorPoint = Vector2.new(1, 0)
        self.dot.Position    = UDim2.new(1, -m, 0,  m)
    end
end

function Indicator:refresh()
    self:_ensureGui()
    if not self.dot then return end
    if not rec.cfg.INDICATOR_ENABLED then
        self.dot.Visible = false
        return
    end
    self:_setCorner(rec.cfg.INDICATOR_CORNER)
    local color
    if rec:IsRecording() then
        color = THEME.recording                      -- red while recording
    elseif rec.cfg.IR_ENABLED then
        color = Color3.fromRGB(245, 245, 245)        -- white while buffering
    else
        self.dot.Visible = false
        return
    end
    self.dot.Visible = true
    if self.ringStroke then self.ringStroke.Color = color end
    if self.innerDot   then self.innerDot.BackgroundColor3 = color end
end

function Indicator:destroy()
    if self.gui then pcall(function() self.gui:Destroy() end) end
    self.gui = nil
    self.dot = nil
end


----------------------------------------------------------------
-- LIVE IN-WORLD CAPTURE VIEW (Voxel Gun)
--
-- A label over every player / bot / your body that the engine is capturing:
-- class, name, uid, parts in the file, held gun rig, distance. It READS the
-- engine's roster (E.roster); it never re-decides what is captured. Pooled
-- BillboardGuis under one gethui() folder (nothing is parented into the
-- game's rigs), every property write guarded by a comparison, and the cost
-- of each update measured into the banner. Costs nothing while off.
----------------------------------------------------------------
rec.debugView = {
    folder = nil, banner = nil, pool = {}, shown = false, nextAt = 0,
    updates = 0, sumMs = 0, maxMs = 0, lastMs = 0,
    W = 236, H = 36,
    COL = {
        player = Color3.fromRGB(88, 142, 252),
        bot    = Color3.fromRGB(240, 190, 70),
        self   = Color3.fromRGB(96, 220, 132),
        hidden = Color3.fromRGB(150, 156, 168),
    },
}

function rec.debugView:_ensureGui()
    if self.folder and self.folder.Parent then return end
    local parent = getUIParent()
    if not parent then return end
    self.folder = mk("Folder", { Name = "ROCORDER_DebugView" })
    self.folder.Parent = parent
    self.pool = {}
    local bgui = mk("ScreenGui", { Name = "Banner", DisplayOrder = 999985,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling }, self.folder)
    local box = mk("Frame", { AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 8), Size = UDim2.fromOffset(560, 24),
        BackgroundColor3 = THEME.bg, BackgroundTransparency = 0.25, BorderSizePixel = 0 }, bgui)
    corner(box, 6)
    self.banner = mk("TextLabel", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1),
        Font = THEME.fontMono, TextSize = 13, TextColor3 = THEME.subtext, Text = "" }, box)
    self.bannerText = ""
end

function rec.debugView:_slot(i)
    local s = self.pool[i]
    if s then return s end
    local bb = mk("BillboardGui", { Name = "DV" .. i, Size = UDim2.fromOffset(self.W, self.H),
        StudsOffset = Vector3.new(0, 2.6, 0), AlwaysOnTop = true, LightInfluence = 0,
        Enabled = false }, self.folder)
    local bg = mk("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = THEME.bg,
        BackgroundTransparency = 0.25, BorderSizePixel = 0 }, bb)
    corner(bg, 5)
    local st = mk("UIStroke", { Color = THEME.border, Thickness = 2,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, bg)
    local title = mk("TextLabel", { BackgroundTransparency = 1, Position = UDim2.fromOffset(6, 1),
        Size = UDim2.new(1, -12, 0, 16), Font = THEME.fontBold, TextSize = 13,
        TextColor3 = THEME.text, Text = "", TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd }, bg)
    local detail = mk("TextLabel", { BackgroundTransparency = 1, Position = UDim2.fromOffset(6, 17),
        Size = UDim2.new(1, -12, 0, 16), Font = THEME.fontMono, TextSize = 12,
        TextColor3 = THEME.subtext, Text = "", TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd }, bg)
    s = { bb = bb, stroke = st, title = title, detail = detail,
          cTitle = "", cDetail = "", cColor = THEME.border, cAdornee = nil, cEnabled = false }
    self.pool[i] = s
    return s
end

function rec.debugView:hide()
    self.shown = false
    for i = 1, #self.pool do
        local s = self.pool[i]
        if s.cEnabled then
            s.bb.Enabled = false; s.cEnabled = false
            s.bb.Adornee = nil; s.cAdornee = nil
        end
    end
    if self.banner and self.bannerText ~= "" then self.banner.Text = ""; self.bannerText = "" end
end

function rec.debugView:update(cfg)
    self:_ensureGui()
    if not self.folder then return end
    local cap = math.max(1, math.floor(cfg.DEBUG_VIEW_MAX or 24))
    local roster = E.roster()
    local drawn, total = 0, 0
    for _, r in ipairs(roster.rows) do
        if r.source ~= "viewmodel" then
            total = total + 1
            if drawn < cap and r.anchor and r.anchor.Parent then
                drawn = drawn + 1
                local s = self:_slot(drawn)
                if s.cAdornee ~= r.anchor then s.bb.Adornee = r.anchor; s.cAdornee = r.anchor end
                if not s.cEnabled then s.bb.Enabled = true; s.cEnabled = true end
                local nm = tostring(r.name)
                if #nm > 18 then nm = nm:sub(1, 17) .. "..." end
                local title = fmt("%s  %s  %s", string.upper(r.source), nm, tostring(r.uid))
                local detail = fmt("%d parts  %s  %s  %s",
                    r.inWorld, r.weapon or "no gun",
                    r.dist and fmt("%d studs", math.floor(r.dist + 0.5)) or "",
                    r.emitting and "REC" or "not in world")
                if s.cTitle ~= title then s.title.Text = title; s.cTitle = title end
                if s.cDetail ~= detail then s.detail.Text = detail; s.cDetail = detail end
                local col = r.emitting and (self.COL[r.source] or THEME.border) or self.COL.hidden
                if s.cColor ~= col then
                    s.stroke.Color = col; s.detail.TextColor3 = col; s.cColor = col
                end
            end
        end
    end
    for i = drawn + 1, #self.pool do
        local s = self.pool[i]
        if s.cEnabled then
            s.bb.Enabled = false; s.cEnabled = false
            s.bb.Adornee = nil; s.cAdornee = nil
        end
    end
    if self.banner then
        local mean = (self.updates > 0) and (self.sumMs / self.updates) or 0
        local txt = fmt("ROCORDER live view   drawn %d / captured %d%s   %d parts in file"
            .. "   view %.2f ms avg, %.2f ms worst", drawn, total,
            total > cap and fmt(" (CAPPED at %d)", cap) or "", roster.parts, mean, self.maxMs)
        if self.bannerText ~= txt then self.banner.Text = txt; self.bannerText = txt end
        self.banner.TextColor3 = (total > cap) and THEME.danger or THEME.subtext
    end
    self.shown = true
end

function rec.debugView:tick(cfg, now, active)
    if not active then
        if self.shown then self:hide() end
        return
    end
    local hz = math.max(1, math.min(60, cfg.DEBUG_VIEW_HZ or 5))
    if now < (self.nextAt or 0) then return end
    self.nextAt = now + 1 / hz
    local t0 = os.clock()
    self:update(cfg)
    local ms = (os.clock() - t0) * 1000
    self.lastMs = ms
    self.updates = self.updates + 1
    self.sumMs = self.sumMs + ms
    if ms > self.maxMs then self.maxMs = ms end
end

function rec.debugView:destroy()
    if self.folder then pcall(function() self.folder:Destroy() end) end
    self.folder, self.banner, self.pool, self.shown = nil, nil, {}, false
end

----------------------------------------------------------------
-- UI: build
----------------------------------------------------------------
local UI = {
    gui = nil, window = nil, tabs = {}, views = {},
    activeTab = "Record", visible = true,
    statusLoopRunning = false,
    keyBindBtn = nil,
    refreshFiles = nil,
}

local HOVER_TWEEN = TweenInfo.new(0.12, Enum.EasingStyle.Quad)

local function buildButton(parent, text, kind, layoutOrder)
    local fill, hover, textColor = THEME.panel, THEME.panelHi, THEME.text
    local addStroke = false
    if kind == "primary" then
        fill, hover, textColor = THEME.accent, THEME.accentHi, Color3.new(1,1,1)
    elseif kind == "danger" then
        fill, hover, textColor = THEME.danger, THEME.dangerHi, Color3.new(1,1,1)
    elseif kind == "secondary" then
        -- Visible-but-muted; outlined so it reads as a button against the
        -- content background (the old "ghost" was invisible because its fill
        -- matched the surrounding bg).
        fill, hover, textColor = THEME.panel, THEME.panelHi, THEME.accent
        addStroke = true
    elseif kind == "ghost" then
        fill, hover = THEME.bg, THEME.panel
    end
    local b = mk("TextButton", {
        Text = text, Font = THEME.fontBold, TextSize = 14,
        BackgroundColor3 = fill, TextColor3 = textColor,
        AutoButtonColor = false, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 32), LayoutOrder = layoutOrder or 1,
    }, parent)
    corner(b, 6)
    if addStroke then stroke(b, THEME.accent, 1) end
    -- Attribute-based colors so external code (the status loop) can change
    -- the button's role mid-life without the hover handlers snapping it
    -- back to its original fill on MouseLeave.
    b:SetAttribute("FillColor",  fill)
    b:SetAttribute("HoverColor", hover)
    b.MouseEnter:Connect(function()
        TweenService:Create(b, HOVER_TWEEN,
            { BackgroundColor3 = b:GetAttribute("HoverColor") or hover }):Play()
    end)
    b.MouseLeave:Connect(function()
        TweenService:Create(b, HOVER_TWEEN,
            { BackgroundColor3 = b:GetAttribute("FillColor") or fill }):Play()
    end)
    return b
end

-- Helper for the status loop: swap a buildButton's role-colors atomically.
local function setButtonColors(b, fill, hover)
    b:SetAttribute("FillColor",  fill)
    b:SetAttribute("HoverColor", hover)
    b.BackgroundColor3 = fill
end

local function buildStatusPanel(parent)
    -- Auto-sizing: panel grows to fit its content so adding fields later
    -- doesn't truncate them at the bottom.
    local panel = mk("Frame", {
        BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 1,
    }, parent)
    corner(panel, 8); pad(panel, 14, 12, 14, 14); vlist(panel, 10)

    -- header row: live dot + status label
    local row1 = mk("Frame", {
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 22),
        LayoutOrder = 1 }, panel)
    local dot = mk("Frame", {
        Size = UDim2.fromOffset(10, 10),
        Position = UDim2.fromOffset(0, 6),
        BackgroundColor3 = THEME.standby, BorderSizePixel = 0,
    }, row1); corner(dot, 5)
    local statusLabel = mk("TextLabel", {
        Text = "Idle", Font = THEME.fontBold, TextSize = 16,
        TextColor3 = THEME.text, BackgroundTransparency = 1,
        Position = UDim2.fromOffset(18, 0),
        Size = UDim2.new(1, -18, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left,
    }, row1)

    -- thin divider
    mk("Frame", {
        BackgroundColor3 = THEME.border, BorderSizePixel = 0,
        BackgroundTransparency = 0.5,
        Size = UDim2.new(1, 0, 0, 1), LayoutOrder = 2,
    }, panel)

    -- detail rows
    local detailRows = mk("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3,
    }, panel)
    vlist(detailRows, 4)

    local function detailRow(label, order)
        local f = mk("Frame", { BackgroundTransparency = 1,
            Size = UDim2.new(1, 0, 0, 18), LayoutOrder = order }, detailRows)
        mk("TextLabel", { Text = label, Font = THEME.fontReg, TextSize = 13,
            TextColor3 = THEME.subtext, BackgroundTransparency = 1,
            Size = UDim2.new(0, 130, 1, 0),
            TextXAlignment = Enum.TextXAlignment.Left }, f)
        local val = mk("TextLabel", { Text = "—", Font = THEME.fontMono, TextSize = 13,
            TextColor3 = THEME.text, BackgroundTransparency = 1,
            Position = UDim2.fromOffset(130, 0),
            Size = UDim2.new(1, -130, 1, 0),
            -- [2.5.2/RECTAB] these rows were built when every value was short.
            -- `Tracked` now carries a per-source breakdown; a TextLabel draws
            -- past its own bounds rather than clipping, so say so explicitly.
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextXAlignment = Enum.TextXAlignment.Left }, f)
        return val
    end
    local v = {
        time    = detailRow("Elapsed",         1),
        ticks   = detailRow("Frames / size",   2),
        buffer  = detailRow("Replay buffer",   3),
        -- [2.5.2/RECTAB] was "Players tracked", from the era when players
        -- were the only source. It now carries the per-source breakdown.
        tracked = detailRow("Tracked", 4),
        distance = detailRow("Deaths / events", 5),
    }
    return { panel = panel, statusLabel = statusLabel, dot = dot, fields = v }
end

-- Players panel: live roster with Roblox avatar headshots and a per-player
-- record toggle. Rows are managed diff-style by UI:_refreshPlayerFilter so
-- thumbnails don't reload every refresh.
local function buildPlayerFilterPanel(view, order)
    local panel = mk("Frame", {
        BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = order or 5 }, view)
    corner(panel, 8); pad(panel, 14, 12, 14, 12); vlist(panel, 8)

    mk("TextLabel", { Text = "Players", Font = THEME.fontBold, TextSize = 13,
        TextColor3 = THEME.accent, BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Left,
        LayoutOrder = 1 }, panel)

    local summary = mk("TextLabel", { Text = "", Font = THEME.fontReg, TextSize = 12,
        TextColor3 = THEME.text, BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 15), TextXAlignment = Enum.TextXAlignment.Left,
        LayoutOrder = 2 }, panel)

    mk("TextLabel", {
        Text = "tap a player: record \xE2\x86\x92 only-them \xE2\x86\x92 exclude \xE2\x86\x92 record",
        Font = THEME.fontReg, TextSize = 10, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 12),
        TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 3 }, panel)

    local rowsHost = mk("Frame", { BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = 4 }, panel)
    vlist(rowsHost, 4)

    return { panel = panel, summary = summary, rowsHost = rowsHost,
             rows = {}, nextOrder = 0 }
end


-- Record tab panels (Voxel Gun). Shared helpers carried over from rocorder.lua.
local RECTAB = {}

-- Guarded property writes. A no-op assignment to a GUI property still dirties
-- the layout, so the comparison IS the optimisation, not noise around it.
function RECTAB.setTxt(lbl, s)
    if lbl.Text ~= s then lbl.Text = s end
end
function RECTAB.setCol(lbl, c)
    if c and lbl.TextColor3 ~= c then lbl.TextColor3 = c end
end
function RECTAB.setOrder(o, n)
    if o.LayoutOrder ~= n then o.LayoutOrder = n end
end

-- A titled panel of label/value lines. `keys` is an ordered array of
-- {key, label}; the value labels come back keyed by `key`.
function RECTAB.kv(parent, order, title, subtitle, keys)
    local panel = mk("Frame", {
        BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = order }, parent)
    corner(panel, 8); pad(panel, 14, 12, 14, 12); vlist(panel, 6)

    mk("TextLabel", { Text = title, Font = THEME.fontBold, TextSize = 13,
        TextColor3 = THEME.accent, BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Left,
        LayoutOrder = 1 }, panel)
    if subtitle and subtitle ~= "" then
        mk("TextLabel", { Text = subtitle, Font = THEME.fontReg, TextSize = 10,
            TextColor3 = THEME.subtext, BackgroundTransparency = 1,
            Size = UDim2.new(1, 0, 0, 24), TextWrapped = true,
            TextYAlignment = Enum.TextYAlignment.Top,
            TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 2 }, panel)
    end

    local host = mk("Frame", { BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = 3 }, panel)
    vlist(host, 3)

    local v = {}
    for i, kd in ipairs(keys) do
        local f = mk("Frame", { BackgroundTransparency = 1,
            Size = UDim2.new(1, 0, 0, 16), LayoutOrder = i }, host)
        mk("TextLabel", { Text = kd[2], Font = THEME.fontReg, TextSize = 11,
            TextColor3 = THEME.subtext, BackgroundTransparency = 1,
            Size = UDim2.fromOffset(78, 16),
            TextXAlignment = Enum.TextXAlignment.Left }, f)
        v[kd[1]] = mk("TextLabel", { Text = "\xE2\x80\x94", Font = THEME.fontMono,
            TextSize = 11, TextColor3 = THEME.text, BackgroundTransparency = 1,
            Position = UDim2.fromOffset(78, 0), Size = UDim2.new(1, -78, 1, 0),
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd }, f)
    end
    return { panel = panel, v = v }
end

-- One pooled entity row: state dot, name, right-aligned mono metrics.
function RECTAB.row(host)
    local frame = mk("Frame", { BackgroundColor3 = THEME.bg,
        BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 18) }, host)
    corner(frame, 4)
    local dot = mk("Frame", { Size = UDim2.fromOffset(6, 6),
        Position = UDim2.fromOffset(6, 6), BackgroundColor3 = THEME.standby,
        BorderSizePixel = 0 }, frame)
    corner(dot, 3)
    local name = mk("TextLabel", { Text = "", Font = THEME.fontReg,
        TextSize = 11, TextColor3 = THEME.text, BackgroundTransparency = 1,
        Position = UDim2.fromOffset(17, 0), Size = UDim2.new(0.42, -17, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd }, frame)
    local meta = mk("TextLabel", { Text = "", Font = THEME.fontMono,
        TextSize = 11, TextColor3 = THEME.subtext, BackgroundTransparency = 1,
        Position = UDim2.new(0.42, 0, 0, 0), Size = UDim2.new(0.58, -6, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Right,
        TextTruncate = Enum.TextTruncate.AtEnd }, frame)
    return { frame = frame, dot = dot, name = name, meta = meta }
end


function RECTAB.health(parent, order)
    return RECTAB.kv(parent, order, "Capture health",
        "the engine's own counters: achieved rate, what a sample costs, whether "
            .. "the game hooks are in place, and how many players are being posed.",
        {
            { "rate",   "Rate"       },
            { "cost",   "Sampler"    },
            { "hooks",  "Hooks"      },
            { "posed",  "Posed"      },
            { "writer", "Writer"     },
            { "panel",  "This panel" },
        })
end

-- Fixed group order; a group is drawn whether or not it has rows, so
-- "none found" and "source switched off" stay distinguishable.
RECTAB.GROUPS = {
    { key = "player",    label = "PLAYERS",     src = "SRC_PLAYERS"   },
    { key = "bot",       label = "BOTS",        src = "SRC_BOTS"      },
    { key = "self",      label = "YOUR BODY",   src = "INCLUDE_LOCAL" },
    { key = "viewmodel", label = "VIEWMODEL",   src = "SRC_VIEWMODEL" },
    { key = "death",     label = "DEATH KITS",  src = "SRC_DEATHS",  summary = true },
    { key = "fx",        label = "EFFECTS",     src = "SRC_FX",      summary = true },
    { key = "map",       label = "MAP",         src = "SRC_MAP",     summary = true },
    { key = "camera",    label = "CAMERA",      src = "SRC_CAMERA",  summary = true },
}

function RECTAB.sources(parent, order)
    local panel = mk("Frame", {
        BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = order }, parent)
    corner(panel, 8); pad(panel, 14, 12, 14, 12); vlist(panel, 6)
    mk("TextLabel", { Text = "Sources \xE2\x80\x94 what is being recorded",
        Font = THEME.fontBold, TextSize = 13, TextColor3 = THEME.accent,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 16),
        TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 1 }, panel)
    local summary = mk("TextLabel", { Text = "", Font = THEME.fontMono,
        TextSize = 11, TextColor3 = THEME.text, BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 14),
        TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 2 }, panel)
    mk("TextLabel", {
        Text = "row \xE2\x86\x92  parts in the world \xC2\xB7 held gun rig \xC2\xB7 distance "
            .. "from the camera \xC2\xB7 state.  A body the game is not drawing (dead, "
            .. "respawning, hidden) stays listed with 0 parts.",
        Font = THEME.fontReg, TextSize = 10, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 26),
        TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top,
        TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 3 }, panel)
    local rowsHost = mk("Frame", { BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = 4 }, panel)
    vlist(rowsHost, 2)
    return { panel = panel, summary = summary, rowsHost = rowsHost, rows = {}, heads = {} }
end

local function buildRecordView(parent)
    local view = mk("ScrollingFrame", {
        BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1),
        CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollBarThickness = 6, ScrollBarImageColor3 = THEME.border, BorderSizePixel = 0,
    }, parent)
    pad(view, 16); vlist(view, 12)

    local status = buildStatusPanel(view)

    local recordBtn = buildButton(view, "Start Recording", "primary", 2)
    recordBtn.Size = UDim2.new(1, 0, 0, 44)
    recordBtn.TextSize = 16

    local replayBtn = buildButton(view, "Save Instant Replay", "secondary", 3)
    replayBtn.Size = UDim2.new(1, 0, 0, 38)

    local irRow = mk("Frame", { BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 4 }, view)
    corner(irRow, 6); pad(irRow, 12, 0)
    mk("TextLabel", { Text = "Instant Replay (continuous buffer)",
        Font = THEME.fontReg, TextSize = 14, TextColor3 = THEME.text,
        BackgroundTransparency = 1, Size = UDim2.new(1, -60, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left }, irRow)
    local irToggle = mk("TextButton", { Text = "OFF", Font = THEME.fontBold,
        TextSize = 13, TextColor3 = Color3.new(1, 1, 1),
        BackgroundColor3 = THEME.standby, BorderSizePixel = 0, AutoButtonColor = false,
        Position = UDim2.new(1, -56, 0.5, -12), Size = UDim2.fromOffset(48, 24) }, irRow)
    corner(irToggle, 4)
    local function refreshIrToggle()
        if rec.cfg.IR_ENABLED then
            irToggle.Text = "ON"; irToggle.BackgroundColor3 = THEME.accent
        else
            irToggle.Text = "OFF"; irToggle.BackgroundColor3 = THEME.standby
        end
    end
    irToggle.MouseButton1Click:Connect(function()
        rec:SetSetting("IR_ENABLED", not rec.cfg.IR_ENABLED)
        refreshIrToggle()
    end)
    refreshIrToggle()

    recordBtn.MouseButton1Click:Connect(function() rec:Toggle() end)
    replayBtn.MouseButton1Click:Connect(function() rec:SaveReplay() end)

    local health  = RECTAB.health(view, 5)
    local sources = RECTAB.sources(view, 6)
    local filter  = buildPlayerFilterPanel(view, 7)

    ---- Assets panel: preserved copies + the extraction job ----
    local assetPanel = mk("Frame", { BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = 8 }, view)
    corner(assetPanel, 8); pad(assetPanel, 14, 12, 14, 12); vlist(assetPanel, 8)
    mk("TextLabel", { Text = "Assets", Font = THEME.fontBold, TextSize = 13,
        TextColor3 = THEME.accent, BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 16), TextXAlignment = Enum.TextXAlignment.Left,
        LayoutOrder = 1 }, assetPanel)
    local assetHeadline = mk("TextLabel", { Text = "", Font = THEME.fontMono, TextSize = 12,
        TextColor3 = THEME.text, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 16),
        TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
        LayoutOrder = 2 }, assetPanel)
    local barBg = mk("Frame", { BackgroundColor3 = THEME.bg, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 6), LayoutOrder = 3 }, assetPanel)
    corner(barBg, 3)
    local barFill = mk("Frame", { BackgroundColor3 = THEME.accent, BorderSizePixel = 0,
        Size = UDim2.new(0, 0, 1, 0) }, barBg)
    corner(barFill, 3)
    local assetStats = mk("TextLabel", { Text = "", Font = THEME.fontMono, TextSize = 11,
        TextColor3 = THEME.subtext, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 14),
        TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
        LayoutOrder = 4 }, assetPanel)
    -- Pause / Resume / Stop. Stop is two-step (click, then confirm within 3 s)
    -- because it leaves the recording being extracted without its assets.
    local ctlRow = mk("Frame", { BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 5 }, assetPanel)
    hlist(ctlRow, 8)
    local function ctlBtn(text, order, w)
        local b = mk("TextButton", { Text = text, Font = THEME.fontBold, TextSize = 12,
            TextColor3 = Color3.new(1, 1, 1), BackgroundColor3 = THEME.standby,
            BorderSizePixel = 0, AutoButtonColor = false, LayoutOrder = order,
            Size = UDim2.fromOffset(w, 28) }, ctlRow)
        corner(b, 4)
        return b
    end
    local pauseBtn = ctlBtn("Pause", 1, 110)
    local stopBtn  = ctlBtn("Stop (recording loses assets)", 2, 250)
    local stopArmedAt = nil
    pauseBtn.MouseButton1Click:Connect(function()
        if not Extract.running then return end
        if Extract.userPaused then rec:ResumeExtraction() else rec:PauseExtraction() end
    end)
    stopBtn.MouseButton1Click:Connect(function()
        if not Extract.running then return end
        if stopArmedAt and os.clock() - stopArmedAt <= 3.0 then
            stopArmedAt = nil
            rec:StopExtraction()
        else
            stopArmedAt = os.clock()
            task.delay(3.05, function()
                if stopArmedAt and os.clock() - stopArmedAt >= 3.0 then stopArmedAt = nil end
            end)
        end
    end)

    local assetNote = mk("TextLabel", {
        Text = "Extraction never runs during a recording: it starts at Stop (or after "
            .. "an Instant Replay save), pauses if you record again, and resumes after "
            .. "a reload. Stop drops the current job: that recording is marked MISSING "
            .. "ASSETS in the Files tab, where its Extract button can finish it later.",
        Font = THEME.fontReg, TextSize = 10, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 38), TextWrapped = true,
        TextYAlignment = Enum.TextYAlignment.Top, TextXAlignment = Enum.TextXAlignment.Left,
        LayoutOrder = 6 }, assetPanel)

    return {
        view = view, status = status, recordBtn = recordBtn, replayBtn = replayBtn,
        irToggle = irToggle, refreshIrToggle = refreshIrToggle, filter = filter,
        health = health, sources = sources, assetPanel = assetPanel,
        assetHeadline = assetHeadline, assetStats = assetStats, assetBarFill = barFill,
        assetNote = assetNote, pauseBtn = pauseBtn, stopBtn = stopBtn,
        stopArmed = function() return stopArmedAt ~= nil end,
    }
end

-- ----------------------------------------------------------------------------
-- Reusable setting / source row widgets (1.23.0). Replaces the old fixed-
-- height row that truncated descriptions and the click-to-cycle choice
-- button. Key improvements:
--   * Auto-sized rows — description wraps onto as many lines as needed
--   * Dropdown picker for `choice` settings (replaces click-cycle UX)
--   * Whole-row hover so the click target matches the visual affordance
--   * Bool/choice/number/key controls all share one alignment grid
-- ----------------------------------------------------------------------------

-- A single in-flight dropdown at module scope so opening a new one closes the
-- old, and so a click outside any picker can dismiss the visible one cleanly.
local _activeDropdown = nil
local function _closeActiveDropdown()
    if not _activeDropdown then return end
    pcall(function() _activeDropdown.frame:Destroy() end)
    if _activeDropdown.outsideClick then
        pcall(function() _activeDropdown.outsideClick:Disconnect() end)
    end
    _activeDropdown = nil
end

-- Spawn a dropdown anchored to `button`. Each option in `choices` becomes a
-- row; the option matching `current` is highlighted. `onSelect(value)` fires
-- once when the user picks something, after which the dropdown closes.
-- Outside-click also closes (no commit).
local function _showChoiceDropdown(button, choices, current, onSelect)
    _closeActiveDropdown()
    local gui = button:FindFirstAncestorOfClass("ScreenGui")
    if not gui then return end

    local OPT_H = 28
    local OPT_GAP = 4   -- vertical breathing room between options
    local DD_W = math.max(button.AbsoluteSize.X, 140)
    local DD_PAD = 6
    local btnPos = button.AbsolutePosition
    local btnSz  = button.AbsoluteSize

    local dd = mk("Frame", {
        BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        Position = UDim2.fromOffset(
            btnPos.X + btnSz.X - DD_W,
            btnPos.Y + btnSz.Y + 4),
        Size = UDim2.fromOffset(DD_W,
            OPT_H * #choices + OPT_GAP * math.max(0, #choices - 1) + DD_PAD * 2),
        ZIndex = 50,
    }, gui)
    corner(dd, 6); stroke(dd, THEME.border, 1); pad(dd, DD_PAD)
    vlist(dd, OPT_GAP)

    for _, choice in ipairs(choices) do
        local isCurrent = (choice == current)
        local opt = mk("TextButton", {
            Text = "  " .. tostring(choice),
            Font = isCurrent and THEME.fontBold or THEME.fontReg,
            TextSize = 13,
            TextColor3 = isCurrent and THEME.accent or THEME.text,
            BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
            AutoButtonColor = false, ZIndex = 51,
            Size = UDim2.new(1, 0, 0, OPT_H),
            TextXAlignment = Enum.TextXAlignment.Left,
        }, dd); corner(opt, 4)
        opt.MouseEnter:Connect(function()
            opt.BackgroundColor3 = THEME.panelHi
        end)
        opt.MouseLeave:Connect(function()
            opt.BackgroundColor3 = THEME.panel
        end)
        opt.MouseButton1Click:Connect(function()
            _closeActiveDropdown()
            onSelect(choice)
        end)
    end

    local outsideClick
    outsideClick = UserInputService.InputBegan:Connect(function(i)
        -- Scroll wheel — close, otherwise the dropdown visually detaches
        -- from its button when the user scrolls the settings list.
        if i.UserInputType == Enum.UserInputType.MouseWheel then
            _closeActiveDropdown(); return
        end
        if i.UserInputType ~= Enum.UserInputType.MouseButton1
           and i.UserInputType ~= Enum.UserInputType.Touch then return end
        local mp = i.Position
        local p, s = dd.AbsolutePosition, dd.AbsoluteSize
        local inside = mp.X >= p.X and mp.X <= p.X + s.X
                   and mp.Y >= p.Y and mp.Y <= p.Y + s.Y
        if not inside then _closeActiveDropdown() end
    end)
    _activeDropdown = { frame = dd, outsideClick = outsideClick }
end

-- Build one row in the unified setting/source style. Returns
-- { row, control, refresh } so the caller can register the control for
-- cross-tab sync and hide/show the row (used for advanced-row toggling).
local function buildSettingRow(parent, d, controls)
    local row = mk("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
    }, parent)
    pad(row, 0, 2, 0, 10)
    -- Reserve a fixed-width column on the right for the control.
    local CTRL_W, CTRL_GAP = 124, 14
    -- Title line.
    mk("TextLabel", { Text = d.label,
        Font = THEME.fontBold, TextSize = 13,
        TextColor3 = THEME.text, BackgroundTransparency = 1,
        Position = UDim2.fromOffset(0, 0),
        Size = UDim2.new(1, -(CTRL_W + CTRL_GAP), 0, 18),
        TextXAlignment = Enum.TextXAlignment.Left }, row)
    -- Description — wraps onto as many lines as it needs; row grows to fit.
    -- RichText is on so descriptions can use <b>, <font color="…"> etc. for
    -- emphasis. Plain text still renders normally (no tags = no parsing).
    mk("TextLabel", { Text = d.desc or "",
        Font = THEME.fontReg, TextSize = 12,
        TextColor3 = THEME.subtext, BackgroundTransparency = 1,
        Position = UDim2.fromOffset(0, 22),
        Size = UDim2.new(1, -(CTRL_W + CTRL_GAP), 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true,
        RichText = true, LineHeight = 1.15,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextXAlignment = Enum.TextXAlignment.Left }, row)

    local control, refresh
    if d.type == "number" then
        local box = mk("TextBox", {
            Font = THEME.fontMono, TextSize = 14, TextColor3 = THEME.text,
            BackgroundColor3 = THEME.bg, BorderSizePixel = 0,
            Text = tostring(rec.cfg[d.key]), ClearTextOnFocus = false,
            Position = UDim2.new(1, -CTRL_W, 0, 0),
            Size = UDim2.fromOffset(CTRL_W, 30),
        }, row); corner(box, 4); pad(box, 10, 0); stroke(box, THEME.border, 1)
        box.FocusLost:Connect(function()
            local n = tonumber(box.Text)
            if not n then box.Text = tostring(rec.cfg[d.key]); return end
            if d.int then n = math.floor(n + 0.5) end
            if d.min and n < d.min then n = d.min end
            if d.max and n > d.max then n = d.max end
            rec:SetSetting(d.key, n)
            box.Text = tostring(rec.cfg[d.key])
        end)
        control = box

    elseif d.type == "bool" then
        local btn = mk("TextButton", { Text = "OFF",
            Font = THEME.fontBold, TextSize = 13, TextColor3 = Color3.new(1,1,1),
            BackgroundColor3 = THEME.standby, BorderSizePixel = 0,
            AutoButtonColor = false,
            Position = UDim2.new(1, -CTRL_W, 0, 2),
            Size = UDim2.fromOffset(CTRL_W, 26),
        }, row); corner(btn, 4)
        refresh = function()
            if rec.cfg[d.key] then
                btn.Text = "ON"; btn.BackgroundColor3 = THEME.accent
            else
                btn.Text = "OFF"; btn.BackgroundColor3 = THEME.standby
            end
        end
        btn.MouseButton1Click:Connect(function()
            rec:SetSetting(d.key, not rec.cfg[d.key]); refresh()
        end)
        refresh()
        control = btn

    elseif d.type == "key" then
        local btn = mk("TextButton", {
            Text = rec.cfg[d.key], Font = THEME.fontMono, TextSize = 13,
            TextColor3 = THEME.text, BackgroundColor3 = THEME.bg,
            BorderSizePixel = 0, AutoButtonColor = false,
            Position = UDim2.new(1, -CTRL_W, 0, 2),
            Size = UDim2.fromOffset(CTRL_W, 26),
        }, row); corner(btn, 4); stroke(btn, THEME.border, 1)
        btn.MouseButton1Click:Connect(function()
            btn.Text = "Press a key…"
            UI.keyBindBtn = { btn = btn, key = d.key }
        end)
        control = btn

    elseif d.type == "choice" then
        -- Dropdown picker. The button shows the current value with a small
        -- chevron; clicking it opens a list of options anchored below.
        local btn = mk("TextButton", {
            Text = "", AutoButtonColor = false, BorderSizePixel = 0,
            BackgroundColor3 = THEME.bg,
            Position = UDim2.new(1, -CTRL_W, 0, 2),
            Size = UDim2.fromOffset(CTRL_W, 26),
        }, row); corner(btn, 4); stroke(btn, THEME.border, 1)
        local lbl = mk("TextLabel", { Text = tostring(rec.cfg[d.key]),
            Font = THEME.fontMono, TextSize = 13, TextColor3 = THEME.text,
            BackgroundTransparency = 1,
            Position = UDim2.fromOffset(10, 0),
            Size = UDim2.new(1, -28, 1, 0),
            TextXAlignment = Enum.TextXAlignment.Left }, btn)
        mk("TextLabel", { Text = "\xE2\x96\xBE",  -- ▾ chevron
            Font = THEME.fontBold, TextSize = 13, TextColor3 = THEME.subtext,
            BackgroundTransparency = 1,
            Position = UDim2.new(1, -22, 0, 0),
            Size = UDim2.fromOffset(20, 26),
            TextXAlignment = Enum.TextXAlignment.Center }, btn)
        refresh = function() lbl.Text = tostring(rec.cfg[d.key]) end
        btn.MouseButton1Click:Connect(function()
            _showChoiceDropdown(btn, d.choices or {}, rec.cfg[d.key], function(v)
                rec:SetSetting(d.key, v); refresh()
            end)
        end)
        control = btn
    end

    if controls then
        if refresh then controls[d.key] = { btn = control, refresh = refresh }
        else controls[d.key] = control end
    end
    return { row = row, control = control, refresh = refresh }
end

-- A small two-step "Click → Confirm?" pattern shared by destructive buttons
-- (Delete, Clear assets). First click flips the button to a Confirm? state
-- in red; a second click within 3 s executes the action. Clicking elsewhere
-- or letting the timeout elapse resets. Avoids the modal-dialog overhead
-- for actions we want to be reversible-by-mistake-proof but not annoying.
-- NOTE: defined here (above buildSettingsView) because that view's "Reset to
-- defaults" button calls it. A local declared further down would resolve to a
-- nil global at call time and abort the entire script load.
local function confirmableButton(btn, idleText, confirmText, idleBg, confirmBg, onConfirm)
    local armed, armedAt = false, 0
    local function reset()
        armed = false
        btn.Text = idleText
        btn.BackgroundColor3 = idleBg
    end
    btn.MouseButton1Click:Connect(function()
        if armed and (os.clock() - armedAt) <= 3.0 then
            reset()
            onConfirm()
        else
            armed = true; armedAt = os.clock()
            btn.Text = confirmText
            btn.BackgroundColor3 = confirmBg
            task.delay(3.0, function()
                if armed and (os.clock() - armedAt) >= 3.0 then reset() end
            end)
        end
    end)
end

local function buildSettingsView(parent)
    local view = mk("ScrollingFrame", { BackgroundTransparency = 1,
        Size = UDim2.fromScale(1, 1), CanvasSize = UDim2.new(0,0,0,0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollBarThickness = 6,
        ScrollBarImageColor3 = THEME.border, BorderSizePixel = 0 }, parent)
    pad(view, 16); vlist(view, 14)

    local order, groups = settingsByGroup(SETTINGS_TAB_OMIT)
    local controls = {}
    -- Track per-group bookkeeping so we can hide a whole group when all of
    -- its items are advanced and advanced is currently hidden.
    local groupInfo = {}        -- gname -> { box, hasBasic }
    local advancedRows = {}     -- flat list of all advanced item rows

    for gi, gname in ipairs(order) do
        local groupBox = mk("Frame", { BackgroundColor3 = THEME.panel,
            BorderSizePixel = 0, Size = UDim2.new(1, -6, 0, 36),
            AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = gi }, view)
        corner(groupBox, 8); pad(groupBox, 16, 14, 16, 8); vlist(groupBox, 4)

        mk("TextLabel", { Text = gname, Font = THEME.fontBold, TextSize = 14,
            TextColor3 = THEME.accent, BackgroundTransparency = 1,
            Size = UDim2.new(1, 0, 0, 20),
            TextXAlignment = Enum.TextXAlignment.Left }, groupBox)

        local hasBasic = false
        for _, d in ipairs(groups[gname]) do
            local r = buildSettingRow(groupBox, d, controls)
            if d.advanced then
                advancedRows[#advancedRows + 1] = r.row
                r.row.Visible = false  -- hidden until the toggle flips on
            else
                hasBasic = true
            end
        end

        groupInfo[gname] = { box = groupBox, hasBasic = hasBasic }
        groupBox.Visible = hasBasic  -- hide groups with only advanced items
    end

    -- Advanced toggle — a checkbox row instead of an arrow.
    -- The arrow read as "expand for hidden content"; the actual behavior is
    -- "filter mode" (decimal precision, flush interval, etc. get revealed
    -- inline). A checkbox communicates that more honestly.
    local advRow = mk("TextButton", { Text = "",
        BackgroundColor3 = THEME.panel, BorderSizePixel = 0,
        AutoButtonColor = false,
        Size = UDim2.new(1, -6, 0, 38),
        LayoutOrder = 9999,
    }, view); corner(advRow, 6); stroke(advRow, THEME.border, 1)
    pad(advRow, 14, 0, 14, 0)

    local box = mk("Frame", {
        BackgroundColor3 = THEME.bg, BorderSizePixel = 0,
        Position = UDim2.new(0, 0, 0.5, -9),
        Size = UDim2.fromOffset(18, 18),
    }, advRow); corner(box, 4); stroke(box, THEME.border, 1)
    local check = mk("Frame", {
        BackgroundColor3 = THEME.accent, BorderSizePixel = 0,
        Position = UDim2.new(0.5, -5, 0.5, -5),
        Size = UDim2.fromOffset(10, 10), Visible = false,
    }, box); corner(check, 2)

    local advLabel = mk("TextLabel", { Text = "Show advanced settings",
        Font = THEME.fontBold, TextSize = 13, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1,
        Position = UDim2.fromOffset(30, 0),
        Size = UDim2.new(1, -30, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left }, advRow)

    local showAdvanced = false
    local function refreshAdvanced()
        check.Visible = showAdvanced
        advLabel.TextColor3 = showAdvanced and THEME.text or THEME.subtext
        for _, r in ipairs(advancedRows) do r.Visible = showAdvanced end
        for _, info in pairs(groupInfo) do
            info.box.Visible = info.hasBasic or showAdvanced
        end
    end
    advRow.MouseEnter:Connect(function()
        if not showAdvanced then
            TweenService:Create(advLabel, HOVER_TWEEN,
                { TextColor3 = THEME.text }):Play()
        end
    end)
    advRow.MouseLeave:Connect(function()
        if not showAdvanced then
            TweenService:Create(advLabel, HOVER_TWEEN,
                { TextColor3 = THEME.subtext }):Play()
        end
    end)
    advRow.MouseButton1Click:Connect(function()
        showAdvanced = not showAdvanced; refreshAdvanced()
    end)
    refreshAdvanced()

    -- Reset to defaults — a danger-styled, confirm-on-second-click button
    -- at the very bottom of the Settings list. Iterates SETTING_DEFS and
    -- calls SetSetting for each, then walks every control's refresh()
    -- closure to push the new value back into the visible UI. Sources tab
    -- controls (managed separately) also need a refresh sweep so their
    -- ON/OFF buttons re-sync.
    local resetBtn = mk("TextButton", { Text = "Reset to defaults",
        Font = THEME.fontBold, TextSize = 13,
        TextColor3 = Color3.new(1, 1, 1),
        BackgroundColor3 = THEME.danger, BorderSizePixel = 0,
        AutoButtonColor = false,
        Size = UDim2.new(1, -6, 0, 36),
        LayoutOrder = 10000,
    }, view); corner(resetBtn, 6)
    confirmableButton(resetBtn, "Reset to defaults", "Confirm reset?",
        THEME.danger, THEME.dangerHi, function()
            for _, d in ipairs(SETTING_DEFS) do
                rec:SetSetting(d.key, d.default)
            end
            -- Re-sync every visible control on both tabs. Three shapes:
            --   * bool/choice — table {btn, refresh}, call refresh()
            --   * number      — bare TextBox Instance, set .Text
            --   * key         — bare TextButton Instance, set .Text
            for key, c in pairs(controls) do
                local d = defByKey(key)
                if d then
                    if type(c) == "table" and c.refresh then
                        c.refresh()
                    elseif typeof(c) == "Instance" then
                        c.Text = tostring(rec.cfg[key])
                    end
                end
            end
            if UI.sourcesCtl and UI.sourcesCtl.controls then
                for _, c in pairs(UI.sourcesCtl.controls) do
                    if c.refresh then c.refresh() end
                end
            end
            notify("ROCORDER", "All settings reset to defaults.", 3)
        end)

    return { view = view, controls = controls }
end

-- Files-tab sort: a field plus a direction toggle (ascending/descending).
-- Each field returns a comparable scalar; the comparator wraps the field
-- getter and flips on direction. Decoupling the two lets the user pick
-- e.g. "Date ascending" or "Size descending" without the dropdown
-- needing N×2 entries.
local FILES_SORT_FIELDS = { "Date", "Game", "Duration", "Size" }
local FILES_SORT_GETTERS = {
    Date     = function(f) return f.startedAt or 0 end,
    Game     = function(f) return (f.placeName or "~"):lower() end,
    Duration = function(f) return f.durationSec or 0 end,
    Size     = function(f) return f.size or 0 end,
}
-- Sensible default direction per field — picking a new field resets the
-- direction to what most users want there. Game alphabetical (a→z);
-- everything else "largest / newest / longest first".
local FILES_SORT_DEFAULT_ASC = {
    Date = false, Game = true, Duration = false, Size = false,
}

local function buildFilesView(parent)
    local view = mk("Frame", { BackgroundTransparency = 1,
        Size = UDim2.fromScale(1, 1) }, parent)
    pad(view, 16); vlist(view, 10)

    -- ----- Header row: title + sort dropdown + direction toggle + refresh icon
    -- All actions cluster to the right with consistent 28×28 hit targets so
    -- they read as a toolbar. The old "Refresh" text button replaced with a
    -- circular-arrow icon that spins on click so the click is visibly
    -- acknowledged even when the disk state hasn't changed.
    local header = mk("Frame", { BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 32), LayoutOrder = 1 }, view)
    mk("TextLabel", { Text = "Recordings", Font = THEME.fontBold, TextSize = 16,
        TextColor3 = THEME.text, BackgroundTransparency = 1,
        Size = UDim2.new(0, 130, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left }, header)

    local currentSort = "Date"
    local sortAscending = false   -- default: newest / largest first

    -- Sort dropdown — short label "Sort: <field>" without a chevron glyph
    -- (Gotham renders it as tofu on some game / language combos). The
    -- whole button being filled-and-rounded reads as "click for a list"
    -- on its own; we don't need the chevron to communicate it.
    local sortBtn = mk("TextButton", {
        Text = "Sort: Date", Font = THEME.fontReg, TextSize = 12,
        TextColor3 = THEME.text, BackgroundColor3 = THEME.bg,
        BorderSizePixel = 0, AutoButtonColor = false,
        TextXAlignment = Enum.TextXAlignment.Left,
        Position = UDim2.new(1, -200, 0.5, -14),
        Size = UDim2.fromOffset(116, 28),
    }, header); corner(sortBtn, 4); stroke(sortBtn, THEME.border, 1)
    pad(sortBtn, 10, 0, 10, 0)

    -- Direction toggle. Uses ↓ (U+2193) / ↑ (U+2191), which Gotham does
    -- render (unlike the curved-arrow glyphs U+21BB / U+21BA). 32×28 so
    -- the glyph has horizontal breathing room — at 28×28 the bold arrow
    -- sat tight against the button's rounded edges.
    local dirBtn = mk("TextButton", {
        Text = "\xE2\x86\x93", Font = THEME.fontBold, TextSize = 18,
        TextColor3 = THEME.text, BackgroundColor3 = THEME.bg,
        BorderSizePixel = 0, AutoButtonColor = false,
        TextXAlignment = Enum.TextXAlignment.Center,
        TextYAlignment = Enum.TextYAlignment.Center,
        Position = UDim2.new(1, -80, 0.5, -14),
        Size = UDim2.fromOffset(32, 28),
    }, header); corner(dirBtn, 4); stroke(dirBtn, THEME.border, 1)

    -- Refresh — 🔄 emoji (U+1F504, "CLOCKWISE DOWNWARDS AND UPWARDS OPEN
    -- CIRCLE ARROWS") that spins 360° on click. The 1.24.2 "↻" (U+21BB)
    -- rendered as a blank box in Gotham. Emoji code points route through
    -- Roblox's system emoji fallback, which works consistently on
    -- Windows desktop.
    local refresh = mk("TextButton", {
        Text = "\xF0\x9F\x94\x84", Font = THEME.fontBold, TextSize = 16,
        TextColor3 = Color3.new(1, 1, 1),
        BackgroundColor3 = THEME.accent, BorderSizePixel = 0,
        AutoButtonColor = false,
        TextXAlignment = Enum.TextXAlignment.Center,
        TextYAlignment = Enum.TextYAlignment.Center,
        Position = UDim2.new(1, -36, 0.5, -14),
        Size = UDim2.fromOffset(36, 28) }, header); corner(refresh, 4)

    -- ----- Assets-cache banner ---------------------------------------
    -- Compact strip above the list showing the cached-asset count and a
    -- Clear-all button (confirm-on-second-click).
    local assetsBanner = mk("Frame", { BackgroundColor3 = THEME.panel,
        BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 40),
        LayoutOrder = 2 }, view)
    corner(assetsBanner, 6); pad(assetsBanner, 14, 8, 14, 8)
    local assetsLbl = mk("TextLabel", { Text = "Asset cache: …",
        Font = THEME.fontReg, TextSize = 12, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -130, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center }, assetsBanner)
    local clearAllBtn = mk("TextButton", { Text = "Clear all",
        Font = THEME.fontBold, TextSize = 12, TextColor3 = Color3.new(1,1,1),
        BackgroundColor3 = THEME.standby, BorderSizePixel = 0,
        AutoButtonColor = false,
        Position = UDim2.new(1, -120, 0.5, -13),
        Size = UDim2.fromOffset(120, 26) }, assetsBanner); corner(clearAllBtn, 4)
    confirmableButton(clearAllBtn, "Clear all", "Confirm?",
        THEME.standby, THEME.danger, function()
            local n = rec:ClearAssets()
            notify("ROCORDER", fmt("Cleared %d cached asset files.", n), 3)
            assetsLbl.Text = "Asset cache: empty"
        end)

    -- Cache count gets a bold callout in RichText so the number is the
    -- first thing the eye lands on. RichText is no-op for the
    -- error/empty messages so leave it enabled for all branches.
    assetsLbl.RichText = true
    local function refreshAssetsBanner()
        if not (listfiles and isfolder) then
            assetsLbl.Text = "Asset cache: <i>executor lacks file listing</i>"
            return
        end
        if not isfolder(ASSETS_FOLDER) then
            assetsLbl.Text = "Asset cache: empty"
            return
        end
        local ok, files = pcall(listfiles, ASSETS_FOLDER)
        local n = (ok and type(files) == "table") and #files or 0
        if n == 0 then
            assetsLbl.Text = "Asset cache: empty"
        else
            assetsLbl.Text = fmt("Asset cache: <b>%d</b> files in "
                .. "ROCORDER/assets/", n)
        end
    end

    -- ----- Recordings list ------------------------------------------
    -- Height = view height minus (header 32 + gap 10 + assetsBanner 40 +
    -- gap 10) = 92. Anything more leaves an unused strip at the bottom;
    -- anything less clips the last row's scrollbar thumb.
    local scroll = mk("ScrollingFrame", { BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 1, -92), LayoutOrder = 3,
        CanvasSize = UDim2.new(0,0,0,0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollBarThickness = 6, ScrollBarImageColor3 = THEME.border,
        BorderSizePixel = 0 }, view)
    vlist(scroll, 6); pad(scroll, 0, 0, 8, 0)

    local cachedFiles = {}   -- last `rec:GetRecordings()` result
    local refCount = {}      -- shared asset reference counts (rebuilt on populate)

    local function renderList()
        for _, c in ipairs(scroll:GetChildren()) do
            if c:IsA("Frame") then c:Destroy() end
        end
        -- Composed comparator: field getter + direction toggle. Stable
        -- secondary sort by startedAt so ties (e.g. same place name) order
        -- chronologically rather than randomly.
        local getter = FILES_SORT_GETTERS[currentSort]
            or FILES_SORT_GETTERS.Date
        table.sort(cachedFiles, function(a, b)
            local av, bv = getter(a), getter(b)
            if av == bv then
                return (a.startedAt or 0) > (b.startedAt or 0)
            end
            if sortAscending then return av < bv else return av > bv end
        end)
        if #cachedFiles == 0 then
            local empty = mk("Frame", { BackgroundColor3 = THEME.panel,
                BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 60) }, scroll)
            corner(empty, 6); pad(empty, 12)
            mk("TextLabel", { Text = "No recordings yet.",
                Font = THEME.fontReg, TextSize = 13,
                TextColor3 = THEME.subtext, BackgroundTransparency = 1,
                Size = UDim2.fromScale(1, 1),
                TextXAlignment = Enum.TextXAlignment.Left,
                TextYAlignment = Enum.TextYAlignment.Top }, empty)
            return
        end
        for _, f in ipairs(cachedFiles) do
            local row = mk("Frame", { BackgroundColor3 = THEME.panel,
                BorderSizePixel = 0,
                Size = UDim2.new(1, 0, 0, 0),
                AutomaticSize = Enum.AutomaticSize.Y }, scroll)
            corner(row, 6); pad(row, 14, 12, 14, 12)

            -- filename — full width minus the CLIP pill on the right.
            mk("TextLabel", { Text = f.name, Font = THEME.fontBold, TextSize = 13,
                TextColor3 = THEME.text, BackgroundTransparency = 1,
                Position = UDim2.fromOffset(0, 0),
                Size = UDim2.new(1, f.assetsIncomplete and -122 or -56, 0, 18),
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd }, row)
            -- 2.0.0 / fix 4: an interrupted recording is now labelled where the
            -- user looks, instead of listing as an ordinary one and failing in
            -- Blender ten minutes later. `complete == nil` is a pre-2.0 file
            -- that predates the flag and is NOT reported either way.
            local broken = (f.complete == false) or (f.hasRig == false)
            -- Voxel Gun: asset extraction was stopped (or failed) for this one.
            local noAssets = f.assetsIncomplete == true
            if broken or noAssets or f.isClip then
                local pillText  = broken and "INCOMPLETE" or (noAssets and "MISSING ASSETS" or "CLIP")
                local pillColor = (broken or noAssets) and THEME.danger or THEME.accent
                local pillW     = broken and 84 or (noAssets and 112 or 46)
                local pill = mk("TextLabel", { Text = pillText,
                    Font = THEME.fontBold, TextSize = 10,
                    TextColor3 = pillColor, BackgroundColor3 = THEME.bg,
                    BorderSizePixel = 0,
                    TextXAlignment = Enum.TextXAlignment.Center,
                    TextYAlignment = Enum.TextYAlignment.Center,
                    Position = UDim2.new(1, -pillW, 0, 0),
                    Size = UDim2.fromOffset(pillW, 18) }, row)
                corner(pill, 4); stroke(pill, pillColor, 1)
            end

            -- duration · date · achieved rate
            local duration = f.durationSec and humanDuration(f.durationSec)
                          or (f.hasMeta and "0s" or "?")
            local dateStr  = f.startedAt and os.date("%Y-%m-%d %H:%M", f.startedAt)
                          or "unknown date"
            local rateStr = ""
            if f.achievedHz then
                rateStr = fmt("  \xE2\x80\xA2  %.1f Hz", f.achievedHz)
                if f.padSlots and f.padSlots > 0 and f.frameCount and f.frameCount > 0 then
                    rateStr = rateStr .. fmt(" (%.0f%% padded)",
                        100 * f.padSlots / (f.frameCount + f.padSlots))
                end
            end
            mk("TextLabel", {
                Text = duration .. "  \xE2\x80\xA2  " .. dateStr .. rateStr,
                Font = THEME.fontMono, TextSize = 12,
                TextColor3 = (f.complete == false) and THEME.danger or THEME.subtext,
                BackgroundTransparency = 1,
                Position = UDim2.fromOffset(0, 22),
                Size = UDim2.new(1, 0, 0, 16),
                TextXAlignment = Enum.TextXAlignment.Left }, row)

            -- game · size, with a small 18×18 icon to the LEFT of the
            -- game name. The icon is inline with this metadata line
            -- instead of taking the whole left column of the card.
            local ICON_W, ICON_GAP = 18, 6
            local iconId = f.placeId and lookupGameIcon(f.placeId)
            local iconHolder = mk("Frame", {
                BackgroundColor3 = THEME.bg, BorderSizePixel = 0,
                Position = UDim2.fromOffset(0, 42),
                Size = UDim2.fromOffset(ICON_W, ICON_W) }, row)
            corner(iconHolder, 3); stroke(iconHolder, THEME.border, 1)
            if iconId then
                local img = mk("ImageLabel", {
                    BackgroundTransparency = 1,
                    Image = "rbxassetid://" .. tostring(iconId),
                    ScaleType = Enum.ScaleType.Fit,
                    Size = UDim2.fromScale(1, 1) }, iconHolder)
                corner(img, 3)
            end

            local gameStr = f.placeName
                         or (f.placeId and fmt("placeId %d", f.placeId))
                         or "unknown place"
            mk("TextLabel", {
                Text = gameStr .. "  \xE2\x80\xA2  " .. humanBytes(f.size or 0),
                Font = THEME.fontReg, TextSize = 12,
                TextColor3 = THEME.subtext, BackgroundTransparency = 1,
                Position = UDim2.fromOffset(ICON_W + ICON_GAP, 42),
                Size = UDim2.new(1, -(ICON_W + ICON_GAP), 0, 18),
                TextXAlignment = Enum.TextXAlignment.Left,
                TextYAlignment = Enum.TextYAlignment.Center,
                TextTruncate = Enum.TextTruncate.AtEnd }, row)

            -- ---- Action toolbar (horizontal, bottom) ----
            -- Horizontal action bar along the bottom of the card.
            -- Folder is a small icon (📂); Clear shows the unique-asset
            -- count; Delete keeps its danger-styled text.
            local toolbar = mk("Frame", { BackgroundTransparency = 1,
                Position = UDim2.fromOffset(0, 72),
                Size = UDim2.new(1, 0, 0, 28) }, row)
            hlist(toolbar, 8)

            -- Folder icon button. Copies the global shell-friendly path
            -- (e.g. `%LOCALAPPDATA%\Xeno\workspace\ROCORDER\recordings\
            -- <base>`) so the user can paste straight into Explorer's
            -- address bar. Falls back to the relative path with a
            -- different notify when the executor is unknown.
            local folderBtn = mk("TextButton", { Text = "\xF0\x9F\x93\x82",  -- 📂
                Font = THEME.fontBold, TextSize = 16,
                TextColor3 = THEME.text,
                BackgroundColor3 = THEME.tabActive, BorderSizePixel = 0,
                AutoButtonColor = false, LayoutOrder = 1,
                Size = UDim2.fromOffset(36, 28) }, toolbar); corner(folderBtn, 4)
            folderBtn.MouseEnter:Connect(function()
                TweenService:Create(folderBtn, HOVER_TWEEN,
                    { BackgroundColor3 = THEME.panelHi }):Play()
            end)
            folderBtn.MouseLeave:Connect(function()
                TweenService:Create(folderBtn, HOVER_TWEEN,
                    { BackgroundColor3 = THEME.tabActive }):Play()
            end)
            folderBtn.MouseButton1Click:Connect(function()
                local rel = f.folder or FOLDER
                local full = workspaceShellPath(rel)
                if setClipboard then
                    pcall(setClipboard, full)
                    if detectExecutorName() then
                        notify("ROCORDER",
                            "Path copied. Paste into Explorer's address bar.", 4)
                    else
                        notify("ROCORDER",
                            "Path copied (relative; couldn't detect executor name).", 4)
                    end
                else
                    notify("ROCORDER", "Path: " .. full, 8)
                end
            end)

            -- Clear: count is the *unique-to-this-recording* asset id
            -- count from refCount. We only delete those; assets shared
            -- with other recordings are left alone so their imports
            -- don't break.
            local _, uniqueN = rec:UniqueAssetsFor(f, refCount)
            local clearText = (uniqueN > 0)
                and fmt("Clear %d unique", uniqueN)
                or  "No unique assets"
            local clearBtn = mk("TextButton", { Text = clearText,
                Font = THEME.fontBold, TextSize = 12,
                TextColor3 = (uniqueN > 0) and Color3.new(1,1,1) or THEME.subtext,
                BackgroundColor3 = (uniqueN > 0) and THEME.tabActive or THEME.bg,
                BorderSizePixel = 0, AutoButtonColor = false,
                LayoutOrder = 2,
                Size = UDim2.fromOffset(128, 28) }, toolbar); corner(clearBtn, 4)
            if uniqueN > 0 then
                confirmableButton(clearBtn, clearText, "Confirm?",
                    THEME.tabActive, THEME.danger, function()
                        local unique = rec:UniqueAssetsFor(f, refCount)
                        -- Count BEFORE deletion. Each id can have up to 3
                        -- companion files on disk (`<id>`, `<id>.geom.json`,
                        -- `<id>.png`), so the deleted-files total often
                        -- doesn't match the id count — but the user pressed
                        -- "Clear N unique", so what they want to see is "N
                        -- cleared", matching the label.
                        local idCount = 0
                        for _ in pairs(unique) do idCount = idCount + 1 end
                        rec:ClearAssets(unique)
                        notify("ROCORDER",
                            fmt("Cleared %d unique asset(s).", idCount), 3)
                        refreshAssetsBanner()
                        -- After delete, the on-disk files for these ids are
                        -- gone. UniqueAssetsFor's mustBeCached filter will
                        -- now exclude them, so the next renderList shows
                        -- "No unique assets" on this row. Cheap rebuild —
                        -- refCount is unchanged (rig.json content unaffected)
                        -- but we run the full populate to keep the cache
                        -- banner count and per-row labels in sync.
                        renderList()
                    end)
            end

            -- Voxel Gun: finish a stopped / failed extraction later.
            if f.assetsIncomplete then
                local exBtn = mk("TextButton", {
                    Text = f.assetsMissing and fmt("Extract %d missing", f.assetsMissing)
                        or "Extract assets",
                    Font = THEME.fontBold, TextSize = 12, TextColor3 = Color3.new(1, 1, 1),
                    BackgroundColor3 = THEME.accent, BorderSizePixel = 0,
                    AutoButtonColor = false, LayoutOrder = 3,
                    Size = UDim2.fromOffset(128, 28) }, toolbar); corner(exBtn, 4)
                exBtn.MouseButton1Click:Connect(function()
                    local ok, n = rec:ExtractFolder(f.folder)
                    if ok then
                        notify("ROCORDER", fmt("Queued %d assets for %s.", n, f.base), 4)
                        exBtn.Text = "Queued"
                    else
                        notify("ROCORDER", "Could not queue: " .. tostring(n), 5)
                    end
                end)
            end

            -- Delete: full recording wipe.
            local del = mk("TextButton", { Text = "Delete",
                Font = THEME.fontBold, TextSize = 12, TextColor3 = Color3.new(1,1,1),
                BackgroundColor3 = THEME.danger, BorderSizePixel = 0,
                AutoButtonColor = false, LayoutOrder = 4,
                Size = UDim2.fromOffset(88, 28) }, toolbar); corner(del, 4)
            confirmableButton(del, "Delete", "Confirm?",
                THEME.danger, THEME.dangerHi, function()
                    rec:DeleteRecording(f.name)
                    row:Destroy()
                    for i, item in ipairs(cachedFiles) do
                        if item.name == f.name then
                            table.remove(cachedFiles, i); break
                        end
                    end
                    -- Rebuild refCount so neighbouring rows' "unique"
                    -- counts update after one recording leaves the set.
                    refCount = rec:_buildAssetRefCount(cachedFiles)
                    local any = false
                    for _, c in ipairs(scroll:GetChildren()) do
                        if c:IsA("Frame") then any = true; break end
                    end
                    if not any then renderList() end
                    refreshAssetsBanner()
                end)
        end
    end

    local function populate()
        cachedFiles = rec:GetRecordings()
        -- One-pass refCount build across the whole list. Each row's
        -- unique-asset-count lookup is then O(rig-size) instead of N²
        -- across the dataset.
        refCount = rec:_buildAssetRefCount(cachedFiles)
        refreshAssetsBanner()
        renderList()
    end

    sortBtn.MouseButton1Click:Connect(function()
        _showChoiceDropdown(sortBtn, FILES_SORT_FIELDS, currentSort, function(v)
            currentSort = v
            sortBtn.Text = "Sort: " .. v
            -- Reset to the field's natural direction (a→z for Game,
            -- newest/largest first elsewhere) so the user doesn't have to
            -- click the arrow after picking a new field.
            local defAsc = FILES_SORT_DEFAULT_ASC[v]
            if defAsc ~= nil then
                sortAscending = defAsc
                dirBtn.Text = sortAscending
                    and "\xE2\x86\x91" or "\xE2\x86\x93"
            end
            renderList()  -- cheap — same cached files, new order
        end)
    end)

    -- Asc/desc toggle. Arrow points the way the values flow: ↓ = high
    -- to low (descending, the default), ↑ = low to high (ascending).
    dirBtn.MouseButton1Click:Connect(function()
        sortAscending = not sortAscending
        dirBtn.Text = sortAscending and "\xE2\x86\x91" or "\xE2\x86\x93"
        renderList()
    end)

    -- Refresh: spin the icon 360° so the click is visibly acknowledged
    -- regardless of whether the disk state changed. Tween targets the
    -- button itself; we add 360 each time so the spin compounds cleanly
    -- if the user mashes the button.
    refresh.MouseButton1Click:Connect(function()
        local target = refresh.Rotation + 360
        TweenService:Create(refresh,
            TweenInfo.new(0.5, Enum.EasingStyle.Quad,
                Enum.EasingDirection.Out),
            { Rotation = target }):Play()
        populate()
    end)
    UI.refreshFiles = populate
    return { view = view, populate = populate }
end

local function buildSourcesView(parent)
    -- Was a plain Frame; switched to a ScrollingFrame so the page handles
    -- long descriptions and the extra "Audio events" planned card without
    -- clipping at narrow window sizes.
    local view = mk("ScrollingFrame", { BackgroundTransparency = 1,
        Size = UDim2.fromScale(1, 1), CanvasSize = UDim2.new(0,0,0,0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollBarThickness = 6,
        ScrollBarImageColor3 = THEME.border, BorderSizePixel = 0 }, parent)
    pad(view, 16); vlist(view, 12)

    mk("TextLabel", { Text = "Capture Sources", Font = THEME.fontBold,
        TextSize = 16, TextColor3 = THEME.text, BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 22), LayoutOrder = 1,
        TextXAlignment = Enum.TextXAlignment.Left }, view)
    -- Intro paragraph auto-grows; the row layout below already handles wrap
    -- but the intro needs AutomaticSize too so longer copy doesn't clip.
    local intro = mk("TextLabel", {
        Text = "Toggle what each tick captures. Changes save instantly and "
            .. "apply to both full recordings and the Instant Replay buffer.",
        Font = THEME.fontReg, TextSize = 12, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        TextWrapped = true, LayoutOrder = 2,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextXAlignment = Enum.TextXAlignment.Left }, view)

    local controls = {}  -- key -> { btn, refresh }   (for cross-tab sync)

    -- A source card wraps the unified row helper in a panel background so
    -- it reads as a discrete toggle (one source = one card) instead of a
    -- list of settings.
    local function sourceCard(d, order)
        local card = mk("Frame", { BackgroundColor3 = THEME.panel,
            BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order }, view)
        corner(card, 6); pad(card, 14, 10, 14, 4)
        local r = buildSettingRow(card, d, controls)
        return card, r
    end

    local function plannedCard(name, desc, order)
        local card = mk("Frame", { BackgroundColor3 = THEME.panel,
            BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order }, view)
        corner(card, 6); pad(card, 14, 10, 14, 10)
        local CTRL_W, CTRL_GAP = 92, 14
        mk("TextLabel", { Text = name, Font = THEME.fontBold, TextSize = 13,
            TextColor3 = THEME.text, BackgroundTransparency = 1,
            Size = UDim2.new(1, -(CTRL_W + CTRL_GAP), 0, 18),
            TextXAlignment = Enum.TextXAlignment.Left }, card)
        mk("TextLabel", { Text = desc, Font = THEME.fontReg, TextSize = 12,
            TextColor3 = THEME.subtext, BackgroundTransparency = 1,
            Position = UDim2.fromOffset(0, 22),
            Size = UDim2.new(1, -(CTRL_W + CTRL_GAP), 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true,
            TextYAlignment = Enum.TextYAlignment.Top,
            TextXAlignment = Enum.TextXAlignment.Left }, card)
        local pill = mk("TextLabel", { Text = "PLANNED",
            Font = THEME.fontBold, TextSize = 11,
            TextColor3 = Color3.new(1, 1, 1),
            BackgroundColor3 = THEME.standby, BorderSizePixel = 0,
            Position = UDim2.new(1, -CTRL_W, 0, 2),
            Size = UDim2.fromOffset(CTRL_W, 22),
        }, card); corner(pill, 4)
    end

    local order = 3
    for _, d in ipairs(settingsForGroup("Sources")) do
        sourceCard(d, order); order = order + 1
    end

    return { view = view, controls = controls }
end

----------------------------------------------------------------
-- UI: window assembly
----------------------------------------------------------------
local function buildUI()
    local parent = getUIParent()
    if not parent then return end
    local gui = mk("ScreenGui", {
        Name = "ROCORDER_UI",
        IgnoreGuiInset = true, ResetOnSpawn = false,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        DisplayOrder = 1000000,
    })
    gui.Parent = parent

    local WINDOW_W, WINDOW_H = 640, 560
    local TITLE_H, TAB_H, FOOTER_H = 38, 36, 28

    local window = mk("Frame", {
        Name = "Window", BackgroundColor3 = THEME.bg, BorderSizePixel = 0,
        Position = UDim2.fromOffset(60, 60),
        Size = UDim2.fromOffset(WINDOW_W, WINDOW_H),
        AnchorPoint = Vector2.new(0, 0), ClipsDescendants = true,
    }, gui); corner(window, 10); stroke(window, THEME.border, 1)
    UI.windowFullHeight = WINDOW_H

    -- ---- title bar ----
    local title = mk("Frame", { Name = "TitleBar",
        BackgroundColor3 = THEME.titleBar, BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, TITLE_H),
    }, window); corner(title, 10)
    -- mask the bottom of the title bar's rounded corner so it merges into the content
    mk("Frame", { BackgroundColor3 = THEME.titleBar, BorderSizePixel = 0,
        Position = UDim2.new(0, 0, 0.5, 0), Size = UDim2.new(1, 0, 0.5, 0) }, title)

    -- accent stripe along the title bar's left edge — gives the window a recognizable mark
    mk("Frame", { BackgroundColor3 = THEME.accent, BorderSizePixel = 0,
        Position = UDim2.fromOffset(0, 8),
        Size = UDim2.fromOffset(3, TITLE_H - 16) }, title)

    mk("TextLabel", { Text = "ROCORDER",
        Font = THEME.fontBold, TextSize = 14, TextColor3 = THEME.text,
        BackgroundTransparency = 1,
        Position = UDim2.fromOffset(14, 0),
        Size = UDim2.fromOffset(96, TITLE_H),
        TextXAlignment = Enum.TextXAlignment.Left }, title)
    mk("TextLabel", { Text = "v" .. ROCORDER_VERSION .. "  \xC2\xB7  Voxel Gun edition",
        Font = THEME.fontMono, TextSize = 12, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1,
        Position = UDim2.fromOffset(94, 0),
        Size = UDim2.new(1, -200, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left }, title)

    local function titleIconBtn(text, x)
        local b = mk("TextButton", { Text = text, Font = THEME.fontBold,
            TextSize = 16, TextColor3 = THEME.subtext,
            BackgroundTransparency = 1, AutoButtonColor = false,
            Position = UDim2.new(1, x, 0, 0),
            Size = UDim2.fromOffset(TITLE_H, TITLE_H) }, title)
        b.MouseEnter:Connect(function()
            TweenService:Create(b, HOVER_TWEEN, { TextColor3 = THEME.text }):Play()
        end)
        b.MouseLeave:Connect(function()
            TweenService:Create(b, HOVER_TWEEN, { TextColor3 = THEME.subtext }):Play()
        end)
        return b
    end
    local minBtn   = titleIconBtn("\xE2\x80\x93", -TITLE_H * 2)  -- en dash
    local closeBtn = titleIconBtn("\xE2\x9C\x95", -TITLE_H)       -- ✕
    minBtn.MouseButton1Click:Connect(function()
        UI:setMinimized(not UI.minimized)
    end)
    closeBtn.MouseButton1Click:Connect(function() UI:setVisible(false) end)
    UI.minBtn = minBtn
    -- Held by setVisible to flip Modal on/off so the cursor unlocks
    -- whenever the panel is open. Modal=true on any visible GuiButton
    -- tells Roblox to release the mouse to the OS.
    UI.closeBtn = closeBtn

    -- drag
    do
        local dragging, startPos, startMouse
        title.InputBegan:Connect(function(i)
            if i.UserInputType == Enum.UserInputType.MouseButton1
                or i.UserInputType == Enum.UserInputType.Touch then
                dragging = true
                startPos = window.Position
                startMouse = Vector2.new(i.Position.X, i.Position.Y)
            end
        end)
        rec.conns.uiDragChanged = UserInputService.InputChanged:Connect(function(i)
            if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement
                or i.UserInputType == Enum.UserInputType.Touch) then
                local dx = i.Position.X - startMouse.X
                local dy = i.Position.Y - startMouse.Y
                window.Position = UDim2.new(
                    startPos.X.Scale, startPos.X.Offset + dx,
                    startPos.Y.Scale, startPos.Y.Offset + dy)
            end
        end)
        rec.conns.uiDragEnded = UserInputService.InputEnded:Connect(function(i)
            if i.UserInputType == Enum.UserInputType.MouseButton1
                or i.UserInputType == Enum.UserInputType.Touch then
                dragging = false
            end
        end)
    end

    -- ---- tab bar with accent indicators ----
    -- Tabs now fill the full bar width (each takes 1/N of the available
    -- space after padding) instead of sitting at a fixed 94px width on the
    -- left. Easier to click + the window doesn't feel half-used.
    local tabBar = mk("Frame", { BackgroundColor3 = THEME.titleBar,
        BorderSizePixel = 0, Position = UDim2.new(0, 0, 0, TITLE_H),
        Size = UDim2.new(1, 0, 0, TAB_H) }, window)
    pad(tabBar, 12, 4, 12, 0)
    -- 1px divider line UNDER the tab bar — parented to window so the tab bar's
    -- UIListLayout doesn't try to lay it out (and consume the whole row width).
    mk("Frame", { BackgroundColor3 = THEME.border, BorderSizePixel = 0,
        BackgroundTransparency = 0.5,
        Position = UDim2.new(0, 0, 0, TITLE_H + TAB_H - 1),
        Size = UDim2.new(1, 0, 0, 1) }, window)

    local content = mk("Frame", { BackgroundColor3 = THEME.bg,
        BorderSizePixel = 0,
        Position = UDim2.new(0, 0, 0, TITLE_H + TAB_H),
        Size = UDim2.new(1, 0, 1, -(TITLE_H + TAB_H + FOOTER_H)) }, window)

    -- ---- footer / hotkey hint bar ----
    local footer = mk("Frame", { BackgroundColor3 = THEME.titleBar,
        BorderSizePixel = 0,
        Position = UDim2.new(0, 0, 1, -FOOTER_H),
        Size = UDim2.new(1, 0, 0, FOOTER_H) }, window)
    mk("Frame", { BackgroundColor3 = THEME.border, BorderSizePixel = 0,
        BackgroundTransparency = 0.5,
        Size = UDim2.new(1, 0, 0, 1) }, footer)
    local footerLabel = mk("TextLabel", {
        Font = THEME.fontMono, TextSize = 12, TextColor3 = THEME.subtext,
        BackgroundTransparency = 1, Text = "",
        Position = UDim2.fromOffset(14, 0),
        Size = UDim2.new(1, -28, 1, 0),
        TextXAlignment = Enum.TextXAlignment.Left }, footer)
    UI.footerLabel = footerLabel

    -- Reorder so Sources (capture toggles) sits next to Record, where it
    -- conceptually belongs — Settings and Files are admin/library tabs and
    -- get pushed right.
    local tabs = { "Record", "Sources", "Settings", "Files" }
    UI.tabBtns = {}
    UI.tabIndicators = {}
    UI.tabViews = {}
    local TAB_GAP = 6
    -- Each tab takes 1/N of the bar minus a gap. Tab i sits at i/N from the
    -- left; the trailing -TAB_GAP on the size leaves the gap to its right.
    -- Simpler than computing cumulative offsets and stays pixel-clean as
    -- the window resizes.
    for i, name in ipairs(tabs) do
        local b = mk("TextButton", { Text = name, Font = THEME.fontBold,
            TextSize = 13, TextColor3 = THEME.subtext,
            BackgroundColor3 = THEME.tabInact,
            BorderSizePixel = 0, AutoButtonColor = false,
            Position = UDim2.new((i - 1) / #tabs, 0, 0, 0),
            Size = UDim2.new(1 / #tabs, -TAB_GAP, 0, 30),
            LayoutOrder = i }, tabBar)
        corner(b, 6)
        -- accent underline shown when active — full-width along the tab
        local indicator = mk("Frame", {
            BackgroundColor3 = THEME.accent, BorderSizePixel = 0,
            Position = UDim2.new(0.5, -22, 1, -2),
            Size = UDim2.fromOffset(44, 2), Visible = false,
        }, b)
        corner(indicator, 1)
        b.MouseEnter:Connect(function()
            if UI.activeTab ~= name then
                TweenService:Create(b, HOVER_TWEEN,
                    { TextColor3 = THEME.text }):Play()
            end
        end)
        b.MouseLeave:Connect(function()
            if UI.activeTab ~= name then
                TweenService:Create(b, HOVER_TWEEN,
                    { TextColor3 = THEME.subtext }):Play()
            end
        end)
        b.MouseButton1Click:Connect(function() UI:selectTab(name) end)
        UI.tabBtns[name] = b
        UI.tabIndicators[name] = indicator
    end

    UI.recordCtl   = buildRecordView(content)
    UI.settingsCtl = buildSettingsView(content)
    UI.filesCtl    = buildFilesView(content)
    UI.sourcesCtl  = buildSourcesView(content)

    UI.tabViews.Record   = UI.recordCtl.view
    UI.tabViews.Settings = UI.settingsCtl.view
    UI.tabViews.Files    = UI.filesCtl.view
    UI.tabViews.Sources  = UI.sourcesCtl.view

    UI.gui = gui; UI.window = window
    UI.tabBar = tabBar; UI.content = content; UI.footer = footer
    UI:selectTab("Record")
    -- Initialize visible state through setVisible so the closeBtn.Modal
    -- flag (which unlocks the mouse) is set in step with the actual
    -- window visibility, including on first load.
    UI:setVisible(true)
    UI:_startStatusLoop()
end

function UI:selectTab(name)
    self.activeTab = name
    for tabName, view in pairs(self.tabViews) do
        view.Visible = (tabName == name)
    end
    for tabName, btn in pairs(self.tabBtns) do
        local active = (tabName == name)
        TweenService:Create(btn, HOVER_TWEEN, {
            BackgroundColor3 = active and THEME.tabActive or THEME.tabInact,
            TextColor3 = active and THEME.text or THEME.subtext,
        }):Play()
        local ind = self.tabIndicators and self.tabIndicators[tabName]
        if ind then ind.Visible = active end
    end
    if name == "Files" and self.refreshFiles then self.refreshFiles() end
end

function UI:setVisible(v)
    self.visible = v
    if self.window then self.window.Visible = v end
    -- Force-unlock the mouse cursor whenever the panel is open. Many games
    -- (FPS, third-person shooters) lock the cursor to screen-center; Modal
    -- on any visible GuiButton tells Roblox "this UI is in foreground —
    -- release the cursor to the OS". Toggling it on/off with the panel
    -- means the game's lock resumes automatically as soon as we close.
    if self.closeBtn then self.closeBtn.Modal = v and true or false end
end

function UI:toggle() self:setVisible(not self.visible) end

function UI:setMinimized(min)
    if not self.window then return end
    self.minimized = min
    if self.tabBar then  self.tabBar.Visible  = not min end
    if self.content then self.content.Visible = not min end
    if self.footer then  self.footer.Visible  = not min end
    -- collapse window to just the title bar height when minimized
    local h = min and 38 or (self.windowFullHeight or 560)
    self.window.Size = UDim2.new(0, self.window.AbsoluteSize.X, 0, h)
    if self.minBtn then
        self.minBtn.Text = min and "\xE2\x96\xA2" or "\xE2\x80\x93"  -- ▢ vs –
    end
end

-- Live roster + per-player record toggle. Diff-based: rows are created once
-- per player (so avatar thumbnails don't reload), then re-styled each refresh
-- to reflect the current effective record state.
function UI:_refreshPlayerFilter()
    local ctl = self.recordCtl; if not ctl or not ctl.filter then return end
    local f = ctl.filter
    local localPlayer = Players.LocalPlayer

    local present = {}
    for _, p in ipairs(Players:GetPlayers()) do present[p.UserId] = p end

    -- drop rows for players who left
    for uid, row in pairs(f.rows) do
        if not present[uid] then
            pcall(function() row.frame:Destroy() end)
            f.rows[uid] = nil
        end
    end

    local function makeRow(uid, p)
        local frame = mk("TextButton", { Text = "", AutoButtonColor = false,
            BackgroundColor3 = THEME.panelHi, BorderSizePixel = 0,
            Size = UDim2.new(1, 0, 0, 30), LayoutOrder = f.nextOrder }, f.rowsHost)
        f.nextOrder = f.nextOrder + 1
        corner(frame, 6)
        local av = mk("ImageLabel", { BackgroundColor3 = THEME.bg,
            BorderSizePixel = 0,
            Image = "rbxthumb://type=AvatarHeadShot&id=" .. uid .. "&w=48&h=48",
            Position = UDim2.fromOffset(4, 3), Size = UDim2.fromOffset(24, 24) },
            frame)
        corner(av, 12)
        local name = mk("TextLabel", { Font = THEME.fontReg, TextSize = 12,
            TextColor3 = THEME.text, BackgroundTransparency = 1,
            Position = UDim2.fromOffset(34, 0), Size = UDim2.new(1, -140, 1, 0),
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd }, frame)
        local chip = mk("TextLabel", { Font = THEME.fontBold, TextSize = 11,
            BackgroundColor3 = THEME.bg, BorderSizePixel = 0,
            TextColor3 = Color3.new(1, 1, 1),
            AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -6, 0.5, 0),
            Size = UDim2.fromOffset(92, 22),
            TextXAlignment = Enum.TextXAlignment.Center,
            TextYAlignment = Enum.TextYAlignment.Center }, frame)
        corner(chip, 4)
        frame.MouseButton1Click:Connect(function()
            _cyclePlayerFilter(uid)
            rec:_refilter()
            self:_refreshPlayerFilter()
        end)
        local row = { frame = frame, av = av, name = name, chip = chip }
        f.rows[uid] = row
        return row
    end

    local total, recordedCount, includeCount, excludeCount = 0, 0, 0, 0
    for uid, p in pairs(present) do
        local row = f.rows[uid] or makeRow(uid, p)
        local mode = PLAYER_FILTER[uid]
        local recorded = _shouldRecordPlayer(p, rec.cfg)
        total = total + 1
        if recorded then recordedCount = recordedCount + 1 end
        if mode == "include" then includeCount = includeCount + 1
        elseif mode == "exclude" then excludeCount = excludeCount + 1 end

        local isLocal = (p == localPlayer)
        row.name.Text = (p.DisplayName or p.Name)
            .. (isLocal and "  (you)" or "")

        local chipText, chipBg
        if mode == "include" then chipText, chipBg = "INCLUDED", THEME.success
        elseif mode == "exclude" then chipText, chipBg = "EXCLUDED", THEME.danger
        elseif recorded then chipText, chipBg = "REC", THEME.accent
        else chipText, chipBg = "paused", THEME.standby end
        row.chip.Text = chipText
        row.chip.BackgroundColor3 = chipBg

        if recorded then
            row.frame.BackgroundColor3 = THEME.panelHi
            row.name.TextColor3 = THEME.text
            row.av.ImageColor3 = Color3.new(1, 1, 1)
        else
            row.frame.BackgroundColor3 = THEME.panel
            row.name.TextColor3 = THEME.subtext
            row.av.ImageColor3 = Color3.fromRGB(105, 108, 116)
        end
    end

    if includeCount > 0 then
        f.summary.Text = fmt("Recording only %d included \xE2\x80\xA2 %d paused",
            recordedCount, total - recordedCount)
    elseif recordedCount < total then
        -- some not recorded: explicit excludes and/or local not opted in
        local why = excludeCount > 0 and fmt(" \xE2\x80\xA2 %d excluded", excludeCount) or ""
        f.summary.Text = fmt("Recording %d of %d%s", recordedCount, total, why)
    else
        f.summary.Text = fmt("Recording all %d player%s", total,
            total == 1 and "" or "s")
    end
end


-- Capture health. Thresholds: amber below 29/30 of the requested rate (one
-- dropped sample in thirty), red below 0.8; the sampler goes amber at a
-- quarter of a frame at the requested rate and red at a whole frame.
function UI:_refreshHealth(roster)
    local ctl = self.recordCtl
    if not ctl or not ctl.health then return end
    local setTxt, setCol = RECTAB.setTxt, RECTAB.setCol
    local v = ctl.health.v
    local want = math.max(1, tonumber(rec.cfg.TICK_RATE) or 30)
    local frameMs = 1000.0 / want
    local s = rec.session

    if s then
        local el = s:elapsed()
        local ach = el > 0 and (s.frames / el) or 0
        setTxt(v.rate, fmt("%.2f / %d Hz  \xC2\xB7  %d frames  \xC2\xB7  %s",
            ach, want, s.frames, humanBytes(s.w.bytes)))
        local col = THEME.success
        if el > 2 and ach < want * 0.8 then col = THEME.danger
        elseif el > 2 and ach < want * (29 / 30) then col = THEME.warn end
        setCol(v.rate, col)
    elseif rec.replay then
        setTxt(v.rate, fmt("instant replay buffering  \xC2\xB7  %.1f s  \xC2\xB7  %d lines",
            rec.replay:seconds(), rec.replay.count))
        setCol(v.rate, THEME.subtext)
    else
        setTxt(v.rate, "idle")
        setCol(v.rate, THEME.subtext)
    end

    if E.running and E.stats.frames > 0 then
        local avg = E.stats.sampleMsSum / E.stats.frames
        setTxt(v.cost, fmt("%.2f ms avg  \xC2\xB7  %.2f ms max  \xC2\xB7  %d active parts  "
            .. "\xC2\xB7  frame budget %.1f ms", avg, E.stats.sampleMsMax, E.activeN, frameMs))
        local col = THEME.success
        if avg >= frameMs then col = THEME.danger elseif avg >= frameMs * 0.25 then col = THEME.warn end
        setCol(v.cost, col)
    else
        setTxt(v.cost, E.running and "measuring\xE2\x80\xA6" or "engine idle")
        setCol(v.cost, THEME.subtext)
    end

    local hs = E.running and E.hookStatus or nil
    if hs then
        local cull = (hs.forcePoseAll == true) and "culling OFF (all posed)"
            or (hs.forcePoseAll == false and "culling ON (game default)")
            or ("culling: " .. tostring(hs.forcePoseAll))
        local deaths = (hs.deaths == true) and "deaths hooked" or ("deaths: " .. tostring(hs.deaths))
        setTxt(v.hooks, fmt("%s  \xC2\xB7  %s  \xC2\xB7  victim hook x%s%s", cull, deaths,
            tostring(hs.diedHook), E.stats.hookErrors > 0
                and fmt("  \xC2\xB7  %d HOOK ERRORS", E.stats.hookErrors) or ""))
        local ok = hs.deaths == true and (tonumber(hs.diedHook) or 0) > 0
            and E.stats.hookErrors == 0
            and (hs.forcePoseAll == true or not rec.cfg.FORCE_POSE_ALL)
        setCol(v.hooks, ok and THEME.success or THEME.warn)
    else
        setTxt(v.hooks, "not installed (engine idle)")
        setCol(v.hooks, THEME.subtext)
    end

    local inServer = #Players:GetPlayers()
    local bodies = (roster.counts.player or 0) + (roster.counts.bot or 0) + (roster.counts.self or 0)
    if E.running then
        setTxt(v.posed, fmt("%d bodies drawn (%d players \xC2\xB7 %d bots \xC2\xB7 you %d)  "
            .. "\xC2\xB7  %d players in server", bodies, roster.counts.player or 0,
            roster.counts.bot or 0, roster.counts.self or 0, inServer))
        setCol(v.posed, THEME.text)
    else
        setTxt(v.posed, fmt("%d players in server", inServer))
        setCol(v.posed, THEME.subtext)
    end

    if s then
        setTxt(v.writer, fmt("%s written  \xC2\xB7  %d failed flushes  \xC2\xB7  worst flush %.1f ms%s",
            humanBytes(s.w.bytes), s.w.failures, s.w.flushMsMax,
            s.w.lastErr and ("  \xC2\xB7  " .. s.w.lastErr) or ""))
        setCol(v.writer, s.w.failures > 0 and THEME.danger or THEME.text)
    else
        setTxt(v.writer, "no file open")
        setCol(v.writer, THEME.subtext)
    end

    local n = self._panelN or 0
    if n > 0 then
        setTxt(v.panel, fmt("%.3f ms last  \xC2\xB7  %.3f avg  \xC2\xB7  %.3f max  \xC2\xB7  %d repaints",
            self._panelMs or 0, (self._panelSum or 0) / n, self._panelMax or 0, n))
        setCol(v.panel, ((self._panelMs or 0) >= frameMs * 0.25) and THEME.warn or THEME.success)
    else
        setTxt(v.panel, "measuring\xE2\x80\xA6")
        setCol(v.panel, THEME.subtext)
    end
end

-- The live source list. Rows are pooled by entity id and only re-texted.
function UI:_refreshSources(roster)
    local ctl = self.recordCtl
    if not ctl or not ctl.sources then return end
    local setTxt, setCol, setOrder = RECTAB.setTxt, RECTAB.setCol, RECTAB.setOrder
    local sp = ctl.sources
    local writing = (rec.session ~= nil) or (rec.replay ~= nil)

    setTxt(sp.summary, E.running
        and fmt("%d bodies/rigs  \xC2\xB7  %d in the world  \xC2\xB7  %d parts in the world  "
            .. "\xC2\xB7  %d deaths", roster.total, roster.emitting, roster.parts, E.stats.deaths)
        or "engine idle \xE2\x80\x94 start a recording or turn on Instant Replay")
    setCol(sp.summary, E.running and THEME.text or THEME.subtext)

    local byGroup = {}
    for _, r in ipairs(roster.rows) do
        local g = byGroup[r.source]
        if not g then g = {}; byGroup[r.source] = g end
        g[#g + 1] = r
    end

    local seen, order = {}, 0
    for _, gd in ipairs(RECTAB.GROUPS) do
        order = order + 1
        local head = sp.heads[gd.key]
        if not head then
            head = mk("TextLabel", { Font = THEME.fontBold, TextSize = 10,
                TextColor3 = THEME.subtext, BackgroundTransparency = 1,
                Size = UDim2.new(1, 0, 0, 14),
                TextXAlignment = Enum.TextXAlignment.Left }, sp.rowsHost)
            sp.heads[gd.key] = head
        end
        setOrder(head, order)
        local on = rec.cfg[gd.src] ~= false
        if not on then
            setTxt(head, gd.label .. "  \xE2\x80\x94  SOURCE OFF")
            setCol(head, THEME.subtext)
        elseif not E.running then
            setTxt(head, gd.label .. "  \xC2\xB7  idle")
            setCol(head, THEME.subtext)
        elseif gd.key == "camera" then
            local fresh = E.camLastClock and (os.clock() - E.camLastClock) < 1.0
            if not workspace.CurrentCamera then
                setTxt(head, gd.label .. "  \xE2\x80\x94  ON, but workspace.CurrentCamera is nil")
                setCol(head, THEME.danger)
            else
                setTxt(head, fmt("%s  \xC2\xB7  %s  \xC2\xB7  %d samples", gd.label,
                    fresh and "moving" or "still", E.camTicks or 0))
                setCol(head, THEME.success)
            end
        elseif gd.summary then
            local nEnt = roster.counts[gd.key] or 0
            local extra = ""
            if gd.key == "death" then extra = fmt("  \xC2\xB7  %d deaths recorded", E.stats.deaths) end
            setTxt(head, fmt("%s  \xC2\xB7  %d in the world%s", gd.label, nEnt, extra))
            setCol(head, THEME.accent)
        else
            local list = byGroup[gd.key] or {}
            local nIn = 0
            for _, r in ipairs(list) do if r.emitting then nIn = nIn + 1 end end
            if #list == 0 then
                setTxt(head, gd.label .. "  \xE2\x80\x94  none")
                setCol(head, THEME.subtext)
            else
                setTxt(head, fmt("%s  %d  \xC2\xB7  %d in the world", gd.label, #list, nIn))
                setCol(head, (writing and nIn == 0) and THEME.warn or THEME.accent)
            end
            for _, r in ipairs(list) do
                order = order + 1
                seen[r.eid] = true
                local row = sp.rows[r.eid]
                if not row then
                    row = RECTAB.row(sp.rowsHost)
                    sp.rows[r.eid] = row
                end
                setOrder(row.frame, order)
                setTxt(row.name, fmt("[%s] %s", tostring(r.uid), tostring(r.name)))
                setTxt(row.meta, fmt("%dp \xC2\xB7 %s \xC2\xB7 %s \xC2\xB7 %s", r.inWorld,
                    r.weapon or "no gun", r.dist and fmt("%.0f", r.dist) or "\xE2\x80\x94",
                    r.emitting and "REC" or "not drawn"))
                local c = r.emitting and THEME.text or THEME.subtext
                setCol(row.name, c)
                setCol(row.meta, c)
                local dcol = r.emitting and THEME.success or THEME.standby
                if row.dot.BackgroundColor3 ~= dcol then row.dot.BackgroundColor3 = dcol end
            end
        end
    end
    for eid, row in pairs(sp.rows) do
        if not seen[eid] then
            pcall(function() row.frame:Destroy() end)
            sp.rows[eid] = nil
        end
    end
end

function UI:_refreshStatus()
    local ctl = self.recordCtl; if not ctl then return end
    local s = ctl.status
    local sess = rec.session
    if sess then
        s.dot.BackgroundColor3 = THEME.recording
        s.statusLabel.Text = "Recording"
        ctl.recordBtn.Text = "Stop Recording"
        setButtonColors(ctl.recordBtn, THEME.danger, THEME.dangerHi)
        local el = sess:elapsed()
        s.fields.time.Text = humanDuration(el)
        s.fields.ticks.Text = fmt("%d f \xC2\xB7 %.1f/%d Hz \xC2\xB7 %s", sess.frames,
            el > 0 and sess.frames / el or 0, rec.cfg.TICK_RATE, humanBytes(sess.w.bytes))
        s.fields.distance.Text = fmt("%d deaths \xC2\xB7 %d events", sess.deaths, sess.events)
    elseif rec.replay then
        s.dot.BackgroundColor3 = THEME.accent
        s.statusLabel.Text = "Instant Replay (buffering)"
        ctl.recordBtn.Text = "Start Recording"
        setButtonColors(ctl.recordBtn, THEME.accent, THEME.accentHi)
        s.fields.time.Text = "\xE2\x80\x94"
        s.fields.ticks.Text = "\xE2\x80\x94"
        s.fields.distance.Text = fmt("%d deaths \xC2\xB7 %d events (buffer session)",
            E.stats.deaths, E.stats.events)
    else
        s.dot.BackgroundColor3 = THEME.standby
        s.statusLabel.Text = (game.GameId == VOXEL_GUN_GAME_ID) and "Idle"
            or "Idle \xE2\x80\x94 this is not Voxel Gun"
        ctl.recordBtn.Text = "Start Recording"
        setButtonColors(ctl.recordBtn, THEME.accent, THEME.accentHi)
        s.fields.time.Text = "\xE2\x80\x94"
        s.fields.ticks.Text = "\xE2\x80\x94"
        s.fields.distance.Text = "\xE2\x80\x94"
    end
    if rec.replay then
        s.fields.buffer.Text = fmt("%.1fs / %ds", rec.replay:seconds(), rec.cfg.IR_BUFFER_SEC)
    else
        s.fields.buffer.Text = "off"
    end

    local roster = E.roster()
    do
        local parts = {}
        for _, gd in ipairs(RECTAB.GROUPS) do
            local n = roster.counts[gd.key]
            if n and n > 0 then parts[#parts + 1] = fmt("%d %s", n, string.lower(gd.label)) end
        end
        s.fields.tracked.Text = (#parts == 0) and "nothing in the world"
            or table.concat(parts, " \xC2\xB7 ")
    end

    if rec.cfg.IR_ENABLED then
        setButtonColors(ctl.replayBtn, THEME.panel, THEME.panelHi)
        ctl.replayBtn.TextColor3 = THEME.accent
        for _, c in ipairs(ctl.replayBtn:GetChildren()) do
            if c:IsA("UIStroke") then c.Color = THEME.accent; c.Transparency = 0 end
        end
    else
        setButtonColors(ctl.replayBtn, THEME.panel, THEME.panel)
        ctl.replayBtn.TextColor3 = THEME.subtext
        for _, c in ipairs(ctl.replayBtn:GetChildren()) do
            if c:IsA("UIStroke") then c.Color = THEME.border; c.Transparency = 0.4 end
        end
    end
    ctl.refreshIrToggle()

    if self.settingsCtl then
        for key, c in pairs(self.settingsCtl.controls) do
            local d = defByKey(key)
            if d and (d.type == "bool" or d.type == "choice") and type(c) == "table" and c.refresh then
                c.refresh()
            elseif d and d.type == "key" and typeof(c) == "Instance" and c:IsA("TextButton")
                and (not UI.keyBindBtn or UI.keyBindBtn.key ~= key) then
                c.Text = tostring(rec.cfg[key])
            end
        end
    end
    if self.sourcesCtl and self.sourcesCtl.controls then
        for _, c in pairs(self.sourcesCtl.controls) do
            if c.refresh then c.refresh() end
        end
    end

    if self.footerLabel then
        self.footerLabel.Text = fmt("%s toggle window  \xC2\xB7  %s record  \xC2\xB7  %s save replay"
            .. "  \xC2\xB7  Voxel Gun edition",
            rec.cfg.HOTKEY_UI, rec.cfg.HOTKEY_RECORD, rec.cfg.HOTKEY_SAVE_REPLAY)
    end

    self:_refreshHealth(roster)
    self:_refreshSources(roster)
    self:_refreshPlayerFilter()

    -- Assets panel
    if ctl.assetHeadline then
        local pending = 0
        for _, j in ipairs(PRES.jobs) do if not j.done then pending = pending + 1 end end
        local headline, col, pct = "", THEME.text, 0
        if Extract.running then
            pct = Extract.total > 0 and Extract.done / Extract.total or 0
            if Extract.cancel then
                headline = "Stopping\xE2\x80\xA6"
                col = THEME.danger
            elseif Extract.paused then
                headline = fmt("Paused at %d/%d \xE2\x80\x94 %s", Extract.done, Extract.total,
                    tostring(Extract.pauseReason or "waiting"))
                col = THEME.warn
            else
                headline = fmt("Extracting %d/%d  (%s)", Extract.done, Extract.total,
                    tostring(Extract.current or "\xE2\x80\xA6"))
            end
        elseif Extract.lastStopped then
            pct = 0
            headline = fmt("STOPPED \xE2\x80\x94 %s is missing %d of %d assets",
                tostring(Extract.lastStopped.base), Extract.lastStopped.missing,
                Extract.lastStopped.total)
            col = THEME.danger
        elseif Extract.total > 0 then
            pct = 1
            if Extract.failed > 0 then
                headline = fmt("Done: %d of %d failed", Extract.failed, Extract.total)
                col = THEME.danger
            else
                headline = fmt("All %d assets of the last job on disk", Extract.total)
                col = THEME.success
            end
        elseif sess then
            headline = "Recording \xE2\x80\x94 extraction waits for Stop"
            col = THEME.subtext
        else
            headline = "Idle"
            col = THEME.subtext
        end
        RECTAB.setTxt(ctl.assetHeadline, headline)
        RECTAB.setCol(ctl.assetHeadline, col)
        ctl.assetBarFill.Size = UDim2.new(math.clamp(pct, 0, 1), 0, 1, 0)
        ctl.assetBarFill.BackgroundColor3 = (col == THEME.danger) and THEME.danger
            or (col == THEME.success and THEME.success or THEME.accent)
        -- Pause / Resume / Stop buttons
        if ctl.pauseBtn then
            local live = Extract.running and not Extract.cancel
            ctl.pauseBtn.Text = Extract.userPaused and "Resume" or "Pause"
            ctl.pauseBtn.BackgroundColor3 = not live and THEME.panelHi
                or (Extract.userPaused and THEME.accent or THEME.standby)
            ctl.pauseBtn.TextColor3 = live and Color3.new(1, 1, 1) or THEME.subtext
            if ctl.stopArmed() and live then
                ctl.stopBtn.Text = "Confirm: drop the missing assets?"
                ctl.stopBtn.BackgroundColor3 = THEME.dangerHi
            else
                ctl.stopBtn.Text = "Stop (recording loses assets)"
                ctl.stopBtn.BackgroundColor3 = live and THEME.danger or THEME.panelHi
            end
            ctl.stopBtn.TextColor3 = live and Color3.new(1, 1, 1) or THEME.subtext
        end
        RECTAB.setTxt(ctl.assetStats, fmt("%d preserved copies this session  \xC2\xB7  %d referenced "
            .. "by the engine  \xC2\xB7  %d cached  \xC2\xB7  %d jobs pending",
            #PRES.order, E.running and #E.assetOrder or 0, Extract.skipped or 0, pending))
    end
end

function UI:_startStatusLoop()
    if self.statusLoopRunning then return end
    self.statusLoopRunning = true
    task.spawn(function()
        while self.gui and self.gui.Parent do
            if self.visible then
                -- [2.5.2/RECTAB] THE REPAINT MEASURES ITSELF. This loop is
                -- a task.spawn on the same scheduler as the capture path,
                -- so its cost is frame time whether or not it runs inside
                -- the heartbeat -- and an unmeasured cost on a screen that
                -- exists to display an unmeasured cost is not acceptable.
                local t0 = os.clock()
                self:_refreshStatus()
                local ms = (os.clock() - t0) * 1000
                self._panelMs  = ms
                self._panelN   = (self._panelN or 0) + 1
                self._panelSum = (self._panelSum or 0) + ms
                if ms > (self._panelMax or 0) then self._panelMax = ms end
            end
            task.wait(0.2)
        end
        self.statusLoopRunning = false
    end)
end

rec.onStateChange = function() if UI.gui then UI:_refreshStatus() end end


----------------------------------------------------------------
-- Hotkeys + boot
----------------------------------------------------------------
buildUI()
rec:_syncEngine()    -- Instant Replay may be on from the saved settings
Indicator:refresh()
X.runJobs()          -- resume extraction a previous instance left unfinished

-- The live 3D view runs on Heartbeat, behind its setting; with the setting
-- off this is two table reads and a branch.
rec.conns.heartbeat = RunService.Heartbeat:Connect(function()
    local dv = rec.debugView
    if rec.cfg.DEBUG_VIEW and dv then
        pcall(dv.tick, dv, rec.cfg, os.clock(), E.running)
    elseif dv and dv.shown then
        pcall(dv.hide, dv)
    end
end)

rec.conns.input = UserInputService.InputBegan:Connect(function(input, processed)
    if UI.keyBindBtn and input.UserInputType == Enum.UserInputType.Keyboard then
        local k = UI.keyBindBtn
        local newName = input.KeyCode.Name
        rec:SetSetting(k.key, newName)
        k.btn.Text = newName
        UI.keyBindBtn = nil
        return
    end
    if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
    if UserInputService:GetFocusedTextBox() then return end
    -- `processed` is ignored on purpose (Roblox marks F7 processed for its own
    -- stats overlay), same as the generic recorder.
    local kc = input.KeyCode
    if kc == keyFromName(rec.cfg.HOTKEY_RECORD) then rec:Toggle()
    elseif kc == keyFromName(rec.cfg.HOTKEY_UI) then UI:toggle()
    elseif kc == keyFromName(rec.cfg.HOTKEY_SAVE_REPLAY) then rec:SaveReplay() end
end)

function rec:OpenUI()   UI:setVisible(true)  end
function rec:CloseUI()  UI:setVisible(false) end
function rec:ToggleUI() UI:toggle()          end

function rec:_destroy()
    if self.session then pcall(function() self:Stop() end) end
    if E.running then pcall(E.stop) end
    Hooks.restore()
    for _, c in pairs(self.conns) do pcall(function() c:Disconnect() end) end
    self.conns = {}
    if self.debugView then pcall(self.debugView.destroy, self.debugView) end
    if UI.gui then pcall(function() UI.gui:Destroy() end); UI.gui = nil end
    if Indicator then Indicator:destroy() end
    -- Extraction is NOT cancelled: it is session-level work on preserved
    -- copies and a reload resumes it. rec:CancelExtraction() stops it.
    if _G.ROCORDER_VG == self then _G.ROCORDER_VG = nil end
    if _G.ROCORDER == self then _G.ROCORDER = nil end
end
rec.Destroy = rec._destroy

notify("ROCORDER", fmt("Voxel Gun edition v%s loaded. %s = UI, %s = record.", ROCORDER_VERSION,
    rec.cfg.HOTKEY_UI, rec.cfg.HOTKEY_RECORD), 5)
print(fmt("[ROCORDER] Voxel Gun edition v%s ready. UI=%s record=%s saveReplay=%s",
    ROCORDER_VERSION, rec.cfg.HOTKEY_UI, rec.cfg.HOTKEY_RECORD, rec.cfg.HOTKEY_SAVE_REPLAY))
return rec
