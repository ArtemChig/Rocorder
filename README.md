# ROCORDER

A two-part Roblox replay pipeline:

- **`rocorder.lua`** — a Roblox executor script (tested with Xeno) that records
  every player part's world position + rotation (as a quaternion) at a fixed
  tick rate to a compact `.rec` file, plus a companion `.rig.json` capturing
  each player's rig (parts, sizes, colors, Motor6D `C0`/`C1` hierarchy).
- **`blender_addon/rocorder_importer.py`** — a Blender add-on that imports a
  `.rec`, building a full Armature per player whose bones mirror Roblox's
  Motor6D hierarchy. Each body part becomes a properly-sized colored mesh,
  combined into one mesh that is **skinned** to the armature (each part weighted
  1.0 to its bone) and driven by a single Armature modifier — no constraints.

## Use cases

Post-game cinematography, replay analysis, machinima — anywhere you want to
take what happened in a Roblox round and edit it in a real 3D editor.
This is **not** a gameplay cheat: the script only reads positions/rotations
that the client already sees, and produces output for offline post-processing.

## Streaming games — what RO3D promises, and what it cannot

**Read this before you record Jailbreak, or any other game with
`StreamingEnabled`. It is a boundary of the product, not a bug you can report.**

RO3D records from the **client**. On a streaming game the server sends each
client only the part of the world near it, so **there are subjects in that round
that your machine never received.** No recorder running inside the client can
capture them — not this one, not a better one. A recording made in a streaming
game is a faithful record of *what your client held*, and that is a smaller
thing than *what happened in the round*.

### What that looks like in practice — MEASURED, not estimated

Two live Jailbreak captures, place `606849621`. **They are different servers,
about nine days apart**, and they are listed separately on purpose: the second
number below is not a deeper look at the first session, it is a second session
that independently shows the same boundary.

**Capture A** — one round, jobId `952ba1b6`
(`RO3D Bundle/evidence/replay/survey/results/606849621_1786860511.json`):

| what the server had | what this client could resolve |
| --- | --- |
| **19** players in the server | **10** player characters present |
| **38** Humanoids in the world | **20** rigs resolvable |

Those 20 resolvable rigs are 10 player characters plus 10 NPC rigs. **18 of the
38 Humanoids resolved to no usable rig at all**, and the survey's own
cross-check recorded the disagreement (`crossCheck.agree = false`) rather than
reporting 20 and calling it 38.

**Capture B** — a different round, jobId `4a964207`, 9 passes over ~105 minutes
(`RO3D Bundle/evidence/probe-output/RO3D_streaming_606849621.json`): the
client's own BasePart census ranged from **14,450 to 38,905** — a 2.7× spread,
on the same map, inside one session. Completeness on a streaming game is not a
property of where you stand; it moves while you play.

### What RO3D promises

1. **It detects streaming and says so.** `streaming.enabled` is written to the
   `.rec` header, to `.meta.json` and to the debug log at Start. It is the one
   streaming property a client can actually read: **9 of 9** passes in capture
   B.
2. **It never hides a gap behind a missing field.** The other four properties
   (`StreamingTargetRadius`, `StreamingMinRadius`, `StreamingIntegrityMode`,
   `StreamOutBehavior`) are **not exposed to a client VM at all** — they read
   `err` in 9 of 9 passes of capture B, and four of the same five are equally
   unreadable in headless Roblox Studio, so this is the ordinary case in both
   VMs RO3D runs in, not a Jailbreak quirk. They are written as the literal
   string
   `unreadable-from-client`, so you can always tell *"the client cannot see
   this"* apart from *"the recorder did not record it"* and from *"streaming is
   off"*. **A missing field is not a report.**
3. **It counts the subjects it could not resolve, and names the number.**
   `humanoidsInWorld` and `humanoidsNonPlayer` against `rigsResolved`,
   `playersInServer` against `charactersVisible`, and the `rigsReconcile` flag
   all travel in the header and the meta sidecar. **Unresolved subjects are
   reported, never silently dropped** — a recorder that quietly recorded 20 of
   38 and said nothing would be lying by omission.

   *Stated precisely, because this is a promise and not a demo:* the 20-of-38
   figure above is from the **survey probe** (`crossCheck.rigSubjectsFound`
   against `crossCheck.humanoidsInWorld`, `agree = false`). The recorder's own
   `rigsReconcile` is the same check under a different name, and **no recording
   of Jailbreak has yet been made with the version that writes it** — see
   *Status* below. The boundary is measured; the recorder-side field names are
   what you will find in your own `.meta.json`.
4. **It tells you when the radius, not the server, is the reason.** A subject
   can be absent for two independent reasons, and they need different fixes.
   `refusedOutOfRadius` / `rigsOutOfRadius` / `nearestRejectedStuds` are the
   capture radius; `rigsUnresolved` with `streaming.enabled = true` is the
   server. Both are in the same report so you can tell them apart.
5. **It records your graphics quality and never changes it.** Graphics quality
   gates streaming distance, so it is an upstream cause of how much of the world
   ends up in your file. In capture B it **changed mid-session** —
   `GraphicsQualityLevel` 3 → 21 (`SavedQualitySetting.QualityLevel1` →
   `QualityLevel10`) — without anything in the game changing.
   `streaming.graphics` stamps the setting; RO3D will warn you and will **not**
   touch it. That "never changes it" is enforced, not merely intended: the
   capture-layer gate fails the build if the recorder contains a single
   assignment to a graphics-quality or streaming property.

### What RO3D does NOT promise

- **Completeness.** On a streaming game the file is not, and cannot be, the
  whole round. Every parts-per-frame, entity-count and scale number taken from
  such a recording is a statement about **that client**.
- **Recovering what was never replicated.** There is no later pass that fills
  the gaps. If the server did not send it, it does not exist anywhere on your
  disk.
- **Comparability across a session** when graphics quality is on Automatic. The
  streaming radius can move underneath you; the debug log says so at Start when
  both are true.

### If you want the most complete recording a client can make

Set graphics quality to maximum **before** you start (RO3D will not do it for
you), stay near the action, and expect the file to describe your view of the
round. Then read `rigsReconcile` in `.meta.json`: if it is `false` and
`streaming.enabled` is `true`, the difference is the part of the round your
client never had.

### Status of this section — what is measured, and what is not yet

- **Measured in a live client:** everything in the two captures above — the
  19/10/38/20 counts, `agree = false`, the 9-of-9 readable/unreadable split,
  the 14,450–38,905 census, and the mid-session quality change.
- **Measured in headless Roblox Studio, against the recorder's own code:** the
  honesty rule itself. `verify_capture_layer.py` ARM 11 runs
  `_streamingReport` in a VM where the workspace reads throw, and asserts all
  five keys survive **JSON encoding** — because the original defect was keys
  disappearing from `.meta.json`, not a `nil` in a table. It carries a negative
  control: with the pre-fix fallbacks the same assertion fails, naming
  `targetRadius` and `minRadius` as the keys that vanish.
- **NOT yet measured:** the recorder version that writes `rigsReconcile`,
  `unreadable-from-client` and `streaming.graphics` **has not run in a live
  client**. The boundary this section describes is real and measured; the
  specific fields are proven in Studio and still owe you one live run. When
  that run happens this note goes away, and not before.

## Recorder usage (Roblox)

1. Paste `rocorder.lua` into your executor.
2. **F8** to start a recording, **F8** again to stop.
3. Files land under `<executor>/workspace/ROCORDER/`:
   - `replay_<placeId>_<unixTime>.rec`     — per-tick pose stream
   - `replay_<placeId>_<unixTime>.rig.json` — companion rig snapshot

You can also drive it programmatically:

```lua
_G.ROCORDER:Start()
_G.ROCORDER:Stop()
_G.ROCORDER:Toggle()
_G.ROCORDER:IsRecording()
```

### Config (top of the file)

| Key | Default | Meaning |
| --- | --- | --- |
| `TICK_RATE` | 30 | Samples per second |
| `FLUSH_INTERVAL` | 0.5 | Seconds between disk flushes |
| `MAX_CATCHUP_SEC` | 5.0 | Cap on backfilled frames after a stall |
| `MAX_DISTANCE` | 0 | Studs from the camera; players beyond it are skipped (0 = unlimited) |
| `POS_PRECISION` | 3 | Decimal places for positions (studs) |
| `ROT_PRECISION` | 5 | Decimal places for quaternion components |
| `HOTKEY` | F8 | Toggle key |
| `FOLDER` | `ROCORDER` | Output folder under the executor workspace |
| `INCLUDE_LOCAL` | true | Record the local player too |

## File formats

### `.rec` (`ROCORDER/3`)

```
{ JSON header on line 1: format, placeId, jobId, startedAt, tickRate, ... }
t=<sec>;<userId>:<part0>|<part1>|...;<userId>:<part0>|...
t=<sec>;...
```

Each `<partK>` is `px,py,pz,qx,qy,qz,qw` — the part's **world** position (studs,
Roblox Y-up frame) plus its world rotation as a **quaternion**. Parts are
**positional**: the K-th part of a player maps to the K-th entry of that
player's `parts` array in the `.rig.json`. Every frame lists **all** of a
player's parts in that fixed order (briefly-missing parts hold their last value),
so no bone ever has a hole in its keyframe stream.

### `.rig.json` (`ROCORDER-RIG/3`)

The current format keys each player to a list of `revisions[]` (one entry per
life/respawn, so outfit or rig changes mid-session are preserved). The importer
still reads the legacy flat `ROCORDER-RIG/2` shown below as a single-life record.

```
{
  "format": "ROCORDER-RIG/2",
  "recFile": "replay_<...>.rec",
  "players": {
    "<userId>": {
      "userId": ..., "name": ..., "displayName": ..., "rigType": "R15",
      "parts": [                       // order == positional index in the .rec
        { "name": "Head", "className": "MeshPart", "shape": "MeshPart",
          "size": [1, 1, 1], "color": [1, 0.8, 0.6], "transparency": 0,
          "restCFrame": [12 floats],
          "meshId": "rbxassetid://...", "textureId": "rbxassetid://..." }
      ],
      "joints": [                      // Motor6D structure -> canonical rest pose
        { "name": "Neck", "part0": "UpperTorso", "part1": "Head",
          "c0": [12 floats], "c1": [12 floats] }
      ]
    }
  }
}
```

## Importer usage (Blender 3.0+)

1. **Edit → Preferences → Add-ons → Install…**, pick
   `blender_addon/rocorder_importer.py`, enable it.
2. **File → Import → Roblox Replay (.rec)**, pick a `.rec` (the matching
   `.rig.json` is found automatically next to it).
3. Options in the import dialog:
   - **Scale** — 1.0 = 1 stud per Blender unit.
   - **Match scene FPS to recording** — sets scene FPS to the recording's tick rate.
   - **Build armature per player** — on: build a real Armature whose bones mirror
     the Motor6D rig, with one skinned mesh per player bound via an Armature
     modifier (each part weighted 1.0 to its bone). Off: import plain animated
     spheres instead.

The importer only reads `ROCORDER/3` recordings — re-record with the current
`rocorder.lua` if you have older files. Open **Window → Toggle System Console**
before importing to see the rig-file lookup log.

### Assets (meshes, textures, clothing)

When the recorder can read them, asset meshes and textures are dumped alongside
the recording and reconstructed on import:

- **MeshParts** — accessories, custom heads/limbs, UGC — imported with their real
  geometry and textures **when the asset can be fetched**. When it cannot, the
  part becomes an 8-vertex box. See *When a mesh cannot be fetched* below; this
  is a real limit, not a rare edge case.
- **Classic blocky bodies & heads** — Roblox's stock body/head meshes are
  **bundled inside the add-on** (no external files needed), so a blocky avatar
  imports with its true beveled geometry, not plain boxes.
- **Classic Shirt/Pants** — reconstructed by remapping each body part's
  composite-atlas UVs back to the flat Shirt/Pants template using Roblox's own
  compositor meshes, so clothing lands in the right place for R6 **and** R15
  without hand-tuned offsets.
- **Face decals** — projected onto the head.

Clothing is applied when the textures were captured; toggle it in the import
dialog if you'd rather keep plain skin-colored parts.

#### When a mesh cannot be fetched — a credential constraint, not a bug

Roblox will not hand modern MeshPart assets to an anonymous download. Blender
has no Roblox session, so any mesh that is not already on disk comes back `401
Unauthorized` and the part is built as an 8-vertex box instead. **This used to
happen silently.** It does not any more:

* The import log's headline says, in words, how many MeshParts became boxes and
  why — e.g. `MESH FALLBACKS: 82 of 1156 MeshParts (7.1%) SILENTLY BECAME
  BOXES — auth_401=78, parse_failed=4`.
* The same sentence is the operator result in Blender's status bar.
* Every substituted object carries `rocorder_mesh_fallback` (the reason) and
  `rocorder_mesh_id`, and the scene carries `rocorder_mesh_fallbacks`, so the
  saved `.blend` says so on its own without the log.

MEASURED on a 60-character Rivals window: **82 of 1,156** MeshParts are boxes,
concentrated in heads and `Handle`s (held items). 76 of them exist at the hero
frame; **19** fall inside the shipping camera's own view, so *visible in the
scene* and *in the shot* are different numbers and should never be quoted for
each other. The accuracy of what *did* import is unaffected (pivot error
0.000972 studs for real meshes against 0.001063 for the box control, measured
on a corpus with zero fallbacks and quoted as a union-over-frames bbox centre);
the problem was that nothing counted them.

⚠️ **That count was 117 until 2.1.5-alpha, and 35 of those were never a
credential problem.** 73 assets in that recording are on disk as **gzip
streams** — the recorder saved the HTTP body without honouring
`Content-Encoding: gzip` — and a gzipped mesh fails the `version ` header test,
so it was reported as `saved_error_page`, a confident wrong cause. 2.1.5-alpha
decompresses at the single point both meshes and images are read through.
MEASURED on the same recording: fallbacks **117 → 82**, `saved_error_page`
**38 → 0**, vertices **383,538 → 516,652**, images **64 → 92**, and the import
log's `assets:` line now ends `73 gzip-unwrapped, 0 gzip-BAD`. The 78
`auth_401` did not move:
**those** are the credential constraint.

**Do not read 10% as the expected rate — it is per recording, and it can be
most of the file.** MEASURED on a second recording, a single-character
cure-violence-district session: **26 of 35 MeshParts (74.3%)**, all of them
`auth_401`, and every box in that file was a substitution. A substituted part is
not merely untextured: it is drawn at its mesh's **bounding box**, so a head
becomes a cube and a veil becomes a solid slab. MEASURED, because the
obvious description of this is wrong: a substitution is the **right size and
the wrong shape**, not oversized. Rest bounding-box diagonal over the size
the recorder itself recorded, min/median/max: substituted boxes
1.000/1.126/1.420 (n=26), real meshes in the same file 1.000/1.117/2.006
(n=14) - the boxes track the recorded size at least as closely as the real
meshes do. A slab that reads as several times the character's size is a part
whose recorded size really is 7.4 studs; the real mesh fills a sliver of that
volume and the box fills all of it. Check the headline before describing an
import as textured.

Reason codes:

Every code the importer can emit is listed. If you see one that is not here,
the table is stale — say so rather than guessing what it meant.

*Refused, or never arrived* — the common group, and a credential constraint:

| code | meaning | fix |
|---|---|---|
| `auth_401` | Roblox refused the download to Blender (401/403) | enable **Download Assets** in the recorder and re-record, or paste a `.ROBLOSECURITY` cookie in the import dialog |
| `saved_error_page` | the **recorder** was refused and saved the error body as if it were the asset | re-record with recorder 1.6.2+ |
| `http_404` | the asset id does not resolve — deleted, or moderated | nothing to fetch; the box is the only honest result |
| `network` | no response at all (offline, DNS, blocked) | reconnect, or ship the `assets` folder with the `.rec` |
| `http_<status>` | any other HTTP status, e.g. `http_429` rate-limited or `http_500` | retry later; `429` means slow down |
| `unavailable` | no local file **and** the network fetch was refused | keep the `ROCORDER/assets` folder next to the `.rec` |

*Arrived but unusable* — the bytes are on disk and still did not become a mesh:

| code | meaning | fix |
|---|---|---|
| `read_error` | the local asset file could not be read (permissions, truncated) | check the `assets` folder |
| `parse_failed` | the mesh downloaded but the binary would not parse | report it — this one is a bug |
| `geometry_empty` | it parsed and contained no geometry | report it |

*Never asked for* — no fetch was attempted, so no fetch could fail:

| code | meaning | fix |
|---|---|---|
| `meshes_disabled` | you turned **Import meshes & textures** off | expected; the file is box proxies by request |
| `unparsable_mesh_ref` | the recording's `meshId` is not a form the importer can turn into an asset id | report it with the recording |
| `never_requested` | the part carried a `meshId` the fetcher was never asked for | report it — an importer bug, not a credential problem |
| `fetch_failed_unclassified` | the fetch failed and recorded no reason | report it — the reason table has a hole |

**The reliable fix is Download Assets.** The executor fetches with a real
authenticated session, writes `<id>.geom.json` / `<id>.rgba` next to the
recording, and the importer prefers those over the network every time — no
cookie, no 401. Keep that `assets` folder: it is the single most load-bearing
input to a textured import, and one 20-file `.geom.json` store was carrying 775
of 819 real mesh objects in the run above.

### How the rig stays accurate

The recorder stores each part's **world** transform `T` per frame. The importer
derives the rig's canonical rest pose `D` from the Motor6D `C0`/`C1` offsets and
gives each bone a rest matrix `R` (drawn joint-to-joint, purely cosmetic). Each
part's mesh is skinned 100% to its bone, so a vertex deforms to
`pose[B] · R⁻¹ · D · v`. Setting `pose[B] = T · D⁻¹ · R` makes every vertex land
exactly at its recorded world pose **regardless of `R`** — which is why the bones
can look like a Roblox skeleton without ever affecting animation accuracy.

## Coordinate convention

Roblox is Y-up, right-handed; Blender is Z-up, right-handed. The importer maps
`(x, y, z) → (x, -z, y)` and conjugates rotations by the same swap.

## Repo layout

```
rocorder.lua                       # the executor recorder
blender_addon/
  rocorder_importer.py             # the Blender add-on
.gitignore                         # ignores *.rec, *.rig.json, blender backups, etc.
README.md
```

## License

TBD.
