# Changelog

All notable changes to ROCORDER are recorded here. Versions follow the scheme
documented in [`CLAUDE.md`](./CLAUDE.md): patch for routine fixes and small
features, minor for visible new features or format additions, major reserved
for breaking changes that need re-recording or reinstalling.

The current version is the same string across `rocorder.lua`
(`ROCORDER_VERSION`), `xeno_loader.lua` (`ROCORDER_LOADER_VERSION`), and the
Blender add-on's `bl_info["version"]` / `ROCORDER_VERSION`.

## 2.13.0 — 2026-12-23 (branch `voxelgun`, stable release)

- **The Blender importer no longer reads your Roblox client cache.** The *Original-resolution
  textures* option from 2.12.0 is gone, and with it the indexing step on the first import. An
  import now needs only the recording folder and the `assets` folder the recorder fills.
  Textures are the extracted copies, at most 1024 px, so pixel art that the game draws from a
  larger original looks softer than it did in 2.12.0.
- **The add-on is now one zip that installs as it is.** MaterialBridge and ParticleBridge are
  inside it, so materials and particles work on any PC. Built by `tools/build_release.py`.
- Fixed: *Texture filtering* had no effect; every choice gave the same result.
- Kept from 2.12.0: the *Texture filtering* option and the recorder's `ResampleMode` capture.

## 2.12.0-alpha — 2026-12-17 (branch `voxelgun` only)

- **Pixel-art textures blurry in Blender, crisp in game: fixed at the source.**
  - *Cause (measured):* everything a script can read is capped at 1024 px: EditableImage
    (documented maximum), UI images, and the PNG the asset endpoint serves. The 3D renderer
    instead uses the original upload, which Roblox's CDN serves as KTX2 up to 4096 px and
    records as `RobloxOriginalWidth`. Pixel art uploaded ×4 renders crisp in game under
    plain bilinear filtering; our 1024 copy, magnified 4× more, came out soft.
  - *Fix:* the importer takes the original-resolution texture from your local Roblox client
    cache (indexed once, incremental afterwards). It uses an original only when two checks
    pass:
    - the extracted copy is exactly the size Roblox's 1024 cap would give that original;
    - the original, downscaled, matches the extracted copy texel by texel.
  - *Option:* *Original-resolution textures* (on by default).
- New import option **Texture filtering: Auto / Smooth / Pixelated**.
  - *Auto* matches Roblox: bilinear, and nearest-neighbour only where the game set the new
    `ResampleMode = Pixelated` on a SurfaceAppearance, Decal or Texture.
  - The recorder now captures `ResampleMode` (`rm` in looks) when it isn't Default.

## 2.11.1-alpha — 2026-12-16 (branch `voxelgun` only)

- **Fixed: guns vanished on the first shot, and players appeared as their collision
  boxes, while recording with 2.11.0.**
  - *Cause:* the particle capture's `__namecall` hook made engine calls of its own
    (`GetFullName`, `IsA`, `CFrame:GetComponents`) before passing the game's
    `Emit` call on. That overwrote the method name the engine was about to dispatch.
  - *Effect:* every game `Emit` ran as the wrong method and threw inside the game's
    weapon and spawn code. Reproduced live: `Emit(3)` became `GetComponents(3)`.
  - *Fix:* the hook now forwards the game's call first and untouched, then records
    it inside a pcall that can never reach the game.
  - Bodies that spawned broken under 2.11.0 stay that way until they respawn.

## 2.11.0-alpha — 2026-12-16 (branch `voxelgun` only)

- **Particles.** Session recordings now capture every ParticleEmitter (*Sources → Particles*,
  on by default) into `<recording>.pbjson`. The Blender importer re-simulates them as live
  Geometry Nodes particles through the new ParticleBridge (`RO3D/ParticleBridge`), on the
  recording's own clock. New import options: *Particles* and *ParticleBridge folder*.
- The particle behaviour Roblox doesn't document was measured on a live client, not guessed:
  - drag also damps acceleration;
  - squash is area-preserving;
  - the spread rotation order and its distribution;
  - Rate timing is sub-frame exact.
  - Re-simulated particles land within 0.07 studs of the real engine's.
  - Details: `ParticleBridge/docs/RESEARCH.md`.
- Particle textures join the normal post-recording asset extraction. The meta file gains a
  `particles` summary.

## 2.10.1-alpha — 2026-12-16 (branch `voxelgun` only)

- **Map textures went missing after importing a fresh recording.**
  - *Cause 1:* the import ran while asset extraction was still running, so most
    map textures were not on disk yet.
  - *Cause 2:* a later import reused those texture-less materials, because
    MaterialBridge 0.1.0 reused any material whose descriptor matched, whether
    or not its textures had resolved. MEASURED: 19 of 23 map materials.
  - *Fix:* MaterialBridge 0.1.1 rebuilds an incomplete material in place. The
    importer now reports missing textures and incomplete extraction, both in its
    log and as a Blender warning, instead of finishing silently.

## 2.10.0-alpha — 2026-12-16 (branch `voxelgun` only)

- **Bullet holes were invisible in Blender.**
  - *Cause:* the decal shader multiplied the texture alpha by the object's
    alpha. That object alpha is keyed from the part's Transparency, and a
    bullet hole is a decal on a part at Transparency 1. In Roblox a decal
    ignores its part's Transparency, so the multiply hid every bullet hole.
  - *Fix:* decal alpha is texture alpha × (1 − Decal.Transparency) only.
- **Bones stuck out of the body.**
  - *Cause:* 2.9.0 pointed each bone along its part's most upward axis. That
    was correct for the skinning maths but ignored the limb's direction.
  - *Fix:* a bone now points at its child pieces (thigh → calf, arm → gun);
    a piece with no children points from its pivot into its own mesh.
    - Measured on a live recording: all 115 bones with children point
      exactly at them (0°). In 2.9.0 the median was 9°, max 85°.
    - Pieces whose Size the game animates (death kits) keep the exact
      signed-axis rule.
    - Vertex accuracy is unchanged: ≤ 0.001 studs over 3,532 checks.
- **New source, "Both first and third person" (default on).** Your
  first-person hands + gun and your full third-person body + gun are now
  recorded together, whichever view you play in (O switches). The game
  normally builds only one of them. While capturing, the other is kept posed
  by the game's own code, and hidden on your screen only.
  - Also recorded: the first-person **eye camera** (`e:` token), imported as
    `VG_EyeCamera` next to `VG_Camera`.
  - Every view switch is logged as a `ViewMode` event and becomes a
    "VIEW first/third person" timeline marker.
  - Live test: your own body was recorded while you were in first person, and
    the hooks restored cleanly. The gun parts are still unverified, because the
    test client held no weapon.
- **MaterialBridge integration.** The importer now builds every material with
  MaterialBridge (`MATBRIDGE/1`):
  - Roblox colours converted sRGB→linear;
  - Neon, Glass and metal presets;
  - SurfaceAppearance PBR with its alpha modes and emissive;
  - MaterialVariants (tiled in world space);
  - reflectance and decals.

  Per-object animated transparency still works, through an Object Info alpha.
  - The recorder now captures what the bridge needs: Reflectance,
    CastShadow, MaterialVariant (with a `V` definition record and its maps
    queued for extraction), SurfaceAppearance Color, and emissive
    strength/tint/mask (only when a mask exists).
  - If the bridge cannot be found, the importer logs it and falls back to its
    own materials.
  - Measured: 619 / 619 objects built by the bridge, 0 fallbacks.

## 2.9.0-alpha — 2026-12-16 (branch `voxelgun` only)

Two defects from the first full test, and their causes.

- **Pieces were offset from where the game draws them.**
  - *Cause:* the importer recentred every mesh on its bounding box. That is
    the assumption that holds for avatar meshes, but it does not hold here.
    MEASURED by raycasting live parts: Roblox renders a MeshPart's mesh in the
    mesh's own coordinates, scaled by `Size / MeshSize`. For example,
    `Bip001 Spine1` spans local x −2.136 … +0.205, its authored bounds × 3,
    not the ±1.171 a recentred mesh would. Voxel Gun's meshes keep their
    Unity bone pivot as the origin, and the game puts each part's CFrame on
    that pivot, so recentring moved every piece by its own bounding-box offset
    (half a head, most of a torso).
  - *Fix:* meshes are normalised by `MeshSize` only. Verified: 1,008 sampled
    vertices from the first test recording land within 0.0005 studs of
    `CFrame * (Size * vertex / MeshSize)`; the residual is the recorder's
    3-decimal precision.
- **No skeletal rigs: every piece was its own animated object.**
  - *Cause:* a design choice in 2.6.0. The game has no Motor6Ds, so the
    importer keyed object transforms instead of building armatures. That also
    broke `CLAUDE.md`'s rigid-skinning rule.
  - *Fix:* every player, bot, your viewmodel and every death kit now imports
    as an **armature**:
    - one bone per piece, keyed in local space;
    - each piece's mesh rigidly skinned to its bone (one vertex group at
      weight 1.0, one Armature modifier);
    - mesh data still shared across characters, the third-person gun and the
      viewmodel.
- **Bone hierarchy from the game itself.** The recorder now writes an `R`
  record per rig, taken from the game's rig table (pieces → nodes → node
  parents). The importer parents bones from it:
  - Head under Spine1, each Calf under its Thigh;
  - gun under the right arm, gun parts under `Bone_Root`;
  - death-kit pieces under `PLAYER_Body`.

  Wear has no rig entry in the game, so its pieces are root bones.
  Recordings made before 2.9.0 import with root bones only.
- **Bones point along their part's most-upward axis.** MEASURED: a bone
  aligned to its part's own axes came back 0.50 off when it pointed along −Y,
  because Blender rebuilds bone matrices from head/tail/roll and that is
  unstable there. The choice of axis is a pure relabelling, so the result stays
  exact; death kits with animated Size verify to 0.00056 studs over 2,560
  checks.

## 2.8.0-alpha — 2026-12-16 (branch `voxelgun` only)

- **Pause, Resume and Stop for asset extraction**, in the Record tab's Assets
  panel. Pause holds extraction at the current asset until you press Resume.
  It survives a script reload, and is shown separately from the automatic
  pauses (recording running, Instant Replay buffering, *Extract assets* off).
- **Stop drops the current job.** That is useful when you want to throw this
  recording away and record another. It takes a second click within 3 s to
  confirm, because the recording then lacks assets it needs:
  - its meta is marked `assetsIncomplete` with the missing count;
  - its `.assets.json` lists the dropped assets as `stopped`;
  - the Files tab shows it as **MISSING ASSETS** with an **Extract N missing**
    button that finishes the job later.

  Other queued jobs continue after a Stop.
- A recording whose extraction had failures is also marked MISSING ASSETS.
  The mark clears when a later extraction completes.
- Script API: `_G.ROCORDER_VG:PauseExtraction()`, `:ResumeExtraction()`,
  `:StopExtraction()`. `:CancelExtraction()` is now an alias of Stop.

## 2.7.0-alpha — 2026-12-16 (branch `voxelgun` only)

- **The Voxel Gun recorder is now a complete ROCORDER.** It has the same
  window as the generic recorder: Record, Sources, Settings and Files tabs,
  Instant Replay, the corner indicator, rebindable hotkeys (Right Shift / F8 /
  F7), live 3D labels and asset cache management. The window and widgets are
  carried over from `rocorder.lua`; only the capture engine and the
  Voxel Gun–specific panels differ.
- **Record tab panels for this game:**
  - Capture health: achieved vs requested rate, measured sampler cost against
    the frame budget, whether the culling override and death hooks are in
    place, bodies drawn vs players in the server, and writer state.
  - A live source list: players, bots, your body, viewmodel rigs, death kits,
    effects, map and camera.
  - An assets panel showing preserved copies, extraction progress, and when
    extraction is paused.
- **Sources tab:** Players, Bots, Your third-person body, First-person
  viewmodel, Death animations, Effects, Map, Camera and Game events can each
  be switched on or off. A change applies immediately; parts that are no
  longer wanted leave the file with an explicit `-`. The per-player record /
  only-them / exclude filter works the same way.
- **Settings:** record off-screen players (the culling override), keyframe /
  flush / health intervals, preserve copies, extract assets, extract while
  Instant Replay buffers, extraction budget and the 3D label options. Stored
  in `ROCORDER/settings_voxelgun.json`, separate from the generic recorder.
- **Instant Replay** for Voxel Gun. Clips start on a keyframe and restate the
  static map. Their assets are queued for extraction like a recording's.
- **Files tab** lists `.vgrec` sessions and clips, with the same delete,
  clear-unique-assets and copy-path actions as the generic recorder.
- **Format (additive, still `ROCORDER-VG/1`):**
  - New header fields: `t0`, `source`, `sources`.
  - Keyframes restate every present part with `+`.
  - New entity kind `death`, and a `cls` field (`player` / `bot` / `self`) on
    body entities.
  - `health` notes.
  - Sidecars are now `<base>.meta.json`, `<base>.assets.json` and
    `<base>.debug.log`; 2.6.0's `meta.json` / `assets.json` are still read.
- **Blender:** clips import from their `t0`, bots go to a `Bots` collection,
  and `death` entities go to `Deaths`.
- Loading this edition tears down a loaded generic ROCORDER (and the
  reverse), because they share hotkeys.
- **Not yet run live:** compile-checked in the executor, and its stream
  tested through the Blender importer. The engine underneath is the one
  measured live in 2.6.0.

## 2.6.0-alpha — 2026-12-16 (branch `voxelgun` only)

A recorder built for one game, **Voxel Gun**, as an explicit exception to the
game-agnostic rule. The generic recorder is unchanged apart from its version
string. Findings: `VOXELGUN_NOTES.md`. Usage and format: `voxelgun/README.md`.

- **New `voxelgun/rocorder_voxelgun.lua`.** Voxel Gun has no Roblox characters
  (no Humanoid, Motor6D or AnimationTrack). Every rig is anchored MeshParts
  posed by the game's own Lua animator, so this records per-part world
  CFrame, Size and Transparency in a new **`ROCORDER-VG/1`** stream
  (`.vgrec`).
- **Every player is recorded, not just the ones on screen.** While recording,
  the game's body culling and distance LOD are switched off, then restored on
  Stop.
- **Your first-person viewmodel** (rigs under `CurrentCamera`) and **every
  third-person gun** are recorded.
- **Death animations.** The game has no ragdolls; it plays pooled "death kits"
  (angel statue / exploding dummy). They are recorded, and each one gets a
  `K` record naming the exact victim, taken from the game's own
  `died(userId)` call. Measured: 16 of 16 deaths attributed in a 30 s bot
  match.
- **Event-driven.** Parts enter and leave through container signals, a pooled
  body changing owner is caught by its `UserId` signal, skins through
  `TextureID` signals, and the map through property signals. Only active
  parts' transforms are polled, once per rendered frame, after the game posed
  them. Shots, hits, reloads, kills, projectiles and pickups come from the
  server→client remotes. Measured cost: **0.64 ms per sample** on average
  (max 2.4 ms) with about 140 active parts.
- **Preserved copies.** The first time a mesh, texture, SurfaceAppearance map
  or decal is seen, it is cloned into a `gethui()` folder the game cannot
  touch.
- **Asset extraction runs only after Stop**, from those copies, one asset per
  frame, into the shared `ROCORDER/assets` cache. It pauses while a new
  recording runs and survives a script reload. Measured: 300 of 300 assets
  extracted from the first test recording. `_G.ROCORDER_VG:ExtractFolder(f)`
  re-queues an older recording.
- **Blender: File → Import → ROCORDER Voxel Gun (.vgrec).** One mesh
  datablock per asset id, shared by every object that shows it: the same gun
  in third person, at 0.25× in first person, and every pooled copy. One object
  per player piece for the whole session; respawns and weapon swaps key its
  visibility instead of adding objects. Also imports death kits, effects, the
  map, the camera, and kill/death timeline markers. Measured: a 20 s, 9-player
  recording imports as 455 objects / 255 meshes in 3.1 s, all real geometry.
- **Loader on this branch** runs the Voxel Gun recorder (branch `voxelgun`)
  and prefers a local `ROCORDER/dev/rocorder_voxelgun.lua` if present.
- **Versions resynced.** The Blender add-on was still at 2.1.5 while the
  recorder was at 2.5.2; all three files are now 2.6.0-alpha.

## 2.1.5-alpha — 2026-08-18 (Blender add-on only)

- **An asset saved as a gzip stream is now decompressed instead of being
  reported as a saved error page.** The recorder writes the HTTP body
  verbatim, so an asset served with `Content-Encoding: gzip` lands on disk as
  a gzip stream under a `.png` / `.mesh` name. Blender answers *unknown
  file-format* for the images — and `bpy.data.images.load` does **not** raise,
  it returns a 0×0 image, so the material quietly went flat colour. Meshes
  were worse: the `data[:8] == "version "` test fails on a gzip stream, so a
  perfectly good mesh was classified `saved_error_page` — *"the recorder saved
  a 401 body as an asset"* — and reported as a credential problem.
  `AssetFetcher._ungzip` now normalises at `_download`, the single point both
  meshes and images are read through; it returns the original path on any
  failure and only diverts when the first two bytes are exactly `1f 8b`.
  MEASURED on one 60-character Rivals recording: **73 assets were gzip**, mesh
  fallbacks **117 → 82**, `saved_error_page` **38 → 0**, vertices **383,538 →
  516,652**, images **64 → 92**. The 78 `auth_401` did not move — those are a
  genuine credential constraint.
- **New counters `gzip_unwrapped` / `gzip_bad`**, printed on the `assets:`
  summary line, with a separate loud line when a gzip asset will not
  decompress. A recovery nobody counts is the same defect as a substitution
  nobody counts.
- Reason-code documentation in the README goes from 5 codes to the **13** the
  importer can actually emit, grouped by where the failure happened.

> **Gap, stated rather than back-filled:** versions **2.1.0 through
> 2.1.4-alpha** were shipped without an entry here. Their record is the marker
> index in `blender_addon/rocorder_importer.py`'s header (`[2.1.0/WINDOW]` …
> `[2.1.5/GZIPASSET]`, every symbol greppable and checked by
> `evidence/replay/tools/verify_marker_index.py`) and the RO3D bundle's
> `evidence/replay/WORKLOG.md`. This entry does not invent them.

## 2.0.1-alpha — 2026-08-15

- **Instant Replay clips were unreadable whenever a tracked entity gained a
  part inside the ring-buffer window** — the common case, since the mid-life
  append scan runs about once a second. `Replay:save` declared each revision's
  slots once, from `rv.parts`, which is a live reference to `entry.rig.parts`
  and therefore carried the width at SAVE time, while the buffered rows had
  been rendered at PUSH time with an empty presence bitmap meaning "all
  declared slots present". The clip was refused at its first frame by the
  reference decoder, by the RO3D hub, and by `validate_live.py`. Slots are now
  declared lazily, at the width each frame actually used, immediately before
  the frame that references them.
- IR clip frames are now marked `!`. Every clip row is written in full (no
  `unchanged` elision), so every clip frame is a keyframe and must say so —
  without it a clip carried zero keyframes, which defeats seek-to-keyframe
  window building and is a hard failure in the validator.
- IR clips now carry an `#M` end record. Its absence is the format's
  "this recording was interrupted" signal, so every clip previously contradicted
  its own `.meta.json`, which said `complete: true`.

## 2.0.0-alpha — 2026-08-14 — **BREAKING: `ROCORDER/4`**

Full write-up, with every measurement and the exact live-validation steps:
`RO3D/RO3D Bundle/evidence/replay/RECORDER_V2.md`.

**This bump is major because a `ROCORDER/3` reader must refuse the new files,
and does.** CLAUDE.md says to pause and confirm before a major; the user was
away with standing instructions to make the call, write down the reasoning and
the rejected alternative, and continue. The alternative — keeping `/3` and
adding identity in a side channel — was **rejected on a measurement**: the
distance-based order-preserving DP repair over a `/3` file moved the pop rate
7.4597% → 7.4685%, i.e. it does not work, because the transient parts sit
*inside* the character. Identity has to be emitted at capture, and emitting it
changes the grammar.

All three version strings are in sync per CLAUDE.md: `rocorder.lua`,
`xeno_loader.lua` and the add-on's `bl_info` / `ROCORDER_VERSION` all read
`2.0.0-alpha`. **The add-on still reads `ROCORDER/3` only** — that is
deliberate, it is the loud failure the format bump exists to produce, and its
error message now names the fix instead of saying "re-record". Convert with
`evidence/replay/recorder_v2/v4_to_v3.py` (byte-exact against the original `/3`
payloads) and import the `__as_v3` folder. The RO3D hub
(`evidence/replay/mvp/hub/rec_window.py`) reads **both** and refuses anything
else.

- **Per-column part identity.** Every frame column is now keyed on
  `(uid, revision, slot)` and every frame carries a base64url **presence
  bitmap** over that revision's slot table. A part appearing or disappearing
  mid-recording can no longer shift the columns after it. Measured cost on the
  863.8 MB Rivals session: **+0.364 B/part/frame (+0.60%)**; an explicit id
  column would have cost +2.618 B/part/frame (+4.34%), 7.19× more. The slot
  table is per-revision, not per-entity: 27.1 slots/revision vs 173.4
  slots/player = a 4-byte bitmap instead of 22.
- **A destroyed part is now ABSENT, not a stale pose re-emitted forever.** v3
  wrote `entry.last[i]` for a part that no longer existed (2,080 "LOST (using
  cache)" events in the Rivals session, logged only to the debug file).
- **No more duplicate frames.** The catchup loop wrote one snapshot into every
  due tick slot — 36.028% of the Rivals frames were byte-identical padding,
  311,831,772 B, and a declared 30 Hz delivered 19.1925 Hz. One frame per real
  sample now, carrying `*<k>` for the slots it stands for, so the old fixed
  grid is still exactly reconstructable. `TICK_RATE` is documented as a
  sampling **ceiling**; the achieved rate is written into the file, the meta
  sidecar, the Stop toast, the debug log, the Files tab and the live readout.
- **One clock (G15).** Frame `t` used the *scheduled* tick time while every
  lifetime used the *actual* heartbeat time, across 8 call sites; under catchup
  they diverged by up to `MAX_CATCHUP_SEC`. Both are the sample clock now, and
  the skew is measured every tick (count / mean / max / 10-bucket histogram) —
  a magnitude no existing recording has ever recorded.
- **Crash safety inverted back the right way.** Entities, part slots and joint
  graphs are declared **in the append-only stream** (`#E` / `#P` / `#J` / `#C`),
  so the `.rec` is prefix-valid: truncate it anywhere and
  `recorder_v2/rec_recover.py` rebuilds `.rig.json` + `.meta.json` from it
  alone. The meta sidecar is written at **Start** with `complete:false` and
  refreshed every 5 s, so an interrupted recording is visible in the Files tab
  (red **INCOMPLETE** pill) instead of dying at import.
- **The joint graph no longer keys on `Instance.Name`.** `part0Slot` /
  `part1Slot` are the identity; the names stay as display strings and now carry
  the de-duplicated slot name, so they finally agree with `parts[].name`. An
  endpoint outside the slot table records `-1` and is logged.
- Frame timestamps are `%.4f`, no longer formatted with `POS_PRECISION`.
- New advanced settings: `ELIDE_UNCHANGED` (default on — omit a pose identical
  to the same slot's previous one; 16.797% of Rivals part-columns),
  `KEYFRAME_SEC` (default 5 — a `!` frame a decoder can start at; +0.122%),
  `LOG_TICK_SKEW` (default off), `HEALTH_INTERVAL` (default 5 — in-band `#H`).
- Net on the reference session: **863,755,011 B → 470,079,359 B (1.837×),
  60.328 → 32.832 B per part-column**, with the whole `/3` file reproducible
  from it byte for byte (20,062 / 20,062 frames, 0 mismatches).

## 1.42.4-alpha — 2026-07-19

- **Fix: garment placed via its EXACT captured frame.** The importer placed
  engine-wrapped garments through the accessory re-anchor guess (offset from
  the nearest body part), which can shift/rotate the whole mesh; it now uses
  the recorder's saved `bindCFrame` (root-normalized like the body's bind
  stance), with the guess kept only as a logged fallback. Re-import — no
  re-record.
- New `probe_fitprops.lua`: dumps the fit-modifying wrap properties we may be
  dropping (BindOffset, ShrinkFactor, Puffiness, Offset, MaxSize, per-part
  WrapTarget.Stiffness).

## 1.42.3-alpha — 2026-07-19

- **Found why the last import "went backwards": a save race, measured to the
  second.** The 4.8 s recording wrote rig.json at :20; the engine-wrapped
  garment finished at :21 — its pointer missed the rig, and the importer
  silently fell back to the OLD wrap reconstruction (the stringy-sleeve code
  from 5 patches ago). The new pipeline itself worked: RigAttachment joints
  → analytic 0° rest pose → engine wrap with labels, all on disk.
- Recorder: save now waits (bounded 8 s) for in-flight garment captures; the
  capture task also reports crashes instead of dying silently.
- Importer: **self-heals** the race (finds the deterministically-named capture
  even without the pointer, guarded by a topology match) and the
  reconstruction fallback is now LOUD — a missing engine capture can never
  masquerade as the new pipeline again.

## 1.42.2-alpha — 2026-07-19

- **Removed all body-hiding under layered clothing** (the `ROCORDER_HSR` mask
  modifier, its vertex groups, and the "Hide body under layered clothing"
  import option) — per user direction: it worked poorly and masked the wrong
  problem. The full body always imports.

## 1.42.1-alpha — 2026-07-19

- **Jointless rigs get a true rest pose: joints derived from RigAttachments.**
  Confirmed on real data: some games (CAC) animate characters with ZERO
  Motor6Ds, so the analytic rest had nothing to walk and fell back to an
  animation snapshot ("walking rest pose", garment wrapped mid-stride). But
  RigAttachments — the authored data Motor6Ds are built from (C0/C1 are
  exactly the paired attachment CFrames) — ship with every R15-family body
  part regardless of how the game animates it. When no Motor6Ds exist, the
  recorder now derives the full joint set from paired `*RigAttachment`s,
  fills `rig.joints` (so the importer's rest-pose math works too), and poses
  the wrap clone analytically from them. Exact per-avatar rest, computed from
  data, no waiting, game-agnostic. Push + re-record.
- 1.42.0's outer-cage fix validated by measurement: capture extent grew
  4.02×3.10×1.05 → 4.64×3.21×2.18, as predicted.

## 1.42.0-alpha — 2026-07-19

- **Layered clothing: the root cause of the "squeezed coat," found and fixed.**
  The WrapDeformer pairs its cage against the sibling WrapLayer's BaseWrap cage
  — the OUTER envelope (CageMeshId), not ReferenceMeshId. Every capture since
  1.38 therefore commanded "collapse the garment's outer envelope onto the bare
  skin," compressing the coat inward by its own thickness (pinched sleeves, no
  collar rise, no back coverage). Proof: feeding the reference cage returned
  the mesh shrunk by exactly one thickness (depth 0.92→0.68). The deformer cage
  is now built as the outer cage's post-wrap position —
  `outer[uv] + (bodyTarget[uv] − reference[uv])` — so the engine sees the true
  wrap field (target − reference). Predicted, measurable outcome on the next
  capture: garment extent grows by roughly the garment thickness
  (~+0.2 X, +0.15 Y, +0.25 Z vs the 4.02×3.10×1.05 captures), collar and back
  coverage restored. Push + re-record.

## 1.41.2-alpha — 2026-07-19

- **The "wait until still" hack is removed** (it observed the displayed pose
  instead of capturing the rest pose — wrong by design; useless in real games).
- **The rest pose is now computed analytically**: the wrap clone is posed from
  the Motor6D chain with Transform = identity (`child = parent·C0·C1⁻¹`) —
  exact, instant, independent of whatever animation is playing. The only wait
  left is structural: a brief poll for the character's Motor6Ds to finish
  assembling (ensure can fire mid-assembly — the source of `joints=0` rigs),
  after which `rig.joints` is late-filled.
- The analytic stance is emitted as `bindPose` (+ per-garment `bindCFrame`),
  so the importer displays rest in the true rest pose. Jointless rigs fall
  back to the recorded snapshot. Push + re-record.

## 1.41.1-alpha — 2026-07-19

- **Fix: rest pose captured mid-spawn animation ("running rest" at its
  source).** The rig snapshot fires the moment a character appears — usually
  mid-animation. The recorder now waits until the character is quasi-static
  (3 s timeout), then re-snapshots all restCFrames from the settled stance —
  the wrap, the rest display, and the rig share one neutral pose.
- **Fix: garment tearing ("mess of vertices").** Wrap-derived skin labels flip
  noisily at part boundaries; rigid 1.0 weights there tore the mesh under any
  pose. The importer now smooths weights across the garment's own adjacency
  (two passes, top-3 parts) — interiors stay rigid, boundaries blend.
- Push + re-record for the recorder fix; the importer fix applies on re-import.

## 1.41.0-alpha — 2026-07-19

- **Layered clothing: wrap against the recorded skeleton itself (A/B-diagnosed
  fix for "sleeves inside the arms / shoulders bare").** The bind twin — even
  with live cage geometry — placed the cages on ITS skeleton, whose joint
  positions differ from the recorded character (different bundle proportions),
  so the engine fitted the coat to a compressed body. The twin is gone: the
  wrap target is now the live character's cages placed at the rig's own
  restCFrames — the wrap target IS the displayed body, by construction.
- **Exact skinning from the wrap (fixes motion stretching).** During capture,
  every garment vertex is labeled with the body part of its nearest cage
  vertex; the importer weights each vertex rigidly to its true part — the same
  skinning model the body uses. No more proximity-box smearing.
- `.geom.json` for deformed garments gains `vparts`/`partNames`
  (backward-compatible). **Push + re-record to use.**

## 1.40.1-alpha — 2026-07-19

- **Fix: garment wrapped against the wrong body.** Measured on real data: the
  description-built twin has different proportions than the recorded character
  (shoulders 3.00 vs 3.23, arms 1.40 vs 1.21 — games modify characters beyond
  the description), so the engine fitted the coat to a body Blender never
  displays (~500 verts interpenetrating). The wrap target is now built from
  the LIVE character's cage assets and Size/MeshSize scales — the exact body
  Blender displays — with only the bind-stance part placement taken from the
  twin. Re-record to use.

## 1.40.0-alpha — 2026-07-19

- **Rest pose displays in bind stance (fixes "running rest pose" AND rest-time
  garment deformation).** When the recording carries a `bindPose` (engine
  twin), the importer overlays it as the display rest: body parts snap to the
  clean 0° stance, accessories re-anchor to their nearest body part via
  pose-invariant weld offsets — and the engine-wrapped garment lands at rest
  with an identity transform, i.e. the RAW engine wrap, no blend-skinning
  deformation at all. Animation is mathematically unchanged (the pose formula
  cancels the rest pose). Importer-only — re-import the same recording.

## 1.39.2-alpha — 2026-07-19

- **Fix: garment invisible after import — the twin's accessory Handle never
  attaches.** Even after the weld-settle wait, description-built twins leave
  the garment Handle floating ~75 studs off-body, and a wrap cage built that
  far from the mesh makes the engine deformation silently no-op (measured:
  deformed verts stayed reference-shaped at the floating position → imported
  out of view). The host garment is now always pinned at the LIVE garment's
  torso-relative weld offset — deterministic, pose-invariant, independent of
  the twin's accessory assembly. Re-record to use.

## 1.39.1-alpha — 2026-07-19

- **Fix: bind-twin garment froze mid-assembly, poisoning the wrap.** The
  recorder anchored every twin part immediately; accessory welds hadn't placed
  the garment Handles yet (measured: the coat Handle frozen 75 studs off-body),
  so the wrap cage was built in a mispositioned frame — the stretching and
  positioning errors. Now only the root is anchored, welds settle for ~0.35 s,
  then everything freezes and the bind pose is snapshotted.
- **Fix: the importer dropped `bindPose` when normalizing rig revisions** (the
  same field-by-field passthrough trap the recorder had), so the garment was
  placed by the legacy path — bind-shaped but rigidly stuck at the recorded
  handle ("coat not running while the body is"). Passed through; bind-pose
  skinning now actually engages (log shows "bind-pose skinned").
- **Re-record to fix the capture side; the importer fix applies on re-import.**

## 1.39.0-alpha — 2026-07-19

- **Layered clothing: bind-pose wrap via an engine-built twin (breaks the pose
  wall).** The wrap was being computed against whatever animation frame the
  avatar was in at capture — a pose delta the wrap operator was never designed
  for (creases, smeared sleeves, "running rest pose"). The recorder now builds
  a twin of the avatar with `CreateHumanoidModelFromDescription` — the engine
  assembles the same body, scales, and layered garments in the canonical
  0° bind stance (probe-verified, works client-side even on joints=0 rigs) —
  and runs the WrapDeformer capture against it. Pose-independent by
  construction.
- **Importer skins the bind-pose garment to the recorded skeleton** with exact
  per-part rigid transforms (weights assigned in bind pose, where limbs are
  cleanly separated). Falls back to the posed capture for rigs where the twin
  can't be built.
- `.rig.json` gains optional `bindPose` (per-part bind CFrames) and per-garment
  `bindCFrame` (backward-compatible). **Re-record to use.**

## 1.38.2-alpha — 2026-07-08

- **Fix: engine-wrapped garments were computed against a different pose than
  the one displayed.** The body cage was built from live part CFrames (grabbed
  a beat after rig capture, mid-idle-animation) while the importer places
  everything at the rig's restCFrames — so the wrap pose and the display pose
  disagreed and the garment sat wrong/creased. The deformer cage is now built
  from the SAME restCFrames the importer uses, making the wrap pose and the
  imported rest pose identical by construction. Re-record to use.

## 1.38.1-alpha — 2026-07-08

- **Layered clothing engine capture: WORKING (probe-verified: coat extent
  2.9→4.1, wrapping the avatar's arms).** 1.38.0 fed the WrapDeformer the
  reference cage — but the deformer deforms from the part's own reference TO
  the given cage, so displacement was zero and the mesh came back undeformed.
  The recorder now BUILDS the deformer's cage as the body's shape: it reads
  every WrapTarget cage live (scaled by `Size/MeshSize`, pose-snapshotted),
  moves each reference-cage vertex to its exact canonical-UV body position via
  an EditableMesh, and hands that to the WrapDeformer — the ENGINE then
  computes the garment wrap and we save its result. Re-record to use.

## 1.38.0-alpha — 2026-07-08

- **Layered clothing: ENGINE-DEFORMED capture — the real geometry, no
  reconstruction.** The recorder now clones each character (hidden, anchored,
  scripts stripped), attaches a `WrapDeformer` to every layered garment with
  its reference cage, and reads back
  `WrapDeformer:CreateEditableMeshAsync()` — documented as "an EditableMesh
  corresponding to the deformed parent mesh geometry", i.e. Roblox's own wrap
  result. Probe-verified on a live client. Saved as
  `deformed_<uid>_<part>.geom.json`; same topology as the authored garment, so
  its textures/UVs apply unchanged.
- **Importer prefers the engine-deformed mesh**: placed 1:1 at the Handle rest
  CFrame (no refit, no cage math), soft-skinned to the body by proximity so it
  animates. The wrap reconstruction remains only as a fallback for older
  recordings.
- `.rig.json` gains optional `deformedGeom` per part (backward-compatible).
- **Re-record to use this** — the deformed meshes are captured at record time.

## 1.37.0-alpha — 2026-07-07

- **New: "Hide body under layered clothing" (default ON) — the Blender
  equivalent of Roblox's Hidden Surface Removal.** The in-game/Blender A/B
  showed the single biggest visual difference: in-game, body geometry under a
  garment simply isn't drawn, while our import rendered it and it poked through
  the clothing, visually shredding it. Body vertices covered by a fitted
  garment are now hidden via a non-destructive Mask modifier (`ROCORDER_HSR` —
  disable it on a body object to reveal the full body). The head is exempt so
  facial layered items never punch holes in the face.
- Soft multi-triangle binding was validated and REJECTED (6.9% degenerate vs
  4.3% for the shipped hard bind + targeted relax) — evaluation unchanged.
- Robustness: the wrap's harmonic fill now survives a partially cleared asset
  cache (unmatched cage islands keep their reference shape instead of
  exploding; body parts with missing cage files are skipped).

## 1.36.6-alpha — 2026-07-07

- **Layered clothing: surface-bind evaluation (sleeves finally follow the
  arms).** The debug-cages view confirmed the deformed cage reproduces the
  actual body, so garments are now bound to the reference cage surface
  (barycentric + local-frame offset) and rebuilt on the deformed cage — the
  garment keeps its thickness and rotates with the cage. The previous global
  RBF averaged raw displacement vectors, which for the big slim→blocky morph
  smeared sleeves outward. Measured: sleeve-to-arm alignment 20–37° → 15–17°,
  median stretch 1.97 → 1.44, coat width now hugs the body (3.88 vs body 3.92).
- Residual binding ambiguities at the armpits are Laplacian-relaxed locally
  (validated: halves worst-case stretch without softening the garment).
- Skin weights now come from the bound triangle's corners (smoother joints).

## 1.36.5-alpha — 2026-07-07

- **New import option: "Debug: import wrap cages."** For layered clothing,
  additionally imports the raw wrap inputs as wireframe meshes in a
  `<player>_DEBUG_cages` collection: the body's WrapTarget cage, each garment's
  aligned reference (inner) cage, and the deformed cage (reference verts moved
  to their matched body positions). Makes garment-fit problems visible instead
  of guessable — e.g. how the reference cage's authored pose sits against the
  recorded body pose.

## 1.36.4-alpha — 2026-07-07

- **Fix: layered garments were massively over-stretched — the shipped RBF solver
  differed from the validated one.** 1.36.2 fitted the RBF by least squares over
  all cage points; the long-range kernel makes that system ill-conditioned, the
  weights explode, and the garment smears across 10+ studs (measured 61%
  degenerate edges). Replaced with the standard square RBF interpolation system
  (exact at centers + polynomial constraint) that the offline validation used —
  1.8% degenerate on the same data. Importer-only; the dev loader picks it up
  automatically.

## 1.36.3-alpha — 2026-07-07

- **New: dev auto-reload loader for the Blender add-on**
  (`blender_addon/rocorder_dev_loader.py`). Install it once; it loads the real
  importer straight from the repo and hot-reloads it within ~2 s whenever the
  file changes — no more reinstalling or restarting Blender after importer
  updates. The Blender-side twin of `xeno_loader.lua`. It auto-disables a
  statically installed copy to avoid double registration.

## 1.36.2-alpha — 2026-07-07

- **Layered clothing: global RBF displacement field (fixes crumpled sleeves and
  torn shoulders).** The k-nearest interpolation mixed torso and arm cage
  displacements where those regions nearly touch, scattering the garment at the
  shoulders/armpits (measured 4.7% degenerate edges). Replaced with a true
  radial-basis-function solve over the cage correspondence — Roblox's documented
  deformer approach — which is smooth everywhere by construction: shoulder
  regions now stretch as a coherent membrane (1.8% degenerate, worst-case edge
  stretch halved). Importer-only — re-import, no re-record.

## 1.36.1-alpha — 2026-07-07

- **Fix: layered clothing mis-sat on scaled avatars (tall/wide body sliders).**
  Measured on a 1.15-height avatar: every body part's `Size` is 15% taller than
  its authored mesh, but the WrapTarget cages were placed unscaled — so garments
  were being fitted to a body 15% shorter than the one rendered. Body cages now
  take the same per-axis scale factors as their part's render mesh (per part, so
  the unscaled head stays unscaled), matching how the engine scales a part's
  whole local space. Importer-only — re-import, no re-record.

## 1.36.0-alpha — 2026-07-07

- **Layered clothing: Roblox's wrap deformer reconstructed — validated offline
  on a real recording before shipping.** The garment's inner (reference) cage is
  aligned to the render mesh via the origin CFrames, every cage vertex gets the
  displacement to the body's WrapTarget cage at the same canonical UV (99.9%
  exact matches; seam leftovers filled from neighbours), and every render vertex
  rides a smooth k-NN interpolation of that field. Thickness and looseness
  survive automatically — no projection, no thickness hacks.
- **Garments bend at joints.** Skin weights come from the same field (soft,
  per-bone), so a sweater spanning shoulders/elbows deforms with them instead of
  tearing between rigid islands.
- **Layer stacking.** Garments fit in `WrapLayer.Order`; each layer's deformed
  outer cage becomes the wrap target for the next, so a jacket sits on the
  sweater, not inside it.
- Requires a 1.35.0+ recording (inner cage captured); older recordings fall back
  to rigid placement.

## 1.35.0-alpha — 2026-07-07

- **Layered clothing ground-up re-derivation: capture the INNER (reference) cage.**
  A WrapLayer has three meshes, and the fit attempts so far used the wrong one.
  `ReferenceMeshId` is the inner cage — the reference body the garment was
  authored around, and the true deformation *source* (Roblox morphs reference
  cage → the avatar's WrapTarget cage and the garment rides that smooth field,
  preserving its thickness automatically). `CageMeshId` is the *outer* envelope,
  only used as the wrap target for the next stacked layer — deforming the
  garment with it is what squeezed clothing onto the skin. The recorder now
  captures `referenceMeshId` + `referenceOrigin` (and body-side WrapTarget
  origins) and queues the reference mesh for extraction.
- Importer fit rewrite comes next, after the new capture is validated offline
  against real geometry. **Re-record to capture the new fields.**
- `.rig.json` gains optional `referenceMeshId` / `referenceOrigin` /
  `wrapTargetCageOrigin` / `wrapTargetImportOrigin` (backward-compatible).

## 1.34.1-alpha — 2026-07-07

- **Fix: layered garments were clinging to the body as a flat film.** The exact
  cage-morph carried the garment's tangential shape but dropped each vertex's
  perpendicular offset from its cage — i.e. its thickness/volume — so the garment
  collapsed onto the skin and z-fought it. The importer now preserves that signed
  offset and reapplies it along the deformed cage normal, then shifts the garment
  outward so its innermost surface rests on the skin (no clipping) while keeping
  its full 3D volume. Importer-only — re-import, no re-record.

## 1.34.0-alpha — 2026-07-07

- **Layered clothing now uses Roblox's exact cage-morph — no more approximation.**
  The garment cage and body cages share one UV space exactly; the missing piece
  was aligning each garment's render mesh to its own (full-body) cage, which the
  extracted meshes lose by being bbox-centred. The recorder now captures the
  WrapLayer **`CageOrigin` / `ImportOrigin`** CFrames; `ImportOrigin⁻¹·CageOrigin`
  restores the alignment. The importer then deforms every cage vertex onto the
  body through the shared UV and carries the render mesh on the deformed cage —
  the same correspondence Roblox uses, so a garment lands on the right body parts
  and inflates to the real (e.g. blocky) body without projection or guessed
  offsets.
- **Needs a fresh recording** (the origin CFrames are new). Older recordings fall
  back to rigid placement for garments.
- `.rig.json` gains optional `cageOrigin` / `importOrigin` (backward-compatible).

## 1.33.5-alpha — 2026-07-07

- **Layered clothing now inflates to the actual body (fixes "garment sized for a
  stickman").** A slim reference garment on a blocky R15 body stayed slim. The fit
  now projects each garment vertex onto the body's cage surface — sliding it along
  the surface normal to just outside the skin, outward-only, so undersized regions
  inflate to the body while loose regions keep their volume. Tangential position is
  preserved so the garment keeps its shape. Validated against the recorded cage
  geometry offline. Importer-only — re-import, no re-record.

## 1.33.4-alpha — 2026-07-07

- **Layered clothing fit corrected via a body-deformation field** (validated
  against the recorded cage geometry offline, not guessed). The cage UVs turned
  out not to correspond between garment and body, and vertex-snapping distorted
  the mesh. Now each body part's WrapTarget cage is placed at both its reference
  (native) and actual (scaled) size; the difference is the exact way the player's
  body deviates from the default body a garment was authored for. The reference
  garment is placed at its rest position and every vertex is moved by the
  displacement of its nearest body-cage vertex — stretching it onto the real body
  while preserving the garment's own shape, then skinned to that body part's bone.
  Importer-only — re-import, no re-record.

## 1.33.3-alpha — 2026-07-07

- **Layered clothing fit reworked from UV-matching to geometric projection.**
  The previous fit assumed the garment cage and body cages shared a UV space;
  they don't, which scrambled the garment. Now the reference garment is placed
  at its rest position and each vertex is projected onto the nearest point of the
  body's cage surface (kept just outside the skin) and skinned to that body
  part's bone. Because the reference garment is authored for the default body,
  snapping to the actual body cage stretches it onto the real proportions.
  Importer-only — re-import, no re-record.

## 1.33.2-alpha — 2026-07-07

- **Fix: bones pointed toward the camera / didn't follow the body.** Some rigs
  (Catalog Avatar Creator and other preview avatars) report `rigType=R15` but
  expose no Motor6D joints, so the recording had `joints=0`. With no hierarchy,
  every bone aimed along the part's local axis — which points forward for an
  upright avatar. The importer now **synthesizes the standard R15/R6 skeleton
  from the part names** when joints are missing, estimating each joint as the
  midpoint between adjacent parts, so bones run parent→child along the limbs.
  Real captured joints always take precedence; animation is unchanged.
- Stray accessory bones with no parent now stub straight up instead of forward.
- Importer-only — re-import, no re-record needed.

## 1.33.1-alpha — 2026-07-07

- **Fix: accessories were piled at the origin in the rest/bind pose.** Any part
  not driven by a Motor6D (hats, hair, tools, layered-garment handles) was
  treated as a skeleton root and pinned to the origin, so the static rest pose
  looked collapsed even though the animation was correct. Accessories are now
  placed at their recorded rest **relative to the body root**, so the bind pose
  shows them on the body. Importer-only — no re-record needed, and the animation
  is unchanged (rest-pose `D` cancels out of the pose math).

## 1.33.0-alpha — 2026-07-07

- **3D layered clothing (hoodies, jackets, layered pants, etc.) now fits the
  actual in-game body.** Roblox morphs a garment's *reference* mesh onto your
  avatar via the WrapLayer→WrapTarget **cage** system on the GPU — and that
  fitted mesh isn't readable, so garments used to import at the default/reference
  size (fit to the wrong body). The recorder now captures the cage meshes (the
  garment's WrapLayer cage + each body part's WrapTarget cage), and the importer
  **replicates the fit**: it rebuilds the body's cage surface in rest pose, binds
  each garment vertex through the shared cage UVs, and lands it on the real body.
- **Garments deform with the animation.** Each garment vertex is skinned to the
  body part its cage region belongs to, so it moves with the body like the part
  it covers (same rigid-skin model the body uses) — no more floating shell.
- Falls back to the previous rigid placement if a garment's cage data isn't on
  disk, so nothing regresses.
- `.rig.json` gains optional `layered` / `cageMeshId` / `wrapTargetCage` /
  `wrapOrder` / `puffiness` fields (backward-compatible).

## 1.32.0-alpha — 2026-07-07

- **SurfaceAppearance (PBR) support — modern accessories & layered clothing now
  render correctly.** Many modern items (hoodies, jackets, eyelashes, eyebrows,
  most UGC) have no classic texture at all — their entire look is a
  SurfaceAppearance. The recorder now captures the full PBR map set (ColorMap,
  NormalMap, MetalnessMap, RoughnessMap) plus the color map's **AlphaMode**, and
  the importer builds a proper PBR material from them.
- **Correct transparency for cut-out items.** `AlphaMode = Transparency` (lashes,
  eyebrows, cut-out garment edges) is now real see-through, instead of being
  painted as a solid colored card over the face/body. Overlay mode still blends
  over the part color as before.
- Stepping stone toward full 3D layered-clothing import (next: garment tagging +
  proximity skinning so garments deform with the body).
- `.rig.json` gains optional `normalMap` / `metalnessMap` / `roughnessMap` /
  `colorMapAlpha` fields (backward-compatible; older recordings still import).

## 1.31.1-alpha — 2026-06-27

- **Fix: classic clothing was bleeding onto R15 hands/feet.** Roblox doesn't
  cover hands/feet with classic Shirt/Pants (the sleeve ends at the wrist,
  pants at the ankle), but the remap was painting the sleeve/cuff region onto
  them. Hands and feet are now excluded — they keep their own skin/texture.
- **Fix: classic (bundled) head rendered too small.** Roblox sizes a SpecialMesh
  head by `part.Size × SpecialMesh.Scale`, but the importer ignored the Scale
  (meshScale), so the head came out undersized. It now applies meshScale.

## 1.31.0-alpha — 2026-06-27

- **Classic clothing now works on R15 (modern) avatars too.** Same compositor-
  remap mechanism as R6: each R15 body MeshPart's UVs are remapped through
  Roblox's `R15Composit*Base` meshes into Shirt/Pants template space. R15 uses
  per-part textures (atlas size = the base mesh's own bbox) rather than R6's
  shared 1024×512 atlas. Validated offline against real extracted R15 meshes
  (100% coverage; chest→front cell). Notably, R15 ships no leg composite — the
  legs reuse the arm base mesh reading the pants template (verified 100%
  coverage). Unlocks clothing on the whole modern-avatar world (Rivals,
  Brookhaven, etc.).

## 1.30.0-alpha — 2026-06-27

- **Clothing on CharacterMesh bodies via the real compositor mapping (no bake,
  no projection).** Instead of baking an atlas, the importer now remaps each
  body vertex's UV directly through Roblox's compositor base mesh
  (`CompositTorsoBase`/`ArmBase`/`LegBase`) into Shirt/Pants template space — the
  exact in-engine mapping. Validated offline against a real extracted torso:
  the chest face lands on the template front cell (the tie), the back on the
  back cell. The key fix was that the bundled blocky `torso.mesh` has a
  different UV layout than extracted CharacterMesh bodies — so blocky bodies
  keep the classic box→template cube projection, while CharacterMesh bodies use
  the compositor remap. The 1.29.x atlas-bake path is removed.

## 1.29.1-alpha — 2026-06-26

- **Composite now bakes one texture per body part (fixes the offset/overlap).**
  The 1.29.0 bake put all parts into one shared atlas, but Roblox composites
  each body part into its *own* texture — their atlas UVs overlap in [0,1], so a
  single shared atlas made overlapping regions (torso vs arm) fight and come out
  offset. Each R6 body part now bakes its own composite texture from its own
  `CompositXBase` mesh, eliminating the collisions.

## 1.29.0-alpha — 2026-06-26

- **Real, in-game-accurate clothing — the actual Roblox compositor, reconstructed.**
  A body mesh's UVs are coordinates in Roblox's 1024×512 composite *atlas*, not
  the raw 585×559 Shirt/Pants template — which is why painting the template
  through them came out scrambled. Roblox ships the mapping between the two (the
  `CompositXBase` meshes: vertices at atlas pixels, UVs pointing at the
  template). The importer now bundles those base meshes and **bakes Roblox's
  real composite texture** (skin + Shirt + Pants) by rasterizing them against
  the template, then paints it onto every body part through the part's own UVs.
  Result: exact clothing on every standard body — blocky, sculpted packages
  (Woman/Man/Superhero), Violence-District-style CharacterMesh — with **no
  projection and no per-mesh special cases**. Falls back to the old
  template+projection path only if numpy is unavailable or the bake fails.
  (Requires numpy, which Blender ships.)

## 1.28.1-alpha — 2026-06-26

- **Fixed clothing on the bundled blocky bodies.** The bundled body meshes have
  the right geometry but their authored UVs index Roblox's *composite atlas*,
  not the raw 585×559 Shirt/Pants template — so painting the template through
  them showed the bare template (guide text and all) on the body. Classic
  blocky bodies now map clothing by **geometry** (the cube projection into the
  template cells, like the old clothed-box) onto the bundled beveled mesh — so
  bevels stay and the clothing lands correctly.

## 1.28.0-alpha — 2026-06-26

- **Bundled Roblox's exact primitive meshes — classic bodies and heads now use
  real geometry, not approximations.** Roblox draws primitive parts (the blocky
  body, the round head) procedurally, so they have no asset id to extract. The
  add-on now bundles Roblox's own shipped meshes (the classic blocky
  Torso/arms/legs + the classic head):
  - **Classic blocky R6 bodies** use the real beveled body meshes — correct
    rounded/beveled edges (no more sharp cubes) **and** the real R6 clothing
    UVs, so Shirt/Pants map exactly like in-game with no box projection.
  - **Classic heads** use Roblox's actual head mesh instead of a sphere
    approximation, with the face decal projected on the front.
  - Anything with a real mesh id (CharacterMesh body packages like Woman/Man/
    Superhero, custom heads, accessories, R15 MeshPart bodies) is still
    extracted as-is, keeping its true shape — the bundle only fills in the
    no-asset-id primitives.
  - Generic blocks/wedges of arbitrary size keep the procedural box + a small
    fixed-width Bevel modifier (Roblox's bevel doesn't scale with part size).

## 1.27.1-alpha — 2026-06-26

- **Reverted the record-time clothing composite (1.26.0) — it broke arms.**
  The R6 clothing template reuses the *same* limb cells for arms (shirt) and
  legs (pants), so merging shirt+pants into one texture made the pants
  overwrite the arm cells — arms rendered with the leg texture. Clothing now
  goes back to the correct per-part path (shirt on arms/torso, pants on
  legs/torso, each its own image). The `bakedTextureId` field is ignored by
  the importer and no longer generated by the recorder.
- **Block body parts now have beveled edges, like in-game.** Roblox primitive
  parts have slightly chamfered edges, not sharp cube corners. Box-shaped parts
  get a small angle-limited Bevel modifier so they read like real blocks
  (non-destructive — doesn't disturb clothing UVs; meshes are unaffected).

## 1.27.0-alpha — 2026-06-26

- **Experimental clothing reprojection for sculpted bodies** (new import
  checkbox, off by default). Some CharacterMesh bodies are authored with UVs
  that don't follow the R6 clothing template, so painting Shirt/Pants on them
  comes out scrambled (e.g. ArtemChig228's torso). The new **"Reproject
  clothing (custom/sculpted bodies)"** option wraps the template around the
  part **cylindrically** instead of using its authored UVs — a smooth wrap that
  avoids the old cube projection's hard-edged splatter. It's an approximation
  (the seam location / cell orientation may need tuning per body), so it's
  opt-in and only touches CharacterMesh bodies; leave it off for normal
  avatars. Stage 3b of the redesign in `REDESIGN.md`.

## 1.26.0-alpha — 2026-06-25

- **Body clothing is now composited (skin + shirt + pants) at record time.**
  For R6 / CharacterMesh avatars wearing classic clothing, the recorder builds
  one body texture in the engine — a skin base (from BodyColors) with the Shirt
  then Pants alpha-composited on top — and saves it as `comp_<uid>.rgba`. The
  importer paints Block and template-conformant CharacterMesh bodies with that
  single texture, so skin shows through transparent clothing areas and the
  pants waistband layers over the shirt on the torso (the per-part path only
  ever showed one garment per part). New additive `bakedTextureId` rig field;
  if the composite is missing (R15, custom-UV bodies, or generation failed) the
  importer falls back to the previous per-part clothing path. R15 and custom-UV
  CharacterMesh bodies are intentionally not composited yet — that needs the
  geometry reprojection (Stage 3b). First half of Stage 3 in `REDESIGN.md`.

## 1.25.0-alpha — 2026-06-25

- **Invisible hitbox / collision boxes no longer override the real meshes.**
  The recorder now tags each part with a `rendered` flag computed from its
  *effective* transparency — combining `Transparency` with
  `LocalTransparencyModifier`, so a part a game hides only from the local view
  (Transparency 0 but locally invisible) is recognized as invisible instead of
  importing as a solid box on top of the avatar. Parts that are effectively
  invisible and carry no drawable surface (no mesh/decal/texture) are culled
  on import as collision/hitbox volumes (their bone is kept so joints don't
  break). Generalizes the old per-game `HumanoidRootPart`/`Hurtbox` handling
  and the importer's transparency-only skip. New `rendered` / `cullReason`
  rig fields are additive (still `ROCORDER-RIG/3`); older recordings fall back
  to the previous heuristic. (Stage 2 of the redesign in `REDESIGN.md`.)

## 1.24.6-alpha — 2026-06-25

- **Far fewer "couldn't be fetched (401)" assets.** Off-sale / private UGC
  (custom heads, accessories, restricted clothing) used to be lost when its
  owner left mid-recording: the post-Stop download phase only tried
  `getcustomasset` + the anonymous CDN, both of which 401 on restricted UGC.
  It now first tries the in-engine `CreateEditableMesh/ImageAsync` **by asset
  id** — which reads the client's already-loaded copy and bypasses CDN auth —
  before falling back to the network. The same by-id mesh path was added to
  the live extractor for parts whose instance is already gone (player left,
  tool unequipped). Recovers most of the assets that previously failed.
  (Stage 1 of the asset-pipeline redesign in `REDESIGN.md`.)

## 1.24.5-alpha — 2026-06-25

- **Importer now finds the engine-extracted assets again.** Recordings made
  with the 1.24.0 per-recording layout live in
  `ROCORDER/recordings/<name>/`, but the engine-extracted `.geom.json`/`.rgba`
  files are written to the global `ROCORDER/assets/` — two levels up. The
  importer only searched one level up, so it found none of them and fell back
  to the network (mass 401s). It now walks a few ancestor folders to locate
  the global `assets` store regardless of nesting depth.
- **Fixed an import crash on Blender 4.4+/5.x** (`'Action' object has no
  attribute 'fcurves'`). Blender's new "slotted actions" removed
  `Action.fcurves`; the importer now walks F-Curves through the
  layers/strips/channelbags API with a fallback to the legacy attribute, so
  setting keyframe interpolation works on both old and new Blender.
- **Clothing on sculpted (CharacterMesh) bodies now maps correctly.** Games
  that replace blocky R6 limbs with sculpted CharacterMesh bodies (e.g.
  Violence District) were getting their Shirt/Pants splattered across the
  body — the importer overwrote the mesh's real UVs with a box-style cube
  projection. An in-engine probe confirmed these sculpted bodies are already
  authored with UVs that follow the standard R6 585×559 clothing template,
  so the importer now paints the Shirt/Pants using the mesh's own UVs. Plain
  R6 box bodies (no mesh) are unchanged. **Re-import** an existing recording
  to see the fix — no re-record needed. (First step of the asset-pipeline
  redesign tracked in `REDESIGN.md`.)

- Fixed a crash on load introduced in 1.24.3: the Settings tab's "Reset to
  defaults" button referenced the confirm-button helper before it was defined,
  which aborted the whole script mid-load. The symptom was a half-built UI
  (overlapping panels) and dead hotkeys. Both work again.

## 1.24.3-alpha — 2026-06-02

Files-tab fix pass + new Reset-to-Defaults action.

- **The "Clear N unique" bug, fixed for real.** Root cause: `ClearAssets`
  tried extensions `""`, `".geom.json"`, `".png"` — but the on-disk image
  format is `.rgba`, not `.png` (the extractor writes raw RGBA buffers,
  not PNG). So image cache files survived every Clear, `_isCached` kept
  finding them, and `UniqueAssetsFor(mustBeCached=true)` kept counting
  them as cached. Now uses `.rgba`. Verified end-to-end with a temporary
  diagnostic log (`print("[ROCORDER clear] …")` lines in both
  `ClearAssets` and `UniqueAssetsFor` — kept for one release so the user
  can confirm the fix from the executor's console; will be removed after
  that confirmation).
- **Refresh button uses 🔄 emoji.** The 1.24.2 `↻` (U+21BB) and the
  1.24.0 `▾` (U+25BE) both rendered as blank boxes / tofu in Gotham —
  the curved-arrow and small-triangle glyph ranges aren't covered.
  Emoji code points route through Roblox's system emoji fallback, which
  works on Windows desktop where the user is running. Spin animation
  unchanged (Rotation tween on click).
- **Direction toggle widened.** Was 28×28 with TextSize 16 — the bold
  arrow sat tight against the rounded edge. Now 32×28 with TextSize 18,
  explicit center alignment.
- **Game icon is inline, not a left column.** Was a 48×48 thumbnail
  taking the entire left side of the card. Now a 18×18 thumbnail to the
  immediate left of the place name on the bottom-metadata line — same
  information, doesn't dominate the card. Action toolbar restored to
  start at x=0.
- **Reset to defaults.** New danger-styled button at the bottom of
  Settings (below the Advanced toggle). Two-step confirm; commits all
  `SETTING_DEFS[i].default` via `SetSetting`; sweeps every visible
  control on Settings AND Sources to push the new values into the UI.

## 1.24.2-alpha — 2026-06-02

Files-tab polish round from the live UI test:

- **Refresh button is now a circular-arrow icon that spins on click.**
  The text "Refresh" button gave no visible feedback when the disk
  state was unchanged, so it read as broken. Same behaviour as before
  (calls populate), but now the click is acknowledged with a 360°
  Rotation tween.
- **Sort UI redesigned.** Was a click-cycle dropdown with a chevron that
  rendered as tofu in Gotham. Now two side-by-side controls:
  `Sort: <field>` dropdown (Date / Game / Duration / Size, no chevron
  glyph — the whole filled-rounded button reads as clickable) +
  a 28×28 ↓/↑ direction toggle. Picking a new field resets the
  direction to its natural default (a→z for Game, newest/longest/
  largest first elsewhere).
- **Asset cache count is bold.** RichText `<b>%d</b>` on the banner so
  the file count is the first thing the eye lands on.
- **Game icons.** Each recording row now shows the place's icon (48×48
  thumbnail to the left of the recording name) via
  `MarketplaceService:GetProductInfo(placeId).IconImageAssetId`.
  Lookup piggybacks on the existing place-info cache, so the first
  render pre-warms both the game name AND the icon in one call.
  Placeholder square shows when the icon isn't yet known.
- **Clear button now reflects what'll actually be deleted.**
  `rec:UniqueAssetsFor` defaults `mustBeCached = true` — only counts
  ids that are *currently on disk* AND unique to this recording. Was
  the cause of "Clear 19 unique" still saying 19 after a successful
  clear: the ids were still unique to that recording's rig.json, the
  files just weren't there anymore. Now the count drops to 0 after
  clearing and the button greys out.
- **Clear notification reports the unique-id count, not the file
  count.** Each id can have up to 3 companion files on disk (`<id>`,
  `<id>.geom.json`, `<id>.png`), so "Cleared 10 files" for 19 ids was
  confusing. Now matches the button label: "Cleared N unique
  asset(s)".
- **Header button spacing tightened.** Sort / direction / refresh now
  cluster tightly to the right of the header instead of leaving a
  44px gap between the direction toggle and refresh.

## 1.24.1-alpha — 2026-06-02

Polish pass on the 1.24.0 Files tab + a long-standing FPS-game pain point:

- **Mouse cursor force-unlocks when the panel is open.** First-person and
  third-person games lock the cursor to screen-center; with the panel
  open you couldn't click anything until you alt-tabbed. Now setting
  `closeBtn.Modal = true` while visible tells Roblox the panel is
  modal-foreground and releases the cursor to the OS. Toggled in step
  with `setVisible` so the game's lock resumes the instant we close.
- **Recording row redesigned.** Was 3 buttons stacked vertically on the
  right (`Folder / Clear / Delete`), with no bottom padding and an
  unhelpful `ROCORDER/recordings/<name>` path label below the size line.
  Now: rows auto-size, the path label is gone (correct — of course it's
  in ROCORDER's folder), and the actions live in a horizontal toolbar
  along the bottom of the card with breathing room above and below.
- **Folder button is now an icon (📂) + copies the GLOBAL shell path.**
  `workspaceShellPath` composes
  `%LOCALAPPDATA%\<Executor>\workspace\ROCORDER\recordings\<base>`
  (the executor name comes from `identifyexecutor` / `getexecutorname`
  with global-table heuristics as a fallback for Xeno / Synapse / Krnl /
  Fluxus / Potassium). Paste straight into Explorer's address bar and
  it opens. Falls back to the relative path with a heads-up notify
  when the executor is unknown.
- **Clear button is now "Clear N unique" and only deletes assets unique
  to that one recording.** Previously per-row Clear deleted every
  asset the recording referenced, including ones other recordings also
  needed — silently corrupting their next import. We now build a
  per-`ROCORDER/assets/` reference count across the whole listing
  (`rec:_buildAssetRefCount`) and only target ids where this recording
  is the sole owner. The button label tells you the exact unique-asset
  count so you know what you're freeing; when 0, the button greys out
  ("No unique assets") and ignores clicks. `rec:ClearAssets` was
  refactored to take an explicit id set rather than a recording info
  object — caller decides what's safe to delete.

## 1.24.0-alpha — 2026-06-02

Files-tab P2 cluster, fully shipped — the BACKLOG item that had been
parked the longest. Three things together: new naming + new layout,
plus the Files-tab upgrades the layout enabled.

**Recording filenames are now human-readable.** Old:
`replay_117398147513099_1780360977.rec`. New:
`2026-06-02_20-49-37__rivals__session.rec` (or `__clip.rec` for IR
saves). Time-first so a lexical sort gives chronological order; game
slug from `MarketplaceService:GetProductInfo(placeId).Name`, cached so
each game name is fetched once per session. Slug is lowercased and
filesystem-safe (non-alphanums collapse to `-`).

**Per-recording subfolder layout.** Each recording now lives in its own
folder: `ROCORDER/recordings/<base>/<base>.{rec,rig.json,meta.json,
debug.log}`. One drag-to-archive unit; deleting a folder removes the
whole recording. The shared `ROCORDER/assets/` cache stays at the
workspace root (content-addressed, cross-recording). **Old flat-layout
recordings still listed** — the Files-tab scan reads both `ROCORDER/
*.rec` and `ROCORDER/recordings/*/*.rec`, so existing files don't go
missing on upgrade.

**Sort the Files tab.** Header dropdown (uses the 1.23.0 picker)
with Newest / Oldest / Game / Duration / Size. The sort is cheap —
re-orders the cached list and re-renders, doesn't re-read the disk.
Defaults to Newest.

**"Folder" button per row.** Copies the recording's containing folder
path to clipboard via `setclipboard`, with a notification telling the
user where to paste. Falls back to a longer notification with the path
in-text if the executor lacks the clipboard function. The folder path
also shows as faint text below the row's game/size line so users can
see the layout at a glance.

**"Clear" button per row + "Clear all" banner.** Two-step confirm-on-
second-click pattern: first click flips the button to red "Confirm?",
second click within 3 s executes. Per-row Clear reads the recording's
rig.json, collects every asset id it references, and deletes just
those files from `ROCORDER/assets/`. Clear-all wipes the whole assets
cache. Both also reset the in-memory `EXTRACTED` dedup set so future
recordings can re-extract. The banner shows the cached-asset file
count so the user can see how much they're freeing.

**Migration**: Lua-side reads both layouts; Blender importer is
layout-agnostic (it loads a `.rec` from an absolute path and looks for
sister files in the same folder, which both layouts satisfy). No
re-imports or moves needed.

## 1.23.1-alpha — 2026-06-02

Second pass on the UI from the live session in 1.23.0.

- **Dropdown options now have breathing room** between them. Was 0 px,
  now 4 px gap with 6 px padding inside the popup. Fixes the cramped
  list visible in the Corner-setting screenshot.
- **Hotkeys reordered: Open UI on top.** It's the entry point most users
  reach for first; Record Toggle and Save Instant Replay follow.
  Footer hotkey hint reordered to match.
- **Setting descriptions support RichText.** Lets long ones break into
  paragraphs and emphasise option names with `<b>`. `Asset Extract
  Timing`, `Download Assets`, and `POV viewmodel` descriptions rewritten
  to be shorter and use line breaks + bold tags for the mode names.
- **"Of which N missed: player left" gone.** Stats line is now
  `<N> extracted · <N> failed · <N> in queue`, with the failed count
  red-tinted via a `<font color>` callout, and a subtle italic
  `(N gone before fetch)` only when missed > 0. Doesn't appear at all
  when nothing's queued.
- **No more "extractor ready · waiting for players"** when the recorder
  isn't doing anything. The headline is now state-aware:
  - Idle (no session, no IR): "Idle. Start a recording or enable
    Instant Replay."
  - Recording but no assets yet: "Recording — no assets seen yet."
  - IR buffering but no assets yet: "Buffering — no assets seen yet."
  - In progress: "Extracting <kind> <id>"
  - All done clean: **green** "All N assets extracted."
  - All done with failures: **red** "Done. N extracted, M failed."
  - Worker stalled: red callout on the queue headline.
- **Per-player chip text vertical-centred.** Bumped chip height (20→22)
  and font size (10→11) and added explicit
  `TextYAlignment.Center`. Visible-edge alignment of `EXCLUDED` /
  `paused` / `INCLUDED` pills should now look right.
- **Disabled state for the Assets panel.** When both `Player parts` AND
  `POV viewmodel` are off in Sources, and nothing's already in flight,
  the Assets panel dims (40% transparency) and shows a hint pointing
  the user to the toggles they need to enable. Doesn't fire mid-
  extraction so existing progress stays visible.

## 1.23.0-alpha — 2026-06-02

UI / UX overhaul of the in-game panel. Addresses the trimming, layout,
and interaction-pattern complaints from the first long-session use of
1.22 in Potassium:

- **Setting rows auto-size to fit their description.** The old rows
  capped at 44 px tall and the description's `TextWrapped` had no
  vertical room to wrap, so anything longer than one short sentence
  truncated mid-word. New rows have `AutomaticSize.Y` on the
  description label and the row container, so a four-line description
  shows all four lines and the row grows. Same change applied to the
  Sources cards (which had the same trimming).

- **Dropdown picker for choice settings.** Click-to-cycle (so to read
  all three modes for `Asset Extract Timing` you had to click through)
  is replaced with a proper dropdown anchored under the button. Each
  option is a labelled row; the current value is highlighted in accent.
  Outside-click dismisses; scroll-wheel dismisses (otherwise the popup
  detaches visually from its button when the user scrolls the panel).

- **Tabs now span the full bar width.** Old tabs were 94 px fixed-width
  on the left, leaving ~60% of the bar empty. New tabs share the bar
  width evenly (currently 4 tabs × ~150 px each) — easier click target,
  the window doesn't read half-used. Tab order rearranged: Record →
  **Sources** → Settings → Files, so the capture-source toggles sit next
  to the record button they affect, with the admin/library tabs pushed
  right.

- **"Include yourself" (formerly "Include Local Player") moved from
  Settings → Capture to Sources.** It's conceptually a per-source toggle
  (whether YOU get recorded at all), so it belongs alongside the other
  source flags rather than mixed in with tick-rate / max-distance knobs.

- **Advanced toggle is now a checkbox instead of a ▼/▲ arrow.** The arrow
  read as "expand to reveal hidden content below" but the actual
  behaviour is "filter mode — reveal advanced rows inline within their
  groups." A checkbox communicates that more honestly: when checked,
  rows like `Position Decimals` and `Flush Interval` appear in their
  group's existing list.

Behind the scenes: factored a shared `buildSettingRow(parent, def,
controls)` helper used by both Settings groups and Sources cards, so
description trimming / control-alignment fixes apply to both surfaces
in one place. Dropdown state is module-scoped (`_activeDropdown`) so
opening a new picker auto-closes any prior one and there's never more
than one popup on screen at a time.

## 1.22.0-alpha — 2026-06-02

Instant Replay alignment with everything we built since IR shipped, plus
Defer mode now works correctly for IR.

**Bug fix — IR clip time-domain desync.** This was bad and undiagnosed
since per-life splits and per-part spans landed. IR clip .rec files are
written with frame times normalized to `[0, duration]` (subtracting the
oldest frame's timestamp), but the rig.json was being written verbatim
with `fromT` / `toT` / `partSpans` still in absolute session-relative
time. Result: importer would key frame `t=5` looking for a life whose
`fromT` is 47.3 — every revision looked empty, per-part visibility keyed
off the wrong frames, lives that ended just before the clip window
appeared as zombie armatures. `Replay:save` now shifts all rig data into
clip-local time as a final step, dropping revisions whose window doesn't
overlap the clip, clamping fromT/toT/partSpans into `[0, duration]`, and
dropping players whose every revision was outside the window. Deep-copies
the revision tables first because they're shared by reference with
`tracker.lifeHistory` — mutating in place would corrupt the live tracker.

**Defer mode now applies to IR.** Earlier I (correctly) implemented
Defer for full Start→Stop recordings but said it couldn't sensibly apply
to IR. That was wrong. The fix: Defer pauses the queue worker whenever
"capturing" — `rec.session` set OR `IR_ENABLED + rec.replay` — and
SaveReplay now runs a targeted synchronous drain just before writing the
clip. The drain walks the saved-window rigData with `collectAssetIds`,
pops only those IDs from the queue, and processes them via the
high-quality EditableMesh path. Typical cost: ~1–4 s extra at SaveReplay
for a 30 s clip's ~20–80 referenced assets. Leftover queue entries from
outside the window stay paused (they'll drain at the next save if
re-referenced, or vanish on script reload).

**Quiet mode now applies to IR too.** Same one-line generalisation —
the frame-budget gate fires during IR buffering as well as full sessions.
No behavioral change for full recordings; IR-only setups get the same
"only extract when the frame's genuinely idle" treatment.

Verified by an audit pass across the eight features added since IR
landed: per-life splits, viewmodel POV, partSpans, camera capture,
extract modes, mid-recording rescan, viewmodel rebuild detection, and
time-domain handling. The two real bugs were the time-shift miss and
Defer's IR gap; everything else was correct.

## 1.21.0-alpha — 2026-06-01

New `Asset Extract Timing` setting (Settings → Capture) with three modes,
addressing the in-game stutter from live asset extraction. Default
changes from unthrottled to "Quiet" — same correctness, less stutter.

- **Quiet (new default)** — during recording, the queue worker only
  extracts when the last heartbeat dt is well under target (< 5 ms).
  When the game's under load, the worker waits and tries again next
  iteration. Outside recording (or after Stop) it runs flat-out. Same
  correctness as before, much less perceived lag during competitive
  play. The post-stop sweep mops up anything not yet finished, so
  nothing's lost.

- **Live** — the previous behaviour. No throttle, extracts as fast as
  the queue can pop. Faster completion, may stutter under load. Pick
  this if you don't care about in-game smoothness (e.g. recording in
  Studio or a lobby).

- **Defer** — the queue worker pauses while a recording session is
  active. Asset refs are still enqueued in real time (so we remember
  *what* to extract), but no extraction happens until Stop, when the
  worker resumes and drains the queue using the same EditableMesh /
  EditableImage path it'd use mid-recording. The post-record HTTP sweep
  runs in parallel as a fallback. Zero in-game stutter, at the cost of
  relying on the client content cache surviving from draw-time until
  Stop — usually fine for short clips, less so for hour-long sessions
  with lots of swapped weapons and gone-too-long accessories.

  IR buffering doesn't trigger Defer (it isn't a session in the
  Start/Stop sense), so an always-on IR setup keeps extracting normally.

## 1.20.1-alpha — 2026-06-01

Viewmodel weapon-swap splitting. The 1.20.0 import revealed the POV
viewmodel had ballooned to **218 parts in a single life** —
`HumanoidRootPart_2..14`, `LeftArm_2..14`, `Camera_2..14`, etc. Rivals
tears down the entire hands+gun rig and builds a fresh one on every weapon
swap, and since 1.19.7 locked onto the persistent container
(`Workspace.ViewModels`), the recorder kept appending each rebuild's parts
into one ever-growing entry. The spans hid the dead ones, but it was a
218-object mess in one collection.

Fix: the recorder now detects a rebuild — when (nearly) every part captured
for the current viewmodel life has been destroyed — and rolls a **new
life**, re-capturing the container's current contents. Each weapon draw is
now its own bounded ~16–30 part rig in its own sub-collection, visibility
keyframed to when it was equipped — the same per-life model players use on
respawn, and the "separate them in different collections" the viewmodel
work was meant to deliver. A minimum-life-age guard stops a 1-tick
teardown blink from spawning micro-lives. Lock-on (no per-tick scanning)
is preserved — re-capture only runs on an actual swap.

## 1.20.0-alpha — 2026-06-01

Lifetime / per-part visibility. The first clean Rivals POV import revealed
three related problems, all from parts being kept visible forever:

- every gun the player ever drew floated in the scene at its last pose
  (the viewmodel only ever *appends* parts, never removes them),
- a dead player's accessories stayed visible through their next life
  (per-life visibility only hid the armature, not the part meshes, and
  only in some cases),
- and a freshly-drawn weapon showed a scatter of half-welded meshes for a
  few frames before snapping together.

Fixed end-to-end with per-part presence tracking:

- **Recorder** now records, per part, the time windows it actually existed
  (`partSpans`, a new backward-compatible field on each `.rig.json`
  revision). A part that's destroyed (gun swapped, accessory removed,
  player died) gets its span closed at that instant.
- **Importer** keyframes `hide_viewport` AND `hide_render` (CONSTANT
  interpolation) from those spans, so every part — body, accessory, gun —
  is visible only while it existed in-game. Applies to the viewport too,
  not just render, so the scene isn't flooded with hidden-in-render junk.
- **Assembly settle**: a part that appears mid-recording stays hidden for
  ~0.12 s so the unwelded streaming-in transient isn't shown — the gun
  pops in complete. Parts that vanish within that window are dropped as
  pure flicker.
- Side benefit: players are now hidden until the frame they were actually
  captured, instead of showing a T-pose at the origin for the first
  second.

Backward compatible: older recordings without `partSpans` keep the old
behavior (multi-life players hide per-life; single-life parts stay
visible).

Still open: classic Shirt/Pants aren't yet painted onto R15 MeshPart
bodies (they're recorded + extracted, but the importer's clothing path
only matches R6 body-part names). Tracked in BACKLOG.

## 1.19.7-alpha — 2026-06-01

1.19.6 landed the real fix — `ViewModelRoot` got rejected as static and
the scan promptly found `Workspace.ViewModels` (29 parts, 15 joints, the
live FPS rig). Gun parts started appending mid-recording
(`SlidePrimary`, `BodyPrimary`, `MagazinePrimary`, `BoltPrimary`,
`ReloadMagazinePrimary` — actual gun mechanism components), and the
1.19.4 Decal-preload path picked up all the previously-failing
composite-avatar clothing assets (`0 failed`). But two new problems
showed up:

1. **192 heartbeat stalls in a 46 s recording** — a 0.2 s stall every
   ~0.2 s after detection. Root cause: `_findViewmodel()` ran every
   tick (30 Hz), each call walking every scan-location descendant and
   running `_viewmodelVerdict` on every Model found (which itself does
   `inst:GetDescendants()` to count parts and check player-body
   overlap). Once locked onto `Workspace.ViewModels` (30+ parts,
   deeply nested), the per-tick cost hit ~0.2 s.

2. **6 viewmodel lives across one recording**, flipping between
   `Workspace.ViewModels` (parent) and `Workspace.ViewModels.FirstPerson`
   (child). The verdict's 40-part ceiling kept flapping past the
   threshold as Rivals tore down and rebuilt the rig on weapon swap, so
   the find loop picked a different qualifying candidate each time.

Both fixed by one change: lock on. Once a live entry exists, skip
`_findViewmodel` entirely and reuse `entry.char` until self-heal drops
it (Model `.Parent` goes nil). Animating the parent IS animating the
child (same descendants captured), so locking onto the first match
loses nothing. Eliminates the per-tick scan cost and stops the
parent↔child flap producing the multi-life rig.

## 1.19.6-alpha — 2026-06-01

1.19.5 shipped with the rejection-list logic but the keys didn't match,
so the rejection never stuck. The log showed 11 cycles of "detected →
static after 60 ticks → adding to rejection list → re-detected" for the
same `ViewModelRoot` over a 26 s recording (one cycle every 2 s). The
diagnostic dump never fired because *something* was always detected.

The mismatch: `captureViewmodelRig` stores `rig.sourcePath =
vmodel:GetFullName()` (e.g. `Players.foidgrapst67.PlayerScripts...
ViewModelRoot`) and the snapshot loop added that string to the
rejection set, but `_findViewmodel` was building its own synthetic
`<loc.name>.<descendant chain>` for the comparison (e.g.
`LocalPlayer.PlayerScripts...ViewModelRoot`). Different strings, never
equal, rejection ignored.

Fix: `_findViewmodel` now keys the rejection check on
`inst:GetFullName()` directly. Same string both sides → rejection
actually sticks → after the first 2 s verdict the path stays skipped
and the diagnostic dump fires.

## 1.19.5-alpha — 2026-06-01

The 1.19.4 fixes shipped but the user's next Rivals test still showed
static arms and no gun. Reading the actual `.rec` for the viewmodel rows
nailed it: at t=0.054, t=13.354, and t=29.388, every part is at the
same world position (e.g. root at `173.835, 17.000, -48.753` for all
879 frames). The detection wasn't off — it was just locked onto the
wrong Model. `PlayerScripts.Assets.Misc.ViewModelRoot` is Rivals'
**storage template** sitting at a fixed map coordinate, never animated.
The actual rendered viewmodel lives elsewhere (probably under
`workspace.Camera` or a render-stepped clone), and we never looked for
it because the first match wins.

Three changes:

1. **Static-template detection.** Each tick the viewmodel branch
   samples the root part's position. After ~60 ticks (~2 s at 30 Hz)
   with zero motion, the entry is verdict'd `static`, the source path
   is added to a per-Tracker rejection list, the entry is dropped, and
   the diagnostic gate is reset so it re-fires on the next empty scan.

2. **`_findViewmodel` honors a rejection set.** Once a path is
   rejected as a static template, the scanner walks past it without
   re-locking. So after the 2 s verdict, the next tick either finds a
   different (real) candidate or returns nil and the diagnostic dump
   prints — either way the user makes progress next recording.

3. **`workspace.Camera` scan depth raised from 3 to 5.** Live
   viewmodels parented under Camera can sit a couple Folders deep;
   depth 3 wasn't enough to reach them. Other scan locations
   unchanged.

Next test should produce one of:
- A "viewmodel at PlayerScripts...ViewModelRoot appears STATIC" line,
  followed by detection of a different (real) viewmodel, OR
- The same STATIC line followed by a fresh diagnostic dump listing
  every Model the scan considered — that'll point at where Rivals
  actually puts the live FPS rig.

## 1.19.4-alpha — 2026-06-01

Two viewmodel-and-asset findings from the first successful Rivals capture
(`ViewModelRoot` detected at t=0.265, 8 bones × 272 keyframes — but no
gun in the rig and the arms looked static).

1. **Viewmodel never re-scanned for new parts mid-recording.** Players
   already get a throttled `_appendNewParts` + `_rescanExistingAssets`
   pass every ~1 s, which is how mid-game tool equips and late-streaming
   skins make it into the rig. The viewmodel branch in `snapshot()` was
   missing this entirely — `ensureViewmodel` captured the part list at
   first sighting and bailed on every later tick. So in Rivals, the
   `LeftItem` / `RightItem` placeholders were captured empty and the gun
   model that gets welded in at weapon equip never entered the rig. Now
   the same throttled scan runs on the viewmodel: equipped weapons get
   appended as new bones, late-streaming asset IDs on existing parts get
   re-enqueued. This is why "arms imported but no gun" — the gun parts
   literally weren't in the rig.

2. **Clothing extraction had no PreloadAsync hint.** The 1.9.22
   clothing-via-EditableImage path tries 3 ref forms (stored URL,
   `rbxassetid://<id>`, live `Shirt.ShirtTemplate`), all via
   `Content.fromUri` → `CreateEditableImageAsync`. None of those force
   the engine to actually fetch the bytes — they rely on the client
   already having them cached. Composite-rendered avatar clothing breaks
   that assumption: the client receives the pre-baked composite PNG,
   not the source shirt/pants files, so all three ref forms find empty
   cache and fail. Added a final fallback that uses the Decal preload
   route (the same one `_extractImageViaDecal` already uses for sculpted
   classic-clothing): attach a Decal with `Texture = rbxassetid://<id>`,
   `ContentProvider:PreloadAsync` it (time-bounded 5 s), then extract
   via `Content.fromObject` → `CreateEditableImageAsync`. Mesh assets
   silently fail the Decal.Texture set and fall through to HTTP as
   before, so this only kicks in for images. Won't recover assets that
   are genuinely CDN-blocked (those still land in `_missing.txt`), but
   covers the "engine could fetch this if we asked it to" gap.

## 1.19.3-alpha — 2026-06-01

Rivals viewmodel detection, take three. The 1.19.2 diagnostic dump fired
on the next test and pointed at the actual target:

```
LocalPlayer.PlayerScripts.Assets.Misc.ViewModelRoot  =>  has anchored part(s)
```

Rivals stores its FPS hands+gun at `PlayerScripts.Assets.Misc.ViewModelRoot`
— the name literally contains "ViewModel" — but my heuristic rejected it
because the template ships with anchored parts that the game un-anchors at
weapon equip. So my strict "no anchored parts ever" rule was wrong for
this (and probably most) games.

Fix: **name-priority detection**. If a Model's name contains a viewmodel
keyword (`viewmodel`, `viewmodelroot`, `fpscamera`, `armmodel`, `armsmodel`,
`firstperson`, `fpsrig`, `fpsmodel`, `view_model`), we trust the name and
skip the anchored / Motor6D / MeshPart requirements. Hard rejects still
apply (no Humanoid, no dummy/preview/placeholder name, no parts shared
with a player Character, ≤40 parts). Models that don't match a keyword
still go through the original strict heuristic.

Also: `captureViewmodelRig` no longer filters out anchored parts. If a
viewmodel ships some of its template parts anchored, capture them anyway —
their CFrame is recorded each tick, so they simply don't move if they
stay anchored, which is correct.

## 1.19.2-alpha — 2026-06-02

Two viewmodel-detection bugs from 1.19.1's first Rivals run:

1. **False positive on a hidden emote-preview character.** The 1.19.1 scan
   picked up `PlayerScripts.Assets.Misc.EmoteDummy` — a full 16-part R15
   character used to preview emote animations. It passed every check
   (Model, MeshParts, Motor6Ds, not anchored, not a player's Character).
   The heuristic was too loose. Tightened:
   - **Reject Models with a Humanoid.** Real FPS viewmodels don't have
     one; anything with one is a character / NPC / dummy.
   - **Reject Models whose name contains** `dummy`, `preview`, or
     `placeholder`.
   - **Reject Models with more than 40 BaseParts.** Hands + a gun is
     5-20; a full character is 24-30; sniping out the >40 line cuts off
     "looks like a whole character" while still catching weapon-heavy
     viewmodels.

2. **Stale entry blocked the diagnostic dump.** Once the EmoteDummy was
   captured, the next recording (Tracker already had the synthetic entry)
   never re-ran the scan-diagnostic — `elseif not entry` short-circuited.
   Now:
   - **Self-heal**: if the previous viewmodel Model is destroyed
     (`entry.char.Parent == nil`), the entry is cleared. Logs
     `viewmodel detached (previous Model gone)` so the boundary is
     visible.
   - **Diagnostic runs regardless of stale entry.** The one-shot gate
     moved from `_G` (shared across recordings within a Roblox session)
     to the Tracker instance, so each loader execute gets a fresh dump.

These are detection-only changes; re-execute the loader and record
again. Note: the bogus EmoteDummy already captured in your last
`replay_117398147513099_1780357606` recording is stuck in that file —
that one was a false positive. The new recording should reject it and
log the diagnostic for the real viewmodel hunt.

## 1.19.1-alpha — 2026-06-02

The user's first Rivals recording on 1.19.0 didn't pick up a viewmodel —
the game must parent it somewhere beyond the original Camera +
ReplicatedFirst direct-child scan. Widened the search and added a
diagnostic dump so the next failure pinpoints the exact path instead of
making us guess.

- **Wider scan locations** (all depth-limited so we don't walk a whole
  Character tree):
  - `workspace.Camera` — recurse depth 3
  - `ReplicatedFirst` — recurse depth 3
  - `LocalPlayer.PlayerScripts` — recurse depth 3
  - `LocalPlayer.PlayerGui` — recurse depth 2
  - `workspace` top-level Models (depth 1) — for games that park the
    viewmodel at the workspace root
- **Diagnostic dump** logged once per session when detection fails:
  enumerates every Model under every scan location with a short reason
  string (`ok`, `has anchored part(s)`, `shares parts with a
  Player.Character`, `no Motor6D`, etc.). Capped at 30 Models so a giant
  PlayerScripts tree doesn't drown the log.
- **`_viewmodelVerdict`** replaces the boolean check — same accept rules
  (Model with BaseParts + Motor6Ds + MeshPart, none anchored, not a player's
  body) but also returns the reject reason so a borderline candidate
  shows up in the diagnostic with a clear explanation.

So: if the next Rivals recording still doesn't catch the viewmodel, the
log will list every Model we considered with its rejection reason — paste
that and I can tune the heuristic exactly.

## 1.19.0-alpha — 2026-06-02

**POV viewmodel capture for FPS games (Rivals, Phantom Forces, Arsenal, …).**
The first-person hands + gun rig lives outside every player's `Character`,
so the existing per-Character capture never saw it. Auto-detected each tick
and recorded as its own entity.

- **Detection.** Scan `workspace.CurrentCamera`'s children, then
  `ReplicatedFirst`'s children, for a `Model` containing BaseParts +
  Motor6Ds + at least one MeshPart, none anchored, no BaseParts shared
  with any player's Character (so we never grab a third-person body by
  mistake). First match wins.
- **Recorder.** New `Tracker:ensureViewmodel` runs each tick. The viewmodel
  uses `VIEWMODEL_UID = -1` (negative sentinel — real UserIds are always
  positive) as its key in `Tracker.tracked`, so it shares every existing
  bit of plumbing: per-life splits, rigData → rig.json revisions, the
  `(uid:cframe|...)` row in each `.rec` frame.
- **Weapon / model swaps.** When the detected viewmodel Model is a
  different Instance than the previous tick's, that's a life boundary —
  current life is closed (`toT` set), a fresh life starts with the new
  rig. Same `RIG/3` mechanics players use.
- **New setting** *POV viewmodel* (Settings → Sources, default ON). Turn it
  off if your game has a quirky `Model` under Camera that we keep
  mis-detecting.
- **Importer.** Negative uid is recognised as a viewmodel: armatures land
  in a top-level `Viewmodel` collection (no roster lookup needed). Each
  life still goes into its own `Viewmodel_LifeN` sub-collection with
  visibility keyframes, identical to the player-life machinery.
- **No new format-id**. RIG/3 covers it as a synthetic player record. `.rec`
  frames already accept negative uids — no change to the frame parser.

Re-record to pick up viewmodel data. Existing recordings have no viewmodel
captured (predates 1.19.0) — nothing breaks, just no viewmodel armature.

## 1.18.0-alpha — 2026-06-02

**Per-life splits.** When a player dies and respawns mid-recording, each
life is now its own rig with its own armature in its own sub-collection,
visibility keyframed so only the active life is visible at any frame.
Before, the recorder kept extending the same rig — accessories from the
old life stuck around, accessories from the new life piled on top, and
the importer showed one giant messy armature. The user's "rivals death =
mess of two rigs" complaint.

- **Recorder.** New `Tracker:_rebuildRefs` closes the active life (sets its
  `toT` to current session time) and starts a fresh one when the Character
  is replaced. The live entry fields keep tracking the new life; the old
  life is snapshotted into `entry.lifeHistory`.
- **Tracker.currentT.** Recorder pushes session-relative seconds into
  `tracker.currentT` each tick so life boundaries are timestamped the same
  way frames are.
- **New rig format `ROCORDER-RIG/3`.** Each player gets a `revisions[]`
  array (one element per life). Each element is `{fromT, toT, rigType,
  parts, joints, clothing, characterMeshes, externalParts}`. `toT = null`
  means "still active at recording end". `.rec` frame format is unchanged
  — frame columns reflect the part list of the active life, and the
  importer maps each frame's time to the right life.
- **Importer.** New `_expand_lives()` flattens RIG/3 into per-life entries
  (or wraps a RIG/2 file as a single life — backward compatible). One
  armature per life, sub-collection named `<player>_Life1`, `_Life2`, …
  if the player has more than one life (single-life players unchanged).
- **Visibility keyframing.** Multi-life players get `hide_viewport` +
  `hide_render` keyframes at each life's `fromT` / `toT` with CONSTANT
  interpolation, so the previous life vanishes the moment the new one
  begins.
- **Diagnostics.** Each life gets its own keycount / coverage block in the
  import log.

CLAUDE.md format-notes bumped to `RIG/3`. Importer keeps reading legacy
`RIG/2` (treated as one life).

Re-record to get per-life splits; existing recordings still import as a
single life (backward-compatible).

Coming next (separate commit): POV viewmodel capture for FPS games — see
`BACKLOG.md`.

## 1.17.0-alpha — 2026-06-02

**Texture alpha now blends OVER the body colour instead of cutting through
to nothing.** Matches Roblox's in-game rendering: a shirt PNG with a
transparent background shows the player's skin in the transparent regions,
a face decal shows the head's skin around the eyes/mouth, an accessory with
partial alpha shows the accessory's flat colour beneath. Before, the alpha
was wired straight to BSDF Alpha and blend mode HASHED — so you'd see
straight *through* the avatar wherever the texture wasn't fully opaque.

- `_image_material` now builds a Mix RGB node:
  - Color1 = part body colour (baked in)
  - Color2 = image-texture colour
  - Factor = image-texture alpha
  - Output → Principled BSDF Base Color
  - Material itself stays opaque.
- Roblox's actual see-through (`Part.Transparency`) is still applied
  separately when >0 — via BSDF Alpha + HASHED blend mode — so a literally
  semi-transparent part still renders see-through correctly. The two
  concepts (texture alpha = mix factor vs. part transparency = real
  see-through) are no longer conflated.
- Textures without an alpha channel are unchanged (texture colour goes
  straight to Base Color).
- Material cache key now includes the body colour and the transparency
  level, so two parts using the same texture but different skin colours
  get distinct materials (the colour is baked into the Mix node, so they
  can't share).

Importer-only change. Reinstall the add-on and re-import.

## 1.16.0-alpha — 2026-06-02

**Shirt/Pants now wrap a CharacterMesh body** the same way they wrap the
standard R6 box body — without the 1.15.0 splatter.

The right fix isn't to substitute Shirt/Pants on top of the mesh's own UVs
(those are sculpted-anatomical for the modeler's BaseTexture and don't
follow the R6 template), but to **overwrite** the mesh's UVs with a cube
projection into the R6 clothing template — exactly what `_build_clothed_box`
does for a real box, generalised for sculpted geometry.

- New helper `_r6_cube_project_clothing_uvs(bm, uv_layer, regions)`: for
  every face in the mesh, picks the dominant template face from the face
  normal (`Front`/`Back`/`Left`/`Right`/`Top`/`Bottom`), then projects all
  three corners into that template cell using the same `_FACE_AXES`
  u/v axes and the mesh's own bounding box as the normalization range.
  Vertices outside the box on any axis are clamped to the cell edge.
- `_add_mesh_geometry` accepts an optional `r6_clothing_regions` and applies
  the projection right after the mesh-authored UVs, before `place_mat` —
  projection has to run in part-local space, not rest pose.
- `_build_part_object` turns this on for a part with `charMesh=True`,
  classic clothing enabled, and a Torso/arm/leg name. Texture used is the
  Shirt (torso+arms) / Pants (legs) directly; the CharacterMesh's
  `BaseTextureId` is not blended in (single-material setup). Without
  clothing on the player, CharacterMesh body parts still render with their
  authored UVs and `BaseTextureId` (1.15.3 path unchanged).
- New build kind `mesh-clothed` so the per-player stats split out
  cube-projected meshes from plain ones.

Texture orientation per face inherits the table we tuned for the box
clothing in 1.14.2 — so if any single face still reads mirrored after the
shirt/pants come through, it's the same one-line `_FACE_AXES` flip as the
box case.

## 1.15.3-alpha — 2026-06-02

Two CharacterMesh rendering bugs the user spotted from the 1.15.2 import
(both confirmed by inspecting the geom files): bodies were squashed/blocky
and the shirt/pants textures splattered across the body wrong.

- **Render CharacterMesh meshes at authored size (no bbox auto-fit).** The
  importer was sending CharacterMesh through the MeshPart branch, which
  stretches the mesh's bbox to match the BasePart's size. But CharacterMesh
  meshes are sculpted at anatomical proportions (e.g. the captured torso
  mesh bbox is ~1.33×1.85×0.84 while the BasePart is the standard R6
  2×2×1) and Roblox renders them **as-is at the part's CFrame**, not
  bbox-stretched. The mismatched stretch was distorting every body part
  (torso wider, arms squished, legs stretched tall+thin) — exactly the
  blocky/squashed look in the user's screenshot. Now CharacterMesh and
  FileMesh both go through the `meshScale=[1,1,1]` path → meshes render at
  the size they were sculpted.

- **Don't substitute Shirt/Pants on CharacterMesh body parts.** 1.15.0
  preferred the player's Shirt/Pants texture over the CharacterMesh's
  `BaseTextureId` on body parts. That worked for the *old* "official"
  CharacterMeshes (whose UVs happen to follow the R6 clothing template),
  but game-authored CharacterMeshes (Violence District etc.) have
  **sculpted-anatomical UVs that don't match the clothing template** —
  painting the shirt across that layout splatters it nonsensically (the
  texture screenshot the user shared). CharacterMesh parts now use their
  own authored texture: `BaseTextureId` if present, otherwise plain
  colour. The classic clothing-box wrapping still applies for *plain Block*
  body parts (no CharacterMesh) — unchanged.

These are importer-only changes; the rig.json from 1.15.2 already has the
CharacterMesh data needed. Just reinstall the add-on and re-import.

## 1.15.2-alpha — 2026-06-02

**1.15.0 CharacterMesh capture didn't survive the throttled rescan.** The
log said "applied N CharacterMesh override(s)" at capture, but the saved
`rig.json` had every body part back as `shape=Block` with no `meshId` —
boxes on import. Diagnosed from a 1.15.0 recording where `characterMeshes:
3` was recorded but every body part was `shape=Block, meshId=None`.

Root cause: `Tracker:_rescanExistingAssets` runs ~1 Hz and rebuilds each
part record via `partInfo(inst, name)`. On a Block body part with a
CharacterMesh override, `partInfo()` returns no mesh (it only looks at the
BasePart + its SpecialMesh children — CharacterMesh is a sibling Instance
on the Character, not a child of the part). The rebuilt record replaced
the one captureRig had populated → override silently erased every second.

Fix:
- Extracted CharacterMesh discovery / apply into module-local helpers
  (`collectCharacterMeshOverrides`, `applyCharacterMeshOverride`).
- `_rescanExistingAssets` now re-collects overrides each tick and
  re-applies them to the fresh `partInfo` before deciding whether the
  fingerprint changed. So the override persists across rescans AND a
  mid-game add/swap of a CharacterMesh is picked up (same way mid-game
  clothing changes are caught).

Re-record to pick up the data (the rig.json from 1.15.0 still has the
override stripped).

## 1.15.1-alpha — 2026-06-02

- BACKLOG.md: added a P2 cluster covering Files-tab improvements (sort
  recordings, "show in folder" navigation, asset-cache clearing) and the
  cleaner-on-disk layout it enables (human-friendly filenames including
  date / time / game name; per-recording subfolder so the 4 sidecar files
  group together; shared `assets/` stays content-addressed; importer
  backward-compat for the existing `replay_<id>_<ts>` flat layout). No
  code change.

## 1.15.0-alpha — 2026-06-01

**Capture `CharacterMesh` overrides** — fixes the "arms/legs are wrong
shape" import bug in Violence District and any other game that replaces
blocky R6 body parts with sculpted meshes.

Background. Roblox's `CharacterMesh` instance is the canonical way to
replace an R6 body part's appearance: it's parented to the Character model,
targets a `BodyPart` enum (Head / Torso / LeftArm / RightArm / LeftLeg /
RightLeg), and supplies its own `MeshId` + `BaseTextureId` +
`OverlayTextureId`. We were only scanning `BaseParts` for mesh data, so the
override mesh was invisible to us and the original blocky boxes is what
imported.

Recorder:
- `captureRig` now scans the Character for `CharacterMesh` instances and
  records `{MeshId, BaseTextureId, OverlayTextureId}` per body part. The
  matching `rig.parts[i]` gets `meshId` overridden, `shape="CharacterMesh"`,
  `charMesh=true`, and `textureId`/`overlayTexture` filled in (the
  CharacterMesh's MeshId wins for that body part).
- `extractMeshFromPart` now takes an optional `partInfoRef` and falls back to
  extracting the mesh by content URL when the part itself has no mesh (so
  CharacterMesh meshes — which aren't attached to a single BasePart —
  extract via the normal queue).
- `enqueuePartAssets` also enqueues `overlayTexture` now.
- Logged at capture: `applied N CharacterMesh override(s) for <player>`.

Importer:
- A part with `shape="CharacterMesh"` flows through the MeshPart
  auto-fit branch (everything except `"FileMesh"`), which fits the mesh's
  bbox to the body part's size — exactly right since CharacterMesh meshes
  are sculpted at standard R6 body part dimensions (Torso 2×2×1, etc.).
- Texture priority for classic-R6 body parts (Torso / arms / legs): if
  the player has a Shirt/Pants AND classic clothing is enabled, that
  texture wins over `textureId` (= the CharacterMesh's `BaseTextureId`).
  CharacterMesh meshes have UVs matching the R6 clothing template, so
  shirt/pants applied as the texture wraps the sculpted body correctly,
  same as in-game.

Architecturally: this is also a more general fix for "body mesh data lost
during recording" — the asset-fetch path now reads mesh content from any
source (BasePart MeshPart / SpecialMesh / CharacterMesh override) instead
of being tied to a single part type, so future game-specific override
mechanisms (e.g. WrapDeformer) will be easier to add (same hook).

Requires re-record to pick up CharacterMesh data; the importer side is
backward compatible.

## 1.14.2-alpha — 2026-06-01

- **Classic-clothing region layout corrected (cell spacing).** 1.14.1 packed
  cells edge-to-edge, but the user's measurement of right-arm F (top-left
  217, bottom-right 280, 482) showed adjacent cells are separated by a **2-px
  gap** in the template — not zero. So spacing from one cell's top-left to
  the next is 66 px (= 64 cell + 2 gap), not 64. With L=19, this puts the
  cells at 19, 85, 151, 217 ✓ — matching the user's corrected reading. All
  18 rects rebuilt accordingly (anchors unchanged; cell sizes stay at the
  Roblox-standard 64×128 / 64×64 / 128×128 / 128×64).

## 1.14.1-alpha — 2026-06-01

- **Exact classic-clothing template coordinates.** 1.14.0's region rects were
  eyeballed from the guide image and landed a few px off (visible UV
  misalignment). Replaced with exact values computed from precise corner
  reads off the official template + the 64px grid: torso FRONT (231,74),
  right-limb L (19,355), left-limb F (308,355). All 18 face rects now sit on
  the true cell boundaries, so the shirt/pants line up with the design.
  (Per-face orientation unchanged — flip an entry in `_FACE_AXES` if a single
  face still reads mirrored.)

## 1.14.0-alpha — 2026-06-01

**Classic R6 2D clothing (Shirt / Pants) now wraps onto the box body** — the
last piece for fully-correct imports. The 3D mesh clothing already worked;
this fills in classic-body avatars.

- A classic Block body part (Torso / Left+Right Arm / Left+Right Leg) with no
  mesh, on a player wearing a Shirt/Pants, is now built as a box whose six
  faces are UV-mapped into the **585×559 classic template** layout, with the
  shirt texture on the torso+arms and the pants texture on the legs — so the
  clothing wraps like in-game instead of showing flat color.
- Template region coordinates were read directly off Roblox's official
  shirt/pants template guide (the `R·FRONT·L·BACK` torso cross with `UP`/`DOWN`,
  and the two limb crosses `L·B·R·F` / `F·L·B·R` with `U`/`D`). 64 px/stud,
  so torso front/back are 128×128, sides 64×128, caps 128×64; limb sides
  64×128, caps 64×64. The rects + per-face orientation live in clearly-named
  tables (`_TORSO_RECTS`, `_RIGHT_LIMB_RECTS`, `_LEFT_LIMB_RECTS`, `_FACE_AXES`)
  so any single mirrored/rotated face is a one-line tweak.
- New import option **"Apply classic clothing (Shirt/Pants)"** (default on).
- The recorder already captures `clothing` (shirt/pants/tshirt) and extracts
  the templates to `.rgba`, so no re-record is needed — just reinstall the
  add-on and re-import.

T-shirt (ShirtGraphic) overlay on the torso front is not yet applied (it's a
separate decal layer); noted for later. Head clothing N/A (head uses its face
decal).

## 1.13.1-alpha — 2026-06-01

The 1.12.2 mesh-cache migration **deleted nothing** — diagnosed from
KkielPv: their MeshPart bodies were still GEOM/1 (zero UVs → all UVs
collapsed to one corner in Blender) while their FileMesh clothing (a brand-
new asset) extracted fine as GEOM/2. Of 269 geom files, 181 were still the
broken GEOM/1.

Root cause: the migration listed files with `listfiles` and deleted via
those paths, but Xeno's `listfiles` returns paths in a format `delfile`
silently rejects (pcall swallowed the failure) — so every delete no-opped
while the marker still got written, permanently skipping the migration.

Fix — self-healing per-asset re-extraction:
- New `_geomStaleV1(id)` reads a cached mesh geom's header (via the
  canonical `_geomPath`, the format `delfile`/`readfile` actually accept;
  result remembered per id so each file is read at most once per session)
  and reports whether it's the broken GEOM/1.
- At enqueue, a mesh whose cached geom is stale GEOM/1 is deleted and
  re-extracted as GEOM/2 with correct UVs — instead of being skipped as
  "already cached". Logged as `mesh X was stale GEOM/1 … re-extracting`.
- Removed the dead listfiles-based migration block.
- Importer now logs a clear warning if it still loads a GEOM/1 file
  (`ZERO UVs — stale pre-1.12 file; re-record …`), so any remaining flat
  mesh is obvious instead of silent.

So: re-execute the loader and record with the avatars you care about — each
mesh present in that recording gets its UVs fixed on the spot. (Meshes not
in the recording stay GEOM/1 until a recording includes them — self-heals on
demand, no full-cache wipe.)

## 1.13.0-alpha — 2026-06-01

UVs are confirmed working (the API probe logs `GetFaceUVs=yes` and meshes now
extract with proper `[0..1]` UV ranges). This release captures the clothing
that was missing entirely.

- **Capture game-attached external 3D clothing/cosmetics.** Some games weld
  3D clothing (uniforms, costumes) onto a player but parent those MeshParts
  **outside** the player's `Character` — so the rig capture, which only
  scanned `Character` descendants, never saw them and they were absent from
  the import (not a failure in any log — just never recorded). `captureRig`
  now also walks `HumanoidRootPart:GetConnectedParts(true)` to find the whole
  rigidly-welded assembly and captures parts that are: not already the
  player's, not another player's body, and not anchored (so the welded map
  can't be pulled in), capped at 200. These import as extra root parts
  animated by their recorded world CFrame, same as the avatar's own
  MeshParts. Logged as `captured N externally-welded part(s)`. **Re-record
  to pick up this clothing.**
- New backward-compatible `externalParts` count on the rig (informational).

Note: external clothing attached *after* spawn (vs at spawn) is captured at
initial track + on respawn. If a game equips it well after spawn and it's
still missed, periodic external re-scan is the follow-up.

## 1.12.2-alpha — 2026-06-01

The 1.12.0 UV fix never actually ran, because the extractor caches assets by
file existence: every mesh was already on disk as a pre-fix GEOM/1 file (all
UVs zero), so `_isCached` skipped re-extracting it. Result: re-recording kept
reusing the broken files and textures still looked flat.

- **One-time mesh-cache migration.** On load, if the marker `assets/.geom_v2`
  is absent, every existing `.geom.json` is deleted (they're all pre-1.12
  zero-UV GEOM/1) and the marker is written. They then re-extract as GEOM/2
  with correct per-corner UVs on your next recording. Only filenames are
  listed (no file contents read), so it's fast. `.rgba` textures and bare
  files are untouched. **Just re-execute the loader and record again.**
- **EditableMesh API probe** logged once per session (console + debug log):
  `EditableMesh API probe: GetFaceUVs=yes GetUVs=… GetUV=yes …`. Tells us
  exactly which UV accessors this Roblox build exposes.
- **Per-mesh UV-range log**: `geom: N verts, M tris, UV range [0.000..0.973]`
  — or `… UV range [0.000..0.000]  *** UVs FLAT — extraction failed` if the
  UVs still don't come through. So the debug log now proves whether UV
  extraction worked, no guessing.

If after re-recording the debug log shows a non-flat UV range, the meshes will
texture correctly in Blender. (The classic R6 box body — Torso/arms/legs — is
genuinely primitive blocks in-engine, occluded in-game by mesh clothing;
texturing/handling those is the separate classic-R6 wrapping item in
BACKLOG.md.)

## 1.12.1-alpha — 2026-06-01

- Added `BACKLOG.md` to track planned/deferred features, and a pointer to it
  from `CLAUDE.md`. Seeded with: classic-R6 Shirt/Pants wrapping (P1), the
  exact classic-head mesh to replace the sphere approximation (P2), and a few
  noticed limitations (enclosed-body hiding, full rig-revision importer
  support, other classic primitives). No code/behavior change.

## 1.12.0-alpha — 2026-06-01

Fixes the two confirmed importer/extraction bugs from the in-game-vs-Blender
comparison: collapsed UVs (textures showed as flat color) and the classic
head rendering as a cube.

- **Mesh UVs were all (0,0) — FIXED (requires re-record).** The recorder's
  `extractMeshFromPart` called `em:GetUV(vertexId)`, but in the stable
  EditableMesh API `GetUV` takes a *UV id*, not a vertex id — UV ids are
  reached per-face via `GetFaceUVs(faceId)`. So every UV fell back to (0,0)
  and every face sampled one texel → solid flat color on every extracted
  mesh. Extraction now reads UVs correctly per face corner and writes a new
  **`ROCORDER-GEOM/2`** geom format (`verts` + `faces` + per-corner
  `faceUVs`). **You must re-record** — geom files already on disk are
  GEOM/1 with the zero UVs baked in.
- **Importer reads GEOM/2** (per-face-corner UVs, applied to bmesh loops) and
  still reads GEOM/1 / binary meshes (per-vertex UVs) for older recordings.
- **Classic head no longer a cube.** A classic Head is a Block part with a
  SpecialMesh `MeshType=Head` (no mesh id), so the importer fell back to a
  box. It now builds a size-fitted sphere and projects the face decal onto
  the front hemisphere — much closer to the in-game rounded head.

Known remaining (next): classic-R6 Shirt/Pants are extracted (`.rgba`) but
not yet wrapped onto the box Torso/arms/legs via the R6 UV template, so those
base-body boxes still show flat-colored under any layered-clothing meshes.
That's the last piece for full fidelity on classic-body avatars.

## 1.11.0-alpha — 2026-06-01

**The Blender importer now consumes the engine-extracted assets** the recorder
has been producing — `.geom.json` meshes and `.rgba` textures. This is what
turns the previously-unfetchable (CDN-401) UGC into real geometry and real
textures in Blender instead of grey boxes.

- **`<id>.geom.json` → mesh.** `AssetFetcher.get_mesh` now checks for the
  recorder's `.geom.json` (flat verts/uvs/normals/faces from EditableMesh)
  before anything else and parses it straight into the importer's mesh
  structure. No Roblox binary-mesh parsing, no CDN, no auth — and it's
  present for assets the CDN refuses. Falls back to the bare-file / CDN
  binary path when no `.geom.json` exists.
- **`<id>.rgba` → texture.** `AssetFetcher.get_image_path` now detects the
  recorder's raw-RGBA8 extraction (header `ROCORDER-RGBA8\n<w>\n<h>\n` +
  pixels), converts it to a PNG in the asset cache once (numpy-accelerated,
  vertical-flipped from Roblox top-origin to Blender bottom-origin), and
  feeds that PNG to the normal image-material path. Cached PNGs are reused
  on subsequent imports.
- **Import log** now breaks assets down as `N geom.json + N rgba
  (engine-extracted), N bare-local, N downloaded, …` so you can see how much
  came from the engine vs the network.
- Bare HTTP-fallback files (`<id>`) and the CDN path still work unchanged;
  the typed extraction files are simply preferred when present.

Still pending: classic-R6 Shirt/Pants templates are now extracted to
`.rgba`, but wrapping them onto the box body via the standard R6 UV layout
isn't applied yet — classic bodies render flat-colored. MeshPart bodies and
accessories (with real UVs) are textured correctly.

## 1.10.0-alpha — 2026-06-01

**New: per-player include / exclude filter with live Roblox avatar icons.**

A "Players" panel on the Record tab shows everyone currently in the server,
each as a row with their **Roblox avatar headshot** (the circular thumbnail,
loaded via `rbxthumb://`), display name, and a status chip you can tap.

- **Tap a player to cycle their state**: default → *include* → *exclude* →
  default.
- **Rule** (as requested): if ANY player is set to *include*, only included
  players are recorded — everyone else is paused. Otherwise everyone is
  recorded except those set to *exclude*. So "record only my friend" =
  tap the friend once (→ INCLUDED) and everyone else auto-pauses.
- **Instantly readable**: recorded players show a bright row + blue **REC**
  chip (or green **INCLUDED**); paused/excluded players are dimmed with a
  grey **paused** / red **EXCLUDED** chip, and their avatar greys out. A
  one-line summary at the top says exactly what's happening ("Recording all
  5 players" / "Recording only 2 included • 3 paused" / "Recording 4 of 5 •
  1 excluded").
- **Works live during recording AND Instant Replay.** The filter is checked
  every tick, so toggling someone takes effect on the very next frame —
  excluded players stop being recorded and their assets stop extracting
  immediately; re-including resumes both. No restart needed.
- **Tap yourself to record yourself.** The local player follows the
  existing `INCLUDE_LOCAL` setting by default, but explicitly tapping
  yourself to INCLUDED overrides it.
- Rows are managed diff-style so avatar thumbnails never flicker/reload on
  the 5 Hz status refresh. Filter state is per-session (resets when you
  re-execute the loader), as chosen.

## 1.9.23-alpha — 2026-06-01

Two correctness fixes: no double-extraction, and mid-game rig/skin/clothing
swaps are now caught.

- **No asset is ever extracted twice.** A race could create a duplicate
  queue entry: entry A is popped (removed from the dedup map) and is
  mid-extraction — `EXTRACTED` not yet set, file not yet written — when a
  second enqueue for the same id slips through (e.g. a t-shirt that's BOTH
  a torso decal AND a clothing entry). The duplicate then re-ran the full
  `CreateEditable*Async` + write ~10 s later (seen in the last log:
  `1028594` extracted at t=0.4 and again at t=10.1). `_processOne` now has
  a hard guard at the top: if the id is already extracted or cached, it's a
  no-op (counters still reconciled). Nothing extracts or downloads twice.

- **Mid-game skin / mesh swaps are detected.** `_rescanExistingAssets` only
  caught assets that *appeared* where there were none (late streaming). If
  a part's mesh/texture/colorMap *changed value* — which is exactly what
  happens when a round starts and the game reskins a player — it was
  silently missed. Now it compares full asset fingerprints and re-enqueues
  on any change.

- **Mid-game clothing swaps are detected.** Clothing was enqueued once at
  ENSURE and never re-checked. New `_rescanClothing` re-reads each player's
  Shirt / Pants / ShirtGraphic every throttled tick (cheap) and re-enqueues
  if the template changed.

- **The rescan window reopens when new parts appear.** When the game
  inserts new skin/tool meshes mid-recording, `_appendNewParts` detects the
  new parts and reopens the (previously-settled) rescan window so changed
  content on *existing* parts is re-checked alongside. Combined with the
  Character-swap path (`_rebuildRefs` already reopens), this covers the
  "lobby → round start, everyone gets a new rig/skin/uniform" case for both
  normal recording and Instant Replay.

## 1.9.22-alpha — 2026-06-01

**Clothing templates now extract via the engine (EditableImage), bypassing
CDN auth — the fix for "restricted clothing won't download".**

The whole point of the EditableImage approach is that it reads the bytes
the *client* already loaded for rendering, regardless of whether our
account can fetch the asset from the CDN. It's why otherwise-401 UGC
meshes/textures extracted fine. But clothing was never routed through it:

- Clothing (Shirt.ShirtTemplate / Pants.PantsTemplate) enqueues with
  `partInst = nil` because it isn't a single BasePart.
- In `_processOne`, the EditableImage path lived inside `if ref then`
  (a live part instance). With no part, clothing skipped it entirely and
  went straight to the HTTP fallback — which 401s on off-sale / private
  UGC. The `enqueueClothing` comment even *claimed* it used
  `Content.fromUri`, but the code never did.

Now, for any image entry with no live part, `_processOne` tries
`CreateEditableImageAsync` before HTTP, attempting several content-ref
forms for robustness:
1. the stored template URL,
2. `rbxassetid://<id>`,
3. the live `Shirt`/`Pants`/`ShirtGraphic` template read straight off an
   owning player's character (the exact Content the engine resolved).

Since the clothing is being rendered on a present player, its bytes are
in the client and EditableImage should return them. HTTP remains the
last-resort fallback. Off-sale clothing of players who have already
*left* still can't be recovered (no live render to read from) — but
clothing of present players should now extract regardless of CDN
permission.

Also: **the broken Actor scaffold is disabled.** Confirmed in the F9
console that Xeno does not execute engine-created Script instances even
with `RunContext=Client` under `PlayerScripts` — the worker showed a red
error and never signaled ready. The scaffold code is gated behind
`ENABLE_ACTOR_SCAFFOLD = false`, and any actor a prior version left in
`workspace` / `PlayerScripts` is now cleaned up on load (removes the red
console error). Parallel extraction via Actor is a dead end in Xeno; the
remaining ~160 ms extraction stalls stay, per the user's call to
prioritize getting all assets over smoothing those out.

## 1.9.21-alpha — 2026-06-01

Fix the Actor scaffold's "worker script never signaled ready" failure.
The 1.9.18-1.9.20 setup created a `LocalScript` under an `Actor`
parented to `workspace`. Two issues:

- **LocalScript under `workspace` doesn't auto-execute.** LocalScripts
  require a privileged ancestor (PlayerScripts, PlayerGui, Backpack,
  ReplicatedFirst, etc.). Source was being written and read back fine,
  but the script never started.
- Two fixes layered:
  1. Use `Script` with `RunContext = Enum.RunContext.Client` instead
     of `LocalScript`. This is the modern Roblox API and runs from
     any parent (including `workspace`).
  2. Prefer parenting the `Actor` under `Players.LocalPlayer.
     PlayerScripts` when available — there, even a plain `LocalScript`
     would run as a safety net.

If `Script.RunContext` doesn't exist on the user's Roblox build (pre-
2023), `Script` falls back to legacy behavior but is still likely to
run under a client executor's injection context.

## 1.9.20-alpha — 2026-06-01

Two important fixes from analyzing 1.9.18's F9 console output:

- **`BindToClose` wrapped in pcall.** The line
  `game:BindToClose(function() ... end)` near the bottom of the file
  now throws `BindToClose can only be called on the server.` on
  current Roblox client builds (apparently strict-mode enforcement
  changed). The bare call was halting script load partway through —
  everything after it (UI methods, `_destroy`, `PlayerRemoving`
  handler) never ran. Best-effort pcall: works in Studio / server
  context, silently no-ops on client executors.
- **Removed the misleading parallel-Luau probe.** 1.9.15-1.9.19 had a
  module-load probe that did `pcall(task.desynchronize); pcall(task.
  synchronize)` and considered the absence of a thrown error as proof
  that parallel Luau worked. It doesn't: Roblox just prints a warning
  (`task.synchronize() should only be called from a script that is a
  descendant of an Actor`) and treats the thread as still synchronized.
  The pcall returns success either way. So
  `[ROCORDER] parallel Luau available` was a lie. Removed the probe
  and its `_desyncSafe` / `_syncSafe` helpers (already unused since
  1.9.17). The Actor scaffold (`_G.ROCORDER_ACTOR_OK`) is the single
  source of truth for whether parallel extraction is actually live.

## 1.9.19-alpha — 2026-06-01

- **Extractor backend logged at recording START.** A new line in the
  debug log right after `START tickRate=...`:
  - `EXTRACTOR backend=actor-parallel` when the 1.9.18 Actor scaffold
    is live.
  - `EXTRACTOR backend=serial (actor probe failed: <reason>)` when the
    serial fallback is active.
  Means you no longer need to read the Roblox dev console (F9) to tell
  which path is running — the .debug.log captures it for every clip.

## 1.9.18-alpha — 2026-06-01

Real Actor + Script scaffold for parallel extraction. Where 1.9.15 had
the worker coroutine call `task.desynchronize` directly (Roblox's
editable APIs refused), this version creates an actual Roblox `Actor`
instance with a `LocalScript` inside it. Scripts under an Actor have
true parallel context, and the editable APIs accept them.

- **Scaffold setup at module load** (under `_G` so it survives reloads):
  - `Actor` named `_ROCORDER_ExtractorActor` parented to `workspace`
  - 3 `BindableEvent`s under the actor: `Job`, `Result`, `Ready`
  - `LocalScript` whose `Source` is set to a worker that listens on
    `Job`, runs `Create*Async` + read methods in desync, posts back
    on `Result`
- **Probe before trusting it**: scaffold writes the source, verifies the
  write stuck by reading it back, parents the script to start it,
  waits up to 2 s for a `Ready` signal, sends a `ping` job, waits up
  to 2 s for a `pong`. Sets `_G.ROCORDER_ACTOR_OK = true` only if the
  full round-trip works.
- **Fast path in `extractMeshFromPart` / `extractImageFromContent`**:
  when `ROCORDER_ACTOR_OK`, dispatch the job to the actor and use the
  result directly. On any actor failure (timeout, error in the worker,
  unexpected data), silently fall through to the existing serial
  extraction path — so a bad job can't break the recorder.
- **Console output** at script load tells you exactly which path is
  active:
  - `Actor scaffold installed and ping round-trip succeeded` → parallel
    extraction live. Main-thread stalls during extraction should
    largely disappear.
  - `Actor scaffold unavailable: Script.Source write …` → executor
    didn't let us set Source. Falls back to serial.
  - `Actor scaffold unavailable: ping timed out …` → Source was set
    but the worker isn't responding. Falls back to serial.

This is the architectural fix the 1.9.15-1.9.17 attempts were missing
— a real Actor parent for the worker script, not just a desynced
coroutine. Whether it actually works depends on Xeno allowing
`Script.Source` writes (most executors do).

## 1.9.17-alpha — 2026-06-01

Backed out the parallel-Luau extraction path. Roblox's client-side
editable APIs are more restrictive than docs implied: not just
`CreateEditable*Async` but also `EditableMesh:GetVertices` (and
presumably every other editable read method) refuse parallel context:

```
EXTRACT mesh ... FAILED — Function EditableMesh.GetVertices is
not safe to call in parallel
```

1.9.16's log showed every mesh failing extraction at GetVertices and
falling through to HTTP — which gave us raw mesh-format files, not
the structured `.geom.json` the importer wants. "0 stalls" was hollow
— we'd silently lost mesh extraction.

- **`_processOne` no longer desyncs.** Reverted to the 1.9.14 cascade:
  serial main-thread extraction, paced via `paceExtractor`. The 160 ms
  stalls during big-mesh extraction are back, but mesh extraction
  itself works again.
- **`extractMeshFromPart` / `extractImageFromContent` no longer
  internally sync.** The 1.9.16 `_syncSafe / _desyncSafe` wrappers
  around `Create*Async` are gone since the caller never desyncs.
- **Probe still runs at module load** — its result is informational,
  printed once. Useful diagnostic if Roblox loosens the parallel
  restrictions in a future version.

Net for the user: identical behavior to 1.9.14 (the last known-good
extractor). Future paths to eliminate the 160 ms stalls now require
genuine Actor scaffolding — out of scope without executor-specific
Source modification.

## 1.9.16-alpha — 2026-06-01

Recovers from the 1.9.15 regression. The parallel-Luau probe succeeded,
but Roblox explicitly refuses `CreateEditableMeshAsync` and
`CreateEditableImageAsync` in parallel context:

```
CreateEditableMeshAsync: Function AssetService.CreateEditableMeshAsync
is not safe to call in parallel
```

The 1.9.15 log showed most mesh + image extractions failing with that
error before fall-through to HTTP fallback (which thankfully rescued
many of them — but inefficiently and with stalls).

- **Sync briefly around the Create*Async calls only.** Inside
  `extractMeshFromPart` and `extractImageFromContent`, we now
  `_syncSafe()` just before the `CreateEditableMeshAsync` /
  `CreateEditableImageAsync` call, then `_desyncSafe()` right after.
  The Create*Async itself runs on the main thread (still blocks ~100 ms
  for big assets — can't help that), but everything else (per-vertex
  loops, GetFaces, ReadPixelsBuffer, JSON encode) continues to run in
  parallel.
- **Net win expected**: instead of one ~160 ms main-thread block per
  asset, we get one ~100 ms block (the unavoidable Create*Async load
  time) plus ~50-100 ms of work that happens off the main thread —
  invisible. Reduces stall band from ~160 ms to ~100 ms, eliminates
  the post-create-vert-loop chunk of main-thread time.

## 1.9.15-alpha — 2026-06-01

Experimental: parallel-Luau extraction to eliminate the remaining
160 ms stutter band.

- **Problem**: 1.9.14's log showed all remaining stalls were uniform
  ~160 ms, caused by `CreateEditableMeshAsync` /
  `CreateEditableImageAsync` blocking the main game thread during their
  initial asset load. These are C-bound API calls we can't pace inside.
- **Theory**: `task.desynchronize()` puts the calling thread on a
  worker VM thread; heavy API calls there don't stall the main thread.
  Officially requires the script to be parented to an `Actor`, but
  executors sometimes relax this requirement.
- **Probe at module load**: spawns a 1 s-bounded coroutine that tries
  `task.desynchronize(); task.synchronize()`. Prints which world we're
  in:
  - `parallel Luau available — extractor will desync around heavy API
    calls to keep main thread smooth` → success path active.
  - `parallel Luau unavailable: <error>` → probe failed, behavior
    identical to 1.9.14.
- **`_processOne` cascade** wraps the extraction block in
  `_desyncSafe` / `_syncSafe`. Synchronizes BEFORE any executor file
  I/O (`writefile`), HTTP request, or game-state introspection
  (`Players:GetPlayerByUserId`). Exception-safe — the resync runs even
  if extraction errors so the worker can't get stuck desynchronized.
- **Failure mode is silent and clean**. If `task.desynchronize` errors
  at runtime even after probe succeeded, the per-call pcall catches it
  and that single entry just runs in serial. Worker continues.

If this works in your executor, the ~160 ms stalls during extraction
should disappear entirely — the heavy API calls happen off the main
thread. Check the print at script load to see which mode you're in.

## 1.9.14-alpha — 2026-06-01

The 1.9.13 Decal-route experiment didn't work. Backed out so we don't
waste 0.3 s per clothing failure on a doomed `PreloadAsync`.

- **Reason it failed**: `Content.fromObject` exists on this Roblox
  build but only accepts `EditableImage` / `EditableMesh` instances —
  not Decals or any other Instance type. Debug log showed:
  `Content.fromObject failed: invalid argument #1 to 'fromObject'
  (Object expected, got table)` on every attempt. The trick is
  chicken-and-egg: we'd need to already have an EditableImage to
  wrap, which is what we're trying to create.
- **Decal-route step removed from `_processOne` cascade**. Image
  entries that the direct path doesn't handle now go straight to HTTP
  fallback as in 1.9.12 and earlier — no 0.3 s wasted per failure.
- **`_extractImageViaDecal` kept in source** as a comment-anchored
  record of what we tried, in case Roblox extends `fromObject` later.

Stutters: 1.9.13's log showed 24 stalls in 47 s, all uniform 160 ms
(was 17 in 49 s with one 320 ms outlier). The fail-fast HTTP and
adaptive-pace fixes worked — the 320 ms outlier is gone. What's left
is `CreateEditableMeshAsync` / `CreateEditableImageAsync` blocking
the main thread during their initial asset load. We can't pace inside
those C-bound API calls. The remaining options to eliminate that
final stall band are:

1. **Parallel-Luau extractor**: move the worker coroutine into an
   `Actor` so its API calls don't block the main thread. Substantial
   restructure of the queue worker. Right architectural fix.
2. **Accept current performance** and move to the next backlog item
   (per-player include/exclude filter, then rig revisions).

## 1.9.13-alpha — 2026-06-01

Experimental "Decal route" for clothing template extraction.

- **The bytes ARE loaded on the client** when a player is wearing a
  clothing template — they have to be, the engine renders them every
  frame. The problem was never byte availability; it was that
  `AssetService:CreateEditableImageAsync` rejects clothing asset IDs
  by content-type ("ShirtTemplate" / "PantsTemplate", not "Image").
- The new `_extractImageViaDecal` helper creates a hidden anchored
  `Part` (transparency 1, well underground), parents a `Decal` to it
  with `Texture` set to the failing URL, runs
  `ContentProvider:PreloadAsync` to ensure the engine has loaded the
  texture, then calls `Content.fromObject(decal)` and feeds the
  resulting `Content` to `CreateEditableImageAsync`. Theory: the
  content-type check fires on URL fetch, not on already-loaded engine
  bytes wrapped via `fromObject`. **May or may not work** depending
  on how Roblox's API revision implements the check.
- Wired as step 2 in `_processOne`'s cascade (after direct extract,
  before HTTP fallback). Image entries that the direct path didn't
  handle — including every clothing template — now get one more try
  before HTTP. On success the debug log shows `via Decal route`. On
  any failure (PreloadAsync timeout 5 s, `Content.fromObject` not in
  this Roblox build, CreateEditableImageAsync still rejecting) the
  fallback to HTTP is silent and unchanged.
- Hidden host folder `_ROCORDER_DecalHost` lives under `workspace`.
  Reused across script reloads so we don't leak orphan folders.

## 1.9.12-alpha — 2026-06-01

Three more performance/correctness fixes from the latest log analysis:

- **Adaptive `paceExtractor` recovery yield.** When a single chunk takes
  >30 ms (a tell-tale sign we just returned from a heavy Roblox API call
  we can't pace inside — `CreateEditableMeshAsync`,
  `CreateEditableImageAsync`, a big `ReadPixelsBuffer`), the pacer now
  yields **three** frames instead of one. Single-frame yields after a
  150 ms hitch leave the game only ~7 ms (at 144 fps) to render before
  the next chunk slams in — three frames give it ~20 ms, enough for a
  clean render. This is the dominant remaining cause of small stutters.
- **HTTP fallback fails fast on 401/403.** A clothing template that
  401s from `assetdelivery v1` will also 401 from `assetdelivery v2`
  (both check the same auth). The previous "try all endpoints × 2
  attempts × 0.8 s backoff" wasted 1-2 s per inaccessible asset and
  contributed visible stalls. Now: on the first 401/403 we break out
  of both endpoint and retry loops. 429 (rate-limit) and 5xx still
  retry as before.
- **"Player left" label now requires the player to have actually left.**
  Previously the tag fired whenever `_findLivePartRef` returned nil —
  even when the player was still in the game and just had their tool/
  accessory part destroyed. Now distinguished:
  - `(part instance destroyed — tool unequipped / accessory removed /
    script deleted)` when the owner is still in `Players:GetPlayers()`.
  - `(player left before extraction)` only when no owner remains.
  The `missed` per-player stat now reflects true disconnects only.

## 1.9.11-alpha — 2026-06-01

- **Mesh JSON encode is now manual & paced internally.**
  `HttpService:JSONEncode` of a 30 000-number array (the verts list for a
  10 k-vert mesh) is unbreakable C code that blocks for 20-40 ms. The
  outer-chunk pacing introduced in 1.9.9 couldn't help — pacing AROUND a
  20 ms op leaves the 20 ms hit intact. New `_encodeNumberArrayPaced`
  does the encode in a Lua loop with `paceExtractor()` every 1000
  elements, cutting each subarray encode into ~1 ms slices. `tostring`
  on a Roblox float produces JSON-valid number literals, so output bytes
  remain importer-compatible. Expected effect: small (~30-100 ms)
  stutters during mesh extraction also disappear.
- **Failure label no longer wrongly accuses player of leaving.** The
  fallback in `_processOne` printed `(player left before extraction)`
  whenever no live partRef existed — but clothing templates
  (Shirt/Pants) enqueue with `partInst = nil` by design, because
  `CreateEditableImageAsync` rejects clothing IDs. So clothing
  failures (off-sale UGC, private, restricted assets) were misattributed
  as the player leaving. Now distinguished:
  - `(asset not publicly accessible — likely off-sale / private
    clothing / restricted UGC)` for never-had-a-partInst entries.
  - `(player left before extraction)` only when an entry HAD a partRef
    and lost it.
  - No tag for "tried both paths, both failed for a generic reason".
  The `missed` stat (shown in the UI as "of which N missed: player
  left") now reflects actual player-leave events only.

## 1.9.10-alpha — 2026-06-01

Fixes the residual ~1 Hz stutter the user reported even after assets had
finished downloading.

- **Asset rescan settles after 3 quiet scans.** The 1 Hz
  `_rescanExistingAssets` sweep (added in 1.9.8 to catch avatar mesh
  content that streamed in after ENSURE) was running forever for every
  tracked player. Each call invokes `partInfo()` on every ref —
  ~15 pcall'd property reads per part — so 4 players × 20 parts ×
  15 pcalls ≈ 1200 pcalls per second of pure idle overhead, manifesting
  as a ~1 Hz hitch. The rescan now sets `entry.rescanSettled = true`
  after 3 consecutive scans found no new content, and skips entirely
  thereafter. Typical case: 3 s of low-cost scans, then zero overhead.
- **Settled flag resets on respawn.** When `_rebuildRefs` runs after a
  Character swap (death + respawn), `rescanSettled` is cleared so newly-
  attached parts whose mesh content arrives late get caught again.
- One-line settle log: `uid=X asset rescan settled (no new content for
  3 consecutive scans)` — visible per player in the debug log if you
  want to confirm the flag is firing.

## 1.9.9-alpha — 2026-05-31

Cuts the dominant remaining source of in-game stutter during extraction.

- **`paceExtractor()` is now called on every iteration** of the mesh
  vertex + face loops, not every 100. The helper short-circuits in ~1 µs
  when the budget isn't spent, so the extra calls are nearly free — and
  the old "every 100" gate let chunks accumulate ~200 ms of EditableMesh
  API work before the pace check could fire. That was the cause of the
  recurring ~200 ms heartbeat stalls observed during 500+ KB mesh
  extractions.
- **Mesh JSON encode is now chunked**. `HttpService:JSONEncode` is
  synchronous and blocks for 50-100 ms on a 500 KB mesh blob — a
  frame-killer on its own. New `_encodeGeomChunked` builds the JSON in
  four pieces (verts / uvs / normals / faces) with `paceExtractor()`
  between each, spreading the encode across 2-4 frames.
- **Legacy ASSET DOWNLOAD pass now respects `EXTRACTED[id]`** as a cache
  signal. Previously, the queue worker's HTTP fallback would save a
  clothing template to `<id>` (bare bin), then the legacy pass at Stop
  would re-fetch and re-save the same id — wasting one HTTP round-trip
  per clothing template that hit the fallback path. The inline cache
  check now hits the in-session flag first.

## 1.9.8-alpha — 2026-05-31

Late-joining players and mid-recording equips are now visible to the live
extractor + UI.

- **Mid-recording equips enqueue assets.** When a tool/accessory is equipped
  mid-recording, `Tracker:_appendNewParts` correctly appended the new part
  to the rig but never called `enqueuePartAssets` for it. Its mesh/texture
  had to be rescued by the end-of-recording legacy HTTP pass — which meant
  the live extractor UI showed no activity for the new accessory until
  recording stopped. Fixed by enqueuing inline when the part is appended.
- **Late-arriving mesh content is now caught.** Roblox streams an avatar
  in stages: skeleton + Motor6Ds first, mesh content second (SpecialMesh
  children attach, MeshPart fields populate). A player joining
  mid-recording would often capture with `shape=Block` parts and no
  `meshId` — then ~1 second later the engine fills in the FileMesh. The
  initial `partInfo` snapshot was frozen, so nothing noticed and no assets
  ever queued. New `Tracker:_rescanExistingAssets` reruns `partInfo` on
  each ref during the throttled (~1 Hz) sweep and enqueues any newly
  available asset ids. `_enqueueAsset` already dedupes by `EXTRACTED` +
  `Q.byId`, so the rescan is a no-op for assets we've already seen.
- **`entry.displayName` is now stored on Tracker entry** so `_appendNewParts`
  and `_rescanExistingAssets` can label per-player stats without re-looking-
  up the player.

## 1.9.7-alpha — 2026-05-31

Instant Replay no longer fills disk with assets from people who joined,
left, and never made it into a saved clip.

- **IR cache pruning**: a background scanner runs every 3 s while IR is on
  and no normal recording session is active. For each known asset id, it
  checks whether any owning player was seen within (IR_BUFFER_SEC + 5 s).
  If not — they've fallen out of the rolling buffer — every form of the
  file (`.geom.json` / `.rgba` / bare bin) is deleted and the id is
  forgotten. Logged as `IR cache: evicted N stale asset(s)` to the debug
  file when it happens.
- **Saved recordings are protected**: the scanner first builds a "kept"
  set of asset ids referenced by any `.rig.json` already on disk and
  never evicts those. The `ROCORDER/assets/` folder is shared across all
  recordings, so an id used by an older saved clip must not be deleted
  just because the original owner has left the live game.
- **Save-time race protection**: `SaveReplay` now sets a
  `_G.ROCORDER_SAVE_IN_PROGRESS` flag for the duration of the save call;
  the eviction scanner skips while it's held. Save body is wrapped in
  a pcall so the flag is always cleared even on a throw.
- **`ASSET_OWNERS` persistent map**: a new `{[id] = {[uid] = true}}` table
  lives under `_G` and survives the queue worker finishing a single
  asset. The previous `Q.byId[id].owners` was cleared as soon as the
  asset extracted, so the scanner had no way to know who originally
  needed it.

## 1.9.6-alpha — 2026-05-31

Asset extraction no longer stutters the game. Trade-off: extraction is
slower in wall-clock (often 2-3x), but the game stays smooth.

- **Frame-rate-aware pacing**: a Heartbeat-sampled frame-delta tracker
  drives a `paceExtractor()` helper that yields based on the game's
  *actual* current frame rate, not a fixed chunk size. Slices are capped
  at ~3 ms; if the game drops below 45 fps, the extractor yields two
  full frames before doing anything else.
- **Image extraction is now strip-based**: a 1024×1024 RGBA8 texture is
  4 MB. The previous `ReadPixelsBuffer(0, fullSize)` pulled that atomically
  — a single ~30-50 ms frame stall, visible as a hitch. We now read in
  ~64 KB row strips, pacing between strips.
- **Mesh extraction pacing tightened**: was yielding every 500 verts /
  500 faces (fixed), now paces every 100 with the budget-aware helper.
- **HTTP fallback retries once after 0.8 s** on failure. Clothing
  templates (Shirt.ShirtTemplate, Pants.PantsTemplate) MUST go through
  HTTP — `AssetService:CreateEditableImageAsync` rejects clothing-template
  asset IDs and the engine has no public read-back API for them. The
  Roblox CDN does serve them publicly though, and the retry handles the
  occasional 429 rate-limit during dense join bursts.
- **`_isCached` now also checks the in-session EXTRACTED flag**, not just
  the filesystem. This kills a tiny race where the legacy `downloadAssets`
  pass would re-fetch an asset the queue worker had just written but not
  yet flushed.

## 1.9.5-alpha — 2026-05-31

Fixes spurious "couldn't be fetched" failures for clothing templates (shirts
and pants).

- **The queue worker's HTTP fallback was throwing on every invocation**: it
  called `looksLikeAsset`, which was defined as a local nested inside the
  legacy `downloadAssets` pass much later in the file. From the worker's
  scope it was `nil`, so the call raised "attempt to call a nil value", got
  caught by the worker's outer pcall, and the entry was marked failed even
  though the same asset would download cleanly seconds later when the
  legacy pass ran. `looksLikeAsset` is now hoisted to module scope, so both
  paths see the same implementation.
- This was hitting shirt/pants templates specifically because
  `AssetService:CreateEditableImageAsync` doesn't accept clothing-template
  asset IDs — the extractor correctly fell through to HTTP, where the bug
  lived. Mesh-part textures still extracted fine and weren't affected.

## 1.9.4-alpha — 2026-05-31

- **Record tab is now scrollable.** When the Assets panel's per-player list
  grew, the bottom of the panel collided with the footer hotkey bar and you
  couldn't see the full status (or scroll to see more players). The Record
  view now uses a `ScrollingFrame` with `AutomaticCanvasSize`, same pattern
  the Settings tab already used. Content of any height is now reachable.

## 1.9.3-alpha — 2026-05-31

The "stuck at 31/39" report turned out to be a **UI bug**, not a worker bug.
Disk had 37 .geom.json + 31 .rgba files; the worker had drained the queue
just fine. 31 succeeded + 8 failed (player-left-before-extraction) = 39 seen.
The old headline "31 / 39 extracted" implied 8 were pending; really they were
already finished-but-failed.

- **Headline now distinguishes states explicitly**:
  - `extracting <kind> <id> (player)   (N done · N failed · N queued)` when
    actively processing
  - `N in queue (N done · N failed)` when waiting for the worker
  - `complete: N extracted · N couldn't be fetched (player left or asset
    permission-locked)` when totally finished with some failures
  - `complete: all N extracted` when totally finished with no failures
- **Progress bar now fills to `(done + failed) / total`** instead of just
  `done / total`. A failed item isn't pending — we won't try it again — so
  it should count toward the bar.
- **Stats line spells out the failure type**: `done N · failed N (of which M
  missed: player left) · queued N · worker tick K (Xs ago)`. The "missed"
  count is the subset of failures specifically caused by the player leaving
  before extraction, which is the most common cause and worth flagging.

Worker behavior unchanged. The watchdog and outer-pcall robustness from
1.9.2 stay in place.

## 1.9.2-alpha — 2026-05-31

User reported the worker still stalling at 144 fps, ruling out my frame-
health theory entirely. The fact that it stopped processing means something
is killing the coroutine. This release makes the worker basically
impossible to kill, and visible when it tries.

- **Outer pcall** around the entire iteration body. Anything inside (queue
  manipulation, perPlayer updates, anything) gets caught and the loop
  continues.
- **Watchdog coroutine** — wakes every 3 seconds, checks `Q.lastIterationAt`
  against `os.clock()`. If the queue has items but the worker hasn't ticked
  in > 5 seconds, respawn it. Self-exits when its `Q.watchdogVersion` is
  bumped so reloads don't accumulate watchdogs.
- **Worker prints to system console** on start and exit, with a version
  number — so "did the worker actually start?" is answerable by opening F9.
- **UI surfaces worker health.** Stats line now shows `worker tick N (X.Xs
  ago)`; if the worker has been silent for > 5 seconds with queue items,
  the headline gains ` — WORKER SILENT Xs` in red-ish wording so we can see
  the death without reading a debug log.

If your queue still hangs at "9 / 36", the new UI will tell us instantly
which of three things is true:
1. Worker tick count climbing → it's running, just slow
2. Worker tick frozen but watchdog warning fires → death + respawn loop
3. Worker tick 0 forever → worker never started in the first place

## 1.9.1-alpha — 2026-05-31

The 1.9.0 worker got stuck — debug log showed 9 extractions in the first 7s
then 26 seconds of silence even with 27 items still queued. Two real bugs.

- **Drop the frame-health gate.** The "only process when last heartbeat dt
  < 40ms" rule was too strict for any busy Roblox game. Many games sit at
  20–25fps (40–50ms/frame) under normal load, which the worker read as
  "always too busy" and never resumed. Politeness now comes entirely from
  the mid-mesh `task.wait()` (already added in 1.9.0) and a single
  `task.wait()` between entries. Throughput stays smooth and the queue
  actually drains.
- **Wrap `_processOne` in pcall.** If an extraction errored deep inside
  EditableMesh / `buffer.tostring` / `writefile`, the worker coroutine died
  silently and never recovered for the rest of the script session. Now the
  error is caught, the entry is marked failed, and the loop continues.

Expected effect: extraction completes for every newly-seen asset within
a few seconds of seeing the player, regardless of game framerate. UI
progress will tick steadily.

## 1.9.0-alpha — 2026-05-31

Reworked extractor for sustained Instant Replay sessions + new Assets status
panel in the Record tab. The 1.8.x extractor spawned a coroutine per player
that did all of their assets in a burst, producing 0.4–1.5s stutters every
time someone joined. Bad for hour-long IR. Now there's a single global
queue-driven worker that paces itself by frame health.

- **One global extractor coroutine.** Per-player `Tracker:ensure` no longer
  spawns its own coroutine — it just enqueues asset IDs. The single worker
  pops one entry at a time and only proceeds when the last heartbeat dt
  was healthy (< 40ms ≈ 25fps). On a busy frame it backs off 150ms and
  retries. Result: extraction work fills the idle time the game wasn't
  using, instead of competing with rendering.
- **Mid-mesh yielding.** `extractMeshFromPart` now `task.wait()`s every 500
  vertices and every 500 faces, so a 5000-vertex Rthro mesh becomes ten
  ~16ms chunks instead of one ~250ms stall.
- **Multi-partRef per asset for resilience.** If 3 players have the same
  hat, we still extract once but remember all 3 part instances. If player A
  leaves before we get to it, we use B's or C's. If everyone with that
  asset has left, the worker falls back to an authenticated HTTP fetch.
- **Player-left handling.** `Players.PlayerRemoving` flags the player's
  perPlayer stats with `leftAt` so the UI can show "left — N missed" for
  anyone whose assets we couldn't catch in time.
- **Assets status panel in the Record tab.** New section under the IR row,
  always visible. Shows:
  - Headline: `47 / 53 extracted — extracting mesh 12345 (lilia)`
  - Progress bar
  - Stats line: `queued N · done N · failed N · missed N`
  - Per-player list (sorted by most recent activity, top 8): name +
    `done/total` + status icon (✓ complete, … in progress, ← left,
    ⚠ left with misses)
  Updates every 200ms via the existing status loop.
- Extraction events still log to the active session's `.debug.log` (via
  `_G.ROCORDER_CURRENT_DBG` set in Start, cleared in Stop), so the per-
  asset `EXTRACT mesh X OK` lines you've seen still land in the right file.

The Blender importer still doesn't read `.geom.json` / `.rgba`. That's the
next big commit (1.10.0).

## 1.8.1-alpha — 2026-05-31

The 1.8.0 log showed the extractor catching essentially everything except
the **7 clothing assets** (Shirt/Pants templates) because those live on the
Shirt/Pants instances, not on parts.

- **Clothing extraction.** `extractClothingAssets(clothing, dbg)` walks
  `Shirt.ShirtTemplate`, `Pants.PantsTemplate`, `ShirtGraphic.Graphic` and
  feeds each through the existing `EditableImage` path. Called once per
  player at the end of the per-player extraction coroutine.
- Refactored the per-part image walk into a small helper `_extractImageRef`
  so the same dedup + write logic is used for clothing and decals.

Expected effect in the next debug log: those 7 "rejected via HttpGet" lines
should disappear and become `EXTRACT image <id> OK` entries instead.

## 1.8.0-alpha — 2026-05-31

Pivot from "ask the CDN for the file" to "ask the engine for the geometry it
already loaded." This is the architectural fix for the 21/44-failed wall —
EditableMesh / EditableImage work for assets the CDN refuses because the
engine ALREADY has the bytes parsed in memory. Recorder side this commit;
Blender import support next.

- **In-engine asset extraction.** New `extractMeshFromPart()` uses
  `AssetService:CreateEditableMeshAsync(part.MeshContent)` to pull verts /
  uvs / normals / faces straight from the engine. Works for any MeshPart
  currently in the workspace, regardless of asset permission gating, because
  Roblox grants `EditableMesh` access whenever the part is actively rendering.
- **Image extraction.** `extractImageFromContent()` uses
  `AssetService:CreateEditableImageAsync()` + `ReadPixelsBuffer` to dump raw
  RGBA8 bytes. No PNG encode (we'd need a library); the Blender side reads
  the small text header (`ROCORDER-RGBA8\n<w>\n<h>\n` + bytes) and converts.
- **Storage**: `ROCORDER/assets/<id>.geom.json` (geometry, JSON) and
  `<id>.rgba` (raw pixels). Hash-keyed by asset ID so the same accessory
  shared across players is extracted once. Survives across recordings.
- **Background extraction.** Triggered from `Tracker:ensure` the first time
  a player is seen — runs in a `task.spawn` coroutine with `task.wait()`
  between assets so the game stays smooth and extractions survive Stop.
- **HTTP downloader stays as fallback.** Anything the extractor couldn't
  get (extremely rare — the API really does allow restricted-UGC access for
  parts you can see) falls through to the existing v1/v2/cdn HTTP chain.
  The downloader now skips assets the extractor already cached, so the
  failure tally only counts the assets that truly can't be reached.
- **Importer support for `.geom.json` / `.rgba` is NOT in this commit** —
  it's the next one. For now the assets/ folder will fill with files
  Blender can't yet read; full pipeline lands in 1.8.1 or 1.9.0.

## 1.7.2-alpha — 2026-05-31

Three real bugs caught from a single debug log.

- **Fix: dual asset download.** The log showed `ASSET DOWNLOAD start` twice
  with two different message formats (one 1.7.0 wording, one 1.7.1) and
  every asset downloaded twice. A re-loaded recorder's reload-guard
  `Stop()` was racing the user's F8 Stop, both kicking off the asset
  coroutine in parallel. `_downloadAssets` now uses a `_G` flag as a
  concurrency guard and refuses to start while one is already running.
- **Fix: `DIAG:` was invisible on failure.** The 1.7.1 diagnostic was
  nested inside the success branch, so when `getcustomasset` returned
  `nil` / wrong type / errored, the log showed nothing — defeating the
  whole point. The DIAG now ALWAYS prints on the first call (success,
  empty, wrong-type, or `pcall` error) so we can finally see what the
  executor does. A `SUCCESS via ... readfile('...')` line also prints
  when a candidate path works, so the winning shape is auditable.
- **Reload-guard visibility.** The reload guard now prints which
  previous-version instance it tore down, so "did the new version load?"
  is answerable from the system console without guessing.

Patch bump 1.7.1 → 1.7.2-alpha.

## 1.7.1-alpha — 2026-05-31

1.7.0 added `getcustomasset` support but the next log showed `via
getcustomasset` never appearing — Xeno returns a path my `readfile` shapes
didn't match, and I was guessing without proof. This release stops guessing.

- **Diagnose what `getcustomasset` actually returns.** The recorder now logs
  the FIRST `getcustomasset`/`getsynasset` return value verbatim (`DIAG: ...`)
  so we can see exactly what path Xeno hands back, and tries every common
  shape (`rbxasset://...` as-is, prefix-stripped, `asset_<id>.bin`, bare id)
  before giving up.
- **Probe more readers.** Added `readasset` and an `Xeno.getAssetBytes`
  hook; the startup line now reports availability of every reader name so
  we know what this executor exposes.

Patch bump 1.7.0 → 1.7.1-alpha (diagnostics + extra probes, same external
behavior).

## 1.7.0-alpha — 2026-05-31

The 1.6.3 log showed the validator + 4-endpoint fallback got 13/25 assets
saved — but `via contentProvider` never appeared in the log, meaning the
in-memory path wasn't actually being used. Also showed `getcustomasset=yes`
on Xeno. Two real changes:

- **In-memory asset fetch actually works now.** The recorder used to call
  `getcustomasset` and try `readfile()` on the returned path verbatim, which
  failed silently. It now (a) tries `readcustomasset` first (a direct
  bytes-getter some forks expose), then (b) tries `getcustomasset`/`getsynasset`
  and feeds the returned path to `readfile` with the `rbxasset://` prefix
  stripped (which is the executor-workspace path). Every success logs
  `via getcustomasset` / `via readcustomasset` so the path is auditable.
- **Manual-drop workflow for unfetchable assets.** When the executor *and*
  every HTTP endpoint still 401, those assets are genuinely beyond the
  recorder's reach (the asset's permissions exclude even the player). The
  recorder now writes `ROCORDER/assets/_missing.txt` listing every such ID.
  Drop a file named exactly `<id>` (or `<id>.mesh` / `<id>.png`) into
  `ROCORDER/assets/` — the importer's local-first lookup picks it up
  automatically. The importer's first log section now echoes the missing-IDs
  list at the top so it's obvious what's outstanding.

Minor bump per CLAUDE.md (new fetch path + new manifest file + new manual
workflow).

## 1.6.3-alpha — 2026-05-31

Logs from 1.6.2 confirmed the validator works (30 error-page bodies caught
and rejected instead of saved-as-meshes) but also showed the executor's
plain HTTP gets 401 on most modern UGC. So we now go through the path the
*client* uses — the asset bytes are already in memory, the CDN URL just
won't serve them on a raw GET.

- **ContentProvider / `getcustomasset` first.** Before any HTTP, the
  recorder tries the executor's `getcustomasset` (Xeno, Synapse, etc.),
  which returns the asset the client already has loaded. This works for
  any asset currently visible in-game — including UGC the CDN refuses.
- **Multi-endpoint HTTP fallback with proper headers.** If the in-memory
  copy isn't accessible, the HTTP fallback now sends a `User-Agent` +
  `Roblox-Place-Id` (modern Roblox CDN checks these) and walks v1 → v2 →
  `c0.rbxcdn.com` → `t0.rbxcdn.com` instead of giving up on one URL.
- **Source logging.** Each saved asset records which path succeeded
  (`contentProvider`, `assetdelivery.roblox.com`, `rbxcdn.com`, `HttpGet`)
  and each failure lists the status per endpoint, so the next log makes
  it unambiguous where the wall is. The startup line also reports
  `getcustomasset=yes/no` so we know whether the in-memory path is
  available on your executor at all.

## 1.6.2-alpha — 2026-05-31

Two bugs found from field logs — both made characters import wrong.

- **Fix: error pages saved as assets.** When `syn.request` returned 401 for a
  restricted asset, the recorder fell back to `game:HttpGet`, which returns the
  401 error *text* as a normal string — and the recorder saved that as the mesh
  file. The importer then "found" the local file, saw it wasn't a mesh, and
  *silently* fell back to a box (this is why girly mesh limbs / held items came
  in as boxes). The recorder now **validates** downloaded bytes (real meshes
  start with `version `, images have a known magic) and rejects error pages,
  and it **re-validates already-cached files** so the garbage saved by 1.6.0/
  1.6.1 gets replaced. The importer now **logs** a non-mesh local file instead
  of silently boxing it.
- **Fix: stale players in the rig.** The tracker persists across recordings
  (for Instant Replay), so a recording's `.rig.json` could include a player
  from an earlier session who has no frames in this `.rec` — importing as a
  frozen pile of boxes at the origin. The rig is now filtered to players
  actually seen during this recording (and clips to players in the buffered
  window).

After updating: re-record so the recorder re-downloads the real meshes (it
self-heals the stale `ROCORDER/assets` files), then re-import.

## 1.6.1-alpha — 2026-05-31

Executor asset download confirmed working (0 auth fails, all assets fetched
locally). Follow-up mesh-parser fix:

- **Fix: v3 mesh parsing** — the v3 header has a `sizeof_LOD` `u16` field that
  the parser skipped, so `numVerts`/`numFaces` were read from the wrong offsets
  and real v3 meshes blew past the buffer (`unpack_from requires a buffer of
  at least …`) and fell back to a box. Header now read correctly (16 bytes:
  sizeof, cbVertex, cbFace, sizeof_LOD, numLODs, numVerts, numFaces).
- LOD face-slicing in v3 and v4 is now range-checked before use, so a bad LOD
  table can't truncate or corrupt the face list.

## 1.6.0-alpha — 2026-05-31

Executor-side asset download — the real fix for "everything is a box". Import
logs proved that Roblox's CDN returns **401 even with a valid cookie** in
Blender (it gates raw downloads to genuine client sessions). So the executor,
which already has these assets loaded in an authenticated session, now
downloads them itself.

- **Recorder: Download Assets** (new Capture setting, default on). At Stop (and
  after saving an instant-replay clip) the recorder collects every mesh /
  texture / color-map / decal / clothing id the characters use and downloads
  them into `ROCORDER/assets/<id>` using the executor's HTTP (`syn.request` /
  `http.request` / `request` / … with a `game:HttpGet` fallback). Runs in a
  coroutine so it never hitches the game; progress is shown via notifications
  and logged to the `.debug.log`.
- **Importer: local assets first.** The importer now looks for the recorder's
  `ROCORDER/assets/` folder next to the `.rec` and uses those files directly —
  no network, no 401. It still falls back to anonymous + v2 + cookie download
  for anything not pre-downloaded. The asset summary now reports
  `local / downloaded / cache / fails`.
- **Better 401 diagnosis** — the importer logs the actual 401 response body
  once (so we can tell "auth required" from "no permission"), and the
  end-of-import guidance now points at the recorder's Download Assets option
  rather than the cookie.

Workflow: re-record with Download Assets on, then import the `.rec` from inside
`ROCORDER/` (so `assets/` sits beside it). Keep that folder with the `.rec` if
you move it.

## 1.5.1-alpha — 2026-05-31

Diagnosed from import logs: modern Roblox assets return **401 Unauthorized**
to anonymous downloads (only old/public assets serve without auth), and a
half-loaded character could be captured with no joints.

- **Asset auth** — the importer no longer retries 3× on a 401/403 (pointless,
  and it spammed the log). On an auth failure it now tries the authenticated
  **v2 CDN-location** flow, and if assets still fail it prints a clear
  one-line instruction (and a Blender popup) to paste your `.ROBLOSECURITY`
  cookie and re-import. Old/public assets still download without a cookie.
  The asset summary now reports an explicit `auth/401` count.
- **Fix: half-loaded rig** — the recorder now waits until a character actually
  has its Motor6D joints (with a 2s grace fallback) before capturing its rig.
  Previously a player seen mid-spawn could be captured with `joints=0`, which
  made every part pile at the origin. This also removes the early
  "got N parts" frames from such players.
- The "wrong part count" import-log line is reworded — parts that appear later
  (e.g. a tool you equip mid-recording) are normal, not corruption.

If a mesh/texture is a box after this, check the `.import.log`: `class=Part`
means it's a classic block (correct — needs clothing textures, still WIP);
`auth/401` means provide your cookie; a real parse error is logged per asset.

## 1.5.0-alpha — 2026-05-31

Separate per-part objects, classic faces/decals, and clothing capture —
addressing the "merged mesh / cube heads / missing faces" feedback. Formats
unchanged (additive rig fields only).

- **No more merged mesh** — each body part, accessory, hat, and tool piece is
  now its **own selectable object**, organized into `<player>_Body` and
  `<player>_Accessories` sub-collections. Every object is still skinned 100%
  to its bone via its own Armature modifier, so animation is identical — you
  just get full control to select / hide / edit / delete each piece.
- **Faces & decals** — the recorder now captures `Decal`/`Texture` instances
  on parts (the classic **face** lives here, plus logos and surface images).
  The importer applies a part's decal to the matching box face (mapped from the
  decal's Roblox `Face`), so classic heads finally show a face instead of a
  bare cube.
- **Clothing capture** — `Shirt` / `Pants` / `ShirtGraphic` templates and
  `SpecialMesh.MeshType` are now recorded (and logged). Applying classic
  shirt/pants *wrapping* needs the classic body-UV template and is the next
  step; for now they're captured + reported in the import log so the data's
  there.
- **Diagnostics** — the import log now prints, per part, `class=` (Part vs
  MeshPart), `shape=`, `meshType=`, and whether it has a mesh / texture /
  colorMap / decals, plus a per-player `meshes / boxes / box+decal` tally and
  any clothing found. This makes it obvious whether a "blocky" body is a
  classic `Part` (blocks are correct — needs clothing textures) or a
  `MeshPart` whose mesh failed to download (a real bug to chase).

Note for classic R6 avatars: the body/head ARE blocks in-game; their detail
comes from shirt/pants/face textures, not geometry. Heads now get their face;
full shirt/pants wrapping is the remaining piece.

## 1.4.0-alpha — 2026-05-31

Real meshes + textures + accessories/tools. This is the big one: the Blender
scene now reflects what you actually see in-game, not colored boxes. Formats
stay `ROCORDER/3` / `ROCORDER-RIG/2` (rig gains backward-compatible fields), so
older recordings still import and pre-1.4 importers still read 1.4 recordings.

- **Whole-character capture (recorder)** — the recorder now deep-scans the
  entire character, not just direct body parts. Accessories, hats, and
  **held tools / equipped items** are all captured and animated. Each part
  keeps a live Instance reference (so duplicate-named accessory parts resolve
  correctly), and a throttled re-scan picks up items equipped mid-recording.
  For every part it records `MeshId`, `TextureID`, `SurfaceAppearance.ColorMap`,
  and legacy `SpecialMesh` MeshId/TextureId/Scale.
- **Mesh + texture import (importer)** — new **"Import meshes & textures"**
  option (default on). For each part the importer downloads the real Roblox
  mesh and texture from the CDN, builds proper UV-mapped geometry scaled to the
  part's size, and binds it to the bone exactly like the box version. Works for
  any game — it's all driven by the asset IDs in the recording.
  - Supports Roblox mesh formats v1.x (text), v2.x, v3.x; v4+/skinned are
    best-effort. Anything that can't be fetched or parsed falls back to a box
    and is logged.
  - Assets are cached on disk (`rocorder_assets/` next to the .rec by default,
    or a folder you choose) so re-imports are instant and assets shared across
    players download once.
  - Optional **.ROBLOSECURITY** field for gated assets (blank by default;
    public assets cover almost everything). Stored as a password field with a
    security note.
- **Diagnostics** — the import log now reports per-player real-mesh / box /
  textured counts, every asset fetch, mesh versions encountered, and
  download / cache-hit / fail tallies, so mismatches are easy to trace.

## 1.3.2-alpha — 2026-05-30

- **Fix**: importing a recording that includes camera data crashed with
  `TypeError: bpy_struct.keyframe_insert() property "angle" not animatable`.
  Blender's `Camera.angle` is a derived property (computed from `lens` +
  sensor size) and isn't directly animatable. We now convert the recorded
  vertical FOV to focal length —
  `f = sensor_height / (2 · tan(fov / 2))` — and keyframe `lens` instead.
  With `sensor_fit = "VERTICAL"` the mapping is exact, so the imported
  camera renders identical to the in-game one.

## 1.3.1-alpha — 2026-05-30

- Indicator overlay redesigned to look like a classic record button:
  a colored ring (UIStroke on a transparent circle) with a smaller solid
  dot in the middle, instead of a single filled blob. Both elements share
  the state color (red recording / white buffering) and the 25% opacity.
  Bumped to 22px so the ring + inner dot have room to read as an icon.

## 1.3.0-alpha — 2026-05-30

UI polish + new on-screen indicator overlay + advanced-settings reveal.

- **Save Instant Replay button** — renamed from "Save Last N Seconds" (which
  was misleading when a recording just started). It now also reads as
  visibly disabled (muted text, muted border, no hover) when Instant Replay
  is off, instead of just being unresponsive.
- **Indicator overlay** — a small dot in a screen corner appears while
  capturing. **Red** while a full recording is in progress, **white** while
  Instant Replay is buffering. Sits at 25% opacity with a thin dark outline
  so it stays visible on bright backgrounds without being obnoxious.
  - New setting **Indicator > Show indicator** (default on).
  - New setting **Indicator > Corner** — TopLeft / TopRight / BottomLeft /
    BottomRight (default TopRight).
- **Advanced settings collapse** — Position Decimals, Rotation Decimals,
  Flush Interval, and Max Catchup are now flagged advanced and hidden by
  default behind a "Show advanced settings ▼" toggle at the bottom of the
  Settings tab. The vital basics (Tick Rate, Max Distance, Include Local,
  Debug, Instant Replay, Indicator, Hotkeys) stay visible up front.
- New setting type **`choice`** — cycling button that walks through a
  fixed list of string values. Used by the new Indicator Corner setting;
  available for any future setting that needs a small enum.

## 1.2.1-alpha — 2026-05-30

Four small fixes from the 1.2.0 screenshots.

- **Fix**: deleting a recording no longer flickers every other row out + back
  in. The Delete handler now destroys just that row optimistically; the list
  only fully re-populates if the last row was deleted (to show the empty
  state).
- **Fix**: the `CLIP` pill is bigger (46×18) and explicitly center-aligned in
  both axes, so the text actually sits in the middle of the pill.
- **Fix**: the "Save Last N Seconds" button now shows the real number from
  `IR_BUFFER_SEC` (e.g. "Save Last 30 Seconds") and re-renders whenever the
  setting changes.
- **Fix**: F7 (default Save-Replay hotkey) now fires. Roblox marks F-keys as
  `processed = true` because the engine consumes them for built-in features,
  and our handler was bailing on `processed`. We now ignore `processed` for
  our hotkeys and instead skip them only when a settings TextBox is focused
  (via `UserInputService:GetFocusedTextBox`), which is the actual case
  worth guarding against.

## 1.2.0-alpha — 2026-05-30

Files-tab metadata, camera source, functional Sources tab. The `.rec` format
identifier stays at `ROCORDER/3` and the change is backward-compatible: pre-1.2
importers silently skip the new `cam:` chunks, and the new importer reads pre-
1.2 recordings unchanged.

- **Files tab** now shows for each recording: filename, **duration**, **date
  recorded**, **game name**, file size, plus a small **CLIP** pill on
  instant-replay clips. Game name comes from `MarketplaceService:GetProductInfo`
  (cached). For pre-1.2 recordings without a `.meta.json` sidecar the date /
  game still appear (read from the header), but duration shows as `?`.
- **Meta sidecar** — every recording (full session OR replay clip) now also
  writes a `<base>.meta.json` next to the `.rec` with the duration / frame
  count / place / size. Tiny; lets the Files tab refresh instantly without
  having to scan the (potentially huge) `.rec` itself.
- **Camera capture source** — new `SRC_CAMERA` toggle records the local
  camera's CFrame + FOV per tick into a `cam:` chunk on each frame line.
  Off by default. The Blender importer detects this and creates a real
  Camera object (`base_name + "_camera"`) animated frame-by-frame with the
  right world transform and `lens_unit=FOV` (vertical FOV in radians, exact
  mapping from Roblox's `FieldOfView`).
- **Sources tab** is now functional: each enabled source gets a real
  ON/OFF toggle bound to settings. Cross-tab sync keeps them consistent
  with anything else that flips them. "Audio events" stays as a `PLANNED`
  pill until that source is built.
- `_G.ROCORDER.cfg.SRC_PLAYER_PARTS` / `SRC_CAMERA` and the corresponding
  `_G.ROCORDER:SetSetting` calls work the same as any other setting.

## 1.1.2-alpha — 2026-05-30

- **Fix**: tab buttons (Record / Settings / Files / Sources) were invisible in
  1.1.1 because the tab-bar's bottom divider was a full-width child of the
  tab bar's `UIListLayout` — it claimed 100% of the horizontal layout row,
  pushing every tab button off the right edge where `ClipsDescendants` hid
  them. The divider now lives on the window directly, positioned just under
  the tab bar, so the tab bar's layout only sees actual tab buttons.

## 1.1.1-alpha — 2026-05-30

UI polish + fixes from the first round of screenshots.

- **Fix**: status panel no longer truncates "Players tracked" at the bottom —
  the panel auto-sizes to fit its content with a proper list layout and a
  thin divider between the status row and the detail rows.
- **Fix**: "Save Last N Seconds" is now a visible outlined button. The old
  ghost style matched the content background and rendered as plain text.
- **Fix**: Start/Stop button no longer snaps back to blue on mouse-leave
  after the status loop has swapped it to red — hover/leave colors live on
  attributes so external code can change a button's role atomically.
- Bumped window to 640×560 with a 28px footer that shows the current
  record / save-replay / toggle-window hotkeys live.
- Tabs get an accent underline indicator under the active one and a smooth
  tweened hover (instead of the old hard color swap).
- Title bar gets a small accent stripe + monospace version label, plus a
  minimize button (collapses the window to just the title bar).
- All button hovers tween rather than snap (TweenService, 120ms).

## 1.1.0-alpha — 2026-05-30

In-game UI and Instant Replay land on the recorder side. The file formats
(`ROCORDER/3`, `ROCORDER-RIG/2`) are unchanged — existing importers keep
working, recordings from 1.0 still import.

- **In-game UI** — a draggable window with four tabs (Record / Settings /
  Files / Sources). Open with `Right Shift` (rebindable). Shows live status:
  recording state, elapsed time, tick count, approximate file size, replay
  buffer fill, tracked-player count.
- **Instant Replay** — when enabled, the recorder continuously buffers the
  last N seconds (default 30s) in memory without writing to disk. Press
  `F7` or the Save button to dump the rolling buffer as a normal `.rec` /
  `.rig.json` clip. Works alongside a normal recording.
- **Settings persistence** — all settings live in `ROCORDER/settings.json`
  and survive reloads. Edit them in the UI or via `_G.ROCORDER:SetSetting`.
  Hotkeys are part of the settings and can be rebound from the UI.
- **Files tab** — lists every `.rec` in the workspace with size, refresh
  button, and a delete button per row (also removes the matching
  `.rig.json` and `.debug.log`).
- **Sources tab** — surface the planned capture-source modules. "Player
  parts" is the only enabled one for now; "Player cameras" (CFrame + FOV)
  and "Audio events" are listed as planned.
- **Internals** — Tracker / Session / Replay are now distinct subsystems so
  one snapshot per tick feeds whichever consumers are active. Adding a new
  capture source in the future means writing a new Source module that
  drops into the same loop without disturbing anything else.

API additions on `_G.ROCORDER`: `OpenUI()`, `CloseUI()`, `ToggleUI()` (via
the hotkey), `SaveReplay([seconds])`, `GetRecordings()`,
`DeleteRecording(name)`, `SetSetting(key, value)`, and a `cfg` table you
can read.

## 1.0.0-alpha — 2026-05-30

First tagged alpha. Project consolidated under a single project version.

Highlights of the work that landed in pre-1.0 development and is shipped here:

- **Recorder (`rocorder.lua`, format `ROCORDER/3`)**
  - Per-part world position + quaternion at 3/5-decimal precision.
  - Uniform complete frames: every tracked part is written every tick, with
    last-value-held during respawn / stream-out so no bone has holes.
  - Rig (`ROCORDER-RIG/2`) captured per player on first sighting and written
    at Stop so late joiners are included.
  - Resilient flush: `appendfile` is `pcall`ed and the buffer is retained on
    failure (fixes the silent-drop gaps that looked like recorder bugs).
  - Debug log (`<rec>.debug.log`) with ensure events, char/part lost-regained
    transitions, heartbeat stalls, and explicit `*** GAP CREATED` events when
    the catchup cap is hit.

- **Importer (Blender add-on, v1.0.0)**
  - One armature + one skinned mesh per player, each part weighted 1.0 to its
    bone via an Armature modifier. No Child Of constraints.
  - Canonical rest pose derived from Motor6D `C0/C1` (standard R6 defaults
    optionally substituted to neutralize runtime mutations like aim-rotation).
  - Self-loop Motor6Ds skipped so the bone hierarchy can't collapse to identity.
  - Leaf bones extend from joint through part center; bone roll aligned with
    each part's canonical local Z so widgets sit flat on the meshes.
  - Debug log (`<rec>.import.log`) with rig structure, bones requested vs
    created, mesh skip reasons, per-bone keyframe counts, gap detection.
