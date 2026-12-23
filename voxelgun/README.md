# ROCORDER — Voxel Gun edition

The full ROCORDER (Record / Sources / Settings / Files tabs, Instant Replay,
indicator, hotkeys, live 3D labels, asset cache management) with its capture
engine replaced by one built for the game **Voxel Gun**. It lives on the
`voxelgun` branch and is an explicit exception to ROCORDER's game-agnostic rule.
The generic recorder (`rocorder.lua`) is unchanged and still works
everywhere else. The window, setting rows, Files tab, player filter and
indicator are carried over from `rocorder.lua`, so the two editions look and
behave alike. Evidence for every Voxel Gun–specific decision is in
[`../VOXELGUN_NOTES.md`](../VOXELGUN_NOTES.md).

## Install

From the [latest release](https://github.com/ArtemChig/Rocorder/releases/latest):

1. `rocorder_voxelgun.lua` is the recorder. Run it in your executor while in Voxel Gun.
2. `rocorder_importer-<version>.zip` is the Blender add-on. Don't unzip it. In Blender 4.2 or
   newer: *Edit → Preferences → Add-ons → Install from Disk*, pick the zip, enable
   **ROCORDER Replay Importer**.

If you record on one PC and import on another, copy the whole `ROCORDER` workspace folder, or
at least `recordings/<your recording>` and `assets` in the same layout. The meshes and
textures are in `assets`.

## Use

1. Join Voxel Gun with the executor attached and run
   `rocorder_voxelgun.lua` (or the branch's `xeno_loader.lua`, which always
   fetches the newest development version).
2. **Right Shift** opens the window. **F8** starts and stops a recording.
   **F7** saves an Instant Replay clip. All three can be rebound under
   Settings → Hotkeys.
3. After Stop, the Record tab's Assets panel shows extraction progress.
   Extraction never runs during a recording; it pauses if you record again
   and resumes after a reload. **Pause / Resume** hold it on demand.
   **Stop** (click twice) drops the current job. Use it to scrap a recording
   and record another. That recording is then marked **MISSING ASSETS** in
   the Files tab, whose **Extract N missing** button can finish it later.
4. In Blender: *File → Import → ROCORDER Voxel Gun (.vgrec)*.

Loading this edition tears down a loaded generic ROCORDER (and the reverse),
because both bind the same hotkeys. Settings are stored in
`ROCORDER/settings_voxelgun.json`, never in the generic `settings.json`.
`_G.ROCORDER_VG` also exposes `:Status()`, `:ExtractFolder(folder)`,
`:PauseExtraction()`, `:ResumeExtraction()` and `:StopExtraction()` for
scripting.

## Tabs

| Tab | Voxel Gun specifics |
| --- | --- |
| Record | Status (frames, rate, deaths/events), Start/Stop, Save Instant Replay and its toggle. **Capture health**: achieved vs requested rate, measured sampler cost against the frame budget, game-hook state (culling override, death hooks), bodies drawn vs players in server, writer state, the panel's own cost. **Sources**: one row per player / bot / your body / viewmodel rig with parts in the world, held gun rig, distance and state, plus summary lines for death kits, effects, map and camera. **Players**: tap to cycle record / only-them / exclude. **Assets**: preserved copies, extraction progress, pending jobs. |
| Sources | Players, Bots, Your third-person body, First-person viewmodel, **Both first and third person**, Death animations, Effects, Map, Camera, Game events. A change re-applies at once: parts that are no longer wanted leave the file with an explicit `-`. |
| Settings | Capture (tick rate, record off-screen players, debug log, keyframe / flush / health intervals), Assets (preserve copies, extract, extract while buffering, budget), Instant Replay, Indicator, Hotkeys, Debug (live 3D labels). |
| Files | Every `.vgrec` session and clip, with duration, achieved rate, game and size. Copy the folder path, clear the assets only that recording uses, or delete it. Clear the shared asset cache. |

## What is recorded

| Thing | Source | How |
| --- | --- | --- |
| Every player and bot body, wear, third-person gun (with its arms) | `workspace.RemotePlayers/<name>` | parts enter and leave through `DescendantAdded`/`DescendantRemoving`. A pooled body handed to another player is a new life, detected by its `UserId` attribute signal. |
| Your first-person viewmodel | rigs the game parents to `workspace.CurrentCamera` | same mechanism; world-space, so it follows the recorded camera |
| Death animations | pooled death kits in `RemotePlayers.Fx` | recorded like any part. A `K` record names the victim, taken from the game's own `RealFx:died(userId)` call |
| Effects (bullet holes, hit marks, muzzle flashes, rockets, pickups, explosions) | `RemotePlayers.Fx` | per-part, pooled instances reuse their id |
| Map | `workspace.Map` (not `Collision`) | static. Never polled; a property signal marks a moved part dirty |
| Camera | `CurrentCamera` | CFrame + FieldOfView |
| Shots, hits, reloads, kills, projectiles, pickups, local death/spawn | server→client remotes in `ReplicatedStorage.Net` | passive `OnClientEvent` listeners → `X` records |

While recording, the game's body culling and distance LOD are switched off so
players behind the camera are posed (and therefore recorded) every frame.
The original functions are restored on Stop.

## Preserved copies

The first time a part shows a mesh, texture, SurfaceAppearance map or decal
that has not been seen before, the part (or its decal) is cloned into
`gethui()/ROCORDER_VG_Preserved`. Game scripts cannot see or destroy that
folder, so the asset stays loaded until extraction. Copies are session-wide
and are not duplicated across recordings.

## Output

```
workspace/ROCORDER/recordings/<date>__<game>__session/   (or __clip for Instant Replay)
    <base>.vgrec        the recording (ROCORDER-VG/1, below)
    <base>.meta.json    ROCORDER-VG-META/1: complete:false at Start, rewritten every
                        health interval and at Stop; carries assetIds for the Files tab
    <base>.assets.json  per-asset extraction result (ok / cached / failed + reason)
    <base>.pbjson       PARTBRIDGE/1 particle capture (sessions, Sources > Particles):
                        emitter property snapshots, Emit/Clear calls, on/off, transforms
    <base>.debug.log    when Write Debug Log is on
workspace/ROCORDER/assets/
    <id>.geom.json      ROCORDER-GEOM/2 mesh (shared with the generic recorder)
    <id>.rgba           ROCORDER-RGBA8 image
```

## `ROCORDER-VG/1` grammar

UTF-8 text, one record per line. The first character is the tag. Except for
`F`, every record is `<tag> <json>`. Units are studs in Roblox world space
(Y up). Quaternions are `x,y,z,w` with `w ≥ 0`. `t` is seconds since Start.

| Tag | Meaning |
| --- | --- |
| `H` | header: `format`, `recorder`, `source` (`session` / `instant-replay`), ids, `localUserId`, `requestedHz`, `keyframeEvery`, **`t0`** (the stream time this file starts at — subtract it), `studsPerMetre`, `viewmodelScale`, `sources` (the toggles in force), `assetsFolder` (relative to the file) |
| `N` | recorder note: `hooks` status, `map` attached, and a `health` note every health interval (achieved rate, sampler cost, active parts, writer state) |
| `E` | entity: `id`, `k` (`body`, `aux`, `viewmodel`, `death`, `fx`, `map`), `name`, `uid` (body/viewmodel), `cls` for bodies (`player` / `bot` / `self`), `owner` (fx named `…_<userId>`), `t` |
| `L` | look: `id`, `cls`, `mesh`, `tex`, `ms` (MeshSize), `ds`, `col`, `mat`, `shape`, `sa{ColorMap,…,alpha}`, `decals[{kind,tex,face,tr,col}]`, `special{…}` |
| `P` | part life: `id` (pid), `e` (entity), `l` (look), `rig` (path from the entity root, e.g. `player`, `Wear/hat_X`, `weapon368`), `n` (name), `o` (ordinal among same-named parts of that rig) |
| `e:x,y,z,qx,qy,qz,qw,fov` | (frame token) the first-person eye camera — equal to `c:` in first person |
| `V` | MaterialVariant definition, once per name: `name`, `base`, `maps{ColorMap,NormalMap,MetalnessMap,RoughnessMap}`, `studsPerTile`, `pattern` |
| `F` / `F!` | one sample: `F <t> <token>…`. `F!` is a keyframe: every dynamic part in the world is restated as `+<pid> <pid>:<full pose>`, so a reader (or a clip) can start there with no earlier state. The first frame after a file opens also restates the static map parts. |
| `R` | rig hierarchy, once per rig name (`player`, `weapon<N>`, `dead_angel`, `dead_explosion`), taken from the game's rig table: `rig`, `parent` (piece name → parent piece name; a piece without one is a root), `pieces`. Wear models have no rig entry. |
| `K` | death: `t`, `victim`, `name`, `weapon`, `kind` (`angel`/`dummy`), `slot`, `rig`, `pids` (the kit's parts), `pos`, `yaw` |
| `X` | game event: `t`, `ev` (remote name), `a` (sanitised args) |
| `M` | end: `t`, `frames`, `achievedHz`, `stats`, `assets` |

Frame tokens, applied in order:

| Token | Meaning |
| --- | --- |
| `+<pid>` / `-<pid>` | the part entered / left the world (pooled parts come and go; a part that is gone is never held) |
| `=<pid>,<lid>` | the part's look changed (skin / weapon skin finished loading) |
| `c:x,y,z,qx,qy,qz,qw,fov` | camera |
| `<pid>:x,y,z,qx,qy,qz,qw[|sx,sy,sz][~tr]` | part pose, then Size and Transparency only when they changed |

Frames carry only what changed since the last sample. A part with no token is
unchanged **and still present**; absence from the world is always an explicit
`-<pid>`. `F` lines are written for every sample, even empty ones, so a reader
knows every sample time. That lets the importer place a hold key on the
previous sample before a change and reproduce the motion exactly with linear
interpolation.

Times in a file are engine seconds; `t0` in the header is where the file
starts. A clip begins at a keyframe and restates the static map parts on a line
just before it.

`achievedHz` is in the meta sidecar and in the `M` record. `requestedHz` (default
30) is a ceiling. At most one sample is taken per rendered frame.

## Blender import

* **Rigs.** Every player, bot, your viewmodel and every death kit is an
  **armature** with one bone per piece.
  * Bones are parented from the `R` records: Head under Spine1, each Calf under
    its Thigh, the gun under the right arm, gun parts under `Bone_Root`, and
    death-kit pieces under `PLAYER_Body`. Wear pieces are root bones.
  * Each piece's mesh is rigidly skinned to its bone (one vertex group at
    weight 1.0, one Armature modifier) and the animation lives on the pose
    bones.
  * Rest pose: each piece's first recorded pose.
  * Verified to the recorder's 3-decimal precision (worst 0.00056 studs over
    3,568 sampled vertices, including death kits with animated Size).
* **Shared mesh data.** One mesh datablock per (mesh asset id, bone name), so
  the same gun on ten characters and the same gun in first person all link
  one datablock.
  * The mesh is normalised by `MeshSize` around its **own origin**. Roblox does
    not recentre a MeshPart's mesh (measured), and Voxel Gun's meshes are
    pivoted at their bone.
  * Part `Size` becomes the object's rest scale, plus bone scale when the game
    animates it.
* **One object per piece for the whole session.** Respawns, pooled bodies and
  weapon swaps reuse it and key `hide_viewport` / `hide_render`.
* **Effects and the map** stay plain objects with object transforms; pooled
  effects reuse one object per pooled instance.
* **Materials** are built by MaterialBridge
  (`MATBRIDGE/1`). That covers Neon, Glass and metal presets, SurfaceAppearance
  PBR with its alpha modes and emissive, world-tiled MaterialVariants,
  reflectance, decals, and sRGB→linear colour.
  * The release zip includes the bridge. When running from a checkout it is found
    as an importable module, via `$ROCORDER_MATBRIDGE`, via the operator's
    *MaterialBridge folder* option, or in a sibling `RO3D` checkout. Without it the
    importer uses its own simpler materials.
  * Materials are shared per appearance. Per-object transparency is keyed on
    the object colour's alpha and read by an Object Info node; decals ignore
    it, as in Roblox.
* **Both views.** With *Both first and third person* on, your first-person
  rig (`Viewmodel`) and your third-person body (`Players/<you>`) are both
  animated for the whole recording.
  * `VG_Camera` is the camera the game showed; `VG_EyeCamera` is the
    first-person eye.
  * "VIEW first/third person" markers show where you pressed O.
  * For a third-person shot, hide `Viewmodel`. For a first-person shot, hide
    your own body collection and use `VG_EyeCamera`. Otherwise the camera is
    inside your own head and the render comes out black.
* **Collections:** `Players/<name> [uid]`, `Bots/<name> [uid]`, `Viewmodel`,
  `Deaths`, `Effects`, `Map/<folder>`, plus `VG_Camera` (vertical FOV, keyed
  lens).
* **Timeline markers:** `DEATH <victim> (<weapon>)` and
  `KILL <killer> > <victim>`. Every event is also written to the
  `VG_events_<name>` text block.
* An import log is written next to the `.vgrec`.

### Textures

Textures are the copies the recorder extracted, at most 1024 px (the limit for anything a
script can read). Nothing is read from the Roblox client's cache.

*Texture filtering*: *Auto* does what Roblox does (bilinear, plus nearest-neighbour where the
game set `ResampleMode = Pixelated`). *Smooth* and *Pixelated* force one filter everywhere.

### Particles (2.11.0)

Roblox gives scripts no access to particles, so the recorder records the
**emitters**: every `Emit`/`Clear` call, each on/off switch, a property snapshot
whenever one matters, and the emitter's transform. These go in `<base>.pbjson`.

The importer hands that file to
ParticleBridge (included in the release zip), which re-simulates every
particle with the engine behaviour measured on a live client: drag and
acceleration within 0.07 studs of the real engine, plus exact Rate timing,
squash and spread. The result is live Geometry Nodes particles in
`<recording> Particles`: one points object per emitter, evaluated at every
frame, with no cache.

* Particle textures go through the normal post-recording extraction.
* Turn this off with *Sources → Particles* in game, or the *Particles* import
  option in Blender.
* The capture costs about 2 % of a core while recording (a namecall hook).
* Instant Replay clips don't carry particles yet.

## Known limits

* Skinned weapon pieces (9 of 342 rigs, one piece each) are recorded rigidly.
* Beams are not reproduced.
* Arena monsters were not present in the inspected mode and are not
  specially handled.
