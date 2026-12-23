# Voxel Gun — live inspection notes (ROCORDER `voxelgun` branch)

Inspected live on 2026-12-16 through the Potassium MCP bridge (PlaceId
`107950040366711`, GameId `8498377151`). The client modules were decompiled
with Potassium's `decompile` into the executor workspace (`VG_src/`, **not**
committed: that is the game's code). Every claim below was either read in that
source or measured in the running game; anything unverified is marked
**UNVERIFIED**.

This branch is an explicit, game-specific exception to ROCORDER's
game-agnostic rule. The generic recorder on `main` is untouched.

---

## 1. The one fact that decides the whole design

**Voxel Gun does not use Roblox characters.** `Player.Character` is `nil` for
every player, there are no Humanoids, no Motor6Ds, no `Animator`/
`AnimationTrack`s. The game is a port of a Unity title ("PG3D" names
everywhere: `PG3DFrame`, `PG3DAuras`, `PG3DNameTags`, NGUI screens):

* Every visible rig (body, held gun, first-person viewmodel, wear, death
  pieces, rockets, pickups) is a **`Model` of anchored `MeshPart`s** built at
  runtime by `Shared.Rig.RigInstance.build(rigName, …)`.
* Animation is **pure Lua**: `Shared.Rig.RigAnimator` samples keyframe clips
  (`Shared.Anim.*` ModuleScripts, keyed by rig) and `RigInstance:step` writes
  every part's CFrame in one `workspace:BulkMoveTo(parts, cframes,
  Enum.BulkMoveMode.FireCFrameChanged)`.
* Parts may also change **`Size`** per frame (node scale keys, and two
  "stretch" pieces), and `Transparency` (spawn-protection blink, ghost 0.5,
  death fade).
* 9 weapon rigs out of 342 have one **skinned** piece each (`Bone`s named
  `N<node>` under the MeshPart). Everything else is rigid.

So the generic recorder's Humanoid / Motor6D / bind-pose machinery has nothing
to bind to. The correct capture model for this game is **per-part world
transform + size + transparency**, keyed by the live `Instance`.

## 2. Hierarchy and lifetimes

| Container | What lives there | Created / destroyed |
| --- | --- | --- |
| `workspace.RemotePlayers` (Folder, made by `Game.RealEnv.create`) | One `Model` per **visible** body, named after the player or bot, attribute `UserId`. Children: `player` (body rig, 6 pieces: `Bip001 Spine1/Head/L Thigh/R Thigh/L Calf/R Calf`), `Wear` (Model of outfit sub-models: `hat_*`, `Armor_*`, `boots_*`, `cape_*`), and the held gun rig (e.g. `weapon368`). | **Pooled.** `BodyRuntime:acquire()` hands out a pooled model; `release()` sets `Parent = nil`. A pooled body is **renamed and re-owned** (`UserId` attribute rewritten) for the next player. |
| `workspace.RemotePlayers.Fx` (Folder, made by `FxReal.RealFx`) | All effects: `BulletHole` (Part + `Hole` Decal), `HitMark`, `HeadshotMark`, `WallPuff`, `BloodPuff`, `MuzzleFlash_<userId>`, `Rocket` (Part + welded `Piece<n>` MeshParts), `explosion_<WeaponId>`, `Pickup_<kind>`, `DummySmoke`, `Ray`, and the **death pieces** (`PLAYER_*`, `Plane00x`, `Arm_left*`, `Bone*`). | **Pooled** (`Shared.Fx.FxPool`): active = parented to `Fx`, parked = `Parent = nil`. Nothing is destroyed during a match. |
| `workspace.CurrentCamera` | The **first-person viewmodel**: one rig `Model` per weapon (built for every owned weapon by `ViewmodelRuntime.buildAll`), only the current one parented. | `ViewmodelRuntime` toggles `Parent` between the camera and `nil` (`present`, `setZoom`, `setVisible`, swap dip). |
| `workspace.Map` | `Visual` (render MeshParts), `Collision` (invisible solids), `Sky`, `Primitives` (bounds, lights, `DeadCollider`s), `MapFx` (sound emitters). | Swapped per map. `Game.MapMover`/`MapFx` animate a few map parts (**UNVERIFIED** which). |
| `ReplicatedStorage.Contents` | Templates: `Viewmodels/Weapon<n>` (437), `Player/{player, dead_angel, dead_explosion, rocket_*}`, `Effects`, `Pickups`, `Wear`, `Skins`, `WeaponSkins`, `Monsters` (arena enemies). | Static. The templates are *data sources* — runtime rigs are rebuilt from `ContentLoader` tables, not cloned. |

Bots are ordinary rows in the snapshot stream with synthetic user ids
(`4000000000xxx`); they get the same pooled bodies.

### Third person vs first person gun

Both views build **the same rig** (`ViewmodelSpec.get(weaponId).rig`, e.g.
`weapon368`), with the same mesh ids:

* third person: full scale (`studsPerMetre`), placed by
  `BodyPlacement.weaponRoot(root, pitch, holder, hang)`, parented into the body
  model. The third-person gun model **contains the arms**
  (`FPS_PLAYER_Arm_Right/Left…`) — the body rig has no arms.
* first person: scale `ViewmodelLook.SCALE = 0.25`, placed at
  `camera.CFrame * rootForWorldCamera(…)`, parented to the camera.

Part `Size` therefore differs by 4× between the two for the same mesh —
which is why the importer shares one *unit-normalised* mesh datablock per
mesh asset id and expresses Size as object scale.

### Culling and LOD (critical for recording)

`BodyRuntime.pose` only poses and parents a remote body when
`BodyPlacement.inView(eye, look, pos)` is true (12-stud sphere + a ~70° cone),
otherwise `model.Parent = nil`. `BodyPlacement.poseInterval` throttles posing
to 30 Hz beyond 70 studs and 15 Hz beyond 140 studs. **A recorder that only
observes the world therefore loses every player behind the camera.** Both are
plain fields on a shared module table — `require` from the executor returns
the *same* table the game uses (verified: `getgc` table `==` `require` result),
so the recorder can override them while recording and restore them on Stop.

### Death

There are **no ragdolls**. On death:

1. The body's `BodyState` switches to the `Dead` clip with `DEAD_HOLD = 0`, so
   the body becomes invisible the same frame → `model.Parent = nil`.
2. `RealFx.died(userId, weaponId)` (driven by `Self.Died` for the local player
   and by `Feed.Kill` + `FxWiring.resolveVictim` for everyone else) calls
   `Deaths:play(pos, yaw, typeDead, t)`.
3. `FxReal.Deaths` takes a pooled **death kit** — `dead_angel` (rig, clip
   `Take 001`, `PLAYER_*` pieces with the `Player_Dead` SurfaceAppearance) or
   `dead_explosion` (clip `Dead`, `Bone*` pieces) — parents its parts to
   `RemotePlayers.Fx`, and animates `CFrame` + `Size` every frame; the dummy
   kind fades via `DeathTimeline.dummyTransparency`, plus a `DummySmoke`
   emitter.

So "death animation" = those kit parts' per-frame transforms, and the only
exact source of *whose* death a kit belongs to is the `died(userId)` call.

## 3. Scripts that matter

| Module | Role |
| --- | --- |
| `PlayerScripts.Game.RealEnv` | Creates `RemotePlayers`; binds the whole client frame with `RunService:BindToRenderStep("PG3DFrame", RenderPriority.Camera, …)`. **All posing happens inside that one render step.** |
| `Game.GameClient` / `CharacterRuntime` / `RemoteBodies` | Snapshot → interpolator → `BodyRuntime` per user; spawn/upgrade/remove bodies; weapon/wear/skin identity. |
| `Game.BodyRuntime` | Pooled real bodies; `pose()` (cull, LOD, state, weapon, outfit); `setWeapon` swaps gun rigs. |
| `Game.ViewmodelRuntime` | First-person rigs under the camera; equip/swap/zoom/shot/reload behaviours. |
| `Game.CombatClient` | Local firing, ammo, reload; creates `ViewmodelRuntime.tryCreate(nil)`. |
| `Game.FxReal.*` | `RealFx` (dispatcher), `Deaths`, `Muzzles`, `Tracers`, `Impacts`, `Rockets`, `Rays`, `Pickups`, `EmitterPool`, `WeaponEffects`. |
| `Shared.Rig.*` | `GameAssets` (mesh/texture/material/rig tables), `MeshCache` (`AssetService:CreateMeshPartAsync(Content.fromAssetId(id))` templates, cloned per part), `RigInstance`, `RigAnimator`, `ClipLibrary`, `WearLoader`, `SkinLoader`, `WeaponSkinLoader`. |
| `Shared.Net.*` | `Schema` (all remotes), `Codec` (snapshot buffers), `Validate`. |

## 4. Remotes (all under `ReplicatedStorage.Net`, names are literal)

Observed live in 25 s of a bot match (counts): `Char.Snapshots` 414
(unreliable, buffer), `Fx.Shot` 207, `Fx.Hit` 53, `Proj.Spawn` 34,
`Proj.Explode` 34, `Proj.Turn` 30, `Match.Scoreboard` 6, `Fx.Reload` 4,
`Feed.Kill` 3, `Pickup.Spawned` 3, `Pickup.Removed` 3.

| Remote | Args (as observed) | Meaning |
| --- | --- | --- |
| `Fx.Shot` (unreliable) | `userId, weaponId, shotSeq, extra{}` | someone fired |
| `Fx.Hit` (unreliable) | `userId, x, y, z, isBody, n` | impact point |
| `Fx.Reload` (unreliable) | `userId, weaponId` | remote reload |
| `Proj.Spawn` | `projId, weaponId, px,py,pz, vx,vy,vz, serverT, ?, ownerId` | rocket/grenade |
| `Proj.Turn` | `projId, px,py,pz, vx,vy,vz, serverT` | bounce/redirect |
| `Proj.Explode` | `projId, x, y, z` | detonation |
| `Feed.Kill` | `killerName, victimName, flag, weaponId` | kill feed |
| `Self.Died` | `{weaponId=…}` | local death |
| `Self.Spawned` | `pos, yaw, …` | local respawn |
| `Self.Weapon`, `Self.Ammo`, `Self.Reload` | — | local weapon state |
| `Pickup.Spawned` / `Pickup.Removed` | `id, kind, pos, t` / `id, takerId` | pickups |
| `Match.Started` / `Match.Result` / `Match.Scoreboard` | — | match flow |

`Weapon.Select`, `Weapon.Reload`, `Combat.Fire`, … are client→server and are
**not** observed (observing outgoing traffic would mean hooking `FireServer`;
not needed — the matching visual state is captured from the rigs).

Connecting an extra `OnClientEvent` listener is passive: the game's own
`NetClient` handlers are unaffected.

## 5. What can be event-driven

| Need | Signal |
| --- | --- |
| body appears / culled / pooled away | `RemotePlayers.ChildAdded` / `ChildRemoved` |
| body re-owned by the pool | `Model:GetAttributeChangedSignal("UserId")` |
| gun swapped, wear changed | body `DescendantAdded` / `DescendantRemoving` |
| effect / death piece starts / parks | `Fx.ChildAdded` / `ChildRemoved` |
| viewmodel shown / swapped / zoomed | `CurrentCamera.ChildAdded` / `ChildRemoved` |
| whose death kit this is | wrap `Deaths.play` + the RealFx `died(userId)` method (plain table fields) |
| shots, hits, reloads, kills, projectiles, pickups | the s2c remotes above |
| map change | `workspace.ChildAdded` (`Map`) |

Only **transforms** need sampling: one `BindToRenderStep` at
`RenderPriority.Last` reads the active parts after `PG3DFrame` has posed them.

## 6. Assets

* Mesh ids are real uploaded assets (`ContentLoader` table `meshes[key].id`),
  ~2005 of them. `assetdelivery` refuses anonymous requests (401), but
  **in-experience extraction works**: `AssetService:CreateEditableMeshAsync`
  on a part's `MeshContent` succeeded (72 verts / 36 faces in 0.54 s), as did
  `CreateEditableImageAsync` on a SurfaceAppearance `ColorMap`.
* Textures: `MeshPart.TextureID` for rigs (skin / weapon-skin swaps rewrite
  it; attribute `WeaponSkinOwn` marks a skinned gun), `SurfaceAppearance.ColorMap`
  on the death "angel" pieces, `Decal.Texture` on bullet holes. Parts with no
  texture fall back to `Material = Neon` with a tint `Color`.
* `MeshCache:clear()` destroys the templates, so a part's mesh is only
  guaranteed to stay loaded while *something* holds it — hence the preserved
  copies (§7).
* `gethui()` is `CoreGui.RobloxGui`: game LocalScripts cannot see or destroy
  anything there.

### Mesh origin (measured after the first full test, 2.9.0)

Voxel Gun's meshes are **not centred** on their bounding box: they keep the
Unity bone pivot as their origin. For example, `Bip001 Head`'s vertex bounds
are centred at (−0.25, 0, 0) with `MeshSize` 0.5. Raycasting a live
part showed Roblox renders the mesh in its own coordinates, scaled by
`Size / MeshSize`, and does not recentre it. `Bip001 Spine1` spans local
x −2.136 … +0.205, its authored bounds × 3. The game puts each part's CFrame
on that pivot (the rig node). An importer that recentres meshes, which is
harmless for avatar meshes because they are authored centred, shifts every
Voxel Gun piece by its own offset. That was the 2.6–2.8 importer's "weird
offsets".

### Rig hierarchy

`Shared.Rig.GameAssets.default():rig(name)` gives `pieces` (`bone`, `node`,
`mesh`) and `nodes` (`name`, `parent`). A piece's parent is the nearest
ancestor node that carries a piece:

* `player`: Head → Spine1, Calves → Thighs; Spine1 and the Thighs are roots
  under a piece-less pelvis.
* weapons: `Bone_Root` → `FPS_PLAYER_Arm_Right`, gun parts → `Bone_Root`.
* `dead_angel`: everything → `PLAYER_Body`.
* `dead_explosion`: all roots.
* Wear models (`hat_*`, `Armor_*`, `boots_*`): no rig entry.

## 7. How the `voxelgun` recorder uses all this

See `voxelgun/README.md` for the user-facing description and the
`ROCORDER-VG/1` format. In short: event-driven membership of three containers,
one late render-step sampler that writes only changed transforms, culling/LOD
disabled while recording, exact death attribution through two function wraps,
first-encounter preserved copies under `gethui()`, and all extraction after
Stop.

## 8. Measured on the live game with the finished recorder

| What | Result |
| --- | --- |
| Bodies posed by the game, culling on (default) vs the recorder's override, 5 s each | avg **5.0** (min 4, max 6) vs avg **7.7** (min 6, max 8) |
| 30 s bot match | 836 samples (requested 30 Hz, achieved 27.7 Hz), 758 part lives, 376 entities, 813 events, 8.2 MB |
| Death attribution | **16 / 16** deaths matched to a victim user id (both kit kinds: angel 8 pieces, dummy 9) |
| Sampler cost | **0.64 ms** avg, 2.4 ms max per sample with about 140 active parts. A 1 s flush chunk cost up to 6.8 ms, so flushes now happen every 0.25 s |
| Extraction after Stop | 300 / 300 (253 meshes, 47 images) for the first recording. It paused while a second recording ran (the counter stayed at 190), resumed after a script reload, and finished both queued jobs with 0 failures |
| Blender 5.1 import | 20 s / 9 players → 455 objects, 255 shared meshes (0 box fallbacks), 578 k keys, **3.1 s**. Body meshes are shared by 9 objects each, and the first-person gun arm shares its datablock with another player's third-person gun |
| Viewmodel path | exercised with a stand-in rig under `CurrentCamera`: a `viewmodel` entity, `+`/`-` on swap away and back with the same part ids, and one object set in Blender with visibility keyed at the swap times |

## 9. Open items / not verified live

* The **local player's first-person viewmodel was not observed live** — during
  the whole inspection the local client sat on a scriptable camera with no
  viewmodel parented (not in a round). Its container (`CurrentCamera`) and
  mechanics come from source (`ViewmodelRuntime`, `CombatClient:153`
  `tryCreate(nil)` → `container = workspace.CurrentCamera`). The first real
  recording in a round is the test that closes this.
* Skinned weapon pieces are recorded rigidly (Bone transforms are not
  captured).
* Particle emitters, beams and decals are recorded as placement events, not
  simulated in Blender.
* Arena monsters (`ArenaMonstersView`) and moving map parts were not present
  in the inspected mode and are not specially handled.
